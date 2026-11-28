import HouseChannelKit
import SwiftUI
import UIKit

/// What HouseScreen draws over the room's video (Android HouseSession.ui): the controller writes, SwiftUI reads.
@MainActor
final class HouseUi: ObservableObject {
    struct StateBox: Equatable { var title: String; var detail: String; var busy: Bool }
    struct InfoRow: Equatable { var key: String; var value: String }

    /// Never black-screen: whenever video isn't rendering, why (nil = video is up).
    @Published var state: StateBox? = StateBox(title: "Connecting…", detail: "", busy: true)
    /// Channel switch / next-up countdown / command failure, top centre.
    @Published var banner: String?
    @Published var bannerLogo: UIImage?

    @Published var listOpen = false
    @Published var infoOpen = false
    @Published var infoTitle = ""
    @Published var syncErrMs: Double?
    @Published var offsetMs = 0.0
    @Published var infoRows: [InfoRow] = []

    @Published var channelName: String?
    @Published var vod: VodInfo?
    @Published var connected = false
}
