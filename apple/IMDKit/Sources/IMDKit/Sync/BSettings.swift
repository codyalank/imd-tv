import Foundation

/// The settings part of a backup / sync snapshot: `AppSettings` minus the per-box ones, enums by Kotlin name
/// (port of Backup.kt's BSettings). Key names and shapes are exactly Android's.
public struct BSettings: BackupWireCodable, Equatable, Sendable {
    private static let d = AppSettings()
    /// Android's Sport.entries keys, AppSettings().sports there (1.1.0).
    public static let allSportKeys = ["soccer", "football", "basketball", "hockey", "baseball", "rugby", "rugby-league", "australian-football", "cricket",
                                      "racing", "golf", "tennis", "mma", "nascar", "motorsport", "boxing", "darts", "handball", "gaelic", "wrestling", "lacrosse"]
    /// The sports of 0.9.1, which the tvOS port began from: a saved set without sportsKnown knew only these.
    public static let sportKeys091 = ["soccer", "football", "basketball", "hockey", "rugby", "cricket", "racing", "golf", "mma"]

    public var theme = d.theme.rawValue
    public var themeColour = d.themeColour.rawValue
    public var autoplayOnScroll = d.autoplayOnScroll
    public var audioDecoder = d.audioDecoder.rawValue
    public var lastChannelOnStart = d.lastChannelOnStart
    public var confirmExit = d.confirmExit
    public var startOnBoot = d.startOnBoot
    public var epgUpdateIntervalHours = d.epgUpdateIntervalHours
    public var epgUpdateOnStart = d.epgUpdateOnStart
    public var epgUpdateOnPlaylistChange = d.epgUpdateOnPlaylistChange
    public var epgDaysToKeep = d.epgDaysToKeep
    public var epgPastDays = d.epgPastDays
    public var matchTvLanguage = d.matchTvLanguage
    public var logoOrder = d.logoOrder.map(\.rawValue)
    // 1.1.0 port (setup): Settings › Open-source logos; nil = Automatic.
    public var logoCountries: [String]? = nil
    public var guideOrder = d.guideOrder.map(\.rawValue)
    public var borrowSiblingGuide = d.borrowSiblingGuide
    public var hideHeaderChannels = d.hideHeaderChannels
    public var showDateTime = d.showDateTime
    public var showPing = d.showPing
    public var subtitlesOn = d.subtitlesOn
    public var subtitleLanguage: String? = d.subtitleLanguage
    public var recordingOn = d.recordingOn
    /// INTERNAL / USB / SMB (not in the Swift AppSettings yet: carried through here).
    public var recordTo = "INTERNAL"
    /// 1.1.0 port: Android-only (Multi-Watch picture in picture, external player): carried through like recordTo.
    public var multiPip = false
    public var externalPlayer = false
    public var startEarlyMin = d.startEarlyMin
    public var endLateMin = d.endLateMin
    public var keepAwake = d.keepAwake
    /// Recording share (no password ever). Not in the Swift AppSettings yet: carried through here.
    public var smbServer = "", smbShare = "", smbFolder = "", smbUser = ""
    public var playlistUpdateHours = d.playlistUpdateHours
    public var sportsTab = d.sportsTab
    // 1.1.0 port (sports)
    public var spoilerFree = d.spoilerFree
    public var sportsReminders = d.sportsReminders
    public var sports: [String] = allSportKeys
    public var sportsSport = d.sportsSport
    public var sportsLeagues: [String] = []
    public var sportsTeams: [String] = []
    public var sportsPreviewFade = d.sportsPreviewFade
    public var sportsTeamResults = d.sportsTeamResults
    public var sportsFocusPreview = d.sportsFocusPreview
    public var guideRows = d.guideRows
    public var multiLineGuide = d.multiLineGuide
    public var zapLeftRight = d.zapLeftRight
    public var dpadKeys = d.dpadKeys
    public var backToFullScreen = d.backToFullScreen
    public var backToCategories = d.backToCategories
    public var showChannelNumbers = d.showChannelNumbers
    public var clock24h = d.clock24h
    /// Old backups: true = Universal; read only when `playerClockMode` is absent.
    public var playerClock = false
    public var playerClockMode: String? = nil
    public var showDate = d.showDate
    public var themeLooks: [String: String] = [:]
    public var guidesOff: [String] = []
    public var liveSubtitlesOn = d.liveSubtitlesOn
    public var videoAspect: String? = nil
    public var vodTwoRows = d.vodTwoRows
    public var titleSize: String? = nil
    public var vodTitleSize: String? = nil
    public var epgTextSize: String? = nil
    /// Old backups only.
    public var guideLogos = false
    public var guideDisplay: String? = nil
    public var vodSort: String? = nil
    // 1.1.0 port (vod): Android's BSettings names.
    public var vodTabs = d.vodTabs
    public var autoplayNext = d.autoplayNext
    public var homeLive = d.homeLive
    public var homeVod = d.homeVod
    /// Parental controls: the PIN and backup word as hashes only.
    public var parentalOn = false
    public var parentalPin: String? = nil
    public var parentalWord: String? = nil
    public var ageLimit: String? = nil
    public var unlockFor: String? = nil
    public var catchUpOn = d.catchUpOn
    public var holdBackOther = d.holdBackOther
    public var guideTimeoutMin = d.guideTimeoutMin
    public var favouritesSortBy: String? = nil
    public var showRecent = d.showRecent
    public var railHoldJump = d.railHoldJump
    public var wideGuideNames = d.wideGuideNames
    public var markPlaying = d.markPlaying
    public var headerSize = d.headerSize.rawValue
    public var previewFade = d.previewFade
    public var themeDark = d.themeDark
    /// The guide order with "Your EPG sources"; absent in older backups, whose `guideOrder` then gets it added.
    public var guideKinds: [String]? = nil
    public var removeNameSymbols = d.removeNameSymbols
    public var mergeChannels = d.mergeChannels
    public var mergeAcross = d.mergeAcross
    public var mergeBy = d.mergeBy.rawValue
    // 1.1.0 port (guide)
    public var descScrollSec = d.descScrollSec
    public var logoSize: String? = nil
    public var playlistInPlayer = d.playlistInPlayer
    public var playlistInGuide = d.playlistInGuide
    public var railDocked = d.railDocked
    public var okFullScreen = d.okFullScreen
    public var nameGuideAuto = d.nameGuideAuto
    // 1.1.0 port (player): Android's BSettings.matchFrameRate. Live pause (timeshiftMinutes) isn't in Android backups: per box.
    public var matchFrameRate = d.matchFrameRate

    public init() {}
    init(wireDefaults: Void) {}

    static let wireFields: [BackupWireField<BSettings>] = [
        .init("theme", \.theme), .init("themeColour", \.themeColour), .init("autoplayOnScroll", \.autoplayOnScroll),
        .init("audioDecoder", \.audioDecoder), .init("lastChannelOnStart", \.lastChannelOnStart), .init("confirmExit", \.confirmExit),
        .init("startOnBoot", \.startOnBoot), .init("epgUpdateIntervalHours", \.epgUpdateIntervalHours),
        .init("epgUpdateOnStart", \.epgUpdateOnStart), .init("epgUpdateOnPlaylistChange", \.epgUpdateOnPlaylistChange),
        .init("epgDaysToKeep", \.epgDaysToKeep), .init("epgPastDays", \.epgPastDays), .init("matchTvLanguage", \.matchTvLanguage),
        .init("logoOrder", \.logoOrder), .init("guideOrder", \.guideOrder), .init("borrowSiblingGuide", \.borrowSiblingGuide),
        .init("hideHeaderChannels", \.hideHeaderChannels), .init("showDateTime", \.showDateTime), .init("showPing", \.showPing),
        .init("subtitlesOn", \.subtitlesOn), .init("subtitleLanguage", \.subtitleLanguage), .init("recordingOn", \.recordingOn),
        .init("recordTo", \.recordTo), .init("multiPip", \.multiPip), .init("externalPlayer", \.externalPlayer), .init("startEarlyMin", \.startEarlyMin), .init("endLateMin", \.endLateMin),
        .init("keepAwake", \.keepAwake), .init("smbServer", \.smbServer), .init("smbShare", \.smbShare), .init("smbFolder", \.smbFolder),
        .init("smbUser", \.smbUser), .init("playlistUpdateHours", \.playlistUpdateHours), .init("sportsTab", \.sportsTab),
        // 1.1.0 port (sports)
        .init("spoilerFree", \.spoilerFree), .init("sportsReminders", \.sportsReminders),
        .init("sports", \.sports), .init("sportsSport", \.sportsSport), .init("sportsLeagues", \.sportsLeagues),
        .init("sportsTeams", \.sportsTeams), .init("sportsPreviewFade", \.sportsPreviewFade),
        .init("sportsTeamResults", \.sportsTeamResults), .init("sportsFocusPreview", \.sportsFocusPreview),
        .init("guideRows", \.guideRows), .init("multiLineGuide", \.multiLineGuide), .init("zapLeftRight", \.zapLeftRight),
        .init("dpadKeys", \.dpadKeys), .init("backToFullScreen", \.backToFullScreen), .init("backToCategories", \.backToCategories),
        .init("showChannelNumbers", \.showChannelNumbers), .init("clock24h", \.clock24h), .init("playerClock", \.playerClock),
        .init("playerClockMode", \.playerClockMode), .init("showDate", \.showDate), .init("themeLooks", \.themeLooks),
        .init("guidesOff", \.guidesOff), .init("liveSubtitlesOn", \.liveSubtitlesOn), .init("videoAspect", \.videoAspect),
        .init("vodTwoRows", \.vodTwoRows), .init("titleSize", \.titleSize), .init("vodTitleSize", \.vodTitleSize),
        .init("epgTextSize", \.epgTextSize), .init("guideLogos", \.guideLogos), .init("guideDisplay", \.guideDisplay),
        .init("vodSort", \.vodSort), .init("parentalOn", \.parentalOn), .init("parentalPin", \.parentalPin),
        .init("vodTabs", \.vodTabs), .init("autoplayNext", \.autoplayNext), // 1.1.0 port (vod)
        .init("homeLive", \.homeLive), .init("homeVod", \.homeVod),
        .init("parentalWord", \.parentalWord), .init("ageLimit", \.ageLimit), .init("unlockFor", \.unlockFor),
        .init("catchUpOn", \.catchUpOn), .init("holdBackOther", \.holdBackOther), .init("guideTimeoutMin", \.guideTimeoutMin),
        .init("favouritesSortBy", \.favouritesSortBy), .init("showRecent", \.showRecent), .init("railHoldJump", \.railHoldJump),
        .init("wideGuideNames", \.wideGuideNames), .init("markPlaying", \.markPlaying), .init("headerSize", \.headerSize),
        .init("previewFade", \.previewFade), .init("themeDark", \.themeDark), .init("guideKinds", \.guideKinds),
        .init("removeNameSymbols", \.removeNameSymbols), .init("mergeChannels", \.mergeChannels), .init("mergeAcross", \.mergeAcross),
        .init("mergeBy", \.mergeBy),
        // 1.1.0 port (setup)
        .init("logoCountries", \.logoCountries),
        // 1.1.0 port (guide)
        .init("descScrollSec", \.descScrollSec), .init("logoSize", \.logoSize), .init("playlistInPlayer", \.playlistInPlayer),
        .init("playlistInGuide", \.playlistInGuide), .init("railDocked", \.railDocked), .init("okFullScreen", \.okFullScreen),
        .init("nameGuideAuto", \.nameGuideAuto),
        // 1.1.0 port (player)
        .init("matchFrameRate", \.matchFrameRate),
    ]
    public init(from decoder: Decoder) throws { try self.init(wireFrom: decoder) }
    public func encode(to encoder: Encoder) throws { try wireEncode(to: encoder) }

    /// `s` as a backup carries it. Sets are written sorted so the same settings always give the same JSON (sync hash).
    /// `carry` supplies what the Swift AppSettings doesn't hold yet (recordTo, smb*): taken from it unchanged.
    public static func of(_ s: AppSettings, carry: BSettings? = nil) -> BSettings {
        var b = BSettings()
        b.theme = s.theme.rawValue; b.themeColour = s.themeColour.rawValue; b.autoplayOnScroll = s.autoplayOnScroll
        b.audioDecoder = s.audioDecoder.rawValue; b.lastChannelOnStart = s.lastChannelOnStart; b.confirmExit = s.confirmExit
        b.startOnBoot = s.startOnBoot; b.epgUpdateIntervalHours = s.epgUpdateIntervalHours; b.epgUpdateOnStart = s.epgUpdateOnStart
        b.epgUpdateOnPlaylistChange = s.epgUpdateOnPlaylistChange; b.epgDaysToKeep = s.epgDaysToKeep; b.epgPastDays = s.epgPastDays
        b.matchTvLanguage = s.matchTvLanguage; b.logoOrder = s.logoOrder.map(\.rawValue); b.guideOrder = s.guideOrder.map(\.rawValue)
        b.borrowSiblingGuide = s.borrowSiblingGuide; b.hideHeaderChannels = s.hideHeaderChannels; b.showDateTime = s.showDateTime
        b.showPing = s.showPing; b.subtitlesOn = s.subtitlesOn; b.subtitleLanguage = s.subtitleLanguage
        b.guideRows = s.guideRows; b.multiLineGuide = s.multiLineGuide
        b.zapLeftRight = s.zapLeftRight; b.dpadKeys = s.dpadKeys; b.backToFullScreen = s.backToFullScreen
        b.backToCategories = s.backToCategories; b.showChannelNumbers = s.showChannelNumbers; b.clock24h = s.clock24h
        b.playerClockMode = s.playerClock.rawValue; b.showDate = s.showDate; b.themeLooks = s.themeLooks; b.guidesOff = s.guidesOff.sorted()
        b.liveSubtitlesOn = s.liveSubtitlesOn; b.showRecent = s.showRecent; b.railHoldJump = s.railHoldJump
        b.wideGuideNames = s.wideGuideNames; b.markPlaying = s.markPlaying; b.videoAspect = s.videoAspect.rawValue
        b.vodTwoRows = s.vodTwoRows; b.titleSize = s.titleSize.rawValue; b.vodTitleSize = s.vodTitleSize.rawValue
        b.epgTextSize = s.epgTextSize.rawValue; b.guideDisplay = s.guideDisplay.rawValue; b.vodSort = s.vodSort.rawValue
        b.vodTabs = s.vodTabs; b.autoplayNext = s.autoplayNext // 1.1.0 port (vod)
        b.homeLive = s.homeLive; b.homeVod = s.homeVod
        b.parentalOn = s.parentalOn; b.parentalPin = s.parentalPin; b.parentalWord = s.parentalWord; b.ageLimit = s.ageLimit.rawValue
        b.unlockFor = s.unlockFor.rawValue; b.catchUpOn = s.catchUpOn; b.holdBackOther = s.holdBackOther
        b.guideTimeoutMin = s.guideTimeoutMin; b.favouritesSortBy = s.favouritesSortBy?.rawValue
        b.headerSize = s.headerSize.rawValue; b.previewFade = s.previewFade; b.themeDark = s.themeDark
        b.guideKinds = s.guideOrder.map(\.rawValue)
        b.removeNameSymbols = s.removeNameSymbols; b.mergeChannels = s.mergeChannels; b.mergeAcross = s.mergeAcross
        b.mergeBy = s.mergeBy.rawValue
        b.recordingOn = s.recordingOn; b.startEarlyMin = s.startEarlyMin; b.endLateMin = s.endLateMin; b.keepAwake = s.keepAwake
        b.playlistUpdateHours = s.playlistUpdateHours
        b.sportsTab = s.sportsTab; b.sports = s.sports.sorted(); b.sportsSport = s.sportsSport; b.sportsLeagues = s.sportsLeagues.sorted()
        b.sportsTeams = s.sportsTeams.sorted(); b.sportsPreviewFade = s.sportsPreviewFade; b.sportsTeamResults = s.sportsTeamResults
        b.sportsFocusPreview = s.sportsFocusPreview
        b.spoilerFree = s.spoilerFree; b.sportsReminders = s.sportsReminders // 1.1.0 port (sports)
        b.logoCountries = s.logoCountries?.sorted() // 1.1.0 port (setup)
        // 1.1.0 port (guide)
        b.descScrollSec = s.descScrollSec; b.logoSize = s.logoSize.rawValue; b.playlistInPlayer = s.playlistInPlayer
        b.playlistInGuide = s.playlistInGuide; b.railDocked = s.railDocked; b.okFullScreen = s.okFullScreen; b.nameGuideAuto = s.nameGuideAuto
        b.matchFrameRate = s.matchFrameRate // 1.1.0 port (player)
        if let c = carry { b.multiPip = c.multiPip; b.externalPlayer = c.externalPlayer; b.recordTo = c.recordTo; b.smbServer = c.smbServer; b.smbShare = c.smbShare; b.smbFolder = c.smbFolder; b.smbUser = c.smbUser }
        return b
    }

    /// Back to app settings; unknown names read as defaults, values clamped. Per-box settings come from `keeping`
    /// (lastLiveChannelId, backupFolder, audio delays, buffer, lastLiveEntryKey): a restore never takes them from the file.
    public func toAppSettings(keeping local: AppSettings = AppSettings()) -> AppSettings {
        let d = AppSettings()
        var s = AppSettings()
        s.lastLiveChannelId = local.lastLiveChannelId; s.backupFolder = local.backupFolder
        s.audioDelayMs = local.audioDelayMs; s.channelAudioDelays = local.channelAudioDelays
        s.bufferSeconds = local.bufferSeconds; s.lastLiveEntryKey = local.lastLiveEntryKey
        s.timeshiftMinutes = local.timeshiftMinutes // 1.1.0 port (player): per box, as on Android

        s.theme = ThemeId.of(theme)
        s.themeColour = ThemeColour(rawValue: themeColour) ?? d.themeColour
        s.autoplayOnScroll = autoplayOnScroll
        s.audioDecoder = AudioDecoder(rawValue: audioDecoder) ?? d.audioDecoder
        s.lastChannelOnStart = lastChannelOnStart; s.confirmExit = confirmExit
        s.zapLeftRight = zapLeftRight; s.dpadKeys = dpadKeys; s.backToFullScreen = backToFullScreen; s.backToCategories = backToCategories
        s.showChannelNumbers = showChannelNumbers; s.clock24h = clock24h
        s.playerClock = playerClockMode.flatMap(PlayerClock.init(rawValue:)) ?? (playerClock ? .ALL : .OFF)
        s.showDate = showDate; s.themeLooks = themeLooks; s.guidesOff = Set(guidesOff); s.liveSubtitlesOn = liveSubtitlesOn
        s.showRecent = showRecent; s.railHoldJump = railHoldJump; s.wideGuideNames = wideGuideNames; s.markPlaying = markPlaying
        s.videoAspect = videoAspect.flatMap(VideoAspect.init(rawValue:)) ?? .AUTO
        s.vodTwoRows = vodTwoRows
        s.titleSize = titleSize.flatMap(TitleSize.init(rawValue:)) ?? .LARGE
        s.vodTitleSize = vodTitleSize.flatMap(TitleSize.init(rawValue:)) ?? .LARGE
        s.epgTextSize = epgTextSize.flatMap(EpgTextSize.init(rawValue:)) ?? .MEDIUM
        s.guideDisplay = guideDisplay.flatMap(GuideChannelDisplay.init(rawValue:)) ?? (guideLogos ? .LOGO : .NAME)
        s.vodSort = vodSort.flatMap(VodSort.init(rawValue:)) ?? .PLAYLIST
        s.vodTabs = vodTabs; s.autoplayNext = autoplayNext // 1.1.0 port (vod)
        s.homeLive = homeLive; s.homeVod = homeVod
        s.parentalOn = parentalOn && parentalPin != nil; s.parentalPin = parentalPin; s.parentalWord = parentalWord
        s.ageLimit = ageLimit.flatMap(AgeLimit.init(rawValue:)) ?? .A12
        s.unlockFor = unlockFor.flatMap(UnlockFor.init(rawValue:)) ?? .APP
        s.catchUpOn = catchUpOn; s.holdBackOther = holdBackOther; s.guideTimeoutMin = guideTimeoutMin
        s.favouritesSortBy = favouritesSortBy.flatMap(SortBy.init(rawValue:))
        s.headerSize = HeaderSize(rawValue: headerSize) ?? d.headerSize; s.previewFade = previewFade; s.themeDark = themeDark
        s.removeNameSymbols = removeNameSymbols; s.mergeChannels = mergeChannels; s.mergeAcross = mergeAcross
        s.mergeBy = MergeBy(rawValue: mergeBy) ?? d.mergeBy
        s.startOnBoot = startOnBoot; s.epgUpdateIntervalHours = epgUpdateIntervalHours; s.epgUpdateOnStart = epgUpdateOnStart
        s.epgUpdateOnPlaylistChange = epgUpdateOnPlaylistChange; s.epgDaysToKeep = epgDaysToKeep; s.epgPastDays = epgPastDays
        s.matchTvLanguage = matchTvLanguage
        let logos = uniq(logoOrder.compactMap(LogoKind.init(rawValue:)))
        s.logoOrder = logos.isEmpty ? d.logoOrder : logos
        let kinds = guideKinds.map { uniq($0.compactMap(GuideKind.init(rawValue:))) } ?? []
        let old = uniq(guideOrder.compactMap(GuideKind.init(rawValue:)))
        s.guideOrder = !kinds.isEmpty ? kinds : !old.isEmpty ? backupWithUserGuides(old) : d.guideOrder
        s.borrowSiblingGuide = borrowSiblingGuide; s.hideHeaderChannels = hideHeaderChannels; s.showDateTime = showDateTime
        s.showPing = showPing; s.guideRows = guideRows; s.multiLineGuide = multiLineGuide
        s.subtitlesOn = subtitlesOn; s.subtitleLanguage = subtitleLanguage
        s.recordingOn = recordingOn; s.startEarlyMin = startEarlyMin; s.endLateMin = endLateMin; s.keepAwake = keepAwake
        s.playlistUpdateHours = playlistUpdateHours
        s.sportsTab = sportsTab; s.sports = Set(sports); s.sportsSport = sportsSport; s.sportsLeagues = Set(sportsLeagues)
        s.sportsTeams = Set(sportsTeams); s.sportsPreviewFade = sportsPreviewFade; s.sportsTeamResults = sportsTeamResults
        s.sportsFocusPreview = sportsFocusPreview
        s.spoilerFree = spoilerFree; s.sportsReminders = sportsReminders // 1.1.0 port (sports)
        s.logoCountries = logoCountries.map(Set.init) // 1.1.0 port (setup)
        // 1.1.0 port (guide); nameGuideChannels isn't in a backup (Android's BSettings hasn't it): kept from this box.
        s.descScrollSec = descScrollSec; s.logoSize = logoSize.flatMap(LogoSize.init(rawValue:)) ?? .MEDIUM
        s.playlistInPlayer = playlistInPlayer; s.playlistInGuide = playlistInGuide; s.railDocked = railDocked
        s.okFullScreen = okFullScreen; s.nameGuideAuto = nameGuideAuto; s.nameGuideChannels = local.nameGuideChannels
        s.matchFrameRate = matchFrameRate // 1.1.0 port (player)
        return s.clamped()
    }
}

private func uniq<T: Equatable>(_ a: [T]) -> [T] { a.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

/// An order saved before "Your EPG sources" was its own kind: it goes right after Playlist, or last.
func backupWithUserGuides(_ old: [GuideKind]) -> [GuideKind] {
    if old.contains(.USER) { return old }
    var out = old
    if let i = out.firstIndex(of: .PLAYLIST) { out.insert(.USER, at: i + 1) } else { out.append(.USER) }
    return out
}
