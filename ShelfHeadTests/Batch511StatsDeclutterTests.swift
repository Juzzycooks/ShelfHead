import XCTest
@testable import ShelfHead

/// Batch 511 (Stats declutter): which rows Stats' "More" shows, when its header shows, how the
/// finished-book count is read, and the Finished Books page's remembered segment.
final class Batch511StatsDeclutterTests: XCTestCase {

    // MARK: - More rows

    func testMixtapesAndTheSeparateWallAndPassportRowsAreGone() {
        // Everything available: All Bookmarks, the one Finished Books row, the export. No Mixtapes.
        XCTAssertEqual(StatsMoreRow.rows(finishedBooks: 3, canExportHistory: true),
                       [.allBookmarks, .finishedBooks, .exportHistory])
    }

    func testFinishedBooksHidesWhenNoBookIsFinished() {
        XCTAssertEqual(StatsMoreRow.rows(finishedBooks: 0, canExportHistory: true), [.allBookmarks, .exportHistory])
        XCTAssertEqual(StatsMoreRow.rows(finishedBooks: 0, canExportHistory: false), [.allBookmarks])
    }

    func testFinishedBooksShowsWhenTheCountIsUnknown() {
        // Offline with nothing loaded: the page has its own cached, empty and failed states.
        XCTAssertEqual(StatsMoreRow.rows(finishedBooks: nil, canExportHistory: false), [.allBookmarks, .finishedBooks])
    }

    func testAllBookmarksAlwaysShows() {
        for finished in [nil, 0, 1] as [Int?] {
            for export in [false, true] {
                XCTAssertEqual(StatsMoreRow.rows(finishedBooks: finished, canExportHistory: export).first, .allBookmarks)
            }
        }
    }

    func testHeaderOnlyOverMoreThanOneRow() {
        XCTAssertFalse(StatsMoreRow.showsHeader(for: []))
        XCTAssertFalse(StatsMoreRow.showsHeader(for: [.allBookmarks]))
        XCTAssertTrue(StatsMoreRow.showsHeader(for: [.allBookmarks, .finishedBooks]))
        XCTAssertTrue(StatsMoreRow.showsHeader(for: [.allBookmarks, .exportHistory]))
    }

    // MARK: - Finished count

    func testAnySourceThatSawAFinishedBookWins() {
        XCTAssertEqual(StatsMoreRow.finishedBooksSignal(phase: .content, figureCount: 0, catalogCount: 4), 4)
        XCTAssertEqual(StatsMoreRow.finishedBooksSignal(phase: .failed, figureCount: 2, catalogCount: 0), 2)
        XCTAssertEqual(StatsMoreRow.finishedBooksSignal(phase: .failedWithCache, figureCount: 5, catalogCount: 3), 5)
    }

    func testZeroIsTrustedOnlyOnceStatsLoaded() {
        XCTAssertEqual(StatsMoreRow.finishedBooksSignal(phase: .content, figureCount: 0, catalogCount: 0), 0)
        XCTAssertEqual(StatsMoreRow.finishedBooksSignal(phase: .failedWithCache, figureCount: 0, catalogCount: 0), 0)
        XCTAssertNil(StatsMoreRow.finishedBooksSignal(phase: .failed, figureCount: 0, catalogCount: 0))
        XCTAssertNil(StatsMoreRow.finishedBooksSignal(phase: .skeleton, figureCount: 0, catalogCount: 0))
    }

    func testFailedPhaseStillReachesFinishedBooksAndBookmarks() {
        // The failed phase keeps More (Batch 495), and More keeps both links when nothing is known.
        XCTAssertTrue(StatsScreenSection.sections(for: .failed).contains(.more))
        let finished = StatsMoreRow.finishedBooksSignal(phase: .failed, figureCount: 0, catalogCount: 0)
        let rows = StatsMoreRow.rows(finishedBooks: finished, canExportHistory: false)
        XCTAssertEqual(rows, [.allBookmarks, .finishedBooks])
        XCTAssertTrue(StatsMoreRow.showsHeader(for: rows))
    }

    // MARK: - Finished Books page

    func testSegmentRestoresTheSavedChoiceAndDefaultsToTheWall() {
        XCTAssertEqual(FinishedBooksPage.restored(nil), .wall)
        XCTAssertEqual(FinishedBooksPage.restored(""), .wall)
        XCTAssertEqual(FinishedBooksPage.restored("something-else"), .wall)
        XCTAssertEqual(FinishedBooksPage.restored(FinishedBooksPage.wall.rawValue), .wall)
        XCTAssertEqual(FinishedBooksPage.restored(FinishedBooksPage.passport.rawValue), .passport)
    }

    func testSegmentsAreWallThenPassport() {
        XCTAssertEqual(FinishedBooksPage.allCases, [.wall, .passport])
    }
}
