import Foundation
import UIKit
import IMDKit

/// The user's channel and category edits, one `PlaylistEdits` per playlist (IMDKit/Live/PlaylistEdits.swift). In
/// UserDefaults like UserStore — the one place on tvOS that is never purged (Caches is; Application Support isn't
/// writable on Apple TV) — one key per playlist, "channelEdits.v1.<providerId>", holding the edits as JSON.
@MainActor
final class EditsStore: ObservableObject {
    /// Bumped on every change, so lists rebuild.
    @Published private(set) var revision = 0
    private var cache: [String: PlaylistEdits] = [:]
    private let defaults = UserDefaults.standard
    static let prefix = "channelEdits.v1."

    init(migrating user: UserStore) {
        // Hidden / renamed / renumbered channels and hidden categories lived in UserStore, keyed "provider\u{1}remoteId".
        let legacy = user.takeLegacyEdits()
        var by: [String: PlaylistEdits] = [:]
        func split(_ k: String) -> (String, String)? {
            let p = k.split(separator: "\u{1}", maxSplits: 1).map(String.init)
            return p.count == 2 ? (p[0], p[1]) : nil
        }
        for k in legacy.hidden { if let (p, r) = split(k) { by[p, default: edits(p)].hidden.insert(r) } }
        for (k, v) in legacy.names { if let (p, r) = split(k) { by[p, default: edits(p)].names[r] = v } }
        for (k, v) in legacy.numbers { if let (p, r) = split(k) { by[p, default: edits(p)].numbers[r] = v } }
        for k in legacy.hiddenCategories { if let (p, r) = split(k) { by[p, default: edits(p)].editCategory(.live, r) { $0.hidden = true } } }
        for (p, e) in by { set(p, e) }
    }

    func edits(_ provider: String) -> PlaylistEdits {
        if let e = cache[provider] { return e }
        var e = PlaylistEdits()
        if let d = defaults.data(forKey: Self.prefix + provider) {
            do { e = try JSONDecoder().decode(PlaylistEdits.self, from: d) } catch { NSLog("HouseTV: channel edits of %@ unreadable: %@", provider, "\(error)") }
        }
        cache[provider] = e
        return e
    }

    func update(_ provider: String, _ f: (inout PlaylistEdits) -> Void) {
        var e = edits(provider)
        let before = e
        f(&e)
        if e != before { set(provider, e) }
    }

    /// Replaces a playlist's edits (a sync mirror or restore).
    func set(_ provider: String, _ e: PlaylistEdits) {
        cache[provider] = e
        do {
            let d = try JSONEncoder().encode(e)
            if d.count > 300_000 { NSLog("HouseTV: channel edits of %@ are %d bytes", provider, d.count) }
            if e == PlaylistEdits() { defaults.removeObject(forKey: Self.prefix + provider) } else { defaults.set(d, forKey: Self.prefix + provider) }
        } catch { NSLog("HouseTV: channel edits not saved: %@", "\(error)") }
        revision += 1
    }

    func remove(_ provider: String) {
        cache[provider] = nil
        defaults.removeObject(forKey: Self.prefix + provider)
        revision += 1
    }
}

/// Parental controls' PIN and unlocks (data/parental/Parental.kt ParentalGate): asks for the PIN, and remembers an
/// unlock per Settings › Parental controls › Unlock for (until the app closes, every time, or this programme).
@MainActor
final class ParentalGate {
    static let shared = ParentalGate()
    private var appOpen = false
    private var openUntil: [String: Int64] = [:]
    var settings: () -> AppSettings = { AppSettings() }

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ParentalGate.shared.relock() }
        }
    }

    /// The PIN (or the backup word); false when cancelled or wrong.
    func askPin() async -> Bool {
        let s = settings()
        guard let t = await Remote.shared.editText("", title: S.s("live_parental_pin"), secure: true, keyboard: .numberPad) else { return false }
        if Pin.matches(t, s.parentalPin) || Pin.matches(t, s.parentalWord) { return true }
        Menus.shared.show(MenuSpec(title: S.s("set_b_parental_bad_pin"), items: [.init(label: S.s("set_a_ok")) { Menus.shared.close() }]))
        return false
    }

    /// Whether locked content `key` may play now; `ask` false (autoplay while scrolling) never asks. `until`: a Per
    /// programme unlock's end.
    func allow(_ locked: Bool, key: String, until: Int64, ask: Bool) async -> Bool {
        guard locked else { return true }
        let s = settings()
        switch s.unlockFor {
        case .APP: if appOpen { return true }
        case .PROGRAMME: if (openUntil[key] ?? 0) > nowMs() { return true }
        case .EVERY_TIME: break
        }
        guard ask, await askPin() else { return false }
        switch s.unlockFor { case .APP: appOpen = true; case .PROGRAMME: openUntil[key] = until; case .EVERY_TIME: break }
        return true
    }

    /// Leaving the app ends an "until the app closes" unlock.
    func relock() { appOpen = false; openUntil = [:] }
}
