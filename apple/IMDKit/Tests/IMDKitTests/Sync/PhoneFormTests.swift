import Foundation
import XCTest
@testable import IMDKit

/// Port of PhoneFormTest.kt, plus the phone form and a master/follower pair talking over loopback HTTP.
final class PhoneFormTests: XCTestCase {
    func testOnlyTheTokenPathAnswers() {
        XCTAssertEqual("GET", phoneRequest("GET /addplaylist HTTP/1.1", "addplaylist"))
        XCTAssertEqual("GET", phoneRequest("GET /AddPlaylist/ HTTP/1.1", "addplaylist"))
        XCTAssertEqual("POST", phoneRequest("POST /addplaylist HTTP/1.1\r", "addplaylist"))
        XCTAssertNil(phoneRequest("GET /editplaylist HTTP/1.1", "addplaylist"))
        XCTAssertNil(phoneRequest("GET /addplaylist?x=1 HTTP/1.1", "addplaylist"))
        XCTAssertNil(phoneRequest("PUT /addplaylist HTTP/1.1", "addplaylist"))
    }

    func testFormBodyDecodes() {
        XCTAssertEqual(["xurl": "http://a.b:80", "user": "me & you", "pass": ""], parseForm("xurl=http%3A%2F%2Fa.b%3A80&user=me+%26+you&pass="))
    }

    func testPageNeverHoldsSecrets() {
        let s = PhoneFormServer(host: "127.0.0.1", path: "addplaylist", title: "Add playlist", types: PHONE_FORM_TYPES, type: "M3U",
                                fields: addPlaylistPhoneFields(type: "M3U", url: "http://h/get.php?username=x&password=y", editing: true)) { _ in }
        let page = s.page()
        XCTAssertFalse(page.contains("password=y"))
        XCTAssertTrue(page.contains("<option selected>M3U</option>"))
        XCTAssertTrue(page.contains("name=\"pass\" value=\"\" type=password"))
        XCTAssertTrue(page.contains("name=\"murl\" value=\"\" autocapitalize")) // a secret address: blank, not masked
    }

    func testSubmittedFormReadsLikeTheTv() {
        let f = PhonePlaylistForm(["type": "XTREAM", "xurl": " http://h ", "user": "u", "pass": "", "name": "N"], editing: true,
                                  old: { var o = PhonePlaylistForm([:]); o.password = "kept"; return o }())
        XCTAssertEqual("http://h", f.url); XCTAssertEqual("kept", f.password); XCTAssertEqual("N", f.name)
        XCTAssertEqual("STALKER", PhonePlaylistForm(["type": "STALKER", "mac": "00:1A"]).type)
    }

    func testPhoneFormServesAndReceivesOneSubmit() async throws {
        let got = expectation(description: "submit")
        let box = SyncTestBox<[String: String]>()
        let s = PhoneFormServer(host: "127.0.0.1", path: "addplaylist", title: "Add <playlist>", types: PHONE_FORM_TYPES, type: "XTREAM",
                                fields: addPlaylistPhoneFields()) { form in box.value = form; got.fulfill() }
        try await s.start(ports: [0])
        XCTAssertTrue(s.url.hasPrefix("http://127.0.0.1:"))
        let page = try await LocalHTTPClient.request(host: "127.0.0.1", port: s.port, method: "GET", path: "/addplaylist")
        XCTAssertEqual(200, page.status)
        XCTAssertEqual("text/html; charset=utf-8", page.headers["content-type"])
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("<title>Add &lt;playlist&gt;</title>"))
        let missing = try await LocalHTTPClient.request(host: "127.0.0.1", port: s.port, method: "GET", path: "/other")
        XCTAssertEqual(404, missing.status)
        let body = Data("type=M3U&murl=http%3A%2F%2Fh%2Fa.m3u&name=Kids+TV".utf8)
        let sent = try await LocalHTTPClient.request(host: "127.0.0.1", port: s.port, method: "POST", path: "/addplaylist",
                                                     headers: [("Content-Type", "application/x-www-form-urlencoded")], body: body)
        XCTAssertEqual(200, sent.status)
        await fulfillment(of: [got], timeout: 5)
        XCTAssertEqual(["type": "M3U", "murl": "http://h/a.m3u", "name": "Kids TV"], box.value)
        s.stop()
    }

    /// Hello → code → pair → pull (200, sealed) → pull again (304) → forgotten follower (403), all over loopback.
    func testMasterAndFollowerSyncOverLoopback() async throws {
        let snap = SyncSnapshot(backup: try decodeBackup(fixture("sync/android-backup.json")),
                                logins: [SLogin(username: "alice-user", password: "s3cret-pw"), nil], active: 0)
        let master = SyncManager(boxName: "Lounge", store: MemorySyncStateStore(SyncState(role: .MASTER)),
                                 snapshot: { snap }, mirror: { _ in [] }, advertise: false)
        await master.startServer(host: "127.0.0.1")
        let port = Int(master.serverPort)
        XCTAssertGreaterThan(port, 0)

        let mirrored = SyncTestBox<[SyncSnapshot]>()
        mirrored.value = []
        let follower = SyncManager(boxName: "Kitchen TV", store: MemorySyncStateStore(SyncState(role: .FOLLOWER)),
                                   snapshot: { throw LocalHTTPError("not a master") },
                                   mirror: { s in mirrored.value!.append(s); return ["Local (refused)"] }, advertise: false)
        let found = FoundSyncBox(name: "Lounge", host: "127.0.0.1", port: port)
        let helloOk = await follower.hello(found)
        XCTAssertTrue(helloOk)
        let p = try XCTUnwrap(master.pairing)
        XCTAssertEqual("Kitchen TV", p.followerName)
        let wrong = await follower.pair(found, code: p.code == "000000" ? "111111" : "000000")
        XCTAssertFalse(wrong)
        let paired = await follower.pair(found, code: p.code)
        XCTAssertTrue(paired)
        XCTAssertNil(master.pairing)
        XCTAssertEqual(["Kitchen TV"], master.state.followers.map(\.name))
        XCTAssertEqual(master.state.followers[0].id, follower.state.master?.followerId)

        await follower.pull(force: true)
        XCTAssertEqual(snap, mirrored.value!.last)
        XCTAssertEqual("Not copied: Local (refused)", follower.problem)
        let hash = try XCTUnwrap(follower.state.master?.lastHash)
        XCTAssertEqual(SyncCrypto.sha256(try encodeSnapshotData(snap)), hash)
        let count = mirrored.value!.count
        await follower.pull()
        XCTAssertEqual(count, mirrored.value!.count) // 304: unchanged, nothing mirrored
        XCTAssertNil(follower.problem)
        XCTAssertNotNil(master.state.followers[0].lastSynced)

        master.removeFollower(master.state.followers[0].id)
        await follower.pull()
        XCTAssertEqual("Lounge no longer allows this box: choose it again to pair", follower.problem)
        master.stopServer()
    }
}

final class SyncTestBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T?
    var value: T? { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}
