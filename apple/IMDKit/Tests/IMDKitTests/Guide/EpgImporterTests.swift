import XCTest
@testable import IMDKit

/// Fails the first `misses` requests with a DNS error, then answers like StubProtocol.
final class FlakyDNSProtocol: URLProtocol {
    nonisolated(unsafe) static var misses = 0
    nonisolated(unsafe) static var body = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if Self.misses > 0 {
            Self.misses -= 1
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class EpgImporterTests: XCTestCase {
    var store: GuideStore!
    let now = ms("2026-11-08T18:15:00Z")
    let day: Int64 = 86_400_000
    var bodies: [Data] = []

    override func setUp() {
        store = GuideTest.store()
        bodies = []
        StubProtocol.requests = []
        StubProtocol.handler = { [unowned self] _ in bodies.isEmpty ? (404, Data()) : (200, bodies.removeFirst()) }
    }

    override func tearDown() { StubProtocol.handler = nil }

    func source(_ path: String) throws -> EpgSource { try store.addSource(provider: "p", url: "http://e\(path)", priority: 0) }

    func importer(_ sink: (([EpgProgrammeRow]) throws -> Void)? = nil) -> EpgImporter {
        let now = self.now
        return EpgImporter(store: store, http: HTTP(session: StubProtocol.session()), now: { now }, programmeSink: sink)
    }

    func key(_ s: EpgSource, _ id: String) -> String { epgChannelKey(s.id, id) }

    func testImportsPlainFixture() async throws {
        bodies = [fixture("xmltv/guide.xml")]
        let src = try source("/guide.xml")
        let n = try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertEqual(3, n)
        XCTAssertEqual(["News at Six", "Regional News"], try store.window(keys: [key(src, "bbc1.uk")], from: 0, to: .max).map(\.title))
        let names = try store.epgChannels(sourceId: src.id).filter { $0.xmltvId == "bbc1.uk" }
        XCTAssertEqual(Set(["BBC One", "BBC One HD"]), Set(names.map(\.displayName)))
        XCTAssertEqual("bbc one hd", names.first { $0.displayName == "BBC One HD" }?.normalisedName)
        XCTAssertEqual("http://i/bbc1.png", names.first?.icon)
    }

    func testGzipDetected() async throws {
        bodies = [guideDeflate(fixture("xmltv/guide.xml"), format: .gzip)]
        let src = try source("/guide.xml")
        try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertEqual(3, try store.programmeCount())
    }

    func testMultiMemberGzipAndCorruptGzip() async throws {
        let xml = fixture("xmltv/guide.xml")
        let half = xml.count / 2
        bodies = [guideDeflate(xml.prefix(half), format: .gzip) + guideDeflate(xml.suffix(from: half), format: .gzip)]
        let src = try source("/guide.xml.gz")
        try await importer().importSource(src)
        XCTAssertEqual(3, try store.programmeCount())
        let gz = guideDeflate(xml, format: .gzip)
        bodies = [gz.prefix(gz.count - 20)] // truncated
        do { try await importer().importSource(src); XCTFail("truncated gzip imported") } catch {}
        XCTAssertEqual(3, try store.shownProgrammeCount())
    }

    func testBatchesInserts() async throws {
        bodies = [Data(GuideTest.generated(4500, now).utf8)]
        let src = try source("/big.xml")
        var batches: [Int] = []
        let store = self.store!
        try await importer { batch in batches.append(batch.count); try store.insertProgrammes(batch) }.importSource(src, daysToKeep: 7, pastDays: 1, batchSize: 2000)
        XCTAssertEqual(4500, try store.programmeCount())
        XCTAssertEqual([2000, 2000, 500], batches)
    }

    func testRetentionWindow() async throws {
        func inner(_ s: String) -> String { String(s.dropFirst("<tv>".count).dropLast("</tv>".count)) }
        func afterChannel(_ s: String) -> String { String(s[s.range(of: "</channel>")!.upperBound...]) }
        let old = inner(GuideTest.generated(2, now - 10 * day))
        let current = afterChannel(inner(GuideTest.generated(2, now)))
        let farFuture = afterChannel(inner(GuideTest.generated(2, now + 9 * day)))
        bodies = [Data("<tv>\(old)\(current)\(farFuture)</tv>".utf8)]
        let src = try source("/g.xml")
        let n = try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertEqual(2, n)
        XCTAssertEqual(2, try store.programmeCount())
    }

    func testReplacesPreviousImport() async throws {
        bodies = [fixture("xmltv/guide.xml"), fixture("xmltv/guide.xml")]
        let src = try source("/guide.xml")
        try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertEqual(3, try store.programmeCount())
        XCTAssertEqual(3, try store.epgChannels(sourceId: src.id).count)
        XCTAssertEqual(now, try store.source(id: src.id)?.lastFetched)
    }

    func testChannelWithoutDisplayNameKeepsItsId() async throws {
        bodies = [Data("<tv><channel id=\"bare.id\"/><channel id=\"empty.id\"><display-name> </display-name></channel></tv>".utf8)]
        let src = try source("/g.xml")
        try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertEqual(Set(["bare.id", "empty.id"]), Set(try store.epgChannels(sourceId: src.id).map(\.xmltvId)))
    }

    func testFailedDownloadKeepsPreviousData() async throws {
        bodies = [fixture("xmltv/guide.xml"), Data("<tv><programme start=\"20261108180000\" stop=\"20261108183000\" channel=\"x\"><title>T</title>".utf8)]
        let src = try source("/guide.xml")
        try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        _ = try? await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertEqual(3, try store.programmeCount())
    }

    func testHttpErrorThrowsAndKeepsData() async throws {
        bodies = [fixture("xmltv/guide.xml")]
        let src = try source("/guide.xml")
        try await importer().importSource(src)
        do { try await importer().importSource(src); XCTFail("404 imported") } catch {
            XCTAssertEqual("EPG request failed: HTTP 404", epgErrorStatus(error))
        }
        XCTAssertEqual(3, try store.shownProgrammeCount())
    }

    func testGuideKeepsTheOldImportUntilTheNewOneIsComplete() async throws {
        bodies = [fixture("xmltv/guide.xml"), fixture("xmltv/guide.xml")]
        let src = try source("/guide.xml")
        try await importer().importSource(src, daysToKeep: 7, pastDays: 1)
        let store = self.store!
        var seen: [Int] = []
        try await importer { batch in try store.insertProgrammes(batch); seen.append(try store.shownProgrammeCount()) }
            .importSource(src, daysToKeep: 7, pastDays: 1, batchSize: 1)
        XCTAssertEqual([3, 3, 3], seen) // the old 3 throughout, never a mix
        XCTAssertEqual(3, try store.shownProgrammeCount())
        XCTAssertEqual(3, try store.programmeCount()) // the old generation is gone afterwards
    }

    func testLoginPlaceholdersFilled() async throws {
        bodies = [fixture("xmltv/guide.xml")]
        let src = try store.addSource(provider: "p", url: "http://h:8080/xmltv.php?username=\(USER_TOKEN)&password=\(PASS_TOKEN)")
        try await importer().importSource(src, login: Login(username: "alice", password: "s3cret"))
        XCTAssertEqual("http://h:8080/xmltv.php?username=alice&password=s3cret", StubProtocol.requests.last?.url?.absoluteString)
    }

    func testLogUrlDropsCredentials() {
        XCTAssertEqual("http://h:8080/xmltv.php", EpgImporter.logUrl("http://h:8080/xmltv.php?username=alice&password=s3cret"))
        XCTAssertEqual("http://e/guide.xml.gz", EpgImporter.logUrl("http://e/guide.xml.gz"))
    }

    /// "Unable to resolve host epgshare01.online" now and then, fine a moment later: one DNS miss is retried.
    func testDnsMissIsRetried() async throws {
        FlakyDNSProtocol.misses = 1
        FlakyDNSProtocol.body = fixture("xmltv/guide.xml")
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FlakyDNSProtocol.self]
        let src = try source("/guide.xml")
        let now = self.now
        let n = try await EpgImporter(store: store, http: HTTP(session: URLSession(configuration: c)), now: { now }, retryWaits: [0.01, 0.01])
            .importSource(src, daysToKeep: 7, pastDays: 1)
        XCTAssertGreaterThan(n, 0)
        XCTAssertEqual(0, FlakyDNSProtocol.misses)
    }

    func testImportAllRecordsStatus() async throws {
        bodies = [fixture("xmltv/guide.xml")]
        let ok = try source("/guide.xml")
        let bad = try store.addSource(provider: "p", url: "http://e/missing.xml")
        let result = await importer().importAll(provider: "p", zone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual([ok.id: 3], result)
        XCTAssertEqual("OK · 18:15 · 3 programmes", try store.source(id: ok.id)?.lastStatus)
        XCTAssertEqual("EPG request failed: HTTP 404", try store.source(id: bad.id)?.lastStatus)
    }
}
