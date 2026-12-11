import WidgetKit
import SwiftUI
import AppIntents

/// L14 (docs/design-review.md): a watch face complication / Smart Stack widget for ShelfHead.
///
/// Shows the book that's playing (or was last played) when the Watch app has written one, and
/// otherwise a plain launcher. The Watch app writes `WatchComplicationSnapshot` as JSON into the
/// App Group container (`group.com.shelfhead.app`, which this extension is entitled to); the same
/// group must be enabled on the "ShelfHead Watch" target or nothing is ever written and this stays
/// a launcher. Tapping opens the app, at Now Playing when a book is showing.

/// Same shape and JSON keys as `WatchComplicationSnapshot` in the Watch app (a different target,
/// so it can't be imported). Keep the two in sync by hand.
struct NowPlayingSnapshot: Codable, Equatable {
    var title: String
    var author: String
    var progress: Double
    var isPlaying: Bool
    var updatedAt: Date

    static let appGroup = "group.com.shelfhead.app"
    static let fileName = "watch-now-playing.json"

    static func read() -> NowPlayingSnapshot? {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
                .appendingPathComponent(fileName),
              let data = try? Data(contentsOf: url) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data) else { return nil }
        // Review 6 Low (complication): a snapshot older than a day is stale, show the launcher.
        return Date().timeIntervalSince(snapshot.updatedAt) > 24 * 3600 ? nil : snapshot
    }
}

// Batch 499 (REVIEW 2026-11-11 F15): the complication's play/pause button. A same-named copy lives in the
// Watch app (`WatchPlaybackIntents.swift`), which compiles the real one; `AudioPlaybackIntent` is performed
// by the app, as with the iPhone widget's `TogglePlaybackIntent`, so this copy only has to exist for the
// button. It does nothing if it ever runs here, and is hidden from Shortcuts.
struct WatchTogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play / Pause" }
    static var description: IntentDescription { IntentDescription("Toggle audiobook playback.") }
    static var isDiscoverable: Bool { false }

    func perform() async throws -> some IntentResult { .result() }
}

struct LauncherEntry: TimelineEntry {
    let date: Date
    let nowPlaying: NowPlayingSnapshot?

    // Batch 499 (REVIEW 2026-11-11 F17): Smart Stack relevance while a book is loaded.
    // `TimelineEntryRelevance` is watchOS 9.0+ (Apple docs). The score mirrors
    // `WatchComplicationSnapshot.relevanceScore` in the Watch app; keep the two in sync by hand.
    var relevance: TimelineEntryRelevance? {
        guard let now = nowPlaying else { return nil }
        let age = date.timeIntervalSince(now.updatedAt)
        if now.isPlaying { return TimelineEntryRelevance(score: 10, duration: 30 * 60) }
        if age < 6 * 3600 { return TimelineEntryRelevance(score: 4, duration: 60 * 60) }
        return nil
    }
}

struct LauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> LauncherEntry { LauncherEntry(date: .now, nowPlaying: nil) }

    func getSnapshot(in context: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(LauncherEntry(date: .now, nowPlaying: context.isPreview ? nil : NowPlayingSnapshot.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        // The app asks for a reload whenever the book or play state changes; the fallback refresh
        // only catches a missed one.
        let entry = LauncherEntry(date: .now, nowPlaying: NowPlayingSnapshot.read())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(30 * 60))))
    }
}

struct ShelfHeadWatchWidgetsEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LauncherEntry

    /// Batch 505 (W8): one rule for every family's percent and gauge, clamped so a stray value
    /// can't draw past full or read as "-3 percent".
    static func clampedProgress(_ now: NowPlayingSnapshot) -> Double {
        now.progress.isFinite ? min(1, max(0, now.progress)) : 0
    }

    static func percent(_ now: NowPlayingSnapshot) -> Int {
        Int(clampedProgress(now) * 100)
    }

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if let now = entry.nowPlaying {
                    Gauge(value: Self.clampedProgress(now)) {
                        Image(systemName: "headphones")
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .widgetAccentable()
                } else {
                    Image(systemName: "headphones")
                        .font(.title3.weight(.semibold))
                        .widgetAccentable()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.nowPlaying.map { String(localized: "\($0.title), \(Self.percent($0)) percent", comment: "VoiceOver label for a watch complication. %1$@ is the book title, %2$lld is the progress percentage.") } ?? String(localized: "Open ShelfHead"))
        case .accessoryRectangular:
            HStack(spacing: 8) {
                if let now = entry.nowPlaying {
                    // Batch 499 (F15): play/pause in place. watchOS 10 widgets can carry `Button(intent:)`;
                    // which families accept it on a face (vs. the Smart Stack) is unconfirmed without a Watch.
                    Button(intent: WatchTogglePlaybackIntent()) {
                        Image(systemName: now.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .widgetAccentable()
                    .accessibilityLabel(now.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
                } else {
                    Image(systemName: "headphones")
                        .font(.title3.weight(.semibold))
                        .widgetAccentable()
                        .accessibilityHidden(true)   // Batch 505 (W8): decorative; the text says it
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.nowPlaying?.title ?? "ShelfHead")
                        .font(.headline).lineLimit(2).widgetAccentable()
                    Text(entry.nowPlaying.map { String(localized: "\(Self.percent($0))% · \($0.author)", comment: "Watch complication text: %1$lld is the progress percentage; %2$@ is the author (rectangular) or the book title (inline).") } ?? String(localized: "Continue listening"))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                // Batch 505 (W8): `.combine` used to sit on the whole row, folding the
                // play/pause button into one element with the text, where VoiceOver could lose
                // it as a separate action. Only the text is combined now; the button stays its
                // own element, read after the book it acts on.
                .accessibilityElement(children: .combine)
                .accessibilitySortPriority(1)
                Spacer(minLength: 0)
            }
        case .accessoryCorner:
            if let now = entry.nowPlaying {
                // Batch 505 (W8): the corner showed only the title. A capacity gauge carries the
                // progress the other families show, with the title curved along the bezel as
                // the widget label (`widgetLabel(_:)`: the main view shrinks to make room).
                Gauge(value: Self.clampedProgress(now)) {
                    Image(systemName: "headphones")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
                .widgetLabel(now.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "\(now.title), \(Self.percent(now)) percent", comment: "VoiceOver label for a watch complication. %1$@ is the book title, %2$lld is the progress percentage."))
            } else {
                Image(systemName: "headphones")
                    .font(.title3.weight(.semibold))
                    .widgetAccentable()
                    .widgetLabel("ShelfHead")
                    .accessibilityLabel(String(localized: "Open ShelfHead"))
            }
        default:
            if let now = entry.nowPlaying {
                // Batch 505 (W8): inline was the title alone. Percent first, so a long title is
                // what truncates (same order as the iPhone Lock Screen inline widget).
                Label(String(localized: "\(Self.percent(now))% · \(now.title)", comment: "Watch complication text: %1$lld is the progress percentage; %2$@ is the author (rectangular) or the book title (inline)."),
                      systemImage: "headphones")
            } else {
                Label("ShelfHead", systemImage: "headphones")
            }
        }
    }
}

struct ShelfHeadWatchWidgets: Widget {
    let kind: String = "ShelfHeadWatchLauncher"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LauncherProvider()) { entry in
            ShelfHeadWatchWidgetsEntryView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                // With a book showing, a tap opens Now Playing (`WatchDeepLink` in the Watch
                // app parses this; keep the spelling in sync by hand). Without one, no URL:
                // the tap just opens the app.
                .widgetURL(entry.nowPlaying == nil ? nil : URL(string: "shelfhead://nowplaying"))
        }
        .configurationDisplayName("ShelfHead")
        .description("Your current book, and a shortcut into ShelfHead.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryCorner, .accessoryInline])
    }
}

#Preview("Rectangular", as: .accessoryRectangular) {
    ShelfHeadWatchWidgets()
} timeline: {
    LauncherEntry(date: .now, nowPlaying: NowPlayingSnapshot(title: "The Time Machine", author: "H. G. Wells", progress: 0.42, isPlaying: true, updatedAt: .now))
}

#Preview("Circular", as: .accessoryCircular) {
    ShelfHeadWatchWidgets()
} timeline: {
    LauncherEntry(date: .now, nowPlaying: NowPlayingSnapshot(title: "The Time Machine", author: "H. G. Wells", progress: 0.42, isPlaying: true, updatedAt: .now))
}
