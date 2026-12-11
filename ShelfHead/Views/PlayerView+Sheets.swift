import SwiftUI

// N-5 (REVIEW_2026-09-14_DESIGN.md): split out of `PlayerView.swift`. Structural only —
// all four sheets below are verbatim what lived at the bottom of that file. These are the
// modal surfaces the full player presents: the chapter list, bookmarks, the Up Next queue
// and the playback-speed picker.

// MARK: - Chapter List Sheet

struct ChapterListSheet: View {
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(\.dismiss) private var dismiss
    // R1 (REVIEW_2026-09-04_UI.md): drives the initial scroll position; set in .task
    // rather than the old ScrollViewReader + .onAppear, which fired before the
    // LazyVStack's rows existed and silently no-op'd.
    @State private var scrolledChapterId: Int?
    /// Whether the index column beside each title is shown at all (Pass 3 item 1,
    /// REVIEW_2026-09-04_UI.md — see the row for what it's for).
    ///
    /// Item 10 (REVIEW-2026-09-09.md): this used to be a `let` inside the `ScrollView`'s
    /// builder. Computed once per *render* is not the same as computed once per chapter
    /// list, and this sheet re-renders on every playback tick (the current-chapter
    /// highlight has to move) — so `titlesAreSelfNumbered`, which trims and lowercases
    /// every title in the book, was re-scanning an 80+ entry list twice a second for an
    /// answer that can only change when the book does. `@State` set from the `.task`
    /// below is that same answer, computed when the list it describes actually changes.
    /// Defaults to true so the first frame matches an unnumbered book (the common case);
    /// the `.task` corrects it before the sheet has finished presenting.
    @State private var showsIndex = true

    /// Batch 490 (REVIEW 2026-11-11 F23): a chapter that ends at or before the current
    /// chapter's start has been listened past. Nil current chapter → nothing is. Pure.
    static func isPlayed(chapterEnd: Double, currentChapterStart: Double?) -> Bool {
        guard let currentChapterStart else { return false }
        return chapterEnd <= currentChapterStart + 0.5
    }

    /// Batch 490 (F23): the current row's "12:04 left" — media time divided by speed, the
    /// same wall-clock figure as the mini player's. Pure.
    static func timeLeftText(chapterEnd: Double, currentTime: Double, rate: Double) -> String {
        let left = max(0, chapterEnd - currentTime) / max(rate, 0.1)
        return String(localized: "\(left.formattedTime) left", comment: "Chapter list: time left in the current chapter, e.g. 12:04 left")
    }

    /// Item 11 (REVIEW-2026-09-09-REMAINING.md): how many of this book's chapters the
    /// server sent in a shape the client couldn't use, and which were therefore dropped
    /// during decoding rather than failing the whole book/session.
    ///
    /// Resolved the same way `PlayerViewModel.chapters` resolves the list itself — the
    /// live session's own count while a session exists, the current book's otherwise —
    /// so the note always describes the list actually being shown. Read straight off
    /// `AudioPlayerService.shared` because the view model's `playerService` is private;
    /// this sheet already re-renders on every playback tick, so the extra observed read
    /// costs nothing it wasn't already paying.
    /// Batch 427 (Section E): the loaded book as the chapter suggester sees it, with whether
    /// to offer it and whether chapters made on this device are in effect. Set from `.task`
    /// (it reads the manifest and transcript meta) whenever the chapter list changes.
    @State private var suggestionContext: ChapterSuggestionContext?
    @State private var suggestionOffered = false
    @State private var overrideApplied = false
    @State private var confirmReset = false

    private var droppedChapterCount: Int {
        if let session = AudioPlayerService.shared.currentSession {
            return session.droppedChapterCount
        }
        return playerViewModel.currentBook?.droppedChapterCount ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.shelfBackground.ignoresSafeArea()

                // S2 (REVIEW_2026-09-04_UI.md): a book with no chapter markers otherwise
                // rendered a blank sheet — an empty LazyVStack inside an empty ScrollView.
                if playerViewModel.chapters.isEmpty {
                    // Item 11: when every chapter was dropped by the tolerant decode,
                    // say so in place of the usual "no chapter markers" line — the book
                    // does have chapters, they just couldn't be read.
                    VStack(spacing: 0) {
                        EmptyStateView(
                            icon: "list.bullet",
                            title: LocalizedStringResource("No chapters"),
                            subtitle: Chapter.droppedChapterNote(count: droppedChapterCount).map(LocalizedStringResource.verbatim)
                                ?? LocalizedStringResource("This book doesn\u{2019}t include chapter markers.", comment: "Empty state in the chapter list for a book with no chapters")
                        )
                        suggestionFooter
                            .padding(.bottom, Space.l)
                    }
                } else {
                ScrollView {
                    // Item 10 (REVIEW-2026-09-09.md): resolved once for the whole list
                    // instead of once per row. `isCurrentChapter(chapter)` was called
                    // three times inside every row's body (icon, title colour, row
                    // tint), and each call re-resolved the current chapter from the
                    // player — so a 90-chapter book paid ~270 resolutions per tick to
                    // decide one highlighted row. One `Int?` compared per row does the
                    // same job. (`PlayerViewModel` now memoises the resolution itself,
                    // which is the other half of the same fix.)
                    let currentChapterId = playerViewModel.currentChapter?.id
                    // Batch 490 (REVIEW 2026-11-11 F23): chapters before the current one
                    // are dimmed as played. Keyed off the current chapter, not the clock, so
                    // it changes only at a chapter boundary.
                    let currentChapterStart = playerViewModel.currentChapter?.start

                    LazyVStack(spacing: 0) {
                        ForEach(Array(playerViewModel.chapters.enumerated()), id: \.element.id) { position, chapter in
                            let isCurrent = chapter.id == currentChapterId
                            let isPlayed = !isCurrent && Self.isPlayed(chapterEnd: chapter.end,
                                                                       currentChapterStart: currentChapterStart)
                            Button {
                                // S8 (REVIEW_2026-09-04_UI.md)
                                Haptics.selection()
                                playerViewModel.seekToChapter(chapter)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    if isCurrent {
                                        Typo.supporting(Image(systemName: "speaker.wave.2.fill")
                                            .foregroundStyle(Color.shelfAmberText))
                                            .frame(width: 20)
                                    } else if showsIndex {
                                        // Pass 3 item 1 (REVIEW_2026-09-04_UI.md): the
                                        // index column beside a self-numbered title read
                                        // "65  63. Something Incredibly Questionable" —
                                        // the array index and the author's numbering
                                        // arguing a column apart, the same contradiction
                                        // G3 removed from the full player's chapter
                                        // caption. The row carries no explicit
                                        // accessibility label — VoiceOver composes one
                                        // from the children — so dropping the Text drops
                                        // the index from the spoken row too, which keeps
                                        // the two readings in step without a second code
                                        // path.
                                        Typo.fine(Text("\(position + 1)"), weight: .medium)
                                            .foregroundStyle(Color.shelfMuted)
                                            .frame(width: 20)
                                    } else {
                                        // Hold the gutter open so titles still line up
                                        // with the now-playing row's speaker icon, and
                                        // the divider's 48pt leading inset still lands
                                        // under the title rather than beside it.
                                        Color.clear.frame(width: 20, height: 1)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        // Same chapter name as the caption, bookmarks and
                                        // Jump back (critique 2026-10-05, third run).
                                        Typo.rowTitle(Text(PlayerView.displayChapterTitle(chapter.title)))
                                            .foregroundStyle(isCurrent ? Color.shelfAmberText
                                                             : (isPlayed ? Color.shelfMuted : Color.shelfCream))
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        if isCurrent {
                                            // Batch 490 (F23): time left, its own view so
                                            // only this line follows the clock.
                                            ChapterTimeLeftLine(chapterEnd: chapter.end)
                                        } else {
                                            Typo.fine(Text((chapter.end - chapter.start).formattedDuration))
                                                .foregroundStyle(Color.shelfMuted)
                                        }
                                    }

                                    Spacer()

                                    Typo.figure(Text(chapter.start.formattedTime))
                                        .foregroundStyle(Color.shelfMuted)
                                }
                                .padding(.vertical, 12)
                                // P-6: `Space.l` is 16 — same value, named role.
                                .padding(.horizontal, Space.l)
                                .background(isCurrent ? Color.shelfAmber.opacity(0.06) : Color.clear)
                            }
                            .id(chapter.id)
                            // Critique 2026-10-06 (harden): the current row was marked only by
                            // an unlabelled speaker glyph; VoiceOver now hears it as selected.
                            .accessibilityLabel(isCurrent
                                ? String(localized: "Now playing, \(PlayerView.displayChapterTitle(chapter.title))", comment: "VoiceOver label for the current row in the chapter list. %@ is the chapter title")
                                : PlayerView.displayChapterTitle(chapter.title))
                            .accessibilityValue(isPlayed
                                ? String(localized: "\((chapter.end - chapter.start).formattedDuration), played", comment: "VoiceOver value for a chapter-list row already listened past. %@ is the chapter's length")
                                : (chapter.end - chapter.start).formattedDuration)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])

                            Divider()
                                .background(Color.shelfSurface)
                                .padding(.leading, 48)
                        }
                    }
                    // S6 (REVIEW_2026-09-04_UI.md): style the flat scroll list as one
                    // inset card, matching the List-based Bookmarks/Up Next surfaces,
                    // instead of rows sitting directly on shelfBackground. clipShape
                    // after the background keeps the current-chapter row tint from
                    // spilling past the card's rounded corners.
                    .background(Color.shelfCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    // P-6: `Space.l` is 16 — same value, named role.
                    .padding(.horizontal, Space.l)
                    .padding(.vertical, 12)
                    .scrollTargetLayout()

                    // Item 11: one quiet caption under the list when some of the book's
                    // chapters couldn't be read from the server, in the same
                    // `.caption2` + `shelfMuted` styling the rows' own secondary text
                    // uses. Outside `.scrollTargetLayout()` so it never becomes a scroll
                    // target for `.scrollPosition(id:)`.
                    if let note = Chapter.droppedChapterNote(count: droppedChapterCount) {
                        Typo.fine(Text(note))
                            .foregroundStyle(Color.shelfMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            // P-6: `Space.xl` is 20 — same value, named role. (The card
                            // above insets by 16 and its rows by another 16; this caption
                            // sits outside the card and deliberately splits the
                            // difference, so it is not `Space.l`.)
                            .padding(.horizontal, Space.xl)
                            .padding(.bottom, 16)
                    }

                    suggestionFooter
                        .padding(.bottom, Space.l)
                }
                .scrollPosition(id: $scrolledChapterId, anchor: .top)
                // R1 (REVIEW_2026-09-04_UI.md): .task runs after the first layout
                // pass, unlike .onAppear, which fired before the LazyVStack's rows
                // existed and made `proxy.scrollTo` a silent no-op.
                //
                // Anchor is `.top`, not `.center`, on purpose: the position is
                // resolved while the sheet is still sizing, against a frame taller
                // than the `.medium` detent it settles at. Rendered on the simulator,
                // `.center` left the current chapter just *above* the visible list;
                // `.top` lands it a few rows down with the previous chapters above
                // and the next ones below, which is the layout we want anyway.
                //
                // Item 10 (REVIEW-2026-09-09.md): keyed on the chapter list (via
                // `PlayerViewModel.ChapterListSignature`, an O(1) Equatable stand-in for
                // the array itself) so `showsIndex` is recomputed if the list is ever
                // swapped underneath an open sheet — an auto-advance into the next book
                // — rather than only on first appearance. On first appearance this runs
                // exactly when the un-keyed version did.
                .task(id: PlayerViewModel.ChapterListSignature(playerViewModel.chapters)) {
                    showsIndex = !Chapter.titlesAreSelfNumbered(playerViewModel.chapters.map(\.title))
                    scrolledChapterId = playerViewModel.currentChapter?.id
                }
                }
            }
            .task(id: PlayerViewModel.ChapterListSignature(playerViewModel.chapters)) {
                refreshSuggestionState()
            }
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            // HIG audit 2026-09-17 L17: monochrome toolbar icons (see View.monochromeToolbarItem)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }   // LG-3
                        .monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)   // iPhone Duo (§2)
            }
        }
    }

    // MARK: Chapters made on this device (Batch 427, Section E)

    private func refreshSuggestionState() {
        guard let context = ChapterSuggestionContext.make(playerViewModel: playerViewModel) else {
            suggestionContext = nil; suggestionOffered = false; overrideApplied = false
            return
        }
        suggestionContext = context
        suggestionOffered = context.isOffered
        overrideApplied = ChapterOverrideStore.isApplied(itemId: context.itemId, server: context.serverChapters)
    }

    /// Under the list (and in the empty state): "Suggest Chapters…" for a book whose chapters
    /// are missing or useless, or, once chapters made on this iPhone are in effect, a note
    /// with a way back to the book's own.
    @ViewBuilder
    private var suggestionFooter: some View {
        if let context = suggestionContext {
            if overrideApplied {
                VStack(alignment: .leading, spacing: 8) {
                    Typo.supporting(Text("Chapters made on this iPhone"))
                        .foregroundStyle(Color.shelfMuted)
                    if suggestionOffered {
                        NavigationLink {
                            ChapterSuggestionsView(context: context)
                        } label: {
                            Label("Suggest Again…", systemImage: "wand.and.stars")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .tint(Color.shelfAmberText)
                    }
                    Button {
                        confirmReset = true
                    } label: {
                        Text("Use the Book\u{2019}s Chapters")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .tint(Color.shelfAmberText)
                }
                .padding(.horizontal, Space.xl)
                .confirmationDialog("Use the book\u{2019}s own chapters?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Use the Book\u{2019}s Chapters", role: .destructive) {
                        Haptics.selection()
                        ChapterOverrideStore.delete(itemId: context.itemId)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The chapters made on this iPhone will be removed.")
                }
            } else if suggestionOffered {
                NavigationLink {
                    ChapterSuggestionsView(context: context)
                } label: {
                    Label("Suggest Chapters…", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(Color.shelfAmberText)
                .padding(.horizontal, Space.xl)
                .accessibilityHint("Finds chapter breaks from pauses and spoken chapter titles. Saved on this iPhone only.")
            }
        }
    }
}

// MARK: - Bookmarks Sheet

struct BookmarksSheet: View {
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var isAdding = false
    // Batch 505 (scan 2026-12-11 P1): the button saves at once, so there's no title prompt
    // any more (it cost four steps for a titled bookmark). The confirmation toast below offers
    // "Add Title", which opens the Edit Bookmark sheet on the new row.
    @State private var addedMessage: String?
    /// Batch 509: why a save from this sheet was refused (shown as an error toast in the sheet).
    @State private var addFailedMessage: String?
    @State private var addedBookmark: AudioBookmark?
    // S5 (REVIEW_2026-09-04_UI.md): the bookmark currently being renamed from this
    // sheet's context menu / swipe action.
    @State private var editingBookmark: AudioBookmark?
    @State private var editNoteText = ""
    // Local free-text note (not the server `title`), edited alongside it below.
    @State private var editNoteBody = ""
    @State private var notesStore = BookmarkNotesStore.shared
    @State private var exportPayload: SharePayload?
    // Critique 2026-10-06 (harden): delete used to be immediate and final here (context menu
    // and a full-swipe `.onDelete`). Same Undo as Book Detail's sheet and All Bookmarks.
    @State private var bookmarkUndo = BookmarkDeleteUndo()
    // Critique 2026-10-06 (harden): Edit Bookmark's Save waits for the result; a failure
    // keeps the sheet open with this message.
    @State private var editSaveError: String?
    @State private var isSavingEdit = false
    // Y2 (REVIEW_2026-09-04_UI.md): lets the presenter turn a bookmark's note into a
    // Quote share card; nil (the default) means the presenter doesn't support it, so
    // existing callers of `BookmarksSheet()` keep working with no behaviour change.
    var onShareNote: ((AudioBookmark) -> Void)? = nil

    // R9 (REVIEW_2026-09-04_UI.md): the button behind this sheet shows chapter-relative
    // time once chapter data exists (pass 1 made the scrubber chapter-relative) — this
    // label keeps the sheet from disagreeing with that by showing whole-book time.

    static func momentLabel(time: Double, chapter: Chapter?) -> String {
        if let chapter {
            return String(localized: "\(momentTime(time: time, chapter: chapter)) · \(PlayerView.displayChapterTitle(chapter.title))",
                          comment: "A bookmark moment. First %@ is the time within the chapter, second the chapter title")
        }
        return time.formattedTime
    }

    /// Just the time half of `momentLabel` — chapter-relative when a chapter exists.
    static func momentTime(time: Double, chapter: Chapter?) -> String {
        if let chapter { return (time - chapter.start).formattedTime }
        return time.formattedTime
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.shelfBackground.ignoresSafeArea()

                VStack(spacing: 0) {
                    Button {
                        addBookmarkNow()
                    } label: {
                        HStack {
                            Image(systemName: "bookmark.fill")
                            // R9 (REVIEW_2026-09-04_UI.md): chapter-relative time to match the
                            // scrubber behind the sheet; the chapter title goes on its own line
                            // (rendered on one line it truncated to "63...." — render 102).
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Bookmark this moment · \(Self.momentTime(time: playerViewModel.currentTime, chapter: playerViewModel.currentChapter))")
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                if let chapter = playerViewModel.currentChapter {
                                    // Critique 2026-10-06 (clarify): "002" reads "Chapter 2", as in
                                    // the chapter list and the rows below.
                                    Typo.supporting(Text(PlayerView.displayChapterTitle(chapter.title)))
                                        .opacity(0.85)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            if isAdding { Spacer(); ProgressView().tint(Color.onAccent) }
                        }
                        .shelfButtonStyle()
                    }
                    .disabled(isAdding)
                    .accessibilityHint("Saves now. You can add a title afterwards.")
                    .padding(16)

                    // LS-9 (docs/design-review.md): a bookmarks list that's still empty
                    // because the fetch hasn't landed yet isn't the same thing as a
                    // confirmed "no bookmarks" — showing the empty state for that gap,
                    // even briefly, reads as "your saved moments are gone". A refresh
                    // (bookmarks already present) keeps showing the list rather than
                    // blanking it while it re-fetches.
                    if !playerViewModel.bookmarks.isEmpty {
                        List {
                            ForEach(playerViewModel.bookmarks) { bookmark in
                                Button {
                                    // S8 (REVIEW_2026-09-04_UI.md)
                                    Haptics.selection()
                                    playerViewModel.seekToBookmark(bookmark)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Typo.supporting(Image(systemName: "bookmark.fill")
                                            .foregroundStyle(Color.shelfAmberText))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Typo.rowTitle(Text(bookmark.title))
                                                .foregroundStyle(Color.shelfCream)
                                                .lineLimit(1)
                                            if let note = notesStore.note(for: bookmark), !note.isEmpty {
                                                Typo.supporting(Text(note))
                                                    .foregroundStyle(Color.shelfMuted)
                                                    .lineLimit(2)
                                            }
                                            // Critique 2026-10-06 (clarify): chapter-relative time and chapter name, the
                                            // same `momentLabel` the add button uses; rows showed whole-book time.
                                            Typo.figure(Text(Self.momentLabel(time: bookmark.time, chapter: playerViewModel.chapters.last(where: { $0.start <= bookmark.time }))))
                                                .lineLimit(1)
                                                .foregroundStyle(Color.shelfMuted)
                                        }
                                        Spacer()
                                    }
                                }
                                .listRowBackground(Color.shelfCard)
                                // S5 (REVIEW_2026-09-04_UI.md): renaming a bookmark's note
                                // was only reachable from Book Detail — mirror it here.
                                .contextMenu {
                                    Button {
                                        editingBookmark = bookmark
                                        editNoteText = bookmark.title
                                        editNoteBody = notesStore.note(for: bookmark) ?? ""
                                    } label: { Label(BookDetailView.editBookmarkTitle, systemImage: "pencil") }
                                    // Y2 (REVIEW_2026-09-04_UI.md): only offer this when there's
                                    // an actual note to quote and a presenter wired up for it.
                                    if !bookmark.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                       let onShareNote {
                                        Button {
                                            onShareNote(bookmark)
                                        } label: { Label("Share as Card", systemImage: "square.and.arrow.up") }
                                    }
                                    Button(role: .destructive) {
                                        deleteBookmark(bookmark)
                                    } label: { Label("Delete", systemImage: "trash") }
                                }
                                // Critique 2026-10-06 (harden): was `.onDelete`, whose full swipe
                                // deleted with no way back. An explicit action, no full swipe.
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        deleteBookmark(bookmark)
                                    } label: { Label("Delete", systemImage: "trash") }
                                }
                                // Critique 2026-10-06 (clarify, colorize): the same name as the
                                // long-press menu, and the accent darkened so the system's white
                                // label clears AA (raw amber was ≈2.2:1), as Library's swipes do.
                                .swipeActions(edge: .leading) {
                                    Button {
                                        editingBookmark = bookmark
                                        editNoteText = bookmark.title
                                        editNoteBody = notesStore.note(for: bookmark) ?? ""
                                    } label: { Label(BookDetailView.editBookmarkTitle, systemImage: "pencil") }
                                    .tint(LibrarySwipeTint.amber)
                                }
                            }
                        }
                        .scrollContentBackground(.hidden)
                    } else if playerViewModel.isLoadingBookmarks {
                        // Delayed so a fast server's round trip doesn't flash a spinner
                        // (same reveal timing as LS-12's `DelayedProgressView` sites).
                        DelayedProgressView(delay: .milliseconds(250)) {
                            LoadingView("Loading bookmarks…")
                        } placeholder: {
                            Color.clear
                        }
                    } else if playerViewModel.bookmarksLoadFailed {
                        // Polish pass (CR-2): a failed fetch is not "No bookmarks".
                        EmptyStateView(icon: "bookmark", title: LocalizedStringResource("Couldn’t load bookmarks"),
                                       subtitle: LocalizedStringResource("Check your connection and try again."),
                                       actionTitle: LocalizedStringResource("Retry")) {
                            Task { await playerViewModel.loadBookmarks() }
                        }
                    } else {
                        EmptyStateView(icon: "bookmark", title: LocalizedStringResource("No bookmarks"), subtitle: LocalizedStringResource("Saved moments will appear here"))
                    }
                }
            }
            // Critique 2026-10-06 (harden): the sheet hosts its own Undo toast, so it shows
            // above the sheet rather than behind it on the player.
            .bookmarkUndoToast(bookmarkUndo) { await playerViewModel.loadBookmarks() }
            // Batch 505 (P1): confirms the save inside the sheet (the player's own toast sits
            // behind it), with "Add Title" when the new row can be found. 6 s, and it persists
            // under VoiceOver, like the sheet's Undo toast (`toast(action:)`).
            .toast(message: $addFailedMessage, duration: 6)
            .toast(message: $addedMessage, style: .success, duration: 6,
                   action: addedBookmark.map { bookmark in
                       ToastAction(label: "Add Title") { openEditor(for: bookmark) }
                   })
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exportMarkdown()
                    } label: { Label("Export bookmarks", systemImage: "square.and.arrow.up") }   // iPhone Duo (§2): titled item
                        .monochromeToolbarItem()
                        // LS-9: nothing to export while the list is still loading either.
                        .disabled(playerViewModel.bookmarks.isEmpty || playerViewModel.isLoadingBookmarks)
                }
                .shelfVisibilityPriority(.low)
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()   // LG-3
                }
                .shelfVisibilityPriority(.high)
            }
            // S1 (REVIEW_2026-09-04_UI.md): keyed on the book id so a book change while
            // the sheet is open (auto-advance, Up Next) refetches instead of leaving
            // the previous book's bookmarks on screen.
            .task(id: playerViewModel.currentBook?.id) { await playerViewModel.loadBookmarks() }
            .sheet(item: $exportPayload) { payload in ActivityView(items: [payload.url]) }
            // CO-7 pilot (Batch 353): amber stays on the sheet's own controls (context-menu
            // glyphs, the loading spinner) via the inner tint; what's presented below (Edit
            // Bookmark) takes the outer neutral tint. See `systemChromeTint()`. (Batch 505:
            // the Add Bookmark alert that sat here is gone; the button saves at once.)
            .tint(Color.shelfAmberText)
            .systemChromeTint()
            // S5 (REVIEW_2026-09-04_UI.md), extended to a two-field sheet: an alert can't
            // comfortably hold both the server title and a longer local note.
            .sheet(item: $editingBookmark) { bookmark in
                NavigationStack {
                    Form {
                        Section("Title") {
                            TextField("Title", text: $editNoteText)
                        }
                        Section("Note") {
                            TextEditor(text: $editNoteBody)
                                .frame(minHeight: 100)
                        }
                        if let editSaveError {
                            Section {
                                Label {
                                    Typo.supporting(Text(editSaveError))
                                        .foregroundStyle(Color.shelfCream)
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(Color.shelfOrange)
                                }
                            }
                        }
                    }
                    .navigationTitle("Edit Bookmark")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            SheetCancelButton { editingBookmark = nil }.monochromeToolbarItem()   // iPhone Duo (§2)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            SheetConfirmButton(title: "Save") { saveEdit(bookmark) }
                                .disabled(isSavingEdit)
                        }
                        .shelfVisibilityPriority(.high)
                    }
                }
                .onDisappear { editSaveError = nil; isSavingEdit = false }
            }
        }
    }

    private func deleteBookmark(_ bookmark: AudioBookmark) {
        bookmarkUndo.delete(bookmark) { await playerViewModel.loadBookmarks() }
    }

    /// Batch 505 (scan 2026-12-11 P1): saves a bookmark at once, at the moment the button was
    /// tapped. S3's protection holds: the time and chapter are captured here, before the save
    /// awaits, so nothing drifts while it runs. The title defaults as the long-press path's
    /// does; "Add Title" on the toast (or Edit on the row) names it afterwards.
    private func addBookmarkNow() {
        let time = playerViewModel.currentTime
        let chapter = playerViewModel.currentChapter
        isAdding = true
        Task {
            let result = await playerViewModel.addBookmark(at: time)
            isAdding = false
            // No book → no save → no confirmation (critique 2026-10-05, second run).
            guard let result else {
                // Batch 509: a save the server refused posts its reason on the root toast,
                // which this sheet covers. Show it here instead.
                if let reason = playerViewModel.errorMessage {
                    playerViewModel.errorMessage = nil
                    Haptics.error()
                    addFailedMessage = reason
                }
                return
            }
            Haptics.success()
            // `QuickBookmarkTip` (long press on the player's Bookmarks tool) waits for this.
            if !QuickBookmarkTip.quickBookmarkUsed { QuickBookmarkTip.sheetBookmarkCount += 1 }
            addedBookmark = Self.bookmark(near: time, in: playerViewModel.bookmarks)
            addedMessage = Self.addedMessage(result: result, time: time, chapter: chapter)
        }
    }

    /// Batch 505 (P1): the toast after a save from this sheet. Synced: the player's
    /// "Bookmarked ‹moment›". Queued offline: the view model's own "will sync" line, which it
    /// also posts on the player, where this sheet would hide it. Pure, pinned by a test.
    static func addedMessage(result: PlayerViewModel.BookmarkSaveResult, time: Double, chapter: Chapter?) -> String {
        switch result {
        case .synced:
            return String(localized: "Bookmarked \(momentLabel(time: time, chapter: chapter))", comment: "Toast after a bookmark is saved. %@ is the moment, e.g. '12:44 · Chapter 3'")
        case .queued:
            return String(localized: "Bookmark saved — will sync when you\u{2019}re back online", comment: "Toast when a bookmark is queued offline")
        }
    }

    /// Batch 505 (P1): the just-saved bookmark in the reloaded list, so "Add Title" edits the
    /// right row. The server may store a fractional time, so it's the nearest within half a
    /// second; nil (no "Add Title") when none is that close. Pure, pinned by a test.
    nonisolated static func bookmark(near time: Double, in bookmarks: [AudioBookmark]) -> AudioBookmark? {
        bookmarks
            .filter { abs($0.time - time) <= 0.5 }
            .min { abs($0.time - time) < abs($1.time - time) }
    }

    /// Opens Edit Bookmark on `bookmark`, as the row's Edit action does.
    private func openEditor(for bookmark: AudioBookmark) {
        editingBookmark = bookmark
        editNoteText = bookmark.title
        editNoteBody = notesStore.note(for: bookmark) ?? ""
    }

    /// Critique 2026-10-06 (harden): the sheet used to close before the save returned, and
    /// buzzed success whatever happened. Now it waits: a synced or queued save (the view
    /// model posts its own "will sync" message for a queued one) keeps the local note,
    /// buzzes and closes; a failed one stays open and says so.
    private func saveEdit(_ bookmark: AudioBookmark) {
        let title = editNoteText
        let noteBody = editNoteBody
        isSavingEdit = true
        editSaveError = nil
        Task {
            let result = await playerViewModel.updateBookmark(bookmark, note: title)
            isSavingEdit = false
            if BookmarkEditFeedback.shouldClose(after: result) {
                notesStore.setNote(noteBody, for: bookmark)
                Haptics.success()
                editingBookmark = nil
            } else {
                Haptics.error()   // Batch 495 (V7)
                // Batch 509: the server's refusal, when that's why, rather than "check you're signed in".
                let failure = playerViewModel.bookmarkEditRejectionMessage ?? BookmarkEditFeedback.failureMessage
                editSaveError = failure
                // Critique 2026-10-06 (polish): the message appears below the editor, out
                // of VoiceOver focus (the Save button keeps it), so it's announced too.
                AccessibilityNotification.Announcement(failure).post()
            }
        }
    }

    private func exportMarkdown() {
        let notes = notesStore.notes(forItemId: playerViewModel.currentBook?.id ?? "")
        let markdown = BookmarkMarkdownExporter.markdown(
            bookTitle: playerViewModel.currentBook?.title ?? "Bookmarks",
            author: playerViewModel.currentBook?.authorName,
            chapters: playerViewModel.chapters,
            bookmarks: playerViewModel.bookmarks,
            notes: notes)
        guard let url = BookmarkMarkdownExporter.writeExportFile(
            markdown: markdown,
            filenameStem: playerViewModel.currentBook?.title ?? "bookmarks") else { return }
        exportPayload = SharePayload(url: url)
    }
}

// MARK: - Up Next Queue Sheet

struct QueueSheet: View {
    @Environment(PlayerViewModel.self) private var playerViewModel
    // Batch 505 (P6): for `nextInSeries(after:)`, as Book Detail's menu uses it.
    @Environment(LibraryViewModel.self) private var libraryViewModel
    @Environment(\.dismiss) private var dismiss
    // Batch 505 (P6): the "Queue Next in Series" lookup is a server round trip; this keeps a
    // second tap from starting a second one, and the miss notice is said inside the sheet.
    @State private var isFindingNextInSeries = false
    @State private var seriesNotice: String?
    /// Presented from a queue row's "View Book Details" action — the queue itself only
    /// ever showed cover/title/author before, with no way to check a book's description,
    /// duration, or series context before deciding whether to keep it queued.
    @State private var detailItem: LibraryItem?
    // S4 (REVIEW_2026-09-04_UI.md): "Clear" used to wipe the whole queue with no
    // confirmation — a single mistap could lose every queued book.
    @State private var showClearConfirmation = false

    /// Batch 490 (REVIEW 2026-11-11 P9): the queue's footer, following the Autoplay Next
    /// setting. Pure, for tests.
    static func footerText(autoplayNext: Bool) -> String {
        autoplayNext
            ? String(localized: "Plays when this book ends", comment: "Up Next queue footer when Autoplay Next is on")
            : String(localized: "Autoplay is off. Tap a book to start it.", comment: "Up Next queue footer when Autoplay Next is off")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.shelfBackground.ignoresSafeArea()

                if playerViewModel.upNext.isEmpty {
                    // Batch 505 (scan 2026-12-11 P6): the empty queue offered nothing to do. When
                    // the book playing is in a series, it offers the next one, the same lookup
                    // and miss handling as Book Detail's "Queue Next in Series".
                    if let book = playerViewModel.currentBook,
                       Self.offersQueueNextInSeries(seriesName: book.seriesName, isPodcast: book.isPodcast) {
                        EmptyStateView(icon: "text.line.first.and.arrowtriangle.forward",
                                       title: LocalizedStringResource("Nothing queued"),
                                       subtitle: LocalizedStringResource("Queue the next book in this series, or open any book and choose Up Next from its More options."),
                                       actionTitle: LocalizedStringResource("Queue Next in Series")) {
                            queueNextInSeries(after: book)
                        }
                    } else {
                        EmptyStateView(icon: "text.line.first.and.arrowtriangle.forward",
                                       title: LocalizedStringResource("Nothing queued"),
                                       subtitle: LocalizedStringResource("Open another book, tap More options, then choose Up Next to line it up."))
                    }
                } else {
                    List {
                        // Batch 490 (REVIEW 2026-11-11 P9): the footer says when the queue plays.
                        Section {
                            ForEach(playerViewModel.upNext) { entry in
                                Button {
                                    Haptics.selection()
                                    playerViewModel.playFromQueue(entry)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        CoverImageView(itemId: entry.item.id, width: 44, height: 44)
                                        VStack(alignment: .leading, spacing: 2) {
                                            // An episode shows its own title over the show's name.
                                            Typo.rowTitle(Text(entry.title))
                                                .foregroundStyle(Color.shelfCream).lineLimit(2)
                                            Typo.rowSubtitle(Text(entry.subtitle))
                                                .foregroundStyle(Color.shelfMuted).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "play.circle")
                                            .foregroundStyle(Color.shelfMuted)
                                    }
                                }
                                .listRowBackground(Color.shelfCard)
                                // View details without leaving the queue, and jump an item to
                                // the front without dragging it there row-by-row.
                                .contextMenu {
                                    Button {
                                        Haptics.selection()
                                        detailItem = entry.item
                                    } label: {
                                        Label("View Book Details", systemImage: "info.circle")
                                    }
                                    if playerViewModel.upNext.first?.id != entry.id {
                                        Button {
                                            Haptics.selection()
                                            playerViewModel.playNext(entry)
                                        } label: {
                                            Label("Move to Top", systemImage: "arrow.up.to.line")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        playerViewModel.removeFromQueueWithUndo(entry)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                                // Critique 2026-10-06 (harden): was `.onDelete`, whose full swipe
                                // removed a queued book with no way back. An explicit action, no
                                // full swipe, and an Undo toast (below), like the bookmark rows.
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        playerViewModel.removeFromQueueWithUndo(entry)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                            .onMove { from, to in
                                playerViewModel.moveInQueue(from: from, to: to)   // persists the new order
                            }
                        } footer: {
                            Typo.fine(Text(Self.footerText(autoplayNext: SettingsStore.autoplayNext)))
                                .foregroundStyle(Color.shelfMuted)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .sheet(item: $detailItem) { item in
                // UI-10: the queue's "View Book Details" — same sheet-vs-overlay
                // mismatch as `showBookDetails` above.
                NavigationStack { BookDetailView(item: item, isPresentedModally: true) }
            }
            // Critique 2026-10-06 (harden): hosted in the sheet so it shows above it; 6 s, and
            // it persists under VoiceOver (`toast(action:)`).
            .toast(message: Binding(get: { playerViewModel.queueRemovalUndoMessage },
                                    set: { playerViewModel.queueRemovalUndoMessage = $0 }),
                   style: .info, duration: 6,
                   action: ToastAction(label: "Undo") { playerViewModel.undoQueueRemoval() })
            // The offer belongs to this sheet; don't bring it back on the next open.
            .onDisappear { playerViewModel.queueRemovalUndoMessage = nil }
            // Batch 505 (P6): "Queue Next in Series" found nothing (Book Detail's wording).
            .toast(message: $seriesNotice, style: .info)
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !playerViewModel.upNext.isEmpty {
                        // iPhone Duo (§2): symbol so the item isn't text-only
                        Button { showClearConfirmation = true } label: { Label("Clear", systemImage: "trash") } // S4 (REVIEW_2026-09-04_UI.md)
                            .foregroundStyle(Color.shelfMuted)
                    }
                }
                .shelfVisibilityPriority(.low)
                // LG-3 (Round V2): Edit and Close are separate items. In one
                // `ToolbarItemGroup` the two text buttons rendered as a single glass
                // capsule reading "Edit Done" (HIG Toolbars: keep text-labelled actions
                // separate).
                ToolbarItem(placement: .topBarTrailing) {
                    if playerViewModel.upNext.count > 1 {
                        EditButton().monochromeToolbarItem()   // drag to reorder
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)
            }
            // S4 (REVIEW_2026-09-04_UI.md): confirm before wiping the whole queue —
            // the per-item swipe/context "Remove" above is untouched.
            .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
            .confirmationDialog("Clear Up Next?", isPresented: $showClearConfirmation, titleVisibility: .visible) {
                Button(Self.clearQueueButtonTitle(count: playerViewModel.upNext.count), role: .destructive) {
                    playerViewModel.clearQueue()
                }
            } message: {
                Text("Removes every queued book. Your listening progress isn\u{2019}t affected.")
            }
            .systemChromeTint()
        }
    }

    /// Batch 505 (P6): the empty queue offers "Queue Next in Series" for a book with a series
    /// name, the condition Book Detail's menu uses; never for a podcast. Pure, for tests.
    nonisolated static func offersQueueNextInSeries(seriesName: String?, isPodcast: Bool) -> Bool {
        guard !isPodcast, let seriesName else { return false }
        return !seriesName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Batch 505 (P6): mirrors `BookDetailView`'s menu action. A hit goes through
    /// `addToQueue`, so the list replaces this empty state; a miss says so here.
    private func queueNextInSeries(after book: LibraryItem) {
        guard !isFindingNextInSeries else { return }
        isFindingNextInSeries = true
        Haptics.selection()
        Task {
            if let next = await libraryViewModel.nextInSeries(after: book) {
                playerViewModel.addToQueue(next)
            } else {
                seriesNotice = BookDetailView.noNextInSeriesNotice
            }
            isFindingNextInSeries = false
        }
    }

    /// S4 (REVIEW_2026-09-04_UI.md): pure so it's testable without a live queue.
    static func clearQueueButtonTitle(count: Int) -> String {
        count == 1 ? String(localized: "Clear 1 Book", comment: "Destructive button in the Clear Up Next confirmation, one book queued")
                   : String(localized: "Clear \(count) Books", comment: "Destructive button in the Clear Up Next confirmation. %lld is the number of queued books (not 1)")
    }
}

// MARK: - Explore the Story explainer (Batch 504)

/// Batch 504: opened from the player's ⋯ menu when a book has no transcript yet. Says what a
/// transcript unlocks and that it is made on this device, and offers the same Transcribe
/// action as Book Detail's Transcript row. Nothing starts until the button is tapped.
///
/// Batch 507: Transcripts defaults to off, and the ⋯ menu now offers this sheet either way.
/// With it off, the sheet says so and its one button turns Transcripts on and transcribes this
/// book. It never turns on Transcribe While Charging: other books are only transcribed if the
/// listener turns that on in Settings › Transcripts.
struct ExploreStorySheet: View {
    let request: ExploreStoryRequest

    @Environment(\.dismiss) private var dismiss
    @State private var center = TranscriptionCenter.shared
    /// Batch 507: live, so the off notice and the button title follow the setting.
    @AppStorage(SettingsKeys.transcriptsEnabled) private var transcriptsEnabled = false

    private var state: TranscriptionCenter.ItemState { center.state(for: request.itemId) }

    /// Batch 507: what the Transcribe button does.
    enum TranscribeAction: Equatable {
        /// Transcripts is on: transcribe this book (`transcribeNow`).
        case transcribe
        /// Transcripts is off: turn it on (only it), then transcribe this book.
        case turnOnAndTranscribe
        /// This device can't transcribe; `transcribeNow` would do nothing, so nothing is changed.
        case unavailable
    }

    /// Batch 507: pure, for tests (`ExploreStoryAndQueueRequeueTests`).
    static func transcribeAction(transcriptsEnabled: Bool, canTranscribe: Bool) -> TranscribeAction {
        guard canTranscribe else { return .unavailable }
        return transcriptsEnabled ? .transcribe : .turnOnAndTranscribe
    }

    private var action: TranscribeAction {
        Self.transcribeAction(transcriptsEnabled: transcriptsEnabled, canTranscribe: center.canTranscribe)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("A transcript lets you search this book, read it as it plays, catch up with Previously On or I Zoned Out, and look things up with X-Ray and Ask the Book.")
                    Text("It is made on this device from the downloaded audio. That takes a while and uses some battery and storage, so it only starts when you ask.")
                }
                .foregroundStyle(Color.shelfCream)
                .listRowBackground(Color.shelfCard)

                // Batch 507: say plainly that the setting is off and what the button will change.
                if action == .turnOnAndTranscribe {
                    Section {
                        Text("Transcripts are turned off. The button below turns them on and transcribes this book only.")
                        Text("To have your other downloaded books transcribed overnight while charging, turn that on in Settings › Transcripts.")
                    }
                    .foregroundStyle(Color.shelfCream)
                    .listRowBackground(Color.shelfCard)
                }

                Section {
                    status
                }
                .listRowBackground(Color.shelfCard)
            }
            .scrollContentBackground(.hidden)
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle("Explore the Story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }.monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)   // iPhone Duo (§2)
            }
        }
    }

    /// Follows the job live: the Transcribe button until one is asked for, then its progress.
    @ViewBuilder private var status: some View {
        switch state {
        case .queued:
            Label("Waiting to transcribe", systemImage: "clock")
                .foregroundStyle(Color.shelfMuted)
        case .running(let fraction):
            let clamped = min(max(fraction, 0), 1)
            let percent = Int((clamped * 100).rounded())
            VStack(alignment: .leading, spacing: 8) {
                Text("Transcribing\u{2026} \(percent)%")
                    .foregroundStyle(Color.shelfCream)
                ProgressView(value: clamped)
                    .tint(Color.shelfAmber)
                Typo.fine(Text("You can close this. Transcribing carries on."))
                    .foregroundStyle(Color.shelfMuted)
            }
            .accessibilityElement(children: .combine)
        case .complete:
            Label("Transcript ready", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.shelfMuted)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                // DESIGN.md orange rule: orange glyph, cream sentence (as BookTranscriptRow).
                Label {
                    Text(verbatim: message).foregroundStyle(Color.shelfCream)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.shelfOrange)
                }
                transcribeButton
            }
        case .notStarted, .paused:
            transcribeButton
        }
    }

    /// The same path as Book Detail: its row's Transcribe calls `transcribeNow`, and Book
    /// Detail notes the book's language when it loads, which is noted here first.
    /// Batch 507: with Transcripts off, the same tap first turns Transcripts on (and nothing
    /// else), because `transcribeNow` does nothing while it is off. One explicit tap; the
    /// overnight setting is left as it is.
    private var transcribeButton: some View {
        let action = self.action
        return Button {
            Haptics.selection()
            switch action {
            case .unavailable:
                return
            case .turnOnAndTranscribe:
                transcriptsEnabled = true
            case .transcribe:
                break
            }
            center.noteBookLanguage(request.language, for: request.itemId)
            center.transcribeNow(itemId: request.itemId, title: request.title)
        } label: {
            Group {
                if action == .turnOnAndTranscribe {
                    Label("Turn On Transcripts and Transcribe This Book", systemImage: "text.quote")
                } else {
                    Label("Transcribe This Book", systemImage: "text.quote")
                }
            }
            .foregroundStyle(Color.shelfAmberText)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == .unavailable)
    }
}

// MARK: - Skipping Sheet (per-book chapter skip and skip-button lengths)

/// Batch 505 (P4): titled "Skipping" (was "Chapter Skip").
/// Per-book override for Settings > Playback > Skip at Chapter Start / End. "Use default timing"
/// removes the override; turning it off seeds the override with the current default so
/// nothing changes until a picker is touched. Every change is written immediately.
/// Batch 511: was `ChapterSkipSheet`; now the form only, the Skipping page of
/// `PlaybackSettingsSheet`. The navigation stack, title and close button moved to that sheet.
struct ChapterSkipForm: View {
    let itemId: String
    var bookTitle: String?

    @State private var useDefault: Bool
    @State private var start: Int
    @State private var end: Int
    // Batch 499 (REVIEW 2026-11-11 F22): the same sheet also holds this book's skip button intervals.
    @State private var skipUseDefault: Bool
    @State private var skipBack: Double
    @State private var skipForward: Double
    private static let skipChoices: [Double] = [5, 10, 15, 30, 45, 60, 90]

    private var defaults: ChapterSkip { SettingsStore.defaultChapterSkip }

    init(itemId: String, bookTitle: String? = nil) {
        self.itemId = itemId
        self.bookTitle = bookTitle
        let override = SettingsStore.chapterSkipOverride(forItem: itemId)
        let seed = override ?? SettingsStore.defaultChapterSkip
        _useDefault = State(initialValue: override == nil)
        _start = State(initialValue: seed.start)
        _end = State(initialValue: seed.end)
        let skipOverride = SettingsStore.skipIntervalsOverride(forItem: itemId)
        let skipSeed = skipOverride ?? SettingsStore.resolvedSkipIntervals(forItem: nil)
        _skipUseDefault = State(initialValue: skipOverride == nil)
        _skipBack = State(initialValue: skipSeed.back)
        _skipForward = State(initialValue: skipSeed.forward)
    }

    /// Batch 499 (F22): same rule as `write()`; the player's buttons, lock screen, widget and Watch pick it up.
    private func writeSkip() {
        SettingsStore.setSkipIntervalsOverride(skipUseDefault ? nil : SkipIntervals(back: skipBack, forward: skipForward), forItem: itemId)
        AudioPlayerService.shared.refreshSkipIntervals()
    }

    private func skipBinding<V: Equatable>(_ value: Binding<V>, then: @escaping () -> Void = {}) -> Binding<V> {
        Binding(get: { value.wrappedValue }, set: { newValue in
            guard newValue != value.wrappedValue else { return }
            Haptics.selection()
            value.wrappedValue = newValue
            then()
            writeSkip()
        })
    }

    /// Picker choices: the fixed set plus whatever the global setting or override already is.
    private func skipOptions(including current: Double) -> [Double] {
        Array(Set(Self.skipChoices + [current])).sorted()
    }

    /// Writes happen in the bindings' setters (user changes only), so opening the sheet
    /// never re-writes the override or plays a haptic.
    private func write() {
        SettingsStore.setChapterSkipOverride(useDefault ? nil : ChapterSkip(start: start, end: end), forItem: itemId)
    }

    private func binding<V: Equatable>(_ value: Binding<V>, then: @escaping () -> Void = {}) -> Binding<V> {
        Binding(get: { value.wrappedValue }, set: { newValue in
            guard newValue != value.wrappedValue else { return }
            Haptics.selection()
            value.wrappedValue = newValue
            then()
            write()
        })
    }

    var body: some View {
        Form {
            // Batch 505 (scan 2026-12-11 P4): two titled sections, one per kind of
            // skipping, each with its own footer. The empty section that only carried
            // the "this book only" footer is gone; that line is the first footer now.
            // Same state, bindings and writes as before.
            Section {
                Toggle("Use default timing", isOn: binding($useDefault) {
                    if !useDefault { start = defaults.start; end = defaults.end }
                })
                Typo.supporting(Text("Default: start \(ChapterSkip.label(defaults.start)) \u{00B7} end \(ChapterSkip.label(defaults.end))"))
                    .foregroundStyle(Color.shelfMuted)
                if !useDefault {
                    Picker("Chapter start", selection: binding($start)) {
                        ForEach(ChapterSkip.options, id: \.self) { Text(ChapterSkip.label($0)).tag($0) }
                    }
                    Picker("Chapter end", selection: binding($end)) {
                        ForEach(ChapterSkip.options, id: \.self) { Text(ChapterSkip.label($0)).tag($0) }
                    }
                }
            } header: {
                Text("Chapter start and end")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skips the seconds you choose at the start and end of every chapter. Applies to this book only \u{00B7} deliberate seeks never skip.")
                    if let bookTitle, !bookTitle.isEmpty {
                        Text(bookTitle)
                    }
                }
            }
            .listRowBackground(Color.shelfCard)

            // Batch 499 (REVIEW 2026-11-11 F22): per-book skip button lengths.
            Section {
                Toggle("Use default lengths", isOn: skipBinding($skipUseDefault) {
                    if !skipUseDefault {
                        let g = SettingsStore.resolvedSkipIntervals(forItem: nil)
                        skipBack = g.back; skipForward = g.forward
                    }
                })
                if !skipUseDefault {
                    Picker("Skip back", selection: skipBinding($skipBack)) {
                        ForEach(skipOptions(including: skipBack), id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Picker("Skip forward", selection: skipBinding($skipForward)) {
                        ForEach(skipOptions(including: skipForward), id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                }
            } header: {
                Text("Skip buttons")
            } footer: {
                Text("Skip back and forward for this book only, on the player, lock screen and widgets.")
            }
            .listRowBackground(Color.shelfCard)
        }
        .scrollContentBackground(.hidden)
        .background(Color.shelfBackground)
        // Batch 511: the sheet applies `systemChromeTint()` (as the Sound sheet did), so the
        // switches keep the accent here, as `SoundSettingsList` does (CO-7).
        .tint(Color.shelfAmberText)
    }
}

// MARK: - Playback Settings Sheet (Batch 511)

/// Batch 511: the ⋯ menu's Playback Settings… row. The Sound sheet (Batch 496) and the per-book
/// Skipping sheet (Batch 505) were two rows; they are two pages of this one sheet, switched by a
/// segmented control, each page unchanged. Two pages rather than one long list so each keeps its own
/// footers, and so the line under the control can say plainly which settings are global and which
/// are for this book only. Opening it, or switching pages, changes nothing.
struct PlaybackSettingsSheet: View {
    enum Page: Hashable { case sound, skipping }

    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerViewModel.self) private var playerViewModel
    @State private var page: Page = .sound

    /// Pure, for tests: which settings the page's scope line describes.
    static func appliesToEveryBook(_ page: Page) -> Bool { page == .sound }

    var body: some View {
        let book = playerViewModel.currentBook
        // Without a book there is nothing for Skipping to apply to, so only Sound shows.
        let current: Page = book == nil ? .sound : page
        NavigationStack {
            VStack(spacing: 0) {
                if book != nil {
                    pagePicker
                }
                scopeLine(current)
                switch current {
                case .sound:
                    SoundSettingsList()
                case .skipping:
                    if let book {
                        ChapterSkipForm(itemId: book.id, bookTitle: book.title)
                            .id(book.id)
                    }
                }
            }
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle("Playback Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Batch 490 (REVIEW 2026-11-11 V1): the shared close button, as the player's sheets use.
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { dismiss() }
                        .monochromeToolbarItem()
                }
                .shelfVisibilityPriority(.high)   // iPhone Duo (§2)
            }
        }
        .systemChromeTint()
    }

    private var pagePicker: some View {
        Picker(selection: $page) {
            Text("Sound").tag(Page.sound)
            Text("Skipping").tag(Page.skipping)
        } label: {
            Text("Playback Settings")
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    /// The "applies to every book" / "applies to this book only" distinction, stated above the
    /// page so it is visible before anything is changed. Each page's own footers still say it too.
    private func scopeLine(_ page: Page) -> some View {
        Typo.supporting(Self.appliesToEveryBook(page)
                        ? Text("These apply to every book.")
                        : Text("These apply to this book only."))
            .foregroundStyle(Color.shelfMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
    }
}

/// Batch 511: presents `PlaybackSettingsSheet` when the ⋯ menu raises
/// `AmbientBedEngine.pickerRequested` (the flag keeps its Batch 439 name; `AmbientBedEngine` isn't
/// part of this change). Was `AmbientSheetHost` (Batch 496), which presented the Sound sheet the same
/// way. Used as a `.background` so `PlayerView.swift` needs no new state.
struct PlaybackSettingsSheetHost: View {
    @State private var engine = AmbientBedEngine.shared

    var body: some View {
        Color.clear
            .sheet(isPresented: $engine.pickerRequested) {
                PlaybackSettingsSheet()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
    }
}

// MARK: - Playback Speed Sheet (presets + fine adjust)

struct SpeedSheet: View {
    @Environment(PlayerViewModel.self) private var playerViewModel
    @Environment(\.dismiss) private var dismiss
    // S7 (REVIEW_2026-09-04_UI.md): the 40pt readout was fixed-size and, at AX3,
    // rendered smaller than the "Playback Speed" `.headline` title above it.
    @ScaledMetric(relativeTo: .largeTitle) private var speedReadoutMetric: CGFloat = 40
    // Critique 2026-10-06 (harden): capped at 1.4x like the transport row so the readout
    // can't outgrow the sheet at AX5.
    private var speedReadoutSize: CGFloat { PlayerView.cappedTransportMetric(speedReadoutMetric, base: 40) }
    // VD-7 (docs/design-review.md, Round 4): the −/+ stepper glyphs flank the
    // scaled speed readout above in the same "fine adjust" row, so they fell out
    // of proportion with it at larger text sizes. Capped at 1.4× base (the same
    // ratio `PlayerView.cappedTransportMetric` uses for the transport row's own
    // glyphs) so the glyph stays inside the 48×48 circle rather than crowding
    // its edge.
    @ScaledMetric(relativeTo: .largeTitle) private var stepperIconSizeMetric: CGFloat = 18
    private var stepperIconSize: CGFloat { min(stepperIconSizeMetric, 18 * 1.4) }

    /// Quick presets, most-used first. Batch 505 (P7): static, so the player's long-press
    /// Speed menu offers exactly the same list.
    static let presets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    /// Batch 505 (P7): whether `preset` is the current rate, the grid's highlight and the
    /// Speed menu's checkmark. Pure, pinned by `Batch505PlayerTests`.
    static func isSelectedPreset(_ preset: Double, rate: Double) -> Bool {
        abs(rate - preset) < 0.001
    }

    /// Batch 505 (P7): a preset picked from the Speed menu. Same as a grid tap here: a
    /// multiplier chosen by hand leaves WPM mode, so the next book doesn't override it.
    static func applyPreset(_ value: Double, to playerViewModel: PlayerViewModel) {
        if SettingsStore.speedModeIsWPM { SettingsStore.speedModeIsWPM = false }
        playerViewModel.setPlaybackRate(value)
    }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    private var rate: Double { Double(playerViewModel.playbackRate) }

    // Batch 437: speed by target words per minute.
    @State private var wpmMode = SettingsStore.speedModeIsWPM
    @State private var targetWPM = SettingsStore.targetWPM
    private var narratorPace: Double? { playerViewModel.currentNarratorPace }

    private func applyWPM() {
        guard let pace = narratorPace else { return }
        playerViewModel.setPlaybackRate(NarratorPace.rate(targetWPM: Double(targetWPM), paceWPM: pace))
    }

    /// Mode picker plus, in WPM mode, the target stepper and the "reads at N wpm" line.
    /// A multiplier picked by hand wins: leave WPM mode so the next book doesn't overwrite it.
    private func leaveWPMMode() {
        guard wpmMode else { return }
        wpmMode = false
        SettingsStore.speedModeIsWPM = false
    }

    @ViewBuilder private var wpmSection: some View {
        VStack(spacing: 10) {
            if let pace = narratorPace {
                Picker("Speed mode", selection: Binding(
                    get: { wpmMode },
                    set: { wpmMode = $0; SettingsStore.speedModeIsWPM = $0; if $0 { applyWPM() } }
                )) {
                    Text(verbatim: "×").tag(false)
                    Text("WPM").tag(true)
                }
                .pickerStyle(.segmented)
                if wpmMode {
                    Stepper(value: Binding(
                        get: { targetWPM },
                        set: { targetWPM = $0; SettingsStore.targetWPM = $0; applyWPM() }
                    ), in: NarratorPace.targetRange, step: NarratorPace.targetStep) {
                        Text("Target \(targetWPM) wpm").font(.subheadline.weight(.semibold))
                    }
                    let resulting = NarratorPace.rate(targetWPM: Double(targetWPM), paceWPM: pace)
                    Typo.supporting(Text("Narrator reads at \(Int(pace.rounded())) wpm → \(label(resulting))"))
                        .foregroundStyle(Color.shelfMuted)
                }
            }
        }
        .padding(.horizontal, Space.xl)
    }

    /// Batch 490 (REVIEW 2026-11-11 P7): the "Transcribe this book…" hint, only when this
    /// book could actually be transcribed here; it used to show on every device and book,
    /// pointing at a feature that wasn't there.
    private var showsTranscribeHint: Bool {
        guard let book = playerViewModel.currentBook else { return false }
        return Self.showsTranscribeHint(hasNarratorPace: narratorPace != nil,
                                        canTranscribe: TranscriptionCenter.shared.canTranscribe,
                                        transcriptsEnabled: SettingsStore.transcriptsEnabled,
                                        isPodcast: book.isPodcast,
                                        isDownloaded: DownloadManager.shared.isDownloaded(itemId: book.id))
    }

    /// Pure, for tests: transcription is supported (OS and device), the Transcripts setting
    /// is on, the book is not a podcast and is downloaded, and there's no pace yet.
    static func showsTranscribeHint(hasNarratorPace: Bool, canTranscribe: Bool, transcriptsEnabled: Bool,
                                    isPodcast: Bool, isDownloaded: Bool) -> Bool {
        !hasNarratorPace && canTranscribe && transcriptsEnabled && !isPodcast && isDownloaded
    }

    /// Cleanup pass (Batch N-5 redundancy close-out): was its own formatting body,
    /// identical to `PlayerView.bottomToolbar`'s `speedLabel` — both now share
    /// `PlayerView.speedLabel(_:)` in `PlayerView+Formatting.swift`.
    private func label(_ value: Double) -> String {
        PlayerView.speedLabel(value)
    }

    var body: some View {
        // Critique 2026-10-06 (harden): the one sheet here without a NavigationStack,
        // title or Close button (Cancel/Close was drag-only); same chrome as the others.
        NavigationStack {
        ZStack {
            Color.shelfBackground.ignoresSafeArea()

            // Code review fix (26 August 2026): this content had no scroll container
            // and a fixed `.presentationDetents([.height(340)])` (applied where this
            // sheet is presented, in `PlayerView+BottomRegion.swift`) — at default
            // Dynamic Type it fits with room to spare, but the header, the 40pt rate
            // readout, and the closing caption are all unclamped (only the preset grid
            // is, at `.accessibility1`), so at larger accessibility text sizes the
            // stack can exceed 340pt with nowhere to go and no way to reach the rest.
            // Same failure mode the Library filter sheet chased across Batches
            // 235–241; same fix — a `ScrollView` with `.scrollBounceBehavior(.basedOnSize)`
            // so it's indistinguishable from static content when everything fits, and
            // an added `.large` detent as the actual escape valve when it doesn't.
            ScrollView {
            VStack(spacing: 20) {
                // (The "Playback Speed" title is the navigation title below.)

                // Batch 490 (REVIEW 2026-11-11 P7): the ×/WPM switch leads, since it
                // decides what the controls below it mean; it was under the caption.
                wpmSection

                // Fine adjust: − / current / +
                HStack(spacing: 24) {
                    stepperButton("minus", canRepeat: { rate > 0.5 }) { Haptics.selection(); leaveWPMMode(); playerViewModel.nudgeSpeed(by: -0.05) }
                        .disabled(rate <= 0.5)

                    Text(label(rate))
                        .font(.system(size: speedReadoutSize, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.shelfAmberText)
                        .frame(minWidth: 120)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .shelfAnimation(.snappy, value: rate)

                    stepperButton("plus", canRepeat: { rate < 3.0 }) { Haptics.selection(); leaveWPMMode(); playerViewModel.nudgeSpeed(by: 0.05) }
                        .disabled(rate >= 3.0)
                }

                // Presets
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(Self.presets, id: \.self) { value in
                        let selected = Self.isSelectedPreset(value, rate: rate)
                        Button {
                            Haptics.selection()
                            leaveWPMMode()
                            playerViewModel.setPlaybackRate(value)
                        } label: {
                            Text(label(value))
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(selected ? Color.shelfAmber : Color.shelfSurface,
                                            in: RoundedRectangle(cornerRadius: Radius.chip))
                                .foregroundStyle(selected ? Color.onAccent : Color.shelfCream)
                        }
                        .buttonStyle(.plain)
                        // Critique 2026-10-05 (typeset): "selected" was spelled into the
                        // label; the `.isSelected` trait is how VoiceOver announces it.
                        .accessibilityLabel("\(label(value)) speed")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                // P-6: `Space.xl` is 20 — same value, named role.
                .padding(.horizontal, Space.xl)
                // U9 (REVIEW_2026-08-20_UI_SECURITY.md): 4 fixed columns with no
                // `lineLimit`/fixed height meant an accessibility-size "1.75×" label had
                // room to wrap and grow the cell rather than clip — not broken, but a
                // cramped-layout hazard. Clamp at `.accessibility1`, matching
                // `HomeWeekStatsCard` (HomeView.swift), `CassetteTile` and `SeriesTile`
                // (RetroComponents.swift / SeriesBrowseView.swift).
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)

                // Polish pass (J3-12): during SharePlay the group owns the rate and it isn't saved.
                Typo.supporting(playerViewModel.isListeningTogether
                                ? Text("Applies while you listen together · not saved for this book")
                                : Text("Applies to this book · remembered next time"))
                    .foregroundStyle(Color.shelfMuted)

                if showsTranscribeHint {
                    Typo.supporting(Text("Transcribe this book to set speed by words per minute."))
                        .foregroundStyle(Color.shelfMuted)
                        .padding(.horizontal, Space.xl)
                }

                Spacer(minLength: 0)
            }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .navigationTitle("Playback Speed")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SheetCloseButton { dismiss() }.monochromeToolbarItem()
            }
            .shelfVisibilityPriority(.high)   // iPhone Duo (§2)
        }
        }
    }

    /// Polish pass (J3-8): spoken form of the rate for VoiceOver ("1.25 times"), since the
    /// glyph-only −/+ buttons otherwise say nothing about where the speed is now.
    static func spokenSpeed(_ rate: Double) -> String {
        let text = rate == rate.rounded() ? "\(Int(rate))" : rate.formatted(.number.precision(.fractionLength(0...2)))
        return String(localized: "\(text) times", comment: "VoiceOver value for the playback speed; %@ is a number such as 1.25")
    }

    /// Hold-to-repeat timing (J3-8): first repeat after `holdDelay`, then every `repeatInterval`.
    static let holdDelay: Duration = .milliseconds(450)
    static let repeatInterval: Duration = .milliseconds(120)

    private func stepperButton(_ icon: String, canRepeat: @escaping () -> Bool,
                               action: @escaping () -> Void) -> some View {
        SpeedStepperButton(icon: icon, iconSize: stepperIconSize, canRepeat: canRepeat, action: action)
            .accessibilityLabel(icon == "minus" ? "Slower" : "Faster")
            .accessibilityValue(Self.spokenSpeed(rate))
    }
}

/// A −/+ button that steps once on tap and keeps stepping while held (standard stepper
/// behaviour). Still a real `Button`, so VoiceOver activation and Switch Control are unchanged.
/// A plain button style that reports press-down and release (including a cancelled press).
private struct PressReportingButtonStyle: ButtonStyle {
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onChange(of: configuration.isPressed) { _, pressed in onPressChange(pressed) }
    }
}

private struct SpeedStepperButton: View {
    let icon: String
    let iconSize: CGFloat
    let canRepeat: () -> Bool
    let action: () -> Void

    @State private var holdTask: Task<Void, Never>?
    @State private var didRepeat = false

    var body: some View {
        Button {
            // The release after a hold also fires the tap; swallow it so a hold doesn't add a step.
            if didRepeat { didRepeat = false; return }
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .bold))
                .foregroundStyle(Color.shelfCream)
                .frame(width: 48, height: 48)
                .background(Color.shelfSurface, in: Circle())
        }
        // Polish pass (J3-8): the hold is driven by the button's own pressed state, so a
        // touch that turns into a scroll (or slides off the button) cancels the repeat the
        // same way it cancels the tap. A zero-distance DragGesture would block the sheet's
        // ScrollView and keep repeating after the finger left the button.
        .buttonStyle(PressReportingButtonStyle { pressed in
            if pressed {
                guard holdTask == nil else { return }
                didRepeat = false
                holdTask = Task { @MainActor in
                    try? await Task.sleep(for: SpeedSheet.holdDelay)
                    while !Task.isCancelled, canRepeat() {
                        didRepeat = true
                        action()
                        try? await Task.sleep(for: SpeedSheet.repeatInterval)
                    }
                }
            } else {
                holdTask?.cancel()
                holdTask = nil
            }
        })
        .onDisappear { holdTask?.cancel(); holdTask = nil }
    }
}


/// Batch 490 (REVIEW 2026-11-11 F23): the current chapter row's time left. Its own view so
/// the per-tick `currentTime` read invalidates one line, not the whole chapter list.
private struct ChapterTimeLeftLine: View {
    @Environment(PlayerViewModel.self) private var playerViewModel
    let chapterEnd: Double

    var body: some View {
        Typo.fine(Text(ChapterListSheet.timeLeftText(chapterEnd: chapterEnd,
                                                     currentTime: playerViewModel.currentTime,
                                                     rate: Double(playerViewModel.playbackRate))))
            .foregroundStyle(Color.shelfMuted)
            .monospacedDigit()
    }
}
