import XCTest
@testable import ShelfHead

/// Batch 504: the player's Explore the Story slot for a book with no transcript, and putting
/// the book a queue tap replaced back at the head of Up Next.
@MainActor
final class ExploreStoryAndQueueRequeueTests: XCTestCase {

    // MARK: Explore the Story slot

    // Batch 507: no `transcriptsEnabled` argument any more; the slot is offered with
    // Transcripts off too, and the sheet turns it on (see the Transcribe action tests below).
    private func row(isPodcast: Bool = false, state: TranscriptionCenter.ItemState = .notStarted,
                     canTranscribe: Bool = true,
                     downloaded: Bool = true) -> PlayerView.ExploreStoryMenuRow {
        PlayerView.exploreStoryMenuRow(isPodcast: isPodcast, state: state, canTranscribe: canTranscribe,
                                       isDownloaded: downloaded)
    }

    func testTranscriptTextShowsTheToolsAsBefore() {
        XCTAssertEqual(row(state: .complete), .tools)
        XCTAssertEqual(row(state: .paused(fraction: 0.3)), .tools)
        XCTAssertEqual(row(state: .running(fraction: 0.4)), .tools)
        // Unchanged rule: existing text shows the tools even if the book was since deleted.
        XCTAssertEqual(row(state: .complete, downloaded: false), .tools)
    }

    func testDownloadedBookWithNoTranscriptGetsTheOffer() {
        XCTAssertEqual(row(state: .notStarted), .offer)
        XCTAssertEqual(row(state: .failed(message: "x")), .offer)
    }

    /// Batch 507: was "needs every Book Detail condition", which included Transcripts being on.
    /// Transcripts now defaults to off, so the offer no longer depends on it.
    func testOfferNeedsDeviceSupportADownloadAndABook() {
        XCTAssertEqual(row(canTranscribe: false), .hidden)
        XCTAssertEqual(row(downloaded: false), .hidden)
        XCTAssertEqual(row(isPodcast: true), .hidden)
        XCTAssertEqual(row(isPodcast: true, state: .complete), .hidden)
    }

    func testQueuedOrJustStartedShowsProgressNotTheOffer() {
        XCTAssertEqual(row(state: .queued), .transcribing(percent: nil))
        XCTAssertEqual(row(state: .running(fraction: 0)), .transcribing(percent: 0))
        // Still gated: a job for a book that is no longer downloaded shows nothing here.
        XCTAssertEqual(row(state: .queued, downloaded: false), .hidden)
    }

    // MARK: Explore the Story sheet's Transcribe action (Batch 507)

    func testTranscriptsOnTranscribesAsBefore() {
        XCTAssertEqual(ExploreStorySheet.transcribeAction(transcriptsEnabled: true, canTranscribe: true), .transcribe)
    }

    func testTranscriptsOffTurnsThemOnThenTranscribes() {
        XCTAssertEqual(ExploreStorySheet.transcribeAction(transcriptsEnabled: false, canTranscribe: true),
                       .turnOnAndTranscribe)
    }

    /// `transcribeNow` does nothing on a device that can't transcribe, so the button must not
    /// change the setting there either.
    func testNoDeviceSupportChangesNothing() {
        XCTAssertEqual(ExploreStorySheet.transcribeAction(transcriptsEnabled: false, canTranscribe: false), .unavailable)
        XCTAssertEqual(ExploreStorySheet.transcribeAction(transcriptsEnabled: true, canTranscribe: false), .unavailable)
    }

    // MARK: Re-queue after a queue tap

    private func requeue(previous: String? = "a", podcast: Bool = false, episode: String? = nil,
                         finished: Bool = false, tapped: String = "b", started: Bool = true,
                         queued: [String] = ["c"]) -> Bool {
        PlayerViewModel.shouldRequeueReplaced(previousItemId: previous, previousIsPodcast: podcast,
                                              previousEpisodeId: episode, previousFinished: finished,
                                              tappedEntryId: tapped, tappedStarted: started,
                                              queuedIds: queued)
    }

    func testUnfinishedBookReplacedByAQueueTapGoesBack() {
        XCTAssertTrue(requeue())
        XCTAssertTrue(requeue(queued: []))
    }

    func testNothingLoadedOrStartFailedRequeuesNothing() {
        XCTAssertFalse(requeue(previous: nil))
        XCTAssertFalse(requeue(started: false))
    }

    func testFinishedBookIsNotRequeued() {
        XCTAssertFalse(requeue(finished: true))
    }

    func testAlreadyQueuedIsNotDuplicated() {
        XCTAssertFalse(requeue(queued: ["c", "a"]))
        XCTAssertFalse(requeue(podcast: true, episode: "e1", tapped: "b",
                               queued: [UpNextEntry.makeId(itemId: "a", episodeId: "e1")]))
    }

    func testSameEntryIsNotARequeue() {
        XCTAssertFalse(requeue(previous: "a", tapped: "a"))
    }

    func testEpisodesRequeueByEntryId() {
        // Another episode of the same show replaced it: the first episode goes back.
        XCTAssertTrue(requeue(previous: "pod", podcast: true, episode: "e1",
                              tapped: UpNextEntry.makeId(itemId: "pod", episodeId: "e2")))
        XCTAssertFalse(requeue(previous: "pod", podcast: true, episode: "e1",
                               tapped: UpNextEntry.makeId(itemId: "pod", episodeId: "e1")))
        // A different episode of the same show is queued: not a duplicate of this one.
        XCTAssertTrue(requeue(previous: "pod", podcast: true, episode: "e1", tapped: "b",
                              queued: [UpNextEntry.makeId(itemId: "pod", episodeId: "e3")]))
    }

    /// A podcast restored after a relaunch has no known episode, so it can't be queued exactly.
    func testUnknownLoadedEpisodeIsNotRequeued() {
        XCTAssertFalse(requeue(previous: "pod", podcast: true, episode: nil))
    }

    func testRequeueCopy() {
        XCTAssertEqual(PlayerViewModel.requeueUndoMessage(previousTitle: "Dune"),
                       "Playing instead of Dune, now first in Up Next")
    }
}
