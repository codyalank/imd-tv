import SwiftUI
import Combine
import IMDKit

// Port of ui/sports/SportsViewModel.kt's app-side half: IMDKit's SportsHubModel does ESPN; this adds the preview pane,
// Where to watch (guide + channel search), the D-pad focus kept across the match page and full screen, and the
// SportsHub settings (AppSettings' sports* fields).

/// Where a game is on: the channel and the programme that names both teams.
struct OnTv: Equatable {
    var ch: LiveChannel
    var p: GuideProgramme
    func liveAt(_ t: Int64) -> Bool { p.start <= t && t < p.stop }
}

/// The preview pane: a game, and the channel playing it (nil = the score card).
struct Pane: Equatable {
    var game: HubGame
    var tv: OnTv?
    var looked: Bool
}

/// One league's row of games under the favourites box. [key]: sport + name (All sports can have two "Premier League"s).
struct HubSection: Equatable {
    var key: String
    var name: String
    var logo: String?
    var followed: Bool
    var games: [HubGame]
}

/// Which item has the (virtual) focus on the SportsHub screens.
enum SportsFocus: Equatable {
    /// 0 = Sport drop-down, 1… = the page pills (HubPage order).
    case pills(Int)
    case days(Int)
    case hero(Int)
    case pane
    case card(Int, Int)
    case teamLeague(Int), mine(Int), team(Int)
    case league(Int)
    case standPicker, standRow(Int)
    case setting(Int)
    // Match page
    case watch(Int, Int), events
}

/// A drop-down list open under its button (Sport, or the Standings competition).
struct DropDown: Equatable {
    enum Kind { case sport, standings }
    var kind: Kind
    var options: [String]
    var selected: Int
    var index: Int
}

@MainActor
final class SportsVM: ObservableObject {
    static let shared = SportsVM()

    let hub: SportsHubModel
    private(set) weak var app: AppModel?
    private(set) weak var live: LiveModel?
    private(set) weak var state: AppState?
    private var bag: Set<AnyCancellable> = []

    @Published var focus: SportsFocus = .pills(1)
    @Published var dropDown: DropDown?
    @Published private(set) var pane: Pane? { didSet { if pane?.tv?.ch.id != oldValue?.tv?.ch.id || pane?.tv?.p != oldValue?.tv?.p { syncPlayer() } } }
    /// True once a preview was picked: auto-play then leaves the pane alone, and the picked game joins the box (254c20c).
    @Published private(set) var paneManual = false
    /// Scroll windows (first shown item) of the games page.
    @Published var firstSection = 0
    @Published var firstCard: [String: Int] = [:]
    @Published var heroIndex = 0
    /// Set when a match page or full screen opens: on return focus stays where it was (else the page pills).
    var returning = false
    /// SportsHub opened again (not back from a match page or full screen): a favourite team's game comes first, not the
    /// last game browsed (254c20c). Set on appear, read by the next pollDay.
    var reopened = false
    /// The card OK was pressed on: Down from the pane returns to it.
    var cameFrom: String?
    private var shownKey: String?
    private var dwell: Task<Void, Never>?
    /// The screen is on show: the pane may drive the player.
    var visible = false { didSet { if visible { syncPlayer() } } }

    // Favourite teams page
    @Published var teamsLeague: HubLeague?
    @Published private(set) var teamList: [HubSide]?
    @Published var firstTeamLeague = 0
    @Published var firstTeamRow = 0
    @Published var firstMine = 0
    // Favourite competitions / settings / standings scroll
    @Published var leaguesScroll = 0.0
    @Published var settingsScroll = 0.0
    @Published var standLeague: HubLeague?
    @Published private(set) var tables: HubFetched<[HubTable]>?
    @Published private(set) var tablesLoaded = false
    @Published private(set) var form: [String: String] = [:]
    @Published var standFirst = 0

    // Match page
    @Published private(set) var matchGame: HubGame?
    @Published private(set) var matchWatch: [OnTv] = []
    @Published var eventsScroll = 0.0
    @Published var matchFocus: SportsFocus = .events
    @Published var watchFirst = 0

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("espn")
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let client = EspnHubClient(http: HTTP(userAgent: "House TV/\(ver)"), cacheDir: caches, appVersion: ver)
        hub = SportsHubModel(client: client)
        hub.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
    }

    func attach(_ app: AppModel, _ live: LiveModel, _ state: AppState) {
        self.app = app; self.live = live; self.state = state
        syncPrefs()
    }

    // MARK: settings

    var settings: AppSettings { app?.settings ?? AppSettings() }
    /// Sports switched on; an empty set (never set) means all of them, as Android's default.
    var sportsOn: Set<String> { settings.sports.isEmpty ? Set(HubSport.allCases.map(\.key)) : settings.sports }

    func syncPrefs() {
        let s = settings
        let p = HubPrefs(sports: sportsOn, sport: s.sportsSport, leagues: s.sportsLeagues, teams: s.sportsTeams,
                         teamResults: s.sportsTeamResults, matchTvLanguage: s.matchTvLanguage, reminders: s.sportsReminders)
        if p != hub.prefs { hub.prefs = p }
    }

    func update(_ f: (inout AppSettings) -> Void) {
        app?.updateSettings(f)
        syncPrefs()
    }

    var sport: HubSport { hub.sport }
    /// The Games page's sports: the one picked, or every one switched on (All sports, #68).
    var gameSports: [HubSport] { hub.gameSports }
    /// All sports picked: the Sport pill says so on Games (the other pages are always one sport's).
    var allSports: Bool { hub.prefs.sport == SportsHub.allSports }
    var favTeams: Set<String> { Set(hub.prefs.teams.map(SportsHub.favouriteTeamKey)) }

    // MARK: games page data

    /// SportsHub › Spoiler-free (#90): scores, results, events and form hidden wherever a game is shown.
    func sf(_ g: HubGame) -> HubGame { settings.spoilerFree ? g.spoilerFree() : g }
    var games: [HubGame] { (hub.games?.value ?? []).map(sf) }
    var heroes: [HubGame] { hub.heroes.map(sf) }
    /// The box's big cards: the favourite teams' games, then the game moved onto below (254c20c); nothing followed on this
    /// day: the game being browsed (the preview's), else one on now.
    var heroItems: [HubGame] {
        let h = heroes
        if !h.isEmpty { return SportsHub.boxGames(h, picked: paneManual ? pane.map { sf($0.game) } : nil) }
        let all = games
        return [pane.map { sf($0.game) } ?? all.first { $0.state == .in } ?? all.first].compactMap { $0 }
    }
    /// The browsed game's card in the box (below the favourites), if one is.
    var browsedId: String? { let h = heroItems; return h.count > heroes.count && !heroes.isEmpty ? h.last?.id : nil }

    var sections: [HubSection] {
        // Every game, the favourites' too, by league (1 Dec): favourite competitions first (★).
        var order: [String] = []
        var groups: [String: [HubGame]] = [:]
        for g in games {
            let k = g.league.sport.key + g.leagueName
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(g)
        }
        let followed = hub.prefs.leagues
        let secs = order.map { k -> HubSection in
            let gs = SportsHub.liveFirst(groups[k] ?? [])
            return HubSection(key: k, name: gs.first?.leagueName ?? "", logo: gs.first?.leagueLogo,
                              followed: gs.first.map { followed.contains($0.league.id) } ?? false, games: gs)
        }
        // Favourite competitions first (★), otherwise as ESPN listed them.
        return secs.enumerated().sorted { ($0.element.followed ? 0 : 1, $0.offset) < ($1.element.followed ? 0 : 1, $1.offset) }.map(\.element)
    }

    /// Polls the shown sport and day while the games page is open (the caller's task): 60 s with a live game, else
    /// at the next kick-off or 15 min.
    func pollDay() async {
        let key = "\(gameSports.map(\.key).joined(separator: ","))|\(hub.dayOffset)"
        if shownKey != key { paneManual = false; pane = nil; firstSection = 0; firstCard = [:]; heroIndex = 0; cameFrom = nil }
        // Opened again: a favourite team's game comes first, not the last game browsed (254c20c).
        else if reopened && !hub.heroes.isEmpty { paneManual = false; heroIndex = 0 }
        reopened = false
        shownKey = key
        while !Task.isCancelled {
            let wait = await hub.refreshDay()
            if Task.isCancelled { break }
            await autoPane()
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 1_000)) * 1_000_000)
        }
    }

    /// Favourite team's game first; the first favourite whose programme is on now plays, else the first favourite's score card.
    private func autoPane() async {
        let favs = hub.favourites.favourites
        if paneManual, let shown = pane {
            // Keep the picked game, with its fresh score.
            pane = Pane(game: games.first { $0.id == shown.game.id } ?? shown.game, tv: shown.tv, looked: shown.looked)
            return
        }
        let now = nowMs()
        if pane == nil { pane = favs.first.map { Pane(game: $0, tv: nil, looked: false) } }
        // A channel lookup only for games on now or about to start, one at a time.
        for g in favs where g.state == .in || (g.state == .pre && g.start - now < 15 * 60_000) {
            if let tv = await onTv(g), tv.liveAt(now) {
                if !paneManual { pane = Pane(game: g, tv: tv, looked: true) }
                return
            }
        }
        if !paneManual { pane = favs.first.map { Pane(game: $0, tv: nil, looked: false) } }
    }

    /// Preview (hold-OK menu, or OK on a card): that game in the pane, playing if a channel shows it now. With favourites,
    /// it joins the box below them and its card shows (254c20c).
    func preview(_ g: HubGame) {
        paneManual = true
        pane = Pane(game: g, tv: nil, looked: false)
        showPicked()
        Task { let tv = await onTv(g); if pane?.game.id == g.id { pane = Pane(game: g, tv: tv, looked: true) } }
    }

    /// The picked game's card is the one the box shows (a favourite's too), unless a box card has the focus.
    private func showPicked() {
        if case .hero = focus { return }
        if let i = heroItems.firstIndex(where: { $0.id == pane?.game.id }), !heroes.isEmpty { heroIndex = i }
    }

    /// The favourite team's card focused: its game in the preview (playing if on now, else its score card).
    func focusHero(_ g: HubGame) {
        paneManual = false
        if pane?.game.id == g.id { return }
        pane = Pane(game: g, tv: nil, looked: false)
        Task { let tv = await onTv(g); if pane?.game.id == g.id { pane = Pane(game: g, tv: tv, looked: true) } }
    }

    /// A card held in focus: its score card in the preview at once, then its channel if one shows it now.
    func focusPreview(_ g: HubGame) {
        paneManual = true
        if pane?.game.id == g.id { showPicked(); return }
        pane = Pane(game: g, tv: nil, looked: false)
        showPicked()
        // Not the dwell's task: moving from the card up to the box must not stop the lookup.
        Task { let tv = await onTv(g); if pane?.game.id == g.id { pane = Pane(game: g, tv: tv, looked: true) } }
    }

    /// A card focused: after a moment (long enough to scroll past it) its game goes in the preview.
    func dwellOn(_ g: HubGame?) {
        dwell?.cancel()
        guard let g, settings.sportsFocusPreview else { return }
        dwell = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            self?.focusPreview(g)
        }
    }

    /// The pane's channel plays in the preview while the screen shows; no channel on now stops the player.
    private func syncPlayer() {
        guard visible, let live else { return }
        if let tv = pane?.tv, tv.liveAt(nowMs()) {
            if live.previewingId != tv.ch.id { live.preview(tv.ch) }
        } else if live.player.playingUrl != nil {
            live.player.stop()
        }
    }

    // MARK: navigation

    func openMatch(_ g: HubGame) {
        returning = true
        matchGame = g
        matchWatch = []
        watchFirst = 0; eventsScroll = 0
        state?.push(.sportsMatch(id: g.id))
    }

    func watchFull(_ ch: LiveChannel) {
        guard let live, let state else { return }
        returning = true
        live.focused = ch // #88/#99: from SportsHub the guide never focused it, so full screen's info showed the old channel's
        if live.previewingId != ch.id { live.preview(ch) }
        live.watched(ch)
        state.playFullScreen(ch.name, live: true)
    }

    /// The game for a match route: the one opened, else today's list.
    func game(id: String) -> HubGame? { matchGame?.id == id ? matchGame : games.first { $0.id == id } }

    func loadMatchWatch(_ g: HubGame) async {
        let list = await whereToWatch(g)
        if matchGame?.id == g.id { matchWatch = list }
    }

    // MARK: teams / standings

    func loadTeams(_ l: HubLeague?) async {
        teamList = nil
        guard let l else { teamList = []; return }
        let t = await hub.teams(l) ?? []
        if teamsLeague?.id == l.id { teamList = t }
    }

    func loadStandings(_ l: HubLeague?) async {
        tables = nil; tablesLoaded = false; form = [:]
        guard let l else { tablesLoaded = true; return }
        let t = await hub.standings(l)
        guard standLeague?.id == l.id else { return }
        tables = t; tablesLoaded = true
        // Spoiler-free (#90): no recent form.
        if l.sport == .football, !settings.spoilerFree, let t {
            let ids = Set(t.value.flatMap { $0.rows.map(\.team.id) })
            let f = await hub.form(l, teams: ids)
            if standLeague?.id == l.id { form = f }
        }
    }

    /// [league]: the Favourite teams page's: a followed-only competition has no games to show until it's followed, so
    /// following one of its teams follows it too.
    func toggleFavourite(_ sport: HubSport, _ side: HubSide, league: HubLeague? = nil) {
        let key = SportsHub.teamKey(sport, side.id)
        let on = hub.prefs.teams.contains { SportsHub.favouriteTeamKey($0) == key }
        update { s in
            if on { s.sportsTeams = s.sportsTeams.filter { SportsHub.favouriteTeamKey($0) != key } }
            else {
                s.sportsTeams.insert(SportsHub.favouriteKey(sport, side.id, side.name))
                if let l = league, l.optIn { s.sportsLeagues.insert(l.id) }
            }
        }
    }

    // MARK: Game reminders (#96)

    /// While the app is open with SportsHub › Game reminders on (RootView's task): a popup 5 min before a followed team
    /// plays, with Watch (when the guide shows it), Match details and Dismiss. tvOS can't remind with the app closed.
    func watchReminders(_ app: AppModel, _ live: LiveModel, _ state: AppState) async {
        guard app.settings.sportsReminders else { return }
        if self.app == nil { attach(app, live, state) }
        let shown = hub.$dueGame.compactMap { $0 }.sink { [weak self] g in self?.remind(g) }
        // Favourite teams changed in Settings (SportsHub not open): the next check asks for them.
        let prefs = app.$settings.sink { [weak self] _ in Task { @MainActor in self?.syncPrefs() } }
        await hub.watchReminders()
        shown.cancel(); prefs.cancel()
    }

    private func remind(_ g: HubGame) {
        Task { [weak self] in
            guard let self else { return }
            // Looked up before the popup shows, so focus starts on Watch when there is a channel.
            let ch = await self.whereToWatch(g).first?.ch
            let title = "\(g.home.name) v \(g.away.name)", time = clockTime(g.start)
            let close: () -> Void = { [weak self] in Menus.shared.close(); self?.hub.dueGame = nil }
            var items: [MenuSpec.Item] = []
            if let ch {
                items.append(.init(label: S.s("set_b_watch")) { [weak self] in
                    close()
                    guard let self else { return }
                    // From another screen SportsHub isn't being returned to: it opens on its pills next time.
                    let onHub: Bool = { switch self.state?.top { case .sports?, .sportsMatch?: return true; default: return false } }()
                    self.watchFull(ch)
                    if !onHub { self.returning = false }
                })
            }
            items.append(.init(label: S.s("sports_reminder_match")) { [weak self] in close(); self?.openMatch(g) })
            items.append(.init(label: S.s("live_reminder_dismiss")) { close() })
            let body = ch.map { S.s("live_reminder_body", title, time, $0.name) } ?? S.s("sports_reminder_body", title, time)
            Menus.shared.show(MenuSpec(title: S.s("live_reminder_title") + "\n" + body, items: items, onDismiss: { [weak self] in self?.hub.dueGame = nil }))
        }
    }

    // MARK: Where to watch

    private var tvCache: [String: (at: Int64, rev: Int, list: [OnTv])] = [:]
    private var inFlight: [String: Task<[OnTv], Never>] = [:]

    func onTv(_ g: HubGame) async -> OnTv? { await whereToWatch(g).first }

    /// Every channel showing [g], best first (the match page's Where to watch row). Callers asking for the same game at
    /// once (auto-play and the focused card) share one lookup; cached 5 min per game.
    func whereToWatch(_ g: HubGame) async -> [OnTv] {
        if SportsHub.over(g, now: nowMs()) { return [] }
        if let t = inFlight[g.id] { return await t.value }
        let t = Task { await self.lookup(g) }
        inFlight[g.id] = t
        let r = await t.value
        inFlight[g.id] = nil
        return r
    }

    private struct Visible: @unchecked Sendable {
        var channels: [Channel]
        var categories: [String: String]
    }
    private var visibleCache: (key: String, v: Visible)?

    /// The playlist's channels the user can see (not hidden, nor in a hidden category). Runs off the main actor.
    nonisolated private static func loadVisible(_ pid: String, _ store: CatalogueStore, hidden: Set<String>, hiddenCats: Set<String>) -> Visible {
        let cats = (try? store.liveCategories(provider: pid)) ?? []
        let chans = ((try? store.channels(provider: pid, category: nil)) ?? []).filter {
            !hidden.contains($0.remoteId) && !hiddenCats.contains($0.categoryRemoteId ?? "")
        }
        return Visible(channels: chans, categories: Dictionary(cats.map { ($0.remoteId, $0.name) }, uniquingKeysWith: { a, _ in a }))
    }

    /// EPG lookup: a programme on at kick-off (or now) naming the game in its title or description; the same channel's other
    /// copies (HD, RAW…); event channels named for the game. Ranked: the game as the only fixture named; then on now; then
    /// the TV's country, language; then the earliest start.
    private func lookup(_ g: HubGame) async -> [OnTv] {
        guard let app, let live, let p = app.current, let store = app.store, let guide = app.guide.store else { return [] }
        let now = nowMs()
        let rev = app.revision
        if let c = tvCache[g.id], now - c.at < 5 * 60_000, c.rev == rev { return c.list }
        let pid = p.id
        let (hidden, hiddenCats) = live.visibility(pid)
        let vkey = "\(pid)|\(rev)|\(app.edits.revision)|\(hidden.hashValue)|\(hiddenCats.hashValue)"
        let cached = visibleCache.flatMap { $0.key == vkey ? $0.v : nil }
        let keepLanguage = settings.matchTvLanguage
        let (vis, found): (Visible, [(Channel, GuideProgramme)]) = await Task.detached(priority: .userInitiated) {
            let vis = cached ?? Self.loadVisible(pid, store, hidden: hidden, hiddenCats: hiddenCats)
            return (vis, Self.search(g, pid: pid, store: store, guide: guide, vis: vis, now: now, keepLanguage: keepLanguage))
        }.value
        visibleCache = (vkey, vis)
        let list = found.map { OnTv(ch: live.liveChannel(pid, $0.0), p: $0.1) }
        NSLog("HouseTV: SportsHub %@ v %@: %@", g.home.name, g.away.name, list.isEmpty ? "no channel" : list.map(\.ch.name).joined(separator: ", "))
        tvCache[g.id] = (now, rev, list)
        return list
    }

    nonisolated private static func search(_ g: HubGame, pid: String, store: CatalogueStore, guide: GuideStore, vis: Visible,
                                           now: Int64, keepLanguage: Bool) -> [(Channel, GuideProgramme)] {
        let at = max(now, g.start)
        let ids = vis.channels.map(\.remoteId)
        let byId = Dictionary(vis.channels.map { ($0.remoteId, $0) }, uniquingKeysWith: { a, _ in a })
        // Per channel: the best programme and its match strength (0 = the game as the only fixture named).
        var hits: [String: (ch: Channel, p: GuideProgramme, m: Int)] = [:]
        var order: [String] = []
        func add(_ ch: Channel, _ p: GuideProgramme, _ m: Int) {
            if let h = hits[ch.remoteId] { if m < h.m { hits[ch.remoteId] = (ch, p, m) } }
            else { hits[ch.remoteId] = (ch, p, m); order.append(ch.remoteId) }
        }
        let names = SportsHub.watchQueries(g)
        for q in names {
            // From kick-off (not now), so earlier mentions of a common word ("Villa") can't use up the cap before the game.
            let found = (try? guide.search(provider: pid, channels: ids, text: q, now: at, limit: 300, includeDescription: true,
                                           startingBetween: 0...(at + 10 * 60_000))) ?? []
            for h in found where h.programme.start <= at + 10 * 60_000 && h.programme.stop > at {
                guard let ch = byId[h.channelId],
                      let m = SportsHub.watchStrength(h.programme.title + " " + (h.programme.desc ?? ""), g) else { continue }
                let p = GuideProgramme(start: h.programme.start, stop: h.programme.stop, title: h.programme.title, desc: h.programme.desc)
                add(ch, p, m)
            }
        }
        // The same channel in other categories ("TNT Sports 1" as HD, RAW, VIP…): often only one copy carries the guide.
        var sameName: [String: [Channel]] = [:]
        for id in order {
            guard let h = hits[id], let key = logoKey(h.ch.name)?.key else { continue }
            if sameName[key] == nil {
                sameName[key] = ((try? store.search(provider: pid, key.replacingOccurrences(of: "-", with: " "), limit: 100)) ?? []).filter { byId[$0.remoteId] != nil }
            }
            for c in sameName[key] ?? [] where hits[c.remoteId] == nil && logoKey(c.name)?.key == key
                && SportsHub.sameCountry(country(c.name), country(h.ch.name)) {
                add(c, h.p, h.m)
            }
        }
        // Event channels with no guide, named for the game ("EPL 03: Wolves v Leeds"): on from kick-off for 3 hours.
        for q in names {
            for c in (try? store.search(provider: pid, q, limit: 100)) ?? [] where byId[c.remoteId] != nil && hits[c.remoteId] == nil {
                guard let m = SportsHub.watchStrength(c.name, g) else { continue }
                add(c, GuideProgramme(start: g.start, stop: g.start + 3 * 3_600_000, title: c.name, desc: nil), m)
            }
        }
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let home = Locale.current.region?.identifier
        let ranked: [(item: (Channel, GuideProgramme), match: Int, start: Int64, place: Int)] = order.compactMap { id in
            guard let h = hits[id] else { return nil }
            let c = country(h.ch.name) ?? h.ch.categoryRemoteId.flatMap { vis.categories[$0] }.flatMap(country)
            // "Match TV language": a channel named for another language stays out.
            if keepLanguage, let c, let l = language(c), l != lang { return nil }
            let place = SportsHub.placeRank(country: c, home: home, countryLanguage: c.flatMap(language), tvLanguage: lang)
            return (item: (h.ch, h.p), match: h.m, start: h.p.start, place: place)
        }
        return SportsHub.rankWatch(ranked, now: now)
    }

    /// A channel or category name's country prefix ("UK: Sky Sports", "FR| Canal+", "[DE] …"), as an ISO code.
    nonisolated static func country(_ name: String) -> String? {
        let s = name.trimmingCharacters(in: .whitespaces)
        guard let m = countryPrefix.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
        let code = (s as NSString).substring(with: m.range(at: 1)).uppercased()
        if let a = countryAliases[code] { return a }
        return code.count == 2 && languages[code] != nil ? code : nil
    }

    nonisolated static func language(_ country: String) -> String? { languages[country] }

    nonisolated private static let countryPrefix = try! NSRegularExpression(pattern: #"^[\[(|]?\s*([A-Za-z]{2,4})(?![A-Za-z])\s*[|:\-\])]"#)
    nonisolated private static let countryAliases: [String: String] = ["UK": "GB", "USA": "US", "KSA": "SA", "UAE": "AE", "EN": "GB", "ENG": "GB",
                                                                       "ARAB": "SA", "AR": "SA", "LAT": "MX", "EU": "GB"]
    nonisolated private static let languages: [String: String] = [
        "GB": "en", "US": "en", "IE": "en", "CA": "en", "AU": "en", "NZ": "en", "ZA": "en", "IN": "hi", "PK": "ur",
        "FR": "fr", "BE": "fr", "CH": "de", "DE": "de", "AT": "de", "ES": "es", "MX": "es", "AR": "es", "CO": "es", "CL": "es",
        "IT": "it", "PT": "pt", "BR": "pt", "NL": "nl", "PL": "pl", "TR": "tr", "GR": "el", "CY": "el", "RU": "ru", "UA": "uk",
        "SA": "ar", "AE": "ar", "QA": "ar", "EG": "ar", "MA": "ar", "DZ": "ar", "TN": "ar", "IR": "fa", "SE": "sv", "NO": "no",
        "DK": "da", "FI": "fi", "RO": "ro", "HU": "hu", "CZ": "cs", "SK": "sk", "RS": "sr", "HR": "hr", "BG": "bg", "AL": "sq",
        "JP": "ja", "KR": "ko", "CN": "zh", "HK": "zh", "TW": "zh", "IL": "he",
    ]
}
