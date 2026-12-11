import XCTest
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11, Player P1/P2/P6/P7): the pure decisions behind the one-step
/// bookmark, the whole-book rail tip's donation cap, the empty Up Next sheet's series action,
/// and the Speed tool's long-press menu and AX3+ readout.
@MainActor
final class Batch505PlayerTests: XCTestCase {

    // MARK: P1 — save at once, then edit

    private func bookmark(_ time: Double, _ title: String = "t") -> AudioBookmark {
        AudioBookmark(libraryItemId: "item1", title: title, time: time, createdAt: nil)
    }

    func testFindsTheJustSavedBookmarkByTime() {
        let list = [bookmark(10), bookmark(764.3, "new"), bookmark(900)]
        XCTAssertEqual(BookmarksSheet.bookmark(near: 764.0, in: list)?.title, "new")
    }

    func testPicksTheNearestWhenTwoAreClose() {
        let list = [bookmark(100.4, "far"), bookmark(100.1, "near")]
        XCTAssertEqual(BookmarksSheet.bookmark(near: 100.0, in: list)?.title, "near")
    }

    func testNoMatchBeyondHalfASecondMeansNoAddTitleAction() {
        XCTAssertNil(BookmarksSheet.bookmark(near: 50, in: [bookmark(51)]))
        XCTAssertNil(BookmarksSheet.bookmark(near: 50, in: []))
    }

    func testSyncedSaveSaysBookmarkedWithTheMoment() {
        let chapter = Chapter(id: 1, start: 600, end: 1200, title: "Chapter 3")
        XCTAssertEqual(BookmarksSheet.addedMessage(result: .synced, time: 764, chapter: chapter),
                       "Bookmarked \(BookmarksSheet.momentLabel(time: 764, chapter: chapter))")
        XCTAssertEqual(BookmarksSheet.addedMessage(result: .synced, time: 764, chapter: nil),
                       "Bookmarked \((764.0).formattedTime)")
    }

    func testQueuedSaveSaysItWillSync() {
        XCTAssertEqual(BookmarksSheet.addedMessage(result: .queued, time: 764, chapter: nil),
                       "Bookmark saved — will sync when you\u{2019}re back online")
    }

    // MARK: P2 — whole-book rail tip donation

    func testFirstChapterScrubIsCounted() {
        XCTAssertTrue(PlayerProgressSection.shouldDonateChapterScrub(count: 0, railScrubbed: false))
    }

    func testStopsCountingOnceTheRuleIsMet() {
        XCTAssertFalse(PlayerProgressSection.shouldDonateChapterScrub(count: 1, railScrubbed: false))
        XCTAssertFalse(PlayerProgressSection.shouldDonateChapterScrub(count: 7, railScrubbed: false))
    }

    func testStopsCountingOnceTheRailHasBeenUsed() {
        XCTAssertFalse(PlayerProgressSection.shouldDonateChapterScrub(count: 0, railScrubbed: true))
    }

    // MARK: P6 — Queue Next in Series on the empty queue

    func testOffersQueueNextForABookInASeries() {
        XCTAssertTrue(QueueSheet.offersQueueNextInSeries(seriesName: "The Expanse", isPodcast: false))
    }

    func testNoOfferWithoutASeries() {
        XCTAssertFalse(QueueSheet.offersQueueNextInSeries(seriesName: nil, isPodcast: false))
        XCTAssertFalse(QueueSheet.offersQueueNextInSeries(seriesName: "  ", isPodcast: false))
    }

    func testNoOfferForAPodcast() {
        XCTAssertFalse(QueueSheet.offersQueueNextInSeries(seriesName: "Show", isPodcast: true))
    }

    // MARK: P7 — Speed menu and AX3+ readout

    func testSpeedMenuOffersTheSheetsPresets() {
        XCTAssertEqual(SpeedSheet.presets, [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0])
    }

    func testExactlyOnePresetIsCheckedForAPresetRate() {
        XCTAssertEqual(SpeedSheet.presets.filter { SpeedSheet.isSelectedPreset($0, rate: 1.5) }, [1.5])
    }

    func testNoPresetIsCheckedForAFineAdjustedRate() {
        XCTAssertTrue(SpeedSheet.presets.filter { SpeedSheet.isSelectedPreset($0, rate: 1.35) }.isEmpty)
    }

    func testSpeedKeepsItsReadoutAtAccessibilitySizes() {
        XCTAssertTrue(PlayerView.toolbarShowsLabel(usesAccessibilityLayout: true, keepsLabelInAccessibilityLayout: true))
    }

    func testOtherColumnsStillDropTheirWordsAtAccessibilitySizes() {
        XCTAssertFalse(PlayerView.toolbarShowsLabel(usesAccessibilityLayout: true, keepsLabelInAccessibilityLayout: false))
        XCTAssertTrue(PlayerView.toolbarShowsLabel(usesAccessibilityLayout: false, keepsLabelInAccessibilityLayout: false))
    }
}
