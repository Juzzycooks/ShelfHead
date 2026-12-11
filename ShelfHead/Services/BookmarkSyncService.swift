import Foundation
import Observation

/// The one place bookmark mutations go through, so "try the server, keep it if that fails"
/// exists once instead of being re-decided (or, as it was, silently skipped) at each of the
/// eight `try? await ...Bookmark(...)` call sites.
///
/// Mirrors how `AudioPlayerService` owns progress sync: attempt the write, queue it in
/// `PendingBookmarkQueue` if the attempt fails, and replay the queue when connectivity
/// comes back. Callers get a `Bool` back — `true` when the server has it, `false` when it
/// is safely queued — so a screen can say "saved, will sync" rather than either lying or
/// showing an error for something that isn't lost.
///
/// Reads are not routed through here on purpose: `AudiobookshelfAPI.getBookmarks`/
/// `getAllBookmarks` fold the queue in themselves, so all seven existing read sites (the
/// player, book detail, All Bookmarks, CarPlay, the Watch bridge) show pending work with no
/// change at the call site and no risk of one of them being forgotten.
@MainActor
@Observable
final class BookmarkSyncService {

    /// Plain `static let shared` / `private init()`, both inheriting `@MainActor` — **not**
    /// the `nonisolated` pair `AudioPlayerService`/`DownloadManager` use. Those two need it
    /// because they have genuine background callers (`URLSessionDelegate`,
    /// `NotificationCenter`); this type is only ever reached from main-actor contexts, and
    /// `ThemeStore`/`FavoritesStore` both document the `nonisolated` pattern as a real
    /// build-error trap for an `@Observable` type when there's no such caller to justify it.
    static let shared = BookmarkSyncService()

    /// Queued bookmark operations for the active account, for the diagnostics screen —
    /// the counterpart to `AudioPlayerService.pendingProgressCount`.
    var pendingCount: Int = 0

    /// Guards against two flushes running at once (connectivity restored while a launch
    /// flush is still in flight), which would replay the same entries twice. Only ever
    /// read and written synchronously on the main actor, before `flush()`'s first
    /// `await` — see that method's doc comment for why that ordering is the fix and not
    /// an incidental detail.
    private var isFlushing = false

    private init() {
        // Replay whatever is queued as soon as the network returns. `NetworkMonitor`
        // supports multiple observers, so this sits alongside `AudioPlayerService`'s own
        // progress flush rather than displacing it. The nested `[weak self]` on the `Task`
        // is deliberate and load-bearing — see the identical hop in `AudioPlayerService`'s
        // initializer for the Swift 6 capture reasoning it exists to satisfy.
        NetworkMonitor.shared.addConnectivityRestoredObserver { [weak self] in
            Task { @MainActor [weak self] in
                await self?.flush()
            }
        }
    }

    /// Batch 509: a plain sentence for a bookmark change the server refused for good (the book
    /// or bookmark is gone, or this account lost permission), and so was not kept. Set by a
    /// flush that dropped something (one message per flush, however many it dropped) and by a
    /// live save from a caller that has no way to say so itself (the Lock Screen star,
    /// CarPlay's bookmark button, Undo's re-create). Shown as a toast at the app root; the
    /// toast clears it. `nil` when there is nothing to say.
    var notice: String?

    // MARK: - Mutations

    /// Batch 509: what a live bookmark write came to. `.rejected` is new: the server answered
    /// and refused for good (404/403/400/410/422), so the change was not saved and not queued.
    /// It used to be queued, report "will sync", and then be dropped silently by a later flush.
    nonisolated enum Outcome: Equatable {
        /// The server has it (or, for a delete, the bookmark is already gone).
        case saved
        /// Kept in `PendingBookmarkQueue` and replayed when the server is back.
        case queued
        /// Not saved and not queued. `message` says what wasn't saved, in plain words.
        case rejected(message: String)
    }

    /// Create a bookmark. Returns `true` if the server accepted it, `false` if it was
    /// queued for later. Never throws: a queued bookmark is a success from the user's point
    /// of view, and the one outcome this type exists to make impossible is losing it.
    ///
    /// Batch 509: also `false` when the server refused it for good; this type then posts
    /// `notice` itself, since a `Bool` caller can't tell the user. Callers that can, use
    /// `createReportingOutcome`.
    @discardableResult
    func create(itemId: String, time: Double, title: String) async -> Bool {
        await perform(.create, itemId: itemId, time: time, title: title, callerReportsRejection: false) == .saved
    }

    /// Edit an existing bookmark's note.
    @discardableResult
    func update(itemId: String, time: Double, title: String) async -> Bool {
        await perform(.update, itemId: itemId, time: time, title: title, callerReportsRejection: false) == .saved
    }

    /// Delete a bookmark. `true` also when the server says it's already gone (Batch 509).
    @discardableResult
    func delete(itemId: String, time: Double) async -> Bool {
        await perform(.delete, itemId: itemId, time: time, title: "", callerReportsRejection: false) == .saved
    }

    /// Batch 509: `create` for a caller that shows the result itself (the player's bookmark
    /// paths). A `.rejected` outcome does not also set `notice`.
    func createReportingOutcome(itemId: String, time: Double, title: String) async -> Outcome {
        await perform(.create, itemId: itemId, time: time, title: title, callerReportsRejection: true)
    }

    /// Batch 509: `update` for a caller that shows the result itself (Edit Bookmark).
    func updateReportingOutcome(itemId: String, time: Double, title: String) async -> Outcome {
        await perform(.update, itemId: itemId, time: time, title: title, callerReportsRejection: true)
    }

    private func perform(
        _ operation: PendingBookmarkQueue.Operation, itemId: String, time: Double, title: String,
        callerReportsRejection: Bool
    ) async -> Outcome {
        // Captured synchronously, before the first `await` — the account must not be able
        // to change out from under an in-flight write and re-scope it. Same rule, same
        // reason, as `PendingProgressQueue.Entry.scope`.
        let scope = PendingBookmarkQueue.currentScope()
        let now = Date().timeIntervalSince1970
        do {
            try await Self.send(operation, itemId: itemId, time: time, title: title, expectedScope: scope)
            // The write can succeed while an older operation for the same bookmark is still
            // queued (made offline, then again once back online) — clear it so a later
            // flush doesn't replay stale text over what just landed.
            await PendingBookmarkQueue.shared.clear(
                itemId: itemId, time: time, scope: scope, ifNotNewerThan: now)
            await refreshPendingCount()
            return .saved
        } catch {
            // Batch 509: this used to queue every failure, so a 404/403 said "will sync" and
            // was then dropped by the next flush without a word. Classified now. The queued
            // operation for the same bookmark matters: an edit or delete of a bookmark whose
            // create is still queued gets a 404 only because the server hasn't seen it yet,
            // and folding it into that create (`record`) is the right answer, not a refusal.
            let pendingForItem = await PendingBookmarkQueue.shared.pending(forScope: scope, itemId: itemId)
            let pendingOperation = pendingForItem.first(where: { $0.time.safeSeconds == time.safeSeconds })?.operation
            let action = Self.failureAction(for: operation, error: error)
            let accountUnchanged = Self.scopeIsUnchanged(captured: scope, current: PendingBookmarkQueue.currentScope())
            switch Self.liveResolution(
                operation: operation, action: action, pendingOperation: pendingOperation,
                accountUnchanged: accountUnchanged) {
            case .queue:
                await PendingBookmarkQueue.shared.record(.init(
                    scope: scope, itemId: itemId, time: time, title: title,
                    operation: operation, updatedAt: now))
                await refreshPendingCount()
                ShelfLog.info(.sync, "Queued offline bookmark \(operation.rawValue) for \(ShelfLog.redact(itemId))")
                return .queued
            case .done:
                // A delete of a bookmark the server no longer has: what was asked is true.
                await PendingBookmarkQueue.shared.clear(
                    itemId: itemId, time: time, scope: scope, ifNotNewerThan: now)
                await refreshPendingCount()
                ShelfLog.info(.sync, "Bookmark delete for \(ShelfLog.redact(itemId)): already gone on the server")
                return .saved
            case .reject:
                // An older queued change to the same bookmark would fail the same way and
                // tell the user a second time, so it goes too.
                await PendingBookmarkQueue.shared.clear(
                    itemId: itemId, time: time, scope: scope, ifNotNewerThan: now)
                await refreshPendingCount()
                ShelfLog.error(
                    .sync,
                    "Bookmark \(operation.rawValue) refused for \(ShelfLog.redact(itemId)): \(error.localizedDescription)")
                let message = Self.rejectionMessage(for: [operation]) ?? ""
                if !callerReportsRejection { notice = message }
                return .rejected(message: message)
            }
        }
    }

    /// The single mapping from queued operation to server call, shared by the live path
    /// above and `flush()` below so a replay can never diverge from the original attempt.
    ///
    /// Review 2 Low (Sync) (30 October 2026): the scope is checked again here, immediately
    /// before the call, so the window between the caller's check and the request is as small
    /// as this file can make it, and passed into the API, which checks it again inside the
    /// actor right before it builds the request (`AudiobookshelfAPI.send(expectedScope:)`).
    private static func send(
        _ operation: PendingBookmarkQueue.Operation, itemId: String, time: Double, title: String,
        expectedScope: String
    ) async throws {
        guard scopeIsUnchanged(captured: expectedScope, current: PendingBookmarkQueue.currentScope()) else {
            throw AccountChangedError()
        }
        switch operation {
        case .create:
            try await AudiobookshelfAPI.shared.addBookmark(itemId: itemId, time: time, title: title, expectedScope: expectedScope)
        case .update:
            try await AudiobookshelfAPI.shared.updateBookmark(itemId: itemId, time: time, title: title, expectedScope: expectedScope)
        case .delete:
            try await AudiobookshelfAPI.shared.deleteBookmark(itemId: itemId, time: time, expectedScope: expectedScope)
        }
    }

    // MARK: - Flush

    /// Replays queued operations against the server, oldest first. An entry is only
    /// cleared once its own write has actually succeeded — or has failed in a way that
    /// replaying it again can never fix (see `isTerminalBookmarkSyncError`).
    ///
    /// Fix 9.1 (REVIEW-2026-09-09.md) rewrote two things here:
    ///
    /// - **The single-flight guard now closes before the first `await`.** `isFlushing`
    ///   used to be set *after* `refreshPendingCount()`, so the two callers that fire
    ///   together on foregrounding — the `scenePhase == .active` hook in `ShelfHeadApp`
    ///   and the connectivity-restored observer in `init()` above — both got past
    ///   `guard !isFlushing` while the other was suspended on that first `await`.
    ///   `PendingBookmarkQueue.drain` doesn't remove what it returns (by design: an
    ///   entry only leaves the queue once its write has landed), so both flushes
    ///   replayed the *same* create list and the user got duplicate bookmarks on the
    ///   server. Setting the flag synchronously, before anything suspends, is the whole
    ///   fix: this method is `@MainActor`, so nothing can interleave between the guard
    ///   and the assignment.
    /// - **A permanently-failing entry no longer blocks the ones behind it.** The loop
    ///   used to `break` on any error, which is right for "the connection went away
    ///   again" and badly wrong for a `404`/`403`/`410` — a delete of a bookmark that is
    ///   already gone from the server, or an operation against an item this account
    ///   can't touch, would fail identically forever and strand every later bookmark
    ///   behind it until `drain`'s 30-day `maxAge` finally evicted it. Those are now
    ///   dropped (with a log line) and the loop continues; transport failures, `5xx`
    ///   and a `401` that survived `send`'s own refresh-and-retry still stop the flush,
    ///   because for those the remaining entries really are better off staying queued.
    ///
    /// Batch 509: the policy is now `failureAction(for:statusCode:)`, per operation. A
    /// delete that gets `404`/`410` is done and goes silently; a create or edit that gets
    /// `404`/`410`/`403`/`400`/`422` goes and the user is told once per flush (`notice`). A
    /// server-wide or connection failure still stops the flush; a `409`/`500`-style answer
    /// only holds back the rest of that book. `isTerminalBookmarkSyncError` below is kept as
    /// the status-level summary (terminal = either drop action), pinned by its own tests.
    func flush() async {
        // Set before *any* `await` — see the doc comment above; this ordering is the fix.
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }

        // Refreshed before the connectivity guard, not after: this is the only thing that
        // populates `pendingCount` on a cold launch, and a launch with queued bookmarks and
        // still no connection is exactly when the user most needs the count to be right.
        await refreshPendingCount()
        guard NetworkMonitor.shared.isConnected else { return }

        let scope = PendingBookmarkQueue.currentScope()
        let queued = await PendingBookmarkQueue.shared.drain(activeScope: scope)
        guard !queued.isEmpty else {
            await refreshPendingCount()
            return
        }

        // Batch 509: the loop's bookkeeping (which books to skip, when to stop, what to tell
        // the user) is the pure `FlushPlan`, pinned by `BookmarkSyncFlushPlanTests`.
        var plan = FlushPlan()
        for entry in queued {
            guard !plan.isStopped else { break }
            // A transient failure on this book earlier in the flush: its later entries wait
            // too, so they stay in the order they were made. Other books carry on.
            guard plan.shouldSend(itemId: entry.itemId) else { continue }
            // Review Medium 18 (30 October 2026): the account can switch while an earlier
            // send was suspended. Re-checked before every send so a bookmark queued for the
            // old account is never sent to (or 404-deleted on) the new server.
            guard Self.scopeIsUnchanged(captured: scope, current: PendingBookmarkQueue.currentScope()) else {
                ShelfLog.info(.sync, "Bookmark flush stopped: the account changed mid-flush")
                break
            }
            do {
                try await Self.send(
                    entry.operation, itemId: entry.itemId, time: entry.time, title: entry.title,
                    expectedScope: scope)
                // The send above is the suspension point; the entry's own scope is what the
                // clear uses, so it can only ever remove the entry it replayed.
                await PendingBookmarkQueue.shared.clear(
                    itemId: entry.itemId, time: entry.time,
                    scope: entry.scope, ifNotNewerThan: entry.updatedAt)
            } catch {
                // A terminal answer from a server we're no longer signed in to says nothing
                // about this bookmark, so a mid-send account switch stops the flush instead.
                let action = Self.scopeIsUnchanged(captured: scope, current: PendingBookmarkQueue.currentScope())
                    ? Self.failureAction(for: entry.operation, error: error)
                    : .retryLaterStopFlush
                let shouldClear = plan.record(action, operation: entry.operation, itemId: entry.itemId)
                if shouldClear {
                    // Unreplayable. Log it — this is the path that discards something the
                    // user asked for, so it must not be silent — and clear it so the entries
                    // behind it get their turn. `ifNotNewerThan` still applies: if the user
                    // re-made this bookmark while the failing write was in flight, the newer
                    // entry survives and is replayed on the next flush.
                    ShelfLog.error(
                        .sync,
                        "Dropping unreplayable bookmark \(entry.operation.rawValue) for "
                            + "\(ShelfLog.redact(entry.itemId)): \(error.localizedDescription)")
                    await PendingBookmarkQueue.shared.clear(
                        itemId: entry.itemId, time: entry.time,
                        scope: entry.scope, ifNotNewerThan: entry.updatedAt)
                } else if plan.isStopped {
                    ShelfLog.error(.sync, "Bookmark flush stopped: \(error.localizedDescription)")
                } else {
                    ShelfLog.error(
                        .sync,
                        "Bookmark flush skipping the rest of \(ShelfLog.redact(entry.itemId)) for now: "
                            + "\(error.localizedDescription)")
                }
            }
        }
        // One message per flush, however many entries were dropped.
        if let message = Self.rejectionMessage(for: plan.rejectedOperations) {
            notice = message
        }
        await refreshPendingCount()
    }

    // MARK: - Failure policy (Batch 509)

    /// What to do with a bookmark write the server didn't take. Pure, pinned by
    /// `BookmarkSyncFlushPlanTests`.
    nonisolated enum FailureAction: Equatable {
        /// No answer at all (offline, timeout, TLS), a dead session (`401` after `send`'s own
        /// refresh-and-retry), or the whole server saying "later" (`408`, `429`, `502`–`504`).
        /// Every other entry would fail the same way, so the flush stops and all stay queued.
        case retryLaterStopFlush
        /// The server answered with a failure that may pass (`409`, `500`, other codes we
        /// don't know to be permanent). This entry stays queued, and so do the rest of the
        /// same book's (order matters within a book); other books keep flushing.
        case retryLaterSkipItem
        /// Already true on the server: a delete of a bookmark or book that is gone
        /// (`404`/`410`). Cleared without a word.
        case dropSilently
        /// Can never succeed: a create or edit against a book or bookmark that is gone
        /// (`404`/`410`), anything this account may no longer do (`403`), or a request the
        /// server rejected as malformed (`400`/`422`). Cleared, and the user is told once.
        case dropAndTell
    }

    /// The policy, in status codes. `statusCode == nil` means no HTTP answer.
    nonisolated static func failureAction(
        for operation: PendingBookmarkQueue.Operation, statusCode: Int?
    ) -> FailureAction {
        guard let statusCode else { return .retryLaterStopFlush }
        switch statusCode {
        case 404, 410:
            return operation == .delete ? .dropSilently : .dropAndTell
        case 400, 403, 422:
            return .dropAndTell
        case 401, 408, 429, 502, 503, 504:
            return .retryLaterStopFlush
        default:
            return .retryLaterSkipItem
        }
    }

    /// `failureAction(for:statusCode:)` from an error. `AccountChangedError` and transport
    /// errors carry no status, so they stop the flush and stay queued.
    nonisolated static func failureAction(
        for operation: PendingBookmarkQueue.Operation, error: Error
    ) -> FailureAction {
        failureAction(for: operation, statusCode: bookmarkSyncStatusCode(for: error))
    }

    /// What a live write (`perform`) does with a failure.
    nonisolated enum LiveResolution: Equatable {
        /// Keep it in the queue and say "will sync".
        case queue
        /// What was asked is already true (deleting a bookmark the server doesn't have).
        case done
        /// Not saved, not queued; tell the user.
        case reject
    }

    /// Pure, pinned by `BookmarkSyncFlushPlanTests`.
    ///
    /// - A retryable failure queues, as before.
    /// - An edit or delete of a bookmark whose *create* is still queued gets a 404 only
    ///   because the server hasn't seen the bookmark yet: it queues, and `record` folds it
    ///   into that create (create + edit = create with the new title; create + delete =
    ///   nothing). Without this, an edit made just after an offline bookmark would be refused.
    /// - A terminal answer from a server the account has since switched away from says
    ///   nothing about this bookmark: queue it under its own scope, as before.
    nonisolated static func liveResolution(
        operation: PendingBookmarkQueue.Operation, action: FailureAction,
        pendingOperation: PendingBookmarkQueue.Operation?, accountUnchanged: Bool
    ) -> LiveResolution {
        switch action {
        case .retryLaterStopFlush, .retryLaterSkipItem:
            return .queue
        case .dropSilently, .dropAndTell:
            if !accountUnchanged { return .queue }
            if pendingOperation == .create && operation != .create { return .queue }
            return action == .dropSilently ? .done : .reject
        }
    }

    /// The flush loop's bookkeeping, kept pure so its order rules can be tested without a
    /// server: which books to skip after a transient failure, when to stop, and which
    /// refused operations to tell the user about.
    nonisolated struct FlushPlan: Equatable {
        private(set) var isStopped = false
        private(set) var skippedItemIds: Set<String> = []
        /// Operations dropped with `.dropAndTell`, in the order they failed.
        private(set) var rejectedOperations: [PendingBookmarkQueue.Operation] = []

        /// Whether the next entry for `itemId` should be sent.
        func shouldSend(itemId: String) -> Bool {
            !isStopped && !skippedItemIds.contains(itemId)
        }

        /// Records a failed entry. Returns whether to clear it from the queue.
        mutating func record(
            _ action: FailureAction, operation: PendingBookmarkQueue.Operation, itemId: String
        ) -> Bool {
            switch action {
            case .retryLaterStopFlush:
                isStopped = true
                return false
            case .retryLaterSkipItem:
                skippedItemIds.insert(itemId)
                return false
            case .dropSilently:
                return true
            case .dropAndTell:
                rejectedOperations.append(operation)
                return true
            }
        }
    }

    /// The one sentence for refused bookmark changes, or `nil` for none. One change names
    /// what it was; several share one sentence, so a flush never stacks toasts.
    nonisolated static func rejectionMessage(for operations: [PendingBookmarkQueue.Operation]) -> String? {
        guard let first = operations.first else { return nil }
        guard operations.count == 1 else {
            return String(localized: "Some bookmark changes couldn\u{2019}t be saved. Your server no longer has those books or bookmarks, or your account can\u{2019}t change them.", comment: "Toast when several queued bookmark changes were refused by the server and removed from the sync queue")
        }
        switch first {
        case .create:
            return String(localized: "Couldn\u{2019}t save a bookmark. Your server no longer has this book, or your account can\u{2019}t change it.", comment: "Shown when the server refused a new bookmark for good (book deleted or no permission)")
        case .update:
            return String(localized: "Couldn\u{2019}t save a bookmark note. Your server no longer has this bookmark, or your account can\u{2019}t change it.", comment: "Shown when the server refused a bookmark note edit for good (bookmark deleted or no permission)")
        case .delete:
            return String(localized: "Couldn\u{2019}t delete a bookmark. Your server didn\u{2019}t allow it.", comment: "Shown when the server refused a bookmark delete for good (no permission)")
        }
    }

    /// Review Medium 18: pure scope comparison for the flush's account-switch guard.
    nonisolated static func scopeIsUnchanged(captured: String, current: String) -> Bool {
        captured == current
    }

    // MARK: - Error classification

    /// The HTTP status behind an error, when it has one. `AudiobookshelfAPI` funnels
    /// every response through `validateStatus`, which turns the status into a specific
    /// `APIError` case rather than carrying the number — so `401`/`403`/`404` arrive as
    /// `.unauthorized`/`.forbidden`/`.notFound` and everything else keeps its number in
    /// `.serverError`/`.httpError`. Mapping back to a number here keeps the actual
    /// policy (`isTerminalBookmarkSyncError(statusCode:)`) expressed in status codes,
    /// which is how the review and the server's own docs talk about it.
    ///
    /// `nil` for a transport error (`URLError`), a decoding error, or anything else with
    /// no status at all — all of which are retryable by definition.
    nonisolated static func bookmarkSyncStatusCode(for error: Error) -> Int? {
        guard let apiError = error as? APIError else { return nil }
        switch apiError {
        case .unauthorized: return 401
        case .forbidden: return 403
        case .notFound: return 404
        case .serverError(let code): return code
        case .httpError(let code): return code
        case .invalidURL, .invalidResponse, .decodingError: return nil
        }
    }

    /// Whether a status means "replaying this will fail the same way forever", so the
    /// entry should be dropped instead of blocking the queue behind it.
    ///
    /// Terminal:
    /// - `400`/`422` — the server rejected the *shape* of this operation. A replay sends
    ///   the identical body, so it can only be rejected identically.
    /// - `403` — this account isn't allowed to touch this item (a permission change, or
    ///   a library that was un-shared). Not a connection problem, and not one more
    ///   attempts can solve.
    /// - `404`/`410` — the bookmark or item is gone. For a queued `.delete` this is
    ///   arguably a success; for an `.update` there's nothing left to update.
    ///
    /// Deliberately *not* terminal:
    /// - `401` — `AudiobookshelfAPI.send` already refreshes and retries once, so a `401`
    ///   reaching here means the session is dead. The next flush runs after the user has
    ///   re-authenticated, and by then the same write may well succeed.
    /// - `408`/`429` and every `5xx` — explicitly "try again later".
    /// - anything with no status (offline, TLS failure, timeout) — the connection went
    ///   away, which is exactly the case the flush's `break` exists for.
    nonisolated static func isTerminalBookmarkSyncError(statusCode: Int) -> Bool {
        switch statusCode {
        case 400, 403, 404, 410, 422: return true
        default: return false
        }
    }

    /// Convenience over the two above, for the `catch where` clause in `flush()`.
    nonisolated static func isTerminalBookmarkSyncError(_ error: Error) -> Bool {
        guard let status = bookmarkSyncStatusCode(for: error) else { return false }
        return isTerminalBookmarkSyncError(statusCode: status)
    }

    func refreshPendingCount() async {
        pendingCount = await PendingBookmarkQueue.shared.count(forScope: PendingBookmarkQueue.currentScope())
    }
}
