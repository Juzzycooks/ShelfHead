import WidgetKit
import SwiftUI

// Batch 499 (REVIEW 2026-11-11 F17): two more Home Screen / Lock Screen widgets.
//
// - "Continue Listening": three or four covers from the books the app publishes into the App
//   Group (`SharedLibrary`). A tap opens that book's detail page (`shelfhead://book/<id>`),
//   so nothing here can start sound the listener didn't choose. The Now Playing widget is
//   the one with a Play button.
// - "Daily Goal": today's listening against the daily goal, plus the streak, from
//   `SharedListeningGoal` (written by `WidgetLibraryPublisher.publishListeningGoal`).
//
// The pure snapshot-to-display mapping lives in `SharedLibrary.swift` (`ContinueListeningLayout`,
// `SharedListeningGoal.display`) so the app's tests can pin it. Colours come from `WidgetTheme`
// (internal in ShelfHeadWidgets.swift); the file-private `Retro` palette there is not reachable.

private enum MoreWidgetPalette {
    static var ink: Color { WidgetTheme.adaptive(light: "2A211A", dark: "F4E9D6") }
    static var muted: Color { WidgetTheme.adaptive(light: "6E5E49", dark: "A89177") }
    static var surface: Color { WidgetTheme.adaptive(light: "EAE1D2", dark: "32261A") }
    static var background: Color { WidgetTheme.adaptive(light: "F7F2E9", dark: "16110C") }
    static var accent: Color { WidgetTheme.color(hex: WidgetTheme.accentHex) }
    static var accentText: Color {
        let hexes = WidgetTheme.amberTextHex
        return WidgetTheme.adaptive(light: hexes.light, dark: hexes.dark)
    }
}

// MARK: - Continue Listening

struct ContinueListeningEntry: TimelineEntry {
    let date: Date
    let books: [SharedLibrary.PinnableBook]
    /// False only when the app has said the account is signed out.
    let isSignedIn: Bool
    let isPlaceholder: Bool

    static func sample() -> ContinueListeningEntry {
        let books = (1...4).map { i in
            SharedLibrary.PinnableBook(id: "sample\(i)", title: "Audiobook \(i)", author: "Author",
                                       currentTime: Double(i) * 1200, duration: 36_000,
                                       updatedAt: Date(timeIntervalSince1970: 1_700_000_000 - Double(i)))
        }
        return ContinueListeningEntry(date: Date(), books: books, isSignedIn: true, isPlaceholder: true)
    }
}

struct ContinueListeningProvider: TimelineProvider {
    func placeholder(in context: Context) -> ContinueListeningEntry { .sample() }

    func getSnapshot(in context: Context, completion: @escaping (ContinueListeningEntry) -> Void) {
        completion(context.isPreview ? .sample() : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ContinueListeningEntry>) -> Void) {
        // The app reloads all timelines whenever the published set changes; the hourly refresh
        // is only a backstop.
        completion(Timeline(entries: [current()], policy: .after(Date().addingTimeInterval(3600))))
    }

    private func current() -> ContinueListeningEntry {
        let signedIn = SharedPlayback.isSignedIn != false
        // Largest family's worth; the view trims to its own capacity.
        let books = signedIn
            ? ContinueListeningLayout.books(from: SharedLibrary.read(),
                                            limit: ContinueListeningLayout.capacity(columns: .large))
            : []
        return ContinueListeningEntry(date: Date(), books: books, isSignedIn: signedIn, isPlaceholder: false)
    }
}

private struct ContinueCover: View {
    let book: SharedLibrary.PinnableBook
    let showsTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            cover
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottom) {
                    // Progress bar along the cover's lower edge.
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.black.opacity(0.35))
                            Rectangle().fill(MoreWidgetPalette.accent)
                                .frame(width: proxy.size.width * book.progress)
                        }
                    }
                    .frame(height: 4)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .padding(4)
                }
            if showsTitle {
                Text(book.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MoreWidgetPalette.ink)
                    .lineLimit(2)
                    .privacySensitive()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: book.title))
        .accessibilityValue(Text("\(Int((book.progress * 100).rounded())) percent listened",
                                 comment: "Widget accessibility value; %lld is a whole percentage"))
    }

    @ViewBuilder private var cover: some View {
        if let data = SharedLibrary.readCover(for: book.id), let image = UIImage(data: data) {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            MoreWidgetPalette.surface.overlay(
                Image(systemName: "book.closed.fill").foregroundStyle(MoreWidgetPalette.muted)
            )
        }
    }
}

struct ContinueListeningWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ContinueListeningEntry

    private var layoutFamily: ContinueListeningLayout.Family {
        switch family {
        case .systemLarge: return .large
        case .systemMedium: return .medium
        default: return .small
        }
    }

    var body: some View {
        let limit = ContinueListeningLayout.capacity(columns: layoutFamily)
        let books = Array(entry.books.prefix(limit))
        Group {
            if books.isEmpty {
                emptyState
            } else if family == .systemSmall {
                ContinueCover(book: books[0], showsTitle: true)
                    .widgetURL(ContinueListeningLayout.link(for: books[0]))
            } else {
                grid(books)
            }
        }
        .containerBackground(for: .widget) { MoreWidgetPalette.background }
        .redacted(reason: entry.isPlaceholder ? .placeholder : [])
    }

    private func grid(_ books: [SharedLibrary.PinnableBook]) -> some View {
        let perRow = 4
        let rows = stride(from: 0, to: books.count, by: perRow).map { Array(books[$0..<min($0 + perRow, books.count)]) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Continue Listening", comment: "Widget heading")
                .font(.caption.weight(.bold))
                .foregroundStyle(MoreWidgetPalette.accentText)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(row) { book in
                        // `Link` (not a `Button`) so each cover opens its own page and nothing plays.
                        if let url = ContinueListeningLayout.link(for: book) {
                            Link(destination: url) { ContinueCover(book: book, showsTitle: true) }
                        }
                    }
                    // Keep a short last row's covers the same size as a full one's.
                    ForEach(0..<(perRow - row.count), id: \.self) { _ in Color.clear }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "headphones")
                .font(.title2)
                .foregroundStyle(MoreWidgetPalette.accentText)
            Text(entry.isSignedIn ? "Nothing in progress" : "Sign in to ShelfHead",
                 comment: "Continue Listening widget empty state")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MoreWidgetPalette.ink)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ContinueListeningWidget: Widget {
    let kind = "ContinueListeningWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ContinueListeningProvider()) { entry in
            ContinueListeningWidgetView(entry: entry)
        }
        .configurationDisplayName("Continue Listening")
        .description("Covers of the books you are part-way through. Tap one to open it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Daily goal and streak

struct ListeningGoalEntry: TimelineEntry {
    let date: Date
    let display: SharedListeningGoal.Display
    let hasData: Bool
    let isPlaceholder: Bool
}

struct ListeningGoalProvider: TimelineProvider {
    func placeholder(in context: Context) -> ListeningGoalEntry {
        ListeningGoalEntry(date: Date(),
                           display: .init(minutesToday: 18, goalMinutes: 30, fraction: 0.6, goalMet: false, streakDays: 5),
                           hasData: true, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (ListeningGoalEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ListeningGoalEntry>) -> Void) {
        let now = Date()
        // A second entry at midnight, so "today" resets without the app having to run.
        let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0),
                                                 matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
        completion(Timeline(entries: [entry(at: now), entry(at: midnight)], policy: .after(midnight.addingTimeInterval(3600))))
    }

    private func entry(at date: Date) -> ListeningGoalEntry {
        let signedIn = SharedPlayback.isSignedIn != false
        let payload = signedIn ? SharedListeningGoal.read() : nil
        return ListeningGoalEntry(date: date,
                                  display: SharedListeningGoal.display(payload ?? .init(), now: date),
                                  hasData: payload != nil, isPlaceholder: false)
    }
}

struct ListeningGoalWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ListeningGoalEntry

    private var d: SharedListeningGoal.Display { entry.display }

    /// "18 of 30 min", "18 min" with no goal, or "Goal met".
    private var summary: Text {
        guard entry.hasData else { return Text("Open ShelfHead", comment: "Goal widget: no data yet") }
        if d.goalMinutes > 0 {
            return Text("\(d.minutesToday) of \(d.goalMinutes) min",
                        comment: "Goal widget; %1$lld minutes listened today of %2$lld minute goal")
        }
        return Text("\(d.minutesToday) min today", comment: "Goal widget with no goal set; %lld minutes today")
    }

    private var streakText: Text {
        Text("\(d.streakDays) day streak", comment: "Goal widget; %lld consecutive days")
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .accessoryInline: inline
            default: home
            }
        }
        .redacted(reason: entry.isPlaceholder ? .placeholder : [])
        .containerBackground(for: .widget) {
            if family == .accessoryCircular { AccessoryWidgetBackground() } else { MoreWidgetPalette.background }
        }
    }

    /// Batch 505 (W9): the circular face used to show a 0 gauge with no data, a bare
    /// number under a flame whatever that number was, and to announce the minutes summary
    /// while drawing the streak. Now: no data is the headphones and "Open ShelfHead" (as the
    /// home sizes say); with a goal the number is minutes and its label says "min"; without
    /// one the number is the streak, under the flame the home sizes put beside the streak,
    /// and VoiceOver reads the streak it shows.
    @ViewBuilder private var circular: some View {
        if !entry.hasData {
            // The container background already draws `AccessoryWidgetBackground` here.
            Image(systemName: "headphones")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary)
        } else if d.goalMinutes > 0 {
            Gauge(value: d.fraction) {
                Text("min", comment: "Goal widget circular gauge: unit under today's minutes")
            } currentValueLabel: {
                Text(verbatim: "\(d.minutesToday)")
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(summary)
        } else {
            Gauge(value: min(Double(d.streakDays) / 7, 1)) {
                Image(systemName: "flame.fill")
            } currentValueLabel: {
                Text(verbatim: "\(d.streakDays)")
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(streakText)
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: d.goalMet ? "checkmark.circle.fill" : "headphones")
                Text("Daily goal", comment: "Goal widget heading").font(.headline)
            }
            .widgetAccentable()
            summary.font(.caption)
            if d.goalMinutes > 0 { ProgressView(value: d.fraction).widgetAccentable() }
            if d.streakDays > 0 { streakText.font(.caption2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Batch 505 (W9): was "N min today" in every state, including no data at all (where the
    /// home sizes say "Open ShelfHead") and a set goal (where they say "N of M min"). The
    /// same summary line now, after the same glyph.
    private var inline: some View {
        Label { summary } icon: { Image(systemName: "headphones") }
    }

    private var ring: some View {
        let size: CGFloat = family == .systemSmall ? 64 : 84
        return ZStack {
            Circle().stroke(MoreWidgetPalette.surface, lineWidth: 10)
            Circle().trim(from: 0, to: d.goalMinutes > 0 ? d.fraction : 0)
                .stroke(MoreWidgetPalette.accent, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: d.goalMet ? "checkmark" : "headphones")
                .font(.title3.weight(.semibold))
                .foregroundStyle(MoreWidgetPalette.accentText)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var home: some View {
        if family == .systemSmall {
            VStack(alignment: .leading, spacing: 8) {
                ring
                details
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 16) {
                ring
                details
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            summary
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MoreWidgetPalette.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if d.streakDays > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill")
                    streakText
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(MoreWidgetPalette.accentText)
            }
        }
    }
}

struct ListeningGoalWidget: Widget {
    let kind = "ListeningGoalWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ListeningGoalProvider()) { entry in
            ListeningGoalWidgetView(entry: entry)
        }
        .configurationDisplayName("Daily Goal")
        .description("Today\u{2019}s listening against your daily goal, and your streak.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
