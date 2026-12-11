// The sleep timer, audio processing hooks, the scheduled timer and "Jump back".
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation

extension AudioPlayerService {
    // MARK: - Sleep Timer

    /// `allowSnap` exists so `extendSleepTimer` (the "+15m" action) can convert a
    /// chapter-based timer to a concrete minutes timer without immediately re-snapping
    /// it — with short chapters there's almost always another boundary within the
    /// window, so "+15m" could otherwise land anywhere in the snap window of the
    /// intended extension, occasionally landing very close to where it already was and
    /// making the button look broken.
    func setSleepTimer(_ option: SleepTimerOption, allowSnap: Bool = true) {
        // Batch 490 (REVIEW 2026-11-11 F20): where the listener was when they armed a
        // timer. Kept through extend / reset / "+1 chapter" (the timer was never off);
        // re-taken when arming from off or on another book; dropped when it ends up off.
        let wasOff = sleepTimerOption == .off
        cancelSleepTimer()
        defer {
            if sleepTimerOption == .off {
                sleepArmAnchor = nil
            } else if wasOff || sleepArmAnchor?.itemId != currentItemId, let itemId = currentItemId {
                sleepArmAnchor = (itemId, currentTime)
            }
        }
        defer { publishControlState() }
        // Batch 406: the one Live Activity hook. Every arm path (manual, smart snap,
        // "+15" on a chapter timer, shake-to-reset, Undo, bedtime auto-arm, Control
        // Center) comes through here; the controller observes the rest from this
        // service's own state (ticks, extend, pause, speed, the timer firing, `stop()`).
        defer { LiveActivityController.shared.observeSleepTimer(of: self) }
        sleepTimerOption = option

        switch option {
        case .off:
            sleepTimerRemaining = 0
        case .minutes(let mins):
            // F2 "smart" sleep timer: if the raw target would land within a few minutes
            // of a chapter boundary, snap to that boundary instead of cutting off
            // mid-sentence. Reuses the same absolute-time-target mechanism as
            // .endOfChapter/.chapters (driven by the time observer, see
            // `updateCurrentTime`), rather than the ticking countdown `Timer` below.
            let rawTarget = currentTime + Double(mins * 60)
            // The window is proportional (20% of the requested duration), capped at
            // `smartSleepSnapWindow`. A flat 3-minute window is reasonable for a
            // 30-minute timer but not for the short presets (5/10 min) — a "5 min"
            // timer landing 2:10 into the window would be 43% shorter than requested
            // with nothing in the UI explaining why, and non-fiction chapters in the
            // 4-6 minute range make that the common case, not the edge case.
            let snapWindow = min(Self.smartSleepSnapWindow, Double(mins * 60) * 0.20)
            if allowSnap, SettingsStore.smartSleepTimer,
               let snapped = nearbyChapterEnd(near: rawTarget, window: snapWindow) {
                sleepTargetTime = snapped
                sleepTimerRemaining = max(snapped - currentTime, 0)
            } else {
                sleepTargetTime = nil
                sleepTimerRemaining = TimeInterval(mins * 60)
                sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    Task { @MainActor in
                        guard self.isPlaying else { return }   // don't tick down or fade while paused
                        self.sleepTimerRemaining -= 1
                        self.applySleepFade()
                        if self.sleepTimerRemaining <= 0 {
                            self.pause()
                            self.noteSleepTimerFired()
                            self.cancelSleepTimer()
                            self.publishControlState()
                        }
                    }
                }
            }
        case .endOfChapter:
            // Pause at the end of the current chapter (handled in the time observer).
            guard armChapterSleepTimer(additional: 0) else { return }
        case .chapters(let n):
            // Pause after the current chapter plus n more.
            guard armChapterSleepTimer(additional: n) else { return }
        case .endOfBook:
            // Fires when the book finishes (handled in moveToNextTrack); no countdown.
            sleepAtEndOfBook = true
            sleepTimerRemaining = -1
        }
    }

    /// Re-arms the active sleep timer from the current moment ("shake to reset").
    /// Minutes restart their full countdown; chapter timers recompute from here.
    func resetSleepTimer() {
        guard sleepTimerOption != .off else { return }
        setSleepTimer(sleepTimerOption)
    }

    /// Arms a chapter-based sleep timer (`.endOfChapter` / `.chapters(n)`) against the
    /// current position. Returns false — leaving the timer **off** rather than armed —
    /// when there's no chapter boundary ahead to stop at.
    ///
    /// Fix 6.F (REVIEW-2026-09-09.md): the target used to come from a
    /// `firstIndex(where:) ?? 0` fallback, so whenever `currentTime` fell outside every
    /// chapter's `[start, end)` range — a gap between chapters, or anywhere past the
    /// last chapter's end, which for a book whose chapter list doesn't quite cover its
    /// runtime is the ordinary state at the end of a listen — it armed against chapter
    /// **0's** end. That target is in the past, so `updateCurrentTime`'s
    /// `sleepTimerRemaining <= 0.5` check fired on the very next tick and playback
    /// paused within half a second of the user choosing "End of chapter". Reporting
    /// "couldn't arm" is strictly better than a timer that stops the book immediately.
    private func armChapterSleepTimer(additional: Int) -> Bool {
        guard let target = Self.chapterSleepTarget(
            chapters: currentSession?.chapters ?? [], currentTime: currentTime,
            extraChapters: additional
        ) else {
            // `setSleepTimer` has already called `cancelSleepTimer()` and set
            // `sleepTimerOption`, so undo just that: everything else is already clear.
            sleepTimerOption = .off
            sleepTimerRemaining = 0
            sleepTargetTime = nil
            ShelfLog.info(.playback, "Chapter sleep timer not armed: no chapter boundary ahead")
            return false
        }
        sleepTargetTime = target
        sleepTimerRemaining = max(target - currentTime, 0)
        return true
    }

    /// End time of the chapter `extraChapters` chapters after the one containing
    /// `currentTime` (clamped to the last chapter). Nil when there's nothing ahead to
    /// stop at — no chapter data at all, or a position at/past the last chapter's end.
    ///
    /// When `currentTime` falls in a gap *between* chapters (or before the first one)
    /// this counts from the next chapter that still ends ahead of us, so "end of
    /// chapter" chosen from inside a gap stops at the end of the chapter the listener
    /// is about to hear rather than refusing to arm.
    ///
    /// Pure and `nonisolated` so it's unit-testable without a live session — same
    /// precedent as `shouldRepublishNowPlaying` / `clampedSeekTarget` above.
    nonisolated static func chapterSleepTarget(
        chapters: [Chapter], currentTime: Double, extraChapters: Int
    ) -> Double? {
        guard !chapters.isEmpty else { return nil }
        let extra = max(extraChapters, 0)
        let baseIndex: Int
        if let containing = chapters.firstIndex(where: { currentTime >= $0.start && currentTime < $0.end }) {
            baseIndex = containing
        } else if let next = chapters.indices.first(where: { chapters[$0].end > currentTime }) {
            baseIndex = next
        } else {
            return nil   // past the end of the last chapter: nothing ahead to stop at
        }
        let targetIndex = min(baseIndex + extra, chapters.count - 1)
        let end = chapters[targetIndex].end
        // A non-monotonic/overlapping chapter list could still hand back an end that
        // isn't actually ahead of us; treat that as "can't arm" rather than as a target
        // in the past, which is the whole point of this function.
        return end > currentTime ? end : nil
    }

    /// Upper bound on how close a raw sleep-timer target has to land to a chapter
    /// boundary for the "smart" timer to snap to it (F2) — the actual window used is
    /// `min(this, 20% of the requested duration)`, see `setSleepTimer`. 3 minutes is
    /// the right ceiling for a 30-minute-or-longer timer: close enough to be clearly
    /// "meant" for that boundary, not so wide that it effectively becomes a 27- or
    /// 33-minute timer.
    private static let smartSleepSnapWindow: TimeInterval = 3 * 60

    /// Item 26 (REVIEW-2026-09-09-REMAINING.md): boundaries within this many seconds of
    /// "now" are treated as already passed rather than nearby. Without this, a chapter
    /// end exactly at (or a hair past, from tick/rounding timing) `currentTime` could be
    /// picked as the "nearest" snap target and then read as already-elapsed on the very
    /// next tick — the same class of bug fix 6.F fixed for `chapterSleepTarget` above
    /// (`end > currentTime`, not `>=`). Matches the `<= 0.5` "has the timer arrived"
    /// threshold `updateCurrentTime` already uses to decide a sleep timer has reached its
    /// target, so both places agree on how close counts as "there".
    // `nonisolated`: read as the default argument of the `nonisolated static`
    // `nearestUpcomingChapterEnd` below; without it the compiler warns (error in Swift 6)
    // about a main-actor-isolated static being referenced from a nonisolated context.
    private nonisolated static let chapterBoundaryEpsilon: TimeInterval = 0.5

    /// The chapter end closest to `target`, if one falls within `window` and isn't
    /// already in the past (or near enough to it to count as passed — see
    /// `chapterBoundaryEpsilon`). Nil if there's no chapter data or nothing nearby.
    private func nearbyChapterEnd(near target: Double, window: TimeInterval) -> Double? {
        guard let chapters = currentSession?.chapters, !chapters.isEmpty else { return nil }
        return Self.nearestUpcomingChapterEnd(
            chapterEnds: chapters.map(\.end), currentTime: currentTime, target: target, window: window)
    }

    /// Pure half of `nearbyChapterEnd(near:window:)` — no session/instance state, so it's
    /// unit-testable without a live player. Same precedent as `chapterSleepTarget`/
    /// `shouldRepublishNowPlaying` above.
    nonisolated static func nearestUpcomingChapterEnd(
        chapterEnds: [Double], currentTime: Double, target: Double, window: TimeInterval,
        epsilon: TimeInterval = AudioPlayerService.chapterBoundaryEpsilon
    ) -> Double? {
        let candidates = chapterEnds.filter { $0 > currentTime + epsilon }
        guard let best = candidates.min(by: { abs($0 - target) < abs($1 - target) }) else { return nil }
        return abs(best - target) <= window ? best : nil
    }

    /// Adds time to a running countdown timer (the "+15m" action). No-op for
    /// end-of-chapter or when no timer is active. Restores full volume in case a
    /// fade-out had already begun.
    func extendSleepTimer(by seconds: TimeInterval) {
        guard sleepTimerRemaining > 0 else { return }
        if sleepTargetTime != nil {
            // Chapter-based timer has no ticking countdown, so convert it to a concrete
            // minutes timer (otherwise "+15m" did nothing and it still stopped at the
            // chapter boundary). `allowSnap: false` so this doesn't immediately re-snap
            // to a nearby chapter boundary — with short chapters there's almost always
            // one within the window, which could otherwise land the extension anywhere
            // in that range, occasionally right back near where it already was.
            setSleepTimer(.minutes(max(1, Int(((sleepTimerRemaining + seconds) / 60).rounded()))), allowSnap: false)
        } else {
            sleepTimerRemaining += seconds
            sleepTimerOption = .minutes(Int((sleepTimerRemaining / 60).rounded()))
            player?.volume = 1
            publishControlState()   // Batch 505 (W3): the Control Centre timer shows the new end
        }
    }

    /// Batch 490 (REVIEW 2026-11-11 F20): the chip's "+1 chapter" for an end-of-chapter or
    /// +N chapters timer — moves the stop one chapter boundary further on, counted from the
    /// boundary it was already heading for (re-arming `.chapters(n + 1)` from "now" would
    /// overshoot once playback has crossed into a later chapter). Restores full volume in
    /// case the fade had begun. No-op when there's no later boundary.
    func extendSleepTimerByOneChapter() {
        guard let current = sleepTargetTime,
              let option = Self.optionAfterAddingChapter(sleepTimerOption),
              let next = Self.nextChapterSleepTarget(chapters: currentSession?.chapters ?? [],
                                                     currentTarget: current) else { return }
        sleepTargetTime = next
        sleepTimerRemaining = max(next - currentTime, 0)
        sleepTimerOption = option
        player?.volume = 1
        AmbientBedEngine.shared.setFadeFactor(1)
        publishControlState()
    }

    /// The end of the first chapter that ends after `currentTarget`, or nil. Pure.
    nonisolated static func nextChapterSleepTarget(chapters: [Chapter], currentTarget: Double) -> Double? {
        chapters.map { $0.end }.filter { $0 > currentTarget + 0.5 }.min()
    }

    /// `.endOfChapter` → `.chapters(1)`, `.chapters(n)` → `.chapters(n + 1)`; nil for the
    /// timers "+1 chapter" doesn't apply to. Pure.
    nonisolated static func optionAfterAddingChapter(_ option: SleepTimerOption) -> SleepTimerOption? {
        switch option {
        case .endOfChapter: return .chapters(1)
        case .chapters(let n): return .chapters(n + 1)
        default: return nil
        }
    }

    /// Puts back a timer the listener just turned off from the player's sleep chip (the
    /// "Undo" offer, `PlayerViewModel.undoSleepTimerOff()`). A countdown resumes with its
    /// exact remaining seconds as a plain countdown (`allowSnap: false`, so it doesn't jump
    /// to a different chapter boundary than the one it was heading for); chapter and
    /// end-of-book timers re-arm from the current position, which a moment after cancelling
    /// is the same target they had.
    func restoreSleepTimer(_ option: SleepTimerOption, remaining: TimeInterval) {
        switch option {
        case .off:
            return
        case .minutes:
            setSleepTimer(option, allowSnap: false)
            if remaining > 0 {
                sleepTimerRemaining = remaining
                publishControlState()
            }
        default:
            setSleepTimer(option)
        }
    }

    /// Call after changing any audio-processing setting (volume boost, bass/treble, Clearer voices,
    /// Even volume, or a Listening Profile applying them). Takes effect on the playing track at once:
    /// an attached tap just re-reads the settings; if none is attached yet, one is attached to the
    /// current item by setting its `audioMix`; if nothing needs processing any more, the mix is
    /// removed so the track returns to the efficient path.
    ///
    /// Batch 438, Apple docs checked with `scripts/appledoc.sh`: `AVPlayerItem.audioMix` is a
    /// settable property ("The audio mix parameters to be applied during playback"); its page says
    /// only that a mix works with file-based media, not HTTP Live Streaming, and says nothing that
    /// forbids assigning it while the item plays. That is what this relies on (ABS serves direct
    /// files, not HLS). The tap itself is created before the mix is assigned. Not yet confirmed
    /// on a device that a mid-playback assignment is gapless: [device check].
    func refreshAudioProcessing() {
        if SettingsStore.audioProcessingNeeded {
            if let context = audioTapContext {
                context.refreshFromSettings()
            } else if let item = player?.currentItem {
                attachAudioProcessing(to: item, asset: item.asset, trackIndex: nil)
            }
        } else if audioTapContext != nil {
            audioTapContext = nil
            player?.currentItem?.audioMix = nil
        }
    }

    /// Creates the tap context for `item` and attaches the mix shortly after (track loading is
    /// async). Does nothing, and clears any stale context, when no processing is needed.
    func attachAudioProcessing(to item: AVPlayerItem, asset: AVAsset, trackIndex: Int?) {
        guard SettingsStore.audioProcessingNeeded else {
            audioTapContext = nil
            return
        }
        let context = AudioTapContext()
        context.refreshFromSettings()
        audioTapContext = context
        seedLoudness(for: context, trackIndex: trackIndex)
        Task { @MainActor [weak self] in
            guard let mix = await AudioProcessingChain.makeAudioMix(for: asset, context: context) else { return }
            guard self?.audioTapContext === context, self?.player?.currentItem === item else { return }
            item.audioMix = mix
        }
    }

    /// Batch 438: starts the leveller from the book's cached loudness; if the book is downloaded and
    /// not measured yet, measures its first minutes in the background for next time.
    private func seedLoudness(for context: AudioTapContext, trackIndex: Int?) {
        guard SettingsStore.matchLoudness, let itemId = currentItemId else { return }
        if let cached = LoudnessCache.shared.loudness(forItem: itemId) {
            context.seedLoudness(cached)
            return
        }
        let index = trackIndex ?? currentTrackIndex
        if let file = DownloadManager.shared.localFileURL(itemId: itemId, trackIndex: index) {
            Task.detached(priority: .utility) {
                await LoudnessCache.shared.ensureMeasured(itemId: itemId, fileURL: file)
            }
        }
    }

    /// Auto-arms a countdown sleep timer when a fresh playback session starts inside the
    /// user's configured "bedtime window" (see `SettingsStore.scheduledSleepTimer*`) —
    /// distinct from the countdown/end-of-chapter timers set manually from the player.
    /// Called once per fresh `startPlayback`, not on every resume/tick, so it never
    /// overrides a timer the user set (or cleared) themselves mid-session, and never
    /// re-arms itself repeatedly while already running.
    func applyScheduledSleepTimerIfNeeded() {
        guard SettingsStore.scheduledSleepTimerEnabled, sleepTimerOption == .off else { return }
        if let suppressedUntil = SettingsStore.scheduledSleepTimerSuppressedUntil {
            guard suppressedUntil <= Date() else { return }   // still within a "skip tonight" window
            SettingsStore.clearScheduledSleepTimerSuppression()   // expired — clear so it doesn't linger
        }
        let now = Calendar.current.dateComponents([.hour, .minute], from: Date())
        guard let hour = now.hour, let minute = now.minute,
              SettingsStore.isWithinScheduledSleepWindow(hour: hour, minute: minute) else { return }
        setSleepTimer(.minutes(SettingsStore.scheduledSleepTimerDurationMinutes))
    }

    /// "Skip tonight" — lets the scheduled sleep timer stay on as a standing preference
    /// without a trip to Settings every time a longer session is wanted once. See
    /// `SettingsStore.suppressScheduledSleepTimerForTonight`.
    func skipScheduledSleepTimerTonight() {
        SettingsStore.suppressScheduledSleepTimerForTonight()
    }

    // MARK: Batch 490 (REVIEW 2026-11-11 F20): "Jump back" to where the timer was set

    /// A sleep timer has just stopped playback: remember where it was armed. End-of-book
    /// timers don't call this — finishing the book is not a place to jump back from.
    func noteSleepTimerFired() {
        sleepResumeOffer = sleepArmAnchor
        sleepArmAnchor = nil
    }

    /// Played past the armed position by at least this much before the offer is worth
    /// making; under it, smart rewind and the skip buttons already cover the gap.
    nonisolated static let sleepJumpBackMinimum: TimeInterval = 180

    /// Pure, for tests: the position to offer, or nil.
    nonisolated static func sleepJumpBackTarget(armedAt: Double, armedItemId: String,
                                                resumeAt: Double, currentItemId: String?) -> Double? {
        guard armedItemId == currentItemId, resumeAt - armedAt >= sleepJumpBackMinimum else { return nil }
        return armedAt
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerOption = .off
        sleepTimerRemaining = 0
        sleepTargetTime = nil
        sleepAtEndOfBook = false
        player?.volume = 1   // undo any sleep fade
        AmbientBedEngine.shared.setFadeFactor(1)
    }

    /// Gradually lowers volume in the final seconds before the sleep timer fires.
    func applySleepFade() {
        guard SettingsStore.sleepFadeOut else {
            AmbientBedEngine.shared.setFadeFactor(1)
            return
        }
        let window: TimeInterval = 20
        if sleepTimerRemaining > 0 && sleepTimerRemaining <= window {
            player?.volume = Float(sleepTimerRemaining / window)
            AmbientBedEngine.shared.setFadeFactor(Float(sleepTimerRemaining / window))   // Batch 439
        } else {
            player?.volume = 1
            AmbientBedEngine.shared.setFadeFactor(1)
        }
    }
}
