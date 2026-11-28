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
        _live = StateObject(wrappedValue: LiveModel(app: a, user: a.user))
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
