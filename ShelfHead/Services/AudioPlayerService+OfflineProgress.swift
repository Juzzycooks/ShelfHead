// The deferred (offline) progress queue: recording, draining and closing sessions.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation

extension AudioPlayerService {
    // MARK: - Deferred (offline) progress queue

    /// Design review (14 Aug 2026), item 2: re-reads the queue's count for the current
    /// scope and publishes it. Called after every `record`/`clear`/`drain` call site
    /// below rather than on a timer — this number only needs to be "roughly right, and
    /// right immediately after something that would change it," not continuously live.
    func refreshPendingProgressCount() {
        let scope = Self.currentProgressScope()
        Task { [weak self] in
            guard let self else { return }
            self.pendingProgressCount = await PendingProgressQueue.shared.count(forScope: scope)
        }
    }

    /// Pushes any queued offline/failed-sync positions to the server. Safe to call often;
    /// entries are removed only on a successful write (or when superseded) — see
    /// `PendingProgressQueue`. Triggered on connectivity restore and on foreground/flush.
    ///
    /// Guards against clobbering progress set on another device while this one was
    /// offline. It fetches the server's `lastUpdate` **and** `currentTime` per item, and
    /// `PendingProgressQueue.drain` then either drops a queued entry the server has
    /// already written past, or *holds it back* when pushing it would drag the book more
    /// than `DownloadManager.conflictThreshold` backwards — the case the "Progress Doesn't
    /// Match" prompt exists to ask about, which the flush must not answer first.
    func flushPendingProgress() {
        let scope = Self.currentProgressScope()
        // Read synchronously on the main actor, alongside `scope`, rather than from inside
        // the task below — it's the same constant `DownloadManager.reconcile` measures a
        // conflict with, and the two must not be able to disagree.
        let conflictThreshold = DownloadManager.conflictThreshold
        // Review Medium 15: only downloaded books are held for the conflict prompt.
        let downloaded = DownloadManager.shared.downloadedItems
        trackWrite(Task { [weak self] in
            // Review Low (Sync) (30 October 2026): if /api/me can't be fetched, keep every
            // entry queued and retry later rather than sending them with no stale or
            // conflict check (an empty map used to mean "push unconditionally").
            guard let fetched = await Self.fetchServerProgress() else { return }
            // Review 2 Medium 4 (30 October 2026): the account may have switched during the
            // /api/me fetch; entries stay queued for their own account's next flush.
            guard BookmarkSyncService.scopeIsUnchanged(captured: scope, current: Self.currentProgressScope()) else { return }
            let serverProgress = fetched.positions   // itemId -> position + lastUpdate
            let serverFinishedIds = fetched.finishedIds
            // `drain` both returns this scope's queued entries and evicts dead weight
            // (stale-by-age, or superseded by a newer server position) across *every*
            // scope while it has the queue open — see its doc comment for why that
            // eviction can't just be scoped to `scope` the way the returned entries are.
            //
            // Fix (REVIEW-2026-09-09 remaining, item 1): it also *holds back* — neither
            // pushes nor drops — any entry sitting more than `conflictThreshold` behind
            // the server's own `currentTime`. That is the exact shape
            // `DownloadManager.reconcile` refuses to auto-resolve and raises the "Progress
            // Doesn't Match" prompt for; before this, the flush would happily push it
            // first and answer the question on the user's behalf, wiping the server
            // position the prompt was about to offer them.
            let pending = await PendingProgressQueue.shared.drain(
                activeScope: scope, serverProgress: serverProgress,
                conflictThreshold: conflictThreshold,
                downloadedItemIds: downloaded)
            self?.refreshPendingProgressCount()
            guard !pending.isEmpty else {
                // Batch 499 (REVIEW 2026-11-11 F6): connectivity is confirmed; send offline listening sessions.
                await OfflineListeningUploader.upload(scope: scope)
                return
            }
            for entry in pending {
                // Review 2 Medium 4 (30 October 2026): re-check before every send; the account
                // can switch between iterations. Nothing is cleared.
                guard BookmarkSyncService.scopeIsUnchanged(captured: scope, current: Self.currentProgressScope()) else { break }
                // Ebook follow-up (P-15): an entry queued by `EbookReaderView` on a
                // failed/offline `updateEbookProgress` call carries a page location, not
                // a listening position — route it to that same API instead of treating
                // `currentTime`/`duration` (both 0 for these entries, see `Entry.ebook`)
                // as an audio position. `drain(...)` already kept these out of the
                // audio conflict-hold path entirely; this is the other half, at the
                // network call itself.
                if entry.isEbook, let location = entry.ebookLocation {
                    do {
                        try await AudiobookshelfAPI.shared.updateEbookProgress(
                            itemId: entry.itemId, location: location, progress: entry.ebookProgress ?? 0,
                            expectedScope: scope)   // Review 3 Low (progress scope)
                        await PendingProgressQueue.shared.clear(
                            itemId: entry.itemId, scope: scope, isEbook: true, ifNotNewerThan: entry.updatedAt)
                    } catch {
                        // Keep it queued for the next attempt.
                    }
                    continue
                }
                let progress = entry.duration > 0 ? min(entry.currentTime / entry.duration, 1) : 0
                // Review Medium 19 (30 October 2026): keep the server's finished flag, so a
                // re-listen's queued position doesn't un-finish the book.
                let finished = Self.queuedEntryIsFinished(
                    currentTime: entry.currentTime, duration: entry.duration,
                    serverFinished: serverFinishedIds.contains(entry.itemId))
                do {
                    try await AudiobookshelfAPI.shared.updateProgress(
                        libraryItemId: entry.itemId, progress: progress,
                        currentTime: entry.currentTime, duration: entry.duration, isFinished: finished,
                        expectedScope: scope)   // Review 3 Low (progress scope): AccountChangedError leaves it queued
                    // `ifNotNewerThan` is the guard the old code lacked: if a fresher
                    // `record` landed for this item while the write above was in flight,
                    // this no-ops instead of deleting the newer position out from under it.
                    await PendingProgressQueue.shared.clear(
                        itemId: entry.itemId, scope: scope, ifNotNewerThan: entry.updatedAt)
                } catch {
                    // Keep it queued for the next attempt.
                }
            }
            // Design review (14 Aug 2026), item 2: one more refresh once every clear in
            // the loop above has landed (or failed and stayed queued) — the count after
            // `drain` only reflects eviction, not the successful pushes this loop just did.
            self?.refreshPendingProgressCount()
            // Batch 499 (REVIEW 2026-11-11 F6): after the progress pushes, so each PATCH has bumped the
            // server's progress `updatedAt` and the sessions only add listening time.
            await OfflineListeningUploader.upload(scope: scope)
        })
    }

    /// Map of libraryItemId → the server's `lastUpdate` (in seconds) **and** `currentTime`
    /// from the current user's media progress. Nil if the user can't be fetched (offline) — the
    /// flush then keeps everything queued (see the Low (Sync) note below).
    ///
    /// Carries `currentTime` as well as the timestamp (it used to be timestamps alone)
    /// because `PendingProgressQueue.drain` now has two questions to answer, not one:
    /// "has the server written since we captured this?" (drop) and "would pushing this
    /// drag the book backwards past the conflict threshold?" (hold). Only the second one
    /// needs a position.
    ///
    /// An entry whose `lastUpdate` is missing is no longer skipped outright: a nil
    /// timestamp can't make anything look stale (the drop test is `if let`), but its
    /// `currentTime` is still a real position worth measuring the gap against.
    ///
    /// Review Low (Sync) (30 October 2026): now returns nil when the user can't be fetched
    /// (the caller keeps everything queued), and also reports which audiobooks the server
    /// has marked finished (Medium 19). Forces a fresh read: the cached user could be up to
    /// the cache TTL old, which defeats a stale/conflict check.
    private static func fetchServerProgress() async
        -> (positions: [String: PendingProgressQueue.ServerPosition], finishedIds: Set<String>)? {
        guard let user = try? await AudiobookshelfAPI.shared.getCurrentUser(forceRefresh: true) else { return nil }
        let list = user.mediaProgress ?? []
        var map: [String: PendingProgressQueue.ServerPosition] = [:]
        var finishedIds: Set<String> = []
        for mp in list {
            if mp.isFinished == true, mp.episodeId == nil { finishedIds.insert(mp.libraryItemId) }
            // `lastUpdate` is epoch milliseconds; normalise to seconds.
            let seconds = mp.lastUpdate.map { Double($0) / 1000.0 }
            // A podcast reports one `MediaProgress` per *episode* under a single
            // `libraryItemId`, so several records can collide on one key. Keep the most
            // recently written one — and, unlike the old `max()` over timestamps alone,
            // keep its `currentTime` with it rather than pairing the newest timestamp
            // with some other episode's position.
            if let existing = map[mp.libraryItemId], (existing.lastUpdate ?? 0) >= (seconds ?? 0) { continue }
            map[mp.libraryItemId] = PendingProgressQueue.ServerPosition(
                lastUpdate: seconds, currentTime: mp.currentTime)
        }
        return (map, finishedIds)
    }

    /// Review Medium 19 (30 October 2026): the `isFinished` flag to send with a queued
    /// position. Finished when the position is within 1% of the end, **or** when the server
    /// already has the book finished (a re-listen from partway must not un-finish it).
    /// Explicit un-finishing goes through its own reset call, not this queue.
    nonisolated static func queuedEntryIsFinished(currentTime: Double, duration: Double, serverFinished: Bool) -> Bool {
        guard duration > 0 else { return serverFinished }
        return (currentTime / duration) >= 0.99 || serverFinished
    }

    func closeSession() {
        // Review 2 High 2 (30 October 2026): the close body carries `currentTime`, which would
        // be a clip position, and the API can't close without one. Skip it during a mixtape
        // (the server expires idle sessions; `MixtapePlayer` closed the real one up front).
        guard Self.shouldRecordPosition(suppressed: suppressProgressSync) else { return }
        guard !Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync) else { return }   // Review 6 Low (flush)
        guard let session = currentSession, !session.id.hasPrefix("offline-"),
              hasReachedResumePosition, currentTime > 1 else { return }
        // Capture values now: stop() calls this and then synchronously zeroes
        // currentTime/duration, so the async Task must not read them off self
        // (that closed the session at position 0 and wiped server progress).
        let ct = currentTime
        let listened = timeListenedSinceSync
        let dur = duration
        trackWrite(Task {
            try? await AudiobookshelfAPI.shared.closeSession(
                sessionId: session.id,
                currentTime: ct,
                timeListened: listened,
                duration: dur
            )
        })
    }
}
