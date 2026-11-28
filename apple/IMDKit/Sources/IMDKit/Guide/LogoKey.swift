import Foundation

/// `key` is the name without country prefix, quality/encoding tags and brackets; `quality` is "uhd", "hd" or nil.
public struct LogoKey: Equatable, Hashable, Sendable {
    public var key: String
    public var quality: String?
    public init(_ key: String, _ quality: String?) { self.key = key; self.quality = quality }
}

/// Trailing run of whole-word quality and encoding tokens.
private let tail = GuideRegex(#"(?i)(?:(?:^|[\s\p{Z}\-|]+)(?:UHD|4K|FHD|HD|SD|HEVC|H\.?265|H\.?264|RAW|\d{2,3}[\s\p{Z}]?FPS|\d{3,4}[PI]))+[\s\p{Z}\-|]*$"#)
/// "Dunya News UK", "BBC News UK HD": a trailing country word, as guides and tv-logos name the channel without it.
/// Shortcut: English-speaking countries only; extend the list if other countries' playlists name channels this way.
private let countryTail = GuideRegex(#"(?i)[\s\p{Z}\-|]+(?:UK|GB|US|USA|IE|CA|AU|NZ)[\s\p{Z}\-|]*$"#)
private let uhdLines: Set<String> = ["2160P", "3840P", "4320P"]
private let hdLines: Set<String> = ["720P", "1080P", "1080I"]
private let tokenSplit = GuideRegex(#"[\s\p{Z}\-|]+"#)
private let marks = GuideRegex(#"[\p{M}]+"#)
/// "◉", "★" and the like: as spaces, so a trailing one doesn't hide the HD/4K tag before it.
private let symbols = GuideRegex(#"[\p{So}]+"#)
private let nonWord = GuideRegex(#"[^\p{L}\p{N}]+"#)
private let numberWords: [String: String] = Dictionary(uniqueKeysWithValues:
    ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"].enumerated().map { ($0.element, "\($0.offset + 1)") })
/// "+1" timeshift channels: tv-logos names them "-plus" (channel-4-plus-uk.png).
private let logoPlusOne = GuideRegex(#"\+[\s\p{Z}]*1(?![0-9])"#)

/// Number words as digits, token by token ("bbc-two" → "bbc-2"): tv-logos spells numbers, providers mostly don't.
func digitsKey(_ key: String) -> String {
    key.split(separator: "-", omittingEmptySubsequences: false).map { numberWords[String($0)] ?? String($0) }.joined(separator: "-")
}

/// The logo key without separators: "BBC Two HD", "UK: BBC 2 HEVC" → "bbc2"; "ITV1" = "ITV 1".
func compactKey(_ name: String, dropCountry: Bool = true) -> String? {
    guard let k = logoKey(name, dropCountry: dropCountry)?.key.replacingOccurrences(of: "-", with: ""), !k.isEmpty else { return nil }
    return k
}

/// The logo key of spec §4.2 (`"UK: Sky Sports Main Event ᵁᴴᴰ"` → `sky-sports-main-event`, uhd); also the sibling key
/// used to borrow guides. nil when nothing is left. `dropCountry` false for guide-side names: "Comedy Central US" must
/// not become a key a UK channel can match.
public func logoKey(_ name: String, dropCountry: Bool = true) -> LogoKey? {
    var s = symbols.replaceLiteral(name.precomposedStringWithCompatibilityMapping, " ")
    for r in [BuiltinRule.countryPrefix, .brackets, .vip] { s = NameNormaliser.applyBuiltin(r, s) }
    var quality: String?
    func dropTail() {
        guard let m = tail.firstRange(s) else { return }
        let tokens = tokenSplit.split(String(s[m])).map { $0.uppercased() }
        if quality == nil {
            if tokens.contains(where: { $0 == "UHD" || $0 == "4K" || uhdLines.contains($0) }) { quality = "uhd" }
            else if tokens.contains(where: { $0 == "HD" || $0 == "FHD" || hdLines.contains($0) }) { quality = "hd" }
        }
        s = String(s[..<m.lowerBound])
    }
    dropTail()
    if dropCountry, let m = countryTail.firstRange(s) { s = String(s[..<m.lowerBound]); dropTail() } // "… UK HD" and "… HD UK"
    // "&" as "and": tv-logos spells it out ("sky-cinema-sci-fi-and-horror"), playlists mostly don't (#24).
    let spaced = logoPlusOne.replaceLiteral(s, " plus ").replacingOccurrences(of: "&", with: " and ")
    let plain = marks.replaceLiteral(spaced.decomposedStringWithCanonicalMapping, "").lowercased()
    let key = digitsKey(nonWord.replaceLiteral(plain, "-").guideTrim("-"))
    return key.isEmpty ? nil : LogoKey(key, quality)
}

/// Compact keys one letter apart (a letter added, dropped or changed: "skycinemapremier" ~ "skycinemapremiere"), for
/// names a playlist spells differently from the guide or tv-logos (#19, #24). Only keys of `nearMin`+ characters, never
/// a digit ("bbc1" stays apart from "bbc2"), and only when exactly one key is that near. A last resort after exact keys.
final class NearKeys<V> {
    private let entries: [String: V]
    private var byDelete: [String: [String]] = [:]
    static var nearMin: Int { 8 }

    init(_ entries: [String: V]) {
        self.entries = entries
        for k in entries.keys where k.count >= Self.nearMin {
            for d in Self.letterDeletes(k) { byDelete[d, default: []].append(k) }
        }
    }

    func find(_ q: String) -> V? {
        if q.count < Self.nearMin - 1 { return nil }
        var hits = Set<String>()
        if let b = byDelete[q] { hits.formUnion(b) } // the key has one letter more
        for d in Self.letterDeletes(q) {
            if d.count >= Self.nearMin && entries[d] != nil { hits.insert(d) }
            if let b = byDelete[d] { hits.formUnion(b) }
        }
        hits.remove(q)
        let near = hits.filter { Self.oneLetterApart(q, $0) }
        return near.count == 1 ? entries[near.first!] : nil
    }

    static func letterDeletes(_ k: String) -> [String] {
        let cs = Array(k)
        var out: [String] = []
        var seen = Set<String>()
        for i in cs.indices where cs[i].isLetter {
            var c = cs; c.remove(at: i)
            let s = String(c)
            if seen.insert(s).inserted { out.append(s) }
        }
        return out
    }

    /// Same length with one letter changed, or one letter more on either side.
    static func oneLetterApart(_ a: String, _ b: String) -> Bool {
        let a = Array(a), b = Array(b)
        if a.count == b.count {
            let i = a.indices.filter { a[$0] != b[$0] }
            return i.count == 1 && a[i[0]].isLetter && b[i[0]].isLetter
        }
        let (s, l) = a.count < b.count ? (a, b) : (b, a)
        if l.count - s.count != 1 { return false }
        let i = s.indices.first { s[$0] != l[$0] } ?? s.count
        return l[i].isLetter && s[i...] == l[(i + 1)...]
    }
}
