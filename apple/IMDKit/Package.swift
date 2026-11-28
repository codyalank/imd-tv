// swift-tools-version:5.9
import PackageDescription

// IMD TV's non-UI core for the Apple TV app: models, playlist sources, guide, store.
// Ports of app/src/main/java/org/imdtv/iptvtv/data. No UIKit/AVFoundation, so `swift test` runs on the Mac.
let package = Package(
    name: "IMDKit",
    platforms: [.macOS(.v13), .tvOS(.v17), .iOS(.v17)],
    products: [.library(name: "IMDKit", targets: ["IMDKit"])],
    targets: [
        .target(name: "IMDKit", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "IMDKitTests", dependencies: ["IMDKit"], resources: [.copy("Fixtures")]),
    ]
)
