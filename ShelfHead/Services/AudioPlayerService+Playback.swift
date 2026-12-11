// Playback control: starting a session, chapter overrides, loading tracks.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation

extension AudioPlayerService {
    // MARK: - Playback Control

    /// The one place chapters made on this device replace the server's: a copy of `session`
    /// whose chapters are `ChapterOverrideStore`'s resolution of the server ones (and no
    /// "couldn't read N chapters" note, which described the list that's been replaced).
    /// Returns `session` untouched when nothing differs.
    private func sessionResolvingChapterOverride(_ session: PlaybackSession, itemId: String?) -> PlaybackSession {
        let server = serverChapters ?? []
        let wanted: [Chapter]?
        let dropped: Int
        if ChapterOverrideStore.isApplied(itemId: itemId, server: server) {
            wanted = ChapterOverrideStore.resolvedChapters(itemId: itemId, server: server)
            dropped = 0
        } else {
            wanted = serverChapters
            dropped = serverDroppedChapterCount
        }
        let same = Self.sameChapters(wanted, session.chapters)
        if same && dropped == session.droppedChapterCount { return session }
        return PlaybackSession(
            id: session.id,
            libraryItemId: session.libraryItemId,
            mediaType: session.mediaType,
            duration: session.duration,
            playMethod: session.playMethod,
            audioTracks: session.audioTracks,
            currentTime: session.currentTime,
            startTime: session.startTime,
            chapters: wanted,
            libraryItem: session.libraryItem,
            droppedChapterCount: dropped
        )
    }

    nonisolated private static func sameChapters(_ a: [Chapter]?, _ b: [Chapter]?) -> Bool {
        let a = a ?? [], b = b ?? []
        guard a.count == b.count else { return false }
        return zip(a, b).allSatisfy { $0.id == $1.id && $0.start == $1.start && $0.end == $1.end && $0.title == $1.title }
    }

    /// Re-resolves the live session's chapters after chapters made on this device were saved
    /// or removed (`.shelfheadChapterOverrideChanged`), and refreshes everything that was
    /// derived from the old list: Now Playing (chapter title/number/count and the
    /// chapter-relative elapsed/duration, via `updateNowPlaying()`, which also rewrites the
    /// shared widget/Watch snapshot), plus the per-chapter bookkeeping the time observer keeps.
    func reloadChapterOverride() {
        guard let session = currentSession else { return }
        let resolved = sessionResolvingChapterOverride(session, itemId: currentItemId)
        guard resolved.droppedChapterCount != session.droppedChapterCount
                || !Self.sameChapters(resolved.chapters, session.chapters) else { return }
        currentSession = resolved
        lastHapticChapterId = nil
        lastAutoSkippedChapterId = nil
        chapterSkipLastTickTime = currentTime
        lastPublishedChapterId = nil
        updateNowPlaying()
    }

    /// Review Medium 9 (30 October 2026): whether starting `new` should first sync and close
    /// the session that is loaded now. True only when a session is loaded, it is for a
    /// different book, and it isn't literally the same server session (a prefetched session
    /// handed over for gapless auto-advance is a *new* session id for the *next* book, so
    /// it still closes the finished one; re-handing the live session closes nothing).
    ///
    /// Review 2 Low (Playback) (30 October 2026): the book comparison is gone. A podcast
    /// episode switch (same `libraryItemId`) and a fresh session for the same book also
    /// leave the old session open; any differing session id closes it.
    nonisolated static func shouldCloseOutPreviousSession(
        loadedSessionId: String?, loadedItemId: String?, newSessionId: String, newItemId: String?
    ) -> Bool {
        guard let loadedSessionId else { return false }
        return loadedSessionId != newSessionId
    }

    /// Review 2 High 2 (30 October 2026): while a mixtape plays clips, no position may be
    /// written as a book's saved position (iCloud, server, session close). Pure, for tests.
    nonisolated static func shouldRecordPosition(suppressed: Bool) -> Bool { !suppressed }

    /// Review 2 High 2 (30 October 2026): called by `MixtapePlayer` just before it turns
    /// suppression on. Saves the loaded book's real position and closes its session, so the
    /// clips that follow can't leave it open or overwrite it. The session is closed, so the
    /// caller must start a fresh one if it keeps using this book.
    func flushAndCloseForMixtape() {
        // Review 4 Low (second close): from the stale post-mixtape state (suppressed, not driving)
        // the previous clip session stays open: closing sends `currentTime`, which is a clip
        // position, and the API can't omit it. The server expires idle sessions; left as is.
        guard currentSession != nil, !suppressProgressSync else { return }
        if let itemId = currentItemId {
            CloudPositionStore.shared.record(itemId: itemId, currentTime: currentTime, duration: duration, force: true)
        }
        syncProgress()
        closeSession()
    }

    /// Returns false (and changes nothing) when the session has no audio tracks, so the
    /// caller can surface its failure alert. Review Medium 10 (30 October 2026): this used
    /// to replace `currentSession` first and bail afterwards, leaving the old audio playing
    /// under the new title with the periodic sync writing its position onto the new book.
    @discardableResult
    func startPlayback(session rawSession: PlaybackSession, startTime: Double? = nil) -> Bool {
        guard let tracks = rawSession.audioTracks, !tracks.isEmpty else {
            ShelfLog.error(.playback, "Playback session has no audio tracks; not switching")
            return false
        }
        let newItemId = rawSession.libraryItemId ?? rawSession.libraryItem?.id
        // Review Medium 9 (30 October 2026): switching books never saved or closed the
        // previous one (up to 30 s of position and listening time lost, old server session
        // left open). Same order as `stop()`: `syncProgress()` reports and zeroes the
        // accumulated listening time before `closeSession()` reads it. Both capture their
        // values synchronously and write in tracked tasks, so this doesn't delay the start.
        if Self.shouldCloseOutPreviousSession(
            loadedSessionId: currentSession?.id, loadedItemId: currentItemId,
            newSessionId: rawSession.id, newItemId: newItemId) {
            // Review 2 High 2 (30 October 2026): not while a mixtape is playing clips.
            if let itemId = currentItemId, Self.shouldRecordPosition(suppressed: suppressProgressSync),
               !Self.shouldSkipPauseRecord(resumedFromMixtapeClip: resumedFromMixtapeClip, listened: timeListenedSinceSync) {   // Review 7 Medium 1
                CloudPositionStore.shared.record(itemId: itemId, currentTime: currentTime, duration: duration, force: true)
            }
            syncProgress()
            closeSession()
        }
        // Review 7 Medium 2: a chapter / end-of-book sleep timer doesn't follow the listener to another book.
        if Self.shouldCancelSleepOnItemChange(option: sleepTimerOption, oldItemId: currentItemId, newItemId: newItemId),
           currentSession != nil {
            cancelSleepTimer()
        }
        serverChapters = rawSession.chapters
        serverDroppedChapterCount = rawSession.droppedChapterCount
        let session = sessionResolvingChapterOverride(rawSession, itemId: newItemId)
        currentSession = session
        currentItemId = session.libraryItemId ?? session.libraryItem?.id
        finishedSnapshotItemId = nil   // Batch 507: a loaded session (even the same book) is current again
        refreshSkipIntervals()   // Batch 499 (REVIEW 2026-11-11 F22): this book's own skip intervals
        if !mixtapeDriving { resumedFromMixtapeClip = false }   // Review 4 Low (quick play-pause): a fresh load isn't at a clip position
        // Review 3 High 3: a new session loaded by anything but the mixtape ends the post-mixtape
        // suppression (the previous clip session was closed out above, still suppressed).
        suppressProgressSync = Self.suppressionAfterExplicitAction(mixtapeDriving: mixtapeDriving, suppressed: suppressProgressSync)

        var rawStartOffset = startTime ?? session.currentTime ?? 0
        // Fallback: when the server can't be reached, adopt a further-along iCloud
        // position over the (possibly stale) one just resolved above. Never overrides
        // a reachable server's answer — see `CloudPositionStore.shouldAdoptCloudPosition`.
        if let cloudItemId = currentItemId,
           let cloud = CloudPositionStore.shared.position(forItemId: cloudItemId) {
            let serverReachable = ReachabilityStore.shared.status == .ok
            let localUpdatedAt = session.libraryItem?.mediaProgress?.lastUpdate
                .map { Date(timeIntervalSince1970: Double($0) / 1000) }
            if CloudPositionStore.shouldAdoptCloudPosition(
                cloud: cloud, localCurrentTime: rawStartOffset, localUpdatedAt: localUpdatedAt,
                serverReachable: serverReachable
            ) {
                rawStartOffset = cloud.currentTime
                ShelfLog.info(.playback, "Adopted iCloud position for \(cloudItemId)")
            }
        }
        duration = session.duration ?? 0
        // ARCH-9: clamp a finished-or-past-the-end saved position a hair before the
        // very end rather than resuming literally at the last sample — a genuinely
        // finished book (currentTime >= duration, from a manifest rounding past
        // duration, a Handoff resume, or reopening a completed book from the library)
        // would otherwise sit exactly at the boundary `moveToNextTrack`'s
        // didPlayToEndTime notification fires on, risking an immediate re-trigger of
        // natural-completion handling. `TrackTimeline.position` below already resolves
        // an at-or-past-duration offset to "end of the last track" rather than
        // silently matching no track at all (the actual root cause — see
        // TrackTimeline.swift) — this clamp is an additional safety margin on top.
        //
        // NEW-9 (follow-up review, 14 Aug 2026): the original `min(rawStartOffset,
        // max(0, duration - 1))` silently discarded the resume position whenever
        // `duration` was 0 or unknown (`session.duration` nil, or a manifest whose
        // duration the server never reported) — `max(0, 0 - 1) == 0`, so
        // `startOffset` collapsed to 0 regardless of `rawStartOffset`, and the next
        // `syncProgress()` call then wrote that 0 back to the server, permanently
        // losing the real position. This reintroduced ARCH-9 for exactly the input
        // class it exists to fix (offline sessions built from a manifest,
        // `DownloadedBook.localSession`; podcast-episode sessions,
        // `PlayerViewModel.swift`). Only clamp against `duration - 1` when there's
        // an actual duration to clamp against; otherwise trust the saved position
        // as-is (still floored at 0, in case of a corrupt negative value).
        let startOffset = duration > 0 ? min(rawStartOffset, duration - 1) : max(0, rawStartOffset)

        let timeline = TrackTimeline(tracks: tracks, chapters: session.chapters ?? [])
        let position = timeline.position(atAbsoluteTime: startOffset)
        let targetTrackIndex = position.trackIndex
        let trackSeekTime = position.offsetInTrack

        currentTrackIndex = targetTrackIndex
        // Reflect the resume position immediately so the lock screen / widget / sync
        // never momentarily report 0 (which previously wiped server progress).
        currentTime = startOffset
        hasReachedResumePosition = false
        streamRecoveryAttempts = 0
        streamLostNoticeShown = false   // Batch 495 (P4): a new start replaces the notice
        // Reset the per-session listen counter so time listened on the previous book
        // isn't attributed to this one on the first sync.
        timeListenedSinceSync = 0
        hasFiredNearEnd = false
        lastHapticChapterId = nil
        lastAutoSkippedChapterId = nil
        // A fresh start at the top of the book counts as "entering" the first chapter, so
        // its start trim applies; resuming anywhere else is not a boundary crossing.
        if let first = session.chapters?.first, abs(startOffset - first.start) < 0.5 {
            chapterSkipLastTickTime = first.start - 0.01
        } else {
            chapterSkipLastTickTime = startOffset
        }
        // Cleared before `loadAndPlayTrack` — which ends in `updateNowPlaying()` — so
        // the new book's opening chapter is published once there and the very first
        // periodic tick then finds the ids already in agreement. Not clearing it would
        // leave the previous book's chapter id here, which for a book whose resume
        // point happens to land in the same-numbered chapter would suppress that first
        // publish; clearing it and NOT publishing in `loadAndPlayTrack` would instead
        // cost one redundant publish on the first tick.
        lastPublishedChapterId = nil
        applyScheduledSleepTimerIfNeeded()
        loadAndPlayTrack(at: targetTrackIndex, seekTo: trackSeekTime)

        // Batch 327: the one place the iOS 27 `MediaSession` asks to own the
        // now-playing surfaces. The classic path has no equivalent step
        // (`MPNowPlayingInfoCenter` is implicitly whoever wrote to it last), and this is
        // per-session rather than per-resume on purpose — see
        // `NowPlayingSessionBridge.playbackDidStart()`.
        if #available(iOS 27, *), NowPlayingSessionBridge.backend == .session {
            NowPlayingSessionBridge.shared.playbackDidStart()
        }

        // Load cover art for lock screen / Dynamic Island
        if let itemId = session.libraryItemId {
            loadNowPlayingArtwork(for: itemId)
        } else if let itemId = session.libraryItem?.id {
            loadNowPlayingArtwork(for: itemId)
        }
        return true
    }

    func loadAndPlayTrack(at index: Int, seekTo time: Double = 0, autoPlay: Bool = true) {
        guard let tracks = currentSession?.audioTracks, index < tracks.count else { return }
        // A new track is now loading; clear the end-of-track advance guard.
        isAdvancingTrack = false

        guard let resolved = assetURL(forTrackAt: index) else { return }

        let asset: AVURLAsset
        if let headers = resolved.headers {
            asset = AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        } else {
            asset = AVURLAsset(url: resolved.url)
        }
        let playerItem = AVPlayerItem(asset: asset)
        // Batch 440: opt-in Spatial Audio (see SpatialAudioStatus.swift).
        playerItem.allowedAudioSpatializationFormats = SpatialAudioStatus.formats(forEnabled: SettingsStore.spatialAudioEnabled)

        // Audio tap (see AudioProcessingChain.swift): attached only when some processing is on
        // (volume boost, bass/treble, Clearer voices, Even volume). Merely having a tap pulls
        // AVFoundation off its hardware-assisted path for the whole track, so tracks with
        // everything neutral get none (Batch 4x battery fix). Batch 438 factored the attach
        // into `attachAudioProcessing` so `refreshAudioProcessing()` can use it mid-track.
        attachAudioProcessing(to: playerItem, asset: asset, trackIndex: index)

        // Batch 456: name this item for SharePlay *before* it becomes current, because the
        // coordinator's delegate asks for the identifier as soon as the item is set.
        registerCoordinationIdentifier(for: playerItem, trackIndex: index)

        if player == nil {
            player = AVPlayer(playerItem: playerItem)
            // Attached once per AVPlayer instance rather than per item, because
            // `timeControlStatus` lives on the player and survives
            // `replaceCurrentItem` (fix 6.E).
            observeTimeControlStatus()
        } else {
            player?.replaceCurrentItem(with: playerItem)
        }
        // Batch 456: a new AVPlayer (first load, or after `reloadCurrentTrack`) has a fresh
        // playbackCoordinator, so a live SharePlay session is re-attached here.
        applyPlaybackCoordination()
        if let itemId = currentItemId { onTrackLoaded?(itemId, index) }

        statusObservation?.invalidate()
        statusObservation = nil
        // A new item is loading: whatever the previous one still owed is void, and any
        // in-flight "did the player stop underneath us?" check would now be looking at
        // a pause that IS ours (this reload). Both reset before `pendingItemStart` is
        // re-armed below.
        cancelUnexpectedPauseCheck()
        pendingStartSeekAttempts = 0
        pendingStartGeneration += 1
        pendingItemStart = PendingItemStart(seekOffsetInTrack: time > 0 ? time : nil,
                                            autoPlay: autoPlay,
                                            generation: pendingStartGeneration)

        let trackStart = tracks[index].startOffset ?? 0
        currentTime = trackStart + time
        hasReachedResumePosition = (time <= 0)
        setupTimeObserver()

        // Seek to the resume point (if any) and begin playback ONLY once the item is
        // ready. Calling play()/seek before `.readyToPlay` is unreliable and can leave
        // the player paused or stuck at 0 — the cause of "won't play, just sits there".
        // The work itself lives in `applyPendingItemStart()` (fixes 6.A/6.B — it reads
        // the seek target and the play/don't-play intent out of `pendingItemStart` at
        // fire time instead of closing over the values this call was made with).
        // Polish pass (PB-5): the observation now lives for the item's whole lifetime
        // (it used to be removed at `.readyToPlay`), so a `.failed` that arrives after the
        // item was ready — a stream that dies mid-book — is seen here too, not only through
        // `failedToPlayToEndTimeNotification`. It is replaced/invalidated wherever the item
        // is (`loadAndPlayTrack`, `stop`, the media-services rebuild).
        let isLocalTrack = resolved.url.isFileURL   // Batch 499 (F11): downloads stay direct
        let alreadyReady = playerItem.status == .readyToPlay
        do {
            statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                // KVO callbacks aren't guaranteed on the main thread; hop before touching
                // any observable/player state (including invalidating the observation).
                let status = item.status
                // Captured unconditionally (not just #if DEBUG) so a real failure is visible
                // in "Export Diagnostics" too, not only in a debug console — but routed
                // through `ShelfLog.error`, never a raw `print`, because AVFoundation/
                // URLSession error descriptions often embed the *full failing URL*
                // (`NSURLErrorFailingURLStringErrorKey`) including its query string. If
                // `streamWithURLToken` is enabled (see `assetURL`), that URL can contain
                // `?token=<access token>` — `ShelfLog.error` runs this through
                // `ShelfLog.redact` before it touches the log or the diagnostics buffer, so
                // the token never reaches either even in that mode. A bare `print` would have
                // bypassed that redaction entirely.
                let errorDescription = item.error?.localizedDescription
                let itemError = item.error   // Batch 499 (REVIEW 2026-11-11 F11): for the transcode-fallback decision
                // CRIT-3 follow-up: same fix as the seek-completion handler above —
                // unwrap the weak capture here, before creating the `Task`, rather
                // than referencing the captured-var `self` from inside it.
                guard let self else { return }
                Task { @MainActor in
                    switch status {
                    case .readyToPlay:
                        self.applyPendingItemStart()
                    case .failed:
                        self.statusObservation?.invalidate()
                        self.statusObservation = nil
                        // Polish pass (PB-5): a failure after the item had already become
                        // ready is a mid-playback stream failure — hand it to the same
                        // recovery `failedToPlayToEndTimeNotification` uses (token refresh +
                        // reload, capped; no-op for local files). A failure before ready
                        // keeps the original handling below.
                        let failedAfterReady = self.pendingItemStart == nil && self.hasReachedResumePosition
                        self.hasReachedResumePosition = true
                        // Nothing is ever going to become ready for this item, so the
                        // owed start work can't be honoured — drop it rather than
                        // leaving `pendingItemStart` non-nil forever, which would
                        // permanently suppress the unexpected-pause reconciliation
                        // (fix 6.E treats a pending item load as "our" pause).
                        self.pendingItemStart = nil
                        self.isBuffering = false
                        ShelfLog.error(.playback, "Player item failed: \(errorDescription ?? "unknown")")
                        // An item that will never become ready can't be playing, so
                        // don't leave every surface claiming it is. No new
                        // `timeControlStatus` change is coming (the player was already
                        // `.paused`), so the reconciliation has to be asked for here.
                        self.scheduleUnexpectedPauseCheck()
                        if failedAfterReady { self.handleStreamFailure() }
                        // Batch 499 (REVIEW 2026-11-11 F11): a format failure before the item ever became
                        // ready, on a streamed direct-play book → one retry as an HLS transcode.
                        else if Self.shouldRetryWithTranscode(
                            error: itemError, isLocalFile: isLocalTrack,
                            playMethod: self.currentSession?.playMethod,
                            mediaType: self.currentSession?.mediaType,
                            alreadyRetried: self.transcodeRetriedSessionId == self.currentSession?.id) {
                            self.retryWithTranscode()
                        }
                    default:
                        break
                    }
                }
            }
        }
        if alreadyReady { applyPendingItemStart() }

        updateNowPlaying()
    }
}
