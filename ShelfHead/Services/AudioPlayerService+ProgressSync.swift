// Periodic progress sync, Listen Together (SharePlay), mixtape suppression and
// syncProgress().
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation
import GroupActivities

extension AudioPlayerService {
    // MARK: - Progress Sync

    func startPeriodicSync() {
        stopPeriodicSync()
        // 30s rather than the original 15s — halves how often this wakes the network
        // radio to push progress to a self-hosted server during a long uninterrupted
        // listen, at the cost of a slightly larger worst-case progress-loss window if
        // the app were killed outright. That trade-off is reasonable because the
        // immediate syncs on pause/stop/backgrounding/seek/session-close (see call
        // sites of `syncProgress()`/`flushProgress()`) already cover the common cases
        // where losing more than a few seconds of progress would actually matter.
        // `Timer`'s closure isn't proven main-actor-isolated by the compiler either
        // (same reasoning as the time observer above), even though `Timer.scheduledTimer`
        // always fires on the run loop it was scheduled from (main, here).
        syncTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncProgress()
            }
        }
    }

    func stopPeriodicSync() {
        syncTimer?.invalidate()
        syncTimer = nil
    }

    // MARK: - Listen Together (Batch 456)

    /// Joins `session`'s playback coordination to the current AVPlayer (now, or when it exists).
    /// Generic so this file doesn't depend on the activity type.
    func attachGroupSession<A: GroupActivity>(_ session: GroupSession<A>) {
        coordinationAttach = { $0.coordinateWithSession(session) }
        isCoordinatingPlayback = true
        applyPlaybackCoordination()
    }

    /// Ends coordination bookkeeping. The session's own `leave()`/`end()` is what actually stops
    /// the coordinator following the group; the delegate is dropped so identifiers are default.
    func detachGroupSession() {
        coordinationAttach = nil
        isCoordinatingPlayback = false
        player?.playbackCoordinator.delegate = nil
    }

    /// Group-driven move to another file of the current book (no-op when already there).
    func coordinatedMoveToTrack(_ index: Int) {
        guard isCoordinatingPlayback, index != currentTrackIndex,
              let tracks = currentSession?.audioTracks, index >= 0, index < tracks.count else { return }
        currentTrackIndex = index
        loadAndPlayTrack(at: index, autoPlay: isPlaying)
    }

    func applyPlaybackCoordination() {
        guard let attach = coordinationAttach, let player else { return }
        let coordinator = player.playbackCoordinator
        coordinator.delegate = coordinationIdentifiers
        attach(coordinator)
    }

    func registerCoordinationIdentifier(for item: AVPlayerItem, trackIndex: Int) {
        guard let itemId = currentItemId else { return }
        coordinationIdentifiers.set(ListenTogetherIdentifier.encode(itemId: itemId, trackIndex: trackIndex), for: item)
    }

    nonisolated static let mixtapeResumeListenThreshold = 5.0

    /// Review 5 Medium 3: the last track ending while suppressed (a mixtape clip) just pauses.
    nonisolated static func shouldTreatEndAsBookFinished(suppressed: Bool) -> Bool { !suppressed }

    /// Review 5 Low (resumedFromMixtapeClip): a new mixtape or a stop starts clean.
    func clearResumedFromMixtapeClip() { resumedFromMixtapeClip = false }

    /// Review 4 Low (quick play-pause): a pause shortly after resuming from a mixtape clip must
    /// not force-record/sync the clip position. Pure, for tests.
    nonisolated static func shouldSkipPauseRecord(resumedFromMixtapeClip: Bool, listened: Double) -> Bool {
        resumedFromMixtapeClip && listened < mixtapeResumeListenThreshold
    }

    /// Review 7 Medium 1: once this much real listening has happened the player is no longer at the clip
    /// position, so the flag clears. Pure, for tests.
    nonisolated static func shouldClearMixtapeResume(resumedFromMixtapeClip: Bool, listened: Double) -> Bool {
        resumedFromMixtapeClip && listened >= mixtapeResumeListenThreshold
    }

    /// Review 7 Medium 2: a target-based sleep timer (chapter / end of book) belongs to the book it
    /// was armed in; a plain countdown carries over. Pure, for tests.
    nonisolated static func shouldCancelSleepOnItemChange(option: SleepTimerOption, oldItemId: String?, newItemId: String?) -> Bool {
        guard oldItemId != newItemId else { return false }
        switch option {
        case .endOfChapter, .chapters, .endOfBook: return true
        case .off, .minutes: return false
        }
    }

    /// Review 7 Low (clip smart rewind): a mixtape clip seek isn't a resume, so no smart rewind.
    func clearPausedAtForClipSeek() { pausedAt = nil }

    /// Review 3 High 3: the suppression flag after a play or a session load. Only the mixtape
    /// itself keeps it; any other action clears it. Pure, for tests.
    nonisolated static func suppressionAfterExplicitAction(mixtapeDriving: Bool, suppressed: Bool) -> Bool {
        mixtapeDriving ? suppressed : false
    }

    /// Polish pass (PB-10): whether the termination save should write. Same guards as
    /// `syncProgress()` (no bogus position before the resume seek lands, nothing for a
    /// suppressed mixtape clip) plus "is a book loaded". Pure for tests.
    nonisolated static func shouldSaveLocalProgressOnTerminate(
        hasItem: Bool, isDownloaded: Bool, suppressed: Bool,
        hasReachedResumePosition: Bool, currentTime: Double
    ) -> Bool {
        hasItem && isDownloaded && !suppressed && hasReachedResumePosition && currentTime > 1
    }

    /// Synchronous and local only: the download manifest (`updateLocalProgress` is
    /// `nonisolated`, in-memory cache under a lock plus an atomic file write). No network
    /// and no actor hops — `PendingProgressQueue` is an actor, so it can't be written
    /// synchronously here. Streamed books keep their last queued/synced position.
    func saveLocalProgressForTermination() {
        guard let itemId = currentItemId else { return }
        guard Self.shouldSaveLocalProgressOnTerminate(
            hasItem: true,
            isDownloaded: DownloadManager.shared.isDownloaded(itemId: itemId),
            suppressed: suppressProgressSync
                || Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync),
            hasReachedResumePosition: hasReachedResumePosition,
            currentTime: currentTime) else { return }
        DownloadManager.shared.updateLocalProgress(itemId: itemId, currentTime: currentTime)
    }

    func syncProgress() {
        guard let session = currentSession else { return }
        guard !suppressProgressSync else { return }
        // Review 7 Medium 1: the player is still at the clip position for the first seconds after a post-mixtape play.
        guard !Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync) else { return }

        // Don't sync a bogus position: before the resume seek has landed, or a
        // near-zero time while a real position exists. This was wiping server progress.
        guard hasReachedResumePosition, currentTime > 1 else { return }

        let listened = timeListenedSinceSync
        timeListenedSinceSync = 0

        // Capture values now so the async task doesn't race the main-thread state.
        let ct = currentTime
        let dur = duration
        let itemId = currentItemId
        // Captured here too, alongside `ct`/`dur`/`itemId`, and not a moment later —
        // see `currentProgressScope()`'s doc comment for why that timing matters.
        let scope = Self.currentProgressScope()

        if let itemId {
            CloudPositionStore.shared.record(itemId: itemId, currentTime: ct, duration: dur)
            onProgressSynced?(itemId, ct, dur)
        }

        // Always keep local resume position current (works offline).
        if let itemId, DownloadManager.shared.isDownloaded(itemId: itemId) {
            DownloadManager.shared.updateLocalProgress(itemId: itemId, currentTime: ct)
        }

        // Offline sessions have no server session to sync to — but the position still
        // has to reach the server eventually.
        //
        // Fix 2.4 (REVIEW-2026-09-09.md): this used to be a bare early return, so a
        // whole offline listen was recorded *only* into the download manifest. The
        // manifest is the right resume source (it's what plays offline, and
        // `updateLocalProgress` above keeps it current), but it is not a sync channel:
        // nothing drains it to the server. The only thing that got the position back up
        // was `DownloadManager.reconcile`'s push branch on the next library refresh, and
        // that same batch of fixes found *that* push silently swallowed its own failures
        // (fix 2.2) and, before fix 2.3, usually didn't run at all because the offline
        // listening was misread as a conflict. Recording into `PendingProgressQueue` here
        // gives an offline listen the same durable, retried path a failed online sync has
        // always had, independent of reconcile.
        //
        // No double-recording when online: this branch returns, and the online path below
        // records its own entry exactly once inside the `Task`. Both use the same
        // `scope`, captured synchronously above (see `currentProgressScope()`), and the
        // same `dur > 0` gate as the online copy (NEW-9). Re-recording the same item
        // every 30s is by design — the queue is keyed by `"scope|itemId"`, so a newer
        // position replaces the older one rather than piling up.
        if session.id.hasPrefix("offline-") {
            guard let itemId, dur > 0 else { return }
            let entry = PendingProgressQueue.Entry(
                scope: scope, itemId: itemId, currentTime: ct, duration: dur,
                updatedAt: Date().timeIntervalSince1970)
            trackWrite(Task { [weak self] in
                await PendingProgressQueue.shared.record(entry)
                // Batch 499 (REVIEW 2026-11-11 F6): the listening time too, so it reaches the server's stats.
                await OfflineListeningStore.shared.record(
                    scope: scope, itemId: itemId, currentTime: ct, duration: dur, listened: listened)
                self?.refreshPendingProgressCount()
            })
            return
        }

        trackWrite(Task { [weak self] in
            // Queue the position BEFORE the network write, so a suspend/termination that
            // kills this task mid-flight can't lose the final position. Cleared on success
            // — but only if nothing newer raced in while the write was in flight (the
            // `ifNotNewerThan` guard); otherwise flushPendingProgress reconciles it later.
            var entry: PendingProgressQueue.Entry?
            // NEW-9 (follow-up review, 14 Aug 2026): don't queue an offline-retry
            // entry with `duration <= 0` — an unknown duration gives any later
            // consumer of this queued entry (e.g. a future resume path that clamps
            // against it) nothing reliable to clamp against, which is exactly the
            // class of bug the `startOffset` fix above addresses for the live
            // resume path. The live server sync call just below is unaffected and
            // still runs either way; this only skips the *offline fallback copy*.
            if let itemId, dur > 0 {
                let e = PendingProgressQueue.Entry(
                    scope: scope, itemId: itemId, currentTime: ct, duration: dur,
                    updatedAt: Date().timeIntervalSince1970)
                await PendingProgressQueue.shared.record(e)
                entry = e
                // Not published here: this write-ahead copy is cleared a moment later on
                // success, and publishing it flashed the "waiting to sync" pill (and
                // shifted every tab down by its height) on each pause. The count is
                // published below once the entry is known to be left behind.
            }
            do {
                try await AudiobookshelfAPI.shared.syncSession(
                    sessionId: session.id,
                    currentTime: ct,
                    timeListened: listened,
                    duration: dur
                )
                if let itemId, let entry {
                    await PendingProgressQueue.shared.clear(
                        itemId: itemId, scope: scope, ifNotNewerThan: entry.updatedAt)
                    self?.refreshPendingProgressCount()
                }
            } catch {
                ShelfLog.error(.sync, "Progress sync failed; queued for retry: \(error.localizedDescription)")
                self?.refreshPendingProgressCount()
                // Decided here, synchronously, while the `error` value is still in hand —
                // an `Error` existential isn't `Sendable`, so what crosses into the hop
                // below is a plain `Bool`, not the error itself.
                let reopen = Self.shouldReopenSession(after: error, sessionId: session.id)
                // The position is retried via the pending-progress queue, but
                // `timeListenedSinceSync` was already zeroed above — without this,
                // this window's listened time would just be discarded outright
                // instead of rolling into the next successful sync.
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.timeListenedSinceSync = Self.carryForwardTimeListened(
                        pending: self.timeListenedSinceSync, failed: listened)
                    if reopen { self.reopenPlaybackSession(replacing: session.id) }
                }
            }
        })
    }
}
