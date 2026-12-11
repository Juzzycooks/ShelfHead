// BookDetailView's jacket header, plus the views only it uses: the series/author link
// destinations and the compact book download control (`BookDetailDownloadSection`).
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    // MARK: - Header

    /// Design-direction pass (17 Aug 2026), point 6: reworked to read more like a book
    /// jacket — larger artwork, and title/author/narrator/series-position/progress all
    /// clustered together as one block, so this screen answers "what is this and where
    /// am I in it" before the description/metadata below. Two concrete changes from the
    /// prior version: the cover is bigger (200pt → 220pt, the same restrained bump as
    /// the Home hero card's), and a compact progress line now lives in this cluster —
    /// previously the *only* place progress showed on this whole screen was the pinned
    /// bar at the very bottom, so glancing at the jacket itself told you nothing about
    /// where you were in the book.
    var headerSection: some View {
        VStack(spacing: 16) {
            // P-4 (REVIEW_2026-09-14_DESIGN.md): 220pt was itself a bump from an even
            // smaller original (see the doc comment above), but between it, the title
            // block, and the old full-width download button beneath it, nothing
            // actionable landed inside one 6.1"-phone screen at default text size.
            // Trimmed to 160pt — still clearly the "hero" element on the screen, just
            // not spending a whole screen's height to be one — and the download
            // control moved out of its own block into the compact icon beside the
            // duration/chapter line below, which is the bigger space saving of the two.
            // V3 / IC-1 + IC-2: `CoverImageView` clips at `Radius.card` for this size; `fit`
            // shows a non-square cover whole over a blurred backdrop instead of cropping it.
            // HL-5 (V5): the jacket is about 58% of the width (≈230 pt on a 402 pt phone),
            // capped at 300 pt for landscape and iPad.
            CachedCover(url: shelfCoverURL(itemId: displayItem.id, width: 700), fit: true)
                .aspectRatio(1, contentMode: .fit)
                .containerRelativeFrame(.horizontal) { width, _ in min(width * 0.58, 300) }
                .clipShape(RoundedRectangle(cornerRadius: Radius.card))
                // Critique 2026-10-05 (Book Detail): exactly one hairline edge per DESIGN.md.
                // `shelfElevation` below draws the Light border (and a shadow, no edge, in
                // Dark), so the extra cream stroke is Dark-only.
                .overlay {
                    if colorScheme == .dark {
                        RoundedRectangle(cornerRadius: Radius.card).strokeBorder(Color.shelfCream.opacity(0.14), lineWidth: 1)
                    }
                }
                // D4 (design brief 2026-08-12): was a flat `.shadow(...)` in both themes
                // — a heavy dark shadow under a cover sitting on Light theme's warm
                // paper reads as grime rather than elevation. `shelfElevation` keeps the
                // shadow in Dark and swaps to a hairline border in Light.
                .shelfElevation(.card, in: RoundedRectangle(cornerRadius: Radius.card))
                // Critique 2026-10-05 (Book Detail): decorative next to the title below, so
                // VoiceOver doesn't stop on an unlabelled image.
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                // Critique 2026-10-05 (Book Detail): was `.title.weight(.bold)` (28pt), which ran
                // to three lines on an iPhone SE and pushed progress, duration and download
                // below the fold. A 22pt rounded bold title (scales with Title 2) keeps the
                // hero-title character (rounded, bold) at a size the first viewport can afford;
                // `Typo.heroTitle` itself (17pt) is sized for a card, not a full screen's title.
                // A series suffix the capsule below already states is trimmed from the title.
                Text(Self.titleRemovingSeriesSuffix(displayItem.title, series: displayItem.seriesName))
                    .scaledFont(22, weight: .bold, design: .rounded, relativeTo: .title2)
                    .foregroundStyle(Color.shelfCream)
                    .multilineTextAlignment(.center)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 6 : 3)
                    .accessibilityAddTraits(.isHeader)

                // Batch 490 (REVIEW 2026-11-11 L9): the server's subtitle, when there is one.
                if let subtitle = Self.displaySubtitle(displayItem.media?.metadata?.subtitle) {
                    Typo.metadata(Text(verbatim: subtitle))
                        .foregroundStyle(Color.shelfMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                }

                // Design-direction pass, point 8: author is descriptive metadata, not
                // an action or current state — was amber, which per that point should
                // be reserved for Play/Resume, selected controls, and progress. Muted
                // like every other secondary detail here now.
                // Critique 2026-10-05 (Book Detail): a link now, like the narrator below.
                // Batch 490 (REVIEW 2026-11-11 L9): was a compare against the English fallback
                // "Unknown Author", which misses the localised fallback (zh-Hans), so there a
                // book without an author linked to an author page for the fallback text. Checks
                // the metadata instead.
                if Self.hasAuthor(displayItem.media?.metadata?.authorName) {
                    NavigationLink(destination: AuthorLinkDestination(name: displayItem.authorName)) {
                        Typo.metadata(Text(displayItem.authorName))
                            .foregroundStyle(Color.shelfMuted)
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("By \(displayItem.authorName). Browse this author.")
                } else {
                    Typo.metadata(Text(displayItem.authorName))
                        .foregroundStyle(Color.shelfMuted)
                }

                if let narrator = displayItem.narratorName {
                    NavigationLink(destination: NarratorBooksView(narrator: narrator)) {
                        Typo.supporting(Text("Narrated by \(narrator)"))
                            .foregroundStyle(Color.shelfMuted)
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Narrated by \(narrator). Browse this narrator.")
                }

                if let series = displayItem.seriesName {
                    // Design-direction pass, point 6: "series position" clustered in
                    // with the rest of the jacket, not just the series name alone —
                    // whole-number sequences only (a "Book 2.5" novella reads oddly as
                    // a position label), matching `missingSequenceGap`'s own existing
                    // whole-number-only convention for this data.
                    let sequence = displayItem.sequence(inSeriesNamed: series)
                    let wholeSequence = sequence.flatMap { $0.truncatingRemainder(dividingBy: 1) == 0 ? Int($0) : nil }
                    // F6 (REVIEW_2026-09-04_UI.md): only append the position when the
                    // series display name doesn't already carry it — Audiobookshelf
                    // names commonly end in "#15", which made this chip read
                    // "The Primal Hunter #15 · Book 15".
                    let positionSuffix = wholeSequence.flatMap { n -> String? in
                        MediaMetadata.seriesName(series, alreadyStates: n) ? nil : String(localized: " · Book \(String(n))", comment: "Suffix after a series name; %@ is the book number in the series (never digit-grouped)")
                    } ?? ""
                    // Critique 2026-10-05 (Book Detail): the capsule is a link to the series
                    // page. Styling stays neutral (ID-4: teal is "finished", amber is
                    // actions/live state): `shelfSurface` fill, cream text, and a small chevron
                    // as the only affordance.
                    NavigationLink(destination: SeriesLinkDestination(
                        seriesName: displayItem.media?.metadata?.series?.first?.name ?? series)) {
                        HStack(spacing: 4) {
                            Typo.supporting(Text(series + positionSuffix), weight: .medium)
                                .foregroundStyle(Color.shelfCream)
                            Typo.fine(Image(systemName: "chevron.right"), weight: .semibold)
                                .foregroundStyle(Color.shelfMuted)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.shelfSurface)
                        .clipShape(Capsule())
                        // 44 pt hit area without growing the jacket (~28 pt visible capsule);
                        // an outset content shape extends hit-testing past the bounds (shown
                        // in the simulator in Batch 369).
                        .contentShape(VerticalOutsetRect(amount: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Series: \(series + positionSuffix)")
                    .accessibilityHint("Opens the series")
                }

                HStack(spacing: 16) {
                    if displayItem.duration > 0 {
                        Typo.supporting(Label(displayItem.duration.formattedDuration, systemImage: "clock"))
                            .foregroundStyle(Color.shelfMuted)
                    }

                    if !displayChapters.isEmpty {
                        Typo.supporting(Label("\(displayChapters.count) chapters", systemImage: "list.bullet"))
                            .foregroundStyle(Color.shelfMuted)
                    }

                    // P-4 (REVIEW_2026-09-14_DESIGN.md): the download action, moved here
                    // from its own full-width block below the jacket (see the comment in
                    // `body` at the old call site). Podcasts/ebook-only items keep their
                    // own entry points (`episodesSection`/`ebookReadSection`) instead —
                    // same gating `body` already used for the old block.
                    if !displayItem.isPodcast && !displayItem.isEbookOnly {
                        BookDetailDownloadSection(
                            item: displayItem,
                            onRemoveTapped: { showRemoveDownloadConfirm = true }
                        )
                    }
                }
                .padding(.top, 4)

                // Polish pass (DL-4): the failure reason was only the accessibility value of
                // the warning icon's menu, so sighted users never saw why. One short line,
                // next to the control that offers Retry.
                if !displayItem.isPodcast, !displayItem.isEbookOnly,
                   !DownloadManager.shared.isDownloaded(itemId: displayItem.id),
                   !DownloadManager.shared.isDownloading(itemId: displayItem.id),
                   let failure = DownloadManager.shared.failedDownloads[displayItem.id] {
                    Typo.supporting(Text(failure.message))
                        .foregroundStyle(Color.shelfOrangeInk)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityHidden(true) // the warning button already speaks it
                }

                // Progress, clustered here (not just in the pinned bar below) so the
                // jacket itself answers "where am I" at a glance. Amber fill is
                // deliberate — real progress state, the one thing point 8 explicitly
                // allows amber for outside Play/Resume itself.
                if headerProgress > 0 && !resolvedFinished {
                    HStack(spacing: 8) {
                        // Critique 2026-10-05 (Book Detail): was a fixed 120pt bar; it now
                        // flexes up to 160pt so it doesn't crowd the percentage at large sizes.
                        BookProgressBar(progress: headerProgress)
                            .frame(maxWidth: 160)
                            .frame(height: 4)
                        Typo.supporting(Text("\(Int(headerProgress * 100))%"), weight: .semibold)
                            .foregroundStyle(Color.shelfAmberText)
                        // Critique 2026-10-05 (Book Detail, 2nd): the live equalizer now lives only
                        // in the pinned bar's readout (nearest the action); this header had a
                        // duplicate.
                    }
                    .padding(.top, 2)
                } else if resolvedFinished {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Typo.supporting(Text("Finished"), weight: .medium)
                    }
                    // Finding 21 (code review, 26 August 2026): raw `.green` was
                    // inconsistent with LibraryView's `shelfAccent`/`shelfCream` tokens
                    // for this same "finished" state, and failed WCAG AA (~1.9:1) in
                    // Light theme. `shelfAccentText` is the text-safe variant of the
                    // same accent used elsewhere for this state.
                    .foregroundStyle(Color.shelfAccentText)
                    .padding(.top, 2)
                }
            }
        }
    }
}

/// Resolves a series name to its `Series` (the series page needs the book list) and shows
/// `SeriesDetailView`. Uses the cached series list when it already has the series.
private struct SeriesLinkDestination: View {
    let seriesName: String
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @State private var series: Series?
    @State private var phase: Phase = .loading
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    /// Critique 2026-10-05 (Book Detail, 2nd): "not found" (the series list was read and the
    /// series isn't in it) is a different message from "couldn't load" (no library, or the
    /// request failed), and only the second is worth a Retry. `try?` used to merge them.
    private enum Phase { case loading, notFound, failed }

    var body: some View {
        Group {
            if let series {
                SeriesDetailView(series: series)
            } else {
                ZStack {
                    Color.shelfBackground.ignoresSafeArea()
                    switch phase {
                    case .loading:
                        ProgressView().shelfSpinner()
                    case .notFound:
                        EmptyStateView(icon: "books.vertical", title: LocalizedStringResource("Series not found"),
                                       subtitle: LocalizedStringResource("This series isn’t in the library’s series list. It may have been renamed or removed."),
                                       actionTitle: LocalizedStringResource("Go Back")) {
                            // Polish pass (J3-5): a dead end gets one way out.
                            dismiss()
                        }
                    case .failed:
                        EmptyStateView(icon: "wifi.exclamationmark", title: LocalizedStringResource("Couldn’t load this series"),
                                       subtitle: LocalizedStringResource("Check your connection and try again."),
                                       actionTitle: LocalizedStringResource("Retry")) {
                            phase = .loading
                            attempt += 1
                        }
                    }
                }
                .navigationTitle(seriesName)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task(id: attempt) { await resolve() }
    }

    private func resolve() async {
        if let cached = libraryViewModel.seriesList.first(where: { $0.name == seriesName || $0.displayName == seriesName }) {
            series = cached
            return
        }
        guard let libraryId = libraryViewModel.selectedLibrary?.id else { phase = .failed; return }
        do {
            // maxPages 10 (1,000 series), not the default 50: this runs on a tap of a tiny
            // capsule, and a missing series would otherwise cost up to 50 sequential requests.
            if let found = try await AudiobookshelfAPI.shared.findSeries(
                libraryId: libraryId, matching: seriesName, maxPages: 10) {
                series = found
            } else {
                phase = .notFound
            }
        } catch {
            if Task.isCancelled { return }
            phase = .failed
        }
    }
}

/// Resolves an author's display name to the `NamedEntity` the author page filters by
/// (library filter data), then shows `AuthorBooksView`. A multi-author string ("A, B")
/// resolves to the first author that matches.
private struct AuthorLinkDestination: View {
    let name: String
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @State private var author: NamedEntity?
    @State private var phase: Phase = .loading
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss

    /// Same split as `SeriesLinkDestination`: `filterData` still nil after a load means the
    /// load failed (retryable); loaded but no match means the author isn't listed.
    private enum Phase { case loading, notFound, failed }

    var body: some View {
        Group {
            if let author {
                AuthorBooksView(author: author)
            } else {
                ZStack {
                    Color.shelfBackground.ignoresSafeArea()
                    switch phase {
                    case .loading:
                        ProgressView().shelfSpinner()
                    case .notFound:
                        EmptyStateView(icon: "person.slash", title: LocalizedStringResource("Author not found"),
                                       subtitle: LocalizedStringResource("This author isn’t in the library’s author list. It may have been renamed or removed."),
                                       actionTitle: LocalizedStringResource("Go Back")) {
                            // Polish pass (J3-5): a dead end gets one way out.
                            dismiss()
                        }
                    case .failed:
                        EmptyStateView(icon: "wifi.exclamationmark", title: LocalizedStringResource("Couldn’t load this author"),
                                       subtitle: LocalizedStringResource("Check your connection and try again."),
                                       actionTitle: LocalizedStringResource("Retry")) {
                            phase = .loading
                            attempt += 1
                        }
                    }
                }
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task(id: attempt) { await resolve() }
    }

    private func resolve() async {
        if libraryViewModel.filterData == nil { await libraryViewModel.loadFilterData() }
        if Task.isCancelled { return }
        guard let authors = libraryViewModel.filterData?.authors else { phase = .failed; return }
        let candidates = [name] + name.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        for candidate in candidates {
            if let hit = authors.first(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
                author = hit
                return
            }
        }
        phase = .notFound
    }
}

// MARK: - Book Detail download section

/// The download control on Book Detail — now a single compact icon button living in
/// `headerSection`'s metadata row (duration/chapter-count line), not a full-width block
/// of its own beneath the jacket.
///
/// P-4 (REVIEW_2026-09-14_DESIGN.md): the old full-width "Download for Offline" button
/// (and its downloaded/downloading full-width cards) were the first thing under the
/// cover, ahead of About/Genres — outranking the actual primary action
/// ("Continue Listening"/"Start Listening" in `pinnedPlayBar`) just by being first in
/// the scroll. Collapsed to one 44×44 icon control here; every prior state is kept,
/// plus a fourth (failed, previously not represented on this screen at all — only
/// `DownloadsView`'s `FailedDownloadRow` showed it): not downloaded, downloading
/// (paused or not, with a thin progress ring instead of a full-width bar), downloaded,
/// and failed-with-retry. Downloading/failed use a `Menu` so pause/resume/cancel or
/// retry/remove stay reachable without a second control each.
///
/// Item 10 (REVIEW-2026-09-09.md): stays its own view, not a computed property of
/// `BookDetailView`, so the only reads of `DownloadManager.activeDownloads` /
/// `failedDownloads` on this screen happen inside the one control that displays them —
/// both are rewritten on every progress callback, and this scopes that invalidation to
/// this small view instead of re-running the whole detail screen's body.
///
/// `onRemoveTapped` raises the caller's own remove-download confirmation dialog for the
/// *already-downloaded* case, which stays on `BookDetailView` (presented from the
/// screen, not from this control) — matches the confirmation the old full-width trash
/// button used. Cancelling an in-flight download and discarding a failed record are not
/// confirmed, matching `DownloadsView`'s `ActiveDownloadRow`/`FailedDownloadRow`.
private struct BookDetailDownloadSection: View {
    let item: LibraryItem
    let onRemoveTapped: () -> Void

    @State private var showSendNearby = false   // Batch 500
    @State private var downloadManager = DownloadManager.shared
    // Critique 2026-10-05 (Book Detail, 2nd): the glyphs are text-style fonts (.title3 /
    // .callout) with Dynamic Type capped at accessibility1, so they scale but still sit inside
    // the 44pt tap frame. No bare `.font(.system(size:))` (DESIGN.md Token-Only Rule).
    // The ring's centre glyph is the one exception, see `ringSize`.
    // Ring diameter: scales with Dynamic Type, capped at 30pt so it fits the 44pt frame.
    @ScaledMetric(relativeTo: .body) private var ringBase: CGFloat = 20
    private var ringSize: CGFloat { min(ringBase, 30) }

    /// AN-5 (docs/design-review.md, Round 3): a small, Equatable key for *which* of the
    /// four button states is showing. Driving `.shelfAnimation` off this instead of the
    /// raw progress fraction means the ring's per-tick progress updates (already animated
    /// on their own, see `downloadingButton`) don't retrigger the state-swap transition.
    private enum ButtonState: Equatable {
        case notDownloaded
        case downloading
        case downloaded
        case failed
    }

    private var buttonState: ButtonState {
        if downloadManager.isDownloaded(itemId: item.id) {
            return .downloaded
        } else if downloadManager.isDownloading(itemId: item.id) {
            return .downloading
        } else if downloadManager.failedDownloads[item.id] != nil {
            return .failed
        } else {
            return .notDownloaded
        }
    }

    var body: some View {
        // AN-5: the four branches below are different view types (Button<Image> vs.
        // Menu<ZStack>/Menu<Image>), so a plain `.contentTransition` can't cover the
        // swap between them — cross-fade with `.transition(.opacity)` per branch instead,
        // gated by `buttonState` so a progress tick alone never animates the swap. Each
        // branch already fixes its own 44x44 frame, so nothing around the button shifts.
        Group {
            if downloadManager.isDownloaded(itemId: item.id) {
                downloadedButton
                    .transition(.opacity)
            } else if downloadManager.isDownloading(itemId: item.id) {
                downloadingButton
                    .transition(.opacity)
            } else if let failure = downloadManager.failedDownloads[item.id] {
                failedButton(failure)
                    .transition(.opacity)
            } else {
                notDownloadedButton
                    .transition(.opacity)
            }
        }
        .shelfAnimation(.easeInOut(duration: 0.2), value: buttonState)
    }

    private var notDownloadedButton: some View {
        Button {
            Haptics.impact(.light)
            downloadManager.downloadBook(item)
        } label: {
            Image(systemName: "arrow.down.circle")
                .font(.title3)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(Color.shelfAmberText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Download for offline")
        .accessibilityHint("Downloads this book so it can play without a connection")
    }

    // Critique 2026-10-06 (harden): was the same teal checkmark as the header's "Finished",
    // so "downloaded" and "finished" looked identical. Teal means finished only (DESIGN.md);
    // a download is the muted `arrow.down.circle.fill` Library's rows already use.
    // Batch 499 (REVIEW 2026-11-11 F21): a menu now, so "Keep Downloaded" (a pin that auto-delete
    // finished and the storage cap respect) sits beside Remove. Remove still asks first.
    private var downloadedButton: some View {
        Menu {
            KeepDownloadedButton(itemId: item.id)
            // Batch 500: finished downloads only; the button state is `.downloaded` here.
            if downloadManager.canSendNearby(itemId: item.id) {
                Button { showSendNearby = true } label: {
                    Label("Send to Nearby Device\u{2026}", systemImage: "paperplane")
                }
            }
            Button(role: .destructive, action: onRemoveTapped) {
                Label("Remove Download", systemImage: "trash")
            }
        } label: {
            Image(systemName: downloadManager.isKept(itemId: item.id) ? "pin.circle.fill" : "arrow.down.circle.fill")
                .font(.title3)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(Color.shelfMuted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(downloadManager.isKept(itemId: item.id)
                            ? Text("Downloaded and kept, available offline")
                            : Text("Downloaded, available offline"))
        .accessibilityHint("Opens Keep Downloaded and remove options")
        .sheet(isPresented: $showSendNearby) { NearbySendSheet(itemId: item.id, title: item.title) }
    }

    private var downloadingButton: some View {
        let task = downloadManager.activeDownloads[item.id]
        let progress = task?.progress ?? 0
        let paused = task?.isPaused ?? false
        let queuedLabel: String? = (task?.isQueued == true && !paused)
            ? (downloadManager.queuePosition(of: item.id).map { DownloadQueuePlan.queuedLabel(position: $0) }
               ?? String(localized: "Queued"))
            : nil
        return Menu {
            Button {
                if paused {
                    downloadManager.resumeDownload(itemId: item.id)
                } else {
                    downloadManager.pauseDownload(itemId: item.id)
                }
            } label: {
                Label {
                    paused ? Text("Resume Download") : Text("Pause Download")
                } icon: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                }
            }
            Button(role: .destructive) {
                downloadManager.cancelDownload(itemId: item.id)
            } label: {
                Label("Cancel Download", systemImage: "xmark")
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.shelfMuted.opacity(0.3), lineWidth: 2.5)
                // A sliver always shows (the `max`) so a just-started 0%-progress
                // download still reads as "a ring", not an empty circle.
                Circle()
                    .trim(from: 0, to: max(progress, 0.03))
                    .stroke(Color.shelfAmber, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shelfAnimation(.linear(duration: 0.3), value: progress)
                // AN-5: pause/play is a same-`Image` symbol swap, so `.contentTransition`
                // (not `.transition`) is the right tool — morphs the glyph instead of
                // a hard cut on tap.
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    // Hardware-glyph exception (DESIGN.md Token-Only Rule): it has to sit inside
                    // the ring, so it is a fixed fraction of the (scaled, capped) ring size.
                    .font(.system(size: ringSize * 0.45, weight: .bold))
                    .foregroundStyle(Color.shelfAmberText)
                    .contentTransition(.symbolEffect(.replace))
                    .shelfAnimation(.easeInOut(duration: 0.2), value: paused)
            }
            .frame(width: ringSize, height: ringSize)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        // Batch 496 (D2): a book waiting in the download queue says so, with its place.
        .accessibilityLabel(queuedLabel.map { Text(verbatim: $0) } ?? (paused ? Text("Download paused") : Text("Downloading")))
        .accessibilityValue(queuedLabel == nil ? Text("\(Int(progress * 100)) percent") : Text(verbatim: ""))
        .accessibilityHint("Opens pause, resume, and cancel options")
    }

    private func failedButton(_ failure: DownloadManager.DownloadFailure) -> some View {
        Menu {
            Button {
                Task { await downloadManager.retryFailedDownload(itemId: item.id) }
            } label: {
                Label("Retry Download", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) {
                downloadManager.removeFailedDownload(itemId: item.id)
            } label: {
                Label("Remove Failed Download", systemImage: "trash")
            }
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .foregroundStyle(Color.shelfOrange)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Download failed")
        .accessibilityValue(failure.message)
        .accessibilityHint("Opens retry and remove options")
    }
}
