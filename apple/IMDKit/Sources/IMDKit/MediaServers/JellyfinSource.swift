import Foundation

// Port of data/source/Jellyfin.kt: Jellyfin (and Emby, which it was forked from) sign-in and libraries as VOD.

/// The server address as typed (scheme optional, maybe copied from the web app's address bar) as the API base.
public func jellyfinBase(_ typed: String) -> String {
    var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if let hash = t.firstIndex(of: "#") { t = String(t[..<hash]) }
    if let r = t.range(of: "/web(/.*)?$", options: .regularExpression) { t.removeSubrange(r) }
    t = trimmedBase(t)
    return t.contains("://") ? t : "http://\(t)"
}

/// Emby: the same API under /emby; "nas:8096/emby" and "nas:8096" both work.
public func embyBase(_ typed: String) -> String {
    var b = jellyfinBase(typed)
    if b.hasSuffix("/emby") { b.removeLast(5) }
    return b + "/emby"
}

/// The Authorization header Jellyfin (and Emby) wants on every call, without the token.
public func jellyfinAuthHeader(client: String = "IMD TV", device: String, deviceId: String, version: String) -> String {
    "MediaBrowser Client=\"\(client)\", Device=\"\(device.replacingOccurrences(of: "\"", with: ""))\", DeviceId=\"\(deviceId)\", Version=\"\(version)\""
}

/// Jellyfin: the token inside Authorization; Emby: X-Emby-Authorization and X-Emby-Token.
func mediaBrowserHeaders(_ header: String, _ token: String?, emby: Bool) -> [(String, String)] {
    if emby { return [("X-Emby-Authorization", header)] + (token.map { [("X-Emby-Token", $0)] } ?? []) }
    return [("Authorization", token.map { "\(header), Token=\"\($0)\"" } ?? header)]
}

/// A signed-in Jellyfin/Emby user: save `userId` as the login's username and `token` as its password.
public struct JellyfinCredentials: Equatable, Sendable {
    public var token: String, userId: String
    public init(token: String, userId: String) { self.token = token; self.userId = userId }
    init?(_ j: JSONValue) {
        guard let t = j["AccessToken"]?.text, let u = j["User"]?["Id"]?.text else { return nil }
        self.init(token: t, userId: u)
    }
}

/// A Quick Connect code: show `code`, poll with `secret`.
public struct JellyfinQuickConnect: Equatable, Sendable {
    public var code: String, secret: String, authenticated: Bool
    public init(code: String, secret: String, authenticated: Bool = false) { self.code = code; self.secret = secret; self.authenticated = authenticated }
    init(_ j: JSONValue) {
        self.init(code: j["Code"]?.text ?? "", secret: j["Secret"]?.text ?? "", authenticated: j["Authenticated"]?.msBool ?? false)
    }
}

extension HTTP {
    func mediaBrowser(_ url: String, method: String = "GET", header: String, token: String?, emby: Bool, json body: [String: String]? = nil) async throws -> JSONValue {
        let data = try body.map { try JSONEncoder().encode($0) }
        let (d, code, _) = try await mediaServerSend(url, method: method, headers: [("Accept", "application/json")] + mediaBrowserHeaders(header, token, emby: emby),
                                                     body: data, contentType: "application/json")
        guard (200..<300).contains(code) else { throw MediaServerError(emby ? .emby : .jellyfin, code: code, path: pathOf(url)) }
        return try mediaServerJSON(d)
    }
}

/// Sign-in: Quick Connect (a code approved in another signed-in Jellyfin app) or username + password; Emby has no Quick Connect.
/// `header` from `jellyfinAuthHeader`. Pass `jellyfinBase(typed)` / `embyBase(typed)` to `resolve` first.
public struct JellyfinAuth: Sendable {
    let http: HTTP
    public let header: String
    public let emby: Bool
    public init(header: String, emby: Bool = false, http: HTTP = HTTP()) { self.http = http; self.header = header; self.emby = emby }

    func call(_ url: String, method: String = "GET", token: String? = nil, json: [String: String]? = nil) async throws -> JSONValue {
        try await http.mediaBrowser(url, method: method, header: header, token: token, emby: emby, json: json)
    }

    /// The address to use (after redirects: "nas:8096" may land on https) and the server's name; throws when nothing at
    /// `base` answers like Jellyfin.
    public func resolve(_ base: String) async throws -> (base: String, name: String) {
        let u = "\(base)/System/Info/Public"
        let (data, code, final) = try await http.mediaServerSend(u, headers: [("Accept", "application/json")] + mediaBrowserHeaders(header, nil, emby: emby))
        guard (200..<300).contains(code) else { throw MediaServerError(emby ? .emby : .jellyfin, code: code, path: pathOf(final?.absoluteString ?? u)) }
        let name = try mediaServerJSON(data)["ServerName"]?.text ?? (emby ? "Emby" : "Jellyfin")
        let landed = final?.absoluteString ?? u
        let resolved = landed.range(of: "/System/Info/Public").map { String(landed[..<$0.lowerBound]) } ?? base
        return (resolved, name)
    }

    public func quickConnectEnabled(_ base: String) async -> Bool {
        if emby { return false }
        return ((try? await call("\(base)/QuickConnect/Enabled"))?.msBool) ?? false
    }
    public func initiate(_ base: String) async throws -> JellyfinQuickConnect {
        JellyfinQuickConnect(try await call("\(base)/QuickConnect/Initiate", method: "POST"))
    }
    /// True once the code was approved; throws `MediaServerError` 404 when it expired.
    public func approved(_ base: String, secret: String) async throws -> Bool {
        JellyfinQuickConnect(try await call(mediaServerURL(base, "/QuickConnect/Connect", [("secret", secret)]))).authenticated
    }
    public func withQuickConnect(_ base: String, secret: String) async throws -> JellyfinCredentials {
        try creds(try await call("\(base)/Users/AuthenticateWithQuickConnect", method: "POST", json: ["Secret": secret]))
    }
    /// Throws `MediaServerError` with `isWrongLogin` on a bad username/password (ask again, keep the address).
    public func withPassword(_ base: String, user: String, password: String) async throws -> JellyfinCredentials {
        try creds(try await call("\(base)/Users/AuthenticateByName", method: "POST", json: ["Username": user, "Pw": password]))
    }
    func creds(_ j: JSONValue) throws -> JellyfinCredentials {
        guard let c = JellyfinCredentials(j) else { throw SourceError(.badResponse, "The server sent no sign-in token") }
        return c
    }

    /// The whole Quick Connect sign-in: shows each code through `onCode` (a new one when one expires) and polls until it's
    /// approved in another Jellyfin app. Cancel the task to stop (e.g. when the user picks password sign-in).
    public func quickConnect(_ base: String, pollEvery: Duration = .seconds(2),
                             onCode: @Sendable (JellyfinQuickConnect) async -> Void) async throws -> JellyfinCredentials {
        while true {
            let qc = try await initiate(base)
            await onCode(qc)
            do {
                while !(try await approved(base, secret: qc.secret)) { try await Task.sleep(for: pollEvery) }
                return try await withQuickConnect(base, secret: qc.secret)
            } catch let e as MediaServerError where e.isExpired { continue }
        }
    }

    /// Movie and show libraries, for the which-libraries choice.
    public func libraries(_ base: String, _ a: JellyfinCredentials) async throws -> [MediaServerLibrary] {
        (try await call("\(base)/Users/\(encodeSegment(a.userId))/Views", token: a.token))["Items"]?.msArray.compactMap { v in
            guard let id = v["Id"]?.text else { return nil }
            switch v["CollectionType"]?.text {
            case "movies"?: return MediaServerLibrary(id: id, title: v["Name"]?.text ?? "", kind: .movie)
            case "tvshows"?: return MediaServerLibrary(id: id, title: v["Name"]?.text ?? "", kind: .series)
            default: return nil
            }
        } ?? []
    }
}

struct JellyfinItem: Sendable {
    var id: String, name: String, collection: String?, year: Int?, rating: Double?, created: String?, hasPrimary: Bool, hasBackdrop: Bool
    var overview: String?, genres: [String], people: [(name: String, type: String)], ticks: Int64?, height: Int?
    var season: Int?, number: Int?, location: String?, type: String, seriesId: String?, positionTicks: Int64, lastPlayed: String?
    init?(_ j: JSONValue) {
        guard let id = j["Id"]?.text else { return nil }
        self.id = id; name = j["Name"]?.text ?? ""; collection = j["CollectionType"]?.text; year = j["ProductionYear"]?.int
        rating = j["CommunityRating"]?.double; created = j["DateCreated"]?.text; hasPrimary = j["ImageTags"]?["Primary"] != nil
        hasBackdrop = !(j["BackdropImageTags"]?.msArray ?? []).isEmpty; overview = j["Overview"]?.text
        genres = (j["Genres"]?.msArray ?? []).compactMap(\.text)
        people = (j["People"]?.msArray ?? []).map { ($0["Name"]?.text ?? "", $0["Type"]?.text ?? "") }
        ticks = j["RunTimeTicks"]?.msInt64; height = j["Height"]?.int; season = j["ParentIndexNumber"]?.int; number = j["IndexNumber"]?.int
        location = j["LocationType"]?.text; type = j["Type"]?.text ?? ""; seriesId = j["SeriesId"]?.text
        positionTicks = j["UserData"]?["PlaybackPositionTicks"]?.msInt64 ?? 0; lastPlayed = j["UserData"]?["LastPlayedDate"]?.text
    }
    var secs: Int? { ticks.map { Int($0 / 10_000_000) } }
}

struct JellyfinItems: Sendable {
    var items: [JellyfinItem], total: Int?
    init(_ j: JSONValue) { items = (j["Items"]?.msArray ?? []).compactMap(JellyfinItem.init); total = j["TotalRecordCount"]?.int }
}

/// A Jellyfin (or, with `emby`, Emby) server's Movies and TV Shows libraries as a playlist's VOD (no live). Saved stream links
/// carry `api_key=PASS_TOKEN` and the player puts the token back (`withLogin` with password = token); images need no token.
public actor JellyfinSource: PlaylistSource {
    public static let page = 2000
    let base: String, token: String, userId: String, header: String, skip: Set<String>, http: HTTP, emby: Bool
    var viewCache: [JellyfinItem]?

    public init(baseUrl: String, token: String, userId: String, header: String, skip: Set<String>, emby: Bool = false, http: HTTP = HTTP()) {
        self.base = trimmedBase(baseUrl); self.token = token; self.userId = userId; self.header = header; self.skip = skip
        self.emby = emby; self.http = http
    }

    nonisolated func url(_ path: String, _ q: [(String, String)] = []) -> String { mediaServerURL(base, path, q) }
    nonisolated var user: String { "/Users/\(encodeSegment(userId))" }
    nonisolated func get(_ u: String) async throws -> JSONValue { try await http.mediaBrowser(u, header: header, token: token, emby: emby) }

    func views(_ type: String) async throws -> [JellyfinItem] {
        let all: [JellyfinItem]
        if let viewCache { all = viewCache } else { all = JellyfinItems(try await get(url("\(user)/Views"))).items; viewCache = all }
        return all.filter { $0.collection == type && !skip.contains($0.id) }
    }

    /// Library `parent`'s items of `type` (only those saved since `since`, epoch ms, when given) and how many it holds.
    func all(_ parent: String, _ type: String, since: Int64?, fetched: @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<JellyfinItem> {
        func q(_ extra: [(String, String)]) -> String {
            url("\(user)/Items", [("ParentId", parent), ("IncludeItemTypes", type), ("Recursive", "true")] + extra)
        }
        let filter = since.map { [("MinDateLastSaved", mediaServerISO($0))] } ?? []
        var out: [JellyfinItem] = []
        while true {
            let page = JellyfinItems(try await get(q(filter + [("Fields", "DateCreated"), ("SortBy", "SortName"), ("EnableUserData", "false"),
                ("EnableImageTypes", "Primary"), ("ImageTypeLimit", "1"), ("StartIndex", "\(out.count)"), ("Limit", "\(Self.page)")])))
            out += page.items // StartIndex by the items returned: a server may send fewer per page
            fetched(out.count, page.total)
            if page.items.isEmpty || out.count >= (page.total ?? 0) { break }
        }
        let total = since == nil ? out.count : JellyfinItems(try await get(q([("Limit", "0")]))).total ?? 0
        return LibraryPage(items: out, total: total, changesOnly: since != nil)
    }

    nonisolated public func stream(_ id: String) -> String { url("/Videos/\(encodeSegment(id))/stream", [("static", "true"), ("api_key", PASS_TOKEN)]) }
    nonisolated func image(_ i: JellyfinItem, _ w: Int) -> String? { i.hasPrimary ? url("/Items/\(encodeSegment(i.id))/Images/Primary", [("maxWidth", "\(w)")]) : nil }
    nonisolated func backdrop(_ i: JellyfinItem) -> String? { i.hasBackdrop ? url("/Items/\(encodeSegment(i.id))/Images/Backdrop", [("maxWidth", "1280")]) : nil }
    nonisolated func movie(_ i: JellyfinItem, _ cat: String?) -> Movie {
        Movie(remoteId: i.id, categoryRemoteId: cat, name: i.name, poster: image(i, 600), year: i.year, rating: i.rating,
              streamUrl: stream(i.id), added: mediaServerMillis(i.created))
    }
    nonisolated func series(_ i: JellyfinItem, _ cat: String?) -> Series {
        Series(remoteId: i.id, categoryRemoteId: cat, name: i.name, poster: image(i, 600), year: i.year, rating: i.rating, added: mediaServerMillis(i.created))
    }
    static func text(_ l: [String]) -> String? { l.isEmpty ? nil : l.joined(separator: ", ") }

    public func liveCategories() async throws -> [Category] { [] }
    public func liveChannels() async throws -> [Channel] { [] }
    public nonisolated func epgUrls() -> [String] { [] }
    public func vodCategories() async throws -> [Category] { try await views("movies").map { Category(remoteId: $0.id, name: $0.name, kind: .movie) } }
    public func seriesCategories() async throws -> [Category] { try await views("tvshows").map { Category(remoteId: $0.id, name: $0.name, kind: .series) } }
    public func movies() async throws -> [Movie] {
        var out: [Movie] = []
        for v in try await views("movies") { out += try await moviesIn(category: v.id, since: nil) { _, _ in }?.items ?? [] }
        return out
    }
    public func series() async throws -> [Series] {
        var out: [Series] = []
        for v in try await views("tvshows") { out += try await seriesIn(category: v.id, since: nil) { _, _ in }?.items ?? [] }
        return out
    }
    public func moviesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Movie>? {
        let p = try await all(category, "Movie", since: since, fetched: fetched)
        return LibraryPage(items: p.items.map { movie($0, category) }, total: p.total, changesOnly: p.changesOnly)
    }
    public func seriesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Series>? {
        let p = try await all(category, "Series", since: since, fetched: fetched)
        return LibraryPage(items: p.items.map { series($0, category) }, total: p.total, changesOnly: p.changesOnly)
    }

    /// The user's Resume list: part-watched movies and episodes.
    public func resumePoints() async throws -> [ResumePoint] {
        JellyfinItems(try await get(url("\(user)/Items/Resume", [("IncludeItemTypes", "Movie,Episode"), ("Recursive", "true"),
            ("Fields", "RunTimeTicks"), ("EnableImages", "false")]))).items.compactMap { i in
            let pos = i.positionTicks / 10_000
            guard pos > 0 else { return nil }
            let at = mediaServerMillis(i.lastPlayed) ?? 0
            let dur = (i.ticks ?? 0) / 10_000
            switch i.type {
            case "Movie": return ResumePoint(kind: .movie, remoteId: i.id, episode: "", positionMs: pos, durationMs: dur, at: at)
            case "Episode": return i.seriesId.map { ResumePoint(kind: .series, remoteId: $0, episode: i.id, positionMs: pos, durationMs: dur, at: at) }
            default: return nil
            }
        }
    }

    /// Played / unplayed, or a position saved as a stopped playback (what Jellyfin clients send when you stop).
    public func reportProgress(_ p: ProgressReport) async throws {
        let id = p.episode.isEmpty ? p.remoteId : p.episode
        let played = url("\(user)/PlayedItems/\(encodeSegment(id))")
        let (u, method, body): (String, String, Data?)
        if p.watched { (u, method, body) = (played, "POST", nil) }
        else if p.positionMs > 0 {
            let quoted = String(data: try JSONEncoder().encode(id), encoding: .utf8) ?? "\"\(id)\""
            (u, method, body) = (url("/Sessions/Playing/Stopped"), "POST", Data("{\"ItemId\":\(quoted),\"PositionTicks\":\(p.positionMs * 10_000)}".utf8))
        } else { (u, method, body) = (played, "DELETE", nil) }
        let (_, code, _) = try await http.mediaServerSend(u, method: method, headers: mediaBrowserHeaders(header, token, emby: emby),
                                                          body: body, contentType: "application/json")
        guard (200..<300).contains(code) else { throw MediaServerError(emby ? .emby : .jellyfin, code: code, path: pathOf(u)) }
    }

    /// Jellyfin 10.10+: media segments; Emby: the IntroStart / IntroEnd chapters (#71). Ticks are 100 ns: / 10 000 = ms.
    public func intro(id: String) async throws -> ClosedRange<Int64>? {
        if emby {
            let ch = try await get(url("\(user)/Items/\(encodeSegment(id))", [("Fields", "Chapters")]))["Chapters"]?.msArray ?? []
            func at(_ marker: String) -> Int64? { ch.first { $0["MarkerType"]?.text == marker }.map { $0["StartPositionTicks"]?.msInt64 ?? 0 } }
            guard let s = at("IntroStart"), let e = at("IntroEnd"), e > s else { return nil }
            return s / 10_000...e / 10_000
        }
        let seg = (try await get(url("/MediaSegments/\(encodeSegment(id))", [("includeSegmentTypes", "Intro")]))["Items"]?.msArray ?? [])
            .map { ($0["Type"]?.text ?? "", $0["StartTicks"]?.msInt64 ?? 0, $0["EndTicks"]?.msInt64 ?? 0) }
            .first { $0.0 == "Intro" && $0.2 > $0.1 }
        return seg.map { $0.1 / 10_000...$0.2 / 10_000 }
    }

    func item(_ id: String) async throws -> JellyfinItem {
        guard let i = JellyfinItem(try await get(url("\(user)/Items/\(encodeSegment(id))"))) else { throw SourceError(.notFound, "Not on the server any more") }
        return i
    }

    public func movieDetail(id: String) async throws -> MovieDetail {
        let m = try await item(id)
        return MovieDetail(movie: movie(m, nil), backdrop: backdrop(m), plot: m.overview, genre: Self.text(m.genres),
                           director: Self.text(m.people.filter { $0.type == "Director" }.map(\.name)),
                           cast: Self.text(m.people.filter { $0.type == "Actor" }.prefix(6).map(\.name)), durationSecs: m.secs, height: m.height)
    }

    public func seriesDetail(id: String) async throws -> SeriesDetail {
        let s = try await item(id)
        let eps = JellyfinItems(try await get(url("/Shows/\(encodeSegment(id))/Episodes", [("UserId", userId), ("Fields", "Overview")]))).items
            .filter { $0.location != "Virtual" } // listed as missing, no file
            .map { e in Episode(remoteId: e.id, season: e.season ?? 0, number: e.number ?? 0, title: e.name, plot: e.overview,
                                thumb: image(e, 400), durationSecs: e.secs, streamUrl: stream(e.id)) }
        return SeriesDetail(series: series(s, nil), backdrop: backdrop(s), plot: s.overview, genre: Self.text(s.genres), episodes: eps)
    }
}
