import Foundation

/// A saved playlist. The login (Xtream user/password, or a whole M3U link that may carry one) is NOT stored
/// here: the app keeps it in the Keychain under `id`.
public struct Provider: Codable, Equatable, Identifiable, Sendable {
    public enum SourceType: String, Codable, Sendable, CaseIterable {
        case xtream, m3u, stalker, plex, jellyfin, stremio, emby, smb
        /// Added under Settings › Media servers: Movies + Series only.
        public var mediaServer: Bool { [.plex, .jellyfin, .stremio, .emby, .smb].contains(self) }
    }
    public var id: String
    public var name: String
    public var type: SourceType
    /// Xtream server address (no login). Unused for M3U.
    public var server: String
    public var format: StreamFormat
    public var userAgent: String?
    public var epgUrls: [String]

    public init(id: String = UUID().uuidString, name: String, type: SourceType, server: String = "", format: StreamFormat = .ts,
                userAgent: String? = nil, epgUrls: [String] = []) {
        self.id = id; self.name = name; self.type = type; self.server = server; self.format = format
        self.userAgent = userAgent; self.epgUrls = epgUrls
    }
}

/// The secret half of a provider.
public struct ProviderSecret: Codable, Equatable, Sendable {
    public var login: Login?
    /// M3U link (may hold a token).
    public var url: String?
    public init(login: Login? = nil, url: String? = nil) { self.login = login; self.url = url }
}

public func makeSource(_ p: Provider, _ secret: ProviderSecret, session: URLSession = .shared) throws -> PlaylistSource {
    let http = HTTP(session: session, userAgent: p.userAgent)
    switch p.type {
    case .xtream:
        guard let login = secret.login, !p.server.isEmpty else { throw SourceError(.invalidLogin, "Server, username and password are needed") }
        return XtreamSource(baseUrl: p.server, login: login, format: p.format, http: http)
    case .stalker, .plex, .jellyfin, .stremio, .emby, .smb:
        throw SourceError(.badResponse, "\(p.type.rawValue) isn't wired up yet")
    case .m3u:
        guard let s = secret.url, let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil else {
            throw SourceError(.badResponse, "That playlist link doesn't look right")
        }
        return M3USource(url: url, epgUrls: p.epgUrls, http: http)
    }
}
