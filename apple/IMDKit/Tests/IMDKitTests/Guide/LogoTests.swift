import XCTest
@testable import IMDKit

final class LogoRepositoryTests: XCTestCase {
    var store: GuideStore!
    var dir: URL!
    let tree = fixture("guide/tvlogos-tree.json")
    let day: Int64 = 24 * 3_600_000
    final class Clock: @unchecked Sendable { var t: Int64 = 1_000_000_000_000 }
    let clock = Clock()
    var responses: [(Int, Data)] = []
    let p = "prov"

    override func setUp() {
        store = GuideTest.store(); dir = GuideTest.tempDir(); responses = []
        StubProtocol.requests = []
        StubProtocol.handler = { [unowned self] _ in responses.isEmpty ? (500, Data()) : responses.removeFirst() }
    }
    override func tearDown() { StubProtocol.handler = nil }

    func repo() -> LogoRepository {
        let clock = self.clock
        return LogoRepository(store: store, http: HTTP(session: StubProtocol.session()), dir: dir, now: { clock.t }, treeUrl: "http://gh/tree")
    }

    func testRefreshBuiltinWritesAndClears() async throws {
        responses = [(200, tree)]
        var ch = GuideTest.channel("1", "UK: Sky Sports Main Event ᵁᴴᴰ")
        let r = repo()
        let got = try await r.refreshBuiltin(provider: p, channels: [ch], countryOf: { _ in "GB" })
        XCTAssertEqual(1, got)
        XCTAssertEqual("countries/united-kingdom/hd/sky-sports-main-event-uhd-uk.png", try store.channelLogos(provider: p, channel: "1").builtinLogo)
        ch.name = "Nothing Like It"
        let got2 = try await r.refreshBuiltin(provider: p, channels: [ch], countryOf: { _ in "GB" })
        XCTAssertEqual(0, got2)
        XCTAssertNil(try store.channelLogos(provider: p, channel: "1").builtinLogo)
    }

    func testCacheUsedForAWeek() async throws {
        responses = [(200, tree), (200, tree)]
        let idx = await repo().index()
        XCTAssertNotNil(idx); XCTAssertEqual(1, StubProtocol.requests.count)
        clock.t += 6 * day
        _ = await repo().index(); XCTAssertEqual(1, StubProtocol.requests.count)
        clock.t += day
        _ = await repo().index(); XCTAssertEqual(2, StubProtocol.requests.count)
    }

    func testStaleCacheUsedOn403() async throws {
        responses = [(200, tree)]
        _ = await repo().index()
        clock.t += 8 * day
        responses = [(403, Data(#"{"message":"API rate limit exceeded"}"#.utf8))]
        let idx = await repo().index()
        XCTAssertEqual(2, StubProtocol.requests.count)
        XCTAssertEqual(10, idx?.size)
    }

    func testNoCacheAndFetchFailsLeavesBuiltinUntouched() async throws {
        try store.setBuiltinLogo(provider: p, channel: "1", path: "x")
        let got = try await repo().refreshBuiltin(provider: p, channels: [GuideTest.channel("1", "BBC One")])
        XCTAssertEqual(0, got)
        XCTAssertEqual("x", try store.channelLogos(provider: p, channel: "1").builtinLogo)
    }

    func testCustomFileCopiedAndOldOneDeleted() throws {
        let r = repo()
        try r.setCustomFromFile(provider: p, channel: "1", data: Data("one".utf8), ext: "png")
        let first = try store.channelLogos(provider: p, channel: "1").customLogo!
        clock.t += 1
        try r.setCustomFromFile(provider: p, channel: "1", data: Data("two".utf8), ext: "jpg")
        let second = try store.channelLogos(provider: p, channel: "1").customLogo!
        XCTAssertNotEqual(first, second)
        XCTAssertEqual([URL(fileURLWithPath: second).lastPathComponent], try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("custom").path))
        XCTAssertEqual("two", try String(contentsOfFile: second, encoding: .utf8))
    }

    func testUseAutomaticClearsCustom() throws {
        let r = repo()
        try r.setCustomFromFile(provider: p, channel: "1", data: Data("one".utf8), ext: "png")
        let file = try store.channelLogos(provider: p, channel: "1").customLogo!
        try r.clearCustom(provider: p, channel: "1")
        XCTAssertNil(try store.channelLogos(provider: p, channel: "1").customLogo); XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        try r.setCustomUrl(provider: p, channel: "1", url: TV_LOGOS_RAW + "countries/united-kingdom/dave-uk.png")
        XCTAssertEqual(TV_LOGOS_RAW + "countries/united-kingdom/dave-uk.png", try store.channelLogos(provider: p, channel: "1").customLogo)
        try r.clearCustom(provider: p, channel: "1")
        XCTAssertNil(try store.channelLogos(provider: p, channel: "1").customLogo)
    }

    func testPruneCustomKeepsUsedAndFresh() throws {
        let r = repo()
        try r.setCustomFromFile(provider: p, channel: "1", data: Data("one".utf8), ext: "png")
        let used = try store.channelLogos(provider: p, channel: "1").customLogo!
        let custom = dir.appendingPathComponent("custom")
        let orphan = custom.appendingPathComponent("orphan.png")
        try Data("x".utf8).write(to: orphan)
        LogoRepository.setMtime(orphan, clock.t)
        try r.pruneCustom()
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path)) // a minute's grace
        clock.t += 120_000
        try r.pruneCustom()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: used))
    }

    func testCandidatesForGivesUrls() async throws {
        responses = [(200, tree)]
        let urls = await repo().candidates(for: GuideTest.channel("1", "UK: Sky News"), country: "GB")
        XCTAssertEqual(TV_LOGOS_RAW + "countries/united-kingdom/sky-news.png", urls.first)
    }
}

final class LogoPackTests: XCTestCase {
    var store: GuideStore!
    var dir: URL!
    final class Clock: @unchecked Sendable { var t: Int64 = 1_000; func next() -> Int64 { t += 1; return t - 1 } }
    let clock = Clock()
    let p = "prov"
    var repo: LogoPackRepository!

    override func setUp() {
        store = GuideTest.store(); dir = GuideTest.tempDir()
        let clock = self.clock
        repo = LogoPackRepository(store: store, dir: dir) { clock.next() }
    }

    func chans(_ names: String...) -> [Channel] { names.map { GuideTest.channel($0, $0) } }
    func pack(_ name: String) throws -> String? { try store.channelLogos(provider: p, channel: name).packLogo }
    var providerDir: URL { repo.providerDir(p) }
    func img(_ seed: Int = 0) -> Data { GuideTest.bytes(seed) }

    func testMatchesByTvgIdThenName() {
        let chs = [GuideTest.channel("1", "UK: BBC One HD", tvgId: "bbc1.uk"), GuideTest.channel("2", "Sport hevc"), GuideTest.channel("3", "Sport RAW"), GuideTest.channel("4", "Sky News")]
        let m = matchPack(files: ["BBC1.UK.png", "bbc-one.png", "sport.jpg", "sky-news-hd.png", "sky-news.webp"], channels: chs)
        XCTAssertEqual("BBC1.UK.png", m["1"]); XCTAssertEqual("sport.jpg", m["2"]); XCTAssertEqual("sport.jpg", m["3"]); XCTAssertEqual("sky-news.webp", m["4"])
    }

    func testImportCountsAndStores() async throws {
        let r = try await repo.importPack(provider: p, channels: chans("BBC One", "ITV 1", "Dave"),
                                          zip: GuideTest.zip([("bbc-one.png", img(1)), ("itv-1.JPG", img(2)), ("unused.webp", img(3))]))
        XCTAssertEqual(PackResult(images: 3, matched: 2), r)
        let bbc = try pack("BBC One")!
        XCTAssertTrue(FileManager.default.fileExists(atPath: bbc)); XCTAssertTrue(bbc.hasPrefix(providerDir.path))
        XCTAssertEqual(img(1), FileManager.default.contents(atPath: bbc))
        XCTAssertTrue(try pack("ITV 1")!.hasSuffix("itv-1.JPG")); XCTAssertNil(try pack("Dave"))
        XCTAssertEqual(2, try repo.count(provider: p))
    }

    func testStoredEntriesToo() async throws {
        let r = try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("dave.png", img(1))], deflate: false))
        XCTAssertEqual(PackResult(images: 1, matched: 1), r)
        XCTAssertEqual(img(1), FileManager.default.contents(atPath: try pack("Dave")!))
    }

    func testZipSlipAndJunkEntriesIgnored() async throws {
        let r = try await repo.importPack(provider: p, channels: chans("Evil"), zip: GuideTest.zip([
            ("../../evil.png", img()), ("__MACOSX/._a.png", img()), ("._b.png", img()), ("notes.txt", img()), ("sub/", nil)]))
        XCTAssertEqual(PackResult(images: 1, matched: 1), r)
        let evil = URL(fileURLWithPath: try pack("Evil")!)
        XCTAssertEqual("evil.png", evil.lastPathComponent)
        XCTAssertEqual(providerDir.standardizedFileURL.path, evil.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path)
        XCTAssertEqual(["evil.png"], try FileManager.default.contentsOfDirectory(atPath: evil.deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil.png").path))
    }

    func testEmptyOrCorruptZipChangesNothing() async throws {
        try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("dave.png", img())]))
        let before = try pack("Dave")!
        do { try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("readme.txt", img())])); XCTFail() }
        catch { XCTAssertEqual("No images in this zip", (error as? LogoPackError)?.message) }
        let big = GuideTest.zip([("big.png", GuideTest.bytes(9, 20_000))])
        do { try await repo.importPack(provider: p, channels: chans("Dave"), zip: big.prefix(1000)); XCTFail() }
        catch { XCTAssertEqual("This zip could not be read", (error as? LogoPackError)?.message) }
        XCTAssertEqual(before, try pack("Dave")); XCTAssertTrue(FileManager.default.fileExists(atPath: before))
        XCTAssertEqual(1, try FileManager.default.contentsOfDirectory(atPath: providerDir.path).count)
    }

    func testReimportReplacesPreviousPack() async throws {
        try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("dave.png", img(1))]))
        let old = try pack("Dave")!
        try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("dave.png", img(2))]))
        let new = try pack("Dave")!
        XCTAssertNotEqual(old, new)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: old).deletingLastPathComponent().path))
        XCTAssertEqual(img(2), FileManager.default.contents(atPath: new))
    }

    /// A double OK starts two imports; the result must point at files that exist.
    func testConcurrentImportsLeaveAWorkingPack() async throws {
        func big(_ seed: Int) -> Data { GuideTest.zip([("dave.png", img(seed))] + (0..<200).map { ("x\($0).png", GuideTest.bytes($0, 2000)) }) }
        let repo = self.repo!, p = self.p, ch = chans("Dave")
        async let a = repo.importPack(provider: p, channels: ch, zip: big(1))
        async let b = repo.importPack(provider: p, channels: ch, zip: big(2))
        _ = try await (a, b)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try pack("Dave")!))
        XCTAssertEqual(1, try FileManager.default.contentsOfDirectory(atPath: providerDir.path).count)
    }

    func testPackRematchedAfterSync() async throws {
        try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("dave.png", img()), ("quest.png", img(1))]))
        XCTAssertNil(try pack("Quest"))
        try await repo.rematch(provider: p, channels: chans("Dave", "Quest")) // a later sync adds it
        XCTAssertTrue(try pack("Quest")!.hasSuffix("quest.png"))
    }

    func testRematchWithoutPackIsANoOp() async throws {
        try await repo.rematch(provider: p, channels: chans("Dave"))
        XCTAssertNil(try pack("Dave"))
    }

    func testRemoveClearsFieldsAndFiles() async throws {
        try await repo.importPack(provider: p, channels: chans("Dave"), zip: GuideTest.zip([("dave.png", img())]))
        try await repo.remove(provider: p)
        XCTAssertNil(try pack("Dave")); XCTAssertFalse(FileManager.default.fileExists(atPath: providerDir.path))
        XCTAssertEqual(0, try repo.count(provider: p))
        try await repo.rematch(provider: p, channels: chans("Dave"))
    }
}

final class GuideInflaterTests: XCTestCase {
    func testRoundTripsInChunks() throws {
        let data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 * 7 % 251) })
        let gz = guideDeflate(data, format: .gzip)
        let z = try GuideInflater(.gzip)
        var out = Data()
        var i = 0
        while i < gz.count { try z.feed(gz.subdata(in: i..<min(i + 777, gz.count))) { out.append($0) }; i += 777 }
        try z.finish()
        XCTAssertEqual(data, out)
    }

    func testTrailingJunkIgnoredAndTruncationThrows() throws {
        let data = Data("hello guide".utf8)
        XCTAssertEqual(data, try GuideInflater.inflateAll(guideDeflate(data, format: .gzip) + Data([0, 0, 0]), format: .gzip))
        let gz = guideDeflate(data, format: .gzip)
        XCTAssertThrowsError(try GuideInflater.inflateAll(gz.prefix(gz.count - 4), format: .gzip))
        var bad = gz; bad[bad.count - 6] ^= 0xFF // CRC
        XCTAssertThrowsError(try GuideInflater.inflateAll(bad, format: .gzip))
    }
}
