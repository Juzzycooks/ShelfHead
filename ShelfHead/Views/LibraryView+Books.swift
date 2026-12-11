// `LibraryView`'s Books content: the skeleton/grid/list switch, slot loading and the
// position scrubber.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI
import UIKit

extension LibraryView {
    // AN-3 (docs/design-review.md, Round 3): computed once so `booksContent`'s branch
    // condition and the `.shelfAnimation(value:)` key below can't drift apart.
    var showsBooksSkeleton: Bool {
        (libraryViewModel.isLoadingItems && libraryViewModel.items.isEmpty)
            || (libraryViewModel.isLoadingSmartFilter && libraryViewModel.smartFilterItems.isEmpty)
    }

    @ViewBuilder
    var booksContent: some View {
        // AN-3: the animation is scoped to this inner `Group` (not the `browseMode`
        // switch `Group` at the call site) so a skeleton → content swap doesn't also
        // animate an unrelated `browseMode` change landing in the same transaction.
        Group {
        if showsBooksSkeleton {
            // Skeleton grid instead of a centered spinner — same shape as
            // `libraryGridView`'s real tiles, so the layout doesn't jump once
            // content arrives.
            ScrollView { SkeletonGrid() }
                .scrollDisabled(true)
                .transition(.opacity)
        } else if !searchText.isEmpty && searchScope == .ask {
            ScrollView {
                Color.clear.frame(height: 0).id(Self.topAnchorID)
                askResultsView
            }
                .scrollsToTop(signal: scrollToTopSignal, firstID: Self.topAnchorID)
                .transition(.opacity)
        } else if !searchText.isEmpty {
            ScrollView {
                Color.clear.frame(height: 0).id(Self.topAnchorID)
                searchResultsView
            }
                .scrollsToTop(signal: scrollToTopSignal, firstID: Self.topAnchorID)
                // Batch 218 (R10.10): this called `refresh()` — the whole-library
                // reload — even while search results were on screen, so pulling
                // to refresh a search did nothing to the search itself. Re-runs
                // the active query instead; `refresh()` is only appropriate when
                // there's no search in progress (the branches below).
                .refreshable { await Task { await libraryViewModel.search() }.value }
                // AN-3: fades in alongside the other arms below so a skeleton →
                // empty-state (or any other arm) swap isn't a hard cut either.
                .transition(.opacity)
        } else if libraryLayout == "list" {
            libraryListView   // a List (so rows get swipe actions), with its own refresh
                .transition(.opacity)
        } else {
            // Tab-shell reconciliation (26 August 2026): wrapped in `ScrollViewReader`
            // so `scrollToTopSignal` (see that property's doc comment) can scroll this
            // grid back to the top on tab reselect, mirroring `HomeView`'s identical
            // wiring.
            let window = booksWindow
            let showsScrubber = LibraryScrubberMath.showsScrubber(count: window.total)
            ScrollViewReader { scrollProxy in
                ScrollView {
                    Color.clear.frame(height: 0).id(Self.topAnchorID)
                    libraryGridView(window)
                }
                // Library browse plan §6.3 (2026-10-05): `scrollPosition(id:)` (iOS 17.0)
                // reports the top-most slot of the `scrollTargetLayout()` grid, which drives
                // the scrubber's resting position and page loading. Jumps write through the
                // proxy (no animation for anyone, plan §3.1 "Release").
                .scrollPosition(id: gridTopSlotBinding, anchor: .top)
                // HIG Scroll views: no second indicator on the scrubber's axis.
                .scrollIndicators(showsScrubber ? .hidden : .automatic, axes: .vertical)
                .modifier(LibraryScrollPhaseTracking(tracker: scroll))
                .modifier(LibraryScrubberPlacement {
                    scrubberOverlay(window: window, columns: gridColumnCount) { index in
                        scrollProxy.scrollTo(index, anchor: .top)
                    }
                })
                // Detach so ending the pull gesture can't cancel the requests
                // mid-flight (that cancellation collapsed the grid to downloads-only).
                // Plan §5: pull to refresh is off while selecting.
                .refreshable {
                    guard !isSelecting else { return }
                    await Task { await libraryViewModel.refresh() }.value
                }
                .onChange(of: scrollToTopSignal) { _, _ in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        scrollProxy.scrollTo(Self.topAnchorID, anchor: .top)
                    }
                }
                .onChange(of: resetScrollSignal) { _, _ in
                    scrollProxy.scrollTo(Self.topAnchorID, anchor: .top)
                }
            }
            .transition(.opacity)
        }
        }
        .shelfAnimation(.easeInOut(duration: 0.25), value: showsBooksSkeleton)
        // Library browse plan §8 step 9: `BookContextMenu` shows "Select" while this is set
        // (Books scope, not searching, not already selecting).
        .environment(\.librarySelectAction, contextMenuSelectAction)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .onGeometryChange(for: Bool.self) { Self.foldSplitsVertically($0) } action: { foldSplitsGrid = $0 }
    }

    // MARK: - Slot loading and the scrubber (Library browse plan §3.1, §6.3, 2026-10-05)

    /// The grid's real column count for the current width, mirroring `columns`' adaptive
    /// solve (minimum + 16 pt spacing inside `Space.pageH` margins). Used to row-snap the
    /// scrubber and size the page-load window.
    var gridColumnCount: Int {
        if foldSplitsGrid, let even = foldEvenColumnCount { return even }  // iPhone Duo (§5)
        let compact = UIDevice.current.userInterfaceIdiom == .phone && libraryGridDensity == "compact"
        return Self.adaptiveColumnCount(width: contentWidth, minimum: compact ? 96 : 150)
    }

    /// iPhone Duo (§5): the column count to use while the fold splits the grid, or nil to
    /// keep the adaptive grid (its count is already even, or too small to change).
    var foldEvenColumnCount: Int? {
        let compact = UIDevice.current.userInterfaceIdiom == .phone && libraryGridDensity == "compact"
        return Self.evenColumnCount(adaptive: Self.adaptiveColumnCount(width: contentWidth, minimum: compact ? 96 : 150))
    }

    /// Pure: an odd adaptive count of 3 or more drops to the even count below it (fewer,
    /// wider tiles, so the gap between the middle two columns sits on the fold); otherwise nil.
    static func evenColumnCount(adaptive: Int) -> Int? {
        adaptive >= 3 && !adaptive.isMultiple(of: 2) ? adaptive - 1 : nil
    }

    /// iPhone Duo (§5): whether an active `.division` reserved region (iOS 27.1,
    /// `GeometryProxy.reservedRegions(kind:)`) runs vertically through this view: taller
    /// than wide and strictly inside its width. False before iOS 27.1 and on older SDKs.
    nonisolated static func foldSplitsVertically(_ proxy: GeometryProxy) -> Bool {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            let width = proxy.size.width
            return proxy.reservedRegions(kind: .division).contains { region in
                region.isActive && region.frame.height > region.frame.width
                    && region.frame.minX > 0 && region.frame.maxX < width
            }
        }
        #endif
        return false
    }

    /// Pure: how many `GridItem(.adaptive(minimum:, spacing: 16))` columns fit `width`
    /// after the page margins. At least 1.
    static func adaptiveColumnCount(width: CGFloat, minimum: CGFloat, spacing: CGFloat = 16,
                                    margin: CGFloat = Space.pageH) -> Int {
        let available = max(0, width - 2 * margin)
        return max(1, Int((available + spacing) / (minimum + spacing)))
    }

    /// Read side of `scrollPosition(id:)`: the tracker's top slot. Written by SwiftUI as the
    /// user scrolls. This view's body never reads the tracker, so a scroll doesn't re-run it.
    private var gridTopSlotBinding: Binding<Int?> {
        Binding(
            get: { scroll.topIndex },
            set: { newValue in
                guard let index = newValue else { return }
                topSlotChanged(index, span: gridColumnCount * 6)
            }
        )
    }

    /// A new top slot from scrolling (grid binding or list row visibility): updates the
    /// scrubber position, shows it (the iOS 17 fallback rhythm), and asks for the pages
    /// under the visible window once scrolling settles.
    func topSlotChanged(_ index: Int, span: Int) {
        guard index != scroll.topIndex else { return }
        scroll.topIndex = index
        scroll.noteActivity()
        requestPages(around: index...(index + max(1, span)))
    }

    /// Library browse plan §6.5 (2026-10-05): page fetches start once scrolling or a
    /// scrubber drag has rested for 300 ms (the dwell rule), not on every row.
    func requestPages(around range: ClosedRange<Int>) {
        // Local sets (smart filter, Downloaded, offline fallback, Recently Played) are fully
        // loaded; only a server-paged query has pages to fetch.
        guard libraryViewModel.isWindowed else { return }
        let viewModel = libraryViewModel
        scroll.scheduleFetch { viewModel.ensurePagesLoaded(around: range) }
    }

    /// The scrubber's jump: moves the scroll position at once (no animation) and loads the
    /// target page after the 300 ms dwell. Selection persists across jumps (plan §3.2).
    private func scrubberJumped(to index: Int, scrollTo: (Int) -> Void) {
        scroll.topIndex = index
        scroll.noteActivity()
        scrollTo(index)
        guard libraryViewModel.isWindowed else { return }
        let viewModel = libraryViewModel
        scroll.scheduleFetch { viewModel.jump(to: index) }
    }

    /// The trailing position scrubber, Books scope only, at 120+ books (plan §3.1).
    @ViewBuilder
    func scrubberOverlay(window: LibraryPageWindow, columns: Int,
                                 scrollTo: @escaping (Int) -> Void) -> some View {
        if LibraryScrubberMath.showsScrubber(count: window.total) {
            LibraryScrubberOverlay(
                tracker: scroll,
                count: window.total,
                columns: columns,
                alwaysVisible: voiceOverEnabled
            ) { index in
                scrubberJumped(to: index, scrollTo: scrollTo)
            }
            .padding(.top, Space.s)
            .padding(.bottom, Space.s + bottomInset)
        }
    }
}
