// Reconciling local and server progress, and the progress-conflict prompt's answers.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    /// Last-write-wins reconciliation between local (offline) progress and the
    /// server's progress. Pushes newer local progress up; pulls newer server
    /// progress down into the manifest. Silent last-write-wins is right for the common
    /// case (one device, occasional drift), but it can silently throw away real
    /// listening if the two sides diverge by a lot — e.g. you listened offline on a
    /// flight (racking up local progress) while a household member or the web player
    /// also advanced the same book's progress on the server. In that case, whichever
    /// timestamp happens to be a few seconds newer wins and quietly discards the other
    /// side's position instead of asking. When the two positions differ by more than
    /// `conflictThreshold` *and* the gap isn't explained by one side having simply
    /// listened on past the other (see `ProgressReconciler.isUnexplainedDivergence` —
    /// fix 2.3, REVIEW-2026-09-09.md: divergence alone used to be enough, which turned
    /// every offline listen longer than five minutes into a prompt), this skips
    /// auto-resolving that book and surfaces `pendingProgressConflict` instead, letting
    /// `resolveProgressConflict(_:keepLocal:)` make the final call explicitly.
    /// Internal (not `private`) so `AudioPlayerService.flushPendingProgress` can apply
    /// the same threshold to queued offline positions — a queued position more than this
    /// far *behind* the server's must not be pushed while a conflict prompt is pending.
    static let conflictThreshold: Double = 5 * 60   // 5 minutes of listening

    /// Review 6 Medium 5: pure check — an account switch mid-sweep changes the scope key.
    nonisolated static func sweepScopeUnchanged(entry: String, current: String) -> Bool { entry == current }

    /// Polish pass (J2-7): decodes the manifests that aren't in the in-memory cache yet.
    /// `nonisolated` and run off the main actor by `reconcile`; a decode only fills a
    /// cache slot that is still empty (re-checked under the lock), so it can never replace
    /// a manifest the main actor updated meanwhile (e.g. a freshly pulled position).
    nonisolated func preloadManifests(ids: [String]) {
        for itemId in ids {
            if withCacheLock({ manifests[itemId] != nil }) { continue }
            let url = downloadDirectory(for: itemId).appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: url),
                  let book = try? JSONDecoder().decode(DownloadedBook.self, from: data) else { continue }
            withCacheLock { if manifests[itemId] == nil { manifests[itemId] = book } }
        }
    }

    func reconcile(serverProgress: [String: MediaProgress]) async {
        let entryScope = currentScopeKey()   // Review 6 Medium 5
        // Polish pass (J2-7): the manifest cache starts empty each launch (nothing preloads
        // it), so this sweep's first `manifest(for:)` per book used to read and JSON-decode
        // every manifest synchronously on the main actor during the launch chain. Warm the
        // cache off-main first; the loop below then only hits the cache.
        let uncached = downloadedItems.filter { id in withCacheLock { manifests[id] == nil } }
        if !uncached.isEmpty {
            let ids = Array(uncached)
            await Task.detached(priority: .utility) { [self] in preloadManifests(ids: ids) }.value
        }
        // Books whose divergence the user (or an earlier pass of this function) has
        // already decided, and whose push is only queued for retry — read once per pass,
        // not per book. See the `.conflict` branch below for why that matters.
        let alreadyResolved = await PendingProgressQueue.shared
            .resolvedConflictItemIds(forScope: currentScopeKey())
        // Snapshot ids so we don't mutate the set while iterating (auto-delete below).
        for itemId in Array(downloadedItems) where !EpisodeDownloadKey.isEpisode(itemId) {   // Batch 499 (F4c): episode progress goes through the pending queue
            // Review 6 Medium 5: stop if the account changed during an earlier await; this
            // account's progress must not touch the new account's downloads.
            guard Self.sweepScopeUnchanged(entry: entryScope, current: currentScopeKey()) else { return }
            guard var book = manifest(for: itemId) else { continue }
            let server = serverProgress[itemId]
            let serverMs = Double(server?.lastUpdate ?? 0)
            let localMs = book.lastUpdate ?? 0

            // §8 decomposition (REVIEW_2026-08-12.md): the actual push/pull/conflict
            // decision now lives in `ProgressReconciler.reconcile` — a pure, unit-tested
            // function (see `ProgressReconcilerTests.swift`) shared with
            // the "which side is newer" primitive.
            // This function still owns every actual mutation (network call, manifest
            // write, `pendingProgressConflict`) using its own full `server`/`book`
            // values — only the *decision* moved out.
            let outcome = ProgressReconciler.reconcile(
                localTime: book.currentTime, localLastUpdate: localMs, localDuration: book.duration,
                serverEntryExists: server != nil, serverTime: server?.currentTime,
                serverLastUpdate: serverMs, serverIsFinished: server?.isFinished ?? false,
                conflictThreshold: Self.conflictThreshold
            )

            switch outcome {
            case .conflict:
                // Reached only when both sides genuinely have a position to lose: the
                // gap is past the threshold, the server copy isn't finished, and the
                // side that wrote most recently is the side that's *behind*, so neither
                // a push nor a pull can be made without moving the book backwards past
                // the threshold (see `ProgressReconciler`). A fresh download, a book
                // neither side has touched, plain offline listening, and progress made
                // on another device while this one sat idle all resolve silently above
                // and never land here.
                //
                // …with one exception. If the user has *already* answered this book's
                // prompt with "Keep This Device" and that push failed (offline, a
                // transient error), the position is sitting in `PendingProgressQueue`
                // flagged `conflictResolved`, waiting to retry. Nothing about the manifest
                // or the server has changed since, so the inputs above still say
                // `.conflict` — and without this guard the very next library refresh would
                // ask the same question again, and again after that, while the answer they
                // already gave was queued and on its way.
                //
                // Polish pass (DL-6): "Ask Me Later" used to just nil the pending value, so
                // this very block re-raised it on the next reconcile. A snoozed conflict
                // stays quiet until either side's position or timestamp changes; either
                // way it falls through to the `continue` below, so a snoozed book is never
                // pushed or pulled.
                if !alreadyResolved.contains(itemId), pendingProgressConflict == nil {
                    let conflict = ProgressConflict(
                        itemId: itemId, title: book.title,
                        localTime: book.currentTime, serverTime: server?.currentTime ?? 0,
                        duration: book.duration > 0 ? book.duration : (server?.duration ?? 0),
                        localLastUpdate: localMs > 0 ? localMs : nil,
                        serverLastUpdate: serverMs > 0 ? serverMs : nil
                    )
                    if ProgressConflict.shouldRaise(snoozed: snoozedConflicts[itemId], current: conflict.stamp) {
                        snoozedConflicts.removeValue(forKey: itemId)
                        lastRaisedConflicts[itemId] = conflict.stamp
                        pendingProgressConflict = conflict
                    }
                }
                // Leave this one alone until the user decides — don't auto-pick a side.
                continue
            case .pushLocal:
                let progress = min(book.currentTime / book.duration, 1.0)
                // Fix 2.2 (REVIEW-2026-09-09.md): this used to be a bare `try?`. Since
                // fix 2.3 made ordinary offline listening resolve as `.pushLocal` instead
                // of raising a conflict, this branch is now the main way an offline
                // listen gets back to the server — so a failed push has to survive as a
                // queued entry rather than being dropped. Deliberately no toast here
                // (unlike `resolveProgressConflict(_:keepLocal:)`): `reconcile` is a
                // background sweep over every downloaded book, run on any library
                // load/refresh, so a per-book toast for something the user never asked
                // for and that will retry itself would be noise.
                //
                // The scope is captured here, synchronously, before the `await` below —
                // `PendingProgressQueue`'s contract (see its doc comment) is that the
                // caller resolves "which server+account is this for" at the moment it
                // captures the position, never later from inside a suspended task.
                let scope = currentScopeKey()
                // `conflictResolved: true` — this entry is the retry of a decision
                // `ProgressReconciler.reconcile` just made with the full picture (both
                // positions, both timestamps, and `serverIsFinished`), so
                // `AudioPlayerService.flushPendingProgress`'s coarser "is this behind the
                // server?" hold-back must not overrule it. It matters for exactly the
                // shapes the flush can't see: a server copy marked finished (which
                // suppresses `.conflict` outright) while this device is legitimately
                // earlier in the book, and a server entry with no `currentTime`. Ordinary
                // offline listening — the overwhelmingly common `.pushLocal` — is ahead of
                // the server anyway and was never going to be held.
                let entry = PendingProgressQueue.Entry(
                    scope: scope, itemId: itemId, currentTime: book.currentTime,
                    duration: book.duration, updatedAt: Date().timeIntervalSince1970,
                    conflictResolved: true)
                do {
                    try await AudiobookshelfAPI.shared.updateProgress(
                        libraryItemId: itemId,
                        progress: progress,
                        currentTime: book.currentTime,
                        duration: book.duration,
                        isFinished: server?.isFinished ?? false,
                        expectedScope: scope   // Review 5 Low (Keep scope)
                    )
                } catch {
                    ShelfLog.error(.sync, "Couldn't push local progress for \(itemId); queued for retry: \(error.localizedDescription)")
                    await PendingProgressQueue.shared.record(entry)
                }
            case .pullServer:
                book.currentTime = server?.currentTime ?? book.currentTime
                book.lastUpdate = serverMs
                withCacheLock { manifests[itemId] = book }
                writeManifest(book, for: itemId)
            case .noAction:
                break
            }
        }

        // Auto-delete finished downloads (not the one currently playing).
        if SettingsStore.autoDeleteFinished,
           Self.sweepScopeUnchanged(entry: entryScope, current: currentScopeKey()) {   // Review 6 Medium 5
            // No `await` needed: `reconcile` isn't `nonisolated`, so it already runs on
            // the main actor (inherited from `DownloadManager`'s `@MainActor`), same as
            // `AudioPlayerService` — same-actor access doesn't require hopping.
            let playingId = AudioPlayerService.shared.currentItemId
            // Batch 495 (REVIEW 2026-11-11 D6): was an immediate `removeDownload` per book, with
            // no word to the listener. Now the books wait behind an Undo toast and are removed
            // when it goes (`commitPendingAutoDelete`); a book kept with Undo is skipped.
            let prunedKept = AutoDeletePlan.prunedKept(autoDeleteKept,
                                                       finishedById: serverProgress.compactMapValues(\.isFinished))
            if prunedKept != autoDeleteKept { autoDeleteKept = prunedKept; saveAutoDeleteKept() }
            let finished = AutoDeletePlan.candidates(
                downloaded: downloadedItems,
                serverFinished: Set(serverProgress.filter { $0.value.isFinished == true }.keys),
                playingId: playingId, kept: autoDeleteKept,
                alreadyPending: Set(pendingAutoDelete.map(\.id)),
                pinned: keptDownloads)   // Batch 499 (F21)
            scheduleAutoDelete(finished)
        }
        // Batch 499 (F21): remember when each finished download finished, then apply the storage cap.
        if Self.sweepScopeUnchanged(entry: entryScope, current: currentScopeKey()) {
            serverFinishedStamps = serverProgress.compactMapValues { p in
                p.isFinished == true ? Double(p.finishedAt ?? p.lastUpdate ?? 0) : nil
            }
            enforceStorageCap()
        }
    }

    /// Polish pass (DL-6): "Ask Me Later". Clears the pending prompt and stops `reconcile`
    /// re-raising it until either side's position or timestamp changes. Does not push or
    /// pull anything.
    func snoozeConflict(itemId: String) {
        if let stamp = lastRaisedConflicts[itemId] ?? pendingProgressConflict.flatMap({ $0.itemId == itemId ? $0.stamp : nil }) {
            snoozedConflicts[itemId] = stamp
        }
        if pendingProgressConflict?.itemId == itemId { pendingProgressConflict = nil }
    }

    /// Resolves a progress conflict in the direction the user picked. `keepLocal`
    /// pushes this device's position to the server (same request `reconcile`'s normal
    /// "local is newer" branch makes); otherwise pulls the server's position down into
    /// the local manifest. Either way, the conflict is cleared so it stops blocking that
    /// book's normal reconciliation on the next pass.
    ///
    /// Fix 2.1 (REVIEW-2026-09-09.md): takes the `conflict` as a **parameter** rather
    /// than re-reading `pendingProgressConflict`. SwiftUI's `.alert(_:isPresented:
    /// presenting:)` nils the presented value through its `isPresented` setter
    /// *synchronously* as the alert dismisses — before the `Task` a button action spawns
    /// ever gets to run — so the old `guard let conflict = pendingProgressConflict else
    /// { return }` always bailed out and both "Keep This Device" and "Use Server" were
    /// silent no-ops, with the same prompt returning on the next reconcile. The alert's
    /// button closures already receive the exact `conflict` they were built for, so
    /// passing it in removes the shared-state read entirely.
    ///
    /// The clear is conditional on `pendingProgressConflict` still being *this*
    /// conflict rather than unconditional: by the time this runs it is normally already
    /// nil (dismissal), and a `reconcile` pass that landed in between could have
    /// legitimately queued a *different* book's conflict into the single slot. Nilling
    /// that unconditionally would swallow a prompt the user never saw.
    func resolveProgressConflict(_ conflict: ProgressConflict, keepLocal: Bool) async {
        if pendingProgressConflict?.itemId == conflict.itemId {
            pendingProgressConflict = nil
        }
        if !keepLocal {
            // Review Medium 15 (30 October 2026): Use Server answers the held-back queue
            // entry too; left queued, it lingered as a phantom pending sync.
            await PendingProgressQueue.shared.discardAudioEntry(itemId: conflict.itemId, scope: currentScopeKey())
        }
        if keepLocal {
            let progress = conflict.duration > 0 ? min(conflict.localTime / conflict.duration, 1.0) : 0
            // Fix 2.2: was a bare `try?`, so choosing "Keep This Device" while offline
            // (the single most likely moment to be asked this question) threw the choice
            // away silently and let the next reconcile re-raise the same prompt. Now the
            // position lands in `PendingProgressQueue` — the same queue
            // `AudioPlayerService` uses for a failed live sync, flushed on connectivity
            // restore/foreground — and the failure is surfaced through `downloadError`,
            // which `MainTabView` already presents as a toast. `downloadError` rather
            // than a new channel: it's this type's one existing user-visible error
            // surface, and this is an explicit user action, not a background sweep.
            //
            // Scope captured synchronously before the `await`, per
            // `PendingProgressQueue`'s documented contract.
            let scope = currentScopeKey()
            // `conflictResolved: true` — the user has answered this exact divergence, so
            // the queued retry must not be held back by
            // `AudioPlayerService.flushPendingProgress`'s hold-back (which exists for
            // positions nobody has decided on yet), and `reconcile` above must not re-ask
            // while it's still queued. A *later* server write still wins over it; see
            // `PendingProgressQueue.disposition`.
            let entry = PendingProgressQueue.Entry(
                scope: scope, itemId: conflict.itemId, currentTime: conflict.localTime,
                duration: conflict.duration, updatedAt: Date().timeIntervalSince1970,
                conflictResolved: true)
            do {
                try await AudiobookshelfAPI.shared.updateProgress(
                    libraryItemId: conflict.itemId,
                    progress: progress,
                    currentTime: conflict.localTime,
                    duration: conflict.duration,
                    isFinished: false,
                    expectedScope: scope   // Review 5 Low (Keep scope)
                )
            } catch is AccountChangedError {
                // Review 6 Low (Keep This Device toast): account switched mid-push; the
                // queued entry is fine and "couldn't reach the server" would be wrong.
                await PendingProgressQueue.shared.record(entry)
            } catch {
                ShelfLog.error(.sync, "Couldn't push the kept position for \(conflict.itemId); queued for retry: \(error.localizedDescription)")
                await PendingProgressQueue.shared.record(entry)
                downloadError = String(localized: "Couldn\u{2019}t reach the server — this device\u{2019}s position for \u{201C}\(conflict.title)\u{201D} will be sent when you\u{2019}re back online.", comment: "%@ is the book title")
            }
        } else if var book = manifest(for: conflict.itemId) {
            book.currentTime = conflict.serverTime
            book.lastUpdate = Date().timeIntervalSince1970 * 1000
            withCacheLock { manifests[conflict.itemId] = book }
            writeManifest(book, for: conflict.itemId)
        }
    }
}
