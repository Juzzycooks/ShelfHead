// System notification observers (interruptions, route changes, stream failures) and
// stream-loss recovery.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation
import UIKit

extension AudioPlayerService {
    // MARK: - Notifications

    nonisolated func setupNotifications() {
        // `NotificationCenter.addObserver(forName:object:queue:using:)`'s closure isn't
        // proven main-actor-isolated by the compiler despite `queue: .main` (same gap as
        // `addPeriodicTimeObserver`/`Timer` above) — hop explicitly in every block below
        // rather than touching `self`'s main-actor state directly from the closure.

        // Advance to the next track exactly when the current one finishes. Using the
        // end-of-item notification (instead of an early time-observer cutoff) means
        // multi-track books don't clip the last moment of each track at the stitch point.
        NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let item = notification.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Only react to the item we're actually playing, and only once per boundary.
                guard let item, item === self.player?.currentItem, !self.isAdvancingTrack else { return }
                self.isAdvancingTrack = true
                self.moveToNextTrack()
            }
        }

        // Polish pass (PB-10): best-effort local save on termination. The scenePhase
        // `flushProgress()` already covers a foreground quit; this covers the app being
        // terminated while playing in the background. Not delivered when a suspended app is
        // killed, nor on a crash/jetsam, so the 30 s sync loss window remains for those.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Delivered on the main queue; assume isolation rather than a `Task` hop, which
            // may never get a turn once the process is exiting.
            MainActor.assumeIsolated { self?.saveLocalProgressForTermination() }
        }

        // A streamed item that fails mid-playback is most often an expired access token
        // (the token is baked into the asset URL). Refresh and reload from the current
        // position. Guarded/capped so non-auth failures can't loop.
        NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleStreamFailure()
            }
        }

        // Fix 6.D (REVIEW-2026-09-09.md): the media server can be reset out from under
        // us (its daemon crashing or being restarted under memory pressure — most
        // often noticed around a phone call, a Siri interaction, or CarPlay
        // connecting). Everything AVFoundation handed us before that point is dead
        // afterwards, so nothing recovered on its own: playback stopped for good while
        // `isPlaying`, Now Playing, the widget and the Watch all still said playing.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
            let options = (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0) }

            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    // Batch 433: with the recap montage playing it is the thing interrupted.
                    // Batch 471 (review 30 Oct 2026, High 4): remember whether anything was
                    // actually playing. `.shouldResume` only says resuming is appropriate; it
                    // said so for a book the listener had paused too, and the old handler then
                    // started it. Nothing paused means nothing to pause (a second `pause()`
                    // also re-stamped `pausedAt`, shrinking the next smart rewind).
                    let wasPlaying = self.transientOverride?.overrideIsPlaying ?? self.isPlaying
                    // Review 2 Low (Playback) (30 October 2026): a second `.began` (already
                    // paused by the first) must not erase the first one's "was playing".
                    // Explicit play()/pause() by the listener clears the flag.
                    let resumeAfter = self.resumeAfterInterruption || wasPlaying
                    if wasPlaying {
                        if let override = self.transientOverride { override.overridePause() } else { self.pause() }
                    }
                    // Set after the pause: `pause()`/`play()` clear the flag for listener actions.
                    self.resumeAfterInterruption = resumeAfter
                case .ended:
                    let resume = Self.shouldResumeAfterInterruption(
                        wasPlaying: self.resumeAfterInterruption,
                        systemSaysResume: options?.contains(.shouldResume) == true)
                    self.resumeAfterInterruption = false
                    if resume {
                        if let override = self.transientOverride { override.overridePlay() } else { self.play() }
                    }
                @unknown default:
                    break
                }
            }
        }

        // Pause when headphones / AirPods are disconnected (route becomes unavailable),
        // rather than abruptly continuing on the speaker.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }
            Task { @MainActor [weak self] in
                if reason == .oldDeviceUnavailable, self?.isPlaying == true {
                    self?.pause()
                } else if reason == .oldDeviceUnavailable, self?.resumeAfterInterruption == true {
                    // Review 7 Low (AirPods during call): the route is gone, so the call's end mustn't resume on the speaker.
                    self?.resumeAfterInterruption = false
                } else if reason == .oldDeviceUnavailable, let override = self?.transientOverride, override.overrideIsPlaying {
                    override.overridePause()   // Batch 433: headphones unplugged during the recap
                }
            }
        }
    }

    /// Recovers a streamed item that failed mid-playback (typically an expired access
    /// token in the asset URL): refresh the token and reload the current track at the
    /// current position. No-op for downloaded/offline books and capped to avoid loops.
    func handleStreamFailure() {
        guard let itemId = currentItemId,
              currentSession?.id.hasPrefix("offline-") == false,
              // Only streamed playback is affected; a local file isn't a token problem.
              DownloadManager.shared.localFileURL(itemId: itemId, trackIndex: currentTrackIndex) == nil,
              let tracks = currentSession?.audioTracks, currentTrackIndex < tracks.count,
              streamRecoveryAttempts < 3 else { return }
        // Polish pass (PB-5): the item's `.failed` status and `failedToPlayToEndTime` can
        // both report one failure; the second must not start a second reload.
        if let last = lastStreamRecoveryAt, Date().timeIntervalSince(last) < 2 { return }

        streamRecoveryAttempts += 1
        lastStreamRecoveryAt = Date()
        let trackStart = tracks[currentTrackIndex].startOffset ?? 0
        let resumeAt = max(0, currentTime - trackStart)
        let wasPlaying = isPlaying
        let index = currentTrackIndex
        streamRecoveryInFlight = true   // Batch 495 (P4)

        Task {
            await AudiobookshelfAPI.shared.ensureFreshAccessToken(force: true)
            await MainActor.run {
                self.streamRecoveryInFlight = false
                // Batch 495 (P4): a pause (listener, sleep timer, interruption) during the
                // token refresh wins over the intent captured at the failure.
                self.loadAndPlayTrack(at: index, seekTo: resumeAt, autoPlay: wasPlaying && self.isPlaying)
            }
        }
    }

    /// Batch 495 (REVIEW 2026-11-11 P4): whether a pause nobody asked for should be
    /// explained as a lost connection. Only for a streamed track the listener was playing,
    /// with no interruption waiting to resume it and no recovery reload still on its way.
    /// A deliberate pause, a sleep timer stop and an interruption all clear
    /// `listenerWasPlaying` before the check runs; a downloaded track isn't `isStreamed`.
    nonisolated static func shouldShowStreamLostNotice(isStreamed: Bool,
                                                       listenerWasPlaying: Bool,
                                                       interruptionPending: Bool,
                                                       recoveryInFlight: Bool) -> Bool {
        isStreamed && listenerWasPlaying && !interruptionPending && !recoveryInFlight
    }

    /// Batch 495 (P4): the current track plays from the server rather than a local file.
    var isCurrentTrackStreamed: Bool {
        guard let itemId = currentItemId, let session = currentSession,
              !session.id.hasPrefix("offline-") else { return false }
        return DownloadManager.shared.localFileURL(itemId: itemId, trackIndex: currentTrackIndex) == nil
    }

    /// Batch 495 (REVIEW 2026-11-11 P4): the lost-stream notice's Retry, and an explicit
    /// play on a failed item. Reloads the current track at the current position with a
    /// fresh recovery budget and starts it. Only ever called from a listener's action, so
    /// it never starts sound on its own.
    func retryAfterStreamLoss() {
        guard currentSession != nil else { return }
        streamLostNoticeShown = false
        reloadCurrentTrackAfterStreamLoss()
    }

    func reloadCurrentTrackAfterStreamLoss() {
        guard let tracks = currentSession?.audioTracks, currentTrackIndex < tracks.count else { return }
        streamRecoveryAttempts = 0
        lastStreamRecoveryAt = nil
        let index = currentTrackIndex
        let resumeAt = max(0, currentTime - (tracks[index].startOffset ?? 0))
        streamRecoveryInFlight = true
        let requestedAt = Date()
        Task {
            await AudiobookshelfAPI.shared.ensureFreshAccessToken()
            await MainActor.run {
                self.streamRecoveryInFlight = false
                // The session may have been stopped or replaced while the token refreshed.
                guard self.currentTrackIndex == index, self.currentSession != nil else { return }
                // A pause after the tap (lock screen, sleep timer) cancels the start.
                let pausedSinceTap = self.pausedAt.map { $0 > requestedAt } ?? false
                self.loadAndPlayTrack(at: index, seekTo: resumeAt, autoPlay: !pausedSinceTap)
            }
        }
    }
}
