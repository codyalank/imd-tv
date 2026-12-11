import Foundation

/// Lenient JSON value: Xtream panels send numbers as strings, "" for null, `[]` where an object belongs.
public enum JSONValue: Decodable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    /// Primitive content as text; nil for null, empty strings, "null", objects and arrays.
    public var text: String? {
        switch self {
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty || t == "null" ? nil : t
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }
    public var int: Int? { text.flatMap { Int($0) ?? Double($0).map { Int($0) } } }
    public var double: Double? { text.flatMap { Double($0) } }
    public subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    public var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    /// First URL from a value that may be a string, an array of strings or null.
    public var firstURL: String? { array?.lazy.compactMap(\.text).first ?? text }
}

/// Leading 4-digit year of "2019-04-01" / "2019".
func yearOf(_ s: String?) -> Int? {
    guard let s else { return nil }
    let t = s.trimmingCharacters(in: .whitespaces)
    guard t.count >= 4, let y = Int(t.prefix(4)), t.prefix(4).allSatisfy(\.isNumber) else { return nil }
    return y
}

/// Xtream Codes `player_api.php` source (port of XtreamSource.kt). Credentials are checked once, on first use.
public actor XtreamSource: PlaylistSource {
    let base: String
    let login: Login
    let format: StreamFormat
    let http: HTTP
    var authenticated = false
    /// Tests: answer requests from here (action or "" for the login call → JSON) instead of the network.
    let canned: [String: Data]?

    public init(baseUrl: String, login: Login, format: StreamFormat, http: HTTP) {
        var b = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        self.base = b; self.login = login; self.format = format; self.http = http; self.canned = nil
    }

    public init(baseUrl: String, login: Login, format: StreamFormat, canned: [String: Data]) {
        self.base = baseUrl; self.login = login; self.format = format; self.http = HTTP(); self.canned = canned
    }

    /// `$base/<kind>/<user>/<pass>/<file>`, saved with placeholders: the player fills the login in.
    func streamUrl(_ kind: String, _ file: String) -> String {
        "\(base)/\(kind)/\(USER_TOKEN)/\(PASS_TOKEN)/\(encodeSegment(file))"
    }

    func get(_ action: String?, _ params: [(String, String)] = []) async throws -> Data {
        if let canned {
            let key = ([action ?? ""] + params.map { "\($0.0)=\($0.1)" }).joined(separator: "&")
            guard let d = canned[key] ?? canned[action ?? ""] else { throw SourceError(.http(404), "Xtream request failed: HTTP 404") }
            if looksLikeWebPage(d) { throw SourceError.webPage }
            return d
        }
        var c = URLComponents(string: "\(base)/player_api.php")
        var items = [URLQueryItem(name: "username", value: login.username), URLQueryItem(name: "password", value: login.password)]
        if let action { items.append(URLQueryItem(name: "action", value: action)) }
        items += params.map { URLQueryItem(name: $0.0, value: $0.1) }
        c?.queryItems = items
        guard let url = c?.url else { throw SourceError(.badResponse, "Bad server address") }
        let (data, code) = try await http.data(url)
        if code == 401 || code == 403 { throw SourceError(.authRejected(code), "Login rejected by server (HTTP \(code))") }
        guard (200..<300).contains(code) else { throw SourceError(.http(code), "Xtream request failed: HTTP \(code)") }
        // A web page (wrong address, or a network/provider block page) instead of JSON: say so, not "isn't JSON" (#113).
        if looksLikeWebPage(data) { throw SourceError.webPage }
        return data
    }

    func decode(_ data: Data) throws -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw SourceError(.badResponse, "The server's answer isn't JSON") }
    }

    func ensureAuth() async throws {
        if authenticated { return }
        let info = try decode(try await get(nil))["user_info"]
        if info?["auth"]?.int != 1 {
            if let m = info?["message"]?.text { throw SourceError(.invalidLogin, m) }
            if let s = info?["status"]?.text { throw SourceError(.account(s), "Account \(s)") }
            throw SourceError(.invalidLogin, "Invalid username or password")
        }
        authenticated = true
    }

    /// The login's stream limit (user_info.max_connections); nil when unknown, 0 or the call fails.
    public func maxConnections() async -> Int? {
        guard let d = try? await get(nil), let n = (try? decode(d))?["user_info"]?["max_connections"]?.int, n > 0 else { return nil }
        return n
    }

    /// The zone catch-up start times are in (server_info: its named zone, checked against its clock, see `serverZone`);
    /// nil when unknown or the call fails.
    public func serverTimeZone() async -> TimeZone? {
        guard let d = try? await get(nil), let i = (try? decode(d))?["server_info"] else { return nil }
        let z = serverZone(name: i["timezone"]?.text, timeNow: i["time_now"]?.text, timestampNow: i["timestamp_now"]?.text.flatMap { Int64($0) })
        NSLog("Xtream: server time zone %@, clock %@ at %@: using %@ (%ld min)", i["timezone"]?.text ?? "-", i["time_now"]?.text ?? "-",
              i["timestamp_now"]?.text ?? "-", z?.identifier ?? "-", (z?.secondsFromGMT() ?? 0) / 60)
        return z
    }

    /// List endpoints sometimes return `{}` or `null` instead of `[]`.
    func list(_ action: String) async throws -> [JSONValue] {
        try await ensureAuth()
        return try decode(try await get(action)).array ?? []
    }

    func categories(_ action: String, _ kind: Kind) async throws -> [Category] {
        try await list(action).compactMap { c in
            c["category_id"]?.text.map { Category(remoteId: $0, name: c["category_name"]?.text ?? $0, kind: kind) }
        }
    }

    public func liveCategories() async throws -> [Category] { try await categories("get_live_categories", .live) }
    public func vodCategories() async throws -> [Category] { try await categories("get_vod_categories", .movie) }
    public func seriesCategories() async throws -> [Category] { try await categories("get_series_categories", .series) }

    public func liveChannels() async throws -> [Channel] {
        let ext = format == .hls ? "m3u8" : "ts"
        let all = try await list("get_live_streams")
        let archive = all.filter { $0["tv_archive"]?.int == 1 }
        NSLog("Xtream: %ld live channels, %ld with catch-up (%ld without a length)", all.count, archive.count,
              archive.filter { ($0["tv_archive_duration"]?.int ?? 0) <= 0 }.count)
        return all.compactMap { s in
            guard let id = s["stream_id"]?.text else { return nil }
            let days = s["tv_archive_duration"]?.int
            return Channel(remoteId: id, categoryRemoteId: s["category_id"]?.text, name: s["name"]?.text ?? id,
                           logo: s["stream_icon"]?.text, number: s["num"]?.int, tvgId: s["epg_channel_id"]?.text,
                           streamUrl: streamUrl("live", "\(id).\(ext)"),
                           // Archive on with no length (#75): offered for a week, as for an M3U channel that doesn't say.
                           archiveDays: s["tv_archive"]?.int == 1 ? ((days ?? 0) > 0 ? days : 7) : nil)
        }
    }

    /// Xtream dates are unix seconds as text; 0 or junk = none.
    static func unixMs(_ s: String?) -> Int64? {
        guard let s, let v = Int64(s.trimmingCharacters(in: .whitespaces)), v > 0 else { return nil }
        return v * 1000
    }

    func movie(_ s: JSONValue, id fallback: String? = nil) -> Movie? {
        guard let id = s["stream_id"]?.text ?? fallback else { return nil }
        return Movie(remoteId: id, categoryRemoteId: s["category_id"]?.text, name: s["name"]?.text ?? id,
                     poster: s["stream_icon"]?.text, year: s["year"]?.int, rating: s["rating"]?.double,
                     streamUrl: streamUrl("movie", "\(id).\(s["container_extension"]?.text ?? "mp4")"),
                     added: Self.unixMs(s["added"]?.text))
    }

    public func movies() async throws -> [Movie] { try await list("get_vod_streams").compactMap { movie($0) } }

    public func movieDetail(id: String) async throws -> MovieDetail {
        try await ensureAuth()
        let r = try decode(try await get("get_vod_info", [("vod_id", id)]))
        let info = r["info"]?.object.map(JSONValue.object)
        var m = movie(r["movie_data"] ?? .object([:]), id: id)!
        if m.name == id, let n = info?["name"]?.text { m.name = n }
        m.poster = m.poster ?? info?["movie_image"]?.text
        m.year = m.year ?? yearOf(info?["releasedate"]?.text)
        m.rating = m.rating ?? info?["rating"]?.double
        let height = info?["video"]?["height"]?.int.flatMap { $0 > 0 ? $0 : nil }
        return MovieDetail(movie: m, backdrop: info?["backdrop_path"]?.firstURL, plot: info?["plot"]?.text,
                           genre: info?["genre"]?.text, director: info?["director"]?.text,
                           cast: info?["cast"]?.text ?? info?["actors"]?.text, durationSecs: info?["duration_secs"]?.int, height: height)
    }

    public func series() async throws -> [Series] {
        try await list("get_series").compactMap { s in
            guard let id = s["series_id"]?.text else { return nil }
            return Series(remoteId: id, categoryRemoteId: s["category_id"]?.text, name: s["name"]?.text ?? id, poster: s["cover"]?.text,
                          year: yearOf(s["releaseDate"]?.text), rating: s["rating"]?.double, added: Self.unixMs(s["last_modified"]?.text))
        }
    }

    public func seriesDetail(id: String) async throws -> SeriesDetail {
        try await ensureAuth()
        let r = try decode(try await get("get_series_info", [("series_id", id)]))
        let info = r["info"]?.object.map(JSONValue.object)
        // `episodes` is normally {"1":[…],"2":[…]} but may be a flat array or [] when empty.
        var groups: [(Int?, JSONValue)] = []
        switch r["episodes"] {
        case .object(let o)?: groups = o.map { (Int($0.key), $0.value) }
        case .array(let a)?: groups = [(nil, .array(a))]
        default: break
        }
        var seen = Set<String>()
        let episodes = groups.flatMap { seasonKey, eps -> [Episode] in
            (eps.array ?? []).compactMap { ep in
                guard ep.object != nil, let epId = ep["id"]?.text else { return nil }
                let epInfo = ep["info"]?.object.map(JSONValue.object)
                let num = ep["episode_num"]?.int
                return Episode(remoteId: epId, season: ep["season"]?.int ?? seasonKey ?? 1, number: num ?? 0,
                               title: ep["title"]?.text ?? "Episode \(num.map(String.init) ?? "")".trimmingCharacters(in: .whitespaces),
                               plot: epInfo?["plot"]?.text, thumb: epInfo?["movie_image"]?.text, durationSecs: epInfo?["duration_secs"]?.int,
                               streamUrl: streamUrl("series", "\(epId).\(ep["container_extension"]?.text ?? "mp4")"))
            }
        }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        // Providers sometimes repeat an episode id.
        .filter { seen.insert($0.remoteId).inserted }
        let s = Series(remoteId: id, categoryRemoteId: info?["category_id"]?.text, name: info?["name"]?.text ?? id,
                       poster: info?["cover"]?.text, year: yearOf(info?["releaseDate"]?.text), rating: info?["rating"]?.double)
        return SeriesDetail(series: s, backdrop: info?["backdrop_path"]?.firstURL, plot: info?["plot"]?.text,
                            genre: info?["genre"]?.text, episodes: episodes)
    }

    public nonisolated func epgUrls() -> [String] {
        ["\(base)/xmltv.php?username=\(USER_TOKEN)&password=\(PASS_TOKEN)"]
    }
}
