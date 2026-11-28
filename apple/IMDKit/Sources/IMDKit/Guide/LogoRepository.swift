import Foundation

public let TV_LOGOS_TREE_URL = "https://api.github.com/repos/tv-logo/tv-logos/git/trees/main?recursive=1"

/// tv-logos file list (cached for a week in `dir`) and the per-channel built-in logo match; hand-picked logos.
/// Port of LogoRepository; the per-channel fields live in `GuideStore` (`channelLogos`).
public final class LogoRepository: @unchecked Sendable {
    let store: GuideStore
    let http: HTTP
    let dir: URL
    let now: @Sendable () -> Int64
    let treeUrl: String
    static let week: Int64 = 7 * 24 * 3_600_000
    private let lock = NSLock()
    private var memo: (Int64, TvLogoIndex)?

    public init(store: GuideStore, http: HTTP = HTTP(), dir: URL, now: @escaping @Sendable () -> Int64 = guideNowMs, treeUrl: String = TV_LOGOS_TREE_URL) {
        self.store = store; self.http = http; self.dir = dir; self.now = now; self.treeUrl = treeUrl
    }

    var cache: URL { dir.appendingPathComponent("tvlogos-paths.txt") }
    var customDir: URL { dir.appendingPathComponent("custom") }

    static func mtime(_ url: URL) -> Int64? {
        guard let d = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return nil }
        return Int64((d.timeIntervalSince1970 * 1000).rounded())
    }

    static func setMtime(_ url: URL, _ ms: Int64) {
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(ms) / 1000)], ofItemAtPath: url.path)
    }

    /// The cached list, refetched when a week old; a failed fetch (403 rate limit, no network) keeps the stale one.
    public func index() async -> TvLogoIndex? {
        let f = cache
        let age = Self.mtime(f).map { now() - $0 }
        if age == nil || age! >= Self.week, let paths = await fetch() {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let tmp = dir.appendingPathComponent("tvlogos-paths.tmp")
            if (try? paths.joined(separator: "\n").write(to: tmp, atomically: false, encoding: .utf8)) != nil {
                try? FileManager.default.removeItem(at: f)
                try? FileManager.default.moveItem(at: tmp, to: f)
                Self.setMtime(f, now())
            }
            lock.withLock { memo = nil }
        }
        guard let stamp = Self.mtime(f) else { return nil }
        if let m = lock.withLock({ memo }), m.0 == stamp { return m.1 }
        guard let text = try? String(contentsOf: f, encoding: .utf8) else { return nil }
        let idx = TvLogoIndex(text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        lock.withLock { memo = (stamp, idx) }
        return idx
    }

    private func fetch() async -> [String]? {
        guard let url = URL(string: treeUrl), let (data, code) = try? await http.data(url), (200..<300).contains(code) else { return nil }
        let paths = parseTvLogosTree(data)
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
        let folders = countryFolders(country, index: index)
        return keys.flatMap { index.candidates($0, folders: folders) }.guideDistinct { $0 }.map { TV_LOGOS_RAW + $0 }
    }

    /// Matches every channel of the provider; returns how many have a tv-logos file. No list → nothing changes.
    @discardableResult
    public func refreshBuiltin(provider: String, channels: [Channel], countryOf: @escaping (Channel) -> String? = { _ in nil }) async throws -> Int {
        guard let index = await index() else { return 0 }
        let current = try store.channelLogos(provider: provider)
        let matched: [String: String?] = try await GuideWork.run {
            var folders: [String: [String]] = [:] // per country, not per channel
            var out: [String: String?] = [:]
            for ch in channels {
                let country = countryOf(ch)
                let f = folders[country ?? "\u{0}"] ?? countryFolders(country, index: index)
                folders[country ?? "\u{0}"] = f
                out[ch.remoteId] = logoKey(ch.name).flatMap { index.match($0, folders: f) }
            }
            return out
        }
        try store.db.transaction {
            for ch in channels {
                let m = matched[ch.remoteId] ?? nil
                if m != current[ch.remoteId]?.builtinLogo { try store.setBuiltinLogo(provider: provider, channel: ch.remoteId, path: m) }
            }
        }
        return matched.values.filter { $0 != nil }.count
    }
}
