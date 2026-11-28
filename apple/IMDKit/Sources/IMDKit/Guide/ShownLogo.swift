import Foundation

public let TV_LOGOS_RAW = "https://raw.githubusercontent.com/tv-logo/tv-logos/main/"

/// Where a channel logo can come from; the setting is an order of these (first available wins). Port of settings.LogoKind.
public enum LogoSourceKind: String, CaseIterable, Sendable, Codable {
    case playlist = "PLAYLIST", openSource = "OPEN_SOURCE", pack = "PACK"
    /// The icon in the channel's guide (XMLTV), e.g. from Your EPG sources (issue #4).
    case epg = "EPG"
    public var label: String {
        switch self { case .playlist: "Playlist"; case .openSource: "Open-source logos"; case .pack: "My logo pack"; case .epg: "EPG logos" }
    }
    public static let defaultOrder: [LogoSourceKind] = [.playlist, .openSource]
}

/// A channel's logos besides the playlist's own (`Channel.logo`), as `GuideStore.channelLogos` gives them.
public struct ChannelLogos: Equatable, Hashable, Sendable, Codable {
    /// Hand-picked: a file path or URL. Always wins.
    public var customLogo: String?
    /// tv-logos path, e.g. `countries/united-kingdom/hd/sky-sports-main-event-uhd-uk.png` (not a URL).
    public var builtinLogo: String?
    /// File path of the logo matched from the user's logo pack.
    public var packLogo: String?
    /// The <icon> of the guide channel it is linked to.
    public var epgLogo: String?
    public init(customLogo: String? = nil, builtinLogo: String? = nil, packLogo: String? = nil, epgLogo: String? = nil) {
        self.customLogo = customLogo; self.builtinLogo = builtinLogo; self.packLogo = packLogo; self.epgLogo = epgLogo
    }
}

/// Spec §4.1 with the user's order: a hand-picked logo always wins, then the first source that has one. nil → the number tile.
public func shownLogo(playlistLogo: String?, _ logos: ChannelLogos, order: [LogoSourceKind]) -> String? {
    shownLogos(playlistLogo: playlistLogo, logos, order: order).first
}

/// Every logo the channel has, in `shownLogo`'s order: the next is tried when one fails to load.
public func shownLogos(playlistLogo: String?, _ logos: ChannelLogos, order: [LogoSourceKind]) -> [String] {
    [logos.customLogo].compactMap { $0} + order.compactMap { k in
        switch k {
        case .playlist: return playlistLogo
        case .openSource: return logos.builtinLogo.map { TV_LOGOS_RAW + $0 }
        case .pack: return logos.packLogo
        case .epg: return logos.epgLogo
        }
    }
}

public func shownLogos(_ channel: Channel, _ logos: ChannelLogos?, order: [LogoSourceKind]) -> [String] {
    shownLogos(playlistLogo: channel.logo, logos ?? ChannelLogos(), order: order)
}
