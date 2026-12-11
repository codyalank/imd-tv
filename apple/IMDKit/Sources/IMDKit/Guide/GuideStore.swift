import Foundation

/// The guide on disk: EPG sources, their XMLTV channels and programmes, channel links, name rules and the per-channel
/// guide/logo extras (ports of the guide tables and DAO queries of data/db, and of GuideRepository).
/// On tvOS it lives in Caches; a guide refresh rebuilds everything but manual links, offsets and custom logos.
public final class GuideStore: @unchecked Sendable {
    public let db: SQLiteDB
    /// The database file.
    public let path: String
    static let version = 1
    /// Bound parameters per `IN (…)` query (SQLite's default limit is 999).
    static let chunk = 900
    static let day: Int64 = 86_400_000
    static let minute: Int64 = 60_000

    public init(path: String) throws {
        self.path = path
        db = try SQLiteDB(path: path)
        let v = try db.query("PRAGMA user_version") { $0.int(0) ?? 0 }.first ?? 0
        if v != Self.version {
            try db.exec("""
                DROP TABLE IF EXISTS programme; DROP TABLE IF EXISTS epg_channel; DROP TABLE IF EXISTS epg_link;
                DROP TABLE IF EXISTS epg_source; DROP TABLE IF EXISTS name_rule; DROP TABLE IF EXISTS channel_guide;
                CREATE TABLE epg_source(id INTEGER PRIMARY KEY AUTOINCREMENT, provider TEXT NOT NULL, url TEXT NOT NULL,
                  priority INTEGER NOT NULL, offset_minutes INTEGER NOT NULL DEFAULT 0, last_fetched INTEGER, name TEXT,
                  last_status TEXT, origin TEXT NOT NULL DEFAULT 'PLAYLIST', gen INTEGER NOT NULL DEFAULT 0);
                CREATE INDEX epg_source_provider ON epg_source(provider);
                CREATE TABLE epg_channel(source_id INTEGER NOT NULL REFERENCES epg_source(id) ON DELETE CASCADE,
                  xmltv_id TEXT NOT NULL, display_name TEXT NOT NULL, normalised_name TEXT NOT NULL, icon TEXT,
                  PRIMARY KEY(source_id, xmltv_id, display_name));
                CREATE INDEX epg_channel_xmltv ON epg_channel(xmltv_id);
                CREATE TABLE programme(id INTEGER PRIMARY KEY AUTOINCREMENT, source_id INTEGER NOT NULL, channel_key TEXT NOT NULL,
                  start INTEGER NOT NULL, stop INTEGER NOT NULL, title TEXT NOT NULL, "desc" TEXT, episode_num TEXT, icon TEXT,
                  gen INTEGER NOT NULL DEFAULT 0, age_rating INTEGER);
                CREATE INDEX programme_key_start ON programme(channel_key, start);
                CREATE INDEX programme_source ON programme(source_id);
                CREATE TABLE epg_link(provider TEXT NOT NULL, channel TEXT NOT NULL, source_id INTEGER NOT NULL, xmltv_id TEXT NOT NULL,
                  manual INTEGER NOT NULL, PRIMARY KEY(provider, channel));
                CREATE INDEX epg_link_source ON epg_link(source_id);
                CREATE TABLE name_rule(id INTEGER PRIMARY KEY AUTOINCREMENT, provider TEXT NOT NULL, rule_order INTEGER NOT NULL,
                  enabled INTEGER NOT NULL, type TEXT NOT NULL, pattern TEXT NOT NULL, replacement TEXT);
                CREATE INDEX name_rule_provider ON name_rule(provider);
                CREATE TABLE channel_guide(provider TEXT NOT NULL, channel TEXT NOT NULL, epg_offset INTEGER, builtin_logo TEXT,
                  pack_logo TEXT, custom_logo TEXT, PRIMARY KEY(provider, channel));
                PRAGMA user_version = \(Self.version);
                """)
        }
    }

    /// Runs `body` holding the connection: a `transaction` that also returns a value.
    func inTransaction<T>(_ body: () throws -> T) throws -> T {
        var out: T?
        try db.transaction { out = try body() }
        return out!
    }

    func changes() throws -> Int { try db.query("SELECT changes()") { $0.int(0) ?? 0 }.first ?? 0 }

    static func placeholders(_ n: Int) -> String { Array(repeating: "?", count: n).joined(separator: ",") }

    // MARK: - EPG sources

    static let sourceCols = "id, provider, url, priority, offset_minutes, last_fetched, name, last_status, origin, gen"
    static func source(_ r: SQLiteDB.Row) -> EpgSource {
        EpgSource(id: r.int64(0) ?? 0, provider: r.text(1) ?? "", url: r.text(2) ?? "", priority: r.int(3) ?? 0,
                  offsetMinutes: r.int(4) ?? 0, lastFetched: r.int64(5), name: r.text(6), lastStatus: r.text(7),
                  origin: r.text(8) ?? EpgSource.originPlaylist, gen: r.int(9) ?? 0)
    }

    /// Adds a source; `priority` nil = after the provider's others. Returns it with its id.
    @discardableResult
    public func addSource(provider: String, url: String, priority: Int? = nil, offsetMinutes: Int = 0, name: String? = nil,
                          origin: String = EpgSource.originPlaylist) throws -> EpgSource {
        try inTransaction {
            let p = try priority ?? ((db.query("SELECT max(priority) FROM epg_source WHERE provider=?", [.text(provider)]) { $0.int(0) }.first ?? nil).map { $0 + 1 } ?? 0)
            try db.run("INSERT INTO epg_source(provider, url, priority, offset_minutes, name, origin) VALUES(?,?,?,?,?,?)",
                       [.text(provider), .text(url), .of(p), .of(offsetMinutes), .of(name), .text(origin)])
            let id = try db.query("SELECT last_insert_rowid()") { $0.int64(0) ?? 0 }.first ?? 0
            return EpgSource(id: id, provider: provider, url: url, priority: p, offsetMinutes: offsetMinutes, name: name, origin: origin)
        }
    }

    /// A provider's sources by priority.
    public func sources(provider: String) throws -> [EpgSource] {
        try db.query("SELECT \(Self.sourceCols) FROM epg_source WHERE provider=? ORDER BY priority, id", [.text(provider)], Self.source)
    }

    public func source(id: Int64) throws -> EpgSource? {
        try db.query("SELECT \(Self.sourceCols) FROM epg_source WHERE id=?", [.int(id)], Self.source).first
    }

    public func updateSource(_ s: EpgSource) throws {
        try db.run("""
            UPDATE epg_source SET provider=?, url=?, priority=?, offset_minutes=?, last_fetched=?, name=?, last_status=?, origin=?, gen=?
            WHERE id=?
            """, [.text(s.provider), .text(s.url), .of(s.priority), .of(s.offsetMinutes), .of(s.lastFetched), .of(s.name),
                  .of(s.lastStatus), .text(s.origin), .of(s.gen), .int(s.id)])
    }

    public func renameSource(id: Int64, name: String?) throws { try db.run("UPDATE epg_source SET name=? WHERE id=?", [.of(name), .int(id)]) }
    public func setSourceOffset(id: Int64, minutes: Int) throws { try db.run("UPDATE epg_source SET offset_minutes=? WHERE id=?", [.of(minutes), .int(id)]) }
    public func setSourceUrl(id: Int64, url: String) throws { try db.run("UPDATE epg_source SET url=? WHERE id=?", [.text(url), .int(id)]) }
    public func setSourceStatus(id: Int64, status: String?) throws { try db.run("UPDATE epg_source SET last_status=? WHERE id=?", [.of(status), .int(id)]) }

    /// Sets the providers' sources' priorities to their order in `ids`.
    public func reorderSources(_ ids: [Int64]) throws {
        try db.transaction { for (i, id) in ids.enumerated() { try db.run("UPDATE epg_source SET priority=? WHERE id=?", [.of(i), .int(id)]) } }
    }

    /// Deletes a source with its channels, programmes and the links to it.
    public func removeSource(id: Int64) throws {
        try db.transaction { try removeSourceLocked(id) }
    }

    func removeSourceLocked(_ id: Int64) throws {
        try db.run("DELETE FROM programme WHERE source_id=?", [.int(id)])
        try db.run("DELETE FROM epg_link WHERE source_id=?", [.int(id)])
        try db.run("DELETE FROM epg_channel WHERE source_id=?", [.int(id)])
        try db.run("DELETE FROM epg_source WHERE id=?", [.int(id)])
    }

    /// Everything of a provider (playlist deleted).
    public func removeProvider(_ provider: String) throws {
        try db.transaction {
            for s in try sources(provider: provider) { try removeSourceLocked(s.id) }
            let p = SQLiteDB.Value.text(provider)
            try db.run("DELETE FROM epg_link WHERE provider=?", [p])
            try db.run("DELETE FROM name_rule WHERE provider=?", [p])
            try db.run("DELETE FROM channel_guide WHERE provider=?", [p])
        }
    }

    // MARK: - XMLTV channels

    /// A source's XMLTV channels in import order.
    public func epgChannels(sourceId: Int64) throws -> [EpgChannelRow] {
        try db.query("SELECT source_id, xmltv_id, display_name, normalised_name, icon FROM epg_channel WHERE source_id=? ORDER BY rowid",
                     [.int(sourceId)]) {
            EpgChannelRow(sourceId: $0.int64(0) ?? 0, xmltvId: $0.text(1) ?? "", displayName: $0.text(2) ?? "",
                          normalisedName: $0.text(3) ?? "", icon: $0.text(4))
        }
    }

    public func insertEpgChannels(_ rows: [EpgChannelRow]) throws {
        try db.bulk("INSERT OR REPLACE INTO epg_channel VALUES(?,?,?,?,?)") { ins in
            for r in rows { try ins([.int(r.sourceId), .text(r.xmltvId), .text(r.displayName), .text(r.normalisedName), .of(r.icon)]) }
        }
    }

    /// As `insertEpgChannels`, inside a caller's transaction (`bulk` opens its own).
    func insertEpgChannelsLocked(_ rows: [EpgChannelRow]) throws {
        for r in rows {
            try db.run("INSERT OR REPLACE INTO epg_channel VALUES(?,?,?,?,?)",
                       [.int(r.sourceId), .text(r.xmltvId), .text(r.displayName), .text(r.normalisedName), .of(r.icon)])
        }
    }

    public func deleteEpgChannels(sourceId: Int64) throws { try db.run("DELETE FROM epg_channel WHERE source_id=?", [.int(sourceId)]) }

    // MARK: - Name rules

    public func nameRules(provider: String) throws -> [NameRule] {
        try db.query("SELECT id, provider, rule_order, enabled, type, pattern, replacement FROM name_rule WHERE provider=? ORDER BY rule_order, id",
                     [.text(provider)]) {
            NameRule(id: $0.int64(0) ?? 0, provider: $0.text(1) ?? "", order: $0.int(2) ?? 0, enabled: ($0.int(3) ?? 0) != 0,
                     type: NameRuleType(rawValue: $0.text(4) ?? "") ?? .builtin, pattern: $0.text(5) ?? "", replacement: $0.text(6))
        }
    }

    public func insertNameRules(_ rules: [NameRule]) throws {
        try db.bulk("INSERT INTO name_rule(provider, rule_order, enabled, type, pattern, replacement) VALUES(?,?,?,?,?,?)") { ins in
            for r in rules { try ins([.text(r.provider), .of(r.order), .of(r.enabled ? 1 : 0), .text(r.type.rawValue), .text(r.pattern), .of(r.replacement)]) }
        }
    }

    /// Replaces a provider's rules (the rule editor's save).
    public func replaceNameRules(provider: String, _ rules: [NameRule]) throws {
        try db.transaction {
            try db.run("DELETE FROM name_rule WHERE provider=?", [.text(provider)])
            for r in rules {
                try db.run("INSERT INTO name_rule(provider, rule_order, enabled, type, pattern, replacement) VALUES(?,?,?,?,?,?)",
                           [.text(provider), .of(r.order), .of(r.enabled ? 1 : 0), .text(r.type.rawValue), .text(r.pattern), .of(r.replacement)])
            }
        }
    }

    /// Gives a provider the built-in rules when it has no rules yet (a new playlist). Returns whether it added them.
    @discardableResult
    public func installDefaultNameRules(provider: String) throws -> Bool {
        guard try nameRules(provider: provider).isEmpty else { return false }
        try insertNameRules(NameRule.defaults(provider: provider))
        return true
    }

    // MARK: - Links

    static func link(_ r: SQLiteDB.Row) -> EpgLink {
        EpgLink(channelId: r.text(0) ?? "", sourceId: r.int64(1) ?? 0, xmltvId: r.text(2) ?? "", manual: (r.int(3) ?? 0) != 0)
    }

    public func links(provider: String) throws -> [EpgLink] {
        try db.query("SELECT channel, source_id, xmltv_id, manual FROM epg_link WHERE provider=?", [.text(provider)], Self.link)
    }

    public func link(provider: String, channel: String) throws -> EpgLink? {
        try db.query("SELECT channel, source_id, xmltv_id, manual FROM epg_link WHERE provider=? AND channel=?",
                     [.text(provider), .text(channel)], Self.link).first
    }

    public func links(provider: String, channels: [String]) throws -> [EpgLink] {
        var out: [EpgLink] = []
        for part in stride(from: 0, to: channels.count, by: Self.chunk).map({ Array(channels[$0..<min($0 + Self.chunk, channels.count)]) }) {
            out += try db.query("SELECT channel, source_id, xmltv_id, manual FROM epg_link WHERE provider=? AND channel IN (\(Self.placeholders(part.count)))",
                                [.text(provider)] + part.map { .text($0) }, Self.link)
        }
        return out
    }

    public func upsertLinks(provider: String, _ links: [EpgLink]) throws {
        try db.bulk("INSERT OR REPLACE INTO epg_link VALUES(?,?,?,?,?)") { ins in
            for l in links { try ins([.text(provider), .text(l.channelId), .int(l.sourceId), .text(l.xmltvId), .of(l.manual ? 1 : 0)]) }
        }
    }

    func upsertLinksLocked(provider: String, _ links: [EpgLink]) throws {
        for l in links {
            try db.run("INSERT OR REPLACE INTO epg_link VALUES(?,?,?,?,?)",
                       [.text(provider), .text(l.channelId), .int(l.sourceId), .text(l.xmltvId), .of(l.manual ? 1 : 0)])
        }
    }

    /// "Use guide from…": a manual link the matcher never touches.
    public func setManualLink(provider: String, channel: String, sourceId: Int64, xmltvId: String) throws {
        try upsertLinks(provider: provider, [EpgLink(channelId: channel, sourceId: sourceId, xmltvId: xmltvId, manual: true)])
    }

    /// #54 "Remove guide".
    public func setNoGuide(provider: String, channel: String) throws { try upsertLinks(provider: provider, [.noGuide(channel)]) }

    /// "Use automatic guide": drops the link; the next rematch makes an automatic one.
    public func deleteLink(provider: String, channel: String) throws {
        try db.run("DELETE FROM epg_link WHERE provider=? AND channel=?", [.text(provider), .text(channel)])
    }

    public func deleteAutoLinks(provider: String) throws { try db.run("DELETE FROM epg_link WHERE provider=? AND manual=0", [.text(provider)]) }
    public func deleteManualLinks(provider: String) throws { try db.run("DELETE FROM epg_link WHERE provider=? AND manual=1", [.text(provider)]) }

    // MARK: - Per-channel extras

    /// The channel's own EPG offset (nil = the source's).
    public func setChannelOffset(provider: String, channel: String, minutes: Int?) throws {
        try upsertExtra(provider, channel, column: "epg_offset", .of(minutes))
    }

    public func channelOffsets(provider: String) throws -> [String: Int] {
        Dictionary(try db.query("SELECT channel, epg_offset FROM channel_guide WHERE provider=? AND epg_offset IS NOT NULL", [.text(provider)]) {
            ($0.text(0) ?? "", $0.int(1) ?? 0)
        }, uniquingKeysWith: { a, _ in a })
    }

    /// The largest channel offset of a provider, in minutes (absolute).
    public func maxChannelOffset(provider: String) throws -> Int {
        try db.query("SELECT coalesce(max(abs(epg_offset)), 0) FROM channel_guide WHERE provider=?", [.text(provider)]) { $0.int(0) ?? 0 }.first ?? 0
    }

    func upsertExtra(_ provider: String, _ channel: String, column: String, _ value: SQLiteDB.Value) throws {
        try db.run("INSERT INTO channel_guide(provider, channel, \(column)) VALUES(?,?,?) ON CONFLICT(provider, channel) DO UPDATE SET \(column)=excluded.\(column)",
                   [.text(provider), .text(channel), value])
    }

    // MARK: - Programmes

    static let programmeCols = "id, source_id, channel_key, start, stop, title, \"desc\", episode_num, icon, gen, age_rating"
    static func programme(_ r: SQLiteDB.Row) -> EpgProgrammeRow {
        EpgProgrammeRow(id: r.int64(0) ?? 0, sourceId: r.int64(1) ?? 0, channelKey: r.text(2) ?? "", start: r.int64(3) ?? 0,
                        stop: r.int64(4) ?? 0, title: r.text(5) ?? "", desc: r.text(6), episodeNum: r.text(7), icon: r.text(8),
                        gen: r.int(9) ?? 0, ageRating: r.int(10))
    }

    /// One short transaction per call.
    public func insertProgrammes(_ rows: [EpgProgrammeRow]) throws {
        try db.bulk("INSERT INTO programme(source_id, channel_key, start, stop, title, \"desc\", episode_num, icon, gen, age_rating) VALUES(?,?,?,?,?,?,?,?,?,?)") { ins in
            for p in rows {
                try ins([.int(p.sourceId), .text(p.channelKey), .int(p.start), .int(p.stop), .text(p.title), .of(p.desc), .of(p.episodeNum),
                         .of(p.icon), .of(p.gen), .of(p.ageRating)])
            }
        }
    }

    /// All stored programme rows (every generation).
    public func programmeCount() throws -> Int { try db.query("SELECT count(*) FROM programme") { $0.int(0) ?? 0 }.first ?? 0 }

    /// Programmes of the shown generation the guide would show.
    public func shownProgrammeCount() throws -> Int {
        try db.query("SELECT count(*) FROM programme p WHERE gen = (SELECT gen FROM epg_source WHERE id = p.source_id)") { $0.int(0) ?? 0 }.first ?? 0
    }

    /// Shown programmes of `keys` overlapping [from, to), by key then start.
    public func window(keys: [String], from: Int64, to: Int64) throws -> [EpgProgrammeRow] {
        var out: [EpgProgrammeRow] = []
        for part in chunks(keys) {
            out += try db.query("""
                SELECT \(Self.programmeCols) FROM programme WHERE channel_key IN (\(Self.placeholders(part.count))) AND stop > ? AND start < ?
                  AND gen = (SELECT gen FROM epg_source WHERE id = programme.source_id) ORDER BY channel_key, start
                """, part.map { .text($0) } + [.int(from), .int(to)], Self.programme)
        }
        return out
    }

    func chunks(_ a: [String]) -> [[String]] {
        stride(from: 0, to: a.count, by: Self.chunk).map { Array(a[$0..<min($0 + Self.chunk, a.count)]) }
    }

    /// Guide channel keys whose last programme hasn't finished by `now`. The latest start per channel comes from the
    /// (channel_key, start) index alone, then one row per channel: a full scan of every programme is far slower.
    public func liveKeys(now: Int64) throws -> Set<String> {
        Set(try db.query("""
            SELECT p.channel_key FROM (SELECT channel_key, MAX(start) AS s FROM programme GROUP BY channel_key) m
              JOIN programme p ON p.channel_key = m.channel_key AND p.start = m.s WHERE p.stop > ? GROUP BY p.channel_key
            """, [.int(now)]) { $0.text(0) ?? "" })
    }

    /// Deletes programmes that ended before `t` (keep `pastDays` of catch-up: `t = now - pastDays * day`).
    public func pruneProgrammes(before t: Int64) throws { try db.run("DELETE FROM programme WHERE stop < ?", [.int(t)]) }

    public func deleteProgrammes(sourceId: Int64) throws { try db.run("DELETE FROM programme WHERE source_id=?", [.int(sourceId)]) }

    /// Up to `limit` rows of `sourceId` from generations other than `keep`; returns how many went. Small, so short.
    func deleteOtherGens(sourceId: Int64, keep: Int, limit: Int) throws -> Int {
        try inTransaction {
            try db.run("DELETE FROM programme WHERE id IN (SELECT id FROM programme WHERE source_id=? AND gen != ? LIMIT ?)",
                       [.int(sourceId), .of(keep), .of(limit)])
            return try changes()
        }
    }

    /// Clear guide data: programmes, XMLTV channels and automatic links go; manual links stay (port of clearGuide).
    public func clearGuide() throws {
        try db.transaction {
            try db.run("DELETE FROM programme")
            try db.run("DELETE FROM epg_channel")
            try db.run("DELETE FROM epg_link WHERE manual = 0")
            try db.run("UPDATE epg_source SET last_status = NULL, last_fetched = NULL")
        }
    }

    /// Changes whenever an import, a rematch or a source offset changes, so open guides know to reload.
    public func guideVersion() throws -> Int64 {
        try db.query("""
            SELECT coalesce((SELECT max(last_fetched) FROM epg_source), 0) + (SELECT count(*) FROM epg_link)
              + (SELECT coalesce(sum(offset_minutes), 0) FROM epg_source)
            """) { $0.int64(0) ?? 0 }.first ?? 0
    }

    // MARK: - Guide queries (port of GuideRepository)

    /// channel id → (programme key, offset ms) for the linked ones.
    func linkedKeys(provider: String, channels: [String]) throws -> [String: (key: String, offset: Int64)] {
        let links = Dictionary(try links(provider: provider, channels: channels).map { ($0.channelId, $0) }, uniquingKeysWith: { a, _ in a })
        let sources = Dictionary(try sources(provider: provider).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let overrides = try channelOffsets(provider: provider)
        var out: [String: (key: String, offset: Int64)] = [:]
        for c in channels {
            guard let l = links[c], let s = sources[l.sourceId] else { continue }
            out[c] = (epgChannelKey(l.sourceId, l.xmltvId), Int64(effectiveOffsetMinutes(channelOverride: overrides[c], source: s)) * Self.minute)
        }
        return out
    }

    /// Catch-up (#75): each guide channel of `sourceId` and the longest archive (days) of the channels linked to it;
    /// `channelDays` is channel remote id → archive days.
    public func archiveDays(provider: String, sourceId: Int64, channelDays: [String: Int]) throws -> [String: Int] {
        var out: [String: Int] = [:]
        for l in try links(provider: provider) where l.sourceId == sourceId && !l.isNoGuide {
            guard let d = channelDays[l.channelId] else { continue }
            out[l.xmltvId] = max(out[l.xmltvId] ?? 0, d)
        }
        return out
    }

    /// Catch-up search (#75): programmes on `channels` over by `now` and ending after `from`, whose title holds `text`,
    /// newest first, at most `limit`; on each channel's clock.
    public func searchPast(provider: String, channels: [String], text: String, from: Int64, now: Int64, limit: Int = 300) throws -> [GuideSearchHit] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let linked = try linkedKeys(provider: provider, channels: channels)
        var byKey: [String: [(String, Int64)]] = [:]
        for c in channels { if let ko = linked[c] { byKey[ko.key, default: []].append((c, ko.offset)) } }
        if byKey.isEmpty { return [] }
        let slack = byKey.values.flatMap { $0.map { abs($0.1) } }.max() ?? 0
        let like = "%" + trimmed.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
        var rows: [EpgProgrammeRow] = []
        for part in chunks(Array(byKey.keys)) {
            rows += try db.query("""
                SELECT \(Self.programmeCols) FROM programme WHERE channel_key IN (\(Self.placeholders(part.count))) AND stop > ? AND stop <= ?
                  AND title LIKE ? ESCAPE '\\' AND gen = (SELECT gen FROM epg_source WHERE id = programme.source_id) ORDER BY start DESC LIMIT ?
                """, part.map { .text($0) } + [.int(from - slack), .int(now + slack), .text(like), .of(limit)], Self.programme)
        }
        var hits: [GuideSearchHit] = []
        for p in rows {
            for (c, off) in byKey[p.channelKey] ?? [] {
                let s = Self.shown(p, off)
                if s.stop <= now && s.stop > from { hits.append(GuideSearchHit(channelId: c, programme: s)) }
            }
        }
        return Array(hits.sorted { $0.programme.start > $1.programme.start }.prefix(limit))
    }

    static func shown(_ p: EpgProgrammeRow, _ off: Int64) -> GuideProgramme {
        GuideProgramme(title: p.title, desc: p.desc, episodeNum: p.episodeNum, start: p.start + off, stop: p.stop + off,
                       ageRating: p.ageRating, icon: p.icon)
    }

    /// Programmes overlapping [from, to) per channel id (`Channel.remoteId`), in start order, on each channel's clock.
    /// Unlinked channels are absent.
    public func programmes(provider: String, channels: [String], from: Int64, to: Int64) throws -> [String: [GuideProgramme]] {
        let offsets = try linkedKeys(provider: provider, channels: channels)
        if offsets.isEmpty { return [:] }
        let slack = offsets.values.map { abs($0.offset) }.max() ?? 0
        let keys = Array(Set(offsets.values.map(\.key)))
        let byKey = Dictionary(grouping: try window(keys: keys, from: from - slack, to: to + slack), by: \.channelKey)
        return offsets.mapValues { ko in
            (byKey[ko.key] ?? []).map { Self.shown($0, ko.offset) }.filter { $0.stop > from && $0.start < to }.guideSorted(by: \.start)
        }
    }

    public func programmes(provider: String, channels: [Channel], from: Int64, to: Int64) throws -> [String: [GuideProgramme]] {
        try programmes(provider: provider, channels: channels.map(\.remoteId), from: from, to: to)
    }

    /// What is on each channel at `at`, and the programme after it (looked for up to `horizon` ms ahead).
    public func nowNext(provider: String, channels: [String], at: Int64, horizon: Int64 = 86_400_000) throws -> [String: GuideNowNext] {
        try programmes(provider: provider, channels: channels, from: at, to: at + horizon).mapValues { ps in
            let now = ps.first { $0.start <= at && $0.stop > at }
            let next = ps.first { $0.start >= (now?.stop ?? at) && $0 != now }
            return GuideNowNext(now: now, next: next)
        }
    }

    public func nowNext(provider: String, channel: String, at: Int64) throws -> GuideNowNext {
        try nowNext(provider: provider, channels: [channel], at: at)[channel] ?? GuideNowNext(now: nil, next: nil)
    }

    /// Search: programmes on `channels` still to end by `now` whose title (or, with `includeDescription`, description) holds
    /// `text`, soonest first, at most `limit`. `startingBetween` limits the start (SportsHub). One hit per channel showing it.
    public func search(provider: String, channels: [String], text: String, now: Int64, limit: Int = 100,
                       includeDescription: Bool = false, startingBetween: ClosedRange<Int64>? = nil) throws -> [GuideSearchHit] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let linked = try linkedKeys(provider: provider, channels: channels)
        var byKey: [String: [(String, Int64)]] = [:]
        for c in channels { if let ko = linked[c] { byKey[ko.key, default: []].append((c, ko.offset)) } }
        if byKey.isEmpty { return [] }
        let like = "%" + trimmed.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
        let match = includeDescription ? "(title LIKE ? ESCAPE '\\' OR \"desc\" LIKE ? ESCAPE '\\')" : "title LIKE ? ESCAPE '\\'"
        var rows: [EpgProgrammeRow] = []
        for part in chunks(Array(byKey.keys)) {
            var args: [SQLiteDB.Value] = part.map { .text($0) } + [.int(now), .text(like)]
            if includeDescription { args.append(.text(like)) }
            var range = ""
            if let r = startingBetween { range = " AND start BETWEEN ? AND ?"; args += [.int(r.lowerBound), .int(r.upperBound)] }
            args.append(.of(limit))
            rows += try db.query("""
                SELECT \(Self.programmeCols) FROM programme WHERE channel_key IN (\(Self.placeholders(part.count))) AND stop > ? AND \(match)\(range)
                  AND gen = (SELECT gen FROM epg_source WHERE id = programme.source_id) ORDER BY start LIMIT ?
                """, args, Self.programme)
        }
        var hits: [GuideSearchHit] = []
        for p in rows.guideSorted(by: \.start) {
            for (c, off) in byKey[p.channelKey] ?? [] { hits.append(GuideSearchHit(channelId: c, programme: Self.shown(p, off))) }
        }
        return Array(hits.guideSorted(by: \.programme.start).prefix(limit))
    }

    // MARK: - Logos

    /// The per-channel logos the store knows (pack, tv-logos, hand-picked, the linked guide channel's icon).
    public func channelLogos(provider: String) throws -> [String: ChannelLogos] {
        var out: [String: ChannelLogos] = [:]
        for (c, l) in try db.query("SELECT channel, builtin_logo, pack_logo, custom_logo FROM channel_guide WHERE provider=?", [.text(provider)], {
            ($0.text(0) ?? "", ChannelLogos(customLogo: $0.text(3), builtinLogo: $0.text(1), packLogo: $0.text(2)))
        }) { out[c] = l }
        for (c, icon) in try db.query("""
            SELECT l.channel, nullif(e.icon, '') FROM epg_link l JOIN epg_channel e ON e.source_id = l.source_id AND e.xmltv_id = l.xmltv_id
            WHERE l.provider = ? AND nullif(e.icon, '') IS NOT NULL ORDER BY e.rowid
            """, [.text(provider)], { ($0.text(0) ?? "", $0.text(1)) }) where out[c]?.epgLogo == nil {
            out[c, default: ChannelLogos()].epgLogo = icon
        }
        return out
    }

    public func channelLogos(provider: String, channel: String) throws -> ChannelLogos {
        try channelLogos(provider: provider)[channel] ?? ChannelLogos()
    }

    func setLogo(_ provider: String, _ channel: String, column: String, _ value: String?) throws {
        try upsertExtra(provider, channel, column: column, .of(value))
    }

    public func setBuiltinLogo(provider: String, channel: String, path: String?) throws { try setLogo(provider, channel, column: "builtin_logo", path) }
    public func setPackLogo(provider: String, channel: String, path: String?) throws { try setLogo(provider, channel, column: "pack_logo", path) }
    public func setCustomLogo(provider: String, channel: String, logo: String?) throws { try setLogo(provider, channel, column: "custom_logo", logo) }
    public func clearPackLogos(provider: String) throws { try db.run("UPDATE channel_guide SET pack_logo = NULL WHERE provider=?", [.text(provider)]) }

    /// Every hand-picked logo in use (any provider).
    public func customLogos() throws -> [String] {
        try db.query("SELECT custom_logo FROM channel_guide WHERE custom_logo IS NOT NULL") { $0.text(0) ?? "" }
    }

    /// Distinct pack images in use by a provider's channels.
    public func packCount(provider: String) throws -> Int {
        try db.query("SELECT count(DISTINCT pack_logo) FROM channel_guide WHERE provider=? AND pack_logo IS NOT NULL", [.text(provider)]) { $0.int(0) ?? 0 }.first ?? 0
    }
}
