import Foundation
import XCTest
@testable import IMDKit

/// Ports of BackupTest.kt's file-format tests (the Room/database ones are the app's job; see the report), plus
/// Android-shaped fixtures and the Provider mapping.
final class BackupTests: XCTestCase {
    private let oldJson = """
        {"version": 1, "playlists": [{"name": "P", "type": "XTREAM", "url": "http://h", "userAgent": null, "streamFormat": "TS",
            "nameStrip": "", "epgSources": [], "categories": [], "groups": [], "favourites": []}], "settings": {}}
        """

    func testOldBackupWithoutProgressStillDecodes() throws {
        XCTAssertEqual([], try decodeBackup(oldJson).playlists.first!.progress)
    }

    func testOldBackupWithoutChannelOrderStillDecodes() throws {
        let p = try decodeBackup(oldJson).playlists.first!
        XCTAssertEqual([], p.channelOrder)
        XCTAssertNil(p.userAgent)
        XCTAssertTrue(p.enabled); XCTAssertTrue(p.mergeOn)
        XCTAssertEqual(BSettings(), try decodeBackup(oldJson).settings)
    }

    func testNewerVersionRejected() {
        XCTAssertThrowsError(try decodeBackup("{\"version\": \(BACKUP_VERSION + 1), \"playlists\": [], \"settings\": {}}")) { e in
            XCTAssertEqual("This backup was made by a newer version of the app", (e as? BackupError)?.message)
        }
    }

    func testGarbageRejected() {
        XCTAssertThrowsError(try decodeBackup("not json {")) { e in XCTAssertEqual("Not a readable backup file", (e as? BackupError)?.message) }
        XCTAssertThrowsError(try decodeBackup("{\"hello\": 1}"))
        // A required field missing (kotlinx MissingFieldException), even a nullable one.
        XCTAssertThrowsError(try decodeBackup(oldJson.replacingOccurrences(of: "\"userAgent\": null,", with: "")))
    }

    func testGuideSettingsSurviveBackup() throws {
        var s = AppSettings(); s.guideRows = 7; s.multiLineGuide = true
        let back = try decodeBackup(encodeBackup(Backup(playlists: [], settings: .of(s)))).settings.toAppSettings()
        XCTAssertEqual(7, back.guideRows); XCTAssertTrue(back.multiLineGuide)
    }

    func testGuideOrderWithoutUserSourcesSurvivesBackup() throws {
        var s = AppSettings(); s.guideOrder = [.OPEN_SOURCE, .PLAYLIST]
        XCTAssertEqual([.OPEN_SOURCE, .PLAYLIST], try decodeBackup(encodeBackup(Backup(playlists: [], settings: .of(s)))).settings.toAppSettings().guideOrder)
    }

    func testOldBackupGuideOrderGainsUserSources() {
        var old = BSettings(); old.guideOrder = ["PLAYLIST", "OPEN_SOURCE"]; old.guideKinds = nil
        XCTAssertEqual([.PLAYLIST, .USER, .OPEN_SOURCE], old.toAppSettings().guideOrder)
    }

    func testBackupHasRecordingSettingsButNoSmbPassword() throws {
        var s = AppSettings(); s.recordingOn = true; s.endLateMin = 10; s.sports = Set(BSettings.allSportKeys)
        var carry = BSettings(); carry.smbServer = "nas-box"; carry.smbUser = "me"
        let json = try encodeBackup(Backup(playlists: [], settings: .of(s, carry: carry)))
        XCTAssertTrue(json.contains("nas-box")); XCTAssertFalse(json.contains("smbPassword"))
        let back = try decodeBackup(json).settings
        XCTAssertEqual(s, back.toAppSettings())
        XCTAssertEqual("nas-box", back.smbServer); XCTAssertEqual("me", back.smbUser)
    }

    /// Every AppSettings field a backup carries comes back; per-box ones come from `keeping`.
    func testSettingsRoundTripKeepsLocalOnes() throws {
        var s = AppSettings()
        s.theme = .LIQUID_GLASS; s.confirmExit = false; s.epgDaysToKeep = 3; s.zapLeftRight = true; s.backToFullScreen = true
        s.showChannelNumbers = false; s.themeDark = true; s.clock24h = false; s.playerClock = .LIVE; s.liveSubtitlesOn = true
        s.headerSize = .SMALL; s.previewFade = false; s.vodTwoRows = true; s.showDate = false
        s.themeLooks = ["CELESTIAL_GLASS": "TEAL;true;7;MEDIUM;false"]; s.guidesOff = ["https://g/ie1.xml.gz"]
        s.subtitlesOn = true; s.subtitleLanguage = "fr"; s.favouritesSortBy = .AZ; s.parentalOn = true; s.parentalPin = "h"
        s.sports = ["soccer", "golf"]; s.sportsTeams = ["soccer:362:Aston Villa"]; s.lastLiveChannelId = "p:99"; s.backupFolder = "/x"
        var local = AppSettings(); local.lastLiveChannelId = "q:7"; local.backupFolder = "/y"
        let back = try decodeBackup(encodeBackup(Backup(playlists: [], settings: .of(s)))).settings.toAppSettings(keeping: local)
        var want = s; want.lastLiveChannelId = "q:7"; want.backupFolder = "/y"
        XCTAssertEqual(want, back)
    }

    func testVodTabsAndAutoplayNextUseAndroidKeys() throws { // 1.1.0 (#95, #71)
        var s = AppSettings(); s.vodTabs = false; s.autoplayNext = false
        let json = try encodeBackup(Backup(playlists: [], settings: .of(s)))
        XCTAssertTrue(json.contains("\"vodTabs\"") && json.contains("\"autoplayNext\""))
        let back = try decodeBackup(encodeBackup(Backup(playlists: [], settings: .of(s)))).settings.toAppSettings()
        XCTAssertFalse(back.vodTabs); XCTAssertFalse(back.autoplayNext)
        XCTAssertTrue(BSettings().toAppSettings().vodTabs, "older backups: tabs shown")
        XCTAssertTrue(BSettings().toAppSettings().autoplayNext)
    }

    func testHomeCardsUseAndroidKeys() throws { // #67 (Top Shelf on tvOS)
        var s = AppSettings(); s.homeLive = false
        let json = try encodeBackup(Backup(playlists: [], settings: .of(s)))
        XCTAssertTrue(json.contains("\"homeLive\"") && json.contains("\"homeVod\""))
        let back = try decodeBackup(json).settings.toAppSettings()
        XCTAssertFalse(back.homeLive); XCTAssertTrue(back.homeVod)
    }

    func testOldPlayerClockAndGuideLogos() {
        var b = BSettings(); b.playerClock = true; b.guideLogos = true
        XCTAssertEqual(.ALL, b.toAppSettings().playerClock)
        XCTAssertEqual(.LOGO, b.toAppSettings().guideDisplay)
        b.playerClockMode = "LIVE"; b.parentalOn = true // no PIN: parental stays off
        XCTAssertEqual(.LIVE, b.toAppSettings().playerClock)
        XCTAssertFalse(b.toAppSettings().parentalOn)
        b.theme = "SKY_GLASS"; b.epgUpdateIntervalHours = 5; b.logoOrder = ["NOPE"]
        XCTAssertEqual(.CELESTIAL_GLASS, b.toAppSettings().theme)
        XCTAssertEqual(12, b.toAppSettings().epgUpdateIntervalHours)
        XCTAssertEqual([.PLAYLIST, .OPEN_SOURCE], b.toAppSettings().logoOrder)
    }

    /// A backup file shaped exactly as the Android app writes it (kotlinx prettyPrint, encodeDefaults).
    func testAndroidBackupFixtureDecodes() throws {
        let b = try decodeBackup(fixture("sync/android-backup.json"))
        XCTAssertEqual(2, b.playlists.count)
        let p = b.playlists[0]
        XCTAssertEqual("XTREAM", p.type); XCTAssertEqual("UA", p.userAgent)
        XCTAssertEqual(BEpgSource(url: nil, name: nil, priority: 0, offsetMinutes: 60), p.epgSources[0])
        XCTAssertEqual(BCategory(kind: "LIVE", remoteId: "6", hidden: false, sortOrder: 1, pinned: true, sortBy: "MANUAL", parentalLock: true), p.categories[1])
        XCTAssertEqual([BGroup(name: "Mine", sortOrder: 0, channels: ["3", "1"], placement: "TOP", sortBy: "MANUAL")], p.groups)
        XCTAssertEqual(1_795_891_006_123, p.progress[0].updatedAt)
        XCTAssertEqual(BChannelEdit(channel: "3"), p.channelEdits[1])
        XCTAssertEqual(BGuideLink(channel: "3", source: "", xmltvId: ""), p.guideLinks[1])
        XCTAssertNil(b.playlists[1].userAgent); XCTAssertFalse(b.playlists[1].enabled)
        let s = b.settings.toAppSettings()
        XCTAssertEqual(.LIQUID_GLASS, s.theme); XCTAssertEqual(.TEAL, s.themeColour); XCTAssertEqual(.LIVE, s.playerClock)
        XCTAssertEqual([.OPEN_SOURCE, .PLAYLIST, .USER], s.guideOrder); XCTAssertEqual(.LATENCY, s.mergeBy)
        XCTAssertEqual(.A15, s.ageLimit); XCTAssertEqual(.PROGRAMME, s.unlockFor); XCTAssertEqual(.AZ, s.favouritesSortBy)
        XCTAssertEqual(Set(BSettings.allSportKeys), s.sports); XCTAssertEqual(7, s.guideRows)
        XCTAssertEqual("SMB", b.settings.recordTo); XCTAssertEqual("nas-box", b.settings.smbServer)
    }

    /// What Swift writes has every key the Android reader needs (explicit nulls included) and reads back the same.
    func testEncodedBackupHasAndroidShape() throws {
        let b = try decodeBackup(fixture("sync/android-backup.json"))
        let json = try encodeBackup(b)
        XCTAssertEqual(b, try decodeBackup(json))
        let ours = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary
        let android = try JSONSerialization.jsonObject(with: fixture("sync/android-backup.json")) as! NSDictionary
        XCTAssertEqual(android, ours)
        XCTAssertTrue(json.contains("\"userAgent\" : null"))
    }

    func testBackupFileName() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual("iptv-backup-2026-11-28.json", backupFileName(Date(timeIntervalSince1970: 1_795_867_200), calendar: c))
    }

    // MARK: Provider mapping (BackupRepository.export / put)

    func testNoCredentialsInJson() throws {
        let x = Provider(id: "a", name: "Main", type: .xtream, server: "http://h", userAgent: "UA",
                         epgUrls: ["http://guide/uk.xml", "http://h/xmltv.php?username=alice-user&password=s3cret-pw"])
        let json = try encodeBackup(Backup(playlists: [BPlaylist(provider: x, secret: ProviderSecret(login: Login(username: "alice-user", password: "s3cret-pw")))],
                                           settings: BSettings()))
        XCTAssertFalse(json.contains("alice-user")); XCTAssertFalse(json.contains("s3cret-pw"))
        XCTAssertFalse(json.contains("\"username\"")); XCTAssertFalse(json.contains("\"password\""))
        XCTAssertTrue(json.contains("http://guide/uk.xml"))
    }

    func testM3uLoginStaysOutOfTheBackupAndComesBackOnRestore() throws {
        let m3u = "http://h/get.php?username=alice-user&password=s3cret-pw&type=m3u_plus"
        let p = Provider(id: "m", name: "M", type: .m3u)
        let pl = BPlaylist(provider: p, secret: ProviderSecret(url: m3u))
        let json = try encodeBackup(Backup(playlists: [pl], settings: BSettings()))
        XCTAssertFalse(json.contains("alice-user")); XCTAssertFalse(json.contains("s3cret-pw"))
        XCTAssertEqual("http://h/get.php?username=~iptvu~&password=~iptvp~&type=m3u_plus", pl.url)
        XCTAssertTrue(pl.needsLogin)
        let back = try XCTUnwrap(pl.provider(login: SLogin(username: "alice-user", password: "s3cret-pw")))
        XCTAssertEqual(m3u, back.secret.url)
        XCTAssertEqual(.m3u, back.provider.type)
        XCTAssertTrue(pl.matches(p, ProviderSecret(url: m3u)))
    }

    func testXtreamRestoreAndTypes() throws {
        let b = BPlaylist(name: "P", type: "XTREAM", url: "http://h:8080", userAgent: nil, streamFormat: "HLS", nameStrip: "",
                          epgSources: [BEpgSource(url: "http://b", name: nil, priority: 2, offsetMinutes: 0), BEpgSource(url: nil, name: nil, priority: 0, offsetMinutes: 0),
                                       BEpgSource(url: "http://a", name: nil, priority: 1, offsetMinutes: 0)])
        let r = try XCTUnwrap(b.provider(login: SLogin(username: "u", password: "p"), id: "x"))
        XCTAssertEqual(Provider(id: "x", name: "P", type: .xtream, server: "http://h:8080", format: .hls, epgUrls: ["http://a", "http://b"]), r.provider)
        XCTAssertEqual(Login(username: "u", password: "p"), r.secret.login)
        XCTAssertNil(BPlaylist(name: "P", type: "QUANTUM", url: "", userAgent: nil, streamFormat: "TS", nameStrip: "").provider(login: nil))
    }

    func testUrlHoldsAny() {
        XCTAssertTrue(BackupLogins.urlHoldsAny("http://h/xmltv.php?username=bob&password=pw", ["pw"]))
        XCTAssertTrue(BackupLogins.urlHoldsAny("http://h/longsecret.xml", ["longsecret"]))
        XCTAssertFalse(BackupLogins.urlHoldsAny("http://h/bobcat.xml", ["bob"])) // short: whole parts only
        XCTAssertTrue(BackupLogins.urlHoldsAny("http://h/bob/x", ["bob"]))
        XCTAssertEqual("http://h/live/~iptvu~/~iptvp~/1.ts", BackupLogins.withoutLogin("http://h/live/u1/p1/1.ts", Login(username: "u1", password: "p1")))
        XCTAssertNil(BackupLogins.m3uLogin("http://h/get.php?username=~iptvu~&password=~iptvp~"))
    }

    /// Box-to-box sync is about house state: Dispatcharr playlists stay on the master; non-Dispatcharr logins ride along
    /// so a fresh follower can actually watch (USA4K needs its XC login). Dispatcharr's secret never travels because its
    /// playlist is dropped above, so the whole entry — URL and login — is gone.
    func testSyncSnapshotKeepsNonDispatcharrLoginsDropsDispatcharr() throws {
        let xtream = Provider(id: "u", name: "USA4K", type: .xtream, server: "http://usa4k.site:8080")
        let dispName = Provider(id: "d1", name: "Dispatcharr (name)", type: .xtream, server: "https://dispatcharr.codylab.net")
        let dispIp = Provider(id: "d2", name: "Dispatcharr (ip)", type: .m3u)
        let m3u = "http://10.0.0.208:9191/output/m3u?username=alice&password=sekret"
        let plexServer = Provider(id: "p", name: "Plex", type: .plex, server: "http://plex:32400")
        let input: [(provider: Provider, secret: ProviderSecret)] = [
            (xtream, ProviderSecret(login: Login(username: "alice", password: "sekret"))),
            (dispName, ProviderSecret(login: Login(username: "cody", password: "token"))),
            (dispIp, ProviderSecret(url: m3u)),
            (plexServer, ProviderSecret(login: Login(username: "cody", password: "plex-token"))),
        ]
        let snap = SyncSnapshot.make(providers: input, settings: BSettings(), active: "d1")
        let names = snap.backup.playlists.map(\.name)
        XCTAssertEqual(["USA4K", "Plex"], names)
        XCTAssertEqual("alice", snap.logins[0]?.username)
        XCTAssertEqual("sekret", snap.logins[0]?.password)
        XCTAssertEqual("plex-token", snap.logins[1]?.password)
        XCTAssertNil(snap.active, "the active provider pointed at a Dispatcharr entry, which is gone")
        let json = try encodeSnapshot(snap)
        XCTAssertFalse(json.contains("dispatcharr.codylab.net"))
        XCTAssertFalse(json.contains("10.0.0.208"))
        XCTAssertFalse(json.contains("\"token\""), "Dispatcharr's secret must not appear (its playlist was dropped)")
    }

    /// A follower that mirrors the snapshot gains the non-Dispatcharr logins so it can play.
    func testSyncMirrorPlanCarriesNonDispatcharrLogins() {
        let x = Provider(id: "u", name: "USA4K", type: .xtream, server: "http://usa4k.site:8080")
        let snap = SyncSnapshot.make(providers: [(x, ProviderSecret(login: Login(username: "alice", password: "sekret")))],
                                     settings: BSettings(), active: "u")
        let plan = SyncMirrorPlan.make(snap, existing: [], active: nil)
        XCTAssertEqual(1, plan.providers.count)
        XCTAssertEqual("alice", plan.providers.first?.secret.login?.username)
        XCTAssertEqual("sekret", plan.providers.first?.secret.login?.password)
    }

    func testExcludedByHostMatchesCaseAndScheme() {
        XCTAssertTrue(SyncSnapshot.isExcludedByHost("https://Dispatcharr.CodyLab.net/x"))
        XCTAssertTrue(SyncSnapshot.isExcludedByHost("http://10.0.0.208:9191/output/m3u"))
        XCTAssertFalse(SyncSnapshot.isExcludedByHost("https://usa4k.site:8080/player_api.php"))
        XCTAssertFalse(SyncSnapshot.isExcludedByHost(nil))
    }
}
