// The Keep Downloaded pin and the storage cap.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Keep Downloaded pin and storage cap (Batch 499, REVIEW 2026-11-11 F21)

    func isKept(itemId: String) -> Bool { keptDownloads.contains(itemId) }

    /// Batch 499 (F4c): downloaded books and downloaded episodes, counted apart (`downloadedItems` holds both).
    var downloadedEpisodeCount: Int { downloadedItems.filter { EpisodeDownloadKey.isEpisode($0) }.count }
    var downloadedBookCount: Int { downloadedItems.count - downloadedEpisodeCount }

    /// Pins or unpins a downloaded item. A pinned item is exempt from auto-delete finished and
    /// from the storage cap.
    func setKept(_ kept: Bool, itemId: String) {
        if kept {
            guard downloadedItems.contains(itemId) else { return }
            keptDownloads.insert(itemId)
        } else {
            keptDownloads.remove(itemId)
        }
        saveKeptDownloads()
    }

    func saveKeptDownloads() {
        guard loadedScopeKey == currentScopeKey() else { return }
        if let data = try? JSONEncoder().encode(keptDownloads) {
            UserDefaults.standard.set(data, forKey: Self.keepDownloadedKey(scope: currentScopeKey()))
        }
    }

    private func storageCapCandidates(serverFinishedAt: [String: Double]) -> [StorageCapPlan.Candidate] {
        let playingId = AudioPlayerService.shared.currentItemId
        return downloadedItems.compactMap { id -> StorageCapPlan.Candidate? in
            guard let bytes = itemStorageBytes[id], bytes > 0 else { return nil }
            let m = manifest(for: id)
            let localFinished = m.map { $0.duration > 0 && $0.currentTime / $0.duration >= 0.99 } ?? false
            let stamp = serverFinishedAt[id] ?? (localFinished ? m?.lastUpdate : nil)
            return StorageCapPlan.Candidate(
                id: id, bytes: bytes,
                isFinished: serverFinishedAt[id] != nil || localFinished,
                finishedAt: stamp, isPinned: keptDownloads.contains(id),
                isPlaying: id == playingId || activeDownloads[id] != nil)
        }
    }

    /// Frees space when the downloads on this device are over the listener's cap ("Keep downloads
    /// under N GB"), oldest finished first, and says so. Never touches an unfinished, pinned,
    /// playing or still-downloading item; if that isn't enough, the toast says by how much it is
    /// still over. Off unless the setting is on. Called after a `reconcile`, a finished download
    /// and a change to the setting.
    func enforceStorageCap() {
        guard let cap = StorageCapPlan.capBytes(gigabytes: SettingsStore.downloadStorageCapGB) else { return }
        let scope = currentScopeKey()
        let outcome = StorageCapPlan.plan(candidates: storageCapCandidates(serverFinishedAt: serverFinishedStamps), capBytes: cap)
        if outcome.stillOverBy == 0 { lastCapShortfallNotified = 0 }
        guard !outcome.remove.isEmpty || outcome.stillOverBy > 0 else { return }
        guard scope == currentScopeKey() else { return }
        let titles = outcome.remove.map { manifest(for: $0)?.title ?? "" }
        for id in outcome.remove where downloadedItems.contains(id) {
            removeDownload(itemId: id, userInitiated: false, refreshesStorage: false)
        }
        if !outcome.remove.isEmpty { refreshStorageUsed(force: true) }
        // Over the cap with nothing removable: say so once per change in the shortfall, not on every pass.
        if outcome.remove.isEmpty {
            guard lastCapShortfallNotified != outcome.stillOverBy else { return }
        }
        lastCapShortfallNotified = outcome.stillOverBy
        downloadInfo = StorageCapPlan.message(removedTitles: titles, freedBytes: outcome.freedBytes, stillOverBy: outcome.stillOverBy)
    }
}
