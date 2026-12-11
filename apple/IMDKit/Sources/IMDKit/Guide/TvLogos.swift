import Foundation

/// `countries/…` .png blob paths from a GitHub git-trees response (a truncated tree is still used). Empty for garbage.
/// `prefix` goes before each path: a folder's own tree lists them relative to it (1.1.0).
public func parseTvLogosTree(_ json: Data, prefix: String = "") -> [String] {
    guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let tree = root["tree"] as? [Any] else { return [] }
    return tree.compactMap { e in
        guard let o = e as? [String: Any], let rel = o["path"] as? String, o["type"] as? String == "blob" else { return nil }
        let path = prefix + rel
        guard path.hasPrefix("countries/"), path.lowercased().hasSuffix(".png") else { return nil }
        return path
    }
}

/// tv-logos files by country folder (`countries/<folder>/…`) and logo key.
public final class TvLogoIndex: @unchecked Sendable {
    struct Entry { let path: String; let key: String; let quality: String?; let words: Set<String> }

    private let byFolder: [String: [Entry]]
    /// folder → compact key → entries: one map lookup per channel instead of a scan of the folder (46k channels).
    private let byFolderKey: [String: [String: [Entry]]]
    public let folders: Set<String>
    public let size: Int
    private var nearByFolder: [String: NearKeys<[Entry]>] = [:]
    private let lock = NSLock()

    public init(_ paths: [String]) {
        size = paths.count
        let valid = paths.map { $0.split(separator: "/", omittingEmptySubsequences: false).map(String.init) }.filter { $0.count >= 3 && $0[0] == "countries" }
        func base(_ s: [String]) -> String { s.last!.guideBeforeLast(".") }
        func mostCommonSuffix(_ group: [[String]]) -> (String, Int)? {
            var counts: [String: Int] = [:], order: [String] = []
            for s in group {
                let suf = base(s).guideAfterLast("-", missing: "")
                if counts[suf] == nil { order.append(suf) }
                counts[suf, default: 0] += 1
            }
            return order.max { counts[$0]! < counts[$1]! }.map { ($0, counts[$0]!) }
        }
        var folderGroups: [String: [[String]]] = [:], dirGroups: [String: [[String]]] = [:]
        for s in valid {
            folderGroups[s[1], default: []].append(s)
            dirGroups[s.dropLast().joined(separator: "/"), default: []].append(s)
        }
        let folderSuffix = folderGroups.mapValues { mostCommonSuffix($0)?.0 }
        // nordic/denmark/…-dk.png, nordic/norway/…-no.png: a sub-folder with its own code wins over the folder's.
        let dirSuffix = dirGroups.mapValues { g -> String? in mostCommonSuffix(g).flatMap { $0.1 >= 2 ? $0.0 : nil } }
        var byFolder: [String: [Entry]] = [:]
        for s in valid {
            let folder = s[1]
            var name = base(s).lowercased()
            let cc = (dirSuffix[s.dropLast().joined(separator: "/")] ?? nil) ?? (folderSuffix[folder] ?? nil)
            if let cc, !cc.isEmpty, name.hasSuffix("-\(cc)") { name = String(name.dropLast(cc.count + 1)) }
            var quality: String?
            if name.hasSuffix("-uhd") || name.hasSuffix("-4k") { quality = "uhd" }
            else if name.hasSuffix("-hd") || name.hasSuffix("-fhd") { quality = "hd" }
            if quality != nil { name = name.guideBeforeLast("-") }
            // Compared without dashes and with digits: "bbc-two" = "bbc-2", "itv-1" = "itv1".
            let words = digitsKey(name).split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            byFolder[folder, default: []].append(Entry(path: s.joined(separator: "/"), key: words.joined(), quality: quality, words: Set(words)))
        }
        self.byFolder = byFolder
        folders = Set(byFolder.keys)
        byFolderKey = byFolder.mapValues { Dictionary(grouping: $0, by: \.key) }
    }

    /// First folder with the key; within it the hinted quality, else the plain file, else the first by path.
    public func match(_ key: LogoKey, folders: [String]) -> String? {
        let compact = Self.compact(key)
        for f in folders {
            guard let hits = byFolderKey[f]?[compact], !hits.isEmpty else { continue }
            return pick(hits, key)
        }
        // A one-letter spelling difference ("Scifi"/"Syfi", "Premier"/"Premiere", #24), only when no folder has the key.
        // Only in the likeliest folders: across every country it finds strangers (1.1.0, NEAR_FOLDERS).
        for f in folders.prefix(4) { if let hits = near(f)?.find(compact) { return pick(hits, key) } }
        return nil
    }

    private func pick(_ hits: [Entry], _ key: LogoKey) -> String {
        (hits.first { $0.quality == key.quality } ?? hits.first { $0.quality == nil } ?? hits.min { $0.path < $1.path }!).path
    }

    private func near(_ folder: String) -> NearKeys<[Entry]>? {
        guard let m = byFolderKey[folder] else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let n = nearByFolder[folder] { return n }
        let n = NearKeys(m)
        nearByFolder[folder] = n
        return n
    }

    /// For "Change logo…": the match, the key in `folders`, the key anywhere, then files anywhere with every word of the key.
    public func candidates(_ key: LogoKey, folders: [String], limit: Int = 8) -> [String] {
        let words = Set(digitsKey(key.key).split(separator: "-", omittingEmptySubsequences: false).map(String.init))
        let compact = Self.compact(key)
        let inFolders = folders.flatMap { byFolder[$0] ?? [] }
        let all = byFolder.keys.sorted().flatMap { byFolder[$0]! }
        let list = [match(key, folders: folders)].compactMap { $0 }
            + inFolders.filter { $0.key == compact }.map(\.path).sorted()
            + all.filter { $0.key == compact }.map(\.path).sorted()
            + all.filter { $0.key != compact && words.isSubset(of: $0.words) }.map(\.path).sorted()
        return Array(list.guideDistinct { $0 }.prefix(limit))
    }

    static func compact(_ k: LogoKey) -> String { digitsKey(k.key).replacingOccurrences(of: "-", with: "") }
}

private let fallbackFolders = ["united-kingdom", "united-states", "international"]

/// The category's tv-logos folder (nothing when its country isn't chosen, 1.1.0), or the TV's country → UK → US →
/// international when it has no country or no folder; `all`: every chosen folder after those, for playlists that name
/// no country at all.
public func countryFolders(_ country: String?, index: TvLogoIndex, tvCountry: String? = nil, all: Bool = false) -> [String] {
    if let f = logoFolderOf(country) { return index.folders.contains(f) ? [f] : [] }
    var seen = Set<String>()
    return ([logoFolderOf(tvCountry)].compactMap { $0 } + fallbackFolders + (all ? index.folders.sorted() : []))
        .filter { index.folders.contains($0) && seen.insert($0).inserted }
}
