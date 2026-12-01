import XCTest
@testable import Mangaki

final class ChapterLabelTests: XCTestCase {
    func testTitleThatAlreadyCarriesTheNumberIsLeftAlone() {
        for title in ["Глава 12", "12. Начало", "Ch.12", "Том 2 Глава 12: Финал"] {
            XCTAssertEqual(ChapterLabel.text(title: title, number: 12, numbered: true), title, title)
        }
        XCTAssertEqual(ChapterLabel.text(title: "Глава 12,5", number: 12.5, numbered: true), "Глава 12,5")
    }

    func testBareTitleGetsTheNumber() {
        let label = ChapterLabel.text(title: "Жареное яйцо", number: 12, numbered: true)
        XCTAssertNotEqual(label, "Жареное яйцо")
        XCTAssertTrue(label.contains("12"), label)
        XCTAssertTrue(label.hasSuffix("Жареное яйцо"), label)
    }

    func testANumberInsideAnotherNumberDoesNotCount() {
        XCTAssertFalse(ChapterLabel.mentions(12, in: "112 дней"))
        XCTAssertFalse(ChapterLabel.mentions(2, in: "Глава 1.2"))
        XCTAssertFalse(ChapterLabel.mentions(1, in: "Финал"))
    }

    func testSettingOffKeepsSourceTitles() {
        XCTAssertEqual(ChapterLabel.text(title: "Жареное яйцо", number: 12, numbered: false), "Жареное яйцо")
    }
}
