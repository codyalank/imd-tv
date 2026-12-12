import SwiftUI
import Combine
import IMDKit

/// Fetched on demand from the provider (Xtream get_vod_info / get_series_info), VodDetail.kt.
struct VodDetail: Equatable {
    var backdrop: String?; var plot: String?; var genre: String?; var director: String?; var cast: String?
    var durationSecs: Int?; var episodes: [Episode] = []; var height: Int?
}

/// Movies/Series state (port of VodViewModel.kt) for the playlist in use. One instance: it outlives the screens, so Back
/// from a title lands on the poster that opened it (#55). Focus is model state, as on the Live guide.
@MainActor
final class VodModel: ObservableObject {
    static let shared = VodModel()
    /// The Continue watching pseudo-category.
    static let continueId = "\u{1}continue"
    static let favId = "\u{1}fav"

    weak var app: AppModel?

    @Published private(set) var kind: Kind = .movie
    /// Continue watching first (when it has anything), then the provider's categories that hold titles.
    @Published private(set) var categories: [VodCategory] = []
    @Published private(set) var favourites: [VodTitle] = []
    @Published private(set) var continueItems: [VodTitle] = []
    /// Row contents by category id, loaded as rows come near the screen.
    @Published private(set) var rows: [String: [VodTitle]] = [:]
    /// Category shown as a full poster grid (picked from the rail); nil = home rows.
    @Published private(set) var gridCat: VodCategory?
    @Published private(set) var grid: [VodTitle] = []
    @Published private(set) var query = ""
    /// In-category matches: nil = no query (the normal rows/grid).
    @Published private(set) var matches: [VodTitle]?
    @Published var focused: VodTitle?
    @Published private(set) var details: [String: VodDetail] = [:]
    /// "provider|kind" being synced.
    @Published var updating: Set<String> = []
    /// Watch positions of the playlist in use.
    @Published private(set) var watchRows: [WatchRow] = []

    // Focus (home)
    enum Area { case search, content }
    @Published var area: Area = .content
    @Published var row = 0
    @Published var cols: [String: Int] = [:]
    @Published var rowScroll: [String: CGFloat] = [:]
    @Published var gridIndex = 0
    @Published var railOpen = false
    @Published var railIndex = 0
    @Published var railPlaylistOpen = true

    private var loadedKey: String?
    private var sources: [String: PlaylistSource] = [:]
    private var detailTask: Task<Void, Never>?
    private var opened: [String: VodTitle] = [:]
    private var bag: Set<AnyCancellable> = []

    init() { watchPlayer() }

    /// Every playlist that loads movies or series: each is a section of the category rail (Android VodRail).
    var vodProviders: [Provider] { app?.providers.filter { $0.loads(.movie) || $0.loads(.series) } ?? [] }

    /// The rail section picked last (kept across launches).
    @Published var vodProviderId: String? = UserDefaults.standard.string(forKey: "vod.provider") {
        didSet { UserDefaults.standard.set(vodProviderId, forKey: "vod.provider") }
    }

    /// The playlist Movies & Series show: the section picked in the rail; else the playlist in use when it loads
    /// movies or series; else the biggest library (a live-only IPTV playlist with Plex and Stremio beside it).
    var provider: Provider? {
        let all = vodProviders
        if let id = vodProviderId, let p = all.first(where: { $0.id == id }) { return p }
        if let c = app?.current, all.contains(where: { $0.id == c.id }) { return c }
        guard let store = app?.store else { return all.first }
        return all.max { a, b in
            let n = { (p: Provider) in ((try? store.vodItems(provider: p.id, kind: .movie)) ?? 0) + ((try? store.vodItems(provider: p.id, kind: .series)) ?? 0) }
            return n(a) < n(b)
        }
    }

    /// Rail: OK on another playlist's header shows that playlist's Movies & Series.
    func showPlaylist(_ id: String) {
        guard id != provider?.id else { railPlaylistOpen.toggle(); return }
        vodProviderId = id
        railPlaylistOpen = true
        catalogueChanged()
    }
    var store: CatalogueStore? { app?.store }
    var settings: AppSettings { app?.settings ?? AppSettings() }

    // MARK: loading

    func attach(_ app: AppModel) { if self.app !== app { self.app = app } }

    func setKind(_ k: Kind) {
        guard kind != k else { return }
        kind = k
        gridCat = nil; focused = nil; query = ""; matches = nil
        resetFocus()
        reload(force: true)
    }

    private func resetFocus() { area = .content; row = 0; cols = [:]; rowScroll = [:]; gridIndex = 0; railOpen = false }

    /// Re-reads the catalogue when the playlist, kind or a sync changed it.
    func reload(force: Bool = false) {
        guard let app else { return }
        let key = "\(provider?.id ?? "")|\(kind.rawValue)|\(app.revision)|\(app.edits.revision)"
        if !force && key == loadedKey { return }
        let providerChanged = loadedKey.map { !$0.hasPrefix((provider?.id ?? "") + "|") } ?? false
        loadedKey = key
        if providerChanged { gridCat = nil; focused = nil; details = [:]; sources = [:]; query = ""; matches = nil; resetFocus() }
        loadWatchRows()
        rows = [:]
        guard let p = provider, let store else { categories = []; favourites = []; continueItems = []; grid = []; return }
        // Settings › Categories › Manage provider categories (hidden, order) and Category name clean-up.
        let e = app.edits.edits(p.id)
        let strip = parseStripList(e.categoryStrip)
        let raw = (try? store.vodCategories(provider: p.id, kind: kind)) ?? []
        let byId = Dictionary(raw.map { ($0.remoteId, $0) }, uniquingKeysWith: { a, _ in a })
        let cats = e.visible(raw.map { IMDKit.Category(remoteId: $0.remoteId, name: $0.name, kind: kind) }, kind: kind).compactMap { c in
            byId[c.remoteId].map { VodCategory(remoteId: $0.remoteId, name: categoryName($0.name, strip: strip), count: $0.count) }
        }
        let favKeys = (app.user.data.vodFavourites).reversed().compactMap { k -> String? in
            let parts = k.components(separatedBy: "\u{1}")
            return parts.count == 3 && parts[0] == p.id && parts[1] == kind.rawValue ? parts[2] : nil
        }
        favourites = (try? store.vodTitles(provider: p.id, kind: kind, ids: Array(favKeys))) ?? []
        loadContinue()
        categories = (continueItems.isEmpty ? [] : [VodCategory(remoteId: Self.continueId, name: S.s("vod_continue_watching"), count: continueItems.count)]) + cats
        // Leave a grid whose category vanished.
        if let g = gridCat {
            if let now = categories.first(where: { $0.remoteId == g.remoteId }) { gridCat = now; loadGrid() } else { gridCat = nil; grid = [] }
        }
        clampFocus()
        ensureRows()
        if query.isEmpty == false { runSearch() }
        if focused == nil { focused = currentTitle }
    }

    /// The key of each home row, top to bottom.
    var rowKeys: [String] { (favourites.isEmpty ? [] : [Self.favId]) + categories.map(\.remoteId) }

    func rowTitle(_ key: String) -> String {
        if key == Self.favId { return S.s("vod_favourites_row") }
        let c = categories.first { $0.remoteId == key }
        return (c?.name).flatMap { $0.isEmpty ? nil : $0 } ?? S.s("vod_uncategorised")
    }

    func items(_ key: String) -> [VodTitle]? {
        if key == Self.favId { return favourites }
        if key == Self.continueId { return continueItems }
        return rows[key]
    }

    /// Rows near the focused one get their titles (LIMIT 30 each, quick).
    func ensureRows() {
        guard let p = provider, let store else { return }
        let keys = rowKeys
        guard !keys.isEmpty else { return }
        let lo = max(0, row - 1), hi = min(keys.count - 1, row + 3)
        guard lo <= hi else { return }
        var changed = rows
        for k in keys[lo...hi] where k != Self.favId && k != Self.continueId && changed[k] == nil {
            changed[k] = (try? store.vodTitles(provider: p.id, kind: kind, category: k, sort: settings.vodSort)) ?? []
        }
        if changed != rows { rows = changed }
    }

    func inCategory(_ cat: String, limit: Int = CatalogueStore.rowLimit) -> [VodTitle] {
        if cat == Self.continueId { return Array(continueItems.prefix(limit)) }
        guard let p = provider, let store else { return [] }
        return (try? store.vodTitles(provider: p.id, kind: kind, category: cat, sort: settings.vodSort, limit: limit)) ?? []
    }

    func pickCategory(_ c: VodCategory?) {
        gridCat = c
        query = ""; matches = nil
        gridIndex = 0; row = 0; area = .content
        if c != nil { loadGrid() } else { grid = []; ensureRows() }
        focused = currentTitle
    }

    private func loadGrid() {
        guard let g = gridCat else { grid = []; return }
        grid = inCategory(g.remoteId, limit: CatalogueStore.gridLimit)
        gridIndex = min(gridIndex, max(0, grid.count - 1))
    }

    // MARK: search

    func setQuery(_ q: String) {
        query = q.trimmingCharacters(in: .whitespacesAndNewlines)
        gridIndex = 0
        runSearch()
        focused = currentTitle
    }

    private func runSearch() {
        guard !query.isEmpty, let p = provider, let store else { matches = nil; return }
        if gridCat?.remoteId == Self.continueId {
            let words = query.lowercased().split(separator: " ")
            matches = continueItems.filter { t in words.allSatisfy { t.name.lowercased().contains($0) } }
        } else {
            matches = (try? store.searchVod(provider: p.id, kind: kind, category: gridCat?.remoteId, query)) ?? []
        }
    }

    // MARK: focus

    /// What the poster grid shows: matches, a category, or nil = rows.
    var gridList: [VodTitle]? { matches ?? (gridCat != nil ? grid : nil) }

    var currentTitle: VodTitle? {
        if let g = gridList { return g.indices.contains(gridIndex) ? g[gridIndex] : nil }
        let keys = rowKeys
        guard keys.indices.contains(row), let list = items(keys[row]) else { return nil }
        let c = cols[keys[row]] ?? 0
        return list.indices.contains(c) ? list[c] : nil
    }

    func clampFocus() {
        let n = rowKeys.count
        row = n == 0 ? 0 : min(row, n - 1)
        if let g = gridList { gridIndex = g.isEmpty ? 0 : min(gridIndex, g.count - 1) }
    }

    /// Focus moved to a poster: the hero follows; its detail (plot, backdrop) loads after a 200 ms rest.
    func focusChanged() {
        let t = currentTitle
        if t != focused { focused = t }
        detailTask?.cancel()
        guard let t else { return }
        detailTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            if !Task.isCancelled { self?.loadDetail(t) }
        }
    }

    // MARK: detail

    func detailKey(_ t: VodTitle) -> String { (provider?.id ?? "") + "\u{1}" + t.id }
    func detail(_ t: VodTitle) -> VodDetail? { details[detailKey(t)] }

    private func source() -> PlaylistSource? {
        guard let app, let p = provider else { return nil }
        if let s = sources[p.id] { return s }
        guard let secret = app.secret(p), let s = try? makeSource(p, secret) else { return nil }
        sources[p.id] = s
        return s
    }

    /// Loads plot/backdrop/episodes once per title; failures are logged and leave the page without them.
    func loadDetail(_ t: VodTitle) {
        let key = detailKey(t)
        guard details[key] == nil, let p = provider else { return }
        // M3U has no movie details, and asking would download the whole playlist again.
        if t.kind == .movie && p.type != .xtream { return }
        guard let src = source() else { return }
        Task {
            do {
                let d: VodDetail
                if t.kind == .movie {
                    let m = try await src.movieDetail(id: t.remoteId)
                    d = VodDetail(backdrop: m.backdrop, plot: m.plot, genre: m.genre, director: m.director, cast: m.cast,
                                  durationSecs: m.durationSecs, height: m.height)
                } else {
                    let s = try await src.seriesDetail(id: t.remoteId)
                    d = VodDetail(backdrop: s.backdrop, plot: s.plot, genre: s.genre, episodes: s.episodes)
                }
                details[key] = d
            } catch {
                NSLog("HouseTV: detail failed for %@: %@", t.name, "\(error)")
                // The series page stops saying "Loading episodes…".
                if t.kind == .series { details[key] = VodDetail() }
            }
        }
    }

    /// Opens a title's page.
    func open(_ t: VodTitle, state: AppState) {
        guard let p = provider else { return }
        opened[t.id] = t
        state.push(.detail(VodRef(provider: p.id, kind: t.kind, remoteId: t.remoteId, name: t.name, poster: t.poster)))
    }

    /// The title behind a page (the store holds year, rating and link).
    func title(_ ref: VodRef) -> VodTitle {
        let id = ref.kind.rawValue + "\u{1}" + ref.remoteId
        if let t = opened[id] { return t }
        if let t = (try? store?.vodTitles(provider: ref.provider, kind: ref.kind, ids: [ref.remoteId]))?.first { opened[id] = t; return t }
        return VodTitle(kind: ref.kind, remoteId: ref.remoteId, categoryRemoteId: "", name: ref.name, poster: ref.poster, year: nil, rating: nil, streamUrl: nil)
    }

    // MARK: favourites and progress (UserStore)

    private func favKey(_ t: VodTitle) -> String { (provider?.id ?? "") + "\u{1}" + t.kind.rawValue + "\u{1}" + t.remoteId }
    func isFavourite(_ t: VodTitle) -> Bool { app?.user.data.vodFavourites.contains(favKey(t)) ?? false }
    func toggleFavourite(_ t: VodTitle) {
        app?.user.toggleVodFavourite(favKey(t))
        reloadUserRows()
        objectWillChange.send()
    }

    private func progressKey(_ provider: String, _ kind: Kind, _ remoteId: String, _ episode: String) -> String {
        [provider, kind.rawValue, remoteId, episode].joined(separator: "\u{1}")
    }

    private func loadWatchRows() {
        guard let app, let p = provider else { watchRows = []; return }
        watchRows = app.user.data.progress.compactMap { k, v -> WatchRow? in
            let parts = k.components(separatedBy: "\u{1}")
            guard parts.count == 4, parts[0] == p.id, let kind = Kind(rawValue: parts[1]) else { return nil }
            return WatchRow(kind: kind, remoteId: parts[2], episode: parts[3], positionMs: v.positionMs, durationMs: v.durationMs,
                            at: Int64(v.at * 1000), completed: v.watched)
        }
    }

    private func loadContinue() {
        guard let p = provider, let store else { continueItems = []; return }
        let ids = continueWatching(watchRows, kind: kind, now: nowMs())
        continueItems = (try? store.vodTitles(provider: p.id, kind: kind, ids: ids)) ?? []
    }

    /// Favourites and Continue watching after a change of either (the rest of the catalogue stays).
    private func reloadUserRows() {
        let keepRow = rowKeys.indices.contains(row) ? rowKeys[row] : nil
        let cached = rows
        loadedKey = nil
        reload()
        rows = cached.merging(rows) { a, _ in a }
        if let keepRow, let i = rowKeys.firstIndex(of: keepRow) { row = i }
        clampFocus()
        ensureRows()
    }

    func progress(_ t: VodTitle, episode: String = "") -> WatchRow? {
        watchRows.first { $0.kind == t.kind && $0.remoteId == t.remoteId && $0.episode == episode }
    }
    func seriesRows(_ t: VodTitle) -> [WatchRow] { watchRows.filter { $0.kind == t.kind && $0.remoteId == t.remoteId } }
    func fraction(_ t: VodTitle) -> Double? { progressFraction(watchRows, kind: t.kind, remoteId: t.remoteId) }

    /// Mark watched (Play then starts over) or unwatched (forgets the position too).
    func setWatched(_ t: VodTitle, _ watched: Bool, episode: String = "") {
        guard let app, let p = provider else { return }
        let k = progressKey(p.id, t.kind, t.remoteId, episode)
        if watched {
            let dur = progress(t, episode: episode)?.durationMs ?? 0
            app.user.setProgress(k, .init(positionMs: 0, durationMs: dur, at: Date().timeIntervalSince1970, title: t.name, poster: t.poster, watched: true))
        } else { app.user.setProgress(k, nil) }
        reloadUserRows()
    }

    // MARK: playback

    private struct Watching { var provider: String; var title: VodTitle; var episode: String; var url: String; var pos: Int64 = 0; var dur: Int64 = 0; var savedAt = Date() }
    private var watching: Watching?

    /// Plays `url` (a saved link) from `startMs` and remembers where it's left (WatchProgress). `push` false: the player
    /// page is already up (the next episode, #71) and only its title changes.
    func play(_ url: String, item: VodTitle, episode: String = "", title: String, startMs: Int64, state: AppState, push: Bool = true) {
        guard let app, let p = provider else { return }
        save()
        let req = streamRequest(url, userAgent: p.userAgent, login: app.login(for: p))
        MediaPlayer.shared.play(req, startMs: startMs)
        watching = Watching(provider: p.id, title: item, episode: episode, url: req.url, pos: startMs)
        startedEpisode(req.url, provider: p, item: item, episode: episode, state: state)
        if push { state.playFullScreen(title, live: false) }
        else if case .player(_, false) = state.top { state.stack[state.stack.count - 1] = .player(title: title, live: false) }
    }

    // MARK: skip intro and next episode (#71)

    /// The link playing and where its intro is (ms).
    @Published private(set) var intro: (url: String, range: ClosedRange<Int64>)?
    private var introTask: Task<Void, Never>?
    /// The episode started last: its link, series and remoteId.
    private var playingEpisode: (url: String, item: VodTitle, episode: String)?
    /// Back on the Next episode button: this link ends without starting the next, and the button stays away.
    @Published private(set) var stayedOn: String?
    private weak var playState: AppState?

    private func startedEpisode(_ url: String, provider p: Provider, item: VodTitle, episode: String, state: AppState) {
        playState = state
        introTask?.cancel()
        intro = nil
        if p.type.mediaServer && item.kind == .series && !episode.isEmpty, let src = source() {
            introTask = Task { [weak self] in
                do {
                    guard let r = try await src.intro(id: episode), !Task.isCancelled else { return }
                    self?.intro = (url, r)
                } catch { NSLog("HouseTV: no intro markers: %@", "\(error)") }
            }
        }
        stayedOn = nil
        playingEpisode = item.kind == .series ? (url, item, episode) : nil
    }

    /// The episode after the one playing from `url`; nil = the last one, or not an episode.
    func nextAfter(_ url: String?) -> Episode? {
        guard let p = playingEpisode, p.url == url else { return nil }
        return episodeAfter(detail(p.item)?.episodes ?? [], p.episode)
    }

    /// The episode at `url` ended (or, `pressed`, the Next episode button): starts the one after it. False = Auto-play
    /// off (the button works with it off too), Back pressed on the button, the last one, or not an episode.
    @discardableResult
    func playNext(_ url: String, pressed: Bool = false) -> Bool {
        if !pressed && (!settings.autoplayNext || url == stayedOn) { return false }
        guard let p = playingEpisode, p.url == url, let next = nextAfter(url), let state = playState else { return false }
        stayedOn = nil
        save() // the one that ended counts as watched before the player moves on
        play(next.streamUrl, item: p.item, episode: next.remoteId, title: S.s("vod_episode_title", p.item.name, next.season, next.number),
             startMs: 0, state: state, push: false)
        return true
    }

    func stayOn(_ url: String) { stayedOn = url }

    /// What the movie player offers bottom right now: Skip intro while inside the intro, else Next episode in the last
    /// 25 s (`countdown` = it starts by itself; `shade` how far the countdown got, 0–1).
    enum PlayerOffer: Equatable { case skipIntro(to: Int64), next(countdown: Bool, shade: Double) }
    func playerOffer(url: String?, positionMs: Int64, durationMs: Int64?, failed: Bool) -> PlayerOffer? {
        guard let url else { return nil }
        if let i = intro, i.url == url, inIntro(positionMs: positionMs, i.range) { return .skipIntro(to: i.range.upperBound) }
        guard !failed, stayedOn != url, nextAfter(url) != nil, let shade = nextShade(positionMs: positionMs, durationMs: durationMs ?? 0) else { return nil }
        return .next(countdown: settings.autoplayNext, shade: shade)
    }

    /// The movie player's keys for the offer: OK takes it while the controls are hidden, or at the end (the controls
    /// may be up then: OK still plays the next one, cac9d40); Back on Next episode stays on this one. True = consumed.
    func playerKey(_ e: KeyEvent, controlsShown: Bool) -> Bool {
        let player = MediaPlayer.shared
        let pos = player.positionMs, dur = player.durationMs
        guard let offer = playerOffer(url: player.playingUrl, positionMs: pos, durationMs: dur, failed: player.error != nil),
              let url = player.playingUrl else { return false }
        let ended = (dur ?? 0) > 0 && pos >= (dur ?? 0) - 1_000
        switch e.key {
        case .select where !controlsShown || ended:
            if !e.isDown && e.repeatCount == 0 {
                switch offer {
                case .skipIntro(let to): player.seek(toMs: to)
                case .next: playNext(url, pressed: true)
                }
            }
            return true
        case .back where !controlsShown:
            guard case .next = offer else { return false }
            if e.isDown { stayOn(url) }
            return true
        default: return false
        }
    }

    /// Follows the shared player: positions while our stream plays, a save every 30 s and when it stops or changes.
    private func watchPlayer() {
        let player = MediaPlayer.shared
        player.$positionMs.sink { [weak self] pos in
            MainActor.assumeIsolated {
                guard let self, var w = self.watching, player.playingUrl == w.url, pos > 0 else { return }
                w.pos = pos
                self.watching = w
                if Date().timeIntervalSince(w.savedAt) > 30 { self.save() }
            }
        }.store(in: &bag)
        player.$durationMs.sink { [weak self] d in
            MainActor.assumeIsolated {
                guard let self, var w = self.watching, player.playingUrl == w.url, let d, d > 0 else { return }
                w.dur = d; self.watching = w
            }
        }.store(in: &bag)
        // An episode played to its end: Auto-play next episode (#71), only on the movie player.
        player.ended.sink { [weak self] url in
            MainActor.assumeIsolated {
                guard let self, case .player(_, false)? = self.playState?.top else { return }
                self.playNext(url)
            }
        }.store(in: &bag)
        // @Published sends before the change: `url` is the new value, the stored position still the last one played.
        player.$playingUrl.sink { [weak self] url in
            MainActor.assumeIsolated {
                guard let self, let w = self.watching, url != w.url else { return }
                self.save()
                self.watching = nil
                self.reloadUserRows()
            }
        }.store(in: &bag)
    }

    private func save() {
        guard var w = watching, let app else { return }
        w.savedAt = Date(); watching = w
        guard let row = progressRow(kind: w.title.kind, remoteId: w.title.remoteId, episode: w.episode, positionMs: w.pos, durationMs: w.dur,
                                    ended: false, at: nowMs()) else { return }
        app.user.setProgress(progressKey(w.provider, row.kind, row.remoteId, row.episode),
                             .init(positionMs: row.positionMs, durationMs: row.durationMs, at: Date().timeIntervalSince1970,
                                   title: w.title.name, poster: w.title.poster, watched: row.completed))
        if w.provider == provider?.id { loadWatchRows() }
    }

    // MARK: sync

    func catalogueChanged() { reload(force: true) }

    func isUpdating(_ kind: Kind) -> Bool { provider.map { updating.contains("\($0.id)|\(kind.rawValue)") } ?? false }
}

extension AppModel {
    /// Movies, then Series (CatalogueSync's order), after the live catalogue; a failure of one doesn't stop the other.
    /// `stages`: the loading screen's (1.1.0 port, setup).
    func syncVod(_ p: Provider, source: PlaylistSource, stages: SyncStageReporter? = nil) async {
        guard let store else { return }
        let vod = VodModel.shared
        for kind in [Kind.movie, .series] {
            // Playlist › Movies / Series switched off (Android contentOff): nothing loads, and anything loaded goes.
            guard p.loads(kind) else {
                stages?.off(kind)
                do { try store.clearVod(provider: p.id, kind: kind) } catch { NSLog("HouseTV: clear %@ %@: %@", p.name, kind.rawValue, "\(error)") }
                continue
            }
            let tag = "\(p.id)|\(kind.rawValue)"
            vod.updating.insert(tag)
            do {
                let n = kind == .movie ? try await store.syncMovies(provider: p.id, from: source, stages: stages)
                                       : try await store.syncSeries(provider: p.id, from: source, stages: stages)
                NSLog("HouseTV: synced %@ %@: %d", p.name, kind.rawValue, n)
            } catch {
                NSLog("HouseTV: %@ sync %@ failed: %@", kind.rawValue, p.name, "\(error)")
            }
            vod.updating.remove(tag)
            if vod.app != nil { vod.catalogueChanged() }
        }
    }

    /// Start-up with a fresh live catalogue: Movies/Series never synced (or purged by the system) are fetched now.
    func syncVodIfMissing(_ p: Provider, source: PlaylistSource) async {
        guard let store else { return }
        let missing = [Kind.movie, .series].contains { p.loads($0) && (try? store.lastVodSync(provider: p.id, kind: $0)) == nil }
        let stale = [Kind.movie, .series].contains { !p.loads($0) && (try? store.lastVodSync(provider: p.id, kind: $0)) != nil }
        if missing || stale {
            await syncVod(p, source: source)
        }
    }
}
