import Foundation

// Between PlaylistEdits and a backup / sync snapshot's BPlaylist (Android BackupRepository.export / applyUserData), so a
// box's channel and category edits travel to and from Android boxes.

extension Kind {
    /// The Android Kind name.
    public var backupName: String { rawValue.uppercased() }
    public init?(backupName: String) { self.init(rawValue: backupName.lowercased()) }
}

extension PlaylistEdits {
    /// Fills `b`'s per-playlist edit fields. `categories`: each kind's categories (all of them get a place, as Android
    /// exports every row); `favourites` are passed through; guide links whose address holds one of `secrets` are left out.
    public func export(into b: inout BPlaylist, categories: [Kind: [Category]], favourites: [BFavourite] = [], secrets: [String] = []) {
        b.nameStrip = nameStrip
        b.categoryStrip = categoryStrip
        var cats: [BCategory] = []
        for kind in [Kind.live, .movie, .series] {
            let list = ordered(categories[kind] ?? [], kind: kind)
            for (i, c) in list.enumerated() {
                let e = category(kind, c.remoteId)
                cats.append(BCategory(kind: kind.backupName, remoteId: c.remoteId, hidden: e.hidden, sortOrder: e.sortOrder ?? i, pinned: e.pinned,
                                      sortBy: (e.sortBy ?? .PLAYLIST).rawValue, parentalLock: e.parentalLock))
            }
        }
        b.categories = cats
        b.groups = orderedGroups.map { BGroup(name: $0.name, sortOrder: $0.sortOrder, channels: $0.channels, placement: $0.placement.rawValue, sortBy: ($0.sortBy ?? .PLAYLIST).rawValue) }
        b.favourites = favourites
        b.channelOrder = channelOrder.keys.sorted().compactMap { k in channelOrder[k].flatMap { $0.isEmpty ? nil : BChannelOrder(category: k, channels: $0) } }
        b.channelNumbers = numbers.keys.sorted().map { BChannelNumber(channel: $0, number: numbers[$0]!) }
        b.lockedChannels = locked.sorted()
        b.hiddenChannels = hidden.sorted()
        let web = logos.filter { $0.value.hasPrefix("http://") || $0.value.hasPrefix("https://") }
        b.channelEdits = Set(names.keys).union(offsets.keys).union(web.keys).sorted().map {
            BChannelEdit(channel: $0, name: names[$0], offsetMinutes: offsets[$0], logo: web[$0])
        }
        b.merges = merges.keys.sorted().map { BMerge(member: $0, head: merges[$0]!) }
        b.mergeOn = mergeOn
        b.guideLinks = guideLinks.keys.sorted().compactMap { ch in
            let l = guideLinks[ch]!
            if !l.isNoGuide, !l.source.hasPrefix("own:"), BackupLogins.urlHoldsAny(l.source, secrets) { return nil }
            return BGuideLink(channel: ch, source: l.isNoGuide ? "" : l.source, xmltvId: l.xmltvId)
        }
    }

    /// The edits a backup / snapshot playlist carries (a mirror replaces this box's with them).
    public static func imported(_ b: BPlaylist) -> PlaylistEdits {
        var e = PlaylistEdits()
        e.nameStrip = b.nameStrip
        e.categoryStrip = b.categoryStrip
        let ordered = Set(b.channelOrder.filter { !$0.channels.isEmpty }.map(\.category))
        for bc in b.categories {
            guard let kind = Kind(backupName: bc.kind) else { continue }
            // From before Sort by: a category with a saved channel order was manual.
            let by = bc.sortBy.flatMap(SortBy.init(rawValue:)) ?? (kind == .live && ordered.contains(bc.remoteId) ? .MANUAL : .PLAYLIST)
            e.editCategory(kind, bc.remoteId) {
                $0 = CategoryEdit(hidden: bc.hidden, sortOrder: bc.sortOrder, pinned: bc.pinned, sortBy: by == .PLAYLIST ? nil : by, parentalLock: bc.parentalLock)
            }
        }
        // From before Sort by: your categories were always in their own order.
        e.groups = b.groups.sorted { $0.sortOrder < $1.sortOrder }.map {
            ChannelGroup(name: $0.name, sortOrder: $0.sortOrder, channels: $0.channels, placement: GroupPlacement(rawValue: $0.placement) ?? .NORMAL,
                         sortBy: $0.sortBy.flatMap(SortBy.init(rawValue:)).map { $0 == .PLAYLIST ? nil : $0 } ?? .MANUAL)
        }
        for o in b.channelOrder where !o.channels.isEmpty { e.channelOrder[o.category] = o.channels }
        for n in b.channelNumbers { e.numbers[n.channel] = n.number }
        e.locked = Set(b.lockedChannels)
        e.hidden = Set(b.hiddenChannels)
        for x in b.channelEdits {
            if let n = x.name { e.names[x.channel] = n }
            if let o = x.offsetMinutes { e.offsets[x.channel] = o }
            if let l = x.logo { e.logos[x.channel] = l }
        }
        for m in b.merges where m.member != m.head { e.merges[m.member] = m.head }
        e.mergeOn = b.mergeOn
        for g in b.guideLinks { e.guideLinks[g.channel] = g.xmltvId.isEmpty ? .noGuide : GuideLinkEdit(source: g.source, xmltvId: g.xmltvId) }
        return e
    }
}
