// swift-tools-version:5.9
import PackageDescription

// Pure House Channel logic shared by the Apple apps: relay protocol, house sync rule,
// Snapcast wire protocol. No UIKit/AVFoundation, so `swift test` runs on the Mac.
let package = Package(
    name: "HouseChannelKit",
    platforms: [.macOS(.v13), .tvOS(.v17), .iOS(.v17)],
    products: [.library(name: "HouseChannelKit", targets: ["HouseChannelKit"])],
    targets: [
        .target(name: "HouseChannelKit"),
        .testTarget(name: "HouseChannelKitTests", dependencies: ["HouseChannelKit"]),
    ]
)
