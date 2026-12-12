import SwiftUI
import TVServices
import IMDKit

/// Leaves the Top Shelf its snapshot (#67's home screen cards, home/WatchNext.kt): the last channel and Continue watching.
/// Written when the app leaves the foreground, the only time the Top Shelf shows. Nothing with Parental controls on: locked
/// channels and films would show on the home screen. Media-server posters carry their token (see topShelfImage).
@MainActor
enum TopShelfWriter {
    private static var defaults: UserDefaults? { UserDefaults(suiteName: TOP_SHELF_GROUP) }
    private static var folder: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: TOP_SHELF_GROUP) }
    private static var logoTask: Task<Void, Never>?

    static func publish(app: AppModel, live: LiveModel) {
        let s = app.settings
        var snap = TopShelfSnapshot(liveTitle: S.s("vod_nav_live"), vodTitle: S.s("vod_continue_watching"))
        var logo: String?
        if !s.parentalOn {
            if s.homeLive, let ch = live.lastChannel(), !ch.locked {
                logo = topShelfImage(ch.logo)
                snap.live = [TopShelfCard(title: ch.name, image: cachedSquare(logo) ?? logo, square: true, link: TopShelfTarget.live.url.absoluteString)]
            }
            if s.homeVod {
                snap.vod = topShelfVodCards(progressRows(app.user), now: nowMs()) { id in
                    app.providers.first { $0.id == id }.flatMap { app.login(for: $0) }
                }
            }
        }
        write(snap)
        // Wide logos would be cropped on the square card: fitted on a square once (as 581efe0), then written again.
        if let logo, cachedSquare(logo) == nil, let dir = folder {
            logoTask?.cancel()
            let bg = UIApplication.shared.beginBackgroundTask(withName: "topshelf-logo")
            logoTask = Task {
                defer { UIApplication.shared.endBackgroundTask(bg) }
                guard let u = URL(string: logo), let (data, _) = try? await URLSession.shared.data(from: u), let img = UIImage(data: data),
                      let png = squared(img).pngData() else { return }
                for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.hasPrefix("topshelf-live-") {
                    try? FileManager.default.removeItem(at: f)
                }
                guard (try? png.write(to: dir.appendingPathComponent(squareName(logo)))) != nil, !Task.isCancelled else { return }
                snap.live = snap.live.map { var c = $0; c.image = cachedSquare(logo) ?? c.image; return c }
                write(snap)
            }
        }
    }

    /// Movies and episodes with a saved position, keys "provider\u{1}kind\u{1}remoteId\u{1}episode".
    private static func progressRows(_ user: UserStore) -> [TopShelfProgress] {
        user.data.progress.compactMap { k, v in
            let p = k.components(separatedBy: "\u{1}")
            guard p.count == 4, let kind = Kind(rawValue: p[1]) else { return nil }
            return TopShelfProgress(provider: p[0], kind: kind, remoteId: p[2], positionMs: v.positionMs, durationMs: v.durationMs,
                                    at: Int64(v.at * 1000), completed: v.watched, title: v.title, poster: v.poster)
        }
    }

    private static func write(_ snap: TopShelfSnapshot) {
        guard let d = defaults, let data = try? JSONEncoder().encode(snap), d.data(forKey: TOP_SHELF_KEY) != data else { return }
        d.set(data, forKey: TOP_SHELF_KEY)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// A new name per logo: the Top Shelf caches pictures by address.
    private static func squareName(_ logo: String) -> String { "topshelf-live-\(UInt32(bitPattern: stableHash(logo))).png" }
    private static func cachedSquare(_ logo: String?) -> String? {
        guard let logo, let f = folder?.appendingPathComponent(squareName(logo)), FileManager.default.fileExists(atPath: f.path) else { return nil }
        return f.absoluteString
    }

    /// The logo fitted inside 80 % of a 400 px square, centred on a clear background.
    private static func squared(_ img: UIImage) -> UIImage {
        let size: CGFloat = 400, box = size * 0.8
        let scale = min(box / max(img.size.width, 1), box / max(img.size.height, 1))
        let w = img.size.width * scale, h = img.size.height * scale
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: f).image { _ in
            img.draw(in: CGRect(x: (size - w) / 2, y: (size - h) / 2, width: w, height: h))
        }
    }
}
