import SwiftUI
import UIKit

/// Remote keys, Android style: the app's screens were written against D-pad key events (down / repeat / up), so the
/// tvOS port feeds the same events to the same logic instead of using the tvOS focus engine. One focusable UIView
/// (KeySurface) holds focus and turns presses (and swipes on the touch surface) into KeyEvents.
enum Key: Equatable { case up, down, left, right, select, back, playPause, channelUp, channelDown, digit(Int), other }

struct KeyEvent {
    enum Phase { case down, up }
    var key: Key
    var phase: Phase
    /// 0 for the first down, then 1, 2… while held (Android KeyEvent.repeatCount).
    var repeatCount = 0
    /// Synthesised from a swipe on the touch surface.
    var fromSwipe = false
    var isDown: Bool { phase == .down }
    /// OK held: the first auto-repeat of a select going down (Android isLongOk).
    var isLongOk: Bool { key == .select && phase == .down && repeatCount == 1 }
}

/// Screens push handlers; the newest (top-most) handler sees a key first, as Compose's onPreviewKeyEvent nearest the
/// focus would. Return true to consume.
@MainActor
final class Remote: ObservableObject {
    static let shared = Remote()
    struct Handler { let id: UUID; let handle: (KeyEvent) -> Bool }
    private(set) var handlers: [Handler] = []
    /// Uptime of the last key (guide timeout).
    var lastKeyAt = Date()
    /// Set by the root: Back nobody handled (leave the app).
    var onUnhandledBack: (() -> Void)?

    func push(_ id: UUID, _ f: @escaping (KeyEvent) -> Bool) { handlers.removeAll { $0.id == id }; handlers.append(Handler(id: id, handle: f)) }
    func remove(_ id: UUID) { handlers.removeAll { $0.id == id } }

    @discardableResult
    func dispatch(_ e: KeyEvent) -> Bool {
        lastKeyAt = Date()
        if Menus.shared.isOpen { return Menus.shared.handle(e) }
        for h in handlers.reversed() where h.handle(e) { return true }
        return false
    }

    // MARK: text entry

    weak var surface: KeyView?
    /// The system keyboard for one field (tvOS's full-screen keyboard), returning the text or nil when cancelled.
    func editText(_ initial: String, title: String, secure: Bool = false, keyboard: UIKeyboardType = .default) async -> String? {
        guard let s = surface else { return nil }
        return await s.editText(initial, title: title, secure: secure, keyboard: keyboard)
    }
}

private struct KeyHandlerModifier: ViewModifier {
    @State private var id = UUID()
    let active: Bool
    let handle: (KeyEvent) -> Bool
    func body(content: Content) -> some View {
        content
            .onAppear { if active { Remote.shared.push(id, handle) } }
            .onDisappear { Remote.shared.remove(id) }
            .onChange(of: active) { _, on in if on { Remote.shared.push(id, handle) } else { Remote.shared.remove(id) } }
    }
}

extension View {
    /// Handle remote keys while this view is on screen (and `active`). Later views come first.
    func onKeys(active: Bool = true, _ handle: @escaping (KeyEvent) -> Bool) -> some View {
        modifier(KeyHandlerModifier(active: active, handle: handle))
    }
}

/// The app's one focusable view: receives presses and swipes and keeps focus forever.
struct KeySurface: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyView { let v = KeyView(); Remote.shared.surface = v; return v }
    func updateUIView(_ v: KeyView, context: Context) {}
}

final class KeyView: UIView, UITextFieldDelegate {
    private var repeatTimer: Timer?
    private var held: Key?
    private var repeats = 0
    private let field = UITextField(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
    private var textDone: ((String?) -> Void)?
    private var panStart: CGPoint = .zero
    private var panSteps = (x: 0, y: 0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        field.delegate = self
        field.alpha = 0.01
        addSubview(field)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { textDone == nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        DispatchQueue.main.async { self.setNeedsFocusUpdate(); self.updateFocusIfNeeded() }
    }

    private func key(_ p: UIPress) -> Key? {
        switch p.type {
        case .upArrow: return .up
        case .downArrow: return .down
        case .leftArrow: return .left
        case .rightArrow: return .right
        case .select: return .select
        case .menu: return .back
        case .playPause: return .playPause
        case .pageUp: return .channelUp
        case .pageDown: return .channelDown
        default: break
        }
        if let k = p.key {   // a hardware keyboard (simulator, BT keyboard)
            switch k.keyCode {
            case .keyboardUpArrow: return .up
            case .keyboardDownArrow: return .down
            case .keyboardLeftArrow: return .left
            case .keyboardRightArrow: return .right
            case .keyboardReturnOrEnter, .keypadEnter: return .select
            case .keyboardEscape, .keyboardDeleteOrBackspace: return .back
            case .keyboardSpacebar: return .playPause
            case .keyboardPageUp: return .channelUp
            case .keyboardPageDown: return .channelDown
            default:
                if let c = k.charactersIgnoringModifiers.first, let d = c.wholeNumberValue { return .digit(d) }
            }
        }
        return nil
    }

    /// Presses the app didn't take (Back at the root): handed to the system so Menu still goes Home.
    private var passedThrough = Set<UIPress.PressType>()

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        MainActor.assumeIsolated { Tilt.shared.release() }
        var unhandled = Set<UIPress>()
        for p in presses {
            guard let k = key(p) else { unhandled.insert(p); continue }
            MainActor.assumeIsolated {
                stopRepeat()
                held = k; repeats = 0
                let used = Remote.shared.dispatch(KeyEvent(key: k, phase: .down))
                if k == .back && !used { passedThrough.insert(p.type); unhandled.insert(p) }
                else if k != .back { startRepeat(k) }
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for p in presses {
            guard let k = key(p) else { unhandled.insert(p); continue }
            if passedThrough.remove(p.type) != nil { unhandled.insert(p); continue }
            MainActor.assumeIsolated {
                if held == k { stopRepeat() }
                _ = Remote.shared.dispatch(KeyEvent(key: k, phase: .up, repeatCount: repeats))
            }
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        stopRepeat()
        super.pressesCancelled(presses, with: event)
    }

    /// Android repeats a held key after ~400 ms, then every ~50 ms; a slower rate keeps lists controllable here.
    private func startRepeat(_ k: Key) {
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.held == k else { return }
                self.fire(k)
                self.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { if let self, self.held == k { self.fire(k) } }
                }
            }
        }
    }

    @MainActor private func fire(_ k: Key) {
        repeats += 1
        _ = Remote.shared.dispatch(KeyEvent(key: k, phase: .down, repeatCount: repeats))
    }

    private func stopRepeat() { repeatTimer?.invalidate(); repeatTimer = nil; held = nil }

    /// Swipes on the Siri Remote's touch surface: one arrow tap per ~step of travel, the way the focus engine moves.
    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        let step: CGFloat = 180
        switch g.state {
        case .began: panSteps = (0, 0)
        case .changed:
            let t = g.translation(in: self)
            let sx = Int(t.x / step), sy = Int(t.y / step)
            MainActor.assumeIsolated {
                // one axis at a time, the dominant one
                if abs(t.x) > abs(t.y) {
                    while panSteps.x != sx { let d = sx > panSteps.x ? 1 : -1; panSteps.x += d; tap(d > 0 ? .right : .left) }
                } else {
                    while panSteps.y != sy { let d = sy > panSteps.y ? 1 : -1; panSteps.y += d; tap(d > 0 ? .down : .up) }
                }
                // Parallax: the travel left inside this step tilts the focused tile toward where the thumb is going;
                // when focus hops, the remainder drops back near 0, as the tvOS focus engine's tilt does.
                Tilt.shared.set(Double((t.x - CGFloat(panSteps.x) * step) / step),
                                Double((t.y - CGFloat(panSteps.y) * step) / step))
            }
        case .ended, .cancelled, .failed:
            MainActor.assumeIsolated { Tilt.shared.release() }
        default: break
        }
    }

    @MainActor private func tap(_ k: Key) {
        _ = Remote.shared.dispatch(KeyEvent(key: k, phase: .down, fromSwipe: true))
        _ = Remote.shared.dispatch(KeyEvent(key: k, phase: .up, fromSwipe: true))
    }

    // MARK: text

    @MainActor
    func editText(_ initial: String, title: String, secure: Bool, keyboard: UIKeyboardType) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            textDone = { c.resume(returning: $0) }
            field.text = initial
            field.placeholder = title
            field.isSecureTextEntry = secure
            field.keyboardType = keyboard
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            if !field.becomeFirstResponder() {
                NSLog("HouseTV: keyboard didn't open"); let done = textDone; textDone = nil; done?(nil)
            }
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField, reason: UITextField.DidEndEditingReason) {
        let done = textDone; textDone = nil
        done?(textField.text)
        DispatchQueue.main.async { self.setNeedsFocusUpdate(); self.updateFocusIfNeeded() }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder(); return true }
}
