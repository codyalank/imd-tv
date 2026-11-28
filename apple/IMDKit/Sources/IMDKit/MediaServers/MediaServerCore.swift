import Foundation

// Shared plumbing for the media-server sources (Plex, Jellyfin, Emby): errors, URLs, requests, dates, a request gate.

/// A media server (or plex.tv) answered with an HTTP error. `code` 404 while polling a sign-in code = the code expired.
public struct MediaServerError: LocalizedError, Equatable, Sendable {
    public enum Server: String, Sendable { case plex = "Plex", jellyfin = "Jellyfin", emby = "Emby" }
    public var server: Server
    public var code: Int
    /// The request's path (for logs).
    public var path: String
    public init(_ server: Server, code: Int, path: String = "") { self.server = server; self.code = code; self.path = path }

    /// Jellyfin/Emby sign-in refused: show "wrong username or password" and let the user try again.
    public var isWrongLogin: Bool { server != .plex && code == 401 }
    /// A Plex PIN or Jellyfin Quick Connect code ran out: make a new one.
    public var isExpired: Bool { code == 404 }
    public var errorDescription: String? {
        isWrongLogin ? "Wrong username or password" : "\(server.rawValue) request failed: HTTP \(code)"
    }
}

/// A movie or show library on a media server, offered when adding it (unticked ones go into the skip set).
public struct MediaServerLibrary: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var kind: Kind
    public init(id: String, title: String, kind: Kind) { self.id = id; self.title = title; self.kind = kind }
    /// Left unticked until the user ticks it (adult libraries).
    public var skippedByDefault: Bool { plexSkipByDefault(title) }
    /// The libraries to skip when the user changes nothing.
    public static func defaultSkip(_ libs: [MediaServerLibrary]) -> Set<String> { Set(libs.filter(\.skippedByDefault).map(\.id)) }
}

/// Library titles left unticked when adding a server (the user can tick them). Used for Plex, Jellyfin and Emby.
public func plexSkipByDefault(_ title: String) -> Bool {
    title.range(of: "adult|xxx|porn", options: [.regularExpression, .caseInsensitive]) != nil
}

/// `base + path` with query values encoded as OkHttp's addQueryParameter does (so `~iptvp~` survives as `%7Eiptvp%7E`).
func mediaServerURL(_ base: String, _ path: String, _ query: [(String, String)] = []) -> String {
    var s = base + path
    if !query.isEmpty {
        s += (s.contains("?") ? "&" : "?") + query.map { encodeQuery($0.0) + "=" + encodeQuery($0.1) }.joined(separator: "&")
    }
    return s
}

/// "http://nas:8096/" → "http://nas:8096" (trimmed, no trailing slashes).
func trimmedBase(_ s: String) -> String {
    var b = s.trimmingCharacters(in: .whitespacesAndNewlines)
    while b.hasSuffix("/") { b.removeLast() }
    return b
}

extension HTTP {
    /// One media-server call: (body, status, final URL after redirects). Network failures throw as URLError.
    func mediaServerSend(_ url: String, method: String = "GET", headers: [(String, String)], body: Data? = nil,
                         contentType: String? = nil, timeout: TimeInterval = 60) async throws -> (Data, Int, URL?) {
        guard let u = URL(string: url) else { throw SourceError(.badResponse, "Bad server address") }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        if let userAgent { r.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let body { r.httpBody = body; r.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type") }
        else if method == "POST" { r.httpBody = Data() }
        let (data, resp) = try await session.data(for: r)
        let http = resp as? HTTPURLResponse
        return (data, http?.statusCode ?? 0, http?.url ?? resp.url)
    }
}

func mediaServerJSON(_ data: Data) throws -> JSONValue {
    do { return try JSONDecoder().decode(JSONValue.self, from: data) }
    catch { throw SourceError(.badResponse, "The server's answer isn't JSON") }
}

func pathOf(_ url: String) -> String { URLComponents(string: url)?.percentEncodedPath ?? url }

extension JSONValue {
    /// true / "true" / 1.
    var msBool: Bool? {
        if case .bool(let b) = self { return b }
        switch text?.lowercased() ?? "" { case "true", "1": return true; case "false", "0": return false; default: return nil }
    }
    var msInt64: Int64? { text.flatMap { Int64($0) ?? Double($0).map { Int64($0) } } }
    var msArray: [JSONValue] { array ?? [] }
}

/// "2019-11-04T03:08:41.0000000Z" (Jellyfin's 7 fraction digits, or none, or an offset) → epoch ms; nil if unreadable.
func mediaServerMillis(_ s: String?) -> Int64? {
    guard var t = s?.trimmingCharacters(in: .whitespaces), t.count >= 20 else { return nil }
    var fractionMs: Int64 = 0
    if let dot = t.firstIndex(of: "."), t.distance(from: t.startIndex, to: dot) == 19 {
        let digits = t[t.index(after: dot)...].prefix { $0.isNumber }
        let ms = String((digits + "000").prefix(3))
        fractionMs = Int64(ms) ?? 0
        t.removeSubrange(dot..<t.index(dot, offsetBy: digits.count + 1))
    }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    guard let d = f.date(from: t) else { return nil }
    return Int64((d.timeIntervalSince1970 * 1000).rounded()) + fractionMs
}

/// Epoch ms as java.time.Instant prints it: "2026-11-22T21:00:00Z", or with ".123" when there are milliseconds.
func mediaServerISO(_ ms: Int64) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = TimeZone(identifier: "UTC")
    f.formatOptions = ms % 1000 == 0 ? [.withInternetDateTime] : [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
}

/// At most `limit` requests in flight (a busy shared Plex server is slow per item; a few at once hide the latency).
actor MediaServerGate {
    private var free: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(_ limit: Int) { free = limit }
    func acquire() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { free += 1 } else { waiters.removeFirst().resume() }
    }
    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        do { let r = try await body(); release(); return r } catch { release(); throw error }
    }
}
