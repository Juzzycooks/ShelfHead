import AppIntents

// Batch 499 (REVIEW 2026-11-11 F15): App Intents on the Watch.
//
// Gives Siri on the wrist, the Shortcuts app and the Action button (Ultra) Resume, Pause, Skip Back,
// Skip Forward and Set Sleep Timer. Every intent runs `WatchRemoteCommandRouter.performIntent(_:)`, the
// same path the remote commands use: the phone relay in companion mode, `StandaloneAudioEngine` in
// standalone. Mode is read when the intent runs.
//
// None of them starts sound the listener didn't choose: with no book loaded they say so and do nothing
// (they never pick a book). Resume only unpauses what is already loaded.
//
// Apple docs checked: `AudioPlaybackIntent` (watchOS 10.0+; "indicate to the system that your App Intent
// plays audio"), `AppShortcutsProvider` (watchOS 9.0+). Not verifiable without a Watch: whether a
// background-launched Watch app has its companion state (`WatchConnectivityStore.playbackState`) ready
// when `perform()` runs; if not, the intent answers "nothing loaded".

/// Shared by the intents below: runs an action and turns the outcome into a spoken/shown answer.
@MainActor
private func runWatchIntent(_ action: WatchRemoteCommandRouter.IntentAction,
                            done: LocalizedStringResource) async -> IntentDialog {
    switch await WatchRemoteCommandRouter.shared.performIntent(action) {
    case .performed:
        return IntentDialog(done)
    case .alreadyInState:
        return IntentDialog("Already done.")
    case .nothingLoaded:
        return IntentDialog("Nothing is loaded. Open ShelfHead to choose a book.")
    }
}

struct WatchResumeIntent: AudioPlaybackIntent {
    nonisolated static var title: LocalizedStringResource { "Resume Listening" }
    nonisolated static var description: IntentDescription { IntentDescription("Resume the book that is loaded in ShelfHead.") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await runWatchIntent(.resume, done: "Resuming."))
    }
}

struct WatchPauseIntent: AudioPlaybackIntent {
    nonisolated static var title: LocalizedStringResource { "Pause" }
    nonisolated static var description: IntentDescription { IntentDescription("Pause the book that is playing in ShelfHead.") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await runWatchIntent(.pause, done: "Paused."))
    }
}

struct WatchSkipForwardIntent: AudioPlaybackIntent {
    nonisolated static var title: LocalizedStringResource { "Skip Forward" }
    nonisolated static var description: IntentDescription { IntentDescription("Skip forward in the current book.") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await runWatchIntent(.skipForward, done: "Skipped forward."))
    }
}

struct WatchSkipBackIntent: AudioPlaybackIntent {
    nonisolated static var title: LocalizedStringResource { "Skip Back" }
    nonisolated static var description: IntentDescription { IntentDescription("Skip back in the current book.") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await runWatchIntent(.skipBackward, done: "Skipped back."))
    }
}

/// The complication's play/pause button (`ShelfHeadWatchWidgets.swift` declares a same-named copy that
/// does nothing: the system runs the app's copy, as with the iPhone widget's `TogglePlaybackIntent`).
/// Widget-only, so hidden from Shortcuts and Siri; Resume and Pause cover those.
struct WatchTogglePlaybackIntent: AudioPlaybackIntent {
    nonisolated static var title: LocalizedStringResource { "Play / Pause" }
    nonisolated static var description: IntentDescription { IntentDescription("Toggle audiobook playback.") }
    nonisolated static var isDiscoverable: Bool { false }

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = await WatchRemoteCommandRouter.shared.performIntent(.toggle)
        return .result()
    }
}

struct WatchSetSleepTimerIntent: AppIntent {
    nonisolated static var title: LocalizedStringResource { "Set Sleep Timer" }
    nonisolated static var description: IntentDescription { IntentDescription("Stop playback after a number of minutes.") }

    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 180))
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let armed = WatchRemoteCommandRouter.clampedSleepMinutes(minutes)
        return .result(dialog: await runWatchIntent(.sleepTimer(.minutes(armed)),
                                                    done: "Sleep timer set for \(armed) minutes."))
    }
}

struct ShelfHeadWatchShortcuts: AppShortcutsProvider {
    nonisolated static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: WatchResumeIntent(),
            phrases: ["Resume \(.applicationName)", "Continue \(.applicationName)", "Play \(.applicationName)"],
            shortTitle: "Resume Listening",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: WatchPauseIntent(),
            phrases: ["Pause \(.applicationName)"],
            shortTitle: "Pause",
            systemImageName: "pause.fill"
        )
        // Batch 507: number-free "gobackward"/"goforward" (SF Symbols 1.0, watchOS 6+), as the
        // iPhone's `ShelfHeadShortcuts` already uses. These were "gobackward.15"/"goforward.30",
        // shown on the Shortcuts tiles whatever skip interval was set. `systemImageName` is static
        // App Shortcut metadata, read when the app is installed, so it can't follow the setting;
        // the in-app buttons (`WatchNowPlayingScreen`) do, through `SkipLabels.symbolName`.
        AppShortcut(
            intent: WatchSkipBackIntent(),
            phrases: ["Skip back in \(.applicationName)"],
            shortTitle: "Skip Back",
            systemImageName: "gobackward"
        )
        AppShortcut(
            intent: WatchSkipForwardIntent(),
            phrases: ["Skip forward in \(.applicationName)"],
            shortTitle: "Skip Forward",
            systemImageName: "goforward"
        )
        AppShortcut(
            intent: WatchSetSleepTimerIntent(),
            phrases: ["Set a sleep timer in \(.applicationName)"],
            shortTitle: "Set Sleep Timer",
            systemImageName: "moon.zzz.fill"
        )
    }
}
