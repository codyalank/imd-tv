import Foundation

/// Server → client messages on /ws/events.
public enum RelayEvent: Equatable {
    /// `variants`: a movie's pictures ("4k", "1080"); empty for TV channels and music.
    case switchChannel(channel: String, generation: Int, logoUrl: String?, music: Bool, variants: [String])
    case stop
    /// `variant`: which movie picture the relay wants this room to play ("4k" / "1080").
    case room(roomId: String, name: String, offsetMs: Double, variant: String?)
    /// nil = house delay unknown (just after a switch).
    case delay(targetMs: Double?)
    case error(code: String, detail: String)
    /// The movie/episode state (nil once the house leaves the movie).
    case vod(VodInfo?)
    case unknown(type: String)
}

/// What a TV shows for a movie: Paused, "Up next", the next-episode countdown.
public struct VodInfo: Equatable {
    public struct NextUp: Equatable {
        public let title: String?
        public let season: Int?
        public let episode: Int?
        /// Wall-clock ms when the next episode starts; nil = no countdown.
        public let countdownUntilMs: Double?
        /// No stream like the last one: the house waits for a pick on the controller.
        public let needsPick: Bool

        public init(title: String?, season: Int?, episode: Int?, countdownUntilMs: Double?, needsPick: Bool) {
            self.title = title; self.season = season; self.episode = episode
            self.countdownUntilMs = countdownUntilMs; self.needsPick = needsPick
        }

        /// "S1 E2 · Cat's in the Bag…"
        public var label: String {
            let se = [season.map { "S\($0)" }, episode.map { "E\($0)" }].compactMap { $0 }.joined(separator: " ")
            return [se.isEmpty ? nil : se, title].compactMap { $0 }.joined(separator: " · ")
        }
    }

    public let paused: Bool
    public let title: String
    public let positionS: Double
    public let durationS: Double?
    public let nextUp: NextUp?

    public init(paused: Bool, title: String, positionS: Double, durationS: Double?, nextUp: NextUp?) {
        self.paused = paused; self.title = title; self.positionS = positionS
        self.durationS = durationS; self.nextUp = nextUp
    }

    /// "1:21:03 of 2:16:18"
    public var progress: String {
        func hms(_ s: Double) -> String {
            let t = Int(max(0, s)), h = t / 3600, m = t % 3600 / 60, sec = t % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        }
        return durationS.map { "\(hms(positionS)) of \(hms($0))" } ?? hms(positionS)
    }
}

/// `music`: the house is on music; the picture comes over HLS, the sound from Snapcast.
public struct Channel: Equatable {
    public let name: String
    public let logoUrl: String?
    public let music: Bool
    public init(name: String, logoUrl: String?, music: Bool = false) {
        self.name = name; self.logoUrl = logoUrl; self.music = music
    }
}

public struct RelayStatus: Equatable {
    public let current: Channel?
    public let generation: Int
    public let ingestRunning: Bool
    public let houseDelayMs: Double?
    /// Where this room's Snapcast client connects; nil on relays without music.
    public let snapcastHost: String?
    public let snapcastPort: Int
    /// The playing movie's pictures; empty when a TV channel or music is on.
    public var variants: [String] = []
    /// The movie's state (paused, next up); nil when no movie is on.
    public var vod: VodInfo? = nil
}

public struct RoomRecord: Equatable {
    public let id: String
    public let name: String
    public let kind: String
    public let offsetMs: Double
    public init(id: String, name: String, kind: String, offsetMs: Double) {
        self.id = id; self.name = name; self.kind = kind; self.offsetMs = offsetMs
    }
}

public struct ProtocolError: Error, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public enum RelayProtocol {
    public static let kind = "tvos"

    public static func hello(roomId: String, name: String, caps: [String: Any]? = nil) -> String {
        var o: [String: Any] = ["type": "hello", "room_id": roomId, "name": name, "kind": kind]
        if let caps { o["caps"] = caps }
        return encode(o)
    }

    /// The playlist to load: this room's picture when the movie has it, the movie's last (1080p)
    /// picture otherwise, and the master (which every TV channel uses) when nothing is pinned.
    public static func playlistPath(variants: [String], preferred: String?) -> String {
        guard let last = variants.last else { return "/hls/live.m3u8" }
        let v = preferred.flatMap { variants.contains($0) ? $0 : nil } ?? last
        return "/hls/v_\(v).m3u8"
    }

    public static func report(syncErrMs: Double, latencyMs: Double, rate: Double) -> String {
        encode(["type": "report", "sync_err_ms": syncErrMs, "latency_ms": latencyMs, "rate": rate])
    }

    public static func timeRequest(t0Ms: Double) -> String { encode(["t0": t0Ms]) }

    /// (t0, server) or nil if the frame isn't a time reply.
    public static func parseTimeReply(_ text: String) -> (t0: Double, server: Double)? {
        guard let o = object(text), let t0 = num(o["t0"]), let s = num(o["server"]) else { return nil }
        return (t0, s)
    }

    /// nil for non-JSON frames; throws for a known event missing its fields.
    public static func parseEvent(_ text: String) throws -> RelayEvent? {
        guard let o = object(text) else { return nil }
        let type = o["type"] as? String ?? ""
        func bad() -> ProtocolError { ProtocolError("bad event \(text.prefix(200))") }
        switch type {
        case "switch":
            guard let ch = o["channel"] as? String, let gen = num(o["generation"]) else { throw bad() }
            return .switchChannel(channel: ch, generation: Int(gen), logoUrl: str(o["logo_url"]),
                                  music: o["music"] as? Bool ?? false,
                                  variants: (o["variants"] as? [String]) ?? [])
        case "stop":
            return .stop
        case "room":
            guard let id = o["room_id"] as? String, let name = o["name"] as? String,
                  let off = num(o["offset_ms"]) else { throw bad() }
            return .room(roomId: id, name: name, offsetMs: off, variant: str(o["variant"]))
        case "delay":
            return .delay(targetMs: num(o["target_ms"]))
        case "error":
            return .error(code: o["error"] as? String ?? "", detail: o["detail"] as? String ?? "")
        case "vod":
            return .vod(vodInfo(o))
        default:
            return .unknown(type: type)
        }
    }

    /// A relay vod object ({"active", "paused", "title", "next_up", …}) → VodInfo; nil when inactive.
    public static func vodInfo(_ o: [String: Any]?) -> VodInfo? {
        guard let o, o["active"] as? Bool == true else { return nil }
        let up = (o["next_up"] as? [String: Any]).map {
            VodInfo.NextUp(title: str($0["title"]), season: num($0["s"]).map { Int($0) },
                           episode: num($0["e"]).map { Int($0) }, countdownUntilMs: num($0["countdown_until_ms"]),
                           needsPick: $0["needs_pick"] as? Bool ?? false)
        }
        var title = str(o["title"]) ?? ""
        if let show = str(o["show_title"]), let s = num(o["s"]), let e = num(o["e"]) {
            title = "\(show) · S\(Int(s)) E\(Int(e))" + (str(o["episode_title"]).map { " · \($0)" } ?? "")
        }
        return VodInfo(paused: o["paused"] as? Bool ?? false, title: title,
                       positionS: num(o["position_s"]) ?? 0, durationS: num(o["duration_s"]), nextUp: up)
    }

    public static func parseStatus(_ data: Data) throws -> RelayStatus {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProtocolError("bad status: \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        var current: Channel?
        if let c = o["current"] as? [String: Any] {
            guard let name = c["name"] as? String else { throw ProtocolError("bad status: current without name") }
            current = Channel(name: name, logoUrl: str(c["logo_url"]), music: c["music"] as? Bool ?? false)
        }
        let snap = o["snapcast"] as? [String: Any]
        let vod = o["vod"] as? [String: Any]
        return RelayStatus(
            current: current,
            generation: Int(num(o["generation"]) ?? 0),
            ingestRunning: o["ingest_running"] as? Bool ?? false,
            houseDelayMs: num(o["house_delay_ms"]),
            snapcastHost: str(snap?["host"]),
            snapcastPort: Int(num(snap?["port"]) ?? 1704),
            variants: (vod?["active"] as? Bool ?? false) ? (vod?["variants"] as? [String] ?? []) : [],
            vod: vodInfo(vod)
        )
    }

    public static func parseRoom(_ data: Data) throws -> RoomRecord {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = o["id"] as? String, let name = o["name"] as? String,
              let kind = o["kind"] as? String, let off = num(o["offset_ms"]) else {
            throw ProtocolError("bad room: \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        return RoomRecord(id: id, name: name, kind: kind, offsetMs: off)
    }

    /// Relay error body {"error": code, "detail": text}; nil if it isn't one.
    public static func parseError(_ data: Data) -> (code: String, detail: String)? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = o["error"] as? String else { return nil }
        return (code, o["detail"] as? String ?? code)
    }

    // MARK: helpers

    static func object(_ text: String) -> [String: Any]? {
        guard let d = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// JSON number → Double; nil for null/missing/non-numbers (Bools excluded).
    static func num(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }

    static func str(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    static func encode(_ o: [String: Any]) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: d, as: UTF8.self)
    }
}
