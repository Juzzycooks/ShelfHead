import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Additional Control Center controls (N-2 follow-up)
//
// Resume Last Book / Sleep Timer / Open Now Playing. See ShelfHeadPlaybackControl.swift
// for the original play/pause control and the shared availability/staleness patterns
// these follow.

@available(iOS 18.0, *)
struct ShelfHeadResumeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.shelfhead.app.resumeControl") {
            ControlWidgetButton(action: ResumeLastBookControlIntent()) {
                // PS-4 (docs/visual-design-review.md, Round V1): the control already
                // renders inside a system circle, so a `.circle.fill` glyph drew a
                // disc-in-a-disc heavier than its siblings. Plain glyph instead.
                Label("Resume Last Book", systemImage: "play.fill")
            }
            .tint(WidgetTheme.color(hex: WidgetTheme.accentHex))
        }
        .displayName("Resume Last Book")
        .description("Pick up your most recent audiobook where you left off.")
    }
}

@available(iOS 18.0, *)
struct SleepTimerControlState: Equatable, Sendable {
    var isActive: Bool
    var defaultMinutes: Int
    /// Batch 505 (W3): what to say while armed ("Until 11:42 PM", "Chapter end", …); nil
    /// when off. `.on` for a record written by an app build older than these fields.
    var display: SharedPlayback.SleepTimerControlDisplay? = nil
}

/// Same 90s staleness rule as `ShelfHeadControlValueProvider.currentKnownIsPlaying()` —
/// an armed timer whose snapshot hasn't moved in 90s almost certainly belongs to a
/// force-quit app.
@available(iOS 18.0, *)
struct SleepTimerControlValueProvider: ControlValueProvider {
    var previewValue: SleepTimerControlState {
        SleepTimerControlState(isActive: false, defaultMinutes: 30)
    }

    func currentValue() async throws -> SleepTimerControlState {
        let snapshot = SharedPlayback.read()
        let defaultMinutes = snapshot?.sleepTimerDefaultMinutes ?? 30
        var isActive = false
        var display: SharedPlayback.SleepTimerControlDisplay?
        if let snapshot {
            // Polish pass (WG-4): the app only refreshes the snapshot while it is playing, so a
            // PAUSED session with an armed timer has an old `updatedAt` through no fault of
            // the app being gone. Apply the force-quit staleness rule only to a snapshot that
            // still claims it is playing.
            let isStale = Date().timeIntervalSince(snapshot.updatedAt) > 90
            isActive = (snapshot.sleepTimerActive ?? false) && !(snapshot.isPlaying && isStale)
            if isActive { display = snapshot.sleepTimerControlDisplay(now: Date()) ?? .on }
        }
        return SleepTimerControlState(isActive: isActive, defaultMinutes: defaultMinutes, display: display)
    }
}

@available(iOS 18.0, *)
struct ShelfHeadSleepTimerControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: SharedPlayback.sleepTimerControlKind,
            provider: SleepTimerControlValueProvider()
        ) { state in
            ControlWidgetToggle(
                "Sleep Timer",
                isOn: state.isActive,
                action: SleepTimerControlToggleIntent()
            ) { isOn in
                Label {
                    if isOn {
                        Self.activeText(state.display ?? .on)
                    } else {
                        Text("\(state.defaultMinutes) min")
                    }
                } icon: {
                    Image(systemName: isOn ? "moon.zzz.fill" : "moon.zzz")
                }
                .controlWidgetActionHint(isOn ? "Turn Off" : "Start \(state.defaultMinutes) min")
            }
            .tint(WidgetTheme.color(hex: WidgetTheme.accentHex))
        }
        .displayName("Sleep Timer")
        .description("Start or stop a sleep timer at your default length.")
    }

    /// Batch 505 (W3): was a bare "On". A running countdown names the clock time it ends (a
    /// fixed time, so it stays right without the control being reloaded every minute); a
    /// paused one the minutes it has left, since it doesn't run while paused; chapter and
    /// book-end timers say where they stop, because their clock time moves with speed and
    /// seeks. The labels match the sleep Live Activity's.
    private static func activeText(_ display: SharedPlayback.SleepTimerControlDisplay) -> Text {
        switch display {
        case .on:
            return Text("On")
        case .until(let end):
            return Text("Until \(end, format: Date.FormatStyle(date: .omitted, time: .shortened))",
                        comment: "Control Centre sleep timer value while a countdown runs. %@ is the time it ends, e.g. 11:42 PM.")
        case .minutesLeft(let minutes):
            return Text("\(minutes) min left",
                        comment: "Control Centre sleep timer value while paused. %lld is whole minutes left on the timer.")
        case .chapterEnd:
            return Text("Chapter end")
        case .bookEnd:
            return Text("End of book")
        }
    }
}

@available(iOS 18.0, *)
struct ShelfHeadOpenNowPlayingControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.shelfhead.app.openNowPlayingControl") {
            ControlWidgetButton(action: OpenNowPlayingControlIntent()) {
                // PS-4 (docs/visual-design-review.md, Round V1): same double-ring issue
                // as the Resume control above — plain glyph inside the system circle.
                Label("Now Playing", systemImage: "waveform")
            }
            .tint(WidgetTheme.color(hex: WidgetTheme.accentHex))
        }
        .displayName("Open Now Playing")
        .description("Jump straight to the ShelfHead player.")
    }
}

// MARK: - Skip and bookmark controls (Batch 490, REVIEW 2026-11-11 F17)

@available(iOS 18.0, *)
struct ShelfHeadSkipBackControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.shelfhead.app.skipBackControl") {
            ControlWidgetButton(action: SkipBackControlIntent()) {
                Label("Skip Back", systemImage: "gobackward")
            }
            .tint(WidgetTheme.color(hex: WidgetTheme.accentHex))
        }
        .displayName("Skip Back")
        .description("Skip back in the book that is playing.")
    }
}

@available(iOS 18.0, *)
struct ShelfHeadSkipForwardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.shelfhead.app.skipForwardControl") {
            ControlWidgetButton(action: SkipForwardControlIntent()) {
                Label("Skip Forward", systemImage: "goforward")
            }
            .tint(WidgetTheme.color(hex: WidgetTheme.accentHex))
        }
        .displayName("Skip Forward")
        .description("Skip forward in the book that is playing.")
    }
}

@available(iOS 18.0, *)
struct ShelfHeadAddBookmarkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.shelfhead.app.addBookmarkControl") {
            ControlWidgetButton(action: AddBookmarkControlIntent()) {
                Label("Add Bookmark", systemImage: "bookmark")
            }
            .tint(WidgetTheme.color(hex: WidgetTheme.accentHex))
        }
        .displayName("Add Bookmark")
        .description("Bookmark the current position in your book.")
    }
}
