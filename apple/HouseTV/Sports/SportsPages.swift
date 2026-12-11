import SwiftUI
import IMDKit

// SportsScreen.kt's pages other than Games: Favourite teams, Favourite competitions, Standings, SportsHub settings.
// Layout sizes are the Compose ones (dp); rows have fixed heights so the D-pad scroll can be worked out exactly.

/// Scroll so [top, top+height) is in view of a [view]-tall window now at [current] (only as far as needed).
func scrollToShow(top: Double, height: Double, view: Double, current: Double) -> Double {
    if top < current { return top }
    if top + height > current + view { return top + height - view }
    return current
}

/// Keep index [i] within a window of [count] items starting at [first].
func windowFirst(_ i: Int, first: Int, count: Int) -> Int {
    if i < first { return i }
    if i >= first + count { return i - count + 1 }
    return first
}

extension SportsVM {
    // MARK: Favourite teams

    /// A cup's teams are its leagues' teams (and a long list of lower-league ones).
    var teamLeagues: [HubLeague] {
        let all = SportsHub.leagues(sport)
        let leagues = all.filter { !$0.cup }
        return leagues.isEmpty ? all : leagues
    }
    var shownTeamsLeague: HubLeague? { teamsLeague.flatMap { l in teamLeagues.first { $0.id == l.id } } ?? teamLeagues.first }
    var mine: [String] { hub.prefs.teams.filter { $0.hasPrefix(sport.key + ":") }.sorted { SportsHub.favouriteName($0) < SportsHub.favouriteName($1) } }
    var sortedTeams: [HubSide]? { teamList?.sorted { $0.name < $1.name } }
    static let teamCols = 3
    var teamRowH: Double { sport == .f1 ? 44 : 32 }
    /// Rows of the team grid that fit under the title and Your teams line.
    var teamRowsShown: Int { max(1, Int((424 - 24 - 18 - 39 + 4) / (teamRowH + 4))) }

    // MARK: Favourite competitions

    /// The sport's competitions grouped by region (in list order), two to a row: (region, rows of indexes into `ordered`).
    var leagueLayout: (ordered: [HubLeague], blocks: [(region: HubRegion, rows: [[Int]])]) {
        var regions: [HubRegion] = []
        var by: [HubRegion: [HubLeague]] = [:]
        for l in SportsHub.leagues(sport) {
            if by[l.region] == nil { regions.append(l.region) }
            by[l.region, default: []].append(l)
        }
        var ordered: [HubLeague] = []
        var blocks: [(HubRegion, [[Int]])] = []
        for r in regions {
            let list = by[r] ?? []
            var rows: [[Int]] = []
            for k in stride(from: 0, to: list.count, by: 2) {
                rows.append(Array(ordered.count + k ..< ordered.count + min(k + 2, list.count)))
            }
            ordered += list
            blocks.append((r, rows))
        }
        return (ordered, blocks.map { (region: $0.0, rows: $0.1) })
    }
    static let leagueRowH = 34.0, leagueHeadH = 20.0, leagueGap = 6.0, leagueBlockGap = 10.0
    /// Each row's top (dp) in the scrolling column, and whether it starts its region (so its heading scrolls in too).
    var leagueRowTops: [(row: [Int], top: Double, first: Bool, headed: Bool)] {
        var out: [(row: [Int], top: Double, first: Bool, headed: Bool)] = []
        var y = 0.0
        for (bi, b) in leagueLayout.blocks.enumerated() {
            if bi > 0 { y += Self.leagueBlockGap }
            let headed = b.region != .none
            if headed { y += Self.leagueHeadH + Self.leagueGap }
            for (ri, r) in b.rows.enumerated() {
                if ri > 0 { y += Self.leagueGap }
                out.append((r, y, ri == 0, headed))
                y += Self.leagueRowH
            }
        }
        return out
    }

    // MARK: Standings

    var standLeagues: [HubLeague] { SportsHub.standingsLeagues(sport, hub.prefs) }
    var shownStandLeague: HubLeague? { standLeague.flatMap { l in standLeagues.first { $0.id == l.id } } ?? standLeagues.first }

    enum StandItem { case stale(Int64), name(String), header, row(HubTableRow) }
    var standItems: [StandItem] {
        guard let t = tables else { return [] }
        var out: [StandItem] = []
        if t.stale { out.append(.stale(t.updatedAt)) }
        for table in t.value {
            if t.value.count > 1 { out.append(.name(table.name)) }
            out.append(.header)
            out += table.rows.map { .row($0) }
        }
        return out
    }
    static func standHeight(_ i: StandItem) -> Double {
        switch i { case .stale: 16; case .name: 24; case .header: 22; case .row: 26 }
    }
    static let standGap = 2.0
    /// The standings panel's inner height: under the picker (27 + 10) to 12 above the bottom, less its padding.
    static let standView = 540.0 - 104 - 37 - 12 - 24

    // MARK: Settings

    /// The switches above the sports (SportsSettingsRows' order: Game reminders and Spoiler-free after the tab, 1.1.0).
    static let switchRows = 6
    /// The settings rows: the switches, then one per sport.
    var settingsCount: Int { Self.switchRows + HubSport.allCases.count }
    static let settingRowH = 58.0, settingGap = 6.0, settingHeadH = 30.0
    static func settingTop(_ i: Int) -> Double {
        let n = switchRows
        return i < n ? Double(i) * (settingRowH + settingGap) : Double(n) * (settingRowH + settingGap) + settingHeadH + Double(i - n) * (settingRowH + settingGap)
    }

    func toggleSetting(_ i: Int) {
        switch i {
        case 0: update { $0.sportsTab.toggle() }
        case 1: update { $0.sportsReminders.toggle() }
        case 2: update { $0.spoilerFree.toggle() }
        case 3: update { $0.sportsPreviewFade.toggle() }
        case 4: update { $0.sportsTeamResults.toggle() }
        case 5: update { $0.sportsFocusPreview.toggle() }
        default:
            let sp = HubSport.allCases[i - Self.switchRows]
            let on = sportsOn
            // The last sport can't be switched off: Change sport needs one.
            if on.contains(sp.key) { if on.count > 1 { update { $0.sports = on.subtracting([sp.key]) } } }
            else { update { $0.sports = on.union([sp.key]) } }
        }
    }
}

// MARK: - Views

struct SportsTeamsPage: View {
    @ObservedObject var vm: SportsVM
    let isF: (SportsFocus) -> Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let colors = theme.colors
        let leagues = vm.teamLeagues
        let shown = vm.shownTeamsLeague
        HStack(alignment: .top, spacing: 12.dp) {
            VStack(spacing: 4.dp) {
                ForEach(Array(leagues.enumerated()).dropFirst(vm.firstTeamLeague).prefix(13), id: \.element.id) { i, l in
                    HubPill(text: l.name, selected: l.id == shown?.id, focused: isF(.teamLeague(i)), fill: true)
                }
                Spacer(minLength: 0)
            }
            .padding(8.dp)
            .frame(width: 210.dp, height: 424.dp, alignment: .top)
            .hubPanel()
            VStack(alignment: .leading, spacing: 0) {
                Text(S.s("sports_your_teams")).font(.inter(13, .medium)).foregroundStyle(.white).frame(height: 18.dp)
                let mine = vm.mine
                // Sports without teams (golf, tennis, TheSportsDB's) say so below instead (12cdd79).
                let teamless = shown.map { !SportsHub.hasTeams($0) && $0.sport != .cricket } ?? false
                if mine.isEmpty && teamless {
                    Color.clear.frame(height: 39.dp)
                } else if mine.isEmpty {
                    Text(S.s("sports_no_teams")).font(.inter(12)).foregroundStyle(colors.muted.color).padding(.vertical, 6.dp).frame(height: 39.dp)
                } else {
                    HStack(spacing: 6.dp) {
                        ForEach(Array(mine.enumerated()).dropFirst(vm.firstMine), id: \.element) { i, fav in
                            HubPill(text: "★ " + SportsHub.favouriteName(fav), selected: true, focused: isF(.mine(i)))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).clipped()
                    .padding(.vertical, 6.dp).frame(height: 39.dp)
                }
                if let list = vm.sortedTeams {
                    if list.isEmpty { Text(S.s(teamless ? "sports_no_team_list" : "sports_unavailable")).font(.inter(12)).foregroundStyle(colors.muted.color) }
                    else { grid(list) }
                } else {
                    Spinner(size: 20.dp, color: colors.muted.color).padding(20.dp)
                }
                Spacer(minLength: 0)
            }
            .padding(12.dp)
            .frame(width: (912 - 210 - 12).dp, height: 424.dp, alignment: .topLeading)
            .hubPanel()
        }
        .padding(.leading, 24.dp).padding(.top, 104.dp)
        .task(id: "\(vm.sport.key)|\(shown?.id ?? "")") {
            vm.teamsLeague = shown
            await vm.loadTeams(shown)
        }
        .task(id: vm.sport) { if vm.sport == .f1 { await vm.hub.loadDriverTeams() } }
    }

    private func grid(_ list: [HubSide]) -> some View {
        let cols = SportsVM.teamCols
        let rows = stride(from: 0, to: list.count, by: cols).map { Array($0 ..< min($0 + cols, list.count)) }
        let w = ((912 - 210 - 12 - 24) - 6 * Double(cols - 1)) / Double(cols)
        return VStack(alignment: .leading, spacing: 4.dp) {
            ForEach(Array(rows.enumerated()).dropFirst(vm.firstTeamRow).prefix(vm.teamRowsShown), id: \.offset) { _, row in
                HStack(spacing: 6.dp) {
                    ForEach(row, id: \.self) { i in teamCell(list[i], focused: isF(.team(i))).frame(width: w.dp) }
                }
            }
        }
    }

    private func teamCell(_ t: HubSide, focused f: Bool) -> some View {
        let colors = theme.colors
        let sport = vm.sport
        let on = vm.hub.prefs.teams.contains { SportsHub.favouriteTeamKey($0) == SportsHub.teamKey(sport, t.id) }
        let drivers = sport == .f1 ? vm.hub.driverTeams.filter { SportsHub.sameTeam($0.team, t.name) } : []
        return HStack(spacing: 0) {
            HubBadge(url: t.logo, size: 20.dp)
            VStack(alignment: .leading, spacing: 0) {
                Text(t.name).font(.inter(12)).lineLimit(1).foregroundStyle(f ? colors.onFocus.color : .white)
                if !drivers.isEmpty {
                    Text(drivers.map { d in [d.number.map { "#\($0)" }, d.name].compactMap { $0 }.joined(separator: " ") }.joined(separator: " · "))
                        .font(.inter(10)).lineLimit(1).foregroundStyle(f ? Color(argb: 0xFF555555) : colors.muted.color)
                }
            }
            .padding(.leading, 6.dp).frame(maxWidth: .infinity, alignment: .leading)
            Text(on ? "★" : "☆").font(.inter(14)).foregroundStyle(on ? colors.accent.color : f ? colors.onFocus.color : colors.muted.color)
        }
        .padding(.horizontal, 8.dp)
        .frame(height: vm.teamRowH.dp)
        .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(f ? Color.white : colors.cell.color))
        .appleFocus(f, radius: 10, lift: .tile)
    }
}

/// Favourite competitions of the chosen sport, per region, two to a row.
struct SportsLeaguesPage: View {
    @ObservedObject var vm: SportsVM
    let isF: (SportsFocus) -> Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let layout = vm.leagueLayout
        let colors = theme.colors
        VStack(alignment: .leading, spacing: SportsVM.leagueBlockGap.dp) {
            ForEach(Array(layout.blocks.enumerated()), id: \.offset) { _, b in
                VStack(alignment: .leading, spacing: SportsVM.leagueGap.dp) {
                    if b.region != .none {
                        Text(regionName(b.region)).font(.inter(14, .bold)).foregroundStyle(.white).frame(height: SportsVM.leagueHeadH.dp)
                    }
                    ForEach(Array(b.rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8.dp) {
                            ForEach(row, id: \.self) { i in
                                let l = layout.ordered[i]
                                let on = vm.hub.prefs.leagues.contains(l.id)
                                let f = isF(.league(i))
                                HStack(spacing: 0) {
                                    Text(l.name).font(.inter(13)).foregroundStyle(f ? colors.onFocus.color : .white).lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    HubToggle(on: on, focused: f)
                                }
                                .padding(.horizontal, 12.dp)
                                .frame(maxWidth: .infinity).frame(height: SportsVM.leagueRowH.dp)
                                .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(f ? Color.white : colors.cell.color))
                                .appleFocus(f, radius: 10, lift: .tile)
                            }
                            if row.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                        }
                    }
                }
            }
        }
        .offset(y: -vm.leaguesScroll.dp)
        .frame(width: (912 - 24).dp, height: 400.dp, alignment: .topLeading)
        .clipped()
        .padding(12.dp)
        .hubPanel()
        .padding(.leading, 24.dp).padding(.top, 104.dp)
    }
}

struct SportsStandingsPage: View {
    @ObservedObject var vm: SportsVM
    let isF: (SportsFocus) -> Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let colors = theme.colors
        let leagues = vm.standLeagues
        let shown = vm.shownStandLeague
        VStack(alignment: .leading, spacing: 0) {
            if leagues.isEmpty {
                Text(S.s("sports_no_tables")).font(.inter(13)).foregroundStyle(colors.muted.color)
            } else {
                HubPill(text: (shown?.name ?? "") + " ▾", selected: vm.dropDown?.kind == .standings, focused: isF(.standPicker))
                ZStack {
                    if !vm.tablesLoaded { Spinner(size: 20.dp, color: colors.muted.color) }
                    else if (vm.tables?.value ?? []).isEmpty {
                        Text(S.s("sports_no_tables")).font(.inter(13)).foregroundStyle(colors.muted.color)
                    } else { table }
                }
                .frame(width: (912 - 24).dp, height: SportsVM.standView.dp, alignment: vm.tablesLoaded && !(vm.tables?.value ?? []).isEmpty ? .topLeading : .center)
                .clipped()
                .padding(12.dp)
                .hubPanel()
                .padding(.top, 10.dp)
            }
        }
        .padding(.leading, 24.dp).padding(.top, 104.dp)
        .task(id: shown?.id ?? "") {
            vm.standLeague = shown
            vm.standFirst = 0
            await vm.loadStandings(shown)
        }
    }

    private var table: some View {
        let sport = vm.sport
        let football = sport == .football
        let cols = SportsHub.tableColumns(sport)
        let footballHeads = ["sports_col_played", "sports_col_won", "sports_col_drawn", "sports_col_lost", "sports_col_gf", "sports_col_ga",
                             "sports_col_gd", "sports_col_pts"].map { S.s($0) }
        let tables = vm.tables?.value ?? []
        let heads = football ? footballHeads : cols.map { c in tables.lazy.compactMap { $0.abbr[c] }.first ?? c }
        let bold = SportsHub.boldColumn(sport) ?? -1
        let fav = vm.favTeams
        let items = vm.standItems
        var rowIndex = -1
        let indexed: [(SportsVM.StandItem, Int)] = items.map { it in
            if case .row = it { rowIndex += 1; return (it, rowIndex) }
            return (it, -1)
        }
        return VStack(alignment: .leading, spacing: SportsVM.standGap.dp) {
            ForEach(Array(indexed.enumerated()).dropFirst(vm.standFirst), id: \.offset) { _, pair in
                let (it, ri) = pair
                switch it {
                case .stale(let at):
                    Text(S.s("sports_updated", clockTime(at))).font(.inter(11)).foregroundStyle(theme.colors.muted.color).frame(height: 16.dp)
                case .name(let n):
                    Text(n).font(.inter(13, .medium)).foregroundStyle(.white).padding(.top, 6.dp).frame(height: 24.dp, alignment: .bottomLeading)
                case .header:
                    TableLine(rank: "#", logo: nil, name: "", cols: heads, header: true, form: football ? S.s("sports_last5") : nil, bold: bold)
                case .row(let r):
                    TableLine(rank: r.rank > 0 ? "\(r.rank)" : "", logo: r.team.logo, name: r.team.name, cols: cols.map { SportsHub.tableCell($0, r.stats[$0] ?? "") },
                              focused: isF(.standRow(ri)), fav: fav.contains(SportsHub.teamKey(sport, r.team.id)), zone: hubColour(r.zone),
                              form: football ? (vm.form[r.team.id] ?? "") : nil, bold: bold)
                }
            }
        }
    }
}

/// One standings line, left-aligned: a bar in the place's colour, rank, badge, club, number columns, the last five.
struct TableLine: View {
    let rank: String
    let logo: String?
    let name: String
    let cols: [String]
    var header = false
    var focused = false
    var fav = false
    var zone: Color? = nil
    var form: String? = nil
    var bold: Int = -1
    @Environment(\.theme) private var theme

    var body: some View {
        let colors = theme.colors
        let fg: Color = focused ? colors.onFocus.color : header ? colors.muted.color : fav ? colors.accent.color : .white
        HStack(spacing: 0) {
            Rectangle().fill(zone ?? .clear).frame(width: 4.dp, height: 20.dp)
            Text(rank).font(.inter(12)).foregroundStyle(fg).frame(width: 28.dp, alignment: .trailing).padding(.trailing, 10.dp)
            if !header { HubBadge(url: logo, size: 18.dp) } else { Color.clear.frame(width: 18.dp, height: 1) }
            Text(name).font(.inter(12, fav ? .bold : .regular)).foregroundStyle(fg).lineLimit(1)
                .frame(width: 190.dp, alignment: .leading).padding(.leading, 8.dp)
            ForEach(Array(cols.enumerated()), id: \.offset) { i, c in
                Text(c).font(.inter(12, i == bold ? .bold : .regular)).foregroundStyle(fg).lineLimit(1).frame(width: 40.dp)
            }
            if let form {
                HStack(spacing: 4.dp) {
                    if header { Text(form).font(.inter(12)).foregroundStyle(fg) }
                    else {
                        ForEach(Array(form.enumerated()), id: \.offset) { _, r in
                            let (mark, bg): (String, UInt32) = r == "W" ? ("✓", 0xFF2E7D32) : r == "L" ? ("✕", 0xFFC62828) : ("–", 0xFF757575)
                            Text(mark).font(.inter(10, .bold)).foregroundStyle(.white)
                                .frame(width: 16.dp, height: 16.dp).background(Circle().fill(Color(argb: bg)))
                        }
                    }
                }
                .padding(.leading, 16.dp)
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, 10.dp)
        .frame(height: (header ? 22 : 26).dp)
        .background(RoundedRectangle(cornerRadius: 8.dp, style: .continuous).fill(focused ? Color.white : header ? Color.clear : Color(argb: 0x0DFFFFFF)))
        .appleFocus(focused, radius: 8, lift: .row, tilts: false)
    }
}

/// SportsHub settings: here and (on Android) in Settings › SportsHub.
struct SportsSettingsPage: View {
    @ObservedObject var vm: SportsVM
    let isF: (SportsFocus) -> Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let s = vm.settings
        let on = vm.sportsOn
        VStack(alignment: .leading, spacing: SportsVM.settingGap.dp) {
            row(0, "sports_show_tab", "sports_show_tab_expl", s.sportsTab)
            row(1, "sports_reminders", "sports_reminders_expl", s.sportsReminders)
            row(2, "sports_spoiler_free", "sports_spoiler_free_expl", s.spoilerFree)
            row(3, "sports_preview_fade", "sports_preview_fade_expl", s.sportsPreviewFade)
            row(4, "sports_team_results", "sports_team_results_expl", s.sportsTeamResults)
            row(5, "sports_focus_preview", "sports_focus_preview_expl", s.sportsFocusPreview)
            Text(S.s("sports_sports_title")).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
                .padding(.leading, 4.dp).frame(height: (SportsVM.settingHeadH - SportsVM.settingGap).dp, alignment: .bottomLeading)
            ForEach(Array(HubSport.allCases.enumerated()), id: \.offset) { k, sp in
                let isOn = on.contains(sp.key)
                HubSwitchRow(title: sportName(sp), explanation: S.s("sports_sport_shown_expl"), on: isOn, enabled: !isOn || on.count > 1,
                             focused: isF(.setting(SportsVM.switchRows + k)))
                    .frame(height: SportsVM.settingRowH.dp)
            }
        }
        .offset(y: -vm.settingsScroll.dp)
        .frame(width: 620.dp, height: 424.dp, alignment: .topLeading)
        .clipped()
        .padding(.leading, 24.dp).padding(.top, 104.dp)
    }

    private func row(_ i: Int, _ t: String, _ x: String, _ v: Bool) -> some View {
        HubSwitchRow(title: S.s(t), explanation: S.s(x), on: v, focused: isF(.setting(i))).frame(height: SportsVM.settingRowH.dp)
    }
}
