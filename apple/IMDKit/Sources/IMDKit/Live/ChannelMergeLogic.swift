import Foundation

// Port of data/repo/ChannelMerge.kt's pure parts: what makes two channels the same (mergeKey), the merged channel's
// shown name (baseName), the quality order (qualityRank) and "Merge duplicate channels" (autoMerges).

private let NUMBER_WORDS: [String: String] = Dictionary(uniqueKeysWithValues: ["zero", "one", "two", "three", "four", "five", "six", "seven",
    "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
    .enumerated().map { ($1, String($0)) })

private let SUPER = try! NSRegularExpression(pattern: "[\\u00B2\\u00B3\\u00B9\\u1D2C-\\u1D6A\\u1D9B-\\u1DBF\\u2070-\\u209F\\u2C7D]+")
private let TAG = try! NSRegularExpression(
    pattern: "(?<![\\p{L}\\p{N}])(2160p|4k|uhd|1080[pi]?|fhd|720p?|hd|576[pi]?|480p?|sd|hevc|[hx]\\.?26[45]|hdr|raw|[56]0\\s?fps)(?![\\p{L}\\p{N}])",
    options: [.caseInsensitive])
private let NON_WORD = try! NSRegularExpression(pattern: "[^\\p{L}\\p{N}]+")
private let EMPTY_BRACKETS = try! NSRegularExpression(pattern: "\\(\\s*\\)|\\[\\s*\\]")
private let WHITESPACE = try! NSRegularExpression(pattern: "\\s+")

/// Superscript tags (BBC One ᴿᴬᵂ, ⁴ᴷ) get a space before them and become plain letters (RAW, 4K).
private func plain(_ name: String) -> String {
    let spaced = SUPER.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: " $0")
    return spaced.precomposedStringWithCompatibilityMapping
}

/// What duplicates share: the cleaned name without quality tags, number words as digits, letters and digits only,
/// lower case. Empty = never merged.
public func mergeKey(_ name: String, strip: [String] = []) -> String {
    let s = reReplace(TAG, plain(displayName(name, customName: nil, strip: strip)), " ").lowercased()
    return reReplace(NON_WORD, s, " ").split(separator: " ").map { NUMBER_WORDS[String($0)] ?? String($0) }.joined(separator: " ")
}

/// The shown name of a merged channel: `name` without its quality tags (or `name` itself if nothing would be left).
public func baseName(_ name: String) -> String {
    var s = reReplace(TAG, plain(name), "")
    s = reReplace(EMPTY_BRACKETS, s, "")
    s = reReplace(WHITESPACE, s, " ").trimmingCharacters(in: CharacterSet(charactersIn: "-|:_/ ").union(.whitespaces))
    return s.isEmpty ? name : s
}

/// 4 = 4K / HDR, 3 = 1080 / HEVC / RAW, 2 = HD / 720, 1 = no tag, 0 = SD; the best tag in the name counts.
public func qualityRank(_ name: String) -> Int {
    let p = plain(name)
    let ranks = TAG.matches(in: p, range: NSRange(p.startIndex..., in: p)).compactMap { m -> Int? in
        guard let r = Range(m.range, in: p) else { return nil }
        switch p[r].lowercased().replacingOccurrences(of: ".", with: "") {
        case "2160p", "4k", "uhd", "hdr": return 4
        case "1080", "1080p", "1080i", "fhd", "hevc", "h265", "x265", "raw": return 3
        case "720", "720p", "hd": return 2
        case "576", "576p", "576i", "480", "480p", "sd": return 0
        default: return 1
        }
    }
    return ranks.max() ?? 1
}

/// "Merge duplicate channels" for one playlist (ChannelMerge.applyAuto): channels of one category (or any, `across`)
/// whose names match bar quality tags become one, member remote id → head remote id. `channels` in guide order; the kept
/// row is the best-tagged with `byResolution` (ties: guide order), else the first. Hidden channels, header rows and
/// `exclude` (hand merges, channels the user took out of a merge) are left alone.
public func autoMerges(_ channels: [Channel], strip: [String], across: Bool, byResolution: Bool, hidden: Set<String>, exclude: Set<String>) -> [String: String] {
    struct K: Hashable { let cat: String?; let key: String }
    var groups: [K: [(Int, Channel)]] = [:]
    var order: [K] = []
    for (i, c) in channels.enumerated() where !hidden.contains(c.remoteId) && !exclude.contains(c.remoteId) && !isHeaderChannel(c.name) {
        let k = K(cat: across ? nil : (c.categoryRemoteId ?? ""), key: mergeKey(c.name, strip: strip))
        if k.key.isEmpty { continue }
        if groups[k] == nil { order.append(k) }
        groups[k, default: []].append((i, c))
    }
    var out: [String: String] = [:]
    for k in order {
        guard let g = groups[k], g.count > 1 else { continue }
        let s = byResolution ? g.map { ($0.0, $0.1, qualityRank($0.1.name)) }.sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }.map { ($0.0, $0.1) } : g
        let head = s[0].1.remoteId
        for (_, m) in s.dropFirst() where m.remoteId != head { out[m.remoteId] = head }
    }
    return out
}
