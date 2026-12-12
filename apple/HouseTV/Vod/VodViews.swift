import SwiftUI
import IMDKit

// Shared pieces of the Movies/Series screens (VodScreens.kt): poster, backdrop, hero, buttons, chips.

/// The focused catalogue tile: the poster at its normal size with a plot/meta panel beside it. Trailing tiles in the
/// same row shift right by its extra width. The panel fades in once `detail` arrives so it doesn't flash empty text.
struct VodPosterExpanded: View {
    let item: VodTitle
    let detail: VodDetail?
    var height: Double = 165
    var progress: Double? = nil
    static let panelWidth: Double = 290
    static let gap: Double = 12
    /// The whole expanded card's width: poster (w + 6 padding) + gap + panel.
    static func totalWidth(height: Double) -> Double { height * 2 / 3 + 6 + gap + panelWidth }
    @EnvironmentObject var app: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: Self.gap.dp) {
            VodPoster(item: item, focused: true, height: height, progress: progress)
            info.frame(width: Self.panelWidth.dp, height: (height + 6).dp, alignment: .topLeading)
        }
        .frame(width: Self.totalWidth(height: height).dp, height: (height + 6).dp, alignment: .leading)
    }

    @ViewBuilder private var info: some View {
        let scale = app.settings.vodTitleSize.scale
        let plot = detail?.plot.flatMap { $0.isEmpty ? nil : $0 }
        VStack(alignment: .leading, spacing: 0) {
            Text(item.name).font(.inter(18 * scale, .heavy)).foregroundStyle(.white).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            VodMeta(item: item, detail: detail)
            if let plot {
                Text(plot).font(.inter(12 * scale)).lineSpacing(2.dp).foregroundStyle(Color(argb: 0xFFD6D6D6))
                    .lineLimit(height >= 140 ? 7 : 3).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8.dp)
            }
        }
        .padding(.leading, 4.dp)
        .animation(.easeOut(duration: 0.22), value: plot ?? "")
    }
}

/// A poster card; `item` nil = a placeholder while its row loads. `progress` 0–1 draws a watched-so-far bar.
struct VodPoster: View {
    let item: VodTitle?
    var focused = false
    var height: Double = 165
    var progress: Double? = nil
    var caption = false
    @EnvironmentObject var app: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        let w = height * 2 / 3
        let scale = app.settings.vodTitleSize.scale
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                theme.colors.vodCard.color
                if let item {
                    Text(item.name).font(.inter(11 * scale, .bold)).foregroundStyle(.white).lineLimit(3).padding(7.dp)
                    if item.poster != nil {
                        RemoteImage(url: item.poster, fill: true) { Color.clear }
                            .frame(width: w.dp, height: height.dp).clipped()
                    }
                    if let progress { ProgressLine(fraction: progress) }
                }
            }
            .frame(width: w.dp, height: height.dp)
            .clipShape(RoundedRectangle(cornerRadius: 6.dp))
            .padding(3.dp)
            .overlay(RoundedRectangle(cornerRadius: 8.dp, style: .continuous).strokeBorder(focused ? Color.white.opacity(0.9) : .clear, lineWidth: 1.5.dp))
            .appleFocus(focused, radius: 8, lift: .poster)
            if caption, let item {
                Text(item.name).font(.inter(12 * scale)).foregroundStyle(.white).lineLimit(2).padding(.leading, 3.dp).padding(.top, 6.dp)
            }
        }
        .frame(width: (w + 6).dp, alignment: .leading)
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// The accent bar along a card's bottom: how far it was watched.
struct ProgressLine: View {
    let fraction: Double
    @Environment(\.theme) private var theme
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(argb: 0x66FFFFFF))
                Rectangle().fill(theme.colors.accent.color).frame(width: g.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 3.dp)
    }
}

/// The focused title's backdrop, top right, faded into the page on its left and bottom.
struct VodBackdrop: View {
    let url: String?
    @Environment(\.theme) private var theme
    var body: some View {
        let bg = theme.colors.vodBg
        ZStack {
            if let url { RemoteImage(url: url, fill: true) { Color.clear }.frame(width: 700.dp, height: 410.dp).clipped() }
            LinearGradient(stops: [.init(color: bg.color, location: 0), .init(color: bg.alpha(0.85).color, location: 0.22),
                                   .init(color: bg.alpha(0.2).color, location: 0.6), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: bg.alpha(0.6).color, location: 0.75),
                                   .init(color: bg.color, location: 1)], startPoint: .top, endPoint: .bottom)
        }
        .frame(width: 700.dp, height: 410.dp)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

/// "%.1f" rating, "2h 5m" duration and the rest of the line under a title.
struct VodMeta: View {
    let item: VodTitle
    let detail: VodDetail?
    var extra: String? = nil
    var resolution: String? = nil
    @Environment(\.theme) private var theme
    var body: some View {
        let c = Color(argb: 0xFFDDDDDD)
        HStack(spacing: 8.dp) {
            if let y = item.year { Text(String(y)).font(.inter(12)).foregroundStyle(c) }
            if let extra { Text(extra).font(.inter(12)).foregroundStyle(c) }
            if let resolution { Badge(text: resolution) }
            if let d = detail?.durationSecs, d > 0 { Text(duration(Int64(d) * 1000)).font(.inter(12)).foregroundStyle(c) }
            if let r = item.rating, r > 0 { Text("★ " + String(format: "%.1f", r)).font(.inter(12)).foregroundStyle(theme.colors.accent.color) }
            if let g = detail?.genre { Text(g.replacingOccurrences(of: ", ", with: " · ")).font(.inter(12)).foregroundStyle(c).lineLimit(1) }
        }
        .padding(.top, 11.dp)
    }
}

struct VodHero: View {
    let item: VodTitle
    let detail: VodDetail?
    var extra: String? = nil
    var titleLines = 2
    var resolution: String? = nil
    @EnvironmentObject var app: AppModel
    var body: some View {
        let scale = app.settings.vodTitleSize.scale
        VStack(alignment: .leading, spacing: 0) {
            Text(item.name).font(.inter(40 * scale, .heavy)).foregroundStyle(.white).lineLimit(titleLines)
                .lineSpacing(2.dp).fixedSize(horizontal: false, vertical: true)
            VodMeta(item: item, detail: detail, extra: extra, resolution: resolution)
            if let plot = detail?.plot {
                Text(plot).font(.inter(12.5)).lineSpacing(3.dp).foregroundStyle(Color(argb: 0xFFD6D6D6)).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 10.dp)
            }
        }
    }
}

/// Detail page button (Btn).
struct VodButton: View {
    let text: String
    let focused: Bool
    var body: some View {
        Text(text).font(.inter(12, .semibold)).foregroundStyle(focused ? .black : .white).lineLimit(1).fixedSize()
            .padding(.horizontal, 16.dp).padding(.vertical, 8.dp)
            .background(RoundedRectangle(cornerRadius: 6.dp, style: .continuous).fill(focused ? Color.white : Color(argb: 0x1FFFFFFF)))
            .appleFocus(focused, radius: 6, lift: .tile)
    }
}

/// Small label over an episode thumbnail.
struct VodChip: View {
    let text: String
    var body: some View {
        Text(text).font(.inter(9, .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5.dp).padding(.vertical, 1.5.dp)
            .background(RoundedRectangle(cornerRadius: 3.dp).fill(Color(argb: 0x99000000)))
            .padding(7.dp)
    }
}

/// Minimal scroll that keeps item `index` (each `item` wide, `gap` apart) inside `visible`, from `current`.
func keepInView(_ current: CGFloat, index: Int, item: CGFloat, gap: CGFloat, visible: CGFloat) -> CGFloat {
    let x = CGFloat(index) * (item + gap)
    if x < current { return x }
    if x + item > current + visible { return x + item - visible }
    return current
}
