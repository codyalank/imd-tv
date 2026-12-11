import SwiftUI
import IMDKit

/// The app's frame (MainActivity.setContent): theme, screens, menus over everything, and the one key surface.
struct RootView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @ObservedObject var menus = Menus.shared

    private var theme: Theme {
        Theme(id: app.settings.theme, colors: colorsOf(app.settings.theme, app.settings.themeColour, dark: app.settings.themeDark))
    }

    /// One key per page, so changing page swaps the view with the tvOS settle-in.
    private var pageKey: String { String(describing: state.top) }
    /// Pages showing the shared video view (guide preview, player, sports preview) cut instead: during a crossfade two
    /// copies would fight over the one player layer.
    private var animatesPage: Bool {
        switch state.top {
        case .live, .player, .sports, .sportsMatch, .loading: false
        default: true
        }
    }

    private var tabs: [Tab] { visibleTabs(sportsOn: app.settings.sportsTab, houseOn: app.houseOn) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            KeySurface().ignoresSafeArea()
            screen
                .id(pageKey)
                .applePage()
                .frame(width: 960.dp, height: 540.dp)
                .clipped()
                .allowsHitTesting(false)
                .animation(animatesPage ? AppleFX.page : nil, value: pageKey)
            MenuLayer().allowsHitTesting(false).animation(AppleFX.page, value: menus.stack.count)
            if state.exitHint {
                InfoBar(text: S.s("live_exit_hint", "↩")).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 40.dp)
            }
        }
        .ignoresSafeArea()
        .environment(\.theme, theme)
        .onKeys { e in rootKey(e) }
        .onAppear { start() }
        // The guide preview belongs to Live (and Sports has its own): any other tab stops it, as on Android, where
        // leaving the guide releases its player.
        .onChange(of: state.tab) { _, t in
            if t != .LIVE && t != .SPORTS { MediaPlayer.shared.stop() }
        }
    }

    @ViewBuilder private var screen: some View {
        switch state.top {
        case .loading: Color.clear
        case .setup: SetupScreen()
        case .settings: SettingsScreen()
        case .live: LiveGuideScreen(vm: live, nav: AnyView(nav), onFullScreen: fullScreen)
        case .player(let title, let isLive): PlayerScreen(title: title, vm: isLive ? live : nil)
        case .house: HouseScreen()
        case .search: SearchScreen(nav: AnyView(nav))
        case .sports: SportsScreen(nav: AnyView(nav))
        case .sportsMatch(let id): SportsMatchScreen(id: id)
        case .vod: VodHomeScreen(nav: AnyView(nav))
        case .detail(let ref): VodDetailScreen(ref: ref).id(ref)
        default: PlaceholderScreen(nav: AnyView(nav))
        }
    }

    private var nav: some View {
        TopNav(tabs: tabs, selected: state.tab, focusedTab: state.menuFocused ? tabs[min(state.menuIndex, tabs.count - 1)] : nil,
               showClock: app.settings.showDateTime, showDate: app.settings.showDate,
               playlist: app.settings.playlistInGuide && state.tab == .LIVE ? app.current?.name : nil)
    }

    private func fullScreen(_ ch: LiveChannel) {
        live.preview(ch)
        live.watched(ch)
        state.playFullScreen(ch.name, live: true)
    }

    private func start() {
        Menus.shared.close()
        // A catch-up programme picked in the guide opens with the movie controls (pause, seek).
        live.openCatchUp = { [state] title in state.playFullScreen(title, live: false) }
        if app.providers.isEmpty { state.stack = [.setup(editId: nil)]; return }
        if let name = UserDefaults.standard.string(forKey: "testprovider"), let p = app.providers.first(where: { $0.name == name }) { app.select(p) }
        live.reload()
        if let ch = live.devTestPlay() { state.stack = [.live]; state.playFullScreen(ch.name, live: true); return }
        // Dev: `-resync <playlist name>` updates that playlist now (Settings › Playlist › Update now).
        if let n = UserDefaults.standard.string(forKey: "resync"), let p = app.providers.first(where: { $0.name == n }) {
            Task { await app.sync(p); live.reload() }
        }
        Task { await app.syncStale(); live.reload() }
        // House TV: open straight into House when its settings say so (Android AppViewModel openOnStart); it wins
        // over starting on the last channel.
        if app.houseOn && HousePrefs().openOnStart { state.stack = [.live]; state.selectTab(.HOUSE); return }
        if app.settings.lastChannelOnStart, let ch = live.lastChannel() {
            state.stack = [.live]
            live.startOn(ch)
            state.playFullScreen(ch.name, live: true)
        } else {
            state.stack = [.live]
        }
    }

    /// Keys nobody above took: the menu bar and Back (MainActivity's BackHandler).
    private func rootKey(_ e: KeyEvent) -> Bool {
        if state.menuFocused {
            switch e.key {
            case .left: if e.isDown { state.menuIndex = max(0, state.menuIndex - 1) }; return true
            case .right: if e.isDown { state.menuIndex = min(tabs.count - 1, state.menuIndex + 1) }; return true
            case .down: if e.isDown { state.menuFocused = false }; return true
            case .select:
                if !e.isDown {
                    let t = tabs[min(state.menuIndex, tabs.count - 1)]
                    state.selectTab(t)
                    state.menuFocused = t == .LIVE ? false : state.menuFocused
                }
                return true
            case .up: return true
            default: break
            }
        }
        if e.key == .back && e.isDown {
            if state.back() { return true }
            switch rootBack(state.top, menuFocused: state.menuFocused, hintShowing: state.exitHint, confirmExit: app.settings.confirmExit) {
            case .focusMenu: state.menuFocused = true; state.menuIndex = tabs.firstIndex(of: state.tab) ?? 0; return true
            case .showHint:
                state.exitHint = true
                Task { try? await Task.sleep(nanoseconds: 3_000_000_000); state.exitHint = false }
                return true
            case .exit:
                MediaPlayer.shared.stop()
                return false // to the system: Home
            }
        }
        return false
    }
}

struct PlaceholderScreen: View {
    let nav: AnyView
    @EnvironmentObject var state: AppState
    var body: some View {
        ZStack(alignment: .topLeading) {
            ThemeBackground()
            nav.padding(.leading, 24.dp).padding(.top, 22.dp)
            Text("\(state.tab.label) — coming next").font(.inter(16)).foregroundStyle(.white).padding(.leading, 24.dp).padding(.top, 100.dp)
        }
    }
}
