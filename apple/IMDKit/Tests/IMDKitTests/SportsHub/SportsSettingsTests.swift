import XCTest
@testable import IMDKit

/// The 1.1.0 SportsHub settings: Spoiler-free and Game reminders sync by Android's names; a sport added since the sports
/// were saved starts switched on (SettingsRepository's sports_known).
final class SportsSettingsTests: XCTestCase {
    func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }

    func testSportsAddedSinceTheyWereSavedStartOn() throws {
        // Saved by the 0.9.1 port: no sportsKnown, hockey switched off.
        let old = try decode(#"{"sports":["soccer","football","basketball","rugby","cricket","racing","golf","mma"]}"#)
        XCTAssertFalse(old.sports.contains("hockey"))
        XCTAssertTrue(old.sports.isSuperset(of: ["tennis", "darts", "lacrosse", "baseball"]))
        // Saved since: what's off stays off.
        let again = try decode(String(data: try JSONEncoder().encode({ var s = old; s.sports.remove("darts"); return s }()), encoding: .utf8)!)
        XCTAssertFalse(again.sports.contains("darts")); XCTAssertFalse(again.sports.contains("hockey"))
        // Never set: every sport (empty).
        XCTAssertTrue(try decode("{}").sports.isEmpty)
    }

    func testSpoilerFreeAndRemindersSyncByAndroidNames() throws {
        var s = AppSettings(); s.spoilerFree = true; s.sportsReminders = true
        let json = String(data: try JSONEncoder().encode(BSettings.of(s)), encoding: .utf8)!
        XCTAssertTrue(json.contains(#""spoilerFree":true"#) && json.contains(#""sportsReminders":true"#), json)
        let back = BSettings.of(s).toAppSettings()
        XCTAssertTrue(back.spoilerFree && back.sportsReminders)
        XCTAssertFalse(BSettings().toAppSettings().spoilerFree)
    }
}
