import SwiftUI
import IMDKit

/// The app's frame (MainActivity.setContent): theme, screens, menus over everything, and the one key surface.
struct RootView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @EnvironmentObject var live: LiveModel
    @ObservedObject var menus = Menus.shared
    @Environment(\.scenePhase) private var phase
    /// A Top Shelf card's link that came before start-up finished (#67).
    @State private var pendingLink: URL?
    @State private var started = false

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

    private var tabs: [Tab] { visibleTabs(sportsOn: app.settings.sportsTab, houseOn: app.houseOn, vodOn: app.settings.vodTabs, followerOnly: app.isFollowerOnly) }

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
        .playerBridge() // live pause minutes, match frame rate (1.1.0 port, player)
        .onAppear { start() }
        // SportsHub › Game reminders (#96): only while the app is open (tvOS has no background work).
        .task(id: app.settings.sportsReminders) { await SportsVM.shared.watchReminders(app, live, state) }
        // The guide preview belongs to Live (and Sports has its own): any other tab stops it, as on Android, where
        // leaving the guide releases its player.
        .onChange(of: state.tab) { _, t in
            if t != .LIVE && t != .SPORTS { MediaPlayer.shared.stop() }
        }
        // Top Shelf (#67): its snapshot when the app leaves the foreground, and its cards' links.
        .onChange(of: phase) { _, p in if p != .active && started { TopShelfWriter.publish(app: app, live: live) } }
        .onOpenURL { url in if started { openLink(url) } else { pendingLink = url } }
        // Show Movies & Series tabs switched off (here or by a sync) while one is open: back to Live (#95).
        .onChange(of: app.settings.vodTabs) { _, on in if !on && (state.tab == .MOVIES || state.tab == .SERIES) { state.selectTab(.LIVE) } }
    }

    @ViewBuilder private var screen: some View {
        switch state.top {
        case .loading: Color.clear
        case .setup: SetupScreen()
        case .followerSetup: FollowerSetupScreen()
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
        defer { started = true; if let u = pendingLink { pendingLink = nil; openLink(u) } }
        Menus.shared.close()
        // A catch-up programme picked in the guide opens with the movie controls (pause, seek).
        live.openCatchUp = { [state] title in state.playFullScreen(title, live: false) }
        // Follower-only routing (feat/tvos):
        //  - Zero local playlists is follower-by-necessity. With a saved room → straight to House; without → the
        //    two-field "Relay URL + Room name" screen (no Add-playlist gate).
        //  - An explicit `-follower_only YES` launch arg (persisted in HousePrefs.followerOnly) always wins even
        //    with playlists stored: straight to House, the other tabs stay hidden.
        //  - `-provision` adds its playlist before start() runs, so this never ambushes a provisioned box.
        if app.providers.isEmpty {
            state.stack = HousePrefs().roomName != nil ? [.live] : [.followerSetup]
            if HousePrefs().roomName != nil { state.selectTab(.HOUSE) }
            return
        }
        if HousePrefs().followerOnly {
            state.stack = [.live]; state.selectTab(.HOUSE); return
        }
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

    /// A Top Shelf card (AppViewModel.homeCard): the last channel full screen, whatever Last channel on start says; or a
    /// movie's / series' page, Back landing on its tab.
    private func openLink(_ url: URL) {
        guard let t = TopShelfTarget(url: url), !app.providers.isEmpty else { return }
        Menus.shared.close()
        state.menuFocused = false
        switch t {
        case .live:
            if case .player(_, true) = state.top { return } // already on it (Last channel on start)
            guard let ch = live.lastChannel() else { state.selectTab(.LIVE); return }
            state.tab = .LIVE
            state.stack = [.live]
            live.startOn(ch)
            state.playFullScreen(ch.name, live: true)
        case let .title(provider, kind, remoteId):
            guard app.providers.contains(where: { $0.id == provider }) else { return }
            MediaPlayer.shared.stop()
            let vm = VodModel.shared
            vm.attach(app)
            if vm.vodProviderId != provider { vm.vodProviderId = provider; vm.catalogueChanged() }
            vm.setKind(kind)
            state.selectTab(kind == .movie ? .MOVIES : .SERIES)
            let item = vm.title(VodRef(provider: provider, kind: kind, remoteId: remoteId, name: "", poster: nil))
            state.push(.detail(VodRef(provider: provider, kind: kind, remoteId: remoteId, name: item.name, poster: item.poster)))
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
