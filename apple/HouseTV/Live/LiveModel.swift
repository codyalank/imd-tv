import SwiftUI
import IMDKit

/// A programme as the guide shows it (data/repo GuideProgramme).
struct GuideProgramme: Equatable, Hashable {
    var start: Int64; var stop: Int64; var title: String; var desc: String?; var episode: String? = nil; var ageRating: Int? = nil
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

/// A channel of a playlist, with the user's name/number on top (ChannelEntity).
struct LiveChannel: Identifiable, Equatable, Hashable {
    let provider: String
    let ch: Channel
    var name: String
    var number: Int?
    var id: String { UserStore.key(provider, ch.remoteId) }
    var hasCatchUp: Bool { (ch.archiveDays ?? 0) > 0 && catchUpOn }
}

/// Global switch from Settings › Playback › Catch-up.
var catchUpOn = true

/// One entry of the category rail (data/repo RailEntry).
enum RailEntry: Equatable, Hashable {
    case favourites, recent
    case provider(IMDKit.Category)
    var key: String {
        switch self { case .favourites: "fav"; case .recent: "recent"; case .provider(let c): "c" + c.remoteId }
    }
    var title: String {
        switch self {
        case .favourites: S.s("live_rail_favourites")
        case .recent: S.s("live_rail_recent")
        case .provider(let c): c.name.isEmpty ? S.s("live_uncategorised") : c.name
        }
    }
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

/// Port of LiveViewModel: the live guide's data and actions.
@MainActor
final class LiveModel: ObservableObject {
    static let WINDOW: Int64 = 5 * Timeline.HALF_HOUR
    static let MAX_SHIFT = 7 * 48
    static let DAY: Int64 = 86_400_000

    let app: AppModel
    let user: UserStore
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

    // Guide UI state kept across full screen (GuideState / guidePos).
    @Published var focusIndex = 0
    @Published var firstRow = 0
    @Published var previewing = false
    @Published var railOpen = false
    @Published var openRail = false

    private var history = ChannelHistory()
    private var providerId: String?
    private var nowTimer: Timer?
    private var loadTask: Task<Void, Never>?

    init(app: AppModel, user: UserStore) {
        self.app = app; self.user = user
        nowTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickNow() }
        }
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

    // MARK: catalogue

    func liveChannel(_ provider: String, _ c: Channel) -> LiveChannel {
        let k = UserStore.key(provider, c.remoteId)
        return LiveChannel(provider: provider, ch: c, name: user.data.names[k] ?? c.name, number: user.data.numbers[k] ?? c.number)
    }

    /// (Re)loads the active playlist's rail; keeps the selected entry when it still exists.
    func reload() {
        guard let p = app.current, let store = app.store else { rail = []; channels = []; return }
        if providerId != p.id { resetForPlaylistSwitch() }
        providerId = p.id
        let hiddenCats = user.data.hiddenCategories
        let cats = ((try? store.liveCategories(provider: p.id)) ?? []).filter { !hiddenCats.contains(UserStore.key(p.id, $0.remoteId)) }
        var counts: [String: Int] = [:]
        let all = (try? store.channels(provider: p.id, category: nil)) ?? []
        for c in all where !user.data.hidden.contains(UserStore.key(p.id, c.remoteId)) { counts[c.categoryRemoteId ?? "", default: 0] += 1 }
        let byKey = Dictionary(all.map { (UserStore.key(p.id, $0.remoteId), $0) }, uniquingKeysWith: { a, _ in a })
        let favs = user.data.favourites.filter { byKey[$0] != nil }
        recents = user.recentKeys.compactMap { k in byKey[k].map { liveChannel(p.id, $0) } }
        var items: [RailItem] = [RailItem(entry: .favourites, count: favs.count)]
        if app.settings.showRecent { items.append(RailItem(entry: .recent, count: recents.count)) }
        items += cats.map { RailItem(entry: .provider($0), count: counts[$0.remoteId] ?? 0) }
        rail = items.filter { $0.count > 0 }
        let entries = rail!.map(\.entry)
        let saved = app.settings.lastLiveEntryKey
        let lastCat = focused?.ch.categoryRemoteId
        entry = entries.first { $0.key == entry?.key } ?? entries.first { $0.key == saved }
            ?? entries.first { if case .provider(let c) = $0 { return c.remoteId == lastCat }; return false } ?? entries.first
        loadChannels()
        loadRecentProgrammes()
    }

    private func loadChannels() {
        guard let p = providerId, let store = app.store, let e = entry else { channels = []; listingKey = nil; return }
        var list: [Channel]
        switch e {
        case .favourites:
            let all = (try? store.channels(provider: p, category: nil)) ?? []
            let byKey = Dictionary(all.map { (UserStore.key(p, $0.remoteId), $0) }, uniquingKeysWith: { a, _ in a })
            list = user.data.favourites.compactMap { byKey[$0] }
        case .recent:
            list = recents.map(\.ch)
        case .provider(let c):
            list = (try? store.channels(provider: p, category: c.remoteId)) ?? []
        }
        let hide = app.settings.hideHeaderChannels
        channels = list.filter { !user.data.hidden.contains(UserStore.key(p, $0.remoteId)) && !(hide && $0.name.trimmingCharacters(in: .whitespaces).hasPrefix("#")) }
            .map { liveChannel(p, $0) }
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
            let m = await guide.programmes(provider: p, channels: list, from: from, to: w + Self.WINDOW)
            if Task.isCancelled { return }
            var out: [String: [GuideProgramme]] = [:]
            for (rid, v) in m { out[UserStore.key(p, rid)] = v }
            self.programmes = out
        }
    }

    private func loadRecentProgrammes() {
        guard let p = providerId else { return }
        let list = recents.map(\.ch); let n = nowMs()
        Task {
            let m = await guide.programmes(provider: p, channels: list, from: n, to: n + 12 * 3_600_000)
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
            guard let p = await catchUpProgrammes(ch).first else { return }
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

    func catchUpProgrammes(_ ch: LiveChannel) async -> [GuideProgramme] {
        guard let days = ch.ch.archiveDays, catchUpOn else { return [] }
        let n = nowMs()
        let m = await guide.programmes(provider: ch.provider, channels: [ch.ch], from: n - Int64(days) * Self.DAY, to: n)
        return (m[ch.ch.remoteId] ?? []).filter { $0.stop <= n }.sorted { $0.start > $1.start }
    }

    // MARK: playing

    func request(for ch: LiveChannel) -> StreamRequest? {
        guard let p = app.providers.first(where: { $0.id == ch.provider }) else { return nil }
        return streamRequest(ch.ch.streamUrl, userAgent: p.userAgent, login: app.login(for: p))
    }

    func preview(_ ch: LiveChannel) {
        previewed = ch
        guard let req = request(for: ch) else { return }
        previewedUrl = req.url
        player.play(req)
        saveLast(ch)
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
        if let p = providerId, let store = app.store {
            let all = (try? store.channels(provider: p, category: nil)) ?? []
            let byKey = Dictionary(all.map { (UserStore.key(p, $0.remoteId), $0) }, uniquingKeysWith: { a, _ in a })
            recents = user.recentKeys.compactMap { k in byKey[k].map { liveChannel(p, $0) } }
        }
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

    /// A Recents card: play it and select its category.
    func switchTo(_ ch: LiveChannel) {
        if !channels.contains(where: { $0.id == ch.id }), let e = rail?.map(\.entry).first(where: {
            if case .provider(let c) = $0 { return c.remoteId == ch.ch.categoryRemoteId }; return false
        }) { select(e) }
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
        player.play(req)
        return ch
    }

    /// Launch on the last channel full screen.
    func startOn(_ ch: LiveChannel) {
        focused = ch
        if let e = rail?.map(\.entry).first(where: { $0.key == app.settings.lastLiveEntryKey })
            ?? rail?.map(\.entry).first(where: { if case .provider(let c) = $0 { return c.remoteId == ch.ch.categoryRemoteId }; return false }) {
            select(e)
        }
        focusIndex = channels.firstIndex { $0.id == ch.id } ?? 0
        firstRow = max(0, focusIndex - 1)
        preview(ch)
        watched(ch)
    }

    /// The last channel (Settings › Open on last channel), if it's still in the playlist.
    func lastChannel() -> LiveChannel? {
        guard let id = app.settings.lastLiveChannelId, let p = app.current, let store = app.store else { return nil }
        let parts = id.split(separator: "\u{1}", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0] == p.id else { return nil }
        return ((try? store.channels(provider: p.id, category: nil)) ?? []).first { $0.remoteId == parts[1] }.map { liveChannel(p.id, $0) }
    }

    // MARK: menu actions

    func toggleFavourite(_ ch: LiveChannel) { user.toggleFavourite(ch.id); reload() }
    func hide(_ ch: LiveChannel) { user.hide(ch.id); reload() }
    func rename(_ ch: LiveChannel, _ name: String?) { user.rename(ch.id, name); reload() }
    func hideCategory(_ c: IMDKit.Category) { if let p = providerId { user.hideCategory(UserStore.key(p, c.remoteId)); reload() } }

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
        guard let p = providerId, let store = app.store else { return }
        let here = channels.first { $0.number == n }
        let ch = here ?? ((try? store.channels(provider: p, category: nil)) ?? []).map { liveChannel(p, $0) }.first { $0.number == n }
        guard let ch else {
            typed = S.s("live_no_channel", n)
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); self.typed = "" }
            return
        }
        typed = ""
        if typedFullScreen { if ch.id != focused?.id { switchTo(ch) } }
        else {
            if !channels.contains(where: { $0.id == ch.id }), let e = rail?.map(\.entry).first(where: {
                if case .provider(let c) = $0 { return c.remoteId == ch.ch.categoryRemoteId }; return false
            }) { select(e) }
            focused = ch
            focusIndex = channels.firstIndex { $0.id == ch.id } ?? 0
            firstRow = max(0, focusIndex - 1)
        }
    }
}
