// Podcast episode downloads, riding the book machinery under a composite key.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Podcast episode downloads (Batch 499, REVIEW 2026-11-11 F4c)
    //
    // An episode rides the book machinery under a composite key (`EpisodeDownloadKey`): the
    // queue, pause/resume/cancel, retry, health check, orphan sweep, account scoping and storage
    // accounting all see one more "item" with one track. Only what is genuinely different is
    // branched: the server calls in `enqueueDownload`/`repairDownload`/`retryFailedDownload` use
    // the show's id, the manifest carries the episode fields, and the book-only surfaces
    // (`downloadedLibraryItems`, `reconcile`, auto-delete finished) leave episodes out.

    func isEpisodeDownloaded(itemId: String, episodeId: String) -> Bool {
        downloadedItems.contains(EpisodeDownloadKey.key(itemId: itemId, episodeId: episodeId))
    }

    func isEpisodeDownloading(itemId: String, episodeId: String) -> Bool {
        activeDownloads[EpisodeDownloadKey.key(itemId: itemId, episodeId: episodeId)] != nil
    }

    /// Starts downloading one episode of `item`. `progress` (the listener's server progress for
    /// the episode, if any) becomes the position it resumes from offline.
    func downloadEpisode(_ item: LibraryItem, episode: PodcastEpisode, progress: MediaProgress? = nil, announceWait: Bool = true) {
        let key = EpisodeDownloadKey.key(itemId: item.id, episodeId: episode.id)
        guard activeDownloads[key] == nil, !isDownloaded(itemId: key) else { return }
        markUserRemoved([key], false)
        let waitsForWiFi = DownloadPolicyStatus.waitsForWiFi(wifiOnly: SettingsStore.wifiOnlyDownloads,
                                                             onWiFi: NetworkMonitor.shared.isOnWiFi,
                                                             cellularOverridden: false)
        clearCellularOverride(itemId: key)
        let title = episode.title ?? item.title
        let sizeBytes = Int64(episode.audioFile?.metadata?.size ?? 0)
        if sizeBytes > 0, !hasSpaceAvailable(atLeast: sizeBytes) {
            downloadError = String(localized: "Not enough free space to download “\(title)”.", comment: "%@ is the episode title")
            return
        }
        if let progress { episodeSeeds[key] = progress }
        let task = DownloadTask(itemId: key, title: title)
        if sizeBytes > 0 { task.knownSizeBytes = sizeBytes }
        task.isQueued = true
        task.isAutomatic = false
        let index = DownloadQueuePlan.insertionIndex(automatic: false, queue: queueEntries())
        downloadQueue.insert(key, at: min(index, downloadQueue.count))
        activeDownloads[key] = task
        if waitsForWiFi && announceWait { downloadInfo = DownloadPolicyStatus.willDownloadOnWiFiMessage }
        saveQueue()
        advanceQueue()
    }

    /// Removes one episode's download (cancelling it when it is still transferring).
    func removeEpisodeDownload(itemId: String, episodeId: String) {
        let key = EpisodeDownloadKey.key(itemId: itemId, episodeId: episodeId)
        if activeDownloads[key] != nil { cancelDownload(itemId: key) }
        if isDownloaded(itemId: key) { removeDownload(itemId: key) }
        episodeSeeds.removeValue(forKey: key)
    }

    /// The downloaded episodes (this account), newest published first.
    func downloadedEpisodes() -> [(key: String, manifest: DownloadedBook)] {
        downloadedItems.compactMap { id -> (key: String, manifest: DownloadedBook)? in
            guard EpisodeDownloadKey.isEpisode(id), let m = manifest(for: id), m.isEpisode else { return nil }
            return (id, m)
        }.sorted { ($0.manifest.publishedAt ?? 0) > ($1.manifest.publishedAt ?? 0) }
    }

    /// Batch 496 (D2): starts one queued book's transfer. Factored out of `downloadBook` so the
    /// queue can admit a book later; the comments below are unchanged from there.
    func startEnqueueDownload(itemId: String, title: String, runId: UUID) -> Task<Void, Never> {
        // Fix 9 (REVIEW-2026-09-09.md), superseded by Item 27 (perf review):
        // `SWIFT_APPROACHABLE_CONCURRENCY = YES` turns on `NonisolatedNonsendingByDefault`,
        // which quietly undid ARCH-6: a `nonisolated async` function no longer runs
        // off-main by virtue of being `nonisolated` — it runs on its *caller's* actor, and
        // a plain `Task { }` created here inherits this class's `@MainActor`. So every
        // download start was back to doing `createDirectory`, the manifest JSON encode +
        // atomic write, `protectDownloadedFile` and one `fileExists` per track on the main
        // thread, with `enqueueDownload`'s own `await MainActor.run` hops reduced to
        // no-ops. This used to be worked around with `Task.detached` here; `enqueueDownload`
        // is now itself marked `@concurrent` (see its declaration), which states the "runs
        // off any actor" contract at the declaration instead of at every call site, so a
        // plain `Task { }` is enough — a future caller can't silently put this back on the
        // main thread by forgetting to detach. If `@concurrent` doesn't compile in this
        // project's Swift 5 language mode, revert by removing the `@concurrent` attribute
        // from `enqueueDownload`'s declaration below and changing the line under this
        // comment back to `Task.detached { await self.enqueueDownload(item) }`. The `assert`
        // at the top of `enqueueDownload` stays either way — it makes a regression loud in
        // DEBUG instead of silent.
        return Task { await self.enqueueDownload(itemId: itemId, title: title, runId: runId) }
    }
}
