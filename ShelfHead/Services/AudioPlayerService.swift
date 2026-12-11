import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import WidgetKit
import GroupActivities

@MainActor
@Observable
final class AudioPlayerService {
    // CRIT-3 step 3 (REVIEW_2026-08-12.md): mirrors `DownloadManager.shared`'s exact
    // reasoning (see that type's own `static let shared`/`init()` comments). Without
    // `nonisolated` here, a `static let` on a `@MainActor` class is a main-actor-isolated
    // singleton being lazily constructed — but Swift's static-stored-property
    // initialization runs via a thread-safe one-time-execution mechanism that isn't
    // itself provably on the main actor, so constructing `AudioPlayerService()` from
    // that context was calling this type's (implicitly `@MainActor`-isolated) `init()`
    // from a context the compiler can't prove is isolated — a hard error once
    // `SWIFT_STRICT_CONCURRENCY` moves past `minimal`. `init()` and the three setup
    // functions it calls are marked `nonisolated` below for the same reason; none of
    // them touch this instance's main-actor state synchronously (every touch is already
    // wrapped in `Task { @MainActor in ... }`), so nothing about their behavior changes.
    nonisolated static let shared = AudioPlayerService()

    var player: AVPlayer?
    var timeObserver: Any?
    var syncTimer: Timer?
    var sleepTimer: Timer?

    // Playback state
    var isPlaying = false {
        // Batch 439: ambient beds follow the book's play state (every path that sets this,
        // including end of book and interruptions). The recap montage never sets it.
        didSet { if oldValue != isPlaying { AmbientBedEngine.shared.setPlaying(isPlaying) } }
    }
    var currentTime: Double = 0
    var duration: Double = 0
    var playbackRate: Float = 1.0

    /// True while playback is *intended* (`isPlaying`) but AVPlayer is waiting on data
    /// rather than actually rendering audio — i.e. `timeControlStatus ==
    /// .waitingToPlayAtSpecifiedRate`.
    ///
    /// Fix 6.E (REVIEW-2026-09-09.md): published now so `isPlaying` can stay a pure
    /// statement of intent while a stall is still visible somewhere. LS-1
    /// (docs/design-review.md): now wired into the UI via
    /// `PlayerViewModel.isTransportWaiting` — the mini player and full player transport
    /// both show a rotating ring around the play button after ~300ms of continuous
    /// buffering, with the play/pause glyph staying in place and tappable underneath.
    var isBuffering = false

    /// Design review (14 Aug 2026), item 2 — "nothing tells the user whether their
    /// position is saved." Mirrors `PendingProgressQueue.shared.count(forScope:)` for
    /// the currently active scope; refreshed at every point this file already touches
    /// the queue (`record`/`clear`/`drain`) so it stays current without polling. Read by
    /// the connectivity banner and the Diagnostics settings row — see
    /// `refreshPendingProgressCount()` below for why a slightly-stale count is fine here.
    var pendingProgressCount: Int = 0

    /// Batch 433: something (the "Previously On…" montage) that temporarily owns the transport
    /// controls and Now Playing. Deliberately a tracked property (not `@ObservationIgnored`): the
    /// iOS 27 session model reads it inside `content` / `playbackSnapshot` / `commands`, so setting
    /// or clearing it re-publishes those. Only `RecapPlaybackController` sets it, on the main actor.
    var transientOverride: (any TransientPlaybackOverride)?

    // Session
    var currentSession: PlaybackSession?
    var currentItemId: String?
    var currentTrackIndex: Int = 0
    var timeListenedSinceSync: Double = 0
    var pausedAt: Date?   // for smart rewind on resume
    /// Whether an audio-session interruption caught us playing; only then may its end resume.
    var resumeAfterInterruption = false
    var statusObservation: NSKeyValueObservation?  // waits for item readiness before seeking
    var hasReachedResumePosition = true            // gates sync until we've seeked to the resume point

    /// The seek-and-then-maybe-play work a freshly-loaded `AVPlayerItem` still owes,
    /// once it actually reaches `.readyToPlay`. Non-nil for exactly the window between
    /// `loadAndPlayTrack` creating an item and `applyPendingItemStart()` finishing with
    /// it (which for an already-ready item is the same turn of the run loop).
    ///
    /// Fixes 6.A and 6.B (REVIEW-2026-09-09.md) both come down to this being state
    /// rather than values captured in a closure at load time:
    ///
    /// - **6.B**: `startWhenReady` used to close over the resume offset it was created
    ///   with, so any seek the user made while the item was still loading (scrubber,
    ///   skip, chapter tap, lock-screen scrub, CarPlay) was silently rewound back to
    ///   the resume point the moment the item became ready. `seek(to:)`'s same-track
    ///   branch now *retargets* `seekOffsetInTrack` and `applyPendingItemStart()`
    ///   re-reads it at fire time, so the last requested position is the one that
    ///   lands.
    /// - **6.A**: the same for the play/don't-play decision. It used to be baked in as
    ///   `loadAndPlayTrack`'s `autoPlay:` argument, derived from `isPlaying` at the
    ///   moment of the call — so a smart rewind that crossed back into the *previous*
    ///   file (`play()` seeked before setting `isPlaying`) reloaded with
    ///   `autoPlay: false` and came up paused while `isPlaying`, Now Playing, the
    ///   widget and the Watch all said playing. `play()`/`pause()` now flip
    ///   `autoPlay` on the pending start instead, so whichever intent is current when
    ///   the item becomes ready is the one honoured.
    struct PendingItemStart {
        /// Offset *within the loading track* to seek to before playing, or nil for
        /// "start at the top of this track, no seek owed".
        var seekOffsetInTrack: Double?
        /// Whether playback should begin once the seek (if any) has landed.
        var autoPlay: Bool
        /// Bumped by every `loadAndPlayTrack` call so a seek completion that arrives
        /// after a *different* item started loading (or after `stop()`) can recognise
        /// itself as stale and do nothing, rather than clearing the newer load's
        /// pending state — or, after a stop, republishing Now Playing for a session
        /// that no longer exists.
        let generation: Int
    }
    var pendingItemStart: PendingItemStart?
    var pendingStartGeneration = 0
    /// Guards the retarget loop in `applyPendingItemStart()` from spinning if a seek
    /// target somehow never converges (it can only be moved by an external `seek(to:)`,
    /// so this is belt-and-braces rather than an expected path).
    var pendingStartSeekAttempts = 0
    /// KVO on the *player* (not the item) — see `observeTimeControlStatus()`.
    var timeControlObservation: NSKeyValueObservation?
    /// Debounced "did the player stop underneath us?" check — see
    /// `scheduleUnexpectedPauseCheck()` for why this can't act immediately.
    var unexpectedPauseCheck: Task<Void, Never>?
    var streamRecoveryAttempts = 0                 // guards the stream-failure reload (e.g. expired token)
    var lastStreamRecoveryAt: Date?
    /// Batch 495 (REVIEW 2026-11-11 P4): a `handleStreamFailure` reload is waiting on its
    /// token refresh, so a pause seen meanwhile isn't the stream dying for good.
    @ObservationIgnored var streamRecoveryInFlight = false
    /// Batch 495 (REVIEW 2026-11-11 P4): true while the "lost the connection" notice is up.
    /// Changes are reported through `onStreamLostChanged`; play/stop/a new start clear it.
    @ObservationIgnored var streamLostNoticeShown = false {
        didSet { if streamLostNoticeShown != oldValue { onStreamLostChanged?(streamLostNoticeShown) } }
    }
    /// Batch 495 (REVIEW 2026-11-11 P4): `PlayerViewModel` shows the notice through its
    /// failed-start path (root alert, Driving Mode's status line) when this reports true.
    @ObservationIgnored var onStreamLostChanged: ((Bool) -> Void)?
    var transcodeRetriedSessionId: String?       // Batch 499 (F11): the session already given its one transcode retry
    var isAdvancingTrack = false                  // guards against double-firing the end-of-track advance
    /// Live-updated by `refreshAudioProcessing()` when volume boost/tone-control
    /// settings change mid-playback; nil when no processing is attached to the current
    /// track (see `AudioProcessingChain`).
    var audioTapContext: AudioTapContext?

    // Skip intervals (seconds), seeded from user settings.
    var skipForwardInterval: Double = SettingsStore.skipForwardInterval
    var skipBackwardInterval: Double = SettingsStore.skipBackwardInterval

    // Sleep timer
    var sleepTimerOption: SleepTimerOption = .off
    var sleepTimerRemaining: TimeInterval = 0
    /// Absolute book time at which a chapter-based sleep timer should pause.
    /// `private(set)` (Batch 406) so `LiveActivityController` can tell a book-time target
    /// (which runs `playbackRate` times faster than the clock) from a wall-clock countdown.
    var sleepTargetTime: Double?
    /// When true, playback stops (without auto-advancing) when the current book ends.
    var sleepAtEndOfBook = false

    /// Handoff: the activity type other devices continue to resume the same book.
    static let playbackActivityType = "com.justin.ShelfHead.playback"
    var playbackActivity: NSUserActivity?

    private nonisolated init() {
        // Follow-up review (14 Aug 2026): `setupRemoteTransportControls()` mutates
        // `MPRemoteCommandCenter.shared()` directly (adding command targets,
        // setting `preferredIntervals`) — real configuration work, not just
        // registering the already-actor-hopping callback closures inside it.
        // `MPRemoteCommandCenter` isn't documented as thread-safe for that
        // configuration, and this `init()` is itself `nonisolated`, so calling it
        // here synchronously ran that mutation on whatever thread first touches
        // `AudioPlayerService.shared` — not guaranteed to be the main thread.
        // Deferred to the main actor instead: it's fire-and-forget wiring done
        // once at singleton construction, and nothing else in this initializer
        // depends on it having completed synchronously. Same `Task { @MainActor
        // [weak self] in ... }` pattern already used a few lines below for the
        // connectivity-restored observer, which confirms capturing `self` weakly
        // like this from inside `init()` is safe here — the closure only ever
        // runs after `init()` has fully returned.
        //
        // Batch 327: which of the two now-playing backends gets wired up here is the
        // whole of the either/or decision — `NowPlayingSessionBridge.backend` is a
        // per-launch `static let`, so exactly one of these two branches ever runs and
        // the classic `MPRemoteCommandCenter` targets are simply never registered on a
        // session-backend launch (a skip handler registered on both paths would skip
        // twice per tap).
        Task { @MainActor [weak self] in
            if #available(iOS 27, *), NowPlayingSessionBridge.backend == .session {
                NowPlayingSessionBridge.shared.activate()
            } else {
                self?.setupRemoteTransportControls()
            }
        }
        setupNotifications()
        setupWidgetControlBridge()
        // Push any progress recorded while offline once the network returns.
        // ARCH-2: `addConnectivityRestoredObserver` now requires `@Sendable`, which a
        // main-actor-isolated capture of `self` doesn't satisfy directly — wrap the hop
        // explicitly instead of letting the closure silently inherit `@MainActor` from
        // this initializer and run on NetworkMonitor's background queue anyway (which is
        // what happened before this fix; `flushPendingProgress()` is `@MainActor` and
        // was executing its synchronous prologue off the main actor every time
        // connectivity was restored).
        // Real build error: `self` from the outer `[weak self]` capture is an implicit
        // local `var` (a weak reference is inherently mutable), and referencing that
        // outer var from inside the nested `Task { @MainActor in ... }` closure — itself
        // a separate concurrently-executing closure — without its own capture list means
        // Swift 6 has to treat it as a captured-var-across-concurrency-domains access,
        // which it rejects. Re-declaring `[weak self]` on the `Task` closure itself
        // creates an independent weak capture taken directly from the outer `self`
        // (still main-actor-isolated at the point the notification fires, and safely
        // weak either way), rather than closing over the outer closure's own local var.
        NetworkMonitor.shared.addConnectivityRestoredObserver { [weak self] in
            Task { @MainActor [weak self] in
                self?.flushPendingProgress()
            }
        }
    }

    /// Listens for the widget's play/pause/skip buttons AND the Control Center toggle's
    /// real "set play state" channel (Darwin notifications posted by
    /// ShelfHeadWidgets/WidgetPlaybackIntents.swift and ShelfHeadPlaybackControl.swift)
    /// and routes them through PlaybackCoordinator rather than calling this service
    /// directly. Delivered while the app is alive in the background — but critically,
    /// this can also be the very first code to run after a fully-terminated app is
    /// relaunched to service the notification, in which case `AudioPlayerService.shared`
    /// has nothing loaded yet. Calling `togglePlayPause()` / `skipForward()` /
    /// `skipBackward()` directly in that state was a silent no-op (the "play button
    /// doesn't resume after closing the app" bug) — PlaybackCoordinator's
    /// `...FromWidget()` methods restore the last-played book from the shared snapshot
    /// first when needed.
    ///
    /// `com.shelfhead.setPlaying`/`com.shelfhead.setPaused` are the Control Center
    /// toggle's dedicated "set" channel (`PlaybackControlToggleIntent` in
    /// ShelfHeadPlaybackControl.swift posts one or the other unconditionally, matching
    /// what `SetValueIntent` asks of it), as opposed to `togglePlayback`'s flip-only
    /// semantics — `playFromWidget()`/`pauseFromWidget()` never infer the requested
    /// state from what's currently playing the way the old toggle-based Control Center
    /// intent had to.
    ///
    /// `com.shelfhead.setSleepTimerOn`/`com.shelfhead.setSleepTimerOff` are the same
    /// "set" pattern for the Control Center sleep timer toggle
    /// (`SleepTimerControlToggleIntent`, in ShelfHeadWidgets/WidgetPlaybackIntents.swift):
    /// they route through `PlaybackCoordinator.setSleepTimerFromWidget(enabled:)` rather
    /// than calling `setSleepTimer(_:)` here directly, for the same cold-start reason as
    /// the play/pause channel above.
    ///
    /// `com.shelfhead.nextChapter`/`com.shelfhead.previousChapter` are the large widget's
    /// chapter skip buttons (`NextChapterIntent`/`PreviousChapterIntent`,
    /// WidgetPlaybackIntents.swift) — same cold-start-relaunch reasoning, routed through
    /// `PlaybackCoordinator.nextChapterFromWidget()`/`previousChapterFromWidget()`.
    private nonisolated func setupWidgetControlBridge() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.toggleFromWidget() }
            },
            "com.shelfhead.togglePlayback" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.skipForwardFromWidget() }
            },
            "com.shelfhead.skipForward" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.skipBackwardFromWidget() }
            },
            "com.shelfhead.skipBackward" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.playFromWidget() }
            },
            "com.shelfhead.setPlaying" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.pauseFromWidget() }
            },
            "com.shelfhead.setPaused" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.setSleepTimerFromWidget(enabled: true) }
            },
            "com.shelfhead.setSleepTimerOn" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.setSleepTimerFromWidget(enabled: false) }
            },
            "com.shelfhead.setSleepTimerOff" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.nextChapterFromWidget() }
            },
            "com.shelfhead.nextChapter" as CFString, nil, .deliverImmediately
        )
        // Sleep timer Live Activity "+15 min" (`SleepTimerExtendIntent`). Calls the same
        // `extendSleepTimer(by:)` the player's own "+15m" uses, then republishes the shared
        // snapshot so `postDarwinAndAwaitHandling`'s `updatedAt` poll sees the ack (a bare
        // extend doesn't write the snapshot itself).
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    let service = AudioPlayerService.shared
                    service.extendSleepTimer(by: 15 * 60)
                    service.republishSharedSnapshot()
                }
            },
            "com.shelfhead.extendSleepTimer15" as CFString, nil, .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.previousChapterFromWidget() }
            },
            "com.shelfhead.previousChapter" as CFString, nil, .deliverImmediately
        )
        // Batch 495 (REVIEW 2026-11-11 Y5): the pinned widget's Play disc (`PlayPinnedBookIntent`).
        // The book id waits in the App Group (`PinnedPlayRequest`); the coordinator plays it.
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in await PlaybackCoordinator.shared.playPinnedFromWidget() }
            },
            PinnedPlayRequest.darwinName as CFString, nil, .deliverImmediately
        )
        // Batch 490 (REVIEW 2026-11-11 F17): Control Centre "Add Bookmark" (`AddBookmarkControlIntent`).
        // Same guards, default title and `BookmarkSyncService.create` call as the lock screen
        // bookmark command (`setupRemoteCommands`); does nothing when no book is loaded and
        // never starts playback. Republishes the snapshot so the intent's `updatedAt` wait ends.
        CFNotificationCenterAddObserver(
            center, nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    let service = AudioPlayerService.shared
                    guard service.transientOverride == nil,
                          let itemId = service.currentItemId, service.currentTime > 0 else { return }
                    let time = service.currentTime
                    let title = BookmarkDefaultTitle.make(chapterTitle: service.currentChapter?.title, time: time)
                    service.republishSharedSnapshot()
                    await BookmarkSyncService.shared.create(itemId: itemId, time: time, title: title)
                }
            },
            "com.shelfhead.addBookmark" as CFString, nil, .deliverImmediately
        )
    }

    /// Writes the shared snapshot so a widget/Live Activity intent waiting on its
    /// `updatedAt` (see `postDarwinAndAwaitHandling`) gets its acknowledgement.
    fileprivate func republishSharedSnapshot() {
        publishControlState()
    }

    // Stored state the AudioPlayerService+*.swift extensions use. Extensions can't hold stored
    // properties, so these moved here from their sections in Batch 512.

    /// Batch 427 (Section E): the server's own chapters (and how many it sent unreadably) for
    /// the loaded session, kept so `reloadChapterOverride()` can re-resolve after the listener
    /// saves or resets chapters made on this device. `currentSession.chapters` holds whatever
    /// is in effect (the override's, when one applies).
    var serverChapters: [Chapter]?
    var serverDroppedChapterCount = 0

    /// Batch 490 (REVIEW 2026-11-11 P2): whether playback has asked for the screen to
    /// stay on (`play()` sets it, `pause()`/stop clear it); the setting is read at apply time.
    @ObservationIgnored var keepAwakeWhilePlaying = false

    @ObservationIgnored var holdsScreenAwakeForDrivingMode = false

    /// Item and position when the current sleep timer was armed (see `setSleepTimer`).
    @ObservationIgnored var sleepArmAnchor: (itemId: String, time: Double)?
    /// Set when a timer fires; offered once, at the next resume of the same book.
    @ObservationIgnored var sleepResumeOffer: (itemId: String, time: Double)?
    /// Called by `play()` with (item id, armed position) when the listener resumes a book
    /// whose sleep timer stopped it and they're well past where they set it. The player
    /// offers a "Jump back" chip; nothing here ever seeks.
    @ObservationIgnored var onSleepResumeOffer: ((String, Double) -> Void)?

    /// Called when the current book finishes all tracks. PlayerViewModel uses this
    /// to auto-advance the Up Next queue.
    var onPlaybackFinished: (() -> Void)?

    /// Fired once, ~20s before the current book ends, so PlayerViewModel can prefetch
    /// the next queued book's session + artwork for a gapless hand-off.
    var onNearEnd: (() -> Void)?

    /// Batch 443: fired on each progress sync with the synced position, so PlayerViewModel can
    /// pass it to reading-site sync (which throttles itself).
    var onProgressSynced: ((_ itemId: String, _ currentTime: Double, _ duration: Double) -> Void)?
    var hasFiredNearEnd = false
    /// Last chapter id we fired a haptic for, so we tick only on real transitions.
    var lastHapticChapterId: Int?
    /// Last intro/outro chapter id we already auto-skipped, so seeking back into it
    /// manually (e.g. from the chapter list) doesn't get immediately re-skipped.
    var lastAutoSkippedChapterId: Int?
    /// Batch 399: the position the timed chapter skip last saw — the previous tick, or the
    /// target of the latest `seek(to:)`, so a deliberate seek never reads as playback
    /// crossing a boundary. See `chapterSkipTarget`.
    var chapterSkipLastTickTime: Double?
    /// The chapter id whose values were last written to `MPNowPlayingInfoCenter`.
    ///
    /// Deliberately NOT reusing `lastHapticChapterId` above: that one only advances
    /// inside `if isPlaying, SettingsStore.chapterHapticsEnabled`, so with chapter
    /// haptics off (or while paused) it stops tracking reality entirely — it can't
    /// double as the record of what Now Playing has actually seen.
    ///
    /// Written in exactly one place — `updateNowPlaying()` itself — so the periodic
    /// tick and the play/pause/seek/track-change call sites can never disagree about
    /// what was last published. See `shouldRepublishNowPlaying(...)`.
    var lastPublishedChapterId: Int?

    /// Batch 456: true while a SharePlay session drives this player. Rate, pause and seek are then
    /// the group's (the coordinator propagates them), so `PlayerViewModel` must not persist a
    /// speed change as this book's saved speed while this is true.
    var isCoordinatingPlayback = false

    /// Called on the main actor each time a track's item is loaded (item id, track index). The
    /// `ListenTogetherController` uses it to tell the group when the initiator moves to another
    /// file of a multi-file book: the coordinator syncs time within an item but does not manage
    /// which item is current (docs: "doesn't manage the playback queue").
    @ObservationIgnored var onTrackLoaded: ((String, Int) -> Void)?

    @ObservationIgnored var coordinationAttach: ((AVPlayerPlaybackCoordinator) -> Void)?
    @ObservationIgnored let coordinationIdentifiers = ListenTogetherItemIdentifiers()

    /// Batch 458: true while a mixtape plays clips. A clip jumps into the middle of a book
    /// the listener may be partway through (or hasn't started), so those positions must not
    /// become the book's progress on the server, in iCloud or in the download manifest.
    var suppressProgressSync = false
    /// Review 3 High 3: true only while `MixtapePlayer` is sequencing. After it stops or finishes,
    /// `suppressProgressSync` stays on (the player still holds the last clip's book at the clip
    /// position) until the listener's next play or a new load, so no flush writes the clip position.
    var mixtapeDriving = false
    /// Review 4 Low (quick play-pause): set when a play ends post-mixtape suppression, so the
    /// player is still at the clip position until real listening happens.
    var resumedFromMixtapeClip = false
    var skipPositionWriteOnPause = false   // Review 6 Low (finish race)

    /// When the last session reopen was attempted, so a server that answers 404 to
    /// everything can't turn every failed sync into a new `/play` request.
    var lastSessionReopenAt: Date?

    /// The assertion `flushProgress()` is holding, or `.invalid` when none. Main-actor
    /// state, so the expiration handler and the flush completion can't both end it.
    var progressFlushTaskID: UIBackgroundTaskIdentifier = .invalid
    var progressFlushesInFlight = 0

    /// Progress/session writes that have been started but haven't finished yet.
    ///
    /// Every position write in this file is deliberately unstructured: `syncProgress()`
    /// is called from a `Timer`, from `pause()`, from `stop()` and from the remote
    /// command centre, none of which can `await`. That's fine right up until the caller
    /// is about to destroy the thing the write depends on — an account switch or
    /// sign-out clears the token and re-scopes the download tree immediately after
    /// `stop()`, and the OS suspends the process immediately after the scenePhase hook.
    /// Keeping a handle to each in-flight write is what lets `awaitPendingWrites()` (and
    /// therefore `stopAndFlush()`) turn "started" into "finished" for those callers.
    ///
    /// Keyed rather than an array so each write can remove *itself* on completion, which
    /// keeps this from growing for the life of the process.
    var inFlightWrites: [Int: Task<Void, Never>] = [:]
    var nextWriteID = 0

    var nowPlayingArtwork: MPMediaItemArtwork?
    var nowPlayingCoverData: Data?  // small JPEG shared with the widget

    /// Batch 507 (W6 follow-up): the book that was finished (naturally or by Mark as Finished)
    /// while still loaded. Its App Group snapshot was cleared, and no later write may put it
    /// back (the widgets and the Control Centre control would show a finished book in
    /// progress, and resume-on-launch would offer it). Set by `moveToNextTrack()`'s end-of-book
    /// branch and `markCurrentBookFinished(source:)`; cleared by a new session
    /// (`startPlayback`), an explicit `play()`, a seek away from the end, and `stop()`.
    /// Only the shared snapshot is held back; sound and Now Playing are untouched.
    @ObservationIgnored var finishedSnapshotItemId: String?

    struct ControlState: Equatable {
        var isPlaying: Bool; var sleepTimerActive: Bool
        var sleepDisplay: SharedPlayback.SleepTimerControlDisplay?   // Batch 505 (W3)
    }
    var lastPublishedControlState: ControlState?

    /// Last time `updateCurrentTime`'s periodic freshness touch ran (see there).
    var lastSharedPlaybackTouchAt = Date.distantPast
    var lastWidgetReloadAt = Date.distantPast
    var widgetReloadScheduled = false

    var lastWidgetReloadIsPlaying: Bool?

    /// Bumped by every `loadNowPlayingArtwork(for:)` call, so a decode that finishes
    /// after a newer one started can recognise itself as stale. The `currentItemId`
    /// check alone isn't enough: `loadNowPlayingArtwork` is called again for the *same*
    /// item on a session re-open (a stream recovery, a Watch-initiated resume), and two
    /// in-flight fetches for one id could otherwise land out of order — the older,
    /// lower-quality-cover decode winning because it happened to finish last. Same
    /// generation-token shape as `PendingItemStart.generation`.
    var nowPlayingArtworkGeneration = 0

    // MARK: - Chapter Info

    var currentChapter: Chapter? {
        currentSession?.chapters?.first { currentTime >= $0.start && currentTime < $0.end }
    }

    var chapters: [Chapter] {
        currentSession?.chapters ?? []
    }
}
