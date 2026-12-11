// Podcast episode list decisions, the episode row, the episode notes sheet and the episode
// download button.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

/// L3: pure decisions for a show's episode list, pinned by `Top10PodcastShowTests`.
enum PodcastEpisodeList {
    enum Filter: Hashable { case unplayed, all }
    enum Order: Hashable { case newestFirst, oldestFirst }

    static func visible(_ episodes: [PodcastEpisode], filter: Filter, order: Order,
                        isFinished: (PodcastEpisode) -> Bool) -> [PodcastEpisode] {
        let kept = filter == .unplayed ? episodes.filter { !isFinished($0) } : episodes
        // Stable on ties: a missing date sorts as oldest.
        return kept.enumerated().sorted { l, r in
            let a = l.element.publishedAt ?? 0, b = r.element.publishedAt ?? 0
            if a != b { return order == .newestFirst ? a > b : a < b }
            return l.offset < r.offset
        }.map(\.element)
    }

    /// Batch 505 (scan 2026-12-11 B4): the row's ⓘ shows only when there are notes to open and
    /// the host can open them. Pure; pinned by `Batch505BrowsingTests`.
    static func offersDetailsButton(notes: String?, canShowDetails: Bool) -> Bool {
        canShowDetails && !(notes ?? "").isEmpty
    }

    /// Show notes are HTML; the row wants plain text. Nil when nothing is left.
    static func plainDescription(_ html: String?) -> String? {
        guard let html else { return nil }
        // A cheap tag strip, not `strippingHTML`: that builds an NSAttributedString (WebKit)
        // and would run per row in a list of hundreds.
        var text = String(html.prefix(3000))
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in [("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
                               ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'")] {
            text = text.replacingOccurrences(of: entity, with: char)
        }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

/// One row in a podcast's episode list — title, published date, duration, and a
/// progress bar when the episode has been started. Tapping plays it.
struct PodcastEpisodeRow: View {
    let episode: PodcastEpisode
    let progress: MediaProgress?
    /// L3: played state after a local mark (nil = trust `progress`).
    var isFinishedOverride: Bool? = nil
    /// L3: this episode is the one loaded in the player.
    var isNowPlaying: Bool = false
    let onTap: () -> Void
    /// Batch 499 (REVIEW 2026-11-11 F4c): the show, so the row can offer this episode's download.
    var downloadItem: LibraryItem? = nil
    /// Batch 505 (scan 2026-12-11 B4): opens the episode's full notes. The row shows an ⓘ
    /// button (44 pt, never plays) when the episode has notes, and VoiceOver gets a Details action.
    var onShowDetails: (() -> Void)? = nil

    private var finished: Bool { isFinishedOverride ?? progress?.isFinished ?? false }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        let notes = PodcastEpisodeList.plainDescription(episode.description ?? episode.subtitle)
        let showsDetails = PodcastEpisodeList.offersDetailsButton(notes: notes, canShowDetails: onShowDetails != nil)
        if downloadItem != nil || showsDetails {
            HStack(alignment: .top, spacing: 0) {
                rowButton(notes: notes)
                // Batch 505 (B4): the download control and the ⓘ share the trailing column, one
                // above the other, so the title keeps its width on a narrow phone.
                VStack(spacing: 0) {
                    if let downloadItem {
                        EpisodeDownloadButton(item: downloadItem, episode: episode, progress: progress)
                    }
                    if showsDetails {
                        detailsButton
                    }
                }
            }
        } else {
            rowButton(notes: notes)
        }
    }

    /// Batch 505 (B4): opens the full notes; a separate target from the row, so it never plays.
    private var detailsButton: some View {
        Button {
            onShowDetails?()
        } label: {
            Image(systemName: "info.circle")
                .font(.title3)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(Color.shelfMuted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Episode Details", comment: "Button on a podcast episode row that opens its full notes"))
        .accessibilityHint(Text("Shows the full episode notes", comment: "VoiceOver hint on a podcast episode's details button"))
    }

    private func rowButton(notes: String?) -> some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                if isNowPlaying {
                    // L3: the same equalizer the app uses for now playing elsewhere.
                    EqualizerBadge(animating: false, color: Color.shelfAmber)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: finished ? "checkmark.circle.fill" : "play.circle")
                        .foregroundStyle(finished ? Color.shelfMuted : Color.shelfAmberText)
                        .font(.title3)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Typo.rowTitle(episode.title.map { Text(verbatim: $0) } ?? Text("Untitled episode"))
                        .foregroundStyle(Color.shelfCream)
                        .lineLimit(2)
                    Typo.fine(HStack(spacing: 6) {
                        if let date = episode.publishedDate {
                            Text(Self.dateFormatter.string(from: date))
                        }
                        if let duration = episode.duration, duration > 0 {
                            Text("·")
                            Text(duration.formattedDuration)
                        }
                    })
                    .foregroundStyle(Color.shelfMuted)
                    if let blurb = notes {
                        Typo.metadata(Text(verbatim: blurb))
                            .foregroundStyle(Color.shelfMuted)
                            .lineLimit(2)
                    }
                    if let pct = progress?.progress, pct > 0, pct < 0.99 {
                        ProgressView(value: min(pct, 1))
                            .tint(Color.shelfAmber)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
        }
        .accessibilityElement(children: .ignore)
        // Critique 2026-10-06 (harden): VoiceOver heard only the title; the date, length and
        // played state the row shows are read too.
        .accessibilityLabel(Self.accessibilityLabel(
            title: episode.title, date: episode.publishedDate.map { Self.dateFormatter.string(from: $0) },
            duration: episode.duration, progress: progress?.progress, isFinished: finished))
        .accessibilityHint("Plays this episode")
        // Batch 505 (B4): the full notes without hunting for the ⓘ or the context menu.
        .accessibilityActions {
            if let onShowDetails {
                Button(action: onShowDetails) { Text("Details") }
            }
        }
    }

    /// "Title, 3 Oct 2026, 42 minutes, 30 percent played" / "…, Finished". Pure, pinned by
    /// `BookDetailHardenTests`.
    static func accessibilityLabel(title: String?, date: String?, duration: Double?,
                                   progress: Double?, isFinished: Bool) -> String {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [(name?.isEmpty == false ? name! : String(localized: "Untitled episode"))]
        if let date, !date.isEmpty { parts.append(date) }
        if let duration, duration.isFinite, duration > 0 { parts.append(spokenDuration(duration)) }
        if isFinished {
            parts.append(String(localized: "Finished", comment: "VoiceOver: chapter or episode status"))
        } else if let progress, progress > 0, progress < 0.99 {
            parts.append(String(localized: "\(max(1, Int(progress * 100))) percent played", comment: "VoiceOver: %lld is a percentage"))
        }
        return parts.joined(separator: ", ")
    }

    /// "1 hour 5 minutes" rather than "1h 5m", spelled out for VoiceOver as Home's hero label is.
    static func spokenDuration(_ seconds: Double) -> String {
        let total = seconds.safeSeconds
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        var parts: [String] = []
        if hours > 0 { parts.append(hours == 1 ? String(localized: "1 hour") : String(localized: "\(hours) hours")) }
        if minutes > 0 { parts.append(minutes == 1 ? String(localized: "1 minute") : String(localized: "\(minutes) minutes")) }
        return parts.isEmpty ? String(localized: "less than a minute") : parts.joined(separator: " ")
    }
}

/// Batch 505 (scan 2026-12-11 B4): one episode's full notes, opened from the row's ⓘ, its
/// context menu's Details or the VoiceOver Details action. The row cuts the notes at two lines
/// and a tap there plays, so this is the only place to read them whole. Read-only: nothing
/// here plays. Links in the notes are plain text (there's no link helper to reuse), selectable
/// so they can be copied.
struct PodcastEpisodeDetailsSheet: View {
    let episode: PodcastEpisode
    let showTitle: String

    @Environment(\.dismiss) private var dismiss
    /// The notes with the HTML parsed once (`strippingHTML` builds an `NSAttributedString`, so it
    /// runs in `.task`, not in body). Nil until then.
    @State private var notes: String?

    /// The text to show: the description, else the subtitle; blank counts as missing. Pure,
    /// pinned by `Batch505BrowsingTests`.
    static func notesSource(description: String?, subtitle: String?) -> String? {
        for candidate in [description, subtitle] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return candidate
            }
        }
        return nil
    }

    private var metadataLine: String {
        var parts: [String] = []
        if let date = episode.publishedDate {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        if let duration = episode.duration, duration.isFinite, duration > 0 {
            parts.append(duration.formattedDuration)
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Typo.supporting(Text(verbatim: showTitle))
                        .foregroundStyle(Color.shelfMuted)
                    Typo.cardTitle(episode.title.map { Text(verbatim: $0) } ?? Text("Untitled episode"))
                        .foregroundStyle(Color.shelfCream)
                        .accessibilityAddTraits(.isHeader)
                    if !metadataLine.isEmpty {
                        Typo.fine(Text(verbatim: metadataLine))
                            .foregroundStyle(Color.shelfMuted)
                    }
                    notesBody
                }
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Space.pageH)
                .padding(.vertical, 16)
            }
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle(Text("Episode Details", comment: "Title of the sheet showing a podcast episode's full notes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                        .monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)   // iPhone Duo (§2)
            }
        }
        .systemChromeTint()
        .task(id: episode.id) {
            notes = Self.notesSource(description: episode.description, subtitle: episode.subtitle)?.strippingHTML ?? ""
        }
    }

    @ViewBuilder
    private var notesBody: some View {
        if let notes {
            if notes.isEmpty {
                Typo.metadata(Text("No notes for this episode.", comment: "Episode Details sheet when the episode has no description"))
                    .foregroundStyle(Color.shelfMuted)
                    .padding(.top, 4)
            } else {
                Text(verbatim: notes)
                    .font(.body)
                    .foregroundStyle(Color.shelfCream)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
    }
}

/// Batch 499 (REVIEW 2026-11-11 F4c): one podcast episode's download control, the same four
/// states as a book's (`BookDetailDownloadSection`): download, a progress ring with
/// pause/resume/cancel, downloaded (Keep Downloaded / Remove), and failed (Retry / Remove).
private struct EpisodeDownloadButton: View {
    let item: LibraryItem
    let episode: PodcastEpisode
    let progress: MediaProgress?

    @State private var downloadManager = DownloadManager.shared
    @State private var confirmingRemoval = false
    @State private var showSendNearby = false   // Batch 500
    @ScaledMetric(relativeTo: .body) private var ringBase: CGFloat = 20

    private var key: String { EpisodeDownloadKey.key(itemId: item.id, episodeId: episode.id) }
    private var ringSize: CGFloat { min(ringBase, 30) }

    var body: some View {
        Group {
            if downloadManager.isDownloaded(itemId: key) {
                downloadedMenu
            } else if let task = downloadManager.activeDownloads[key] {
                downloadingMenu(task)
            } else if let failure = downloadManager.failedDownloads[key] {
                failedMenu(failure)
            } else {
                Button {
                    Haptics.impact(.light)
                    downloadManager.downloadEpisode(item, episode: episode, progress: progress)
                } label: {
                    glyph("arrow.down.circle", tint: Color.shelfAmberText)
                }
                .accessibilityLabel("Download episode")
                .accessibilityHint("Downloads this episode so it can play without a connection")
            }
        }
        .confirmationDialog(RemoveDownloadConfirmation.title, isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(RemoveDownloadConfirmation.button, role: .destructive) {
                downloadManager.removeEpisodeDownload(itemId: item.id, episodeId: episode.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(RemoveDownloadConfirmation.message(title: episode.title ?? item.title))
        }
    }

    private func glyph(_ name: String, tint: Color) -> some View {
        Image(systemName: name)
            .font(.title3)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var downloadedMenu: some View {
        Menu {
            KeepDownloadedButton(itemId: key)
            if downloadManager.canSendNearby(itemId: key) {   // Batch 500
                Button { showSendNearby = true } label: {
                    Label("Send to Nearby Device\u{2026}", systemImage: "paperplane")
                }
            }
            Button(role: .destructive) { confirmingRemoval = true } label: {
                Label("Remove Download", systemImage: "trash")
            }
        } label: {
            glyph(downloadManager.isKept(itemId: key) ? "pin.circle.fill" : "arrow.down.circle.fill", tint: Color.shelfMuted)
        }
        .accessibilityLabel(downloadManager.isKept(itemId: key)
                            ? Text("Episode downloaded and kept") : Text("Episode downloaded"))
        .accessibilityHint("Opens Keep Downloaded and remove options")
        .sheet(isPresented: $showSendNearby) { NearbySendSheet(itemId: key, title: episode.title ?? item.title) }
    }

    private func downloadingMenu(_ task: DownloadTask) -> some View {
        let paused = task.isPaused
        return Menu {
            Button {
                if paused { downloadManager.resumeDownload(itemId: key) } else { downloadManager.pauseDownload(itemId: key) }
            } label: {
                Label {
                    paused ? Text("Resume Download") : Text("Pause Download")
                } icon: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                }
            }
            Button(role: .destructive) { downloadManager.cancelDownload(itemId: key) } label: {
                Label("Cancel Download", systemImage: "xmark")
            }
        } label: {
            ZStack {
                Circle().stroke(Color.shelfMuted.opacity(0.3), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: max(task.progress, 0.03))
                    .stroke(Color.shelfAmber, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: ringSize, height: ringSize)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(paused ? Text("Download paused") : (task.isQueued ? Text("Queued") : Text("Downloading")))
        .accessibilityValue(Text("\(Int(task.progress * 100)) percent"))
        .accessibilityHint("Opens pause, resume, and cancel options")
    }

    private func failedMenu(_ failure: DownloadManager.DownloadFailure) -> some View {
        Menu {
            Button {
                Task { await downloadManager.retryFailedDownload(itemId: key) }
            } label: {
                Label("Retry Download", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) { downloadManager.removeFailedDownload(itemId: key) } label: {
                Label("Remove Failed Download", systemImage: "trash")
            }
        } label: {
            glyph("exclamationmark.triangle.fill", tint: Color.shelfOrange)
        }
        .accessibilityLabel("Download failed")
        .accessibilityValue(Text(verbatim: failure.message))
        .accessibilityHint("Opens retry and remove options")
    }
}
