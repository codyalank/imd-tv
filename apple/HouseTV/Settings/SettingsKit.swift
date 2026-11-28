import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import IMDKit

// The Settings building blocks (ui/settings/SettingsScreen.kt SettingRow/SwitchRow/Toggle, ChoiceRow.kt, EditRow.kt,
// EpgSettings.kt StepperRow, SupportRow.kt QR codes). Focus is model state: a page is a list of `SRow`s and the
// screen moves a cursor over the focusable ones.

/// One line of a Settings page.
struct SRow: Identifiable {
    enum Kind { case row, note, heading, qr(UIImage?, String) }
    var id: String
    var title: String = ""
    var expl: String = ""
    /// Right-hand value; nil = none.
    var value: String?
    /// Non-nil: a slider switch in that state.
    var toggle: Bool?
    var busy = false
    /// False: greyed out, still focusable, OK does nothing.
    var enabled = true
    var kind: Kind = .row
    /// OK (released).
    var ok: (() -> Void)?
    /// Left / Right (StepperRow); nil = Left goes back to the group list.
    var step: ((Int) -> Void)?
    /// OK held (pick a row up to move it).
    var longOk: (() -> Void)?
    /// Being moved: drawn gold.
    var moving = false
    /// Select mode's tick box (Manage channels › Select channels).
    var tick: Bool?

    var focusable: Bool { if case .row = kind { return true }; return false }

    static func note(_ id: String, _ text: String) -> SRow { SRow(id: id, title: text, kind: .note) }
    static func heading(_ id: String, _ text: String) -> SRow { SRow(id: id, title: text, kind: .heading) }
    static func qr(_ id: String, _ image: UIImage?, _ caption: String) -> SRow { SRow(id: id, kind: .qr(image, caption)) }
}

/// The row builders. Every value-changing row asks first (a drop-down, the keyboard) so a stray OK changes nothing.
@MainActor
enum Rows {
    static func action(_ id: String, _ title: String, _ expl: String = "", value: String? = nil, busy: Bool = false,
                       enabled: Bool = true, _ ok: @escaping () -> Void) -> SRow {
        SRow(id: id, title: title, expl: expl, value: value, busy: busy, enabled: enabled, ok: ok)
    }

    /// "›" rows open a page.
    static func page(_ id: String, _ title: String, _ expl: String, value: String? = nil, _ open: @escaping () -> Void) -> SRow {
        SRow(id: id, title: title, expl: expl, value: (value.map { $0 + "  " } ?? "") + "›", ok: open)
    }

    static func toggle(_ id: String, _ title: String, _ expl: String, _ on: Bool, enabled: Bool = true, busy: Bool = false,
                       _ set: @escaping (Bool) -> Void) -> SRow {
        SRow(id: id, title: title, expl: expl, toggle: on, busy: busy, enabled: enabled, ok: { set(!on) })
    }

    /// ChoiceRow: OK opens a drop-down (✓ on the current one, "(Default)" after the default).
    static func choice<T: Equatable>(_ id: String, _ title: String, _ expl: String, _ options: [T], _ current: T,
                                     label: @escaping (T) -> String, default def: T? = nil, busy: Bool = false,
                                     _ pick: @escaping (T) -> Void) -> SRow {
        SRow(id: id, title: title, expl: expl, value: label(current) + "  ▾", busy: busy, ok: {
            let tag = S.s("set_a_default_tag")
            let items = options.map { o in
                MenuSpec.Item(label: (o == current ? "✓  " : "     ") + label(o) + (def.map { $0 == o } == true ? tag : "")) {
                    Menus.shared.close()
                    if o != current { pick(o) }
                }
            }
            Menus.shared.show(MenuSpec(title: title, items: items, focus: options.firstIndex(of: current) ?? 0))
        })
    }

    /// StepperRow: Left / Right step through `values`; OK does nothing.
    static func stepper<T: Equatable>(_ id: String, _ title: String, _ expl: String, _ values: [T], _ current: T,
                                      label: @escaping (T) -> String, _ change: @escaping (T) -> Void) -> SRow {
        let i = values.firstIndex(of: current) ?? 0
        return SRow(id: id, title: title, expl: expl, value: "‹ \(label(values[i])) ›", ok: {}, step: { d in
            let j = i + d
            if values.indices.contains(j) { change(values[j]) }
        })
    }

    /// EditRow: OK opens the keyboard with `initial`; only a confirmed entry is saved.
    static func edit(_ id: String, _ title: String, _ expl: String, value: String?, initial: String,
                     keyboard: UIKeyboardType = .default, secure: Bool = false, _ save: @escaping (String) -> Void) -> SRow {
        SRow(id: id, title: title, expl: expl, value: value, ok: {
            Task { @MainActor in
                if let t = await Remote.shared.editText(initial, title: title, secure: secure, keyboard: keyboard) {
                    save(secure ? t : t.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        })
    }
}

/// The row being moved, in every Settings list.
let SETTINGS_MOVING = Color(argb: 0xFFE5A00D)

struct SettingRowView: View {
    let row: SRow
    let focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        switch row.kind {
        case .note:
            Text(row.title).font(.inter(14)).foregroundStyle(theme.colors.muted.color).padding(.horizontal, 4.dp).padding(.vertical, 2.dp)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .heading:
            Text(row.title).font(.inter(16)).foregroundStyle(.white).padding(.top, 8.dp).frame(maxWidth: .infinity, alignment: .leading)
        case .qr(let img, let caption):
            VStack(spacing: 8.dp) {
                if let img {
                    Image(uiImage: img).interpolation(.none).resizable().frame(width: 160.dp, height: 160.dp)
                        .padding(10.dp).background(RoundedRectangle(cornerRadius: 8.dp).fill(Color.white))
                }
                Text(caption).font(.inter(12)).foregroundStyle(.white).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6.dp)
        case .row:
            let f = focused || row.moving
            HStack(spacing: 16.dp) {
                VStack(alignment: .leading, spacing: 1.dp) {
                    Text((row.moving ? "↕ " : "") + row.title).font(.inter(16)).foregroundStyle(f ? Color.black : .white).lineLimit(2)
                    if !row.expl.isEmpty {
                        Text(row.expl).font(.inter(12)).foregroundStyle(f ? Color(argb: 0xFF555555) : theme.colors.muted.color).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let v = row.value {
                    // One line, about 320 dp at most: a long value (a URL) must not squeeze the title to nothing.
                    Text(v.count > 42 ? String(v.prefix(41)) + "…" : v).font(.inter(15, .medium)).foregroundStyle(f ? Color.black : .white)
                        .lineLimit(1).layoutPriority(1)
                }
                if let t = row.toggle, !row.moving { SettingsToggle(on: t, focused: f) }
                if let t = row.tick {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.dp).fill(t ? theme.colors.accent.color : .clear)
                        RoundedRectangle(cornerRadius: 4.dp).stroke(t ? theme.colors.accent.color : f ? Color(argb: 0xFF555555) : theme.colors.muted.color, lineWidth: 2.dp)
                        if t { Text("✓").font(.inter(14)).foregroundStyle(.white) }
                    }
                    .frame(width: 22.dp, height: 22.dp)
                }
                if row.busy { Spinner(size: 20.dp, color: f ? .black : .white) }
            }
            .padding(.horizontal, 18.dp).padding(.vertical, 12.dp)
            .background(RoundedRectangle(cornerRadius: 10.dp).fill(row.moving ? SETTINGS_MOVING : f ? Color.white : Color(argb: 0x14FFFFFF)))
            .opacity(row.enabled ? 1 : 0.4)
        }
    }
}

/// Slider switch (TiviMate style): the theme accent fills the track when on; the white knob sits at that end.
struct SettingsToggle: View {
    let on: Bool
    let focused: Bool
    @Environment(\.theme) private var theme
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 12.dp).fill(on ? theme.colors.accent.color : focused ? Color(argb: 0xFFB0B0B0) : Color(argb: 0x40FFFFFF))
            Circle().fill(Color.white).frame(width: 18.dp, height: 18.dp).padding(3.dp)
        }
        .frame(width: 44.dp, height: 24.dp)
    }
}

// MARK: - helpers

/// `text` as a QR code, 1 px per module: draw it with `.interpolation(.none)`.
func qrImage(_ text: String) -> UIImage? {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(text.utf8)
    f.correctionLevel = "M"
    guard let out = f.outputImage, let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
    return UIImage(cgImage: cg)
}

/// R.plurals.set_a_hours.
func hoursLabel(_ n: Int) -> String { n == 1 ? "1 hour" : "\(n) hours" }

/// "Updated 13:05" / "Updated 3 Nov, 13:05" (PlaylistSettings.kt updatedLabel).
func updatedLabel(_ at: Date?) -> String {
    guard let at else { return S.s("set_a_not_updated_yet") }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    let today = Calendar.current.isDateInToday(at)
    f.dateFormat = use24Hour ? (today ? "HH:mm" : "d MMM, HH:mm") : (today ? "h.mma" : "d MMM, h.mma")
    return S.s("set_a_updated_at", f.string(from: at).lowercased())
}

/// Priority.kt: the choices for a level (None from the second level on), and the order after a pick.
func priorityChoices<K: Equatable>(_ order: [K], _ level: Int, _ all: [K]) -> [K?] {
    let free = all.filter { !order.prefix(level).contains($0) }
    return level == 0 ? free.map { Optional($0) } : [nil] + free.map { Optional($0) }
}

func withPriority<K: Equatable>(_ order: [K], _ level: Int, _ picked: K?) -> [K] {
    guard let picked else { return Array(order.prefix(level)) }
    var out = order
    if level >= out.count { out.append(picked) }
    else if let at = out.firstIndex(of: picked) { out[at] = out[level]; out[level] = picked }
    else { out[level] = picked }
    return out
}

/// data/parental/Parental.kt Pin: salted SHA-256 repeated 20 000 times, "salt:hash" in Base64 (the same as Android, so
/// a synced PIN works on both).
enum Pin {
    static func hash(_ secret: String) -> String {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        return salt.base64EncodedString() + ":" + derive(norm(secret), salt).base64EncodedString()
    }
    static func matches(_ secret: String, _ stored: String?) -> Bool {
        guard let parts = stored?.split(separator: ":", omittingEmptySubsequences: false), parts.count == 2,
              let salt = Data(base64Encoded: String(parts[0])), let want = Data(base64Encoded: String(parts[1])) else { return false }
        return derive(norm(secret), salt) == want
    }
    private static func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static func derive(_ s: String, _ salt: Data) -> Data {
        var h = Data(SHA256.hash(data: salt + Data(s.utf8)))
        for _ in 0..<20_000 { h = Data(SHA256.hash(data: h + salt)) }
        return h
    }
}

/// Add / edit a playlist (or an EPG source) from a phone (SupportRow.kt PhoneFormQr): a form served on the local network
/// while it's on screen, with its QR code. Each send goes to `onSubmit` and a fresh link is served, so the phone can send again.
@MainActor
final class PhoneFormHost: ObservableObject {
    @Published private(set) var qr: UIImage?
    @Published private(set) var address: String?
    @Published private(set) var failed = false
    private var server: PhoneFormServer?
    private var config: (() -> (path: String, title: String, types: [String], type: String, fields: [PhoneField]))?
    private var onSubmit: (([String: String]) -> Void)?
    var running: Bool { server != nil || config != nil }

    func start(_ config: @escaping () -> (path: String, title: String, types: [String], type: String, fields: [PhoneField]),
               done: String = S.s("set_b_phone_done"), onSubmit: @escaping ([String: String]) -> Void) {
        self.config = config; self.onSubmit = onSubmit
        serve(done: done)
    }

    private func serve(done: String) {
        server?.stop(); server = nil
        guard let c = config?() else { return }
        guard let host = localLANAddress() else { failed = true; qr = nil; return }
        let s = PhoneFormServer(host: host, path: c.path, title: c.title, types: c.types, type: c.type, fields: c.fields,
                                sendLabel: S.s("set_b_phone_send"), doneText: done) { [weak self] form in
            Task { @MainActor in
                guard let self, self.config != nil else { return }
                self.onSubmit?(form)
                self.serve(done: done)
            }
        }
        server = s
        Task {
            do {
                try await s.start()
                guard self.server === s else { s.stop(); return }
                self.address = s.address; self.qr = qrImage(s.url); self.failed = false
            } catch { if self.server === s { self.failed = true; self.qr = nil } }
        }
    }

    func stop() { config = nil; onSubmit = nil; server?.stop(); server = nil; qr = nil; address = nil; failed = false }

    /// The QR + "scan or type" line, as a Settings row.
    func row(_ id: String) -> SRow {
        if qr != nil { return .qr(id, qr, S.s("set_b_phone_scan", address ?? "")) }
        return .note(id, failed ? S.s("set_b_log_no_net") : S.s("set_b_log_preparing"))
    }
}
