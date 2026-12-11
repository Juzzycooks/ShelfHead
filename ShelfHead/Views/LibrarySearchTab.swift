// The iOS 26 Search tab: its landing page, model, root view and `librarySearchTab` modifier.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

/// Batch 505 (scan 2026-12-11 B10): what the Search tab shows before anything is typed. HIG
/// Search fields, "Search as a tab": the standard search tab is "a dedicated landing page ...
/// to reveal any content or suggestions that might be helpful before someone taps the field",
/// and Apple TV's presents "its various genres and categories"; HIG Searching: "display a
/// person's recent searches before they start typing" and "provide a way for people to clear
/// it". Pinned by `Batch505BrowsingTests`.
nonisolated enum SearchLanding {
    enum Section: Equatable { case recent, genres, tags }

    /// The sections to show, in order. Empty means the plain "Search Your Library" prompt.
    static func sections(recent: [String], genres: [String]?, tags: [String]?) -> [Section] {
        var out: [Section] = []
        if !recent.isEmpty { out.append(.recent) }
        if let genres, !genres.isEmpty { out.append(.genres) }
        if let tags, !tags.isEmpty { out.append(.tags) }
        return out
    }

    /// A facet list's rows: sorted as the Library filter lists are, blanks and repeats dropped.
    static func facetNames(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

/// Batch 505 (B10): the Search tab's landing content: recent searches (tap runs one again; Clear
/// empties the list) and shortcuts to every genre and tag in the library.
struct SearchLandingView: View {
    @Bindable var model: SearchTabModel
    let sections: [SearchLanding.Section]
    @Environment(LibraryViewModel.self) private var libraryViewModel

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if sections.contains(.recent) {
                recentHeader
                ForEach(model.recentSearches, id: \.self) { query in
                    recentRow(query)
                    Divider().overlay(Color.shelfMuted.opacity(0.2))
                }
            }
            if sections.contains(.genres) || sections.contains(.tags) {
                RetroSectionHeader(title: LocalizedStringResource("Browse", comment: "Search tab: header above the Genres and Tags shortcuts"))
                    .padding(.top, Space.l)
                    .padding(.bottom, 4)
                if sections.contains(.genres) {
                    facetShortcut(isTag: false, values: libraryViewModel.filterData?.genres ?? [])
                    Divider().overlay(Color.shelfMuted.opacity(0.2))
                }
                if sections.contains(.tags) {
                    facetShortcut(isTag: true, values: libraryViewModel.filterData?.tags ?? [])
                    Divider().overlay(Color.shelfMuted.opacity(0.2))
                }
            }
        }
        .padding(.horizontal, Space.pageH)
        .padding(.vertical, 12)
    }

    private var recentHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            RetroSectionHeader(title: LocalizedStringResource("Recent searches"))
            Spacer(minLength: 0)
            Button {
                model.recentSearches = RecentLibrarySearches.clear()
            } label: {
                Text("Clear")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.shelfAmberText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Clear recent searches"))
        }
        .padding(.top, Space.l)
        .padding(.bottom, 4)
    }

    /// Filling the field runs the search (the tab's `onChange` debounce); recording it again
    /// moves it to the top of the list, as submitting it would.
    private func recentRow(_ query: String) -> some View {
        Button {
            model.text = query
            model.submitted()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.body)
                    .foregroundStyle(Color.shelfMuted)
                    .accessibilityHidden(true)
                Typo.rowTitle(Text(verbatim: query))
                    .foregroundStyle(Color.shelfCream)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Searches for this again", comment: "VoiceOver hint on a recent search in the Search tab"))
    }

    private func facetShortcut(isTag: Bool, values: [String]) -> some View {
        let names = SearchLanding.facetNames(values)
        return NavigationLink {
            SearchFacetBrowseList(isTag: isTag, names: names)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isTag ? "tag.fill" : "theatermasks.fill")
                    .font(.title3)
                    .foregroundStyle(Color.shelfMuted)
                    .frame(width: 32, height: 44)
                    .accessibilityHidden(true)
                Typo.rowTitle(isTag ? Text("Tags") : Text("Genres"))
                    .foregroundStyle(Color.shelfCream)
                Spacer(minLength: 8)
                Typo.figure(Text(verbatim: names.count.formatted()))
                    .foregroundStyle(Color.shelfMuted)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.shelfMuted)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
    }
}

/// Batch 505 (B10): every genre or tag in the library, each opening the same filtered books
/// page as a genre or tag match in search (`LibraryRoute.genre` / `.tag`).
struct SearchFacetBrowseList: View {
    let isTag: Bool
    let names: [String]
    @Environment(LibraryViewModel.self) private var libraryViewModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(names, id: \.self) { name in
                    LibraryRouteLink(isTag ? .tag(name) : .genre(name)) {
                        SearchFacetRow(facet: .init(name: name, numItems: nil), isTag: isTag,
                                       countsShows: libraryViewModel.isPodcastLibrary)
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(Color.shelfMuted.opacity(0.2))
                }
            }
            .padding(.horizontal, Space.pageH)
            .padding(.vertical, 12)
        }
        .background(Color.shelfBackground.ignoresSafeArea())
        .navigationTitle(isTag ? Text("Tags") : Text("Genres"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Batch 496 (N6): the pure parts of two fields sharing one result set. Pinned by
/// `Batch496SearchRoutingTests`.
nonisolated enum LibrarySharedSearch {
    /// A field showing results must re-run its query when the view model holds another one (the
    /// other field searched since). An empty field shows no results, so it never re-runs.
    static func needsRerun(fieldText: String, viewModelQuery: String) -> Bool {
        !fieldText.isEmpty && fieldText != viewModelQuery
    }

    /// The Search tab's field prompt: Library's Books wording, or "Search shows" in a podcast library.
    static func prompt(isPodcastLibrary: Bool) -> String {
        isPodcastLibrary
            ? String(localized: "Search shows", comment: "Library search field prompt for a podcast library")
            : String(localized: "Search books, authors, series…", comment: "Library search field prompt, Books scope")
    }
}

/// Batch 496 (N6): the iOS 26 Search tab's field state. `MainTabView` holds it, so a search link
/// can fill it before the tab has ever been shown. It runs the same debounced server search as
/// Library's Titles field (`LibraryViewModel.search()`), not a second implementation.
@MainActor
@Observable
final class SearchTabModel {
    var text = ""
    /// Bound to `searchable(isPresented:)`: true asks the system to focus the field.
    var isPresented = false
    var recentSearches: [String] = []
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    /// The field changed: the same 300 ms debounce as Library's Titles field.
    func textChanged(_ newValue: String, in viewModel: LibraryViewModel) {
        searchTask?.cancel()
        viewModel.searchQuery = newValue
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, viewModel.searchQuery == newValue else { return }
            await viewModel.search()
        }
    }

    /// Back on the Search tab: re-run its query if Library's field replaced it meanwhile.
    func resync(with viewModel: LibraryViewModel) {
        recentSearches = RecentLibrarySearches.load()
        guard LibrarySharedSearch.needsRerun(fieldText: text, viewModelQuery: viewModel.searchQuery) else { return }
        searchTask?.cancel()
        viewModel.searchQuery = text
        Task { await viewModel.search() }
    }

    func submitted() {
        recentSearches = RecentLibrarySearches.record(text)
    }

    /// A `shelfhead://search` link or the Search quick action. With a query the results show;
    /// without one the field is focused so the listener can type.
    func receive(query: String?) {
        if let query {
            text = query
        } else {
            isPresented = true
        }
    }

    /// Library or account change: the text and results belonged to the old one.
    func reset() {
        searchTask?.cancel()
        searchTask = nil
        text = ""
    }
}

/// Batch 496 (N6): the Search tab's root. Library's results (`LibrarySearchResultsView`) under
/// the system search field the tab view puts in the tab bar (`librarySearchTab(_:)`).
struct LibrarySearchTabView: View {
    @Bindable var model: SearchTabModel
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @State private var showAllGroup: SearchShowAll?

    var body: some View {
        ZStack {
            Color.shelfBackground
            if model.text.isEmpty {
                emptyFieldContent
            } else {
                ScrollView {
                    LibrarySearchResultsView(searchText: $model.text) { showAllGroup = $0 }
                }
                // Batch 218 (R10.10): pulling re-runs the search, as in Library.
                .refreshable { await Task { await libraryViewModel.search() }.value }
            }
        }
        .background(Color.shelfBackground.ignoresSafeArea())
        .navigationTitle(Text("Search", comment: "Navigation title of the Search tab"))
        .navigationDestination(item: $showAllGroup) { SearchShowAllView(group: $0, bottomInset: 0) }
        .onAppear { model.resync(with: libraryViewModel) }
        // Batch 505 (B10): the genre and tag lists for the landing page's shortcuts (the same
        // filter data Library's Filter sheet loads; cleared when the library changes).
        .task(id: libraryViewModel.selectedLibrary?.id) {
            if libraryViewModel.filterData == nil {
                await libraryViewModel.loadFilterData()
            }
        }
        .reexpandsTabBarOnAppear()
    }

    /// Batch 505 (scan 2026-12-11 B10): recent searches and Genre/Tag shortcuts before anything
    /// is typed (`SearchLandingView`); the plain prompt only when there is nothing to offer.
    @ViewBuilder
    private var emptyFieldContent: some View {
        let sections = SearchLanding.sections(recent: model.recentSearches,
                                              genres: libraryViewModel.filterData?.genres,
                                              tags: libraryViewModel.filterData?.tags)
        ScrollView {
            if sections.isEmpty {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: LocalizedStringResource("Search Your Library", comment: "Search tab title before anything is typed"),
                    subtitle: libraryViewModel.isPodcastLibrary
                        ? LocalizedStringResource("Find shows and episodes.", comment: "Search tab subtitle before anything is typed, podcast library")
                        : LocalizedStringResource("Find books, authors, narrators, series, genres and tags.", comment: "Search tab subtitle before anything is typed, book library")
                )
                .padding(.top, Space.xl)
            } else {
                SearchLandingView(model: model, sections: sections)
                    .frame(maxWidth: 720)   // iPad: the same centred column as Stats
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

extension View {
    /// Batch 496 (N6): the Search tab's field. Since Batch 511 it is applied to the Search tab's own stack, not the
    /// `TabView` (where every tab's stack inherited it, which put a library search field on Home and Stats). Apple's
    /// `TabRole.search`: "Searchable tab views will prefer to have the first tab with this role
    /// implement search." Same prompt, suggestions, debounce and recent-search recording as
    /// Library's Titles field. Ask stays in Library (it needs its own on-device snapshot).
    func librarySearchTab(_ model: SearchTabModel, libraryViewModel: LibraryViewModel) -> some View {
        modifier(LibrarySearchTabModifier(model: model, libraryViewModel: libraryViewModel))
    }
}

private struct LibrarySearchTabModifier: ViewModifier {
    @Bindable var model: SearchTabModel
    let libraryViewModel: LibraryViewModel

    func body(content: Content) -> some View {
        content
            .searchable(text: $model.text, isPresented: $model.isPresented,
                        prompt: LibrarySharedSearch.prompt(isPodcastLibrary: libraryViewModel.isPodcastLibrary))
            .searchSuggestions {
                if model.text.isEmpty {
                    RecentSearchSuggestionRows(recentSearches: $model.recentSearches)
                }
            }
            .onSubmit(of: .search) { model.submitted() }
            .onChange(of: model.text) { _, newValue in model.textChanged(newValue, in: libraryViewModel) }
            .task(id: libraryViewModel.selectedLibrary?.id) {
                model.recentSearches = RecentLibrarySearches.load()   // per account
            }
            // Review Low (search after library switch, 30 October 2026), as Library does.
            .onChange(of: libraryViewModel.selectedLibrary?.id) { _, _ in model.reset() }
    }
}
