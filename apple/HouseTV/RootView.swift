import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            LiveView().tabItem { Text("Live") }
            SettingsView().tabItem { Text("Settings") }
        }
    }
}
