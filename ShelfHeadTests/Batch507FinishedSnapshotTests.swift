import XCTest
@testable import ShelfHead

// =============================================================================
// ShelfHead • Batch507FinishedSnapshotTests
// =============================================================================
//
// Batch 507 (W6 follow-up from Batch 505): once the loaded book is finished
// (naturally, or by Mark as Finished from the Watch, CarPlay, Siri or Library),
// `AudioPlayerService` clears the App Group snapshot, and later snapshot writes
// (`updateNowPlaying()`, an end-of-book sleep timer's `publishControlState()`)
// used to write it straight back. Only the two pure decisions are pinned here;
// the writes themselves go to the App Group and need a device.
final class Batch507FinishedSnapshotTests: XCTestCase {

    // MARK: shouldWriteSharedSnapshot

    func testWritesWhenNothingWasFinished() {
        XCTAssertTrue(AudioPlayerService.shouldWriteSharedSnapshot(currentItemId: "a", finishedItemId: nil))
        XCTAssertTrue(AudioPlayerService.shouldWriteSharedSnapshot(currentItemId: nil, finishedItemId: nil))
    }

    /// The bug: the finished book is still loaded, so its snapshot must stay cleared.
    func testDoesNotRewriteTheFinishedBook() {
        XCTAssertFalse(AudioPlayerService.shouldWriteSharedSnapshot(currentItemId: "a", finishedItemId: "a"))
    }

    /// A different book loaded since (Up Next advance) is written even if the hold was not
    /// cleared yet.
    func testWritesAnotherBook() {
        XCTAssertTrue(AudioPlayerService.shouldWriteSharedSnapshot(currentItemId: "b", finishedItemId: "a"))
    }

    // MARK: keepsFinishedSnapshotHold(afterSeekTo:duration:)

    func testSeekBackIntoTheBookLiftsTheHold() {
        // Library's Undo of Mark Finished seeks the loaded player back to the old position.
        XCTAssertFalse(AudioPlayerService.keepsFinishedSnapshotHold(afterSeekTo: 1_200, duration: 36_000))
        XCTAssertFalse(AudioPlayerService.keepsFinishedSnapshotHold(afterSeekTo: 0, duration: 36_000))
    }

    func testSkipForwardThatStaysAtTheEndKeepsTheHold() {
        XCTAssertTrue(AudioPlayerService.keepsFinishedSnapshotHold(afterSeekTo: 36_000, duration: 36_000))
        XCTAssertTrue(AudioPlayerService.keepsFinishedSnapshotHold(afterSeekTo: 35_990, duration: 36_000))
    }

    /// Unknown duration (offline manifest, podcast without one): no way to call it "at the end",
    /// so a seek lifts the hold rather than hiding a book the listener moved within.
    func testUnknownDurationLiftsTheHold() {
        XCTAssertFalse(AudioPlayerService.keepsFinishedSnapshotHold(afterSeekTo: 100, duration: 0))
    }
}
