// The Library filter sheet (Filters / Sort / Display) and the genre, tag and language picker.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI
import UIKit

// MARK: - Library Filter Sheet (redesigned per user feedback, 26 August 2026)

/// Replaces the old `libraryOptionsMenu` cascading `Menu`. First redesign (still
/// direct user feedback, same day) put all four concerns — Smart Filters, Sort,
/// Progress Filter + Downloaded-only, Display — into one scrolling `List` with a
/// `Section` each; user feedback on THAT was "sheet feels cluttered or too long," even
/// split into sections. This version cuts what's on screen at once two ways: (1) a
/// segmented `FilterTab` picker at the top shows exactly one of Filters/Sort/Display at
/// a time instead of stacking all three vertically — roughly a third the scroll length
/// of the previous version for the same total content; (2) Smart Filters (8 options,
/// previously 8 full-width `List` rows) are now a 2-column grid of compact chips, about
/// half the vertical height for the same choices. `@AppStorage` keys (not bindings
/// passed in) so this stays in sync with `LibraryView`'s own copies of
/// `libraryLayout`/`libraryGridDensity` automatically — both read/write the same
/// underlying `UserDefaults` key.
struct LibraryFilterSheet: View {
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @Environment(\.dismiss) private var dismiss
    // R4 (REVIEW_2026-09-04_UI.md)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(SettingsKeys.libraryLayout) private var libraryLayout = "grid"
    @AppStorage(SettingsKeys.libraryGridDensity) private var libraryGridDensity = "comfortable"
    @State private var tab: FilterTab = .filters
    private enum FilterTab: String, CaseIterable, Identifiable {
        case filters = "Filters"
        case sort = "Sort"
        case display = "Display"
        var id: String { rawValue }
        /// `rawValue` stays the identifier; this is the visible, localizable segment name.
        var title: LocalizedStringKey {
            switch self {
            case .filters: return "Filters"
            case .sort: return "Sort"
            case .display: return "Display"
            }
        }
    }

    private var anyFilterActive: Bool {
        libraryViewModel.smartFilter != nil
            || libraryViewModel.progressFilter != .all
            || libraryViewModel.downloadedOnly
            || libraryViewModel.attributeFilter != nil   // Batch 499 (F3)
    }

    /// Batch 499 (REVIEW 2026-11-11 F3): a Genre, Tag or Language filter holds the server's one
    /// `filter` slot, so the progress filter can't also apply while it is on.
    private var attributeFilterActive: Bool {
        libraryViewModel.attributeFilter != nil && !libraryViewModel.downloadedOnly
    }

    /// F1 (REVIEW_2026-09-04_UI.md): a Smart Filter takes over `displayedItems`
    /// outright (`LibraryView.displayedItems`), so Progress / Downloaded-only / Sort
    /// have no effect while one is active — but the controls stayed enabled with no
    /// indication of that. Used to disable + caption those groups rather than change
    /// any actual filtering behavior.
    private var smartFilterActive: Bool {
        libraryViewModel.smartFilter != nil
    }

    /// F3 (REVIEW_2026-09-04_UI.md): mirrors `LibraryView.displayedItems` — the
    /// source of truth for what's actually shown — without threading
    /// `DownloadManager` through here. `LibraryView` reads it via its own
    /// `@State private var downloadManager = DownloadManager.shared`, which is
    /// view-local state, so per the fix's own fallback this duplicates the 5-line
    /// composition against the shared singleton directly rather than promoting it
    /// onto `LibraryViewModel`.
    ///
    /// Critique 2026-10-05 (Library): this used `items.count` — the number of *pages loaded
    /// so far* (50, 100, ...) — as the headline "N books". It now reads the server total
    /// (and the filtered/sorted download set when "Downloaded only" is on) through the
    /// same view-model composition the grid uses.
    private var resultCount: Int {
        libraryViewModel.totalResultCount(
            downloads: libraryViewModel.showsLocalDownloads ? DownloadManager.shared.downloadedLibraryItems() : []
        )
    }

    /// Critique 2026-10-05 (Library): "Recently Played" swaps the library for the in-progress
    /// list, which has no progress filter and no direction. Those controls say so instead of
    /// staying live and doing nothing.
    private var recentSortActive: Bool {
        libraryViewModel.smartFilter == nil && libraryViewModel.sortOption.isRecentlyPlayed
    }

    /// F3 (REVIEW_2026-09-04_UI.md): the count line shows "Loading…" instead of "No
    /// books match" while the relevant source list is still being fetched, matching
    /// whichever branch `resultCount` above is reading from.
    private var isLoadingResults: Bool {
        libraryViewModel.smartFilter != nil
            ? libraryViewModel.isLoadingSmartFilter
            : libraryViewModel.isLoadingItems
    }

    /// F3 (REVIEW_2026-09-04_UI.md): pure copy function, pinned by
    /// `LibraryFilterSheetCopyTests`. No "shown" suffix — kept parallel with the
    /// zero-result case ("No books match"), which reads oddly as "0 books shown".
    static func resultCountLabel(_ n: Int) -> String {
        switch n {
        case 0: return String(localized: "No books match", comment: "Result count line in the Library filter sheet when nothing matches")
        case 1: return String(localized: "1 book", comment: "Result count line in the Library filter sheet for exactly one book")
        default: return String(localized: "\(n) books", comment: "Result count line in the Library filter sheet; %lld is the number of books")
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $tab) {
                    // Batch 492 (REVIEW 2026-11-11 L2): a podcast library has no filters to offer.
                    ForEach(FilterTab.allCases.filter { !($0 == .filters && libraryViewModel.isPodcastLibrary) }) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Space.pageH)
                // Trimmed a little (26 August 2026, alongside filtersTab's own cuts)
                // to free a few more points for whichever tab is active at `.medium`.
                .padding(.top, 8)
                .padding(.bottom, 6)

                // F3 (REVIEW_2026-09-04_UI.md): a live result count, visible on every
                // tab (not just Filters) since Sort/Display changes affect it too.
                Text(isLoadingResults ? String(localized: "Loading…", comment: "Placeholder for the result count in the Library filter sheet while results load") : Self.resultCountLabel(resultCount))
                    .font(.footnote)
                    .foregroundStyle(Color.shelfMuted)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.pageH)
                    .padding(.bottom, 6)

                // Bug fix, take 2 (26 August 2026): the `.frame(maxHeight: .infinity,
                // alignment: .top)` tried here previously did NOT fix the confirmed
                // top-of-sheet overlap — user still saw it clipped after that change.
                // That fix targeted the wrong layer: it controls how this VStack
                // positions itself *within* the space it's given, not how
                // `NavigationStack` positions this (possibly oversized) VStack within
                // *its* content slot — and an unbounded VStack with no scroll
                // container has no forced clip boundary, so an oversized one can still
                // render past the top of the area below the inline nav bar regardless
                // of that inner alignment.
                // The actual fix is what was here before Batch 235 removed it: a
                // `ScrollView` is the primitive that clips/bounds oversized content to
                // its container and anchors it to the top, which is exactly the
                // guarantee needed. `.scrollBounceBehavior(.basedOnSize)` keeps it from
                // ever feeling "scrollable" when content fits (no bounce, no
                // indicator) — it only actually scrolls if a tab's content genuinely
                // exceeds the sheet's height at the current detent, which is a much
                // better failure mode than clipping content the user can't reach.
                ScrollView {
                    switch (tab == .filters && libraryViewModel.isPodcastLibrary) ? .sort : tab {
                    case .filters: filtersTab
                    case .sort: sortTab
                    case .display: displayTab
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
            }
            .background(Color.shelfBackground.ignoresSafeArea())
            .onAppear { if libraryViewModel.isPodcastLibrary { tab = .sort } }   // Batch 492 (L2): no Filters tab for shows
            .navigationTitle("Filters & Sort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // F5 (REVIEW_2026-09-04_UI.md): hoisted out of `filtersTab` so
                // Reset is reachable from every tab, not just Filters.
                ToolbarItem(placement: .topBarLeading) {
                    if anyFilterActive {
                        Button {
                            Haptics.selection()
                            Task {
                                await libraryViewModel.selectSmartFilter(nil)
                                libraryViewModel.progressFilter = .all
                                libraryViewModel.downloadedOnly = false
                                libraryViewModel.attributeFilter = nil   // Batch 499 (F3)
                                await libraryViewModel.applySortFilter()
                            }
                        } label: {
                            Label("Reset", systemImage: "arrow.counterclockwise") // iPhone Duo (§2)
                        }
                        // Critique 2026-10-05 (Library, 2nd): Reset is chrome, not status;
                        // neutral per the Monochrome Chrome rule (was shelfOrange).
                        .monochromeToolbarItem()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() } // iPhone Duo (§2)
                        .monochromeToolbarItem()
                }
            }
        }
        // Reverted the per-tab adaptive detent (26 August 2026): back to a plain
        // `.medium`/`.large` with no forced switch to `.large` for Filters. Trimmed
        // `filtersTab`'s own spacing/padding below instead so its content actually
        // fits at `.medium` — see that view's doc comment for the specific cuts.
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Filters tab (Smart Filters grid + Progress + Downloaded-only)

    private var filtersTab: some View {
        // User feedback (26 August 2026): "make it not scrollable since everything can
        // fit in the popup" — dropped the `ScrollView` wrapper this used to have (the
        // Sort/Display tabs never had one; this is the only tab that did, left over
        // from the earlier single-scrolling-List version). Plain `VStack`, matching
        // the other two tabs.
        //
        // Code review follow-up (26 August 2026): a `ScrollView` was reinstated one
        // level up, at `LibraryFilterSheet.body`, as the actual fix for the nav-bar
        // overlap bug this caused — but this tab's own content still ran to roughly
        // 480pt against `.medium`'s ~426pt, so it would always need to scroll there.
        // Per request, trimmed this tab's spacing/padding (22→14 between sections,
        // 10→8 within them, grid spacing 8→6, and the vertical padding on the
        // Downloaded-only row/Reset button and the outer `.padding` below) to close
        // most of that gap while keeping every tap target at its accessibility
        // minimum (chips and the toggle row both still hit 44pt). Whatever gap
        // remains in the worst case (every chip label wrapping to 2 lines, Reset
        // showing) still resolves gracefully via that outer `ScrollView`.
        VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    // F4 (REVIEW_2026-09-04_UI.md)
                    RetroSectionHeader(title: "Smart Filters")
                    // 2-column chip grid instead of 8 full-width `List` rows — the
                    // single biggest contributor to the previous version's "too long"
                    // feedback, since these 8 options alone were 8 rows tall.
                    // R4 (REVIEW_2026-09-04_UI.md): a fixed 2-column grid left every
                    // chip label truncated at accessibility sizes ("Down-loade…",
                    // "No Progr…") — a single flexible column gives each chip the full
                    // width it needs to wrap instead.
                    // Follow-up to Batch 319/320 (CHANGES_IMPLEMENTED.md): the Home
                    // Smart Filters shelf that used to show a live "N books" count
                    // now defaults to hidden, so this grid is most users' only
                    // remaining route to Smart Filters. `smartFilterCounts` is read
                    // once per `filtersTab` render (not once per chip) — matching
                    // `cachedSmartFilterCounts()`'s own doc comment that it's an
                    // O(filters × library) pass fine to call when something changed,
                    // not fine on a hot per-chip path.
                    let smartFilterCounts = libraryViewModel.cachedSmartFilterCounts()
                    LazyVGrid(
                        columns: dynamicTypeSize.isAccessibilitySize
                            ? [GridItem(.flexible())]
                            : [GridItem(.flexible()), GridItem(.flexible())],
                        spacing: 6
                    ) {
                        ForEach(SmartFilter.allCases) { filter in
                            smartFilterChip(filter, counts: smartFilterCounts)
                        }
                    }

                    // F2 (REVIEW_2026-09-04_UI.md)
                    if let f = libraryViewModel.smartFilter {
                        Typo.supporting(Text(f.subtitle))
                            .foregroundStyle(Color.shelfMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.opacity)
                    } else {
                        // Follow-up to Batch 319/320: nothing else here explains what
                        // the chips do or where the counts come from now that the
                        // Home shelf (which used to carry that context) is hidden by
                        // default. One line, `.caption2` (smaller than the active
                        // subtitle above) to hold the sheet's height discipline —
                        // history in this struct's own header comment is "sheet feels
                        // cluttered or too long."
                        Typo.fine(Text("Tap a Smart Filter to browse it."))
                            .foregroundStyle(Color.shelfMuted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    // F4 (REVIEW_2026-09-04_UI.md)
                    RetroSectionHeader(title: "Progress")
                    Picker("Progress", selection: Binding(
                        get: { libraryViewModel.progressFilter },
                        set: { newValue in
                            libraryViewModel.progressFilter = newValue
                            Task { await libraryViewModel.applySortFilter() }
                        }
                    )) {
                        ForEach(LibraryProgressFilter.allCases) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    // F1 (REVIEW_2026-09-04_UI.md)
                    .disabled(smartFilterActive || recentSortActive || attributeFilterActive)
                    .opacity(smartFilterActive || recentSortActive || attributeFilterActive ? 0.45 : 1)
                    if recentSortActive {
                        Typo.supporting(Text("Not used while sorting by Recently Played"))
                            .foregroundStyle(Color.shelfMuted)
                    } else if attributeFilterActive && !smartFilterActive {
                        // Batch 499 (F3): the server takes one filter at a time.
                        Typo.supporting(Text("Not used while filtering by genre, tag or language. The server applies one filter at a time."))
                            .foregroundStyle(Color.shelfMuted)
                    }

                    Toggle(isOn: Binding(
                        get: { libraryViewModel.downloadedOnly },
                        set: { libraryViewModel.downloadedOnly = $0 }   // client-side; no reload (turning it on drops a genre/tag/language filter, F3)
                    )) {
                        Label("Downloaded only", systemImage: "arrow.down.circle")
                            .foregroundStyle(Color.shelfCream)
                    }
                    // P-6 (REVIEW_2026-09-14_DESIGN.md): 12pt literal → `Space.m`, no visual change.
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, 8)
                    .background(Color.shelfCard, in: RoundedRectangle(cornerRadius: Radius.card))
                    // F1 (REVIEW_2026-09-04_UI.md)
                    .disabled(smartFilterActive)
                    .opacity(smartFilterActive ? 0.45 : 1)

                    // F1 (REVIEW_2026-09-04_UI.md)
                    if smartFilterActive {
                        Typo.supporting(Text("Not used while a Smart Filter is on"))
                            .foregroundStyle(Color.shelfMuted)
                    }
                }

                // Batch 499 (REVIEW 2026-11-11 F3): Genre, Tag and Language, from the library's
                // `filterdata`. One at a time, because the server accepts one `filter`.
                attributeFilterSection

                // F5 (REVIEW_2026-09-04_UI.md): "Reset All Filters" moved to a
                // toolbar item on `body` so it's reachable from every tab, not just
                // Filters — removed here to keep a single Reset control.
        }
        .padding(.horizontal, Space.pageH)
        .padding(.vertical, 12)
    }

    /// Batch 499 (F3): the Genre / Tag / Language rows. Each pushes a searchable list (a library
    /// can hold hundreds of genres or tags); picking one replaces any other, since the server
    /// takes a single `filter`.
    @ViewBuilder
    private var attributeFilterSection: some View {
        let fd = libraryViewModel.filterData
        let kinds = Self.attributeKinds(genres: fd?.genres, tags: fd?.tags, languages: fd?.languages)
        VStack(alignment: .leading, spacing: 8) {
            RetroSectionHeader(title: "Genre, Tag & Language")
            if fd == nil {
                if libraryViewModel.filterDataLoadFailed {
                    Typo.supporting(Text("Couldn\u{2019}t load the library\u{2019}s genres, tags and languages."))
                        .foregroundStyle(Color.shelfMuted)
                } else {
                    Typo.supporting(Text("Loading genres, tags and languages\u{2026}"))
                        .foregroundStyle(Color.shelfMuted)
                }
            } else if kinds.isEmpty {
                Typo.supporting(Text("This library has no genres, tags or languages set."))
                    .foregroundStyle(Color.shelfMuted)
            } else {
                VStack(spacing: 0) {
                    ForEach(kinds, id: \.title) { kind in
                        NavigationLink {
                            LibraryAttributePickerList(kind: kind.kind, title: kind.title, values: kind.values)
                        } label: {
                            HStack {
                                Text(kind.title).foregroundStyle(Color.shelfCream)
                                Spacer(minLength: 8)
                                if let current = libraryViewModel.attributeFilter, current.group == kind.group {
                                    Text(current.value)
                                        .foregroundStyle(Color.shelfAmberText)
                                        .lineLimit(1)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(Color.shelfMuted)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Space.m)
                .background(Color.shelfCard, in: RoundedRectangle(cornerRadius: Radius.card))
                if recentSortActive {
                    Typo.supporting(Text("Not used while sorting by Recently Played"))
                        .foregroundStyle(Color.shelfMuted)
                } else {
                    Typo.supporting(Text("Choosing one replaces the Progress filter, Downloaded only and any Smart Filter."))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
        }
        .task { if libraryViewModel.filterData == nil { await libraryViewModel.loadFilterData() } }
    }

    struct AttributeKind {
        var title: String
        var group: String
        var kind: LibraryAttributePickerList.Kind
        var values: [String]
    }

    /// Batch 499 (F3): the rows to offer, with empty kinds left out. Pure; pinned by `Batch499LibraryHomeTests`.
    static func attributeKinds(genres: [String]?, tags: [String]?, languages: [String]?) -> [AttributeKind] {
        var kinds: [AttributeKind] = []
        if let g = genres, !g.isEmpty {
            kinds.append(AttributeKind(title: String(localized: "Genre", comment: "Library filter row"), group: "genres", kind: .genre, values: g))
        }
        if let t = tags, !t.isEmpty {
            kinds.append(AttributeKind(title: String(localized: "Tag", comment: "Library filter row"), group: "tags", kind: .tag, values: t))
        }
        if let l = languages, !l.isEmpty {
            kinds.append(AttributeKind(title: String(localized: "Language", comment: "Library filter row"), group: "languages", kind: .language, values: l))
        }
        return kinds
    }

    /// What number (if any) belongs on a chip. The active filter prefers its own live
    /// `smartFilterItems.count` over the cached bulk-snapshot count whenever that count
    /// isn't mid-fetch — it's the exact list the sheet's own result-count line already
    /// shows, so the active chip and that line never disagree. Every other chip has no
    /// live list to read, so it falls back to the snapshot `cached` passed in (built
    /// once per `filtersTab` render by `cachedSmartFilterCounts()`, which is `[:]`
    /// until some filter has been opened this session — see that function's own doc
    /// comment for why it deliberately never fetches).
    private func smartFilterChipCount(for filter: SmartFilter, isActive: Bool, cached: [SmartFilter: Int]) -> Int? {
        if isActive && !libraryViewModel.isLoadingSmartFilter {
            return libraryViewModel.smartFilterItems.count
        }
        return cached[filter]
    }

    /// Pure copy for a chip's optional trailing count — nil hides the count entirely
    /// (no snapshot yet, or the active filter is still mid-fetch), while `0` is a
    /// legitimate "matches nothing right now" answer and must still render, not be
    /// treated as absent. Pinned by `LibraryFilterSheetCopyTests`.
    static func smartFilterChipCountText(_ count: Int?) -> String? {
        guard let count else { return nil }
        return "\(count)"
    }

    /// Pure copy for a chip's VoiceOver label — folds in "<N> books" only when a count
    /// is available, so a chip with no count yet still just reads its plain label
    /// instead of a stale or misleading number. Selection is announced separately via
    /// `.accessibilityAddTraits(.isSelected)` on the chip itself (see `smartFilterChip`
    /// below), so this string deliberately doesn't also say "selected" — that would be
    /// VoiceOver announcing the same state twice. Pinned by
    /// `LibraryFilterSheetCopyTests`.
    static func smartFilterChipAccessibilityLabel(label: String, count: Int?) -> String {
        guard let count else { return label }
        let books = count == 1
            ? String(localized: "1 book", comment: "VoiceOver count phrase for exactly one book")
            : String(localized: "\(count) books", comment: "VoiceOver count phrase for several books; %lld is the count")
        return String(localized: "\(label), \(books)", comment: "VoiceOver label of a Smart Filter chip; first %@ is the filter name, second %@ is a count phrase like '12 books'")
    }

    /// A single Smart Filter as a compact, two-line-capable chip — tapping the already
    /// -active filter clears it (one tap on, the same tap off, instead of needing a
    /// separate "Clear" row to find first).
    ///
    /// Follow-up to Batch 319/320 (CHANGES_IMPLEMENTED.md): now shows a trailing
    /// match count when one is free (see `smartFilterChipCount(for:isActive:cached:)`),
    /// matching what the Home Smart Filters shelf already does for its own cards. At
    /// accessibility sizes the count moves to its own line under the label rather than
    /// sharing the label's row, so it can never be the thing that forces truncation —
    /// R4's fix for this same chip (the 2-line wrap below) is otherwise untouched.
    private func smartFilterChip(_ filter: SmartFilter, counts: [SmartFilter: Int]) -> some View {
        let isActive = libraryViewModel.smartFilter == filter
        let count = smartFilterChipCount(for: filter, isActive: isActive, cached: counts)
        let countText = Self.smartFilterChipCountText(count)
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        let mutedTint = isActive ? Color.onAccent.opacity(0.75) : Color.shelfMuted
        return Button {
            Haptics.selection()
            Task { await libraryViewModel.selectSmartFilter(isActive ? nil : filter) }
        } label: {
            HStack(spacing: 6) {
                Typo.supporting(Image(systemName: filter.icon))
                VStack(alignment: .leading, spacing: 2) {
                    Text(filter.label)
                        .font(.footnote.weight(.medium))
                        // R4 (REVIEW_2026-09-04_UI.md): let the label wrap freely at
                        // accessibility sizes instead of truncating at 2 lines.
                        .lineLimit(isAccessibilitySize ? nil : 2)
                        .minimumScaleFactor(0.9)
                        .multilineTextAlignment(.leading)
                    // Accessibility sizes: the count gets its own line instead of
                    // fighting the label for width on the same row, so it's never
                    // the reason a wrapped label gets squeezed or truncated.
                    if isAccessibilitySize, let countText {
                        Typo.figure(Text("\(countText) books"), fine: true)
                            .foregroundStyle(mutedTint)
                    }
                }
                Spacer(minLength: 0)
                // Compact sizes: trailing count stays on the label's own row —
                // there's room, and it keeps the chip visually one line tall.
                if !isAccessibilitySize, let countText {
                    Text(countText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(mutedTint)
                }
            }
            .foregroundStyle(isActive ? Color.onAccent : Color.shelfCream)
            // P-6 (REVIEW_2026-09-14_DESIGN.md): deliberate one-off — no `Space.*` token
            // matches 10pt (s=8, m=12); this chip's two-line wrap math (see the vertical
            // padding comment just below) was tuned around this exact value.
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            // `minHeight: 44` is the accessibility/HIG floor — untouched. The vertical
            // padding trim above only shaves height off 2-line-wrapped chip labels,
            // which already render taller than 44pt regardless of this padding.
            .frame(minHeight: 44, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? Color.shelfAmber : Color.shelfCard,
                        in: RoundedRectangle(cornerRadius: Radius.chip))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.smartFilterChipAccessibilityLabel(label: filter.label, count: count))
        // R4 (REVIEW_2026-09-04_UI.md)
        .accessibilityHint(filter.subtitle)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    // MARK: - Sort tab

    private var sortTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                // F4 (REVIEW_2026-09-04_UI.md)
                RetroSectionHeader(title: "Sort by")
                // `.menu` style, not `.inline` — 5 options as an always-expanded
                // inline list would add 5 rows of height to a sheet this redesign is
                // specifically trying to shorten; collapsed to one tappable row
                // (current value + chevron) that expands into a native menu overlay
                // on tap instead.
                Picker("Sort by", selection: Binding(
                    get: { LibraryViewModel.effectiveSort(libraryViewModel.sortOption, isPodcast: libraryViewModel.isPodcastLibrary) },
                    set: { newValue in
                        libraryViewModel.sortOption = newValue
                        Task { await libraryViewModel.applySortFilter() }
                    }
                )) {
                    ForEach(LibraryViewModel.sortOptions(isPodcast: libraryViewModel.isPodcastLibrary)) { option in
                        Text(LibraryViewModel.sortLabel(option, isPodcast: libraryViewModel.isPodcastLibrary)).tag(option)
                    }
                }
                .pickerStyle(.menu)
                .tint(Color.shelfAmberText)
                // P-6 (REVIEW_2026-09-14_DESIGN.md): 12pt literal → `Space.m`, no visual change.
                .padding(.horizontal, Space.m)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.shelfCard, in: RoundedRectangle(cornerRadius: Radius.card))
                // F1 (REVIEW_2026-09-04_UI.md)
                .disabled(smartFilterActive)
                .opacity(smartFilterActive ? 0.45 : 1)
                // F1 (REVIEW_2026-09-04_UI.md)
                if smartFilterActive {
                    Typo.supporting(Text("Not used while a Smart Filter is on"))
                        .foregroundStyle(Color.shelfMuted)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                // F4 (REVIEW_2026-09-04_UI.md)
                RetroSectionHeader(title: "Direction")
                Picker("Direction", selection: Binding(
                    get: { libraryViewModel.sortDescending },
                    set: { newValue in
                        libraryViewModel.sortDescending = newValue
                        Task { await libraryViewModel.applySortFilter() }
                    }
                )) {
                    // Code review fix (26 August 2026): `.pickerStyle(.segmented)`
                    // renders a `Label`'s image only, silently dropping its text — this
                    // read as two bare arrows with no "Ascending"/"Descending" visible
                    // anywhere. Plain `Text` tags instead.
                    Text("Ascending").tag(false)
                    Text("Descending").tag(true)
                }
                .pickerStyle(.segmented)
                // F1 (REVIEW_2026-09-04_UI.md)
                .disabled(smartFilterActive || recentSortActive)
                .opacity(smartFilterActive || recentSortActive ? 0.45 : 1)
                // F1 (REVIEW_2026-09-04_UI.md)
                if smartFilterActive {
                    Typo.supporting(Text("Not used while a Smart Filter is on"))
                        .foregroundStyle(Color.shelfMuted)
                } else if recentSortActive {
                    Typo.supporting(Text("Recently Played is always newest first"))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
        }
        .padding(Space.pageH)
    }

    // MARK: - Display tab

    private var displayTab: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                // Design review (14 Aug 2026), item 3: grid/list used to be its own
                // permanent nav bar icon — a display preference, not a frequent
                // per-session action.
                // F4 (REVIEW_2026-09-04_UI.md)
                RetroSectionHeader(title: "Layout")
                Picker("Layout", selection: $libraryLayout) {
                    // Code review fix (26 August 2026): same `.pickerStyle(.segmented)`
                    // + `Label` bug as the Sort tab's Direction picker — the segmented
                    // style shows only a `Label`'s icon, dropping "Grid"/"List" text
                    // entirely. Plain `Text` tags instead.
                    Text("Grid").tag("grid")
                    Text("List").tag("list")
                }
                .pickerStyle(.segmented)
            }

            // Stage 4 (REDESIGN_PROPOSAL_2026-08-26.md §4.1c): iPhone-only — see
            // `LibraryView.columns`' own doc comment for why this isn't offered on
            // iPad. Only shown in Grid layout, since it has no effect on List.
            if libraryLayout == "grid" && UIDevice.current.userInterfaceIdiom == .phone {
                VStack(alignment: .leading, spacing: 10) {
                    // F4 (REVIEW_2026-09-04_UI.md)
                    RetroSectionHeader(title: "Grid Density")
                    Picker("Grid Density", selection: $libraryGridDensity) {
                        Text("Comfortable").tag("comfortable")
                        Text("Compact").tag("compact")
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .padding(Space.pageH)
    }
}

// MARK: - Genre / Tag / Language picker (Batch 499, REVIEW 2026-11-11 F3)

/// A searchable list of one kind of value from the library's `filterdata`. Tapping a value
/// applies it (replacing any other attribute filter) and goes back; tapping the chosen value
/// again clears it.
struct LibraryAttributePickerList: View {
    enum Kind { case genre, tag, language }
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @Environment(\.dismiss) private var dismiss
    let kind: Kind
    let title: String
    let values: [String]
    @State private var query = ""

    private var shown: [String] { Self.filtered(values, query: query) }

    /// Case- and accent-insensitive contains; blank query shows everything, sorted.
    static func filtered(_ values: [String], query: String) -> [String] {
        let sorted = values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sorted }
        return sorted.filter { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private func make(_ value: String) -> LibraryAttributeFilter {
        switch kind {
        case .genre: return .genre(value)
        case .tag: return .tag(value)
        case .language: return .language(value)
        }
    }

    var body: some View {
        List {
            ForEach(shown, id: \.self) { value in
                let selected = libraryViewModel.attributeFilter == make(value)
                Button {
                    Haptics.selection()
                    Task { await libraryViewModel.setAttributeFilter(selected ? nil : make(value)) }
                    dismiss()
                } label: {
                    HStack {
                        Text(value).foregroundStyle(Color.shelfCream)
                        Spacer(minLength: 8)
                        if selected {
                            Image(systemName: "checkmark").foregroundStyle(Color.shelfAmberText)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .listRowBackground(Color.shelfCard)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.shelfBackground.ignoresSafeArea())
        .searchable(text: $query, prompt: Text("Search"))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}
