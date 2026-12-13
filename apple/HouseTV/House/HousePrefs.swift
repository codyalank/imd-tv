import Foundation
import os

/// House Channel's log (the HC app's `log`; renamed so it can't shadow Foundation's `log()` across the app).
let houseLog = Logger(subsystem: "net.codylab.housetv", category: "house")

/// Persistent per-TV settings (port of the HC app's Prefs, same UserDefaults keys). The room id is generated once
/// and never changes, so the relay keeps this room's name and calibrated offset across app updates.
final class HousePrefs {
    static let defaultServer = "https://housechannel.codylab.net"
    /// Tried after the default name: direct to CT129 (the firewall allows :8000 from every VLAN).
    static let fallbackServer = "http://10.0.0.129:8000"

    private let d = UserDefaults.standard

    var roomId: String {
        if let id = d.string(forKey: "room_id") { return id }
        let id = UUID().uuidString.lowercased()
        d.set(id, forKey: "room_id")
        return id
    }

    /// nil until the first visit to House (or launch-argument provisioning) has named the room.
    var roomName: String? {
        get { d.string(forKey: "room_name") }
        set { d.set(newValue, forKey: "room_name") }
    }

    /// Manual server override; nil = default name, then the direct fallback.
    var serverOverride: String? {
        get { d.string(forKey: "server").flatMap { $0.isEmpty ? nil : $0 } }
        set {
            let v = newValue?.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            d.set((v?.isEmpty ?? true) ? nil : v, forKey: "server")
        }
    }

    /// Open straight into House when the app starts (Android HousePrefs.openOnStart).
    var openOnStart: Bool {
        get { d.bool(forKey: "open_on_start") }
        set { d.set(newValue, forKey: "open_on_start") }
    }

    /// Follower-only mode: this box has no local provider of its own and only mirrors the house. The first-run screen
    /// is a two-field "Relay URL + Room name" instead of the Add-playlist flow, and Live/Movies/Series/Search/Sports
    /// are hidden — only House and Settings are reachable. A user who adds a playlist later gets the full UI back
    /// (zero providers alone is treated as follower-only; `follower_only` persists an explicit choice or launch arg).
    var followerOnly: Bool {
        get { d.bool(forKey: "follower_only") }
        set { d.set(newValue, forKey: "follower_only") }
    }

    /// Developer provisioning (Android `--es room_id … --es room_name … --es server …`): launch arguments
    /// `-house_room_id <uuid> -house_room_name Bar -house_server http://…`. Room id and name only apply to an unnamed
    /// TV, so it can't hijack a configured room; the server always applies. Argument-domain values are volatile, so
    /// they're written to the persistent keys explicitly. `-follower_only YES` forces follower-only even when a
    /// playlist is already saved (same shape as the other launch flags).
    static func provisionFromLaunchArguments() {
        let d = UserDefaults.standard
        let args = ProcessInfo.processInfo.arguments
        func arg(_ k: String) -> String? {
            guard args.contains("-" + k), let v = d.string(forKey: k)?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
            return v
        }
        let p = HousePrefs()
        if let server = arg("house_server") { p.serverOverride = server; houseLog.info("provisioned server \(server, privacy: .public)") }
        if p.roomName == nil, let name = arg("house_room_name") {
            if let id = arg("house_room_id"), id.count <= 64 { d.set(id, forKey: "room_id") }
            p.roomName = String(name.prefix(40))
            houseLog.info("provisioned room \(name, privacy: .public)")
        }
        // `-follower_only YES|NO`: honour alongside the other launch flags. Explicit NO clears a prior override.
        if args.contains("-follower_only"), let raw = d.string(forKey: "follower_only")?.trimmingCharacters(in: .whitespaces) {
            let on = ["YES", "yes", "true", "1"].contains(raw)
            p.followerOnly = on
            houseLog.info("provisioned follower_only \(on, privacy: .public)")
        }
    }
}
