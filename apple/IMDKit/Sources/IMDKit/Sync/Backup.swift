import Foundation

// Port of data/backup/Backup.kt: the JSON backup file (spec §7) and the settings part of a sync snapshot.
// Never holds a username or password; enums are stored by Kotlin name so unknown ones read as defaults.

public let BACKUP_VERSION = 1

public struct BackupError: Error, Equatable, LocalizedError, Sendable {
    public enum Code: Sendable, Equatable { case unreadable, newer, unknownType }
    public var code: Code
    public var message: String
    public init(_ code: Code, _ message: String) { self.code = code; self.message = message }
    public var errorDescription: String? { message }

    static let unreadable = BackupError(.unreadable, "Not a readable backup file")
    static let newer = BackupError(.newer, "This backup was made by a newer version of the app")
}

/// The backup document. `version` is checked before the body is read.
public struct Backup: BackupWireCodable, Equatable, Sendable {
    public var version: Int = BACKUP_VERSION
    public var playlists: [BPlaylist]
    public var settings: BSettings

    public init(version: Int = BACKUP_VERSION, playlists: [BPlaylist], settings: BSettings) {
        self.version = version; self.playlists = playlists; self.settings = settings
    }
    init(wireDefaults: Void) { playlists = []; settings = BSettings() }
    static let wireFields: [BackupWireField<Backup>] = [
        .init("version", \.version), .init("playlists", \.playlists, required: true), .init("settings", \.settings, required: true),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// One playlist. `type` is the Android ProviderType name (XTREAM, M3U, STALKER, PLEX, …), `streamFormat` TS/HLS.
public struct BPlaylist: BackupWireCodable, Equatable, Sendable {
    public var name = ""
    public var type = ""
    /// Xtream/Stalker/media server: the server address. M3U: the link with its login replaced by `~iptvu~`/`~iptvp~`.
    public var url = ""
    public var userAgent: String? = nil
    public var streamFormat = "TS"
    public var nameStrip = ""
    public var epgSources: [BEpgSource] = []
    public var categories: [BCategory] = []
    public var groups: [BGroup] = []
    public var favourites: [BFavourite] = []
    public var categoryStrip = ""
    /// Where movies and episodes were left (older backups have none).
    public var progress: [BProgress] = []
    /// The user's channel order within live categories.
    public var channelOrder: [BChannelOrder] = []
    /// Kinds the playlist doesn't load (older backups: all loaded).
    public var contentOff = ""
    /// "Use this playlist" (older backups: on).
    public var enabled = true
    public var channelNumbers: [BChannelNumber] = []
    /// Channels with Parental Lock on, by remote id.
    public var lockedChannels: [String] = []
    /// Channels hidden one by one, by remote id.
    public var hiddenChannels: [String] = []
    public var channelEdits: [BChannelEdit] = []
    public var merges: [BMerge] = []
    public var mergeOn = true
    public var guideLinks: [BGuideLink] = []

    public init(name: String, type: String, url: String, userAgent: String?, streamFormat: String, nameStrip: String,
                epgSources: [BEpgSource] = [], categories: [BCategory] = [], groups: [BGroup] = [], favourites: [BFavourite] = [],
                categoryStrip: String = "", progress: [BProgress] = [], channelOrder: [BChannelOrder] = [], contentOff: String = "",
                enabled: Bool = true, channelNumbers: [BChannelNumber] = [], lockedChannels: [String] = [], hiddenChannels: [String] = [],
                channelEdits: [BChannelEdit] = [], merges: [BMerge] = [], mergeOn: Bool = true, guideLinks: [BGuideLink] = []) {
        self.name = name; self.type = type; self.url = url; self.userAgent = userAgent; self.streamFormat = streamFormat
        self.nameStrip = nameStrip; self.epgSources = epgSources; self.categories = categories; self.groups = groups
        self.favourites = favourites; self.categoryStrip = categoryStrip; self.progress = progress; self.channelOrder = channelOrder
        self.contentOff = contentOff; self.enabled = enabled; self.channelNumbers = channelNumbers; self.lockedChannels = lockedChannels
        self.hiddenChannels = hiddenChannels; self.channelEdits = channelEdits; self.merges = merges; self.mergeOn = mergeOn
        self.guideLinks = guideLinks
    }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BPlaylist>] = [
        .init("name", \.name, required: true), .init("type", \.type, required: true), .init("url", \.url, required: true),
        .init("userAgent", \.userAgent, required: true), .init("streamFormat", \.streamFormat, required: true),
        .init("nameStrip", \.nameStrip, required: true), .init("epgSources", \.epgSources, required: true),
        .init("categories", \.categories, required: true), .init("groups", \.groups, required: true),
        .init("favourites", \.favourites, required: true), .init("categoryStrip", \.categoryStrip), .init("progress", \.progress),
        .init("channelOrder", \.channelOrder), .init("contentOff", \.contentOff), .init("enabled", \.enabled),
        .init("channelNumbers", \.channelNumbers), .init("lockedChannels", \.lockedChannels), .init("hiddenChannels", \.hiddenChannels),
        .init("channelEdits", \.channelEdits), .init("merges", \.merges), .init("mergeOn", \.mergeOn), .init("guideLinks", \.guideLinks),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// A renamed channel, its own guide offset, or a logo picked by web address.
public struct BChannelEdit: BackupWireCodable, Equatable, Sendable {
    public var channel = ""
    public var name: String? = nil
    public var offsetMinutes: Int? = nil
    public var logo: String? = nil
    public init(channel: String, name: String? = nil, offsetMinutes: Int? = nil, logo: String? = nil) {
        self.channel = channel; self.name = name; self.offsetMinutes = offsetMinutes; self.logo = logo
    }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BChannelEdit>] = [
        .init("channel", \.channel, required: true), .init("name", \.name), .init("offsetMinutes", \.offsetMinutes), .init("logo", \.logo),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// "Use guide from…" / "Remove guide": `source` = the guide's address, or "own:N" for the playlist's own guide N;
/// `xmltvId` "" = no guide.
public struct BGuideLink: BackupWireCodable, Equatable, Sendable {
    public var channel = "", source = "", xmltvId = ""
    public init(channel: String, source: String, xmltvId: String) { self.channel = channel; self.source = source; self.xmltvId = xmltvId }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BGuideLink>] = [
        .init("channel", \.channel, required: true), .init("source", \.source, required: true), .init("xmltvId", \.xmltvId, required: true),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// `member` plays through `head`; both remote ids.
public struct BMerge: BackupWireCodable, Equatable, Sendable {
    public var member = "", head = ""
    public init(member: String, head: String) { self.member = member; self.head = head }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BMerge>] = [.init("member", \.member, required: true), .init("head", \.head, required: true)]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

public struct BChannelNumber: BackupWireCodable, Equatable, Sendable {
    public var channel = ""
    public var number = 0
    public init(channel: String, number: Int) { self.channel = channel; self.number = number }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BChannelNumber>] = [.init("channel", \.channel, required: true), .init("number", \.number, required: true)]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// `url` nil = the playlist's own guide, whose URL carries the login: restored from the new login.
public struct BEpgSource: BackupWireCodable, Equatable, Sendable {
    public var url: String? = nil
    public var name: String? = nil
    public var priority = 0
    public var offsetMinutes = 0
    public init(url: String?, name: String?, priority: Int, offsetMinutes: Int) {
        self.url = url; self.name = name; self.priority = priority; self.offsetMinutes = offsetMinutes
    }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BEpgSource>] = [
        .init("url", \.url, required: true), .init("name", \.name, required: true), .init("priority", \.priority, required: true),
        .init("offsetMinutes", \.offsetMinutes, required: true),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// `kind` LIVE/MOVIE/SERIES; `sortBy` PLAYLIST/AZ/MANUAL (nil in backups from before Sort by).
public struct BCategory: BackupWireCodable, Equatable, Sendable {
    public var kind = "", remoteId = ""
    public var hidden = false
    public var sortOrder = 0
    public var pinned = false
    public var sortBy: String? = nil
    public var parentalLock = false
    public init(kind: String, remoteId: String, hidden: Bool, sortOrder: Int, pinned: Bool, sortBy: String? = nil, parentalLock: Bool = false) {
        self.kind = kind; self.remoteId = remoteId; self.hidden = hidden; self.sortOrder = sortOrder; self.pinned = pinned
        self.sortBy = sortBy; self.parentalLock = parentalLock
    }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BCategory>] = [
        .init("kind", \.kind, required: true), .init("remoteId", \.remoteId, required: true), .init("hidden", \.hidden, required: true),
        .init("sortOrder", \.sortOrder, required: true), .init("pinned", \.pinned, required: true), .init("sortBy", \.sortBy),
        .init("parentalLock", \.parentalLock),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// A custom group; `channels` are channel remoteIds in group order; `placement` TOP/NORMAL/BOTTOM.
public struct BGroup: BackupWireCodable, Equatable, Sendable {
    public var name = ""
    public var sortOrder = 0
    public var channels: [String] = []
    public var placement = "NORMAL"
    public var sortBy: String? = nil
    public init(name: String, sortOrder: Int, channels: [String], placement: String = "NORMAL", sortBy: String? = nil) {
        self.name = name; self.sortOrder = sortOrder; self.channels = channels; self.placement = placement; self.sortBy = sortBy
    }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BGroup>] = [
        .init("name", \.name, required: true), .init("sortOrder", \.sortOrder, required: true), .init("channels", \.channels, required: true),
        .init("placement", \.placement), .init("sortBy", \.sortBy),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

public struct BFavourite: BackupWireCodable, Equatable, Sendable {
    public var kind = "", remoteId = ""
    public init(kind: String, remoteId: String) { self.kind = kind; self.remoteId = remoteId }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BFavourite>] = [.init("kind", \.kind, required: true), .init("remoteId", \.remoteId, required: true)]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// `category` is a LIVE category remoteId; `channels` the placed channels' remoteIds in order.
public struct BChannelOrder: BackupWireCodable, Equatable, Sendable {
    public var category = ""
    public var channels: [String] = []
    public init(category: String, channels: [String]) { self.category = category; self.channels = channels }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BChannelOrder>] = [.init("category", \.category, required: true), .init("channels", \.channels, required: true)]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

/// `remoteId` of the movie or series; `episode` the episode's remoteId ("" for a movie). Times in epoch / ms.
public struct BProgress: BackupWireCodable, Equatable, Sendable {
    public var kind = "", remoteId = "", episode = ""
    public var positionMs: Int64 = 0, durationMs: Int64 = 0, updatedAt: Int64 = 0
    public var completed = false
    public init(kind: String, remoteId: String, episode: String, positionMs: Int64, durationMs: Int64, updatedAt: Int64, completed: Bool) {
        self.kind = kind; self.remoteId = remoteId; self.episode = episode; self.positionMs = positionMs; self.durationMs = durationMs
        self.updatedAt = updatedAt; self.completed = completed
    }
    init(wireDefaults: Void) {}
    static let wireFields: [BackupWireField<BProgress>] = [
        .init("kind", \.kind, required: true), .init("remoteId", \.remoteId, required: true), .init("episode", \.episode, required: true),
        .init("positionMs", \.positionMs, required: true), .init("durationMs", \.durationMs, required: true),
        .init("updatedAt", \.updatedAt, required: true), .init("completed", \.completed, required: true),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }
}

// MARK: - Encode / decode

/// Pretty-printed like the Android file (key order and indentation differ; readers don't care). Sorted keys: stable output.
public func encodeBackup(_ b: Backup) throws -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
    return String(decoding: try e.encode(b), as: UTF8.self)
}

/// The version is read before the body, so a newer file is named as such even when its shape has changed.
public func decodeBackup(_ s: String) throws -> Backup { try decodeBackup(Data(s.utf8)) }

public func decodeBackup(_ data: Data) throws -> Backup {
    guard let tree = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] else { throw BackupError.unreadable }
    // kotlinx intOrNull: a whole number, not a bool or a string.
    guard let n = tree["version"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let version = Int(exactly: n.doubleValue) else {
        throw BackupError.unreadable
    }
    if version > BACKUP_VERSION { throw BackupError.newer }
    do { return try JSONDecoder().decode(Backup.self, from: data) } catch { throw BackupError.unreadable }
}

/// "iptv-backup-2026-11-28.json", the Android name (local date).
public func backupFileName(_ date: Date = Date(), calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "iptv-backup-%04d-%02d-%02d.json", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}
