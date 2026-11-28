import Foundation

// How a media-server playlist is saved and turned back into a source (port of AppContainer.sourceFor's Plex/Jellyfin/Emby arms
// and ServerAddFlow.libraries in ui/settings/MediaServerSettings.kt).
//
// Saved as: Provider.server = the server's API base, ProviderSecret.login = (username: Plex server client id / Jellyfin-Emby
// user id, password: the server token). `withLogin(savedLink, secret.login)` then puts the token back into stream, poster
// and subtitle links (X-Plex-Token / api_key = PASS_TOKEN).

/// This install as media servers see it. Keep `clientId` stable (e.g. identifierForVendor, stored once).
public struct MediaServerDevice: Equatable, Sendable {
    public var clientId: String, deviceName: String, version: String, product: String
    public init(clientId: String, deviceName: String = "Apple TV", version: String, product: String = "House TV") {
        self.clientId = clientId; self.deviceName = deviceName; self.version = version; self.product = product
    }
    /// The MediaBrowser header for Jellyfin/Emby (the same device id as Plex).
    public var jellyfinHeader: String { jellyfinAuthHeader(client: product, device: deviceName, deviceId: clientId, version: version) }
    public func plexAuth(http: HTTP = HTTP()) -> PlexAuth { PlexAuth(clientId: clientId, product: product, http: http) }
    public func jellyfinAuth(emby: Bool = false, http: HTTP = HTTP()) -> JellyfinAuth { JellyfinAuth(header: jellyfinHeader, emby: emby, http: http) }
}

/// A signed-in media server, ready to save once the user has picked libraries.
public struct MediaServerAccount: Equatable, Sendable {
    public var type: Provider.SourceType
    public var name: String
    public var base: String
    /// Plex: the server's client id (also how "already added" servers are recognised). Jellyfin/Emby: the user id.
    public var user: String
    public var token: String
    public var libraries: [MediaServerLibrary]
    public init(type: Provider.SourceType, name: String, base: String, user: String, token: String, libraries: [MediaServerLibrary]) {
        self.type = type; self.name = name; self.base = base; self.user = user; self.token = token; self.libraries = libraries
    }

    /// Unticked by default (adult libraries).
    public var defaultSkip: Set<String> { MediaServerLibrary.defaultSkip(libraries) }

    /// The playlist to add (Movies + Series only) and its Keychain half. Store `skip` with it (comma-joined on Android).
    public func provider() -> (Provider, ProviderSecret) {
        (Provider(name: name, type: type, server: base), ProviderSecret(login: Login(username: user, password: token)))
    }

    /// Plex: after `PlexAuth.linkAccount` and picking a server; nil when none of its addresses answers.
    public static func plex(_ s: PlexServer, auth: PlexAuth) async throws -> MediaServerAccount? {
        guard let uri = await auth.reachable(s) else { return nil }
        return MediaServerAccount(type: .plex, name: s.name, base: uri, user: s.clientId, token: s.token,
                                  libraries: try await auth.libraries(base: uri, token: s.token))
    }

    /// Jellyfin/Emby: after `resolve` (base, name) and a sign-in.
    public static func jellyfin(base: String, name: String, credentials c: JellyfinCredentials, auth: JellyfinAuth) async throws -> MediaServerAccount {
        MediaServerAccount(type: auth.emby ? .emby : .jellyfin, name: name, base: base, user: c.userId, token: c.token,
                           libraries: try await auth.libraries(base, c))
    }
}

/// Plex servers the account has that aren't added yet (`added` = saved Plex providers' login usernames).
public func plexServersToOffer(_ all: [PlexServer], added: Set<String>) -> [PlexServer] { all.filter { !added.contains($0.clientId) } }

/// The source for a saved Plex / Jellyfin / Emby provider. `skipLibraries` = library ids the user unticked.
public func makeMediaServerSource(_ p: Provider, _ secret: ProviderSecret, skipLibraries: Set<String>, device: MediaServerDevice,
                                  session: URLSession = .shared) throws -> PlaylistSource {
    let http = HTTP(session: session, userAgent: p.userAgent)
    guard let login = secret.login, !p.server.isEmpty else { throw SourceError(.invalidLogin, "Sign in to the server again") }
    switch p.type {
    case .plex:
        return PlexSource(baseUrl: p.server, token: login.password, clientId: device.clientId, skip: skipLibraries, http: http)
    case .jellyfin, .emby:
        return JellyfinSource(baseUrl: p.server, token: login.password, userId: login.username, header: device.jellyfinHeader,
                              skip: skipLibraries, emby: p.type == .emby, http: http)
    default:
        throw SourceError(.badResponse, "\(p.type.rawValue) isn't a Plex, Jellyfin or Emby server")
    }
}
