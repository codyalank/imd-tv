import SwiftUI
import IMDKit

/// SportsHub (SportsScreen.kt): nav, the Sport drop-down and page pills, then the open page. Games: day strip, the
/// favourites box (hero cards + the preview pane playing the channel that shows the game), every other game by league.
/// Focus is model state (SportsVM.focus), so Back from a match page or full screen lands on the same item.
struct SportsScreen: View {
    let nav: AnyView
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @ObservedObject var vm = SportsVM.shared
    @ObservedObject var menus = Menus.shared
    @Environment(\.theme) private var theme

    static let pages: [(HubPage, String)] = [(.games, "sports_games"), (.teams, "sports_fav_teams"), (.leagues, "sports_followed_leagues"),
                                             (.standings, "sports_standings"), (.settings, "sports_settings")]

    private var pageIndex: Int { Self.pages.firstIndex { $0.0 == vm.hub.page } ?? 0 }
    private func isF(_ f: SportsFocus) -> Bool { !state.menuFocused && vm.focus == f }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            nav.padding(.leading, 24.dp).padding(.top, 22.dp)
            page
            pills.padding(.leading, 24.dp).padding(.top, 62.dp)
            if let dd = vm.dropDown { dropDown(dd) }
        }
        .frame(width: 960.dp, height: 540.dp, alignment: .topLeading)
        .onKeys(active: !state.menuFocused) { e in handle(e) }
        .onAppear {
            vm.attach(app, live, state)
            // Opened from the nav: start on the page pills; back from a match page or full screen: where it was.
            if !vm.returning { vm.focus = .pills(pageIndex + 1); vm.dropDown = nil }
            vm.reopened = !vm.returning
            vm.returning = false
            vm.visible = true
        }
        .onDisappear { vm.visible = false }
        .onChange(of: app.settings) { _, _ in vm.syncPrefs() }
    }

    @ViewBuilder private var page: some View {
        switch vm.hub.page {
        case .games: SportsGamesPage(vm: vm, isF: isF)
        case .teams: SportsTeamsPage(vm: vm, isF: isF)
        case .leagues: SportsLeaguesPage(vm: vm, isF: isF)
        case .standings: SportsStandingsPage(vm: vm, isF: isF)
        case .settings: SportsSettingsPage(vm: vm, isF: isF)
        }
    }

    private var pills: some View {
        HStack(spacing: 8.dp) {
            // All sports is for Games; the other pages are always one sport's (#68).
            let all = vm.allSports && vm.hub.page == .games
            HubPill(text: S.s("sports_change_sport", all ? S.s("sports_all") : sportName(vm.sport)), selected: vm.dropDown?.kind == .sport, focused: isF(.pills(0)))
            ForEach(Array(Self.pages.enumerated()), id: \.offset) { i, p in
                HubPill(text: S.s(p.1), selected: vm.hub.page == p.0, focused: isF(.pills(i + 1)))
            }
        }
    }

    /// The open list, under its button, over the page.
    private func dropDown(_ dd: DropDown) -> some View {
        let visible = 11
        let first = max(0, min(dd.index - visible / 2, dd.options.count - visible))
        return VStack(alignment: .leading, spacing: 4.dp) {
            ForEach(Array(dd.options.enumerated()).dropFirst(first).prefix(visible), id: \.offset) { i, o in
                HubPill(text: o, selected: i == dd.selected, focused: i == dd.index, fill: true)
            }
        }
        .padding(6.dp)
        .frame(width: 280.dp, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14.dp).fill(Color(argb: 0xF21A1C24)))
        .padding(.leading, 24.dp).padding(.top, (dd.kind == .sport ? 62 + 38 : 104 + 38).dp)
    }

    // MARK: keys

    private func ok(_ e: KeyEvent) -> Bool { e.key == .select && !e.isDown && e.repeatCount == 0 }

    private func handle(_ e: KeyEvent) -> Bool {
        if vm.dropDown != nil { return dropKey(e) }
        if e.key == .back {
            // Back from a page: the Games page, focus on its pills.
            if vm.hub.page != .games { if e.isDown { vm.hub.page = .games; vm.focus = .pills(1) }; return true }
            return false
        }
        if case .pills(let i) = vm.focus { return pillsKey(e, i) }
        switch vm.hub.page {
        case .games: return gamesKey(e)
        case .teams: return teamsKey(e)
        case .leagues: return leaguesKey(e)
        case .standings: return standingsKey(e)
        case .settings: return settingsKey(e)
        }
    }

    private func toMenu() {
        let tabs = visibleTabs(sportsOn: app.settings.sportsTab, houseOn: app.houseOn, vodOn: app.settings.vodTabs, followerOnly: app.isFollowerOnly)
        state.menuIndex = tabs.firstIndex(of: state.tab) ?? state.menuIndex
        state.menuFocused = true
    }

    private var sports: [HubSport] { HubSport.allCases.filter { vm.sportsOn.contains($0.key) } }

    private func pillsKey(_ e: KeyEvent, _ i: Int) -> Bool {
        if e.key == .select {
            if ok(e) {
                if i == 0 {
                    // All sports first (#68).
                    let list = sports
                    let sel = vm.allSports && vm.hub.page == .games ? 0 : (list.firstIndex(of: vm.sport) ?? 0) + 1
                    vm.dropDown = DropDown(kind: .sport, options: [S.s("sports_all")] + list.map(sportName), selected: sel, index: sel)
                } else { vm.hub.page = Self.pages[i - 1].0 }
            }
            return true
        }
        guard e.isDown else { return true }
        switch e.key {
        case .left: vm.focus = .pills(max(0, i - 1))
        case .right: vm.focus = .pills(min(Self.pages.count, i + 1))
        case .up: toMenu()
        case .down: enterPage()
        default: return false
        }
        return true
    }

    /// Down from the pills: the open page's first item.
    private func enterPage() {
        switch vm.hub.page {
        case .games: vm.focus = .days(vm.hub.dayOffset)
        case .teams: vm.focus = .teamLeague(vm.teamLeagues.firstIndex { $0.id == vm.shownTeamsLeague?.id } ?? 0)
        case .leagues: if !vm.leagueLayout.ordered.isEmpty { setLeague(0) }
        case .standings: if !vm.standLeagues.isEmpty { vm.focus = .standPicker }
        case .settings: setSetting(0)
        }
    }

    private func pagePill() { vm.focus = .pills(pageIndex + 1) }

    private func dropKey(_ e: KeyEvent) -> Bool {
        guard var dd = vm.dropDown else { return false }
        switch e.key {
        case .up: if e.isDown { dd.index = max(0, dd.index - 1) }
        case .down: if e.isDown { dd.index = min(dd.options.count - 1, dd.index + 1) }
        case .back, .left, .right: if e.isDown { vm.dropDown = nil }; return true
        case .select:
            if ok(e) {
                vm.dropDown = nil
                switch dd.kind {
                case .sport:
                    let list = sports
                    if dd.index == 0 { vm.update { $0.sportsSport = SportsHub.allSports }; vm.hub.page = .games }
                    else if list.indices.contains(dd.index - 1) { vm.update { $0.sportsSport = list[dd.index - 1].key } }
                case .standings:
                    let list = vm.standLeagues
                    if list.indices.contains(dd.index) { vm.standLeague = list[dd.index] }
                }
                return true
            }
            return true
        default: return true
        }
        vm.dropDown = dd
        return true
    }

    // MARK: games

    private func setFocus(_ f: SportsFocus) {
        vm.focus = f
        switch f {
        case .hero(let i):
            vm.heroIndex = i
            let heroes = vm.heroes
            vm.dwellOn(nil)
            // The browsed game's card (below the favourites) keeps its preview.
            if heroes.indices.contains(i), vm.settings.sportsFocusPreview { vm.focusHero(heroes[i]) }
            if let g = vm.heroItems[hub: i] { vm.hub.lastFocusedGame = g.id }
        case .card(let s, let i):
            let secs = vm.sections
            guard let sec = secs[hub: s], let g = sec.games[hub: i] else { return }
            vm.firstSection = windowFirst(s, first: vm.firstSection, count: 2)
            vm.firstCard[sec.key] = windowFirst(i, first: vm.firstCard[sec.key] ?? 0, count: 4)
            vm.hub.lastFocusedGame = g.id
            vm.dwellOn(g)
        default: break
        }
    }

    /// Below the day strip: the favourites box's card, else the preview, else the games.
    private func intoBox() {
        let heroes = vm.heroItems
        if !heroes.isEmpty { setFocus(.hero(min(vm.heroIndex, heroes.count - 1))) }
        else if vm.pane != nil { vm.focus = .pane }
        else { intoCards() }
    }

    private func intoCards() {
        let secs = vm.sections
        guard !secs.isEmpty else { return }
        let s = min(vm.firstSection, secs.count - 1)
        setFocus(.card(s, min(vm.firstCard[secs[s].key] ?? 0, secs[s].games.count - 1)))
    }

    /// Keeps the focus on something that still exists after a refresh.
    private func fixGamesFocus() {
        switch vm.focus {
        case .hero(let i):
            let n = vm.heroItems.count
            if n == 0 { vm.focus = .days(vm.hub.dayOffset) } else if i >= n { vm.focus = .hero(n - 1); vm.heroIndex = n - 1 }
        case .pane: if vm.pane == nil { vm.focus = .days(vm.hub.dayOffset) }
        case .card(let s, let i):
            let secs = vm.sections
            if secs.isEmpty { vm.focus = .days(vm.hub.dayOffset) }
            else if s >= secs.count || i >= secs[s].games.count {
                let s2 = min(s, secs.count - 1)
                vm.focus = .card(s2, min(i, secs[s2].games.count - 1))
            }
        case .days: break
        default: vm.focus = .days(vm.hub.dayOffset)
        }
    }

    private func gamesKey(_ e: KeyEvent) -> Bool {
        fixGamesFocus()
        switch vm.focus {
        case .days(let d):
            if e.key == .select { if ok(e) { vm.hub.dayOffset = d }; return true }
            guard e.isDown else { return true }
            switch e.key {
            case .left: vm.focus = .days(max(0, d - 1))
            case .right: vm.focus = .days(min(4, d + 1))
            case .up: pagePill()
            case .down: intoBox()
            default: return false
            }
            return true
        case .hero(let i):
            let heroes = vm.heroItems
            if e.key == .select { if ok(e), let g = heroes[hub: i] { vm.openMatch(g) }; return true }
            guard e.isDown else { return true }
            switch e.key {
            case .up: if i > 0 { setFocus(.hero(i - 1)) } else { vm.focus = .days(vm.hub.dayOffset) }
            case .down: if i < heroes.count - 1 { setFocus(.hero(i + 1)) } else { intoCards() }
            case .right: if vm.pane != nil { vm.focus = .pane }
            case .left: break
            default: return false
            }
            return true
        case .pane:
            if e.key == .select {
                if ok(e), let p = vm.pane {
                    if let tv = p.tv, tv.liveAt(nowMs()) { vm.watchFull(tv.ch) } else { vm.openMatch(p.game) }
                }
                return true
            }
            guard e.isDown else { return true }
            switch e.key {
            case .left: if !vm.heroItems.isEmpty { setFocus(.hero(min(vm.heroIndex, vm.heroItems.count - 1))) }
            case .up: vm.focus = .days(vm.hub.dayOffset)
            case .down:
                // Back to the card OK was pressed on, if it's still there.
                let secs = vm.sections
                if let id = vm.cameFrom, let s = secs.firstIndex(where: { $0.games.contains { $0.id == id } }),
                   let i = secs[s].games.firstIndex(where: { $0.id == id }) { setFocus(.card(s, i)) }
                else { intoCards() }
            case .right: break
            default: return false
            }
            return true
        case .card(let s, let i):
            let secs = vm.sections
            guard let sec = secs[hub: s], let g = sec.games[hub: i] else { return true }
            if e.key == .select {
                if e.isLongOk { cardMenu(g); return true }
                // OK puts the game in the pane and moves to it (Watch full screen; Down comes back).
                if ok(e) { vm.preview(g); vm.cameFrom = g.id; vm.focus = .pane }
                return true
            }
            guard e.isDown else { return true }
            let col = i - (vm.firstCard[sec.key] ?? 0)
            switch e.key {
            case .left: if i > 0 { setFocus(.card(s, i - 1)) }
            case .right: if i < sec.games.count - 1 { setFocus(.card(s, i + 1)) }
            case .up:
                if s > 0 { let up = secs[s - 1]; setFocus(.card(s - 1, min((vm.firstCard[up.key] ?? 0) + col, up.games.count - 1))) }
                // The box above: the pane over the right-hand cards, the hero card over the left ones.
                else if col >= 2 && vm.pane != nil { vm.focus = .pane }
                else if !vm.heroItems.isEmpty { setFocus(.hero(min(vm.heroIndex, vm.heroItems.count - 1))) }
                else if vm.pane != nil { vm.focus = .pane }
                else { vm.focus = .days(vm.hub.dayOffset) }
            case .down:
                if s < secs.count - 1 { let dn = secs[s + 1]; setFocus(.card(s + 1, min((vm.firstCard[dn.key] ?? 0) + col, dn.games.count - 1))) }
            default: return false
            }
            return true
        default:
            return false
        }
    }

    /// Hold OK on a card: Preview, Stats, and each team in or out of the favourites.
    private func cardMenu(_ g: HubGame) {
        let close = { Menus.shared.close() }
        var items: [MenuSpec.Item] = [
            .init(label: S.s("sports_preview")) { close(); vm.preview(g) },
            .init(label: S.s("sports_stats")) { close(); vm.openMatch(g) },
        ]
        // F1: both "sides" are the Grand Prix; teams are followed on Favourite teams.
        if g.race == nil {
            let favs = vm.favTeams
            for side in [g.home, g.away] {
                let on = favs.contains(SportsHub.teamKey(g.league.sport, side.id))
                items.append(.init(label: S.s(on ? "sports_fav_remove" : "sports_fav_add", side.name)) { close(); vm.toggleFavourite(g.league.sport, side) })
            }
        }
        Menus.shared.show(MenuSpec(title: g.race != nil ? raceTitle(g) : "\(g.home.short) v \(g.away.short)", items: items))
    }

    // MARK: teams

    private func setTeam(_ i: Int) {
        vm.focus = .team(i)
        vm.firstTeamRow = windowFirst(i / SportsVM.teamCols, first: vm.firstTeamRow, count: vm.teamRowsShown)
    }

    private func teamsKey(_ e: KeyEvent) -> Bool {
        let leagues = vm.teamLeagues, mine = vm.mine, teams = vm.sortedTeams ?? []
        let cols = SportsVM.teamCols
        switch vm.focus {
        case .teamLeague(let i):
            if e.key == .select { if ok(e), let l = leagues[hub: i] { vm.teamsLeague = l; vm.firstTeamRow = 0 }; return true }
            guard e.isDown else { return true }
            switch e.key {
            case .up: if i > 0 { vm.focus = .teamLeague(i - 1); vm.firstTeamLeague = windowFirst(i - 1, first: vm.firstTeamLeague, count: 13) } else { pagePill() }
            case .down: if i < leagues.count - 1 { vm.focus = .teamLeague(i + 1); vm.firstTeamLeague = windowFirst(i + 1, first: vm.firstTeamLeague, count: 13) }
            case .right: if !mine.isEmpty { vm.focus = .mine(min(vm.firstMine, mine.count - 1)) } else if !teams.isEmpty { setTeam(vm.firstTeamRow * cols) }
            default: return e.key != .left ? false : true
            }
            return true
        case .mine(let i):
            if mine.isEmpty { vm.focus = .teamLeague(0); return true }
            let i = min(i, mine.count - 1)
            if e.key == .select {
                if ok(e) {
                    let fav = mine[i]
                    vm.update { $0.sportsTeams.remove(fav) }
                    let left = vm.mine
                    if left.isEmpty { if !teams.isEmpty { setTeam(vm.firstTeamRow * cols) } else { vm.focus = .teamLeague(0) } }
                    else { vm.focus = .mine(min(i, left.count - 1)) }
                }
                return true
            }
            guard e.isDown else { return true }
            switch e.key {
            case .left: if i > 0 { vm.focus = .mine(i - 1); vm.firstMine = windowFirst(i - 1, first: vm.firstMine, count: 4) } else { leaguesBack(leagues) }
            case .right: if i < mine.count - 1 { vm.focus = .mine(i + 1); vm.firstMine = windowFirst(i + 1, first: vm.firstMine, count: 4) }
            case .up: pagePill()
            case .down: if !teams.isEmpty { setTeam(vm.firstTeamRow * cols) }
            default: return false
            }
            return true
        case .team(let i):
            guard let t = teams[hub: i] else { vm.focus = .teamLeague(0); return true }
            if e.key == .select { if ok(e) { vm.toggleFavourite(vm.sport, t, league: vm.shownTeamsLeague) }; return true }
            guard e.isDown else { return true }
            switch e.key {
            case .left: if i % cols > 0 { setTeam(i - 1) } else { leaguesBack(leagues) }
            case .right: if i % cols < cols - 1 && i + 1 < teams.count { setTeam(i + 1) }
            case .up: if i >= cols { setTeam(i - cols) } else if !mine.isEmpty { vm.focus = .mine(min(vm.firstMine, mine.count - 1)) } else { pagePill() }
            case .down: if i + cols < teams.count { setTeam(i + cols) } else if i / cols < (teams.count - 1) / cols { setTeam(teams.count - 1) }
            default: return false
            }
            return true
        default:
            vm.focus = .teamLeague(0)
            return true
        }
    }

    private func leaguesBack(_ leagues: [HubLeague]) {
        vm.focus = .teamLeague(leagues.firstIndex { $0.id == vm.shownTeamsLeague?.id } ?? 0)
    }

    // MARK: competitions

    private func setLeague(_ k: Int) {
        vm.focus = .league(k)
        let tops = vm.leagueRowTops
        guard let r = tops.first(where: { $0.row.contains(k) }) else { return }
        // Focus on a region's first row brings its heading into view too.
        let top = r.first && r.headed ? r.top - SportsVM.leagueHeadH - SportsVM.leagueGap : r.top
        let h = r.top + SportsVM.leagueRowH - top
        vm.leaguesScroll = scrollToShow(top: top, height: h, view: 400, current: vm.leaguesScroll)
    }

    private func leaguesKey(_ e: KeyEvent) -> Bool {
        let layout = vm.leagueLayout
        let rows = vm.leagueRowTops.map(\.row)
        guard case .league(let k) = vm.focus, let r = rows.firstIndex(where: { $0.contains(k) }) else {
            if !layout.ordered.isEmpty { setLeague(0) }; return true
        }
        let c = rows[r].firstIndex(of: k) ?? 0
        if e.key == .select {
            if ok(e) {
                let id = layout.ordered[k].id
                vm.update { s in if s.sportsLeagues.contains(id) { s.sportsLeagues.remove(id) } else { s.sportsLeagues.insert(id) } }
            }
            return true
        }
        guard e.isDown else { return true }
        switch e.key {
        case .left: if c > 0 { setLeague(rows[r][c - 1]) }
        case .right: if c < rows[r].count - 1 { setLeague(rows[r][c + 1]) }
        case .up: if r > 0 { setLeague(rows[r - 1][min(c, rows[r - 1].count - 1)]) } else { vm.leaguesScroll = 0; pagePill() }
        case .down: if r < rows.count - 1 { setLeague(rows[r + 1][min(c, rows[r + 1].count - 1)]) }
        default: return false
        }
        return true
    }

    // MARK: standings

    private func setStandRow(_ ri: Int) {
        vm.focus = .standRow(ri)
        // Scroll by whole items: the focused row (and the table's headings above it) in view.
        let items = vm.standItems
        var seen = -1
        guard let at = items.firstIndex(where: { if case .row = $0 { seen += 1; return seen == ri }; return false }) else { return }
        var first = vm.standFirst
        // Headings just above a table's first row come into view with it.
        var top = at
        while top > 0 { if case .row = items[top - 1] { break }; top -= 1 }
        if top < first { first = top }
        func height(_ from: Int, _ to: Int) -> Double {
            (from...to).reduce(0) { $0 + SportsVM.standHeight(items[$1]) } + Double(to - from) * SportsVM.standGap
        }
        while first < at && height(first, at) > SportsVM.standView { first += 1 }
        vm.standFirst = first
    }

    private var standRowCount: Int { vm.standItems.reduce(0) { n, i in if case .row = i { return n + 1 }; return n } }

    private func standingsKey(_ e: KeyEvent) -> Bool {
        let leagues = vm.standLeagues
        switch vm.focus {
        case .standPicker:
            if e.key == .select {
                if ok(e), !leagues.isEmpty {
                    let sel = leagues.firstIndex { $0.id == vm.shownStandLeague?.id } ?? 0
                    vm.dropDown = DropDown(kind: .standings, options: leagues.map(\.name), selected: sel, index: sel)
                }
                return true
            }
            guard e.isDown else { return true }
            switch e.key {
            case .up: pagePill()
            case .down: if standRowCount > 0 { setStandRow(0) }
            case .left, .right: break
            default: return false
            }
            return true
        case .standRow(let ri):
            if e.key == .select { return true }
            guard e.isDown else { return true }
            switch e.key {
            case .up: if ri > 0 { setStandRow(ri - 1) } else { vm.standFirst = 0; vm.focus = .standPicker }
            case .down: if ri < standRowCount - 1 { setStandRow(ri + 1) }
            case .left, .right: break
            default: return false
            }
            return true
        default:
            if leagues.isEmpty { pagePill() } else { vm.focus = .standPicker }
            return true
        }
    }

    // MARK: settings

    private func setSetting(_ i: Int) {
        vm.focus = .setting(i)
        let n = SportsVM.switchRows
        let top = i == n ? SportsVM.settingTop(n) - SportsVM.settingHeadH : SportsVM.settingTop(i)
        vm.settingsScroll = scrollToShow(top: top, height: SportsVM.settingTop(i) + SportsVM.settingRowH - top, view: 424, current: vm.settingsScroll)
    }

    private func settingsKey(_ e: KeyEvent) -> Bool {
        guard case .setting(let i) = vm.focus else { setSetting(0); return true }
        if e.key == .select { if ok(e) { vm.toggleSetting(i) }; return true }
        guard e.isDown else { return true }
        switch e.key {
        case .up: if i > 0 { setSetting(i - 1) } else { vm.settingsScroll = 0; pagePill() }
        case .down: if i < vm.settingsCount - 1 { setSetting(i + 1) }
        case .left, .right: break
        default: return false
        }
        return true
    }
}

extension Array {
    subscript(hub i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Games page

struct SportsGamesPage: View {
    @ObservedObject var vm: SportsVM
    @ObservedObject var player = MediaPlayer.shared
    let isF: (SportsFocus) -> Bool
    @Environment(\.theme) private var theme

    static let boxW = 912.0, boxH = 212.0
    static let previewH = boxH - 20, previewW = previewH * 16 / 9
    static let listW = boxW - 24, cardW = (listW - 6 * 3) / 4

    var body: some View {
        ZStack(alignment: .topLeading) {
            dayStrip.padding(.leading, 24.dp).padding(.top, 98.dp)
            favouritesBox.padding(.leading, 24.dp).padding(.top, 136.dp)
            matchesPanel.padding(.leading, 24.dp).padding(.top, 356.dp)
        }
        // Polls while the page is open (stops when it closes: no calls off screen).
        .task(id: "\(vm.gameSports.map(\.key))|\(vm.hub.dayOffset)") { await vm.pollDay() }
        .task(id: vm.gameSports.contains(.f1)) { if vm.gameSports.contains(.f1) { await vm.hub.loadDriverTeams() } }
    }

    private var dayStrip: some View {
        HStack(spacing: 8.dp) {
            ForEach(0..<5, id: \.self) { d in
                let label = d == 0 ? S.s("sports_today") : d == 1 ? S.s("sports_tomorrow") : dayDate(nowMs() + Int64(d) * 86_400_000)
                HubPill(text: label, selected: d == vm.hub.dayOffset, focused: isF(.days(d)))
            }
            if let f = vm.hub.games, f.stale {
                Text(S.s("sports_updated", clockTime(f.updatedAt))).font(.inter(11)).foregroundStyle(theme.colors.muted.color).padding(.leading, 8.dp)
            }
        }
    }

    // MARK: favourites box

    private var favouritesBox: some View {
        let colors = theme.colors
        let heroes = vm.heroes
        let items = vm.heroItems
        let heroFocused: Bool = { if case .hero = vm.focus { return isF(vm.focus) }; return false }()
        return ZStack(alignment: .topLeading) {
            ZStack {
                if vm.hub.games == nil && !vm.hub.failed { Spinner(size: 20.dp, color: colors.muted.color) }
                else if vm.hub.failed { Text(S.s("sports_unavailable")).font(.inter(13)).foregroundStyle(colors.muted.color) }
                else if items.isEmpty {
                    Text(S.s("sports_no_favourites")).font(.inter(12)).foregroundStyle(colors.muted.color).multilineTextAlignment(.center).padding(.horizontal, 20.dp)
                } else {
                    VStack(spacing: 8.dp) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, g in
                            HeroCard(g: g, favTeams: vm.favTeams, lineupsOut: vm.hub.lineupsOut[g.id] == true,
                                     tv: vm.pane?.game.id == g.id ? vm.pane?.tv : nil,
                                     drivers: heroes.isEmpty || g.race == nil ? [] : SportsHub.followedDrivers(g, favs: vm.hub.prefs.teams, teams: vm.hub.driverTeams),
                                     focused: isF(.hero(i)))
                                .frame(height: Self.previewH.dp)
                                // Its lineups line updates by itself, followed or only browsed (bcb1fd5).
                                .task(id: "\(g.id)|\(g.state)|\(g.start)") { await vm.hub.watchLineups(g) }
                        }
                    }
                    .offset(y: -(Double(min(vm.heroIndex, items.count - 1)) * (Self.previewH + 8)).dp)
                    .animation(.easeOut(duration: 0.2), value: vm.heroIndex)
                    .frame(height: Self.previewH.dp, alignment: .top)
                    .clipped()
                }
                // Cards above (the favourite, from a game browsed below) always show their arrow; those below only while a
                // card has focus (4ee34a5).
                let shownAt = min(vm.heroIndex, max(0, items.count - 1))
                if !heroes.isEmpty && items.count > 1 && shownAt > 0 { arrow("▴").frame(maxHeight: .infinity, alignment: .top).offset(y: -9.dp) }
                if !heroes.isEmpty && heroFocused && shownAt < items.count - 1 { arrow("▾").frame(maxHeight: .infinity, alignment: .bottom).offset(y: 9.dp) }
            }
            .frame(width: (Self.boxW - 12 - Self.previewW - 20).dp, height: Self.previewH.dp)
            .padding(.leading, 12.dp).padding(.top, 10.dp)
            pane.padding(.leading, (Self.boxW - 10 - Self.previewW).dp).padding(.top, 10.dp)
        }
        .frame(width: Self.boxW.dp, height: Self.boxH.dp, alignment: .topLeading)
        .hubPanel()
    }

    private func arrow(_ s: String) -> some View {
        Text(s).font(.inter(16)).foregroundStyle(.white).padding(.horizontal, 14.dp)
            .background(RoundedRectangle(cornerRadius: 8.dp).fill(Color(argb: 0x33FFFFFF)))
    }

    /// Preview pane: the channel showing the game, else its score card. OK = full screen.
    private var pane: some View {
        let now = nowMs()
        let p = vm.pane
        let tv = p?.tv.flatMap { $0.liveAt(now) ? $0 : nil }
        let f = isF(.pane)
        let fade = vm.settings.sportsPreviewFade
        let line: String? = tv != nil ? S.s("sports_watch_full")
            : p?.looked == true && p?.tv != nil ? S.s("sports_on_channel_at", p!.tv!.ch.name, clockTime(p!.tv!.p.start))
            : p?.looked == true ? S.s("sports_not_on_tv") : nil
        return ZStack(alignment: .bottomLeading) {
            if tv != nil {
                ZStack {
                    Color.black.opacity(fade ? 0 : 1)
                    PlayerSurface(fill: false)
                    if fade { PaneFade(origin: CGPoint(x: 24 + Self.boxW - 10 - Self.previewW, y: 136 + 10), w: Self.previewW, h: Self.previewH) }
                    if player.buffering { Spinner(size: 24.dp) }
                }
                .clipShape(RoundedRectangle(cornerRadius: (fade ? 0 : 16).dp))
                .overlay(RoundedRectangle(cornerRadius: 16.dp).stroke(fade ? Color.clear : Color(argb: 0x33FFFFFF), lineWidth: 1.dp))
            } else if let g = p?.game {
                ScoreCard(g: vm.sf(g))
            }
            if let line {
                Text(line).font(.inter(11)).lineLimit(1).foregroundStyle(f ? Color.black : .white)
                    .padding(.horizontal, 10.dp).padding(.vertical, 5.dp)
                    .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(f ? Color.white : Color(argb: 0x59000000)))
                    .appleFocus(f, radius: 10, lift: .tile)
                    .padding(8.dp)
            } else if f {
                RoundedRectangle(cornerRadius: 16.dp).stroke(Color.white, lineWidth: 2.dp)
            }
        }
        .frame(width: Self.previewW.dp, height: Self.previewH.dp)
    }

    // MARK: all matches

    private var matchesPanel: some View {
        let colors = theme.colors
        let secs = vm.sections
        return ZStack(alignment: .topLeading) {
            if vm.hub.games != nil && secs.isEmpty {
                Text(S.s("sports_no_games")).font(.inter(12)).foregroundStyle(colors.muted.color)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Each league is exactly 76 dp (16 heading + 4 + 56 cards): two plus their gap fill the panel.
            VStack(alignment: .leading, spacing: 6.dp) {
                ForEach(Array(secs.enumerated()).dropFirst(vm.firstSection).prefix(3), id: \.element.key) { s, sec in
                    sectionView(s, sec)
                }
            }
            .frame(width: Self.listW.dp, height: 160.dp, alignment: .topLeading)
            .clipped()
        }
        .frame(width: Self.listW.dp, height: 160.dp)
        .padding(.horizontal, 12.dp).padding(.vertical, 6.dp)
        .frame(width: Self.boxW.dp, height: 172.dp)
        .hubPanel()
    }

    private func sectionView(_ s: Int, _ sec: HubSection) -> some View {
        let first = vm.firstCard[sec.key] ?? 0
        let favs = vm.favTeams
        let day = vm.hub.day
        return VStack(alignment: .leading, spacing: 4.dp) {
            HStack(spacing: 0) {
                HubBadge(url: sec.logo, size: 14.dp)
                Text((sec.followed ? "★ " : "") + sec.name).font(.inter(11, .medium)).foregroundStyle(.white).lineLimit(1).padding(.leading, 6.dp)
            }
            .frame(height: 16.dp).padding(.leading, 2.dp)
            ZStack(alignment: .trailing) {
                HStack(spacing: 6.dp) {
                    ForEach(Array(sec.games.enumerated()), id: \.element.id) { i, g in
                        GameCard(g: g, favTeams: favs, focused: isF(.card(s, i)), day: day, width: Self.cardW.dp)
                    }
                }
                .offset(x: -(Double(first) * (Self.cardW + 6)).dp)
                .animation(.easeOut(duration: 0.15), value: first)
                .frame(width: Self.listW.dp, height: 56.dp, alignment: .leading)
                .clipped()
                // More games off to the right.
                if sec.games.count > first + 4 {
                    Text("▸").font(.inter(16)).foregroundStyle(.white).padding(.horizontal, 4.dp).padding(.vertical, 10.dp)
                        .background(RoundedRectangle(cornerRadius: 8.dp).fill(Color(argb: 0x59000000)))
                        .offset(x: 9.dp)
                }
            }
        }
        .frame(height: 76.dp)
    }
}

/// Fades the video's edges into the favourites box: the box's own look (background + its tint) drawn over them.
struct PaneFade: View {
    let origin: CGPoint
    let w: Double
    let h: Double
    var body: some View {
        ZStack {
            edge(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.35)], startPoint: .leading, endPoint: .trailing))
            edge(LinearGradient(stops: [.init(color: .clear, location: 0.9), .init(color: .black, location: 1)], startPoint: .leading, endPoint: .trailing))
            edge(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .clear, location: 0.15)], startPoint: .top, endPoint: .bottom))
            edge(LinearGradient(stops: [.init(color: .clear, location: 0.7), .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
        }
        .frame(width: w.dp, height: h.dp)
    }

    private func edge(_ g: LinearGradient) -> some View {
        ZStack { ThemeBackground(); PANEL_TINT }
            .frame(width: 960.dp, height: 540.dp)
            .offset(x: -origin.x.dp, y: -origin.y.dp)
            .frame(width: w.dp, height: h.dp, alignment: .topLeading)
            .clipped()
            .mask(g)
    }
}

/// A favourite team's game: both badges large behind it (faded), the teams, a countdown to kick-off and to the lineups, Stats.
struct HeroCard: View {
    let g: HubGame
    let favTeams: Set<String>
    let lineupsOut: Bool
    let tv: OnTv?
    let drivers: [String]
    let focused: Bool
    @Environment(\.theme) private var theme

    private func key(_ s: HubSide) -> String { SportsHub.teamKey(g.league.sport, s.id) }

    var body: some View {
        let colors = theme.colors
        let favHome = favTeams.contains(key(g.home))
        let fav = favHome || !favTeams.contains(key(g.away)) ? g.home : g.away
        ZStack(alignment: .leading) {
            // Home badge on the left, away on the right; the favourite's is the big, stronger one.
            behind(g.home, big: fav.id == g.home.id).frame(maxWidth: .infinity, alignment: .leading)
            behind(g.away, big: fav.id == g.away.id && g.race == nil).frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4.dp) {
                HStack(spacing: 0) {
                    HubBadge(url: g.leagueLogo, size: 16.dp)
                    Text(g.leagueName).font(.inter(11)).foregroundStyle(colors.muted.color).lineLimit(1).padding(.leading, 6.dp)
                }
                if g.race != nil {
                    Text(raceTitle(g)).font(.inter(22, .bold)).foregroundStyle(.white).lineLimit(1)
                    if !drivers.isEmpty { Text(drivers.joined(separator: " · ")).font(.inter(13)).foregroundStyle(.white).lineLimit(1) }
                } else if g.league.sport == .cricket && g.state != .pre {
                    // A cricket score ("356 & 307/5d") is too long to share a line (#70).
                    ForEach([g.home, g.away], id: \.id) { side in
                        HStack(spacing: 0) {
                            name(side, fav)
                            Text("  " + side.shortScore).font(.inter(20, .bold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                        }
                    }
                } else {
                    HStack(spacing: 0) {
                        name(g.home, fav)
                        Text(g.state == .pre ? "  v  " : "  \(g.home.shortScore) – \(g.away.shortScore)  ")
                            .font(.inter(22, g.state == .pre ? .regular : .bold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                        name(g.away, fav)
                    }
                }
                status
                HStack(spacing: 0) {
                    Text(S.s("sports_stats")).font(.inter(12, .medium)).foregroundStyle(focused ? Color.black : colors.muted.color)
                        .padding(.horizontal, 14.dp).padding(.vertical, 6.dp)
                        .background(RoundedRectangle(cornerRadius: 15.dp, style: .continuous).fill(focused ? Color.white : Color(argb: 0x14FFFFFF)))
                        .appleFocus(focused, radius: 15, lift: .tile)
                    if let tv {
                        Text("  " + S.s("sports_on_channel", tv.ch.name) + (tv.liveAt(nowMs()) ? "" : " · " + clockTime(tv.p.start)))
                            .font(.inter(11)).foregroundStyle(colors.muted.color).lineLimit(1)
                    }
                }
                .padding(.top, 6.dp)
            }
            .padding(.leading, 28.dp).padding(.trailing, 16.dp)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 16.dp))
    }

    private func behind(_ side: HubSide, big: Bool) -> some View {
        HubBadge(url: side.logo, size: (big ? 190 : 140).dp).opacity(big ? 0.28 : 0.18).padding(.horizontal, 8.dp)
    }

    /// Home team first; the favourite larger and bold (neither followed: both plain).
    private func name(_ side: HubSide, _ fav: HubSide) -> some View {
        let big = side.id == fav.id && favTeams.contains(key(side))
        return Text(side.name).font(.inter(big ? 22 : 18, big ? .bold : .regular)).foregroundStyle(.white).lineLimit(1)
    }

    @ViewBuilder private var status: some View {
        let colors = theme.colors
        let big = Font.inter(16, .medium), small = Font.inter(12)
        if g.state == .pre {
            // No countdown without a known time (b0d6f7d); Kick-off only where there is one (4ee34a5).
            if !g.timed { Text(startTime(g)).font(big).foregroundStyle(.white) }
            else if g.race != nil { HubCountdown(to: g.start, key: "sports_starts_in", font: big, color: .white) }
            else {
                HubCountdown(to: g.start, key: SportsHub.kicksOff(g.league.sport) ? "sports_kickoff_in" : "sports_starts_in", font: big, color: .white)
                // Only ESPN's football has lineups (bcb1fd5). The line changes when its countdown ends, by itself.
                if g.league.sport == .football && !g.league.sdb {
                    if lineupsOut { Text(S.s("sports_lineups_out")).font(small).foregroundStyle(colors.accent.color) }
                    else {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            if Int64(ctx.date.timeIntervalSince1970 * 1000) < SportsHub.lineupsAt(g) {
                                HubCountdown(to: SportsHub.lineupsAt(g), key: "sports_lineups_in", font: small, color: colors.muted.color)
                            } else { Text(S.s("sports_lineups_due")).font(small).foregroundStyle(colors.muted.color) }
                        }
                    }
                }
            }
        } else {
            Text(g.detail).font(big).foregroundStyle(g.state == .in ? colors.accent.color : colors.muted.color)
        }
    }
}
