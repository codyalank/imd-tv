import SwiftUI

// The "Apple TV app" feel, as one layer every screen shares:
//  - focus LIFT: the focused tile grows, floats on a soft drop shadow and comes to the front;
//  - PARALLAX TILT: resting a thumb on the Siri Remote's touch surface tilts the focused tile toward it in 3D;
//  - SPECULAR SHEEN: a light glare across the focused tile that slides with the tilt;
//  - SPRINGS: focus moves and screen changes animate with short, slightly bouncy springs, never linear fades;
//  - GLASS: panels (menus, rails, overlays, info boxes) are real blur material with a hairline edge.
// The colours, sizes and layouts stay the Android fork's; this only changes how things move and what panels are made of.

enum AppleFX {
    /// Focus moves: quick, a touch of overshoot (UIKit's focus engine is ~0.3 s with light damping).
    static let focus = Animation.spring(response: 0.30, dampingFraction: 0.72)
    /// The tilt following the thumb: tight, no wobble.
    static let tilt = Animation.interactiveSpring(response: 0.18, dampingFraction: 0.86)
    /// Pages and panels coming and going.
    static let page = Animation.spring(response: 0.38, dampingFraction: 0.88)

    /// How much a focused tile grows. Posters/cards lift more than rows (tvOS: ~1.1 posters, ~1.05 list rows).
    enum Lift: Double { case row = 1.035, tile = 1.08, poster = 1.10 }
    /// Max tilt in degrees and parallax shift in dp at full deflection.
    static let maxTilt = 7.0
    static let maxShift = 4.0
}

/// Where the thumb rests on the touch surface, -1…1 on each axis (0 = centre / no touch). Fed by KeySurface's pan.
@MainActor
final class Tilt: ObservableObject {
    static let shared = Tilt()
    @Published private(set) var x = 0.0
    @Published private(set) var y = 0.0

    func set(_ nx: Double, _ ny: Double) {
        let cx = max(-1, min(1, nx)), cy = max(-1, min(1, ny))
        guard abs(cx - x) > 0.01 || abs(cy - y) > 0.01 else { return }
        withAnimation(AppleFX.tilt) { x = cx; y = cy }
    }

    /// Finger lifted, or focus moved: settle back flat.
    func release() {
        guard x != 0 || y != 0 else { return }
        withAnimation(AppleFX.focus) { x = 0; y = 0 }
    }
}

/// The tvOS focus effect for model-state focus (this app draws focus itself; there is no SwiftUI focus engine).
struct AppleFocus: ViewModifier {
    let focused: Bool
    var radius: Double = 8
    var lift: AppleFX.Lift = .tile
    /// Rows in a dense list only lift and shine; tilting a 900 dp wide row looks wrong.
    var tilts = true
    @ObservedObject private var tilt = Tilt.shared

    func body(content: Content) -> some View {
        let tx = focused && tilts ? tilt.x : 0, ty = focused && tilts ? tilt.y : 0
        let shape = RoundedRectangle(cornerRadius: radius.dp, style: .continuous)
        // The spring is scoped to the effect only (scale, tilt, sheen, shadow). A plain `.animation(value: focused)`
        // also animated this view's layout moves, so a poster swam while its row jumped (bad up/down in the catalogue).
        content
            .animation(AppleFX.focus) { v in
                v.overlay {
                    // Specular sheen: a soft diagonal glare that sits top-left and slides against the tilt.
                    LinearGradient(stops: [.init(color: .white.opacity(0.0), location: 0),
                                           .init(color: .white.opacity(focused ? 0.20 : 0), location: 0.42 - tx * 0.18),
                                           .init(color: .white.opacity(0.0), location: 0.80 - ty * 0.12)],
                                   startPoint: UnitPoint(x: 0.1 - tx * 0.3, y: 0 - ty * 0.3),
                                   endPoint: UnitPoint(x: 0.9 - tx * 0.3, y: 1 - ty * 0.3))
                        .blendMode(.plusLighter)
                        .clipShape(shape)
                        .allowsHitTesting(false)
                }
                .rotation3DEffect(.degrees(ty * -AppleFX.maxTilt), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
                .rotation3DEffect(.degrees(tx * AppleFX.maxTilt), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .offset(x: (tx * AppleFX.maxShift).dp, y: (ty * AppleFX.maxShift).dp)
                .scaleEffect(focused ? lift.rawValue : 1)
                .shadow(color: .black.opacity(focused ? 0.42 : 0), radius: (focused ? 16 : 0).dp, x: 0, y: (focused ? 11 : 0).dp)
            }
            .zIndex(focused ? 1 : 0)
    }
}

/// Real glass for panels: blur material tinted with the theme colour, a hairline light edge, a faint top highlight.
struct GlassPanel: ViewModifier {
    var radius: Double = 12
    /// The theme's panel colour laid over the blur, so each theme keeps its tint (alpha comes from the colour).
    var tint: Color = Color(argb: 0x8C101A3A)

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius.dp, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(tint)
                    shape.fill(LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center))
                }
            }
            .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .clipShape(shape)
            .shadow(color: .black.opacity(0.35), radius: 24.dp, y: 12.dp)
    }
}

extension View {
    /// tvOS focus lift + tilt + sheen. `radius` should match the view's own corner radius (dp).
    func appleFocus(_ focused: Bool, radius: Double = 8, lift: AppleFX.Lift = .tile, tilts: Bool = true) -> some View {
        modifier(AppleFocus(focused: focused, radius: radius, lift: lift, tilts: tilts))
    }

    /// Blur-material panel (menus, rails, overlays).
    func glassPanel(radius: Double = 12, tint: Color = Color(argb: 0x8C101A3A)) -> some View {
        modifier(GlassPanel(radius: radius, tint: tint))
    }

    /// Pages and panels arriving: a short fade + settle from 98 %, like tvOS presenting a view.
    func applePage() -> some View {
        transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.98)),
                               removal: .opacity))
    }
}
