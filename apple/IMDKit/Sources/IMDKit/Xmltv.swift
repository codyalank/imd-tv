import Foundation

public struct XChannel: Equatable, Sendable {
    public var id: String
    public var displayNames: [String]
    public var icon: String?
}

public struct XProgramme: Equatable, Sendable {
    public var channelId: String
    public var start: Int64
    public var stop: Int64
    public var title: String
    public var desc: String?
    public var episodeNum: String?
    public var icon: String?
    public var ageRating: Int?
}

public enum XmltvTime {
    static func days(_ y: Int, _ m: Int, _ d: Int) -> Int {
        // days from civil (Howard Hinnant)
        let y = m <= 2 ? y - 1 : y
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// `yyyyMMddHHmm[ss][ ±HHMM]` → epoch millis; a missing offset means UTC.
    public static func parse(_ s: String) -> Int64? {
        let b = Array(s.utf8.drop { $0 == 32 || $0 == 9 })
        func num(_ from: Int, _ len: Int) -> Int? {
            guard from + len <= b.count else { return nil }
            var v = 0
            for i in from..<(from + len) { let c = b[i]; guard c >= 48 && c <= 57 else { return nil }; v = v * 10 + Int(c - 48) }
            return v
        }
        guard let y = num(0, 4), let mo = num(4, 2), let d = num(6, 2), let h = num(8, 2), let mi = num(10, 2) else { return nil }
        var i = 12
        var sec = 0
        if let s2 = num(12, 2) { sec = s2; i = 14 }
        guard (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, sec < 60 else { return nil }
        // reject impossible days (e.g. 31 Feb), like java.time does
        let dim = [31, (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][mo - 1]
        guard d <= dim else { return nil }
        while i < b.count, b[i] == 32 || b[i] == 9 { i += 1 }
        var offset = 0
        if i < b.count, b[i] == 43 || b[i] == 45 {
            let sign = b[i] == 45 ? -1 : 1
            guard let oh = num(i + 1, 2) else { return nil }
            var j = i + 3
            if j < b.count, b[j] == 58 { j += 1 }
            guard let om = num(j, 2) else { return nil }
            offset = sign * (oh * 3600 + om * 60)
        }
        let secs = Int64(days(y, mo, d)) * 86400 + Int64(h * 3600 + mi * 60 + sec) - Int64(offset)
        return secs * 1000
    }
}

/// Age from a rating value (port of data/parental ageOf).
public func ageOf(_ rating: String?) -> Int? {
    guard let r = rating?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !r.isEmpty else { return nil }
    let named: [String: Int] = ["U": 0, "UC": 0, "G": 0, "TV-Y": 0, "TV-G": 0, "PG": 8, "TV-PG": 8, "PG-13": 13, "TV-14": 14,
                                "R": 17, "TV-MA": 17, "NC-17": 18, "R18": 18, "X": 18]
    if let n = named[r] { return n }
    guard let m = r.range(of: #"\d{1,2}"#, options: .regularExpression), let v = Int(r[m]), v <= 21 else { return nil }
    return v
}

public struct XmltvError: Error, Equatable { public var message: String }

/// Streaming, tolerant XMLTV reader (port of XmltvParser.kt). Real feeds carry bare `&` and HTML entities, which
/// Foundation's XMLParser rejects, so this is a small hand-rolled scanner. Feed chunks with `feed`, then `finish`.
public final class XmltvParser {
    let onChannel: (XChannel) -> Void
    let onProgramme: (XProgramme) -> Void
    var buf: [UInt8] = []
    var pos = 0
    public private(set) var skipped = 0
    var sawRootEnd = false
    var depth = 0

    // element being collected
    enum Item { case none, channel, programme }
    var item = Item.none
    var itemDepth = 0
    var attrs: [String: String] = [:]
    var childName: String?
    var childAttrs: [String: String] = [:]
    var childDepth = 0
    var inRating = false
    var text: [UInt8] = []
    var capturing = false
    // channel fields
    var names: [String] = []
    var icon: String?
    // programme fields
    var title: String?, desc: String?, subTitle: String?, episode: String?, onscreen: String?, age: Int?

    public init(onChannel: @escaping (XChannel) -> Void, onProgramme: @escaping (XProgramme) -> Void) {
        self.onChannel = onChannel; self.onProgramme = onProgramme
    }

    /// Parses a whole document; returns programmes skipped as malformed.
    @discardableResult
    public static func parse(_ data: Data, onChannel: @escaping (XChannel) -> Void = { _ in },
                             onProgramme: @escaping (XProgramme) -> Void = { _ in }) throws -> Int {
        let p = XmltvParser(onChannel: onChannel, onProgramme: onProgramme)
        p.feed(data)
        try p.finish()
        return p.skipped
    }

    public func feed(_ data: Data) {
        if pos > 0 { buf.removeFirst(pos); pos = 0 }
        buf.append(contentsOf: data)
        scan(final: false)
    }

    public func finish() throws {
        scan(final: true)
        // A missing root end tag means a truncated download.
        if !sawRootEnd { throw XmltvError(message: "Truncated XMLTV document") }
    }

    func find(_ needle: [UInt8], from: Int) -> Int? {
        guard needle.count <= buf.count else { return nil }
        var i = from
        let last = buf.count - needle.count
        while i <= last {
            if buf[i] == needle[0] {
                var ok = true
                for k in 1..<needle.count where buf[i + k] != needle[k] { ok = false; break }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    func scan(final: Bool) {
        while pos < buf.count {
            guard let lt = buf[pos...].firstIndex(of: 60) else { // '<'
                if capturing { text.append(contentsOf: buf[pos...]) }
                pos = buf.count
                return
            }
            if capturing, lt > pos { text.append(contentsOf: buf[pos..<lt]) }
            pos = lt
            // need at least a few bytes to classify
            if buf.count - pos < 9, !final { return }
            if hasPrefix("<!--") {
                guard let e = find(Array("-->".utf8), from: pos + 4) else { if final { pos = buf.count }; return }
                pos = e + 3; continue
            }
            if hasPrefix("<![CDATA[") {
                guard let e = find(Array("]]>".utf8), from: pos + 9) else { if final { pos = buf.count }; return }
                if capturing { text.append(contentsOf: Array("<![CDATA[".utf8)); text.append(contentsOf: buf[(pos + 9)..<e]); text.append(contentsOf: Array("]]>".utf8)) }
                pos = e + 3; continue
            }
            if hasPrefix("<?") || hasPrefix("<!") {
                guard let e = buf[pos...].firstIndex(of: 62) else { if final { pos = buf.count }; return }
                pos = e + 1; continue
            }
            // tag: find '>' outside quotes
            var i = pos + 1
            var quote: UInt8 = 0
            var end: Int?
            while i < buf.count {
                let c = buf[i]
                if quote != 0 { if c == quote { quote = 0 } }
                else if c == 34 || c == 39 { quote = c }
                else if c == 62 { end = i; break }
                i += 1
            }
            guard let e = end else { if final { pos = buf.count }; return }
            tag(pos + 1, e)
            pos = e + 1
        }
    }

    func hasPrefix(_ s: String) -> Bool {
        let u = Array(s.utf8)
        guard buf.count - pos >= u.count else { return false }
        for k in 0..<u.count where buf[pos + k] != u[k] { return false }
        return true
    }

    func tag(_ from: Int, _ to: Int) {
        var a = from, b = to
        let closing = buf[a] == 47 // '/'
        if closing { a += 1 }
        var selfClosing = false
        if b > a, buf[b - 1] == 47 { selfClosing = true; b -= 1 }
        var n = a
        while n < b, !isSpace(buf[n]) { n += 1 }
        let name = String(decoding: buf[a..<n], as: UTF8.self)
        if closing { end(name); return }
        let at = n < b ? Self.attributes(Array(buf[n..<b])) : [:]
        start(name, at)
        if selfClosing { end(name) }
    }

    func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }

    static func attributes(_ s: [UInt8]) -> [String: String] {
        var out: [String: String] = [:]
        var i = 0
        while i < s.count {
            while i < s.count, s[i] == 32 || s[i] == 9 || s[i] == 10 || s[i] == 13 { i += 1 }
            let ks = i
            while i < s.count, s[i] != 61, s[i] != 32, s[i] != 9, s[i] != 10, s[i] != 13 { i += 1 }
            let key = String(decoding: s[ks..<i], as: UTF8.self)
            while i < s.count, s[i] == 32 || s[i] == 9 || s[i] == 10 || s[i] == 13 { i += 1 }
            guard i < s.count, s[i] == 61 else { if !key.isEmpty, out[key] == nil { out[key] = "" }; continue }
            i += 1
            while i < s.count, s[i] == 32 || s[i] == 9 { i += 1 }
            guard i < s.count else { break }
            let q = s[i]
            var value: String
            if q == 34 || q == 39 {
                let vs = i + 1
                var j = vs
                while j < s.count, s[j] != q { j += 1 }
                value = String(decoding: s[vs..<j], as: UTF8.self)
                i = j + 1
            } else {
                let vs = i
                while i < s.count, s[i] != 32, s[i] != 9 { i += 1 }
                value = String(decoding: s[vs..<i], as: UTF8.self)
            }
            if out[key] == nil { out[key] = decodeEntities(value) }
        }
        return out
    }

    static let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}"]

    /// Decodes XML entities; unknown ones and bare `&` stay as text (relaxed, like the Android pull parser).
    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") || s.contains("<![CDATA[") else { return s }
        var out = ""
        var rest = Substring(s)
        while let r = rest.firstIndex(where: { $0 == "&" || $0 == "<" }) {
            out += rest[..<r]
            let tail = rest[r...]
            if tail.hasPrefix("<![CDATA["), let e = tail.range(of: "]]>") {
                out += tail[tail.index(tail.startIndex, offsetBy: 9)..<e.lowerBound]
                rest = tail[e.upperBound...]
                continue
            }
            if tail.first == "<" { out.append("<"); rest = tail.dropFirst(); continue }
            if let semi = tail.prefix(12).firstIndex(of: ";") {
                let body = tail[tail.index(after: tail.startIndex)..<semi]
                var rep: String?
                if body.hasPrefix("#x") || body.hasPrefix("#X") { rep = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) } }
                else if body.hasPrefix("#") { rep = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) } }
                else { rep = named[String(body)] }
                if let rep { out += rep; rest = tail[tail.index(after: semi)...]; continue }
            }
            out.append("&")
            rest = tail.dropFirst()
        }
        out += rest
        return out
    }

    func textValue() -> String {
        let s = Self.decodeEntities(String(decoding: text, as: UTF8.self))
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func start(_ name: String, _ at: [String: String]) {
        depth += 1
        switch item {
        case .none:
            if name == "channel" || name == "programme" {
                item = name == "channel" ? .channel : .programme
                itemDepth = depth
                attrs = at
                names = []; icon = nil
                title = nil; desc = nil; subTitle = nil; episode = nil; onscreen = nil; age = nil
                inRating = false
            }
        case .channel, .programme:
            if depth == itemDepth + 1 {
                childName = name; childAttrs = at; childDepth = depth
                text = []
                if name == "icon" { icon = icon ?? at["src"] }
                capturing = ["display-name", "title", "desc", "sub-title", "episode-num"].contains(name)
                inRating = name == "rating" && item == .programme
            } else if inRating, depth == itemDepth + 2, name == "value" {
                text = []; capturing = true
            }
        }
    }

    func end(_ name: String) {
        defer { depth -= 1 }
        if depth == 1 { sawRootEnd = true }
        guard item != .none else { return }
        if depth == itemDepth {
            finishItem()
            item = .none
            return
        }
        if inRating, depth == itemDepth + 2, name == "value" {
            if age == nil { age = ageOf(textValue()) }
            capturing = false
            return
        }
        guard depth == childDepth, let child = childName else { return }
        if capturing {
            let v = textValue()
            switch (item, child) {
            case (.channel, "display-name"): if !v.isEmpty { names.append(v) }
            case (.programme, "title"):
                if title == nil { title = v.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
            case (.programme, "desc"): if desc == nil, !v.isEmpty { desc = v }
            case (.programme, "sub-title"): if subTitle == nil, !v.isEmpty { subTitle = v }
            case (.programme, "episode-num"):
                if !v.isEmpty {
                    if childAttrs["system"] == "onscreen" { onscreen = onscreen ?? v } else { episode = episode ?? v }
                }
            default: break
            }
        }
        capturing = false
        childName = nil
        if child == "rating" { inRating = false }
    }

    func finishItem() {
        capturing = false
        switch item {
        case .channel:
            if let id = attrs["id"]?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                onChannel(XChannel(id: id, displayNames: names, icon: icon))
            }
        case .programme:
            let start = attrs["start"].flatMap(XmltvTime.parse)
            let stop = attrs["stop"].flatMap(XmltvTime.parse)
            let ch = attrs["channel"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let start, let stop, !ch.isEmpty else { skipped += 1; return }
            // No desc: the sub-title stands in (some guides name a game's teams only there).
            onProgramme(XProgramme(channelId: ch, start: start, stop: stop, title: title ?? "", desc: desc ?? subTitle,
                                   episodeNum: onscreen ?? episode, icon: icon, ageRating: age))
        case .none: break
        }
    }
}
