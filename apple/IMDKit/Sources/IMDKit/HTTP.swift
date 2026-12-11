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
    public func lines(_ url: URL, _ each: (String) throws -> Void) async throws -> Int {
        let (bytes, resp) = try await session.bytes(for: request(url))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { return code }
        for try await line in bytes.lines { try each(line) }
        return code
    }
}

// 1.1.0 port (setup): a8211e9, #113.
/// Whether a body's start is a web page (HTML) rather than a playlist or JSON: its first non-blank character is "<".
public func looksLikeWebPage(_ start: String) -> Bool {
    start.drop { $0 == "\u{FEFF}" || $0.isWhitespace }.first == "<"
}

public func looksLikeWebPage(_ start: Data) -> Bool { looksLikeWebPage(String(decoding: start.prefix(512), as: UTF8.self)) }

extension SourceError {
    /// The server answered a playlist request with a web page (Drm.kt webPage): wrong address, or a block page on this network.
    public static var webPage: SourceError { SourceError(.webPage, "The server sent a web page instead of the playlist") }
}
