import Foundation

/// A movie or a series as the Movies/Series screens show it (VodItem.kt). `streamUrl` is nil for a series.
public struct VodTitle: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var id: String { kind.rawValue + "\u{1}" + remoteId }
    public var kind: Kind
    public var remoteId: String
    /// "" = Uncategorised (the provider gave none, or one it doesn't list).
    public var categoryRemoteId: String
    public var name: String
    public var poster: String?
    public var year: Int?
    public var rating: Double?
    public var streamUrl: String?
    public var added: Int64?
    public init(kind: Kind, remoteId: String, categoryRemoteId: String, name: String, poster: String?, year: Int?, rating: Double?,
                streamUrl: String?, added: Int64? = nil) {
        self.kind = kind; self.remoteId = remoteId; self.categoryRemoteId = categoryRemoteId; self.name = name; self.poster = poster
        self.year = year; self.rating = rating; self.streamUrl = streamUrl; self.added = added
    }
}

/// A VOD category with how many titles it holds (RailCategory).
public struct VodCategory: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { remoteId }
    public var remoteId: String
    public var name: String
    public var count: Int
    public init(remoteId: String, name: String, count: Int) { self.remoteId = remoteId; self.name = name; self.count = count }
}

/// Movies/Series in the catalogue store (CatalogueSync.syncMovies/syncSeries + MovieDao/SeriesDao). Categories share the
/// `category` table (kind 'movie' / 'series'); episodes are not stored: the detail page asks the provider.
public extension CatalogueStore {
    /// The category of titles without a known one (CatalogueSync.UNCATEGORISED).
    static let uncategorised = ""
    static let rowLimit = 30
    static let gridLimit = 600

    static func createVodTables(_ db: SQLiteDB) throws {
        try db.exec("""
            CREATE TABLE IF NOT EXISTS movie(provider TEXT NOT NULL, remote_id TEXT NOT NULL, category TEXT NOT NULL, name TEXT NOT NULL,
              poster TEXT, year INTEGER, rating REAL, url TEXT, added INTEGER, sort INTEGER NOT NULL, PRIMARY KEY(provider, remote_id));
            CREATE INDEX IF NOT EXISTS movie_cat ON movie(provider, category, sort);
            CREATE TABLE IF NOT EXISTS series(provider TEXT NOT NULL, remote_id TEXT NOT NULL, category TEXT NOT NULL, name TEXT NOT NULL,
              poster TEXT, year INTEGER, rating REAL, added INTEGER, sort INTEGER NOT NULL, PRIMARY KEY(provider, remote_id));
            CREATE INDEX IF NOT EXISTS series_cat ON series(provider, category, sort);
            CREATE TABLE IF NOT EXISTS vod_sync(provider TEXT NOT NULL, kind TEXT NOT NULL, at INTEGER NOT NULL, items INTEGER NOT NULL,
              PRIMARY KEY(provider, kind));
            """)
    }

    private static func table(_ kind: Kind) -> String { kind == .series ? "series" : "movie" }

    /// Replaces a provider's movies with what `source` lists now; returns how many.
    @discardableResult
    func syncMovies(provider: String, from source: PlaylistSource, stages: SyncStageReporter? = nil) async throws -> Int {
        stages?.willFetch(.movie)
        let cats = try await source.vodCategories()
        stages?.fetchedCategories(.movie)
        let movies = try await source.movies()
        let titles = movies.map { VodTitle(kind: .movie, remoteId: $0.remoteId, categoryRemoteId: $0.categoryRemoteId ?? Self.uncategorised,
                                           name: $0.name, poster: $0.poster, year: $0.year, rating: $0.rating, streamUrl: $0.streamUrl, added: $0.added) }
        let n = try replaceVod(provider: provider, kind: .movie, categories: cats, titles: titles)
        stages?.loaded(.movie, n)
        return n
    }

    @discardableResult
    func syncSeries(provider: String, from source: PlaylistSource, stages: SyncStageReporter? = nil) async throws -> Int {
        stages?.willFetch(.series)
        let cats = try await source.seriesCategories()
        stages?.fetchedCategories(.series)
        let series = try await source.series()
        let titles = series.map { VodTitle(kind: .series, remoteId: $0.remoteId, categoryRemoteId: $0.categoryRemoteId ?? Self.uncategorised,
                                           name: $0.name, poster: $0.poster, year: $0.year, rating: $0.rating, streamUrl: nil, added: $0.added) }
        let n = try replaceVod(provider: provider, kind: .series, categories: cats, titles: titles)
        stages?.loaded(.series, n)
        return n
    }

    /// Titles whose category the provider doesn't list go to Uncategorised (added last, only when needed). Duplicate ids keep the first.
    @discardableResult
    func replaceVod(provider: String, kind: Kind, categories: [Category], titles: [VodTitle]) throws -> Int {
        let p = SQLiteDB.Value.text(provider), k = SQLiteDB.Value.text(kind.rawValue)
        var known = Set<String>()
        var cats: [Category] = []
        for c in categories where c.remoteId != Self.uncategorised && known.insert(c.remoteId).inserted { cats.append(c) }
        var seen = Set<String>()
        let unique = titles.filter { seen.insert($0.remoteId).inserted }.map { t -> VodTitle in
            var t = t
            if !known.contains(t.categoryRemoteId) { t.categoryRemoteId = Self.uncategorised }
            return t
        }
        if unique.contains(where: { $0.categoryRemoteId == Self.uncategorised }) {
            cats.append(Category(remoteId: Self.uncategorised, name: "Uncategorised", kind: kind))
        }
        let table = Self.table(kind)
        try db.transaction {
            try db.run("DELETE FROM category WHERE provider=? AND kind=?", [p, k])
            try db.run("DELETE FROM \(table) WHERE provider=?", [p])
        }
        try db.bulk("INSERT OR IGNORE INTO category VALUES(?,?,?,?,?)") { ins in
            for (i, c) in cats.enumerated() { try ins([p, k, .text(c.remoteId), .text(c.name), .of(i)]) }
        }
        if kind == .series {
            try db.bulk("INSERT OR IGNORE INTO series VALUES(?,?,?,?,?,?,?,?,?)") { ins in
                for (i, t) in unique.enumerated() {
                    try ins([p, .text(t.remoteId), .text(t.categoryRemoteId), .text(t.name), .of(t.poster), .of(t.year), .of(t.rating), .of(t.added), .of(i)])
                }
            }
        } else {
            try db.bulk("INSERT OR IGNORE INTO movie VALUES(?,?,?,?,?,?,?,?,?,?)") { ins in
                for (i, t) in unique.enumerated() {
                    try ins([p, .text(t.remoteId), .text(t.categoryRemoteId), .text(t.name), .of(t.poster), .of(t.year), .of(t.rating),
                             .of(t.streamUrl), .of(t.added), .of(i)])
                }
            }
        }
        try db.run("INSERT OR REPLACE INTO vod_sync VALUES(?,?,?,?)", [p, k, .int(Int64(Date().timeIntervalSince1970)), .of(unique.count)])
        return unique.count
    }

    /// When this kind was last synced, nil = never (or the store was purged).
    /// Items stored at the last sync of `kind` (vod_sync.items); 0 when never synced.
    func vodItems(provider: String, kind: Kind) throws -> Int {
        try db.query("SELECT items FROM vod_sync WHERE provider=? AND kind=?", [.text(provider), .text(kind.rawValue)]) { $0.int(0) ?? 0 }.first ?? 0
    }

    func lastVodSync(provider: String, kind: Kind) throws -> Date? {
        try db.query("SELECT at FROM vod_sync WHERE provider=? AND kind=?", [.text(provider), .text(kind.rawValue)]) {
            Date(timeIntervalSince1970: TimeInterval($0.int64(0) ?? 0))
        }.first
    }

    /// Categories with at least one title, in the provider's order, with their counts.
    func vodCategories(provider: String, kind: Kind) throws -> [VodCategory] {
        try db.query("""
            SELECT c.remote_id, c.name, n.n FROM category c
              JOIN (SELECT category, count(*) AS n FROM \(Self.table(kind)) WHERE provider=?1 GROUP BY category) n ON n.category = c.remote_id
              WHERE c.provider=?1 AND c.kind=?2 ORDER BY c.sort
            """, [.text(provider), .text(kind.rawValue)]) { VodCategory(remoteId: $0.text(0) ?? "", name: $0.text(1) ?? "", count: $0.int(2) ?? 0) }
    }

    private static func cols(_ kind: Kind) -> String {
        kind == .series ? "remote_id, category, name, poster, year, rating, NULL, added" : "remote_id, category, name, poster, year, rating, url, added"
    }

    private static func title(_ kind: Kind) -> (SQLiteDB.Row) -> VodTitle {
        { r in VodTitle(kind: kind, remoteId: r.text(0) ?? "", categoryRemoteId: r.text(1) ?? "", name: r.text(2) ?? "", poster: r.text(3),
                        year: r.int(4), rating: r.double(5), streamUrl: r.text(6), added: r.int64(7)) }
    }

    private static func order(_ sort: VodSort) -> String {
        switch sort {
        case .PLAYLIST: "sort"
        case .AZ: "name COLLATE NOCASE, sort"
        case .ADDED: "coalesce(added, 0) DESC, sort"
        }
    }

    /// A category's titles (nil = every category), Settings › Movies & Series › Sort by.
    func vodTitles(provider: String, kind: Kind, category: String?, sort: VodSort = .PLAYLIST, limit: Int = CatalogueStore.rowLimit) throws -> [VodTitle] {
        var sql = "SELECT \(Self.cols(kind)) FROM \(Self.table(kind)) WHERE provider=?"
        var args: [SQLiteDB.Value] = [.text(provider)]
        if let category { sql += " AND category=?"; args.append(.text(category)) }
        sql += " ORDER BY \(Self.order(sort)) LIMIT ?"
        args.append(.of(limit))
        return try db.query(sql, args, Self.title(kind))
    }

    /// The titles with these ids, in the order asked (missing ones left out).
    func vodTitles(provider: String, kind: Kind, ids: [String]) throws -> [VodTitle] {
        guard !ids.isEmpty else { return [] }
        var byId: [String: VodTitle] = [:]
        // SQLite's default host-parameter limit is 999 (older builds): chunk.
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(ids.count, start + 500)])
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for t in try db.query("SELECT \(Self.cols(kind)) FROM \(Self.table(kind)) WHERE provider=? AND remote_id IN (\(marks))",
                                  [.text(provider)] + chunk.map { .text($0) }, Self.title(kind)) { byId[t.remoteId] = t }
        }
        return ids.compactMap { byId[$0] }
    }

    /// Titles whose name holds every word of `text` (any order, case-insensitive), in one category or all.
    func searchVod(provider: String, kind: Kind, category: String?, _ text: String, limit: Int = CatalogueStore.gridLimit) throws -> [VodTitle] {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        var sql = "SELECT \(Self.cols(kind)) FROM \(Self.table(kind)) WHERE provider=?"
        var args: [SQLiteDB.Value] = [.text(provider)]
        if let category { sql += " AND category=?"; args.append(.text(category)) }
        for w in words {
            sql += " AND name LIKE ? ESCAPE '\\'"
            args.append(.text("%" + w.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_") + "%"))
        }
        sql += " ORDER BY sort LIMIT ?"
        args.append(.of(limit))
        return try db.query(sql, args, Self.title(kind))
    }

    /// Playlist › Movies/Series switched off: drop what was loaded of that kind (Android stopLoading → sync.clear).
    public func clearVod(provider: String, kind: Kind) throws {
        guard kind != .live else { return }
        let p = SQLiteDB.Value.text(provider), k = SQLiteDB.Value.text(kind.rawValue)
        try db.transaction {
            try db.run("DELETE FROM category WHERE provider=? AND kind=?", [p, k])
            try db.run(kind == .movie ? "DELETE FROM movie WHERE provider=?" : "DELETE FROM series WHERE provider=?", [p])
            try db.run("DELETE FROM vod_sync WHERE provider=? AND kind=?", [p, k])
        }
    }

    func removeVod(provider: String) throws {
        let p = SQLiteDB.Value.text(provider)
        try db.transaction {
            try db.run("DELETE FROM category WHERE provider=? AND kind IN ('movie','series')", [p])
            try db.run("DELETE FROM movie WHERE provider=?", [p])
            try db.run("DELETE FROM series WHERE provider=?", [p])
            try db.run("DELETE FROM vod_sync WHERE provider=?", [p])
        }
    }
}
