import Foundation

public let TV_LOGOS_TREE_URL = "https://api.github.com/repos/tv-logo/tv-logos/git/trees/main"
/// Above this many lists to fetch, the whole tree (about 500 kB) in one request: GitHub allows 60 an hour.
private let WHOLE_TREE_FROM = 9

/// tv-logos file lists of the chosen countries (each cached for a week in `dir`, 1.1.0) and the per-channel built-in
/// logo match; hand-picked logos. Port of LogoRepository; the per-channel fields live in `GuideStore` (`channelLogos`).
public final class LogoRepository: @unchecked Sendable {
    let store: GuideStore
    let http: HTTP
    let dir: URL
    let now: @Sendable () -> Int64
    let treeUrl: String
    let tvCountry: @Sendable () -> String?
    /// Settings › Open-source logos: the chosen folders; nil = `automaticFolders`.
    let chosen: @Sendable () async -> Set<String>?
    /// Every playlist's live categories' countries (CategoryDao.liveCountries), hidden ones too when asked.
    let playlistCountries: @Sendable (_ includeHidden: Bool) async -> [String]
    static let week: Int64 = 7 * 24 * 3_600_000
    private let lock = NSLock()
    private var memo: ([String: Int64], TvLogoIndex)?
    private let gate = SyncPullGate()

    public init(store: GuideStore, http: HTTP = HTTP(), dir: URL, now: @escaping @Sendable () -> Int64 = guideNowMs, treeUrl: String = TV_LOGOS_TREE_URL,
                tvCountry: @escaping @Sendable () -> String? = { nil }, chosen: @escaping @Sendable () async -> Set<String>? = { nil },
                playlistCountries: @escaping @Sendable (_ includeHidden: Bool) async -> [String] = { _ in [] }) {
        self.store = store; self.http = http; self.dir = dir; self.now = now; self.treeUrl = treeUrl
        self.tvCountry = tvCountry; self.chosen = chosen; self.playlistCountries = playlistCountries
    }

    /// One list per folder: `lists/<folder>.txt`.
    var lists: URL { dir.appendingPathComponent("lists") }
    func listFile(_ folder: String) -> URL { lists.appendingPathComponent(folder + ".txt") }
    /// Before countries could be chosen: every country in one list.
    var oldList: URL { dir.appendingPathComponent("tvlogos-paths.txt") }
    /// Left when that list is split up, so Automatic knows to keep what it covered.
    var upgraded: URL { dir.appendingPathComponent("tvlogos-upgraded") }
    var customDir: URL { dir.appendingPathComponent("custom") }

    static func mtime(_ url: URL) -> Int64? {
        guard let d = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return nil }
        return Int64((d.timeIntervalSince1970 * 1000).rounded())
    }

    static func setMtime(_ url: URL, _ ms: Int64) {
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(ms) / 1000)], ofItemAtPath: url.path)
    }

    /// The one list of an older version, split per folder as old as it was. A failure (full storage) leaves it for next time.
    private func splitOldList() {
        let fm = FileManager.default
        guard let text = try? String(contentsOf: oldList, encoding: .utf8) else { return }
        let stamp = Self.mtime(oldList) ?? now()
        do {
            try fm.createDirectory(at: lists, withIntermediateDirectories: true)
            var by: [String: [String]] = [:]
            for l in text.components(separatedBy: "\n") where !l.trimmingCharacters(in: .whitespaces).isEmpty {
                let parts = l.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count > 1, !parts[1].isEmpty { by[String(parts[1]), default: []].append(l) }
            }
            for (f, paths) in by { try paths.joined(separator: "\n").write(to: listFile(f), atomically: true, encoding: .utf8); Self.setMtime(listFile(f), stamp) }
            fm.createFile(atPath: upgraded.path, contents: Data())
            try fm.removeItem(at: oldList)
        } catch { NSLog("IMDKit: tv-logos list: %@, try next time", "\(error)") }
    }

    /// The folders in use: the ones picked in Settings, or `automaticFolders`.
    public func folders() async -> Set<String> {
        await gate.lock(); splitOldList(); await gate.unlock()
        if let c = await chosen() { return c.filter { LOGO_FOLDERS[$0] != nil } }
        let up = FileManager.default.fileExists(atPath: upgraded.path)
        return automaticFolders(await playlistCountries(up), tvCountry: tvCountry(), upgraded: up)
    }

    /// Logos in each list downloaded so far.
    public func counts() -> [String: Int] {
        var out: [String: Int] = [:]
        for f in (try? FileManager.default.contentsOfDirectory(at: lists, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "txt" {
            out[f.deletingPathExtension().lastPathComponent] = ((try? String(contentsOf: f, encoding: .utf8)) ?? "")
                .components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        }
        return out
    }

    /// The lists of `folders` (so only chosen ones are downloaded), refetched when a week old; a failed fetch (403 rate
    /// limit, no network) keeps the stale one.
    public func index(_ folders: Set<String>) async -> TvLogoIndex {
        await gate.lock()
        defer { Task { await gate.unlock() } }
        splitOldList()
        let stale = folders.sorted().filter { f in Self.mtime(listFile(f)).map { now() - $0 >= Self.week } ?? true }
        if stale.count >= WHOLE_TREE_FROM {
            if let all = await fetch(treeUrl + "?recursive=1", prefix: "") {
                let by = Dictionary(grouping: all) { $0.split(separator: "/").dropFirst().first.map(String.init) ?? "" }
                for f in stale { save(f, by[f] ?? []) }
            }
        } else {
            for f in stale {
                guard let paths = await fetch("\(treeUrl):countries/\(f)?recursive=1", prefix: "countries/\(f)/") else { break } // no network or rate limited: the next would fail too
                save(f, paths)
            }
        }
        let have = folders.sorted().map(listFile).filter { FileManager.default.fileExists(atPath: $0.path) }
        let key = Dictionary(uniqueKeysWithValues: have.map { ($0.lastPathComponent, Self.mtime($0) ?? 0) })
        if let m = lock.withLock({ memo }), m.0 == key { return m.1 }
        let idx = TvLogoIndex(have.flatMap { f in ((try? String(contentsOf: f, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty } })
        lock.withLock { memo = (key, idx) }
        return idx
    }

    /// The lists of the folders in use; nil when none is available.
    public func index() async -> TvLogoIndex? {
        let idx = await index(await folders())
        return idx.size == 0 ? nil : idx
    }

    private func save(_ folder: String, _ paths: [String]) {
        try? FileManager.default.createDirectory(at: lists, withIntermediateDirectories: true)
        let tmp = lists.appendingPathComponent(folder + ".tmp"), f = listFile(folder)
        guard (try? paths.joined(separator: "\n").write(to: tmp, atomically: false, encoding: .utf8)) != nil else { return }
        try? FileManager.default.removeItem(at: f)
        try? FileManager.default.moveItem(at: tmp, to: f)
        Self.setMtime(f, now())
    }

    /// The .png paths at `url`; `prefix` is put back in front of a folder's own (relative) paths.
    private func fetch(_ url: String, prefix: String) async -> [String]? {
        guard let u = URL(string: url), let (data, code) = try? await http.data(u) else { return nil }
        if code == 404 && !prefix.isEmpty { return [] } // a folder renamed or gone
        guard (200..<300).contains(code) else { NSLog("IMDKit: tv-logos list: HTTP %d, try next time", code); return nil }
        let paths = parseTvLogosTree(data, prefix: prefix)
        return paths.isEmpty ? nil : paths
    }

    /// A hand-picked file: copied to `custom/<channelId>-<now>.<ext>` (a new name, so image caches never show the old one).
    /// The file name uses the provider and channel id made file-safe.
    public func setCustomFromFile(provider: String, channel: String, data: Data, ext: String) throws {
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        let prefix = Self.filePrefix(provider, channel)
        let f = customDir.appendingPathComponent("\(prefix)\(now()).\(ext)")
        try data.write(to: f)
        try store.setCustomLogo(provider: provider, channel: channel, logo: f.path)
        deleteOldCustom(prefix, keep: f)
    }

    public func setCustomUrl(provider: String, channel: String, url: String) throws {
        try store.setCustomLogo(provider: provider, channel: channel, logo: url)
        deleteOldCustom(Self.filePrefix(provider, channel), keep: nil)
    }

    /// "Use automatic logo".
    public func clearCustom(provider: String, channel: String) throws {
        try store.setCustomLogo(provider: provider, channel: channel, logo: nil)
        deleteOldCustom(Self.filePrefix(provider, channel), keep: nil)
    }

    /// Hand-picked logo files no channel uses any more. A minute's grace: a file being picked is written before its row points at it.
    public func pruneCustom() throws {
        let used = Set(try store.customLogos())
        for f in (try? FileManager.default.contentsOfDirectory(at: customDir, includingPropertiesForKeys: nil)) ?? []
        where !used.contains(f.path) && now() - (Self.mtime(f) ?? now()) > 60_000 {
            try? FileManager.default.removeItem(at: f)
        }
    }

    static func filePrefix(_ provider: String, _ channel: String) -> String {
        let safe = { (s: String) in String(s.map { $0.isLetter || $0.isNumber ? $0 : "_" }) }
        return "\(safe(provider))_\(safe(channel))-"
    }

    private func deleteOldCustom(_ prefix: String, keep: URL?) {
        for f in (try? FileManager.default.contentsOfDirectory(at: customDir, includingPropertiesForKeys: nil)) ?? []
        where f.lastPathComponent.hasPrefix(prefix) && f.lastPathComponent != keep?.lastPathComponent {
            try? FileManager.default.removeItem(at: f)
        }
    }

    /// Up to 8 tv-logos URLs for "Change logo…"; empty when the list isn't available. The user's rename (`customName`)
    /// first ("True Crime" for CBS Reality, #43), then the playlist's name. `country`: the channel's category country.
    public func candidates(for channel: Channel, customName: String? = nil, country: String?) async -> [String] {
        guard let index = await index() else { return [] }
        let keys = [customName, channel.name].compactMap { $0 }.compactMap { logoKey($0) }.guideDistinct { $0 }
        if keys.isEmpty { return [] }
        let folders = countryFolders(country, index: index, tvCountry: tvCountry())
        return keys.flatMap { index.candidates($0, folders: folders) }.guideDistinct { $0 }.map { TV_LOGOS_RAW + $0 }
    }

    /// Matches every channel of the provider; returns how many have a tv-logos file. A list that isn't available changes nothing.
    @discardableResult
    public func refreshBuiltin(provider: String, channels: [Channel], countryOf: @escaping (Channel) -> String? = { _ in nil }) async throws -> Int {
        let want = await folders()
        let index = await index(want)
        let current = try store.channelLogos(provider: provider)
        let tv = tvCountry()
        let matched: [String: String?] = try await GuideWork.run {
            var folders: [String: [String]] = [:] // per country, not per channel
            var out: [String: String?] = [:]
            // A playlist that names no country at all: every chosen folder (1.1.0).
            let all = !channels.contains { logoFolderOf(countryOf($0)) != nil }
            for ch in channels {
                let country = countryOf(ch)
                let f = folders[country ?? "\u{0}"] ?? countryFolders(country, index: index, tvCountry: tv, all: all)
                folders[country ?? "\u{0}"] = f
                out[ch.remoteId] = logoKey(ch.name).flatMap { index.match($0, folders: f) }
            }
            return out
        }
        try store.db.transaction {
            for ch in channels {
                let had = current[ch.remoteId]?.builtinLogo
                // Its list couldn't be downloaded (chosen, but not in the index): the logo it had stays.
                let m = (matched[ch.remoteId] ?? nil) ?? had.flatMap { h -> String? in
                    let parts = h.split(separator: "/", omittingEmptySubsequences: false)
                    guard parts.count > 1 else { return h }
                    let f = String(parts[1])
                    return want.contains(f) && !index.folders.contains(f) ? h : nil
                }
                if m != had { try store.setBuiltinLogo(provider: provider, channel: ch.remoteId, path: m) }
            }
        }
        return matched.values.filter { $0 != nil }.count
    }
}
