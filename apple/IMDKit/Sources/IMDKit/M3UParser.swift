import Foundation

public struct M3UEntry: Equatable, Sendable {
    public var name: String
    public var attrs: [String: String]
    public var url: String
    public var drm: Drm?
}

public struct M3UParseResult: Sendable {
    public var entries: [M3UEntry]
    public var skipped: Int
}

/// Port of data/source/M3uParser.kt. Feed lines with `line(_:)`, then `finish()`.
public struct M3UParser {
    static let attr = try! NSRegularExpression(pattern: #"([\w-]+)="([^"]*)""#)
    static let sxxeyy = try! NSRegularExpression(pattern: #"\bS(\d{1,2})\s*E(\d{1,3})\b"#, options: .caseInsensitive)
    static let catchupKeys: Set<String> = ["catchup", "catchup-source", "catchup-days"]
    static let vodExt: Set<String> = ["mp4", "mkv", "avi", "mov", "m4v", "wmv", "flv", "webm", "mpg", "mpeg"]

    private var entries: [M3UEntry] = []
    private var skipped = 0
    private var header: [String: String] = [:]
    private var pending: (String, [String: String])?
    private var headers: [(String, String)] = []
    private var drmType: String?
    private var drmKey: String?
    private var propHeaders: [(String, String)] = []

    public init() {}

    public static func parse(_ text: String) -> M3UParseResult {
        var p = M3UParser()
        text.enumerateLines { line, _ in p.line(line) }
        return p.finish()
    }

    private static func setHeader(_ list: inout [(String, String)], _ k: String, _ v: String) {
        list.removeAll { $0.0 == k }
        list.append((k, v))
    }

    public mutating func line(_ raw: String) {
        var line = raw
        if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
        line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = line.prefix(12).uppercased()
        if line.isEmpty { return }
        if upper.hasPrefix("#EXTINF") {
            if pending != nil { skipped += 1 }
            let p = Self.parseExtinf(line)
            pending = p
            headers.removeAll()
            if let ua = p.1["http-user-agent"] ?? p.1["user-agent"] { Self.setHeader(&headers, "User-Agent", ua) }
            if let ref = p.1["http-referrer"] ?? p.1["http-referer"] { Self.setHeader(&headers, "Referer", ref) }
        } else if upper.hasPrefix("#EXTM3U") {
            for (k, v) in Self.attributes(line) where Self.catchupKeys.contains(k) { header[k] = v }
        } else if upper.hasPrefix("#EXTVLCOPT:") {
            let (k, v) = Self.kv(String(line.dropFirst(11)))
            switch k {
            case "http-user-agent": Self.setHeader(&headers, "User-Agent", v)
            case "http-referrer", "http-referer": Self.setHeader(&headers, "Referer", v)
            default: break
            }
        } else if upper.hasPrefix("#KODIPROP:") {
            let (k, v) = Self.kv(String(line.dropFirst(10)))
            switch k {
            case "inputstream.adaptive.license_type": drmType = v
            case "inputstream.adaptive.license_key": drmKey = v
            case "inputstream.adaptive.drm_legacy":
                let parts = v.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                drmType = String(parts[0]); drmKey = parts.count > 1 ? String(parts[1]) : nil
            case "inputstream.adaptive.stream_headers":
                for (hk, hv) in splitStreamHeaders("|" + v).headers.sorted(by: { $0.key < $1.key }) { Self.setHeader(&propHeaders, hk, hv) }
            default: break
            }
        } else if line.hasPrefix("#") {
            return
        } else {
            if let (name, attrs) = pending {
                let drm = drmType.flatMap { $0.isEmpty ? nil : Drm(type: $0, key: drmKey.flatMap { $0.isEmpty ? nil : $0 }) }
                var merged = propHeaders
                for (k, v) in headers { Self.setHeader(&merged, k, v) }
                let url = line.contains("|") ? line : withStreamHeaders(line, merged)
                entries.append(M3UEntry(name: name, attrs: header.isEmpty ? attrs : header.merging(attrs) { $1 }, url: url, drm: drm))
                pending = nil
                headers.removeAll()
            }
            drmType = nil; drmKey = nil; propHeaders.removeAll()
        }
    }

    public mutating func finish() -> M3UParseResult {
        if pending != nil { skipped += 1; pending = nil }
        return M3UParseResult(entries: entries, skipped: skipped)
    }

    private static func kv(_ s: String) -> (String, String) {
        let parts = s.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        return (parts[0].trimmingCharacters(in: .whitespaces).lowercased(),
                parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
    }

    static func attributes(_ s: String) -> [(String, String)] {
        let ns = s as NSString
        return attr.matches(in: s, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)).lowercased(), ns.substring(with: $0.range(at: 2)))
        }
    }

    /// `#EXTINF:-1 key="v, w" …,Display Name` — the name starts after the first comma outside quotes.
    static func parseExtinf(_ line: String) -> (String, [String: String]) {
        var inQuote = false
        var split: String.Index?
        for i in line.indices {
            let c = line[i]
            if c == "\"" { inQuote.toggle() } else if c == ",", !inQuote { split = i; break }
        }
        let head = split.map { String(line[..<$0]) } ?? line
        let name = split.map { line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces) } ?? ""
        var attrs: [String: String] = [:]
        for (k, v) in attributes(head) where attrs[k] == nil { attrs[k] = v }
        return (name.isEmpty ? (attrs["tvg-name"] ?? "") : name, attrs)
    }

    /// (archiveDays, packed "type|template") from the catchup attributes; (nil, nil) when the entry has none.
    public static func catchUp(_ e: M3UEntry) -> (Int?, String?) {
        let a = e.attrs
        let type = a["catchup"]?.trimmingCharacters(in: .whitespaces).lowercased().nilIfEmpty
        let src = a["catchup-source"]?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        let days = ["catchup-days", "tvg-rec", "timeshift"].lazy
            .compactMap { a[$0].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } }.first { $0 > 0 }
        let packed = (type == nil && src == nil) ? nil : "\(type ?? "default")|\(src ?? "")"
        return (days ?? (packed != nil ? 7 : nil), packed)
    }

    public static func classify(_ e: M3UEntry) -> Kind {
        var path = Substring(e.url)
        for sep in ["|", "?", "#"] as [Character] { if let i = path.firstIndex(of: sep) { path = path[..<i] } }
        let lower = path.lowercased()
        if lower.contains("/movie/") { return .movie }
        if lower.contains("/series/") { return .series }
        let file = lower.split(separator: "/").last.map(String.init) ?? lower
        if let dot = file.lastIndex(of: "."), vodExt.contains(String(file[file.index(after: dot)...])) { return .movie }
        return .live
    }

    public static func seasonEpisode(_ title: String) -> (Int, Int)? {
        let ns = title as NSString
        guard let m = sxxeyy.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (Int(ns.substring(with: m.range(at: 1)))!, Int(ns.substring(with: m.range(at: 2)))!)
    }

    /// Title text before the SxxEyy marker, e.g. "Harbour Lights" for "Harbour Lights S02E04".
    public static func seriesTitle(_ title: String) -> String? {
        let ns = title as NSString
        guard let m = sxxeyy.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var t = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespaces)
        while let last = t.last, "-|:.".contains(last) { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
