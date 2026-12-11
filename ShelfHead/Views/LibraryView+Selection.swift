// Select mode for `LibraryView`: the bulk-action copy, the select-mode chrome and the
// bulk actions themselves.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

extension LibraryView {
    // MARK: - Select mode copy (Library browse plan §3.2, 2026-10-05; pinned by LibrarySelectionCopyTests)

    /// The three bulk actions in the select-mode bar. Glyphs match the swipe actions and
    /// `BookContextMenu`.
    enum BulkAction: CaseIterable {
        // Batch 496 (REVIEW 2026-11-11 D5): Remove Download, for the selected books on this device.
        case upNext, download, removeDownload, markFinished

        /// The short visible label under the glyph.
        var title: String {
            switch self {
            case .upNext: return String(localized: "Up Next", comment: "Bulk action label under the glyph in the Library select-mode bar: add the selected books to the Up Next queue")
            case .download: return String(localized: "Download", comment: "Bulk action label under the glyph in the Library select-mode bar (verb)")
            // The list swipe's wording and glyph for the same action.
            case .removeDownload: return String(localized: "Remove", comment: "Bulk action label under the glyph in the Library select-mode bar: delete the selected books' downloads from this device")
            case .markFinished: return String(localized: "Mark Finished", comment: "Bulk action label under the glyph in the Library select-mode bar")
            }
        }

        var systemImage: String {
            switch self {
            case .upNext: return "text.badge.plus"
            case .download: return "arrow.down.circle"
            case .removeDownload: return "trash"
            case .markFinished: return "checkmark.circle"
            }
        }
    }

    /// The nav title while selecting, the Photos convention: "Select Books", "1 Book",
    /// "12 Books" (short, per HIG Toolbars' title guidance).
    static func selectionTitle(count: Int) -> String {
        switch count {
        case ..<1: return String(localized: "Select Books", comment: "Library navigation title while in select mode with nothing selected")
        case 1: return String(localized: "1 Book", comment: "Library navigation title in select mode with one book selected")
        default: return String(localized: "\(count) Books", comment: "Library navigation title in select mode; %lld is the number of selected books")
        }
    }

    /// "1 book" / "12 books", the count phrase the select-mode sentences below embed.
    private static func booksPhrase(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 book", comment: "Count phrase for exactly one book, embedded in select-mode sentences")
            : String(localized: "\(count) books", comment: "Count phrase for several books, embedded in select-mode sentences; %lld is the count")
    }

    /// The spoken label for a bulk action, carrying the count ("Download 12 books").
    /// With nothing selected it is the plain action name.
    static func bulkActionLabel(_ action: BulkAction, count: Int) -> String {
        let books = booksPhrase(count)
        switch action {
        case .upNext: return count < 1
            ? String(localized: "Add to Up Next", comment: "Accessibility label for the bulk Up Next action with nothing selected")
            : String(localized: "Add \(books) to Up Next", comment: "Accessibility label for the bulk Up Next action; %@ is a count phrase like '12 books'")
        case .download: return count < 1
            ? String(localized: "Download", comment: "Accessibility label for the bulk Download action with nothing selected (verb)")
            : String(localized: "Download \(books)", comment: "Accessibility label for the bulk Download action; %@ is a count phrase like '12 books'")
        // Batch 496 (D5): here `count` is how many of the selected books are downloaded.
        case .removeDownload: return count < 1
            ? String(localized: "Remove Downloads", comment: "Accessibility label for the bulk Remove Download action when none of the selection is downloaded")
            : String(localized: "Remove \(downloadsPhrase(count))", comment: "Accessibility label for the bulk Remove Download action; %@ is a count phrase like '3 downloads'")
        case .markFinished: return count < 1
            ? String(localized: "Mark Finished", comment: "Accessibility label for the bulk Mark Finished action with nothing selected")
            : String(localized: "Mark \(books) finished", comment: "Accessibility label for the bulk Mark Finished action; %@ is a count phrase like '12 books'")
        }
    }

    /// "Mark 12 books finished?" (plan §3.2 "Confirm").
    static func markFinishedConfirmTitle(count: Int) -> String {
        String(localized: "Mark \(booksPhrase(count)) finished?", comment: "Confirmation dialog title; %@ is a count phrase like '12 books'")
    }

    /// The destructive button, Series detail's wording: "Mark 12 Finished".
    static func markFinishedConfirmButton(count: Int) -> String {
        String(localized: "Mark \(count) Finished", comment: "Destructive confirmation button; %lld is the number of books")
    }

    /// "This updates 12 books on the server. 3 are in progress — their positions will be
    /// replaced. You can undo this right after." The in-progress sentence is left out when
    /// nothing would lose a position (PRODUCT.md principle 2: say what will be lost).
    static func markFinishedConfirmMessage(count: Int, inProgress: Int) -> String {
        // Whole sentences, so each can be translated (and re-ordered) on its own.
        var sentences = [String(localized: "This updates \(booksPhrase(count)) on the server.", comment: "Mark Finished confirmation, first sentence; %@ is a count phrase like '12 books'")]
        let started = min(max(inProgress, 0), max(count, 0))
        if started == 1 {
            sentences.append(count == 1
                ? String(localized: "It\u{2019}s in progress \u{2014} its position will be replaced.", comment: "Mark Finished confirmation: the single selected book is in progress")
                : String(localized: "1 is in progress \u{2014} its position will be replaced.", comment: "Mark Finished confirmation: one of several selected books is in progress"))
        } else if started > 1 {
            sentences.append(String(localized: "\(started) are in progress \u{2014} their positions will be replaced.", comment: "Mark Finished confirmation: several selected books are in progress; %lld is how many"))
        }
        sentences.append(String(localized: "You can undo this right after.", comment: "Mark Finished confirmation, last sentence"))
        return LocalizedText.sentences(sentences)
    }

    /// The Undo toast after a bulk Mark Finished. A partial failure says how many didn't
    /// update; those stay selected for Try Again (plan §3.2 "Partial failure").
    static func markedFinishedToast(succeeded: Int, failed: Int) -> String {
        if failed > 0 {
            return String(localized: "Marked \(succeeded) finished. \(booksPhrase(failed)) couldn\u{2019}t be updated. Try again.", comment: "Toast after a partly failed bulk Mark Finished; first %lld is how many succeeded, %@ is a count phrase like '2 books' for the failures")
        }
        return String(localized: "Marked \(succeeded) finished", comment: "Toast after a bulk Mark Finished; %lld is the number of books")
    }

    /// Nothing updated at all: "2 books couldn't be updated. Try again."
    static func bulkFinishFailureMessage(count: Int) -> String {
        String(localized: "\(booksPhrase(count)) couldn\u{2019}t be updated. Try again.", comment: "Bulk Mark Finished failed entirely; %@ is a count phrase like '2 books'")
    }

    /// Undo didn't restore every book. Each one is still undoable from Recent Changes
    /// (Critique 2026-10-06 (harden): the screen's new name, was "Playback History").
    static func undoFailureMessage(count: Int) -> String {
        String(localized: "Couldn\u{2019}t undo \(booksPhrase(count)). Try again from Recent Changes.", comment: "Undo of bulk Mark Finished failed; %@ is a count phrase like '2 books'. 'Recent Changes' is a screen name")
    }

    /// "Download 12 books?" (plan §3.2 "Bulk Download limits").
    static func downloadConfirmTitle(count: Int) -> String {
        // Batch 400: the same keys `BulkDownloadPlan.summary` opens with, so
        // `downloadConfirmDetail` can strip it in every language, not only English.
        count == 1 ? String(localized: "Download 1 book?")
                   : String(localized: "Download \(count) books?", comment: "Bulk download confirmation. %lld is the number of books (2 or more)")
    }

    /// `BulkDownloadPlan.summary` minus its leading question (which is the dialog title),
    /// so the dialog doesn't say it twice. Falls back to the whole summary.
    static func downloadConfirmDetail(summary: String, count: Int) -> String {
        let title = downloadConfirmTitle(count: count)
        guard summary.hasPrefix(title) else { return summary }
        return String(summary.dropFirst(title.count)).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Batch 496 (REVIEW 2026-11-11 D5): bulk Remove Download copy (pinned by Batch496LibraryBulkRemoveTests)

    /// "1 download" / "3 downloads". The number is formatted first, so it never gets digit grouping.
    static func downloadsPhrase(_ count: Int) -> String {
        let number = String(count)
        return count == 1
            ? String(localized: "1 download", comment: "Count phrase for exactly one download, embedded in select-mode sentences")
            : String(localized: "\(number) downloads", comment: "Count phrase for several downloads, embedded in select-mode sentences; %@ is the count")
    }

    /// "Remove 3 downloads?"
    static func removeDownloadsConfirmTitle(count: Int) -> String {
        String(localized: "Remove \(downloadsPhrase(count))?", comment: "Bulk Remove Download confirmation title; %@ is a count phrase like '3 downloads'")
    }

    /// The destructive button: "Remove Download" for one (the single-book wording), "Remove 3 Downloads".
    static func removeDownloadsConfirmButton(count: Int) -> String {
        guard count != 1 else { return RemoveDownloadConfirmation.button }
        let number = String(count)
        return String(localized: "Remove \(number) Downloads", comment: "Destructive bulk confirmation button; %@ is the number of downloads")
    }

    /// Says what goes (the size, when known) and what stays (progress), like the single-book dialog.
    static func removeDownloadsConfirmMessage(bytes: Int64) -> String {
        guard bytes > 0 else {
            return String(localized: "The audio will be deleted from this device. Your progress is kept.", comment: "Bulk Remove Download confirmation message when the size isn't known")
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "\(size) will be deleted from this device. Your progress is kept.", comment: "Bulk Remove Download confirmation message; %@ is a size like '1.2 GB'")
    }

    /// The toast once they're gone.
    static func removedDownloadsToast(count: Int, bytes: Int64) -> String {
        guard bytes > 0 else {
            return String(localized: "Removed \(downloadsPhrase(count))", comment: "Toast after a bulk Remove Download; %@ is a count phrase like '3 downloads'")
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "Removed \(downloadsPhrase(count)), freeing \(size)", comment: "Toast after a bulk Remove Download; first %@ is a count phrase like '3 downloads', second a size like '1.2 GB'")
    }

    /// The line above the action bar: progress while marking, the reason while offline,
    /// nothing otherwise.
    static func selectionStatusLine(isMarkingFinished: Bool, markingCount: Int, serverReachable: Bool) -> String? {
        if isMarkingFinished {
            return String(localized: "Marking \(booksPhrase(markingCount)) finished\u{2026}", comment: "Status line while bulk Mark Finished runs; %@ is a count phrase like '12 books'")
        }
        if !serverReachable { return String(localized: "Offline. Download and Mark Finished need your server.", comment: "Status line above the select-mode action bar when offline") }
        return nil
    }
}

extension LibraryView {
    // MARK: - Select mode chrome (Library browse plan §3.2, 2026-10-05)

    /// Everything select mode adds around the Library: the tab-bar signals, the Mark
    /// Finished and Download confirmations, the Undo toast, and the exit triggers. Kept off
    /// `mainContent`'s long modifier chain so each half type-checks on its own.
    func selectModeChrome<Content: View>(_ content: Content) -> some View {
        content
            // Step 10's contract: the legacy `RetroTabBar` hides while this is true.
            .preference(key: LibrarySelectingPreferenceKey.self, value: isSelecting)
            // The iOS 26 native `TabView` (`toolbar(_:for:)`, iOS 16.0). A no-op on the legacy
            // shell, which has no system tab bar.
            .toolbar(isSelecting ? .hidden : .automatic, for: .tabBar)
            .tint(Color.shelfAmberText) // CO-7: see systemChromeTint()
            // Plan §3.2 "Undo": 6 s, and under VoiceOver it persists with focus on Undo
            // (the mini player's Undo pattern, built into `toast(action:)`).
            .toast(message: $finishUndoMessage, style: .success, duration: 6, bottomInset: bottomInset,
                   action: ToastAction(label: "Undo") { undoMarkFinished() })
            .toast(message: $bulkErrorMessage, duration: 4, bottomInset: bottomInset)
            .toast(message: $bulkInfoMessage, style: .success, duration: 4, bottomInset: bottomInset)   // Batch 496 (D5)
            // Exit triggers (plan §3.2 "Reach", §5): sort, filter or account change.
            .onChange(of: libraryViewModel.sortOption) { _, _ in queryChanged() }
            .onChange(of: libraryViewModel.sortDescending) { _, _ in queryChanged() }
            .onChange(of: libraryViewModel.progressFilter) { _, _ in queryChanged() }
            .onChange(of: libraryViewModel.attributeFilter) { _, _ in queryChanged() }   // Batch 499 (F3)
            .onChange(of: libraryViewModel.downloadedOnly) { _, _ in queryChanged() }
            .onChange(of: libraryViewModel.smartFilter) { _, _ in queryChanged() }
            .onChange(of: libraryViewModel.selectedLibrary?.id) { _, _ in queryChanged() }
            .onReceive(NotificationCenter.default.publisher(for: .shelfheadAccountChanged)) { _ in
                exitSelectMode()
                scroll.reset()
            }
    }

    /// A different result set: leave select mode and go back to the top (plan §5).
    private func queryChanged() {
        exitSelectMode()
        scroll.reset()
        resetScrollSignal &+= 1
    }

    // MARK: - Select mode (Library browse plan §3.2, 2026-10-05)

    /// Select is offered in Books scope with a result set on screen, never while searching
    /// (plan §11: no select mode in search) or during the first load (§5).
    var canEnterSelectMode: Bool {
        browseMode == .books && !libraryViewModel.isPodcastLibrary   // Batch 492 (L2): bulk actions are book-level
            && searchText.isEmpty && !showsBooksSkeleton && booksWindow.total > 0
    }

    /// `BookContextMenu`'s "Select" hook: enters select mode with that book selected.
    var contextMenuSelectAction: ((LibraryItem) -> Void)? {
        guard canEnterSelectMode, !isSelecting else { return nil }
        return { item in enterSelectMode(with: item) }
    }

    func enterSelectMode(with item: LibraryItem?) {
        guard canEnterSelectMode else { return }
        selection = []
        selectedItemsById = [:]
        if let item {
            selection = [item.id]
            selectedItemsById[item.id] = item
        }
        isSelecting = true
        libraryViewModel.loadSmallResultForSelectAll()
        AccessibilityNotification.Announcement("Select mode. Double tap books to select them.").post()
    }

    /// Done, any action that completes, or an exit trigger (mode, filter, sort, library or
    /// account change, search start, leaving the tab).
    func exitSelectMode() {
        guard isSelecting || !selection.isEmpty else { return }
        isSelecting = false
        selection = []
        selectedItemsById = [:]
        showMarkFinishedConfirm = false
        pendingDownloadPlan = nil
        pendingRemovalPlan = nil
    }

    func toggleSelection(_ item: LibraryItem) {
        Haptics.selection()
        if selection.contains(item.id) {
            selection.remove(item.id)
            selectedItemsById[item.id] = nil
        } else {
            selection.insert(item.id)
            selectedItemsById[item.id] = item
        }
    }

    /// Selected books in on-screen order (Up Next appends in that order, plan §3.2), then any
    /// whose page has been evicted, from the side table.
    func selectedItemsInOrder(_ window: LibraryPageWindow) -> [LibraryItem] {
        var ordered: [LibraryItem] = []
        var seen = Set<String>()
        for item in window.loadedInOrder where selection.contains(item.id) {
            if seen.insert(item.id).inserted { ordered.append(item) }
        }
        let rest = selection.subtracting(seen).compactMap { selectedItemsById[$0] }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return ordered + rest
    }

    var allLoadedSelected: Bool {
        let window = booksWindow
        return window.total > 0 && selection.count >= window.total
            && window.loadedInOrder.allSatisfy { selection.contains($0.id) }
    }

    /// Plan §11 Q3 (C): Select All only for a local result set of 200 or fewer.
    func toggleSelectAll() {
        Haptics.selection()
        if allLoadedSelected {
            selection = []
            selectedItemsById = [:]
        } else {
            for item in booksWindow.loadedInOrder {
                selection.insert(item.id)
                selectedItemsById[item.id] = item
            }
        }
    }

    func performUpNext() {
        let items = selectedItemsInOrder(booksWindow)
        guard !items.isEmpty else { return }
        // One persist, one toast ("Added 10 to Up Next · 2 were already queued").
        playerViewModel.addToQueue(items)
        exitSelectMode()
    }

    /// Plan §3.2 "Bulk Download limits": one up-front plan. A refusal (Wi-Fi only, free
    /// space, nothing to download) is one message and starts nothing; more than 5 books
    /// asks first; at most 50 per action.
    func performDownload() {
        let items = selectedItemsInOrder(booksWindow)
        guard !items.isEmpty else { return }
        let plan = downloadManager.bulkDownloadPlan(for: items)
        if let refusal = plan.refusal {
            Haptics.warning()   // Batch 495 (V7): refused before anything started
            bulkErrorMessage = refusal.message
            return
        }
        if plan.needsConfirmation {
            pendingDownloadPlan = plan
        } else {
            startDownloads(plan)
        }
    }

    func startDownloads(_ plan: BulkDownloadPlan) {
        downloadManager.downloadBooks(plan)
        Haptics.success()
        exitSelectMode()
    }

    /// Batch 496 (REVIEW 2026-11-11 D5): plans the removal of the selected books that are on this
    /// device and asks once. Books that aren't downloaded are left alone (the button is disabled
    /// when that's all of them).
    func performRemoveDownloads() {
        let items = selectedItemsInOrder(booksWindow)
        let plan = BulkRemovalPlan.make(items.map { (id: $0.id, serverSize: $0.size) },
                                        isDownloaded: { downloadManager.isDownloaded(itemId: $0) },
                                        storedBytes: downloadManager.itemStorageBytes)
        guard plan.count > 0 else { Haptics.warning(); return }
        pendingRemovalPlan = plan
    }

    /// Batch 496 (D5): the same per-book removal as the swipe and Book Detail (each one a
    /// deliberate removal, so auto-download won't fetch it again), then one toast.
    func removeDownloads(_ plan: BulkRemovalPlan) {
        for id in plan.itemIds {
            downloadManager.removeDownload(itemId: id, userInitiated: true)
        }
        Haptics.success()
        bulkInfoMessage = Self.removedDownloadsToast(count: plan.count, bytes: plan.totalBytes)
        exitSelectMode()
    }

    /// Plan §3.2 "Mark Finished: confirm, then undo".
    func performMarkFinished() {
        let items = selectedItemsInOrder(booksWindow)
        guard !items.isEmpty, libraryViewModel.canMarkFinished, !isMarkingFinished else { return }
        isMarkingFinished = true
        markingCount = items.count
        Task {
            let result = await libraryViewModel.markFinished(items: items)
            isMarkingFinished = false
            if !result.snapshots.isEmpty {
                finishUndoSnapshots = result.snapshots
                finishUndoMessage = Self.markedFinishedToast(
                    succeeded: result.succeeded.count, failed: result.failed.count
                )
            } else if !result.failed.isEmpty {
                bulkErrorMessage = Self.bulkFinishFailureMessage(count: result.failed.count)
            }
            if result.allSucceeded {
                Haptics.success()
                exitSelectMode()
            } else {
                // The ones that failed stay selected, so Try Again is one tap.
                Haptics.error()   // Batch 495 (V7)
                let failed = Set(result.failed)
                selection = selection.intersection(failed)
                selectedItemsById = selectedItemsById.filter { failed.contains($0.key) }
            }
        }
    }

    /// Undo: restore every book in the batch from its snapshot, in one batch request and
    /// one progress read (plan §3.2 "Undo", HIG Undo and redo: revert multiple changes at once).
    private func undoMarkFinished() {
        let snapshots = finishUndoSnapshots
        finishUndoSnapshots = []
        guard !snapshots.isEmpty else { return }
        Task {
            let failed = await libraryViewModel.restoreProgress(snapshots, reload: true)
            if !failed.isEmpty { bulkErrorMessage = Self.undoFailureMessage(count: failed.count) }
        }
    }
}
