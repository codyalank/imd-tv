import Foundation

// Stremio add-ons as a VOD source: port of data/source/Stremio.kt, including the House TV fork's
// "add-ons by manifest link, no account" mode (AIOStreams etc.) and the 429 retry for catalog pages.

/// `code` is the API's error code (3 = wrong password) or the HTTP status; `text` its message.
public struct StremioError: LocalizedError, Equatable, Sendable {
    public var code: Int
    public var text: String
    public init(code: Int, text: String) { self.code = code; self.text = text }
    public var message: String { code == 3 ? "Wrong email or password" : "Stremio: \(code) \(text)" }
    public var errorDescription: String? { message }
}

/// Saved instead of a stream link: the stream is looked up when it plays (add-ons answer per title). "stremio:movie/tt123".
public let STREMIO_PLAY = "stremio:"

/// Saved in place of an account key: add-ons added by their addresses (#42, for Nuvio users), newline-joined after this
/// prefix (Android 1.1.0's form; they may hold keys of their own). The add-on playlist's address is `STREMIO_ADDONS_URL`.
public let STREMIO_ADDONS = "addons:"
/// The add-on playlist's address (its add-ons are kept with the sign-ins): one such playlist, more add-ons join it.
public let STREMIO_ADDONS_URL = "stremio:addons"
/// Stremio's own title catalog: with stream add-ons only there would be nothing to list.
public let CINEMETA = "https://v3-cinemeta.strem.io/manifest.json"

/// A "key" that is really a list of add-on manifest links (no account): Android's `addons:` form, or House TV's older
/// raw link list (pasted in the email box), which boxes synced before 1.1.0 still hold.
public func isStremioAddonList(_ key: String) -> Bool {
    let t = key.drop(while: { $0.isWhitespace })
    return t.hasPrefix(STREMIO_ADDONS) || t.hasPrefix("http://") || t.hasPrefix("https://")
}

/// The manifest links in `list` (one per line or space; `addons:` prefix or not).
public func stremioAddonUrls(_ list: String) -> [String] {
    var t = Substring(list.trimmingCharacters(in: .whitespacesAndNewlines))
    if t.hasPrefix(STREMIO_ADDONS) { t = t.dropFirst(STREMIO_ADDONS.count) }
    return t.split(whereSeparator: { $0.isWhitespace }).map { u in
        u.hasPrefix("stremio://") ? "https://" + u.dropFirst("stremio://".count) : String(u)
    }.filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
}

/// The key for add-ons at `urls`, as Android saves it (#42).
public func stremioAddonsKey(_ urls: [String]) -> String { STREMIO_ADDONS + urls.joined(separator: "\n") }

/// `key` with one more add-on (Android's playlist page row "Add another add-on"): a legacy raw list becomes the new form.
public func stremioAddonsKey(_ key: String, adding url: String) -> String {
    var urls = stremioAddonUrls(key)
    if !urls.contains(url) { urls.append(url) }
    return stremioAddonsKey(urls)
}

/// "stremio://host/…/manifest.json", a host or a configure page → its manifest's address; nil if it can't be one (#42).
public func stremioAddonManifest(_ typed: String) -> String? {
    var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.hasPrefix("stremio://") { t = "https://" + t.dropFirst("stremio://".count) }
    if !t.hasPrefix("http://") && !t.hasPrefix("https://") { t = "https://" + t }
    var base = String(t.prefix { $0 != "#" })
    while base.hasSuffix("/") { base.removeLast() }
    if base.hasSuffix("/configure") { base.removeLast("/configure".count) }
    let u = base.prefix { $0 != "?" }.hasSuffix("/manifest.json") ? base : base + "/manifest.json"
    guard !u.contains(" "), let c = URLComponents(string: u), !(c.host ?? "").isEmpty else { return nil }
    return u
}

// MARK: - JSON helpers

extension JSONValue {
    fileprivate var stremioItems: [JSONValue] { array ?? [] }
    fileprivate func stremioArr(_ k: String) -> [JSONValue] { self[k]?.array ?? [] }
    /// Primitive content untrimmed except surrounding whitespace (Kotlin contentOrNull); nil for null/containers.
    fileprivate func s(_ k: String) -> String? { self[k]?.text }
    fileprivate var int64: Int64? {
        if case .number(let n) = self { return Int64(n) }
        return text.flatMap { Int64($0) ?? Double($0).map { Int64($0) } }
    }
    fileprivate var isTrue: Bool { text == "true" }
}

/// Compact JSON text for request bodies.
fileprivate func stremioJSON(_ v: JSONValue) -> String {
    switch v {
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
    case .string(let s):
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out += u.value < 0x20 ? String(format: "\\u%04x", u.value) : String(u)
            }
        }
        return out + "\""
    case .array(let a): return "[" + a.map(stremioJSON).joined(separator: ",") + "]"
    case .object(let o): return "{" + o.map { stremioJSON(.string($0.key)) + ":" + stremioJSON($0.value) }.joined(separator: ",") + "}"
    }
}

fileprivate func stremioIso(_ ms: Int64) -> String {
    let f = ISO8601DateFormatter()
    if ms % 1000 != 0 { f.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
}

fileprivate func stremioParseIso(_ s: String) -> Int64? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
}

/// GET/POST `r`, JSON back; a non-2xx answer is `StremioError(code: status)`.
fileprivate func stremioFetch(_ session: URLSession, _ r: URLRequest) async throws -> JSONValue {
    let (data, resp) = try await session.data(for: r)
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else { throw StremioError(code: code, text: "HTTP \(code) \(r.url?.path ?? "")") }
    do { return try JSONDecoder().decode(JSONValue.self, from: data) }
    catch { throw StremioError(code: 0, text: "not JSON from \(r.url?.path ?? "")") }
}

fileprivate func stremioGet(_ url: String) throws -> URLRequest {
    guard let u = URL(string: url) else { throw StremioError(code: 0, text: "bad address \(url)") }
    var r = URLRequest(url: u, timeoutInterval: 60)
    r.setValue("application/json", forHTTPHeaderField: "Accept")
    return r
}

// MARK: - Account / add-on list

public struct StremioLink: Equatable, Sendable { public var code: String, url: String }

public struct StremioCatalog: Equatable, Sendable {
    public var key: String, type: String, id: String, name: String, kind: Kind
}

/// One add-on: where it lives, what it lists and whether it answers streams / details for a type and id.
public struct StremioAddon: Equatable, Sendable {
    struct Resource: Equatable, Sendable { var name: String, types: Set<String>?, prefixes: [String]? }
    public var base: String, id: String, name: String, catalogs: [StremioCatalog]
    var resources: [Resource]

    /// Answers `resource` ("stream", "meta") for `type` and `id` (its idPrefixes, when it lists any).
    public func serves(_ resource: String, type: String, id: String) -> Bool {
        resources.contains { r in
            r.name == resource && (r.types == nil || r.types!.contains(type)) && (r.prefixes == nil || r.prefixes!.contains { id.hasPrefix($0) })
        }
    }

    public static func of(transportUrl: String, manifest m: JSONValue) -> StremioAddon {
        func strings(_ a: [JSONValue]) -> [String] { a.compactMap { $0.array == nil && $0.object == nil ? $0.text : nil } }
        let types = Set(strings(m.stremioArr("types")))
        let pre = strings(m.stremioArr("idPrefixes"))
        let prefixes: [String]? = pre.isEmpty ? nil : pre
        // A resource is "stream", or {name, types, idPrefixes} narrowing the manifest's own.
        let res: [Resource] = m.stremioArr("resources").compactMap { r in
            if case .string(let n) = r { return Resource(name: n, types: types, prefixes: prefixes) }
            guard let n = r.s("name") else { return nil }
            let t = Set(strings(r.stremioArr("types"))), p = strings(r.stremioArr("idPrefixes"))
            return Resource(name: n, types: t.isEmpty ? types : t, prefixes: p.isEmpty ? prefixes : p)
        }
        let id = m.s("id") ?? ""
        let cats: [StremioCatalog] = m.stremioArr("catalogs").compactMap { c in
            let kind: Kind
            switch c.s("type") { case "movie": kind = .movie; case "series": kind = .series; default: return nil }
            let required = c.stremioArr("extra").contains { $0["isRequired"]?.isTrue == true } || !c.stremioArr("extraRequired").isEmpty
            guard !required, let cid = c.s("id"), let type = c.s("type") else { return nil }
            return StremioCatalog(key: "\(id)/\(type)/\(cid)", type: type, id: cid, name: c.s("name") ?? cid, kind: kind)
        }
        var base = transportUrl.hasSuffix("/manifest.json") ? String(transportUrl.dropLast("/manifest.json".count)) : transportUrl
        while base.hasSuffix("/") { base.removeLast() }
        return StremioAddon(base: base, id: id, name: m.s("name") ?? id, catalogs: cats, resources: res)
    }
}

/// Sign-in (link code or email + password) and the account's add-ons, library and progress.
/// With an add-on list instead of an auth key (`isStremioAddonList`), there is no account: add-ons come from their manifests.
public struct StremioAuth: Sendable {
    public let session: URLSession
    public let api: String
    public let link: String

    public init(session: URLSession = .shared, api: String = "https://api.strem.io", link: String = "https://link.stremio.com") {
        self.session = session; self.api = api; self.link = link
    }

    /// The result object, or throws the API's error.
    private func call(_ r: URLRequest) async throws -> JSONValue {
        let e = try await stremioFetch(session, r)
        if let err = e["error"], err.object != nil { throw StremioError(code: err["code"]?.int ?? 0, text: err.s("message") ?? "") }
        return e["result"] ?? e
    }

    private func post(_ path: String, _ kv: [String: JSONValue]) throws -> URLRequest {
        var r = try stremioGet("\(api)/api/\(path)")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(stremioJSON(.object(kv)).utf8)
        return r
    }

    /// A code to enter (or a QR to scan) at `StremioLink.url`.
    public func createLink() async throws -> StremioLink {
        let r = try await call(try stremioGet("\(link)/api/v2/create?type=Create"))
        return StremioLink(code: r.s("code") ?? "", url: r.s("link") ?? "")
    }

    /// The account's key once `code` was approved; nil while waiting (any error means "not yet").
    public func readLink(code: String) async -> String? {
        guard let r = try? stremioGet("\(link)/api/v2/read?type=Read&code=\(encodeQuery(code))") else { return nil }
        return (try? await call(r))?.s("authKey")
    }

    public func withPassword(email: String, password: String) async throws -> String {
        let r = try await call(try post("login", ["type": .string("Login"), "email": .string(email), "password": .string(password), "facebook": .bool(false)]))
        guard let key = r.s("authKey") else { throw StremioError(code: 0, text: "no authKey") }
        return key
    }

    /// One add-on, from its manifest's address (#42).
    public func addon(_ url: String) async throws -> StremioAddon {
        let a = StremioAddon.of(transportUrl: url, manifest: try await call(try stremioGet(url)))
        if a.id.isEmpty { throw StremioError(code: 0, text: "not an add-on") }
        return a
    }

    /// Add-ons by address, no Stremio account (#42). `list` holds manifest links (AIOStreams, Nuvio's…), `addons:` form or
    /// one per line or space. Fetched together, kept in order; one that doesn't answer is left out (as Android), and
    /// only none answering is an error.
    public func addonsAt(_ list: String) async throws -> [StremioAddon] {
        let urls = stremioAddonUrls(list).map { u -> String in
            if u.hasSuffix("/manifest.json") { return u }
            var t = u; while t.hasSuffix("/") { t.removeLast() }; return t + "/manifest.json"
        }
        var got = [Result<StremioAddon, Error>?](repeating: nil, count: urls.count)
        await withTaskGroup(of: (Int, Result<StremioAddon, Error>).self) { g in
            for (i, u) in urls.enumerated() { g.addTask { do { return (i, .success(try await self.addon(u))) } catch { return (i, .failure(error)) } } }
            for await (i, r) in g { got[i] = r }
        }
        var out: [StremioAddon] = [], firstError: Error?
        for (i, r) in got.enumerated() {
            switch r {
            case .success(let a)?: out.append(a)
            case .failure(let e)?:
                // Only the host: the rest of the address can hold the add-on's keys.
                NSLog("IMDKit: Stremio add-on not loaded: %@ %@", URLComponents(string: urls[i])?.host ?? "?", "\(e)")
                if firstError == nil { firstError = e }
            case nil: break
            }
        }
        if out.isEmpty { throw firstError ?? StremioError(code: 0, text: "no add-on answered") }
        return out
    }

    /// The add-ons installed on the account, in its order (or, for an add-on list, those add-ons).
    public func addons(_ authKey: String) async throws -> [StremioAddon] {
        if isStremioAddonList(authKey) { return try await addonsAt(authKey) }
        let r = try await call(try post("addonCollectionGet", ["type": .string("AddonCollectionGet"), "authKey": .string(authKey), "update": .bool(true)]))
        return r.stremioArr("addons").compactMap { a in
            guard let url = a.s("transportUrl"), let m = a["manifest"], m != .null else { return nil }
            return .of(transportUrl: url, manifest: m)
        }
    }

    /// The account's Continue watching, from its library (Stremio's rule: a position, and still in the library or temp).
    /// A series' position is on its last video ("tt…:season:episode").
    public func continueWatching(_ authKey: String) async throws -> [ResumePoint] {
        if isStremioAddonList(authKey) { return [] }
        let r = try await call(try post("datastoreGet", ["type": .string("DatastoreGet"), "authKey": .string(authKey), "collection": .string("libraryItem"),
                                                         "ids": .array([]), "all": .bool(true)]))
        return r.stremioItems.compactMap { o in
            guard o.object != nil, let st = o["state"], st.object != nil else { return nil }
            let off = st["timeOffset"]?.int64 ?? 0
            let removed = o["removed"]?.isTrue == true
            if off <= 0 || (removed && o["temp"]?.isTrue != true) { return nil }
            guard let id = o.s("_id") else { return nil }
            let at = st.s("lastWatched").flatMap(stremioParseIso) ?? 0
            let dur = st["duration"]?.int64 ?? 0
            switch o.s("type") {
            case "movie": return ResumePoint(kind: .movie, remoteId: id, episode: "", positionMs: off, durationMs: dur, at: at)
            case "series": return st.s("video_id").map { ResumePoint(kind: .series, remoteId: id, episode: $0, positionMs: off, durationMs: dur, at: at) }
            default: return nil
            }
        }
    }

    /// Saves where `p` was left in the account's library, as Stremio's apps do: the existing item with its state updated,
    /// or a new temp item (watched, not added to the library) with every field Stremio's apps expect.
    public func saveProgress(_ authKey: String, _ p: ProgressReport, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) async throws {
        if isStremioAddonList(authKey) { return } // no account: progress stays on this TV only
        let got = try await call(try post("datastoreGet", ["type": .string("DatastoreGet"), "authKey": .string(authKey), "collection": .string("libraryItem"),
                                                           "ids": .array([.string(p.remoteId)]), "all": .bool(false)]))
        let old = got.array?.first?.object
        let iso = stremioIso(now)
        let was = old?["state"]?.object
        func n(_ k: String) -> Int64 { was?[k]?.int64 ?? 0 }
        func num(_ v: Int64) -> JSONValue { .number(Double(v)) }
        var state = was ?? ["timeWatched": num(0), "overallTimeWatched": num(0), "watched": .null, "noNotif": .bool(false)]
        state["lastWatched"] = .string(iso)
        state["timeOffset"] = num(p.watched ? 0 : p.positionMs)
        state["duration"] = num(p.durationMs > 0 ? p.durationMs : n("duration"))
        state["video_id"] = .string(p.episode.isEmpty ? p.remoteId : p.episode)
        state["timesWatched"] = num(n("timesWatched") + (p.watched ? 1 : 0))
        state["flaggedWatched"] = num(p.watched ? 1 : (p.positionMs == 0 ? 0 : n("flaggedWatched")))
        var item = old ?? [
            "_id": .string(p.remoteId), "name": .string(p.title), "type": .string(p.kind == .movie ? "movie" : "series"),
            "poster": p.poster.map(JSONValue.string) ?? .null, "posterShape": .string("poster"),
            "removed": .bool(true), "temp": .bool(true), "_ctime": .string(iso),
            "behaviorHints": .object(["defaultVideoId": .null, "featuredVideoId": .null, "hasScheduledVideos": .bool(false)]),
        ]
        item["_mtime"] = .string(iso)
        item["state"] = .object(state)
        _ = try await call(try post("datastorePut", ["type": .string("DatastorePut"), "authKey": .string(authKey), "collection": .string("libraryItem"),
                                                     "changes": .array([.object(item)])]))
    }

    /// Movie and series catalogs as (key, "Catalog · Add-on", kind) for the catalog picker; ones needing a search or genre are left out.
    public func catalogs(_ addons: [StremioAddon]) -> [(key: String, name: String, kind: Kind)] {
        addons.flatMap { a in a.catalogs.map { (key: $0.key, name: "\($0.name) · \(a.name)", kind: $0.kind) } }
    }
}

// MARK: - Source

/// A Stremio account's (or add-on list's) add-ons as a playlist's VOD (no live): their movie and series catalogs (capped,
/// they are open-ended) as categories. Links are `STREMIO_PLAY` ids; `stream(_:)` asks the stream add-ons at play time
/// and takes the first direct link (torrent-only answers can't play).
public actor StremioSource: PlaylistSource {
    public static let max = 500
    let authKey: String
    let skip: Set<String>
    let auth: StremioAuth
    let retryDelayMs: UInt64
    private var addonCache: [StremioAddon]?

    /// `authKey`: the account key, or a list of add-on manifest links (House TV). `skip`: unticked catalog keys.
    /// `retryDelayMs`: first wait after an HTTP 429 (doubles, up to 10 s).
    public init(authKey: String, skip: Set<String> = [], auth: StremioAuth, retryDelayMs: UInt64 = 1_500) {
        self.authKey = authKey; self.skip = skip; self.auth = auth; self.retryDelayMs = retryDelayMs
    }

    public func addons() async throws -> [StremioAddon] {
        if let addonCache { return addonCache }
        let a = try await auth.addons(authKey)
        addonCache = a
        return a
    }

    private func catalogs(_ kind: Kind) async throws -> [(StremioAddon, StremioCatalog)] {
        try await addons().flatMap { a in a.catalogs.filter { $0.kind == kind && !skip.contains($0.key) }.map { (a, $0) } }
    }

    /// An add-on host may rate-limit catalog pages (AIOStreams: 429 per IP); wait and retry instead of losing the catalog.
    /// AIOStreams doesn't send 429 when it rate-limits: it answers 200 with a fake item whose id is
    /// `aiostreamserror.{"errorDescription":"Rate Limit Exceeded"}`. Taken as a 429; never stored as a title.
    static func isAddonError(_ j: JSONValue) -> Bool {
        (j.stremioArr("metas") + j.stremioArr("streams")).contains { ($0.s("id") ?? $0.s("url") ?? "").hasPrefix("aiostreamserror") }
    }

    private func get(_ url: String) async throws -> JSONValue {
        var wait = retryDelayMs
        for _ in 0..<8 {
            do {
                let j = try await stremioFetch(auth.session, try stremioGet(url))
                if Self.isAddonError(j) { throw StremioError(code: 429, text: "add-on rate limit (in-band error item)") }
                return j
            } catch let e as StremioError where e.code == 429 {
                try await Task.sleep(nanoseconds: wait * 1_000_000)
                wait = min(wait * 2, 10_000)
            }
        }
        let j = try await stremioFetch(auth.session, try stremioGet(url))
        if Self.isAddonError(j) { throw StremioError(code: 429, text: "add-on still rate-limiting after retries") }
        return j
    }

    /// Every page of a catalog, up to `max` titles (Cinemeta's Popular never ends).
    private func items(_ a: StremioAddon, _ c: StremioCatalog, _ fetched: (@Sendable (Int, Int?) -> Void)? = nil) async throws -> [JSONValue] {
        var out: [JSONValue] = []
        while out.count < Self.max {
            let page = try await get("\(a.base)/catalog/\(c.type)/\(c.id)" + (out.isEmpty ? "" : "/skip=\(out.count)") + ".json").stremioArr("metas")
            if page.isEmpty { break }
            out += page
            fetched?(min(out.count, Self.max), nil)
            if page.count < 10 { break } // a short page is the last
        }
        return Array(out.prefix(Self.max))
    }

    /// The same title in several catalogs is kept once, in the first (a title has one category).
    private func list<T: Sendable>(_ kind: Kind, _ make: @escaping @Sendable (JSONValue, String) -> T) async throws -> [T] {
        let cats = try await catalogs(kind)
        // At most 3 catalogs at a time: firing all of them at once (21 series catalogs on AIOStreams) tripped its
        // per-IP 429 limit hard enough that the retries ran out and nearly every series catalog was lost.
        let got = await withTaskGroup(of: (Int, [JSONValue]).self) { g -> [[JSONValue]] in
            var out = [[JSONValue]](repeating: [], count: cats.count)
            var next = 0
            func start(_ g: inout TaskGroup<(Int, [JSONValue])>) {
                guard next < cats.count else { return }
                let i = next, (a, c) = cats[i]; next += 1
                g.addTask {
                    do { return (i, try await self.items(a, c)) }
                    catch { NSLog("IMDKit: Stremio catalog %@ (%@) left out: %@", c.name, c.type, "\(error)"); return (i, []) }
                }
            }
            for _ in 0..<3 { start(&g) }
            for await (i, r) in g { out[i] = r; start(&g) }
            return out
        }
        var seen = Set<String>(), out: [T] = []
        for (i, metas) in got.enumerated() {
            for m in metas {
                guard let id = m.s("id"), seen.insert(id).inserted else { continue }
                out.append(make(m, cats[i].1.key))
            }
        }
        return out
    }

    public func liveCategories() async throws -> [Category] { [] }
    public func liveChannels() async throws -> [Channel] { [] }
    public nonisolated func epgUrls() -> [String] { [] }
    public func vodCategories() async throws -> [Category] {
        try await catalogs(.movie).map { a, c in Category(remoteId: c.key, name: "\(c.name) · \(a.name)", kind: .movie) }
    }
    public func seriesCategories() async throws -> [Category] {
        try await catalogs(.series).map { a, c in Category(remoteId: c.key, name: "\(c.name) · \(a.name)", kind: .series) }
    }
    public func movies() async throws -> [Movie] {
        try await list(.movie) { m, cat in self.makeMovie(m, cat) }
    }
    public func series() async throws -> [Series] {
        try await list(.series) { m, cat in self.makeSeries(m, cat) }
    }
    nonisolated func makeMovie(_ m: JSONValue, _ cat: String?) -> Movie {
        let id = m.s("id") ?? ""
        return Movie(remoteId: id, categoryRemoteId: cat, name: m.s("name") ?? "", poster: m.s("poster"), year: Self.year(m), rating: m["imdbRating"]?.double,
                     streamUrl: "\(STREMIO_PLAY)movie/\(id)")
    }
    nonisolated func makeSeries(_ m: JSONValue, _ cat: String?) -> Series {
        Series(remoteId: m.s("id") ?? "", categoryRemoteId: cat, name: m.s("name") ?? "", poster: m.s("poster"), year: Self.year(m), rating: m["imdbRating"]?.double)
    }
    nonisolated static func year(_ m: JSONValue) -> Int? { (m.s("releaseInfo") ?? m.s("year")).flatMap { Int($0.prefix(4)) } }

    // Catalogs are rankings (Popular, New…) with no "changed since": always the whole catalog (up to max).
    public func moviesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Movie>? {
        let metas = try await catalogItems(.movie, category, fetched)
        let items = metas.map { makeMovie($0, category) }
        return LibraryPage(items: items, total: items.count, changesOnly: false)
    }
    public func seriesIn(category: String, since: Int64?, fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> LibraryPage<Series>? {
        let metas = try await catalogItems(.series, category, fetched)
        let items = metas.map { makeSeries($0, category) }
        return LibraryPage(items: items, total: items.count, changesOnly: false)
    }
    private func catalogItems(_ kind: Kind, _ cat: String, _ fetched: @escaping @Sendable (Int, Int?) -> Void) async throws -> [JSONValue] {
        guard let (a, c) = try await catalogs(kind).first(where: { $0.1.key == cat }) else { throw SourceError(.notFound, "No catalog \(cat)") }
        return ((try? await items(a, c, fetched)) ?? []).filter { $0.s("id") != nil }
    }

    private func meta(_ type: String, _ id: String) async throws -> JSONValue? {
        for a in try await addons() where a.serves("meta", type: type, id: id) {
            if let m = try? await get("\(a.base)/meta/\(type)/\(id).json")["meta"], m.object != nil { return m }
        }
        return nil
    }

    private func names(_ a: [JSONValue]) -> String? {
        let s = a.compactMap { $0.array == nil && $0.object == nil ? $0.text : nil }.joined(separator: ", ")
        return s.isEmpty ? nil : s
    }

    public func movieDetail(id: String) async throws -> MovieDetail {
        guard let m = try await meta("movie", id) else { throw StremioError(code: 404, text: "no details for \(id)") }
        let mins = m.s("runtime").flatMap { Int($0.prefix(while: \.isNumber)) }
        return MovieDetail(movie: makeMovie(m, nil), backdrop: m.s("background"), plot: m.s("description"), genre: names(m.stremioArr("genres")),
                           director: names(m.stremioArr("director")), cast: names(Array(m.stremioArr("cast").prefix(6))), durationSecs: mins.map { $0 * 60 })
    }

    public func seriesDetail(id: String) async throws -> SeriesDetail {
        guard let m = try await meta("series", id) else { throw StremioError(code: 404, text: "no details for \(id)") }
        let eps: [Episode] = m.stremioArr("videos").compactMap { v in
            guard let vid = v.s("id") else { return nil }
            return Episode(remoteId: vid, season: v["season"]?.int ?? 0, number: (v["episode"] ?? v["number"])?.int ?? 0,
                           title: v.s("name") ?? v.s("title") ?? "", plot: v.s("overview") ?? v.s("description"), thumb: v.s("thumbnail"),
                           durationSecs: nil, streamUrl: "\(STREMIO_PLAY)series/\(vid)")
        }
        let sorted = eps.filter { $0.season > 0 }.enumerated() // season 0: specials and trailers
            .sorted { ($0.element.season, $0.element.number, $0.offset) < ($1.element.season, $1.element.number, $1.offset) }.map(\.element)
        return SeriesDetail(series: makeSeries(m, nil), backdrop: m.s("background"), plot: m.s("description"), genre: names(m.stremioArr("genres")), episodes: sorted)
    }

    private static func split(_ play: String) -> (String, String)? {
        let rest = play.hasPrefix(STREMIO_PLAY) ? String(play.dropFirst(STREMIO_PLAY.count)) : play
        let p = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        return p.count == 2 ? (String(p[0]), String(p[1])) : nil
    }

    /// The first direct link the stream add-ons give for `play` (a `STREMIO_PLAY` link), in add-on order; nil if none.
    public func stream(_ play: String) async throws -> String? {
        guard let (type, id) = Self.split(play) else { return nil }
        for a in try await addons() where a.serves("stream", type: type, id: id) {
            guard let streams = try? await get("\(a.base)/stream/\(type)/\(id).json").stremioArr("streams") else { continue }
            // A torrent (infoHash), YouTube id or outside link can't play here; a direct http(s) link can.
            if let u = streams.lazy.compactMap({ $0.s("url") }).first(where: { $0.hasPrefix("http") }) { return u }
        }
        return nil
    }

    /// Every direct link for `play` across the stream add-ons, as (label, url) in add-on order ("Choose source").
    public func streams(_ play: String) async throws -> [(label: String, url: String)] {
        guard let (type, id) = Self.split(play) else { return [] }
        var out: [(label: String, url: String)] = []
        for a in try await addons() where a.serves("stream", type: type, id: id) {
            let streams = (try? await get("\(a.base)/stream/\(type)/\(id).json").stremioArr("streams")) ?? []
            for s in streams {
                guard let url = s.s("url"), url.hasPrefix("http") else { continue }
                let label = [s.s("name"), s.s("title") ?? s.s("description")].compactMap { $0 }.joined(separator: " · ")
                    .replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                out.append((String((label.isEmpty ? a.name : label).prefix(140)), url))
            }
        }
        return out
    }

    public func resumePoints() async throws -> [ResumePoint] { try await auth.continueWatching(authKey) }
    public func reportProgress(_ p: ProgressReport) async throws { try await auth.saveProgress(authKey, p) }
}
