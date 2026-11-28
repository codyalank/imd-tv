import Foundation

/// The Android app's string resources (res/values/strings*.xml, bundled as-is), so every label reads the same.
enum S {
    static let table: [String: String] = {
        var t: [String: String] = [:]
        let urls = (Bundle.main.urls(forResourcesWithExtension: "xml", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "xml", subdirectory: "strings") ?? [])
        for url in urls where url.lastPathComponent.hasPrefix("strings") {
            guard let data = try? Data(contentsOf: url) else { continue }
            let p = StringsParser(); let x = XMLParser(data: data); x.delegate = p
            if !x.parse() { NSLog("HouseTV: %@ failed to parse: %@", url.lastPathComponent, "\(String(describing: x.parserError))") }
            t.merge(p.out) { a, _ in a }
        }
        if t.isEmpty { NSLog("HouseTV: no string resources found") }
        return t
    }()

    /// `key`'s text with Android format args (%1$s, %2$d, %s, %d) filled in.
    static func s(_ key: String, _ args: Any...) -> String {
        guard var v = table[key] else { return key }
        if args.isEmpty { return v.replacingOccurrences(of: "%%", with: "%") }
        var next = 0
        let re = try! NSRegularExpression(pattern: #"%(?:(\d+)\$)?[-+ 0#,(]*\d*(?:\.\d+)?([sdfx@])"#)
        let ns = v as NSString
        var out = ""; var last = 0
        for m in re.matches(in: v, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var idx = next
            if m.range(at: 1).location != NSNotFound { idx = Int(ns.substring(with: m.range(at: 1)))! - 1 } else { next += 1 }
            out += idx < args.count ? "\(args[idx])" : ""
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        v = out.replacingOccurrences(of: "%%", with: "%")
        return v
    }
}

private final class StringsParser: NSObject, XMLParserDelegate {
    var out: [String: String] = [:]
    var name: String?; var text = ""; var depth = 0
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        if e == "string", let n = a["name"] { name = n; text = ""; depth = 0 } else if name != nil { depth += 1 }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { if name != nil { text += s } }
    func parser(_ p: XMLParser, foundCDATA d: Data) { if name != nil { text += String(decoding: d, as: UTF8.self) } }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "string", let n = name, depth == 0 {
            var t = text
            if t.hasPrefix("\""), t.hasSuffix("\""), t.count >= 2 { t = String(t.dropFirst().dropLast()) }
            t = t.replacingOccurrences(of: "\\'", with: "'").replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\@", with: "@").replacingOccurrences(of: "\\?", with: "?")
            out[n] = t; name = nil
        } else if name != nil { depth -= 1 }
    }
}
