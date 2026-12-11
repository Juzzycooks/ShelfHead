// `LibraryView`'s search results, suggestions and Ask results.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

extension LibraryView {
    // MARK: - Search Results

    /// Batch 496 (REVIEW 2026-11-11 N6): the results moved into `LibrarySearchResultsView`, which
    /// the iOS 26 Search tab renders too.
    var searchResultsView: some View {
        LibrarySearchResultsView(searchText: $searchText, bottomInset: bottomInset,
                                 detailSelection: detailSelection) { showAllGroup = $0 }
    }

    /// Batch 490 (REVIEW 2026-11-11 L7): the rows under an empty search field. Books only (the
    /// other modes filter their own list as you type). Each row fills the field through
    /// `searchCompletion`; Clear has none, so it isn't a completion, just a button.
    @ViewBuilder
    var searchSuggestionRows: some View {
        if browseMode == .books, searchText.isEmpty {
            if searchScope == .ask {
                Section("Try asking") {
                    ForEach(RecentLibrarySearches.askExamples, id: \.self) { example in
                        Label {
                            Text(verbatim: example)
                        } icon: {
                            Image(systemName: "sparkles")
                        }
                        .searchCompletion(example)
                    }
                }
            } else {
                // Batch 496 (N6): shared with the iOS 26 Search tab.
                RecentSearchSuggestionRows(recentSearches: $recentSearches)
            }
        }
    }

    /// Batch 445: starts an Ask search for the current text. Local: only the snapshot fetch touches the server.
    func runAskIfNeeded() {
        guard browseMode == .books, searchScope == .ask,
              !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let libraryId = libraryViewModel.selectedLibrary?.id else { return }
        let text = searchText
        let viewModel = libraryViewModel
        Task {
            await moodSearch.ask(text, libraryId: libraryId) { item in
                viewModel.progressFor(itemId: item.id) ?? item.mediaProgress
            }
        }
    }

    /// Batch 445: results of an Ask search, as a plain book list with a one-line reason per book.
    @ViewBuilder
    var askResultsView: some View {
        LazyVStack(spacing: 0) {
            if moodSearch.phase == .searching {
                LoadingView("Searching\u{2026}")
            } else if moodSearch.phase == .failed {
                EmptyStateView(
                    icon: "wifi.exclamationmark",
                    title: LocalizedStringResource("Couldn\u{2019}t load your library"),
                    subtitle: LocalizedStringResource("Ask reads every book in your library, which needs your server."),
                    actionTitle: LocalizedStringResource("Retry"),
                    action: { runAskIfNeeded() }
                )
            } else if moodSearch.answeredText != searchText || moodSearch.phase == .idle {
                ContentUnavailableView(
                    String(localized: "Ask Your Library", comment: "Ask search: title before a question is sent"),
                    systemImage: "sparkles",
                    description: Text("Describe what you feel like, then tap Search. For example \u{201C}something cosy under 8 hours\u{201D}."))
            } else if moodSearch.matches.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                if let understood = moodSearch.understood {
                    let summary = MoodReasonText.understood(understood)
                    if !summary.isEmpty {
                        Typo.fine(Text(verbatim: summary))
                            .foregroundStyle(Color.shelfMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 4)
                    }
                }
                // Batch 490 (REVIEW 2026-11-11 E6): Ask reads at most `snapshotCap` books;
                // say so rather than imply the whole library was checked. Same string as
                // the smart-filter note.
                if moodSearch.snapshotIsPartial {
                    Typo.fine(Text("Checked the first \(MoodSearchViewModel.snapshotCap) books only"))
                        .foregroundStyle(Color.shelfMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 4)
                }
                ForEach(moodSearch.matches) { match in
                    bookLink(match.item) {
                        MoodResultRow(match: match)
                    }
                    .buttonStyle(.plain)
                    .bookContextMenu(match.item)
                    Divider().overlay(Color.shelfMuted.opacity(0.2))
                }
            }
        }
        .padding(.horizontal, Space.pageH)
        .padding(.vertical, 12)
        .padding(.bottom, bottomInset)
    }

    /// Batch 496 (REVIEW 2026-11-11 N6): both search fields share the view model's one result
    /// set. Back on Library, re-run Library's own Titles query when the Search tab's replaced it.
    func resyncSharedSearch() {
        recentSearches = RecentLibrarySearches.load()   // the Search tab records to the same list
        guard browseMode == .books, searchScope == .titles,
              LibrarySharedSearch.needsRerun(fieldText: searchText, viewModelQuery: libraryViewModel.searchQuery)
        else { return }
        searchTask?.cancel()
        libraryViewModel.searchQuery = searchText
        Task { await libraryViewModel.search() }
    }
}
