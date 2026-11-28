import SwiftUI

/// The Android layouts are designed on a 960x540 dp canvas (1080p at 2x). tvOS lays out 1920x1080 points, so 1 dp = 2 pt.
/// Every size from the Kotlin code is written as `n.dp` (and font sizes in sp as `n.sp`, the same scale).
extension Double { var dp: CGFloat { CGFloat(self * 2) }; var sp: CGFloat { CGFloat(self * 2) } }
extension Int { var dp: CGFloat { CGFloat(self * 2) }; var sp: CGFloat { CGFloat(self * 2) } }
extension CGFloat { var dp: CGFloat { self * 2 } }

extension Color {
    /// ARGB as in Compose's `Color(0xAARRGGBB)`.
    init(argb: UInt32) {
        self.init(.sRGB, red: Double((argb >> 16) & 0xFF) / 255, green: Double((argb >> 8) & 0xFF) / 255,
                  blue: Double(argb & 0xFF) / 255, opacity: Double((argb >> 24) & 0xFF) / 255)
    }
    func alpha(_ a: Double) -> Color { opacity(a) }
}
