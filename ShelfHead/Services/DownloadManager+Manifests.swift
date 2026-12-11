// Download manifests: the cache, local playback sessions, local progress and manifest writes.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    /// The saved manifest for a downloaded book (title, chapters, tracks, progress).
    /// `nonisolated`: guarded by `cacheLock`, not main-actor state — must stay callable
    /// synchronously from the background download-delegate queue (see `storeFinishedTrack`).
    nonisolated func manifest(for itemId: String) -> DownloadedBook? {
        if let cached = withCacheLock({ manifests[itemId] }) { return cached }
        // Disk read stays outside the lock (two concurrent misses just decode the same
        // file — harmless — rather than blocking on I/O while holding the lock).
        let url = downloadDirectory(for: itemId).appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url),
              let book = try? JSONDecoder().decode(DownloadedBook.self, from: data) else {
            return nil
        }
        withCacheLock { manifests[itemId] = book }
        return book
    }

    /// A LibraryItem (with cached progress) for a downloaded book — for listing it
    /// in the Library/Downloads and opening it offline.
    func libraryItem(for itemId: String) -> LibraryItem? {
        manifest(for: itemId)?.asLibraryItem()
    }

    /// All downloaded books as LibraryItems, title-sorted.
    func downloadedLibraryItems() -> [LibraryItem] {
        if let cached = cachedDownloadedLibraryItems { return cached }
        // Batch 499 (F4c): books only; episodes are listed by `downloadedEpisodes()`.
        let items = downloadedItems
            .filter { !EpisodeDownloadKey.isEpisode($0) }
            .compactMap { manifest(for: $0)?.asLibraryItem() }
            // UI-9: `localizedCaseInsensitiveCompare` does a full locale-aware
            // comparison (case AND diacritic folding); `localizedStandardCompare` is
            // the one Finder/Foundation actually recommend for sorting user-facing
            // strings — it additionally handles embedded numbers the way a person
            // expects ("Book 2" before "Book 10"), for no extra cost over the
            // comparator this replaces.
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        cachedDownloadedLibraryItems = items
        return items
    }

    /// Builds a fully-offline playback session from local files. `nonisolated`: only
    /// touches the disk-backed manifest cache, not main-actor state.
    nonisolated func localSession(for itemId: String) -> PlaybackSession? {
        guard let book = manifest(for: itemId) else { return nil }
        // Batch 499 (F4c): an episode's session has no book, chapters or library item.
        if book.isEpisode {
            return book.episodeLocalSession { [weak self] index in
                self?.localFileURL(itemId: itemId, trackIndex: index)
            }
        }
        return book.localSession { [weak self] index in
            self?.localFileURL(itemId: itemId, trackIndex: index)
        }
    }

    /// Persist the last playback position so an offline resume is accurate.
    /// `nonisolated`: called synchronously from `AudioPlayerService`'s playback-progress
    /// path; only touches the disk-backed manifest cache, not main-actor state.
    nonisolated func updateLocalProgress(itemId: String, currentTime: Double) {
        guard var book = manifest(for: itemId) else { return }
        book.currentTime = currentTime
        book.lastUpdate = Date().timeIntervalSince1970 * 1000
        withCacheLock { manifests[itemId] = book }
        writeManifest(book, for: itemId)
    }

    /// Writes the manifest to disk and reports whether it actually landed. Returns
    /// `Bool` (rather than swallowing the failure with a bare `try?`) because the
    /// *first* write of a manifest — done by `enqueueDownload` before any track
    /// downloads are enqueued — is load-bearing: everything downstream (progress
    /// tracking, `finalizeIfComplete`, relaunch recovery) assumes a manifest exists
    /// once a download is "in progress". `@discardableResult` so the routine re-save
    /// in `updateLocalProgress` (encode+persist the current playback position) can
    /// keep ignoring the result — a failed progress save just means resume picks up
    /// from a slightly stale position next time, not a download that silently isn't
    /// tracked at all.
    @discardableResult
    nonisolated func writeManifest(_ book: DownloadedBook, for itemId: String) -> Bool {
        let url = downloadDirectory(for: itemId).appendingPathComponent("manifest.json")
        guard let data = try? JSONEncoder().encode(book) else { return false }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            ShelfLog.error(.downloads, "Failed to write manifest for \(itemId): \(error.localizedDescription)")
            return false
        }
        protectDownloadedFile(at: url)
        return true
    }
}
