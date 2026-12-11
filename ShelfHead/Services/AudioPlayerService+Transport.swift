// Transport: applying a pending item start, asset URLs, play/pause, the idle timer,
// seek and skip.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation
import MediaPlayer
import UIKit

extension AudioPlayerService {
    /// Applies whatever start work the current (now `.readyToPlay`) item still owes:
    /// the resume seek — or, if the user moved somewhere else while it was loading,
    /// *their* seek — and then playback, if playback is still what's intended.
    ///
    /// This replaces the old `startWhenReady` closure, which captured both the seek
    /// offset and the `autoPlay` flag at track-load time. Every value it needs is now
    /// re-read from `pendingItemStart` at fire time (see that type's doc comment for
    /// the two bugs that fixes, 6.A and 6.B), and the seek completion re-checks the
    /// target once more in case a seek landed while the first one was in flight.
    ///
    /// CRIT-3 (15 Aug 2026), still applies: with `SWIFT_STRICT_CONCURRENCY = targeted`
    /// a plain `DispatchQueue.main.async` hop doesn't carry actor-isolation
    /// information to the concurrency checker the way `Task { @MainActor in ... }`
    /// does, so referencing this (`@MainActor`-isolated) instance's `self` inside one,
    /// from a closure the compiler already treats as `@Sendable` (AVPlayer's seek
    /// completion runs on a not-provably-main-actor thread), was flagged as an unsafe
    /// cross-isolation reference. Hence the `Task { @MainActor in ... }` below, with
    /// the weak capture resolved to a plain `let` *before* the `Task` is created —
    /// reading a captured var from a nested concurrently-executing closure is what
    /// Swift 6 actually rejects.
    func applyPendingItemStart() {
        guard let pending = pendingItemStart else { return }

        guard let offset = pending.seekOffsetInTrack, offset > 0 else {
            pendingItemStart = nil
            pendingStartSeekAttempts = 0
            hasReachedResumePosition = true
            if pending.autoPlay { play() }
            updateNowPlaying()
            return
        }

        let generation = pending.generation
        let target = CMTime(seconds: offset, preferredTimescale: 600)
        let tol = CMTime(seconds: 1, preferredTimescale: 600)
        player?.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                // Stale completion: a different item started loading, or `stop()`
                // happened, while this seek was in flight. Nothing here is ours to
                // finish — and in the stop case, `updateNowPlaying()` below would
                // republish a session that has already been torn down.
                guard let current = self.pendingItemStart, current.generation == generation else { return }
                // Fix 6.B: if a `seek(to:)` retargeted us while this seek was in
                // flight, honour the newer target instead of declaring the resume
                // point reached. AVPlayer cancels a pending seek when a new one is
                // issued (this completion then fires with `finished: false`), so
                // without this the user's position could still be lost — it just
                // wouldn't be rewound by us. The 1s comparison window matches the
                // tolerance the seek itself was issued with, so a seek that landed
                // where we asked never counts as a retarget.
                if Self.shouldRetargetPendingSeek(
                    seekedOffset: offset,
                    desiredOffset: current.seekOffsetInTrack,
                    attempts: self.pendingStartSeekAttempts
                ) {
                    self.pendingStartSeekAttempts += 1
                    self.applyPendingItemStart()
                    return
                }
                let shouldPlay = current.autoPlay
                self.pendingItemStart = nil
                self.pendingStartSeekAttempts = 0
                self.hasReachedResumePosition = true
                if shouldPlay { self.play() }
                self.updateNowPlaying()
            }
        }
    }

    /// Whether a just-completed pending-start seek should be re-issued because the
    /// target moved while it was in flight (fix 6.B).
    ///
    /// `desiredOffset` is `pendingItemStart?.seekOffsetInTrack` read *after* the seek
    /// completed: nil means nothing is owed any more (the pending start was consumed or
    /// cleared), in which case there's nothing to retarget. The 1-second window matches
    /// the tolerance the seek was issued with, so a seek that landed where it was asked
    /// to never counts as a retarget and this can't loop on rounding. The attempt cap is
    /// belt-and-braces: only an external `seek(to:)` can move the target, so in practice
    /// this fires at most once per user seek.
    ///
    /// Pure and `nonisolated` so it's unit-testable without a live `AVPlayer`.
    nonisolated static func shouldRetargetPendingSeek(
        seekedOffset: Double, desiredOffset: Double?, attempts: Int
    ) -> Bool {
        guard let desiredOffset, attempts < 4 else { return false }
        return abs(desiredOffset - seekedOffset) > 1
    }

    /// Resolves the playable URL for a track, preferring a local download (offline
    /// playback / bandwidth saving) and falling back to streaming with an auth header.
    func assetURL(forTrackAt index: Int) -> (url: URL, headers: [String: String]?)? {
        guard let tracks = currentSession?.audioTracks, index < tracks.count else { return nil }

        // 1) Local downloaded file, if present.
        if let itemId = currentItemId,
           let localURL = DownloadManager.shared.localFileURL(itemId: itemId, trackIndex: index) {
            return (localURL, nil)
        }

        guard let contentUrl = tracks[index].contentUrl else { return nil }

        // 2) An absolute file URL (offline session built from a manifest).
        if contentUrl.hasPrefix("file://"), let url = URL(string: contentUrl) {
            return (url, nil)
        }

        // 3) Stream from the server. Header-only auth (`Authorization: Bearer …`, applied
        // via AVURLAssetHTTPHeaderFieldsKey below) is the default and preferred path: the
        // access token never appears in the URL at all, so it can't leak into reverse-proxy
        // access logs, browser/CDN history, or — see `ShelfLog.redact` — an AVFoundation
        // error's `NSURLErrorFailingURLStringErrorKey`-embedded failing URL. Some proxy/
        // AVPlayer combinations, however, drop the custom Authorization header specifically
        // on the byte-range/redirect follow-up requests AVPlayer issues mid-stream (the
        // initial request succeeds, then subsequent range requests 401 and the stream
        // aborts) — for those setups, `streamWithURLToken` (Settings → Streaming, OFF by
        // default) is the escape hatch: it duplicates the token into the URL's query string
        // as well, so it rides along on every request regardless of which headers survive
        // AVPlayer's internals. This is opt-in fallback behaviour, not the default; the
        // header is attached unconditionally either way (see `headers` below), so turning
        // the setting on only ever adds a second, redundant place the token appears — it
        // never removes the header path.
        //
        // We deliberately don't attempt to detect a range-request auth failure at runtime
        // and retry with the URL-token path automatically: AVPlayer's `.failed` status and
        // `failedToPlayToEndTimeNotification` don't reliably distinguish "401 on a range
        // request" from any other network/decoding failure (see `handleStreamFailure`,
        // which already owns the one auth-shaped recovery we *can* detect: an expired
        // access token, refreshed and retried). Inventing a fragile "was that a range-auth
        // failure?" heuristic we can't verify against a real device/proxy is worse than
        // asking the small number of affected users to flip one Settings toggle.
        let serverURL = AuthStore.shared.serverURL
        let token = AuthStore.shared.accessToken
        let urlString: String
        if SettingsStore.streamWithURLToken {
            let separator = contentUrl.contains("?") ? "&" : "?"
            urlString = "\(serverURL)\(contentUrl)\(separator)token=\(token)"
        } else {
            urlString = "\(serverURL)\(contentUrl)"
        }
        guard let url = URL(string: urlString) else { return nil }
        // Merge in any reverse-proxy headers configured for this server (Cloudflare
        // Access, Authelia, etc.) — `AuthStore.shared.customHeaders` wins on key
        // collision, though a proxy header named "Authorization" would be unusual.
        var headers = AuthStore.shared.customHeaders
        headers["Authorization"] = "Bearer \(token)"
        return (url, headers)
    }

    func play() {
        // Review 3 High 3: an explicit play (not the mixtape's own) ends post-mixtape suppression.
        if suppressProgressSync && !mixtapeDriving {
            resumedFromMixtapeClip = true   // Review 4 Low (quick play-pause)
            timeListenedSinceSync = 0       // Review 5 Medium 2: the guard counts listening since this play
        }
        suppressProgressSync = Self.suppressionAfterExplicitAction(mixtapeDriving: mixtapeDriving, suppressed: suppressProgressSync)
        resumeAfterInterruption = false   // Review 2 Low (Playback) (30 October 2026): explicit play
        // Batch 433: the book itself was asked to play while the recap montage owns the controls
        // (in-app play button, widget, Siri). The recap steps aside without resuming the book,
        // and the book carries on below.
        if let override = transientOverride {
            override.overrideYieldToBook()
        } else if RecapPlaybackController.shared.interceptResumeIfNeeded() {
            // "Play Recap When Resuming": the recap plays first and calls `play()` again when it
            // ends. `interceptResumeIfNeeded` decides once per loaded session and records the
            // offer, so that second call can't be intercepted again.
            return
        }
        // Without a loaded player/session, playImmediately(atRate:) on a nil `player`
        // is a no-op — but everything below it isn't: it would still activate the audio
        // session (interrupting whatever else is playing), flip isPlaying to true with
        // no audio behind it, publish phantom Now Playing info, and write a widget
        // snapshot claiming something is playing when nothing is. Reachable via the
        // widget's toggle button on a fresh install / after Sign Out, where there's no
        // last-played book to restore. Bail before any of that happens.
        guard player != nil, currentSession != nil else { return }
        // Batch 507: the listener asked for this book again, so its widget snapshot may return.
        finishedSnapshotItemId = nil
        // Batch 495 (REVIEW 2026-11-11 P4): an explicit play replaces the lost-stream
        // notice. If the item itself has failed, playing it would do nothing while every
        // surface said playing, so reload it at the current position instead; the
        // listener asked for sound, so the reload starts it.
        streamLostNoticeShown = false
        if player?.currentItem?.status == .failed {
            reloadCurrentTrackAfterStreamLoss()
            return
        }
        activateAudioSession()

        // Fix 6.A (REVIEW-2026-09-09.md): the intent is declared BEFORE the
        // smart-rewind seek, not after it. `seek(to:)`'s different-track branch derives
        // its `autoPlay:` argument from `isPlaying`, so with `isPlaying` still false
        // here a rewind that crossed back into the *previous* audio file reloaded the
        // item with `autoPlay: false` — the reload seeked and then sat there paused,
        // while `isPlaying`, Now Playing, the widget and the Watch (all set a few lines
        // further down) said playing. One-file-per-chapter books make "paused for an
        // hour, resume a few seconds into a file" an ordinary thing to do, not an edge
        // case. Nothing else observes `isPlaying` synchronously between here and the
        // end of this function, so moving it up is otherwise inert.
        isPlaying = true
        // Whatever the reconciler may have been about to check, this play() supersedes.
        cancelUnexpectedPauseCheck()

        // Smart rewind: nudge back a few seconds based on how long we were paused.
        // `pausedAt` is cleared *before* the seek so the re-entrant `play()` that
        // `applyPendingItemStart()` performs — when the rewind does cross a file
        // boundary — can't apply a second rewind on top of this one.
        let pausedSince = pausedAt
        pausedAt = nil
        if let pausedSince {
            let rewind = SettingsStore.smartRewindAmount(pausedFor: Date().timeIntervalSince(pausedSince))
            if rewind > 0 { seek(to: max(0, currentTime - rewind)) }
        }
        // Batch 490 (REVIEW 2026-11-11 F20): offered once, then forgotten either way.
        if let offer = sleepResumeOffer {
            sleepResumeOffer = nil
            if let target = Self.sleepJumpBackTarget(armedAt: offer.time, armedItemId: offer.itemId,
                                                     resumeAt: currentTime, currentItemId: currentItemId) {
                onSleepResumeOffer?(offer.itemId, target)
            }
        }

        player?.volume = 1   // restore in case a sleep fade lowered it
        AmbientBedEngine.shared.setFadeFactor(1)
        if pendingItemStart != nil {
            // An item is still loading: either the smart rewind above crossed a file
            // boundary, or a resume/track-change seek hasn't landed yet. Calling
            // `playImmediately(atRate:)` at a not-yet-ready item is exactly the
            // "starts paused / sits at 0" unreliability the readiness gate exists to
            // avoid, so record the intent instead and let `applyPendingItemStart()`
            // start playback the moment the seek completes. This also covers a user
            // (or the widget/lock screen) hitting play *during* a load that was started
            // with `autoPlay: false`, which used to be silently dropped.
            pendingItemStart?.autoPlay = true
        } else {
            player?.playImmediately(atRate: playbackRate)
        }
        setKeepAwake(true)
        startPeriodicSync()   // run the 30s progress sync only while actually playing
        updateNowPlaying()
    }

    /// Batch 440: applies the Spatial Audio setting to the item that is playing right now
    /// (new items pick it up where they are created). Sets the session's multichannel
    /// flag to match. `allowedAudioSpatializationFormats` isn't key-value observable, so
    /// the property is simply re-set; the session options stay `[]` (Batch 329).
    func refreshSpatialAudio() {
        let enabled = SettingsStore.spatialAudioEnabled
        try? AVAudioSession.sharedInstance().setSupportsMultichannelContent(enabled)
        player?.currentItem?.allowedAudioSpatializationFormats = SpatialAudioStatus.formats(forEnabled: enabled)
    }

    func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // Batch 440: tell the system whether we supply multichannel-capable content (off by default).
        try? session.setSupportsMultichannelContent(SettingsStore.spatialAudioEnabled)
        // Batch 329: Xcode 27's runtime-issue pane flags the synchronous `setActive(true)`
        // on the main thread as a hang risk ("Consider using the asynchronous
        // activate/deactivate API") — activation can block on the audio server. iOS 27
        // adds `activate(options:completionHandler:)`; it returns immediately and
        // `AVPlayer` activates the session itself on `play` anyway, so playback below does
        // not wait on it. Pre-27 keeps the synchronous call.
        if #available(iOS 27, *) {
            session.activate(options: []) { activated, error in
                if let error, !activated {
                    ShelfLog.debug(.playback, "Audio session activation failed: \(error.localizedDescription)")
                }
            }
        } else {
            try? session.setActive(true)
        }
    }

    func pause() {
        resumeAfterInterruption = false   // Review 2 Low (Playback) (30 October 2026): a listener pause wins over a pending interruption resume
        player?.pause()
        isPlaying = false
        // The mirror image of `play()`'s handling (fix 6.A): a pause that arrives while
        // an item is still loading has to cancel that load's pending playback, or the
        // item would start playing by itself the moment it became ready.
        pendingItemStart?.autoPlay = false
        isBuffering = false
        cancelUnexpectedPauseCheck()
        pausedAt = Date()
        setKeepAwake(false)
        // Review 4 Low (quick play-pause): play then an immediate pause after a mixtape would write the clip position.
        let skipRecord = skipPositionWriteOnPause
            || Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync)
        if !skipRecord { resumedFromMixtapeClip = false }
        // Review 2 High 2 (30 October 2026): a mixtape clip position is not the book's position.
        if !skipRecord, let itemId = currentItemId, Self.shouldRecordPosition(suppressed: suppressProgressSync) {
            CloudPositionStore.shared.record(itemId: itemId, currentTime: currentTime, duration: duration, force: true)
        }
        if !skipRecord { syncProgress() }   // one final sync of the current position
        stopPeriodicSync()      // then stop waking every 30s so the app can suspend (saves battery)
        updateNowPlaying()
    }

    /// An interruption's end resumes playback only when the system allows it
    /// (`.shouldResume`) *and* it interrupted something that was playing — the listener's
    /// own pause stays a pause. Pure, for tests.
    nonisolated static func shouldResumeAfterInterruption(wasPlaying: Bool, systemSaysResume: Bool) -> Bool {
        wasPlaying && systemSaysResume
    }

    func setKeepAwake(_ on: Bool) {
        // Batch 490 (REVIEW 2026-11-11 P2): this service is the one owner of
        // `isIdleTimerDisabled`; Driving Mode's hold is folded in by `applyIdleTimer()`
        // rather than written from the view, so a pause can't let the screen sleep
        // under Driving Mode and closing Driving Mode can't undo the playback setting.
        keepAwakeWhilePlaying = on
        applyIdleTimer()
    }

    /// Batch 490 (REVIEW 2026-11-11 P2): true while Driving Mode is on screen. Driving
    /// Mode is a glanceable dashboard, so it keeps the screen on whatever the "Keep screen
    /// awake" setting says and whether or not audio is playing.
    func setDrivingModeHoldsScreenAwake(_ on: Bool) {
        guard holdsScreenAwakeForDrivingMode != on else { return }
        holdsScreenAwakeForDrivingMode = on
        applyIdleTimer()
    }

    private func applyIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = Self.idleTimerDisabled(
            playing: keepAwakeWhilePlaying,
            keepScreenAwakeSetting: SettingsStore.keepScreenAwake,
            drivingModeOnScreen: holdsScreenAwakeForDrivingMode)
    }

    /// Batch 490 (REVIEW 2026-11-11 P2): the one idle-timer decision. Pure, for tests.
    nonisolated static func idleTimerDisabled(playing: Bool, keepScreenAwakeSetting: Bool,
                                              drivingModeOnScreen: Bool) -> Bool {
        drivingModeOnScreen || (playing && keepScreenAwakeSetting)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seek(to time: Double) {
        guard let session = currentSession,
              let tracks = session.audioTracks, !tracks.isEmpty else { return }

        // ARCH-1: `TrackTimeline.position` always resolves to a track for a non-empty
        // list — including `time == duration` on the last track, which the previous
        // hand-rolled loop's exclusive upper bound (`time < trackStart +
        // trackDuration`) matched to *nothing*, silently no-op'ing the whole function.
        // That's what made skip-forward, "next chapter" (whose fallback is exactly
        // `seek(to: duration)`), and the lock-screen/CarPlay/AirPods equivalents go
        // dead once the user was within one skip interval of the end of a book.
        let timeline = TrackTimeline(tracks: tracks, chapters: session.chapters ?? [])
        let position = timeline.position(atAbsoluteTime: time)
        chapterSkipLastTickTime = time
        // Batch 507: a seek back into a finished book (Library's Undo of Mark Finished, a chapter
        // tap, skip back) makes it current again; a skip forward that stays at the end doesn't.
        if finishedSnapshotItemId != nil,
           !Self.keepsFinishedSnapshotHold(afterSeekTo: time, duration: duration) {
            finishedSnapshotItemId = nil
        }

        if position.trackIndex != currentTrackIndex {
            currentTrackIndex = position.trackIndex
            loadAndPlayTrack(at: position.trackIndex, seekTo: position.offsetInTrack, autoPlay: isPlaying)
        } else {
            // Fix 6.B (REVIEW-2026-09-09.md): if the current item is still loading, the
            // seek below is unreliable (that's why the readiness gate exists) *and*
            // `applyPendingItemStart()` is about to seek to the resume point the track
            // was loaded with — which silently threw away any seek made in this window
            // (scrubber, skip, chapter tap, lock-screen scrub, CarPlay, or the widget's
            // skip buttons). Retargeting the pending start here makes the last position
            // the user asked for the one that actually lands; the raw seek is still
            // issued as well, since it's free and does take effect if the item happens
            // to be ready with only the seek completion outstanding.
            if pendingItemStart != nil {
                pendingItemStart?.seekOffsetInTrack = position.offsetInTrack
                hasReachedResumePosition = false
            }
            let cmTime = CMTime(seconds: position.offsetInTrack, preferredTimescale: 1000)
            // Polish pass (PB-7): frame-accurate seeks are cheap on a local file but force
            // HLS/transcoded streams to fetch and decode from the previous keyframe, so
            // streamed items get the same 1 s tolerance the resume seek uses.
            let isLocalFile = (player?.currentItem?.asset as? AVURLAsset)?.url.isFileURL ?? false
            let tol = CMTime(seconds: Self.seekTolerance(isLocalFile: isLocalFile), preferredTimescale: 600)
            // Forward-only: landing even slightly *before* a chapter boundary would show the
            // previous chapter and make the next ⏭ jump back to the same boundary.
            player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: tol)
            currentTime = time
            // Without this, the lock screen/Control Centre/CarPlay/AirPods and
            // the widget all keep showing the pre-seek position — they
            // extrapolate from the last-published ElapsedPlaybackTime, which
            // this same-track seek path never used to refresh.
            updateNowPlaying()
        }
    }

    /// Polish pass (PB-7): seek tolerance in seconds. Zero for local files (cheap, and
    /// chapter skips want to land on the boundary); 1 s for streams, matching the resume
    /// seek in `applyPendingItemStart()`. Pure for tests.
    nonisolated static func seekTolerance(isLocalFile: Bool) -> Double { isLocalFile ? 0 : 1 }

    /// Where a skip of `delta` seconds from `current` should land, given a book
    /// duration that may not be known.
    ///
    /// Fix 6.C (REVIEW-2026-09-09.md): `skipForward` used to be a bare
    /// `min(currentTime + amount, duration)`. `duration` is legitimately 0 for a
    /// manifest-built offline session (`DownloadedBook.localSession`) and for a
    /// podcast episode whose duration the server never reported — so a skip-forward
    /// there resolved to `min(anything, 0)` = **0**, seeking the listener back to
    /// 0:00. That position then went straight to the server on the next
    /// `syncProgress()`, so a single tap of the +30s button (or the lock-screen /
    /// CarPlay / AirPods equivalent) destroyed the real position. Same shape as the
    /// `startOffset` fix in `startPlayback` (NEW-9): only clamp against `duration`
    /// when there is a duration to clamp against, and otherwise let
    /// `TrackTimeline.position` and AVPlayer bound the seek — both of which already
    /// cap an over-long offset to the track's own length.
    ///
    /// Pure and `nonisolated` so it's unit-testable without a live `AVPlayer` — same
    /// precedent as `shouldRepublishNowPlaying` above.
    nonisolated static func clampedSeekTarget(current: Double, delta: Double, duration: Double) -> Double {
        let raw = current + delta
        if raw <= 0 { return 0 }
        guard duration > 0 else { return raw }
        return min(raw, duration)
    }

    func skipForward(_ seconds: Double? = nil) {
        let amount = seconds ?? skipForwardInterval
        seek(to: Self.clampedSeekTarget(current: currentTime, delta: amount, duration: duration))
    }

    func skipBackward(_ seconds: Double? = nil) {
        let amount = seconds ?? skipBackwardInterval
        seek(to: Self.clampedSeekTarget(current: currentTime, delta: -amount, duration: duration))
    }

    /// Re-read skip intervals from settings and update the lock-screen controls.
    func refreshSkipIntervals() {
        // Batch 499 (REVIEW 2026-11-11 F22): the current book's override, else the globals.
        let effective = SettingsStore.resolvedSkipIntervals(forItem: currentItemId)
        skipForwardInterval = effective.forward
        skipBackwardInterval = effective.back
        // Batch 327: harmless either way (nothing is listening to these commands on a
        // session-backend launch), but gated to keep the either/or clean — on iOS 27
        // the intervals reach the system through `NowPlayingSessionModel.commands`,
        // which re-reads `SettingsStore` every time the framework recomputes them.
        guard NowPlayingSessionBridge.backend == .classic else { return }
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardInterval)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackwardInterval)]
    }
}
