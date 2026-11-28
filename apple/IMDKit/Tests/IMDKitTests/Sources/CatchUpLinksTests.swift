import XCTest
@testable import IMDKit

/// Port of CatchUpTest.kt.
final class XtreamCatchUpTests: XCTestCase {
    private let live = "http://host.example:8080/live/~iptvu~/~iptvp~/162258.ts"
    private let start: Int64 = 1_763_542_800_000 // 2025-11-19 09:00 UTC
    private let utc = TimeZone(identifier: "UTC")!

    func testPathFormFirstThenPhp() {
        let urls = catchUpUrls(liveUrl: live, startMs: start, stopMs: start + 45 * 60_000, zone: utc)
        XCTAssertEqual("http://host.example:8080/timeshift/~iptvu~/~iptvp~/45/2025-11-19:09-00/162258.ts", urls[0])
        XCTAssertEqual("http://host.example:8080/streaming/timeshift.php?username=%7Eiptvu%7E&password=%7Eiptvp%7E&stream=162258&start=2025-11-19%3A09-00&duration=45", urls[1])
    }

    func testServerZoneAndRoundedUpMinutes() {
        let urls = catchUpUrls(liveUrl: live, startMs: start, stopMs: start + 30 * 60_000 + 1, zone: TimeZone(identifier: "Europe/Amsterdam")!)
        XCTAssertEqual("http://host.example:8080/timeshift/~iptvu~/~iptvp~/31/2025-11-19:10-00/162258.ts", urls[0])
    }

    func testLoginFillsBothForms() {
        let u = catchUpUrls(liveUrl: live, startMs: start, stopMs: start + 60_000, zone: utc).map { withLogin($0, Login(username: "me", password: "pw")) }
        XCTAssertEqual("http://host.example:8080/timeshift/me/pw/1/2025-11-19:09-00/162258.ts", u[0])
        XCTAssertTrue(u[1].contains("username=me&password=pw&stream=162258"), u[1])
    }

    func testHlsAndSubpathHosts() {
        XCTAssertEqual("http://h/x/timeshift/~iptvu~/~iptvp~/1/2025-11-19:09-00/7.ts",
                       catchUpUrls(liveUrl: "http://h/x/live/~iptvu~/~iptvp~/7.m3u8", startMs: start, stopMs: start + 1, zone: utc)[0])
    }

    func testNotXtream() {
        XCTAssertTrue(catchUpUrls(liveUrl: "http://h/stream/abc.m3u8", startMs: start, stopMs: start + 1, zone: utc).isEmpty)
        XCTAssertTrue(catchUpUrls(liveUrl: "stalker://123", startMs: start, stopMs: start + 1, zone: utc).isEmpty)
    }
}

/// Port of M3uCatchUpTest.kt.
final class M3UCatchUpTests: XCTestCase {
    // 2024-03-05 06:07:08 UTC .. +1h; now 100 s after start
    private let start: Int64 = 1709618828000
    private var stop: Int64 { start + 3_600_000 }
    private var now: Int64 { start + 100_000 }
    private func url(_ live: String, _ packed: String?) -> String? { m3uCatchUpUrl(liveUrl: live, packed: packed, startMs: start, stopMs: stop, nowMs: now) }

    func testDefaultIsTheFullTemplate() {
        XCTAssertEqual("http://c/x?s=1709618828&e=1709622428", url("http://h/1", "default|http://c/x?s={utc}&e={utcend}"))
    }

    func testAppendUsesQuestionMarkOrAmpersand() {
        XCTAssertEqual("http://h/1?utc=1709618828", url("http://h/1", "append|?utc={start}"))
        XCTAssertEqual("http://h/1?t=x&utc=1709618828", url("http://h/1?t=x", "append|?utc={start}"))
        XCTAssertEqual("http://h/1/arch", url("http://h/1", "append|/arch"))
    }

    func testShiftAndUnknownAndNullTypes() {
        XCTAssertEqual("http://h/1?utc=1709618828&lutc=1709618928", url("http://h/1", "shift|"))
        XCTAssertEqual("http://h/1?t=x&utc=1709618828&lutc=1709618928", url("http://h/1?t=x", nil))
        XCTAssertEqual("http://h/1?utc=1709618828&lutc=1709618928", url("http://h/1", "weird|"))
    }

    func testFlussonicRewritesTheLastSegment() {
        XCTAssertEqual("http://h/ch/index-1709618828-3600.m3u8?token=a", url("http://h/ch/index.m3u8?token=a", "flussonic|"))
        XCTAssertEqual("http://h/ch/mono-1709618828-3600.m3u8", url("http://h/ch/mono.m3u8", "fs|"))
        XCTAssertEqual("http://h/ch/index-1709618828-3600.m3u8", url("http://h/ch/index.m3u8", "flussonic-hls|"))
        XCTAssertEqual("http://h/ch/timeshift_abs-1709618828.ts", url("http://h/ch/mpegts", "flussonic|"))
        XCTAssertEqual("http://h/ch/timeshift_abs-1709618828.ts?t=1", url("http://h/ch/live.ts?t=1", "flussonic|"))
        XCTAssertEqual("http://h/ch/timeshift_abs-1709618828.ts", url("http://h/ch/index.m3u8", "flussonic-ts|"))
    }

    func testXcIsLeftToTheXtreamBuilder() { XCTAssertNil(url("http://h/1", "xc|")) }

    func testTimePlaceholders() {
        let t = "{utc} {start} ${start} {utcend} {end} ${end} {lutc} {now} {timestamp} ${now} ${timestamp} {duration} ${duration} {offset}"
        XCTAssertEqual("1709618828 1709618828 1709618828 1709622428 1709622428 1709622428 1709618928 1709618928 1709618928 1709618928 1709618928 3600 3600 100",
                       url("http://h/1", "default|" + t))
    }

    func testDateParts() { XCTAssertEqual("20240305060708", url("http://h/1", "default|{Y}{m}{d}{H}{M}{S}")) }

    func testFormattedPlaceholders() {
        XCTAssertEqual("2024-03-05:06-07 2024-03-05:07-07 2024/03/05 07",
                       url("http://h/1", "default|{utc:Y-m-d:H-M} {end:Y-m-d:H-M} {start:Y/m/d} {utcend:H}"))
    }
}
