import SwiftUI
import IMDKit

// Port of ui/Common.kt: the top nav, clock and info bar, plus small shared pieces.

/// 13:05, or 1.05pm with the 12-hour clock.
var use24Hour = true

func clockTime(_ ms: Int64) -> String {
    let d = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = use24Hour ? "HH:mm" : "h.mma"
    return f.string(from: d).lowercased()
}

/// "Fri 13/11".
func dayDate(_ ms: Int64) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_GB"); f.dateFormat = "EEE d/M"
    return f.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
}

func duration(_ ms: Int64) -> String { let m = ms / 60_000; return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m" }

func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// The main menu's entries: SportsHub unless hidden in its settings, House unless switched off.
/// `followerOnly` hides everything but House and Settings: the box is a pure House Channel mirror with no local
/// playlists to drive the other tabs (feat/tvos: follower-only mode).
func visibleTabs(sportsOn: Bool, houseOn: Bool, vodOn: Bool = true, followerOnly: Bool = false) -> [Tab] {
    // vodOn: Movies & Series › Show Movies & Series tabs (#95).
    if followerOnly { return Tab.allCases.filter { $0 == .HOUSE || $0 == .SETTINGS } }
    return Tab.allCases.filter { ($0 != .SPORTS || sportsOn) && ($0 != .HOUSE || houseOn) && (vodOn || ($0 != .MOVIES && $0 != .SERIES)) }
}

/// The tab bar (TopNav). Focus is virtual: `focusedTab` is the tab under the cursor while the menu has focus.
struct TopNav: View {
    let tabs: [Tab]
    let selected: Tab
    let focusedTab: Tab?
    var showClock = true
    var showDate = false
    /// #106: the guide's playlist, beside the clock (Appearance › Live TV › Playlist name in the guide).
    var playlist: String? = nil
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4.dp) {
            ForEach(tabs) { t in
                let f = t == focusedTab
                let fg: Color = f ? .black : t == selected ? .white : theme.colors.muted.color
                HStack(spacing: 0) {
                    Image(t.icon).renderingMode(.template).resizable().scaledToFit().frame(width: 14.dp, height: 14.dp)
                    Text("  " + t.label).font(.inter(12, .medium))
                }
                .foregroundStyle(fg)
                .padding(.horizontal, 13.dp).padding(.vertical, 5.dp)
                .background(RoundedRectangle(cornerRadius: 15.dp, style: .continuous).fill(f ? Color.white : t == selected ? Color(argb: 0x1FFFFFFF) : .clear))
                .appleFocus(f, radius: 15, lift: .tile)
            }
            // A long name shortens instead of pushing the clock off.
            if let playlist { Text(playlist).font(.inter(12, .medium)).foregroundStyle(theme.colors.muted.color).lineLimit(1).truncationMode(.tail).padding(.leading, 14.dp) }
            if showClock || showDate { NavClock(showClock: showClock, showDate: showDate).padding(.leading, 14.dp).fixedSize() }
        }
    }
}

struct NavClock: View {
    let showClock: Bool
    let showDate: Bool
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let ms = Int64(ctx.date.timeIntervalSince1970 * 1000)
            Text([showClock ? clockTime(ms) : nil, showDate ? dayDate(ms) : nil].compactMap { $0 }.joined(separator: " "))
                .font(.inter(12, .medium)).foregroundStyle(.white)
        }
    }
}

/// The small bottom information bar ("Press ↩ to exit application").
struct InfoBar: View {
    let text: String
    var body: some View {
        Text(text).font(.inter(14)).foregroundStyle(.white)
            .padding(.horizontal, 20.dp).padding(.vertical, 9.dp)
            .glassPanel(radius: 20, tint: Color(argb: 0x991A1C24))
    }
}

struct Spinner: View {
    var size: CGFloat = 20.dp
    var color: Color = .white
    @State private var spin = false
    var body: some View {
        Circle().trim(from: 0.1, to: 0.85)
            .stroke(color, style: StrokeStyle(lineWidth: max(2, size / 10), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

/// Images from the network, kept in memory and in URLCache (channel logos, posters).
@MainActor
final class ImageLoader: ObservableObject {
    static let cache = NSCache<NSString, UIImage>()
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 256 << 20)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()
    @Published var image: UIImage?
    @Published var failed = false
    private var url: String?

    func load(_ s: String?) {
        guard s != url else { return }
        url = s; image = nil; failed = false
        guard let s, let u = URL(string: s), u.scheme?.hasPrefix("http") == true else { failed = s != nil; return }
        if let img = Self.cache.object(forKey: s as NSString) { image = img; return }
        Task {
            do {
                let (d, r) = try await Self.session.data(from: u)
                guard (r as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true, let img = UIImage(data: d) else {
                    if self.url == s { self.failed = true }; return
                }
                Self.cache.setObject(img, forKey: s as NSString)
                if self.url == s { self.image = img }
            } catch { if self.url == s { self.failed = true } }
        }
    }
}

struct RemoteImage<Fallback: View>: View {
    let url: String?
    var fill = false
    @ViewBuilder var fallback: () -> Fallback
    @StateObject private var loader = ImageLoader()
    var body: some View {
        Group {
            if let img = loader.image {
                Image(uiImage: img).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else { fallback() }
        }
        .onAppear { loader.load(url) }
        .onChange(of: url) { _, u in loader.load(u) }
    }
}

/// A channel's logo, or its name's initials when it has none (ui/ChannelLogo.kt).
struct ChannelLogo: View {
    let url: String?
    let name: String
    var fontSize: Double = 14
    var body: some View {
        RemoteImage(url: url) {
            Text(initials(name)).font(.inter(fontSize, .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
        }
    }
    func initials(_ s: String) -> String {
        let words = s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(3)
        return words.compactMap(\.first).map(String.init).joined().uppercased()
    }
}

/// Catch-up mark (GuideGrid.CatchUpClock).
struct CatchUpClock: View {
    var color: Color = .white
    var body: some View {
        Canvas { ctx, size in
            let r = min(size.width, size.height) / 2, w = 1.3.dp
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            ctx.stroke(Path(ellipseIn: CGRect(x: w / 2, y: w / 2, width: r * 2 - w, height: r * 2 - w)), with: .color(color), lineWidth: w)
            var p = Path(); p.move(to: c); p.addLine(to: CGPoint(x: c.x, y: c.y - r * 0.6)); p.move(to: c); p.addLine(to: CGPoint(x: c.x + r * 0.45, y: c.y))
            ctx.stroke(p, with: .color(color), lineWidth: w)
        }
        .frame(width: 11.dp, height: 11.dp)
    }
}

/// A small outlined badge ("HD", "50 FPS").
struct Badge: View {
    let text: String
    var body: some View {
        Text(text).font(.inter(10, .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 4.dp).padding(.vertical, 1.dp)
            .overlay(RoundedRectangle(cornerRadius: 3.dp).stroke(Color(argb: 0xB3FFFFFF), lineWidth: 1.dp))
    }
}
