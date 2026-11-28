import XCTest
@testable import IMDKit

final class ProviderTests: XCTestCase {
    func testOldSavedProviderDecodesWithDefaults() throws {
        let json = #"[{"id":"a","name":"Old","type":"xtream","server":"http://h","format":"ts","epgUrls":[]}]"#
        let p = try JSONDecoder().decode([Provider].self, from: Data(json.utf8))[0]
        XCTAssertEqual(p.skipLibraries, [])
        XCTAssertEqual(p.server, "http://h")
        XCTAssertNil(p.userAgent)
    }

    func testSkipLibrariesRoundTrip() throws {
        let p = Provider(id: "x", name: "Plex", type: .plex, server: "http://plex:32400", skipLibraries: ["3", "7"])
        let back = try JSONDecoder().decode(Provider.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }

    func testMakeSourceForEveryType() throws {
        let d = MediaServerDevice(clientId: "dev", version: "1")
        XCTAssertTrue(try makeSource(Provider(id: "s", name: "s", type: .stalker, server: "http://portal/c/"),
                                     ProviderSecret(login: Login(username: "00:1a:79:00:00:01", password: ""))) is StalkerSource)
        XCTAssertThrowsError(try makeSource(Provider(name: "s", type: .stalker, server: "http://portal/c/"),
                                            ProviderSecret(login: Login(username: "nope", password: ""))))
        XCTAssertTrue(try makeSource(Provider(name: "st", type: .stremio, server: "https://api.strem.io"),
                                     ProviderSecret(login: Login(username: "", password: "key"))) is StremioSource)
        XCTAssertTrue(try makeSource(Provider(name: "p", type: .plex, server: "http://plex"),
                                     ProviderSecret(login: Login(username: "cid", password: "tok")), device: d) is PlexSource)
        XCTAssertTrue(try makeSource(Provider(name: "j", type: .jellyfin, server: "http://jf"),
                                     ProviderSecret(login: Login(username: "uid", password: "tok")), device: d) is JellyfinSource)
        XCTAssertTrue(try makeSource(Provider(name: "e", type: .emby, server: "http://emby/emby"),
                                     ProviderSecret(login: Login(username: "uid", password: "tok")), device: d) is JellyfinSource)
        XCTAssertThrowsError(try makeSource(Provider(name: "n", type: .smb), ProviderSecret()))
    }
}
