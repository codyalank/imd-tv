import HouseChannelKit
import UIKit

// The Android SportsTicker, built into House Channel on the Apple TV (tvOS can't draw over other
// apps, so it lives in the player). TickerRow = TickerView.java, SportsTicker = TickerService.java.

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
    convenience init(argb: UInt32) {
        self.init(red: CGFloat((argb >> 16) & 0xFF) / 255, green: CGFloat((argb >> 8) & 0xFF) / 255,
                  blue: CGFloat(argb & 0xFF) / 255, alpha: CGFloat((argb >> 24) & 0xFF) / 255)
    }
}

/// Ticker settings, same keys and meanings as the Android app's Prefs.java (no overlay options).
final class TickerPrefs {
    private let d = UserDefaults.standard
    private func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: "ticker.\(k)") as? Bool ?? def }
    private func int(_ k: String, _ def: Int) -> Int { d.object(forKey: "ticker.\(k)") as? Int ?? def }
    private func set(_ k: String, _ v: Any?) { d.set(v, forKey: "ticker.\(k)") }

    /// Scores + lines rows on. Off = house messages only (they still crawl when posted).
    var enabled: Bool { get { bool("enabled", true) } set { set("enabled", newValue) } }
    var leagues: Set<String> {
        get { Set(d.stringArray(forKey: "ticker.leagues") ?? ["nfl", "ncaaf", "nba", "nhl", "mlb"]) }
        set { set("leagues", Array(newValue).sorted()) }
    }
    var favsRaw: String { get { d.string(forKey: "ticker.favs") ?? "" } set { set("favs", newValue) } }
    var favOnly: Bool { get { bool("favOnly", false) } set { set("favOnly", newValue) } }
    var hideFinal: Bool { get { bool("hideFinal", false) } set { set("hideFinal", newValue) } }
    /// Odds row. House default is off (Cody, 2026-11-26); a one-time migration turns it off on
    /// installs that already had it on, after which the Settings toggle is respected.
    var lines: Bool {
        get {
            if !d.bool(forKey: "ticker.migr.linesOff") { set("lines", false); d.set(true, forKey: "ticker.migr.linesOff") }
            return bool("lines", false)
        }
        set { set("lines", newValue) }
    }
    /// 0 Vegas both rows, 1 Vegas lines row only, 2 classic. Defaults match the bar TVs.
    var style: Int { get { int("style", 0) } set { set("style", newValue) } }
    var size: Int { get { int("size", 0) } set { set("size", newValue) } }     // 0 S, 1 M, 2 L
    var speed: Int { get { int("speed", 0) } set { set("speed", newValue) } }   // 0 slow, 1 med, 2 fast
    static let neutral = 0, thanksgiving = 1, christmas = 2
    /// Stored "ticker.theme" (same as Android Prefs.theme): -1/unset = auto, 0 neutral,
    /// 1 Thanksgiving (dancing headless turkey), 2 Christmas (Santa stuck in the chimney, snow, lights).
    var themeSetting: Int { get { int("theme", -1) } set { set("theme", newValue) } }
    /// The theme in effect now.
    var theme: Int { let t = themeSetting; return t >= 0 ? t : Self.autoTheme(Date()) }
    /// Thanksgiving Nov 20 through Thanksgiving Day (4th Thursday), Christmas from the day after through Dec 31.
    static func autoTheme(_ date: Date, calendar cal: Calendar = .current) -> Int {
        let c = cal.dateComponents([.year, .month, .day], from: date)
        if c.month == 12 { return christmas }
        guard c.month == 11, let day = c.day,
              let nov1 = cal.date(from: DateComponents(year: c.year, month: 11, day: 1)) else { return neutral }
        let firstThu = 1 + (5 - cal.component(.weekday, from: nov1) + 7) % 7     // weekday 5 = Thursday
        if day > firstThu + 21 { return christmas }
        return day >= 20 ? thanksgiving : neutral
    }

    var filter: TickerFilter { TickerFilter(favs: TickerFilter.favs(favsRaw), favOnly: favOnly, hideFinal: hideFinal) }
    /// Android sizes are sp on density-2 1080p sticks: 16/20/26 sp = 32/40/52 px; speeds 45/75/120 dp/s.
    var textPt: CGFloat { [32, 40, 52][max(0, min(2, size))] }
    var speedPt: Double { [90, 150, 240][max(0, min(2, speed))] }
}

// MARK: - one row

final class TickerRow: UIView {
    struct Look: Equatable {
        var vegas: Bool, label: String?, topRule: Bool, textPt: CGFloat
        var theme = 0                                     // TickerPrefs.neutral / thanksgiving / christmas
        var turkey: Bool { theme == TickerPrefs.thanksgiving }
        var xmas: Bool { theme == TickerPrefs.christmas }
        var cell: CGFloat { max(3, (textPt / 9).rounded()) }
        var height: CGFloat { let h = (textPt * 2.1).rounded(); return vegas ? (h / cell).rounded(.down) * cell : h }
        var blockW: CGFloat { let w = textPt * 4.2; return vegas ? (w / cell).rounded(.up) * cell : w }
    }

    private(set) var look = Look(vegas: true, label: nil, topRule: true, textPt: 32)
    var speedPt: Double = 90
    /// Fired each time a full copy of the content has crossed (house-message passes).
    var onWrap: (() -> Void)?

    private var segs: [Seg] = []
    private var message = "Loading…"
    private var gapToWidth = false
    private var anchorMono: Double?
    private(set) var passesDone = 0
    private var offset: Double = 0
    private var lastMono: Double = 0
    private var contentW: CGFloat = 0
    private var chunks: [UIImage] = []
    private var renderedFor: (Look, CGFloat)?

    private let panel = UIImageView()
    private let strip = UIView()
    private var copies: [UIView] = []
    private let messageLabel = UILabel()
    private let block = UIImageView()
    private let turkeyV = TurkeyView()
    private let santaV = SantaView()
    private let fxV = XmasFxView()                          // lights + snow over the whole row
    private var blockKey = ""
    private let topRuleV = UIView(), bottomRuleV = UIView()
    private var link: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isUserInteractionEnabled = false
        strip.clipsToBounds = true
        [panel, strip, block, turkeyV, santaV, topRuleV, bottomRuleV, fxV].forEach(addSubview)
        [turkeyV, santaV, fxV].forEach { $0.isOpaque = false; $0.backgroundColor = .clear }
        strip.addSubview(messageLabel)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func setLook(_ l: Look) {
        guard l != look else { return }
        look = l
        renderedFor = nil; blockKey = ""
        setNeedsLayout()
    }

    func setContent(_ s: [Seg], message: String) {
        segs = s; self.message = message
        renderedFor = nil
        setNeedsLayout(); layoutIfNeeded()
        if contentW > 0 { offset = offset.truncatingRemainder(dividingBy: Double(contentW)) }
    }

    /// House message: one copy at a time, crawl pinned to the shared start (TickerCrawl).
    func anchor(atMono start: Double) {
        gapToWidth = true; anchorMono = start; passesDone = 0
        renderedFor = nil; setNeedsLayout(); layoutIfNeeded()
    }

    func clearAnchor() { gapToWidth = false; anchorMono = nil; renderedFor = nil; setNeedsLayout() }

    func restartFromRight() { offset = Double(max(0, bounds.width - look.blockW)); lastMono = 0 }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate(); link = nil
        if window != nil {
            let l = CADisplayLink(target: self, selector: #selector(frame(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height, bw = look.blockW
        guard w > 0, h > 0 else { return }
        if renderedFor == nil || renderedFor!.0 != look || renderedFor!.1 != w { rebuild(width: w, height: h) }
        strip.frame = CGRect(x: bw, y: 0, width: w - bw, height: h)
        block.frame = CGRect(x: 0, y: 0, width: bw, height: h)
        turkeyV.frame = block.frame
        turkeyV.isHidden = !(look.turkey && look.label == nil)
        santaV.frame = block.frame
        santaV.isHidden = !(look.xmas && look.label == nil)
        fxV.frame = bounds
        fxV.lights = look.topRule
        fxV.isHidden = !look.xmas
        let r = max(1, (look.vegas ? 1 : 0))
        topRuleV.frame = CGRect(x: 0, y: 0, width: w, height: look.vegas ? CGFloat(r) : (look.topRule ? max(2, h * 0.05) : 0))
        bottomRuleV.frame = CGRect(x: 0, y: h - 1, width: w, height: look.vegas ? 1 : 0)
        updateBlock()
    }

    private func rebuild(width w: CGFloat, height h: CGFloat) {
        renderedFor = (look, w)
        let visible = w - look.blockW
        // background
        panel.frame = bounds
        if look.vegas {
            panel.image = TickerDraw.dotGrid(CGSize(width: w, height: h), cell: look.cell, gap: .black, dot: UIColor(rgb: 0x1C140A), opaque: true)
            topRuleV.backgroundColor = UIColor(rgb: 0x3A3A3A); bottomRuleV.backgroundColor = UIColor(rgb: 0x3A3A3A)
        } else {
            panel.image = TickerDraw.gradient(CGSize(width: w, height: h), alpha: 0xCC, theme: look.theme)
            // Christmas: the string of lights (fxV) replaces the gold top rule
            topRuleV.backgroundColor = look.xmas ? .clear : UIColor(rgb: look.turkey ? 0xFF8A1F : 0xFFC107)
            bottomRuleV.backgroundColor = .clear
        }
        // content
        // house message: copies a few em apart, at least 3 across the strip (same rule as Android)
        let r = TickerDraw.content(segs, look: look, height: h, minWidth: gapToWidth ? visible / 3 : 0,
                                   gap: gapToWidth ? look.textPt * 3 : 0)
        chunks = r.chunks; contentW = r.width
        copies.forEach { $0.removeFromSuperview() }
        copies = []
        if contentW > 0 {
            let n = Int((visible / contentW).rounded(.up)) + 1
            for _ in 0..<n {
                let c = UIView(frame: CGRect(x: 0, y: 0, width: contentW, height: h))
                var x: CGFloat = 0
                for img in chunks {
                    let iv = UIImageView(image: img); iv.frame = CGRect(x: x, y: 0, width: img.size.width, height: h)
                    c.addSubview(iv); x += img.size.width
                }
                strip.addSubview(c); copies.append(c)
            }
        }
        // empty-row message
        messageLabel.isHidden = contentW > 0
        let col: UIColor = look.vegas ? UIColor(rgb: 0xFFB000) : UIColor(rgb: 0xB0BEC5)
        messageLabel.attributedText = NSAttributedString(string: message, attributes: [
            .font: TickerDraw.font(look, bold: false), .foregroundColor: col,
            .shadow: TickerDraw.glow(look.vegas ? col : nil, look.textPt * 0.3)])
        messageLabel.sizeToFit()
        messageLabel.frame.origin = CGPoint(x: look.textPt, y: (h - messageLabel.frame.height) / 2)
    }

    private func updateBlock() {
        let text = look.label ?? (look.turkey || look.xmas ? "" : TickerDraw.clock.string(from: Date()))
        let key = "\(text)|\(look)|\(bounds.height)"
        guard key != blockKey else { return }
        blockKey = key
        block.image = TickerDraw.block(text, isLabel: look.label != nil, look: look, height: bounds.height)
    }

    @objc private func frame(_ l: CADisplayLink) {
        if look.label == nil { updateBlock() }              // clock
        if !turkeyV.isHidden { turkeyV.setNeedsDisplay() }  // he dances every frame
        if !santaV.isHidden { santaV.setNeedsDisplay() }    // Santa kicks every frame
        if !fxV.isHidden { fxV.setNeedsDisplay() }          // snow falls, bulbs twinkle
        guard contentW > 0, !copies.isEmpty else { return }
        let visible = Double(bounds.width - look.blockW)
        let now = monoMs()
        var x: Double
        if let a = anchorMono {
            let p = TickerCrawl.position(sinceStartMs: now - a, startX: 0, contentW: Double(contentW),
                                         speed: speedPt, cell: look.vegas ? Double(look.cell) : 1)
            x = p.x
            if p.passes != passesDone { passesDone = p.passes; onWrap?() }
        } else {
            if lastMono != 0 {
                let dt = min((now - lastMono) / 1000, 0.1)
                offset -= speedPt * dt
                while offset <= -Double(contentW) { offset += Double(contentW) }
            }
            lastMono = now
            x = look.vegas ? (offset / Double(look.cell)).rounded(.down) * Double(look.cell) : offset.rounded()
        }
        for (i, c) in copies.enumerated() { c.frame.origin.x = CGFloat(x) + CGFloat(i) * contentW }
    }
}

// MARK: - drawing (TickerView.java)

enum TickerDraw {
    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "h:mm"; return f }()

    static func font(_ l: TickerRow.Look, bold: Bool, scale: CGFloat = 1) -> UIFont {
        let sz = l.textPt * scale
        if l.vegas { return .monospacedSystemFont(ofSize: sz, weight: .bold) }
        return .systemFont(ofSize: sz, weight: bold ? .bold : .regular)
    }

    static func glow(_ c: UIColor?, _ r: CGFloat) -> NSShadow {
        let s = NSShadow(); s.shadowColor = c; s.shadowBlurRadius = c == nil ? 0 : r; s.shadowOffset = .zero; return s
    }

    private static func badgeScale(_ l: TickerRow.Look) -> CGFloat { l.vegas ? 0.9 : 0.75 }

    static func width(_ s: Seg, _ l: TickerRow.Look) -> CGFloat {
        if s.badge != 0 {
            return (s.text as NSString).size(withAttributes: [.font: font(l, bold: true, scale: badgeScale(l))]).width + l.textPt * 0.9
        }
        return (s.text as NSString).size(withAttributes: [.font: font(l, bold: s.bold)]).width
    }

    /// Content split into ≤2048-pt images (big CALayer contents blow the GPU texture limit).
    static func content(_ segs: [Seg], look l: TickerRow.Look, height h: CGFloat, minWidth: CGFloat,
                        gap: CGFloat = 0) -> (chunks: [UIImage], width: CGFloat) {
        guard !segs.isEmpty else { return ([], 0) }
        let ws = segs.map { width($0, l) }
        var w = ceil(ws.reduce(0, +) + gap)
        if minWidth > 0 { w = max(w, minWidth) }
        if l.vegas { w = (w / l.cell).rounded(.up) * l.cell }
        let chunkW = l.vegas ? l.cell * (2048 / l.cell).rounded(.down) : 2048
        var out: [UIImage] = []
        var off: CGFloat = 0
        while off < w {
            let bw = min(chunkW, w - off)
            let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
            let lo = off
            out.append(UIGraphicsImageRenderer(size: CGSize(width: bw, height: h), format: f).image { ctx in
                ctx.cgContext.translateBy(x: -lo, y: 0)
                var x: CGFloat = 0
                for (s, sw) in zip(segs, ws) {
                    if x + sw > lo - l.textPt && x < lo + bw + l.textPt { drawSeg(s, sw, x, l, h, ctx.cgContext) }
                    x += sw
                }
                ctx.cgContext.translateBy(x: lo, y: 0)
                if l.vegas { ledMask(ctx, CGRect(x: 0, y: 0, width: bw, height: h), cell: l.cell, phase: lo) }
            })
            off += bw
        }
        return (out, w)
    }

    private static func baselineTop(_ f: UIFont, _ h: CGFloat) -> CGFloat {
        // Android: baseline = h/2 - (descent + ascent)/2
        let baseline = h / 2 + (f.ascender + f.descender) / 2
        return baseline - f.ascender
    }

    private static func drawSeg(_ s: Seg, _ sw: CGFloat, _ x: CGFloat, _ l: TickerRow.Look, _ h: CGFloat, _ cg: CGContext) {
        let col = UIColor(argb: s.color)
        if s.badge != 0 {
            let f = font(l, bold: true, scale: badgeScale(l))
            let tw = (s.text as NSString).size(withAttributes: [.font: f]).width
            // smaller badge text sits on the row's baseline (Android draws both at one baseline)
            let rowF = font(l, bold: true)
            let top = h / 2 + (rowF.ascender + rowF.descender) / 2 - f.ascender
            if l.vegas {
                (s.text as NSString).draw(at: CGPoint(x: x + (sw - tw) / 2, y: top),
                                          withAttributes: [.font: f, .foregroundColor: col, .shadow: glow(col, l.textPt * 0.5)])
                (s.text as NSString).draw(at: CGPoint(x: x + (sw - tw) / 2, y: top), withAttributes: [.font: f, .foregroundColor: col])
            } else {
                let pad = l.textPt * 0.45
                let r = CGRect(x: x + pad * 0.3, y: h * 0.2, width: sw - pad * 0.6, height: h * 0.6)
                UIColor(argb: s.badge).setFill()
                UIBezierPath(roundedRect: r, cornerRadius: h * 0.12).fill()
                (s.text as NSString).draw(at: CGPoint(x: x + (sw - tw) / 2, y: top - l.textPt * 0.05),
                                          withAttributes: [.font: f, .foregroundColor: UIColor.white])
            }
        } else {
            let f = font(l, bold: s.bold)
            var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: col]
            if l.vegas { a[.shadow] = glow(col, l.textPt * 0.3) }
            (s.text as NSString).draw(at: CGPoint(x: x, y: baselineTop(f, h)), withAttributes: a)
        }
    }

    /// Pattern colours don't fill inside UIGraphicsImageRenderer, so the dot grid is plain rects.
    static func dotGrid(_ size: CGSize, cell: CGFloat, gap: UIColor, dot: UIColor, opaque: Bool, phase: CGFloat = 0) -> UIImage {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = opaque
        return UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            ctx.cgContext.setBlendMode(.copy)
            gap.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            dot.setFill()
            var y: CGFloat = 0
            while y < size.height {
                var x = -(phase.truncatingRemainder(dividingBy: cell))
                while x < size.width { ctx.fill(CGRect(x: x, y: y, width: cell - 1, height: cell - 1)); x += cell }
                y += cell
            }
        }
    }

    /// Keep only what falls on LED dots (TickerView's DST_IN mask): dot opaque, gap ~16 %.
    static func ledMask(_ ctx: UIGraphicsImageRendererContext, _ r: CGRect, cell: CGFloat, phase: CGFloat = 0) {
        let m = dotGrid(r.size, cell: cell, gap: UIColor(white: 0, alpha: 40 / 255), dot: .black, opaque: false, phase: phase)
        m.draw(at: r.origin, blendMode: .destinationIn, alpha: 1)
    }

    static func gradient(_ size: CGSize, alpha: UInt32, theme: Int = 0) -> UIImage {
        let (top, bottom): (UInt32, UInt32) = theme == TickerPrefs.thanksgiving ? (0x4A2209, 0x1E0C03)
            : theme == TickerPrefs.christmas ? (0x0E3B1C, 0x05190B) : (0x16263A, 0x0A1420)
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        return UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            let cs = CGColorSpaceCreateDeviceRGB()
            let g = CGGradient(colorsSpace: cs, colors: [UIColor(argb: alpha << 24 | top).cgColor,
                                                         UIColor(argb: alpha << 24 | bottom).cgColor] as CFArray, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }

    /// Left block: clock (scores row) or LINES / MSG.
    static func block(_ text: String, isLabel: Bool, look l: TickerRow.Look, height h: CGFloat) -> UIImage {
        let bw = l.blockW, size = CGSize(width: bw, height: h)
        let f = UIFont.monospacedSystemFont(ofSize: l.textPt * (isLabel ? 0.8 : 0.95), weight: .bold)
        let ff = l.vegas ? f : UIFont.systemFont(ofSize: l.textPt * (isLabel ? 0.8 : 0.95), weight: .bold)
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        if !l.vegas {
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                UIColor(rgb: l.turkey ? (isLabel ? 0xFF8A1F : 0x2A1408)
                        : l.xmas ? (isLabel ? 0xC62828 : 0x0B1A2E) : 0xFFC107).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                let a: [NSAttributedString.Key: Any] = [.font: ff, .foregroundColor: UIColor(rgb: l.turkey ? 0x2A1408 : l.xmas ? 0xFFFFFF : 0x0D1B2A)]
                let tw = (text as NSString).size(withAttributes: a).width
                (text as NSString).draw(at: CGPoint(x: (bw - tw) / 2, y: baselineTop(ff, h)), withAttributes: a)
            }
        }
        let col = UIColor(rgb: isLabel ? (l.turkey ? 0xFF8A1F : l.xmas ? 0x3CFF5A : 0xFF2A1A) : 0xFFB000)
        let litFmt = UIGraphicsImageRendererFormat(); litFmt.scale = 1; litFmt.opaque = false
        let c = l.cell
        let lit = UIGraphicsImageRenderer(size: size, format: litFmt).image { ctx in
            let cg = ctx.cgContext
            cg.setShadow(offset: .zero, blur: c * 1.5, color: col.cgColor)
            cg.setStrokeColor(col.cgColor); cg.setLineWidth(c)
            cg.stroke(CGRect(x: c * 1.5, y: c * 1.5, width: bw - c * 3, height: h - c * 3))
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: col, .shadow: glow(col, l.textPt * 0.35)]
            let tw = (text as NSString).size(withAttributes: a).width
            (text as NSString).draw(at: CGPoint(x: (bw - tw) / 2, y: baselineTop(f, h)), withAttributes: a)
            ledMask(ctx, CGRect(origin: .zero, size: size), cell: c)
        }
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            dotGrid(size, cell: c, gap: .black, dot: UIColor(rgb: 0x1C140A), opaque: true).draw(at: .zero)
            lit.draw(at: .zero)
        }
    }
}

// MARK: - the ticker (TickerService.java)

/// Games row on top, LINES / house-message row under it, across the top of the picture.
final class SportsTicker: UIView {
    let prefs = TickerPrefs()
    private let scoresRow = TickerRow(), linesRow = TickerRow()
    private let stack = UIStackView()
    private var heightC: NSLayoutConstraint!
    private var scoresH: NSLayoutConstraint!, linesH: NSLayoutConstraint!

    private var lineSegs: [Seg] = [], lineMsg = ""
    private var games: (games: [Game], lines: [Game], live: Int) = ([], [], 0)
    private var fetchErrors = 0
    private var appliedTheme = -1
    private var tomorrow: [String: (at: Double, games: [Game])] = [:]
    private var refreshTask: Task<Void, Never>?
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (AppleTV) HouseChannel SportsTicker"]
        return URLSession(configuration: c)
    }()

    // house message
    private(set) var message: TickerMessage?
    private var expireTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(scoresRow); stack.addArrangedSubview(linesRow)
        addSubview(stack)
        scoresH = scoresRow.heightAnchor.constraint(equalToConstant: 0)
        linesH = linesRow.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor), scoresH, linesH,
        ])
        linesRow.onWrap = { [weak self] in self?.onMessagePass() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Height this view needs right now (the player pins its height constraint to this).
    var onHeight: ((CGFloat) -> Void)?

    func start() { applyPrefs(); restartRefresh() }

    func stop() {
        refreshTask?.cancel(); refreshTask = nil
        endMessage()
    }

    /// Re-read settings (after the settings screen) and refetch.
    func settingsChanged() { applyPrefs(); restartRefresh() }

    private func applyPrefs() {
        let p = prefs
        let sp = p.textPt
        let th = p.theme
        appliedTheme = th
        let msgLabel = th == TickerPrefs.thanksgiving ? "GOBBLE" : th == TickerPrefs.christmas ? "HO HO" : "MSG"
        scoresRow.setLook(.init(vegas: p.style == 0, label: nil, topRule: true, textPt: sp, theme: th))
        linesRow.setLook(.init(vegas: p.style != 2, label: message != nil ? msgLabel : "LINES",
                               topRule: false, textPt: sp, theme: th))
        scoresRow.speedPt = p.speedPt
        linesRow.speedPt = message != nil ? 90 : p.speedPt          // messages: one house speed on every TV
        let showScores = p.enabled
        let showLines = (p.enabled && p.lines) || message != nil
        scoresRow.isHidden = !showScores; linesRow.isHidden = !showLines
        scoresH.constant = showScores ? scoresRow.look.height : 0
        linesH.constant = showLines ? linesRow.look.height : 0
        isHidden = !showScores && !showLines
        onHeight?(scoresH.constant + linesH.constant)
    }

    // MARK: scores

    private func restartRefresh() {
        refreshTask?.cancel(); refreshTask = nil
        guard prefs.enabled else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let anyLive = await self.refresh()
                try? await Task.sleep(nanoseconds: (anyLive ? 30 : 120) * 1_000_000_000)
            }
        }
    }

    /// One fetch of every selected league; true if anything is live.
    private func refresh() async -> Bool {
        let p = prefs
        let keys = p.leagues, wantLines = p.lines
        let leagues = League.all.filter { keys.contains($0.key) }
        var today: [Game] = [], next: [Game] = [], errors = 0
        let tKey = Board.tomorrowKey()
        for lg in leagues {
            do { today += try await fetch(lg, dates: nil) } catch {
                errors += 1; houseLog.warning("ticker fetch \(lg.key, privacy: .public): \(String(describing: error), privacy: .public)")
            }
            if wantLines && League.daily.contains(lg.key) {
                let now = monoMs()
                if let c = tomorrow[lg.key], now - c.at < 600_000 { next += c.games } else {
                    if let g = try? await fetch(lg, dates: tKey) { tomorrow[lg.key] = (now, g); next += g }
                }
            }
        }
        if Task.isCancelled { return false }
        let c = Board.compose(today: today, tomorrow: next, filter: p.filter)
        let led = p.style == 0
        var segs = Board.scores(c.games, favs: p.filter.favs, led: led)
        let theme = p.theme
        if theme != appliedTheme { applyPrefs() }           // auto theme rolled over (e.g. day after Thanksgiving)
        if theme != TickerPrefs.neutral {                   // 🦃 / 🎄 between games
            let sep = theme == TickerPrefs.thanksgiving ? "   \u{1F983}   " : "   \u{1F384}   "
            segs = segs.map { $0.text == "   \u{2022}   " || $0.text == "      " ? Seg(sep, $0.color, $0.bold, $0.badge) : $0 }
        }
        let lsegs = Board.lines(c.lines, favs: p.filter.favs)
        let msg = keys.isEmpty ? "No leagues selected — Settings ▸ Sports ticker"
            : (errors > 0 && c.games.isEmpty) ? "Can't reach scores right now — retrying…" : "No games scheduled today"
        lineSegs = lsegs; lineMsg = keys.isEmpty ? "" : "NO LINES POSTED"
        scoresRow.setContent(segs, message: msg)
        if message == nil { linesRow.setContent(lsegs, message: lineMsg) }
        return c.live > 0
    }

    private func fetch(_ lg: League, dates: String?) async throws -> [Game] {
        let (d, resp) = try await session.data(from: lg.scoreboardURL(dates: dates))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw ProtocolError("espn \(lg.key): HTTP \(code)") }
        return try ESPN.parse(d, league: lg)
    }

    // MARK: house message (takes over the LINES row)

    /// nil clears. `startMono` = monoMs() at the shared start of the message.
    func show(_ m: TickerMessage?, startMono: Double) {
        guard let m, m.expiresInMs > 0 else { endMessage(); return }
        message = m
        applyPrefs()
        let led = prefs.style != 2
        var segs = [Seg(led ? m.text.uppercased() : m.text, Board.messageColor(m.color, led: led), true)]
        if let t = m.tail {                                 // relay's standing reminder, own colour
            let tc = Board.messageColor(m.tailColor, led: led)
            segs += [Seg("   \u{2022}   ", tc), Seg(led ? t.uppercased() : t, tc, true)]
        }
        linesRow.setContent(segs, message: "")
        linesRow.anchor(atMono: startMono)
        expireTask?.cancel()
        expireTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(m.expiresInMs * 1_000_000))
            if !Task.isCancelled { self?.endMessage() }
        }
    }

    private func onMessagePass() {
        guard let m = message, m.passes > 0 else { return }
        if linesRow.passesDone >= m.passes { endMessage() }
    }

    func endMessage() {
        expireTask?.cancel(); expireTask = nil
        guard message != nil else { return }
        message = nil
        linesRow.clearAnchor()
        applyPrefs()
        linesRow.setContent(lineSegs, message: lineMsg)
        linesRow.restartFromRight()
    }
}

// (The settings screen lives in HouseSettings.swift as app menus: the app has one key surface, no focus engine.)


// MARK: - Thanksgiving: the dancing headless turkey (same drawing as the Android TickerView)

final class TurkeyView: UIView {
    private func oval(_ g: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ c: UInt32) {
        g.setFillColor(UIColor(rgb: c).cgColor); g.fillEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
    }
    private func line(_ g: CGContext, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ w: CGFloat, _ c: UInt32) {
        g.setStrokeColor(UIColor(rgb: c).cgColor); g.setLineWidth(w); g.setLineCap(.round)
        g.move(to: CGPoint(x: x0, y: y0)); g.addLine(to: CGPoint(x: x1, y: y1)); g.strokePath()
    }
    private func rot(_ g: CGContext, _ deg: CGFloat, _ px: CGFloat, _ py: CGFloat) {
        g.translateBy(x: px, y: py); g.rotate(by: deg * .pi / 180); g.translateBy(x: -px, y: -py)
    }
    private func tri(_ g: CGContext, _ p: [(CGFloat, CGFloat)], _ c: UInt32) {
        g.setFillColor(UIColor(rgb: c).cgColor)
        g.move(to: CGPoint(x: p[0].0, y: p[0].1)); p.dropFirst().forEach { g.addLine(to: CGPoint(x: $0.0, y: $0.1)) }
        g.closePath(); g.fillPath()
    }

    /// Turkey units: 100 = the bar height, y=0 at the bottom, up is negative.
    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let bw = bounds.width, h = bounds.height, t = CACurrentMediaTime()
        let beat = CGFloat(sin(t * .pi * 4)), flap = CGFloat(sin(t * .pi * 8)), hop = CGFloat(abs(sin(t * .pi * 4)))
        let s = h / 100
        // body
        g.saveGState()
        g.translateBy(x: bw * 0.36, y: h); g.scaleBy(x: s, y: s)
        g.translateBy(x: 0, y: -5 - hop * 5)
        rot(g, beat * 9, 0, -12)
        g.saveGState(); rot(g, -beat * 5, 0, -45)
        let fan: [UInt32] = [0xB3123A, 0xFF8A1F, 0xFFCF5A, 0xB3123A, 0xFFCF5A, 0xFF8A1F, 0xB3123A]
        for (i, c) in fan.enumerated() {
            g.saveGState(); rot(g, -66 + CGFloat(i) * 22, 0, -45); oval(g, 0, -64, 8, 21, c); g.restoreGState()
        }
        g.restoreGState()
        let leg: UInt32 = 0xF2A31A
        g.saveGState(); rot(g, max(0, beat) * 30, -8, -22)
        line(g, -8, -22, -11, -2, 4.5, leg); line(g, -11, -2, -18, 1, 3, leg); line(g, -11, -2, -5, 1, 3, leg)
        g.restoreGState()
        g.saveGState(); rot(g, -max(0, -beat) * 30, 8, -22)
        line(g, 8, -22, 11, -2, 4.5, leg); line(g, 11, -2, 18, 1, 3, leg); line(g, 11, -2, 5, 1, 3, leg)
        g.restoreGState()
        oval(g, 0, -40, 26, 24, 0x7A3E14); oval(g, 0, -34, 16, 15, 0x9B5422)
        g.saveGState(); rot(g, 20 + flap * 30, -22, -48); oval(g, -27, -40, 7, 14, 0x5E2F0E); g.restoreGState()
        g.saveGState(); rot(g, -20 - flap * 30, 22, -48); oval(g, 27, -40, 7, 14, 0x5E2F0E); g.restoreGState()
        g.setFillColor(UIColor(rgb: 0x7A3E14).cgColor); g.fill(CGRect(x: -6, y: -76, width: 12, height: 18))
        oval(g, 0, -76, 6.5, 2.6, 0xE7778A); oval(g, 0, -76, 3, 1.2, 0xC84A5C)
        let gt = CGFloat((t * 2).truncatingRemainder(dividingBy: 1))
        for i in 0..<3 {
            let gi = (gt + CGFloat(i) / 3).truncatingRemainder(dividingBy: 1), r = 2.2 * (1 - gi * 0.5)
            oval(g, CGFloat(i - 1) * 8 * gi, -80 - gi * 16, r, r, 0xA86A32)
        }
        tri(g, [(-8, -62), (0, -58), (-8, -54)], 0xFFCF5A); tri(g, [(8, -62), (0, -58), (8, -54)], 0xFFCF5A)
        oval(g, 0, -58, 2, 2, 0xB3123A)
        g.restoreGState()
        // the head, on a plate, in a pilgrim hat
        g.saveGState()
        g.translateBy(x: bw * 0.80, y: h); g.scaleBy(x: s, y: s)
        oval(g, 0, -9, 19, 4.5, 0xF4EFE6); oval(g, 0, -10, 13, 2.5, 0xDDD3C2)
        rot(g, -beat * 12, 0, -12); g.translateBy(x: 0, y: -hop * 3)
        oval(g, 0, -24, 11, 11, 0x8A4A1C)
        line(g, -9, -22, -10, -12, 4.5, 0xD4243F)
        oval(g, -4, -27, 3, 3, 0xFFFFFF); oval(g, 4, -27, 3, 3, 0xFFFFFF)
        let lookL = Int(t * 2) % 2 == 0
        oval(g, lookL ? -5 : -3, -27, 1.5, 1.5, 0x000000); oval(g, lookL ? 3 : 5, -27, 1.5, 1.5, 0x000000)
        tri(g, [(-2, -22), (7, -20), (-2, -17)], 0xF2A31A)
        g.setFillColor(UIColor(rgb: 0x1C1C1C).cgColor)
        g.fill(CGRect(x: -8, y: -48, width: 16, height: 14)); g.fill(CGRect(x: -13, y: -36, width: 26, height: 3))
        g.setFillColor(UIColor(rgb: 0x6B4A2C).cgColor); g.fill(CGRect(x: -8, y: -40, width: 16, height: 3))
        g.setStrokeColor(UIColor(rgb: 0xFFCF5A).cgColor); g.setLineWidth(1); g.stroke(CGRect(x: -2.5, y: -41, width: 5, height: 5))
        g.restoreGState()
    }
}


// MARK: - Christmas: Santa stuck in the chimney, snow, lights (same drawing as the Android TickerView)

private let bulbs: [UInt32] = [0xFF3B3B, 0x3CFF5A, 0xFFD54F, 0x4FC3F7]
private func frac(_ v: Double) -> CGFloat { CGFloat(v - v.rounded(.down)) }

/// Light snow over the whole row (flake positions are a pure function of time, so no state) and,
/// on the scores row, a string of twinkling bulbs in place of the gold top rule.
final class XmasFxView: UIView {
    var lights = false

    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width, h = bounds.height, t = CACurrentMediaTime()
        if lights {
            let wire = max(2, h * 0.035), step = max(h * 0.55, 24), rad = max(3, h * 0.05)
            g.setFillColor(UIColor(rgb: 0x1F4D2A).cgColor); g.fill(CGRect(x: 0, y: 0, width: w, height: wire))
            var x = step / 2, i = 0
            while x < w {
                let col = bulbs[i % bulbs.count]
                let tw = 0.55 + 0.45 * CGFloat(sin(t * 2.4 + Double(i) * 1.7))      // twinkle
                g.setFillColor(UIColor(argb: UInt32((80 * tw).rounded()) << 24 | col).cgColor)
                g.fillEllipse(in: CGRect(x: x - rad * 2.1, y: wire + rad - rad * 2.1, width: rad * 4.2, height: rad * 4.2))  // glow
                g.setFillColor(UIColor(argb: UInt32((155 + 100 * tw).rounded()) << 24 | col).cgColor)
                g.fillEllipse(in: CGRect(x: x - rad * 0.75, y: wire, width: rad * 1.5, height: rad * 2.2))
                x += step; i += 1
            }
        }
        let n = max(8, Int(w / (h * 0.9)))
        g.setFillColor(UIColor(argb: 0xD0FFFFFF).cgColor)
        for i in 0..<n {
            let di = Double(i)
            let a = frac(sin(di * 12.9898) * 43758.5453), b = frac(sin(di * 78.233) * 12543.123),
                d = frac(sin(di * 39.425) * 9631.77)
            let speed = h * (0.22 + 0.25 * b)                                       // pt per second
            let y = frac((t * Double(speed) + Double(d * h * 1.3)) / Double(h * 1.3)) * h * 1.3 - h * 0.15
            let x = a * w + CGFloat(sin(t * 1.3 + di)) * h * 0.08
            let r = h * (0.016 + 0.014 * d)
            g.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
    }
}

/// Santa head-first down the chimney, boots kicking; a twinkling tree next to him. Turkey units:
/// 100 = the bar height, y=0 at the bottom, up is negative.
final class SantaView: UIView {
    private func oval(_ g: CGContext, _ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ c: UInt32) {
        g.setFillColor(UIColor(rgb: c).cgColor); g.fillEllipse(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
    }
    private func line(_ g: CGContext, _ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ w: CGFloat, _ c: UInt32) {
        g.setStrokeColor(UIColor(rgb: c).cgColor); g.setLineWidth(w); g.setLineCap(.round)
        g.move(to: CGPoint(x: x0, y: y0)); g.addLine(to: CGPoint(x: x1, y: y1)); g.strokePath()
    }
    private func rot(_ g: CGContext, _ deg: CGFloat, _ px: CGFloat, _ py: CGFloat) {
        g.translateBy(x: px, y: py); g.rotate(by: deg * .pi / 180); g.translateBy(x: -px, y: -py)
    }
    private func rect(_ g: CGContext, _ l: CGFloat, _ t: CGFloat, _ r: CGFloat, _ b: CGFloat, _ c: UInt32) {
        g.setFillColor(UIColor(rgb: c).cgColor); g.fill(CGRect(x: l, y: t, width: r - l, height: b - t))
    }
    private func poly(_ g: CGContext, _ p: [(CGFloat, CGFloat)], _ c: UInt32) {
        g.setFillColor(UIColor(rgb: c).cgColor)
        g.move(to: CGPoint(x: p[0].0, y: p[0].1)); p.dropFirst().forEach { g.addLine(to: CGPoint(x: $0.0, y: $0.1)) }
        g.closePath(); g.fillPath()
    }

    override func draw(_ dirty: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let bw = bounds.width, h = bounds.height, t = CACurrentMediaTime()
        let beat = CGFloat(sin(t * .pi * 4)), flail = CGFloat(sin(t * .pi * 7))
        let s = h / 100
        g.clip(to: bounds)

        // --- chimney with Santa's legs sticking out ---
        g.saveGState()
        g.translateBy(x: bw * 0.36, y: h); g.scaleBy(x: s, y: s)
        let wiggle = abs(beat) * 3                                             // he sinks and pops back
        for side in [-1, 1] as [CGFloat] {
            let kick = (side < 0 ? beat : flail) * 24 * side
            g.saveGState()
            g.translateBy(x: 0, y: wiggle)
            rot(g, kick, side * 6, -54)
            line(g, side * 6, -54, side * 8, -80, 10, 0xD32F2F)                // red trousers
            line(g, side * 2, -80, side * 14, -80, 5, 0xFFFFFF)                // fur cuff
            oval(g, side * 11, -88, 9, 6, 0x1A1A1A)                            // boot, toe outward
            line(g, side * 2, -82.5, side * 19, -82.5, 2, 0x5A3A1A)            // sole
            g.restoreGState()
        }
        // a bit of red coat and the belt still showing at the top
        rect(g, -16, -60 + wiggle, 16, -52, 0xD32F2F)
        rect(g, -16, -57 + wiggle, 16, -54 + wiggle, 0x1A1A1A)
        rect(g, -3, -58 + wiggle, 3, -53 + wiggle, 0xFFCF5A)
        // bricks
        rect(g, -24, -50, 24, 0, 0x9E3B2B)
        for row in 0..<5 {
            let y = -50 + CGFloat(row) * 10
            line(g, -24, y, 24, y, 1.2, 0x6E2418)
            var x = -24 + CGFloat(row % 2) * 8
            while x < 24 { line(g, x, y, x, y + 10, 1.2, 0x6E2418); x += 16 }
        }
        rect(g, -28, -56, 28, -48, 0x7A2C1F)
        oval(g, 0, -56, 30, 4, 0xF4F8FF)                                       // snow on the cap
        // his hat fell off and landed on the cap
        poly(g, [(14, -58), (30, -58), (36, -70)], 0xD32F2F)
        line(g, 13, -58, 31, -58, 3.5, 0xFFFFFF)
        oval(g, 37, -71, 3, 3, 0xFFFFFF)
        g.restoreGState()

        // --- the tree ---
        g.saveGState()
        g.translateBy(x: bw * 0.80, y: h); g.scaleBy(x: s, y: s)
        rot(g, beat * 3, 0, -4)
        rect(g, -4, -16, 4, -3, 0x6B4A2C)
        let tiers: [(CGFloat, CGFloat, CGFloat)] = [(-22, -14, -44), (-18, -34, -62), (-13, -54, -78)]
        let greens: [UInt32] = [0x1B6E34, 0x22803E, 0x2E9E4F]
        for (k, tr) in tiers.enumerated() { poly(g, [(tr.0, tr.1), (-tr.0, tr.1), (0, tr.2)], greens[k]) }
        let lights: [(CGFloat, CGFloat)] = [(-12, -18), (6, -22), (14, -17), (-6, -38), (9, -40), (-3, -57), (5, -62)]
        let shift = Int(t * 3)
        for (k, l) in lights.enumerated() { oval(g, l.0, l.1, 2.4, 2.4, bulbs[(k + shift) % bulbs.count]) }
        // star, pulsing
        let sr = 6.5 + 1.2 * CGFloat(sin(t * .pi * 2))
        poly(g, (0..<10).map { k in
            let ang = -CGFloat.pi / 2 + CGFloat(k) * .pi / 5, rr = k % 2 == 0 ? sr : sr * 0.45
            return (cos(ang) * rr, -82 + sin(ang) * rr)
        }, 0xFFD54F)
        // a present
        rect(g, 18, -13, 32, -2, 0xC62828)
        line(g, 25, -13, 25, -2, 2, 0xFFD54F); line(g, 18, -8, 32, -8, 2, 0xFFD54F)
        g.restoreGState()
    }
}
