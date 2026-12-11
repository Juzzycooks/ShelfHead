// `LibraryView`'s top chrome: requested scope/search hand-offs, B-side shuffle, the library
// subtitle, the active filter chips and count line, and the Library Options button.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

extension LibraryView {
    func consumeRequestedBrowseMode() {
        guard let mode = libraryViewModel.requestedBrowseMode else { return }
        browseMode = mode
        libraryViewModel.requestedBrowseMode = nil
    }

    /// Batch 490 (REVIEW 2026-11-11 F14): a search link's text goes into the Titles search.
    /// Setting `searchText` runs the existing debounced server search through its `onChange`.
    func consumeRequestedSearchText() {
        guard let text = libraryViewModel.requestedSearchText else { return }
        libraryViewModel.requestedSearchText = nil
        guard !text.isEmpty else { return }
        searchScope = .titles
        searchText = text
    }

    /// "B-side" shuffle — picks a random book you haven't started at all (no
    /// progress recorded, per `progressFor(itemId:)`, not just 0% which can also mean
    /// "explicitly reset") and hands it straight to the player, like flipping a
    /// cassette over to see what's on the other side.
    func shuffleBSide() {
        let unstarted = libraryViewModel.items.filter {
            libraryViewModel.progressFor(itemId: $0.id) == nil
        }
        guard let pick = unstarted.randomElement() else {
            Haptics.warning()   // Batch 495 (V7): nothing to shuffle
            shuffleToastMessage = String(localized: "Every book in this library has already been started.", comment: "Toast when the B-side shuffle finds no unstarted book")
            return
        }
        Haptics.selection()
        isShufflingBSide = true
        Task {
            // Critique 2026-10-06 (harden): "Playing instead of … Undo" when it replaced a book.
            await playerViewModel.startPlaybackOfferingUndo(for: pick)
            isShufflingBSide = false
        }
    }

    // MARK: - Ambient download activity (Stage 3, REDESIGN_PROPOSAL_2026-08-26.md §2.1)
    //
    // Code review fix (26 August 2026): was a full-width banner row directly in the
    // scroll content. That worked when it was the only thing above the grid, but the
    // Batch 227 revert brought `browseModeSwitcher` back too (the user preferred the
    // chip row over Stage 4's title menu) — with both this banner AND that switcher
    // present, plus the offline banner when relevant, Library's top chrome grew to
    // roughly 170pt before the first cover, the opposite of Stage 3's intent. Since
    // the chip row stays (that's the part the user actually wanted back), this moved
    // the other side instead: a small toolbar badge, same information (active vs.
    // failed count) and same destination (Settings' download management), without
    // permanently claiming a full-width row. Shown regardless of `browseMode` (unlike
    // `libraryOptionsButton`, which only applies to Books) since downloads aren't
    // specific to any one browse mode.
    //
    // Item 13 (REVIEW-2026-09-09.md): the badge itself moved out to the standalone
    // `DownloadActivityBadge` view below `LibraryView`'s closing brace — see that
    // type's doc comment for why.

    // MARK: - Active library subtitle

    /// Small "which library/server am I looking at" line under the nav title — mostly
    /// useful for multi-library/multi-account setups where it's otherwise easy to lose
    /// track of scope while browsing.
    @ViewBuilder
    var librarySubtitle: some View {
        // F7 (REVIEW_2026-09-04_UI.md): gated on the same `count > 1` condition the
        // library switcher in `.toolbar` already uses. This line exists to disambiguate
        // *which* library you're browsing — with only one, it's a grey word pinned under
        // the nav bar with no affordance and nothing to disambiguate, which is what a
        // single-library account (the common case) was seeing.
        if libraryViewModel.libraries.count > 1,
           let name = libraryViewModel.selectedLibrary?.name {
            // Critique 2026-10-05 (Library): was a bare `.font(.system(size:))`.
            Typo.supporting(Text(name), weight: .medium)
                .foregroundStyle(Color.shelfMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Batch 218 (R9): propagates `Space.pageH` — this file used 16pt
                // margins throughout while Home (an adjacent tab) used 20pt, the
                // exact "visible 4pt mismatch" `Space.pageH`'s own doc comment
                // calls out. See `libraryGrid`'s comment below for the one site in
                // this file where that 4pt change needed real arithmetic first.
                .padding(.horizontal, Space.pageH)
                .padding(.top, 6)
                .accessibilityLabel("Library: \(name)")
        }
    }
}

extension LibraryView {
    // MARK: - Active filter chips (design-direction pass, 17 Aug 2026, point 4)

    /// Design-direction pass, point 4: this used to be an always-visible row of every
    /// progress-filter option plus "Downloaded" as a segmented-control-style bar — the
    /// same UI for both *choosing* a filter and *seeing* the current one, taking up a
    /// full row of screen space even when nothing was filtered (every book showing).
    /// Per the review: `libraryOptionsButton`'s `LibraryFilterSheet` (26 August 2026
    /// redesign of what used to be `libraryOptionsMenu`) is where you configure (smart
    /// filters, progress filter, downloaded-only, sort — it already has all of these),
    /// and this row's only job now is to tell you *why* you're seeing this result set, as
    /// compact removable chips — one per active filter, each with an "×" to clear it
    /// individually. Renders nothing at all when no filter is active, rather than a
    /// permanent "All" pill sitting there doing nothing.
    @ViewBuilder
    var activeFilterChips: some View {
        // Critique 2026-10-05 (Library, 2nd): chips come from the *effective* filters, so a
        // chip never claims a filter that is being overridden (smart filter outranks
        // progress + Downloaded; Recently Played ignores the progress filter).
        let effective = LibraryLocalQuery.effectiveFilters(
            smartFilter: libraryViewModel.smartFilter, progressFilter: libraryViewModel.progressFilter,
            downloadedOnly: libraryViewModel.downloadedOnly, sort: libraryViewModel.sortOption,
            attribute: libraryViewModel.attributeFilter
        )
        let hasDownloadedOnly = effective.downloadedOnly
        if !effective.isEmpty {
            // Critique 2026-10-05 (Library): the server search takes only a query (no
            // filter, no sort — `AudiobookshelfAPI.search(libraryId:query:)`), and the
            // offline fallback searches every downloaded book. So while a search is active
            // every chip below is inert; dim them and say so rather than let them claim a
            // result set they no longer shape.
            let searchActive = !searchText.isEmpty
            VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let smart = effective.smartFilter {
                            removableChip(label: smart.label, inactive: searchActive) {
                                Task { await libraryViewModel.selectSmartFilter(nil) }
                            }
                        }
                        // Batch 499 (REVIEW 2026-11-11 F3): Genre / Tag / Language chip.
                        if let attribute = effective.attribute {
                            removableChip(label: attribute.chipLabel, inactive: searchActive) {
                                Task { await libraryViewModel.setAttributeFilter(nil) }
                            }
                        }
                        if let progressChip = effective.progress {
                            removableChip(label: progressChip.label, inactive: searchActive) {
                                libraryViewModel.progressFilter = .all
                                Task { await libraryViewModel.applySortFilter() }
                            }
                        }
                        if hasDownloadedOnly {
                            removableChip(label: String(localized: "Downloaded", comment: "Removable filter chip in Library: showing only downloaded books"), inactive: searchActive) {
                                libraryViewModel.downloadedOnly = false
                            }
                        }
                    }
                }
                // 16 September 2026: Downloads has no tab of its own — transfers,
                // preferences and storage moved to Settings > Downloads
                // (`DownloadsSettingsView`). Keeping them one tap away from here,
                // rather than three taps through Settings, while the Downloaded chip
                // (this view's own browsing half of that old tab) is active.
                if hasDownloadedOnly {
                    LibraryRouteLink(.downloadsSettings(showsDownloadedBooksLink: true), bottomInset: bottomInset) {
                        Typo.supporting(Label("Manage", systemImage: "slider.horizontal.3"), weight: .medium)
                            .foregroundStyle(Color.shelfAmberText)
                    }
                }
            }
            .opacity(searchActive ? 0.45 : 1)
            // Critique 2026-10-05 (Library, 2nd): dimmed chips are non-interactive too.
            .allowsHitTesting(!searchActive)
            if searchActive {
                Typo.supporting(Text("Search ignores filters"))
                    .foregroundStyle(Color.shelfMuted)
            } else if effective.smartFilter != nil && libraryViewModel.smartFilterSnapshotIsPartial {
                // Review Medium 30 (30 October 2026): past `smartFilterItemCap` the smart
                // filter only saw part of the library, so say so instead of implying a full result.
                Typo.supporting(Text("Checked the first \(LibraryViewModel.smartFilterItemCap) books only"))
                    .foregroundStyle(Color.shelfMuted)
            }
            }
            .padding(.horizontal, Space.pageH)
            .padding(.bottom, 8)
        }
    }

    /// Critique 2026-10-05 (Library): wayfinding. A quiet "1,240 books · Title A–Z" line
    /// under the scope bar so the size of the library and the active sort are visible
    /// without opening the filter sheet. Uses the server total (not the pages loaded so
    /// far). Hidden while a search is active (search has neither a total nor a sort), while
    /// the skeleton shows, and when there is nothing to count.
    @ViewBuilder
    var booksCountLine: some View {
        let count = libraryViewModel.totalResultCount(
            downloads: libraryViewModel.showsLocalDownloads ? downloadManager.downloadedLibraryItems() : []
        )
        if searchText.isEmpty, !showsBooksSkeleton, count > 0 {
            Typo.supporting(Text(LibraryLocalQuery.countAndSortLine(
                count: count, sort: libraryViewModel.sortOption,
                descending: libraryViewModel.sortDescending,
                downloadedOnly: libraryViewModel.downloadedOnly,
                smartFilter: libraryViewModel.smartFilter,
                offlineFallback: libraryViewModel.itemsSource == .offlineFallback,
                isPodcast: libraryViewModel.isPodcastLibrary
            )))
            .monospacedDigit()
            .foregroundStyle(Color.shelfMuted)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)   // Polish pass (J3-9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.pageH)
            .padding(.bottom, 6)
            // The scope bar and filters are the controls; this is read-only context.
            .accessibilityAddTraits(.isStaticText)
        }
    }

    /// A single active-filter pill with an "×" — tapping anywhere on it clears that
    /// one filter (no separate tap target for the × vs. the label; the whole chip is
    /// the "remove" affordance, same as removable-token patterns elsewhere on iOS).
    /// Always amber-filled: unlike the old selector bar's chips (which needed to show
    /// both a selected and unselected state), every chip here represents something
    /// currently active, so it's a legitimate use of amber for "current state" — not
    /// decoration.
    private func removableChip(label: String, inactive: Bool = false, onRemove: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            onRemove()
        } label: {
            HStack(spacing: 4) {
                // U10 (REVIEW_2026-08-20_UI_SECURITY.md): was its own 12pt/.semibold/
                // .rounded spelling of `Typo.chip(weight: .semibold)`'s exact spec.
                Typo.chip(Text(label), weight: .semibold)
                Image(systemName: "xmark")
                    .font(.system(size: max(chipLabelSize - 2, 9), weight: .bold))
            }
            // P-6 (REVIEW_2026-09-14_DESIGN.md): 12pt literal → `Space.m`, no visual change.
            .padding(.horizontal, Space.m)
            .padding(.vertical, 6)
            .foregroundStyle(Color.onAccent)
            .background(Color.shelfAmber, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(inactive ? Text("\(label) filter, inactive while searching") : Text("\(label) filter"))
        .accessibilityHint(inactive ? Text(verbatim: "") : Text("Double tap to remove this filter"))
    }
}

extension LibraryView {
    // MARK: - Library Options (redesigned per user feedback, 26 August 2026)

    /// Whether anything in the filter sheet is in a non-default state — drives the
    /// filled-vs-outline icon, the one visual signal for "something's active" without
    /// opening the sheet.
    private var libraryOptionsActive: Bool {
        libraryViewModel.smartFilter != nil
            || libraryViewModel.progressFilter != .all
            || libraryViewModel.downloadedOnly
            || libraryViewModel.attributeFilter != nil   // Batch 499 (F3)
    }

    /// User feedback (26 August 2026): "the filtering is not the best, when you select
    /// the ellipsis in top right its a massive list, how can we change this to make it
    /// more intuitive and user friendly?" — the old `libraryOptionsMenu` (a single
    /// cascading `Menu`) merged Smart Filters (8 rows), Sort (5 + direction), Progress
    /// filter (4), Downloaded-only, and Display (layout + density) into one 20+-row
    /// list, all at equal visual weight regardless of how often each is actually used.
    /// Replaced with a plain button that opens `LibraryFilterSheet` — a real, spacious
    /// sheet with each concern in its own titled `Section`, segmented controls instead
    /// of stacked rows where the choice is small and closed-set (direction, progress
    /// filter, layout, density), and a "Reset All Filters" row that only appears once
    /// something's actually active. Same total functionality as before — nothing
    /// removed, only given room to breathe.
    var libraryOptionsButton: some View {
        Button {
            Haptics.selection()
            showFilterSheet = true
        } label: {
            // iPhone Duo (§2): a Label (icon-only in the nav bar) so the item has a title.
            Label {
                Text("Sort, filter, and display options")
            } icon: {
            if libraryViewModel.isLoadingSmartFilter {
                // U6 (REVIEW_2026-08-20_UI_SECURITY.md): raw `shelfAmber` as a spinner
                // tint is a foreground, not a fill — 1.87:1 in Light, under the 3:1
                // non-text floor. `shelfAmberText` (no opacity) is the safe token.
                ProgressView().monochromeToolbarItem()
            } else {
                // HIG audit 2026-09-17 L17: this glyph carries state, not just chrome —
                // the `.fill` variant plus amber IS the "a filter is active" indicator,
                // so amber stays for the active state; only the inactive state goes
                // monochrome.
                // LG-2 (docs/visual-design-review.md, Round V1): drop the circle variant
                // (double ring inside the glass toolbar button) and use a small amber dot
                // badge to carry the "active" state that the `.fill` shape used to convey.
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(libraryOptionsActive ? Color.shelfAmberText : Color.shelfCream)
                    .overlay(alignment: .topTrailing) {
                        if libraryOptionsActive {
                            Circle()
                                .fill(Color.shelfAmber)
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -3)
                                .accessibilityHidden(true)
                        }
                    }
            }
            }
        }
        // iPhone Duo (§2): the Label's icon takes the item's tint, not the glyph's own style.
        .tint(libraryOptionsActive ? Color.shelfAmberText : Color.shelfCream)
        .foregroundStyle(libraryOptionsActive ? Color.shelfAmberText : Color.shelfCream)
        .accessibilityValue(libraryOptionsActive ? Text("Active") : Text(verbatim: ""))
        .sheet(isPresented: $showFilterSheet) {
            LibraryFilterSheet()
                .environment(libraryViewModel)
        }
    }
}
