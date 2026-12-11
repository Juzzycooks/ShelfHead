// The periodic time observer, track advance, finishing a book and Now Playing
// republish decisions.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation
import UIKit

extension AudioPlayerService {
    // MARK: - Time Observer

    func setupTimeObserver() {
        removeTimeObserver()
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        // `addPeriodicTimeObserver`'s closure type isn't proven main-actor-isolated by
        // the compiler even though we pass `queue: .main` — Swift 6 can't see through
        // `DispatchQueue` scheduling the way it can `Task { @MainActor in }`.
        //
        // Bug fix (17 Aug 2026): this used to hop via `Task { @MainActor in ... }`,
        // which — unlike a plain main-queue dispatch — doesn't run synchronously; it
        // enqueues onto the cooperative executor and runs on a *later* run-loop turn.
        // This fires every 0.5s of book time (so every 0.25s of wall-clock time at 2x
        // speed), and the scrubber's displayed position is driven straight off
        // `currentTime`, so that extra scheduling hop showed up as visible stutter/lag
        // in the scrubber — the "glitchy" feel reported after CRIT-3. `queue: .main`
        // already *guarantees* AVFoundation calls this closure synchronously on the
        // main thread, so `MainActor.assumeIsolated` (assert-and-run-synchronously,
        // rather than Task's enqueue-and-run-later) is the correct tool here: it
        // satisfies the same Swift 6 concurrency check without reintroducing the hop.
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.updateCurrentTime(time)
            }
        }
    }

    private func updateCurrentTime(_ cmTime: CMTime) {
        guard let tracks = currentSession?.audioTracks,
              currentTrackIndex < tracks.count else { return }

        // While resuming, ignore the player's pre-seek position (0) so we don't flash
        // back to the start before the seek to the resume point has landed.
        guard hasReachedResumePosition else { return }

        let trackTime = cmTime.seconds
        let trackStart = tracks[currentTrackIndex].startOffset ?? 0
        currentTime = trackStart + trackTime
        // `addPeriodicTimeObserver(forInterval:)`'s interval is on the player's media
        // timeline, not wall-clock time — at 2x speed the observer fires every 0.5s of
        // *book* time, which is only ~0.25s of real elapsed time. Audiobookshelf's
        // "time listened" stat (streaks, year-in-review) is wall-clock listening time,
        // so dividing by rate (not multiplying) is what makes this correct at every
        // speed: 0.5s of book time took 0.5/rate seconds of the user's actual time.
        // Review 5 Medium 2: clip listening isn't the book's listening time.
        if !suppressProgressSync { timeListenedSinceSync += 0.5 / Double(playbackRate) }
        // Review 7 Medium 1: real listening since the post-mixtape play ends the clip-position guard
        // (periodic syncs zero the counter, so it must clear before they can).
        if Self.shouldClearMixtapeResume(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync) {
            resumedFromMixtapeClip = false
        }
        // Batch 422: how far the listener has actually heard (spoiler bound for transcript
        // features). Only while playing, so a scrub ahead doesn't count; writes every 10 s.
        if isPlaying, let itemId = currentItemId {
            TranscriptionCenter.shared.noteListeningPosition(itemId: itemId, time: currentTime)
        }

        // Keep the App Group snapshot's `updatedAt` fresh during long uninterrupted
        // playback (no seeks/pauses to otherwise trigger a write). The widget uses
        // staleness here to detect "the app that would be updating this was closed" —
        // without this periodic touch, a snapshot written once at track-start would
        // look just as stale during totally normal, still-playing 20-minute chapters
        // as it does after the app was actually force-quit, and the widget couldn't
        // tell the difference. Deliberately NOT calling reloadWidgetsThrottled() here:
        // the widget's own pre-generated timeline entries already extrapolate progress
        // forward without needing a reload (see M1); this is only about keeping the
        // freshness timestamp honest.
        if isPlaying, Date().timeIntervalSince(lastSharedPlaybackTouchAt) >= 20 {
            lastSharedPlaybackTouchAt = Date()
            writeSharedPlaybackSnapshot()
        }

        // Sustained playback clears the stream-recovery counter so a later token
        // expiry can recover again (without allowing a tight fail/reload loop).
        if streamRecoveryAttempts > 0, let last = lastStreamRecoveryAt,
           Date().timeIntervalSince(last) > 60 {
            streamRecoveryAttempts = 0
        }

        // Fire the near-end hook once so the next queued book can be prefetched.
        // Review 6 Low (near end): a mixtape clip's end isn't the book's end.
        if !suppressProgressSync, !hasFiredNearEnd, duration > 0, (duration - currentTime) <= 20 {
            hasFiredNearEnd = true
            onNearEnd?()
        }

        // Light haptic when the chapter boundary is crossed during playback. Only on a
        // real transition (not the first chapter of a book), and gated by the setting.
        if isPlaying, SettingsStore.chapterHapticsEnabled {
            let chapterId = currentChapter?.id
            if let chapterId, let last = lastHapticChapterId, chapterId != last {
                Haptics.impact(.light)
            }
            lastHapticChapterId = chapterId
        }

        // Auto-skip publisher intro/outro chapters ("Opening Credits", "Also by this
        // author", etc. — see `Chapter.looksLikeIntroOrOutro`). Off by default (see
        // `SettingsStore.autoSkipIntroOutroEnabled`). Guarded by `lastAutoSkippedChapterId`
        // so this only fires once per chapter per playthrough — without it, seeking
        // backward into an already-skipped chapter (e.g. from the chapter list, or the
        // jump-back pill) would immediately bounce forward again.
        //
        // Batch 399: a book with timed chapter trims (`ChapterSkip`, its own or the
        // global default) uses those *instead* of title matching — the two would
        // otherwise fight over the same boundaries.
        let chapterSkip = currentItemId.map { SettingsStore.resolvedChapterSkip(forItem: $0) } ?? .off
        let previousSkipTickTime = chapterSkipLastTickTime
        chapterSkipLastTickTime = currentTime
        if isPlaying, chapterSkip.isActive,
           let target = Self.chapterSkipTarget(chapters: chapters, previousTime: previousSkipTickTime,
                                               currentTime: currentTime, skip: chapterSkip) {
            // An "end of chapter" sleep timer means the end the listener actually
            // hears: stop here rather than jump into the next chapter and then pause.
            if let sleepTarget = sleepTargetTime, sleepTarget <= (currentChapter?.end ?? 0) + 0.5,
               target > sleepTarget {
                pause()
                noteSleepTimerFired()
                cancelSleepTimer()
                publishControlState()
                return
            }
            seek(to: target)
        } else if isPlaying, !chapterSkip.isActive, SettingsStore.autoSkipIntroOutroEnabled,
           let chapter = currentChapter, chapter.looksLikeIntroOrOutro,
           chapter.id != lastAutoSkippedChapterId {
            lastAutoSkippedChapterId = chapter.id
            // A hair past the boundary rather than exactly on it, so this doesn't land
            // back on the same chapter due to floating-point/observer-interval slop.
            seek(to: chapter.end + 0.05)
        }

        // Republish Now Playing when playback has simply crossed a chapter boundary —
        // the fix for "CarPlay/lock screen sticks at 0:00 remaining with a full bar
        // until I stop/start or skip" (see `shouldRepublishNowPlaying`). Placed AFTER
        // the auto-skip block on purpose: that block's `seek(to:)` already republishes
        // for the chapter it lands in, so by the time we get here there's nothing owed
        // and we don't write MPNowPlayingInfoCenter twice in the same tick.
        //
        // Cheap on the tick: an `Int?` comparison against the last published id, so
        // this is a no-op on all but the single tick that crosses a boundary — it is
        // NOT gated on `isPlaying` or on any setting, because the staleness is just as
        // visible if a boundary is crossed by something other than ordinary playback.
        //
        // `updateNowPlaying()` also fires `writeSharedPlaybackSnapshot()`,
        // `reloadWidgetsThrottled()` and `updateHandoffActivity()`. All three are fine
        // to run here: a chapter boundary is a genuinely meaningful moment for all of
        // them (the widget/Handoff position really did move on), it happens once per
        // chapter rather than per tick, and the widget reload is coalesced to at most
        // once every 5s by `reloadWidgetsThrottled()` regardless.
        if Self.shouldRepublishNowPlaying(
            lastPublishedChapterId: lastPublishedChapterId,
            currentChapterId: currentChapter?.id
        ) {
            updateNowPlaying()
        }

        // Chapter-based sleep timer (end of chapter, or +N chapters): pause when we
        // reach the precomputed target time.
        if let target = sleepTargetTime {
            sleepTimerRemaining = target - currentTime
            applySleepFade()
            if sleepTimerRemaining <= 0.5 {
                pause()
                noteSleepTimerFired()
                cancelSleepTimer()
                publishControlState()
            }
        }

        // Safety net only: the real advance happens on AVPlayerItem.didPlayToEndTime (see
        // setupNotifications), so we never cut a track short. This fallback catches the rare
        // case where that notification doesn't arrive — it uses no early margin (>= duration)
        // so it can't clip, and the isAdvancingTrack guard prevents a double advance/skip.
        if !isAdvancingTrack,
           let trackDuration = tracks[currentTrackIndex].duration,
           trackDuration > 0, trackTime >= trackDuration {
            isAdvancingTrack = true
            DispatchQueue.main.async { [weak self] in self?.moveToNextTrack() }
        }
    }

    func moveToNextTrack() {
        guard let tracks = currentSession?.audioTracks else { return }
        let nextIndex = currentTrackIndex + 1

        if nextIndex < tracks.count {
            let wasPlaying = isPlaying
            currentTrackIndex = nextIndex
            loadAndPlayTrack(at: nextIndex, autoPlay: wasPlaying)
        } else {
            // Finished all tracks
            // Review 5 Medium 3: a mixtape clip ending at the book's end isn't the listener finishing it.
            if Self.shouldTreatEndAsBookFinished(suppressed: suppressProgressSync) == false {
                isAdvancingTrack = false   // Review 6 High 1: don't leave the advance guard stuck
                pause()
                return
            }
            pause()
            syncProgress()
            // Deterministically mark the book finished rather than relying on the
            // server's completion threshold.
            recordFinishedProgress()
            // Don't offer this book for resume on next launch — it's complete.
            // Batch 507: and keep it cleared — the end-of-book sleep timer's
            // `publishControlState()` below used to write it straight back.
            finishedSnapshotItemId = currentItemId
            SharedPlayback.write(nil)
            if sleepAtEndOfBook {
                // "End of book" sleep timer: stop here, do NOT roll into Up Next.
                cancelSleepTimer()
                publishControlState()
            } else {
                // Let the queue (if any) advance to the next book.
                onPlaybackFinished?()
            }
        }
    }

    /// Where an explicit, out-of-band "mark finished" call originated. Distinct from
    /// natural end-of-book completion (`moveToNextTrack`, above), which has its own
    /// long-standing autoplay decision (`sleepAtEndOfBook` / `onPlaybackFinished`) and
    /// doesn't go through `markCurrentBookFinished(source:)` at all — this enum exists
    /// only to label the sources that close out a book *without* having actually played
    /// it to the end.
    enum FinishSource: String {
        case watch
        case carPlay
        case siri
        case library   // Review 5 Medium 6: Book Detail / Library mark on the loaded book
    }

    /// Explicitly closes out the current book as finished from an out-of-band trigger —
    /// today only the Watch's "Mark as Finished" (see `WatchSessionManager.handle`), with
    /// `.carPlay`/`.siri` reserved for future equivalents.
    ///
    /// This replaces an earlier approach where the Watch handler faked completion by
    /// calling `pause()` then `seek(to: player.duration)`, hoping to trigger the exact
    /// same code path `moveToNextTrack()` uses on natural completion. That trick was
    /// fragile in a way that was never actually exercised end-to-end: `seek(to:)` only
    /// acts when it finds a track whose window satisfies `time < trackStart +
    /// trackDuration` — for `time == duration` on the last track that comparison is
    /// false by construction (duration IS that track's end), so the seek silently
    /// matched no track and did nothing. It was depending entirely on
    /// `updateCurrentTime`'s safety-net check (`trackTime >= trackDuration`) to notice a
    /// position the player was never actually moved to, and that check only runs from
    /// the periodic time observer — which stops firing the moment `pause()` (called
    /// first) takes effect. In practice the "mark finished" button could easily do
    /// nothing at all.
    ///
    /// Performs the same closing-out steps `moveToNextTrack()` takes on natural
    /// completion: stop playback, sync/record the finished progress (server + local
    /// manifest), stop offering the book for resume, and refresh every Now Playing
    /// surface (lock screen/widget/CarPlay/Watch) via `updateNowPlaying()`. Deliberately
    /// does **not** call `onPlaybackFinished` (the Up Next autoplay hook — wired only
    /// from `moveToNextTrack`'s natural-completion branch): a user tapping "Mark as
    /// Finished" on the Watch is explicitly closing out *this* book, not asking
    /// ShelfHead to start playing the next queued one on their behalf. Autoplay firing
    /// as a side effect of an explicit "I'm done with this" action — especially one
    /// confirmed via a destructive-styled confirmation dialog — would be surprising and
    /// working against what the user just told the app they wanted.
    func markCurrentBookFinished(source: FinishSource) {
        guard currentSession != nil, currentItemId != nil else { return }
        // Order matches moveToNextTrack(): stop the audio and flush whatever position
        // was actually reached before overwriting it with the finished state below.
        // Review 6 Low (finish race): the library's finished PATCH already succeeded; position syncs
        // with the old position (pause's final sync, or ours) would race it.
        skipPositionWriteOnPause = source == .library
        pause()
        skipPositionWriteOnPause = false
        if source != .library { syncProgress() }
        recordFinishedProgress()
        // Don't offer this book for resume on next launch — it's complete.
        // Batch 507: and keep it cleared — `updateNowPlaying()` below used to write the
        // finished book's snapshot straight back (widgets/Control Centre showed it in progress).
        finishedSnapshotItemId = currentItemId
        SharedPlayback.write(nil)
        // Refresh lock screen / widget / CarPlay / Watch snapshot to reflect playback
        // having stopped — mirrors what pause()/moveToNextTrack already trigger, so the
        // Watch-initiated completion looks identical everywhere else to a natural one.
        updateNowPlaying()
        ShelfLog.info(.playback, "Marked book finished (source: \(source.rawValue))")
    }

    /// Sends an explicit `isFinished: true` progress update for the current book. For
    /// offline sessions it queues the finished state (flushed when back online) and
    /// updates the local manifest. Shared by natural completion (`moveToNextTrack`) and
    /// explicit out-of-band completion (`markCurrentBookFinished(source:)`).
    private func recordFinishedProgress() {
        guard let itemId = currentItemId else { return }
        let dur = duration > 0 ? duration : currentTime
        guard dur > 0 else { return }
        // Batch 428: a finished book counts as heard to the end, so transcript features
        // (recap, search) aren't held back by a frontier left short of the last segment.
        TranscriptStore.raiseHighWater(dur, itemId: itemId)
        // Captured synchronously, on the main actor, before any `await` — this is what
        // pins the queued entry to whichever account was actually active when the book
        // was finished (ARCH-3; see `PendingProgressQueue`'s doc comment for the bug this
        // closes if the scope were instead read later, inside the suspended `Task`).
        let scope = Self.currentProgressScope()
        let entry = PendingProgressQueue.Entry(
            scope: scope, itemId: itemId, currentTime: dur, duration: dur,
            updatedAt: Date().timeIntervalSince1970)
        if let session = currentSession, session.id.hasPrefix("offline-") {
            trackWrite(Task { [weak self] in
                await PendingProgressQueue.shared.record(entry)
                self?.refreshPendingProgressCount()
            })
            DownloadManager.shared.updateLocalProgress(itemId: itemId, currentTime: dur)
        } else {
            // Queue it as pending too, so if the network drops right at the end the
            // finished state is retried by flushPendingProgress rather than lost.
            trackWrite(Task { [weak self] in
                // Published only on failure, like `syncProgress`'s write-ahead copy.
                await PendingProgressQueue.shared.record(entry)
                do {
                    try await AudiobookshelfAPI.shared.updateProgress(
                        libraryItemId: itemId, progress: 1.0,
                        currentTime: dur, duration: dur, isFinished: true,
                        expectedScope: scope)   // Review 4 Low (finished scope)
                    await PendingProgressQueue.shared.clear(
                        itemId: itemId, scope: scope, ifNotNewerThan: entry.updatedAt)
                    self?.refreshPendingProgressCount()
                } catch {
                    // Leave it queued; flushPendingProgress will mark it finished later.
                    self?.refreshPendingProgressCount()
                }
            })
        }
    }

    /// The scope key a progress entry should be queued under, computed the same way as
    /// `DownloadManager.currentScopeKey()` (deliberately kept in sync with it — the two
    /// queues describe the same "which server+account was this for" concept) so a queued
    /// position never gets attributed to the wrong account after a switch. Must always be
    /// called synchronously, before any `await`, by whichever function is capturing a
    /// position to queue — never from inside an already-suspended `Task`.
    static func currentProgressScope() -> String {
        let server = AuthStore.shared.serverURL
        guard !server.isEmpty else { return "unscoped" }
        return DownloadManager.scopeKey(serverURL: server, accountId: AccountStore.currentAccountId ?? "unknown")
    }

    /// Polish pass (PB-3): the rate Now Playing should claim. Zero unless audio is
    /// actually expected to be rendering. Pure for tests.
    nonisolated static func nowPlayingRate(isPlaying: Bool, isBuffering: Bool, playbackRate: Float) -> Double {
        (isPlaying && !isBuffering) ? Double(playbackRate) : 0.0
    }

    /// Whether a Now Playing republish is owed because the chapter changed under us.
    ///
    /// The bug this pins (user report, real device — CarPlay + lock screen): the
    /// values `updateNowPlaying()` publishes are chapter-RELATIVE
    /// (`MPNowPlayingInfoPropertyElapsedPlaybackTime` = `currentTime - chapter.start`,
    /// `MPMediaItemPropertyPlaybackDuration` = the chapter's length), and the system
    /// extrapolates elapsed time forward from the last published pair using the
    /// playback rate rather than asking us again. `updateNowPlaying()` was called on
    /// play/pause/seek/rate/track-change but NOT when playback simply crossed a
    /// chapter boundary, so the extrapolation ran to the published chapter duration
    /// and CLAMPED there — 0:00 remaining, a full progress bar, and a stale chapter
    /// title — until a stop/start or a skip happened to republish. `CPNowPlayingTemplate`
    /// reads the same `MPNowPlayingInfoCenter`, which is why one fix covers CarPlay,
    /// the lock screen, Control Centre and AirPods announcements together.
    ///
    /// `nil` is treated as a real, distinct value on both sides rather than "unknown":
    /// - `nil -> id` republishes, which is what makes a chapterless-to-chaptered
    ///   transition (and the very first publish of a session, if one somehow hadn't
    ///   happened yet) land.
    /// - `id -> nil` republishes too, so running off the end of the last chapter, or
    ///   into a gap between chapters, falls back to whole-book values instead of
    ///   leaving the previous chapter's bar pinned full.
    /// - `nil -> nil` does not, so a book with no chapter data never republishes on
    ///   the tick at all.
    ///
    /// Pure and `nonisolated` so it's unit-testable without a live `AVPlayer` — same
    /// precedent as `DownloadManager.shouldReclaimOrphanDirectory` and
    /// `CarPlayCoordinator.chapterWindow`.
    nonisolated static func shouldRepublishNowPlaying(
        lastPublishedChapterId: Int?, currentChapterId: Int?
    ) -> Bool {
        lastPublishedChapterId != currentChapterId
    }

    func removeTimeObserver() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
    }
}
