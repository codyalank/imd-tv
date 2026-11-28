import Foundation

// Stalker / Ministra (MAG) portal source: port of data/source/StalkerSource.kt.

/// A Stalker portal problem; `message` is shown to the user as is.
public struct StalkerError: LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The box identity a Stalker portal knows the user by. Saved as the provider login: username = MAC,
/// password = `packed()` (serial, device id, device id 2, model, one per line; or anything else, e.g. "***").
public struct StalkerLogin: Equatable, Sendable {
    public var mac: String, serial: String?, deviceId: String?, deviceId2: String?, model: String?
    public init(mac: String, serial: String? = nil, deviceId: String? = nil, deviceId2: String? = nil, model: String? = nil) {
        self.mac = mac; self.serial = serial; self.deviceId = deviceId; self.deviceId2 = deviceId2; self.model = model
    }

    public func packed() -> String? {
        var parts = [serial, deviceId, deviceId2, model].map { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        while parts.last?.isEmpty == true { parts.removeLast() }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    public static func from(username: String?, password: String?) -> StalkerLogin {
        let p = (password ?? "").split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false).map { s -> String? in
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        func at(_ i: Int) -> String? { i < p.count ? p[i] : nil }
        return StalkerLogin(mac: (username ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                            serial: at(0), deviceId: at(1), deviceId2: at(2), model: at(3))
    }
}

public func isValidMac(_ mac: String) -> Bool {
    mac.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        .range(of: "^([0-9A-F]{2}:){5}[0-9A-F]{2}$", options: .regularExpression) != nil
}

/// The portal root: what is left after the usual client paths (`/c/`, `/portal.php`, `/stalker_portal/…`).
public func portalBase(_ url: String) -> String {
    func trimSlash(_ s: String) -> String { var s = s; while s.hasSuffix("/") { s.removeLast() }; return s }
    var u = trimSlash(url.trimmingCharacters(in: .whitespacesAndNewlines))
    for suffix in ["/c", "/portal.php", "/server/load.php", "/stalker_portal"] where u.hasSuffix(suffix) {
        u = trimSlash(String(u.dropLast(suffix.count)))
    }
    return u
}

/// Saved links hold no token or MAC: `stalker://<providerId>/<itv|vod>?cmd=…[&series=n]`, resolved per play with create_link.
public struct StalkerLink: Equatable, Sendable, CustomStringConvertible {
    public var providerId: String, module: String, cmd: String, series: Int?
    public init(providerId: String, module: String, cmd: String, series: Int? = nil) {
        self.providerId = providerId; self.module = module; self.cmd = cmd; self.series = series
    }

    /// Form-encoded like java.net.URLEncoder (space → `+`).
    static func formEncode(_ s: String) -> String { encodeQuery(s).replacingOccurrences(of: "%20", with: "+") }
    static func formDecode(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "+", with: " ")
        return t.removingPercentEncoding ?? t
    }

    public var description: String {
        "stalker://\(providerId)/\(module)?cmd=" + Self.formEncode(cmd) + (series.map { "&series=\($0)" } ?? "")
    }

    public static func parse(_ s: String) -> StalkerLink? {
        guard s.hasPrefix("stalker://") else { return nil }
        let rest = s.dropFirst("stalker://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let id = String(rest[..<slash])
        guard !id.isEmpty else { return nil }
        let after = rest[rest.index(after: slash)...]
        let module = String(after.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        var q: [String: String] = [:]
        if let qi = rest.firstIndex(of: "?") {
            for kv in rest[rest.index(after: qi)...].split(separator: "&", omittingEmptySubsequences: false) {
                let p = kv.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                q[String(p[0])] = formDecode(p.count > 1 ? String(p[1]) : "")
            }
        }
        guard let cmd = q["cmd"] else { return nil }
        return StalkerLink(providerId: id, module: module, cmd: cmd, series: q["series"].flatMap { Int($0) })
    }
}

public func isStalkerLink(_ s: String) -> Bool { s.hasPrefix("stalker://") }

/// `ffmpeg http://…` / `auto http://…` → the URL; nil if there is none.
func stalkerCmdUrl(_ cmd: String?) -> String? {
    guard let cmd else { return nil }
    let t = cmd.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
    let re = try! NSRegularExpression(pattern: #"(?:^|\s)((?:https?|rtmp|rtsp|udp)://\S+)"#)
    guard let m = re.firstMatch(in: t as String, range: NSRange(location: 0, length: t.length)) else { return nil }
    return t.substring(with: m.range(at: 1))
}

let stalkerMagAgent = "Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3"

extension JSONValue {
    /// Stalker rows: `{"data":[…]}` or a bare array.
    var stalkerList: [JSONValue] {
        switch self {
        case .array(let a): return a.filter { $0.object != nil }
        case .object: return self["data"]?.array?.filter { $0.object != nil } ?? []
        default: return []
        }
    }
}

/// One portal session: finds the endpoint, handshakes, and handshakes again once when the token stops working.
public actor StalkerClient {
    public let base: String
    public let agent: String
    let login: StalkerLogin
    let session: URLSession
    private var endpoint: String?
    private var token: String?
    private var pending: Task<(String, String), Error>?

    private struct Expired: Error {}

    public init(portalUrl: String, login: StalkerLogin, session: URLSession = .shared, userAgent: String? = nil) {
        self.base = portalBase(portalUrl); self.login = login; self.session = session
        self.agent = (userAgent?.isEmpty == false ? userAgent : nil) ?? stalkerMagAgent
    }

    /// The `js` part of the answer to `params` (type, action, …).
    public func call(_ params: (String, String)...) async throws -> JSONValue { try await call(params) }

    public func call(_ params: [(String, String)]) async throws -> JSONValue {
        let (ep, tok) = try await session(stale: nil)
        do { return try await request(ep, tok, params) } catch is Expired {
            // The token ran out or the portal restarted: one fresh login, then give up.
            let (ep2, tok2) = try await session(stale: tok)
            do { return try await request(ep2, tok2, params) } catch is Expired {
                throw StalkerError("The portal stopped accepting this box. Check the MAC address.")
            }
        }
    }

    /// The current session, or a new one if there is none or `stale` is the token that just failed.
    private func session(stale: String?) async throws -> (String, String) {
        if let ep = endpoint, let tok = token, tok != stale { return (ep, tok) }
        if let pending { return try await pending.value }
        let t = Task { try await self.handshake() }
        pending = t
        defer { pending = nil }
        let r = try await t.value
        endpoint = r.0; token = r.1
        return r
    }

    private func handshake() async throws -> (String, String) {
        guard let u = URL(string: base), let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host?.isEmpty == false else {
            throw StalkerError("Enter the portal address, e.g. http://portal.example.com/c/")
        }
        var last: Error?
        for path in ["/portal.php", "/server/load.php", "/stalker_portal/server/load.php"] {
            let ep = base + path
            let js: JSONValue
            do { js = try await request(ep, nil, [("type", "stb"), ("action", "handshake"), ("token", ""), ("prehash", "0")]) }
            catch { last = error; continue }
            guard let tok = js["token"]?.text else { continue }
            try await profile(ep, tok)
            return (ep, tok)
        }
        if let e = last as? URLError { throw StalkerError("Couldn't reach the portal: \(e.localizedDescription)") }
        throw StalkerError("No Stalker portal found at \(base)")
    }

    private func profile(_ ep: String, _ tok: String) async throws {
        let id = login.deviceId ?? ""
        let js: JSONValue
        do {
            js = try await request(ep, tok, [("type", "stb"), ("action", "get_profile"), ("hd", "1"),
                ("ver", "ImageDescription: 0.2.18-r23-250; ImageDate: Wed Aug 29 10:49:53 EEST 2018; PORTAL version: 5.6.2; API Version: JS API version: 343; STB API version: 146; Player Engine version: 0x58c"),
                ("num_banks", "2"), ("sn", login.serial ?? ""), ("stb_type", login.model ?? "MAG250"), ("image_version", "218"), ("video_out", "hdmi"),
                ("device_id", id), ("device_id2", login.deviceId2 ?? id), ("signature", ""), ("auth_second_step", "1"), ("hw_version", "1.7-BD-00"),
                ("not_valid_token", "0")])
        } catch is Expired { throw StalkerError("The portal didn't accept this MAC address") }
        guard js.object != nil else { throw StalkerError("The portal didn't accept this MAC address") }
        if let m = js["block_msg"]?.text ?? (js["id"]?.text == nil ? js["msg"]?.text : nil) { throw StalkerError("Portal: \(m)") }
    }

    private func request(_ ep: String, _ tok: String?, _ params: [(String, String)]) async throws -> JSONValue {
        let query = (params + [("JsHttpRequest", "1-xml")]).map { "\(encodeQuery($0.0))=\(encodeQuery($0.1))" }.joined(separator: "&")
        guard let url = URL(string: ep + (ep.contains("?") ? "&" : "?") + query) else { throw StalkerError("No Stalker portal found at \(base)") }
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.setValue(agent, forHTTPHeaderField: "User-Agent")
        r.setValue("Model: \(login.model ?? "MAG250"); Link: WiFi", forHTTPHeaderField: "X-User-Agent")
        r.setValue("\(base)/c/", forHTTPHeaderField: "Referer")
        r.setValue("mac=\(StalkerLink.formEncode(login.mac)); stb_lang=en; timezone=\(StalkerLink.formEncode(TimeZone.current.identifier))",
                   forHTTPHeaderField: "Cookie")
        r.httpShouldHandleCookies = false
        if let tok { r.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw Expired() }
        guard (200..<300).contains(code) else { throw SourceError(.http(code), "HTTP \(code)") }
        if let text = String(data: data, encoding: .utf8), text.contains("Authorization failed") { throw Expired() }
        // HTML/text: not (or no longer) logged in.
        guard let root = try? JSONDecoder().decode(JSONValue.self, from: data), root.object != nil else { throw Expired() }
        return root["js"] ?? .null
    }

    /// Every row of a paged `get_ordered_list`, four pages at a time.
    public func paged(_ params: (String, String)...) async throws -> [JSONValue] { try await paged(params) }

    public func paged(_ params: [(String, String)]) async throws -> [JSONValue] {
        func page(_ p: Int) async throws -> JSONValue? {
            let js = try await call(params + [("action", "get_ordered_list"), ("p", "\(p)")])
            return js.object != nil ? js : nil
        }
        guard let first = try await page(1) else { return [] }
        var rows = first.stalkerList
        guard let perPage = first["max_page_items"]?.int.flatMap({ $0 > 0 ? $0 : nil }) ?? (rows.isEmpty ? nil : rows.count),
              let total = first["total_items"]?.int else { return rows }
        let pages = (total + perPage - 1) / perPage
        guard pages >= 2 else { return rows }
        let rest = Array(2...pages)
        for start in stride(from: 0, to: rest.count, by: 4) {
            let chunk = Array(rest[start..<min(start + 4, rest.count)])
            let got = try await withThrowingTaskGroup(of: (Int, [JSONValue]).self) { g -> [[JSONValue]] in
                for (i, p) in chunk.enumerated() { g.addTask { (i, try await page(p)?.stalkerList ?? []) } }
                var out = [[JSONValue]](repeating: [], count: chunk.count)
                for try await (i, r) in g { out[i] = r }
                return out
            }
            got.forEach { rows += $0 }
            if got.contains(where: \.isEmpty) { return rows } // the portal ran out early
        }
        return rows
    }

    /// create_link: the playable URL for a saved `link`.
    public func createLink(_ link: StalkerLink) async throws -> String {
        var js: JSONValue?
        do {
            js = try await call([("type", link.module), ("action", "create_link"), ("cmd", link.cmd), ("series", link.series.map(String.init) ?? ""),
                                 ("forced_storage", "undefined"), ("disable_ad", "0"), ("download", "0")])
        } catch let e as StalkerError { throw e } catch { js = nil }
        let fallback = stalkerCmdUrl(link.cmd).flatMap { $0.contains("localhost") ? nil : $0 } // some portals' cmd is already the stream
        if let u = stalkerCmdUrl(js?["cmd"]?.text) ?? fallback { return u }
        throw StalkerError("The portal didn't give a stream link for this item")
    }
}

/// Stalker's "added" ("2024-05-01 18:30:00", portal time taken as UTC: only the order matters); nil when absent or odd.
func stalkerAddedMs(_ s: String?) -> Int64? {
    guard let s else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "T")
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
    for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
        f.dateFormat = fmt
        if let d = f.date(from: t) { return Int64(d.timeIntervalSince1970) * 1000 }
    }
    return nil
}

/// A Stalker/Ministra portal as a playlist. One instance per sync. Links are `stalker://` (see `StalkerLinks`).
public actor StalkerSource: PlaylistSource {
    public let providerId: String
    public let client: StalkerClient

    private struct Vod { var categories: [Category], movies: [Movie], series: [Series], seriesCategories: [Category] }
    private var vodTask: Task<Vod, Error>?

    public init(providerId: String, client: StalkerClient) { self.providerId = providerId; self.client = client }

    private func logo(_ s: String?) -> String? {
        guard let s else { return nil }
        if s.hasPrefix("http") { return s }
        if s.hasPrefix("/") { return URL(string: s, relativeTo: URL(string: client.base))?.absoluteString }
        return nil
    }

    private func categories(_ js: JSONValue, _ kind: Kind, prefix: String = "") -> [Category] {
        js.stalkerList.compactMap { c in
            guard let id = c["id"]?.text, id != "*" else { return nil }
            return Category(remoteId: prefix + id, name: c["title"]?.text ?? id, kind: kind)
        }
    }

    public func liveCategories() async throws -> [Category] {
        categories(try await client.call(("type", "itv"), ("action", "get_genres")), .live)
    }

    public func liveChannels() async throws -> [Channel] {
        var rows: [JSONValue]
        do { rows = try await client.call(("type", "itv"), ("action", "get_all_channels")).stalkerList }
        catch let e as StalkerError { throw e } catch { rows = [] }
        if rows.isEmpty {
            for g in try await liveCategories() { rows += try await client.paged(("type", "itv"), ("genre", g.remoteId)) }
        }
        return rows.compactMap { r in
            guard let id = r["id"]?.text, let cmd = r["cmd"]?.text else { return nil }
            return Channel(remoteId: id, categoryRemoteId: r["tv_genre_id"]?.text, name: r["name"]?.text ?? id, logo: logo(r["logo"]?.text),
                           number: r["number"]?.int, tvgId: r["xmltv_id"]?.text,
                           streamUrl: StalkerLink(providerId: providerId, module: "itv", cmd: cmd).description)
        }
    }

    /// VOD lists once per instance: movies and the old-style series (is_series=1) come from the same pages.
    private func vod() async throws -> Vod {
        if let vodTask { return try await vodTask.value }
        let t = Task { try await self.loadVod() }
        vodTask = t
        do { return try await t.value } catch { vodTask = nil; throw error }
    }

    private func loadVod() async throws -> Vod {
        let cats = categories(try await client.call(("type", "vod"), ("action", "get_categories")), .movie)
        var movies: [Movie] = [], series: [Series] = [], seriesCats: [Category] = []
        for c in cats {
            for r in try await client.paged(("type", "vod"), ("category", c.remoteId), ("sortby", "added")) {
                guard let id = r["id"]?.text else { continue }
                let name = r["name"]?.text ?? r["o_name"]?.text ?? id
                if r["is_series"]?.text == "1" {
                    series.append(Series(remoteId: "vod:\(id)", categoryRemoteId: "vod:\(c.remoteId)", name: name, poster: logo(r["screenshot_uri"]?.text),
                                         year: yearOf(r["year"]?.text), rating: r["rating_imdb"]?.double, added: stalkerAddedMs(r["added"]?.text)))
                    let sc = Category(remoteId: "vod:\(c.remoteId)", name: c.name, kind: .series)
                    if !seriesCats.contains(sc) { seriesCats.append(sc) }
                } else {
                    guard let cmd = r["cmd"]?.text else { continue }
                    movies.append(Movie(remoteId: id, categoryRemoteId: c.remoteId, name: name, poster: logo(r["screenshot_uri"]?.text),
                                        year: yearOf(r["year"]?.text), rating: r["rating_imdb"]?.double,
                                        streamUrl: StalkerLink(providerId: providerId, module: "vod", cmd: cmd).description,
                                        added: stalkerAddedMs(r["added"]?.text)))
                }
            }
        }
        return Vod(categories: cats, movies: movies, series: series, seriesCategories: seriesCats)
    }

    public func vodCategories() async throws -> [Category] { try await vod().categories }
    public func movies() async throws -> [Movie] { try await vod().movies }
    public func movieDetail(id: String) async throws -> MovieDetail {
        throw SourceError(.notFound, "Stalker movies have no detail call")
    }

    /// Older portals have no series module: then only the VOD ones.
    private func optional<T>(_ block: () async throws -> [T]) async throws -> [T] {
        do { return try await block() } catch let e as StalkerError { throw e } catch { return [] }
    }

    public func seriesCategories() async throws -> [Category] {
        let own = try await optional { categories(try await client.call(("type", "series"), ("action", "get_categories")), .series) }
        return own + (try await vod().seriesCategories)
    }

    public func series() async throws -> [Series] {
        let own: [Series] = try await optional {
            var out: [Series] = []
            for c in categories(try await client.call(("type", "series"), ("action", "get_categories")), .series) {
                for r in try await client.paged(("type", "series"), ("category", c.remoteId)) {
                    guard let id = r["id"]?.text else { continue }
                    out.append(Series(remoteId: id, categoryRemoteId: c.remoteId, name: r["name"]?.text ?? id, poster: logo(r["screenshot_uri"]?.text),
                                      year: yearOf(r["year"]?.text), rating: r["rating_imdb"]?.double))
                }
            }
            return out
        }
        return own + (try await vod().series)
    }

    public func seriesDetail(id: String) async throws -> SeriesDetail {
        let module = id.hasPrefix("vod:") ? "vod" : "series"
        let movieId = id.hasPrefix("vod:") ? String(id.dropFirst(4)) : id
        let seasons = try await client.paged(("type", module), ("movie_id", movieId), ("season_id", "0"), ("episode_id", "0"))
        var all: [Episode] = []
        for (i, s) in seasons.enumerated() {
            let fromName = s["name"]?.text.flatMap { n in n.range(of: #"\d+"#, options: .regularExpression).flatMap { Int(n[$0]) } }
            let seasonNo = s["season_number"]?.int ?? fromName ?? (i + 1)
            let numbers = s["series"]?.array?.compactMap(\.int) ?? []
            let sid = s["id"]?.text
            if !numbers.isEmpty, let seasonCmd = s["cmd"]?.text {
                // Old style: the season's cmd plus series=<episode>.
                all += numbers.map { n in
                    Episode(remoteId: "\(sid ?? "null"):\(n)", season: seasonNo, number: n, title: "Episode \(n)", plot: nil, thumb: nil,
                            durationSecs: nil, streamUrl: StalkerLink(providerId: providerId, module: "vod", cmd: seasonCmd, series: n).description)
                }
            } else if let sid {
                let rows = try await client.paged(("type", module), ("movie_id", movieId), ("season_id", sid), ("episode_id", "0"))
                for (j, e) in rows.enumerated() {
                    guard let cmd = e["cmd"]?.text else { continue }
                    let n = e["series_number"]?.int ?? (j + 1)
                    all.append(Episode(remoteId: e["id"]?.text ?? "\(sid):\(n)", season: seasonNo, number: n, title: e["name"]?.text ?? "Episode \(n)",
                                       plot: e["description"]?.text, thumb: logo(e["screenshot_uri"]?.text), durationSecs: nil,
                                       streamUrl: StalkerLink(providerId: providerId, module: "vod", cmd: cmd).description))
                }
            }
        }
        var seen = Set<String>()
        let episodes = all.filter { seen.insert($0.remoteId).inserted }.enumerated()
            .sorted { ($0.element.season, $0.element.number, $0.offset) < ($1.element.season, $1.element.number, $1.offset) }.map(\.element)
        let first = seasons.first
        return SeriesDetail(series: Series(remoteId: id, categoryRemoteId: nil, name: first?["name"]?.text ?? id, poster: nil, year: nil, rating: nil),
                            backdrop: nil, plot: first?["description"]?.text, genre: first?["genres_str"]?.text, episodes: episodes)
    }

    /// Stalker has no XMLTV link; users add one in TV guide settings.
    public nonisolated func epgUrls() -> [String] { [] }
}

/// Resolves saved `stalker://` links at play or record time, keeping one portal session per playlist.
public actor StalkerLinks {
    public typealias Lookup = @Sendable (String) async -> (Provider, ProviderSecret)?
    let session: URLSession
    let provider: Lookup
    private var clients: [String: (key: String, client: StalkerClient)] = [:]

    /// `provider` finds a saved playlist (and its Keychain login: username = MAC, password = packed box identity) by id.
    public init(session: URLSession = .shared, provider: @escaping Lookup) { self.session = session; self.provider = provider }

    public func client(_ p: Provider, _ secret: ProviderSecret) -> StalkerClient {
        // An edited playlist gets a new session.
        let key = [p.server, secret.login?.username ?? "", secret.login?.password ?? "", p.userAgent ?? ""].joined(separator: "\u{0}")
        if let c = clients[p.id], c.key == key { return c.client }
        let c = StalkerClient(portalUrl: p.server, login: .from(username: secret.login?.username, password: secret.login?.password),
                              session: session, userAgent: p.userAgent)
        clients[p.id] = (key, c)
        return c
    }

    /// The real stream URL for `link`, with the portal's user agent as a link header; other links come back unchanged.
    public func resolve(_ link: String) async throws -> String {
        guard let l = StalkerLink.parse(link) else { return link }
        guard let (p, s) = await provider(l.providerId) else { throw StalkerError("This playlist was removed") }
        let c = client(p, s)
        return withStreamHeaders(try await c.createLink(l), [("User-Agent", c.agent)])
    }
}
