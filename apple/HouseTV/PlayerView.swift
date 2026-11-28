import SwiftUI
import AVKit
import IMDKit

/// Full-screen AVPlayer. Phase 2 puts this behind a PlaybackEngine with an mpv fallback for raw TS / MKV / DTS.
struct PlayerView: UIViewControllerRepresentable {
    let request: StreamRequest
    let title: String

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        guard let url = URL(string: request.url) else { NSLog("HouseTV: bad stream link"); return vc }
        var opts: [String: Any] = [:]
        if !request.headers.isEmpty { opts["AVURLAssetHTTPHeaderFieldsKey"] = request.headers }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: opts))
        let t = AVMutableMetadataItem()
        t.identifier = .commonIdentifierTitle
        t.value = title as NSString
        t.extendedLanguageTag = "und"
        item.externalMetadata = [t]
        let player = AVPlayer(playerItem: item)
        vc.player = player
        context.coordinator.observe(item)
        player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        vc.player?.pause()
        vc.player = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var obs: NSKeyValueObservation?
        func observe(_ item: AVPlayerItem) {
            obs = item.observe(\.status) { item, _ in
                if item.status == .failed { NSLog("HouseTV: playback failed: %@", "\(item.error.map { "\($0)" } ?? "?")") }
            }
        }
    }
}
