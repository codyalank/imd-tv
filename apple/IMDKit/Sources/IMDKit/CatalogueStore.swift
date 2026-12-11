import Foundation

/// The synced catalogue on disk. On tvOS it lives in Caches (the system may purge it; a resync rebuilds it),
/// so nothing here is the only copy of anything the user made: favourites and order live in settings.
public final class CatalogueStore: @unchecked Sendable {
    public let db: SQLiteDB
    static let version = 1

    public init(path: String) throws {
        db = try SQLiteDB(path: path)
        let v = try db.query("PRAGMA user_version") { $0.int(0) ?? 0 }.first ?? 0
        if v != Self.version {
            try db.exec("""
                DROP TABLE IF EXISTS channel; DROP TABLE IF EXISTS category; DROP TABLE IF EXISTS sync;
                CREATE TABLE category(provider TEXT NOT NULL, kind TEXT NOT NULL, remote_id TEXT NOT NULL, name TEXT NOT NULL,
                  sort INTEGER NOT NULL, PRIMARY KEY(provider, kind, remote_id));
                CREATE TABLE channel(provider TEXT NOT NULL, remote_id TEXT NOT NULL, category TEXT, name TEXT NOT NULL, logo TEXT,
                  number INTEGER, tvg_id TEXT, url TEXT NOT NULL, drm_type TEXT, drm_key TEXT, archive_days INTEGER, catchup TEXT,
                  sort INTEGER NOT NULL, PRIMARY KEY(provider, remote_id));
                CREATE INDEX channel_cat ON channel(provider, category, sort);
                CREATE TABLE sync(provider TEXT PRIMARY KEY, at INTEGER NOT NULL, channels INTEGER NOT NULL, skipped INTEGER NOT NULL);
                PRAGMA user_version = \(Self.version);
                """)
        }
        try Self.createVodTables(db)
    }

    public struct SyncInfo: Equatable, Sendable { public var at: Date; public var channels: Int; public var skipped: Int }

    /// Replaces a provider's live catalogue with what `source` lists now. `stages`: the loading screen's (1.1.0 port).
    @discardableResult
    public func syncLive(provider: String, from source: PlaylistSource, stages: SyncStageReporter? = nil) async throws -> SyncInfo {
        stages?.willFetch(.live)
        let cats = try await source.liveCategories()
        stages?.fetchedCategories(.live)
        let chans = try await source.liveChannels()
        let skipped = try await source.skipped()
        stages?.progress(.live, done: chans.count, total: chans.count)
        try replaceLive(provider: provider, categories: cats, channels: chans)
        stages?.loaded(.live, chans.count)
        let info = SyncInfo(at: Date(), channels: chans.count, skipped: skipped)
        try db.run("INSERT OR REPLACE INTO sync VALUES(?,?,?,?)",
                   [.text(provider), .int(Int64(info.at.timeIntervalSince1970)), .of(info.channels), .of(info.skipped)])
        return info
    }

    public func replaceLive(provider: String, categories: [Category], channels: [Channel]) throws {
        let p = SQLiteDB.Value.text(provider)
        try db.transaction {
            try db.run("DELETE FROM category WHERE provider=? AND kind='live'", [p])
            try db.run("DELETE FROM channel WHERE provider=?", [p])
        }
        try db.bulk("INSERT OR IGNORE INTO category VALUES(?,?,?,?,?)") { ins in
            for (i, c) in categories.enumerated() { try ins([p, .text(c.kind.rawValue), .text(c.remoteId), .text(c.name), .of(i)]) }
        }
        try db.bulk("INSERT OR IGNORE INTO channel VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)") { ins in
            for (i, c) in channels.enumerated() {
                try ins([p, .text(c.remoteId), .of(c.categoryRemoteId), .text(c.name), .of(c.logo), .of(c.number), .of(c.tvgId),
                         .text(c.streamUrl), .of(c.drm?.type), .of(c.drm?.key), .of(c.archiveDays), .of(c.catchupSource), .of(i)])
            }
        }
    }

    public func lastSync(provider: String) throws -> SyncInfo? {
        try db.query("SELECT at, channels, skipped FROM sync WHERE provider=?", [.text(provider)]) {
            SyncInfo(at: Date(timeIntervalSince1970: TimeInterval($0.int64(0) ?? 0)), channels: $0.int(1) ?? 0, skipped: $0.int(2) ?? 0)
        }.first
    }

    /// Live categories that hold at least one channel, in the provider's order.
    public func liveCategories(provider: String) throws -> [Category] {
        try db.query("""
            SELECT c.remote_id, c.name FROM category c WHERE c.provider=?1 AND c.kind='live'
              AND EXISTS(SELECT 1 FROM channel h WHERE h.provider=?1 AND h.category=c.remote_id) ORDER BY c.sort
            """, [.text(provider)]) { Category(remoteId: $0.text(0) ?? "", name: $0.text(1) ?? "", kind: .live) }
    }

    static let channelCols = "remote_id, category, name, logo, number, tvg_id, url, drm_type, drm_key, archive_days, catchup"

    static func channel(_ r: SQLiteDB.Row) -> Channel {
        Channel(remoteId: r.text(0) ?? "", categoryRemoteId: r.text(1), name: r.text(2) ?? "", logo: r.text(3), number: r.int(4),
                tvgId: r.text(5), streamUrl: r.text(6) ?? "", drm: r.text(7).map { Drm(type: $0, key: r.text(8)) },
                archiveDays: r.int(9), catchupSource: r.text(10))
    }

    /// A category's channels (nil = all), in the provider's order.
    public func channels(provider: String, category: String?) throws -> [Channel] {
        if let category {
            return try db.query("SELECT \(Self.channelCols) FROM channel WHERE provider=? AND category=? ORDER BY sort",
                                [.text(provider), .text(category)], Self.channel)
        }
        return try db.query("SELECT \(Self.channelCols) FROM channel WHERE provider=? ORDER BY sort", [.text(provider)], Self.channel)
    }

    public func search(provider: String, _ text: String, limit: Int = 200) throws -> [Channel] {
        let like = "%" + text.replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
        return try db.query("SELECT \(Self.channelCols) FROM channel WHERE provider=? AND name LIKE ? ESCAPE '\\' ORDER BY sort LIMIT ?",
                            [.text(provider), .text(like), .of(limit)], Self.channel)
    }

    public func removeProvider(_ provider: String) throws {
        let p = SQLiteDB.Value.text(provider)
        try db.transaction {
            try db.run("DELETE FROM category WHERE provider=?", [p])
            try db.run("DELETE FROM channel WHERE provider=?", [p])
            try db.run("DELETE FROM sync WHERE provider=?", [p])
        }
        try removeVod(provider: provider)
    }
}
