import SwiftUI
import IMDKit

/// Universal search (SearchScreen.kt, the Glass layout): the field at the top with the keyboard opened on arrival, then
/// Channels, Movies and Series rows, and the TV guide's Today and Later rows. Coming back from full screen or detail
/// refocuses that result.
struct SearchScreen: View {
    let nav: AnyView
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @ObservedObject var vm = SearchModel.shared
    @Environment(\.theme) private var theme

    /// The page's content width (960 less 24dp each side).
    static let width = 912.0
    static let gap = 10.0

    private var focusOn: Bool { !state.menuFocused && !Menus.shared.isOpen }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.colors.vodBg.color.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                nav
                field.padding(.top, 18.dp)
                if vm.results == nil {
                    Text(S.s("vod_search_prompt")).font(.inter(15)).foregroundStyle(theme.colors.muted.color).padding(.top, 14.dp)
                } else {
                    resultsColumn
                }
            }
            .padding(.leading, 24.dp).padding(.trailing, 24.dp).padding(.top, 22.dp)
            .frame(width: 960.dp, height: 540.dp, alignment: .topLeading)
        }
        .onKeys(active: !state.menuFocused) { e in handle(e) }
        .onAppear { arrive() }
        .onChange(of: app.revision) { _, _ in if !vm.query.isEmpty { vm.run(app, live) } }
    }

    // MARK: field

    private var field: some View {
        let f = vm.section == -1 && focusOn
        return HStack(spacing: 0) {
            Image("ic_tab_search").renderingMode(.template).resizable().scaledToFit().frame(width: 20.dp, height: 20.dp).foregroundStyle(.white)
            Text(vm.query.isEmpty ? S.s("vod_search_hint") : vm.query).font(.inter(18))
                .foregroundStyle(vm.query.isEmpty ? theme.colors.muted.color : .white).lineLimit(1)
                .padding(.leading, 12.dp)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18.dp).padding(.vertical, 10.dp)
        .frame(width: Self.width.dp)
        .background(RoundedRectangle(cornerRadius: 24.dp).fill(Color(argb: 0x1FFFFFFF)))
        .overlay(RoundedRectangle(cornerRadius: 24.dp).strokeBorder(f ? Color.white : .clear, lineWidth: 2.dp))
    }

    // MARK: results

    private var resultsColumn: some View {
        let r = vm.results ?? .empty
        let g = vm.guide ?? .empty
        let scale = app.settings.titleSize.scale
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14.dp) {
                    Color.clear.frame(height: 0).id("top")
                    resultRow("vod_search_channels", "vod_search_no_channels", r.channels, 0) { i, ch, f in
                        ChannelTile(ch: ch, focused: f, scale: scale, showNumber: app.settings.showChannelNumbers)
                    }
                    resultRow("vod_search_movies", "vod_search_no_movies", r.movies, 1) { i, t, f in VodPoster(item: t, focused: f, caption: true) }
                    resultRow("vod_search_series", "vod_search_no_series", r.series, 2) { i, t, f in VodPoster(item: t, focused: f, caption: true) }
                    // TV guide: what airs today on one row, later days on the next.
                    Text(S.s("set_b_group_epg")).font(.inter(18, .semibold)).foregroundStyle(.white).padding(.top, 6.dp)
                    resultRow("live_today", "vod_search_no_programmes", g.today, 3) { i, h, f in ProgrammeTile(h: h, focused: f, scale: scale) }
                    resultRow("vod_search_later", "vod_search_no_programmes", g.later, 4) { i, h, f in ProgrammeTile(h: h, focused: f, scale: scale) }
                    // Catch-up (#75): programmes that are over, newest first; OK plays them.
                    if let past = vm.past, !past.items.isEmpty {
                        resultRow("live_menu_catchup", "vod_search_no_programmes", past, 5) { i, h, f in ProgrammeTile(h: h, focused: f, scale: scale) }
                    }
                }
                .padding(.top, 14.dp).padding(.bottom, 24.dp)
                .frame(width: Self.width.dp, alignment: .leading)
            }
            .onChange(of: vm.section) { _, s in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(s >= 0 ? "row\(s)" : "top") }
            }
            .onAppear { if vm.section >= 0 { proxy.scrollTo("row\(vm.section)") } }
        }
    }

    /// "Channels  12" or "Channels  50 of 312" over a row of tiles.
    @ViewBuilder
    private func resultRow<T, V: View>(_ title: String, _ none: String, _ s: SearchSection<T>, _ section: Int,
                                       @ViewBuilder tile: @escaping (Int, T, Bool) -> V) -> some View {
        let count = s.total > s.items.count ? S.s("vod_search_count_of", s.items.count, s.total) : "\(s.total)"
        Text(S.s("vod_search_heading", S.s(title), count)).font(.inter(16, .semibold)).foregroundStyle(.white)
        if s.items.isEmpty {
            Text(S.s(none)).font(.inter(13)).foregroundStyle(theme.colors.muted.color)
        } else {
            let col = vm.cols[section] ?? 0
            HStack(alignment: .top, spacing: Self.gap.dp) {
                ForEach(Array(s.items.enumerated()), id: \.offset) { i, item in
                    tile(i, item, focusOn && vm.section == section && i == col)
                }
            }
            .padding(.vertical, 6.dp)
            .offset(x: -(vm.rowScroll[section] ?? 0).dp)
            .frame(width: Self.width.dp, alignment: .leading)
            .mask(Rectangle().padding(.vertical, -20.dp))
            .padding(.vertical, -6.dp)
            .id("row\(section)")
        }
    }

    private func tileWidth(_ s: Int) -> Double {
        switch s { case 0: 168; case 1, 2: 165.0 * 2 / 3 + 6; default: 240 }
    }

    // MARK: arrival

    private func arrive() {
        vm.warm(app, live)
        if let (s, i) = vm.returnTo {
            vm.returnTo = nil
            // Back from a channel full screen: the search screen has no preview, so the picture stops.
            if s == 0 || s >= 3 { MediaPlayer.shared.stop() }
            if vm.count(s) > i { vm.section = s; vm.cols[s] = i; scrollRow(s) } else { vm.section = vm.firstNonEmpty ?? -1 }
            return
        }
        // A fresh visit: focus the field and open the keyboard.
        vm.section = -1
        state.menuFocused = false
        Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if state.top == .search && vm.section == -1 && !state.menuFocused { editQuery() }
        }
    }

    private func editQuery() {
        Task {
            guard let q = await Remote.shared.editText(vm.query, title: S.s("vod_search_hint")) else { return }
            vm.query = q
            vm.dropToResults = !searchWords(q).isEmpty
            vm.run(app, live)
        }
    }

    // MARK: keys

    private func handle(_ e: KeyEvent) -> Bool {
        if e.key == .back { return false }
        if vm.section == -1 { return fieldKey(e) }
        let s = vm.section, n = vm.count(s)
        guard n > 0 else { vm.section = -1; return true }
        let i = min(vm.cols[s] ?? 0, n - 1)
        switch e.key {
        case .left: if e.isDown, i > 0 { vm.cols[s] = i - 1; scrollRow(s) }
        case .right: if e.isDown, i < n - 1 { vm.cols[s] = i + 1; scrollRow(s) }
        case .up:
            guard e.isDown else { return true }
            // Up out of the top results goes to the field.
            if let to = (0..<s).reversed().first(where: { vm.count($0) > 0 }) { moveTo(to, from: s, i) } else { vm.section = -1 }
        case .down:
            guard e.isDown else { return true }
            if let to = (s + 1...5).first(where: { vm.count($0) > 0 }) { moveTo(to, from: s, i) }
        case .select:
            if e.isLongOk { longOk(s, i); return true }
            if !e.isDown && e.repeatCount == 0 { open(s, i) }
        default: return false
        }
        return true
    }

    private func fieldKey(_ e: KeyEvent) -> Bool {
        switch e.key {
        case .up: if e.isDown { state.menuFocused = true }
        case .down:
            // Down from the field: the first tile of the first section with results.
            if e.isDown, let f = vm.firstNonEmpty { vm.section = f; vm.cols[f] = 0; scrollRow(f) }
        case .select: if !e.isDown && e.repeatCount == 0 { editQuery() }
        case .left, .right: break
        default: return false
        }
        return true
    }

    /// Up/Down to another row: the tile nearest under the focused one (Compose's 2D focus search).
    private func moveTo(_ to: Int, from s: Int, _ i: Int) {
        let pitch = tileWidth(s) + Self.gap
        let x = Double(i) * pitch - Double(vm.rowScroll[s] ?? 0) + tileWidth(s) / 2
        let w2 = tileWidth(to), p2 = w2 + Self.gap, sc2 = Double(vm.rowScroll[to] ?? 0)
        let j = Int(((x + sc2 - w2 / 2) / p2).rounded())
        vm.cols[to] = max(0, min(vm.count(to) - 1, j))
        vm.section = to
        scrollRow(to)
    }

    private func scrollRow(_ s: Int) {
        let w = tileWidth(s)
        vm.rowScroll[s] = keepInView(vm.rowScroll[s] ?? 0, index: vm.cols[s] ?? 0, item: CGFloat(w), gap: CGFloat(Self.gap),
                                     visible: CGFloat(Self.width))
    }

    // MARK: actions

    private func open(_ s: Int, _ i: Int) {
        guard let r = vm.results else { return }
        switch s {
        case 0: vm.returnTo = (s, i); watch(r.channels.items[i])
        case 1, 2:
            vm.returnTo = (s, i)
            let vod = VodModel.shared
            vod.attach(app)
            vod.open((s == 1 ? r.movies : r.series).items[i], state: state)
        default:
            guard let h = hit(s, i) else { return }
            // Over: its catch-up. On now: watch it. Later: the programme menu.
            if h.p.stop <= nowMs() { vm.returnTo = (s, i); live.playCatchUp(h.ch, h.p) }
            else if h.p.start > nowMs() { programmeMenu(h) } else { vm.returnTo = (s, i); watch(h.ch) }
        }
    }

    private func hit(_ s: Int, _ i: Int) -> GuideHit? {
        let g = vm.guide ?? .empty
        let list = s == 3 ? g.today.items : s == 5 ? vm.past?.items ?? [] : g.later.items
        return list.indices.contains(i) ? list[i] : nil
    }

    private func watch(_ ch: LiveChannel) {
        live.startOn(ch)
        state.playFullScreen(ch.name, live: true)
    }

    /// Long OK on a channel (or a programme's channel) opens the guide's channel menu.
    private func longOk(_ s: Int, _ i: Int) {
        if s == 0, let ch = vm.results?.channels.items[i] { channelMenu(ch) }
        else if s >= 3, let h = hit(s, i) { channelMenu(h.ch) }
    }

    private func channelMenu(_ ch: LiveChannel) {
        let fav = app.userIsFavourite(ch.id)
        var items: [MenuSpec.Item] = []
        items.append(.init(label: fav ? S.s("live_menu_fav_remove") : S.s("live_menu_fav_add")) { live.toggleFavourite(ch); Menus.shared.close() })
        if app.houseOn { items.append(.init(label: S.s("live_menu_watch_on_house")) { Menus.shared.close(); app.watchOnHouse(ch, vm: live, state: state) }) }
        items.append(.init(label: S.s("live_menu_rename")) {
            Menus.shared.close()
            Task {
                if let t = await Remote.shared.editText(ch.name, title: S.s("live_menu_rename_hint")) { live.rename(ch, t); vm.run(app, live) }
            }
        })
        items.append(.init(label: S.s("live_menu_hide")) { live.hide(ch); Menus.shared.close(); vm.run(app, live) })
        Menus.shared.show(MenuSpec(title: ch.name, items: items))
    }

    private func programmeMenu(_ h: GuideHit) {
        Menus.shared.show(MenuSpec(title: "\(clockTime(h.p.start))  \(h.p.title)", items: [
            .init(label: S.s("live_cancel")) { Menus.shared.close() },
        ]))
    }
}

/// "On now", "21:00" today, else "Sat 22/11 21:00".
func searchHitTime(_ h: GuideHit) -> String {
    let now = nowMs()
    if h.p.start <= now && now < h.p.stop { return S.s("vod_search_on_now") }
    let day = dayDate(h.p.start)
    return (day != dayDate(now) ? day + " " : "") + clockTime(h.p.start)
}

private struct ChannelTile: View {
    let ch: LiveChannel
    let focused: Bool
    let scale: Double
    let showNumber: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        let f = focused
        VStack(alignment: .leading, spacing: 0) {
            ChannelLogo(url: ch.logo, name: ch.name)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(6.dp)
                .frame(width: 152.dp, height: 72.dp)
                .background(theme.colors.vodCard.color)
                .clipShape(RoundedRectangle(cornerRadius: 6.dp))
            Text(ch.name).font(.inter(13 * scale, .medium)).foregroundStyle(f ? Color.black : .white).lineLimit(1).truncationMode(.tail)
                .padding(.top, 6.dp)
            Text(showNumber ? ch.number.map(String.init) ?? " " : " ").font(.inter(11))
                .foregroundStyle(f ? Color(argb: 0xFF555555) : theme.colors.muted.color)
        }
        .padding(8.dp)
        .frame(width: 168.dp, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(f ? Color.white : Color(argb: 0x1FFFFFFF)))
        .appleFocus(f, radius: 10, lift: .tile)
        .overlay(RoundedRectangle(cornerRadius: 10.dp).strokeBorder(f ? Color.white : .clear, lineWidth: 2.dp))
    }
}

/// A guide result: when, the title, the channel, and the episode (number or the description's start).
private struct ProgrammeTile: View {
    let h: GuideHit
    let focused: Bool
    let scale: Double
    @Environment(\.theme) private var theme
    var body: some View {
        let f = focused
        let muted = f ? Color(argb: 0xFF555555) : theme.colors.muted.color
        let episode = h.p.episode ?? h.p.desc?.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        VStack(alignment: .leading, spacing: 0) {
            Text(searchHitTime(h)).font(.inter(12, .semibold)).foregroundStyle(f ? Color.black : theme.colors.accent.color).lineLimit(1)
            // Two lines always (minLines = 2), so every tile is the same height.
            Text(h.p.title + "\n ").font(.inter(14 * scale, .medium)).foregroundStyle(.clear).lineLimit(2)
                .overlay(alignment: .topLeading) {
                    Text(h.p.title).font(.inter(14 * scale, .medium)).foregroundStyle(f ? Color.black : .white).lineLimit(2).truncationMode(.tail)
                }
                .padding(.top, 4.dp)
            Text(h.ch.name).font(.inter(12)).foregroundStyle(muted).lineLimit(1).truncationMode(.tail).padding(.top, 4.dp)
            Text(episode.isEmpty ? " " : episode).font(.inter(11)).foregroundStyle(muted).lineLimit(1).truncationMode(.tail)
        }
        .padding(10.dp)
        .frame(width: 240.dp, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10.dp, style: .continuous).fill(f ? Color.white : Color(argb: 0x1FFFFFFF)))
        .appleFocus(f, radius: 10, lift: .tile)
        .overlay(RoundedRectangle(cornerRadius: 10.dp).strokeBorder(f ? Color.white : .clear, lineWidth: 2.dp))
    }
}
