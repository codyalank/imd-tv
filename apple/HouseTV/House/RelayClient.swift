import AVFoundation
import Foundation
import HouseChannelKit
import IMDKit
#if canImport(UIKit)
import UIKit
#else
import AppKit                      // scripts/sync-probe builds this file for macOS
typealias UIImage = NSImage
#endif

/// Every relay failure, typed: unreachable / decoding / the relay's own error code.
struct RelayError: Error, CustomStringConvertible {
    let code: String
    let detail: String
    static func unreachable(_ e: Error) -> RelayError { RelayError(code: "unreachable", detail: e.localizedDescription) }
    var description: String { "\(code): \(detail)" }
}

/// Local monotonic clock in ms, on the same timebase as AVAudioTime host times
/// (mach_absolute_time), so NTP steps can't move it and Snapcast can schedule against it.
func monoMs() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1000 }

/// Runs `op`, giving up after `seconds`. `onTimeout` must make `op` return (e.g. cancel its socket),
/// because a task group waits for every child.
func withTimeout<T>(_ seconds: Double, onTimeout: @escaping () -> Void = {},
                    _ op: @escaping () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await op() }
        g.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            onTimeout()
            throw RelayError(code: "timeout", detail: "no answer in \(seconds) s")
        }
        defer { g.cancelAll() }
        return try await g.next()!
    }
}

final class RelayClient {
    let base: String
    let session: URLSession

    init(base: String, session: URLSession) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
        self.session = session
    }

    func url(_ path: String) -> URL { URL(string: path.hasPrefix("http") ? path : base + path)! }

    func wsURL(_ path: String) -> URL {
        var s = url(path).absoluteString
        if s.hasPrefix("http") { s = "ws" + s.dropFirst(4) }
        return URL(string: s)!
    }

    /// "/hls/live.m3u8" (master) or a movie picture "/hls/v_4k.m3u8"; set before loadStream.
    var playlistPath = "/hls/live.m3u8"
    var playlistURL: URL { url(playlistPath) }

    var displayHost: String { base.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "") }

    func status() async throws -> RelayStatus {
        try RelayProtocol.parseStatus(try await call(URLRequest(url: url("/api/status"))))
    }

    /// True once the relay has written a playable playlist for the current ingest.
    func playlistReady() async -> Bool {
        var r = URLRequest(url: playlistURL)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, resp) = try? await session.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(decoding: d, as: UTF8.self).contains("#EXTINF")
    }

    /// PATCH /api/rooms/{id}; the relay clamps offsets to ±2000 ms and returns the stored room.
    func patchRoom(_ roomId: String, name: String? = nil, offsetMs: Double? = nil) async throws -> RoomRecord {
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if let offsetMs { body["offset_ms"] = offsetMs }
        var r = URLRequest(url: url("/api/rooms/\(roomId)"))
        r.httpMethod = "PATCH"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try RelayProtocol.parseRoom(try await call(r))
    }

    func image(_ path: String) async -> UIImage? {
        do {
            let (d, resp) = try await session.data(from: url(path))
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return UIImage(data: d)
        } catch {
            houseLog.warning("logo fetch failed \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func call(_ req: URLRequest) async throws -> Data {
        let d: Data, resp: URLResponse
        do { (d, resp) = try await session.data(for: req) } catch { throw RelayError.unreachable(error) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if let e = RelayProtocol.parseError(d) { throw RelayError(code: e.code, detail: e.detail) }
            throw RelayError(code: "http_\(code)", detail: String(decoding: d.prefix(200), as: UTF8.self))
        }
        return d
    }

    /// Clock sync over /ws/time: `n` sequential round trips; the min-RTT sample wins.
    /// nil if the socket failed or nothing came back.
    func syncClock(_ n: Int) async -> ClockSample? {
        let ws = session.webSocketTask(with: wsURL("/ws/time"))
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        var samples: [ClockSample] = []
        for _ in 0..<n {
            if Task.isCancelled { break }
            let t0 = monoMs()
            do {
                let (text, t2) = try await withTimeout(samples.isEmpty ? 5 : 2, onTimeout: { ws.cancel() }) {
                    try await ws.send(.string(RelayProtocol.timeRequest(t0Ms: t0)))
                    let m = try await ws.receive()
                    let t2 = monoMs()
                    if case .string(let s) = m { return (s, t2) }
                    return ("", t2)
                }
                if let r = RelayProtocol.parseTimeReply(text), r.t0 == t0 {
                    samples.append(ClockMath.sample(t0LocalMs: t0, serverMs: r.server, t2LocalMs: t2))
                }
            } catch {
                houseLog.warning("clock sample failed: \(String(describing: error), privacy: .public)")
                break
            }
        }
        return ClockMath.best(samples)
    }
}

/// /ws/events: sends hello first, then yields every text frame until the socket dies.
final class EventsConnection {
    private let task: URLSessionWebSocketTask

    init(client: RelayClient) { task = client.session.webSocketTask(with: client.wsURL("/ws/events")) }

    func messages(hello: String) -> AsyncThrowingStream<String, Error> {
        let task = self.task
        return AsyncThrowingStream { cont in
            let reader = Task {
                do {
                    task.resume()
                    try await task.send(.string(hello))
                    while !Task.isCancelled {
                        switch try await task.receive() {
                        case .string(let s): cont.yield(s)
                        case .data(let d): cont.yield(String(decoding: d, as: UTF8.self))
                        @unknown default: break
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in
                reader.cancel()
                task.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    func send(_ text: String) {
        task.send(.string(text)) { err in
            if let err { houseLog.debug("events send failed: \(err.localizedDescription, privacy: .public)") }
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

// MARK: - VOD: search / streams / play (Android house/RelayClient.kt VOD block)

extension RelayClient {
    /// The relay's title search (AIOStreams): (stremio id, type, name, year). GET /api/vod/search.
    func searchTitles(_ q: String) async throws -> [RelayTitle] {
        guard var comps = URLComponents(url: url("/api/vod/search"), resolvingAgainstBaseURL: false) else {
            throw ProtocolError("bad relay base URL")
        }
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let u = comps.url else { throw ProtocolError("bad search URL") }
        let d = try await call(URLRequest(url: u))
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            throw ProtocolError("bad search reply")
        }
        var out: [RelayTitle] = []
        for k in ["movie", "series"] {
            for t in (o[k] as? [[String: Any]]) ?? [] {
                guard let id = t["id"] as? String else { continue }
                let type = (t["type"] as? String) ?? k
                let name = (t["name"] as? String) ?? ""
                let year = (t["year"] as? String).flatMap { Int($0.prefix(4)) }
                out.append(RelayTitle(id: id, type: type, name: name, year: year))
            }
        }
        return out
    }

    /// Every stream the relay's add-ons have for a title ("tt…", "tmdb:…", episodes "tt…:s:e"), best first, URLs hidden.
    /// GET /api/vod/streams/{type}/{id}.
    func streams(type: String, id: String) async throws -> [RelayStream] {
        // Preserve the colons in episode ids ("tt1234567:1:2"), same as the Android client.
        let encoded = (id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)
        let u = url("/api/vod/streams/\(type)/\(encoded)")
        let d = try await call(URLRequest(url: u))
        guard let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else {
            throw ProtocolError("bad stream list")
        }
        func str(_ o: [String: Any], _ k: String) -> String? {
            if o[k] is NSNull { return nil }
            if let s = o[k] as? String { return s.isEmpty ? nil : s }
            return nil
        }
        return a.compactMap { o in
            guard let sid = o["sid"] as? String else { return nil }
            let hdr = (o["hdr"] as? [String]) ?? []
            let sizeGb: Double? = (o["size_gb"] as? Double).flatMap { $0.isNaN ? nil : $0 }
                ?? (o["size_gb"] as? NSNumber).map { $0.doubleValue }
            let label = relayStreamLabel(resolution: str(o, "resolution"), hdr: hdr, source: str(o, "source"),
                                         sizeGb: sizeGb, addon: str(o, "addon"))
            return RelayStream(sid: sid, label: label, ready: (o["ready"] as? Bool) ?? false)
        }
    }

    /// Play a stream from `streams(…)` on the house; `subtitles` is "auto" (English, burned in) or "off".
    /// POST /api/vod/play.
    func playStream(sid: String, positionS: Double, subtitles: String) async throws {
        var r = URLRequest(url: url("/api/vod/play"))
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: [
            "sid": sid, "position_s": positionS, "subtitles": subtitles
        ])
        _ = try await call(r)
    }
}
