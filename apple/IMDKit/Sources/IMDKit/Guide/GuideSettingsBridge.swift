import Foundation

/// Bridges from AppSettings' enums (same raw values) so the app can pass `settings.guideOrder` / `settings.logoOrder` straight in.
public extension GuideSourceKind {
    init(_ k: GuideKind) { self = GuideSourceKind(rawValue: k.rawValue) ?? .playlist }
    static func order(_ ks: [GuideKind]) -> [GuideSourceKind] { ks.compactMap { GuideSourceKind(rawValue: $0.rawValue) } }
}

public extension LogoSourceKind {
    init(_ k: LogoKind) { self = LogoSourceKind(rawValue: k.rawValue) ?? .playlist }
    static func order(_ ks: [LogoKind]) -> [LogoSourceKind] { ks.compactMap { LogoSourceKind(rawValue: $0.rawValue) } }
}
