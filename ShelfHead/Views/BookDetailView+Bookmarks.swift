// BookDetailView's bookmarks sheet, bookmark loading, the edit flow and Markdown export.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    // MARK: - Bookmarks (design review, 14 Aug 2026, item 4)

    /// The bookmark list itself, presented as a sheet from `body`.
    var bookmarksSheetContent: some View {
        NavigationStack {
            List {
                Section {
                ForEach(bookmarks) { bookmark in
                    Button {
                        Haptics.selection()
                        // UI-10: dismiss this sheet, and the presenting one if this
                        // whole screen is itself sheet-presented, *before* the full
                        // player is asked to show itself (see `jumpFromSheet`).
                        showBookmarksSheet = false
                        jumpFromSheet { playerViewModel.seekToBookmark(bookmark) }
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
                                Typo.figure(Text(bookmark.time.formattedTime))
                                    .foregroundStyle(Color.shelfMuted)
                            }
                            Spacer()
                            Image(systemName: "play.circle")
                                .foregroundStyle(Color.shelfMuted)
                        }
                        .padding(.vertical, 4)
                    }
                    .contextMenu {
                        Button {
                            editingBookmark = bookmark
                            editNoteText = bookmark.title
                            editNoteBody = notesStore.note(for: bookmark) ?? ""
                        } label: { Label(BookDetailView.editBookmarkTitle, systemImage: "pencil") }
                        Button(role: .destructive) {
                            deleteBookmark(bookmark)
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                    // Critique 2026-10-06 (harden): the same swipe as the player's sheet and
                    // All Bookmarks, with no full swipe.
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            deleteBookmark(bookmark)
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                    .listRowBackground(Color.shelfCard)
                }
                } footer: {
                    if let note = playsInsteadNote {
                        Typo.supporting(Text(note))
                            .foregroundStyle(Color.shelfMuted)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            // Critique 2026-10-06 (harden): deleting the last bookmark used to leave an empty
            // sheet. The Undo toast below still offers it back.
            .overlay {
                if bookmarks.isEmpty {
                    EmptyStateView(icon: "bookmark",
                                   title: .verbatim(BookDetailView.bookmarksEmptyTitle),
                                   subtitle: .verbatim(BookDetailView.bookmarksEmptyMessage))
                }
            }
            .background(Color.shelfBackground.ignoresSafeArea())
            // Critique 2026-10-06 (harden): Undo for a deleted bookmark, inside the sheet so
            // it shows above it. 6 s, and it persists under VoiceOver (`toast(action:)`).
            .bookmarkUndoToast(bookmarkUndo) { await reloadBookmarks() }
            .navigationTitle("Bookmarks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exportBookmarksMarkdown()
                    } label: { Label("Export bookmarks", systemImage: "square.and.arrow.up") }
                        .monochromeToolbarItem()
                        .disabled(bookmarks.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { showBookmarksSheet = false }   // LG-3
                        .monochromeToolbarItem()
                }
            }
            .sheet(item: $exportPayload) { payload in ActivityView(items: [payload.url]) }
            // Extended to a two-field sheet: an alert can't comfortably hold both the
            // server title and a longer local note.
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
                            SheetCancelButton { editingBookmark = nil }
                                .monochromeToolbarItem()
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            SheetConfirmButton(title: "Save") { saveEdit(bookmark) }
                                .disabled(isSavingEdit)
                        }
                    }
                }
                .onDisappear { editSaveError = nil; isSavingEdit = false }
            }
        }
    }

    /// Critique 2026-10-06 (harden): delete, then offer Undo, through the shared
    /// `BookmarkDeleteUndo`. A delete made offline is queued by `BookmarkSyncService`, and
    /// so is the Undo's re-create, in order.
    private func deleteBookmark(_ bookmark: AudioBookmark) {
        bookmarkUndo.delete(bookmark) { await reloadBookmarks() }
    }

    private func reloadBookmarks() async {
        await reloadBookmarks(itemId: displayItem.id)
    }

    /// Critique 2026-10-06 (harden): a failed fetch keeps whatever list was showing and sets
    /// `bookmarksLoadFailed`, instead of blanking the list as if there were none.
    func reloadBookmarks(itemId: String) async {
        do {
            bookmarks = try await AudiobookshelfAPI.shared.getBookmarks(itemId: itemId)
            bookmarksLoadFailed = false
        } catch {
            bookmarksLoadFailed = true
        }
    }

    /// "Couldn't load bookmarks · Retry", in place of the Bookmarks row after a failed fetch
    /// (Batch 450: a row of `bookToolsList`).
    var bookmarksLoadFailedRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "bookmark")
                .foregroundStyle(Color.shelfMuted)
                .frame(width: 24)
                .accessibilityHidden(true)
            Typo.supporting(Text(BookDetailView.bookmarksLoadFailedText))
                .foregroundStyle(Color.shelfMuted)
            Spacer(minLength: Space.s)
            Button {
                Haptics.selection()
                Task { await reloadBookmarks() }
            } label: {
                Typo.supporting(Text("Retry"), weight: .semibold)
                    .foregroundStyle(Color.shelfAmberText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retry loading bookmarks")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(minHeight: 52)
    }

    static var bookmarksLoadFailedText: String { String(localized: "Couldn\u{2019}t load bookmarks") }
    /// Empty state for the bookmark sheet once the last one is deleted.
    static var bookmarksEmptyTitle: String { String(localized: "No Bookmarks") }
    static var bookmarksEmptyMessage: String { String(localized: "Add a bookmark from the player to save a moment in this book.") }
    /// Critique 2026-10-06 (clarify): one name for editing a bookmark (title and note) on every
    /// entry point; was "Edit Note" in the long-press menu and "Edit" on the swipe.
    static var editBookmarkTitle: String { String(localized: "Edit Bookmark") }

    /// Critique 2026-10-06 (harden): Save used to close the sheet before the edit was sent and
    /// never said if it failed. It now goes through `PlayerViewModel.updateBookmark` (the same
    /// path as the player's sheet) and closes only on a synced or queued save.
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
                await reloadBookmarks()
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

    /// Pure copy for the ••• menu's series notes, pinned by `BookDetailHardenTests`.
    /// `nextInSeries` returns nil both for "no next book" and for a lookup that failed, so
    /// the wording covers both.
    static var noNextInSeriesNotice: String { String(localized: "Couldn\u{2019}t find a next book in this series.") }

    /// Kept for `HardenCopyTests`; the copy lives on `BookmarkDeleteUndo`.
    static func bookmarkDeletedMessage(title: String, time: Double) -> String {
        BookmarkDeleteUndo.message(title: title, time: time)
    }

    private func exportBookmarksMarkdown() {
        let notes = notesStore.notes(forItemId: displayItem.id)
        let markdown = BookmarkMarkdownExporter.markdown(
            bookTitle: displayItem.title,
            author: displayItem.authorName,
            chapters: displayChapters,
            bookmarks: bookmarks,
            notes: notes)
        guard let url = BookmarkMarkdownExporter.writeExportFile(
            markdown: markdown, filenameStem: displayItem.title) else { return }
        exportPayload = SharePayload(url: url)
    }
}
