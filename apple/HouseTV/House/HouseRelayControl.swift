import Foundation
import HouseChannelKit

/// One entry of the relay's /api/channels; `index` is what /api/switch takes (Android house/RelayClient.kt RelayChannel).
struct RelayChannel: Identifiable, Equatable {
    let index: Int
    let name: String
    let number: String?
    let logoUrl: String?
    let now: String?
    var id: Int { index }
}

/// The controller half (House TV): what the relay's control page does, from the remote. Port of the Android fork's
/// RelayClient controller calls; kept out of HouseChannelKit, which is a verbatim copy.
extension RelayClient {
    /// The relay's own channel list (its M3U, e.g. Dispatcharr's), in relay order: index = switch index.
    func channels() async throws -> [RelayChannel] {
        let d = try await call(URLRequest(url: url("/api/channels")))
        guard let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
            throw ProtocolError("bad channel list")
        }
        func str(_ v: Any?) -> String? {
            switch v {
            case let s as String: return s.isEmpty ? nil : s
            case let n as NSNumber: return n.stringValue
            default: return nil
            }
        }
        return try a.enumerated().map { i, o in
            guard let name = o["name"] as? String else { throw ProtocolError("bad channel list: no name at \(i)") }
            return RelayChannel(index: i, name: name, number: str(o["number"]), logoUrl: str(o["logo_url"]),
                                now: str((o["now"] as? [String: Any])?["title"]))
        }
    }

    /// Switch the whole house to the relay's channel `index` (never a raw URL: the relay owns the provider).
    func switchHouse(_ index: Int) async throws { _ = try await post("/api/switch", ["index": index]) }

    /// Switch the whole house to any stream (a channel from this app's own playlists); the relay ingests `url` itself.
    func switchHouseTo(name: String, url streamUrl: String) async throws {
        _ = try await post("/api/switch", ["url": streamUrl, "name": name])
    }

    /// Turn the house channel off for every room.
    func stopHouse() async throws { _ = try await post("/api/stop", [:]) }

    /// Movie controls: pause, resume, skip (+deltaS).
    func vodControl(_ action: String, deltaS: Double? = nil) async throws {
        var b: [String: Any] = ["action": action]
        if let deltaS { b["delta_s"] = deltaS }
        _ = try await post("/api/vod/control", b)
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> Data {
        var r = URLRequest(url: url(path))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await call(r)
    }

    /// A relay to talk to from outside House (Watch on the whole house): the saved server, else the default name, then
    /// the direct fallback — the first that answers /api/status.
    static func resolve(session: URLSession = .shared) async -> RelayClient? {
        let candidates = HousePrefs().serverOverride.map { [$0] } ?? [HousePrefs.defaultServer, HousePrefs.fallbackServer]
        for base in candidates {
            let c = RelayClient(base: base, session: session)
            do { _ = try await c.status(); return c } catch {
                houseLog.warning("relay probe failed: \(base, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        return nil
    }
}
