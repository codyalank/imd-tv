import Foundation

// Port of data/settings/AppSettings.kt: app-wide settings. Enum raw values are the Kotlin enum names, so backups and
// box-to-box sync with the Android app read and write the same strings.

public enum ThemeId: String, Codable, CaseIterable, Sendable {
    case CELESTIAL_GLASS, CELESTIAL_PLUS, CELESTIAL_RETRO, LIQUID_GLASS, XCUBE_180, GAMESTATION
    public var label: String {
        switch self {
        case .CELESTIAL_GLASS: "Celestial Glass"; case .CELESTIAL_PLUS: "Celestial +"; case .CELESTIAL_RETRO: "Celestial Retro"
        case .LIQUID_GLASS: "Liquid Glass"; case .XCUBE_180: "Xcube 360"; case .GAMESTATION: "Gamestation"
        }
    }
    /// A stored theme name this build doesn't know reads as the default.
    public static func of(_ stored: String?) -> ThemeId { stored.flatMap(ThemeId.init(rawValue:)) ?? .CELESTIAL_GLASS }
}

/// Background colour for Celestial Glass and Liquid Glass. ARGB stops: `glass` dark→light, `liquid` backdrop gradient.
public enum ThemeColour: String, Codable, CaseIterable, Sendable {
    case DEFAULT, PURPLE, TEAL, GREEN, RED, GRAPHITE
    public var label: String { rawValue == "DEFAULT" ? "Default" : rawValue.capitalized }
    public var glass: [UInt32] {
        switch self {
        case .DEFAULT: [0xFF0A1753, 0xFF1A39A6, 0xFF3459CA]; case .PURPLE: [0xFF22104F, 0xFF4B21A0, 0xFF6E45C8]
        case .TEAL: [0xFF06323A, 0xFF0D6F7A, 0xFF1C9AA0]; case .GREEN: [0xFF0A3318, 0xFF1A6E35, 0xFF2F9752]
        case .RED: [0xFF420A12, 0xFF8C1A2A, 0xFFB43544]; case .GRAPHITE: [0xFF12151C, 0xFF29303B, 0xFF444E5E]
        }
    }
    public var liquid: [UInt32] {
        switch self {
        case .DEFAULT: [0xFF0FB5BA, 0xFF7A3CF0]; case .PURPLE: [0xFF9B3CF0, 0xFFF03C9B]; case .TEAL: [0xFF0FB5BA, 0xFF0F5FBA]
        case .GREEN: [0xFF2FBF71, 0xFF0F9AB5]; case .RED: [0xFFF0563C, 0xFFB03CF0]; case .GRAPHITE: [0xFF5A6478, 0xFF262B38]
        }
    }
}

public enum AudioDecoder: String, Codable, CaseIterable, Sendable { case HARDWARE, SOFTWARE }
public enum LogoKind: String, Codable, CaseIterable, Sendable { case PLAYLIST, OPEN_SOURCE, PACK, EPG }
public enum GuideKind: String, Codable, CaseIterable, Sendable { case PLAYLIST, USER, OPEN_SOURCE }
public enum PlayerClock: String, Codable, CaseIterable, Sendable { case OFF, LIVE, ALL }
public enum VideoAspect: String, Codable, CaseIterable, Sendable { case AUTO, WIDE, STANDARD, FILL }
public enum MergeBy: String, Codable, CaseIterable, Sendable { case RESOLUTION, LATENCY }
public enum HeaderSize: String, Codable, CaseIterable, Sendable { case LARGE, MEDIUM, SMALL }
public enum TitleSize: String, Codable, CaseIterable, Sendable {
    case LARGE, MEDIUM, SMALL
    public var scale: Double { switch self { case .LARGE: 1; case .MEDIUM: 0.85; case .SMALL: 0.72 } }
}
public enum EpgTextSize: String, Codable, CaseIterable, Sendable {
    case XLARGE, LARGE, MEDIUM, SMALL
    public var scale: Double { switch self { case .XLARGE: 1.2; case .LARGE: 1.1; case .MEDIUM: 1; case .SMALL: 0.88 } }
}
// 1.1.0 port (guide)
/// Channel logo in the guide header and the info overlay (Appearance › Live TV, #80).
public enum LogoSize: String, Codable, CaseIterable, Sendable {
    case MEDIUM, LARGE, XLARGE
    public var scale: Double { switch self { case .MEDIUM: 1; case .LARGE: 1.35; case .XLARGE: 1.8 } }
}

/// `size` as far as `room` allows: a header with less room shrinks the steps, so Large is still between Medium and
/// X-Large (#80).
public func logoScale(_ size: Double, room: Double) -> Double {
    1 + (size - 1) * min(max((room - 1) / (LogoSize.XLARGE.scale - 1), 0), 1)
}

public enum GuideChannelDisplay: String, Codable, CaseIterable, Sendable { case NAME, LOGO, BOTH }
public enum Dpad: String, Codable, CaseIterable, Sendable {
    case UP, DOWN, LEFT, RIGHT
    /// -1 for Up and Left, 1 for Down and Right.
    public var delta: Int { self == .UP || self == .LEFT ? -1 : 1 }
}
public enum DpadAction: String, Codable, CaseIterable, Sendable {
    case DEFAULT, CHANNEL, PREVIOUS, CHANNEL_PREV, CHANNEL_NEXT, WATCHED_BACK, WATCHED_FORWARD, GUIDE, CATEGORIES, INFO, SETTINGS, NOTHING
    /// The choices offered for an arrow (the old direction-less ones are left out).
    public static var choices: [DpadAction] { allCases.filter { $0 != .DEFAULT && $0 != .CHANNEL && $0 != .PREVIOUS } }
}
public enum VodSort: String, Codable, CaseIterable, Sendable { case PLAYLIST, AZ, ADDED }
public enum SortBy: String, Codable, CaseIterable, Sendable { case PLAYLIST, AZ, MANUAL }
public enum AgeLimit: String, Codable, CaseIterable, Sendable {
    case PG, A12, A15, A18
    public var age: Int { switch self { case .PG: 8; case .A12: 12; case .A15: 15; case .A18: 18 } }
}
public enum UnlockFor: String, Codable, CaseIterable, Sendable { case APP, EVERY_TIME, PROGRAMME }

/// "LEFT=GUIDE,UP=INFO" → the arrows set; unknown names are skipped.
public func parseDpadKeys(_ s: String) -> [Dpad: DpadAction] {
    var out: [Dpad: DpadAction] = [:]
    for kv in s.split(separator: ",") {
        let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2, let k = Dpad(rawValue: parts[0]), let a = DpadAction(rawValue: parts[1]) else { continue }
        out[k] = a
    }
    return out
}

public func encodeDpadKeys(_ m: [Dpad: DpadAction]) -> String {
    Dpad.allCases.compactMap { k in m[k].flatMap { $0 == .DEFAULT ? nil : "\(k.rawValue)=\($0.rawValue)" } }.joined(separator: ",")
}

/// `key`'s action; DEFAULT becomes CHANNEL on the change-channel pair and PREVIOUS on the other.
public func dpadAction(_ key: Dpad, zapLeftRight: Bool, custom: [Dpad: DpadAction]) -> DpadAction {
    let a = custom[key].flatMap { $0 == .DEFAULT ? nil : $0 } ?? (((key == .LEFT || key == .RIGHT) == zapLeftRight) ? .CHANNEL : .PREVIOUS)
    switch a {
    case .CHANNEL: return key.delta < 0 ? .CHANNEL_PREV : .CHANNEL_NEXT
    case .PREVIOUS: return key.delta < 0 ? .WATCHED_FORWARD : .WATCHED_BACK
    default: return a
    }
}

public func channelDelayKey(providerId: String, remoteId: String) -> String { "\(providerId):\(remoteId)" }
public func parseChannelDelays(_ s: String) -> [String: Int] {
    var out: [String: Int] = [:]
    for l in s.split(separator: "\n") {
        guard let eq = l.lastIndex(of: "="), let v = Int(l[l.index(after: eq)...]) else { continue }
        let k = String(l[..<eq]); if !k.isEmpty { out[k] = v }
    }
    return out
}

public let EPG_INTERVALS = [6, 12, 24, 48]
public let START_EARLY = [0, 1, 2, 5, 10]
public let END_LATE = [0, 2, 5, 10, 15, 30]
public let GUIDE_ROWS = [5, 6, 7, 8, 9]
public let SUBTITLE_LANGUAGES = ["ar", "bg", "cs", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "he", "hi", "hr",
                                 "hu", "id", "it", "ja", "ko", "nl", "no", "pl", "pt", "ro", "ru", "sk", "sv", "th", "tr"]

public func headerShiftDp(_ h: HeaderSize) -> Double { switch h { case .LARGE: 0; case .MEDIUM: 70; case .SMALL: 130 } }

/// How many more rows a header size fits than Large, on a 540dp-tall TV.
public func headerRowFactor(_ h: HeaderSize, liquid: Bool) -> Double {
    let area = 540.0 - (liquid ? 334 : 306) - 12
    return (area + headerShiftDp(h)) / area
}

/// Large's 5–9 rows, scaled to the header size.
public func guideRowChoices(_ h: HeaderSize, liquid: Bool) -> [Int] {
    let f = headerRowFactor(h, liquid: liquid)
    return Array(Int((Double(GUIDE_ROWS.first!) * f).rounded())...Int((Double(GUIDE_ROWS.last!) * f).rounded()))
}

/// App-wide settings. Every field has the Android default; Codable with defaults for missing keys.
public struct AppSettings: Codable, Equatable, Sendable {
    public var theme: ThemeId = .CELESTIAL_GLASS
    public var autoplayOnScroll = false
    public var audioDecoder: AudioDecoder = .SOFTWARE
    public var lastChannelOnStart = true
    public var confirmExit = true
    public var startOnBoot = false
    public var epgUpdateIntervalHours = 12
    public var epgUpdateOnStart = false
    public var epgUpdateOnPlaylistChange = true
    public var epgDaysToKeep = 7
    public var epgPastDays = 1
    /// Android stores a Long row id; here the channel key "providerId:remoteId".
    public var lastLiveChannelId: String? = nil
    public var matchTvLanguage = false
    public var logoOrder: [LogoKind] = [.PLAYLIST, .OPEN_SOURCE]
    // 1.1.0 port (setup)
    /// Open-source logos' countries (tv-logos folders, LOGO_FOLDERS); nil = Automatic (Android logoCountries).
    public var logoCountries: Set<String>? = nil
    public var guideOrder: [GuideKind] = [.PLAYLIST, .USER, .OPEN_SOURCE]
    public var borrowSiblingGuide = true
    public var hideHeaderChannels = false
    public var removeNameSymbols = false
    public var themeColour: ThemeColour = .DEFAULT
    public var themeDark = false
    public var showDateTime = true
    public var showDate = true
    public var showPing = false
    public var showRecent = true
    public var railHoldJump = true
    public var guideRows = 5
    public var multiLineGuide = false
    public var wideGuideNames = false
    public var markPlaying = false
    public var subtitlesOn = false
    public var subtitleLanguage: String? = nil
    public var backupFolder: String? = nil
    public var recordingOn = false
    public var startEarlyMin = 2
    public var endLateMin = 5
    public var keepAwake = true
    public var zapLeftRight = false
    public var dpadKeys = ""
    public var backToFullScreen = false
    public var backToCategories = false
    public var holdBackOther = true
    public var guideTimeoutMin = 0
    public var favouritesSortBy: SortBy? = nil
    public var showChannelNumbers = true
    public var clock24h = true
    public var playerClock: PlayerClock = .OFF
    public var liveSubtitlesOn = false
    public var videoAspect: VideoAspect = .AUTO
    public var mergeChannels = false
    public var mergeAcross = false
    public var mergeBy: MergeBy = .RESOLUTION
    public var vodTwoRows = false
    public var titleSize: TitleSize = .LARGE
    public var vodTitleSize: TitleSize = .LARGE
    public var epgTextSize: EpgTextSize = .MEDIUM
    public var guideDisplay: GuideChannelDisplay = .NAME
    public var vodSort: VodSort = .PLAYLIST
    // 1.1.0 port (vod)
    /// Movies & Series › Show Movies & Series tabs (#95): off for live-TV-only use.
    public var vodTabs = true
    /// Playback › Auto-play next episode (#71): when an episode ends, the next one starts.
    public var autoplayNext = true
    /// Home screen cards (#67; on Apple TV the Top Shelf): the last live channel, and Continue watching's titles.
    public var homeLive = true
    public var homeVod = true
    public var parentalOn = false
    public var parentalPin: String? = nil
    public var parentalWord: String? = nil
    public var ageLimit: AgeLimit = .A12
    public var unlockFor: UnlockFor = .APP
    public var catchUpOn = true
    public var headerSize: HeaderSize = .LARGE
    public var previewFade = true
    public var themeLooks: [String: String] = [:]
    public var guidesOff: Set<String> = []
    public var playlistUpdateHours = 24
    public var sportsTab = true
    public var sports: Set<String> = []
    public var sportsSport = "soccer"
    public var sportsLeagues: Set<String> = []
    public var sportsTeams: Set<String> = []
    public var sportsPreviewFade = true
    public var sportsTeamResults = false
    public var sportsFocusPreview = true
    // 1.1.0 port (sports): Spoiler-free (#90), Game reminders (#96), and the sports known when `sports` was saved, so one
    // added since starts switched on (Android's sports_known; never synced).
    public var spoilerFree = false
    public var sportsReminders = false
    public var sportsKnown: Set<String> = Set(BSettings.allSportKeys)
    public var audioDelayMs = 0
    public var channelAudioDelays = ""
    public var bufferSeconds = 0
    // 1.1.0 port (player)
    /// Live pause (#79): minutes of the channel watched kept (tmp storage, via mpv's cache); 0 = off. Per box, as on Android (not in its backups).
    public var timeshiftMinutes = 0
    /// Playback › Match frame rate (#100): full screen asks the TV for the video's rate (tvOS Match Content must allow it).
    public var matchFrameRate = false
    public var lastLiveEntryKey: String? = nil
    // 1.1.0 port (guide)
    /// Seconds a long programme description waits at each end before it scrolls (Appearance › Live TV).
    public var descScrollSec = 3
    public var logoSize: LogoSize = .MEDIUM
    /// #105 / #106: the playlist's name in the player overlay / the guide's top bar (off by default).
    public var playlistInPlayer = false
    public var playlistInGuide = false
    /// #101: keep the category list on the left of the guide (off by default).
    public var railDocked = false
    /// Playback › OK opens full screen (#97): one OK on a channel goes full screen, no preview first.
    public var okFullScreen = false
    /// TV guide › Event channels: name as guide (off by default); and the channels set to it by hand ("providerId:remoteId",
    /// this box only, as on Android).
    public var nameGuideAuto = false
    public var nameGuideChannels: Set<String> = []

    public init() {}

    public init(from decoder: Decoder) throws {
        // Missing or unreadable keys keep their defaults (older/newer stored settings, Android backups).
        self.init()
        let c = try decoder.container(keyedBy: AnyKey.self)
        func v<T: Decodable>(_ k: String, _ cur: T) -> T { (try? c.decodeIfPresent(T.self, forKey: AnyKey(k))) .flatMap { $0 } ?? cur }
        theme = v("theme", theme); autoplayOnScroll = v("autoplayOnScroll", autoplayOnScroll); audioDecoder = v("audioDecoder", audioDecoder)
        lastChannelOnStart = v("lastChannelOnStart", lastChannelOnStart); confirmExit = v("confirmExit", confirmExit)
        startOnBoot = v("startOnBoot", startOnBoot); epgUpdateIntervalHours = v("epgUpdateIntervalHours", epgUpdateIntervalHours)
        epgUpdateOnStart = v("epgUpdateOnStart", epgUpdateOnStart); epgUpdateOnPlaylistChange = v("epgUpdateOnPlaylistChange", epgUpdateOnPlaylistChange)
        epgDaysToKeep = v("epgDaysToKeep", epgDaysToKeep); epgPastDays = v("epgPastDays", epgPastDays)
        lastLiveChannelId = v("lastLiveChannelId", lastLiveChannelId); matchTvLanguage = v("matchTvLanguage", matchTvLanguage)
        logoOrder = v("logoOrder", logoOrder); guideOrder = v("guideOrder", guideOrder); borrowSiblingGuide = v("borrowSiblingGuide", borrowSiblingGuide)
        hideHeaderChannels = v("hideHeaderChannels", hideHeaderChannels); removeNameSymbols = v("removeNameSymbols", removeNameSymbols)
        themeColour = v("themeColour", themeColour); themeDark = v("themeDark", themeDark); showDateTime = v("showDateTime", showDateTime)
        showDate = v("showDate", showDate); showPing = v("showPing", showPing); showRecent = v("showRecent", showRecent)
        railHoldJump = v("railHoldJump", railHoldJump); guideRows = v("guideRows", guideRows); multiLineGuide = v("multiLineGuide", multiLineGuide)
        wideGuideNames = v("wideGuideNames", wideGuideNames); markPlaying = v("markPlaying", markPlaying); subtitlesOn = v("subtitlesOn", subtitlesOn)
        subtitleLanguage = v("subtitleLanguage", subtitleLanguage); backupFolder = v("backupFolder", backupFolder); recordingOn = v("recordingOn", recordingOn)
        startEarlyMin = v("startEarlyMin", startEarlyMin); endLateMin = v("endLateMin", endLateMin); keepAwake = v("keepAwake", keepAwake)
        zapLeftRight = v("zapLeftRight", zapLeftRight); dpadKeys = v("dpadKeys", dpadKeys); backToFullScreen = v("backToFullScreen", backToFullScreen)
        backToCategories = v("backToCategories", backToCategories); holdBackOther = v("holdBackOther", holdBackOther)
        guideTimeoutMin = v("guideTimeoutMin", guideTimeoutMin); favouritesSortBy = v("favouritesSortBy", favouritesSortBy)
        showChannelNumbers = v("showChannelNumbers", showChannelNumbers); clock24h = v("clock24h", clock24h); playerClock = v("playerClock", playerClock)
        liveSubtitlesOn = v("liveSubtitlesOn", liveSubtitlesOn); videoAspect = v("videoAspect", videoAspect); mergeChannels = v("mergeChannels", mergeChannels)
        mergeAcross = v("mergeAcross", mergeAcross); mergeBy = v("mergeBy", mergeBy); vodTwoRows = v("vodTwoRows", vodTwoRows)
        titleSize = v("titleSize", titleSize); vodTitleSize = v("vodTitleSize", vodTitleSize); epgTextSize = v("epgTextSize", epgTextSize)
        guideDisplay = v("guideDisplay", guideDisplay); vodSort = v("vodSort", vodSort); parentalOn = v("parentalOn", parentalOn)
        vodTabs = v("vodTabs", vodTabs); autoplayNext = v("autoplayNext", autoplayNext) // 1.1.0 port (vod)
        homeLive = v("homeLive", homeLive); homeVod = v("homeVod", homeVod)
        parentalPin = v("parentalPin", parentalPin); parentalWord = v("parentalWord", parentalWord); ageLimit = v("ageLimit", ageLimit)
        unlockFor = v("unlockFor", unlockFor); catchUpOn = v("catchUpOn", catchUpOn); headerSize = v("headerSize", headerSize)
        previewFade = v("previewFade", previewFade); themeLooks = v("themeLooks", themeLooks); guidesOff = v("guidesOff", guidesOff)
        playlistUpdateHours = v("playlistUpdateHours", playlistUpdateHours); sportsTab = v("sportsTab", sportsTab); sports = v("sports", sports)
        sportsSport = v("sportsSport", sportsSport); sportsLeagues = v("sportsLeagues", sportsLeagues); sportsTeams = v("sportsTeams", sportsTeams)
        sportsPreviewFade = v("sportsPreviewFade", sportsPreviewFade); sportsTeamResults = v("sportsTeamResults", sportsTeamResults)
        sportsFocusPreview = v("sportsFocusPreview", sportsFocusPreview); audioDelayMs = v("audioDelayMs", audioDelayMs)
        // 1.1.0 port (sports): settings saved before then knew the 0.9.1 sports only.
        spoilerFree = v("spoilerFree", spoilerFree); sportsReminders = v("sportsReminders", sportsReminders)
        let known = v("sportsKnown", Set(BSettings.sportKeys091))
        if !sports.isEmpty { sports.formUnion(Set(BSettings.allSportKeys).subtracting(known)) }
        channelAudioDelays = v("channelAudioDelays", channelAudioDelays); bufferSeconds = v("bufferSeconds", bufferSeconds)
        // 1.1.0 port (player)
        timeshiftMinutes = v("timeshiftMinutes", timeshiftMinutes); matchFrameRate = v("matchFrameRate", matchFrameRate)
        lastLiveEntryKey = v("lastLiveEntryKey", lastLiveEntryKey)
        // 1.1.0 port (setup)
        logoCountries = (try? c.decodeIfPresent(Set<String>.self, forKey: AnyKey("logoCountries"))) ?? nil
        // 1.1.0 port (guide)
        descScrollSec = v("descScrollSec", descScrollSec); logoSize = v("logoSize", logoSize)
        playlistInPlayer = v("playlistInPlayer", playlistInPlayer); playlistInGuide = v("playlistInGuide", playlistInGuide)
        railDocked = v("railDocked", railDocked); okFullScreen = v("okFullScreen", okFullScreen)
        nameGuideAuto = v("nameGuideAuto", nameGuideAuto); nameGuideChannels = v("nameGuideChannels", nameGuideChannels)
    }

    /// The per-theme appearance: colour, mode, guide rows, header size, preview fade.
    public func look() -> String { [themeColour.rawValue, String(themeDark), String(guideRows), headerSize.rawValue, String(previewFade)].joined(separator: ";") }

    /// Switch theme: stash this theme's look, bring back `t`'s (defaults the first time).
    public func withTheme(_ t: ThemeId) -> AppSettings {
        if t == theme { return self }
        var looks = themeLooks; looks[theme.rawValue] = look()
        let v = looks[t.rawValue]?.split(separator: ";", omittingEmptySubsequences: false).map(String.init) ?? []
        let d = AppSettings()
        var s = self
        s.theme = t
        looks[t.rawValue] = nil
        s.themeLooks = looks
        s.themeColour = v.count > 0 ? ThemeColour(rawValue: v[0]) ?? d.themeColour : d.themeColour
        s.themeDark = v.count > 1 ? Bool(v[1]) ?? d.themeDark : d.themeDark
        s.guideRows = v.count > 2 ? Int(v[2]) ?? d.guideRows : d.guideRows
        s.headerSize = v.count > 3 ? HeaderSize(rawValue: v[3]) ?? d.headerSize : d.headerSize
        s.previewFade = v.count > 4 ? Bool(v[4]) ?? d.previewFade : d.previewFade
        return s.clamped()
    }

    /// Header size change: Channels in guide follows, so the guide keeps about the same row height.
    public func withHeader(_ h: HeaderSize) -> AppSettings {
        let liquid = theme == .LIQUID_GLASS
        let n = Int((Double(guideRows) / headerRowFactor(headerSize, liquid: liquid) * headerRowFactor(h, liquid: liquid)).rounded())
        let choices = guideRowChoices(h, liquid: liquid)
        var s = self; s.headerSize = h; s.guideRows = min(max(n, choices.first!), choices.last!)
        return s
    }

    public func resetAppearance() -> AppSettings {
        let d = AppSettings(); var s = self
        s.theme = d.theme; s.themeColour = d.themeColour; s.themeDark = d.themeDark; s.guideRows = d.guideRows; s.headerSize = d.headerSize
        s.previewFade = d.previewFade; s.themeLooks = [:]; s.multiLineGuide = d.multiLineGuide; s.wideGuideNames = d.wideGuideNames
        s.markPlaying = d.markPlaying; s.showDateTime = d.showDateTime; s.showDate = d.showDate; s.clock24h = d.clock24h
        s.playerClock = d.playerClock; s.epgTextSize = d.epgTextSize
        s.playlistInPlayer = d.playlistInPlayer; s.playlistInGuide = d.playlistInGuide; s.railDocked = d.railDocked; s.logoSize = d.logoSize // 1.1.0 port (guide)
        return s
    }

    public func clamped() -> AppSettings {
        var s = self
        if !EPG_INTERVALS.contains(s.epgUpdateIntervalHours) { s.epgUpdateIntervalHours = 12 }
        if !EPG_INTERVALS.contains(s.playlistUpdateHours) { s.playlistUpdateHours = 24 }
        s.epgDaysToKeep = min(max(s.epgDaysToKeep, 1), 14)
        s.epgPastDays = min(max(s.epgPastDays, 0), 7)
        if !START_EARLY.contains(s.startEarlyMin) { s.startEarlyMin = 2 }
        if !END_LATE.contains(s.endLateMin) { s.endLateMin = 5 }
        s.guideRows = min(max(s.guideRows, GUIDE_ROWS.first!), 15)
        return s
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}
