import Foundation
import XCTest
@testable import IMDKit

/// Ports of DisplayNameTest.kt, ChannelMergeTest.kt's pure parts and StepAmongTest.kt, plus the channel / category
/// edit logic (Android's CategoryRepository, ChannelSort, ChannelDao.changeNumber, ChannelMerge rows) and the backup mapping.
final class ChannelEditsTests: XCTestCase {
    func ch(_ id: String, _ name: String, cat: String? = "c1", n: Int? = nil) -> Channel {
        Channel(remoteId: id, categoryRemoteId: cat, name: name, logo: nil, number: n, tvgId: nil, streamUrl: "http://h/\(id)")
    }

    // MARK: DisplayName.kt

    func testParsesCommaList() {
        XCTAssertEqual(["UK|", "US |", "4K:"], parseStripList("UK|, US |, 4K: ,"))
        XCTAssertEqual(["HD"], parseStripList("|, - ,HD"))
    }

    func testStripsPrefixAndSuffix() {
        let s = parseStripList("UK|, US |, 4K:, HD")
        XCTAssertEqual("BBC One", displayName("UK| BBC One", customName: nil, strip: s))
        XCTAssertEqual("CNN", displayName("us | CNN", customName: nil, strip: s))
        XCTAssertEqual("Sky Cinema", displayName("4K: Sky Cinema HD", customName: nil, strip: s))
        XCTAssertEqual("ITV", displayName("UK|ITV", customName: nil, strip: s))
        XCTAssertEqual("BBC Two", displayName("UK - BBC Two", customName: nil, strip: parseStripList("UK")))
        XCTAssertEqual("Sky UK| News", displayName("Sky UK| News", customName: nil, strip: parseStripList("UK|")))
        XCTAssertEqual("UKTV Gold", displayName("UKTV Gold", customName: nil, strip: parseStripList("UK")))
        XCTAssertEqual("CBBC", displayName("CBBC", customName: nil, strip: parseStripList("BBC")))
        XCTAssertEqual("Mine", displayName("UK| BBC One", customName: "Mine", strip: parseStripList("UK|")))
        XCTAssertEqual("BBC", displayName("BBC", customName: nil, strip: parseStripList("BBC")))
    }

    func testSmallLettersAndRenames() {
        XCTAssertEqual("UK: SKY ONE", displayName("UK: SKY ONE ᴿᴬᵂ", customName: nil, strip: parseStripList("RAW")))
        let rules = parseStripList("3840P=4K, UK:=GB:")
        XCTAssertEqual("GB: SKY CINEMA 4K", displayName("UK: SKY CINEMA ³⁸⁴⁰ᴾ", customName: nil, strip: rules))
        XCTAssertEqual("ITV ᴴᴰ", displayName("ITV ᴴᴰ", customName: nil, strip: rules))
        XCTAssertEqual("SKY 3840PLUS", displayName("SKY 3840PLUS", customName: nil, strip: rules))
        XCTAssertEqual("SKY", displayName("SKY ᴿᴬᵂ", customName: nil, strip: parseStripList("RAW=")))
    }

    func testRemoveSpecialCharacters() {
        let on = channelStrip("UK:", symbols: true)
        XCTAssertEqual("BBC ONE", displayName("UK: BBC ONE ᴴᴰ/ᴿᴬᵂ", customName: nil, strip: on))
        XCTAssertEqual("CHANNEL 4 LONDON", displayName("CHANNEL 4 LONDON ◉", customName: nil, strip: on))
        XCTAssertEqual("SKY SPORTS", displayName("ⓋⒾⓅ SKY SPORTS ⁴ᴷ", customName: nil, strip: on))
        XCTAssertEqual("ZDF Österreich", displayName("ZDF Österreich", customName: nil, strip: on))
        XCTAssertEqual("CHANNEL 4 LONDON ◉", displayName("CHANNEL 4 LONDON ◉", customName: nil, strip: channelStrip("", symbols: false)))
        XCTAssertTrue(isHeaderChannel("  #### SKY ####"))
        XCTAssertFalse(isHeaderChannel("Sky #1"))
    }

    // MARK: ChannelMerge.kt

    func testMergeKeyBaseNameQuality() {
        XCTAssertEqual("bbc 1", mergeKey("BBC One HD"))
        XCTAssertEqual("bbc 1", mergeKey("BBC One HEVC"))
        XCTAssertEqual("bbc 1", mergeKey("BBC One 4K"))
        XCTAssertEqual("uk sky atlantic", mergeKey("UK: Sky Atlantic ᴴᴰ"))
        XCTAssertNotEqual(mergeKey("BBC Two HD"), mergeKey("BBC One HD"))
        XCTAssertEqual("", mergeKey("HD"))
        XCTAssertEqual(mergeKey("BBC ONE EAST MIDLANDS ◉"), mergeKey("BBC ONE EAST MIDLANDS ᴿᴬᵂ"))
        XCTAssertEqual(mergeKey("BBC One"), mergeKey("BBC Oneᴴᴰ"))
        XCTAssertEqual(3, qualityRank("BBC ONE EAST MIDLANDS ᴿᴬᵂ"))
        XCTAssertEqual(4, qualityRank("Sky Cinema ⁴ᴷ"))
        XCTAssertEqual("BBC One", baseName("BBC One HD"))
        XCTAssertEqual("UK: BBC One", baseName("UK: BBC One (4K)"))
        XCTAssertEqual("HD", baseName("HD"))
        XCTAssertEqual(mergeKey("Channel 1"), mergeKey("Channel One HD"))
        XCTAssertEqual(mergeKey("BBC One", strip: ["UK:"]), mergeKey("UK: BBC One", strip: ["UK:"]))
        XCTAssertEqual([4, 3, 2, 1, 0], ["BBC One 4K", "BBC One HEVC", "BBC One HD", "BBC One", "BBC One SD"].map(qualityRank))
    }

    func testAutoMergesKeepBestInCategory() {
        let list = [ch("1", "BBC One"), ch("2", "BBC One HD"), ch("3", "BBC One 4K"), ch("4", "BBC One", cat: "c2"), ch("5", "ITV")]
        let m = autoMerges(list, strip: [], across: false, byResolution: true, hidden: [], exclude: [])
        XCTAssertEqual(["1": "3", "2": "3"], m)
        let across = autoMerges(list, strip: [], across: true, byResolution: false, hidden: ["2"], exclude: [])
        XCTAssertEqual(["3": "1", "4": "1"], across)
    }

    func testHandMergesAndUnmerge() {
        var e = PlaylistEdits()
        let auto = ["2": "1"]
        e.merge("3", into: "1", auto: auto)
        XCTAssertEqual(["2": "1", "3": "1"], e.effectiveMerges(auto: auto))
        e.merge("1", into: "9", auto: auto) // a head merged elsewhere takes its members along
        XCTAssertEqual(["1": "9", "2": "9", "3": "9"], e.effectiveMerges(auto: auto))
        e.unmerge("2", auto: auto)
        XCTAssertEqual(["1": "9", "3": "9"], e.effectiveMerges(auto: auto))
        e.unmergeAll("9", auto: auto)
        XCTAssertEqual([:], e.effectiveMerges(auto: auto))
        XCTAssertTrue(e.unmerged.contains("2"))
    }

    func testViewHidesMembersAndListsSources() {
        var e = PlaylistEdits()
        e.merge("2", into: "1")
        e.hidden = ["4"]
        e.setCategoriesHidden(.live, ["c2"], true)
        let cats = [IMDKit.Category(remoteId: "c1", name: "A", kind: .live), IMDKit.Category(remoteId: "c2", name: "B", kind: .live)]
        let v = LiveCatalogueView(categories: cats, channels: [ch("1", "One"), ch("2", "One HD"), ch("3", "Two"), ch("4", "Four"), ch("5", "#### X", n: nil), ch("6", "Six", cat: "c2")],
                                  edits: e, hideHeader: true)
        XCTAssertEqual(["1", "3"], v.shown(in: "c1").map(\.remoteId))
        XCTAssertEqual(["1", "2"], v.sources("1").map(\.remoteId))
        XCTAssertTrue(v.isMergeHead("1"))
        XCTAssertEqual(["c1"], v.visibleCategories.map(\.remoteId))
        XCTAssertEqual(["1", "3"], v.listed.map(\.remoteId)) // 6 is in a hidden category
    }

    // MARK: categories and channel order

    func testMoveCategoryStepsOverHidden() {
        var e = PlaylistEdits()
        let cats = ["a", "b", "x", "c", "d"].map { IMDKit.Category(remoteId: $0, name: $0, kind: .live) }
        e.setCategoriesHidden(.live, ["x"], true)
        e.moveCategory(.live, "c", -1, all: cats)
        XCTAssertEqual(["a", "c", "b", "x", "d"], e.ordered(cats, kind: .live).map(\.remoteId))
        e.moveCategory(.live, "c", -5, all: cats)
        XCTAssertEqual(["c", "a", "b", "x", "d"], e.ordered(cats, kind: .live).map(\.remoteId))
        XCTAssertEqual(["c", "a", "b", "d"], e.visible(cats, kind: .live).map(\.remoteId))
    }

    func testGuideOrderSortAndMove() {
        var e = PlaylistEdits()
        let all = [ch("1", "Zed", n: 3), ch("2", "Alpha", n: 1), ch("3", "Mid", n: nil), ch("4", "Beta", n: 2)]
        XCTAssertEqual(["2", "4", "1", "3"], e.guideOrder(all, category: "c1").map(\.remoteId))
        e.moveChannel("c1", "3", -3, all: all)
        XCTAssertEqual(["3", "2", "4", "1"], e.guideOrder(all, category: "c1").map(\.remoteId))
        let idx = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.remoteId, $0) })
        XCTAssertEqual(["2", "4", "3", "1"], PlaylistEdits.sorted(all, by: .AZ, playlistIndex: idx, name: \.name).map(\.remoteId))
        XCTAssertEqual(["2", "4", "1", "3"], PlaylistEdits.sorted(all, by: .PLAYLIST, playlistIndex: idx, name: \.name).map(\.remoteId))
        // A move in the guide (hidden "4" not shown) keeps the hidden channel's place.
        e.hidden = ["4"]
        e.saveCategoryOrder("c1", shown: ["2", "3", "1"], all: all)
        XCTAssertEqual(["2", "3", "4", "1"], e.channelOrder["c1"])
        XCTAssertEqual(["a", "c", "x", "b", "n"], PlaylistEdits.reorder(["a", "b", "x", "c"], shown: ["a", "c", "b", "n"]))
    }

    func testChangeNumberSwaps() {
        var e = PlaylistEdits()
        let all = [ch("1", "A", n: 1), ch("2", "B", n: 2), ch("3", "C", n: nil)]
        XCTAssertEqual(["2"], e.numberHolders("1", 2, in: all).map(\.remoteId))
        XCTAssertEqual(1, e.swapTarget(all[0], 2, in: all))
        e.changeNumber(all[0], 2, in: all)
        XCTAssertEqual(2, e.number(all[0])); XCTAssertEqual(1, e.number(all[1]))
        e.changeNumber(all[2], 1, in: all) // no number of its own: the holder goes past the last
        XCTAssertEqual(1, e.number(all[2])); XCTAssertEqual(3, e.number(all[1]))
    }

    func testGroups() {
        var e = PlaylistEdits()
        let a = e.createGroup("Kids"), b = e.createGroup("News"), c = e.createGroup("Top")
        e.editGroup(c) { $0.placement = .TOP }
        XCTAssertEqual([c, a, b], e.orderedGroups.map(\.id))
        e.moveGroup(b, -1, shown: [a, b, c])
        XCTAssertEqual([c, b, a], e.orderedGroups.map(\.id))
        e.moveGroup(b, -1, shown: [a, b, c]) // can't pass into another placement
        XCTAssertEqual([c, b, a], e.orderedGroups.map(\.id))
        e.addToGroup(a, "1"); e.addToGroup(a, "1"); e.addToGroup(a, "2"); e.removeFromGroup(a, "1")
        XCTAssertEqual(["2"], e.groups.first { $0.id == a }?.channels)
        e.deleteGroup(a)
        XCTAssertEqual(2, e.groups.count)
    }

    func testStepAmong() {
        let all = ["a", "b", "x", "c", "d"]
        let peer = { (s: String) in ["b", "c", "d"].contains(s) }
        XCTAssertEqual(["a", "c", "b", "x", "d"], stepAmong(all, "c", -1, peer: peer))
        XCTAssertEqual(["a", "b", "x", "d", "c"], stepAmong(all, "c", 1, peer: peer))
        XCTAssertEqual(["a", "x", "c", "b", "d"], stepAmong(all, "b", 1, peer: peer))
        XCTAssertNil(stepAmong(["a", "b"], "a", -1, peer: { _ in true }))
        XCTAssertNil(stepAmong(["a"], "a", 1, peer: { _ in true }))
        XCTAssertEqual(["b", "a"], stepAmong(["a", "b"], "b", -1, peer: { _ in true }))
    }

    func testParental() {
        var s = AppSettings()
        XCTAssertFalse(parentalLocked(s, locked: true, age: 18))
        s.parentalOn = true; s.parentalPin = "x:y"; s.ageLimit = .A15
        XCTAssertTrue(parentalLocked(s, locked: true, age: nil))
        XCTAssertTrue(parentalLocked(s, locked: false, age: 15))
        XCTAssertFalse(parentalLocked(s, locked: false, age: 12))
        var e = PlaylistEdits()
        e.editCategory(.live, "c1") { $0.parentalLock = true }
        XCTAssertTrue(e.isLocked(ch("1", "A")))
        XCTAssertFalse(e.isLocked(ch("2", "B", cat: "c2")))
    }

    // MARK: storage and backup

    func testEditsRoundTripJSONAndDefaults() throws {
        var e = PlaylistEdits()
        e.nameStrip = "UK:"; e.hidden = ["1"]; e.rename("2", "  Mine "); e.rename("3", "  ")
        e.editCategory(.movie, "m1") { $0.hidden = true }
        let back = try JSONDecoder().decode(PlaylistEdits.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(e, back)
        XCTAssertEqual(["2": "Mine"], back.names)
        XCTAssertEqual(PlaylistEdits(), try JSONDecoder().decode(PlaylistEdits.self, from: Data("{}".utf8)))
        e.editCategory(.movie, "m1") { $0.hidden = false }
        XCTAssertTrue(e.categories.isEmpty) // a category back to defaults isn't stored
    }

    func testBackupExportImportRoundTrip() throws {
        var e = PlaylistEdits()
        e.nameStrip = "UK:"; e.categoryStrip = "VIP"
        e.setCategoriesHidden(.live, ["c2"], true)
        e.editCategory(.live, "c1") { $0.parentalLock = true; $0.sortBy = .AZ }
        e.setCategoryOrder(.live, ["c2", "c1"])
        let g = e.createGroup("Kids"); e.addToGroup(g, "5"); e.editGroup(g) { $0.placement = .BOTTOM; $0.sortBy = .MANUAL }
        e.channelOrder["c1"] = ["3", "1"]
        e.numbers["1"] = 101; e.locked = ["2"]; e.hidden = ["4"]; e.rename("1", "One")
        e.offsets["1"] = 60; e.logos["2"] = "https://l/2.png"; e.logos["3"] = "/var/file.png"
        e.merge("6", into: "1")
        e.mergeOn = false
        e.guideLinks["1"] = GuideLinkEdit(source: "own:0", xmltvId: "bbc1.uk"); e.guideLinks["2"] = .noGuide
        e.guideLinks["3"] = GuideLinkEdit(source: "http://h/xmltv.php?username=u&password=secret1", xmltvId: "x")
        var b = BPlaylist(name: "P", type: "XTREAM", url: "http://h", userAgent: nil, streamFormat: "TS", nameStrip: "")
        let cats: [Kind: [IMDKit.Category]] = [.live: [IMDKit.Category(remoteId: "c1", name: "A", kind: .live), IMDKit.Category(remoteId: "c2", name: "B", kind: .live)],
                                        .movie: [IMDKit.Category(remoteId: "m1", name: "M", kind: .movie)]]
        e.export(into: &b, categories: cats, favourites: [BFavourite(kind: "LIVE", remoteId: "1")], secrets: ["secret1"])
        XCTAssertEqual(3, b.categories.count)
        XCTAssertEqual(BCategory(kind: "LIVE", remoteId: "c1", hidden: false, sortOrder: 1, pinned: false, sortBy: "AZ", parentalLock: true), b.categories[1])
        XCTAssertEqual(BCategory(kind: "MOVIE", remoteId: "m1", hidden: false, sortOrder: 0, pinned: false, sortBy: "PLAYLIST", parentalLock: false), b.categories[2])
        XCTAssertEqual([BChannelEdit(channel: "1", name: "One", offsetMinutes: 60), BChannelEdit(channel: "2", logo: "https://l/2.png")], b.channelEdits)
        XCTAssertNil(b.channelEdits.first { $0.channel == "3" }) // a file logo stays on this box
        XCTAssertEqual(2, b.guideLinks.count) // the one whose address holds the login is left out
        XCTAssertEqual([BMerge(member: "6", head: "1")], b.merges)
        // Through the wire format, as an Android box would read and send it.
        let json = try encodeBackup(Backup(playlists: [b], settings: BSettings()))
        let read = try decodeBackup(json).playlists[0]
        var back = PlaylistEdits.imported(read)
        XCTAssertEqual(e.nameStrip, back.nameStrip); XCTAssertEqual(e.categoryStrip, back.categoryStrip)
        XCTAssertEqual(e.hidden, back.hidden); XCTAssertEqual(e.locked, back.locked); XCTAssertEqual(e.numbers, back.numbers)
        XCTAssertEqual(e.names, back.names); XCTAssertEqual(e.offsets, back.offsets); XCTAssertEqual(["2": "https://l/2.png"], back.logos)
        XCTAssertEqual(e.merges, back.merges); XCTAssertFalse(back.mergeOn); XCTAssertEqual(e.channelOrder, back.channelOrder)
        XCTAssertEqual(.AZ, back.sortBy(category: "c1")); XCTAssertTrue(back.category(.live, "c1").parentalLock)
        XCTAssertTrue(back.isCategoryHidden(.live, "c2"))
        XCTAssertEqual(["c2", "c1"], back.ordered(cats[.live]!, kind: .live).map(\.remoteId))
        XCTAssertEqual(["Kids"], back.groups.map(\.name)); XCTAssertEqual(.BOTTOM, back.groups[0].placement); XCTAssertEqual(["5"], back.groups[0].channels)
        XCTAssertEqual(.noGuide, back.guideLinks["2"]); XCTAssertEqual("own:0", back.guideLinks["1"]?.source)
        back.groups = []
        XCTAssertEqual(["LIVE"], read.favourites.map(\.kind))
    }

    func testOldAndroidBackupCategoriesWithoutSortBy() {
        var b = BPlaylist(name: "P", type: "M3U", url: "http://h", userAgent: nil, streamFormat: "TS", nameStrip: "")
        b.categories = [BCategory(kind: "LIVE", remoteId: "c1", hidden: false, sortOrder: 0, pinned: false),
                        BCategory(kind: "LIVE", remoteId: "c2", hidden: true, sortOrder: 1, pinned: false)]
        b.channelOrder = [BChannelOrder(category: "c1", channels: ["1"])]
        b.groups = [BGroup(name: "G", sortOrder: 0, channels: [])]
        let e = PlaylistEdits.imported(b)
        XCTAssertEqual(.MANUAL, e.sortBy(category: "c1"))
        XCTAssertEqual(.PLAYLIST, e.sortBy(category: "c2"))
        XCTAssertEqual(.MANUAL, e.groups[0].sortBy)
    }

    func testSnapshotCarriesEditsToMirrorPlan() {
        let p = Provider(id: "p1", name: "P", type: .xtream, server: "http://h", format: .ts)
        let s = ProviderSecret(login: Login(username: "u", password: "pw"))
        let snap = SyncSnapshot.make(providers: [(p, s)], settings: BSettings(), active: "p1") { _, b in b.hiddenChannels = ["9"] }
        XCTAssertEqual(["9"], snap.backup.playlists[0].hiddenChannels)
        let plan = SyncMirrorPlan.make(snap, existing: [(p, s)], active: "p1")
        XCTAssertEqual(["9"], plan.playlists["p1"]?.hiddenChannels)
    }

    func testLanguagesAndCountries() {
        XCTAssertEqual("GB", detectCountry("UK| NEWS"))
        XCTAssertEqual("English", languageOf("GB"))
        XCTAssertEqual("Spanish", languageOf("CO"))
        XCTAssertEqual("Russian", languageOf("script:Cyrl"))
        XCTAssertEqual("Turkish", languageOf("lang:Turkish"))
        XCTAssertEqual("Other", languageOf(nil))
        XCTAssertTrue(matchesLanguage(nil, "English"))
        XCTAssertFalse(matchesLanguage("FR", "English"))
        let rows = languageRows([("UK| NEWS", false), ("US: SPORTS", true), ("FR| CINEMA", true), ("NETFLIX", false)])
        XCTAssertEqual(["English", "French", "Other"], rows.map(\.language))
        XCTAssertEqual(["United Kingdom", "United States"], rows[0].countries.map(\.label))
        XCTAssertEqual([true, false], rows[0].countries.map(\.shown))
        XCTAssertEqual([false], rows[1].countries.map(\.shown))
    }
}
