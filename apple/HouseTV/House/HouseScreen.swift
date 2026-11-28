import SwiftUI

/// House (House Channel room) — the tvOS port of the HC player lands here.
struct HouseScreen: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        ZStack { Color.black; Text("House").font(.inter(20)).foregroundStyle(.white) }
            .onKeys { e in if e.key == .back && e.isDown { state.back(); return true }; return false }
    }
}
