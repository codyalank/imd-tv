import SwiftUI
import IMDKit

/// The Settings groups (ui/settings/SettingsScreen.kt SettingsGroup), minus what tvOS can't do, plus House TV's House.
enum SettingsGroup: String, CaseIterable {
    case PLAYLISTS, MEDIA_SERVERS, CHANNELS, EPG, VOD, PLAYBACK, APPEARANCE, BEHAVIOUR, HOUSE, SPORTS, BACKUP, ABOUT
    var label: String {
        switch self {
        case .PLAYLISTS: S.s("set_b_group_playlists"); case .MEDIA_SERVERS: S.s("set_b_group_media_servers")
        case .CHANNELS: S.s("set_b_group_channels"); case .EPG: S.s("set_b_group_epg"); case .VOD: S.s("set_b_group_vod")
        case .PLAYBACK: S.s("set_b_group_playback"); case .APPEARANCE: S.s("set_b_group_appearance")
        case .BEHAVIOUR: S.s("set_b_group_behaviour"); case .HOUSE: "House"; case .SPORTS: S.s("live_tab_sports")
        case .BACKUP: S.s("set_b_group_backup"); case .ABOUT: S.s("set_b_group_about")
        }
    }
}

/// A page inside a group (the Android screen's page / playlist / server / sourcesOpen / syncOpen states).
enum SettingsPage: Hashable {
    enum Sub: Hashable {
        case appearanceApp, appearanceLive, appearanceVod, dateTime, parental, subtitles, channels
        // Channels & categories (ui/settings/ChannelSettings.kt ChannelPage).
        case channelLogos, channelCleanup, manageChannels, manageCategory(String), mergeOptions, mergePlaylists
        case categories, languages, yourCategories, categoryCleanup, providerCategories, categoryList(Kind)
        /// A category's channel order: one of your categories, or Favourites (nil).
        case channelOrder(String?)
        // 1.1.0 port (setup): Channel logos › Open-source logos.
        case openLogos
    }
    case group(SettingsGroup)
    case playlist(String)
    case server(Provider.SourceType)
    case epgSources
    case epgSourcesOf(String)
    case sync
    case sub(Sub)
    var key: String { "\(self)" }
    var isManageCategory: Bool { if case .sub(.manageCategory) = self { return true }; return false }
}

struct SettingsMove {
    var id: String
    var step: (Int) -> Void
    var drop: () -> Void
    var cancel: () -> Void
}

/// Settings' own state: which group, which pages are open, the cursor on each page, confirmations, the add-server flows.
@MainActor
final class SettingsModel: ObservableObject {
    @Published var group: SettingsGroup = .PLAYLISTS
    @Published var inRows = false
    @Published var stack: [SettingsPage] = [.group(.PLAYLISTS)]
    @Published var focus: [String: String] = [:]
    @Published var lastIndex: [String: Int] = [:]
    /// The first row shown, per page.
    @Published var scroll: [String: Int] = [:]
    /// Rows waiting for a second OK ("Press OK again to delete").
    @Published var confirm: Set<String> = []
    @Published var notice: String?
    /// Rows that show something under them (a QR code, the follower's master list).
    @Published var open: Set<String> = []
    @Published var chosenMaster: FoundSyncBox?
    @Published var setupHint: SyncRole?
    /// A row picked up to move (hold OK, or OK on a channel order page): Up/Down step it, OK drops, Back cancels.
    @Published var move: SettingsMove?
    /// Manage channels › Select channels: the category in select mode and the ticked channels.
    @Published var selecting: String?
    @Published var ticked: Set<String> = []
    /// A merged channel's first OK, waiting to see if a second comes (Manage channels' double OK views its channels).
    var tap: (id: String, task: Task<Void, Never>)?
    var flows: [Provider.SourceType: ServerAddFlow] = [:]
    let epgPhone = PhoneFormHost()
    private var started = false

    var page: SettingsPage { stack.last ?? .group(group) }

    func start(_ route: String?) {
        guard !started else { return }
        started = true
        if let r = route, let g = SettingsGroup(rawValue: r.uppercased()) { group = g; stack = [.group(g)]; inRows = true }
    }

    func flow(_ t: Provider.SourceType, _ app: AppModel) -> ServerAddFlow {
        if let f = flows[t] { return f }
        let f = ServerAddFlow(t, app: app)
        f.onChange = { [weak self] in self?.objectWillChange.send() }
        flows[t] = f
        return f
    }

    func say(_ s: String) {
        notice = s
        Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if notice == s { notice = nil } }
    }

    func push(_ p: SettingsPage) { confirm = []; move = nil; stack.append(p) }

    /// Leaves the page on top; false on a group's own page.
    func pop() -> Bool {
        guard stack.count > 1 else { return false }
        let gone = stack.removeLast()
        leave(gone)
        return true
    }

    func leave(_ p: SettingsPage) {
        confirm = []
        move = nil; selecting = nil; ticked = []
        switch p {
        case .server(let t): if let f = flows[t], !(f.step.map { if case .adding = $0 { return true }; return false } ?? false) { f.cancel() }
        case .epgSourcesOf: epgPhone.stop(); open.remove("epg.phone")
        default: break
        }
        open = open.filter { !$0.hasPrefix("about.") }
    }

    func selectGroup(_ g: SettingsGroup) {
        guard g != group else { return }
        for p in stack.reversed() { leave(p) }
        group = g
        stack = [.group(g)]
        open = []; chosenMaster = nil; setupHint = nil
    }
}

struct SettingsScreen: View {
    @EnvironmentObject var app: AppModel
    var body: some View { SettingsContent(guide: app.guide, sync: app.boxSync) }
}

private struct SettingsContent: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @ObservedObject var guide: AppGuide
    @ObservedObject var sync: AppSync
    @StateObject private var m = SettingsModel()
    @Environment(\.theme) private var theme

    private var route: String? { if case .settings(let g) = state.top { return g }; return nil }

    var body: some View {
        let b = SettingsBuilder(app: app, m: m, state: state, live: live, guide: guide, sync: sync)
        let page = m.page
        let rows = b.rows(page)
        let fi = focusIndex(rows, page)
        let focusedId = fi.map { rows[$0].id }
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            HStack(alignment: .top, spacing: 32.dp) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 4.dp) {
                            Text(S.s("set_b_settings")).font(.inter(26, .semibold)).foregroundStyle(.white).padding(.bottom, 16.dp)
                            ForEach(SettingsGroup.allCases, id: \.self) { g in
                                let f = !m.inRows && g == m.group
                                Text(g.label).font(.inter(15))
                                    .foregroundStyle(f ? Color.black : g == m.group ? .white : theme.colors.muted.color)
                                    .padding(.horizontal, 14.dp).padding(.vertical, 9.dp)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 8.dp, style: .continuous).fill(f ? Color.white : g == m.group ? Color(argb: 0x1FFFFFFF) : .clear))
                                    .appleFocus(f, radius: 8, lift: .row, tilts: false)
                                    .id(g)
                            }
                        }
                    }
                    .frame(width: 260.dp)
                    .frame(maxHeight: .infinity)
                    .onAppear { proxy.scrollTo(m.group, anchor: .center) }
                    .onChange(of: m.group) { _, g in withAnimation { proxy.scrollTo(g, anchor: .center) } }
                }
                // No focus engine, so no ScrollView: the page shows from row `first`, kept so the cursor stays in view.
                let first = firstShown(rows, fi, page)
                VStack(alignment: .leading, spacing: 6.dp) {
                    // The header stays put — the row window scrolls under it, the title does not scroll away.
                    if case .group = page, sync.state.role == .FOLLOWER, let master = sync.state.master {
                        Text(S.s("set_b_following", master.name)).font(.inter(14)).foregroundStyle(theme.colors.muted.color)
                    }
                    Text(b.title(page)).font(.inter(20)).foregroundStyle(.white).padding(.top, 6.dp).padding(.bottom, 18.dp)
                    ForEach(rows[first..<min(rows.count, first + 40)]) { r in
                        SettingRowView(row: r, focused: m.inRows && r.id == focusedId)
                    }
                }
                .padding(.trailing, 72.dp)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .clipped()
            }
            .padding(48.dp)
            .frame(width: 960.dp, height: 540.dp, alignment: .topLeading)
            if firstShown(rows, fi, page) == 0 {
                Image("logo").resizable().scaledToFit().frame(width: 64.dp, height: 64.dp)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 24.dp).padding(.trailing, 48.dp)
            }
            if let n = m.notice {
                InfoBar(text: n).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 40.dp)
            }
        }
        .frame(width: 960.dp, height: 540.dp, alignment: .topLeading)
        .onAppear { m.start(route) }
        .onKeys { e in key(e) }
    }

    /// Rough heights (points) of rows, for keeping the cursor on screen (Compose's bringIntoView).
    /// Must be >= actual rendered height — underestimating lets the cursor slip off the bottom.
    private func height(_ r: SRow) -> Double {
        func lines(_ s: String, _ per: Int) -> Double { s.isEmpty ? 0 : Double(s.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + per - 1) / per) }) }
        switch r.kind {
        case .row:
            // Measured on-device: 1-line title + 1-line expl renders ≈ 130 pts; 2-line title variants ≈ 165 pts.
            // The visible padding is bigger than 12.dp*2 suggests (shape + focus lift effects), so keep a generous base.
            let titleLines = max(1, min(2, lines(r.title, 60)))
            let explLines = min(3, lines(r.expl, 85))
            let explBlock = explLines > 0 ? 2 + 24 * explLines : 0
            return 78 + 28 * titleLines + explBlock
        case .note: return 24 * max(1, lines(r.title, 95)) + 16
        case .heading: return 48
        case .qr: return 280
        }
    }

    /// The first row shown: the stored one, moved just enough that the focused row fits in the pane.
    /// The outer frame in RootView fixes SettingsScreen at 1920×1080 points; inside, 48.dp (96 pt) top+bottom padding
    /// leaves ~888 pts for content, minus some slack for safe-area and focus lift.
    private func firstShown(_ rows: [SRow], _ fi: Int?, _ page: SettingsPage) -> Int {
        guard let fi, !rows.isEmpty else { return 0 }
        let avail = 820.0
        var first = min(m.scroll[page.key] ?? 0, fi)
        // Header (~56 pts) + rows from `a` through fi (+ one row of lookahead) + 12 pts of VStack(spacing: 6.dp) between each.
        func used(_ a: Int) -> Double {
            let end = min(fi + 1, rows.count - 1)
            let rowSum = rows[a...end].reduce(0) { $0 + height($1) }
            let gaps = Double(max(0, end - a)) * 12
            return 56 + rowSum + gaps
        }
        while first < fi, used(first) > avail { first += 1 }
        return first
    }

    private func focusIndex(_ rows: [SRow], _ page: SettingsPage) -> Int? {
        let f = rows.indices.filter { rows[$0].focusable }
        guard !f.isEmpty else { return nil }
        if let id = m.focus[page.key], let i = rows.firstIndex(where: { $0.id == id }), rows[i].focusable { return i }
        let k = min(m.lastIndex[page.key] ?? 0, f.count - 1)
        return f[max(0, k)]
    }

    private func move(_ rows: [SRow], _ page: SettingsPage, _ d: Int) {
        let f = rows.indices.filter { rows[$0].focusable }
        guard !f.isEmpty else { return }
        let cur = focusIndex(rows, page).flatMap { f.firstIndex(of: $0) } ?? 0
        let n = min(max(cur + d, 0), f.count - 1)
        m.focus[page.key] = rows[f[n]].id
        m.lastIndex[page.key] = n
        m.scroll[page.key] = firstShown(rows, f[n], page)
        // Up past the top shows the title again.
        if n == 0 { m.scroll[page.key] = 0 }
    }

    /// After a move step: the moved row stays on screen.
    private func keepInView(_ page: SettingsPage) {
        let rows = SettingsBuilder(app: app, m: m, state: state, live: live, guide: guide, sync: sync).rows(page)
        guard let i = rows.firstIndex(where: { $0.id == m.focus[page.key] }) else { return }
        m.scroll[page.key] = firstShown(rows, i, page)
        if let f = rows.indices.filter({ rows[$0].focusable }).firstIndex(of: i) { m.lastIndex[page.key] = f }
    }

    /// Keys: the rows are built again here (the handler outlives the render it was registered in).
    private func key(_ e: KeyEvent) -> Bool {
        let page = m.page
        let rows = SettingsBuilder(app: app, m: m, state: state, live: live, guide: guide, sync: sync).rows(page)
        let groups = SettingsGroup.allCases
        if !m.inRows {
            switch e.key {
            case .up: if e.isDown, let i = groups.firstIndex(of: m.group), i > 0 { m.selectGroup(groups[i - 1]) }
            case .down: if e.isDown, let i = groups.firstIndex(of: m.group), i < groups.count - 1 { m.selectGroup(groups[i + 1]) }
            case .right: if e.isDown { m.inRows = true }
            case .select: if !e.isDown { m.inRows = true }
            case .back: if e.isDown { state.back() }
            case .left: break
            default: return false
            }
            return true
        }
        let fi = focusIndex(rows, page)
        let row = fi.map { rows[$0] }
        if let mv = m.move {
            switch e.key {
            case .up, .down: if e.isDown { mv.step(e.key == .up ? -1 : 1); m.focus[page.key] = mv.id; keepInView(page) }
            case .select: if !e.isDown && e.repeatCount == 0 { m.move = nil; mv.drop() }
            case .back: if e.isDown { m.move = nil; mv.cancel() }
            case .left, .right: break
            default: return false
            }
            return true
        }
        switch e.key {
        case .up: if e.isDown { move(rows, page, -1) }
        case .down: if e.isDown { move(rows, page, 1) }
        case .left:
            if e.isDown { if let s = row?.step { s(-1) } else if e.repeatCount == 0 { m.inRows = false } }
        case .right: if e.isDown, let s = row?.step { s(1) }
        case .select:
            if e.isLongOk, let row, let long = row.longOk { long(); return true }
            if !e.isDown, let row, row.enabled, !row.busy || row.toggle != nil, row.longOk == nil || e.repeatCount == 0 { row.ok?() }
        case .back:
            if e.isDown {
                if m.selecting != nil, page.isManageCategory { m.selecting = nil; m.ticked = []; return true }
                if !m.pop() { m.inRows = false }
            }
        default: return false
        }
        return true
    }
}
