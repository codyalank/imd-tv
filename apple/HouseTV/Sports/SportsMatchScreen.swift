import SwiftUI
import IMDKit

/// The match page (MatchScreen.kt): Where to watch along the top (OK plays the channel full screen); then the teams
/// panel (badges, score, recent form), each team's lineup on a pitch (or the stats) with its subs, and the events panel.
/// F1, golf and UFC: the session's classification (RaceUi.kt RacePanel).
struct SportsMatchScreen: View {
    let id: String
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @ObservedObject var vm = SportsVM.shared
    @Environment(\.theme) private var theme
    @State private var eventsView = 0.0
    @State private var eventsContent = 0.0

    var body: some View {
        let colors = theme.colors
        let game = vm.game(id: id)
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            if let game {
                // Spoiler-free (#90): no scores, stats, events or form.
                let spoilerFree = app.settings.spoilerFree
                let m = vm.hub.match.flatMap { $0.value.game?.id == nil || $0.value.game?.id == id ? $0 : nil }
                    .map { f in spoilerFree ? HubFetched(value: f.value.spoilerFree(), updatedAt: f.updatedAt, stale: f.stale) : f }
                if m == nil && !vm.hub.matchFailed {
                    Spinner(size: 24.dp, color: colors.muted.color).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let m {
                    content(m, m.value.game ?? vm.sf(game))
                } else {
                    unavailable
                }
            } else { unavailable }
        }
        .frame(width: 960.dp, height: 540.dp, alignment: .topLeading)
        .onKeys(active: !state.menuFocused) { e in handle(e) }
        .onAppear {
            vm.attach(app, live, state)
            // The SportsHub preview doesn't play behind the match page.
            if vm.matchWatch.isEmpty { vm.matchFocus = .events }
            MediaPlayer.shared.stop()
        }
        .task(id: id) { if let g = vm.game(id: id) { await vm.hub.pollMatch(g) } }
        .task(id: "w" + id) {
            guard let g = vm.game(id: id), vm.matchWatch.isEmpty else { return }
            await vm.loadMatchWatch(g)
            // Nothing else on the page takes focus: start on the first channel.
            if !vm.matchWatch.isEmpty, vm.matchFocus == .events, vm.eventsScroll == 0 { vm.matchFocus = .watch(0, 0) }
        }
        .onPreferenceChange(EventsViewH.self) { eventsView = $0 }
        .onPreferenceChange(EventsContentH.self) { eventsContent = $0 }
    }

    private var unavailable: some View {
        Text(S.s("sports_unavailable")).font(.inter(14)).foregroundStyle(theme.colors.muted.color).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func isF(_ f: SportsFocus) -> Bool { !state.menuFocused && vm.matchFocus == f }

    private var watchRows: [[OnTv]] {
        let w = vm.matchWatch
        let split = w.count < 3 ? w.count : (w.count + 1) / 2
        return [Array(w.prefix(split)), Array(w.dropFirst(split))].filter { !$0.isEmpty }
    }

    private func content(_ f: HubFetched<HubMatch>, _ g: HubGame) -> some View {
        let m = f.value
        let stale = f.stale ? f.updatedAt : nil
        return VStack(alignment: .leading, spacing: 8.dp) {
            if !vm.matchWatch.isEmpty { watchRow }
            if g.race != nil {
                RacePanel(g: g, teams: vm.hub.driverTeams, favs: vm.hub.prefs.teams, staleSince: stale, scroll: vm.eventsScroll, focused: isF(.events))
                    .frame(maxHeight: .infinity)
                    .task { await vm.hub.loadDriverTeams() }
            } else {
                let sheets = m.teams.isEmpty ? [Sheet(g.home), Sheet(g.away)] : m.teams.prefix(2).map(Sheet.init)
                let kits = SportsHub.kitColours(g.home, g.away)
                let football = g.league.sport == .football
                HStack(spacing: 8.dp) {
                    TeamsPanel(g: g, teams: sheets, staleSince: stale).frame(width: 190.dp).frame(maxHeight: .infinity)
                    VStack(spacing: 8.dp) {
                        ForEach(Array(sheets.enumerated()), id: \.offset) { i, t in
                            let kit = t.side.id == g.away.id ? kits.away : kits.home
                            TeamCard(t: t, g: g, stats: m.stats, home: i == 0, kit: kit, side: football ? 118 : 190).frame(maxHeight: .infinity)
                        }
                    }
                    if football {
                        EventsPanel(events: m.events, kit: { tid in hubColour(tid == g.away.id ? kits.away : kits.home) },
                                    scroll: vm.eventsScroll, focused: isF(.events))
                            .frame(width: 170.dp).frame(maxHeight: .infinity)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        // TV-safe margins, as the rest of the app.
        .padding(.leading, 24.dp).padding(.trailing, 24.dp).padding(.top, 20.dp).padding(.bottom, 14.dp)
        .frame(width: 960.dp, height: 540.dp, alignment: .topLeading)
    }

    /// Where to watch: two rows that scroll sideways together, best first along the top row.
    private var watchRow: some View {
        let rows = watchRows
        let first = vm.watchFirst
        let more = rows.contains { $0.count > first + visibleCols(rows, first) }
        return HStack(spacing: 0) {
            Image("ic_tab_live").renderingMode(.template).resizable().scaledToFit().frame(width: 18.dp, height: 18.dp)
                .foregroundStyle(theme.colors.muted.color).padding(.trailing, 10.dp)
            VStack(alignment: .leading, spacing: 6.dp) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, line in
                    HStack(spacing: 6.dp) {
                        ForEach(Array(line.enumerated()).dropFirst(first), id: \.offset) { i, tv in WatchCard(tv: tv, focused: isF(.watch(r, i))) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).clipped()
            if more {
                Text("▸").font(.inter(16)).foregroundStyle(.white).padding(.horizontal, 8.dp)
                    .background(RoundedRectangle(cornerRadius: 8.dp).fill(Color(argb: 0x33FFFFFF))).padding(.leading, 6.dp)
            }
        }
    }

    /// A channel button's width, near enough (13 sp medium text, its padding, the live dot or start time).
    private static func cardWidth(_ tv: OnTv) -> Double {
        let live = tv.liveAt(nowMs())
        return Double(tv.ch.name.count) * 7.2 + 28 + (live ? 13 : 40) + 6
    }

    private func visibleCols(_ rows: [[OnTv]], _ first: Int) -> Int {
        let room = 912 - 28 - 30.0
        return rows.map { line -> Int in
            var w = 0.0, n = 0
            for tv in line.dropFirst(first) { w += Self.cardWidth(tv); if w > room { break }; n += 1 }
            return n
        }.min() ?? 0
    }

    // MARK: keys

    private func handle(_ e: KeyEvent) -> Bool {
        guard e.key != .back else { return false }
        let rows = watchRows
        let scrollMax = max(0, eventsContent - eventsView)
        switch vm.matchFocus {
        case .watch(let r, let i):
            guard let line = rows[hub: r], let tv = line[hub: i] else { vm.matchFocus = .events; return true }
            if e.key == .select { if !e.isDown && e.repeatCount == 0 { vm.watchFull(tv.ch) }; return true }
            guard e.isDown else { return true }
            switch e.key {
            case .left: if i > 0 { focusWatch(r, i - 1) }
            case .right: if i < line.count - 1 { focusWatch(r, i + 1) }
            case .up: if r > 0 { focusWatch(r - 1, min(i, rows[r - 1].count - 1)) }
            case .down:
                if r + 1 < rows.count { focusWatch(r + 1, min(i, rows[r + 1].count - 1)) }
                else if scrollMax > 0 || hasEvents { vm.matchFocus = .events }
            default: return false
            }
            return true
        case .events:
            guard e.isDown else { return e.key == .select || [.up, .down, .left, .right].contains(e.key) }
            switch e.key {
            case .down: if vm.eventsScroll < scrollMax { vm.eventsScroll = min(scrollMax, vm.eventsScroll + 60) }
            case .up:
                // Up/Down scroll; Up at the top hands focus back to the channels.
                if vm.eventsScroll > 0 { vm.eventsScroll = max(0, vm.eventsScroll - 60) }
                else if !rows.isEmpty { focusWatch(rows.count - 1, min(vm.watchFirst, rows[rows.count - 1].count - 1)) }
            case .left, .right, .select: break
            default: return false
            }
            return true
        default:
            vm.matchFocus = .events
            return true
        }
    }

    private var hasEvents: Bool {
        guard let m = vm.hub.match?.value else { return false }
        return !m.events.isEmpty || (m.game?.race?.order.isEmpty == false)
    }

    private func focusWatch(_ r: Int, _ i: Int) {
        vm.matchFocus = .watch(r, i)
        let rows = watchRows
        if i < vm.watchFirst { vm.watchFirst = i; return }
        while vm.watchFirst < i && i >= vm.watchFirst + max(1, visibleCols([rows[r]], vm.watchFirst)) { vm.watchFirst += 1 }
    }
}

/// A team's sheet; before ESPN has lineups, just the side.
struct Sheet {
    var side: HubSide, formation: String?, starters: [HubPlayer], subs: [HubPlayer], form: [HubFormGame]
    init(_ t: HubTeamSheet) { side = t.side; formation = t.formation; starters = t.starters; subs = t.subs; form = t.form }
    init(_ s: HubSide) { side = s; formation = nil; starters = []; subs = []; form = [] }
}

/// Where to watch: the channel's name, a red dot when it's on now, else its start time; OK plays it full screen.
struct WatchCard: View {
    let tv: OnTv
    let focused: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let now = tv.liveAt(nowMs())
        HStack(spacing: 0) {
            if now { Circle().fill(Color(argb: 0xFFFF3B3B)).frame(width: 7.dp, height: 7.dp).padding(.trailing, 6.dp) }
            Text(tv.ch.name + (now ? "" : "  " + clockTime(tv.p.start))).font(.inter(13, .medium)).lineLimit(1)
                .foregroundStyle(focused ? theme.colors.onFocus.color : .white).fixedSize()
        }
        .padding(.horizontal, 14.dp).padding(.vertical, 6.dp)
        .background(RoundedRectangle(cornerRadius: 15.dp, style: .continuous).fill(focused ? Color.white : theme.colors.cell.color))
        .appleFocus(focused, radius: 15, lift: .tile)
    }
}

/// Left panel: competition badge and the game's state at the top, then each team (badge, name, score, recent form).
struct TeamsPanel: View {
    let g: HubGame
    let teams: [Sheet]
    let staleSince: Int64?
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                HubBadge(url: g.leagueLogo, size: 44.dp)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(g.state == .pre ? startLine(g) : g.detail).font(.inter(13, .bold))
                        .foregroundStyle(g.state == .in ? colors.accent.color : colors.muted.color).lineLimit(1)
                    if let s = staleSince { Text(S.s("sports_updated", clockTime(s))).font(.inter(10)).foregroundStyle(colors.muted.color) }
                }
            }
            .padding(.bottom, 10.dp)
            ForEach(Array(teams.enumerated()), id: \.offset) { _, t in
                let side = t.side.id == g.away.id ? g.away : g.home
                // Two innings ("356 & 307/5d") leave no room beside the name: the score goes under it (#70).
                let below = side.shortScore.contains("&")
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        HubBadge(url: t.side.logo, size: 32.dp)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(t.side.name).font(.inter(15, .bold)).foregroundStyle(.white).lineLimit(2)
                            if below && g.state != .pre { score(side, below: true, alignment: .leading) }
                        }
                        .padding(.leading, 8.dp).frame(maxWidth: .infinity, alignment: .leading)
                        if g.state != .pre && !below { score(side, below: false, alignment: .trailing).padding(.leading, 6.dp) }
                    }
                    if !t.form.isEmpty {
                        Text(S.s("sports_recent_form")).font(.inter(11)).foregroundStyle(colors.muted.color).padding(.top, 6.dp).padding(.bottom, 3.dp)
                    }
                    ForEach(Array(t.form.prefix(5).enumerated()), id: \.offset) { _, f in
                        HStack(spacing: 0) {
                            Text(f.result).font(.inter(10, .bold)).foregroundStyle(.white).frame(width: 18.dp)
                                .background(RoundedRectangle(cornerRadius: 4.dp).fill(Color(argb: f.result == "W" ? 0xFF2E7D32 : f.result == "L" ? 0xFFC62828 : 0xFF757575)))
                            Text("\(f.score)  \(f.atVs) \(f.opponent)").font(.inter(11)).foregroundStyle(.white).lineLimit(1).padding(.leading, 6.dp)
                        }
                        .padding(.vertical, 1.dp)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(12.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .hubPanel()
    }

    /// The score, and a cricket score's overs in small print under it (#70).
    private func score(_ side: HubSide, below: Bool, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(side.shortScore).font(.inter(below ? 18 : 22, .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            if !side.overs.isEmpty { Text(side.overs).font(.inter(10)).foregroundStyle(theme.colors.muted.color).lineLimit(1) }
        }
    }
}

/// A team's card: the lineup on a pitch (football), else the stats; the subs on the right.
struct TeamCard: View {
    let t: Sheet
    let g: HubGame
    let stats: [HubStatLine]
    let home: Bool
    let kit: String?
    let side: Double
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        let football = g.league.sport == .football
        // Before kick-off only (bcb1fd5): "about an hour before", then "due any minute".
        let soon: String? = football && g.state == .pre ? (nowMs() < SportsHub.lineupsAt(g) ? "sports_lineup_soon" : "sports_lineups_due") : nil
        HStack(spacing: 0) {
            ZStack {
                if football && !t.starters.isEmpty {
                    let accent = hubColour(kit) ?? colors.accent.color
                    let light = kit.map { hubLuminance($0) > 0.6 } ?? false
                    PitchView(lines: SportsHub.lineup(t.formation, t.starters), formation: t.formation, accent: accent, light: light)
                } else if !stats.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        StatBars(stats: stats, home: home).frame(maxHeight: .infinity, alignment: .top)
                        if let soon { Text(S.s(soon)).font(.inter(11)).foregroundStyle(colors.muted.color) }
                    }
                } else {
                    Text(S.s(soon ?? "sports_no_stats")).font(.inter(12)).foregroundStyle(colors.muted.color)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, 12.dp)
            VStack(alignment: .leading, spacing: 0) {
                if !t.subs.isEmpty {
                    Text(S.s("sports_subs")).font(.inter(11, .bold)).foregroundStyle(colors.muted.color).padding(.bottom, 2.dp)
                    ForEach(Array(t.subs.prefix(10).enumerated()), id: \.offset) { _, p in
                        Text((p.subbedIn ? "↑ " : "") + "\(p.jersey)  \(p.name)").font(.inter(10)).lineLimit(1)
                            .foregroundStyle(p.subbedIn ? colors.accent.color : .white)
                    }
                }
            }
            .frame(width: side.dp, alignment: .topLeading).frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(12.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hubPanel()
    }
}

/// Sky style: the team attacks to the right, keeper on the left; each player a number tag + name.
struct PitchView: View {
    let lines: [[HubPlayer]]
    let formation: String?
    let accent: Color
    let light: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { ctx, size in
                let stripe = size.width / 10
                for i in 0..<10 {
                    ctx.fill(Path(CGRect(x: CGFloat(i) * stripe, y: 0, width: stripe + 1, height: size.height)),
                             with: .color(Color(argb: i % 2 == 0 ? 0xFF1B5E20 : 0xFF226B27)))
                }
                let line = GraphicsContext.Shading.color(Color(argb: 0x8CFFFFFF))
                let w = 1.dp, m = 4.dp
                ctx.stroke(Path(roundedRect: CGRect(x: m, y: m, width: size.width - 2 * m, height: size.height - 2 * m), cornerRadius: 2), with: line, lineWidth: w)
                var mid = Path(); mid.move(to: CGPoint(x: size.width / 2, y: m)); mid.addLine(to: CGPoint(x: size.width / 2, y: size.height - m))
                ctx.stroke(mid, with: line, lineWidth: w)
                let r = size.height * 0.16
                ctx.stroke(Path(ellipseIn: CGRect(x: size.width / 2 - r, y: size.height / 2 - r, width: 2 * r, height: 2 * r)), with: line, lineWidth: w)
                let bw = size.width * 0.13, bh = size.height * 0.56
                ctx.stroke(Path(CGRect(x: m, y: (size.height - bh) / 2, width: bw, height: bh)), with: line, lineWidth: w)
                ctx.stroke(Path(CGRect(x: size.width - m - bw, y: (size.height - bh) / 2, width: bw, height: bh)), with: line, lineWidth: w)
            }
            PitchLayout(sizes: lines.map(\.count)) {
                ForEach(Array(lines.joined().enumerated()), id: \.offset) { _, p in PlayerTag(p: p, accent: accent, light: light) }
            }
            if let formation {
                Text(formation).font(.inter(10)).foregroundStyle(Color(argb: 0xCCFFFFFF)).padding(6.dp)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12.dp))
    }
}

/// Each tag centred on its spot: column = line, row = place in the line (the team's left at the top), kept inside.
struct PitchLayout: Layout {
    let sizes: [Int]
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var k = 0
        for (li, n) in sizes.enumerated() {
            let x = b.width * (CGFloat(li) + 0.5) / CGFloat(sizes.count)
            for pi in 0..<n where k < subviews.count {
                let s = subviews[k].sizeThatFits(.unspecified)
                let y = b.height * (CGFloat(pi) + 0.5) / CGFloat(n)
                let px = min(max(x - s.width / 2, 0), max(0, b.width - s.width))
                let py = min(max(y - s.height / 2, 0), max(0, b.height - s.height))
                subviews[k].place(at: CGPoint(x: b.minX + px, y: b.minY + py), proposal: .unspecified)
                k += 1
            }
        }
    }
}

struct PlayerTag: View {
    let p: HubPlayer
    let accent: Color
    let light: Bool
    var body: some View {
        let name = p.name.range(of: ". ").map { String(p.name[$0.upperBound...]) } ?? p.name
        HStack(spacing: 0) {
            // The team's colour behind the number; a light colour (white kits) gets dark digits.
            Text(p.jersey).font(.inter(9, .bold)).foregroundStyle(light ? Color(argb: 0xFF14213D) : .white)
                .frame(width: 18.dp).padding(.vertical, 1.dp).background(accent)
            Text((p.subbedOut ? "↓ " : "") + name).font(.inter(9, .medium)).foregroundStyle(Color(argb: 0xFF14213D)).lineLimit(1)
                .padding(.horizontal, 4.dp)
        }
        .fixedSize()
        .background(Color(argb: 0xF2FFFFFF))
        .clipShape(RoundedRectangle(cornerRadius: 3.dp))
    }
}

/// A few box-score lines as two-sided bars, this team's side highlighted.
struct StatBars: View {
    let stats: [HubStatLine]
    let home: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        VStack(spacing: 3.dp) {
            ForEach(Array(stats.prefix(7).enumerated()), id: \.offset) { _, s in
                let a = max(0, Double(s.home) ?? 0), b = max(0, Double(s.away) ?? 0) // goal difference can be negative
                let share = a + b > 0 ? a / (a + b) : 0.5
                HStack(spacing: 0) {
                    Text(s.home).font(.inter(11)).foregroundStyle(home ? .white : colors.muted.color).frame(width: 44.dp, alignment: .leading)
                    VStack(spacing: 0) {
                        Text(s.label).font(.inter(10)).foregroundStyle(colors.muted.color).lineLimit(1)
                        GeometryReader { geo in
                            HStack(spacing: 0) {
                                Rectangle().fill(home ? colors.accent.color : Color(argb: 0x55FFFFFF)).frame(width: geo.size.width * share)
                                Rectangle().fill(home ? Color(argb: 0x55FFFFFF) : colors.accent.color)
                            }
                        }
                        .frame(height: 4.dp).clipShape(RoundedRectangle(cornerRadius: 2.dp))
                    }
                    Text(s.away).font(.inter(11)).foregroundStyle(home ? colors.muted.color : .white).frame(width: 44.dp, alignment: .trailing)
                }
            }
        }
    }
}

struct EventsViewH: PreferenceKey { static let defaultValue = 0.0; static func reduce(value: inout Double, nextValue: () -> Double) { value = max(value, nextValue()) } }
struct EventsContentH: PreferenceKey { static let defaultValue = 0.0; static func reduce(value: inout Double, nextValue: () -> Double) { value = max(value, nextValue()) } }

/// A scrolled column that reports its viewport and content heights (dp), with a scroll bar when it's longer than the view.
struct ScrolledColumn<Content: View>: View {
    let scroll: Double
    @ViewBuilder var content: () -> Content
    @State private var view = 0.0
    @State private var full = 0.0
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                content()
                    .padding(.trailing, 8.dp)
                    .frame(width: geo.size.width, alignment: .topLeading)
                    .background(GeometryReader { c in
                        Color.clear.preference(key: EventsContentH.self, value: c.size.height / 2)
                            .onAppear { full = c.size.height / 2 }.onChange(of: c.size.height) { _, h in full = h / 2 }
                    })
                    .offset(y: -scroll.dp)
                if full > view && view > 0 {
                    let thumb = view * view / full
                    let maxS = full - view
                    ZStack(alignment: .top) {
                        RoundedRectangle(cornerRadius: 1.5.dp).fill(Color(argb: 0x22FFFFFF))
                        RoundedRectangle(cornerRadius: 1.5.dp).fill(Color(argb: 0x99FFFFFF)).frame(height: thumb.dp)
                            .offset(y: ((view - thumb) * min(1, scroll / maxS)).dp)
                    }
                    .frame(width: 3.dp, height: view.dp)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            .preference(key: EventsViewH.self, value: geo.size.height / 2)
            .onAppear { view = geo.size.height / 2 }
            .onChange(of: geo.size.height) { _, h in view = h / 2 }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4.dp))
    }
}

/// Goals, cards, subs and the half markers, newest at the top; each line has its team's kit colour down the side.
struct EventsPanel: View {
    let events: [HubKeyEvent]
    let kit: (String?) -> Color?
    let scroll: Double
    let focused: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        VStack(alignment: .leading, spacing: 0) {
            Text(S.s("sports_events")).font(.inter(12, .bold)).foregroundStyle(.white).padding(.bottom, 6.dp)
            if events.isEmpty { Text(S.s("sports_events_soon")).font(.inter(11)).foregroundStyle(colors.muted.color) }
            ScrolledColumn(scroll: scroll) {
                VStack(alignment: .leading, spacing: 4.dp) {
                    ForEach(Array(events.enumerated()), id: \.offset) { _, e in EventLine(e: e, kit: kit(e.teamId)) }
                }
            }
        }
        .padding(10.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .hubPanel()
        .overlay(RoundedRectangle(cornerRadius: 20.dp).stroke(focused ? Color.white : .clear, lineWidth: 2.dp))
    }
}

struct EventLine: View {
    let e: HubKeyEvent
    let kit: Color?
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        let marker: String? = switch e.kind {
        case .kickoff: S.s("sports_ev_kickoff"); case .halftime: S.s("sports_ev_halftime")
        case .secondHalf: S.s("sports_ev_second_half"); case .fulltime: S.s("sports_ev_fulltime")
        default: nil
        }
        HStack(spacing: 0) {
            Rectangle().fill(marker == nil ? kit ?? colors.accent.color : .clear).frame(width: 3.dp).frame(maxHeight: .infinity)
            Text(e.minute).font(.inter(10, .bold)).foregroundStyle(colors.muted.color).lineLimit(1).frame(width: 42.dp, alignment: .leading).padding(.leading, 5.dp)
            if let marker {
                Text(marker).font(.inter(10)).foregroundStyle(colors.muted.color).lineLimit(1)
            } else {
                switch e.kind {
                case .goal: Text("⚽").font(.inter(10))
                case .yellow, .red: RoundedRectangle(cornerRadius: 1.dp).fill(Color(argb: e.kind == .red ? 0xFFE53935 : 0xFFFDD835)).frame(width: 7.dp, height: 10.dp)
                default: Text("⇄").font(.inter(10)).foregroundStyle(colors.accent.color)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(e.who.first ?? "").font(.inter(10)).foregroundStyle(.white).lineLimit(2)
                    // A substitution's second name is the player going off.
                    if e.kind == .sub, e.who.count > 1 { Text("↓ " + e.who[1]).font(.inter(9)).foregroundStyle(colors.muted.color).lineLimit(1) }
                }
                .padding(.leading, 5.dp)
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The match page for a session: the Grand Prix on the left, the classification (each driver's team, followed ones in the accent).
struct RacePanel: View {
    let g: HubGame
    let teams: [HubDriverTeam]
    let favs: Set<String>
    let staleSince: Int64?
    let scroll: Double
    let focused: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let colors = theme.colors
        let r = g.race!
        let mine = SportsHub.followedF1Teams(favs)
        HStack(spacing: 8.dp) {
            VStack(alignment: .leading, spacing: 4.dp) {
                HubBadge(url: g.leagueLogo, size: 44.dp)
                Text(r.gp).font(.inter(17, .bold)).foregroundStyle(.white).padding(.top, 6.dp)
                Text(sessionName(r)).font(.inter(14)).foregroundStyle(.white)
                Text(g.state == .pre ? startLine(g) : g.detail).font(.inter(13, .bold))
                    .foregroundStyle(g.state == .in ? colors.accent.color : colors.muted.color)
                if let s = staleSince { Text(S.s("sports_updated", clockTime(s))).font(.inter(10)).foregroundStyle(colors.muted.color) }
                Spacer(minLength: 0)
            }
            .padding(12.dp)
            .frame(width: 240.dp, alignment: .topLeading).frame(maxHeight: .infinity, alignment: .top)
            .hubPanel()
            ScrolledColumn(scroll: scroll) {
                VStack(alignment: .leading, spacing: 2.dp) {
                    if r.order.isEmpty || g.state == .pre {
                        Text(S.s("sports_f1_no_results")).font(.inter(12)).foregroundStyle(colors.muted.color)
                    } else {
                        ForEach(Array(r.order.enumerated()), id: \.offset) { i, d in
                            let team = g.league.sport == .f1 ? SportsHub.driverTeam(d, teams) : nil
                            let fav = team.map { t in mine.contains { SportsHub.sameTeam($0, t.team) } } ?? false
                            let fg: Color = fav ? colors.accent.color : .white
                            HStack(spacing: 0) {
                                Text("\(i + 1)").font(.inter(12, .bold)).foregroundStyle(fg).frame(width: 28.dp, alignment: .leading)
                                HubBadge(url: d.flag, size: 16.dp)
                                Text(d.name).font(.inter(12, fav ? .bold : .regular)).foregroundStyle(fg).lineLimit(1).padding(.leading, 8.dp)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(team?.team ?? d.score ?? "").font(.inter(11)).foregroundStyle(team == nil ? .white : colors.muted.color).lineLimit(1)
                                Spacer().frame(width: 4.dp)
                            }
                            .padding(.horizontal, 10.dp).padding(.vertical, 4.dp)
                            .background(RoundedRectangle(cornerRadius: 8.dp).fill(Color(argb: 0x0DFFFFFF)))
                        }
                    }
                }
            }
            .padding(12.dp)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .hubPanel()
            .overlay(RoundedRectangle(cornerRadius: 20.dp).stroke(focused ? Color.white : .clear, lineWidth: 2.dp))
        }
    }
}
