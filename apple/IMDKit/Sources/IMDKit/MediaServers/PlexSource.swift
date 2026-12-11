import Foundation

// Port of data/source/Plex.kt: plex.tv sign-in by link code, server discovery, and a Plex server's libraries as VOD.

// MARK: - plex.tv and server JSON (only the fields the app reads)

/// A plex.tv link code: show `code` (the user types it at plex.tv/link), poll `id` until it carries a token.
public struct PlexPin: Equatable, Sendable {
    public var id: Int64, code: String, authToken: String?
    public init(id: Int64, code: String, authToken: String? = nil) { self.id = id; self.code = code; self.authToken = authToken }
    init?(_ j: JSONValue) {
        guard let id = j["id"]?.msInt64 else { return nil }
        self.init(id: id, code: j["code"]?.text ?? "", authToken: j["authToken"]?.text)
    }
}

/// One address of a Plex server as plex.tv lists it.
public struct PlexConnection: Equatable, Sendable {
    public var uri: String, local: Bool, relay: Bool, `protocol`: String
    public init(uri: String, local: Bool = false, relay: Bool = false, protocol: String = "") {
        self.uri = uri; self.local = local; self.relay = relay; self.protocol = `protocol`
    }
    init?(_ j: JSONValue) {
        guard let uri = j["uri"]?.text else { return nil }
        self.init(uri: uri, local: j["local"]?.msBool ?? false, relay: j["relay"]?.msBool ?? false, protocol: j["protocol"]?.text ?? "")
    }
}

/// A server the account can use, with the token for it (a shared server has its own) and its addresses, best first.
public struct PlexServer: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { clientId }
    public var name: String, clientId: String, token: String, uris: [String]
    public init(name: String, clientId: String, token: String, uris: [String]) {
        self.name = name; self.clientId = clientId; self.token = token; self.uris = uris
    }
}

/// Addresses in the order to try: direct before relay, local before remote, https before http.
public func plexOrderedUris(_ c: [PlexConnection]) -> [String] {
    func rank(_ x: PlexConnection) -> (Int, Int, Int) { (x.relay ? 1 : 0, x.local ? 0 : 1, x.protocol == "https" ? 0 : 1) }
    return c.enumerated().sorted { a, b in
        let ra = rank(a.element), rb = rank(b.element)
        return ra != rb ? ra < rb : a.offset < b.offset // stable, as Kotlin's sortedWith
    }.map { trimmedBase($0.element.uri) }
}

struct PlexDir: Sendable { var key: String, type: String, title: String }
/// A Plex marker (`type` "intro" / "credits") or file chapter (`tag` = its name); offsets in ms.
struct PlexSpan: Sendable { var name: String, start: Int64, end: Int64 }
struct PlexStream: Sendable { var streamType: Int, key: String?, codec: String, languageCode: String?, displayTitle: String? }
struct PlexItem: Sendable {
    var ratingKey: String, title: String, year: Int?, rating: Double?, audienceRating: Double?, addedAt: Int64?
    var thumb: String?, art: String?, summary: String?, duration: Int64?, parentIndex: Int?, index: Int?
    var type: String, viewOffset: Int64?, lastViewedAt: Int64?, grandparentRatingKey: String?
    var height: Int?, partKey: String?, streams: [PlexStream]
    var genres: [String], directors: [String], roles: [String]
    var markers: [PlexSpan], chapters: [PlexSpan]

    init?(_ j: JSONValue) {
        guard let key = j["ratingKey"]?.text else { return nil }
        func tags(_ k: String) -> [String] { (j[k]?.msArray ?? []).compactMap { $0["tag"]?.text } }
        ratingKey = key; title = j["title"]?.text ?? ""; year = j["year"]?.int; rating = j["rating"]?.double
        audienceRating = j["audienceRating"]?.double; addedAt = j["addedAt"]?.msInt64; thumb = j["thumb"]?.text; art = j["art"]?.text
        summary = j["summary"]?.text; duration = j["duration"]?.msInt64; parentIndex = j["parentIndex"]?.int; index = j["index"]?.int
        type = j["type"]?.text ?? ""; viewOffset = j["viewOffset"]?.msInt64; lastViewedAt = j["lastViewedAt"]?.msInt64
        grandparentRatingKey = j["grandparentRatingKey"]?.text
        let media = j["Media"]?.msArray.first
        height = media?["height"]?.int
        let part = media?["Part"]?.msArray.first { $0["key"]?.text != nil }
        partKey = part?["key"]?.text
        streams = (part?["Stream"]?.msArray ?? []).map { s in
            PlexStream(streamType: s["streamType"]?.int ?? 0, key: s["key"]?.text, codec: s["codec"]?.text ?? "",
                       languageCode: s["languageCode"]?.text, displayTitle: s["displayTitle"]?.text)
        }
        genres = tags("Genre"); directors = tags("Director"); roles = tags("Role")
        func spans(_ k: String, _ name: String) -> [PlexSpan] {
            (j[k]?.msArray ?? []).map { PlexSpan(name: $0[name]?.text ?? "", start: $0["startTimeOffset"]?.msInt64 ?? 0, end: $0["endTimeOffset"]?.msInt64 ?? 0) }
        }
        markers = spans("Marker", "type"); chapters = spans("Chapter", "tag")
    }
}
struct PlexContainer: Sendable {
    var totalSize: Int?, items: [PlexItem], dirs: [PlexDir]
    init(_ j: JSONValue) {
        let c = j["MediaContainer"] ?? .object([:])
        totalSize = c["totalSize"]?.int
        items = (c["Metadata"]?.msArray ?? []).compactMap(PlexItem.init)
        dirs = (c["Directory"]?.msArray ?? []).compactMap { d in
            d["key"]?.text.map { PlexDir(key: $0, type: d["type"]?.text ?? "", title: d["title"]?.text ?? "") }
        }
    }
}

/// The chapter that is the title sequence (#71). A file with both can call its cold open "Intro", so "Opening Credits" wins.
/// Over 3 minutes it isn't one.
func plexChapterIntro(_ chapters: [PlexSpan]) -> ClosedRange<Int64>? {
    func whole(_ s: String, _ re: String) -> Bool {
        s.range(of: "^(\(re))$", options: [.regularExpression, .caseInsensitive]) != nil
    }
    let c = chapters.filter { (5_000...180_000).contains($0.end - $0.start) }
    let hit = c.first { whole($0.name.trimmingCharacters(in: .whitespacesAndNewlines), "(opening|main) (credits|titles?)|title sequence") }
        ?? c.first { whole($0.name.trimmingCharacters(in: .whitespacesAndNewlines), "intro(duction)?|opening|op( ?\\d+)?") }
    return hit.map { $0.start...$0.end }
}

// MARK: - Sign-in

/// plex.tv sign-in by link code (plex.tv/link): no password ever goes through the app.
/// `clientId` is this install's stable id (X-Plex-Client-Identifier); keep the same one for `PlexSource`.
public struct PlexAuth: Sendable {
    /// Where the user enters the code (worth showing as a QR code too).
    public static let linkPage = "https://plex.tv/link"
    let http: HTTP
    public let clientId: String
    public let product: String
    /// plex.tv's address (tests point it elsewhere).
    let tv: String

    public init(clientId: String, product: String = "House TV", http: HTTP = HTTP()) {
        self.init(clientId: clientId, product: product, http: http, plexTV: "https://plex.tv")
    }
    init(clientId: String, product: String, http: HTTP, plexTV: String) {
        self.http = http; self.clientId = clientId; self.product = product; self.tv = plexTV
    }

    func headers(_ token: String? = nil) -> [(String, String)] {
        var h = [("Accept", "application/json"), ("X-Plex-Client-Identifier", clientId), ("X-Plex-Product", product)]
        if let token { h.append(("X-Plex-Token", token)) }
        return h
    }

    func call(_ url: String, method: String = "GET", token: String? = nil) async throws -> JSONValue {
        let (data, code, _) = try await http.mediaServerSend(url, method: method, headers: headers(token))
        guard (200..<300).contains(code) else { throw MediaServerError(.plex, code: code, path: pathOf(url)) }
        return try mediaServerJSON(data)
    }

    public func createPin() async throws -> PlexPin {
        guard let p = PlexPin(try await call("\(tv)/api/v2/pins?strong=false", method: "POST")) else {
            throw SourceError(.badResponse, "plex.tv sent no link code")
        }
        return p
    }

    /// The account token once the code was entered at plex.tv/link; nil while waiting. Throws `MediaServerError` 404 when the code expired.
    public func pollPin(_ id: Int64) async throws -> String? { PlexPin(try await call("\(tv)/api/v2/pins/\(id)"))?.authToken }

    /// The whole link-code sign-in: shows each code through `onCode` (a new one when one expires, ~15 min) and polls
    /// until the user enters it. Returns the account token. Cancel the task to stop.
    public func linkAccount(pollEvery: Duration = .seconds(2), onCode: @Sendable (PlexPin) async -> Void) async throws -> String {
        while true {
            let pin = try await createPin()
            await onCode(pin)
            do {
                while true {
                    try await Task.sleep(for: pollEvery)
                    if let t = try await pollPin(pin.id) { return t }
                }
            } catch let e as MediaServerError where e.isExpired { continue }
        }
    }

    /// The account's servers (owned and shared), each with its own token and addresses best first.
    public func servers(accountToken: String) async throws -> [PlexServer] {
        try await call("\(tv)/api/v2/resources?includeHttps=1&includeRelay=1", token: accountToken).msArray.compactMap { r in
            guard (r["provides"]?.text ?? "").split(separator: ",").contains("server"),
                  let name = r["name"]?.text, let cid = r["clientIdentifier"]?.text else { return nil }
            return PlexServer(name: name, clientId: cid, token: r["accessToken"]?.text ?? accountToken,
                              uris: plexOrderedUris((r["connections"]?.msArray ?? []).compactMap(PlexConnection.init)))
        }
    }

    /// The first address that answers (a shared server's local address is someone else's network); nil if none does.
    public func reachable(_ s: PlexServer, timeout: TimeInterval = 4) async -> String? {
        for uri in s.uris {
            if let (_, code, _) = try? await http.mediaServerSend("\(uri)/identity", headers: headers(s.token), timeout: timeout),
               (200..<300).contains(code) { return uri }
        }
        return nil
    }

    /// Movie and show libraries, for the which-libraries choice (skip set = unticked ids).
    public func libraries(base: String, token: String) async throws -> [MediaServerLibrary] {
        PlexContainer(try await call("\(trimmedBase(base))/library/sections", token: token)).dirs.compactMap { d in
            switch d.type {
            case "movie": return MediaServerLibrary(id: d.key, title: d.title, kind: .movie)
            case "show": return MediaServerLibrary(id: d.key, title: d.title, kind: .series)
            default: return nil
            }
        }
    }
}

// MARK: - Source

/// A Plex server's Movies and TV Shows libraries as a playlist's VOD (no live). `token` is the server's own token; saved
/// links carry PASS_TOKEN instead and the player / image loader put it back (`withLogin` with password = token).
public actor PlexSource: PlaylistSource {
    public static let page = 2000
    /// A 2000-show page passed a 60 s timeout on a busy shared server: shows go 500 a page.
    public static let showPage = 500

    let base: String, token: String, clientId: String, skip: Set<String>, http: HTTP
    var sectionCache: [PlexDir]?
    /// Up to 3 requests in flight across all libraries.
    let inFlight = MediaServerGate(3)

    public init(baseUrl: String, token: String, clientId: String, skip: Set<String>, http: HTTP = HTTP()) {
        self.base = trimmedBase(baseUrl); self.token = token; self.clientId = clientId; self.skip = skip; self.http = http
    }

    nonisolated func url(_ path: String, _ q: [(String, String)] = []) -> String { mediaServerURL(base, path, q) }
    nonisolated var headers: [(String, String)] { [("Accept", "application/json"), ("X-Plex-Token", token), ("X-Plex-Client-Identifier", clientId)] }

    nonisolated func get(_ u: String) async throws -> PlexContainer {
        let (data, code, _) = try await http.mediaServerSend(u, headers: headers)
        guard (200..<300).contains(code) else { throw MediaServerError(.plex, code: code, path: pathOf(u)) }
        return PlexContainer(try mediaServerJSON(data))
    }

    func sections(_ type: String) async throws -> [PlexDir] {
        let all: [PlexDir]
        if let sectionCache { all = sectionCache } else { all = try await get(url("/library/sections")).dirs; sectionCache = all }
        return all.filter { $0.type == type && !skip.contains($0.key) }
    }

    /// Library `key`'s items (only those updated since `since`, epoch ms, when given) and how many it holds: the first page
    /// gives the count, the rest are fetched a few at a time and kept in order.
    func all(_ key: String, page: Int, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<PlexItem> {
        let filter = since.map { [("updatedAt>>", "\($0 / 1000)")] } ?? []
        let path = "/library/sections/\(encodeSegment(key))/all"
        let at: @Sendable (Int, Int, [(String, String)]) async throws -> PlexContainer = { [self] start, size, q in
            try await inFlight.run {
                try await self.get(self.url(path, q + [("X-Plex-Container-Start", "\(start)"), ("X-Plex-Container-Size", "\(size)"),
                    ("excludeFields", "summary"), ("includeGuids", "0"),
                    ("excludeElements", "Genre,Country,Director,Writer,Role,Collection,Label,Image,UltraBlurColors")]))
            }
        }
        let first = try await at(0, page, filter)
        let total = since == nil ? first.totalSize ?? 0 : try await at(0, 0, []).totalSize ?? 0
        let step = first.items.count // not page: a server may send fewer per page
        fetched(step, first.totalSize)
        var items = first.items
        let starts = step == 0 ? [] : Array(stride(from: step, to: first.totalSize ?? 0, by: step))
        if !starts.isEmpty {
            var pages = [[PlexItem]](repeating: [], count: starts.count)
            var done = step
            try await withThrowingTaskGroup(of: (Int, [PlexItem]).self) { g in
                for (i, s) in starts.enumerated() { g.addTask { (i, try await at(s, page, filter).items) } }
                for try await (i, got) in g { pages[i] = got; done += got.count; fetched(done, first.totalSize) }
            }
            items += pages.joined()
        }
        return LibraryPage(items: items, total: total, changesOnly: since != nil)
    }

    nonisolated public func stream(_ partKey: String) -> String { url(partKey, [("X-Plex-Token", PASS_TOKEN)]) }
    nonisolated func image(_ path: String?, _ w: Int, _ h: Int) -> String? {
        path.map { url("/photo/:/transcode", [("width", "\(w)"), ("height", "\(h)"), ("minSize", "1"), ("upscale", "1"), ("url", $0), ("X-Plex-Token", PASS_TOKEN)]) }
    }
    nonisolated func movie(_ m: PlexItem, _ cat: String?) -> Movie {
        Movie(remoteId: m.ratingKey, categoryRemoteId: cat, name: m.title, poster: image(m.thumb, 300, 450), year: m.year,
              rating: m.audienceRating ?? m.rating, streamUrl: m.partKey.map(stream), added: m.addedAt.map { $0 * 1000 })
    }
    nonisolated func series(_ m: PlexItem, _ cat: String?) -> Series {
        Series(remoteId: m.ratingKey, categoryRemoteId: cat, name: m.title, poster: image(m.thumb, 300, 450), year: m.year,
               rating: m.audienceRating ?? m.rating, added: m.addedAt.map { $0 * 1000 })
    }

    public func liveCategories() async throws -> [Category] { [] }
    public func liveChannels() async throws -> [Channel] { [] }
    public nonisolated func epgUrls() -> [String] { [] }
    public func vodCategories() async throws -> [Category] { try await sections("movie").map { Category(remoteId: $0.key, name: $0.title, kind: .movie) } }
    public func seriesCategories() async throws -> [Category] { try await sections("show").map { Category(remoteId: $0.key, name: $0.title, kind: .series) } }

    func each<T: Sendable>(_ type: String, _ load: @escaping @Sendable (String) async throws -> [T]) async throws -> [T] {
        let libs = try await sections(type)
        return try await withThrowingTaskGroup(of: (Int, [T]).self) { g in
            for (i, s) in libs.enumerated() { g.addTask { (i, try await load(s.key)) } }
            var out = [[T]](repeating: [], count: libs.count)
            for try await (i, got) in g { out[i] = got }
            return Array(out.joined())
        }
    }
    public func movies() async throws -> [Movie] { try await each("movie") { try await self.moviesIn(category: $0, since: nil) { _, _ in }?.items ?? [] } }
    public func series() async throws -> [Series] { try await each("show") { try await self.seriesIn(category: $0, since: nil) { _, _ in }?.items ?? [] } }

    public func moviesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Movie>? {
        let p = try await all(category, page: Self.page, since: since, fetched: fetched)
        return LibraryPage(items: p.items.map { movie($0, category) }, total: p.total, changesOnly: p.changesOnly)
    }
    public func seriesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Series>? {
        let p = try await all(category, page: Self.showPage, since: since, fetched: fetched)
        return LibraryPage(items: p.items.map { series($0, category) }, total: p.total, changesOnly: p.changesOnly)
    }

    /// On Deck: part-watched movies and episodes (next-up episodes with no position are left out).
    public func resumePoints() async throws -> [ResumePoint] {
        try await get(url("/library/onDeck")).items.compactMap { m in
            guard let off = m.viewOffset else { return nil }
            let at = (m.lastViewedAt ?? 0) * 1000
            switch m.type {
            case "movie": return ResumePoint(kind: .movie, remoteId: m.ratingKey, episode: "", positionMs: off, durationMs: m.duration ?? 0, at: at)
            case "episode": return m.grandparentRatingKey.map { ResumePoint(kind: .series, remoteId: $0, episode: m.ratingKey, positionMs: off, durationMs: m.duration ?? 0, at: at) }
            default: return nil
            }
        }
    }

    /// The calls Plex clients use: scrobble / unscrobble mark (un)watched, progress saves a position ("stopped" = not playing now).
    public func reportProgress(_ p: ProgressReport) async throws {
        let key = p.episode.isEmpty ? p.remoteId : p.episode
        let lib = ("identifier", "com.plexapp.plugins.library")
        let u: String
        if p.watched { u = url("/:/scrobble", [("key", key), lib]) }
        else if p.positionMs > 0 { u = url("/:/progress", [("key", key), lib, ("time", "\(p.positionMs)"), ("state", "stopped")]) }
        else { u = url("/:/unscrobble", [("key", key), lib]) }
        let (_, code, _) = try await http.mediaServerSend(u, headers: [("X-Plex-Token", token), ("X-Plex-Client-Identifier", clientId)])
        guard (200..<300).contains(code) else { throw MediaServerError(.plex, code: code, path: pathOf(u)) }
    }

    /// Plex lists a sidecar .srt/.ass/.vtt as a subtitle stream (type 3) with its own key; embedded ones have none.
    public func subtitles(id: String) async throws -> [SideSubtitle] {
        (try await get(url("/library/metadata/\(encodeSegment(id))")).items.first?.streams ?? []).compactMap { st in
            guard st.streamType == 3, let key = st.key else { return nil }
            let mime: String
            switch st.codec.lowercased() {
            case "srt": mime = "application/x-subrip"
            case "ass", "ssa": mime = "text/x-ssa"
            case "vtt", "webvtt": mime = "text/vtt"
            default: return nil
            }
            // encoding: Plex re-encodes the file to UTF-8 (a cp1255 .srt otherwise shows as boxes).
            return SideSubtitle(url: url(key, [("encoding", "utf-8"), ("X-Plex-Token", PASS_TOKEN)]), mime: mime, language: st.languageCode, label: st.displayTitle)
        }
    }

    /// Plex's own intro marker, else the file's chapter named as one (a shared server often has no markers) (#71).
    public func intro(id: String) async throws -> ClosedRange<Int64>? {
        guard let item = try await get(url("/library/metadata/\(encodeSegment(id))", [("includeMarkers", "1"), ("includeChapters", "1")])).items.first else { return nil }
        NSLog("IMDKit: Plex markers: %@, chapters: %@", "\(item.markers.map(\.name))", "\(item.chapters.map(\.name))")
        if let m = item.markers.first(where: { $0.name == "intro" && $0.end > $0.start }) { return m.start...m.end }
        return plexChapterIntro(item.chapters)
    }

    func one(_ id: String, _ suffix: String = "") async throws -> PlexItem {
        guard let m = try await get(url("/library/metadata/\(encodeSegment(id))\(suffix)")).items.first else { throw SourceError(.notFound, "Not on the server any more") }
        return m
    }
    static func text(_ l: [String]) -> String? { l.isEmpty ? nil : l.joined(separator: ", ") }

    public func movieDetail(id: String) async throws -> MovieDetail {
        let m = try await one(id)
        return MovieDetail(movie: movie(m, nil), backdrop: image(m.art, 1280, 720), plot: m.summary, genre: Self.text(m.genres),
                           director: Self.text(m.directors), cast: Self.text(Array(m.roles.prefix(6))),
                           durationSecs: m.duration.map { Int($0 / 1000) }, height: m.height)
    }

    public func seriesDetail(id: String) async throws -> SeriesDetail {
        let s = try await one(id)
        let eps = try await get(url("/library/metadata/\(encodeSegment(id))/allLeaves")).items.compactMap { e -> Episode? in
            guard let part = e.partKey else { return nil }
            return Episode(remoteId: e.ratingKey, season: e.parentIndex ?? 0, number: e.index ?? 0, title: e.title, plot: e.summary,
                           thumb: image(e.thumb, 400, 225), durationSecs: e.duration.map { Int($0 / 1000) }, streamUrl: stream(part))
        }
        return SeriesDetail(series: series(s, nil), backdrop: image(s.art, 1280, 720), plot: s.summary, genre: Self.text(s.genres), episodes: eps)
    }
}
