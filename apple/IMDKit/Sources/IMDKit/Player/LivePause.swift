import Foundation

/// Live pause and rewind (#79): the maths of PlayerManager.kt and PlayerScreen.kt, kept apart from the engines so it
/// can be tested. On tvOS the buffer is mpv's own demuxer cache (written to tmp with cache-on-disk), not the app's
/// files as on Android, so the stretch kept is set in bytes: `keepBytes` turns the Live pause minutes into bytes.
public enum LivePause {
    /// Settings › Playback › Live pause and rewind: Off, 15, 30, 60 minutes (SettingsScreen.kt).
    public static let choices = [0, 15, 30, 60]
    /// "Back to live" lands this far behind the end of what's arrived: enough data to start at once (LIVE_MS).
    public static let liveMs: Int64 = 4_000
    /// Nearer live than this counts as live (SHIFT_LIVE).
    public static let shiftLiveMs: Int64 = 10_000
    /// Rewind steps / fast-forward checks while scanning (SCAN_TICK_MS).
    public static let scanTickMs: Int64 = 500
    /// "About 4 GB an hour in HD" (set_b_timeshift_expl): what a minute is taken to cost until the stream's own rate is known.
    public static let assumedBytesPerSecond = 4_000_000_000.0 / 3600

    /// Half the `free` space, always leaving 250 MB; 0 when that is under 128 MB and not worth it (shiftRoom, 4e7c7a2).
    public static func room(free: Int64) -> Int64 {
        let r = min(free / 2, free - (250 << 20))
        return r >= 128 << 20 ? r : 0
    }

    /// Bytes mpv may keep behind (and, paused, ahead of) the picture for `minutes` of a stream arriving at
    /// `bytesPerSecond` (nil = not known yet), within `room`; 0 = no live pause. 15 % over, as the rate wanders.
    public static func keepBytes(minutes: Int, bytesPerSecond: Double?, room: Int64) -> Int64 {
        guard minutes > 0, room > 0 else { return 0 }
        let rate = max(bytesPerSecond ?? assumedBytesPerSecond, 100_000)
        return min(room, Int64(Double(minutes) * 60 * rate * 1.15))
    }

    /// The next rewind/fast-forward speed after a press towards `dir`: 2x, 3x, 4x (then stays); the other way starts at 2x (nextScan, 3714e13).
    public static func nextScan(_ speed: Int, _ dir: Int) -> Int { speed * dir > 0 ? min(abs(speed) + 1, 4) * dir : 2 * dir }

    /// "◀◀ 2x" / "2x ▶▶"; nil at normal speed.
    public static func scanLabel(_ speed: Int) -> String? { speed < 0 ? "◀◀ \(-speed)x" : speed > 0 ? "\(speed)x ▶▶" : nil }

    /// "-2:35", "-1:02:35".
    public static func label(_ ms: Int64) -> String {
        let s = max(0, ms / 1000)
        return s >= 3600 ? String(format: "-%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "-%d:%02d", s / 60, s % 60)
    }

    /// The full-screen badge: paused, scanning, or behind live and `recent` (5 s after a key or the overlay, 45151b5).
    public static func badgeShown(paused: Bool, behindMs: Int64, scanning: Bool, recent: Bool) -> Bool {
        paused || scanning || recent && behindMs >= shiftLiveMs
    }

    /// What mpv holds of a live stream, in its playback time (ms): `start`–`end` of the cached stretch the picture is in.
    public struct Window: Equatable, Sendable {
        public var startMs: Int64, endMs: Int64, posMs: Int64
        /// Bytes cached ahead of the picture, and in all (mpv's fw-bytes / total-bytes).
        public var fwBytes: Int64, totalBytes: Int64
        public init(startMs: Int64, endMs: Int64, posMs: Int64, fwBytes: Int64 = 0, totalBytes: Int64 = 0) {
            self.startMs = startMs; self.endMs = endMs; self.posMs = posMs; self.fwBytes = fwBytes; self.totalBytes = totalBytes
        }
        /// How far behind live the picture is (ms).
        public var behindMs: Int64 { max(0, endMs - posMs) }
        /// How far back it can go (ms behind live).
        public var mostMs: Int64 { max(0, endMs - startMs) }
        /// The stream's rate from what's cached; nil until there's 20 s of it.
        public var bytesPerSecond: Double? { endMs - startMs >= 20_000 && totalBytes > 0 ? Double(totalBytes) * 1000 / Double(endMs - startMs) : nil }

        /// Where a move to `behind` ms behind live lands: never nearer live than `liveMs`, nor older than the oldest
        /// second kept (it may be dropped before it's read, as HlsShift's oldest segment).
        public func target(behindMs behind: Int64) -> Int64 {
            let latest = max(startMs, endMs - LivePause.liveMs)
            return min(max(endMs - behind, min(startMs + 1_000, latest)), latest)
        }
    }

    /// mpv's `demuxer-cache-state` (as its JSON string) with the picture at `posMs`: the seekable stretch holding it,
    /// else the last one. Nil without one (not cached yet, or a stream mpv can't seek in).
    public static func window(cacheState json: String, posMs: Int64) -> Window? {
        guard let d = json.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let ranges = o["seekable-ranges"] as? [[String: Any]] else { return nil }
        let spans: [(Int64, Int64)] = ranges.compactMap { r in
            guard let s = (r["start"] as? NSNumber)?.doubleValue, let e = (r["end"] as? NSNumber)?.doubleValue, e > s else { return nil }
            return (Int64(s * 1000), Int64(e * 1000))
        }
        guard let span = spans.first(where: { $0.0 <= posMs && posMs <= $0.1 }) ?? spans.last else { return nil }
        let int: (String) -> Int64 = { (o[$0] as? NSNumber)?.int64Value ?? 0 }
        return Window(startMs: span.0, endMs: span.1, posMs: posMs, fwBytes: int("fw-bytes"), totalBytes: int("total-bytes"))
    }

    /// Paused for as long as is kept (the watchdog in PlayerManager.kt): it goes on from there before the picture's
    /// place is dropped, or mpv stops reading and the provider drops the connection. `limit` = the bytes mpv may keep ahead.
    public static func mustResume(_ w: Window, limit: Int64) -> Bool {
        w.behindMs >= w.mostMs - 5_000 && w.mostMs > 60_000 || limit > 0 && w.fwBytes >= limit - limit / 20
    }
}
