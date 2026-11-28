import Foundation

/// The house-wide ticker message from GET /api/ticker (same feed the Android sports tickers crawl).
public struct TickerMessage: Equatable {
    public let text: String
    public let color: String
    /// 0 = keep crawling until it expires or is cleared.
    public let passes: Int
    public let expiresInMs: Double
    /// How long ago the relay posted it (0 on relays that don't report it).
    public let elapsedMs: Double
    /// Standing reminder the relay appends (e.g. where to send messages), in its own colour.
    public var tail: String? = nil
    public var tailColor: String = "amber"
}

public struct TickerState: Equatable {
    public let version: Int64
    public let message: TickerMessage?
}

public enum TickerProtocol {
    public static func parse(_ data: Data) throws -> TickerState {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = (o["version"] as? NSNumber)?.int64Value else {
            throw ProtocolError("ticker: no version")
        }
        guard let m = o["message"] as? [String: Any],
              let text = (m["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return TickerState(version: version, message: nil)
        }
        let num = { (k: String, d: Double) in (m[k] as? NSNumber)?.doubleValue ?? d }
        var msg = TickerMessage(
            text: text, color: m["color"] as? String ?? "white", passes: Int(num("passes", 3)),
            expiresInMs: num("expires_in_s", 600) * 1000, elapsedMs: max(0, num("elapsed_ms", 0)))
        if let t = (m["tail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            msg.tail = t; msg.tailColor = m["tail_color"] as? String ?? "amber"
        }
        return TickerState(version: version, message: msg)
    }

    /// Long-poll path: answers at once when `since` is behind, else holds up to `wait` s.
    public static func pollPath(since: Int64?, wait: Int = 25) -> String {
        "/api/ticker?wait=\(wait)" + (since.map { "&since=\($0)" } ?? "")
    }
}

/// Where the crawl is, from the time since the message started: the same rule as the Android
/// SportsTicker (TickerView.anchorAt), so every TV given the same start shows the same frame.
public enum TickerCrawl {
    /// - Parameters:
    ///   - sinceStartMs: now − the message's shared start
    ///   - startX: x where the content begins (the right edge of the visible strip)
    ///   - contentW: one copy's width, padded to at least the visible width
    ///   - speed: points per second; `cell`: LED pitch, the crawl steps one LED at a time
    /// - Returns: x of the current copy (next copy at x + contentW) and completed passes.
    public static func position(sinceStartMs: Double, startX: Double, contentW: Double,
                                speed: Double, cell: Double = 1) -> (x: Double, passes: Int) {
        guard contentW > 0 else { return (startX, 0) }
        var x = startX - speed * max(0, sinceStartMs) / 1000
        var passes = 0
        if x <= -contentW {
            passes = Int(-x / contentW)
            x += Double(passes) * contentW
        }
        if cell > 1 { x = (x / cell).rounded(.down) * cell }
        return (x, passes)
    }
}
