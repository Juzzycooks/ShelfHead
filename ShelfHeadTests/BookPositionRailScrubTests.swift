import XCTest
@testable import ShelfHead

// Batch 499 (REVIEW 2026-11-11 F23): the pure parts of the whole-book rail scrub.
final class BookPositionRailScrubTests: XCTestCase {
    func testFractionClampsAndHandlesZeroWidth() {
        XCTAssertEqual(BookPositionRail.fraction(x: 50, width: 200), 0.25, accuracy: 1e-9)
        XCTAssertEqual(BookPositionRail.fraction(x: -10, width: 200), 0)
        XCTAssertEqual(BookPositionRail.fraction(x: 500, width: 200), 1)
        XCTAssertEqual(BookPositionRail.fraction(x: 5, width: 0), 0)
    }

    func testAccessibilityStep() {
        XCTAssertEqual(BookPositionRail.accessibilityStep(duration: 43_200), 300 / 43_200, accuracy: 1e-9)
        XCTAssertEqual(BookPositionRail.accessibilityStep(duration: 600), 0.05, accuracy: 1e-9)   // capped at 5%
        XCTAssertEqual(BookPositionRail.accessibilityStep(duration: 0), 0.05, accuracy: 1e-9)
    }

    func testChapterBoundaryCrossing() {
        let chapters = [Chapter(id: 0, start: 0, end: 100, title: "A"), Chapter(id: 1, start: 100, end: 200, title: "B")]
        XCTAssertTrue(BookPositionRail.crossesChapterBoundary(from: 0.25, to: 0.75, chapters: chapters, duration: 200))
        XCTAssertFalse(BookPositionRail.crossesChapterBoundary(from: 0.1, to: 0.4, chapters: chapters, duration: 200))
        XCTAssertFalse(BookPositionRail.crossesChapterBoundary(from: 0.1, to: 0.9, chapters: chapters, duration: 0))
    }
}
