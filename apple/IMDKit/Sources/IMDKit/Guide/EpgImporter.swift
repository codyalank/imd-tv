import Foundation

/// Downloads one XMLTV source and replaces its channels and programmes, so a failed or truncated download leaves the
/// previous guide intact. Streams end to end: spooled to a temp file, gunzipped and parsed in chunks.
public final class EpgImporter: @unchecked Sendable {
    let store: GuideStore
    let http: HTTP
    let now: @Sendable () -> Int64
    /// Seconds to wait before each retry after a DNS miss.
    let retryWaits: [Double]
    let sink: ([EpgProgrammeRow]) throws -> Void

    /// - Parameter programmeSink: test seam, receives each programme batch. Defaults to inserting it.
    public init(store: GuideStore, http: HTTP = HTTP(), now: @escaping @Sendable () -> Int64 = guideNowMs,
                retryWaits: [Double] = [2, 5], programmeSink: (([EpgProgrammeRow]) throws -> Void)? = nil) {
        self.store = store; self.http = http; self.now = now; self.retryWaits = retryWaits
        self.sink = programmeSink ?? { try store.insertProgrammes($0) }
    }

    public static let tag = "IptvEpg"
    static let day: Int64 = 86_400_000

    /// Xtream EPG URLs carry the username and password in the query.
    public static func logUrl(_ url: String) -> String { url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url }

    /// Rule-free normalisation stored on `epg_channel`; EpgMatcher applies the provider's rules itself.
    static func simpleNormalise(_ name: String) -> String {
        NameNormaliser.whitespace.replaceLiteral(name.lowercased(), " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Imports `source`, keeping programmes from `pastDays` ago to `daysToKeep` ahead. `login` fills the URL's
    /// USER_TOKEN/PASS_TOKEN placeholders. Returns the number of programmes stored.
    @discardableResult
    public func importSource(_ source: EpgSource, login: Login? = nil, daysToKeep: Int = 7, pastDays: Int = 1, batchSize: Int = 2000) async throws -> Int {
        let t = now()
        let from = t - Int64(pastDays) * Self.day
        let to = t + Int64(daysToKeep) * Self.day
        let raw = withLogin(source.url, login)
        guard let url = URL(string: raw) else { throw SourceError(.badResponse, "Bad EPG URL") }
        // Spool to a temp file first so the database is never held during network I/O.
        let file = try await download(url)
        defer { try? FileManager.default.removeItem(at: file) }
        // The generation from the database: a caller's copy of the source may be older than the last import.
        guard let shown = try store.source(id: source.id)?.gen else { return 0 }
        return try await GuideWork.run { [self] in
            try importFile(source, shown: shown, file: file, from: from, to: to, t: t, batchSize: max(1, batchSize))
        }
    }

    func download(_ url: URL) async throws -> URL {
        var waits = retryWaits[...]
        while true {
            do {
                let (tmp, resp) = try await http.session.download(for: http.request(url))
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(code) else {
                    try? FileManager.default.removeItem(at: tmp)
                    throw SourceError(.http(code), "EPG request failed: HTTP \(code)")
                }
                let mine = FileManager.default.temporaryDirectory.appendingPathComponent("epg-\(UUID().uuidString).xml")
                try FileManager.default.moveItem(at: tmp, to: mine)
                return mine
            } catch let e as URLError where e.code == .cannotFindHost || e.code == .dnsLookupFailed {
                // A DNS miss is often momentary ("Unable to resolve host epgshare01.online", fine seconds later).
                guard let wait = waits.popFirst() else { throw e }
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    /// Writes the next programme generation in `batchSize` batches, each its own short transaction, then switches the
    /// source to it in one small transaction and drops the old one in small deletes: other writes never wait behind a
    /// whole import, and the guide never shows a half-imported source.
    func importFile(_ source: EpgSource, shown: Int, file: URL, from: Int64, to: Int64, t: Int64, batchSize: Int) throws -> Int {
        let gen = shown + 1
        try dropOtherGens(source.id, keep: shown) // leftovers of an import that failed half-way
        var stored = 0
        var batch: [EpgProgrammeRow] = []
        batch.reserveCapacity(batchSize)
        var channels: [EpgChannelRow] = [] // a few thousand at most: written with the switch
        var failure: Error?
        let parser = XmltvParser(onChannel: { c in
            // A channel with no display-name is still matchable by id.
            var names = c.displayNames.guideDistinct { $0 }
            if names.isEmpty { names = [c.id] }
            for n in names { channels.append(EpgChannelRow(sourceId: source.id, xmltvId: c.id, displayName: n, normalisedName: Self.simpleNormalise(n), icon: c.icon)) }
        }, onProgramme: { [sink] p in
            guard failure == nil, p.stop >= from, p.start <= to else { return }
            batch.append(EpgProgrammeRow(sourceId: source.id, channelKey: epgChannelKey(source.id, p.channelId), start: p.start, stop: p.stop,
                                         title: p.title, desc: p.desc, episodeNum: p.episodeNum, icon: p.icon, gen: gen, ageRating: p.ageRating))
            if batch.count >= batchSize {
                do { try sink(batch); stored += batch.count } catch { failure = error }
                batch.removeAll(keepingCapacity: true)
            }
        })
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var gunzip: GuideInflater?
        var first = true
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            if first {
                first = false
                // Gzip is detected by magic bytes, not by URL or headers.
                if chunk.count >= 2, chunk[chunk.startIndex] == 0x1F, chunk[chunk.startIndex + 1] == 0x8B { gunzip = try GuideInflater(.gzip) }
            }
            if let z = gunzip { try z.feed(chunk) { parser.feed($0) } } else { parser.feed(chunk) }
            if let failure { throw failure }
        }
        try gunzip?.finish()
        try parser.finish()
        if let failure { throw failure }
        if !batch.isEmpty { try sink(batch); stored += batch.count }
        try store.db.transaction {
            try store.db.run("DELETE FROM epg_channel WHERE source_id=?", [.int(source.id)])
            try store.insertEpgChannelsLocked(channels)
            try store.db.run("UPDATE epg_source SET gen=?, last_fetched=? WHERE id=?", [.of(gen), .int(t), .int(source.id)])
        }
        try dropOtherGens(source.id, keep: gen)
        _ = parser.skipped
        return stored
    }

    func dropOtherGens(_ sourceId: Int64, keep: Int) throws {
        while try store.deleteOtherGens(sourceId: sourceId, keep: keep, limit: 5_000) > 0 {}
    }

    /// Imports every source of `provider` (minus `off` URLs), recording `OK · 12:04 · 229k programmes` or the error as
    /// each source's status. Returns programmes stored per source id; failed sources are absent.
    @discardableResult
    public func importAll(provider: String, login: Login? = nil, daysToKeep: Int = 7, pastDays: Int = 1, off: Set<String> = [],
                          zone: TimeZone = .current) async -> [Int64: Int] {
        var out: [Int64: Int] = [:]
        for s in (try? store.sources(provider: provider)) ?? [] where !off.contains(s.url) {
            do {
                let n = try await importSource(s, login: login, daysToKeep: daysToKeep, pastDays: pastDays)
                out[s.id] = n
                try? store.setSourceStatus(id: s.id, status: epgOkStatus(at: now(), programmes: n, zone: zone))
            } catch {
                try? store.setSourceStatus(id: s.id, status: epgErrorStatus(error))
            }
        }
        // Keep the catch-up window, drop what's older.
        try? store.pruneProgrammes(before: now() - Int64(pastDays) * Self.day)
        return out
    }
}

public extension GuideStore {
    /// Convenience: import one source with a default importer.
    @discardableResult
    func importSource(_ source: EpgSource, login: Login? = nil, http: HTTP = HTTP(), daysToKeep: Int = 7, pastDays: Int = 1) async throws -> Int {
        try await EpgImporter(store: self, http: http).importSource(source, login: login, daysToKeep: daysToKeep, pastDays: pastDays)
    }
}
