// BookDetailView's pinned Play/Read bar, its pure label helpers and the ebook format note, plus
// the bar's placement modifiers, NowPlayingReadout and PinnedLoadedRow.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    // MARK: - Action Buttons

    // MARK: - Pinned Play Bar (design review, 14 Aug 2026, item 4)

    /// Play/Resume + a compact progress readout, pinned to the bottom of the screen via
    /// `.safeAreaInset(edge: .bottom)` in `body` instead of living inline in the scroll
    /// content (where it used to be `actionButtons`, competing with the description's
    /// "Show more" and the genre chip row for attention purely by scroll position).
    ///
    /// Bug fix (17 Aug 2026): this previously had a hardcoded `.padding(.bottom, 90)`
    /// meant to "clear the mini player," but `.safeAreaInset(edge: .bottom)` (see
    /// `body`) already reserves exactly this view's own height above whatever's
    /// really at the bottom — tab bar, home indicator, or an actual floating
    /// mini-player, which is a separate overlay this view was never actually
    /// coordinating with anyway. The 90pt was pure dead space: a large empty gray
    /// bar rendered between the Play button and the tab bar on every book detail
    /// screen. Reduced to a small fixed inset just past the button's tap target.
    private var pinnedPlayBar: some View {
        // Critique 2026-10-05 (Book Detail): the bar has four modes (see `PinnedBarMode`).
        // Reading `isPlaying` here re-renders only on play/pause; the per-tick chapter and
        // time-left readout lives in `NowPlayingReadout`, which reads the player itself.
        let loadedId = playerViewModel.currentBook?.id
        let mode = Self.pinnedBarMode(
            isThisBookLoaded: loadedId == displayItem.id,
            isPlaying: playerViewModel.isPlaying,
            anotherBookLoaded: loadedId != nil && loadedId != displayItem.id)
        return pinnedBarChrome {
            pinnedBarRow {
                pinnedStatusLine(mode)
            } action: {
                pinnedPrimaryRow(mode)
            }
        }
    }

    /// Batch 434 (user: the full-width button was "ugly and obnoxious"): one row, status on the
    /// left and a compact capsule on the right (`shelfCompactButtonStyle`). At accessibility
    /// text sizes the two stack, so neither the status nor the label is squeezed.
    private func pinnedBarRow<Status: View, Action: View>(
        @ViewBuilder status: () -> Status, @ViewBuilder action: () -> Action
    ) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            status()
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
                .layoutPriority(1)
        }
    }

    /// Critique 2026-10-05 (Book Detail): what the pinned bar is for, given what the player
    /// holds. Pure and `static` so it can be pinned by `BookDetailStateTests`.
    enum PinnedBarMode: Equatable {
        /// This book is loaded and playing: the amber button pauses ("Pause · Chapter 9");
        /// a quieter neutral control opens the player.
        case nowPlaying
        /// This book is loaded but paused: the amber button resumes ("Resume · Chapter 9").
        case pausedHere
        /// A different book is loaded: starting this one replaces it ("Play This Book Instead").
        case playInstead
        /// Nothing (or only this book's saved progress) is loaded: Start / Continue / Listen Again.
        case startOrContinue
    }

    static func pinnedBarMode(isThisBookLoaded: Bool, isPlaying: Bool, anotherBookLoaded: Bool) -> PinnedBarMode {
        if isThisBookLoaded { return isPlaying ? .nowPlaying : .pausedHere }
        return anotherBookLoaded ? .playInstead : .startOrContinue
    }

    /// The pinned primary button's label for a mode. `progress`/`isFinished` only matter
    /// for `.startOrContinue`.
    /// `detail` is the loaded-state suffix (chapter, else time left; see `pinnedLoadedDetail`).
    static func pinnedPrimaryLabel(mode: PinnedBarMode, progress: Double, isFinished: Bool,
                                   detail: String? = nil) -> String {
        switch mode {
        case .nowPlaying: return joinedLabel(String(localized: "Pause", comment: "Verb: button that pauses playback"), detail)
        case .pausedHere: return joinedLabel(String(localized: "Resume", comment: "Verb: button that resumes playback"), detail)
        case .playInstead: return String(localized: "Play This Book Instead")
        case .startOrContinue:
            if isFinished { return String(localized: "Listen Again") }
            return progress > 0 ? String(localized: "Continue Listening") : String(localized: "Start Listening")
        }
    }

    private static func joinedLabel(_ verb: String, _ detail: String?) -> String {
        guard let d = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else { return verb }
        return String(localized: "\(verb) · \(d)", comment: "Primary button label: %1$@ is a verb (Pause or Resume), %2$@ is a chapter title or time-left text")
    }

    /// What follows "Resume"/"Pause" on the loaded-state button: the current chapter (already
    /// display-formatted) when the book has one, else the time left, else nothing.
    static func pinnedLoadedDetail(chapterTitle: String?, remaining: Double, speed: Double) -> String? {
        if let t = chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        let text = nowPlayingReadoutText(remaining: remaining, speed: speed, hasChapter: true)
        return text.isEmpty ? nil : text
    }

    /// Live line beside the equalizer for the loaded book: "≈3h 20m left in book" (speed-adjusted,
    /// the same figure as the unloaded state's summary). Empty when under a minute remains, or
    /// when the book has no chapter so the button already carries the time (`hasChapter` false).
    static func nowPlayingReadoutText(remaining: Double, speed: Double, hasChapter: Bool) -> String {
        guard hasChapter, remaining > 60 else { return "" }
        return String(localized: "≈\((remaining / max(speed, 0.1)).formattedDuration) left in book", comment: "Time left in a book; %@ is a duration like 3h 20m")
    }

    // MARK: Chapter / bookmark taps (Critique 2026-10-05, Book Detail, 2nd, P1)

    enum ChapterTapAction: Equatable {
        /// This book is already live: just move within it (through the undo-offering seek path)
        /// and show the player. No new session.
        case seekThenOpenPlayer
        /// Another book (or nothing, or a restored-but-not-yet-resumed session) is loaded: start
        /// this book, then seek only if that start really made it the loaded book.
        case startThenSeek
    }

    static func chapterTapAction(isThisBookLoaded: Bool, isAwaitingResume: Bool) -> ChapterTapAction {
        (isThisBookLoaded && !isAwaitingResume) ? .seekThenOpenPlayer : .startThenSeek
    }

    /// After `startPlayback` returns: it can return early (cellular off, offline and not
    /// downloaded, single-flight guard) or fail, leaving the OTHER book loaded. Seeking then
    /// would move that book, so only seek when this one is now the live one.
    static func shouldSeekAfterStart(loadedBookId: String?, itemId: String, isAwaitingResume: Bool) -> Bool {
        loadedBookId == itemId && !isAwaitingResume
    }

    /// Sheet footer shown when tapping a row would replace the book that's playing.
    /// `noun` is "episode" on a podcast's pinned bar (Critique 2026-10-06, distill).
    static func playsInsteadNote(otherTitle: String?, noun: String = "book") -> String? {
        guard let t = otherTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return noun == "episode"
            ? String(localized: "Plays this episode instead of \(t).", comment: "Footer note; %@ is the title of the item that is currently playing")
            : String(localized: "Plays this book instead of \(t).", comment: "Footer note; %@ is the title of the book that is currently playing")
    }

    // MARK: Podcast bar labels

    /// The podcast bar's label. `partlyPlayed`: the target episode has progress, so it resumes.
    static func podcastPrimaryLabel(targetIndex: Int?, partlyPlayed: Bool, anotherItemLoaded: Bool) -> String {
        if partlyPlayed {
            return anotherItemLoaded ? String(localized: "Resume Episode Instead") : String(localized: "Resume Episode")
        }
        if targetIndex == nil || targetIndex == 0 {
            return anotherItemLoaded ? String(localized: "Play Latest Episode Instead") : String(localized: "Play Latest Episode")
        }
        return anotherItemLoaded ? String(localized: "Play Next Unheard Episode Instead") : String(localized: "Play Next Unheard Episode")
    }

    /// "42% · ≈3h 20m left at 1.5×" for an in-progress book; nil when unstarted or finished.
    static func progressSummary(progress: Double, timeLeft: String?) -> String? {
        guard progress > 0 else { return nil }
        let pct = "\(Int(min(progress, 1) * 100))%"
        guard let timeLeft else { return pct }
        return String(localized: "\(pct) · \(timeLeft)", comment: "Progress summary: %1$@ is a percentage like 42%, %2$@ is time left text")
    }

    /// Index of the episode the podcast bar plays: the newest one not yet finished, else the
    /// newest. `finished` is in the same newest-first order as the episode list.
    static func podcastTargetIndex(finished: [Bool]) -> Int? {
        guard !finished.isEmpty else { return nil }
        return finished.firstIndex(of: false) ?? 0
    }

    /// Drops a trailing series marker from a title when the series capsule already states it:
    /// "Title (Series #3)", "Title - Series, Book 3", "Title: Series". Returns the title
    /// unchanged if nothing matches or stripping would leave it empty.
    static func titleRemovingSeriesSuffix(_ title: String, series: String?) -> String {
        guard let series else { return title }
        var base = series.trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = #"(?:#\s*\d+(?:\.\d+)?|book\s+\d+(?:\.\d+)?)"#
        if let r = base.range(of: #"\s*[,:\-–—]?\s*"# + marker + #"\s*$"#, options: [.regularExpression, .caseInsensitive]) {
            base.removeSubrange(r)
        }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard base.count >= 3 else { return title }
        let escaped = NSRegularExpression.escapedPattern(for: base)
        let joiner = #"\s*[,:\-–—]?\s*"#
        // Critique 2026-10-05 (Book Detail, 2nd): a bracketed tail may be the bare series name
        // ("Title (Series)"), but an unbracketed one is also an ordinary subtitle ("Star Wars:
        // Thrawn" in series "Thrawn"), so it must carry a #n / "Book n" marker, and a hyphen
        // must have spaces on both sides (en/em dashes and colons may not).
        let separator = #"(?:\s*:\s*|\s+-\s+|\s*[–—]\s*)"#
        let patterns = [
            #"\s*[\(\[]\s*"# + escaped + "(?:" + joiner + marker + ")?" + #"\s*[\)\]]\s*$"#,
            separator + escaped + joiner + marker + #"\s*$"#,
        ]
        for pattern in patterns {
            if let r = title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let stripped = title[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty { return stripped }
            }
        }
        return title
    }

    /// Progress and time left, or the live readout, above the pinned button.
    @ViewBuilder
    private func pinnedStatusLine(_ mode: PinnedBarMode) -> some View {
        switch mode {
        case .nowPlaying, .pausedHere:
            NowPlayingReadout()
        case .playInstead, .startOrContinue:
            // Critique 2026-10-06 (distill): with the mini player hidden on this screen, the
            // pinned bar is the one place that says which book is loaded, so Play Instead names it.
            if mode == .playInstead, let note = playsInsteadNote {
                VStack(alignment: .leading, spacing: 4) {
                    pinnedPlaysInsteadLine(note)
                    pinnedProgressStatus
                }
            } else {
                pinnedProgressStatus
            }
        }
    }

    /// "Plays this book instead of X." in the pinned bar (Play Instead and the podcast bar).
    private func pinnedPlaysInsteadLine(_ note: String) -> some View {
        Typo.fine(Text(note))
            .foregroundStyle(Color.shelfMuted)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Percent and time left, or Finished, for a book that isn't the loaded one.
    @ViewBuilder
    private var pinnedProgressStatus: some View {
        // Critique 2026-10-05 (Book Detail): percent and time left stay visible at every
        // Dynamic Type size (they wrap instead of being dropped at accessibility sizes).
        if let summary = Self.progressSummary(progress: resolvedFinished ? 0 : resolvedProgress,
                                              timeLeft: listeningTimeLeftText) {
            // Listening time left at this book's resolved speed (no finish clock
            // here — it isn't actively playing, so a projected time would mislead).
            Typo.fine(Text(summary))
                .foregroundStyle(Color.shelfMuted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if resolvedFinished {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.shelfAccentText)
                Typo.supporting(Text("Finished"), weight: .medium)
                    .foregroundStyle(Color.shelfAccentText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func pinnedPrimaryRow(_ mode: PinnedBarMode) -> some View {
        switch mode {
        case .nowPlaying, .pausedHere:
            // Critique 2026-10-05 (Book Detail, 2nd, user decision): one row. The amber button is
            // the action ("Resume · Chapter 9" / "Pause · Chapter 9"); opening the player is the
            // quieter neutral control beside it. Its own view so the per-tick chapter read
            // doesn't re-render this whole screen.
            PinnedLoadedRow(mode: mode) {
                Haptics.impact(.medium)
                closeSheetIfModal()
                playerViewModel.showFullPlayer = true
            }
        case .playInstead, .startOrContinue:
            Button {
                Haptics.impact(.medium)
                // UI-10: `startPlayback(for:)` defaults to `openPlayer: true`, which
                // sets `showFullPlayer = true` internally — the exact same
                // sheet-vs-overlay hazard as the bookmarks section above.
                closeSheetIfModal()
                Task {
                    // Critique 2026-10-06 (harden): Play This Book Instead offers
                    // "Playing instead of … Undo", like B-side.
                    await playerViewModel.startPlaybackOfferingUndo(for: displayItem)
                }
            } label: {
                // LS-12 (docs/design-review.md, Round 2): `startPlayback` can resolve
                // in well under 250 ms against a fast server, so swapping straight to
                // a bare spinner the instant `isLoadingSession` flips true read as a
                // flash rather than useful feedback. `DelayedProgressView` keeps the
                // normal Play label on screen for the first 250 ms of a continuous
                // load and only then reveals the tinted spinner.
                Group {
                    if playerViewModel.isLoadingSession {
                        DelayedProgressView(delay: .milliseconds(250)) {
                            ProgressView()
                                .tint(Color.onAccent)
                                .accessibilityLabel("Loading")
                        } placeholder: {
                            playLabel(mode)
                        }
                    } else {
                        playLabel(mode)
                    }
                }
                .shelfCompactButtonStyle()
            }
            .disabled(playerViewModel.isLoadingSession)
            // Batch 490 (REVIEW 2026-11-11 A1): this button always starts audio, so VoiceOver
            // stays quiet after activating it instead of talking over the book.
            .accessibilityAddTraits(.startsMediaSession)
        }
    }

    /// Critique 2026-10-05 (Book Detail): podcasts get a pinned primary action too, consistent
    /// with the audiobook layout. Plays the newest unfinished episode (see `podcastTargetIndex`).
    private var pinnedPodcastBar: some View {
        let episodes = (displayItem.media?.episodes ?? []).sorted {
            ($0.publishedAt ?? 0) > ($1.publishedAt ?? 0)
        }
        let finished = episodes.map { libraryViewModel.progressFor(episodeId: $0.id)?.isFinished ?? false }
        let target = Self.podcastTargetIndex(finished: finished)
        let targetProgress = target.flatMap { libraryViewModel.progressFor(episodeId: episodes[$0].id)?.progress } ?? 0
        let partlyPlayed = targetProgress > 0 && targetProgress < 0.99
        let loadedId = playerViewModel.currentBook?.id
        // Critique 2026-10-05 (Book Detail, 2nd): `PlaybackSession` carries no episode id, so the
        // player can't say WHICH episode of a show is loaded (see `reopenPlaybackSession`'s note).
        // When this show is the loaded item the bar therefore stays out of the way: it
        // resumes/pauses what is playing and opens the player (the same loaded row as books)
        // rather than restarting a session; the episode rows below still start a specific one.
        let showLoaded = loadedId == displayItem.id && !playerViewModel.isAwaitingResume
        let anotherLoaded = loadedId != nil && loadedId != displayItem.id
        return pinnedBarChrome {
            if showLoaded {
                pinnedBarRow {
                    NowPlayingReadout()
                } action: {
                    PinnedLoadedRow(mode: playerViewModel.isPlaying ? .nowPlaying : .pausedHere) {
                        Haptics.impact(.medium)
                        closeSheetIfModal()
                        playerViewModel.showFullPlayer = true
                    }
                }
            } else {
                // Critique 2026-10-06 (distill): name the loaded item here too, since the mini
                // player is hidden on this screen. Batch 434: otherwise the left side names the
                // episode the button plays.
                pinnedBarRow {
                    if anotherLoaded, let note = playsInsteadNote {
                        pinnedPlaysInsteadLine(note)
                    } else if let target, let title = episodes[target].title, !title.isEmpty {
                        Typo.fine(Text(verbatim: title))
                            .foregroundStyle(Color.shelfMuted)
                            .lineLimit(2)
                    }
                } action: {
                    Button {
                        guard let target else { return }
                        Haptics.impact(.medium)
                        let episode = episodes[target]
                        // UI-10: the player is an overlay; close a presenting sheet first.
                        closeSheetIfModal()
                        // Critique 2026-10-06 (harden): undoable when it replaced a book.
                        Task { await playerViewModel.startPlaybackOfferingUndo(for: displayItem, episode: episode) }
                    } label: {
                        let label = HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text(Self.podcastPrimaryLabel(targetIndex: target, partlyPlayed: partlyPlayed,
                                                          anotherItemLoaded: anotherLoaded))
                        }
                        // Same delayed spinner as the audiobook bar (LS-12).
                        Group {
                            if playerViewModel.isLoadingSession {
                                DelayedProgressView(delay: .milliseconds(250)) {
                                    ProgressView()
                                        .tint(Color.onAccent)
                                        .accessibilityLabel("Loading")
                                } placeholder: {
                                    label
                                }
                            } else {
                                label
                            }
                        }
                        .shelfCompactButtonStyle()
                    }
                    .disabled(target == nil || playerViewModel.isLoadingSession)
                    .accessibilityAddTraits(.startsMediaSession)   // Batch 490 (REVIEW 2026-11-11 A1)
                }
            }
        }
    }

    /// Critique 2026-10-05 (Book Detail): "Read" pinned like Play (was an inline button).
    private var pinnedEbookBar: some View {
        pinnedBarChrome {
            Button {
                Haptics.impact(.medium)
                showEbookReader = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book.fill")
                    // Batch 495 (REVIEW 2026-11-11 L12): say where the reader is.
                    if let percentText = readingPercentText {
                        Text("Continue Reading · \(percentText)", comment: "Book Detail read button when the ebook is partly read; %@ is a percentage such as 60%")
                    } else {
                        Text("Read")
                    }
                }
                .shelfCompactButtonStyle()
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Batch 495 (REVIEW 2026-11-11 L12): the server's ebook reading fraction for this book,
    /// from the shared progress map (kept current by the live socket) or the item itself,
    /// as "60%". Nil when there is none worth saying (see `readingPercent(fraction:)`).
    var readingPercentText: String? {
        let fraction = (libraryViewModel.progressFor(itemId: displayItem.id) ?? displayItem.mediaProgress)?.readingFraction
        return Self.readingPercent(fraction: fraction)?.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Batch 495 (L12): pure. The fraction rounded down to a whole percent, or nil below 1%
    /// or once the book is read to the end (the button then just says Read). Rounded down so
    /// 99.6% never shows as 100%. Pinned by `Batch495ReaderProgressTests`.
    nonisolated static func readingPercent(fraction: Double?) -> Double? {
        guard let fraction, fraction.isFinite else { return nil }
        // The epsilon keeps 0.29 (28.999… × 100 in binary) at 29%.
        let whole = (fraction * 100 + 1e-9).rounded(.down)
        guard whole >= 1, whole < 100 else { return nil }
        return whole / 100
    }

    @ViewBuilder
    var pinnedBar: some View {
        if displayItem.isPodcast {
            pinnedPodcastBar
        } else if displayItem.isEbookOnly {
            pinnedEbookBar
        } else {
            pinnedPlayBar
        }
    }

    /// Shared padding and (iOS 17–25) material for every pinned bar variant.
    private func pinnedBarChrome<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
        .padding(.horizontal, Space.pageH)
        .padding(.top, 10)
        .padding(.bottom, 10)   // see doc comment above — was a hardcoded 90 causing dead space
        // Batch 218 (R10.3): `.background(.bar)` is a system-grey material — the one
        // surface on this screen not following the app's own espresso/paper palette
        // (every other card here uses `Color.shelfCard`/`shelfCardStyle()`). Swapped
        // for the app's own card color plus `shelfElevation`, the same theme-aware
        // "soft shadow in Dark, hairline border in Light" treatment every other
        // raised surface in the app uses — replacing both the fill AND the plain
        // `Divider()` this bar used to draw for itself.
        //
        // F9 (REVIEW_2026-09-04_UI.md) keeps that decision and fixes its finish. Fully
        // opaque, `Color.shelfCard` is `#FFFFFF` in Light: a hard-edged white slab across
        // the screen that guillotined whatever scrolled under it mid-word (the "GENRES"
        // header was sliced in half on the running app). The bottom *inset* was never the
        // problem — `safeAreaInset(edge: .bottom)` reserves real space, verified before
        // changing anything here. Tinting the app's own card colour over a blur keeps the
        // palette Batch 218 asked for while letting content dissolve under the bar the way
        // an iOS 26 bottom surface should, and the rounded top edge stops it reading as a
        // slab. Bottom corners stay square — this runs to the screen edge.
        //
        // LG-1 (Round V2): that slab is now the iOS 17–25 path only. On iOS 26+ the bar
        // is a `safeAreaBar` with no background of its own (HIG Materials: reduce custom
        // backgrounds on Liquid Glass), so the system scroll-edge effect sits behind the
        // caption and button. See `LegacyPinnedBarChrome`.
        .modifier(LegacyPinnedBarChrome(shape: Self.pinnedBarShape))
    }

    private static let pinnedBarShape = UnevenRoundedRectangle(
        topLeadingRadius: Radius.hero, bottomLeadingRadius: 0,
        bottomTrailingRadius: 0, topTrailingRadius: Radius.hero)

    /// The Play button's normal (not-loading) label — icon plus the mode's label. Pulled
    /// out so it can double as the `placeholder` for the LS-12 `DelayedProgressView` swap
    /// above without duplicating the markup.
    private func playLabel(_ mode: PinnedBarMode) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
            Text(Self.pinnedPrimaryLabel(mode: mode, progress: resolvedProgress, isFinished: resolvedFinished))
        }
    }

    // MARK: - Ebook Reading

    /// Critique 2026-10-05 (Book Detail): the Read button moved to `pinnedEbookBar`; what is
    /// left inline is the note for formats the in-app reader can't render.
    /// Other formats show a clear in-reader message rather than pretending to support them.
    var ebookFormatNote: String? {
        Self.ebookFormatNote(ext: displayItem.media?.ebookFile?.metadata?.ext)
    }

    /// Critique 2026-10-05 (Book Detail, 2nd): `EbookReaderView` renders PDF (PDFKit) and
    /// EPUB/CBZ (Quick Look); the old note claimed everything but PDF was unsupported, which
    /// was false for the other two. Only formats it truly can't show (MOBI, AZW3, ...) get it.
    static func ebookFormatNote(ext: String?) -> String? {
        // ABS reports the extension with a leading dot (".epub").
        guard let ext = ext?.lowercased().drop(while: { $0 == "." }).description, !ext.isEmpty else { return nil }
        guard !["pdf", "epub", "cbz"].contains(ext) else { return nil }
        return String(localized: "\(ext.uppercased()) files aren’t rendered in-app yet — you’ll see a message when you tap Read.", comment: "%@ is a file extension such as MOBI")
    }
}

// MARK: - Pinned bar placement (LG-1, visual review Round V2)

/// Pins `bar` to the bottom edge: `safeAreaBar` on iOS 26+ (availability iOS 26.0, Apple
/// docs `View/safeAreaBar(edge:alignment:spacing:content:)`), which insets the safe area
/// like `safeAreaInset` and also extends the scroll views' edge effect under the bar; plain
/// `safeAreaInset` on iOS 17–25.
struct PinnedBottomBar<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.safeAreaBar(edge: .bottom) { bar() }
        } else {
            content.safeAreaInset(edge: .bottom) { bar() }
        }
    }
}

/// Batch 504 (iPad screenshot 02-library, Book Detail in the Library split view): the bar on
/// iOS 26+ has no background of its own (LG-1) and relied on the automatic bottom edge effect,
/// which rendered as the soft blur here, so the About paragraph still read straight through the
/// "Plays this book instead of …" caption. The bar carries text outside a control, which is the
/// case Apple's HIG (Scroll views, "scroll edge effect") names for adjusting a custom bar's
/// effect away from automatic; `.hard` is documented as "a linear, nearly opaque boundary
/// between pinned controls and scrolling content" (`ScrollEdgeEffectStyle/hard`, iOS 26.0;
/// `View/scrollEdgeEffectStyle(_:for:)`, iOS 26.0). Bottom edge only, so the nav bar's top
/// edge keeps the system default. iOS 17–25 keep `LegacyPinnedBarChrome`'s own material.
///
/// Regular width only (iPad, where the fault was seen). On iPhone the floating tab bar regrows
/// over this edge, and a solid bottom band there was reverted on Home on the owner's report
/// (4 September 2026, "buggy when it regrows"), so compact width keeps the automatic effect.
struct PinnedBarScrollEdge: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(horizontalSizeClass == .regular ? .hard : .automatic, for: .bottom)
        } else {
            content
        }
    }
}

/// The pinned bar's own card-tinted material, rounded top and elevation, for iOS 17–25
/// only. On iOS 26+ the bar has no chrome of its own; `PinnedBottomBar`'s `safeAreaBar`
/// supplies the scroll-edge effect instead.
private struct LegacyPinnedBarChrome<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content
                .background {
                    Color.shelfCard.opacity(0.75).background(.ultraThinMaterial)
                }
                .clipShape(shape)
                .shelfElevation(.card, in: shape)
        }
    }
}

// MARK: - Now Playing readout and link destinations (Critique 2026-10-05, Book Detail)

/// Live time left for the book that is loaded in the player, with an equalizer that moves
/// only while it plays (the one equalizer on this screen). Its own view so the per-tick
/// `currentTime` read invalidates only this line, not the whole detail screen.
private struct NowPlayingReadout: View {
    @Environment(PlayerViewModel.self) private var playerViewModel

    var body: some View {
        // Batch 434: the button now says only Pause/Resume, so the chapter it used to name
        // ("Pause · Chapter 9") sits here, above the time left.
        let chapter = playerViewModel.currentChapter.map { PlayerView.displayChapterTitle($0.title) }
        let text = BookDetailView.nowPlayingReadoutText(
            remaining: max(playerViewModel.duration - playerViewModel.currentTime, 0),
            speed: Double(playerViewModel.playbackRate),
            hasChapter: true)
        HStack(spacing: 8) {
            EqualizerBadge(animating: playerViewModel.isPlaying, color: Color.shelfAmber)
            VStack(alignment: .leading, spacing: 2) {
                if let chapter, !chapter.isEmpty {
                    Typo.fine(Text(verbatim: chapter), weight: .medium)
                        .foregroundStyle(Color.shelfCream)
                        .lineLimit(1)
                }
                Typo.fine(text.isEmpty ? (playerViewModel.isPlaying ? Text("Playing") : Text("Paused")) : Text(verbatim: text))
                    .foregroundStyle(Color.shelfMuted)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Critique 2026-10-05 (Book Detail, 2nd): the pinned bar's primary row when this item is the
/// loaded one. Amber button = the action it names ("Resume · Chapter 9" / "Pause · Chapter 9");
/// the quieter neutral control opens the full player. Reads the player itself so the chapter
/// name stays live without re-rendering the detail screen.
private struct PinnedLoadedRow: View {
    let mode: BookDetailView.PinnedBarMode
    let openPlayer: () -> Void
    @Environment(PlayerViewModel.self) private var playerViewModel

    var body: some View {
        // Batch 434: a compact capsule ("Pause"/"Resume" only; the chapter and time left moved
        // into `NowPlayingReadout` beside it) plus a 44 pt round "open player" control.
        let label = BookDetailView.pinnedPrimaryLabel(mode: mode, progress: 0, isFinished: false)
        HStack(spacing: 8) {
            Button {
                Haptics.impact(.light)
                playerViewModel.togglePlayPause()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: mode == .nowPlaying ? "pause.fill" : "play.fill")
                    Text(label)
                }
                .shelfCompactButtonStyle()
            }
            .accessibilityLabel(label)
            // Batch 490 (REVIEW 2026-11-11 A1): Resume starts audio (Pause doesn't), as Driving
            // Mode's Play does.
            .accessibilityAddTraits(mode == .nowPlaying ? [] : .startsMediaSession)

            Button(action: openPlayer) {
                Image(systemName: "chevron.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.shelfCream)
                    .frame(width: 44, height: 44)
                    .background(Color.shelfSurface, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Open player")
        }
    }
}
