// Library search: scopes, recent searches, grouped result sections and the shared results view.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

/// Batch 445: the two scopes of Library search in Books.
enum LibrarySearchScope: Hashable {
    case titles
    case ask
}

/// Batch 490 (REVIEW 2026-11-11 L7): the last few Titles searches the listener submitted,
/// per account (server + user), in `UserDefaults` under `keyPrefix` + the account's scope key.
/// Never sent anywhere. Cleared with the Clear suggestion row.
enum RecentLibrarySearches {
    /// UserDefaults key prefix; the full key appends `TranscriptStore.currentScopeKey()`.
    /// Default when absent: no recent searches.
    static let keyPrefix = "libraryRecentSearches."
    static let limit = 5

    /// Three example sentences for the Ask scope's empty field (localised, so they match
    /// what `MoodQueryParser` reads in the listener's language).
    static var askExamples: [String] {
        [String(localized: "something cosy under 8 hours", comment: "Ask search example suggestion"),
         String(localized: "a thriller I haven’t started", comment: "Ask search example suggestion"),
         String(localized: "funny and short", comment: "Ask search example suggestion")]
    }

    /// Puts `query` first, drops an earlier copy (case-insensitive) and blanks, and keeps at
    /// most `limit`. Pure, pinned by `QuickWinsLibraryTests`.
    nonisolated static func adding(_ query: String, to list: [String], limit: Int = 5) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(list.prefix(limit)) }
        let rest = list.filter { $0.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame }
        return Array(([trimmed] + rest).prefix(limit))
    }

    private static var key: String { keyPrefix + TranscriptStore.currentScopeKey() }

    static func load() -> [String] {
        Array((UserDefaults.standard.stringArray(forKey: key) ?? []).prefix(limit))
    }

    @discardableResult
    static func record(_ query: String) -> [String] {
        let updated = adding(query, to: load(), limit: limit)
        UserDefaults.standard.set(updated, forKey: key)
        return updated
    }

    @discardableResult
    static func clear() -> [String] {
        UserDefaults.standard.removeObject(forKey: key)
        return []
    }
}

// Batch 507 (B11): `LibraryWantToReadDestination` moved to HomeView.swift as
// `HomeWantToReadDestination`, with the Want to Read entry point.


// MARK: - Search groups (Batch 493, REVIEW 2026-11-11 L1)

/// Batch 493: the pure decisions behind Library search's grouped sections.
nonisolated enum SearchGroupDisplay {
    /// Rows a people, facet or episode group shows inline before "Show All".
    static let inlineLimit = 5

    /// The rows to show inline, and whether the group has more than that (so it ends with Show All).
    static func inline<T>(_ items: [T], limit: Int = inlineLimit) -> (shown: [T], hasMore: Bool) {
        (Array(items.prefix(limit)), items.count > limit)
    }

    /// A book (or show) list that came back full may have been cut off by the request's limit.
    static func booksHitLimit(_ count: Int, limit: Int) -> Bool {
        count >= limit
    }
}

/// Batch 493: one grouped section of an online Library search.
enum SearchShowAll: String, Identifiable, Hashable {
    case authors, narrators, genres, tags, episodes
    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .authors: return "Authors"
        case .narrators: return "Narrators"
        case .genres: return "Genres"
        case .tags: return "Tags"
        case .episodes: return "Episodes"
        }
    }
}

/// Batch 493: a group's rows. Inline (`limit` set) it shows the first rows under a header and a
/// Show All row when there are more; pushed (`limit` nil) it shows every row, no header.
/// The server returns no page cursor, so Show All lists what the one search already returned.
struct SearchGroupSection: View {
    let group: SearchShowAll
    var limit: Int?
    let bottomInset: CGFloat
    var onShowAll: () -> Void = {}

    @Environment(LibraryViewModel.self) private var libraryViewModel
    @Environment(PlayerViewModel.self) private var playerViewModel

    private var count: Int {
        switch group {
        case .authors: return libraryViewModel.searchAuthors.count
        case .narrators: return libraryViewModel.searchNarrators.count
        case .genres: return libraryViewModel.searchGenres.count
        case .tags: return libraryViewModel.searchTags.count
        case .episodes: return libraryViewModel.searchEpisodes.count
        }
    }

    private var showAllLabel: Text {
        switch group {
        case .authors: return Text("Show all authors")
        case .narrators: return Text("Show all narrators")
        case .genres: return Text("Show all genres")
        case .tags: return Text("Show all tags")
        case .episodes: return Text("Show all episodes")
        }
    }

    private var cap: Int { limit ?? Int.max }

    var body: some View {
        if count > 0 {
            if limit != nil {
                RetroSectionHeader(title: group.title)
                    .padding(.top, Space.l)
                    .padding(.bottom, 4)
            }
            rows
            if limit != nil, count > cap {
                Button(action: onShowAll) {
                    HStack {
                        Text("Show All")
                            .foregroundStyle(Color.shelfAmberText)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color.shelfMuted)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showAllLabel)
                Divider().overlay(Color.shelfMuted.opacity(0.2))
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        switch group {
        case .authors, .narrators:
            let isAuthor = group == .authors
            let all = isAuthor ? libraryViewModel.searchAuthors : libraryViewModel.searchNarrators
            ForEach(SearchGroupDisplay.inline(all, limit: cap).shown, id: \.self) { person in
                if isAuthor, let id = person.id {
                    LibraryRouteLink(.author(NamedEntity(id: id, name: person.name)), bottomInset: bottomInset) {
                        SearchPersonRow(person: person, isAuthor: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    LibraryRouteLink(.narrator(person.name), bottomInset: bottomInset) {
                        SearchPersonRow(person: person, isAuthor: false)
                    }
                    .buttonStyle(.plain)
                }
                Divider().overlay(Color.shelfMuted.opacity(0.2))
            }
        case .genres, .tags:
            let isTag = group == .tags
            let all = isTag ? libraryViewModel.searchTags : libraryViewModel.searchGenres
            ForEach(SearchGroupDisplay.inline(all, limit: cap).shown, id: \.self) { facet in
                LibraryRouteLink(isTag ? .tag(facet.name) : .genre(facet.name), bottomInset: bottomInset) {
                    SearchFacetRow(facet: facet, isTag: isTag, countsShows: libraryViewModel.isPodcastLibrary)
                }
                .buttonStyle(.plain)
                Divider().overlay(Color.shelfMuted.opacity(0.2))
            }
        case .episodes:
            ForEach(SearchGroupDisplay.inline(libraryViewModel.searchEpisodes, limit: cap).shown) { match in
                Button {
                    Task { await playerViewModel.startPlaybackOfferingUndo(for: match.item, episode: match.episode) }
                } label: {
                    SearchEpisodeRow(match: match)
                }
                .buttonStyle(.plain)
                Divider().overlay(Color.shelfMuted.opacity(0.2))
            }
        }
    }
}

/// Batch 493: the page behind a group's Show All row.
struct SearchShowAllView: View {
    let group: SearchShowAll
    let bottomInset: CGFloat

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                SearchGroupSection(group: group, limit: nil, bottomInset: bottomInset)
            }
            .padding(.horizontal, Space.pageH)
            .padding(.vertical, 12)
            .padding(.bottom, bottomInset)
        }
        .background(Color.shelfBackground.ignoresSafeArea())
        .navigationTitle(Text(group.title))
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Shared search (Batch 496, REVIEW 2026-11-11 N6)

/// Batch 496 (N6): what Library search renders (books or shows, the 50-match note, episodes,
/// authors, narrators, genres and tags with Show All, and the offline / unreachable states),
/// extracted from `LibraryView` so the iOS 26 Search tab shows the same thing. It reads the one
/// result set on `LibraryViewModel`; the host owns the field and the Show All push.
struct LibrarySearchResultsView: View {
    @Binding var searchText: String
    var bottomInset: CGFloat = 0
    /// iPhone Duo (§3): Library's detail column at regular width. Nil pushes Book Detail.
    var detailSelection: Binding<LibraryItem?>? = nil
    let onShowAll: (SearchShowAll) -> Void

    @Environment(LibraryViewModel.self) private var libraryViewModel

    var body: some View {
        // Critique 2026-10-05 (Library): rows are plain (cover, text, divider) like the list
        // layout's rows instead of each sitting in its own card (Fewer Containers).
        // Batch 490 (REVIEW 2026-11-11 L7): the previous results stay on screen while the
        // next keystroke's request runs; the spinner only shows when there's nothing yet.
        let hasAnyResult = !libraryViewModel.searchResults.isEmpty
            || !libraryViewModel.searchAuthors.isEmpty || !libraryViewModel.searchNarrators.isEmpty
            || !libraryViewModel.searchGenres.isEmpty || !libraryViewModel.searchTags.isEmpty
            || !libraryViewModel.searchEpisodes.isEmpty
        LazyVStack(spacing: 0) {
            if libraryViewModel.isSearching && !hasAnyResult {
                LoadingView("Searching\u{2026}")
            } else if !hasAnyResult {
                searchEmptyState
            } else {
                searchStatusNote
                ForEach(libraryViewModel.searchResults) { item in
                    bookLink(item) {
                        SearchResultRow(item: item)
                    }
                    .buttonStyle(.plain)
                    // L4 (REVIEW_2026-08-20_UI_SECURITY.md): this was the only book-
                    // listing surface with no context menu and no swipe actions —
                    // search is exactly where "found it, queue it" is the intent.
                    .bookContextMenu(item)
                    Divider().overlay(Color.shelfMuted.opacity(0.2))
                    // Batch 490 (REVIEW 2026-11-11 L1): the old note here said the search
                    // endpoint couldn't be limited or paged. It takes `limit` (ABS's
                    // `LibraryController.search`: `req.query.limit || 12`), so the request now
                    // asks for `AudiobookshelfAPI.searchResultLimit` (50). It still has no
                    // page cursor, so there's no "load more" here.
                }
                // Batch 493 (L1): ABS passes `limit` straight to the query with no cap, but a
                // longer list is better narrowed than scrolled, so a full page says so.
                if SearchGroupDisplay.booksHitLimit(libraryViewModel.searchResults.count, limit: AudiobookshelfAPI.searchResultLimit),
                   !libraryViewModel.searchIsLocal, !libraryViewModel.searchFailed {
                    Typo.supporting(Text("Showing the first \(AudiobookshelfAPI.searchResultLimit) matches. Search for something more specific to narrow them."))
                        .foregroundStyle(Color.shelfMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
                // Batch 493: a podcast library's matching episodes, under the shows.
                SearchGroupSection(group: .episodes, limit: SearchGroupDisplay.inlineLimit,
                                   bottomInset: bottomInset) { onShowAll(.episodes) }
                SearchGroupSection(group: .authors, limit: SearchGroupDisplay.inlineLimit,
                                   bottomInset: bottomInset) { onShowAll(.authors) }
                SearchGroupSection(group: .narrators, limit: SearchGroupDisplay.inlineLimit,
                                   bottomInset: bottomInset) { onShowAll(.narrators) }
                // Batch 492 (REVIEW 2026-11-11 L1): Genres and Tags open the same filtered books page.
                SearchGroupSection(group: .genres, limit: SearchGroupDisplay.inlineLimit,
                                   bottomInset: bottomInset) { onShowAll(.genres) }
                SearchGroupSection(group: .tags, limit: SearchGroupDisplay.inlineLimit,
                                   bottomInset: bottomInset) { onShowAll(.tags) }
            }
        }
        .padding(.horizontal, Space.pageH)
        .padding(.vertical, 12)
        .padding(.bottom, bottomInset)
    }

    /// iPhone Duo (§3): a book's link. In the inner display's split view (`detailSelection`
    /// set) it puts the book in the detail column; otherwise it pushes Book Detail.
    @ViewBuilder
    private func bookLink<Label: View>(_ item: LibraryItem, @ViewBuilder label: () -> Label) -> some View {
        if let detailSelection {
            Button { detailSelection.wrappedValue = item } label: { label() }
                .accessibilityAddTraits(detailSelection.wrappedValue?.id == item.id ? .isSelected : [])
        } else {
            NavigationLink(destination: BookDetailView(item: item)) { label() }
        }
    }

    /// Critique 2026-10-05 (Library): three different situations used to render as "No
    /// results": nothing matched, the server couldn't be reached, and the device was
    /// offline. They are different, and only one of them is fixed by a different search term.
    @ViewBuilder
    private var searchEmptyState: some View {
        if libraryViewModel.searchFailed {
            EmptyStateView(
                icon: "wifi.exclamationmark",
                title: LocalizedStringResource("Couldn\u{2019}t reach your server"),
                subtitle: LocalizedStringResource("Search needs your server. No downloaded books match either."),
                actionTitle: LocalizedStringResource("Retry"),
                action: { Task { await libraryViewModel.search() } }
            )
        } else if libraryViewModel.searchIsLocal {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "No downloaded matches",
                subtitle: "You\u{2019}re offline, so only downloaded books are searched.",
                actionTitle: "Clear Search",
                action: { searchText = "" }
            )
        } else {
            EmptyStateView(
                icon: "magnifyingglass",
                title: "No results",
                subtitle: "Try a different search term",
                actionTitle: "Clear Search",
                action: { searchText = "" }
            )
        }
    }

    /// One quiet line above results that came from the downloaded books on this device
    /// rather than the server (offline), with Retry when the server request itself failed.
    @ViewBuilder
    private var searchStatusNote: some View {
        if libraryViewModel.searchFailed || libraryViewModel.searchIsLocal {
            HStack(spacing: 8) {
                Typo.supporting(Text(libraryViewModel.searchFailed
                    ? "Couldn\u{2019}t reach your server. Showing downloaded matches."
                    : "Offline. Searching downloaded books only."))
                    .foregroundStyle(Color.shelfMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if libraryViewModel.searchFailed {
                    Button("Retry") { Task { await libraryViewModel.search() } }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.shelfAmberText)
                        .frame(minHeight: 44)
                }
            }
            .padding(.bottom, 4)
        }
    }
}

/// Batch 490 (REVIEW 2026-11-11 L7) / Batch 496 (N6): the recent Titles searches under an empty
/// field, each filling the field through `searchCompletion`, with Clear. Shared by Library's
/// field and the Search tab's, which record to the same per-account list.
struct RecentSearchSuggestionRows: View {
    @Binding var recentSearches: [String]

    var body: some View {
        if !recentSearches.isEmpty {
            Section {
                ForEach(recentSearches, id: \.self) { query in
                    Label {
                        Text(verbatim: query)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .searchCompletion(query)
                }
                Button {
                    recentSearches = RecentLibrarySearches.clear()
                } label: {
                    Text("Clear")
                        .foregroundStyle(Color.shelfAmberText)
                }
                .accessibilityLabel(Text("Clear recent searches"))
            } header: {
                Text("Recent searches")
            }
        }
    }
}
