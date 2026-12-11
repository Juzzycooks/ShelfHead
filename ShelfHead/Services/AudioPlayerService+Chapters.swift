// Chapter navigation, plus setPlaybackRate(_:) and stop(), which sat in that section.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation
import MediaPlayer
import WidgetKit

extension AudioPlayerService {
    // MARK: - Chapter Navigation

    func skipToNextChapter() {
        guard let chapters = currentSession?.chapters, !chapters.isEmpty else {
            skipForward()
            return
        }
        // Review Medium 14 (30 October 2026): on the last chapter the lock screen's ⏭ used to
        // run to the end of the book, which can mark it finished and start Up Next.
        guard PlayerViewModel.hasNextChapter(chapters: chapters, currentTime: currentTime) else { return }
        if let target = Self.nextChapterTarget(chapters: chapters, currentTime: currentTime, duration: duration) {
            seek(to: target)
        }
    }

    func skipToPreviousChapter() {
        guard let chapters = currentSession?.chapters, !chapters.isEmpty else {
            skipBackward()
            return
        }
        seek(to: Self.previousChapterTarget(chapters: chapters, currentTime: currentTime))
    }

    /// Where "next chapter" lands from `currentTime`: the next chapter's start, else the end
    /// of the book, else `nil` (nowhere ahead to go). Pure so the lock-screen path above and
    /// `PlayerViewModel.nextChapter()` (which needs the target up front to offer "Jump back")
    /// agree by construction. Pinned by `ChapterSkipTargetTests`.
    ///
    /// Fix 6.C: `seek(to: duration)` — "there's no next chapter, so run to the end of the
    /// book" — is `seek(to: 0)` when `duration` is unknown (an offline manifest session, a
    /// podcast episode), throwing the listener back to the very start and syncing that. The
    /// last chapter's own `end` is the best available stand-in for the end of the book in
    /// that case; if even that isn't ahead of where we already are, there is nowhere to skip
    /// to and doing nothing is the honest answer.
    nonisolated static func nextChapterTarget(chapters: [Chapter], currentTime: Double, duration: Double) -> Double? {
        guard !chapters.isEmpty else { return nil }
        if let next = chapters.first(where: { $0.start > currentTime + 0.5 }) {
            return next.start
        }
        let endOfBook = duration > 0 ? duration : (chapters.last?.end ?? 0)
        return endOfBook > currentTime ? endOfBook : nil
    }

    /// Where "previous chapter" lands from `currentTime`: more than 3s into a chapter
    /// restarts it, otherwise the previous chapter's start, otherwise 0. Pure for the same
    /// reason as `nextChapterTarget`. Callers handle an empty chapter list themselves.
    nonisolated static func previousChapterTarget(chapters: [Chapter], currentTime: Double) -> Double {
        let currentStart = chapters.last(where: { $0.start <= currentTime })?.start ?? 0
        if currentTime - currentStart > 3 {
            return currentStart
        } else if let prev = chapters.last(where: { $0.start < currentStart - 0.5 }) {
            return prev.start
        } else {
            return 0
        }
    }

    /// Batch 399: where a timed chapter skip (`ChapterSkip`) should jump on this tick, or
    /// nil for "carry on". Pure so it's testable without a live player; pinned by
    /// `ChapterSkipDecisionTests`.
    ///
    /// Only ordinary playback triggers it: `previousTime` is the last tick's position (or,
    /// after any `seek(to:)`, the seek target), and the step to `currentTime` must be a
    /// short forward one. So a chapter-list tap, a scrub, "previous chapter" or the
    /// jump-back pill landing inside a trimmed region is left alone — those are the
    /// listener choosing to be there.
    /// - Start: playback has just crossed into a chapter and is still inside its first
    ///   `skip.start` seconds → jump to `start + skip.start`.
    /// - End: playback has just crossed `skip.end` seconds before a chapter's end → jump to
    ///   the next chapter, landing past its own start trim. Never on the last chapter, so
    ///   this can't run a book to its end and mark it finished early.
    /// A chapter too short to keep `minimumKept` seconds after both trims isn't trimmed.
    nonisolated static func chapterSkipTarget(
        chapters: [Chapter], previousTime: Double?, currentTime: Double,
        skip: ChapterSkip, maxStep: Double = 2.0, minimumKept: Double = 10
    ) -> Double? {
        guard skip.isActive, let previousTime,
              currentTime >= previousTime, currentTime - previousTime <= maxStep,
              let index = chapters.firstIndex(where: { currentTime >= $0.start && currentTime < $0.end })
        else { return nil }

        let startTrim = Double(skip.start), endTrim = Double(skip.end)
        func trimmable(_ chapter: Chapter) -> Bool {
            chapter.end - chapter.start >= startTrim + endTrim + minimumKept
        }
        let chapter = chapters[index]
        guard trimmable(chapter) else { return nil }

        if startTrim > 0, previousTime < chapter.start, currentTime < chapter.start + startTrim {
            return chapter.start + startTrim
        }

        let threshold = chapter.end - endTrim
        if endTrim > 0, index + 1 < chapters.count,
           previousTime < threshold, currentTime >= threshold {
            let next = chapters[index + 1]
            // A hair past the boundary when not trimming, as the title skip does, so
            // observer slop can't resolve the landing back into this chapter.
            return next.start + (startTrim > 0 && trimmable(next) ? startTrim : 0.05)
        }
        return nil
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player?.rate = rate
        }
        updateNowPlaying()
    }

    func stop() {
        // Order matters: `syncProgress()` reports (and zeroes) whatever listening time
        // has accumulated since the last sync, so `closeSession()` — called
        // immediately after — correctly has nothing left to add. Do NOT "fix" this by
        // reordering or having both report the same non-zero value: the two calls hit
        // different server endpoints (session sync vs. session close), and if both are
        // additive server-side, reporting the same increment twice would double-count
        // the user's listening time.
        // Review 2 High 2 (30 October 2026): same guard as `pause()`.
        // Review 7 Medium 1: nor within 5 s of a post-mixtape play (syncProgress/closeSession carry the same guard).
        if let itemId = currentItemId, Self.shouldRecordPosition(suppressed: suppressProgressSync),
           !Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync) {
            CloudPositionStore.shared.record(itemId: itemId, currentTime: currentTime, duration: duration, force: true)
        }
        syncProgress()
        closeSession()
        streamLostNoticeShown = false   // Batch 495 (P4)
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        removeTimeObserver()
        stopPeriodicSync()
        cancelSleepTimer()
        sleepArmAnchor = nil       // Batch 490 (REVIEW 2026-11-11 F20)
        sleepResumeOffer = nil
        setKeepAwake(false)
        statusObservation?.invalidate()
        statusObservation = nil
        // `timeControlObservation` deliberately survives: it's attached to the AVPlayer
        // (which this function keeps, emptied, for the next book) rather than to an
        // item, and re-attaching it per session would leak one observation per stop.
        cancelUnexpectedPauseCheck()
        pendingItemStart = nil
        pendingStartSeekAttempts = 0
        isBuffering = false
        hasReachedResumePosition = true
        pausedAt = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        currentSession = nil
        currentItemId = nil
        finishedSnapshotItemId = nil   // Batch 507: nothing loaded, nothing to hold back
        nowPlayingArtwork = nil
        nowPlayingCoverData = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // Nothing is published any more, so the "last published chapter" record has to
        // go with it — otherwise a stale id survives a stop and the next session's
        // first boundary check could compare against a chapter from the old book.
        lastPublishedChapterId = nil
        SharedPlayback.write(nil)
        SharedPlayback.writeCover(nil)
        WidgetCenter.shared.reloadAllTimelines()
        lastPublishedControlState = nil
        reloadControlCenterControls()
        playbackActivity?.invalidate()
        playbackActivity = nil
        // Batch 329: asynchronous on iOS 27 for the same main-thread reason as
        // `activateAudioSession()`; the option keeps its meaning (`AVAudioSession
        // .DeactivationOptions.notifyOthersOnDeactivation`).
        if #available(iOS 27, *) {
            AVAudioSession.sharedInstance().deactivate(options: .notifyOthersOnDeactivation) { _, _ in }
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
