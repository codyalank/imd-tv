import Foundation

// Catch-up (timeshift) links: port of data/source/CatchUp.kt (Xtream) and M3uCatchUp.kt (M3U templates).

/// Xtream catch-up links for the programme `startMs`–`stopMs` of the channel whose saved live link is `liveUrl`
/// (`{host}/live/{user}/{pass}/{id}.{ext}`, login as placeholders): the `/timeshift/` path form first, then the
/// `streaming/timeshift.php` form some servers want. Times are in the server's `zone`. Empty when `liveUrl` isn't Xtream.
public func catchUpUrls(liveUrl: String, startMs: Int64, stopMs: Int64, zone: TimeZone) -> [String] {
    guard let c = URLComponents(string: liveUrl), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = c.percentEncodedHost, !host.isEmpty else { return [] }
    var path = c.percentEncodedPath
    if path.hasPrefix("/") { path.removeFirst() }
    let seg = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard let at = seg.lastIndex(where: { ($0.removingPercentEncoding ?? $0) == "live" }), at + 3 == seg.count - 1 else { return [] }
    let last = seg[seg.count - 1].removingPercentEncoding ?? seg[seg.count - 1]
    let id = last.lastIndex(of: ".").map { String(last[..<$0]) } ?? last
    var base = "\(scheme)://\(host)" + (c.port.map { ":\($0)" } ?? "")
    for s in seg[..<at] { base += "/" + s }
    let minutes = String(max(1, (stopMs - startMs + 59_999) / 60_000))
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = zone
    f.dateFormat = "yyyy-MM-dd:HH-mm"
    let start = f.string(from: Date(timeIntervalSince1970: Double(startMs) / 1000))
    let pathForm = base + "/" + ["timeshift", USER_TOKEN, PASS_TOKEN, minutes, start, "\(id).ts"].map(encodeSegment).joined(separator: "/")
    let query = [("username", USER_TOKEN), ("password", PASS_TOKEN), ("stream", id), ("start", start), ("duration", minutes)]
        .map { "\(encodeQuery($0.0))=\(encodeQuery($0.1))" }.joined(separator: "&")
    return [pathForm, base + "/streaming/timeshift.php?" + query]
}

private let catchUpPlain = try! NSRegularExpression(pattern: #"\$?\{(utc|start|utcend|end|lutc|now|timestamp|duration|offset|Y|m|d|H|M|S)\}"#)
private let catchUpFormatted = try! NSRegularExpression(pattern: #"\{(utc|start|end|utcend):([^}]*)\}"#)

/// Catch-up link for an M3U channel. `packed` is "type|template" (`Channel.catchupSource`); nil/unknown type = shift.
/// Returns nil for type xc, whose link `catchUpUrls` makes.
public func m3uCatchUpUrl(liveUrl: String, packed: String?, startMs: Int64, stopMs: Int64, nowMs: Int64) -> String? {
    var type: String?
    var tpl = ""
    if let packed {
        if let bar = packed.firstIndex(of: "|") {
            type = String(packed[..<bar]).lowercased(); tpl = String(packed[packed.index(after: bar)...])
        } else { type = packed.lowercased() }
        if type?.isEmpty == true { type = nil }
    }
    func fill(_ s: String) -> String { catchUpFill(s, startMs, stopMs, nowMs) }
    func join(_ base: String, _ add: String) -> String {
        if add.hasPrefix("?") || add.hasPrefix("&") { return base + (base.contains("?") ? "&" : "?") + add.dropFirst() }
        return base + add
    }
    let utc = startMs / 1000
    switch type {
    case "xc": return nil
    case "default": return fill(tpl)
    case "append": return join(liveUrl, fill(tpl))
    case "flussonic", "flussonic-hls", "fs":
        let path = liveUrl.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let seg = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        if seg.lowercased().hasSuffix(".m3u8") {
            // index.m3u8 → index-{utc}-{duration}.m3u8; the same for mono.m3u8, video.m3u8, …
            let stem = seg.lastIndex(of: ".").map { String(seg[..<$0]) } ?? seg
            return catchUpSwapSegment(liveUrl, "\(stem)-\(utc)-\((stopMs - startMs) / 1000).m3u8")
        }
        return catchUpSwapSegment(liveUrl, "timeshift_abs-\(utc).ts")
    case "flussonic-ts": return catchUpSwapSegment(liveUrl, "timeshift_abs-\(utc).ts")
    default: return join(liveUrl, fill("?utc={utc}&lutc={lutc}")) // shift
    }
}

/// Replaces the last path segment, keeping the query string (tokens).
private func catchUpSwapSegment(_ url: String, _ seg: String) -> String {
    let q = url.firstIndex(of: "?") ?? url.endIndex
    let path = url[..<q]
    let dir = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? String(path)
    return dir + "/" + seg + url[q...]
}

private func catchUpReplace(_ re: NSRegularExpression, _ s: String, _ f: ([String]) -> String) -> String {
    let ns = s as NSString
    var out = "", last = 0
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
        out += f((0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
        last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
}

private func catchUpFill(_ t: String, _ startMs: Int64, _ stopMs: Int64, _ nowMs: Int64) -> String {
    let start = startMs / 1000, stop = stopMs / 1000, now = nowMs / 1000
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    func part(_ ms: Int64, _ ch: Character) -> String {
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: Double(ms) / 1000))
        switch ch {
        case "Y": return String(format: "%04d", c.year!)
        case "m": return String(format: "%02d", c.month!)
        case "d": return String(format: "%02d", c.day!)
        case "H": return String(format: "%02d", c.hour!)
        case "M": return String(format: "%02d", c.minute!)
        default: return String(format: "%02d", c.second!)
        }
    }
    let formatted = catchUpReplace(catchUpFormatted, t) { g in
        let ms = (g[1] == "end" || g[1] == "utcend") ? stopMs : startMs
        return g[2].map { "YmdHMS".contains($0) ? part(ms, $0) : String($0) }.joined()
    }
    return catchUpReplace(catchUpPlain, formatted) { g in
        switch g[1] {
        case "utc", "start": return String(start)
        case "utcend", "end": return String(stop)
        case "lutc", "now", "timestamp": return String(now)
        case "duration": return String(stop - start)
        case "offset": return String(now - start)
        default: return part(startMs, g[1].first!)
        }
    }
}
