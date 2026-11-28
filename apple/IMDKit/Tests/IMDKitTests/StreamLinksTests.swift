import XCTest
@testable import IMDKit

final class StreamLinksTests: XCTestCase {
    let login = Login(username: "jo hn", password: "p/ss")

    func testFillsPathPlaceholders() {
        XCTAssertEqual("http://h:8080/live/jo%20hn/p%2Fss/1.ts", withLogin("http://h:8080/live/~iptvu~/~iptvp~/1.ts", login))
    }

    func testFillsEncodedQueryPlaceholders() {
        XCTAssertEqual("http://h/xmltv.php?username=jo%20hn&password=p%2Fss",
                       withLogin("http://h/xmltv.php?username=%7Eiptvu%7E&password=%7Eiptvp%7E", login))
        XCTAssertEqual("http://h/xmltv.php?username=jo%20hn&password=p%2Fss",
                       withLogin("http://h/xmltv.php?username=~iptvu~&password=~iptvp~", login))
    }

    func testLeavesOtherLinksAlone() {
        XCTAssertEqual("http://h/a/b.ts", withLogin("http://h/a/b.ts", login))
        XCTAssertEqual("http://h/live/~iptvu~/~iptvp~/1.ts", withLogin("http://h/live/~iptvu~/~iptvp~/1.ts", nil))
    }

    func testPlainUrlHasNoHeaders() {
        let r = splitStreamHeaders("http://h/a.m3u8")
        XCTAssertEqual(r.url, "http://h/a.m3u8"); XCTAssertEqual(r.headers, [:])
    }

    func testKodiSuffixGivesHeaders() {
        let r = splitStreamHeaders("http://h/a.m3u8?x=1|User-Agent=Mozilla%2F5.0%20(X)&referrer=https://site/")
        XCTAssertEqual(r.url, "http://h/a.m3u8?x=1")
        XCTAssertEqual(r.headers, ["User-Agent": "Mozilla/5.0 (X)", "Referer": "https://site/"])
    }

    func testHeadersRoundTrip() {
        let h = [("User-Agent", "VLC/3.0 & co"), ("Referer", "https://a.b/c?d=e")]
        let r = splitStreamHeaders(withStreamHeaders("http://h/s.ts", h))
        XCTAssertEqual(r.url, "http://h/s.ts")
        XCTAssertEqual(r.headers, Dictionary(uniqueKeysWithValues: h))
    }

    func testStreamRequestFillsLoginAndHeaders() {
        let r = streamRequest("http://h/live/~iptvu~/~iptvp~/1.ts|User-Agent=x&Referer=r", userAgent: "playlist", login: Login(username: "bob", password: "pw"))
        XCTAssertEqual(r.url, "http://h/live/bob/pw/1.ts")
        XCTAssertEqual(r.headers, ["User-Agent": "x", "Referer": "r"])
        XCTAssertEqual(streamRequest("http://h/1.ts", userAgent: "playlist", login: nil).headers, ["User-Agent": "playlist"])
        XCTAssertEqual(streamRequest("http://h/1.ts", userAgent: nil, login: nil).headers, [:])
    }
}
