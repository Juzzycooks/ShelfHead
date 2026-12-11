// Player state reconciliation (fix 6.E): timeControlStatus, unexpected pauses and
// media services resets.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation

extension AudioPlayerService {
    // MARK: - Player State Reconciliation (fix 6.E)

    /// Observes the *player's* `timeControlStatus` so `isPlaying` — which is a statement
    /// of what the app intends — can be reconciled against what AVPlayer is actually
    /// doing, and so a stall is at least recorded (`isBuffering`).
    ///
    /// Before this, nothing in the app ever compared the two. A stream that died
    /// mid-playback without producing `failedToPlayToEndTimeNotification` (a Wi-Fi
    /// dropout, a reverse proxy closing the connection, a server restart) left
    /// `isPlaying == true` forever: the player UI, the mini player, Now Playing, the
    /// widget, CarPlay and the Watch all showed playing, the idle timer stayed
    /// disabled, and a countdown sleep timer kept ticking down against silence.
    ///
    /// Attached to the player rather than the item (see `loadAndPlayTrack`), and
    /// deliberately *asymmetric*: a `.paused` player while we think we're playing is
    /// reconciled (after the debounce below), but a `.playing` player while we think
    /// we're paused is only used to clear `isBuffering` — never to flip `isPlaying`
    /// back on. Every route into playback in this app goes through `play()`, which
    /// activates the audio session, starts the periodic sync and republishes every
    /// surface; inferring "we must be playing" here would set the flag without any of
    /// that, and the one thing that *can* resume the player behind our back — an audio
    /// session interruption ending with `.shouldResume` — already calls `play()`.
    func observeTimeControlStatus() {
        timeControlObservation?.invalidate()
        guard let player else { return }
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            // KVO gives no main-thread guarantee. Read the two values off the player
            // here (both are Sendable value types, unlike `AVPlayer.WaitingReason`'s
            // optional wrapper, which is why the reason is reduced to a Bool) and hop
            // before touching any of this instance's state — same shape as the item
            // status observation in `loadAndPlayTrack`, including resolving the weak
            // capture to a plain `let` before the `Task` is created.
            let status = observed.timeControlStatus
            let waitingForData = observed.reasonForWaitingToPlay == .toMinimizeStalls
                || observed.reasonForWaitingToPlay == .evaluatingBufferingRate
            guard let self else { return }
            Task { @MainActor in
                self.handleTimeControlStatus(status, waitingForData: waitingForData)
            }
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus, waitingForData: Bool) {
        switch status {
        case .playing:
            let wasBuffering = isBuffering
            isBuffering = false
            cancelUnexpectedPauseCheck()
            // Polish pass (PB-3): audio is really rendering now — restart the system's
            // elapsed-time extrapolation from the true position.
            if wasBuffering { updateNowPlaying() }
        case .waitingToPlayAtSpecifiedRate:
            // Only "buffering" if playback is what we're trying to do — the player also
            // sits in this state briefly around a seek while paused.
            let wasBuffering = isBuffering
            isBuffering = isPlaying && waitingForData
            // Polish pass (PB-3): freeze the extrapolation while stalled.
            if isBuffering != wasBuffering { updateNowPlaying() }
        case .paused:
            isBuffering = false
            scheduleUnexpectedPauseCheck()
        @unknown default:
            break
        }
    }

    /// Schedules the "did the player stop underneath us?" check.
    ///
    /// This CANNOT act immediately, and that's the whole subtlety of fix 6.E. AVPlayer
    /// goes `.paused` at the end of every audio file, and the end-of-track handoff
    /// (`didPlayToEndTimeNotification` → `moveToNextTrack()` → `loadAndPlayTrack`) is
    /// itself delivered through a main-queue notification plus a `Task { @MainActor }`
    /// hop, so there is no ordering guarantee between the two. Reconciling on the spot
    /// would race that handoff and, when it won, pause a multi-file book at every
    /// single file boundary — a far worse bug than the one being fixed. Waiting a beat
    /// and then re-checking lets the ordinary transitions claim the pause first, since
    /// each of them leaves a marker this check looks for.
    ///
    /// **States treated as "our" pause** (checked at fire time, not now):
    /// - `isPlaying == false` — we asked for this pause (`pause()`, `stop()`, the sleep
    ///   timer, an interruption we handled, end of book).
    /// - `pendingItemStart != nil` — an item is loading and will start itself:
    ///   `startPlayback`, a track advance, a smart rewind across a file boundary,
    ///   `handleStreamFailure`'s reload, or the media-services rebuild.
    /// - `isAdvancingTrack == true` — between the end-of-track notification and the
    ///   next item being loaded.
    /// - `hasReachedResumePosition == false` — a resume/retargeted seek hasn't landed.
    /// - the current item is sitting at (or within half a second of) its own end — the
    ///   end-of-track handoff is in flight even if it hasn't set a marker yet.
    /// - the player has since gone back to `.playing`/`.waitingToPlayAtSpecifiedRate`
    ///   on its own (a brief buffering blip).
    ///
    /// Anything else is a pause nobody in this app asked for, and the honest thing to
    /// do is stop claiming to be playing. `pause()` is reused verbatim so every surface
    /// is republished the same way a user-initiated pause would republish it, and so
    /// `pausedAt` is stamped — which means the eventual resume gets the usual smart
    /// rewind, exactly the right behaviour after audio died mid-sentence.
    func scheduleUnexpectedPauseCheck() {
        guard isPlaying else { return }
        cancelUnexpectedPauseCheck()
        unexpectedPauseCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.reconcileUnexpectedPauseIfNeeded()
        }
    }

    func cancelUnexpectedPauseCheck() {
        unexpectedPauseCheck?.cancel()
        unexpectedPauseCheck = nil
    }

    private func reconcileUnexpectedPauseIfNeeded() {
        unexpectedPauseCheck = nil
        guard isPlaying, let player, player.timeControlStatus == .paused,
              pendingItemStart == nil, !isAdvancingTrack, hasReachedResumePosition else { return }
        // End-of-file handoff still in flight (see this function's doc comment).
        if let item = player.currentItem {
            let itemDuration = item.duration.seconds
            if itemDuration.isFinite, itemDuration > 0,
               item.currentTime().seconds >= itemDuration - 0.5 { return }
        }
        // Batch 495 (REVIEW 2026-11-11 P4): a recovery reload is waiting on its token
        // refresh and will load a new item (which cancels this check). Look again shortly
        // rather than pausing, so the reload keeps the listener's intent to play.
        if streamRecoveryInFlight {
            scheduleUnexpectedPauseCheck()
            return
        }
        ShelfLog.error(.playback, "Player stopped unexpectedly (stall or lost stream) — reconciling to paused")
        // Batch 495 (REVIEW 2026-11-11 P4): decided before `pause()`, which clears the flags.
        let showNotice = Self.shouldShowStreamLostNotice(isStreamed: isCurrentTrackStreamed,
                                                         listenerWasPlaying: isPlaying,
                                                         interruptionPending: resumeAfterInterruption,
                                                         recoveryInFlight: streamRecoveryInFlight)
        pause()
        if showNotice { streamLostNoticeShown = true }
    }

    /// Rebuilds the audio stack after the system's media server has been reset (fix
    /// 6.D). Every `AVPlayer`, `AVPlayerItem` and audio-session configuration created
    /// before the reset is invalid afterwards, which is why this discards the player
    /// entirely rather than trying to nudge it back to life; Apple's guidance for this
    /// notification is exactly "recreate your objects".
    ///
    /// Rare but real: it happens when the media services daemon crashes or is restarted
    /// under memory pressure, and users hit it most often around a phone call, a Siri
    /// interaction, or a CarPlay connect/disconnect. Without this, playback simply died
    /// while every surface still reported playing — the same class of lie fix 6.E
    /// addresses, except the player itself is unrecoverable, so reconciling `isPlaying`
    /// to false wouldn't be good enough on its own.
    ///
    /// Conservative by design: with nothing loaded it only re-applies the audio session
    /// category (there's nothing to rebuild), and it never starts playback that wasn't
    /// already running.
    func handleMediaServicesReset() {
        ShelfLog.error(.playback, "Media services were reset — rebuilding the player")
        reconfigureAudioSessionCategory()

        guard let tracks = currentSession?.audioTracks, currentTrackIndex < tracks.count else {
            // Nothing loaded: re-applying the category above is the whole job.
            isBuffering = false
            return
        }

        let wasPlaying = isPlaying
        let index = currentTrackIndex
        let trackStart = tracks[index].startOffset ?? 0
        let resumeAt = max(0, currentTime - trackStart)

        // Tear down explicitly. `loadAndPlayTrack` would otherwise reuse the dead
        // player via `replaceCurrentItem`, and its `timeControlStatus` observation
        // would still be attached to that dead object.
        cancelUnexpectedPauseCheck()
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        removeTimeObserver()
        pendingItemStart = nil
        pendingStartSeekAttempts = 0
        isBuffering = false
        isAdvancingTrack = false
        audioTapContext = nil
        player?.replaceCurrentItem(with: nil)
        player = nil

        if wasPlaying { activateAudioSession() }
        // `autoPlay: wasPlaying` is honest here in a way it wasn't in the smart-rewind
        // path (fix 6.A): `isPlaying` was never changed above, so if it was true it
        // still is, and `applyPendingItemStart()` will call `play()` once the rebuilt
        // item is ready. `play()`'s smart rewind doesn't apply — `pausedAt` is nil
        // while playing — so this resumes at the position, not a few seconds behind it.
        loadAndPlayTrack(at: index, seekTo: resumeAt, autoPlay: wasPlaying)
    }

    /// Re-applies the playback audio-session category after a media-services reset.
    ///
    /// Deliberately a (small) duplicate of `ShelfHeadApp.configureAudioSession()`,
    /// which owns this at launch and is `private` to that type: the category has to be
    /// set again after a reset, and the alternative — exposing the app-level function
    /// or moving audio-session ownership into this service — is a bigger refactor than
    /// this fix warrants. Keep the two in step; the fallback exists for the same reason
    /// it does there (see that function's comment about `paramErr` on the simulator).
    private func reconfigureAudioSessionCategory() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Batch 329: `options: []` — see `ShelfHeadApp.configureAudioSession()`; the
            // old A2DP/AirPlay options are invalid for `.playback` and fail on iOS 27.
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
        } catch {
            ShelfLog.error(.playback, "Audio session category could not be restored after a media services reset: \(error.localizedDescription) — retrying with a minimal category")
            try? session.setCategory(.playback)
        }
    }
}
