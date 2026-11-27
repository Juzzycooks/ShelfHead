import XCTest
@testable import ShelfHead_Watch

/// Batch 499 (REVIEW 2026-11-11 F28): Keep Current Book's decisions and the inbox for
/// "Download to Apple Watch" requests from the iPhone.
final class Batch499WatchKeepAndRequestTests: XCTestCase {

    private func book(_ id: String, podcast: Bool = false, finished: Bool = false) -> WatchKeepCurrentBook.Candidate {
        .init(id: id, title: id, author: "A", isPodcast: podcast, isFinished: finished, sizeBytes: nil)
    }

    func testRunsOnlyWhenEnabledSignedInChargingOnWiFi() {
        XCTAssertTrue(WatchKeepCurrentBook.conditionsMet(enabled: true, hasSession: true, isCharging: true, onWiFi: true))
        XCTAssertFalse(WatchKeepCurrentBook.conditionsMet(enabled: false, hasSession: true, isCharging: true, onWiFi: true))
        XCTAssertFalse(WatchKeepCurrentBook.conditionsMet(enabled: true, hasSession: false, isCharging: true, onWiFi: true))
        XCTAssertFalse(WatchKeepCurrentBook.conditionsMet(enabled: true, hasSession: true, isCharging: false, onWiFi: true))
        XCTAssertFalse(WatchKeepCurrentBook.conditionsMet(enabled: true, hasSession: true, isCharging: true, onWiFi: false))
    }

    func testPicksTheFirstUnfinishedBook() {
        let pick = WatchKeepCurrentBook.chooseBook(
            candidates: [book("pod", podcast: true), book("done", finished: true), book("top"), book("next")],
            state: { _ in nil }, lastAttemptedId: nil)
        XCTAssertEqual(pick?.id, "top")
    }

    func testDoesNothingWhenTheTopBookIsHereOrOnItsWay() {
        for s in [WatchLocalDownloadState.downloaded, .queued, .downloading(progress: 0.2)] {
            XCTAssertNil(WatchKeepCurrentBook.chooseBook(candidates: [book("top"), book("next")],
                                                         state: { _ in s }, lastAttemptedId: nil))
        }
    }

    func testDoesNotRetryTheSameBookAutomatically() {
        XCTAssertNil(WatchKeepCurrentBook.chooseBook(candidates: [book("top")], state: { _ in .failed("x") }, lastAttemptedId: "top"))
        XCTAssertEqual(WatchKeepCurrentBook.chooseBook(candidates: [book("top")], state: { _ in .failed("x") }, lastAttemptedId: "old")?.id, "top")
    }

    func testNothingToKeepWithNoBookInProgress() {
        XCTAssertNil(WatchKeepCurrentBook.chooseBook(candidates: [], state: { _ in nil }, lastAttemptedId: nil))
    }

    func testInboxKeepsTheLatestRequestPerBookAndDropsExpiredOnes() {
        let now: Int64 = 10_000_000
        let old = WatchDownloadRequest(itemId: "a", title: "A", author: "", requestedAt: now - WatchDownloadRequest.maxAge - 10)
        let first = WatchDownloadRequest(itemId: "b", title: "B1", author: "", requestedAt: now - 100)
        let second = WatchDownloadRequest(itemId: "b", title: "B2", author: "", requestedAt: now - 50)
        let result = WatchDownloadRequestInbox.pruned([old, first, second], now: now)
        XCTAssertEqual(result.map(\.itemId), ["b"])
        XCTAssertEqual(result.first?.title, "B2")
    }
}
