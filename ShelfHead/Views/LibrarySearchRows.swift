// Library search rows: books, authors/narrators, genres/tags and podcast episodes.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

// MARK: - Search Result Row

struct SearchResultRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: LibraryItem
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(LibraryViewModel.self) private var libraryViewModel

    // Critique 2026-10-05 (Library): the row read only the (often absent) progress on the
    // search payload, so a finished book showed nothing. Same resolution as the list rows.
    private var isFinished: Bool { libraryViewModel.progressFor(itemId: item.id)?.isFinished ?? item.isFinished }
    private var progress: Double { item.shownProgress(libraryViewModel.progressFor(itemId: item.id)) }  // Batch 497 (L12)

    /// UI-7: previously this row had no `accessibilityElement` at all, so VoiceOver
    /// emitted a separate, unlabelled stop for the cover image plus a separate stop for
    /// `CircularProgressView`'s own (also unlabelled, 8pt-and-unreadable-anyway) percent
    /// text — title, author, duration, and progress read as four-plus disconnected
    /// elements instead of one describable row.
    private var rowA11yLabel: String {
        var parts = [item.title, item.authorName]
        if playerViewModel.currentBook?.id == item.id {
            parts.append(playerViewModel.isPlaying
                ? String(localized: "now playing", comment: "VoiceOver fragment in a book row's label: this book is playing")
                : String(localized: "paused", comment: "VoiceOver fragment in a book row's label: this book is paused"))
        }
        if item.duration > 0 { parts.append(item.duration.formattedDuration) }
        if isFinished {
            parts.append(String(localized: "finished", comment: "VoiceOver fragment in a book row's label: the book is finished"))
        } else if progress > 0 {
            parts.append(String(localized: "\(Int(progress * 100)) percent through", comment: "VoiceOver fragment in a book row's label; %lld is the listening progress percentage"))
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CoverImageView(itemId: item.id, width: 56, height: 56)
                .overlay {
                    if playerViewModel.currentBook?.id == item.id {
                        ZStack {
                            Color.black.opacity(0.3)
                            EqualizerBadge(animating: playerViewModel.isPlaying, color: Color.onAccent)
                                .padding(7)
                                .background(Color.shelfAmber, in: Circle())
                                .scaleEffect(0.8)
                        }
                        // U10 (REVIEW_2026-08-20_UI_SECURITY.md): raw 8pt radius → `Radius.chip`.
                        .clipShape(RoundedRectangle(cornerRadius: Radius.chip))
                        .allowsHitTesting(false)
                    }
                }

            VStack(alignment: .leading, spacing: 4) {
                // Batch 218 (R9): was its own `.subheadline.weight(.medium))`
                // spelling of "book title in a row" — one of the five `Typo
                // .rowTitle`'s own doc comment lists as the review's unification
                // target. Now shares that token with `HomeView`'s rows.
                Typo.rowTitle(Text(item.title))
                    .foregroundStyle(Color.shelfCream)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)   // Polish pass (J3-9)

                Typo.rowSubtitle(Text(item.authorName))
                    .foregroundStyle(Color.shelfMuted)
                    .lineLimit(1)

                if item.duration > 0 {
                    Typo.fine(Text(item.duration.formattedDuration))
                        .foregroundStyle(Color.shelfMuted)
                }
            }

            Spacer()

            if isFinished {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.shelfAccent)
            } else if progress > 0 {
                CircularProgressView(progress: progress)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowA11yLabel)
    }
}

/// Batch 490 (REVIEW 2026-11-11 L1): one author or narrator match in Library search. Same
/// plain-row shape as `SearchResultRow`, with a symbol where the cover would be; one
/// VoiceOver element that reads as a link.
struct SearchPersonRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let person: AudiobookshelfAPI.SearchGroups.Person
    let isAuthor: Bool

    /// "1 book" / "12 books"; nil when the server sent no count. Pure.
    nonisolated static func bookCountText(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count == 1
            ? String(localized: "1 book", comment: "Library search: an author or narrator with one book")
            : String(localized: "\(count.formatted()) books", comment: "Library search: an author's or narrator's book count; %@ is a number such as 12")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isAuthor ? "person.fill" : "mic.fill")
                .font(.title3)
                .foregroundStyle(Color.shelfMuted)
                .frame(width: 56, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Typo.rowTitle(Text(verbatim: person.name))
                    .foregroundStyle(Color.shelfCream)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                if let count = Self.bookCountText(person.numBooks) {
                    Typo.fine(Text(verbatim: count))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.shelfMuted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [person.name, Self.bookCountText(person.numBooks)].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityHint(isAuthor ? Text("Opens this author’s books") : Text("Opens this narrator’s books"))
    }
}

/// Batch 492 (REVIEW 2026-11-11 L1): one genre or tag match in Library search, the same plain
/// row as `SearchPersonRow`.
struct SearchFacetRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let facet: AudiobookshelfAPI.SearchGroups.Facet
    let isTag: Bool
    /// A podcast library's count would be shows, which the book-count phrase would misname.
    var countsShows = false

    var body: some View {
        let count = countsShows ? nil : SearchPersonRow.bookCountText(facet.numItems)
        HStack(spacing: 12) {
            Image(systemName: isTag ? "tag.fill" : "theatermasks.fill")
                .font(.title3)
                .foregroundStyle(Color.shelfMuted)
                .frame(width: 56, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Typo.rowTitle(Text(verbatim: facet.name))
                    .foregroundStyle(Color.shelfCream)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                if let count {
                    Typo.fine(Text(verbatim: count))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.shelfMuted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [facet.name, count].compactMap { $0 }.joined(separator: ", ")))
        .accessibilityHint(isTag ? Text("Opens the books with this tag") : Text("Opens the books in this genre"))
    }
}

/// Batch 493: one matching podcast episode in a podcast library's search. Tapping plays it.
struct SearchEpisodeRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let match: AudiobookshelfAPI.SearchGroups.EpisodeMatch

    private var subtitle: String {
        [match.item.title, match.episode.publishedDate?.formatted(date: .abbreviated, time: .omitted)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    var body: some View {
        let title = (match.episode.title ?? "").isEmpty ? match.item.title : (match.episode.title ?? "")
        HStack(spacing: 12) {
            CoverImageView(itemId: match.item.id, width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Typo.rowTitle(Text(verbatim: title))
                    .foregroundStyle(Color.shelfCream)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                Typo.fine(Text(verbatim: subtitle))
                    .foregroundStyle(Color.shelfMuted)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
            Spacer()
            Image(systemName: "play.circle")
                .font(.title3)
                .foregroundStyle(Color.shelfMuted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [title, subtitle].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityHint(Text("Plays this episode"))
        .accessibilityAddTraits(.isButton)
    }
}
