import Foundation

// Port of player/Badges.kt's resolutionLabel.

/// The resolution badge by picture height only, so widescreen crops count as their source (#91): 1920x800 is FULL HD,
/// 3840x1600 is 4K; 2560x1440 stays FULL HD.
public func resolutionBadge(_ height: Int) -> String {
    height < 720 ? "SD" : height == 720 ? "HD" : height <= 1440 ? "FULL HD" : "4K"
}
