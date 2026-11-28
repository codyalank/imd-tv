import Foundation

/// An XMLTV source of a provider (port of EpgSourceEntity).
public struct EpgSource: Equatable, Hashable, Sendable, Codable, Identifiable {
    /// `origin` of provider/user URLs.
    public static let originPlaylist = "PLAYLIST"
    /// `origin` of epgshare01 files managed by the app.
    public static let originEpgShare = "EPGSHARE"

    public var id: Int64
    public var provider: String
    public var url: String
    public var priority: Int
    public var offsetMinutes: Int
    /// Epoch ms of the last good import.
    public var lastFetched: Int64?
    public var name: String?
    public var lastStatus: String?
    public var origin: String
    /// The programme generation the guide shows; an import writes the next one, then switches (no long write lock).
    public var gen: Int

    public init(id: Int64 = 0, provider: String, url: String, priority: Int, offsetMinutes: Int = 0, lastFetched: Int64? = nil,
                name: String? = nil, lastStatus: String? = nil, origin: String = EpgSource.originPlaylist, gen: Int = 0) {
        self.id = id; self.provider = provider; self.url = url; self.priority = priority; self.offsetMinutes = offsetMinutes
        self.lastFetched = lastFetched; self.name = name; self.lastStatus = lastStatus; self.origin = origin; self.gen = gen
    }
}

/// One row per (source, xmltv id, display name): an XMLTV channel can have several display names (port of EpgChannelEntity).
public struct EpgChannelRow: Equatable, Hashable, Sendable, Codable {
    public var sourceId: Int64
    public var xmltvId: String
    public var displayName: String
    public var normalisedName: String
    public var icon: String?
    public init(sourceId: Int64, xmltvId: String, displayName: String, normalisedName: String, icon: String?) {
        self.sourceId = sourceId; self.xmltvId = xmltvId; self.displayName = displayName; self.normalisedName = normalisedName; self.icon = icon
    }
}

/// `"<sourceId>|<xmltvId>"`, the programme table's channel key.
public func epgChannelKey(_ sourceId: Int64, _ xmltvId: String) -> String { "\(sourceId)|\(xmltvId)" }

/// A stored programme (port of ProgrammeEntity). Times are epoch ms on the guide's clock (no offset).
public struct EpgProgrammeRow: Equatable, Hashable, Sendable, Codable {
    public var id: Int64
    public var sourceId: Int64
    /// `epgChannelKey(sourceId, xmltvId)`
    public var channelKey: String
    public var start: Int64
    public var stop: Int64
    public var title: String
    public var desc: String?
    public var episodeNum: String?
    public var icon: String?
    /// Import generation; only rows of the source's current `EpgSource.gen` are shown.
    public var gen: Int
    /// Age from the XMLTV `<rating>` (parental controls); nil = unrated.
    public var ageRating: Int?
    public init(id: Int64 = 0, sourceId: Int64, channelKey: String, start: Int64, stop: Int64, title: String, desc: String? = nil,
                episodeNum: String? = nil, icon: String? = nil, gen: Int = 0, ageRating: Int? = nil) {
        self.id = id; self.sourceId = sourceId; self.channelKey = channelKey; self.start = start; self.stop = stop; self.title = title
        self.desc = desc; self.episodeNum = episodeNum; self.icon = icon; self.gen = gen; self.ageRating = ageRating
    }
}

/// A channel's guide link (port of EpgLinkEntity). `channelId` is the provider's `Channel.remoteId`.
public struct EpgLink: Equatable, Hashable, Sendable, Codable {
    public var channelId: String
    public var sourceId: Int64
    public var xmltvId: String
    public var manual: Bool
    public init(channelId: String, sourceId: Int64, xmltvId: String, manual: Bool) {
        self.channelId = channelId; self.sourceId = sourceId; self.xmltvId = xmltvId; self.manual = manual
    }
    /// #54 Remove guide: a manual link to nothing, so the matcher and sibling borrowing leave the channel without a guide.
    public var isNoGuide: Bool { xmltvId.isEmpty }
    public static func noGuide(_ channelId: String) -> EpgLink { EpgLink(channelId: channelId, sourceId: 0, xmltvId: "", manual: true) }
}

/// A programme on a channel's own clock (EPG offset already applied). Port of GuideRepository.GuideProgramme.
public struct GuideProgramme: Equatable, Hashable, Sendable, Codable {
    public var title: String
    public var desc: String?
    public var episodeNum: String?
    public var start: Int64
    public var stop: Int64
    public var ageRating: Int?
    public var icon: String?
    public init(title: String, desc: String?, episodeNum: String?, start: Int64, stop: Int64, ageRating: Int? = nil, icon: String? = nil) {
        self.title = title; self.desc = desc; self.episodeNum = episodeNum; self.start = start; self.stop = stop
        self.ageRating = ageRating; self.icon = icon
    }
}

/// What is on a channel at a moment, and what follows.
public struct GuideNowNext: Equatable, Sendable {
    public var now: GuideProgramme?
    public var next: GuideProgramme?
    public init(now: GuideProgramme?, next: GuideProgramme?) { self.now = now; self.next = next }
}

/// A programme found by `GuideStore.search`, on the clock of channel `channelId`.
public struct GuideSearchHit: Equatable, Sendable {
    public var channelId: String
    public var programme: GuideProgramme
    public init(channelId: String, programme: GuideProgramme) { self.channelId = channelId; self.programme = programme }
}

/// `matched` includes `borrowed`.
public struct EpgMatchResult: Equatable, Sendable {
    public var matched: Int
    public var unmatched: Int
    public var borrowed: Int
    public init(matched: Int, unmatched: Int, borrowed: Int = 0) { self.matched = matched; self.unmatched = unmatched; self.borrowed = borrowed }
}

/// Where the guide can come from; the setting is an order of these (spec §5.1). Port of settings.GuideKind.
public enum GuideSourceKind: String, CaseIterable, Sendable, Codable {
    case playlist = "PLAYLIST", user = "USER", openSource = "OPEN_SOURCE"
    public var label: String {
        switch self { case .playlist: "Playlist"; case .user: "Your EPG sources"; case .openSource: "Open-source guide" }
    }
    public static let defaultOrder: [GuideSourceKind] = [.playlist, .user, .openSource]
}

/// Channel override if set, otherwise its EPG source's offset (spec §4.4).
public func effectiveOffsetMinutes(channelOverride: Int?, source: EpgSource) -> Int { channelOverride ?? source.offsetMinutes }
