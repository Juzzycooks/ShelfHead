// BookDetailView's grouped tools list (chapters, bookmarks, transcript, X-Ray, ...), the sheet
// jump helpers and the chapters sheet.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    // MARK: - Chapters (design review, 14 Aug 2026, item 4)

    /// Batch 450: one row of `bookToolsList`. What each row is, in order.
    enum BookToolRow: Hashable {
        case chapters, bookmarks, bookmarksFailed, transcript, readTranscript, xray, ask, ebook, bookClub
    }

    /// Pure: which rows the grouped list shows, in order. Pinned by `BookDetailToolRowsTests`.
    static func bookToolRows(isPodcast: Bool, chapterCount: Int, bookmarkCount: Int,
                             bookmarksLoadFailed: Bool, showsTranscript: Bool,
                             hasSearchableTranscript: Bool, hasCompanionEbook: Bool,
                             inHousehold: Bool = false) -> [BookToolRow] {
        var rows: [BookToolRow] = []
        if chapterCount > 0 { rows.append(.chapters) }
        if bookmarkCount > 0 { rows.append(.bookmarks) } else if bookmarksLoadFailed { rows.append(.bookmarksFailed) }
        if !isPodcast {
            if showsTranscript { rows.append(.transcript) }
            // Batch 499 (F24): the full transcript reads from the same text search does.
            if hasSearchableTranscript { rows += [.readTranscript, .xray, .ask] }
            if hasCompanionEbook { rows.append(.ebook) }
            // Batch 455: Book Club, for a household member.
            if inHousehold { rows.append(.bookClub) }
        }
        return rows
    }

    private var bookToolRows: [BookToolRow] {
        let hasSearchable: Bool
        if #available(iOS 26.0, *) {
            hasSearchable = PlayerView.hasSearchableTranscript(TranscriptionCenter.shared.state(for: displayItem.id))
        } else {
            hasSearchable = false
        }
        return Self.bookToolRows(
            isPodcast: displayItem.isPodcast,
            chapterCount: displayChapters.count,
            bookmarkCount: bookmarks.count,
            bookmarksLoadFailed: bookmarksLoadFailed,
            showsTranscript: BookTranscriptRow.isVisible(itemId: displayItem.id),
            hasSearchableTranscript: hasSearchable,
            hasCompanionEbook: !displayItem.isEbookOnly && displayItem.media?.ebookFile != nil,
            inHousehold: householdStore.isSocialAvailable)
    }

    /// Chapters, Bookmarks, Transcript, X-Ray, Ask the Book and Read the Book as one card of
    /// rows with hairlines between them. Each row opens what its old card or row opened.
    @ViewBuilder var bookToolsList: some View {
        let rows = bookToolRows
        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                    if index > 0 {
                        Divider()
                            .background(Color.shelfSurface)
                            .padding(.leading, 52)
                    }
                    bookToolRow(row)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .shelfCardStyle()
        }
    }

    @ViewBuilder private func bookToolRow(_ row: BookToolRow) -> some View {
        switch row {
        case .chapters:
            navigationRow(title: "Chapters", systemImage: "list.bullet", count: displayChapters.count) {
                showChaptersSheet = true
            }
            .accessibilityHint("Opens the chapter list")
        case .bookmarks:
            navigationRow(title: "Bookmarks", systemImage: "bookmark", count: bookmarks.count) {
                showBookmarksSheet = true
            }
            .accessibilityHint("Opens the bookmark list")
        case .bookmarksFailed:
            bookmarksLoadFailedRow
        case .transcript:
            BookTranscriptRow(itemId: displayItem.id, title: displayItem.title,
                              language: displayItem.media?.metadata?.language,
                              onSearch: { showTranscriptSearch = true })
        case .readTranscript:
            navigationRow(title: "Read Transcript", systemImage: "text.alignleft") { showFullTranscript = true }
                .accessibilityHint("Opens the whole transcript, which follows the book as it plays")
        case .xray:
            navigationRow(title: "X-Ray", systemImage: "person.2") { showXRay = true }
        case .ask:
            navigationRow(title: "Ask the Book", systemImage: "questionmark.circle") { showAskBook = true }
        case .ebook:
            // Batch 495 (REVIEW 2026-11-11 L12): the companion ebook's row says where the reader is too.
            if let percentText = readingPercentText {
                navigationRow(title: "Continue Reading · \(percentText)", systemImage: "book") { showEbookReader = true }
            } else {
                navigationRow(title: "Read the Book", systemImage: "book") { showEbookReader = true }
            }
        case .bookClub:
            navigationRow(title: "Book Club", systemImage: "person.3") { showBookClub = true }
        }
    }

    /// A tappable row: glyph, title, optional count, chevron. The whole row is the hit target.
    private func navigationRow(title: LocalizedStringResource, systemImage: String, count: Int? = nil,
                               action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(Color.shelfAmberText)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Typo.rowTitle(Text(title))
                    .foregroundStyle(Color.shelfCream)
                Spacer(minLength: 8)
                if let count {
                    Typo.supporting(Text(count, format: .number))
                        .foregroundStyle(Color.shelfMuted)
                }
                Typo.supporting(Image(systemName: "chevron.right")
                    .foregroundStyle(Color.shelfMuted))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            // Same fix as the old Chapters row: the Spacer draws nothing, so without this only
            // the text and chevron were tappable.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "Plays this book instead of X." when another book is the loaded one.
    var playsInsteadNote: String? {
        guard let loaded = playerViewModel.currentBook, loaded.id != displayItem.id else { return nil }
        return Self.playsInsteadNote(otherTitle: loaded.title, noun: displayItem.isPodcast ? "episode" : "book")
    }

    /// Critique 2026-10-05 (Book Detail, 2nd, P1): the shared path for a chapter or bookmark tap.
    /// Used to be `await startPlayback(for:)` then seek, always: that restarted the session of
    /// the already-loaded book, silently replaced another book, and, when `startPlayback`
    /// returned early or failed, moved the OTHER book that was still loaded. Now the mode is
    /// decided first (`chapterTapAction`), and the seek after a start is conditional.
    /// UI-10 still applies: close any presenting sheet before the player is shown.
    func jumpFromSheet(seek: @escaping () -> Void) {
        let action = Self.chapterTapAction(
            isThisBookLoaded: playerViewModel.currentBook?.id == displayItem.id,
            isAwaitingResume: playerViewModel.isAwaitingResume)
        closeSheetIfModal()
        switch action {
        case .seekThenOpenPlayer:
            seek()
            playerViewModel.showFullPlayer = true
        case .startThenSeek:
            Task {
                await playerViewModel.startPlayback(for: displayItem)
                if Self.shouldSeekAfterStart(loadedBookId: playerViewModel.currentBook?.id,
                                             itemId: displayItem.id,
                                             isAwaitingResume: playerViewModel.isAwaitingResume) {
                    seek()
                }
            }
        }
    }

    /// Batch 431: Listen from Here in the ebook reader. Seeks (starting playback first when
    /// this book isn't loaded) without dismissing the reader.
    func listenFromReader(at time: Double) {
        if playerViewModel.currentBook?.id == displayItem.id, !playerViewModel.isAwaitingResume {
            playerViewModel.seek(to: time, reason: .readAlong)
            return
        }
        Task {
            await playerViewModel.startPlayback(for: displayItem, openPlayer: false)
            if Self.shouldSeekAfterStart(loadedBookId: playerViewModel.currentBook?.id,
                                         itemId: displayItem.id,
                                         isAwaitingResume: playerViewModel.isAwaitingResume) {
                playerViewModel.seek(to: time, reason: .readAlong)
            }
        }
    }

    /// The chapter list itself, presented as a sheet from `body`.
    var chaptersSheetContent: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(displayChapters) { chapter in
                        ChapterRow(chapter: chapter, currentPosition: chapterProgressPosition) {
                            showChaptersSheet = false
                            jumpFromSheet { playerViewModel.seekToChapter(chapter) }
                        }
                        .listRowBackground(Color.shelfCard)
                    }
                } footer: {
                    // Critique 2026-10-05 (Book Detail, 2nd): say so when a tap replaces the book
                    // that is playing.
                    if let note = playsInsteadNote {
                        Typo.supporting(Text(note))
                            .foregroundStyle(Color.shelfMuted)
                    }
                }

                // Item 11: the note about chapters that couldn't be read, as the last
                // row of the list it describes. Plain caption styling, matching the
                // secondary captions elsewhere on this screen (`.caption` +
                // `shelfMuted`); no alert, no toast.
                if let note = Chapter.droppedChapterNote(count: displayDroppedChapterCount) {
                    Typo.supporting(Text(note))
                        .foregroundStyle(Color.shelfMuted)
                        .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.shelfBackground.ignoresSafeArea())
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SheetCloseButton { showChaptersSheet = false }   // LG-3
                        .monochromeToolbarItem()
                }
            }
        }
    }
}
