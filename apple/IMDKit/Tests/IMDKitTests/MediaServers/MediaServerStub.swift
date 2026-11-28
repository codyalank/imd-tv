import Foundation
import XCTest
@testable import IMDKit

/// A thread-safe MockWebServer stand-in for the media-server tests (Plex fetches pages in parallel); captures request bodies.
final class MediaServerStub: URLProtocol {
    struct Seen { var method: String, url: URL, headers: [String: String], body: String }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _handler: ((Seen) -> (Int, String))?
    nonisolated(unsafe) private static var _seen: [Seen] = []

    static func reset(_ handler: @escaping (Seen) -> (Int, String)) { lock.lock(); _handler = handler; _seen = []; lock.unlock() }
    static var seen: [Seen] { lock.lock(); defer { lock.unlock() }; return _seen }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
        }
        let seen = Seen(method: request.httpMethod ?? "GET", url: request.url!, headers: request.allHTTPHeaderFields ?? [:],
                        body: String(decoding: body, as: UTF8.self))
        Self.lock.lock(); Self._seen.append(seen); let h = Self._handler; Self.lock.unlock()
        let (code, text) = h?(seen) ?? (404, "")
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func http() -> HTTP {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [MediaServerStub.self]
        return HTTP(session: URLSession(configuration: c))
    }
}

extension URL {
    /// Decoded query value, like OkHttp's queryParameter.
    func query(_ name: String) -> String? { URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value }
    /// Raw query, like OkHttp's encodedQuery.
    var encodedQuery: String { URLComponents(url: self, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? "" }
}

/// Thread-safe list for things the stub records.
final class MSLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}
