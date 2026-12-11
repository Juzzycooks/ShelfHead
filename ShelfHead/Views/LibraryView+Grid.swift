// `LibraryView`'s grid layout, the B-side button and the shared empty state.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI
import UIKit

extension LibraryView {
    // MARK: - Pagination footer (LS-5)
    //
    // Library browse plan §5 (2026-10-05): the next-page spinner footer is gone. The grid
    // and list now render every slot of the result set, with placeholder tiles for pages
    // not loaded yet, so there is no "end of what's loaded" for a footer to sit at.

    // MARK: - Library Grid

    @ViewBuilder
    func libraryGridView(_ window: LibraryPageWindow) -> some View {
        if window.total == 0 && !libraryViewModel.isLoadingItems && !libraryViewModel.isLoadingSmartFilter {
            libraryEmptyState
        } else {
            libraryGrid(window)
        }
    }

    /// Design review (14 Aug 2026), item 3: whether there's actually anything for
    /// `shuffleBSide()` to pick from — checked against the FULL library (`items`), not
    /// `displayedItems`, since B-side is a "surprise me from what I own" feature and
    /// should stay offered even while the current view is filtered down to nothing.
    private var hasUnstartedBooks: Bool {
        libraryViewModel.items.contains { libraryViewModel.progressFor(itemId: $0.id) == nil }
    }

    /// Design review (14 Aug 2026), item 3: B-side used to be a bare `shuffle` glyph in
    /// the nav bar — most people would read that as "shuffle the list order," not "play
    /// a random unstarted book," so the app's best small-personality feature was
    /// effectively invisible. Given a real, labelled home instead: this button (shown in
    /// the empty state below, and as a row in Home's browse zone).
    @ViewBuilder
    private var bSideButton: some View {
        if hasUnstartedBooks {
            // Critique 2026-10-06 (harden): say visibly that it replaces the loaded book.
            let playsInstead = PlayerViewModel.playsInsteadSubtitle(loadedTitle: playerViewModel.displayedBook?.title)
            VStack(spacing: 6) {
                Button {
                    shuffleBSide()
                } label: {
                    HStack(spacing: Space.s) {
                        if isShufflingBSide {
                            ProgressView().tint(Color.shelfAmberText)
                        } else {
                            Image(systemName: "shuffle")
                        }
                        Text("Flip to a B-side")
                    }
                    .font(.subheadline.weight(.semibold))
                    // G5 (REVIEW_2026-09-04_UI.md): this only renders inside the empty state,
                    // stacked under "Clear Filter" / "Clear Smart Filter" — and both were
                    // filled accent pills of identical weight, so the screen offered two
                    // primary actions and no hierarchy. The filter action is what the person
                    // came here for; B-side is the optional detour, so it takes the tinted
                    // secondary treatment (same recipe as Book Detail's download pill, F9).
                    .foregroundStyle(Color.shelfAmberText)
                    // Batch 218 (R9): this was the "stray 20" the review flagged
                    // alongside this file's six 16pt margins — same numeric value as
                    // `Space.pageH` by coincidence, now actually named as it.
                    .padding(.horizontal, Space.pageH)
                    .padding(.vertical, 10)
                    .background(Color.shelfAmber.opacity(0.12), in: Capsule())
                }
                .disabled(isShufflingBSide)
                .accessibilityLabel("Flip to a B-side")
                .accessibilityHint(HomeBSideCard.accessibilityHint(playsInstead: playsInstead))
                if let playsInstead {
                    Typo.supporting(Text(playsInstead))
                        .foregroundStyle(Color.shelfMuted)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)   // Polish pass (J3-9)
                        .accessibilityHidden(true)   // already in the button's hint
                }
            }
        }
    }

    /// Critique 2026-10-06 (clarify): the finished toggle's wording, shared by the list swipe
    /// and the grid's long-press menu, matching Book Detail's "Mark as (Not) Finished".
    static func finishedToggleTitle(finished: Bool) -> String {
        finished
            ? String(localized: "Mark as Not Finished", comment: "Menu/swipe action on a book that is currently finished")
            : String(localized: "Mark as Finished", comment: "Menu/swipe action on a book that is not finished")
    }

    /// Shared empty state for grid + list.
    @ViewBuilder
    var libraryEmptyState: some View {
        VStack(spacing: 16) {
            if let smartFilter = libraryViewModel.smartFilter {
                if libraryViewModel.smartFilterFailed {
                    // Critique 2026-10-05 (Library): a failed bulk fetch is not "no books
                    // match". Nothing was cached, so Retry re-fetches.
                    EmptyStateView(
                        icon: "wifi.exclamationmark",
                        title: LocalizedStringResource("Couldn\u{2019}t load"),
                        subtitle: LocalizedStringResource("Couldn\u{2019}t reach your server to check \u{201C}\(smartFilter.label)\u{201D}."),
                        actionTitle: LocalizedStringResource("Retry"),
                        action: { Task { await libraryViewModel.selectSmartFilter(smartFilter) } }
                    )
                } else {
                    EmptyStateView(
                        icon: smartFilter.icon,
                        title: "Nothing here",
                        subtitle: "No books currently match \u{201C}\(smartFilter.label)\u{201D}.",
                        actionTitle: "Clear Smart Filter",
                        action: { Task { await libraryViewModel.selectSmartFilter(nil) } }
                    )
                }
            } else if libraryViewModel.itemsSource == .failed && !libraryViewModel.downloadedOnly {
                // Critique 2026-10-05 (Library, 2nd): a failed first load with nothing to show
                // used to read "No books here · This library doesn't have any books yet".
                // Same honest state as Home: offline vs. server unreachable, Retry, and the
                // downloads way out when there are any.
                let offline = reachability.status == .offline
                let hasDownloads = !downloadManager.downloadedItems.isEmpty
                EmptyStateView(
                    icon: offline ? "wifi.slash" : "exclamationmark.icloud",
                    title: offline ? "You\u{2019}re offline" : "Can\u{2019}t reach your server",
                    subtitle: hasDownloads ? "Your downloads still play." : "Check your connection and try again.",
                    actionTitle: "Retry",
                    action: { Haptics.selection(); Task { await libraryViewModel.refresh() } }
                )
                if hasDownloads {
                    Button {
                        Haptics.selection()
                        libraryViewModel.showDownloads()
                    } label: {
                        Text("Show Downloads")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.shelfAmberText)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                // Effective filters, so the copy doesn't blame a progress filter that
                // Recently Played ignores.
                let effective = LibraryLocalQuery.effectiveFilters(
                    smartFilter: nil, progressFilter: libraryViewModel.progressFilter,
                    downloadedOnly: libraryViewModel.downloadedOnly, sort: libraryViewModel.sortOption,
                    attribute: libraryViewModel.attributeFilter
                )
                let filtering = !effective.isEmpty
                // Critique 2026-10-05 (Library): "No downloads yet" only when there are no
                // downloads at all; a progress filter that hides every download is
                // "Nothing matches", with the filter as the way out.
                let noDownloadsAtAll = effective.downloadedOnly && effective.progress == nil
                EmptyStateView(
                    icon: libraryViewModel.downloadedOnly ? "arrow.down.circle" : "books.vertical",
                    title: noDownloadsAtAll ? "No downloads yet"
                                            : (filtering ? "Nothing matches"
                                                         : (libraryViewModel.isPodcastLibrary ? "No shows here" : "No books here")),
                    subtitle: noDownloadsAtAll
                        ? "Books you download appear here for offline listening."
                        : (filtering ? "No books match the current filter."
                                     : (libraryViewModel.isPodcastLibrary ? "This library doesn\u{2019}t have any shows yet."
                                                                          : "This library doesn\u{2019}t have any books yet.")),
                    actionTitle: filtering ? "Clear Filter" : nil,
                    action: filtering ? {
                        libraryViewModel.downloadedOnly = false
                        libraryViewModel.progressFilter = .all
                        libraryViewModel.attributeFilter = nil   // Batch 499 (F3)
                        Task { await libraryViewModel.applySortFilter() }
                    } : nil
                )
            }
            // G5: someone who filtered to "Downloaded" is looking for their offline books;
            // "play a random *unstarted* book" (which also needs the server) is the
            // opposite of that. Every other empty state keeps the offer.
            if !libraryViewModel.downloadedOnly && !libraryViewModel.isPodcastLibrary {
                bSideButton
            }
        }
        .padding(.top, 60)
        .padding(.horizontal, Space.pageH)
    }

    private func libraryGrid(_ window: LibraryPageWindow) -> some View {
        let compact = UIDevice.current.userInterfaceIdiom == .phone && libraryGridDensity == "compact"
        let canFetch = libraryViewModel.canFetchPages
        return VStack(spacing: 0) {
            LazyVGrid(columns: columns, spacing: 20) {
                // Library browse plan §6.2 (2026-10-05): iterate every slot of the result
                // set, keyed by slot index (not item id), so a placeholder and the tile that
                // replaces it share an identity and nothing shifts when a page lands. A
                // `LazyVGrid` only builds the visible rows.
                ForEach(0..<window.total, id: \.self) { index in
                    gridSlot(window.slot(at: index), index: index, compact: compact, canFetch: canFetch)
                }
            }
            // The scroll targets for `scrollPosition(id:)` (iOS 17.0, plan §6.3).
            .scrollTargetLayout()
        }
        // Batch 218 (R9): the review flagged this as a "grid-critical" margin —
        // `columns` is `GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 16)`,
        // so widening the margin from 16 to 20 changes the adaptive-column solve.
        // Worked the arithmetic by hand for the SE-through-Pro-Max range before
        // changing it: column count is `floor((width - 2×margin + spacing) /
        // (minimum + spacing))`. At 375/390/393/414/428/430pt, that resolves to 2
        // columns at BOTH margin 16 and margin 20 — the extra 4pt never pushes any
        // of those widths across a column boundary (the jump to 3 columns needs
        // ≥482pt of available width even at margin 16, well past this range). Safe
        // to migrate this site along with the rest of the file. Applied to the
        // outer `VStack` (LS-5) rather than the `LazyVGrid` directly, which passes
        // the same available width down to the grid, so this solve is unchanged.
        .padding(.horizontal, Space.pageH)
        .padding(.vertical, 12)
        .padding(.bottom, 16 + bottomInset)
    }

    /// iPhone Duo (§3): a book's link. In the inner display's split view (`detailSelection`
    /// set) it puts the book in the detail column; otherwise it is the same
    /// `NavigationLink` to Book Detail as before.
    @ViewBuilder
    func bookLink<Label: View>(_ item: LibraryItem, @ViewBuilder label: () -> Label) -> some View {
        if let detailSelection {
            Button { detailSelection.wrappedValue = item } label: { label() }
                .accessibilityAddTraits(isInDetail(item) ? .isSelected : [])
        } else {
            NavigationLink(destination: BookDetailView(item: item)) { label() }
        }
    }

    /// iPhone Duo (§3): whether this book is the one in the split view's detail column.
    func isInDetail(_ item: LibraryItem) -> Bool {
        detailSelection?.wrappedValue?.id == item.id
    }

    func isInDetail(_ slot: LibraryPageWindow.Slot) -> Bool {
        if case .item(let item) = slot { return isInDetail(item) }
        return false
    }

    /// One grid slot: a book tile (a link, or a selection toggle in select mode) or a
    /// placeholder tile for a page not loaded yet (plan §5).
    @ViewBuilder
    private func gridSlot(_ slot: LibraryPageWindow.Slot, index: Int, compact: Bool, canFetch: Bool) -> some View {
        switch slot {
        case .item(let item):
            let mp = libraryViewModel.progressFor(itemId: item.id)
            // Item 10 (REVIEW-2026-09-09.md): the two download reads used to sit
            // right here, in this grid's own body. `DownloadManager.progress(for:)`
            // and `isDownloading(itemId:)` both read `activeDownloads`, which is
            // rewritten on every progress callback of every transfer — so one
            // download in flight re-ran this whole `LazyVGrid` body (every visible
            // tile's `progressFor` lookups, `shelfCoverURL`, the lot) at the
            // download delegate's callback rate. `LibraryGridTile` reads the
            // manager itself, the way `LibraryListRow` further down this file
            // already does, so a progress callback invalidates the tiles and
            // nothing above them. Same `CassetteTile`, same arguments.
            // Critique 2026-10-05 (Library): the progress was zeroed for a finished
            // book and no finished state was passed, so a finished book looked
            // identical to one never started. `isFinished` is the real state.
            let tile = LibraryGridTile(
                item: item,
                progress: item.shownProgress(mp),  // Batch 497 (L12)
                isFinished: mp?.isFinished ?? item.isFinished,
                isNowPlaying: playerViewModel.currentBook?.id == item.id,
                isPlaying: playerViewModel.isPlaying,
                compact: compact,
                selectionState: isSelecting ? (selection.contains(item.id) ? .selected : .unselected) : nil
            )
            if isSelecting {
                // Library browse plan §3.2: SwiftUI has no grid selection, so the grid builds
                // its own, as Photos does — each tile toggles instead of navigating.
                // `CassetteTile` carries the selected trait and the select/deselect hint.
                Button {
                    toggleSelection(item)
                } label: {
                    tile
                }
                .buttonStyle(.plain)
            } else {
                bookLink(item) {
                    tile
                        // iPhone Duo (§3): the open book's quiet "you are here" mark — the
                        // list row's `shelfSurface` fill, as a plate behind the tile. Not the
                        // amber 2 pt cover ring, which is bulk-select's "chosen" mark.
                        .background {
                            if isInDetail(item) {
                                RoundedRectangle(cornerRadius: Radius.chip + 6)
                                    .fill(Color.shelfSurface)
                                    .padding(-6)
                            }
                        }
                }
                .buttonStyle(.plain)
                .bookContextMenu(item)
            }
        case .placeholder(_, let state):
            LibraryPlaceholderTile(index: index, state: state, offline: !canFetch, compact: compact) {
                libraryViewModel.retryPage(containing: index)
            }
            .onAppear { placeholderAppeared(index, span: gridColumnCount * 6) }
        }
    }
}
