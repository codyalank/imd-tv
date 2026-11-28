import Foundation
import XCTest
@testable import IMDKit

/// Port of SyncProtocolTest.kt, plus wire checks against data sealed the way the JVM does it.
final class SyncProtocolTests: XCTestCase {
    func testSealOpensWithTheRightKeyOnly() throws {
        let k = newSyncKey()
        var s = try SyncCrypto.seal(key: k, Data("hello".utf8))
        XCTAssertEqual(Data("hello".utf8), try SyncCrypto.open(key: k, s))
        XCTAssertThrowsError(try SyncCrypto.open(key: newSyncKey(), s))
        s[s.count - 1] = s[s.count - 1] &+ 1
        XCTAssertThrowsError(try SyncCrypto.open(key: k, s))
        XCTAssertEqual(12 + 5 + 16, try SyncCrypto.seal(key: k, Data("hello".utf8)).count) // IV ‖ ciphertext ‖ tag
    }

    func testKeyHexRoundTrips() { let k = newSyncKey(); XCTAssertEqual(k, Data(syncHex: k.syncHex)); XCTAssertEqual(64, k.syncHex.count) }

    func testRequestsMatchExactly() throws {
        let r = try XCTUnwrap(parseSyncRequest("GET /imd-tv/sync/v1/snapshot HTTP/1.1\r\nX-Follower: abc\r\nX-Hash: 12\r\n\r\n"))
        XCTAssertEqual(.snapshot, r.path)
        XCTAssertEqual("abc", r.headers["x-follower"])
        XCTAssertNil(parseSyncRequest("GET /imd-tv/sync/v1/snapshot?x=1 HTTP/1.1\r\n\r\n"))
        XCTAssertNil(parseSyncRequest("POST /imd-tv/sync/v1/snapshot HTTP/1.1\r\n\r\n"))
        XCTAssertNil(parseSyncRequest("GET /imd-tv/sync/v1/snapshot\r\n\r\n"))
        XCTAssertNil(parseSyncRequest("garbage"))
        XCTAssertEqual(.pair, parseSyncRequest("POST /imd-tv/sync/v1/pair HTTP/1.0\r\nX-Code: 1\r\n\r\n")?.path)
    }

    func testPairingAllowsFiveTriesAndOneSuccess() {
        let p = Pairing("Lounge", code: "123456")
        for _ in 0..<4 { XCTAssertFalse(p.tryCode("000000")) }
        XCTAssertTrue(p.tryCode("123456"))
        XCTAssertFalse(p.open)
        XCTAssertFalse(p.tryCode("123456"))
        let q = Pairing("Lounge", code: "123456")
        for _ in 0..<5 { _ = q.tryCode("1") }
        XCTAssertFalse(q.tryCode("123456"))
    }

    func testPairingExpires() {
        XCTAssertFalse(Pairing("x", code: "1", startedAt: syncNowMs() - PAIR_MS - 1).tryCode("1"))
    }

    func testPairCodeIsSixDigits() {
        for _ in 0..<50 { XCTAssertNotNil(newPairCode().range(of: "^\\d{6}$", options: .regularExpression)) }
    }

    func testFollowerNameIsCleaned() {
        XCTAssertEqual("A box", syncCleanName(nil))
        XCTAssertEqual("LoungeTV", syncCleanName(" Lounge\r\nTV "))
        XCTAssertEqual(40, syncCleanName(String(repeating: "x", count: 100)).count)
    }

    /// A snapshot sealed as javax.crypto AES/GCM/NoPadding does (IV ‖ ciphertext+tag) opens, decodes and hashes the same.
    func testOpensAJvmSealedSnapshot() throws {
        let key = Data(0..<32) // test key, not a real one
        let plain = try SyncCrypto.open(key: key, fixture("sync/snapshot.sealed"))
        XCTAssertEqual(String(decoding: fixture("sync/snapshot.sha256"), as: UTF8.self), SyncCrypto.sha256(plain))
        let s = try decodeSnapshot(plain)
        XCTAssertEqual(0, s.active)
        XCTAssertEqual(SLogin(username: "alice-user", password: "s3cret-pw"), s.logins[0])
        XCTAssertNil(s.logins[1])
        let m3u = try XCTUnwrap(s.providers()[1])
        XCTAssertEqual("http://h/get.php?username=~iptvu~&password=~iptvp~&type=m3u_plus", m3u.secret.url) // no login sent
        XCTAssertEqual(.hls, m3u.provider.format)
    }

    func testSnapshotRoundTripsWithNullLogins() throws {
        let s = SyncSnapshot(backup: Backup(playlists: [], settings: BSettings()), logins: [nil, SLogin(username: "u", password: "p")], active: nil)
        let json = try encodeSnapshot(s)
        XCTAssertTrue(json.contains("\"logins\":[null,"))
        XCTAssertTrue(json.contains("\"active\":null"))
        XCTAssertEqual(s, try decodeSnapshot(json))
        XCTAssertEqual(try encodeSnapshotData(s), try encodeSnapshotData(try decodeSnapshot(json))) // stable bytes → stable hash
    }

    func testJavaUrlCoding() {
        XCTAssertEqual("Living+Room+%C3%A9%2F*", javaURLEncode("Living Room é/*"))
        XCTAssertEqual("Living Room é/*", javaURLDecode("Living+Room+%C3%A9%2F*"))
        XCTAssertNil(javaURLDecode("bad%2"))
    }

    func testSyncStateDecodesAndroidJson() throws {
        let json = #"{"role":"FOLLOWER","followers":[],"master":{"name":"Lounge","host":"10.0.0.9","port":40123,"followerId":"ab","key":"cd","lastSynced":null,"lastHash":"ef"}}"#
        let s = try JSONDecoder().decode(SyncState.self, from: Data(json.utf8))
        XCTAssertEqual(.FOLLOWER, s.role); XCTAssertEqual(40123, s.master?.port); XCTAssertEqual("ef", s.master?.lastHash)
    }

    func testMirrorPlanKeepsMatchesAddsAndRemoves() throws {
        let keep = (provider: Provider(id: "k", name: "Old name", type: .xtream, server: "http://h"), secret: ProviderSecret(login: Login(username: "u", password: "old")))
        let gone = (provider: Provider(id: "g", name: "Gone", type: .xtream, server: "http://g"), secret: ProviderSecret())
        let snap = SyncSnapshot(backup: Backup(playlists: [
            BPlaylist(name: "Main", type: "XTREAM", url: "http://h", userAgent: nil, streamFormat: "TS", nameStrip: ""),
            BPlaylist(name: "New", type: "M3U", url: "http://n/get.php?username=~iptvu~&password=~iptvp~", userAgent: nil, streamFormat: "TS", nameStrip: ""),
        ], settings: BSettings()), logins: [SLogin(username: "u", password: "new"), SLogin(username: "a", password: "b")], active: 1)
        let plan = SyncMirrorPlan.make(snap, existing: [keep, gone], active: "g")
        XCTAssertEqual(["k", plan.added[0]], plan.providers.map(\.provider.id))
        XCTAssertEqual("Main", plan.providers[0].provider.name)
        XCTAssertEqual("new", plan.providers[0].secret.login?.password)
        XCTAssertEqual("http://n/get.php?username=a&password=b", plan.providers[1].secret.url)
        XCTAssertEqual(["g"], plan.removed)
        XCTAssertEqual(plan.added[0], plan.active) // the one in use went: switch to the master's
        XCTAssertNil(SyncMirrorPlan.make(snap, existing: [keep, gone], active: "k").active) // still here: stays
    }
}
