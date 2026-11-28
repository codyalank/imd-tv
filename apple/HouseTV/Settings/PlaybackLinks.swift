import Foundation
import UIKit
import IMDKit

/// Saved links that only become a stream at play time, and this install's media-server identity
/// (Android AppContainer.sourceFor / StreamResolver). MediaPlayer.play calls `resolvePlayLink` for `stalker://` and
/// `stremio:` links (live, movies, series and House alike).
extension AppModel {
    /// Kept once per install: Plex lists this TV under Authorised devices by it, Jellyfin / Emby sessions too.
    static var mediaDevice: MediaServerDevice {
        let d = UserDefaults.standard
        let id: String
        if let s = d.string(forKey: "media.clientId") { id = s } else {
            id = (UIDevice.current.identifierForVendor ?? UUID()).uuidString.lowercased()
            d.set(id, forKey: "media.clientId")
        }
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return MediaServerDevice(clientId: id, deviceName: "Apple TV", version: v, product: "House TV")
    }

    /// The real stream for a saved link: `stalker://` through the portal's create_link (StalkerLinks), `stremio:` through
    /// the playlist's add-ons (first direct link). Anything else comes back unchanged.
    func resolvePlayLink(_ link: String) async throws -> String {
        if isStalkerLink(link) { return try await stalkerLinks.resolve(link) }
        guard link.hasPrefix(STREMIO_PLAY) else { return link }
        // A stremio: link holds no playlist id: the Movies/Series tab's playlist when it is Stremio, else the first one.
        let vodId = VodModel.shared.provider?.id
        let candidates = providers.filter { $0.type == .stremio }.sorted { a, _ in a.id == vodId }
        for p in candidates {
            guard let src = stremioSource(p) else { continue }
            if let url = try await src.stream(link) { return url }
        }
        throw SourceError(.badResponse, S.s("vod_stremio_no_stream"))
    }

    func stremioSource(_ p: Provider) -> StremioSource? {
        if let s = stremioSources[p.id] { return s }
        guard let secret = secret(p), let s = try? makeSource(p, secret) as? StremioSource else { return nil }
        stremioSources[p.id] = s
        return s
    }
}
