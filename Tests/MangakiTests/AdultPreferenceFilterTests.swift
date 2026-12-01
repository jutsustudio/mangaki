import XCTest
@testable import Mangaki

/// With 18+ hidden the source request must carry EXPLICIT in
/// `rating.exclude`; that is the only way extensions learn the setting.
final class AdultPreferenceFilterTests: XCTestCase {
    func testHiddenAdultExcludesExplicit() {
        var filter = MangaFilter.default
        filter.rating.include = ["EXPLICIT", "GENERAL"]
        let sent = filter.applyingAdultPreference(showAdult: false)
        XCTAssertEqual(sent.rating.exclude, ["EXPLICIT"])
        XCTAssertEqual(sent.rating.include, ["GENERAL"])
    }

    func testShownAdultLeavesFilterUntouched() {
        var filter = MangaFilter.default
        filter.rating.include = ["EXPLICIT"]
        XCTAssertEqual(filter.applyingAdultPreference(showAdult: true), filter)
    }
}
