import SwiftUI
import UIKit

struct LibraryView: View {
    /// Clearance for the mini-player + tab bar, measured by ContentView.
    var bottomInset: CGFloat = 0
    /// Tab-shell reconciliation (26 August 2026): bumped by `ContentView`'s
    /// `modernTabs` path when Library is re-tapped while already selected, mirroring
    /// `HomeView.scrollToTopSignal`'s exact pattern. Before this, reselecting Library
    /// on iOS 26 only reset `libraryPath` (popping any pushed navigation) but did
    /// nothing about scroll position, unlike the legacy tab shell (`legacyTabs`),
    /// where reselecting bumps `libraryReset` and fully remounts this view via
    /// `.id(...)` — a full rebuild that scrolls to the top as a side effect. Defaults
    /// to 0 so omitting it (the legacy path, and every call site before this fix) is
    /// harmless. Only wired up for the Books browse mode's own grid/list (see
    /// `topAnchorID` below) — the other five browse modes (Series/Authors/
    /// Narrators/Collections/Playlists) are each a separate view file with their own
    /// scroll container, out of scope for this pass; reselecting Library while
    /// browsing one of those still resets navigation but not scroll position.
    var scrollToTopSignal: Int = 0
    /// iPhone Duo (§3, docs/iphone-duo-readiness-2026-10-22.md): set by `ContentView`'s
    /// `librarySplitView` only at regular width (the inner display). A book tap then writes
    /// the book here for the split view's detail column instead of pushing Book Detail. Nil
    /// (compact width, and the legacy tab shell) keeps every book link a `NavigationLink`.
    var detailSelection: Binding<LibraryItem?>? = nil
    /// Critique 2026-10-05 (Library): the other five scopes now take the same signal
    /// (`ScrollsToTopOnSignal`), so the "Books only" boundary described above no longer holds.
    /// Stable anchor for the scroll-to-top above, tagged at the top of the Books
    /// grid/list content only — see `scrollToTopSignal`'s own doc comment for the
    /// explicit scope boundary.
    static let topAnchorID = "library-top"
    @Environment(LibraryViewModel.self) var libraryViewModel
    @Environment(PlayerViewModel.self) var playerViewModel
    @Environment(AuthViewModel.self) private var authViewModel
    /// For the `scrollToTopSignal` handling below — matches `HomeView`'s identical
    /// property and its `withAnimation(reduceMotion ? nil : ...)` pattern.
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// Stage 3 (REDESIGN_PROPOSAL_2026-08-26.md §2.1): lets the new ambient
    /// in-flight-downloads row below switch to the Settings tab (where download
    /// management now lives) the same way `HomeView`'s empty-state CTA already does.
    @Environment(TabRouter.self) private var tabRouter
    /// N-3 (REVIEW_2026-09-14_DESIGN.md): drives the accessibility-size fallback in
    /// `browseModeSwitcher` — a segmented control truncates badly at large Dynamic
    /// Type sizes, so this screen swaps to a `Menu` listing all six scopes instead.
    /// Same guard `LibraryFilterSheet`'s R4 fix already uses for its Smart Filter grid.
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @State var searchText = ""
    @State var browseMode: BrowseMode = .books
    /// Observed so the per-cell download badge refreshes when a download completes.
    @State var downloadManager = DownloadManager.shared
    /// Batch 218 (R10.9): was a one-time `NetworkMonitor.shared.isConnected` snapshot
    /// taken in `.onAppear` and never re-evaluated — a real connectivity change while
    /// this screen stayed mounted left the banner stale, out of sync with
    /// `ContentView`'s own `ConnectivityBanner`, which already observes this same
    /// `ReachabilityStore` live. Reading it directly here instead makes the two agree,
    /// and (being `@Observable`) re-renders this view whenever the status changes.
    @State var reachability = ReachabilityStore.shared
    private var isOffline: Bool { reachability.status != .ok }
    /// "grid" (cassette tiles) or "list" (rows with swipe actions).
    @AppStorage(SettingsKeys.libraryLayout) var libraryLayout = "grid"
    /// Stage 4 (REDESIGN_PROPOSAL_2026-08-26.md §4.1c): "comfortable" (default) or
    /// "compact" — see `columns` below for where this actually takes effect, and its
    /// own doc comment for the iPhone-only guard.
    @AppStorage(SettingsKeys.libraryGridDensity) var libraryGridDensity = "comfortable"
    /// User feedback (26 August 2026): the old `libraryOptionsMenu` crammed Smart
    /// Filters (8 options), Sort (5 + direction), Progress filter (4), Downloaded
    /// -only, and Display (layout + density) into one cascading `Menu` — 20+ rows
    /// deep, called out directly as a "massive list." Replaced with a dedicated
    /// `LibraryFilterSheet` (below) presented from this flag instead of a `Menu`.
    @State var showFilterSheet = false
    @State private var showUploadSheet = false
    @State var showAllGroup: SearchShowAll?   // Batch 493 (L1): a search group's full list
    // Code review fix (26 August 2026): doc comment said "Non-nil" — leftover from
    // when this was presumably an optional. It's a `Bool`; true while a "B-side"
    // shuffle pick is being handed to the player.
    @State var isShufflingBSide = false
    @State var shuffleToastMessage: String?
    /// The in-flight debounce for the server book-search — cancelled and replaced on
    /// every keystroke so rapid typing doesn't leave a pile of sleeping tasks (each
    /// individually harmless thanks to `search()`'s own generation guard, but avoidable).
    @State var searchTask: Task<Void, Never>?
    /// Batch 490 (REVIEW 2026-11-11 L7): this account's last few submitted Titles searches,
    /// offered as search suggestions while the field is empty (`RecentLibrarySearches`).
    @State var recentSearches: [String] = []
    /// Batch 445: Library search has two scopes in Books: the server search ("Titles") and "Ask", which
    /// answers a sentence like "a short unplayed mystery" from the whole library on device.
    @State var searchScope: LibrarySearchScope = .titles
    @State var moodSearch = MoodSearchViewModel()
    /// L1 (REVIEW_2026-08-20_UI_SECURITY.md): the swipe-to-remove "Remove" action used
    /// to call `downloadManager.removeDownload(itemId:)` immediately — a partial swipe
    /// is one of the easiest gestures to trigger by accident, and this was the one of
    /// three "remove a download" entry points with no confirmation (`BookDetailView`
    /// and `DownloadsView` both already confirm). Mirrors `DownloadsView`'s own
    /// item-presenting `.confirmationDialog` pattern, since (like that file) this is a
    /// list of items rather than one fixed book in scope.
    @State var removalCandidate: LibraryItem?
    // These three rows sit in horizontal scroll views, so letting their text grow with
    // Dynamic Type just takes more scroll width rather than clipping/overlapping —
    // unlike CircularProgressView's tiny fixed-diameter badge text, which stays fixed
    // on purpose. Previously fixed `.font(.system(size:))` left them not scaling at all.
    @ScaledMetric var modeIconSize: CGFloat = 13
    // U10 (REVIEW_2026-08-20_UI_SECURITY.md): `modeLabelSize`'s old 14pt/.semibold/
    // .rounded spec was byte-identical to `Typo.rowTitle` — removed in favor of that
    // token at its one call site below. `chipLabelSize` stays: it's still used for the
    // "×" glyph's own size in `removableChip`, only the label text migrated.
    @ScaledMetric var chipLabelSize: CGFloat = 12
    /// Library browse plan §3.1 (2026-10-05): the scrubber stays visible and in focus order
    /// under VoiceOver (a focusable element that fades out is a trap).
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverEnabled

    // MARK: Select mode state (Library browse plan §3.2, 2026-10-05)

    @State var isSelecting = false
    /// Selected book ids. A `Set` of ids, so a selection survives a scrubber jump and page
    /// eviction (plan §3.2 "Scrubber", §6.4).
    @State var selection: Set<String> = []
    /// Side table filled at selection time, so an action can still reach a selected book
    /// whose page was evicted (plan §6.4).
    @State var selectedItemsById: [String: LibraryItem] = [:]
    @State var showMarkFinishedConfirm = false
    @State var pendingDownloadPlan: BulkDownloadPlan?
    /// Batch 496 (REVIEW 2026-11-11 D5): the downloaded part of the selection, awaiting confirmation.
    @State var pendingRemovalPlan: BulkRemovalPlan?
    /// Batch 496 (D5): "Removed 3 downloads, freeing 1.2 GB".
    @State var bulkInfoMessage: String?
    @State var isMarkingFinished = false
    @State var markingCount = 0
    /// Refusals and failures from a bulk action (plan §3.2): one message, error style.
    @State var bulkErrorMessage: String?
    /// "Marked 12 finished" with Undo (plan §3.2 "Undo"), and the snapshots it restores.
    @State var finishUndoMessage: String?
    @State var finishUndoSnapshots: [LibraryProgressSnapshot] = []

    // MARK: Scroll state (Library browse plan §3.1, §6.3, 2026-10-05)

    /// Top visible slot and "is scrolling", held in a small observable object so only the
    /// scrubber overlay re-renders as the top row changes, not this whole body.
    @State var scroll = LibraryScrollTracker()
    /// Width of the Books content, for the adaptive grid's real column count (row snapping).
    @State var contentWidth: CGFloat = 0
    /// iPhone Duo (§5): an active `.division` reserved region (the fold, iOS 27.1) runs
    /// top to bottom through the Books content. See `foldSplitsVertically(_:)`.
    @State var foldSplitsGrid = false
    /// Bumped on a sort, filter or library change: the Books grid/list returns to the top
    /// without animation (plan §5 "Sort, filter or library change").
    @State var resetScrollSignal = 0

    /// The local download set the Books composition needs, or nothing when it doesn't.
    private var downloadsForDisplay: [LibraryItem] {
        libraryViewModel.showsLocalDownloads ? downloadManager.downloadedLibraryItems() : []
    }

    /// Library browse plan §6.2 (2026-10-05): the one window the Books grid and list render,
    /// whether server-paged or a local set (smart filter, Downloaded, offline fallback,
    /// Recently Played) wrapped as a fully loaded window.
    var booksWindow: LibraryPageWindow {
        libraryViewModel.displayWindow(downloads: downloadsForDisplay)
    }

    // Adaptive so iPad / landscape fill with more columns instead of two huge covers.
    //
    // Stage 4 (REDESIGN_PROPOSAL_2026-08-26.md §4.1c): Compact is deliberately
    // iPhone-only (`UIDevice.current.userInterfaceIdiom == .phone`), not a
    // horizontal-size-class check — iPad is `.regular` in some multitasking
    // layouts too, and the proposal's own arithmetic explicitly calls out that iPad
    // needs its own density curve rather than inheriting whatever an iPhone option
    // computes to. At `minimum: 96`, the narrowest supported iPhone (SE, 375pt,
    // `Space.pageH` margins + 16pt inter-column spacing) solves to 3 columns with a
    // 12pt clearance margin — `100` (the number in the proposal's own worked
    // arithmetic) would have cleared by only 3pt, close enough that a future 2pt
    // change to `Space.pageH` or this spacing could silently drop the SE back to 2
    // columns; `96` buys real headroom for the identical visual result.
    var columns: [GridItem] {
        // iPhone Duo (§5): Apple's iPhone Duo guidance, "If your layout is a grid, use an
        // even number of columns so your content divides cleanly at the fold". With the
        // fold across the grid and an odd adaptive count, drop to the even count below it.
        if foldSplitsGrid, let even = foldEvenColumnCount {
            let compact = UIDevice.current.userInterfaceIdiom == .phone && libraryGridDensity == "compact"
            return Array(repeating: GridItem(.flexible(minimum: compact ? 96 : 150), spacing: 16), count: even)
        }
        if UIDevice.current.userInterfaceIdiom == .phone && libraryGridDensity == "compact" {
            return [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 16)]
        }
        return [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 16)]
    }

    /// Only the modes this library actually has. A mode is shown while its data is still
    /// loading (unknown) and hidden once it's confirmed empty, so chips don't flicker out.
    /// Batch 511: the order comes from `scopeOrder(isPodcastLibrary:)` (pinned by
    /// `LibraryScopeControlTests`), so the chip row, the accessibility-size menu and this list agree.
    var availableModes: [BrowseMode] {
        Self.scopeOrder(isPodcastLibrary: libraryViewModel.isPodcastLibrary)
            .filter { isScopeAvailable($0) }
    }

    /// Whether one scope has (or may still have) something in it. Books always does.
    private func isScopeAvailable(_ mode: BrowseMode) -> Bool {
        // UI-11 (REVIEW_2026-08-12.md): `seriesLoaded`/`collectionsLoaded`/
        // `playlistsLoaded` are deliberately still set `true` on a genuine load
        // failure too (see `LibraryViewModel.loadSeries()` etc.) so this "hide once
        // confirmed empty" check doesn't churn retrying forever — but that means a
        // failed load looks exactly like "confirmed empty" here, and would hide the
        // tab entirely, permanently burying the new Retry state those views now show.
        // The `xLoadFailed` flags added alongside `xLoaded` keep the tab visible
        // specifically for that failure case, so it stays reachable.
        // `authors`/`narrators` are optional arrays; treat "unknown" (fd nil) as
        // available — this also already covers a `loadFilterData()` failure, since
        // `filterData` stays `nil` in that case too (unlike the three `xLoaded` flags,
        // nothing here ever flips to "confirmed empty" on failure).
        let fd = libraryViewModel.filterData
        switch mode {
        case .books:
            return true
        case .series:
            return !libraryViewModel.seriesLoaded || !libraryViewModel.seriesList.isEmpty || libraryViewModel.seriesLoadFailed
        case .authors:
            return fd == nil || !((fd?.authors ?? []).isEmpty)
        case .narrators:
            return fd == nil || !((fd?.narrators ?? []).isEmpty)
        case .collections:
            return !libraryViewModel.collectionsLoaded || !libraryViewModel.collections.isEmpty || libraryViewModel.collectionsLoadFailed
        case .playlists:
            return !libraryViewModel.playlistsLoaded || !libraryViewModel.playlists.isEmpty || libraryViewModel.playlistsLoadFailed
        }
    }

    /// Batch 511: every scope a library of this kind can offer, in the order the scope row shows
    /// them, before `availableModes` drops the confirmed-empty ones. Batch 492 (REVIEW 2026-11-11
    /// L2): a podcast library is just its list of shows; Series, Authors, Narrators, Collections
    /// and Playlists describe books.
    static func scopeOrder(isPodcastLibrary: Bool) -> [BrowseMode] {
        isPodcastLibrary ? [.books] : [.books, .series, .authors, .narrators, .collections, .playlists]
    }

    /// Batch 511: a scope control only earns its row when there's a choice to make. A podcast
    /// library (one scope) shows none, which is what `browseModeSwitcher` does today.
    static func showsScopeControl(isPodcastLibrary: Bool) -> Bool {
        scopeOrder(isPodcastLibrary: isPodcastLibrary).count > 1
    }

    /// N-3 (REVIEW_2026-09-14_DESIGN.md): pure classification of a `BrowseMode` as a
    /// "primary" scope vs. a "secondary" one. PM call: Books/Series/Authors/Narrators are the
    /// primary, high-frequency scopes; Collections/Playlists are secondary. Until Batch 511 the
    /// primary four were the segments and the other two sat in a separate "More" menu.
    /// Batch 511: one scrolling chip row holds all six now, and "primary" means "visible without
    /// scrolling at default text size on a 375 pt iPhone"; it's also why they lead `scopeOrder`.
    /// Pulled out as a static, `availableModes`-independent function — this project's convention
    /// (see `DownloadManager.shouldReclaimOrphanDirectory`) is to extract a pure
    /// decision like this one so it can be pinned with a unit test
    /// (`LibraryScopeControlTests`) rather than only exercised through the view.
    static func isPrimaryScope(_ mode: BrowseMode) -> Bool {
        switch mode {
        case .books, .series, .authors, .narrators:
            return true
        case .collections, .playlists:
            return false
        }
    }

    /// Stage 4 (REDESIGN_PROPOSAL_2026-08-26.md §4.1b): identical reasoning and
    /// implementation to `SettingsView.searchPlacement` — this screen hardcoded
    /// `.navigationBarDrawer(.always)` for the same reason that file's own comment
    /// documents (avoiding a collision with the legacy custom bottom bar), which means
    /// it never got iOS 26's collapsing floating search field either. Duplicated
    /// rather than shared: it's a two-line computed property, and sharing it would mean
    /// introducing a cross-file dependency for something this small.
    private var searchPlacement: SearchFieldPlacement {
        if #available(iOS 26.0, *) {
            return .automatic
        }
        return .navigationBarDrawer(displayMode: .always)
    }

    private var searchPrompt: String {
        switch browseMode {
        case .books where searchScope == .ask:
            return String(localized: "Try \u{201C}a short unplayed mystery\u{201D}", comment: "Library search field prompt, Ask scope")
        case .books where libraryViewModel.isPodcastLibrary:
            return String(localized: "Search shows", comment: "Library search field prompt for a podcast library")
        case .books:       return String(localized: "Search books, authors, series…", comment: "Library search field prompt, Books scope")
        case .series:      return String(localized: "Search series", comment: "Library search field prompt, Series scope")
        case .authors:     return String(localized: "Search authors", comment: "Library search field prompt, Authors scope")
        case .narrators:   return String(localized: "Search narrators", comment: "Library search field prompt, Narrators scope")
        case .collections: return String(localized: "Search collections", comment: "Library search field prompt, Collections scope")
        case .playlists:   return String(localized: "Search playlists", comment: "Library search field prompt, Playlists scope")
        }
    }

    var body: some View {
        selectModeChrome(mainContent)
    }

    private var mainContent: some View {
        // NavigationStack provided by ContentView (see HomeView note) so the
        // mini-player/tab-bar inset propagates into the grid correctly.
        return ZStack {
            // No .ignoresSafeArea() (see HomeView note) so the grid's ScrollView
            // keeps its bottom safe-area inset and clears the mini-player. The
            // full-bleed fill is the `.background(...)` on this ZStack instead.
            Color.shelfBackground

                VStack(spacing: 0) {
                    if isOffline && !libraryViewModel.downloadedOnly && libraryViewModel.itemsSource == .server {
                        // Critique 2026-10-05 (Library): the full-width amber "Offline" bar
                        // duplicated the root `ConnectivityBanner` (which already says
                        // offline vs. server unreachable and outranks the player). What's
                        // left is only the action the banner can't offer: a neutral,
                        // user-initiated "Show downloads" (amber is for live state, and an
                        // offline notice isn't an action). Deliberately a tap, not
                        // automatic — Batch 218 (R10.9) removed the automatic version.
                        Button {
                            Haptics.selection()
                            // Critique 2026-10-05 (Library, 2nd): one intent that also drops a
                            // smart filter, so no chip claims a filter that isn't applied. The
                            // row also hides once the load itself fell back to downloads.
                            libraryViewModel.showDownloads()
                        } label: {
                            Typo.supporting(HStack(spacing: 6) {
                                Image(systemName: "arrow.down.circle")
                                Text("Show downloads")
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .scaledFont(11, weight: .semibold, relativeTo: .caption)
                            }, weight: .medium)
                            .foregroundStyle(Color.shelfCream)
                            .padding(.horizontal, Space.pageH)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.shelfSurface)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Show downloads")
                        .accessibilityHint("You\u{2019}re offline. Filters the library to books on this device.")
                    }

                    librarySubtitle

                    // Reverted per user feedback (26 August 2026): Stage 4 had replaced
                    // this permanent chip row with a `ToolbarItem(.principal)` title
                    // menu (see the removed comment that used to sit where
                    // `browseModeSwitcher` is defined below). The user said the old
                    // Library tab looked nicer, so the chip row is back and the title
                    // menu is gone.
                    // LG-5 (V5): on iOS 26+ the scope picker lives in a `safeAreaBar` at the
                    // top (see `libraryScopeBar` below) so it joins the bar region.
                    if !usesScopeBar {
                        browseModeSwitcher
                    }

                    if browseMode == .books {
                        if !libraryViewModel.isPodcastLibrary { activeFilterChips }   // Batch 492 (L2): no filters for shows
                        booksCountLine
                    }

                    // Pass 3 item 3's hard bottom scroll edge (Batch 290) hung off this
                    // `Group`; reverted on user report (4 Sep 2026) — the solid band
                    // misbehaved as it regrew, and see-through is preferred.
                    Group {
                        switch browseMode {
                        case .books:
                            booksContent
                        case .series:
                            SeriesBrowseView(bottomInset: bottomInset, search: searchText, scrollToTopSignal: scrollToTopSignal, onClearSearch: { searchText = "" })
                        case .authors:
                            AuthorsBrowseView(search: searchText, scrollToTopSignal: scrollToTopSignal, onClearSearch: { searchText = "" })
                        case .narrators:
                            NarratorsBrowseView(search: searchText, scrollToTopSignal: scrollToTopSignal, onClearSearch: { searchText = "" })
                        case .collections:
                            CollectionsBrowseView(search: searchText, scrollToTopSignal: scrollToTopSignal, onClearSearch: { searchText = "" })
                        case .playlists:
                            PlaylistsBrowseView(search: searchText, scrollToTopSignal: scrollToTopSignal, onClearSearch: { searchText = "" })
                        }
                    }
                }
                // Library browse plan §3.2 (2026-10-05): the select-mode action bar sits at
                // the bottom, in Casey's reach, and insets the grid/list above it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if isSelecting && browseMode == .books {
                        LibrarySelectionBar(
                            selected: selectedItemsInOrder(booksWindow),
                            showsDownload: !libraryViewModel.downloadedOnly,
                            serverReachable: !isOffline,
                            isMarkingFinished: isMarkingFinished,
                            markingCount: markingCount,
                            onUpNext: performUpNext,
                            onDownload: performDownload,
                            onRemoveDownloads: performRemoveDownloads,
                            onMarkFinished: { showMarkFinishedConfirm = true }
                        )
                        // Anchored on the bar so the iPad/iOS 26 popover points at the
                        // button that asked, not the top of the screen (sim check, Batch 375).
                        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
                        // Plan §3.2 "Mark Finished: confirm, then undo" (HIG Action sheets: destructive
                        // choice prominent). Same wording family as Series detail.
                        .confirmationDialog(
                            Self.markFinishedConfirmTitle(count: (isSelecting ? selection.count : 0)),
                            isPresented: $showMarkFinishedConfirm,
                            titleVisibility: .visible
                        ) {
                            Button(Self.markFinishedConfirmButton(count: (isSelecting ? selection.count : 0)), role: .destructive) {
                                performMarkFinished()
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(Self.markFinishedConfirmMessage(
                                count: (isSelecting ? selection.count : 0),
                                inProgress: showMarkFinishedConfirm
                                    ? libraryViewModel.inProgressCount(of: selectedItemsInOrder(booksWindow)) : 0
                            ))
                        }
                        .systemChromeTint()
                        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
                        // Plan §3.2 "Bulk Download limits": confirm above 5 books, with the size.
                        .confirmationDialog(
                            Self.downloadConfirmTitle(count: pendingDownloadPlan?.toDownload.count ?? 0),
                            isPresented: Binding(get: { pendingDownloadPlan != nil },
                                                 set: { if !$0 { pendingDownloadPlan = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDownloadPlan
                        ) { plan in
                            Button("Download \(plan.toDownload.count)") { startDownloads(plan) }
                            Button("Cancel", role: .cancel) {}
                        } message: { plan in
                            Text(Self.downloadConfirmDetail(summary: plan.summary, count: plan.toDownload.count))
                        }
                        .systemChromeTint()
                        // Batch 496 (REVIEW 2026-11-11 D5): one confirmation naming the count and size.
                        .confirmationDialog(
                            Self.removeDownloadsConfirmTitle(count: pendingRemovalPlan?.count ?? 0),
                            isPresented: Binding(get: { pendingRemovalPlan != nil },
                                                 set: { if !$0 { pendingRemovalPlan = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingRemovalPlan
                        ) { plan in
                            Button(Self.removeDownloadsConfirmButton(count: plan.count), role: .destructive) {
                                removeDownloads(plan)
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: { plan in
                            Text(Self.removeDownloadsConfirmMessage(bytes: plan.totalBytes))
                        }
                        .systemChromeTint()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .shelfAnimation(.easeInOut(duration: 0.25), value: isSelecting)
            }
            // Black bar behind the bottom pills (user report, real device, iOS 26; Batch 307):
            // the 139pt strip under the floating tab bar + accessory — the bottom
            // safe-area inset the bare `Color` above deliberately doesn't cover — showed
            // the system `TabView`/`NavigationStack` host's opaque `systemBackground`
            // wherever the scrolled content wasn't opaque. Worst in list mode: `List` +
            // `.scrollContentBackground(.hidden)` + `.listRowBackground` paint only the
            // rows, so the whole strip was solid black there. See `HomeView`'s identical
            // fix for the measured account. This must stay on the outermost ZStack (not
            // on the `List`), and it's a `.background` rather than `.ignoresSafeArea()`
            // on the fill above so the grid keeps the bottom inset the note above is about.
            .background(Color.shelfBackground.ignoresSafeArea())
            .libraryScopeBar(enabled: usesScopeBar && Self.showsScopeControl(isPodcastLibrary: libraryViewModel.isPodcastLibrary)) { browseModeSwitcher }   // Batch 511
            // Reverted per user feedback (26 August 2026): Stage 4 had switched this
            // to `browseMode.rawValue` so the principal-toolbar title menu could show
            // the current mode as the visible nav title. With that menu gone (see
            // `browseModeSwitcher` below), the title goes back to the static "Library".
            // Library browse plan §3.2: "Select Books" / "1 Book" / "12 Books" while selecting.
            .navigationTitle(isSelecting ? Self.selectionTitle(count: selection.count) : String(localized: "Library", comment: "Navigation title of the Library tab"))
            .navigationBarTitleDisplayMode(.inline)
            // Batch 218 (R10.9): this `.onAppear` used to force `downloadedOnly =
            // true` the moment the screen appeared offline — a silent mutation of
            // the user's own filter choice that, combined with the removable
            // "Downloaded ×" chip (`activeFilterChips`), meant tapping that chip
            // while genuinely offline could empty the visible library with no
            // obvious cause. `isOffline` above is now just the informational
            // banner; it no longer changes what's actually being filtered.
            // Front-load the light browse lists so we know which modes to show.
            .task { await libraryViewModel.loadBrowseAvailability() }
            // The initial library often isn't selected yet when the view first appears
            // (so the front-load above no-ops). Re-run once a library is set, otherwise the
            // Collections/Playlists chips linger until the mode is visited.
            .onChange(of: libraryViewModel.selectedLibrary?.id) { _, id in
                if id != nil { Task { await libraryViewModel.loadBrowseAvailability() } }
            }
            // Search now shows on every mode. In Books it runs a server search; in the other
            // modes the query is passed into the browse view and filters its list by name.
            .searchable(text: $searchText,
                        placement: searchPlacement,
                        prompt: searchPrompt)
            // Batch 445 (HIG Searching: scopes narrow the search; shown while searching). Books only.
            .searchScopes($searchScope) {
                if browseMode == .books && !libraryViewModel.isPodcastLibrary {   // Batch 492 (L2): Ask reads books
                    Text("Titles").tag(LibrarySearchScope.titles)
                    Text("Ask").tag(LibrarySearchScope.ask)
                }
            }
            // Batch 490 (REVIEW 2026-11-11 L7): suggestions while the field is empty — recent
            // Titles searches (with Clear), or three example sentences in Ask (HIG Searching).
            .searchSuggestions { searchSuggestionRows }
            // Ask is a sentence, so it runs on Search (return), not per keystroke.
            .onSubmit(of: .search) {
                runAskIfNeeded()
                // Batch 490 (REVIEW 2026-11-11 L7): remember a submitted Titles search.
                if browseMode == .books, searchScope == .titles {
                    recentSearches = RecentLibrarySearches.record(searchText)
                }
            }
            .task(id: libraryViewModel.selectedLibrary?.id) {
                // Batch 490 (REVIEW 2026-11-11 L7): per account, so reload after a switch.
                recentSearches = RecentLibrarySearches.load()
            }
            .onChange(of: searchScope) { _, scope in
                searchTask?.cancel()
                moodSearch.reset()
                if scope == .ask {
                    libraryViewModel.searchQuery = ""
                    runAskIfNeeded()
                } else if browseMode == .books, !searchText.isEmpty {
                    libraryViewModel.searchQuery = searchText
                    Task { await libraryViewModel.search() }
                }
            }
            .onChange(of: libraryViewModel.selectedLibrary?.id) { _, _ in
                moodSearch.invalidateSnapshot()
                // Review Low (search after library switch, 30 October 2026): the query and
                // results were for the old library; clear the field (the view model clears
                // its results in `selectLibrary`).
                searchTask?.cancel()
                moodSearch.reset()
                if libraryViewModel.isPodcastLibrary { searchScope = .titles }   // Batch 492 (L2)
                if !searchText.isEmpty { searchText = "" }
            }
            .onChange(of: searchText) { _, newValue in
                // Plan §11: no select mode in search; starting a search leaves it.
                if !newValue.isEmpty { exitSelectMode() }
                // Batch 490 (REVIEW 2026-11-11 L7): picking an Ask example fills the field;
                // run it at once rather than waiting for a Search tap.
                if browseMode == .books, searchScope == .ask,
                   RecentLibrarySearches.askExamples.contains(newValue) {
                    runAskIfNeeded()
                    return
                }
                // Only the server book-search is debounced here; other modes filter locally.
                guard browseMode == .books, searchScope == .titles else { return }
                searchTask?.cancel()
                libraryViewModel.searchQuery = newValue
                searchTask = Task {
                    try? await Task.sleep(nanoseconds: 300_000_000) // 300ms debounce
                    guard !Task.isCancelled, libraryViewModel.searchQuery == newValue else { return }
                    await libraryViewModel.search()
                }
            }
            .onDisappear {
                searchTask?.cancel()
                // Plan §3.2: leaving the tab leaves select mode (nothing can be pushed while
                // selecting, so a disappear here is the tab going away).
                exitSelectMode()
            }
            .onChange(of: browseMode) { _, mode in
                exitSelectMode()
                // Batch 445: Ask is Books-only; other modes have no scope bar to leave it.
                if mode != .books && searchScope == .ask {
                    searchScope = .titles
                    moodSearch.reset()
                }
                // Returning to Books with an active query — run the book search now.
                if mode == .books && !searchText.isEmpty && searchScope == .titles {
                    libraryViewModel.searchQuery = searchText
                    Task { await libraryViewModel.search() }
                }
            }
            // N-6 (Batch 319) / Critique 2026-10-05 (Library): Home's Smart Filters shelf and
            // the `shelfhead://library?smartFilter=` deep link ask for Books scope via
            // `LibraryViewModel.requestedBrowseMode`. This consumer used to hang off
            // `libraryListView` only, so it never ran in grid layout or while another scope
            // (Series, Authors, ...) was showing. It lives on the always-present container
            // now. `onAppear` covers a request set before this view mounted (a fresh
            // remount on the legacy tab shell), which `onChange` alone never sees.
            .onChange(of: libraryViewModel.requestedBrowseMode) { _, _ in consumeRequestedBrowseMode() }
            .onAppear { consumeRequestedBrowseMode() }
            // Batch 490 (REVIEW 2026-11-11 F14): `shelfhead://search?q=` fills the search field.
            .onChange(of: libraryViewModel.requestedSearchText) { _, _ in consumeRequestedSearchText() }
            .onAppear { consumeRequestedSearchText() }
            // Batch 496 (REVIEW 2026-11-11 N6): the Search tab may have run its own query meanwhile.
            .onAppear { resyncSharedSearch() }
            .onChange(of: availableModes) { _, modes in
                // If the current mode turns out not to exist, fall back to Books.
                if !modes.contains(browseMode) { browseMode = .books }
            }
            // Batch 447: Upload from the Library bar, not only Settings › Account & Security.
            .sheet(isPresented: $showUploadSheet) {
                UploadSheet(onOpenLibrary: { id in
                    guard let library = libraryViewModel.libraries.first(where: { $0.id == id }) else { return }
                    Task { await libraryViewModel.selectLibrary(library) }
                })
            }
            // HIG audit 2026-09-17 L17: monochrome toolbar icons (see View.monochromeToolbarItem)
            .toolbar {
                // Batch 447: "+" adds books to the server, for accounts with the upload permission.
                // Books mode only, and out of the way while selecting or searching. Low priority so on
                // iPhone Duo it overflows before Select and the options button.
                ToolbarItem(placement: .topBarTrailing) {
                    if browseMode == .books, !isSelecting, searchText.isEmpty,
                       authViewModel.currentUser?.canUpload == true {
                        Button {
                            showUploadSheet = true
                        } label: {
                            // Batch 493: a podcast library takes episodes, not books.
                            if libraryViewModel.isPodcastLibrary {
                                Label("Upload Episodes", systemImage: "plus")
                            } else {
                                Label("Upload Books", systemImage: "plus")
                            }
                        }
                        .monochromeToolbarItem()
                        .accessibilityHint(libraryViewModel.isPodcastLibrary
                            ? Text("Sends episode audio files from this device to your server")
                            : Text("Sends audiobook or ebook files from this device to your server"))
                    }
                }
                .shelfVisibilityPriority(.low)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if browseMode == .books && isSelecting {
                        // Plan §3.2: the trailing button becomes Done. Monochrome on every
                        // version (Monochrome Chrome Rule), semibold as the bar's one primary action.
                        // iPhone Duo (§2): a symbol so the item reaches the vertical bar.
                        Button {
                            Haptics.selection()
                            exitSelectMode()
                        } label: {
                            Label("Done", systemImage: "checkmark")
                        }
                        .fontWeight(.semibold)
                        .monochromeToolbarItem()
                    } else if browseMode == .books {
                        // Plan §3.2: "Select" is text (HIG Toolbars: edit-like actions aren't
                        // well represented by symbols). Hidden while searching (§11).
                        if searchText.isEmpty && !libraryViewModel.isPodcastLibrary {
                            Button {
                                Haptics.selection()
                                enterSelectMode(with: nil)
                            } label: {
                                Label("Select", systemImage: "checkmark.circle")
                            }
                            .monochromeToolbarItem()
                            .disabled(!canEnterSelectMode)
                            .accessibilityHint("Choose several books to act on at once")
                        }
                        // Design review (14 Aug 2026), item 3: this nav bar used to have
                        // four icon-only trailing controls (grid/list, shuffle, smart
                        // filters, sort/filter) plus the library switcher and a browse-
                        // mode switcher below — seven ways to change what you're looking
                        // at. B-side (the app's best small feature) got a real labelled
                        // home instead of the bare `shuffle` glyph (see `bSideButton`),
                        // and the display toggle + both filter menus collapsed into one
                        // menu with sections — a display preference doesn't need its own
                        // permanent nav bar icon, and smart filters/sort/progress filter/
                        // downloaded-only are all answers to the same question ("what am
                        // I looking at"). Redesigned again per direct user feedback
                        // (26 August 2026) — see `libraryOptionsButton`'s own doc
                        // comment: same merged scope, now a dedicated sheet
                        // (`LibraryFilterSheet`) instead of one giant cascading menu.
                        libraryOptionsButton
                    }
                }
                .shelfVisibilityPriority(.high) // iPhone Duo (§2): Select/Done + sort & filter stay in the bar
                ToolbarItemGroup(placement: .topBarLeading) {
                    if isSelecting {
                        // Plan §11 Q3 (C): only for a local result set of 200 or fewer. The
                        // Downloads badge and library switcher hide while selecting (§3.2).
                        if libraryViewModel.canSelectAll(downloads: downloadsForDisplay) {
                            Button { toggleSelectAll() } label: {
                                Label(allLoadedSelected ? "Deselect All" : "Select All",
                                      systemImage: allLoadedSelected ? "circle" : "checkmark.circle")
                            }
                            .monochromeToolbarItem()
                        }
                    } else {
                        // 16 September 2026 (user request): Downloads' designated home in the
                        // Library nav bar now that the tab is gone — always present, with the
                        // in-flight/failed count badged on it, opening the dedicated
                        // `DownloadsView` (books); settings stay under its gear. Reads of `activeDownloads`/
                        // `failedDownloads` stay inside `DownloadActivityBadge`'s own body.
                        DownloadActivityBadge(bottomInset: bottomInset)
                        if libraryViewModel.libraries.count > 1 {
                            // Batch 505 (scan 2026-12-11 B7): one switcher for Home and Library.
                            LibrarySwitcherMenu()
                                .monochromeToolbarItem()
                        }
                    }
                }
                .shelfVisibilityPriority(.high) // iPhone Duo (§2): Downloads never overflows
            }
            // UX-4 audit (Batch 355): the library error alert moved to `MainTabView`, its one
            // owner; this tab and Home both used to present it.
            // iPhone Duo (§3): resolves `LibraryRouteLink`'s value links, so Library's pushed
            // screens stay in the split view's sidebar on the inner display. The selection is
            // passed on explicitly: the `libraryDetailSelection` that `ContentView` sets on the
            // sidebar's stack didn't reach these destinations, so their `BookLink`s fell back
            // to a `NavigationLink` that only filled the detail column once.
            .navigationDestination(for: LibraryRoute.self) {
                $0.destination(bottomInset: bottomInset)
                    .environment(\.libraryDetailSelection, detailSelection)
            }
            // Batch 507 (scan 2026-12-11 B11): Mixtapes and Want to Read moved to Home's BROWSE rows
            // (`HomeDestinationRow`); their destinations here went with them.
            .navigationDestination(item: $showAllGroup) { SearchShowAllView(group: $0, bottomInset: bottomInset) }
            .toast(message: $shuffleToastMessage, style: .info, bottomInset: bottomInset)
            // L1 (REVIEW_2026-08-20_UI_SECURITY.md): same confirmation
            // `DownloadsView`/`BookDetailView` already show before deleting a download.
            .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
            .confirmationDialog(
                RemoveDownloadConfirmation.title,
                isPresented: Binding(get: { removalCandidate != nil },
                                     set: { if !$0 { removalCandidate = nil } }),
                titleVisibility: .visible,
                presenting: removalCandidate
            ) { item in
                Button(RemoveDownloadConfirmation.button, role: .destructive) {
                    downloadManager.removeDownload(itemId: item.id)
                    Haptics.impact(.medium)
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(RemoveDownloadConfirmation.message(title: item.title))
            }
            .systemChromeTint()
            .reexpandsTabBarOnAppear()
    }

}

// MARK: - Download activity toolbar badge

/// Item 13 (REVIEW-2026-09-09.md): used to be a computed property on `LibraryView`
/// (`downloadActivityBadge`) gated by an `if !downloadManager.activeDownloads.isEmpty ||
/// !downloadManager.failedDownloads.isEmpty` check in the toolbar builder — both reads
/// happened during `LibraryView.body`'s own evaluation, so every progress callback of
/// every in-flight download (the delegate's callback rate, not a per-second tick)
/// re-ran the *entire* Library body: the grid, the shelves, the chip row, all of it.
/// Same defect, same fix shape as `LibraryGridTile`/`LibraryListRow` further down this
/// file (Item 10): pull the observed reads into their own small view so a progress tick
/// invalidates only this badge.
///
/// `LibraryView`'s toolbar now includes this type unconditionally; when there's nothing
/// to show it renders `EmptyView()`, which contributes no width to the toolbar — the
/// same "not there at all" result the old `if` around the call site produced, just with
/// the decision made inside this view's body instead of the parent's.
private struct DownloadActivityBadge: View {
    var bottomInset: CGFloat = 0
    @State private var downloadManager = DownloadManager.shared

    private func summary(active: Int, failed: Int) -> String {
        var parts: [String] = []
        if active > 0 { parts.append(String(localized: "\(active) downloading", comment: "Accessibility summary of the Library downloads button; %lld is the number of active downloads")) }
        if failed > 0 { parts.append(String(localized: "\(failed) failed", comment: "Accessibility summary of the Library downloads button; %lld is the number of failed downloads")) }
        return parts.isEmpty
            ? String(localized: "Downloads", comment: "Accessibility label of the Library toolbar button that opens Downloads")
            : String(localized: "Downloads: \(parts.joined(separator: ", "))", comment: "Accessibility label of the Library downloads button while transfers are active; %@ is a list such as '2 downloading, 1 failed'")
    }

    var body: some View {
        let activeCount = downloadManager.activeDownloads.count
        let failedCount = downloadManager.failedDownloads.count
        LibraryRouteLink(.downloads, bottomInset: bottomInset) {
            // iPhone Duo (§2): a Label (icon-only in the nav bar) so the item has a title;
            // the badge ZStack is its icon.
            Label {
                Text(summary(active: activeCount, failed: failedCount))
            } icon: {
            ZStack(alignment: .topTrailing) {
                // HIG audit 2026-09-17 L17: the failure state (`shelfOrangeInk`) is a
                // meaningful status colour and stays; the default glyph (no failures)
                // was amber chrome with no status to encode, so it goes monochrome.
                // LG-2 (docs/visual-design-review.md, Round V1): a circle-variant glyph
                // inside a glass toolbar button draws a ring inside a ring on iOS 26/27
                // — use the plain symbol; the glass container already supplies the ring.
                Image(systemName: failedCount > 0 ? "exclamationmark.triangle.fill" : "arrow.down")
                    // DESIGN.md (orange rule): `shelfOrangeInk` is the ink drawn *on* an orange
                    // fill (near-black or white), so on glass it never read as orange. The
                    // warning glyph itself is `shelfOrange`.
                    .foregroundStyle(failedCount > 0 ? Color.shelfOrange : Color.shelfCream)
                if activeCount + failedCount > 0 {
                    // Critique 2026-10-05 (Library, 2nd): was a fixed 10 pt; now a text-style token (12 pt at default).
                    Typo.figure(Text("\(activeCount + failedCount)"), weight: .bold)
                        .foregroundStyle(Color.onAccent)
                        .padding(3)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(failedCount > 0 ? Color.shelfOrange : Color.shelfAmber, in: Circle())
                        .offset(x: 10, y: -8)
                }
            }
            // HIG audit 2026-09-17 L3: icon-only label had no explicit tap-target
            // frame (Apple's 44 pt minimum); the ZStack's natural size just centers
            // in the larger frame, so the icon/badge stay positioned exactly as
            // before relative to each other.
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            }
        }
        // iPhone Duo (§2): as a Label, the bar draws the icon in the item's tint and ignores
        // the glyph's own `foregroundStyle`, so the state colour is set on the item itself.
        .tint(failedCount > 0 ? Color.shelfOrange : Color.shelfCream)
        .foregroundStyle(failedCount > 0 ? Color.shelfOrange : Color.shelfCream)
        .accessibilityHint("Opens your downloads")
    }
}

#Preview {
    LibraryView()
        .environment(LibraryViewModel())
        .environment(PlayerViewModel())
}


/// LG-5: pins the Library's scope picker in the top bar region on iOS 26+, so it shares the
/// search field's scroll-edge treatment instead of sitting in content below the bar's
/// hairline. Does nothing below iOS 26 (the caller keeps the picker in its own stack).
private struct LibraryScopeBar<Bar: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        if enabled, #available(iOS 26.0, *) {
            content.safeAreaBar(edge: .top) { bar() }
        } else {
            content
        }
    }
}

private extension View {
    func libraryScopeBar<Bar: View>(enabled: Bool, @ViewBuilder bar: @escaping () -> Bar) -> some View {
        modifier(LibraryScopeBar(enabled: enabled, bar: bar))
    }
}
