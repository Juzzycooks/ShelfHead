// Session recovery (reopening a lost session), flushProgress() and the awaitable
// in-flight write tracking.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import UIKit

extension AudioPlayerService {
    // MARK: - Session recovery (REVIEW-2026-09-09 remaining, item 2)

    /// Whether a failed `syncSession` means the session itself is gone server-side (as
    /// opposed to the network being down), and so should be reopened.
    ///
    /// The bug this addresses: an Audiobookshelf restart drops every in-memory playback
    /// session. From then on **every** sync for the current listen 404s, `closeSession()`
    /// is a `try?` that also 404s, and `timeListened` — the only thing that feeds the
    /// server's listening stats, streaks and daily goal — is never delivered at all, while
    /// the position keeps syncing perfectly well through `/api/me/progress`. Nothing in
    /// the UI is wrong, so nothing prompts anyone to restart playback; the listening time
    /// is simply never recorded.
    ///
    /// Only a definite server-side "this session doesn't exist" qualifies. Audiobookshelf
    /// answers 404 for an unknown session id; 400 is included because a malformed/expired
    /// session id is rejected there by some versions. Everything else — a timeout, a DNS
    /// failure, a 5xx, a 401 (which `AudiobookshelfAPI.send` has already refreshed and
    /// retried once by the time it surfaces) — is a transient failure where the existing
    /// queue-and-retry behaviour is right and reopening would be noise.
    ///
    /// `offline-` sessions are excluded belt-and-braces: `syncProgress()` returns before
    /// the network call for those, so this can't be reached with one, and an offline
    /// session has no server counterpart to reopen in any case.
    nonisolated static func shouldReopenSession(after error: Error, sessionId: String) -> Bool {
        guard !sessionId.hasPrefix("offline-") else { return false }
        guard let apiError = error as? APIError else { return false }
        switch apiError {
        case .notFound:
            return true
        case .httpError(let code):
            return code == 400
        case .invalidURL, .invalidResponse, .unauthorized, .forbidden,
             .serverError, .decodingError:
            return false
        }
    }

    /// Rate-limits the reopen so a server that 404s a freshly created session too (an item
    /// deleted server-side, a proxy swallowing `/play`) can't produce one `/play` request
    /// per failed sync forever. The periodic sync runs every 30s, so a 60s floor means at
    /// most one attempt every other sync, and a burst of syncs triggered by
    /// pause/seek/background can only ever produce one.
    nonisolated static func shouldAttemptSessionReopen(
        now: Date, lastAttemptAt: Date?, minInterval: TimeInterval = 60
    ) -> Bool {
        guard let lastAttemptAt else { return true }
        return now.timeIntervalSince(lastAttemptAt) >= minInterval
    }

    /// The `timeListened` that must roll into the next sync after one failed.
    ///
    /// `syncProgress()` zeroes `timeListenedSinceSync` in its synchronous prologue (so a
    /// successful sync can't double-count time that accrued while it was in flight), which
    /// means a failure has to put it back or the window is lost outright. With a session
    /// that has gone invalid server-side this is no longer a one-off: every sync fails, so
    /// this accumulator is the *only* thing carrying the whole listen forward to whatever
    /// session finally accepts it.
    ///
    /// Non-finite and negative inputs are dropped rather than propagated — the running
    /// total is incremented from an `AVPlayer` time observer, and a single NaN would
    /// poison every subsequent sync's `timeListened` (and, through it, the server's stats)
    /// with no way back short of a book change.
    nonisolated static func carryForwardTimeListened(pending: Double, failed: Double) -> Double {
        let safePending = (pending.isFinite && pending > 0) ? pending : 0
        let safeFailed = (failed.isFinite && failed > 0) ? failed : 0
        return safePending + safeFailed
    }

    /// Asks the server for a fresh playback session for the book that's already playing,
    /// and adopts its id for syncing/closing. Does **not** touch the audio: nothing about
    /// the current `AVPlayer`, its item, or the resume position changes.
    func reopenPlaybackSession(replacing failedSessionId: String) {
        // The book may have changed (or stopped) between the failed sync and this hop.
        guard let session = currentSession, session.id == failedSessionId,
              let itemId = currentItemId else { return }
        // A podcast episode's session comes from a different endpoint
        // (`startPlaybackSession(itemId:episodeId:)`) and `PlaybackSession` carries no
        // episode id to rebuild it from, so reopening one would silently create a session
        // for the wrong thing. Fall back to the existing behaviour for podcasts.
        guard session.mediaType != "podcast" else { return }
        guard Self.shouldAttemptSessionReopen(now: Date(), lastAttemptAt: lastSessionReopenAt) else { return }
        lastSessionReopenAt = Date()

        trackWrite(Task { [weak self] in
            guard let fresh = try? await AudiobookshelfAPI.shared.startPlaybackSession(itemId: itemId) else {
                ShelfLog.error(.sync, "Couldn't reopen the playback session for \(ShelfLog.redact(itemId)); progress still syncs, listening time for this stretch won't be recorded")
                return
            }
            self?.adoptReopenedSession(fresh, replacing: failedSessionId)
        })
    }

    /// Swaps in the reopened session's **id** while keeping every other field of the
    /// session that's actually playing.
    ///
    /// Deliberately not `currentSession = fresh`: the live session's `audioTracks`,
    /// `chapters` and `duration` are what `assetURL(forTrackAt:)`, `TrackTimeline`, the
    /// chapter list and the scrubber are all built against right now. A server that
    /// re-transcodes, re-orders or re-derives any of those between the two `/play` calls
    /// would otherwise change the shape of the book underneath a playing `AVPlayer`. The
    /// id is the only part that was actually stale, so the id is the only part replaced.
    ///
    /// Everything downstream reads the id off `currentSession` — `closeSession()`, the
    /// `offline-` checks in `syncProgress`/`recordFinishedProgress`/`handleStreamFailure`,
    /// and `WatchSessionManager.buildPlaybackState`'s `sessionId` — so this one assignment
    /// is what makes the new session the one they all use.
    private func adoptReopenedSession(_ fresh: PlaybackSession, replacing failedSessionId: String) {
        guard let current = currentSession, current.id == failedSessionId else { return }
        currentSession = PlaybackSession(
            id: fresh.id,
            libraryItemId: current.libraryItemId,
            mediaType: current.mediaType,
            duration: current.duration,
            playMethod: current.playMethod,
            audioTracks: current.audioTracks,
            currentTime: current.currentTime,
            startTime: current.startTime,
            chapters: current.chapters,
            libraryItem: current.libraryItem,
            // Item 11: carried across with the chapter list it describes, so the note
            // under the player's chapter list doesn't disappear when a session is
            // reopened mid-listen.
            droppedChapterCount: current.droppedChapterCount
        )
        ShelfLog.info(.sync, "Reopened the playback session after the server dropped it; listening time resumes on the next sync")
    }

    /// Force an immediate progress write. Called from the app's scenePhase hook
    /// on background/inactive and on termination so we don't rely solely on the
    /// 15s timer (which stops the moment the app is suspended). Wrapped in a
    /// background task so the async write can finish while the app suspends.
    ///
    /// Fix 9.3 (REVIEW-2026-09-09.md): this used to release the background-task
    /// assertion from a fixed `DispatchQueue.main.asyncAfter(deadline: .now() + 5)`,
    /// with no relationship at all to whether the writes had finished — a slow server
    /// or a flaky connection got the app suspended out from under an in-flight sync, and
    /// the identifier was mutated from both the expiration handler and that delayed
    /// block. It now waits on the writes themselves (`drainInFlightWrites()`), and the
    /// identifier lives in a main-actor property with exactly two writers — the
    /// expiration handler and the completion below — both funnelled through
    /// `endProgressFlushBackgroundTask()`, which is idempotent.
    ///
    /// The upper bound is still the expiration handler: the OS gives us a bounded window
    /// and calls it when that runs out, which is the only limit that means anything here.
    func flushProgress() {
        if progressFlushTaskID == .invalid {
            progressFlushTaskID = UIApplication.shared.beginBackgroundTask(withName: "ShelfHeadProgressFlush") { [weak self] in
                // UIKit calls the expiration handler on the main thread, but hop
                // explicitly so that's a fact the compiler checks rather than one this
                // file assumes — and so this and the completion below are serialized
                // against each other on the main actor. `[weak self]` on BOTH closures:
                // Swift 6.4 (#ImplicitStrongCapture) flags a weak inner capture whose
                // outer closure holds `self` strongly by implication — same shape as
                // `startPeriodicSync()`'s timer.
                Task { @MainActor [weak self] in self?.endProgressFlushBackgroundTask() }
            }
        }
        // Both writes are *started* synchronously, exactly as before this fix — only the
        // waiting moved. That matters: `syncProgress()`'s prologue reads the live
        // position and zeroes `timeListenedSinceSync` before it suspends, and this is
        // called from `willTerminate`, where there may be no later main-actor turn in
        // which a deferred prologue could run at all.
        startPendingWrites()
        // Item 24 (REVIEW-2026-09-09-REMAINING.md): `writeSharedPlaybackSnapshot()` now
        // hands its encode+write to a coalesced background queue rather than doing it
        // inline, so the widget's App Group record could otherwise still be in flight
        // when the process is suspended right after this call returns. This is the one
        // caller that actually needs the record durable before that can happen — a brief
        // block here (at most one pending JSON encode + `UserDefaults.set`) is the
        // accepted cost, same trade `syncProgress()`/`flushPendingProgress()` already
        // make on this exact path.
        SharedPlayback.flush()
        // Counted, not a bool: `.inactive` and `.background` arrive back-to-back on a
        // real backgrounding, so two flushes overlap routinely. The first begins the
        // assertion, the last one to finish ends it — otherwise the earlier flush's
        // completion would drop the assertion while the later flush was still writing.
        progressFlushesInFlight += 1
        Task { @MainActor [weak self] in
            await self?.drainInFlightWrites()
            self?.finishProgressFlush()
        }
    }

    private func finishProgressFlush() {
        progressFlushesInFlight = max(0, progressFlushesInFlight - 1)
        guard progressFlushesInFlight == 0 else { return }
        endProgressFlushBackgroundTask()
    }

    /// Idempotent — the whole point of routing both writers through here.
    private func endProgressFlushBackgroundTask() {
        guard progressFlushTaskID != .invalid else { return }
        let id = progressFlushTaskID
        progressFlushTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    // MARK: - Awaitable writes (fix 9.3)

    /// Registers one of those writes. Wrapped around the existing `Task { ... }` at each
    /// progress/session write site in this file rather than replacing it, so the write
    /// bodies — and their captures, isolation and `[weak self]` handling — are untouched.
    ///
    /// Registration always wins the race against the write finishing: the argument's
    /// `Task` is main-actor-isolated by inheritance and we are holding the main actor, so
    /// it cannot have started before this returns.
    @discardableResult
    func trackWrite(_ task: Task<Void, Never>) -> Task<Void, Never> {
        let id = nextWriteID
        nextWriteID += 1
        inFlightWrites[id] = task
        // Reaper, so a long-lived app doesn't accumulate finished handles. Not itself
        // tracked — `drainInFlightWrites()` waits on the real write, not on this.
        Task { @MainActor [weak self] in
            await task.value
            self?.inFlightWrites[id] = nil
        }
        return task
    }

    /// Writes the current position, drains the offline queue, and does not return until
    /// every write either of those started has actually finished.
    ///
    /// This is the awaitable counterpart to `flushProgress()`, for callers that *can*
    /// await — `stopAndFlush()`, and the account-lifecycle paths through it.
    func awaitPendingWrites() async {
        startPendingWrites()
        await drainInFlightWrites()
    }

    /// The synchronous half of a flush: start both writes, capturing the live position
    /// and scope now rather than on some later turn of the main actor. Callers differ
    /// only in whether they then wait for the result.
    private func startPendingWrites() {
        // Review 6 Low (flush): a clip position isn't written within 5 s of a post-mixtape play.
        if !Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync) {
            syncProgress()
        }
        flushPendingProgress()
    }

    /// Waits for every tracked write, in waves — finishing one write can start another
    /// (a failed sync re-queues its listened time; a queue drain records before it
    /// pushes). Capped because "loop until the set is empty" would be unbounded if
    /// writes kept begetting writes; in practice one or two waves is all this takes.
    ///
    /// Tracks what it has already awaited rather than removing entries or waiting for
    /// `trackWrite`'s reaper: the reaper is a separate task, so there is no guarantee it
    /// has run by the time the group below returns, and re-awaiting the same finished
    /// task would otherwise burn a wave and eat into the cap.
    private func drainInFlightWrites(maxWaves: Int = 5) async {
        var awaited = Set<Int>()
        for _ in 0..<maxWaves {
            let wave = inFlightWrites.filter { !awaited.contains($0.key) }
            guard !wave.isEmpty else { return }
            awaited.formUnion(wave.keys)
            await withTaskGroup(of: Void.self) { group in
                for task in wave.values {
                    group.addTask { await task.value }
                }
            }
        }
    }

    /// `stop()`, plus a wait for the writes `stop()` starts.
    ///
    /// `stop()` fires `syncProgress()` and `closeSession()` fire-and-forget and then
    /// synchronously tears the session down, so the account-lifecycle callers — an
    /// account switch, a sign-out — can (and do) clear the token and re-scope downloads
    /// while the final position is still in flight, dropping it. Those callers should
    /// `await stopAndFlush()` instead. Every existing `stop()` caller is unchanged; this
    /// is purely additive, so adopting it is a separate, reviewable change.
    func stopAndFlush() async {
        stop()
        await awaitPendingWrites()
    }
}
