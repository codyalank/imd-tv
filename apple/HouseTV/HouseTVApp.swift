import SwiftUI

/// House TV for Apple TV: IMD TV's playlists and guide, plus the House tab (phase 3).
/// SwiftUI's App lifecycle is scene-based, which tvOS 27 requires (it traps apps that aren't).
@main
struct HouseTVApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }
}
