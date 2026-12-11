// Now Playing info, remote transport controls, the shared widget snapshot, Control
// Center reloads, Handoff and artwork.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import WidgetKit

extension AudioPlayerService {
    // MARK: - Now Playing Info

    nonisolated func setupRemoteTransportControls() {
        let commandCenter = MPRemoteCommandCenter.shared()

        // Remote-command callbacks aren't a guaranteed main-thread boundary, but they
        // mutate player/observable/Now-Playing/widget state — hop to the main actor.
        // Batch 433: while a `transientOverride` (the recap montage) is set, play/pause/toggle/skip/
        // next/previous go to it instead of the book; scrubbing, rate changes keep their meaning
        // (rate is picked up by the recap's own player), and bookmarking is ignored.
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overridePlay() } else { self?.play() }
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overridePause() } else { self?.pause() }
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overrideTogglePlayPause() } else { self?.togglePlayPause() }
            }
            return .success
        }

        // CRIT-3: reads `SettingsStore.skipForwardInterval`/`skipBackwardInterval`
        // directly rather than `self.skipForwardInterval`/`skipBackwardInterval` (the
        // main-actor-isolated instance properties those are seeded from) — this
        // function is `nonisolated` (see `init()`'s doc comment) and, since the
        // follow-up review's thread-safety fix, called once from a `Task {
        // @MainActor in ... }` scheduled at the very end of singleton construction,
        // before anything realistically could have changed the instance properties
        // from their `SettingsStore`-seeded initial values. The two are identical
        // at that point either way, so this is not a behavior change.
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: SettingsStore.skipForwardInterval)]
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overrideSkip(forward: true) } else { self?.skipForward() }
            }
            return .success
        }

        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: SettingsStore.skipBackwardInterval)]
        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overrideSkip(forward: false) } else { self?.skipBackward() }
            }
            return .success
        }

        // HIG audit 2026-09-17 L1: the classic backend (this function only runs when
        // `NowPlayingSessionBridge.backend == .classic`, per the `init()` gate above)
        // never registered a playback-rate remote command, so Siri/CarPlay/headphones
        // couldn't change speed on iOS 17–26. Mirrors the iOS 27 session backend's
        // `.changePlaybackRate(supported:)` target (`NowPlayingSessionBridge.swift:372`),
        // sharing the same speed ladder (`NowPlayingSessionRules.supportedRates()`) and
        // the same `setPlaybackRate(_:)` setter.
        commandCenter.changePlaybackRateCommand.supportedPlaybackRates =
            NowPlayingSessionRules.supportedRates().map { NSNumber(value: $0) }
        commandCenter.changePlaybackRateCommand.isEnabled = true
        commandCenter.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            // Pull the Float out before hopping actors — the event itself isn't Sendable
            // (same shape as `changePlaybackPositionCommand` below with `positionTime`).
            let rate = event.playbackRate
            Task { @MainActor [weak self] in self?.setPlaybackRate(rate) }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Batch 433: the recap montage has no scrubbing (its marks are the unit); don't
                // let a scrub seek the paused book underneath it.
                if self.transientOverride != nil { return }
                // `position` arrives in whatever coordinate space `updateNowPlaying()`
                // published as the scrubber's 0...duration range — since that's now
                // chapter-relative whenever a chapter is playing, convert back to
                // absolute book time (`seek(to:)`'s coordinate space) by adding the
                // current chapter's start offset. Chapterless books publish absolute
                // book time already, so `currentChapter == nil` needs no adjustment.
                let absolute = (self.currentChapter?.start ?? 0) + position
                self.seek(to: absolute)
            }
            return .success
        }

        // Next/previous track controls map to chapter navigation.
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overrideSkip(forward: true) } else { self?.skipToNextChapter() }
            }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if let override = self?.transientOverride { override.overrideSkip(forward: false) } else { self?.skipToPreviousChapter() }
            }
            return .success
        }

        // Bookmark the current moment from the lock screen / headphones (parity with
        // CarPlay's bookmark button). MPFeedbackCommand shows a bookmark affordance.
        commandCenter.bookmarkCommand.isEnabled = true
        commandCenter.bookmarkCommand.localizedShortTitle = String(localized: "Bookmark", comment: "Lock screen / headphones command title for adding a bookmark")
        commandCenter.bookmarkCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.transientOverride == nil,
                      let itemId = self.currentItemId, self.currentTime > 0 else { return }
                let time = self.currentTime
                // Queued if the write fails — the lock screen and headphone remote have no
                // way to report an error, so this used to be the most silent of the eight
                // bookmark call sites.
                // Batch 490 (REVIEW 2026-11-11 V8): same default title as the player's.
                await BookmarkSyncService.shared.create(
                    itemId: itemId, time: time,
                    title: BookmarkDefaultTitle.make(chapterTitle: self.currentChapter?.title, time: time))
            }
            return .success
        }
    }

    /// Batch 433: lets `RecapPlaybackController` republish Now Playing (classic backend; the session
    /// backend re-reads its model on its own) after its state changes.
    func refreshNowPlaying() {
        updateNowPlaying()
    }

    /// Batch 433: streaming sources for cutting narrator clips out of the book that is loaded in
    /// the player when it isn't downloaded. Built from the same URLs + auth headers playback uses
    /// (`assetURL(forTrackAt:)`); nil for any other book. `tracks` use array positions as indices,
    /// matching `DownloadManager.localFileURL(itemId:trackIndex:)`.
    func recapStreamSource(forItemId itemId: String)
        -> (asset: (Int) -> AVURLAsset?, tracks: [(index: Int, startOffset: Double, duration: Double)])? {
        guard currentItemId == itemId, let tracks = currentSession?.audioTracks, !tracks.isEmpty else { return nil }
        var assets: [Int: AVURLAsset] = [:]
        var layout: [(index: Int, startOffset: Double, duration: Double)] = []
        var cursor = 0.0
        for index in tracks.indices {
            let start = tracks[index].startOffset ?? cursor
            let length = tracks[index].duration ?? 0
            layout.append((index, start, length))
            cursor = start + length
            guard let resolved = assetURL(forTrackAt: index) else { continue }
            if let headers = resolved.headers {
                assets[index] = AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            } else {
                assets[index] = AVURLAsset(url: resolved.url)
            }
        }
        return ({ assets[$0] }, layout)
    }

    func updateNowPlaying() {
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = currentSession?.libraryItem?.title ?? String(localized: "Unknown", comment: "Fallback now-playing title when the book has no title")
        nowPlayingInfo[MPMediaItemPropertyArtist] = currentSession?.libraryItem?.authorName ?? ""
        // Chapter title as the album line whenever one exists, so surfaces that show a
        // third line of text (lock screen, CarPlay) can indicate which chapter the
        // now-chapter-relative progress below belongs to, without displacing the author.
        if let chapter = currentChapter, !chapter.title.isEmpty {
            nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = chapter.title
        }
        // HIG audit 2026-09-17 M8: MPNowPlayingInfoCenter's own docs ask for "as many
        // information properties as you can" — chapter number/count were missing next to
        // the chapter-title write above. Number is zero-based per Apple's documentation.
        if let chapter = currentChapter, let index = chapters.firstIndex(where: { $0.id == chapter.id }) {
            nowPlayingInfo[MPNowPlayingInfoPropertyChapterNumber] = index
            nowPlayingInfo[MPNowPlayingInfoPropertyChapterCount] = chapters.count
        }
        // Elapsed/duration are chapter-relative whenever a chapter is playing (`start`/
        // `end` are absolute book-time offsets, same coordinate space as `currentTime`),
        // falling back to whole-book values for chapterless books. This is a shared,
        // system-wide change — MPNowPlayingInfoCenter has no way to publish different
        // values to CarPlay vs. the lock screen/Control Center/AirPods, so all of them
        // now show chapter progress rather than book progress. The scrubber-drag path
        // (`changePlaybackPositionCommand` above) converts back to absolute time using
        // `currentChapter?.start`, matching this same coordinate space.
        if let chapter = currentChapter {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime - chapter.start
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = chapter.end - chapter.start
        } else {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        }
        // Polish pass (PB-3): rate 0 while the player is waiting for data, so the system
        // doesn't extrapolate elapsed time through a stall. MPNowPlayingInfoPropertyElapsedPlaybackTime
        // is "automatically calculated, by the system, from the previously provided elapsed
        // time and the playback rate" (developer.apple.com/documentation/mediaplayer/mpnowplayinginfopropertyelapsedplaybacktime),
        // so a nonzero rate before audio actually renders makes it run ahead. Republished
        // on `.waiting` → `.playing` in `handleTimeControlStatus`.
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = Self.nowPlayingRate(isPlaying: isPlaying, isBuffering: isBuffering, playbackRate: playbackRate)
        // Without this, the system's elapsed-time extrapolation between updates is
        // subtly wrong at non-1x speeds (it needs to know the rate to project forward
        // from ElapsedPlaybackTime even while paused/scrubbing).
        nowPlayingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] = playbackRate

        // Batch 433: while the recap montage owns Now Playing, publish its title/subtitle/position
        // instead of the book's (the book's cover stays). It runs at the book's playback speed.
        if let override = transientOverride {
            nowPlayingInfo[MPMediaItemPropertyTitle] = override.overrideTitle
            nowPlayingInfo[MPMediaItemPropertyArtist] = override.overrideSubtitle
            nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = nil
            nowPlayingInfo[MPNowPlayingInfoPropertyChapterNumber] = nil
            nowPlayingInfo[MPNowPlayingInfoPropertyChapterCount] = nil
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = override.overrideElapsed
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = override.overrideDuration
            nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = override.overrideIsPlaying ? playbackRate : 0.0
        }

        // Set artwork if we have it
        if let artwork = nowPlayingArtwork {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
        }

        // Batch 327: the ONE line the session backend must not execute. Everything else
        // in this method — `lastPublishedChapterId`, the shared App Group snapshot, the
        // widget reload, the Handoff activity — feeds the widgets and the Watch, which
        // have nothing to do with which now-playing API the phone uses, so all of it
        // stays unconditional. The dictionary above is still built either way; that
        // costs a few allocations per publish and keeps this gate to a single line.
        if NowPlayingSessionBridge.backend == .classic {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        }
        // Recorded here rather than at the (one) periodic-tick call site so every path
        // that publishes — play/pause, seek, rate change, track change, artwork
        // arrival — keeps this in step. In particular a seek that lands in a different
        // chapter updates it as a side effect, so `updateCurrentTime`'s boundary check
        // then correctly finds nothing owed instead of publishing a second time.
        lastPublishedChapterId = currentChapter?.id

        writeSharedPlaybackSnapshot()
        publishControlState(writeSnapshot: false)
        reloadWidgetsThrottled()

        // Publish a Handoff activity so another device can pick up this book + position.
        updateHandoffActivity()
    }

    /// Share the current playback state with the Home/Lock-Screen widget via the App
    /// Group. Split out from `updateNowPlaying()` so the periodic "keep this fresh"
    /// touch below can call it WITHOUT also triggering `reloadWidgetsThrottled()` —
    /// the widget's pre-generated timeline entries already extrapolate progress
    /// forward on their own (see M1), so a reload isn't needed just to keep
    /// `updatedAt` current; forcing one every ~20s during long uninterrupted
    /// playback would burn through WidgetKit's reload budget for no visual benefit.
    func writeSharedPlaybackSnapshot() {
        // Batch 507: every snapshot write (`updateNowPlaying()`, `publishControlState()`, the
        // periodic freshness touch) comes through here, so this one gate keeps a finished
        // book's cleared snapshot cleared. Now Playing itself is still published.
        guard Self.shouldWriteSharedSnapshot(currentItemId: currentItemId,
                                             finishedItemId: finishedSnapshotItemId) else { return }
        SharedPlayback.write(.init(
            itemId: currentItemId ?? "",
            title: currentSession?.libraryItem?.title ?? "",
            author: currentSession?.libraryItem?.authorName ?? "",
            currentTime: currentTime,
            duration: duration,
            isPlaying: isPlaying,
            updatedAt: Date(),
            rate: Double(playbackRate),
            // WATCH-3: so the widget's skip buttons can show the real configured
            // interval instead of a hardcoded 15/30.
            skipBackwardInterval: skipBackwardInterval,   // Batch 499 (F22): effective for this book
            skipForwardInterval: skipForwardInterval,
            sleepTimerActive: sleepTimerOption != .off,
            sleepTimerDefaultMinutes: SettingsStore.defaultSleepTimerMinutes,
            // So the large widget's chapter row can show a title next to its skip
            // buttons; nil for a chapterless book/episode.
            chapterTitle: currentChapter?.title,
            // Batch 505 (W3): the Control Centre sleep timer's "Until 11:42 pm".
            sleepTimerEndDate: sleepControlState?.endDate,
            sleepTimerKind: sleepControlState?.kind,
            sleepTimerWallRemaining: sleepControlState?.pausedRemaining
        ))
    }

    /// Batch 507: whether the shared widget snapshot may be written. Not while the loaded book
    /// is the one that was finished. Pure, for tests.
    nonisolated static func shouldWriteSharedSnapshot(currentItemId: String?, finishedItemId: String?) -> Bool {
        guard let finishedItemId else { return true }
        return currentItemId != finishedItemId
    }

    /// Batch 507: whether a seek leaves a finished book finished, i.e. it lands where the
    /// widgets themselves would call it finished (`SharedPlayback.isFinished`, paused). A
    /// skip forward at the end keeps the hold; a seek back into the book lifts it. Pure, for tests.
    nonisolated static func keepsFinishedSnapshotHold(afterSeekTo target: Double, duration: Double) -> Bool {
        SharedPlayback.isFinished(currentTime: target, duration: duration, isPlaying: false)
    }

    /// Batch 505 (W3): the armed timer in wall-clock terms, from the sleep Live Activity's
    /// own pure function; nil when no timer is armed.
    private var sleepControlState: SleepTimerActivityState? {
        LiveActivityController.sleepState(
            option: sleepTimerOption, remaining: sleepTimerRemaining, hasMediaTarget: sleepTargetTime != nil,
            isPlaying: isPlaying, rate: Double(playbackRate), currentTime: currentTime, duration: duration,
            title: "", now: Date())
    }

    /// Writes the shared snapshot (when a session is loaded) and asks Control Center to
    /// re-read the two stateful controls, but only when the state they show has actually
    /// changed — control reloads are budgeted like widget reloads.
    func publishControlState(writeSnapshot: Bool = true) {
        if writeSnapshot, currentSession != nil { writeSharedPlaybackSnapshot() }
        let sleep = sleepControlState
        let state = ControlState(
            isPlaying: isPlaying, sleepTimerActive: sleepTimerOption != .off,
            sleepDisplay: SharedPlayback.sleepTimerControlDisplay(
                active: sleepTimerOption != .off, kind: sleep?.kind, endDate: sleep?.endDate,
                wallRemaining: sleep?.pausedRemaining, now: Date()))
        guard state != lastPublishedControlState else { return }
        lastPublishedControlState = state
        reloadControlCenterControls()
    }

    func reloadControlCenterControls() {
        guard #available(iOS 18.0, *) else { return }
        SharedPlayback.flush()   // same reason as reloadWidgetsThrottled(): the provider must read the value we just queued
        ControlCenter.shared.reloadControls(ofKind: SharedPlayback.playbackControlKind)
        ControlCenter.shared.reloadControls(ofKind: SharedPlayback.sleepTimerControlKind)
    }

    /// `updateNowPlaying()` now runs on every seek (not just play/pause/track change),
    /// so scrubbing the progress slider could fire a widget-timeline reload per seek.
    /// WidgetKit budgets reloads and starts silently dropping them if you're too
    /// chatty — coalesce to at most once every few seconds, with a trailing call so
    /// the final position still lands.
    /// Polish pass (WG-2): whether a reload may skip the throttle. A play/pause flip is
    /// the one change the widget must show immediately; everything else (seeks, chapter
    /// changes, artwork) stays coalesced. Pure for tests.
    nonisolated static func shouldReloadWidgetsNow(
        elapsedSinceLastReload: TimeInterval, minInterval: TimeInterval,
        lastPublishedIsPlaying: Bool?, isPlaying: Bool
    ) -> Bool {
        if elapsedSinceLastReload >= minInterval { return true }
        if let last = lastPublishedIsPlaying, last != isPlaying { return true }
        return false
    }

    private func reloadWidgetsThrottled() {
        let minInterval: TimeInterval = 5
        let elapsed = Date().timeIntervalSince(lastWidgetReloadAt)
        let shouldNow = Self.shouldReloadWidgetsNow(
            elapsedSinceLastReload: elapsed, minInterval: minInterval,
            lastPublishedIsPlaying: lastWidgetReloadIsPlaying, isPlaying: isPlaying)
        // Recorded on every call, including the trailing-reload path below, so the
        // flip detection compares against the state the widget was last asked to show.
        defer { if shouldNow { lastWidgetReloadIsPlaying = isPlaying } }
        if shouldNow {
            lastWidgetReloadAt = Date()
            // Item 24: `SharedPlayback.write(_:)` (called just above, in
            // `updateNowPlaying()`) now hands its encode+write to a coalesced background
            // queue instead of writing inline, so the freshest snapshot isn't guaranteed
            // to have landed in the App Group `UserDefaults` yet. `flush()` blocks only
            // until that queue is caught up — cheap, and only paid here, at most once
            // per `minInterval` — so the widget's timeline provider reads the value this
            // call actually meant to publish rather than whatever was there before it.
            SharedPlayback.flush()
            WidgetCenter.shared.reloadAllTimelines()
        } else if !widgetReloadScheduled {
            widgetReloadScheduled = true
            let delay = minInterval - elapsed
            // @MainActor to match how this is entered everywhere else — without it,
            // this delayed continuation resumes on the concurrency thread pool and
            // mutates `widgetReloadScheduled`/`lastWidgetReloadAt` off the main thread
            // while every other call path touches them from the main thread.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
                guard let self else { return }
                self.widgetReloadScheduled = false
                self.lastWidgetReloadAt = Date()
                self.lastWidgetReloadIsPlaying = self.isPlaying
                SharedPlayback.flush()
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    private func updateHandoffActivity() {
        guard let itemId = currentItemId, currentSession != nil else {
            playbackActivity?.invalidate()
            playbackActivity = nil
            return
        }
        let activity = playbackActivity ?? NSUserActivity(activityType: Self.playbackActivityType)
        activity.title = currentSession?.libraryItem?.title ?? String(localized: "Audiobook", comment: "Fallback Handoff activity title")
        activity.isEligibleForHandoff = true
        activity.userInfo = ["itemId": itemId, "currentTime": currentTime]
        activity.becomeCurrent()
        playbackActivity = activity
    }

    /// Whether a finished artwork decode is still the one that should be shown.
    ///
    /// Pure and `nonisolated` so it's unit-testable without a live network fetch — same
    /// precedent as `shouldRepublishNowPlaying`/`shouldRetargetPendingSeek` above.
    nonisolated static func shouldApplyFetchedArtwork(
        fetchedItemId: String, currentItemId: String?,
        fetchGeneration: Int, currentGeneration: Int
    ) -> Bool {
        currentItemId == fetchedItemId && fetchGeneration == currentGeneration
    }

    /// Fetches the cover image from the server and sets it as Now Playing artwork.
    ///
    /// Fix 9.2 (REVIEW-2026-09-09.md): the decode, the 240×240 thumbnail and the JPEG
    /// encode all used to run on the main actor. The `await MainActor.run` at the end
    /// says the code believed otherwise, but with `SWIFT_APPROACHABLE_CONCURRENCY`
    /// (`NonisolatedNonsendingByDefault`) a bare `Task {}` created in a `@MainActor`
    /// method *inherits* main isolation — so a full-size cover decode plus two
    /// re-encodes happened on the main thread at every track change, which is exactly
    /// when the player UI is also being rebuilt. The image work now happens inside
    /// `Task.detached`, matching `CoverImageCache.prefetch`'s shape; only the property
    /// assignments, the App Group cover write and `updateNowPlaying()` stay on main.
    func loadNowPlayingArtwork(for itemId: String) {
        // Design review 2026-09-23 PL-2: this used to always hand-build a server cover
        // URL, so a downloaded book playing offline never showed Lock Screen/CarPlay
        // artwork for the whole session. `shelfCoverURL` prefers the local `file://`
        // cover for a downloaded book (falling back to the server URL otherwise), and
        // `authorizedData(for:)` below already has a dedicated branch for `file://`.
        guard let url = shelfCoverURL(itemId: itemId, width: 600) else { return }
        nowPlayingArtworkGeneration += 1
        let generation = nowPlayingArtworkGeneration

        Task { [weak self] in
            do {
                // Item 6d (REVIEW-2026-09-09 remaining): this used to build its own
                // `AuthStore.authorizedRequest(url:)` and hand it straight to
                // `URLSession.shared.data(for:)`. That fixed the older
                // missing-custom-headers bug but left the *other* half of the known
                // "bypasses the API type" pattern (CLAUDE.md; the Watch-covers and
                // `CarPlayImageLoader` bugs) in place: no refresh-and-retry-once on a 401.
                // Behind a reverse proxy issuing short-lived tokens, the first artwork
                // fetch after a token expiry simply 401'd and the lock screen kept the
                // previous book's cover — or none at all — until the next track change
                // happened to land inside a fresh token's window.
                //
                // `authorizedData(for:)` builds the request through the very same
                // `AuthStore.authorizedRequest(url:)` (bearer token + per-account custom
                // headers), so the request on the wire is unchanged; what's added is the
                // single refresh-and-retry and the `APIError` mapping for non-2xx, which
                // the `catch` below already treats the same way as any other failure.
                let data = try await AudiobookshelfAPI.shared.authorizedData(for: url)
                // Decode + thumbnail + JPEG encode, all off the main actor. `.value`
                // keeps the ordering semantics the old code had: nothing is applied
                // until this returns, and the staleness check below then runs on main
                // against the *current* state rather than the state at fetch time.
                let prepared = await Task.detached(priority: .userInitiated) { () -> (image: UIImage, coverData: Data?)? in
                    guard let image = UIImage(data: data) else { return nil }
                    // Downscale for the widget snapshot (keep App Group storage small).
                    let widgetImage = image.preparingThumbnail(of: CGSize(width: 240, height: 240)) ?? image
                    return (image, widgetImage.jpegData(compressionQuality: 0.7))
                }.value
                guard let prepared, let self else { return }
                // Guard against a slow fetch landing after the user switched books,
                // which would show the previous title's cover — and against a slow
                // decode for *this* book losing a race with a newer one (see
                // `nowPlayingArtworkGeneration`).
                guard Self.shouldApplyFetchedArtwork(
                    fetchedItemId: itemId, currentItemId: self.currentItemId,
                    fetchGeneration: generation,
                    currentGeneration: self.nowPlayingArtworkGeneration) else { return }
                let image = prepared.image
                self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.nowPlayingCoverData = prepared.coverData
                // Written once per track change (not per playback tick, unlike the
                // old embedded-in-Snapshot approach) — the widget reads this file
                // directly at render time instead of carrying it on every entry.
                //
                // Deliberately still on main, unlike the image work above: `stop()`
                // calls `SharedPlayback.writeCover(nil)` synchronously on the main
                // actor, and moving this write off-actor would let a cover land *after*
                // that clear and resurrect the previous book's artwork in the widget.
                SharedPlayback.writeCover(prepared.coverData)
                self.updateNowPlaying()
            } catch {
                // Non-critical — lock screen just won't show artwork
            }
        }
    }
}
