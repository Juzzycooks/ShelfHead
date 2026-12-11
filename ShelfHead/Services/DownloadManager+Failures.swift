// Downloads that failed permanently: persistence, retry and removal.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Failed downloads (ARCH-5)

    private nonisolated func failedDownloadsKey() -> String { Self.failedDownloadsKey(scope: currentScopeKey()) }

    func loadFailedDownloads() {
        if let data = UserDefaults.standard.data(forKey: failedDownloadsKey()),
           let items = try? JSONDecoder().decode([String: DownloadFailure].self, from: data) {
            failedDownloads = items
        } else {
            failedDownloads = [:]
        }
    }

    func saveFailedDownloads() {
        if let data = try? JSONEncoder().encode(failedDownloads) {
            UserDefaults.standard.set(data, forKey: failedDownloadsKey())
        }
    }

    /// What a retry attempt should do with the `DownloadFailure` record it started from.
    ///
    /// Item 8 (REVIEW-2026-09-09-REMAINING.md): the record is the *only* thing that keeps
    /// a permanently-failed download visible in `DownloadsView` and retryable at all, so
    /// it must outlive any retry that didn't actually replace it with a live download.
    enum RetryRecordAction: Equatable {
        /// The retry is now a real in-flight (or already-finished) download. The failure
        /// record has been superseded and should be dropped.
        case removeRecord
        /// Nothing is downloading: the item fetch failed, or `downloadBook` declined to
        /// start. Keep the record so the book stays visible and retryable.
        case keepRecord
    }

    /// Pure decision behind `retryFailedDownload`'s ordering. `removeRecord` requires
    /// *both* halves to have happened — see `retryFailedDownload`'s comment for the bug
    /// that "remove first, then try" caused.
    ///
    /// Pure and `static` so it can be unit-tested without the network or this class's
    /// live state — same precedent as `shouldReclaimOrphanDirectory` / `failureAction`;
    /// see `FailedDownloadRetryTests`.
    nonisolated static func retryOutcome(fetchSucceeded: Bool, enqueued: Bool) -> RetryRecordAction {
        (fetchSucceeded && enqueued) ? .removeRecord : .keepRecord
    }

    /// Re-fetches the item fresh from the server and starts a normal download —
    /// simpler and more robust than trying to reconstruct a `LibraryItem` from the
    /// small amount `DownloadFailure` remembers, and `downloadBook`/`enqueueDownload`
    /// already re-fetch full item detail themselves regardless.
    ///
    /// Item 8 (REVIEW-2026-09-09-REMAINING.md): this used to remove the failure record
    /// (and persist that removal to `shelfhead_failedDownloads.<scope>`) *before* the
    /// fetch, so any retry tapped while offline, against a deleted item (404) or with an
    /// expired session made the row vanish from `DownloadsView` — no download, no retry
    /// path, and nothing left on screen tying the toast to the book. The record is now
    /// dropped only once `downloadBook` has actually produced a live `DownloadTask`
    /// (`retryOutcome`), and the error toast names the book, matching how `failDownload`
    /// surfaces the original failure.
    func retryFailedDownload(itemId: String) async {
        guard let failure = failedDownloads[itemId] else { return }

        var item: LibraryItem? = nil
        // Batch 499 (F4c): a failed episode is fetched by its show's id and restarted as an episode.
        let episodeRef = EpisodeDownloadKey.parse(itemId)
        do {
            item = try await AudiobookshelfAPI.shared.getItem(itemId: episodeRef?.itemId ?? itemId)
        } catch {
            downloadError = String(localized: "Couldn\u{2019}t retry \u{201C}\(failure.title)\u{201D} — couldn\u{2019}t reach the server.", comment: "%@ is the book title")
        }

        var enqueued = false
        if let item, let episodeRef {
            if let episode = item.media?.episodes?.first(where: { $0.id == episodeRef.episodeId }) {
                downloadEpisode(item, episode: episode)
            }
            enqueued = activeDownloads[itemId] != nil || isDownloaded(itemId: itemId)
        } else if let item {
            downloadBook(item)
            // `downloadBook` inserts into `activeDownloads` synchronously before handing
            // off to its detached `enqueueDownload`, so this is a real answer to "did a
            // download start", not a race. It declines silently-ish in three cases: the
            // Wi-Fi-only policy and the free-space check (both of which post their own,
            // more specific `downloadError` — don't overwrite those), and an id that is
            // already downloading or already downloaded, which is the one case where the
            // record is stale and should go even though this call did nothing.
            enqueued = activeDownloads[item.id] != nil || isDownloaded(itemId: item.id)
        }

        switch Self.retryOutcome(fetchSucceeded: item != nil, enqueued: enqueued) {
        case .removeRecord:
            failedDownloads.removeValue(forKey: itemId)
            saveFailedDownloads()
        case .keepRecord:
            // Re-assert rather than merely leave alone: `downloadBook`'s failure paths are
            // synchronous, but this function has awaited in between, and re-writing is
            // both cheap and the only way to be sure the persisted copy still matches.
            failedDownloads[itemId] = failure
            saveFailedDownloads()
        }
    }

    /// Discards a failed download's record and reclaims whatever partial bytes are
    /// still on disk for it (normally none — `failDownload` already deletes the
    /// directory — but this is defensive in case that step itself failed).
    func removeFailedDownload(itemId: String) {
        failedDownloads.removeValue(forKey: itemId)
        saveFailedDownloads()
        // Fix 3 (REVIEW-2026-09-09.md): same invariant as everywhere else — never
        // delete an item directory for an id that's still in `downloadedItems` without
        // dropping the id too. A record left over from before this fix can name a book
        // that IS downloaded (that was the bug's aftermath), and dismissing that record
        // must not delete the book; `removeDownload` is the deliberate way to do that.
        if !downloadedItems.contains(itemId) {
            try? fileManager.removeItem(at: downloadDirectory(for: itemId))
        }
        // May have just deleted partial bytes on disk — force past the throttle rather
        // than risk under-counting until the next screen-appearance walk.
        refreshStorageUsed(force: true)
    }
}
