import XCTest
@testable import IMDKit

/// Ports of TimeshiftTest.kt (room, labels, badge), ScanTest.kt and BadgesTest.kt's frame-rate part, plus the tvOS
/// side: mpv's cache state read as a live-pause window, and minutes turned into bytes.
final class LivePauseTests: XCTestCase {
    func testRoom() {
        XCTAssertEqual(321 << 20, LivePause.room(free: 642 << 20))
        XCTAssertEqual(0, LivePause.room(free: 370 << 20))
        XCTAssertEqual(4 << 30, LivePause.room(free: 8 << 30))
    }

    func testLabels() {
        XCTAssertEqual("-2:35", LivePause.label(155_000))
        XCTAssertEqual("-1:02:05", LivePause.label(3_725_000))
        XCTAssertEqual("-0:00", LivePause.label(-5))
    }

    func testBadgeHidesWhenPlayingBehindLive() {
        func shown(_ p: Bool, _ b: Int64, _ s: Bool, _ r: Bool) -> Bool { LivePause.badgeShown(paused: p, behindMs: b, scanning: s, recent: r) }
        XCTAssertTrue(shown(true, 0, false, false))        // paused
        XCTAssertTrue(shown(false, 0, true, false))        // scanning
        XCTAssertTrue(shown(false, 32_000, false, true))   // just after a key or the overlay
        XCTAssertFalse(shown(false, 32_000, false, false)) // playing behind live, left alone (#79)
        XCTAssertFalse(shown(false, 5_000, false, true))   // at live
    }

    func testPressesGo2x3x4xThenStay() {
        XCTAssertEqual([2, 3, 4, 4], Array(sequence(first: LivePause.nextScan(0, 1)) { LivePause.nextScan($0, 1) }.prefix(4)))
        XCTAssertEqual([-2, -3, -4, -4], Array(sequence(first: LivePause.nextScan(0, -1)) { LivePause.nextScan($0, -1) }.prefix(4)))
    }

    func testTheOtherWayStartsAt2x() {
        XCTAssertEqual(-2, LivePause.nextScan(4, -1))
        XCTAssertEqual(2, LivePause.nextScan(-3, 1))
    }

    func testScanLabel() {
        XCTAssertEqual("◀◀ 3x", LivePause.scanLabel(-3))
        XCTAssertEqual("2x ▶▶", LivePause.scanLabel(2))
        XCTAssertNil(LivePause.scanLabel(0))
    }

    func testKeepBytes() {
        let room: Int64 = 10 << 30
        XCTAssertEqual(0, LivePause.keepBytes(minutes: 0, bytesPerSecond: nil, room: room))
        XCTAssertEqual(0, LivePause.keepBytes(minutes: 30, bytesPerSecond: nil, room: 0))
        // Unknown rate: "about 4 GB an hour", 15 % over.
        XCTAssertEqual(Int64(4_000_000_000.0 / 4 * 1.15), LivePause.keepBytes(minutes: 15, bytesPerSecond: nil, room: room), accuracy: 1_000)
        // A 4 Mbit/s channel for 30 minutes: 900 MB + 15 %.
        XCTAssertEqual(Int64(1_035_000_000), LivePause.keepBytes(minutes: 30, bytesPerSecond: 500_000, room: room), accuracy: 1_000)
        // Never more than there's room for.
        XCTAssertEqual(1 << 30, LivePause.keepBytes(minutes: 60, bytesPerSecond: nil, room: 1 << 30))
    }

    func testWindowFromMpvCacheState() {
        let json = #"{"seekable-ranges":[{"start":10.0,"end":20.0},{"start":100.5,"end":400.25}],"fw-bytes":2048,"total-bytes":300000000,"cache-end":400.25}"#
        let w = LivePause.window(cacheState: json, posMs: 250_000)!
        XCTAssertEqual(LivePause.Window(startMs: 100_500, endMs: 400_250, posMs: 250_000, fwBytes: 2048, totalBytes: 300_000_000), w)
        XCTAssertEqual(150_250, w.behindMs)
        XCTAssertEqual(299_750, w.mostMs)
        XCTAssertEqual(1_000_834, w.bytesPerSecond!, accuracy: 1)
        // The picture outside every stretch (just after a seek): the last one.
        XCTAssertEqual(100_500, LivePause.window(cacheState: json, posMs: 50_000)?.startMs)
        XCTAssertNil(LivePause.window(cacheState: #"{"seekable-ranges":[]}"#, posMs: 0))
        XCTAssertNil(LivePause.window(cacheState: "not json", posMs: 0))
        XCTAssertNil(LivePause.Window(startMs: 0, endMs: 10_000, posMs: 0, totalBytes: 5).bytesPerSecond) // too little to tell
    }

    func testTargetsStayInsideWhatIsKept() {
        let w = LivePause.Window(startMs: 100_000, endMs: 400_000, posMs: 390_000)
        XCTAssertEqual(370_000, w.target(behindMs: 30_000))
        XCTAssertEqual(396_000, w.target(behindMs: 0))             // live: LIVE_MS behind the end
        XCTAssertEqual(101_000, w.target(behindMs: 1_000_000))     // not the very oldest second
        XCTAssertEqual(396_000, w.target(behindMs: Int64.min / 2)) // "to live" from anywhere
    }

    func testPausedTooLongResumes() {
        XCTAssertTrue(LivePause.mustResume(LivePause.Window(startMs: 0, endMs: 900_000, posMs: 4_000), limit: 0))
        XCTAssertFalse(LivePause.mustResume(LivePause.Window(startMs: 0, endMs: 900_000, posMs: 400_000), limit: 0))
        XCTAssertFalse(LivePause.mustResume(LivePause.Window(startMs: 0, endMs: 30_000, posMs: 0), limit: 0)) // under a minute kept
        // mpv about to stop reading ahead: the connection would idle and drop.
        XCTAssertTrue(LivePause.mustResume(LivePause.Window(startMs: 0, endMs: 900_000, posMs: 400_000, fwBytes: 960), limit: 1000))
    }
}

final class FrameRateTests: XCTestCase {
    func testFrameRateFromTimestamps() {
        var pal = (0..<48).map { Int64($0) * 40_000 }
        pal[10] = pal[9] // 25 fps, one repeated stamp
        XCTAssertEqual(25, frameRateFrom(pal)!, accuracy: 0.01)
        XCTAssertNil(frameRateFrom([0, 0, 0]))
        XCTAssertFalse(roughStamps(pal))
        // #100: US channels with stamps rounded to whole ms (gaps 17, 17, 16 ms) measured 58.8 fps and matched nothing.
        let ntsc = (0..<120).map { Int64(Double($0) * 1_000_000 / 59.94) / 1000 * 1000 }
        XCTAssertTrue(roughStamps(ntsc))
        XCTAssertEqual(59.94, frameRateFrom(ntsc)!, accuracy: 0.04)
        let sixty = (0..<120).map { Int64(Double($0) * 1_000_000 / 60) / 1000 * 1000 }
        XCTAssertEqual(60, frameRateFrom(sixty)!, accuracy: 0.04)
    }

    func testSkippedStampsDontCount() {
        // Every few frames missing (a stamp seen late, or merged): the gaps near the median still give the rate.
        let stamps = (0..<60).filter { $0 % 7 != 3 }.map { Int64($0) * 20_000 }
        XCTAssertEqual(50, frameRateFrom(stamps)!, accuracy: 0.01)
    }

    func testMeterSettlesAt48OrWaitsFor120() {
        var m = FrameRateMeter()
        var got: [(Int, Double)] = []
        for i in 0..<130 { if let f = m.add(Int64(i) * 40_000) { got.append((i + 1, f)) } }
        XCTAssertEqual([48], got.map(\.0)) // settled at the 48th frame, once
        XCTAssertEqual(25, got[0].1, accuracy: 0.01)
        XCTAssertEqual(120, m.stamps.count)

        var rough = FrameRateMeter()
        var at: [Int] = []
        for i in 0..<130 { if rough.add(Int64(Double(i) * 1_000_000 / 59.94) / 1000 * 1000) != nil { at.append(i + 1) } }
        XCTAssertEqual([120], at)
        XCTAssertEqual(59.94, rough.fps!, accuracy: 0.04)
        rough.reset()
        XCTAssertNil(rough.fps)
        XCTAssertTrue(rough.stamps.isEmpty)
    }
}

/// 1.1.0 port (player): Match frame rate travels in backups/sync as Android's `matchFrameRate`; Live pause stays per box.
final class PlayerSettingsSyncTests: XCTestCase {
    func testMatchFrameRateSyncsLivePauseStaysLocal() throws {
        var s = AppSettings(); s.matchFrameRate = true; s.timeshiftMinutes = 30
        let b = BSettings.of(s)
        XCTAssertTrue(b.matchFrameRate)
        let json = String(data: try JSONEncoder().encode(b), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"matchFrameRate\":true"))
        XCTAssertFalse(json.contains("timeshift"))
        var local = AppSettings(); local.timeshiftMinutes = 15
        let back = try JSONDecoder().decode(BSettings.self, from: Data(json.utf8)).toAppSettings(keeping: local)
        XCTAssertTrue(back.matchFrameRate)
        XCTAssertEqual(15, back.timeshiftMinutes)
        // Stored settings read both back.
        let stored = try JSONDecoder().decode(AppSettings.self, from: try JSONEncoder().encode(s))
        XCTAssertEqual(30, stored.timeshiftMinutes); XCTAssertTrue(stored.matchFrameRate)
    }
}
