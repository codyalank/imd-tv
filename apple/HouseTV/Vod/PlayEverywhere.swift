import Foundation
import HouseChannelKit
import IMDKit

extension RelayClient {
    /// A movie/episode this app picked, played on the house the relay's movie way (paced, pause/seek, picture per
    /// room) — Android RelayClient.playUrl. `subtitles` is "auto" (English, burned in) or "off".
    func playUrl(_ streamUrl: String, type: String, id: String?, title: String, positionS: Double, subtitles: String) async throws {
        var b: [String: Any] = [
            "url": streamUrl, "type": type, "title": title, "position_s": positionS, "subtitles": subtitles,
        ]
        if let id { b["id"] = id }
        var r = URLRequest(url: url("/api/vod/play_url"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: b)
        _ = try await call(r)
    }
}

extension VodModel {
    /// Detail page's Play everywhere (Android VodViewModel.playEverywhere / offer): a small menu to pick which copy
    /// (the relay's add-on list, best first, or this playlist's) and then subtitles; on OK the house plays it and
    /// this TV stops.
    func playEverywhere(_ url: String, item: VodTitle, episode: String = "", title: String, startMs: Int64,
                        state: AppState, season: Int? = nil, number: Int? = nil) {
        guard let app, let p = provider else { return }
        let type: String = item.kind == .series ? "series" : "movie"
        let pos = Double(startMs) / 1000
        let playlistName = p.name
        let loadingId = UUID()
        let userAgent = p.userAgent
        let login = app.login(for: p)
        Menus.shared.show(MenuSpec(id: loadingId, title: "Play everywhere · \(title)",
                                   items: [.init(label: "Finding copies…", enabled: false) { }]))
        Task { @MainActor in
            guard let c = await RelayClient.resolve() else {
                return Self.say("House Channel: no relay set (House settings › server)")
            }
            // The stremio id (own) if the URL carries one, else a search by name/year for a hit of the same type.
            let rid = await relayId(c, url: url, item: item, season: season, number: number, type: type)
            let streams: [RelayStream] = await {
                guard let r = rid else { return [] }
                return (try? await c.streams(type: type, id: r)) ?? []
            }()

            // Build the picker rows: up to 30 add-on copies, then "This copy (<playlist>)".
            var rows: [MenuSpec.Item] = streams.prefix(30).map { s in
                let suffix = s.ready ? "  ⚡" : ""
                return MenuSpec.Item(label: s.label + suffix) {
                    Self.chooseCaptions { subs in
                        if let err = await Self.callRelay(op: { try await c.playStream(sid: s.sid, positionS: pos, subtitles: subs) }) {
                            Self.say("House Channel: \(err)")
                        } else {
                            Self.done(state: state, title: title)
                        }
                    }
                }
            }
            rows.append(MenuSpec.Item(label: "This copy (\(playlistName))") {
                Self.chooseCaptions { subs in
                    // own(): Stremio → first add-on direct link; else the saved link with login filled in.
                    var link = url
                    if MediaPlayer.needsResolving(link), let resolve = MediaPlayer.shared.resolveLink {
                        do { link = try await resolve(link) } catch { return Self.say(S.s("vod_stremio_no_stream")) }
                    }
                    let real = streamRequest(link, userAgent: userAgent, login: login).url
                    guard real.hasPrefix("http") else {
                        return Self.say("House Channel can't play this source (not a web link)")
                    }
                    let relayId = rid?.hasPrefix("tt") == true ? rid : nil
                    if let err = await Self.callRelay(op: {
                        try await c.playUrl(real, type: type, id: relayId, title: title, positionS: pos, subtitles: subs)
                    }) {
                        Self.say("House Channel: \(err)")
                    } else {
                        Self.done(state: state, title: title)
                    }
                }
            })
            // If the user already dismissed the loading menu, don't pop it back up.
            guard Menus.shared.stack.contains(where: { $0.id == loadingId }) else { return }
            Menus.shared.replace(loadingId, with: MenuSpec(id: loadingId, title: "Play everywhere · \(title)", items: rows))
        }
    }

    /// The relay's id for `item` (Stremio items carry it; others are looked up by name + year), episodes "id:s:e".
    /// Android VodViewModel.relayId.
    private func relayId(_ c: RelayClient, url: String, item: VodTitle, season: Int?, number: Int?, type: String) async -> String? {
        let own: String? = {
            if url.hasPrefix(STREMIO_PLAY) {
                // "stremio:<type>/<id>" or "stremio:<type>/<id>:s:e" → "<id>"
                let rest = String(url.dropFirst(STREMIO_PLAY.count))
                guard let slash = rest.firstIndex(of: "/") else { return nil }
                let after = rest[rest.index(after: slash)...]
                return String(after.split(separator: ":").first ?? "")
            }
            let r = item.remoteId
            return (r.hasPrefix("tt") || r.hasPrefix("tmdb:")) ? r : nil
        }()
        let base: String?
        if let own, !own.isEmpty {
            base = own
        } else {
            let (name, year) = cleanRelayTitle(name: item.name, year: item.year)
            let hits = (try? await c.searchTitles(name))?.filter { $0.type == type } ?? []
            let eq: (String, String) -> Bool = { $0.caseInsensitiveCompare($1) == .orderedSame }
            base = (hits.first(where: { year != nil && $0.year == year && eq($0.name, name) })
                ?? hits.first(where: { eq($0.name, name) })
                ?? hits.first(where: { year != nil && $0.year == year }))?.id
        }
        guard let base else { return nil }
        if type == "series", let s = season, let n = number { return "\(base):\(s):\(n)" }
        return base
    }

    /// Captions picker (Android parity: "Off" / "English (burned in)"). Each option closes itself and runs `go(subs)`.
    @MainActor
    private static func chooseCaptions(go: @escaping @MainActor (String) async -> Void) {
        let items: [MenuSpec.Item] = [
            .init(label: "Off") { Menus.shared.close(); Task { @MainActor in await go("off") } },
            .init(label: "English (burned in)") { Menus.shared.close(); Task { @MainActor in await go("auto") } },
        ]
        Menus.shared.push(MenuSpec(title: "Subtitles", items: items))
    }

    /// Runs the relay call; returns a display string on failure, nil on success.
    private static func callRelay(op: () async throws -> Void) async -> String? {
        do { try await op(); return nil }
        catch let e as RelayError { return e.detail.isEmpty ? e.code : e.detail }
        catch let e as ProtocolError { return e.description }
        catch { return "\(error)" }
    }

    @MainActor
    private static func say(_ text: String) {
        Menus.shared.show(MenuSpec(title: text, items: [.init(label: "OK") { Menus.shared.close() }]))
    }

    @MainActor
    private static func done(state: AppState, title: String) {
        MediaPlayer.shared.stop()
        state.selectTab(.HOUSE)
        NSLog("HouseTV: play everywhere: %@", title)
    }
}
