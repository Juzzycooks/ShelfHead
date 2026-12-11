import XCTest
@testable import ShelfHead

// =============================================================================
// ShelfHead • BookmarkSyncFlushPlanTests
// =============================================================================
//
// Batch 509: pins the pure pieces behind the bookmark-sync fix.
//
// Before it, a live bookmark write that the server refused for good (404/403) was queued
// like an offline one, the screen said "will sync", and the next flush dropped it with
// only a log line. Now the policy is per operation (`failureAction(for:statusCode:)`), a
// live write is resolved by `liveResolution(...)`, the flush loop's bookkeeping is
// `FlushPlan`, and the one message per flush is `rejectionMessage(for:)`.
//
// The flush and `perform` themselves need a live `AudiobookshelfAPI`, `NetworkMonitor`
// and `AuthStore`; same line `BookmarkSyncErrorClassificationTests` draws.
final class BookmarkSyncFlushPlanTests: XCTestCase {

    private typealias Service = BookmarkSyncService
    private typealias Op = PendingBookmarkQueue.Operation

    // MARK: - failureAction(for:statusCode:)

    /// A delete of something already gone is done: nothing to tell the user.
    func testDeleteOfSomethingGoneIsDroppedSilently() {
        XCTAssertEqual(Service.failureAction(for: .delete, statusCode: 404), .dropSilently)
        XCTAssertEqual(Service.failureAction(for: .delete, statusCode: 410), .dropSilently)
    }

    /// A create or edit against a book or bookmark that is gone can never succeed.
    func testCreateOrEditOfSomethingGoneIsDroppedAndTold() {
        for op in [Op.create, .update] {
            XCTAssertEqual(Service.failureAction(for: op, statusCode: 404), .dropAndTell, "\(op)")
            XCTAssertEqual(Service.failureAction(for: op, statusCode: 410), .dropAndTell, "\(op)")
        }
    }

    /// Lost permission or a rejected request: dropped and told, whatever the operation
    /// (a refused delete means the bookmark is still there, which the user should know).
    func testForbiddenAndRejectedAreDroppedAndTold() {
        for op in [Op.create, .update, .delete] {
            for code in [400, 403, 422] {
                XCTAssertEqual(Service.failureAction(for: op, statusCode: code), .dropAndTell, "\(op) \(code)")
            }
        }
    }

    /// No answer, a dead session (401 after `send`'s own refresh-and-retry) or the whole
    /// server saying "later": every other entry would fail the same way.
    func testConnectionSessionAndServerWideFailuresStopTheFlush() {
        for op in [Op.create, .update, .delete] {
            XCTAssertEqual(Service.failureAction(for: op, statusCode: nil), .retryLaterStopFlush)
            for code in [401, 408, 429, 502, 503, 504] {
                XCTAssertEqual(Service.failureAction(for: op, statusCode: code), .retryLaterStopFlush, "\(op) \(code)")
            }
        }
    }

    /// A failure that may pass and may be about this one book: hold that book back only.
    func testOtherServerAnswersHoldBackOnlyThatBook() {
        for op in [Op.create, .update, .delete] {
            for code in [409, 500, 501, 405] {
                XCTAssertEqual(Service.failureAction(for: op, statusCode: code), .retryLaterSkipItem, "\(op) \(code)")
            }
        }
    }

    func testErrorOverloadUsesTheStatusMapping() {
        XCTAssertEqual(Service.failureAction(for: .delete, error: APIError.notFound), .dropSilently)
        XCTAssertEqual(Service.failureAction(for: .update, error: APIError.notFound), .dropAndTell)
        XCTAssertEqual(Service.failureAction(for: .create, error: APIError.forbidden), .dropAndTell)
        XCTAssertEqual(Service.failureAction(for: .create, error: APIError.unauthorized), .retryLaterStopFlush)
        XCTAssertEqual(Service.failureAction(for: .create, error: APIError.serverError(503)), .retryLaterStopFlush)
        XCTAssertEqual(Service.failureAction(for: .create, error: APIError.serverError(500)), .retryLaterSkipItem)
        XCTAssertEqual(Service.failureAction(for: .create, error: URLError(.notConnectedToInternet)), .retryLaterStopFlush)
        XCTAssertEqual(Service.failureAction(for: .delete, error: AccountChangedError()), .retryLaterStopFlush)
    }

    /// The older status-level summary still agrees: terminal exactly when an edit is dropped.
    func testTerminalSummaryMatchesTheDropActions() {
        for code in [400, 401, 403, 404, 408, 409, 410, 422, 429, 500, 502, 503, 504] {
            let action = Service.failureAction(for: .update, statusCode: code)
            let dropped = action == .dropAndTell || action == .dropSilently
            XCTAssertEqual(Service.isTerminalBookmarkSyncError(statusCode: code), dropped, "\(code)")
        }
    }

    // MARK: - liveResolution

    /// The bug: an edit made online that the server refuses must not say "saved" or "queued".
    func testRefusedLiveCreateOrEditIsRejectedNotQueued() {
        XCTAssertEqual(Service.liveResolution(operation: .create, action: .dropAndTell,
                                              pendingOperation: nil, accountUnchanged: true), .reject)
        XCTAssertEqual(Service.liveResolution(operation: .update, action: .dropAndTell,
                                              pendingOperation: nil, accountUnchanged: true), .reject)
        // A queued older edit of the same bookmark would fail the same way; still a refusal.
        XCTAssertEqual(Service.liveResolution(operation: .update, action: .dropAndTell,
                                              pendingOperation: .update, accountUnchanged: true), .reject)
    }

    func testLiveDeleteOfSomethingGoneIsDone() {
        XCTAssertEqual(Service.liveResolution(operation: .delete, action: .dropSilently,
                                              pendingOperation: nil, accountUnchanged: true), .done)
    }

    /// An edit or delete of a bookmark whose create is still queued 404s only because the
    /// server hasn't seen it yet. It must fold into the queued create, not be refused.
    func testEditOrDeleteOfAStillQueuedCreateIsQueued() {
        XCTAssertEqual(Service.liveResolution(operation: .update, action: .dropAndTell,
                                              pendingOperation: .create, accountUnchanged: true), .queue)
        XCTAssertEqual(Service.liveResolution(operation: .delete, action: .dropSilently,
                                              pendingOperation: .create, accountUnchanged: true), .queue)
        XCTAssertEqual(Service.liveResolution(operation: .delete, action: .dropAndTell,
                                              pendingOperation: .create, accountUnchanged: true), .queue)
    }

    func testRetryableLiveFailuresStillQueue() {
        for action in [Service.FailureAction.retryLaterStopFlush, .retryLaterSkipItem] {
            for op in [Op.create, .update, .delete] {
                XCTAssertEqual(Service.liveResolution(operation: op, action: action,
                                                      pendingOperation: nil, accountUnchanged: true), .queue)
            }
        }
    }

    /// A refusal from a server we've since switched away from says nothing about this bookmark.
    func testRefusalAfterAnAccountSwitchQueues() {
        XCTAssertEqual(Service.liveResolution(operation: .create, action: .dropAndTell,
                                              pendingOperation: nil, accountUnchanged: false), .queue)
        XCTAssertEqual(Service.liveResolution(operation: .delete, action: .dropSilently,
                                              pendingOperation: nil, accountUnchanged: false), .queue)
    }

    // MARK: - FlushPlan

    /// A refused entry doesn't stop the flush; a held-back book doesn't hold back others;
    /// a server-wide failure stops everything.
    func testFlushPlanOrderRules() {
        var plan = Service.FlushPlan()
        XCTAssertTrue(plan.shouldSend(itemId: "a"))

        // Book B gets a 500: its later entries wait, other books carry on.
        XCTAssertFalse(plan.record(.retryLaterSkipItem, operation: .update, itemId: "b"))
        XCTAssertFalse(plan.shouldSend(itemId: "b"))
        XCTAssertTrue(plan.shouldSend(itemId: "c"))
        XCTAssertFalse(plan.isStopped)

        // Book C's create is refused: cleared, told, and the flush goes on.
        XCTAssertTrue(plan.record(.dropAndTell, operation: .create, itemId: "c"))
        XCTAssertTrue(plan.shouldSend(itemId: "d"))
        XCTAssertFalse(plan.isStopped)

        // Book D's delete is already done on the server: cleared, not told.
        XCTAssertTrue(plan.record(.dropSilently, operation: .delete, itemId: "d"))
        XCTAssertEqual(plan.rejectedOperations, [.create])

        // The connection goes: nothing else is sent.
        XCTAssertFalse(plan.record(.retryLaterStopFlush, operation: .create, itemId: "e"))
        XCTAssertTrue(plan.isStopped)
        XCTAssertFalse(plan.shouldSend(itemId: "f"))
        XCTAssertFalse(plan.shouldSend(itemId: "a"))
        XCTAssertEqual(plan.rejectedOperations, [.create])
    }

    func testFreshPlanSendsEverythingAndTellsNothing() {
        let plan = Service.FlushPlan()
        XCTAssertFalse(plan.isStopped)
        XCTAssertTrue(plan.rejectedOperations.isEmpty)
        XCTAssertNil(Service.rejectionMessage(for: plan.rejectedOperations))
    }

    // MARK: - rejectionMessage

    /// One change names what it was; several share one sentence (one toast per flush).
    func testRejectionMessageIsOneSentence() {
        XCTAssertNil(Service.rejectionMessage(for: []))
        let create = Service.rejectionMessage(for: [.create])
        let update = Service.rejectionMessage(for: [.update])
        let delete = Service.rejectionMessage(for: [.delete])
        XCTAssertNotNil(create)
        XCTAssertNotNil(update)
        XCTAssertNotNil(delete)
        XCTAssertEqual(Set([create, update, delete]).count, 3)

        let several = Service.rejectionMessage(for: [.create, .update])
        XCTAssertNotNil(several)
        XCTAssertEqual(several, Service.rejectionMessage(for: [.update, .update, .delete]))
        XCTAssertNotEqual(several, create)
    }

    // MARK: - PlayerViewModel mapping

    /// A refusal is `nil`, so no screen buzzes success or says "Bookmarked".
    func testSaveResultFromOutcome() {
        XCTAssertEqual(PlayerViewModel.bookmarkSaveResult(outcome: .saved), .synced)
        XCTAssertEqual(PlayerViewModel.bookmarkSaveResult(outcome: .queued), .queued)
        XCTAssertNil(PlayerViewModel.bookmarkSaveResult(outcome: .rejected(message: "No")))
    }
}
