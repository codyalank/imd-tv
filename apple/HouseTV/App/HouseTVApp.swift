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

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .environmentObject(state)
                .environmentObject(live)
                .preferredColorScheme(.dark)
        }
    }
}
