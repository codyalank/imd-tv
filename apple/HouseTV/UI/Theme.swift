import SwiftUI
import UIKit
import IMDKit

/// One theme's colours (port of ui/theme/Themes.kt). bg = background gradient stops; vod* = Movies/Series screens.
struct ThemeColors {
    var bg: [RGBA]; var panel: RGBA; var cell: RGBA; var cellDim: RGBA; var focus: RGBA; var onFocus: RGBA
    var accent: RGBA; var text: RGBA; var muted: RGBA; var vodBg: RGBA; var vodCard: RGBA
}

/// A colour we can mix (SwiftUI's Color can't be lerped portably).
struct RGBA: Equatable {
    var r, g, b, a: Double
    init(_ argb: UInt32) {
        a = Double((argb >> 24) & 0xFF) / 255; r = Double((argb >> 16) & 0xFF) / 255
        g = Double((argb >> 8) & 0xFF) / 255; b = Double(argb & 0xFF) / 255
    }
    init(r: Double, g: Double, b: Double, a: Double) { self.r = r; self.g = g; self.b = b; self.a = a }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    func alpha(_ x: Double) -> RGBA { RGBA(r: r, g: g, b: b, a: x) }
    static let black = RGBA(0xFF000000), white = RGBA(0xFFFFFFFF)
}

func lerp(_ a: RGBA, _ b: RGBA, _ t: Double) -> RGBA {
    RGBA(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t, a: a.a + (b.a - a.a) * t)
}

/// How far Theme mode › Dark pulls each gradient stop towards black.
let DARK_PULL = 0.75
private let DARK_PULL_DEEPEST = 0.5

func themeStop(_ argb: UInt32, dark: Bool, pull: Double = DARK_PULL) -> RGBA { dark ? lerp(RGBA(argb), .black, pull) : RGBA(argb) }

func colorsOf(_ id: ThemeId, _ colour: ThemeColour = .DEFAULT, dark: Bool = false) -> ThemeColors {
    var base = baseColors(id)
    if colour == .DEFAULT && !dark { return base }
    switch id {
    case .CELESTIAL_GLASS:
        let s = colour.glass.enumerated().map { i, c in themeStop(c, dark: dark, pull: i == 0 ? DARK_PULL_DEEPEST : DARK_PULL) }
        let (d, m, l) = (s[0], s[1], s[2])
        base.bg = [d, m, l]; base.cell = lerp(l, .white, 0.08).alpha(0.55); base.cellDim = l.alpha(0.35)
        base.panel = lerp(d, .black, 0.25).alpha(0.94); base.onFocus = d; base.vodBg = lerp(d, .black, 0.1); base.vodCard = lerp(d, m, 0.35)
    case .LIQUID_GLASS:
        let bg = colour.liquid.map { themeStop($0, dark: dark) }
        base.bg = bg
        if dark { base.vodBg = lerp(bg[0], bg[1], 0.5) }
    default: break
    }
    return base
}

private func baseColors(_ id: ThemeId) -> ThemeColors {
    switch id {
    case .CELESTIAL_GLASS:
        return ThemeColors(bg: [RGBA(0xFF0A1753), RGBA(0xFF1A39A6), RGBA(0xFF3459CA)], panel: RGBA(0xF0071040), cell: RGBA(0x8C3F63CF),
                           cellDim: RGBA(0x59365ABD), focus: RGBA(0xFFEEF3FF), onFocus: RGBA(0xFF0A1753), accent: RGBA(0xFFE5A00D),
                           text: .white, muted: RGBA(0x9EFFFFFF), vodBg: RGBA(0xFF0A1440), vodCard: RGBA(0xFF16245E))
    case .CELESTIAL_PLUS:
        return ThemeColors(bg: [RGBA(0xFF2C64D8), RGBA(0xFF3F7BEA)], panel: RGBA(0xFF1A3696), cell: RGBA(0xFF2550C8), cellDim: RGBA(0xFF2F5BD4),
                           focus: RGBA(0xFFF2C94C), onFocus: RGBA(0xFF0A1A5C), accent: RGBA(0xFFE5A00D), text: .white, muted: RGBA(0xB3FFFFFF),
                           vodBg: RGBA(0xFF173A9E), vodCard: RGBA(0xFF2550C8))
    case .CELESTIAL_RETRO:
        return ThemeColors(bg: [RGBA(0xFFB9D3F2), RGBA(0xFFE6F0FB)], panel: RGBA(0xFF15257A), cell: RGBA(0xFF1F3FBF), cellDim: RGBA(0xFF2546C8),
                           focus: RGBA(0xFFFFCC33), onFocus: RGBA(0xFF15257A), accent: RGBA(0xFFE5A00D), text: .white, muted: RGBA(0xFF8FA6D9),
                           vodBg: RGBA(0xFF15257A), vodCard: RGBA(0xFF1F3FBF))
    case .LIQUID_GLASS:
        return ThemeColors(bg: [RGBA(0xFF0FB5BA), RGBA(0xFF7A3CF0)], panel: RGBA(0x2EFFFFFF), cell: RGBA(0x26FFFFFF), cellDim: RGBA(0x1AFFFFFF),
                           focus: RGBA(0xE6FFFFFF), onFocus: RGBA(0xFF1A1440), accent: RGBA(0xFFFFB347), text: .white, muted: RGBA(0xB3FFFFFF),
                           vodBg: RGBA(0xFF2A2A6A), vodCard: RGBA(0x26FFFFFF))
    case .XCUBE_180:
        return ThemeColors(bg: [RGBA(0xFF2E8B1E), RGBA(0xFF5DBB3A), RGBA(0xFF7BD34A)], panel: RGBA(0xCC1F6A14), cell: RGBA(0x00000000),
                           cellDim: RGBA(0x26FFFFFF), focus: RGBA(0xFFE8F5D8), onFocus: RGBA(0xFF1A3A0E), accent: RGBA(0xFFE9D58A), text: .white,
                           muted: RGBA(0xCCFFFFFF), vodBg: RGBA(0xFF2E8B1E), vodCard: RGBA(0x33FFFFFF))
    case .GAMESTATION:
        return ThemeColors(bg: [RGBA(0xFF0B2A5A), RGBA(0xFF0E5C8C)], panel: RGBA(0xF00B2A5A), cell: RGBA(0x26FFFFFF), cellDim: RGBA(0x14FFFFFF),
                           focus: .white, onFocus: RGBA(0xFF0B2A5A), accent: RGBA(0xFF99D9FF), text: .white, muted: RGBA(0x8CFFFFFF),
                           vodBg: RGBA(0xFF0B2A5A), vodCard: RGBA(0x26FFFFFF))
    }
}

struct Theme { var id: ThemeId; var colors: ThemeColors }

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme(id: .CELESTIAL_GLASS, colors: colorsOf(.CELESTIAL_GLASS)) }
extension EnvironmentValues { var theme: Theme { get { self[ThemeKey.self] } set { self[ThemeKey.self] = newValue } } }

/// Inter, the font Celestial Glass and Liquid Glass use (res/font/inter.ttf, a variable font).
enum Inter {
    static var family: String = {
        guard let url = Bundle.main.url(forResource: "Inter", withExtension: "ttf") else { return "Helvetica Neue" }
        var err: Unmanaged<CFError>?
        if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &err) { NSLog("HouseTV: Inter registration: %@", "\(String(describing: err))") }
        let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        return descs.first.flatMap { CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String } ?? "Inter"
    }()
}

extension Font {
    /// `sp` from the Kotlin code (doubled to points); Compose FontWeight numbers map to SwiftUI weights.
    static func inter(_ sp: Double, _ weight: Font.Weight = .regular) -> Font {
        Font.custom(Inter.family, fixedSize: sp.sp).weight(weight)
    }
}

/// The guide/page background: the theme's diagonal gradient plus the soft light top-right (GuidePreview.backgroundBitmap).
struct ThemeBackground: View {
    @Environment(\.theme) var theme
    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: theme.colors.bg.map(\.color), startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(argb: 0x5978A0FF), .clear], center: UnitPoint(x: 0.85, y: 0.1),
                               startRadius: 0, endRadius: g.size.width * 0.68)
            }
        }
        .ignoresSafeArea()
    }
}
