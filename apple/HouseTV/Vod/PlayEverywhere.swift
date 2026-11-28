import Foundation
import IMDKit

extension RelayClient {
    /// A movie/episode this app picked, played on the house the relay's movie way (paced, pause/seek, picture per
    /// room) — Android RelayClient.playUrl.
    func playUrl(_ streamUrl: String, type: String, id: String?, title: String, positionS: Double) async throws {
        var b: [String: Any] = ["url": streamUrl, "type": type, "title": title, "position_s": positionS]
        if let id { b["id"] = id }
        var r = URLRequest(url: url("/api/vod/play_url"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: b)
        _ = try await call(r)
    }
}

extension VodModel {
    /// Detail page's Play everywhere (VodViewModel.playEverywhere): the link with the login filled in goes to the relay,
    /// this TV's player stops and House opens, so this room joins the house movie.
    func playEverywhere(_ url: String, item: VodTitle, episode: String = "", title: String, startMs: Int64, state: AppState) {
        guard let app, let p = provider else { return }
        let type = item.kind == .series ? "series" : "movie"
        let id = url.hasPrefix(STREMIO_PLAY) ? String(url.dropFirst(STREMIO_PLAY.count).split(separator: "/").last ?? "") : nil
        Task {
            // Resolve as Play would: Stalker's create_link, Stremio's first source, then the login filled in.
            var link = url
            if MediaPlayer.needsResolving(url), let resolve = MediaPlayer.shared.resolveLink {
                do { link = try await resolve(url) } catch { return Self.say(S.s("vod_stremio_no_stream")) }
            }
            let real = streamRequest(link, userAgent: p.userAgent, login: app.login(for: p)).url
            guard real.hasPrefix("http") else { return Self.say("House Channel can't play this source (not a web link)") }
            guard let c = await RelayClient.resolve() else { return Self.say("House Channel: can't reach the relay") }
            do {
                try await c.playUrl(real, type: type, id: id?.hasPrefix("tt") == true ? id : nil, title: title, positionS: Double(startMs) / 1000)
                NSLog("HouseTV: play everywhere: %@", title)
                MediaPlayer.shared.stop()
                state.selectTab(.HOUSE)
            } catch {
                NSLog("HouseTV: play everywhere failed: %@", "\(error)")
                Self.say("House Channel: \(error)")
            }
        }
    }

    private static func say(_ text: String) {
        Menus.shared.show(MenuSpec(title: text, items: [.init(label: "OK") { Menus.shared.close() }]))
    }
}
