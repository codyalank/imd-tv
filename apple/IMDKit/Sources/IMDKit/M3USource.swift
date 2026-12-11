import Foundation

/// M3U playlist source (port of M3uSource.kt). The playlist is fetched once per instance (one instance per sync).
/// M3U has no ids, so an entry's URL (without its header suffix) is its remoteId and a group-title is its category's.
public actor M3USource: PlaylistSource {
    struct Catalogue {
        var live: [M3UEntry]
        var movies: [M3UEntry]
        var series: [(String, SeriesDetail)]
        var skipped: Int
    }

    let url: URL
    let guides: [String]
    let http: HTTP
    var cached: Catalogue?
    /// Tests: parse this text instead of fetching.
    let text: String?

    public init(url: URL, epgUrls: [String], http: HTTP) { self.url = url; self.guides = epgUrls; self.http = http; self.text = nil }
    public init(text: String, epgUrls: [String] = []) {
        self.url = URL(string: "about:blank")!; self.guides = epgUrls; self.http = HTTP(); self.text = text
    }

    func catalogue() async throws -> Catalogue {
        if let cached { return cached }
        let parsed: M3UParseResult
        if let text {
            if looksLikeWebPage(text) { throw SourceError.webPage }
            parsed = M3UParser.parse(text)
        } else {
            var p = M3UParser()
            // A web page parses as an empty playlist (saved empty before 1.1.0): refuse it instead, from its first line.
            var first = true
            let code = try await http.lines(url) { l in
                if first, !l.trimmingCharacters(in: .whitespaces).isEmpty {
                    first = false
                    if looksLikeWebPage(l) { NSLog("IMDKit: web page instead of a playlist from %@", url.host ?? "?"); throw SourceError.webPage }
                }
                p.line(l)
            }
            guard (200..<300).contains(code) else { throw SourceError(.http(code), "Playlist request failed: HTTP \(code)") }
            parsed = p.finish()
        }
        let c = Self.build(parsed)
        cached = c
        return c
    }

    static func key(_ e: M3UEntry) -> String { splitStreamHeaders(e.url).url }
    static func seriesId(_ title: String) -> String { "series:" + title.trimmingCharacters(in: .whitespaces).lowercased() }

    static func build(_ parsed: M3UParseResult) -> Catalogue {
        var live: [M3UEntry] = [], movies: [M3UEntry] = []
        var order: [String] = [], eps: [String: [M3UEntry]] = [:]
        func add(_ id: String, _ e: M3UEntry) { if eps[id] == nil { order.append(id) }; eps[id, default: []].append(e) }
        for e in parsed.entries {
            let kind = M3UParser.classify(e)
            if kind == .live { live.append(e); continue }
            if let title = M3UParser.seriesTitle(e.name) { add(seriesId(title), e) }
            else if kind == .series { add(seriesId(e.name), e) }
            else { movies.append(e) }
        }
        let series: [(String, SeriesDetail)] = order.map { id in
            let list = eps[id]!
            let first = list[0]
            let s = Series(remoteId: id, categoryRemoteId: first.attrs["group-title"],
                           name: M3UParser.seriesTitle(first.name) ?? first.name, poster: first.attrs["tvg-logo"], year: nil, rating: nil)
            var seen = Set<String>()
            let episodes = list.filter { seen.insert(key($0)).inserted }.enumerated().map { i, e -> Episode in
                let (season, number) = M3UParser.seasonEpisode(e.name) ?? (1, i + 1)
                return Episode(remoteId: key(e), season: season, number: number, title: e.name, plot: nil,
                               thumb: e.attrs["tvg-logo"], durationSecs: nil, streamUrl: e.url)
            }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
            return (id, SeriesDetail(series: s, backdrop: nil, plot: nil, genre: nil, episodes: episodes))
        }
        return Catalogue(live: live, movies: movies, series: series, skipped: parsed.skipped)
    }

    static func categories(_ entries: [M3UEntry], _ kind: Kind) -> [Category] {
        var seen = Set<String>()
        return entries.compactMap { $0.attrs["group-title"]?.nilIfBlank }.filter { seen.insert($0).inserted }
            .map { Category(remoteId: $0, name: $0, kind: kind) }
    }

    static func movie(_ e: M3UEntry) -> Movie {
        Movie(remoteId: key(e), categoryRemoteId: e.attrs["group-title"], name: e.name, poster: e.attrs["tvg-logo"],
              year: nil, rating: nil, streamUrl: e.url)
    }

    public func skipped() async throws -> Int { try await catalogue().skipped }
    public func liveCategories() async throws -> [Category] { Self.categories(try await catalogue().live, .live) }
    public func liveChannels() async throws -> [Channel] {
        try await catalogue().live.map { e in
            let (days, src) = M3UParser.catchUp(e)
            return Channel(remoteId: Self.key(e), categoryRemoteId: e.attrs["group-title"]?.nilIfBlank, name: e.name,
                           logo: e.attrs["tvg-logo"]?.nilIfBlank, number: e.attrs["tvg-chno"].flatMap { Int($0) },
                           tvgId: e.attrs["tvg-id"]?.nilIfBlank, streamUrl: e.url, drm: e.drm, archiveDays: days, catchupSource: src)
        }
    }
    public func vodCategories() async throws -> [Category] { Self.categories(try await catalogue().movies, .movie) }
    public func movies() async throws -> [Movie] { try await catalogue().movies.map(Self.movie) }
    public func movieDetail(id: String) async throws -> MovieDetail {
        guard let e = try await catalogue().movies.first(where: { Self.key($0) == id }) else { throw SourceError(.notFound, "No movie \(id)") }
        return MovieDetail(movie: Self.movie(e), backdrop: nil, plot: nil, genre: nil, director: nil, cast: nil, durationSecs: nil, height: nil)
    }
    public func seriesCategories() async throws -> [Category] {
        var seen = Set<String>()
        return try await catalogue().series.compactMap { $0.1.series.categoryRemoteId?.nilIfBlank }.filter { seen.insert($0).inserted }
            .map { Category(remoteId: $0, name: $0, kind: .series) }
    }
    public func series() async throws -> [Series] { try await catalogue().series.map { $0.1.series } }
    public func seriesDetail(id: String) async throws -> SeriesDetail {
        guard let d = try await catalogue().series.first(where: { $0.0 == id })?.1 else { throw SourceError(.notFound, "No series \(id)") }
        return d
    }
    public nonisolated func epgUrls() -> [String] { guides }
}

extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}
