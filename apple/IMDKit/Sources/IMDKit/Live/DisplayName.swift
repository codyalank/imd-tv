import Foundation

// Port of data/catalogue/DisplayName.kt: a channel's shown name (spec §2.3), worked out when shown, never stored.

private let SEP: Set<Character> = [" ", "\t", "|", ":", "-", "_"]

/// Comma-separated user list. "X" removes X at either end; "X=Y" replaces X there with Y ("3840P=4K", "RAW=" removes).
/// Entries made only of separators would strip nothing meaningful, so they're dropped.
public func parseStripList(_ s: String) -> [String] {
    s.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { e in (e.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? "").contains { !SEP.contains($0) } }
}

/// Remove special characters: rides in the channel clean-up list as this marker (no one can type \u{1}).
public let STRIP_SYMBOLS = "\u{1}symbols"

/// A playlist's channel clean-up list, plus the Remove special characters marker when `symbols`.
public func channelStrip(_ nameStrip: String?, symbols: Bool) -> [String] {
    let l = parseStripList(nameStrip ?? "")
    return symbols ? l + [STRIP_SYMBOLS] : l
}

/// Small letters ("ᴿᴬᵂ", "³⁸⁴⁰ᴾ") as plain ones, one character for one, so matches on it cut the original at the same place.
private func fold(_ s: [Character]) -> [Character] {
    s.map { c in
        if c.unicodeScalars.allSatisfy({ $0.value < 0xA0 }) { return c }
        let n = String(c).precomposedStringWithCompatibilityMapping
        return n.count == 1 ? n.first! : c
    }
}

private let SYM = "[\\u00B2\\u00B3\\u00B9\\u02B0-\\u02FF\\u1D00-\\u1DBF\\u2070-\\u209F\\u2460-\\u24FF\\x{1F100}-\\x{1F1FF}\\p{So}]"
private let SYMBOLS = try! NSRegularExpression(pattern: "\(SYM)+(?:/\(SYM)+)*")
private let SPACES = try! NSRegularExpression(pattern: " {2,}")

func reReplace(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
    re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: NSRegularExpression.escapedTemplate(for: with))
}

private func trimSep(_ s: String) -> String { String(trimSepStart(trimSepEnd(Array(s)))) }
private func trimSepStart(_ a: [Character]) -> [Character] { Array(a.drop { SEP.contains($0) }) }
private func trimSepEnd(_ a: [Character]) -> [Character] { var a = a; while let l = a.last, SEP.contains(l) { a.removeLast() }; return a }

/// Superscripts, circled letters, symbols and emoji go (a "/" between two runs too).
public func removeSymbols(_ name: String) -> String { trimSep(reReplace(SPACES, reReplace(SYMBOLS, name, " "), " ")) }

/// Whole words only: "UK" mustn't eat the start of "UKTV".
private func boundary(_ edge: Character, _ neighbour: Character) -> Bool {
    func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    return !word(edge) || !word(neighbour)
}

/// The shown name: the user's own name, else `name` with the clean-up list applied (never empty).
public func displayName(_ name: String, customName: String?, strip: [String]) -> String {
    if let c = customName, !c.trimmingCharacters(in: .whitespaces).isEmpty { return c }
    if strip.isEmpty { let t = name.trimmingCharacters(in: .whitespaces); return t.isEmpty ? name : t }
    let entries = strip.filter { $0 != STRIP_SYMBOLS }
    let renames = entries.filter { $0.contains("=") }, removes = entries.filter { !$0.contains("=") }
    var s = Array((strip.contains(STRIP_SYMBOLS) ? removeSymbols(name) : name).trimmingCharacters(in: .whitespaces))
    var f = fold(s)
    func eq(_ a: ArraySlice<Character>, _ e: String) -> Bool { String(a).lowercased() == e.lowercased() }
    func startsWithWord(_ e: [Character]) -> Bool { f.count > e.count && eq(f[0..<e.count], String(e)) && boundary(e.last!, f[e.count]) }
    func endsWithWord(_ e: [Character]) -> Bool { f.count > e.count && eq(f[(f.count - e.count)...], String(e)) && boundary(e.first!, f[f.count - e.count - 1]) }
    var changed = true
    while changed { // repeat so "4K: … HD" loses both ends
        changed = false
        for e in removes.map(Array.init) where !e.isEmpty {
            if startsWithWord(e) { s = trimSepStart(Array(s[e.count...])); f = fold(s); changed = true }
            if endsWithWord(e) { s = trimSepEnd(Array(s[..<(s.count - e.count)])); f = fold(s); changed = true }
        }
    }
    for r in renames { // once each: "HD=HD" mustn't loop
        let parts = r.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let find = Array(parts[0].trimmingCharacters(in: .whitespaces)), to = Array((parts.count > 1 ? String(parts[1]) : "").trimmingCharacters(in: .whitespaces))
        if find.isEmpty { continue }
        if startsWithWord(find) { s = to + s[find.count...]; if to.isEmpty { s = trimSepStart(s) }; f = fold(s) }
        if endsWithWord(find) { s = Array(s[..<(s.count - find.count)]) + to; if to.isEmpty { s = trimSepEnd(s) }; f = fold(s) }
    }
    let out = String(s)
    return out.trimmingCharacters(in: .whitespaces).isEmpty ? name : out
}

/// Provider divider rows such as "#### SKY CINEMA HD/4K ####": any name starting with #.
public func isHeaderChannel(_ name: String) -> Bool { name.drop { $0.isWhitespace }.first == "#" }

/// Category name clean-up: the clean-up rules on a category name; never empty ("" = Uncategorised, shown by the caller).
public func categoryName(_ name: String, strip: [String]) -> String { strip.isEmpty ? name : displayName(name, customName: nil, strip: strip) }
