import Foundation

/// Small async HTTP helper shared by the sources.
public struct HTTP: Sendable {
    public var session: URLSession
    public var userAgent: String?
    public init(session: URLSession = .shared, userAgent: String? = nil) { self.session = session; self.userAgent = userAgent }

    func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 60)
        if let userAgent { r.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        return r
    }

    public func data(_ url: URL) async throws -> (Data, Int) {
        let (data, resp) = try await session.data(for: request(url))
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Streams the body line by line (for big M3U playlists).
    public func lines(_ url: URL, _ each: (String) -> Void) async throws -> Int {
        let (bytes, resp) = try await session.bytes(for: request(url))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { return code }
        for try await line in bytes.lines { each(line) }
        return code
    }
}
