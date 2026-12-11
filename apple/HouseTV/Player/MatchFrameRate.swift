import SwiftUI
import AVKit
import IMDKit

/// Playback › Match frame rate (#100). Android picks a display mode itself (bestRate); on Apple TV the app only says
/// what the video is (AVDisplayCriteria: its rate and format) and tvOS picks the mode, and only when the viewer has
/// Settings › Video and Audio › Match Content switched on. Full screen sets it; it stays in the guide's preview after
/// full screen (the next channel is usually the same rate) and goes back on other screens, when playback stops or the
/// switch is off (f7aaf6d).
@MainActor
final class FrameRateMatch {
    static let shared = FrameRateMatch()
    /// What was set, for whom: "url|fps"; nil = the TV's own mode.
    private var applied: String?
    private var task: Task<Void, Never>?

    private var displayManager: AVDisplayManager? {
        let window = MediaPlayer.shared.host.window ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        return window?.avDisplayManager
    }

    func update(top: Screen, on: Bool) {
        let player = MediaPlayer.shared
        let screen: Int = switch top { case .player: 2; case .live: 1; default: 0 }
        guard on, let url = player.playingUrl, screen > 0 else { return release() }
        guard screen == 2 else { return } // the guide keeps what full screen set
        let fps = player.formats.frameRate ?? player.formats.measuredFrameRate
        let key = "\(url)|\(fps.map { String(format: "%.3f", $0) } ?? "?")|\(player.formats.height ?? 0)"
        guard key != applied else { return }
        task?.cancel()
        task = Task { [weak self] in
            guard let c = await player.displayCriteria(), !Task.isCancelled, let self, player.playingUrl == url else { return }
            guard let dm = self.displayManager else { return }
            self.applied = key
            dm.preferredDisplayCriteria = c
            NSLog("HouseTV: match frame rate: %@ fps via %@, TV switching %@", fps.map { String(format: "%.3f", $0) } ?? "stream's own",
                  player.engineName, dm.isDisplayCriteriaMatchingEnabled ? "allowed" : "off in Settings › Video and Audio › Match Content")
        }
    }

    private func release() {
        task?.cancel(); task = nil
        guard applied != nil else { return }
        applied = nil
        displayManager?.preferredDisplayCriteria = nil
        NSLog("HouseTV: match frame rate: handed back to the TV")
    }
}

/// The player's settings and screen hooks, kept out of RootView: Live pause minutes to the player, and Match frame rate
/// following the page, the stream and its measured rate.
struct PlayerBridge: ViewModifier {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var state: AppState
    @ObservedObject var player = MediaPlayer.shared

    private var matchKey: String {
        let f = player.formats
        return "\(state.top)|\(app.settings.matchFrameRate)|\(player.playingUrl ?? "")|\(f.frameRate ?? 0)|\(f.measuredFrameRate ?? 0)|\(f.height ?? 0)"
    }

    func body(content: Content) -> some View {
        content
            .onAppear { player.timeshiftMinutes = app.settings.timeshiftMinutes }
            .onChange(of: app.settings.timeshiftMinutes) { _, m in player.timeshiftMinutes = m }
            .onChange(of: matchKey, initial: true) { _, _ in FrameRateMatch.shared.update(top: state.top, on: app.settings.matchFrameRate) }
    }
}

extension View {
    func playerBridge() -> some View { modifier(PlayerBridge()) }
}
