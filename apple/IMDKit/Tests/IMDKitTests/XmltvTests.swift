import XCTest
@testable import IMDKit

final class XmltvTests: XCTestCase {
    func run(_ xml: String) throws -> (Int, [XChannel], [XProgramme]) {
        var ch: [XChannel] = [], pr: [XProgramme] = []
        let s = try XmltvParser.parse(Data(xml.utf8), onChannel: { ch.append($0) }, onProgramme: { pr.append($0) })
        return (s, ch, pr)
    }

    func testParsesChannelsAndProgrammes() throws {
        var ch: [XChannel] = [], pr: [XProgramme] = []
        let skipped = try XmltvParser.parse(fixture("xmltv/guide.xml"), onChannel: { ch.append($0) }, onProgramme: { pr.append($0) })
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(ch, [XChannel(id: "bbc1.uk", displayNames: ["BBC One", "BBC One HD"], icon: "http://i/bbc1.png"),
                            XChannel(id: "itv1.uk", displayNames: ["ITV 1"], icon: nil)])
        XCTAssertEqual(pr.map(\.title), ["News at Six", "Regional News", "Quiz"])
        XCTAssertEqual(pr[0].channelId, "bbc1.uk")
        XCTAssertEqual(pr[0].start, ms("2026-11-08T18:00:00Z")); XCTAssertEqual(pr[0].stop, ms("2026-11-08T18:30:00Z"))
        XCTAssertEqual(pr[0].desc, "The latest & greatest news.")
        XCTAssertEqual(pr[0].episodeNum, "S1E5"); XCTAssertEqual(pr[0].icon, "http://i/news.png")
        XCTAssertNil(pr[1].desc)
        XCTAssertEqual(pr[2].start, ms("2026-11-08T18:00:00Z")); XCTAssertEqual(pr[2].desc, "Questions.")
    }

    func testChunkedFeedMatchesWhole() throws {
        let data = fixture("xmltv/guide.xml")
        var whole: [XProgramme] = [], parts: [XProgramme] = []
        try XmltvParser.parse(data, onProgramme: { whole.append($0) })
        let p = XmltvParser(onChannel: { _ in }, onProgramme: { parts.append($0) })
        var i = 0
        while i < data.count { p.feed(data.subdata(in: i..<min(i + 7, data.count))); i += 7 }
        try p.finish()
        XCTAssertEqual(whole, parts)
    }

    func testRatingBecomesAnAge() throws {
        let (_, _, pr) = try run("""
        <tv><programme start="20261108180000 +0000" stop="20261108190000 +0000" channel="c"><title>Film</title>
        <rating system="BBFC"><value>15</value><icon src="x"/></rating></programme>
        <programme start="20261108190000 +0000" stop="20261108200000 +0000" channel="c"><title>News</title></programme></tv>
        """)
        XCTAssertEqual(pr.map(\.ageRating), [15, nil])
        XCTAssertNil(pr[0].icon) // the rating's icon isn't the programme's
    }

    func testSubTitleStandsInForAMissingDesc() throws {
        let (_, _, pr) = try run("""
        <tv><programme start="20261124170000 +0000" stop="20261124200000 +0000" channel="T"><title>Live UEFA Champions League</title>
        <sub-title>Galatasaray v Aston Villa (Kick-off 5.45pm)</sub-title></programme>
        <programme start="20261124200000 +0000" stop="20261124210000 +0000" channel="c"><title>Quiz</title><sub-title>Round 1</sub-title><desc>Questions.</desc></programme></tv>
        """)
        XCTAssertEqual(pr.map(\.desc), ["Galatasaray v Aston Villa (Kick-off 5.45pm)", "Questions."])
    }

    func testTimeOffsets() {
        XCTAssertEqual(XmltvTime.parse("20261025013000 +0100"), ms("2026-10-25T00:30:00Z"))
        XCTAssertEqual(XmltvTime.parse("20261025013000 +0000"), ms("2026-10-25T01:30:00Z"))
        XCTAssertEqual(XmltvTime.parse("20261025013000"), ms("2026-10-25T01:30:00Z"))
        XCTAssertEqual(XmltvTime.parse("20261025013000 -0430"), ms("2026-10-25T06:00:00Z"))
        XCTAssertNil(XmltvTime.parse("garbage"))
        XCTAssertNil(XmltvTime.parse("20261345013000"))
    }

    func testToleratesBareAmpersandAndHtmlEntities() throws {
        let (s, ch, pr) = try run("""
        <tv>
          <channel id="a"><display-name>M&S TV</display-name></channel>
          <programme start="20261108180000 +0000" stop="20261108183000 +0000" channel="a"><title>Tom & Jerry</title><desc>Cat&nbsp;and mouse</desc></programme>
        </tv>
        """)
        XCTAssertEqual(s, 0)
        XCTAssertEqual(ch[0].displayNames, ["M&S TV"])
        XCTAssertEqual(pr[0].title, "Tom & Jerry")
        XCTAssertTrue(pr[0].desc!.hasPrefix("Cat"))
    }

    func testTruncatedBeforeRootEndThrows() {
        XCTAssertThrowsError(try run("<tv><programme start=\"20261108180000 +0000\" stop=\"20261108183000 +0000\" channel=\"a\"><title>T</title></programme>"))
    }

    func testSkipsBadProgramme() throws {
        let (s, _, pr) = try run("""
        <tv>
          <programme start="garbage" stop="20261108183000 +0000" channel="a"><title>Bad</title></programme>
          <programme start="20261108180000 +0000" stop="20261108183000 +0000" channel="a"><title>Good</title></programme>
        </tv>
        """)
        XCTAssertEqual(s, 1); XCTAssertEqual(pr.map(\.title), ["Good"])
    }

    func testTitleLineBreaksBecomeSpaces() throws {
        let (_, _, pr) = try run("<tv><programme start=\"20261108180000 +0000\" stop=\"20261108183000 +0000\" channel=\"a\"><title>Line One:\n   The Second  Line\r\n</title></programme></tv>")
        XCTAssertEqual(pr[0].title, "Line One: The Second Line")
    }
}
