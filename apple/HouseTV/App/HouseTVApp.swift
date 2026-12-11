import SwiftUI

/// House TV for Apple TV: IMD TV's playlists and guide, plus the House tab.
/// SwiftUI's App lifecycle is scene-based, which tvOS 27 requires (it traps apps that aren't).
@main
struct HouseTVApp: App {
    @StateObject private var app: AppModel
    @StateObject private var state = AppState()
    @StateObject private var live: LiveModel

    init() {
        let a = AppModel()
        _app = StateObject(wrappedValue: a)
        let l = LiveModel(app: a, user: a.user)
        l.guide = a.guide
        a.guide.onChange = { [weak l] in l?.objectWillChange.send(); if a.guide.updating == false { l?.reloadProgrammes() } }
        _live = StateObject(wrappedValue: l)
    }

    @Environment(\.scenePhase) private var phase
    @State private var guideCheck: Task<Void, Never>?

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(state)
                .environmentObject(live)
                .preferredColorScheme(.dark)
        }
        // #84: back on screen (after standby too), an overdue guide is fetched; 15 s gives Wi-Fi and DNS time after a wake.
        // While on screen, an hourly check stands in for Android's periodic refresh.
        .onChange(of: phase) { _, p in
            guideCheck?.cancel()
            guard p == .active else { return }
            guideCheck = Task { @MainActor [app] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if Task.isCancelled { return }
                await app.refreshGuides(.overdue)
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_600_000_000_000)
                    if Task.isCancelled { return }
                    await app.refreshGuides(.due)
                }
            }
        }
    }
}
