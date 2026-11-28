import Foundation

/// Built-in name clean-up rules (spec §4.4). Stored in `NameRule.pattern` by raw value (the Kotlin enum names).
/// Declaration order is the default rule order: `qualitySuffix` only strips trailing tokens,
/// so it runs after the rules that remove trailing noise ("HD (Backup)", "HD +1").
public enum BuiltinRule: String, CaseIterable, Sendable, Codable {
    case countryPrefix = "COUNTRY_PREFIX", brackets = "BRACKETS", vip = "VIP", plusOne = "PLUS_ONE", qualitySuffix = "QUALITY_SUFFIX"
}

public enum NameRuleType: String, Sendable, Codable { case builtin = "BUILTIN", findReplace = "FIND_REPLACE", regex = "REGEX" }

/// A provider's channel-name rule (port of NameRuleEntity).
public struct NameRule: Equatable, Hashable, Sendable, Codable {
    public var id: Int64
    public var provider: String
    public var order: Int
    public var enabled: Bool
    public var type: NameRuleType
    /// For `.builtin`: the `BuiltinRule` raw value.
    public var pattern: String
    public var replacement: String?
    public init(id: Int64 = 0, provider: String, order: Int, enabled: Bool, type: NameRuleType, pattern: String, replacement: String? = nil) {
        self.id = id; self.provider = provider; self.order = order; self.enabled = enabled; self.type = type
        self.pattern = pattern; self.replacement = replacement
    }

    /// Every built-in rule, enabled, in the default order (what a new provider starts with).
    public static func defaults(provider: String) -> [NameRule] {
        BuiltinRule.allCases.enumerated().map { i, r in
            NameRule(provider: provider, order: i, enabled: true, type: .builtin, pattern: r.rawValue)
        }
    }
}

/// Applies a provider's enabled name rules in `order`, then lower-cases, collapses whitespace and trims
/// (spec §4.4). Used on both channel names and XMLTV display names so they compare equal.
public struct NameNormaliser: Sendable {
    private let steps: [@Sendable (String) -> String]

    public init(_ rules: [NameRule]) {
        steps = rules.filter(\.enabled).guideSorted(by: \.order).compactMap(Self.step)
    }

    public func normalise(_ name: String) -> String {
        let s = steps.reduce(name) { acc, f in f(acc) }.lowercased()
        return NameNormaliser.whitespace.replaceLiteral(s, " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func step(_ rule: NameRule) -> (@Sendable (String) -> String)? {
        switch rule.type {
        case .builtin:
            guard let b = BuiltinRule(rawValue: rule.pattern) else { return nil }
            return { applyBuiltin(b, $0) }
        case .findReplace:
            guard !rule.pattern.isEmpty else { return nil }
            let find = rule.pattern, repl = rule.replacement ?? ""
            return { $0.replacingOccurrences(of: find, with: repl, options: .caseInsensitive) }
        case .regex:
            guard let re = GuideRegex(trying: rule.pattern) else { return nil }
            let repl = rule.replacement ?? ""
            return { re.replace($0, repl) }
        }
    }

    public static func applyBuiltin(_ rule: BuiltinRule, _ s: String) -> String {
        switch rule {
        case .countryPrefix: return countryPrefix.replaceLiteral(s, "")
        case .qualitySuffix: return qualitySuffix.replaceLiteral(s, "")
        case .plusOne: return plusOne.replaceLiteral(s, " ")
        case .brackets: return brackets.replaceLiteral(s, " ")
        case .vip: return vip.replaceLiteral(s, " ")
        }
    }

    static let whitespace = GuideRegex(#"[\s\p{Z}]+"#)
    /// `UK:`, `|UK|`, `[UK]`, `UK -` — an upper-case 2–3 letter code at the start.
    static let countryPrefix = GuideRegex(#"^[\s\p{Z}]*(?:\|[A-Z]{2,3}\||\[[A-Z]{2,3}\]|[A-Z]{2,3}[\s\p{Z}]*[:|]|[A-Z]{2,3}[\s\p{Z}]+-)[\s\p{Z}]*"#)
    /// One or more trailing quality tokens.
    static let qualitySuffix = GuideRegex(#"(?i)(?:[\s\p{Z}\-|]+(?:FHD|UHD|HD|SD|4K))+[\s\p{Z}]*$"#)
    static let plusOne = GuideRegex(#"[\s\p{Z}]*\+[\s\p{Z}]*1(?!\d)"#)
    static let brackets = GuideRegex(#"\([^)]*\)|\[[^\]]*\]|\{[^}]*\}"#)
    static let vip = GuideRegex(#"(?i)\[VIP\]|\bVIP\b"#)
}
