import SwiftUI
import AppIntents

// Critique 2026-10-05 (Book Detail, 2nd): UI-10 came back through pushed detail screens. A
// `BookDetailView` pushed from the series/author/genre pages INSIDE a sheet-presented detail
// is built with `isPresentedModally == false`, so its Play opened the full player (a ZStack
// overlay) behind the still-open sheet. `dismiss()` is no use there: in a pushed context it
// pops one screen, it does not close the sheet. So the sheet's ROOT detail publishes its own
// `dismiss` action through this key, and any detail below it calls that to close the whole
// sheet before asking for the player. (The captured action belongs to the root's environment,
// so invoking it from the pushed screen dismisses the sheet, not the pushed screen.)
private struct BookDetailSheetDismissKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private extension EnvironmentValues {
    /// Non-nil inside a sheet-presented Book Detail's subtree: closes that sheet.
    var bookDetailSheetDismiss: (() -> Void)? {
        get { self[BookDetailSheetDismissKey.self] }
        set { self[BookDetailSheetDismissKey.self] = newValue }
    }
}

struct BookDetailView: View {
    let item: LibraryItem
    // UI-10 (REVIEW_2026-08-12.md): the full player is a `ZStack` overlay inside
    // `ContentView`, not a system sheet — so it renders *behind* an actual `.sheet`.
    // Every call site that presents this view as the root of a sheet-presented
    // `NavigationStack` (`ContentView`'s Spotlight/deep-link `deepLinkedItem`,
    // `PlayerView`'s `showBookDetails` and the queue's `detailItem`) passes `true` here;
    // every plain pushed `NavigationLink` destination (Home, Library, Series, Authors,
    // Collections/Playlists, Downloads) leaves it at the default `false`. Used below to
    // dismiss the enclosing sheet before triggering `showFullPlayer`, so the player
    // actually becomes visible instead of materializing invisibly behind the sheet.
    var isPresentedModally: Bool = false
    @Environment(PlayerViewModel.self) var playerViewModel
    @Environment(LibraryViewModel.self) var libraryViewModel
    @Environment(AuthViewModel.self) var authViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bookDetailSheetDismiss) var inheritedSheetDismiss
    // HIG audit 2026-09-17 M5: drives the metadata grid's accessibility-size layout below.
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    // Critique 2026-10-05 (Book Detail): the cover's extra hairline is Dark-only; Light already
    // gets `shelfElevation`'s border, so drawing both gave Light two edges.
    @Environment(\.colorScheme) var colorScheme
    // Critique 2026-10-06 (distill, user decision): while this screen's pinned Play bar is up the
    // mini player steps aside (one play control). The tab this stack sits in, this screen's
    // owner id, and the token of its live registration; see `updateMiniPlayerSuppression()`.
    @Environment(\.shelfTabIndex) var shelfTabIndex
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var miniPlayerSuppressionOwner = UUID()
    @State var miniPlayerSuppressionToken: UUID?
    /// Critique 2026-10-06 (harden): this pushed screen's registration as the host of the
    /// single-book Undo toast (`PlayerViewModel.progressToastHosts`); see `updateProgressToastHost()`.
    @State var progressToastToken: UUID?
    /// Critique 2026-10-06 (harden): the bookmark fetch failed (it used to look like "no bookmarks").
    @State var bookmarksLoadFailed = false
    @State var isOnScreen = false
    @State var episodeFilter: PodcastEpisodeList.Filter = .all
    @State var episodeOrder: PodcastEpisodeList.Order = .newestFirst
    /// Played state just set from an episode's context menu, until the progress map catches up.
    @State var episodePlayedOverride: [String: Bool] = [:]
    /// Batch 505 (scan 2026-12-11 B4): the episode whose full notes sheet is open.
    @State var episodeDetails: PodcastEpisode?
    @State var detailedItem: LibraryItem?
    // Design review (14 Aug 2026), item 4: chapters/bookmarks used to expand inline in
    // the scroll body — replaced with a compact row that opens a sheet (see
    // `chaptersRow`/`bookmarksRow` and the `.sheet` modifiers in `body`), demoting them
    // to reference material you open on demand rather than something scrolled past on
    // every visit to this screen.
    @State var showChaptersSheet = false
    @State var showBookmarksSheet = false
    /// Batch 424: Search in Book sheet.
    @State var showTranscriptSearch = false
    /// Batch 499 (REVIEW 2026-11-11 F24): the full transcript sheet.
    @State var showFullTranscript = false
    /// Batch 499 (REVIEW 2026-11-11 F9): Share a Listening Link sheet.
    @State var showListeningLink = false
    @State var isLoading = true
    /// Polish pass (J3-4): the detail fetch failed with no local copy to show.
    @State var detailLoadFailed = false
    @State private var downloadManager = DownloadManager.shared
    @State var strippedDescription = ""   // HTML stripped once, off the render path
    @State var bookmarks: [AudioBookmark] = []
    @State var showResetConfirm = false
    @State var showRemoveDownloadConfirm = false
    @State var shareSession: ShareSession?
    @State var editingBookmark: AudioBookmark?
    @State var editNoteText = ""
    // Local free-text note (not the server `title`), edited alongside it below.
    @State var editNoteBody = ""
    @State var notesStore = BookmarkNotesStore.shared
    /// Critique 2026-10-06 (harden): Delete in the bookmark sheet offers Undo, through the
    /// shared `BookmarkDeleteUndo` (also used by the player's sheet and All Bookmarks).
    @State var bookmarkUndo = BookmarkDeleteUndo()
    /// Critique 2026-10-06 (harden): Edit Bookmark's Save waits for the result; a failure
    /// keeps the sheet open with this message.
    @State var editSaveError: String?
    @State var isSavingEdit = false
    /// Critique 2026-10-06 (harden): a short note from the ••• menu's series actions when
    /// there was nothing to do ("no next book", "nothing to download").
    @State var menuNotice: String?
    /// Batch 450: read here too so the Transcript row's place in `bookToolsList` follows the setting.
    /// Batch 490 (REVIEW 2026-11-11 F19): the Siri tip's own close button turns this off for good.
    @AppStorage("bookDetail.siriTipVisible") private var siriTipVisible = true
    @State var exportPayload: SharePayload?
    @State var descriptionExpanded = false
    @State var showEbookReader = false
    // Batch 490 (REVIEW 2026-11-11 F11a): e-reader devices the server lets this user send to (empty = no menu item).
    @State var eReaderDevices: [EReaderDevice] = []
    @State var showEReaderDialog = false
    @State var recapText: String?
    @State var recapIsGenerated = false
    /// Batch 428: "Previously On…" offered in the recap card after a few days away (iOS 26+).
    @State var recapOfferShown = false
    @State var showIntelligenceRecap = false
    /// Batch 429: X-Ray and Ask the Book sheets.
    @State var showXRay = false
    @State var showAskBook = false
    /// Batch 454/455: Recommend to… and Book Club (both need a household).
    @State var showRecommend = false
    @State var addToListKind: AddToListSheet.Kind?
    @State var showBookClub = false
    @State var householdStore = HouseholdStore.shared

    var displayItem: LibraryItem {
        detailedItem ?? item
    }

    /// Batch 427 (Section E): bumped when chapters made on this device are saved or reset, so
    /// the resolved list below (read through a non-observable cache) is read again.
    @State private var chapterOverrideRevision = 0

    /// The chapters this screen shows and counts: the ones made on this device when they
    /// still apply, else the server's.
    var displayChapters: [Chapter] {
        _ = chapterOverrideRevision
        return ChapterOverrideStore.resolvedChapters(itemId: displayItem.id, server: displayItem.chapters)
    }

    /// No "couldn't read N chapters" note once the server's list has been replaced.
    var displayDroppedChapterCount: Int {
        _ = chapterOverrideRevision
        return ChapterOverrideStore.isApplied(itemId: displayItem.id, server: displayItem.chapters)
            ? 0 : displayItem.droppedChapterCount
    }

    /// Critique 2026-10-05 (Book Detail, 2nd): closes the enclosing sheet, if any, before the
    /// full player is asked to show. Root of a sheet: `dismiss()` closes it. Pushed inside a
    /// sheet: `dismiss()` would only pop, so use the root's action from the environment.
    func closeSheetIfModal() {
        if isPresentedModally {
            dismiss()
        } else {
            inheritedSheetDismiss?()
        }
    }

    /// Prefer the shared progress map (kept current across the app), falling back to
    /// whatever progress the item itself carries.
    /// Listening only (Batch 497): the play labels, time left, chapter shading and Reset follow it.
    var resolvedProgress: Double {
        libraryViewModel.progressFor(itemId: displayItem.id)?.progress ?? displayItem.progressPercent
    }

    /// Batch 497 (REVIEW 2026-11-11 L12): what the header's bar shows. Reading for an
    /// ebook-only book, listening for anything with audio (`LibraryItem.shownProgress`).
    var headerProgress: Double {
        displayItem.shownProgress(libraryViewModel.progressFor(itemId: displayItem.id))
    }

    var resolvedFinished: Bool {
        libraryViewModel.progressFor(itemId: displayItem.id)?.isFinished ?? displayItem.isFinished
    }

    /// Position (seconds) used to shade each chapter row as finished / in-progress in
    /// the chapter sheet (see `ChapterRow`) — P-5 (REVIEW_2026-09-14_DESIGN.md). Live
    /// playback position when this book is the one actually playing right now,
    /// otherwise the book's last-saved progress translated into seconds so a book
    /// that isn't currently playing still shows which chapters were already heard.
    var chapterProgressPosition: Double {
        if playerViewModel.currentBook?.id == displayItem.id {
            return playerViewModel.currentTime
        }
        return resolvedProgress * displayItem.duration
    }

    /// Listening time left for an in-progress book at its resolved speed, e.g.
    /// "≈3h 20m left at 1.5×". Nil for finished / unstarted books.
    var listeningTimeLeftText: String? {
        guard !resolvedFinished, resolvedProgress > 0 else { return nil }
        let duration = displayItem.duration
        guard duration > 0 else { return nil }
        let remaining = duration * (1 - min(resolvedProgress, 1))
        guard remaining > 60 else { return nil }
        let speed = SettingsStore.resolvedSpeed(forItem: displayItem.id)
        let listening = remaining / max(speed, 0.1)
        let speedText = String(format: "%g×", speed)
        // Critique 2026-10-05 (Book Detail, 2nd): one "time left" form everywhere: speed-adjusted
        // with a leading ≈ (the loaded-state readout says "≈… left in book" the same way).
        return speed != 1
            ? String(localized: "≈\(listening.formattedDuration) left in book at \(speedText)", comment: "Time left in a book at the listener's speed; %1$@ is a duration like 3h 20m, %2$@ is a speed like 1.5×")
            : String(localized: "≈\(listening.formattedDuration) left in book", comment: "Time left in a book; %@ is a duration like 3h 20m")
    }

    var body: some View {
        ZStack {
            Color.shelfBackground
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 24) {
                    // Cover Art & Info Header
                    headerSection

                    // A podcast show is played episode-by-episode, not as one continuous
                    // "book" — the usual Play/download actions below assume the latter, so
                    // podcasts get their own episode list instead (see `episodesSection`).
                    // Scope note: streaming-only for now, no per-episode downloads yet.
                    if displayItem.isPodcast {
                        episodesSection
                    } else if displayItem.isEbookOnly, let note = ebookFormatNote {
                        // Critique 2026-10-05 (Book Detail): the Read button itself is pinned
                        // now (see `pinnedEbookBar`); only the unsupported-format note stays inline.
                        Typo.fine(Text(note))
                            .foregroundStyle(Color.shelfMuted)
                            .multilineTextAlignment(.center)
                    }
                    // Design review (14 Aug 2026), item 4: Play/Resume moved out of
                    // the scroll body entirely, into `pinnedPlayBar` below (a
                    // `safeAreaInset(edge: .bottom)` bar) — it's the one thing this
                    // screen exists for, and used to be competing for attention with
                    // "Show more" on the description and a genre chip row further
                    // down, reachable only by scrolling past however long the
                    // description happened to be.
                    //
                    // P-4 (REVIEW_2026-09-14_DESIGN.md): the download action used to
                    // render here too, as its own full-width "Download for Offline"
                    // block — the first thing under the cover, ahead of About/Genres,
                    // which made a secondary action outrank the jacket itself. It now
                    // lives as a compact icon button in `headerSection`'s metadata row,
                    // right beside the duration/chapter-count line — see
                    // `BookDetailDownloadSection` below for the same states (not
                    // downloaded / downloading / paused / downloaded / failed-retry)
                    // moved into that compact form.

                    // Spinner while the detailed item (description, chapters, bookmarks)
                    // is still loading, so the sections don't just pop in silently.
                    if isLoading && detailedItem == nil {
                        ProgressView()
                            // U6 (REVIEW_2026-08-20_UI_SECURITY.md): raw `shelfAmber` as a
                            // spinner tint is a foreground, not a fill — 1.87:1 in Light,
                            // under the 3:1 non-text floor. `shelfAmberText` (no opacity)
                            // is the safe token. LS-13 (docs/design-review.md, Round 3):
                            // routed through the shared `.shelfSpinner()` helper.
                            .shelfSpinner()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }

                    // Design review (14 Aug 2026), item 4: Chapters/Bookmarks demoted
                    // from full inline (collapsible) sections to compact rows that open
                    // a sheet — see `chaptersRow`/`bookmarksRow`. They're structurally
                    // reference material (checking where you are, jumping to a saved
                    // moment), not part of deciding whether to listen, so they no
                    // longer add their own full list length to this screen's scroll.
                    // Batch 450: Chapters, Bookmarks, Transcript, X-Ray, Ask the Book and Read the
                    // Book were up to five separate cards. They are now one grouped list of rows
                    // (HIG Lists and tables: inset grouped rows with a trailing value and chevron).
                    if detailLoadFailed {
                        detailLoadFailedRow
                    }

                    bookToolsList

                    // Item 11 (REVIEW-2026-09-09-REMAINING.md): chapters the server sent
                    // in a shape this client can't use are dropped rather than failing
                    // the whole item (see `Media.init(from:)`), so the reader is told
                    // once, quietly, instead of the book silently having fewer chapters
                    // than the server shows. Only shown here when EVERY chapter was
                    // dropped — the row above is then hidden (there is no list to open),
                    // and the book would otherwise read as simply chapterless. When some
                    // chapters survived, the same note is the last row of the chapter
                    // sheet, next to the list it describes.
                    if displayChapters.isEmpty,
                       let note = Chapter.droppedChapterNote(count: displayDroppedChapterCount) {
                        Typo.supporting(Text(note))
                            .foregroundStyle(Color.shelfMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    // Critique 2026-10-05 (Book Detail): Chapters/Bookmarks now sit above
                    // Details (they are the "where am I / jump" tools; Details is last-resort
                    // reference).
                    detailsSection

                    // Batch 490 (REVIEW 2026-11-11 F19): the system Siri tip for "Play <book> in
                    // ShelfHead" (the App Shortcut in `ShelfHeadShortcuts`), last on the page so it
                    // never sits between the reader and the book. Audiobooks only; dismissing it
                    // hides it on every book.
                    if !displayItem.isPodcast && !displayItem.isEbookOnly {
                        SiriTipView(intent: Self.playIntent(for: displayItem), isVisible: $siriTipVisible)
                            .siriTipViewStyle(.automatic)
                    }

                    // Critique 2026-10-05 (Book Detail): the trailing `Spacer(minLength:)` is
                    // gone. Inside a scroll view it never stretched, so it was only a dead band
                    // above the pinned bar; the bar's safe-area inset already reserves the space.
                }
                // Batch 218 (R9): propagates `Space.pageH` — this screen used 16pt
                // margins like `LibraryView`/`SeriesBrowseView`, one of the review's
                // named mismatches against Home/Downloads' 20pt. No grid here, so
                // no column-solve arithmetic needed first (unlike `LibraryView`).
                .padding(.horizontal, Space.pageH)
                .padding(.top, 16)
                // Cap + centre the column on iPad / landscape so it doesn't stretch.
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity)
            }
            // Batch 504: a nearly opaque bottom edge under the pinned bar on iOS 26+, so body
            // text never shows through its caption (pushed page and split-view detail alike).
            .modifier(PinnedBarScrollEdge())
        }
        // Design review (14 Aug 2026), item 4: pins Play/Resume (+ a compact progress
        // readout) to the bottom of the screen for the standard audiobook case, so it's
        // reachable without scrolling regardless of how long the description or genre
        // list happens to be — the one thing this screen exists for. Podcasts/ebooks
        // don't get this bar: they each have their own clear per-row entry point
        // (episode rows, the "Read" button) instead of one book-level Play action.
        //
        // LG-1 (docs/visual-design-review.md, Round V2): on iOS 26+ this is a
        // `safeAreaBar`, so the system draws its scroll-edge effect and content dissolves
        // under the bar instead of showing through a hand-built translucent slab. The
        // iOS 17–25 path keeps `safeAreaInset` and the card-coloured material. See
        // `PinnedBottomBar`.
        // Critique 2026-10-06 (harden): inside the pinned bar's inset, so the note sits above
        // the Play bar rather than on it.
        .toast(message: $menuNotice, style: .info, duration: 3)
        // Critique 2026-10-06 (harden): the single-book Mark Finished / Reset Undo, hosted here
        // (inside the pinned bar's inset, like the note above) so it sits above the Play bar.
        // Was: modal details hosted it after the bar (so on top of it), and pushed details left
        // it to `ContentView`'s root slot, whose inset only knows the tab bar. A pushed screen
        // registers as the host (`progressToastToken`) and the root copy stands down; in a sheet
        // the root is covered anyway.
        .toast(message: hostsProgressUndo ? Binding(
                    get: { libraryViewModel.progressUndoMessage },
                    set: { libraryViewModel.progressUndoMessage = $0 }
               ) : .constant(nil),
               style: .success, duration: 6,
               action: ToastAction(label: "Undo") { libraryViewModel.undoLastProgressChange() })
        .modifier(PinnedBottomBar {
            pinnedBar
        })
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // HIG audit 2026-09-17 L17: monochrome toolbar icons (see View.monochromeToolbarItem)
            // F9 (REVIEW_2026-09-04_UI.md): presented as a sheet (deep link, Spotlight,
            // Handoff) this screen had no visible way out — the nav bar held only the
            // overflow menu, and the sheet's own grabber is the sole affordance. Pushed
            // from Library it gets a real back button, so this is scoped to the modal
            // case rather than adding a redundant second dismiss to the pushed one.
            if isPresentedModally {
                ToolbarItem(placement: .topBarLeading) {
                    // iPhone Duo (§2): a titled Label so the item can sit in the side bar.
                    Button { dismiss() } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .monochromeToolbarItem()
                }
            }
            #if canImport(SwiftUI, _version: 8.0.85)
            if #available(iOS 27.0, *) {
                // iPhone Duo (§2): fold the app-owned "more" menu into the system overflow menu.
                ToolbarOverflowMenu { moreOptionsMenuContent }
            } else {
                ToolbarItem(placement: .topBarTrailing) { moreOptionsMenu }
            }
            #else
            ToolbarItem(placement: .topBarTrailing) { moreOptionsMenu }
            #endif
        }
        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
        .confirmationDialog("Reset progress for this book?",
                            isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("Reset Progress", role: .destructive) {
                runProgressAction { await libraryViewModel.resetProgress(item: displayItem) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Critique 2026-10-06 (harden): Reset now has an Undo toast
            // (`LibraryViewModel.progressUndoMessage`), so the copy no longer says it can't.
            Text("This clears your listening position and finished status on the server. You can undo this right after.")
        }
        .systemChromeTint()
        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
        // Critique 2026-10-06 (harden): shared wording with the List swipe and long-press menu.
        .confirmationDialog(RemoveDownloadConfirmation.title,
                            isPresented: $showRemoveDownloadConfirm, titleVisibility: .visible) {
            Button(RemoveDownloadConfirmation.button, role: .destructive) {
                downloadManager.removeDownload(itemId: displayItem.id)
                Haptics.impact(.medium)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(RemoveDownloadConfirmation.message(title: displayItem.title))
        }
        .systemChromeTint()
        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
        // Batch 490 (REVIEW 2026-11-11 F11a): pick the device; the result comes back as the menu's toast.
        .confirmationDialog("Send to E-reader", isPresented: $showEReaderDialog, titleVisibility: .visible) {
            ForEach(eReaderDevices) { device in
                Button(device.name) { sendToEReader(device) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your server emails the ebook to the device you choose.")
        }
        .systemChromeTint()
        .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
        // Batch 490 (REVIEW 2026-11-11 F11a): the device list only matters for a book with an ebook file.
        .task(id: displayItem.media?.ebookFile != nil) {
            guard displayItem.media?.ebookFile != nil else { eReaderDevices = []; return }
            eReaderDevices = (try? await AudiobookshelfAPI.shared.getEReaderDevices()) ?? []
        }
        .sheet(item: $shareSession) { session in
            ShareComposerSheet(context: session.context)
        }
        // Batch 495 (REVIEW 2026-11-11 L13): a full-screen cover, not a sheet. As a sheet, a
        // downward drag at the top of a chapter dismissed the book mid-read. The reader's
        // toolbar has the labelled Close button (`SheetCloseButton`). Listen from Here keeps
        // the reader open and starts the audio (`openPlayer: false`), as it did in the sheet.
        .fullScreenCover(isPresented: $showEbookReader) {
            EbookReaderView(item: displayItem, onListen: { time in listenFromReader(at: time) })
        }
        // Design review (14 Aug 2026), item 4: Chapters/Bookmarks demoted to sheets.
        // iOS 26/27 Liquid Glass polish pass (26 August 2026): added
        // `.presentationDetents([.medium, .large])` + `.presentationDragIndicator`,
        // matching the same fix made to `PlayerView`'s `ChapterListSheet`/
        // `BookmarksSheet`. `.presentationBackground(.thinMaterial)` deliberately
        // NOT added here either — `chaptersSheetContent`/`bookmarksSheetContent`
        // both paint their own opaque `Color.shelfBackground.ignoresSafeArea()`, so
        // it would sit invisibly behind that fill; see `PlayerView`'s identical note
        // on its own three sheets for the full reasoning.
        .onReceive(NotificationCenter.default.publisher(for: .shelfheadChapterOverrideChanged)) { _ in
            chapterOverrideRevision += 1
        }
        .sheet(isPresented: $showChaptersSheet) {
            chaptersSheetContent
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showTranscriptSearch) {
            TranscriptSearchSheet(itemId: displayItem.id, bookTitle: displayItem.title,
                                  chapters: displayChapters,
                                  onSelect: { time in jumpFromSheet { playerViewModel.seek(to: time, reason: .search) } })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // Batch 499 (REVIEW 2026-11-11 F24): the whole transcript; closes first when a sentence is tapped,
        // as Search in Book does, because the tap may start this book.
        .sheet(isPresented: $showFullTranscript) {
            FullTranscriptSheet(itemId: displayItem.id, bookTitle: displayItem.title,
                                chapters: displayChapters, dismissOnSelect: true,
                                onSelect: { time in jumpFromSheet { playerViewModel.seek(to: time, reason: .search) } })
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // Batch 499 (REVIEW 2026-11-11 F9)
        .sheet(isPresented: $showListeningLink) {
            ListeningLinkSheet(itemId: displayItem.id, bookTitle: displayItem.title)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showIntelligenceRecap) {
            // Batch 490 (REVIEW 2026-11-11 P5): this book may not be the loaded one, so hand the
            // sheets its chapters; moments then read "12:44 · Chapter 3" as they do in the player.
            RecapSheet(itemId: displayItem.id, title: displayItem.title, author: displayItem.authorName,
                       chapters: displayChapters)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showXRay) {
            XRaySheet(itemId: displayItem.id, title: displayItem.title,
                      onSeek: { time, reason in jumpFromSheet { playerViewModel.seek(to: time, reason: reason) } },
                      chapters: displayChapters)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAskBook) {
            AskBookSheet(itemId: displayItem.id, title: displayItem.title, author: displayItem.authorName,
                         onSeek: { time, reason in jumpFromSheet { playerViewModel.seek(to: time, reason: reason) } },
                         chapters: displayChapters)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $addToListKind) { kind in
            AddToListSheet(item: displayItem, kind: kind)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showRecommend) {
            RecommendBookSheet(item: displayItem)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBookClub) {
            BookClubView(item: displayItem, chapters: displayChapters,
                         myPositionSeconds: chapterProgressPosition, isFinished: resolvedFinished)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showBookmarksSheet) {
            bookmarksSheetContent
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .task { await loadDetail() }
        .reexpandsTabBarOnAppear()
        // Critique 2026-10-06 (distill): hide the mini player while this pinned bar is up.
        .onAppear {
            isOnScreen = true
            updateMiniPlayerSuppression()
            updateProgressToastHost()
        }
        .onDisappear {
            isOnScreen = false
            updateMiniPlayerSuppression()
            updateProgressToastHost()
        }
        // The detail fetch can turn a placeholder into an ebook-only item (no play control).
        .onChange(of: suppressesMiniPlayer) { _, _ in updateMiniPlayerSuppression() }
        // Only the sheet's root publishes its dismiss action; pushed details keep inheriting it.
        .transformEnvironment(\.bookDetailSheetDismiss) { value in
            if isPresentedModally { value = { dismiss() } }
        }
    }
}

#Preview {
    NavigationStack {
        BookDetailView(item: LibraryItem(
            id: "test",
            ino: nil,
            libraryId: nil,
            mediaType: "book",
            media: nil,
            numFiles: nil,
            size: nil,
            addedAt: nil,
            updatedAt: nil,
            mediaProgress: nil
        ))
    }
    .environment(PlayerViewModel())
    .environment(LibraryViewModel())
}
