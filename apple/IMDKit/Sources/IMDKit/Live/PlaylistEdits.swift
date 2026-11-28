import Foundation

// The user's channel and category edits for one playlist (Android keeps them in its Room rows: CategoryEntity.hidden /
// sortOrder / sortBy / parentalLock, ChannelEntity.hidden / customName / customNumber / sortOrder / parentalLock /
// customLogo / epgOffsetMinutes / mergedInto, CustomGroupEntity, the manual EpgLinkEntity rows). The shapes follow the
// backup's BPlaylist fields so a backup or sync snapshot carries them to and from an Android box unchanged.

/// Where one of your categories sits in the rail (Your categories › Options › Priority).
public enum GroupPlacement: String, Codable, CaseIterable, Sendable { case TOP, NORMAL, BOTTOM }

public struct CategoryEdit: Codable, Equatable, Sendable {
    public var hidden = false
    /// The user's place for it; nil = after the placed ones, in playlist order.
    public var sortOrder: Int? = nil
    public var pinned = false
    /// nil = Playlist.
    public var sortBy: SortBy? = nil
    public var parentalLock = false
    public init(hidden: Bool = false, sortOrder: Int? = nil, pinned: Bool = false, sortBy: SortBy? = nil, parentalLock: Bool = false) {
        self.hidden = hidden; self.sortOrder = sortOrder; self.pinned = pinned; self.sortBy = sortBy; self.parentalLock = parentalLock
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        sortBy = try? c.decodeIfPresent(SortBy.self, forKey: .sortBy)
        parentalLock = try c.decodeIfPresent(Bool.self, forKey: .parentalLock) ?? false
    }
    enum K: String, CodingKey { case hidden, sortOrder, pinned, sortBy, parentalLock }
    var isDefault: Bool { self == CategoryEdit() }
}

/// One of your categories ("custom group"): its channels by remote id, in its own order.
public struct ChannelGroup: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var sortOrder: Int
    public var channels: [String]
    public var placement: GroupPlacement
    /// nil = Playlist.
    public var sortBy: SortBy?
    public init(id: String = UUID().uuidString, name: String, sortOrder: Int, channels: [String] = [], placement: GroupPlacement = .NORMAL, sortBy: SortBy? = nil) {
        self.id = id; self.name = name; self.sortOrder = sortOrder; self.channels = channels; self.placement = placement; self.sortBy = sortBy
    }
}

/// "Use guide from…" / "Remove guide", as BGuideLink: `source` the guide's address or "own:N" (the playlist's own
/// guide N); `xmltvId` "" = no guide.
public struct GuideLinkEdit: Codable, Equatable, Hashable, Sendable {
    public var source: String
    public var xmltvId: String
    public init(source: String, xmltvId: String) { self.source = source; self.xmltvId = xmltvId }
    public var isNoGuide: Bool { xmltvId.isEmpty }
    public static let noGuide = GuideLinkEdit(source: "", xmltvId: "")
}

public struct PlaylistEdits: Codable, Equatable, Sendable {
    /// Channel name clean-up (parseStripList), and the same for category names.
    public var nameStrip = ""
    public var categoryStrip = ""
    /// By `PlaylistEdits.categoryKey(kind, remoteId)`.
    public var categories: [String: CategoryEdit] = [:]
    public var groups: [ChannelGroup] = []
    /// Live category remote id → its channels' remote ids in the user's order (hidden ones too).
    public var channelOrder: [String: [String]] = [:]
    public var names: [String: String] = [:]
    public var numbers: [String: Int] = [:]
    public var hidden: Set<String> = []
    public var locked: Set<String> = []
    /// Hand-picked logos (a web address).
    public var logos: [String: String] = [:]
    /// The channel's own guide offset in minutes.
    public var offsets: [String: Int] = [:]
    /// Hand merges: member → head.
    public var merges: [String: String] = [:]
    /// Channels taken out of an automatic merge (View merged channels' switch); they stay out.
    public var unmerged: Set<String> = []
    /// Merge options › Playlists: this playlist takes part in Merge duplicate channels.
    public var mergeOn = true
    public var guideLinks: [String: GuideLinkEdit] = [:]

    public init() {}

    enum K: String, CodingKey {
        case nameStrip, categoryStrip, categories, groups, channelOrder, names, numbers, hidden, locked, logos, offsets, merges, unmerged, mergeOn, guideLinks
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        func v<T: Decodable>(_ k: K, _ def: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? def }
        nameStrip = v(.nameStrip, ""); categoryStrip = v(.categoryStrip, ""); categories = v(.categories, [:]); groups = v(.groups, [])
        channelOrder = v(.channelOrder, [:]); names = v(.names, [:]); numbers = v(.numbers, [:]); hidden = v(.hidden, []); locked = v(.locked, [])
        logos = v(.logos, [:]); offsets = v(.offsets, [:]); merges = v(.merges, [:]); unmerged = v(.unmerged, []); mergeOn = v(.mergeOn, true)
        guideLinks = v(.guideLinks, [:])
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        // Only what's set: UserDefaults is small on tvOS.
        if !nameStrip.isEmpty { try c.encode(nameStrip, forKey: .nameStrip) }
        if !categoryStrip.isEmpty { try c.encode(categoryStrip, forKey: .categoryStrip) }
        if !categories.isEmpty { try c.encode(categories, forKey: .categories) }
        if !groups.isEmpty { try c.encode(groups, forKey: .groups) }
        if !channelOrder.isEmpty { try c.encode(channelOrder, forKey: .channelOrder) }
        if !names.isEmpty { try c.encode(names, forKey: .names) }
        if !numbers.isEmpty { try c.encode(numbers, forKey: .numbers) }
        if !hidden.isEmpty { try c.encode(hidden.sorted(), forKey: .hidden) }
        if !locked.isEmpty { try c.encode(locked.sorted(), forKey: .locked) }
        if !logos.isEmpty { try c.encode(logos, forKey: .logos) }
        if !offsets.isEmpty { try c.encode(offsets, forKey: .offsets) }
        if !merges.isEmpty { try c.encode(merges, forKey: .merges) }
        if !unmerged.isEmpty { try c.encode(unmerged.sorted(), forKey: .unmerged) }
        if !mergeOn { try c.encode(mergeOn, forKey: .mergeOn) }
        if !guideLinks.isEmpty { try c.encode(guideLinks, forKey: .guideLinks) }
    }

    // MARK: - Categories

    public static func categoryKey(_ kind: Kind, _ remoteId: String) -> String { "\(kind.rawValue):\(remoteId)" }

    public func category(_ kind: Kind, _ remoteId: String) -> CategoryEdit { categories[Self.categoryKey(kind, remoteId)] ?? CategoryEdit() }

    public mutating func editCategory(_ kind: Kind, _ remoteId: String, _ f: (inout CategoryEdit) -> Void) {
        let k = Self.categoryKey(kind, remoteId)
        var e = categories[k] ?? CategoryEdit()
        f(&e)
        categories[k] = e.isDefault ? nil : e
    }

    public func isCategoryHidden(_ kind: Kind, _ remoteId: String) -> Bool { category(kind, remoteId).hidden }

    /// All of a kind's categories in the user's order: placed ones by their place, the rest after in playlist order.
    public func ordered(_ cats: [Category], kind: Kind) -> [Category] {
        cats.enumerated().sorted { a, b in
            let x = category(kind, a.element.remoteId).sortOrder ?? Int.max, y = category(kind, b.element.remoteId).sortOrder ?? Int.max
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    public func visible(_ cats: [Category], kind: Kind) -> [Category] { ordered(cats, kind: kind).filter { !isCategoryHidden(kind, $0.remoteId) } }

    /// Moves a category `delta` places among those shown (hidden ones are stepped over), then numbers them all 0…n−1.
    public mutating func moveCategory(_ kind: Kind, _ remoteId: String, _ delta: Int, all cats: [Category]) {
        let all = ordered(cats, kind: kind).map(\.remoteId)
        let shown = all.filter { !isCategoryHidden(kind, $0) || $0 == remoteId }
        guard let i = shown.firstIndex(of: remoteId), let from = all.firstIndex(of: remoteId) else { return }
        let target = shown[max(0, min(shown.count - 1, i + delta))]
        guard let to = all.firstIndex(of: target) else { return }
        var list = all
        list.remove(at: from)
        list.insert(remoteId, at: max(0, min(list.count, to)))
        setCategoryOrder(kind, list)
    }

    /// Numbers `order` 0…n−1 (Android CategoryRepository.move's renumbering).
    public mutating func setCategoryOrder(_ kind: Kind, _ order: [String]) {
        for (i, r) in order.enumerated() { editCategory(kind, r) { $0.sortOrder = i } }
    }

    public mutating func setCategoriesHidden(_ kind: Kind, _ remoteIds: [String], _ hide: Bool) {
        for r in remoteIds { editCategory(kind, r) { $0.hidden = hide } }
    }

    // MARK: - Channels

    public func number(_ c: Channel) -> Int? { numbers[c.remoteId] ?? c.number }

    public func isLocked(_ c: Channel) -> Bool {
        locked.contains(c.remoteId) || category(.live, c.categoryRemoteId ?? "").parentalLock
    }

    /// A category's channels as the guide lists them before Sort by: the user's order first, then by number, then name
    /// (Android's ORDER BY sortOrder, coalesce(customNumber, number), coalesce(customName, name)); `channels` in playlist order.
    public func guideOrder(_ channels: [Channel], category: String?) -> [Channel] {
        let placed = Dictionary((channelOrder[category ?? ""] ?? []).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return channels.enumerated().sorted { a, b in
            let pa = placed[a.element.remoteId], pb = placed[b.element.remoteId]
            if (pa == nil) != (pb == nil) { return pa != nil }
            if let pa, let pb, pa != pb { return pa < pb }
            let na = number(a.element), nb = number(b.element)
            if (na == nil) != (nb == nil) { return na != nil }
            if let na, let nb, na != nb { return na < nb }
            let sa = names[a.element.remoteId] ?? a.element.name, sb = names[b.element.remoteId] ?? b.element.name
            if sa != sb { return sa < sb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Sort by (issue #9): Manual = as given; Playlist = playlist numbers, then the order it listed them in; A–Z = shown names.
    public static func sorted(_ list: [Channel], by: SortBy, playlistIndex: [String: Int], name: (Channel) -> String) -> [Channel] {
        switch by {
        case .MANUAL: return list
        case .PLAYLIST:
            return list.sorted { a, b in
                if (a.number == nil) != (b.number == nil) { return a.number != nil }
                if let x = a.number, let y = b.number, x != y { return x < y }
                return (playlistIndex[a.remoteId] ?? 0) < (playlistIndex[b.remoteId] ?? 0)
            }
        case .AZ:
            let keyed = list.map { ($0, name($0)) }
            return keyed.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }.map(\.0)
        }
    }

    /// `full` with the items of `shown` put back in `shown`'s order into the places they held, so items not shown
    /// (hidden channels) keep their place. Items of `shown` not in `full` go at the end.
    public static func reorder(_ full: [String], shown: [String]) -> [String] {
        let s = Set(shown), f = Set(full)
        var it = shown.filter { f.contains($0) }.makeIterator()
        var out = full.map { s.contains($0) ? (it.next() ?? $0) : $0 }
        out += shown.filter { !f.contains($0) }
        return out
    }

    public func sortBy(category remoteId: String) -> SortBy { category(.live, remoteId).sortBy ?? .PLAYLIST }

    /// Saves `shown` (the order on screen) as the category's own order; `all` = its channels in guide order, hidden too.
    public mutating func saveCategoryOrder(_ category: String, shown: [String], all: [Channel]) {
        channelOrder[category] = Self.reorder(guideOrder(all, category: category).map(\.remoteId), shown: shown)
    }

    /// Moves a channel `delta` places in its category (hidden ones included, as Settings › Manage channels lists them).
    public mutating func moveChannel(_ category: String, _ remoteId: String, _ delta: Int, all: [Channel]) {
        var list = guideOrder(all, category: category).map(\.remoteId)
        guard let from = list.firstIndex(of: remoteId) else { return }
        list.remove(at: from)
        list.insert(remoteId, at: max(0, min(list.count, from + delta)))
        channelOrder[category] = list
    }

    /// Channels other than `remoteId` showing number `n`.
    public func numberHolders(_ remoteId: String, _ n: Int, in channels: [Channel]) -> [Channel] {
        channels.filter { $0.remoteId != remoteId && number($0) == n }
    }

    /// Where the holders of `n` go when `ch` takes it: `ch`'s old number, or past the playlist's last one.
    public func swapTarget(_ ch: Channel, _ n: Int, in channels: [Channel]) -> Int {
        if let old = number(ch), old != n { return old }
        return (channels.compactMap { number($0) }.max() ?? 0) + 1
    }

    /// Gives `ch` number `n`; channels holding it move to `swapTarget` (numbers stay unique).
    public mutating func changeNumber(_ ch: Channel, _ n: Int, in channels: [Channel]) {
        let to = swapTarget(ch, n, in: channels)
        for h in numberHolders(ch.remoteId, n, in: channels) { numbers[h.remoteId] = to == h.number ? nil : to }
        numbers[ch.remoteId] = n == ch.number ? nil : n
    }

    public mutating func rename(_ remoteId: String, _ name: String?) {
        let t = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        names[remoteId] = (t?.isEmpty ?? true) ? nil : t
    }

    public mutating func setHidden(_ remoteIds: [String], _ hide: Bool) {
        if hide { hidden.formUnion(remoteIds) } else { hidden.subtract(remoteIds) }
    }

    // MARK: - Merges

    /// Hand merges over the automatic ones (less those taken out), with chains flattened to their last head.
    public func effectiveMerges(auto: [String: String]) -> [String: String] {
        var m = auto.filter { !unmerged.contains($0.key) && merges[$0.key] == nil && merges[$0.value] == nil }
        for (k, v) in merges { m[k] = v }
        var out: [String: String] = [:]
        for k in m.keys {
            var h = m[k]!, seen: Set<String> = [k]
            while let n = m[h], !seen.contains(h) { seen.insert(h); h = n }
            if h != k { out[k] = h }
        }
        return out
    }

    /// Long OK › Merge channel: `member` plays through `head` (a member of something already moves along with it).
    public mutating func merge(_ member: String, into head: String, auto: [String: String] = [:]) {
        let eff = effectiveMerges(auto: auto)
        let h = eff[head] ?? head
        guard member != h else { return }
        for (m, x) in eff where x == member { merges[m] = h; unmerged.remove(m) }
        merges[member] = h
        unmerged.remove(member)
    }

    /// View merged channels' switch off: `member` shows on its own again.
    public mutating func unmerge(_ member: String, auto: [String: String] = [:]) {
        merges[member] = nil
        if auto[member] != nil { unmerged.insert(member) }
    }

    /// Unmerge all: every channel merged into `head` shows on its own again.
    public mutating func unmergeAll(_ head: String, auto: [String: String] = [:]) {
        for (m, h) in effectiveMerges(auto: auto) where h == head { unmerge(m, auto: auto) }
    }

    // MARK: - Your categories

    /// In rail order: by placement, then their own order.
    public var orderedGroups: [ChannelGroup] {
        groups.enumerated().sorted { a, b in
            let pa = GroupPlacement.allCases.firstIndex(of: a.element.placement)!, pb = GroupPlacement.allCases.firstIndex(of: b.element.placement)!
            if pa != pb { return pa < pb }
            if a.element.sortOrder != b.element.sortOrder { return a.element.sortOrder < b.element.sortOrder }
            return a.offset < b.offset
        }.map(\.element)
    }

    @discardableResult
    public mutating func createGroup(_ name: String) -> String {
        let g = ChannelGroup(name: name, sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1)
        groups.append(g)
        return g.id
    }

    public mutating func editGroup(_ id: String, _ f: (inout ChannelGroup) -> Void) {
        if let i = groups.firstIndex(where: { $0.id == id }) { f(&groups[i]) }
    }

    public mutating func deleteGroup(_ id: String) { groups.removeAll { $0.id == id } }

    public mutating func addToGroup(_ id: String, _ remoteId: String) {
        editGroup(id) { if !$0.channels.contains(remoteId) { $0.channels.append(remoteId) } }
    }

    public mutating func removeFromGroup(_ id: String, _ remoteId: String) { editGroup(id) { $0.channels.removeAll { $0 == remoteId } } }

    /// Saves your categories' order (`ids` in the new order), numbering them 0…n−1.
    public mutating func setGroupOrder(_ ids: [String]) {
        for (i, id) in ids.enumerated() { editGroup(id) { $0.sortOrder = i } }
    }

    /// Moves one of your categories `delta` steps among `shown` ones with the same placement.
    public mutating func moveGroup(_ id: String, _ delta: Int, shown: Set<String>) {
        let all = orderedGroups
        guard let g = all.first(where: { $0.id == id }) else { return }
        guard let order = stepAmong(all.map(\.id), id, delta, peer: { x in shown.contains(x) && all.first { $0.id == x }?.placement == g.placement }) else { return }
        setGroupOrder(order)
    }
}

/// `all` with `item` moved `delta` steps among its peers (others are stepped over); nil when it can't move.
public func stepAmong<T: Equatable>(_ all: [T], _ item: T, _ delta: Int, peer: (T) -> Bool) -> [T]? {
    let peers = all.filter { $0 == item || peer($0) }
    guard let i = peers.firstIndex(of: item) else { return nil }
    let j = max(0, min(peers.count - 1, i + delta))
    if i == j { return nil }
    var rest = all.filter { $0 != item }
    guard let at = rest.firstIndex(of: peers[j]) else { return nil }
    rest.insert(item, at: at + (delta > 0 ? 1 : 0))
    return rest
}

/// [order] with the item at `i` moved `d` steps, staying among items with the same placement; nil if it can't (moveWithin).
public func moveWithin<T>(_ order: [T], _ i: Int, _ d: Int, placement: (T) -> GroupPlacement) -> [T]? {
    let j = i + d
    guard order.indices.contains(i), order.indices.contains(j), placement(order[j]) == placement(order[i]) else { return nil }
    var o = order
    o.insert(o.remove(at: i), at: j)
    return o
}
