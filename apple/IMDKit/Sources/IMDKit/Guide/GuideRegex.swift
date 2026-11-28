import Foundation

/// ICU (NSRegularExpression) wrapper so the Kotlin `java.util.regex` patterns of data/epg and data/logos port verbatim.
/// Internal to the guide area; thread-safe (NSRegularExpression is immutable).
struct GuideRegex: @unchecked Sendable {
    let re: NSRegularExpression

    init(_ pattern: String, ignoreCase: Bool = false) {
        re = try! NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
    }

    /// nil for an invalid pattern (user regex rules).
    init?(trying pattern: String) {
        guard let r = try? NSRegularExpression(pattern: pattern) else { return nil }
        re = r
    }

    private func whole(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }

    /// `Regex.replace`: every match, `$n` group references in the template.
    func replace(_ s: String, _ template: String) -> String {
        re.stringByReplacingMatches(in: s, range: whole(s), withTemplate: template)
    }

    /// As `replace`, with a literal replacement.
    func replaceLiteral(_ s: String, _ with: String) -> String {
        replace(s, NSRegularExpression.escapedTemplate(for: with))
    }

    func contains(_ s: String) -> Bool { re.firstMatch(in: s, range: whole(s)) != nil }

    /// `Regex.find(s)`: the first match's range.
    func firstRange(_ s: String) -> Range<String.Index>? {
        guard let m = re.firstMatch(in: s, range: whole(s)) else { return nil }
        return Range(m.range, in: s)
    }

    /// Groups (0 = whole match) of the first match; nil groups that didn't take part.
    func firstGroups(_ s: String) -> [String?]? {
        guard let m = re.firstMatch(in: s, range: whole(s)) else { return nil }
        return Self.groups(m, s)
    }

    /// `Regex.matchEntire`.
    func matchEntire(_ s: String) -> [String?]? {
        guard let m = re.firstMatch(in: s, options: [.anchored], range: whole(s)), m.range.length == whole(s).length else { return nil }
        return Self.groups(m, s)
    }

    func allGroups(_ s: String) -> [[String?]] {
        re.matches(in: s, range: whole(s)).map { Self.groups($0, s) }
    }

    /// `String.split(Regex)`.
    func split(_ s: String) -> [String] {
        var out: [String] = []
        var last = s.startIndex
        for m in re.matches(in: s, range: whole(s)) {
            guard let r = Range(m.range, in: s) else { continue }
            out.append(String(s[last..<r.lowerBound]))
            last = r.upperBound
        }
        out.append(String(s[last...]))
        return out
    }

    private static func groups(_ m: NSTextCheckingResult, _ s: String) -> [String?] {
        (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
    }
}

extension Sequence {
    /// Kotlin's `sortedBy` is stable; this keeps ties in their original order.
    func guideSorted<K: Comparable>(by key: (Element) -> K) -> [Element] {
        enumerated().map { ($0.offset, key($0.element), $0.element) }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
            .map { $0.2 }
    }

    /// Kotlin's `distinctBy`: the first of each key, in order.
    func guideDistinct<K: Hashable>(by key: (Element) -> K) -> [Element] {
        var seen = Set<K>()
        return filter { seen.insert(key($0)).inserted }
    }
}

extension String {
    /// Kotlin `trim(c)`.
    func guideTrim(_ c: Character) -> String {
        var s = Substring(self)
        while s.first == c { s = s.dropFirst() }
        while s.last == c { s = s.dropLast() }
        return String(s)
    }

    /// Kotlin `substringAfterLast(delimiter, missing)`.
    func guideAfterLast(_ d: Character, missing: String? = nil) -> String {
        guard let i = lastIndex(of: d) else { return missing ?? self }
        return String(self[index(after: i)...])
    }

    /// Kotlin `substringBeforeLast(delimiter)` (whole string when absent).
    func guideBeforeLast(_ d: Character) -> String {
        guard let i = lastIndex(of: d) else { return self }
        return String(self[..<i])
    }
}

/// Epoch milliseconds now (the default clock of the guide types).
@Sendable public func guideNowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
