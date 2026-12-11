// Library grid tiles, list rows, the circular progress badge and the swipe-action tints.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

/// One tile in `LibraryView`'s grid.
///
/// Item 10 (REVIEW-2026-09-09.md): exists purely to own the per-item download reads. It
/// takes everything that doesn't change at download-progress frequency (the item, the
/// listening progress, the now-playing flags, the density) as plain values from the grid,
/// and reads `DownloadManager` itself for the two things that do. That's the same shape
/// `LibraryListRow` below already has, and it follows the same principle as
/// `DownloadsView`'s `ActiveDownloadRow` (which is handed one `DownloadTask` rather than
/// the whole dictionary): a progress tick should invalidate the badge that shows it, not
/// the screen around it.
///
/// `@State private var downloadManager = DownloadManager.shared` rather than an
/// `@Environment` — the singleton is view-local observable state, exactly as `LibraryView`
/// and `LibraryListRow` both hold it.
struct LibraryGridTile: View {
    let item: LibraryItem
    /// Critique 2026-10-05 (Library): optional subtitle override (the Author grid shows the
    /// series or duration instead of repeating the author on every tile). Nil = author.
    var subtitle: String? = nil
    let progress: Double
    var isFinished: Bool = false
    let isNowPlaying: Bool
    let isPlaying: Bool
    let compact: Bool
    /// Library browse plan §3.2 (2026-10-05): nil outside select mode.
    var selectionState: CassetteTile.SelectionState? = nil

    @State private var downloadManager = DownloadManager.shared

    var body: some View {
        CassetteTile(
            coverURL: shelfCoverURL(itemId: item.id),
            title: item.title,
            subtitle: subtitle ?? item.authorName,
            progress: progress,
            isFinished: isFinished,
            downloaded: downloadManager.isDownloaded(itemId: item.id),
            downloadProgress: downloadManager.isDownloading(itemId: item.id)
                ? downloadManager.progress(for: item.id) : nil,
            isNowPlaying: isNowPlaying,
            isPlaying: isPlaying,
            compact: compact,
            selectionState: selectionState
        )
    }
}

/// Critique 2026-10-05 (Library): the drill-down grids (Series detail, Author, Narrator,
/// Genre, Collection and Playlist) built bare `CassetteTile`s with no progress, download or
/// finished state, so a finished or downloaded book looked the same there as in Library.
/// This resolves that state the way Library's own grid does (server progress first, then
/// the item's own fields) and reuses `LibraryGridTile`, so the download reads stay in the
/// tile and a transfer tick doesn't re-run the surrounding grid.
struct BookGridTile: View {
    let item: LibraryItem
    var subtitle: String? = nil
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @Environment(PlayerViewModel.self) private var playerViewModel

    var body: some View {
        let mp = libraryViewModel.progressFor(itemId: item.id)
        LibraryGridTile(
            item: item,
            subtitle: subtitle,
            progress: item.shownProgress(mp),  // Batch 497 (L12)
            isFinished: mp?.isFinished ?? item.isFinished,
            isNowPlaying: playerViewModel.currentBook?.id == item.id,
            isPlaying: playerViewModel.isPlaying,
            compact: false
        )
    }
}

// MARK: - Library list row (compact, for list layout)

struct LibraryListRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: LibraryItem
    /// Deferred item (Batch 317, `CHANGES_IMPLEMENTED.md`): an optional trailing/
    /// secondary detail line rendered under the author name in `Color.shelfMuted`
    /// caption style — e.g. `DownloadsView`'s "Downloaded Books" section passes a
    /// duration string here (see `DownloadRowDetail` in `DownloadsView.swift`). Defaults
    /// to `nil` so every existing call site (`LibraryView`'s own list rows) is unchanged.
    var detail: String? = nil
    /// Library browse plan §3.2 (2026-10-05): false in select mode, where the list's edit
    /// mode owns the tap (select/deselect) and the row must not also push Book Detail.
    var navigates: Bool = true
    /// iPhone Duo (§3): when set (Library in the inner display's split view), a tap hands
    /// the book to this instead of pushing Book Detail. Nil everywhere else.
    var onOpen: ((LibraryItem) -> Void)? = nil
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @State private var downloadManager = DownloadManager.shared

    /// UI-7: this row previously had no `accessibilityElement` at all — VoiceOver split
    /// it into the cover, title, author, an unlabelled `arrow.down.circle.fill`, an
    /// unlabelled `checkmark.circle.fill`, and (when neither applied) a bare "45%" from
    /// `CircularProgressView`'s own inline text, with no indication which number meant
    /// what. Built into one label instead, mirroring `CassetteTile.tileA11yLabel`'s
    /// grid-view equivalent.
    ///
    /// `detail` (Batch 317 follow-up) is folded in last, after the existing
    /// finished/progress/downloaded parts, so a VoiceOver user hears it as an
    /// additional fact about the row rather than displacing anything already announced.
    private func rowA11yLabel(finished: Bool, progress: Double, downloaded: Bool) -> String {
        var parts = [item.title, item.authorName]
        if playerViewModel.currentBook?.id == item.id {
            parts.append(playerViewModel.isPlaying
                ? String(localized: "now playing", comment: "VoiceOver fragment in a book row's label: this book is playing")
                : String(localized: "paused", comment: "VoiceOver fragment in a book row's label: this book is paused"))
        }
        if finished {
            parts.append(String(localized: "finished", comment: "VoiceOver fragment in a book row's label: the book is finished"))
        } else if progress > 0 {
            parts.append(String(localized: "\(Int(progress * 100)) percent through", comment: "VoiceOver fragment in a book row's label; %lld is the listening progress percentage"))
        }
        if downloaded { parts.append(String(localized: "downloaded", comment: "VoiceOver fragment in a book row's label: the book is downloaded")) }
        if let detail, !detail.isEmpty { parts.append(detail) }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        let finished = libraryViewModel.progressFor(itemId: item.id)?.isFinished ?? item.isFinished
        let progress = item.shownProgress(libraryViewModel.progressFor(itemId: item.id))  // Batch 497 (L12)
        let downloaded = downloadManager.isDownloaded(itemId: item.id)
        Group {
            if navigates, let onOpen {
                Button { onOpen(item) } label: {
                    rowContent(finished: finished, progress: progress, downloaded: downloaded)
                }
                .buttonStyle(.plain)
            } else if navigates {
                NavigationLink(destination: BookDetailView(item: item)) {
                    rowContent(finished: finished, progress: progress, downloaded: downloaded)
                }
                .buttonStyle(.plain)
            } else {
                rowContent(finished: finished, progress: progress, downloaded: downloaded)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowA11yLabel(finished: finished, progress: progress, downloaded: downloaded))
    }

    private func rowContent(finished: Bool, progress: Double, downloaded: Bool) -> some View {
            HStack(spacing: 12) {
                CoverImageView(itemId: item.id, width: 52, height: 52)
                    .overlay {
                        if playerViewModel.currentBook?.id == item.id {
                            ZStack {
                                Color.black.opacity(0.3)
                                EqualizerBadge(animating: playerViewModel.isPlaying, color: Color.onAccent)
                                    .padding(6)
                                    .background(Color.shelfAmber, in: Circle())
                                    .scaleEffect(0.75)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: Radius.chip))
                            .allowsHitTesting(false)
                        }
                    }

                VStack(alignment: .leading, spacing: 3) {
                    // Batch 218 (R9): same unification as `SearchResultRow` above.
                    Typo.rowTitle(Text(item.title))
                        .foregroundStyle(Color.shelfCream)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)   // Polish pass (J3-9)
                    Typo.rowSubtitle(Text(item.authorName))
                        .foregroundStyle(Color.shelfMuted)
                        .lineLimit(1)
                    // Batch 317 follow-up: the optional secondary detail line (see
                    // `detail`'s own doc comment above) — same muted caption treatment
                    // as the author line, one size down, so it reads as a subordinate
                    // fact rather than competing with title/author.
                    if let detail {
                        Typo.fine(Text(detail))
                            .foregroundStyle(Color.shelfMuted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if downloaded {
                    // iOS 26/27 Liquid Glass polish pass (26 August 2026): same
                    // `.symbolEffect(.bounce, value:)` treatment as the favorite-star
                    // icons in AuthorsBrowseView/NarratorsBrowseView — see that
                    // file's doc comment for the mount-vs-value-change caveat, which
                    // applies here too (this icon only mounts once `downloaded` is
                    // true).
                    Typo.supporting(Image(systemName: "arrow.down.circle.fill"))
                        .foregroundStyle(Color.shelfMuted)
                        .shelfSymbolBounce(value: downloaded)
                }
                if finished {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.shelfAccent)
                } else if progress > 0 {
                    CircularProgressView(progress: progress)
                        .frame(width: 28, height: 28)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
    }
}

// MARK: - Circular Progress

struct CircularProgressView: View {
    let progress: Double

    var body: some View {
        ZStack {
            // CO-6 (docs/visual-design-review.md, Round V1): the track was nearly
            // invisible on the Light list background (under the 3:1 non-text floor).
            Circle()
                .stroke(Color.shelfMuted.opacity(0.35), lineWidth: 3)

            Circle()
                .trim(from: 0, to: min(progress, 1.0))
                .stroke(Color.shelfAmber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        // UI-3: this used to render the percentage as an 8pt fixed-size `Text` crammed
        // inside a 28-32pt ring — unreadable at any text size, and it couldn't be made
        // Dynamic-Type-aware without the number itself outgrowing the ring it sits in.
        // Every call site already builds its own composite VoiceOver label that
        // includes this same percentage in words ("N percent through"), so rather than
        // duplicate that as a separate `accessibilityValue` here (and risk the two
        // drifting out of sync), this view is purely decorative for accessibility —
        // hidden so it doesn't also surface as its own unlabelled element.
        .accessibilityHidden(true)
    }
}

// MARK: - Swipe action tints

/// Critique 2026-10-06 (colorize): swipe-action labels are drawn white by the system and
/// `tint(_:)` only sets the button background (Apple, `View.swipeActions(edge:allowsFullSwipe:content:)`
/// and `Button` role/tint behaviour; there's no documented API for the label colour). The
/// brand fills put white at 2.2:1 (amber E8A838) and 4.0:1 (teal 1C8E82), and the dark-mode
/// muted taupe at 3.0:1, so these are fixed darker fills of the same hues, theme-independent
/// because white needs a dark background in both appearances. Contrast with white is pinned
/// by `HardenCopyTests.testSwipeActionTintsClearAAWithWhite` for every accent.
enum LibrarySwipeTint {
    // Derived from the user's accent rather than fixed hexes (DESIGN.md: no hard-coded
    // hex in a View; the accent is user-selectable). Each is the accent family's own hue,
    // darkened just enough for the system's white swipe label to clear 4.5:1.
    static var amberHex: String { AppTheme.adjustedHexForContrast(AppTheme.accentHex, backgroundHex: "FFFFFF") }
    static var tealHex: String {
        AppTheme.adjustedHexForContrast(
            AppTheme.hueHarmonizedHex(anchorHex: AppTheme.SecondaryAnchor.accentLight, accentHex: AppTheme.accentHex),
            backgroundHex: "FFFFFF")
    }
    /// Taupe Ink (`shelfMuted`'s Light value), which already clears 4.5:1 with white.
    /// Critique 2026-10-06 (polish): read from the token rather than repeating the hex.
    static let neutralHex = Color.shelfMutedLightHex
    static var amber: Color { Color(hex: amberHex) }
    static var teal: Color { Color(hex: tealHex) }
    static var neutral: Color { Color(hex: neutralHex) }

    /// WCAG contrast of white against `hex`.
    static func whiteContrast(hex: String) -> Double {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        let l = ContrastInk.relativeLuminance(r: Double((value >> 16) & 0xFF) / 255,
                                              g: Double((value >> 8) & 0xFF) / 255,
                                              b: Double(value & 0xFF) / 255)
        return 1.05 / (l + 0.05)
    }
}
