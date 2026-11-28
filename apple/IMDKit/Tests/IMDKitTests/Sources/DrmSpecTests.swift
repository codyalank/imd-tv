import XCTest
@testable import IMDKit

/// Port of DrmTest.kt.
final class DrmSpecTests: XCTestCase {
    private func parse(_ text: String) -> [M3UEntry] { M3UParser.parse(text).entries }
    private let hexPair = "0123456789abcdef0123456789abcdef:fedcba9876543210fedcba9876543210"

    func testKodipropBeforeAndAfterExtinf() {
        let e = parse("""
        #EXTM3U
        #KODIPROP:inputstream.adaptive.license_type=clearkey
        #KODIPROP:inputstream.adaptive.license_key=\(hexPair)
        #EXTINF:-1,One
        https://a/one.mpd
        #EXTINF:-1,Two
        #KODIPROP:inputstream.adaptive.license_type=com.widevine.alpha
        #KODIPROP:inputstream.adaptive.license_key=https://lic/wv?x=1|X-Token=abc&User-Agent=Foo
        https://a/two.mpd
        #EXTINF:-1,Plain
        https://a/three.m3u8
        """)
        XCTAssertEqual(Drm(type: "clearkey", key: hexPair), e[0].drm)
        XCTAssertEqual("https://a/one.mpd", e[0].url)
        XCTAssertEqual(Drm(type: "com.widevine.alpha", key: "https://lic/wv?x=1|X-Token=abc&User-Agent=Foo"), e[1].drm)
        XCTAssertNil(e[2].drm)
    }

    func testDrmLegacyAndStreamHeaders() {
        let e = parse("""
        #EXTINF:-1,One
        #KODIPROP:inputstream.adaptive.drm_legacy=org.w3.clearkey|\(hexPair)
        #KODIPROP:inputstream.adaptive.stream_headers=User-Agent=Box%201&Referer=https://r/
        https://a/one.mpd
        """)
        XCTAssertEqual(1, e.count)
        XCTAssertEqual("org.w3.clearkey", e[0].drm?.type)
        let (url, headers) = splitStreamHeaders(e[0].url)
        XCTAssertEqual("https://a/one.mpd", url)
        XCTAssertEqual(["User-Agent": "Box 1", "Referer": "https://r/"], headers)
    }

    func testHexPairsBecomeJwk() throws {
        let s = try drmSpec(Drm(type: "clearkey", key: hexPair))
        XCTAssertEqual(.clearKey, s.scheme)
        XCTAssertNil(s.licenseUrl)
        XCTAssertEqual(#"{"keys":[{"kty":"oct","kid":"ASNFZ4mrze8BI0VniavN7w","k":"_ty6mHZUMhD-3LqYdlQyEA"}],"type":"temporary"}"#, s.keysJson)
    }

    func testBase64AndJsonKeysGiveSameJwk() throws {
        let hex = try drmSpec(Drm(type: "clearkey", key: hexPair)).keysJson
        XCTAssertEqual(hex, try drmSpec(Drm(type: "clearkey", key: "ASNFZ4mrze8BI0VniavN7w==:/ty6mHZUMhD+3LqYdlQyEA==")).keysJson)
        XCTAssertEqual(hex, try drmSpec(Drm(type: "clearkey", key: #"{"0123456789abcdef0123456789abcdef":"fedcba9876543210fedcba9876543210"}"#)).keysJson)
        XCTAssertEqual(hex, try drmSpec(Drm(type: "clearkey", key: #"{"keys":[{"kty":"oct","kid":"ASNFZ4mrze8BI0VniavN7w","k":"_ty6mHZUMhD-3LqYdlQyEA"}]}"#)).keysJson)
        XCTAssertEqual(hex, try drmSpec(Drm(type: "clearkey", key: "01234567-89ab-cdef-0123-456789abcdef:fedcba9876543210fedcba9876543210")).keysJson)
    }

    func testMultipleKeys() throws {
        let s = try drmSpec(Drm(type: "clearkey", key: hexPair + ",fedcba9876543210fedcba9876543210:0123456789abcdef0123456789abcdef"))
        XCTAssertEqual(2, s.keysJson!.components(separatedBy: "\"kty\"").count - 1)
    }

    func testLicenceUrlsWithHeaders() throws {
        let wv = try drmSpec(Drm(type: "com.widevine.alpha", key: "https://lic/wv?x=1|X-Token=a%20b&Origin=https://o|R{SSM}|"))
        XCTAssertEqual(.widevine, wv.scheme)
        XCTAssertEqual("https://lic/wv?x=1", wv.licenseUrl)
        XCTAssertEqual(["X-Token": "a b", "Origin": "https://o"], wv.headers)
        XCTAssertEqual("https://ck/lic", try drmSpec(Drm(type: "org.w3.clearkey", key: "https://ck/lic")).licenseUrl)
        XCTAssertNil(try drmSpec(Drm(type: "widevine", key: nil)).licenseUrl) // the manifest's own licence URL
    }

    func testBadInputIsExplained() {
        XCTAssertThrowsError(try drmSpec(Drm(type: "com.microsoft.playready", key: "https://x"))) {
            XCTAssertEqual("Unsupported DRM type “com.microsoft.playready”", ($0 as? DrmError)?.message)
        }
        for d in [Drm(type: "clearkey", key: nil), Drm(type: "clearkey", key: "nothex:alsonot"), Drm(type: "clearkey", key: "0123:4567"),
                  Drm(type: "clearkey", key: "{broken"), Drm(type: "widevine", key: hexPair)] {
            XCTAssertThrowsError(try drmSpec(d), "\(d)") { XCTAssertTrue($0 is DrmError) }
        }
    }

    // tvOS: no DRM channel plays.
    func testAppleTvBlocker() {
        XCTAssertNil(drmBlocker(nil))
        XCTAssertEqual("This channel uses Widevine DRM, which Apple TV can't play", drmBlocker(Drm(type: "com.widevine.alpha", key: nil)))
        XCTAssertEqual("This channel uses ClearKey DRM, which Apple TV can't play", drmBlocker(Drm(type: "clearkey", key: hexPair)))
        XCTAssertEqual("Unsupported DRM type “playready”", drmBlocker(Drm(type: "playready", key: nil)))
        let ch = Channel(remoteId: "1", categoryRemoteId: nil, name: "x", logo: nil, number: nil, tvgId: nil, streamUrl: "https://a/one.mpd")
        XCTAssertFalse(ch.isDrmUnplayable)
        var d = ch; d.drm = Drm(type: "clearkey", key: hexPair)
        XCTAssertTrue(d.isDrmUnplayable)
    }
}
