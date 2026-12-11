// Auto-delete finished downloads, with Undo.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Auto-delete finished, with Undo (Batch 495, REVIEW 2026-11-11 D6)

    func scheduleAutoDelete(_ itemIds: [String]) {
        guard !itemIds.isEmpty else { return }
        let scope = currentScopeKey()
        if pendingAutoDeleteScope != scope { pendingAutoDelete = [] }
        pendingAutoDeleteScope = scope
        pendingAutoDelete += itemIds.map { (id: $0, title: manifest(for: $0)?.title ?? "") }
        autoDeleteUndoMessage = AutoDeletePlan.message(titles: pendingAutoDelete.map(\.title))
        autoDeleteFallbackTask?.cancel()
        autoDeleteFallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AutoDeletePlan.fallbackDelay))
            guard !Task.isCancelled else { return }
            self?.commitPendingAutoDelete()
        }
    }

    /// The toast's Undo: keep every pending book, now and on later refreshes.
    func undoPendingAutoDelete() {
        autoDeleteKept.formUnion(pendingAutoDelete.map(\.id))
        saveAutoDeleteKept()
        clearPendingAutoDelete()
    }

    /// Drops one book from the pending removal without keeping it, for an undone Mark as
    /// Finished: it isn't finished any more, so the next refresh wouldn't pick it.
    func cancelPendingAutoDelete(itemId: String) {
        guard pendingAutoDelete.contains(where: { $0.id == itemId }) else { return }
        pendingAutoDelete.removeAll { $0.id == itemId }
        if pendingAutoDelete.isEmpty {
            clearPendingAutoDelete()
        } else {
            autoDeleteUndoMessage = AutoDeletePlan.message(titles: pendingAutoDelete.map(\.title))
        }
    }

    private func clearPendingAutoDelete() {
        pendingAutoDelete = []
        pendingAutoDeleteScope = nil
        autoDeleteFallbackTask?.cancel()
        autoDeleteFallbackTask = nil
        autoDeleteUndoMessage = nil   // its didSet then finds nothing to commit
    }

    func commitPendingAutoDelete() {
        let items = pendingAutoDelete
        let scope = pendingAutoDeleteScope
        pendingAutoDelete = []
        pendingAutoDeleteScope = nil
        autoDeleteFallbackTask?.cancel()
        autoDeleteFallbackTask = nil
        if autoDeleteUndoMessage != nil { autoDeleteUndoMessage = nil }
        // An account switch in the window: leave that account's files for its next refresh.
        guard !items.isEmpty, scope == currentScopeKey() else { return }
        let playingId = AudioPlayerService.shared.currentItemId
        for item in items where downloadedItems.contains(item.id) && item.id != playingId {
            removeDownload(itemId: item.id, userInitiated: false)
        }
    }

    func saveAutoDeleteKept() {
        UserDefaults.standard.set(Array(autoDeleteKept), forKey: Self.autoDeleteKeptDefaultsKey)
    }
}
