import Foundation

/// A saved playlist. The login (Xtream user/password, or a whole M3U link that may carry one) is NOT stored
/// here: the app keeps it in the Keychain under `id`.
///
/// How each type is saved (`server` / `ProviderSecret`):
/// - Xtream: server address / login (username, password).
/// - M3U: "" / url (the whole link, which may hold the login).
/// - Stalker: portal address / login (username = MAC, password = `StalkerLogin.packed()` or "").
/// - Plex, Jellyfin, Emby: the server's API base / login (username = Plex server client id or Jellyfin user id, password = token).
/// - Stremio: "https://api.strem.io" or "addons:<hash>" / login (username "", password = auth key or add-on manifest links).
public struct Provider: Codable, Equatable, Identifiable, Sendable {
    public enum SourceType: String, Codable, Sendable, CaseIterable {
        case xtream, m3u, stalker, plex, jellyfin, stremio, emby, smb
        /// Added under Settings › Media servers: Movies + Series only.
        public var mediaServer: Bool { [.plex, .jellyfin, .stremio, .emby, .smb].contains(self) }
        /// "Xtream", "M3U", "Stalker"… (PlaylistSettings.kt typeLabel).
        public var label: String {
            switch self {
            case .xtream: "Xtream"; case .m3u: "M3U"; case .stalker: "Stalker"; case .plex: "Plex"; case .jellyfin: "Jellyfin"
            case .stremio: "Stremio"; case .emby: "Emby"; case .smb: "SMB"
            }
        }
    }
    public var id: String
    public var name: String
    public var type: SourceType
    /// Xtream server / Stalker portal / media server address (no login). Unused for M3U.
    public var server: String
    public var format: StreamFormat
    public var userAgent: String?
    public var epgUrls: [String]
    /// Media servers / Stremio: library (catalog) keys the user unticked.
    public var skipLibraries: [String]
    /// Content this playlist doesn't load, Android's `contentOff`: comma-separated kind names (LIVE, MOVIE, SERIES).
    public var contentOff: String

    public init(id: String = UUID().uuidString, name: String, type: SourceType, server: String = "", format: StreamFormat = .ts,
                userAgent: String? = nil, epgUrls: [String] = [], skipLibraries: [String] = [], contentOff: String = "") {
        self.id = id; self.name = name; self.type = type; self.server = server; self.format = format
        self.userAgent = userAgent; self.epgUrls = epgUrls; self.skipLibraries = skipLibraries; self.contentOff = contentOff
    }

    /// Android `ProviderEntity.loads(kind)`.
    public func loads(_ kind: Kind) -> Bool { !contentOff.split(separator: ",").contains(Substring(kind.androidName)) }

    /// Switches loading `kind` on or off, keeping Android's string form.
    public mutating func setLoads(_ kind: Kind, _ on: Bool) {
        var off = Set(contentOff.split(separator: ",").map(String.init).filter { !$0.isEmpty })
        if on { off.remove(kind.androidName) } else { off.insert(kind.androidName) }
        contentOff = ["LIVE", "MOVIE", "SERIES"].filter(off.contains).joined(separator: ",")
    }

    enum CodingKeys: String, CodingKey { case id, name, type, server, format, userAgent, epgUrls, skipLibraries, contentOff }

    /// Older saved providers lack the newer keys: they decode with the defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decode(SourceType.self, forKey: .type)
        server = try c.decodeIfPresent(String.self, forKey: .server) ?? ""
        format = (try? c.decodeIfPresent(StreamFormat.self, forKey: .format)) ?? .ts
        userAgent = try c.decodeIfPresent(String.self, forKey: .userAgent)
        epgUrls = try c.decodeIfPresent([String].self, forKey: .epgUrls) ?? []
        skipLibraries = try c.decodeIfPresent([String].self, forKey: .skipLibraries) ?? []
        contentOff = try c.decodeIfPresent(String.self, forKey: .contentOff) ?? ""
    }
}

/// The secret half of a provider.
public struct ProviderSecret: Codable, Equatable, Sendable {
    public var login: Login?
    /// M3U link (may hold a token).
    public var url: String?
    public init(login: Login? = nil, url: String? = nil) { self.login = login; self.url = url }
}

/// The media-server identity `makeSource` uses when it gets no `device` (the app sets it once at launch).
public enum MediaServerDefaults {
    private static let lock = NSLock()
    private static var _device: MediaServerDevice?
    public static var device: MediaServerDevice? {
        get { lock.lock(); defer { lock.unlock() }; return _device }
        set { lock.lock(); _device = newValue; lock.unlock() }
    }
}

/// The source for a saved provider (AppContainer.sourceFor). `device`: this install as Plex / Jellyfin / Emby see it
/// (default `MediaServerDefaults.device`).
public func makeSource(_ p: Provider, _ secret: ProviderSecret, session: URLSession = .shared,
                       device: MediaServerDevice? = nil) throws -> PlaylistSource {
    let http = HTTP(session: session, userAgent: p.userAgent)
    switch p.type {
    case .xtream:
        guard let login = secret.login, !p.server.isEmpty else { throw SourceError(.invalidLogin, "Server, username and password are needed") }
        return XtreamSource(baseUrl: p.server, login: login, format: p.format, http: http)
    case .m3u:
        guard let s = secret.url, let url = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme != nil else {
            throw SourceError(.badResponse, "That playlist link doesn't look right")
        }
        return M3USource(url: url, epgUrls: p.epgUrls, http: http)
    case .stalker:
        guard let login = secret.login, !p.server.isEmpty, isValidMac(login.username) else {
            throw SourceError(.invalidLogin, "Portal address and MAC address are needed")
        }
        let client = StalkerClient(portalUrl: p.server, login: .from(username: login.username, password: login.password),
                                   session: session, userAgent: p.userAgent)
        return StalkerSource(providerId: p.id, client: client)
    case .stremio:
        guard let key = secret.login?.password, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SourceError(.invalidLogin, "Sign in to Stremio again")
        }
        return StremioSource(authKey: key, skip: Set(p.skipLibraries), auth: StremioAuth(session: session))
    case .plex, .jellyfin, .emby:
        guard let d = device ?? MediaServerDefaults.device else { throw SourceError(.badResponse, "No media-server device id set") }
        return try makeMediaServerSource(p, secret, skipLibraries: Set(p.skipLibraries), device: d, session: session)
    case .smb:
        throw SourceError(.badResponse, "Network shares aren't supported on Apple TV")
    }
}

public extension Kind {
    /// The Kotlin enum name, as Android stores it (contentOff, backups).
    var androidName: String { switch self { case .live: "LIVE"; case .movie: "MOVIE"; case .series: "SERIES" } }
}
