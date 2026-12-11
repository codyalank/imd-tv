import Foundation

/// A playlist's live catalogue with the user's edits on top: what the guide, zapping, search and Sports show. Built
/// once per change (the app caches it); everything here is a lookup.
public struct LiveCatalogueView: Sendable {
    /// Every live category, in the user's order (hidden ones too).
    public let categories: [Category]
    public let visibleCategories: [Category]
    /// Category remote id ("" = none) → its channels in guide order, hidden and merged-in ones too.
    public let channelsByCategory: [String: [Channel]]
    public let byId: [String: Channel]
    /// Position in the playlist (Sort by › Playlist's tie-break).
    public let playlistIndex: [String: Int]
    /// Member → head, hand and automatic merges together.
    public let mergedInto: [String: String]
    /// Head → its members in guide order.
    public let members: [String: [String]]
    public let hideHeader: Bool
    let hidden: Set<String>
    let hiddenCategories: Set<String>

    public init(categories cats: [Category], channels: [Channel], edits: PlaylistEdits, hideHeader: Bool, autoMerges auto: [String: String] = [:]) {
        categories = edits.ordered(cats, kind: .live)
        visibleCategories = categories.filter { !edits.isCategoryHidden(.live, $0.remoteId) }
        hiddenCategories = Set(categories.filter { edits.isCategoryHidden(.live, $0.remoteId) }.map(\.remoteId))
        var by: [String: [Channel]] = [:]
        var ids: [String: Channel] = [:], idx: [String: Int] = [:]
        for (i, c) in channels.enumerated() {
            by[c.categoryRemoteId ?? "", default: []].append(c)
            if ids[c.remoteId] == nil { ids[c.remoteId] = c; idx[c.remoteId] = i }
        }
        for (k, v) in by { by[k] = edits.guideOrder(v, category: k) }
        channelsByCategory = by; byId = ids; playlistIndex = idx
        let merged = edits.effectiveMerges(auto: auto).filter { ids[$0.key] != nil && ids[$0.value] != nil }
        mergedInto = merged
        var mem: [String: [String]] = [:]
        for (m, h) in merged { mem[h, default: []].append(m) }
        members = mem.mapValues { $0.sorted { (idx[$0] ?? 0) < (idx[$1] ?? 0) } }
        hidden = edits.hidden
        self.hideHeader = hideHeader
    }

    public func isHidden(_ remoteId: String) -> Bool { hidden.contains(remoteId) }
    public func isMergeHead(_ remoteId: String) -> Bool { members[remoteId] != nil }

    /// In a list: not hidden, not merged into another, not a header row (when those are hidden).
    public func isShown(_ c: Channel) -> Bool {
        !hidden.contains(c.remoteId) && mergedInto[c.remoteId] == nil && !(hideHeader && isHeaderChannel(c.name))
    }

    /// Shown and in a shown category: what search, Sports and number entry may find.
    public func isListed(_ c: Channel) -> Bool { isShown(c) && !hiddenCategories.contains(c.categoryRemoteId ?? "") }

    public func isCategoryHidden(_ remoteId: String) -> Bool { hiddenCategories.contains(remoteId) }

    /// A category's channels as listed (before Sort by).
    public func shown(in category: String) -> [Channel] { (channelsByCategory[category] ?? []).filter(isShown) }

    /// What plays through `head`: itself, then its members that aren't hidden.
    public func sources(_ head: String) -> [Channel] {
        guard let h = byId[head] else { return [] }
        return [h] + (members[head] ?? []).compactMap { byId[$0] }.filter { !hidden.contains($0.remoteId) }
    }

    /// Every listed channel, in playlist order.
    public var listed: [Channel] {
        byId.values.filter(isListed).sorted { (playlistIndex[$0.remoteId] ?? 0) < (playlistIndex[$1.remoteId] ?? 0) }
    }
}

// 1.1.0 port (guide)
public extension LiveCatalogueView {
    /// The Catch-up tab (#75): every channel with catch-up, of the categories shown, or in Favourites or your own
    /// categories (`kept`, remote ids). A merged copy with catch-up stands in for the channel it's merged into when that
    /// one has none, and is shown wherever that one is (upstream 7fa6097). By number (`number`: the shown one), then as
    /// listed in the playlist.
    func catchUpChannels(kept: Set<String>, number: (Channel) -> Int?) -> [Channel] {
        let list = byId.values.filter { c in
            guard (c.archiveDays ?? 0) > 0, !hidden.contains(c.remoteId), !(hideHeader && isHeaderChannel(c.name)) else { return false }
            var at = c
            if let h = mergedInto[c.remoteId] {
                guard let head = byId[h], (head.archiveDays ?? 0) <= 0, !hidden.contains(h) else { return false }
                at = head
            }
            return !hiddenCategories.contains(at.categoryRemoteId ?? "") || kept.contains(at.remoteId)
        }
        return list.sorted { a, b in
            let x = number(a) ?? .max, y = number(b) ?? .max
            return x != y ? x < y : (playlistIndex[a.remoteId] ?? 0) < (playlistIndex[b.remoteId] ?? 0)
        }
    }
}

/// Parental controls: whether content needs the PIN — in a locked category or channel, or rated at the limit or above.
public func parentalLocked(_ s: AppSettings, locked: Bool, age: Int?) -> Bool {
    s.parentalOn && s.parentalPin != nil && (locked || (age.map { $0 >= s.ageLimit.age } ?? false))
}
