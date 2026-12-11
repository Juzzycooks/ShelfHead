// `LibraryView`'s list layout: rows, placeholder slots and swipe actions.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

extension LibraryView {
    // MARK: - Library List (rows + swipe actions)

    @ViewBuilder
    var libraryListView: some View {
        let window = booksWindow
        if window.total == 0 && !libraryViewModel.isLoadingItems && !libraryViewModel.isLoadingSmartFilter {
            ScrollView { libraryEmptyState }
                .refreshable { await Task { await libraryViewModel.refresh() }.value }
        } else {
            let showsScrubber = LibraryScrubberMath.showsScrubber(count: window.total)
            let canFetch = libraryViewModel.canFetchPages
            // Tab-shell reconciliation (26 August 2026): same `scrollToTopSignal`
            // wiring as the grid branch above, adapted for a `List` — an invisible
            // zero-height row carries the anchor id instead of a `Color.clear`
            // spacer directly inside a `ScrollView`, since a `List`'s rows are the
            // only children `scrollProxy.scrollTo` can target here.
            ScrollViewReader { scrollProxy in
            // Library browse plan §3.2 (2026-10-05): the system multi-select. Apple docs
            // `List`: "To enable multiple selections with tap gestures, put the list into
            // edit mode". The binding stays attached outside select mode (swapping the
            // initializer would rebuild the list and lose the scroll position); with edit
            // mode inactive a tap still navigates.
            List(selection: listSelectionBinding) {
                Color.clear
                    .frame(height: 0)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .selectionDisabled(true)
                    .id(Self.topAnchorID)

                // Library browse plan §6.2 (2026-10-05): one row per slot, keyed by slot
                // index, so a placeholder and the row that replaces it share an identity.
                ForEach(0..<window.total, id: \.self) { index in
                    listSlot(window.slot(at: index), index: index, canFetch: canFetch)
                        // iPhone Duo (§3): the row whose book fills the detail column reads
                        // as selected, as a split view's list does.
                        .listRowBackground(isInDetail(window.slot(at: index)) ? Color.shelfSurface : Color.shelfBackground)
                        .listRowSeparatorTint(Color.shelfMuted.opacity(0.2))
                        // iOS 17 has no visible-row API for `List` (plan §6.3): each row's
                        // appear/disappear, reduced to the lowest visible index.
                        .onAppear { listRowVisibility(index, visible: true) }
                        .onDisappear { listRowVisibility(index, visible: false) }
                }
            }
            .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
            .onChange(of: scrollToTopSignal) { _, _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                    scrollProxy.scrollTo(Self.topAnchorID, anchor: .top)
                }
            }
            .onChange(of: resetScrollSignal) { _, _ in
                scrollProxy.scrollTo(Self.topAnchorID, anchor: .top)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollIndicators(showsScrubber ? .hidden : .automatic, axes: .vertical)
            .modifier(LibraryScrollPhaseTracking(tracker: scroll))
            // HIG Lists and tables advises no index over trailing disclosure chevrons; the
            // scrubber is shown here only while scrolling (plan §3.1 "List layout caveat").
            .modifier(LibraryScrubberPlacement {
                scrubberOverlay(window: window, columns: 1) { index in
                    scrollProxy.scrollTo(index, anchor: .top)
                }
            })
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: bottomInset) }
            .refreshable {
                guard !isSelecting else { return }
                await Task { await libraryViewModel.refresh() }.value
            }
            }
        }
    }

    /// One list slot: a book row (navigating, or selectable in edit mode) or a placeholder row.
    @ViewBuilder
    private func listSlot(_ slot: LibraryPageWindow.Slot, index: Int, canFetch: Bool) -> some View {
        switch slot {
        case .item(let item):
            LibraryListRow(item: item, navigates: !isSelecting, onOpen: detailSelection.map { selection in
                { selection.wrappedValue = $0 } })
                .tag(item.id)
                // iPhone Duo (§3): the book open in the split view's detail column.
                .accessibilityAddTraits(isInDetail(item) ? .isSelected : [])
                // UX-1 (docs/design-review.md, Round 3): list rows had no way to
                // start playback without opening Book Detail — a leading swipe
                // now offers the same Play/Resume action as `DownloadsView`'s
                // list, and the long-press menu matches the grid's. (The system
                // suspends swipe actions in edit mode.)
                // Batch 490 (REVIEW 2026-11-11 L4): no full swipe — a long swipe used to
                // replace the loaded book with no chance to stop; now it takes a tap, and
                // `quickPlayOrPause` offers "Jump back" when it replaces one.
                // Batch 492 (REVIEW 2026-11-11 L2): Play and Mark as Finished are episode-level, so
                // a show row has no swipe actions (the same rule as `bookContextMenu`).
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    if BookContextMenu.offersBookActions(isPodcast: item.isPodcast) {
                        leadingPlayAction(for: item)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if BookContextMenu.offersBookActions(isPodcast: item.isPodcast) {
                        swipeActions(for: item)
                    }
                }
                .bookContextMenu(item)
        case .placeholder(_, let state):
            LibraryPlaceholderRow(index: index, state: state, offline: !canFetch) {
                libraryViewModel.retryPage(containing: index)
            }
            // Plan §3.2: unloaded slots can't be selected (`selectionDisabled`, iOS 17.0).
            .selectionDisabled(true)
            .onAppear { placeholderAppeared(index, span: 14) }
        }
    }

    /// An unloaded slot came on screen: load the pages from the top visible slot down to it.
    /// Far from the tracked top (a stale top after a layout change) it loads around itself.
    func placeholderAppeared(_ index: Int, span: Int) {
        let top = scroll.topIndex
        if top <= index && index - top <= span * 2 {
            requestPages(around: top...max(index, top + span))
        } else {
            requestPages(around: index...(index + span))
        }
    }

    /// List row visibility bookkeeping → top slot (plan §6.3, iOS 17 path).
    private func listRowVisibility(_ index: Int, visible: Bool) {
        if visible { scroll.visibleRows.insert(index) } else { scroll.visibleRows.remove(index) }
        guard let top = scroll.visibleRows.min() else { return }
        topSlotChanged(top, span: max(14, scroll.visibleRows.count))
    }

    /// `List(selection:)`'s binding: writes go through the side table so every selected
    /// id keeps its `LibraryItem` (plan §6.4).
    private var listSelectionBinding: Binding<Set<String>> {
        Binding(
            get: { selection },
            set: { newValue in
                guard isSelecting else { return }
                let added = newValue.subtracting(selection)
                if !added.isEmpty {
                    for item in booksWindow.loadedInOrder where added.contains(item.id) {
                        selectedItemsById[item.id] = item
                    }
                }
                let kept = newValue.filter { selectedItemsById[$0] != nil }
                for id in selection.subtracting(kept) { selectedItemsById[id] = nil }
                selection = kept
            }
        )
    }

    /// Leading swipe action: quick Play/Resume/Pause — UX-1 (docs/design-review.md,
    /// Round 3). Mirrors `DownloadsView`'s Play/Resume swipe via the shared
    /// `PlayerViewModel` helper, computing `finished`/`progress` the same way
    /// `swipeActions(for:)` below and `LibraryListRow` already do (server progress
    /// first, falling back to the item's own fields).
    @ViewBuilder
    private func leadingPlayAction(for item: LibraryItem) -> some View {
        let finished = libraryViewModel.progressFor(itemId: item.id)?.isFinished ?? item.isFinished
        // Batch 497 (L12): listening progress only; reading never makes this say Resume.
        let progress = libraryViewModel.progressFor(itemId: item.id)?.progress ?? item.progressPercent
        Button {
            playerViewModel.quickPlayOrPause(item)
        } label: {
            Label(
                playerViewModel.quickPlayActionLabel(for: item, finished: finished, progressPercent: progress),
                systemImage: playerViewModel.quickPlayActionSystemImage(for: item)
            )
        }
        // Critique 2026-10-06 (colorize): fixed darker tint so the system's white label
        // clears AA; see `LibrarySwipeTint`.
        .tint(LibrarySwipeTint.amber)
        .accessibilityLabel(playerViewModel.quickPlayActionLabel(for: item, finished: finished, progressPercent: progress))
    }

    /// Shared swipe actions (also usable from the grid's context menu).
    @ViewBuilder
    private func swipeActions(for item: LibraryItem) -> some View {
        let finished = libraryViewModel.progressFor(itemId: item.id)?.isFinished ?? item.isFinished
        Button {
            // Critique 2026-10-06 (harden): the swipe now gets the same Undo toast as every
            // other single-book Mark Finished (`LibraryViewModel.progressUndoMessage`).
            Task { finished ? await libraryViewModel.markUnfinished(item: item)
                            : await libraryViewModel.markFinished(item: item) }
        } label: {
            // Critique 2026-10-06 (clarify): the same verbs as Book Detail's menu ("Unfinish"
            // was the odd one out). DEVICE CHECK: the longer swipe label's fit.
            Label(LibraryView.finishedToggleTitle(finished: finished),
                  systemImage: finished ? "circle" : "checkmark.circle.fill")
        }
        .tint(LibrarySwipeTint.teal)

        if downloadManager.isDownloaded(itemId: item.id) {
            // L1 (REVIEW_2026-08-20_UI_SECURITY.md): confirm before deleting, matching
            // `BookDetailView`/`DownloadsView`'s existing confirmations for the same
            // action — see `removalCandidate` and the `.confirmationDialog` in `body`.
            Button(role: .destructive) {
                removalCandidate = item
            } label: { Label("Remove", systemImage: "trash") }
        } else {
            Button {
                Haptics.selection(); downloadManager.downloadBook(item)
            } label: { Label("Download", systemImage: "arrow.down.circle") }
            .tint(LibrarySwipeTint.amber)
        }

        if playerViewModel.currentBook?.id != item.id {
            Button {
                playerViewModel.addToQueue(item)   // Batch 495 (V7): addToQueue gives the feedback
            } label: { Label("Up Next", systemImage: "text.badge.plus") }
            .tint(LibrarySwipeTint.neutral)
        }
    }
}
