import Foundation
import Network

// Minimal HTTP/1.1 over Network.framework (exists on tvOS), shaped like the Android side's ServerSocket loops and
// HttpURLConnection calls: one request per connection, the server answers with Content-Length and closes.

/// A request the local server read: `head` is the request line and headers (bytes as Latin-1, as Android reads them).
public struct LocalHTTPRequest: Sendable {
    public var head: String
    /// The body when the head had a Content-Length within the limit; nil when it had none.
    public var body: Data?
    /// Content-Length over the limit (the body wasn't read).
    public var bodyTooLarge: Bool
    /// The first line without its line ending.
    public var requestLine: String { String(head.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }).first ?? "") }
}

public struct LocalHTTPResponse: Sendable {
    public var status: Int
    /// Lower-case names.
    public var headers: [String: String]
    public var body: Data
}

public struct LocalHTTPError: Error, LocalizedError, Sendable {
    public var message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// Resumes a continuation once, whichever of the callbacks / the timer gets there first.
final class OnceBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var k: CheckedContinuation<T, Error>?
    init(_ k: CheckedContinuation<T, Error>) { self.k = k }
    func resume(_ r: Result<T, Error>) {
        lock.lock(); let c = k; k = nil; lock.unlock()
        c?.resume(with: r)
    }
}

extension NWConnection {
    /// Next chunk; empty + true at the end of the stream.
    func localReceive() async throws -> (Data, Bool) {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<(Data, Bool), Error>) in
            receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if let error, (data ?? Data()).isEmpty { k.resume(throwing: error) } else { k.resume(returning: (data ?? Data(), complete)) }
            }
        }
    }

    func localSend(_ d: Data, final: Bool) async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            send(content: d, contentContext: final ? .finalMessage : .defaultMessage, isComplete: final,
                 completion: .contentProcessed { e in if let e { k.resume(throwing: e) } else { k.resume() } })
        }
    }
}

let crlf2 = Data("\r\n\r\n".utf8)

/// Content-Length from a head (first match, case-insensitive), as the Android regex `(?im)^content-length:\s*(\d+)`.
func localContentLength(_ head: String) -> Int? {
    for line in head.components(separatedBy: "\n") {
        let l = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        guard l.lowercased().hasPrefix("content-length:") else { continue }
        let v = l.dropFirst("content-length:".count).drop { $0 == " " || $0 == "\t" }
        let digits = v.prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Int(digits) ?? Int.max
    }
    return nil
}

/// A one-request-per-connection HTTP server on an NWListener. `handler` returns the complete response bytes.
public final class LocalHTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (LocalHTTPRequest) async -> Data
    private let queue = DispatchQueue(label: "imdkit.local-http")
    private let host: String?
    private let service: NWListener.Service?
    private let maxBody: Int
    private let timeout: TimeInterval
    private let handler: Handler
    private var listener: NWListener?
    public private(set) var port: UInt16 = 0

    /// `host`: the local address to bind (nil = every interface). `service`: Bonjour advertisement.
    public init(host: String? = nil, service: NWListener.Service? = nil, maxBody: Int = 16 * 1024, timeout: TimeInterval = 10,
                handler: @escaping Handler) {
        self.host = host; self.service = service; self.maxBody = maxBody; self.timeout = timeout; self.handler = handler
    }

    /// Binds the first port of `ports` that's free (0 = any), starts serving and returns the port.
    @discardableResult
    public func start(ports: [UInt16] = [0]) async throws -> UInt16 {
        var last: Error = LocalHTTPError("No port to listen on")
        for p in ports {
            do { let got = try await listen(p); port = got; return got } catch { last = error }
        }
        throw last
    }

    private func listen(_ p: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true // the next form binds 8080 again straight after a send
        if let host { params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: p) ?? .any) }
        let l: NWListener = host == nil && p != 0 ? try NWListener(using: params, on: NWEndpoint.Port(rawValue: p)!) : try NWListener(using: params)
        l.service = service
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let ready: UInt16 = try await withCheckedThrowingContinuation { k in
            let once = OnceBox(k)
            l.stateUpdateHandler = { st in
                switch st {
                case .ready: once.resume(.success(l.port?.rawValue ?? 0))
                case .failed(let e): once.resume(.failure(e))
                case .waiting(let e): once.resume(.failure(e)); l.cancel()
                case .cancelled: once.resume(.failure(LocalHTTPError("Listener cancelled")))
                default: break
                }
            }
            l.start(queue: queue)
        }
        queue.sync { listener = l }
        return ready
    }

    public func stop() {
        queue.sync { listener?.cancel(); listener = nil }
    }

    public var isRunning: Bool { queue.sync { listener != nil } }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { c.cancel() }
        Task { await self.serve(c) }
    }

    private func serve(_ c: NWConnection) async {
        defer { c.cancel() }
        var buf = Data()
        var headEnd: Data.Index?
        do {
            while headEnd == nil && buf.count < 8192 {
                let (d, done) = try await c.localReceive()
                buf.append(d)
                headEnd = buf.range(of: crlf2)?.upperBound
                if done { break }
            }
            let headBytes = headEnd.map { buf[..<$0] } ?? buf.prefix(8192)
            let head = String(headBytes.map { Character(UnicodeScalar($0)) })
            var rest = headEnd.map { Data(buf[$0...]) } ?? Data()
            var body: Data?
            var tooLarge = false
            if let n = localContentLength(head) {
                if n > maxBody { tooLarge = true } else {
                    while rest.count < n {
                        let (d, done) = try await c.localReceive()
                        rest.append(d)
                        if done { break }
                    }
                    body = rest.prefix(n)
                }
            }
            let out = await handler(LocalHTTPRequest(head: head, body: body, bodyTooLarge: tooLarge))
            try await c.localSend(out, final: true)
        } catch { /* a client went away */ }
    }
}

/// The response as the Android servers write it: status line, Content-Length, then `headers` lines, blank line, body.
func localHTTPResponse(_ status: String, _ headers: [String], _ body: Data = Data()) -> Data {
    var h = "HTTP/1.1 \(status)\r\n"
    for l in headers { h += l + "\r\n" }
    h += "\r\n"
    return Data(h.utf8) + body
}

public enum LocalHTTPClient {
    /// One request on a new connection (Connection: close); reads the whole answer. `timeout` covers connect + read.
    public static func request(host: String, port: UInt16, method: String, path: String, headers: [(String, String)] = [],
                               body: Data = Data(), connectTimeout: TimeInterval = 5, timeout: TimeInterval = 35) async throws -> LocalHTTPResponse {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw LocalHTTPError("Bad port") }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        let q = DispatchQueue(label: "imdkit.local-http.client")
        defer { c.cancel() }
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            let once = OnceBox(k)
            c.stateUpdateHandler = { st in
                switch st {
                case .ready: once.resume(.success(()))
                case .failed(let e), .waiting(let e): once.resume(.failure(e))
                case .cancelled: once.resume(.failure(LocalHTTPError("Connection timed out")))
                default: break
                }
            }
            c.start(queue: q)
            q.asyncAfter(deadline: .now() + connectTimeout) { once.resume(.failure(LocalHTTPError("Connect timed out"))) }
        }
        q.asyncAfter(deadline: .now() + timeout) { c.cancel() }
        var h = "\(method) \(path) HTTP/1.1\r\nHost: \(host.contains(":") ? "[\(host)]" : host):\(port)\r\n"
        for (k, v) in headers { h += "\(k): \(v)\r\n" }
        if method == "POST" || !body.isEmpty { h += "Content-Length: \(body.count)\r\n" }
        h += "Connection: close\r\n\r\n"
        try await c.localSend(Data(h.utf8) + body, final: false)
        var buf = Data()
        var parsed: (status: Int, headers: [String: String], bodyAt: Int)?
        while true {
            let (d, done) = try await c.localReceive()
            buf.append(d)
            if parsed == nil, let r = buf.range(of: crlf2) {
                let head = String(decoding: buf[..<r.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let line = head[0].split(separator: " ")
                guard line.count >= 2, line[0].hasPrefix("HTTP/1."), let code = Int(line[1]) else { throw LocalHTTPError("Not an HTTP answer") }
                var hs: [String: String] = [:]
                for l in head.dropFirst() {
                    guard let i = l.firstIndex(of: ":") else { continue }
                    hs[l[..<i].trimmingCharacters(in: .whitespaces).lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
                }
                parsed = (code, hs, r.upperBound - buf.startIndex)
            }
            if let p = parsed, let n = p.headers["content-length"].flatMap(Int.init), buf.count - p.bodyAt >= n {
                return LocalHTTPResponse(status: p.status, headers: p.headers, body: Data(buf.dropFirst(p.bodyAt).prefix(n)))
            }
            if done || d.isEmpty { break }
        }
        guard let p = parsed else { throw LocalHTTPError("The connection closed before an answer") }
        return LocalHTTPResponse(status: p.status, headers: p.headers, body: Data(buf.dropFirst(p.bodyAt)))
    }
}

/// This device's IPv4 LAN address (Wi-Fi / Ethernet, private range), like Android's lanAddress(); nil when offline.
public func localLANAddress() -> String? {
    var ifs: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifs) == 0, let first = ifs else { return nil }
    defer { freeifaddrs(ifs) }
    var found: [(String, String)] = []
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let i = p.pointee
        guard let a = i.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), (Int32(i.ifa_flags) & IFF_UP) != 0,
              (Int32(i.ifa_flags) & IFF_LOOPBACK) == 0 else { continue }
        let name = String(cString: i.ifa_name)
        guard name.hasPrefix("en") else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(a, socklen_t(a.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
        let ip = String(cString: host)
        let o = ip.split(separator: ".").compactMap { Int($0) }
        guard o.count == 4, o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168) else { continue }
        found.append((name, ip))
    }
    return found.sorted { $0.0 < $1.0 }.first?.1
}
