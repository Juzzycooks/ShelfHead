import XCTest
@testable import ShelfHead

/// Batch 509: pins Play in Order's queue rule. The rest of the list goes to the head of Up Next
/// in list order, ahead of what was already queued, instead of being appended after it.
final class QueueRunAtHeadTests: XCTestCase {
    private func order(_ run: [String], existing: [String] = [], started: String? = nil) -> [String] {
        PlayerViewModel.queueWithRunAtHead(runIds: run, existingIds: existing, startedId: started)
    }

    func testRunGoesAheadOfTheExistingQueue() {
        XCTAssertEqual(order(["b", "c"], existing: ["x", "y"], started: "a"), ["b", "c", "x", "y"])
    }

    func testEmptyQueueIsJustTheRun() {
        XCTAssertEqual(order(["b", "c", "d"], started: "a"), ["b", "c", "d"])
    }

    func testAlreadyQueuedRunBookMovesUpToItsPlaceInTheRun() {
        // "c" was queued behind "x"; it moves into the run rather than appearing twice.
        XCTAssertEqual(order(["b", "c", "d"], existing: ["x", "c", "y"], started: "a"),
                       ["b", "c", "d", "x", "y"])
    }

    func testStartedBookLeavesTheQueue() {
        XCTAssertEqual(order(["b"], existing: ["x", "a", "y"], started: "a"), ["b", "x", "y"])
        // Nothing left to queue: only the started book comes out.
        XCTAssertEqual(order([], existing: ["a", "x"], started: "a"), ["x"])
        XCTAssertEqual(order([], existing: ["x"], started: "a"), ["x"])
    }

    func testStartedBookIsNeverQueuedAgainFromTheRun() {
        XCTAssertEqual(order(["a", "b"], existing: [], started: "a"), ["b"])
    }

    func testRepeatsInTheRunAreDropped() {
        XCTAssertEqual(order(["b", "c", "b"], existing: ["c"]), ["b", "c"])
    }

    func testRunOrderIsKept() {
        XCTAssertEqual(order(["d", "b", "c"], existing: ["b"]), ["d", "b", "c"])
    }

    func testEpisodeEntriesKeepTheirPlaceAfterTheRun() {
        let episode = UpNextEntry.makeId(itemId: "show", episodeId: "ep1")
        XCTAssertEqual(order(["b", "c"], existing: ["x", episode, "c"], started: "a"),
                       ["b", "c", "x", episode])
        // A book run never matches an episode of a show with the same item id.
        XCTAssertEqual(order(["show"], existing: [episode]), ["show", episode])
    }

    func testMessage() {
        XCTAssertNil(PlayerViewModel.queueRunAtHeadMessage(count: 0))
        XCTAssertEqual(PlayerViewModel.queueRunAtHeadMessage(count: 1), "Playing next")
        XCTAssertEqual(PlayerViewModel.queueRunAtHeadMessage(count: 4), "4 books playing next")
    }
}
