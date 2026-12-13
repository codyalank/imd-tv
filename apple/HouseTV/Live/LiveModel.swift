import SwiftUI
import Combine
import IMDKit

/// A programme as the guide shows it (data/repo GuideProgramme).
struct GuideProgramme: Equatable, Hashable {
    var start: Int64; var stop: Int64; var title: String; var desc: String?; var episode: String? = nil; var ageRating: Int? = nil
    /// Made from the channel's name (name as guide): no real times or description to show (upstream d8d87b5).
    var fromName = false
}

/// Where the guide gets programmes from (the EPG store); keyed by channel remoteId.
@MainActor
protocol GuideData: AnyObject {
    func programmes(provider: String, channels: [Channel], from: Int64, to: Int64) async -> [String: [GuideProgramme]]
    var updating: Bool { get }
}

final class NoGuide: GuideData {
    func programmes(provider: String, channels: [Channel], from: Int64, to: Int64) async -> [String: [GuideProgramme]] { [:] }
    var updating: Bool { false }
}

/// A channel of a playlist, with the user's name/number/logo on top (ChannelEntity + displayName).
struct LiveChannel: Identifiable, Equatable, Hashable {
    let provider: String
    let ch: Channel
    var name: String
    var number: Int?
    var logo: String? = nil
    /// Parental Lock on it or on its category.
    var locked = false
    /// Other channels are merged into it (Merge options › View merged channels).
    var mergeHead = false
    var id: String { UserStore.key(provider, ch.remoteId) }
    var hasCatchUp: Bool { (ch.archiveDays ?? 0) > 0 && catchUpOn }
}

/// Global switch from Settings › Playback › Catch-up.
var catchUpOn = true

/// One entry of the category rail (data/repo RailEntry).
enum RailEntry: Equatable, Hashable {
    case favourites, recent
    /// Every channel with catch-up (#75), whatever its category.
    case catchUp
    case provider(IMDKit.Category)
    /// One of your categories.
    case group(ChannelGroup)
    var key: String {
        switch self { case .favourites: "fav"; case .recent: "recent"; case .catchUp: "catchup"; case .provider(let c): "c" + c.remoteId; case .group(let g): "g" + g.id }
    }
    var title: String {
        switch self {
        case .favourites: S.s("live_rail_favourites")
        case .recent: S.s("live_rail_recent")
        case .catchUp: S.s("live_menu_catchup")
        case .provider(let c): c.name.isEmpty ? S.s("live_uncategorised") : c.name
        case .group(let g): g.name
        }
    }
    var category: IMDKit.Category? { if case .provider(let c) = self { return c }; return nil }
    var group: ChannelGroup? { if case .group(let g) = self { return g }; return nil }
}

struct RailItem: Equatable { var entry: RailEntry; var count: Int }

/// Channels watched, oldest first (newest 20), and the one being viewed while stepping back (Timeline.kt ChannelHistory).
struct ChannelHistory {
    private var list: [LiveChannel] = []
    private var at = -1
    mutating func played(_ ch: LiveChannel) {
        if list.indices.contains(at), list[at].id == ch.id { return }
        list.removeAll { $0.id == ch.id }
        list.append(ch)
        if list.count > 20 { list.removeFirst() }
        at = list.count - 1
    }
    mutating func step(_ dir: Int) -> LiveChannel? {
        let to = at - dir
        guard list.indices.contains(to) else { return nil }
        at = to
        return list[to]
    }
    mutating func clear() { list.removeAll(); at = -1 }
}

enum Timeline {
    static let MIN: Int64 = 60_000
    static let HALF_HOUR: Int64 = 30 * 60_000
    static func windowStart(_ now: Int64) -> Int64 { now - now % HALF_HOUR }
    /// Offset from the window start and visible length, in whole minutes.
    static func span(_ start: Int64, _ stop: Int64, _ from: Int64, _ to: Int64) -> (offsetMin: Int, lengthMin: Int)? {
        let s = max(start, from), e = min(stop, to)
        if e <= s { return nil }
        return (Int((s - from) / MIN), Int((e - s) / MIN))
    }
    static func stepCursor(_ progs: [GuideProgramme], _ at: Int64?, _ now: Int64, _ dir: Int) -> Int64? {
        let t = at.flatMap { $0 > now ? $0 : nil } ?? now
        let cur = progs.first { $0.start <= t && t < $0.stop }
        if dir > 0 { return cur?.stop ?? progs.first { $0.start > t }?.start ?? (windowStart(t) + HALF_HOUR) }
        if at == nil || t == now { return at }
        let from = cur?.start ?? t
        let to = progs.last { $0.stop <= from }?.start ?? windowStart(from - 1)
        return to > now ? to : nil
    }
    static func cursorAt(_ cursor: Int64?, _ now: Int64, _ past: Bool) -> Int64 { cursor.flatMap { past || $0 > now ? $0 : nil } ?? now }
    static func stepPast(_ progs: [GuideProgramme], _ at: Int64, _ now: Int64, _ dir: Int, _ limit: Int64) -> Int64? {
        let cur = progs.first { $0.start <= at && at < $0.stop }
        if dir > 0 {
            guard let next = progs.first(where: { $0.start >= (cur?.stop ?? (at + 1)) }) else { return nil }
            return next.stop <= now ? next.start : nil
        }
        return progs.last { $0.stop <= (cur?.start ?? at) && $0.start >= limit }?.start ?? at
    }
}

/// Channel `delta` places from `current` in `ids`, wrapping at the ends.
func zap(_ ids: [String], _ current: String, _ delta: Int) -> String? {
    guard !ids.isEmpty else { return nil }
    guard let i = ids.firstIndex(of: current) else { return ids.first }
    return ids[((i + delta) % ids.count + ids.count) % ids.count]
}


/// Port of LiveViewModel: the live guide's data and actions, with the user's channel and category edits
/// (App/ChannelEdits.swift) applied everywhere it lists channels: the rail, the guide, zapping, number entry, and the
/// search / Sports lists that ask `catalogue()`.
@MainActor
final class LiveModel: ObservableObject {
    static let WINDOW: Int64 = 5 * Timeline.HALF_HOUR
    static let MAX_SHIFT = 7 * 48
    static let DAY: Int64 = 86_400_000

    let app: AppModel
    let user: UserStore
    var edits: EditsStore { app.edits }
    var guide: GuideData = NoGuide()
    let player = MediaPlayer.shared

    @Published private(set) var rail: [RailItem]? = nil
    @Published private(set) var entry: RailEntry?
    @Published private(set) var channels: [LiveChannel] = []
    @Published private(set) var listingKey: String?
    @Published private(set) var programmes: [String: [GuideProgramme]] = [:]
    @Published private(set) var now = nowMs()
    @Published var timeShift = 0
    @Published var cursor: Int64?
    @Published var inPast = false
    @Published var focused: LiveChannel?
    @Published private(set) var previewed: LiveChannel?
    @Published private(set) var previewedUrl: String?
    @Published private(set) var recents: [LiveChannel] = []
    @Published private(set) var recentProgrammes: [String: [GuideProgramme]] = [:]
    @Published var typed = ""
    /// A channel parental controls kept from playing (PIN cancelled, or autoplay): full screen says so, OK asks again.
    @Published private(set) var lockedChannel: LiveChannel?

    // Guide UI state kept across full screen (GuideState / guidePos).
    @Published var focusIndex = 0
    @Published var firstRow = 0
    @Published var previewing = false
    @Published var railOpen = false
    @Published var openRail = false
    /// A channel being moved in the guide (Long OK › Move): the list as it will be saved.
    @Published var rowMove: RowMove?
    /// Long OK › Merge options › Merge: the channel to merge; arrows pick the one to merge it into.
    @Published var rowMerge: LiveChannel?
    /// The rows the guide draws: the moving order while a channel is carried.
    var listShown: [LiveChannel] { rowMove?.order ?? channels }

    private var history = ChannelHistory()
    private var providerId: String?
    private var nowTimer: Timer?
    private var loadTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    /// The merged channel playing: the sources still to try when one fails.
    private var fallback: (id: String, rest: [Channel])?
    private var errorWatch: Any?

    init(app: AppModel, user: UserStore) {
        self.app = app; self.user = user
        nowTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickNow() }
        }
        errorWatch = player.$errorTick.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.sourceFailed() }
        }
        ParentalGate.shared.settings = { [weak app] in app?.settings ?? AppSettings() }
    }

    var windowStart: Int64 { Timeline.windowStart(now) + Int64(timeShift) * Timeline.HALF_HOUR }

    /// The channel the player is showing.
    var previewingId: String? {
        guard let p = previewed, previewedUrl != nil, previewedUrl == player.playingUrl else { return nil }
        return p.id
    }

    private func tickNow() {
        let old = Timeline.windowStart(now)
        now = nowMs()
        if Timeline.windowStart(now) != old { reloadProgrammes() }
    }

    // MARK: catalogue with the user's edits

    private var viewCache: (key: String, view: LiveCatalogueView)?
    private var autoCache: (key: String, merges: [String: String])?
    private var logoCache: (key: String, logos: [String: ChannelLogos])?

    /// The playlist's channel clean-up list (and Remove special characters).
    private var stripCache: (key: String, strip: [String])?
    func strip(_ provider: String) -> [String] {
        let raw = edits.edits(provider).nameStrip, sym = app.settings.removeNameSymbols
        let key = "\(sym)|" + raw
        if let c = stripCache, c.key == key { return c.strip }
        let v = channelStrip(raw, symbols: sym)
        stripCache = (key, v)
        return v
    }
    func categoryStrip(_ provider: String) -> [String] { parseStripList(edits.edits(provider).categoryStrip) }

    /// The current playlist's live catalogue with the edits applied (cached until the catalogue, edits or settings change).
    func catalogue(_ provider: String? = nil) -> LiveCatalogueView? {
        guard let pid = provider ?? app.current?.id, let store = app.store else { return nil }
        let s = app.settings
        let e = edits.edits(pid)
        let key = "\(pid)|\(app.revision)|\(edits.revision)|\(s.hideHeaderChannels)|\(s.mergeChannels)|\(s.mergeAcross)|\(s.mergeBy)|\(s.removeNameSymbols)"
        if let c = viewCache, c.key == key { return c.view }
        let cats = (try? store.liveCategories(provider: pid)) ?? []
        let all = (try? store.channels(provider: pid, category: nil)) ?? []
        var auto: [String: String] = [:]
        if s.mergeChannels && e.mergeOn {
            let akey = "\(pid)|\(app.revision)|\(e.nameStrip)|\(s.removeNameSymbols)|\(s.mergeAcross)|\(s.mergeBy)|\(e.hidden.hashValue)|\(e.merges.hashValue)|\(e.unmerged.hashValue)"
            if let a = autoCache, a.key == akey { auto = a.merges } else {
                // Guide order: categories in the user's order, each category's channels as listed.
                var byCat: [String: [Channel]] = [:]
                for c in all { byCat[c.categoryRemoteId ?? "", default: []].append(c) }
                let known = Set(cats.map(\.remoteId))
                let ordered = e.ordered(cats, kind: .live).flatMap { c in e.guideOrder(byCat[c.remoteId] ?? [], category: c.remoteId) }
                    + all.filter { !known.contains($0.categoryRemoteId ?? "") }
                auto = autoMerges(ordered, strip: strip(pid), across: s.mergeAcross, byResolution: s.mergeBy == .RESOLUTION, hidden: e.hidden,
                                  exclude: Set(e.merges.keys).union(e.merges.values).union(e.unmerged))
                autoCache = (akey, auto)
            }
        }
        let v = LiveCatalogueView(categories: cats, channels: all, edits: e, hideHeader: s.hideHeaderChannels, autoMerges: auto)
        viewCache = (key, v)
        return v
    }

    /// False when the playlist has no live channels at all, hidden ones included: then "all categories hidden" would be wrong (#113).
    var hasChannels: Bool { !(catalogue()?.byId.isEmpty ?? true) }

    /// The automatic merges in use (for the merge menus' unmerge bookkeeping).
    private func autoMergesNow() -> [String: String] { _ = catalogue(); return autoCache?.merges ?? [:] }

    /// Logos besides the playlist's (tv-logos, pack, guide icons), per channel.
    private func storeLogos(_ pid: String) -> [String: ChannelLogos] {
        let key = "\(pid)|\(app.revision)"
        if let c = logoCache, c.key == key { return c.logos }
        let l = (try? app.guide.store?.channelLogos(provider: pid)) ?? [:]
        logoCache = (key, l)
        return l
    }

    func liveChannel(_ provider: String, _ c: Channel) -> LiveChannel {
        let e = edits.edits(provider)
        let head = provider == app.current?.id && (catalogue()?.isMergeHead(c.remoteId) ?? false)
        let name = displayName(head ? baseName(c.name) : c.name, customName: e.names[c.remoteId], strip: strip(provider))
        let order = app.settings.logoOrder.compactMap { LogoSourceKind(rawValue: $0.rawValue) }
        let logo = e.logos[c.remoteId] ?? shownLogo(playlistLogo: c.logo, storeLogos(provider)[c.remoteId] ?? ChannelLogos(), order: order)
        return LiveChannel(provider: provider, ch: c, name: name, number: e.number(c), logo: logo, locked: e.isLocked(c), mergeHead: head)
    }

    /// A category for the rail and menus: its name after Category name clean-up.
    func cleaned(_ c: IMDKit.Category) -> IMDKit.Category {
        guard let p = app.current?.id else { return c }
        var x = c; x.name = categoryName(c.name, strip: categoryStrip(p)); return x
    }

    private func favouriteChannels(_ v: LiveCatalogueView, _ pid: String) -> [Channel] {
        user.favourites(of: pid).compactMap { v.byId[$0] }.filter(v.isShown)
    }

    /// The Catch-up tab: channels in a hidden category stay when they're in Favourites or your own categories.
    private func catchUpList(_ v: LiveCatalogueView, _ pid: String) -> [Channel] {
        let e = edits.edits(pid)
        let kept = Set(user.favourites(of: pid)).union(e.groups.flatMap(\.channels))
        return v.catchUpChannels(kept: kept, number: e.number)
    }

    private func groupChannels(_ g: ChannelGroup, _ v: LiveCatalogueView) -> [Channel] {
        g.channels.compactMap { v.byId[$0] }.filter(v.isShown)
    }

    /// (Re)loads the active playlist's rail; keeps the selected entry when it still exists.
    func reload() {
        guard let p = app.current, let v = catalogue() else { rail = []; channels = []; return }
        if providerId != p.id { resetForPlaylistSwitch() }
        providerId = p.id
        let e = edits.edits(p.id)
        recents = user.recentKeys.compactMap { k in
            let parts = k.split(separator: "\u{1}", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0] == p.id, let c = v.byId[parts[1]], v.isShown(c) else { return nil }
            return liveChannel(p.id, c)
        }
        var items: [RailItem] = []
        let groups = e.orderedGroups
        func groupsAt(_ pl: GroupPlacement) { for g in groups where g.placement == pl { items.append(RailItem(entry: .group(g), count: groupChannels(g, v).count)) } }
        groupsAt(.TOP)
        items.append(RailItem(entry: .favourites, count: favouriteChannels(v, p.id).count))
        if app.settings.showRecent { items.append(RailItem(entry: .recent, count: recents.count)) }
        if app.settings.catchUpOn { items.append(RailItem(entry: .catchUp, count: catchUpList(v, p.id).count)) }
        groupsAt(.NORMAL)
        items += v.visibleCategories.map { RailItem(entry: .provider(cleaned($0)), count: v.shown(in: $0.remoteId).count) }
        groupsAt(.BOTTOM)
        rail = items.filter { $0.count > 0 }
        let entries = rail!.map(\.entry)
        let saved = app.settings.lastLiveEntryKey
        let lastCat = focused?.ch.categoryRemoteId
        entry = entries.first { $0.key == entry?.key } ?? entries.first { $0.key == saved }
            ?? entries.first { $0.category?.remoteId == lastCat }
            ?? entries.first { $0 != .catchUp } ?? entries.first // the guide still opens on a category, not on Catch-up
        loadChannels()
        loadRecentProgrammes()
    }

    /// Sort by for a rail entry (issue #9): Favourites follow Settings, Recent is as watched.
    func sortOf(_ e: RailEntry) -> SortBy {
        guard let p = app.current?.id else { return .PLAYLIST }
        switch e {
        case .favourites: return app.settings.favouritesSortBy ?? .PLAYLIST
        case .recent, .catchUp: return .MANUAL
        case .provider(let c): return edits.edits(p).sortBy(category: c.remoteId)
        case .group(let g): return edits.edits(p).groups.first { $0.id == g.id }?.sortBy ?? .PLAYLIST
        }
    }

    /// An entry's channels before Sort by (hidden and merged-in ones left out).
    private func rawChannels(_ e: RailEntry, _ v: LiveCatalogueView, _ pid: String) -> [Channel] {
        switch e {
        case .favourites: return favouriteChannels(v, pid)
        case .recent: return recents.map(\.ch)
        case .catchUp: return catchUpList(v, pid)
        case .provider(let c): return v.shown(in: c.remoteId)
        case .group(let g): return edits.edits(pid).groups.first { $0.id == g.id }.map { groupChannels($0, v) } ?? []
        }
    }

    /// An entry's channels as the guide lists them.
    func channels(of e: RailEntry) -> [LiveChannel] {
        guard let pid = app.current?.id, let v = catalogue() else { return [] }
        let list = rawChannels(e, v, pid).map { liveChannel(pid, $0) }
        let by = sortOf(e)
        if by == .MANUAL { return list }
        let named = Dictionary(list.map { ($0.ch.remoteId, $0.name) }, uniquingKeysWith: { a, _ in a })
        let order = PlaylistEdits.sorted(list.map(\.ch), by: by, playlistIndex: v.playlistIndex, name: { named[$0.remoteId] ?? $0.name })
        let byId = Dictionary(list.map { ($0.ch.remoteId, $0) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { byId[$0.remoteId] }
    }

    private func loadChannels() {
        guard providerId != nil, let e = entry else { channels = []; listingKey = nil; return }
        channels = channels(of: e)
        listingKey = e.key
        reloadProgrammes()
    }

    func select(_ e: RailEntry) {
        entry = e
        leavePast()
        loadChannels()
        focusIndex = channels.firstIndex { $0.id == focused?.id } ?? 0
        firstRow = max(0, focusIndex - 1)
    }

    func resetForPlaylistSwitch() {
        entry = nil; focused = nil; previewed = nil; history.clear(); leavePast(); focusIndex = 0; firstRow = 0
    }

    func reloadProgrammes() {
        guard let p = providerId else { programmes = [:]; return }
        let list = channels.map(\.ch)
        let w = windowStart
        let from = min(w, nowMs()) - (inPast ? 6 * 3_600_000 : 0)
        loadTask?.cancel()
        loadTask = Task {
            let m = await programmes(provider: p, channels: list, from: from, to: w + Self.WINDOW)
            if Task.isCancelled { return }
            var out: [String: [GuideProgramme]] = [:]
            for (rid, v) in m { out[UserStore.key(p, rid)] = v }
            self.programmes = out
        }
    }

    /// The guide's programmes, plus name as guide for channels with nothing in the window (upstream d944150, e5c4e28):
    /// set by hand (Guide options), or with TV guide › Event channels on, those whose name looks like an event.
    private func programmes(provider p: String, channels list: [Channel], from: Int64, to: Int64) async -> [String: [GuideProgramme]] {
        var m = await guide.programmes(provider: p, channels: list, from: from, to: to)
        let s = app.settings
        guard s.nameGuideAuto || !s.nameGuideChannels.isEmpty else { return m }
        for c in list where (m[c.remoteId] ?? []).isEmpty {
            guard let title = nameGuide(s, provider: p, remoteId: c.remoteId, name: liveChannel(p, c).name) else { continue }
            m[c.remoteId] = nameGuideDays(title, from: from, to: to).map { GuideProgramme(start: $0.start, stop: $0.stop, title: title, desc: nil, fromName: true) }
        }
        return m
    }

    /// Guide options › Use channel name as guide, for this channel.
    func toggleNameGuide(_ ch: LiveChannel) {
        let k = nameGuideKey(provider: ch.provider, remoteId: ch.ch.remoteId)
        app.updateSettings { if $0.nameGuideChannels.contains(k) { $0.nameGuideChannels.remove(k) } else { $0.nameGuideChannels.insert(k) } }
        reloadProgrammes(); loadRecentProgrammes()
    }
    func usesNameGuide(_ ch: LiveChannel) -> Bool { app.settings.nameGuideChannels.contains(nameGuideKey(provider: ch.provider, remoteId: ch.ch.remoteId)) }

    private func loadRecentProgrammes() {
        guard let p = providerId else { return }
        let list = recents.map(\.ch); let n = nowMs()
        Task {
            let m = await programmes(provider: p, channels: list, from: n, to: n + 12 * 3_600_000)
            var out: [String: [GuideProgramme]] = [:]
            for (rid, v) in m { out[UserStore.key(p, rid)] = v }
            self.recentProgrammes = out
        }
    }

    // MARK: cursor

    func leavePast() { inPast = false; cursor = nil; if timeShift != 0 { timeShift = 0; reloadProgrammes() } }

    @discardableResult
    func moveCursor(_ progs: [GuideProgramme], _ dir: Int, _ windowMin: Int, _ archiveDays: Int? = nil) -> Bool {
        let n = nowMs()
        if inPast {
            let to = Timeline.stepPast(progs, cursor ?? n, n, dir, n - Int64(archiveDays ?? 0) * Self.DAY)
            if to == nil { leavePast() } else if to != cursor { _ = showCursor(to, windowMin) } else { return false }
            return true
        }
        let to = Timeline.stepCursor(progs, cursor, n, dir)
        if to == cursor { return false }
        return showCursor(to, windowMin)
    }

    func enterPast(_ ch: LiveChannel, _ windowMin: Int) {
        Task {
            let n = nowMs()
            guard let p = await catchUpProgrammes(ch).first(where: { $0.stop <= n }) else { return }
            inPast = true
            _ = showCursor(p.start, windowMin)
        }
    }

    private func showCursor(_ to: Int64?, _ windowMin: Int) -> Bool {
        let n = nowMs()
        let base = Timeline.windowStart(n)
        let ws = base + Int64(timeShift) * Timeline.HALF_HOUR
        var shift = timeShift
        if let to {
            if to < ws || to >= ws + Int64(windowMin) * 60_000 - Timeline.HALF_HOUR {
                shift = Int((Double(to - base) / Double(Timeline.HALF_HOUR)).rounded(.down))
            }
        } else { shift = 0 }
        if shift > Self.MAX_SHIFT { return false }
        cursor = to
        if shift != timeShift { timeShift = shift; reloadProgrammes() }
        return true
    }

    /// `ch`'s programmes still in its catch-up window, the one on now included (#98), newest first.
    func catchUpProgrammes(_ ch: LiveChannel) async -> [GuideProgramme] {
        guard let days = ch.ch.archiveDays, catchUpOn else { return [] }
        let n = nowMs()
        let m = await guide.programmes(provider: ch.provider, channels: [ch.ch], from: n - Int64(days) * Self.DAY, to: n)
        return (m[ch.ch.remoteId] ?? []).filter { $0.start <= n }.sorted { $0.start > $1.start }
    }

    /// Opens a catch-up programme full screen with the movie controls (set by the app's root: `title`).
    var openCatchUp: (String) -> Void = { _ in }
    /// The catch-up playing: its other link, tried when the first fails (Xtream's timeshift.php form).
    private var catchUpFallback: StreamRequest?
    /// Xtream server zones, asked once a session.
    private var zones: [String: TimeZone] = [:]

    /// Plays programme `p` of `ch` from its archive, `startMs` into it. A programme still on air keeps its full length: the
    /// stream ends at now.
    func playCatchUp(_ ch: LiveChannel, _ p: GuideProgramme, startMs: Int64 = 0) {
        previewTask?.cancel()
        previewTask = Task {
            let s = app.settings
            if !(await ParentalGate.shared.allow(parentalLocked(s, locked: ch.locked, age: p.ageRating), key: "c\(ch.id)@\(p.start)", until: p.stop, ask: true)) { return }
            guard let prov = app.providers.first(where: { $0.id == ch.provider }) else { return }
            let urls = await catchUpLinks(prov, ch.ch, p.start, p.stop)
            guard let first = urls.first, !Task.isCancelled else { NSLog("HouseTV: no catch-up link for %@", ch.name); return }
            let login = app.login(for: prov)
            previewed = nil; previewedUrl = nil; fallback = nil
            catchUpFallback = urls.dropFirst().first.map { streamRequest($0, userAgent: prov.userAgent, login: login) }
            player.play(streamRequest(first, userAgent: prov.userAgent, login: login), startMs: startMs)
            openCatchUp("\(ch.name) · \(p.title)")
        }
    }

    /// Catch-up links (AppContainer.catchUpLinks): an M3U template, else Xtream's on the panel's own clock. The panel's
    /// archive is indexed by its own guide, so when that guide needs an offset (-60: an hour ahead) the programme is asked
    /// for at its time on that guide; otherwise catch-up played the hour before (upstream 0ad0bc2).
    private func catchUpLinks(_ prov: Provider, _ ch: Channel, _ start: Int64, _ stop: Int64) async -> [String] {
        if prov.type == .m3u {
            if let u = m3uCatchUpUrl(liveUrl: ch.streamUrl, packed: ch.catchupSource, startMs: start, stopMs: stop, nowMs: nowMs()) { return [u] }
            if ch.catchupSource?.split(separator: "|", maxSplits: 1).first != "xc" { return [] }
        }
        var zone = zones[prov.id]
        if zone == nil, let sec = app.secret(prov), let x = try? makeSource(prov, sec) as? XtreamSource { zone = await x.serverTimeZone() }
        if let zone { zones[prov.id] = zone }
        let own = (try? app.guide.store?.sources(provider: prov.id))?.first { $0.origin == EpgSource.originPlaylist }
        let shift = -Int64(own?.offsetMinutes ?? 0) * 60_000
        if shift != 0 { NSLog("HouseTV: catch-up on the panel's clock: %lld min", shift / 60_000) }
        return catchUpUrls(liveUrl: ch.streamUrl, startMs: start + shift, stopMs: stop + shift, zone: zone ?? .current)
    }

    // MARK: playing

    func request(for ch: LiveChannel, source: Channel? = nil) -> StreamRequest? {
        guard let p = app.providers.first(where: { $0.id == ch.provider }) else { return nil }
        return streamRequest((source ?? ch.ch).streamUrl, userAgent: p.userAgent, login: app.login(for: p))
    }

    private func onNow(_ ch: LiveChannel) async -> GuideProgramme? {
        let n = nowMs()
        if let p = programmes[ch.id]?.first(where: { $0.start <= n && n < $0.stop }) { return p }
        return (await programmes(provider: ch.provider, channels: [ch.ch], from: n, to: n + 1))[ch.ch.remoteId]?.first { $0.start <= n && n < $0.stop }
    }

    /// Plays `ch` in the guide's preview (and full screen). Parental controls first: a locked channel (its own lock,
    /// its category's, or the programme's rating) needs the PIN; `ask` false (autoplay while scrolling) just doesn't
    /// play it. A merged channel plays its best source (Settings › Channels › Merge by) and falls back to the next.
    func preview(_ ch: LiveChannel, ask: Bool = true) {
        previewed = ch
        previewTask?.cancel()
        previewTask = Task {
            let s = app.settings
            var on: GuideProgramme? = nil
            if s.parentalOn { on = await onNow(ch) }
            let locked = parentalLocked(s, locked: ch.locked, age: on?.ageRating)
            if locked {
                let until = on?.stop ?? (nowMs() + 3_600_000)
                let gate = ParentalGate.shared
                if !(await gate.allow(true, key: "c" + ch.id, until: until, ask: false)) {
                    player.stop() // the locked channel isn't seen behind the PIN box
                    if Task.isCancelled { return }
                    let ok = ask ? await gate.allow(true, key: "c" + ch.id, until: until, ask: true) : false
                    if !ok {
                        if previewed?.id == ch.id { previewed = nil; previewedUrl = nil; lockedChannel = ch }
                        return
                    }
                }
            }
            if Task.isCancelled || previewed?.id != ch.id { return }
            lockedChannel = nil
            var sources = [ch.ch]
            if ch.mergeHead { sources = await orderedSources(ch) }
            if Task.isCancelled || previewed?.id != ch.id { return }
            fallback = sources.count > 1 ? (ch.id, Array(sources.dropFirst())) : nil
            play(ch, sources.first ?? ch.ch)
        }
    }

    private func play(_ ch: LiveChannel, _ src: Channel) {
        guard let req = request(for: ch, source: src) else { return }
        catchUpFallback = nil
        previewedUrl = req.url
        player.play(req, live: true)
        saveLast(ch)
    }

    /// A merged channel's source failed: the next one plays.
    private func sourceFailed() {
        if let c = catchUpFallback, previewed == nil {
            catchUpFallback = nil
            NSLog("HouseTV: catch-up link failed, trying the other form")
            player.play(c)
            return
        }
        guard let f = fallback, let ch = previewed, ch.id == f.id, let next = f.rest.first else { return }
        NSLog("HouseTV: %@ failed, trying %@", ch.name, next.name)
        fallback = (f.id, Array(f.rest.dropFirst()))
        play(ch, next)
    }

    /// Head and members, best first: by quality (Resolution), or the fastest to answer (Latency, one probe at a time,
    /// remembered 30 minutes so zapping back doesn't probe again).
    private var latencyPick: [String: (at: Int64, id: String)] = [:]
    private func orderedSources(_ ch: LiveChannel) async -> [Channel] {
        guard let v = catalogue(ch.provider) else { return [ch.ch] }
        let all = v.sources(ch.ch.remoteId)
        if all.count < 2 { return all.isEmpty ? [ch.ch] : all }
        let best = all.enumerated().sorted { a, b in
            let x = qualityRank(a.element.name), y = qualityRank(b.element.name)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        guard app.settings.mergeBy == .LATENCY else { return best }
        if let c = latencyPick[ch.id], nowMs() - c.at < 30 * 60_000, let pick = all.first(where: { $0.remoteId == c.id }) {
            return [pick] + best.filter { $0.remoteId != c.id }
        }
        var timed: [(Channel, Double)] = []
        for s in all {
            if Task.isCancelled { return best }
            if let req = request(for: ch, source: s), let t = await Self.firstByte(req) { timed.append((s, t)) }
        }
        guard let fastest = timed.min(by: { $0.1 < $1.1 })?.0 else { return best }
        latencyPick[ch.id] = (nowMs(), fastest.remoteId)
        return [fastest] + best.filter { $0.remoteId != fastest.remoteId }
    }

    /// Seconds to the first byte of the stream, nil when it fails or takes over 3 s.
    nonisolated private static func firstByte(_ req: StreamRequest) async -> Double? {
        guard !req.url.hasPrefix("stalker://"), !req.url.hasPrefix(STREMIO_PLAY), let url = URL(string: req.url) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 3)
        for (k, v) in req.headers { r.setValue(v, forHTTPHeaderField: k) }
        let t0 = Date()
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: r)
            guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode) else { return nil }
            for try await _ in bytes { break }
            let t = Date().timeIntervalSince(t0)
            return t <= 3 ? t : nil
        } catch { return nil }
    }

    private func saveLast(_ ch: LiveChannel) {
        let key: String? = (entry == .favourites && channels.contains { $0.id == ch.id }) ? entry?.key : nil
        app.updateSettings { $0.lastLiveChannelId = ch.id; $0.lastLiveEntryKey = key }
    }

    /// A channel started full screen (or zapped to): Recents and the last channel.
    func watched(_ ch: LiveChannel) {
        history.played(ch)
        user.watched(ch.id)
        saveLast(ch)
        if let p = providerId, let v = catalogue() {
            recents = user.recentKeys.compactMap { k in
                let parts = k.split(separator: "\u{1}", maxSplits: 1).map(String.init)
                guard parts.count == 2, parts[0] == p, let c = v.byId[parts[1]], v.isShown(c) else { return nil }
                return liveChannel(p, c)
            }
        }
    }

    /// Clear the Recently-watched rail (Settings › Channels › Clear recently watched).
    func clearRecents() {
        user.clearRecents()
        recents = []
        recentProgrammes = [:]
        reload()
    }

    func zapBy(_ delta: Int) {
        guard listingKey == entry?.key, let cur = focused?.id, let id = zap(channels.map(\.id), cur, delta),
              let ch = channels.first(where: { $0.id == id }), ch.id != cur else { return }
        history.played(ch)
        focused = ch
        preview(ch)
        if entry != .recent { watched(ch) }
    }

    func toPreviousChannel(_ dir: Int) { if let ch = history.step(dir) { switchTo(ch) } }

    /// The rail entry a channel lives in (its category), for jumping to it.
    private func entryOf(_ ch: LiveChannel) -> RailEntry? {
        rail?.map(\.entry).first { $0.category?.remoteId == (ch.ch.categoryRemoteId ?? "") }
    }

    /// A Recents card: play it and select its category.
    func switchTo(_ ch: LiveChannel) {
        if !channels.contains(where: { $0.id == ch.id }), let e = entryOf(ch) { select(e) }
        focused = ch
        focusIndex = channels.firstIndex { $0.id == ch.id } ?? focusIndex
        preview(ch)
        watched(ch)
    }

    /// Developer check (devicectl launch args): `-testplay <n>` plays channel n of the current list; `-testts YES`
    /// turns an Xtream .m3u8 link into its raw .ts form, which goes to mpv. Returns the channel played.
    func devTestPlay() -> LiveChannel? {
        let d = UserDefaults.standard
        guard d.object(forKey: "testplay") != nil, channels.indices.contains(d.integer(forKey: "testplay")) else { return nil }
        let ch = channels[d.integer(forKey: "testplay")]
        guard var req = request(for: ch) else { return nil }
        if d.bool(forKey: "testts") { req.url = req.url.replacingOccurrences(of: ".m3u8", with: ".ts") }
        focused = ch; previewed = ch; previewedUrl = req.url
        NSLog("HouseTV: testplay %@", ch.name)
        player.play(req, live: true)
        return ch
    }

    /// Launch on the last channel full screen.
    func startOn(_ ch: LiveChannel) {
        focused = ch
        if let e = rail?.map(\.entry).first(where: { $0.key == app.settings.lastLiveEntryKey }) ?? entryOf(ch) { select(e) }
        focusIndex = channels.firstIndex { $0.id == ch.id } ?? 0
        firstRow = max(0, focusIndex - 1)
        preview(ch)
        watched(ch)
    }

    /// The last channel (Settings › Open on last channel), if it's still in the playlist and not hidden.
    func lastChannel() -> LiveChannel? {
        guard let id = app.settings.lastLiveChannelId, let p = app.current, let v = catalogue() else { return nil }
        let parts = id.split(separator: "\u{1}", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0] == p.id, let c = v.byId[parts[1]], v.isShown(c) else { return nil }
        return liveChannel(p.id, c)
    }

    /// Hidden channels and categories by remote id (merged-in channels count as hidden), for Search and Sports.
    func visibility(_ pid: String) -> (hidden: Set<String>, hiddenCats: Set<String>) {
        guard let v = catalogue(pid) else { return ([], []) }
        let e = edits.edits(pid)
        let cats = Set(v.categories.map(\.remoteId).filter { e.isCategoryHidden(.live, $0) })
        return (e.hidden.union(v.mergedInto.keys), cats)
    }

    // MARK: menu actions (GuideMenus.kt / LiveViewModel)

    private func edit(_ f: (inout PlaylistEdits) -> Void) {
        guard let p = app.current?.id else { return }
        edits.update(p, f)
        reload()
    }

    func toggleFavourite(_ ch: LiveChannel) { user.toggleFavourite(ch.id); reload() }
    func hide(_ ch: LiveChannel) { edit { $0.setHidden([ch.ch.remoteId], true) } }
    func setHidden(_ remoteIds: [String], _ hide: Bool) { edit { $0.setHidden(remoteIds, hide) } }
    /// Blank resets to the provider's name.
    func rename(_ ch: LiveChannel, _ name: String?) { edit { $0.rename(ch.ch.remoteId, name) } }
    func hideCategory(_ c: IMDKit.Category) { edit { $0.setCategoriesHidden(.live, [c.remoteId], true) } }

    /// Gives `ch` number `n`; when another channel shows it, `taken(holder, to)` asks first (unless `confirmed`).
    func changeNumber(_ ch: LiveChannel, _ n: Int, confirmed: Bool = false, taken: (LiveChannel, Int) -> Void = { _, _ in }) {
        guard let p = app.current?.id, let store = app.store else { return }
        let all = (try? store.channels(provider: p, category: nil)) ?? []
        let e = edits.edits(p)
        if !confirmed, let h = e.numberHolders(ch.ch.remoteId, n, in: all).first {
            taken(liveChannel(p, h), e.swapTarget(ch.ch, n, in: all)); return
        }
        edit { $0.changeNumber(ch.ch, n, in: all) }
    }

    /// Enable / Disable Parental Lock on a channel; unlocking takes the PIN.
    func setChannelLock(_ ch: LiveChannel, _ on: Bool) {
        Task {
            if !on, !(await ParentalGate.shared.askPin()) { return }
            edit { if on { $0.locked.insert(ch.ch.remoteId) } else { $0.locked.remove(ch.ch.remoteId) } }
        }
    }

    func categoryLocked(_ c: IMDKit.Category, kind: Kind = .live) -> Bool {
        guard let p = app.current?.id else { return false }
        return edits.edits(p).category(kind, c.remoteId).parentalLock
    }

    /// Enable / Disable Parental Lock on a category; unlocking takes the PIN.
    func setCategoryLock(_ c: IMDKit.Category, _ on: Bool, kind: Kind = .live) {
        Task {
            if !on, !(await ParentalGate.shared.askPin()) { return }
            edit { $0.editCategory(kind, c.remoteId) { $0.parentalLock = on } }
        }
    }

    /// Moves a provider category or one of your categories `delta` places among those the rail shows.
    func moveRail(_ e: RailEntry, _ delta: Int) {
        guard let p = app.current?.id, let store = app.store else { return }
        switch e {
        case .provider(let c):
            let cats = (try? store.liveCategories(provider: p)) ?? []
            edit { $0.moveCategory(.live, c.remoteId, delta, all: cats) }
        case .group(let g):
            let shown = Set((rail ?? []).compactMap { $0.entry.group?.id })
            edit { $0.moveGroup(g.id, delta, shown: shown) }
        default: break
        }
    }

    /// Sort by: switching to Manual keeps the order now shown; Playlist and A–Z only change how it's shown.
    func setSort(_ e: RailEntry, _ by: SortBy) {
        let was = sortOf(e)
        if by == .MANUAL && was != .MANUAL { saveOrder(e, channels(of: e).map(\.ch.remoteId)) }
        setMode(e, by)
    }

    /// Sort A–Z once: an A–Z order saved as the entry's own (Manual), so channels can still be moved after.
    func sortOnce(_ e: RailEntry) {
        guard let p = app.current?.id, let v = catalogue() else { return }
        let list = rawChannels(e, v, p).map { liveChannel(p, $0) }
        saveOrder(e, list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(\.ch.remoteId))
        setMode(e, .MANUAL)
    }

    private func setMode(_ e: RailEntry, _ by: SortBy) {
        switch e {
        case .favourites: app.updateSettings { $0.favouritesSortBy = by }; reload()
        case .recent, .catchUp: break
        case .provider(let c): edit { $0.editCategory(.live, c.remoteId) { $0.sortBy = by == .PLAYLIST ? nil : by } }
        case .group(let g): edit { $0.editGroup(g.id) { $0.sortBy = by == .PLAYLIST ? nil : by } }
        }
    }

    /// Saves `shown` (remote ids in the order on screen) as the entry's own order; channels not shown keep their place.
    func saveOrder(_ e: RailEntry, _ shown: [String]) {
        guard let p = app.current?.id, let v = catalogue() else { return }
        switch e {
        case .favourites:
            let full = user.favourites(of: p)
            let order = PlaylistEdits.reorder(full, shown: shown)
            let others = user.data.favourites.filter { !$0.hasPrefix(p + "\u{1}") }
            user.setFavouriteOrder(others + order.map { UserStore.key(p, $0) })
            reload()
        case .recent, .catchUp: break
        case .provider(let c): edit { $0.saveCategoryOrder(c.remoteId, shown: shown, all: v.channelsByCategory[c.remoteId] ?? []) }
        case .group(let g): edit { e in e.editGroup(g.id) { $0.channels = PlaylistEdits.reorder($0.channels, shown: shown) } }
        }
    }

    // Your categories (custom groups).
    var groups: [ChannelGroup] { app.current.map { edits.edits($0.id).orderedGroups } ?? [] }
    func addToGroup(_ ch: LiveChannel, _ id: String) { edit { $0.addToGroup(id, ch.ch.remoteId) } }
    func removeFromGroup(_ ch: LiveChannel, _ id: String) { edit { $0.removeFromGroup(id, ch.ch.remoteId) } }
    func addToNewGroup(_ ch: LiveChannel, _ name: String) { edit { let id = $0.createGroup(name); $0.addToGroup(id, ch.ch.remoteId) } }
    /// #104: every channel of `c` as it lists them, into your category `groupId`, or a new one called `newName`.
    func copyCategory(_ c: IMDKit.Category, to groupId: String?, newName: String? = nil) {
        guard groupId != nil || newName != nil else { return }
        let ids = channels(of: .provider(c)).map(\.ch.remoteId)
        edit { e in
            let g = groupId ?? e.createGroup(newName!)
            for id in ids { e.addToGroup(g, id) }
        }
    }

    // Merges.
    /// Long OK › Merge channel, then OK on `into`: `src` becomes one of `into`'s sources (same playlist only).
    func merge(_ src: LiveChannel, into: LiveChannel) {
        guard src.provider == into.provider, src.id != into.id else { return }
        let auto = autoMergesNow()
        edit { $0.merge(src.ch.remoteId, into: into.ch.remoteId, auto: auto) }
    }

    /// The channels playing through `head` (it left out).
    func mergedMembers(_ head: LiveChannel) -> [LiveChannel] {
        guard let v = catalogue(head.provider) else { return [] }
        return (v.members[head.ch.remoteId] ?? []).compactMap { v.byId[$0] }.map { liveChannel(head.provider, $0) }
    }

    /// View merged channels' switch: `member` out of `head`, or back in.
    func setMerged(_ member: LiveChannel, _ head: LiveChannel, _ on: Bool) {
        let auto = autoMergesNow()
        edit { e in if on { e.merge(member.ch.remoteId, into: head.ch.remoteId, auto: auto) } else { e.unmerge(member.ch.remoteId, auto: auto) } }
    }

    func unmerge(_ head: LiveChannel) {
        let auto = autoMergesNow()
        edit { $0.unmergeAll(head.ch.remoteId, auto: auto) }
    }

    // Logos (Change logo…, spec §4.3).
    func setLogo(_ ch: LiveChannel, _ url: String?) {
        edit { $0.logos[ch.ch.remoteId] = url?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmptyString }
    }
    func hasOwnLogo(_ ch: LiveChannel) -> Bool { app.current.map { edits.edits($0.id).logos[ch.ch.remoteId] != nil } ?? false }

    // MARK: number entry

    private var digits = ""
    private var digitTask: Task<Void, Never>?
    private var typedFullScreen = false

    /// A digit key (full screen or guide); true when used.
    func numberKey(_ e: KeyEvent, fullScreen: Bool) -> Bool {
        if case .digit(let d) = e.key {
            if e.isDown && e.repeatCount == 0 {
                typedFullScreen = fullScreen
                digits += String(d)
                typed = digits + "_"
                digitTask?.cancel()
                if digits.count >= 4 { commitNumber(); return true }
                digitTask = Task { try? await Task.sleep(nanoseconds: 2_000_000_000); if !Task.isCancelled { commitNumber() } }
            }
            return true
        }
        if e.key == .select && !digits.isEmpty { if e.isDown { commitNumber() }; return true }
        return false
    }

    private func commitNumber() {
        digitTask?.cancel()
        guard let n = Int(digits) else { digits = ""; typed = ""; return }
        digits = ""
        guard let p = providerId, let v = catalogue() else { return }
        let here = channels.first { $0.number == n }
        let e = edits.edits(p)
        let ch = here ?? v.listed.first { e.number($0) == n }.map { liveChannel(p, $0) }
        guard let ch else {
            typed = S.s("live_no_channel", n)
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); self.typed = "" }
            return
        }
        typed = ""
        if typedFullScreen { if ch.id != focused?.id { switchTo(ch) } }
        else {
            if !channels.contains(where: { $0.id == ch.id }), let e = entryOf(ch) { select(e) }
            focused = ch
            focusIndex = channels.firstIndex { $0.id == ch.id } ?? 0
            firstRow = max(0, focusIndex - 1)
        }
    }
}
