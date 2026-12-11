// Per-download controls: the mobile-data override, cancel, pause, resume and remove.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - D1 per-book mobile-data override

    nonisolated func allowsCellularAccess(forItem itemId: String) -> Bool {
        let overridden = withCacheLock { cellularOverrideIds.contains(itemId) }
        return DownloadPolicyStatus.allowsCellularAccess(wifiOnly: SettingsStore.wifiOnlyDownloads, cellularOverridden: overridden)
    }

    func clearCellularOverride(itemId: String) {
        withCacheLock { _ = cellularOverrideIds.remove(itemId) }
        activeDownloads[itemId]?.cellularOverride = false
    }

    /// D1: lets this one book use mobile data. Cancels its live tasks without resume data
    /// (a resume blob keeps the original request, cellular disallowed) and recreates the
    /// missing tracks from their URLs with cellular allowed. The global setting is untouched.
    func downloadNowOnCellular(itemId: String) {
        guard let task = activeDownloads[itemId], !task.isPaused else { return }
        withCacheLock { _ = cellularOverrideIds.insert(itemId) }
        task.cellularOverride = true
        // Batch 496 (REVIEW 2026-11-11 D2): a waiting book was asked for now, so it starts now,
        // over the queue's limit, with mobile data allowed from its first request.
        if task.isQueued {
            downloadQueue = DownloadQueuePlan.movedToFront(itemId, in: queueEntries()).map(\.id)
            startQueuedBook(itemId: itemId)
            saveQueue()
            return
        }
        downloadSession.getAllTasks { tasks in
            for t in tasks where Self.parseTaskKey(t.taskDescription)?.id == itemId { t.cancel() }
            Task { @MainActor in
                guard let current = self.activeDownloads[itemId], current.cellularOverride, !current.isCancelled,
                      let manifest = self.manifest(for: itemId) else { return }
                for idx in manifest.tracks.indices {
                    if self.fileManager.fileExists(atPath: self.trackFileURL(itemId: itemId, trackIndex: idx).path) { continue }
                    let key = "\(itemId)|\(idx)"
                    guard let url = self.withCacheLock({ self.trackURLs[key] }) else { continue }
                    self.withCacheLock { self.pausedResumeData[key] = nil }
                    var request = AuthStore.shared.authorizedRequest(url: url)
                    request.allowsCellularAccess = true
                    let newTask = self.downloadSession.downloadTask(with: request)
                    newTask.taskDescription = self.taskDesc(itemId: itemId, track: idx)
                    newTask.resume()
                }
            }
        }
    }

    func cancelDownload(itemId: String) {
        clearCellularOverride(itemId: itemId)
        // Mark cancelled synchronously so any in-flight finalize/retry callbacks bail out.
        activeDownloads[itemId]?.isCancelled = true
        // Read before the async hop below — the task is removed from `activeDownloads`
        // inside that closure, so the flag has to be captured while it still exists.
        let isRepair = activeDownloads[itemId]?.isRepair == true
        let cancelledRunId = activeDownloads[itemId]?.runId
        downloadSession.getAllTasks { tasks in
            for task in tasks where Self.parseTaskKey(task.taskDescription)?.id == itemId {
                task.cancel()
            }
            // Clear state and delete files only after the tasks are actually cancelled, so
            // a late didFinishDownloadingTo can't re-insert the item via finalizeIfComplete.
            // `Task { @MainActor in }` rather than `DispatchQueue.main.async` — the latter
            // doesn't prove main-actor isolation to the compiler, and this closure touches
            // `activeDownloads` (main-actor state) below.
            Task { @MainActor in
                // Review 4 Low (cleanup hop): a Retry/restart in this window owns the entry,
                // folder and manifest now; don't clear or delete the new run's state.
                if let current = self.activeDownloads[itemId], current.runId != cancelledRunId { return }
                self.activeDownloads.removeValue(forKey: itemId)
                self.completedTracksCache.removeValue(forKey: itemId)
                self.withCacheLock {
                    self.manifests.removeValue(forKey: itemId)
                    self.retryCounts = self.retryCounts.filter { !$0.key.hasPrefix("\(itemId)|") }
                    self.trackURLs = self.trackURLs.filter { !$0.key.hasPrefix("\(itemId)|") }
                    self.pausedResumeData = self.pausedResumeData.filter { !$0.key.hasPrefix("\(itemId)|") }
                }
                self.markPaused(itemId, false)
                self.deletePersistedPausedResume(forItem: itemId)
                self.clearProgressThrottleState(itemId: itemId)
                // Fix 3 (REVIEW-2026-09-09.md): cancelling a *repair* must not delete
                // the book. `cancelAllActiveDownloads()` runs on every account switch
                // and logout, so a repair in flight at that moment used to take the
                // whole download with it — healthy tracks, cached cover and
                // `manifest.json` (the only store of offline progress) — while leaving
                // the id in `downloadedItems`. Only a genuine first-time download's
                // partial directory is reclaimed here; the invariant that a directory
                // deletion and the `downloadedItems` removal happen together is what
                // makes this safe (see `shouldRemoveItemDirectoryOnFailure`).
                if Self.shouldRemoveItemDirectoryOnFailure(isRepair: isRepair,
                                                           isInDownloadedItems: self.downloadedItems.contains(itemId)) {
                    try? self.fileManager.removeItem(at: self.downloadDirectory(for: itemId))
                }
            }
        }
    }

    /// Pause an in-flight download, capturing resume data so it can continue later.
    func pauseDownload(itemId: String, advancesQueue: Bool = true) {
        guard let task = activeDownloads[itemId], !task.isPaused else { return }
        task.isPaused = true
        markPaused(itemId, true)   // survive relaunch
        // Batch 496 (REVIEW 2026-11-11 D2): a waiting book has no session tasks to cancel; it
        // just stops waiting. A transferring one frees its slot for the next book.
        let wasQueued = task.isQueued
        task.isQueued = false
        saveQueue()
        if advancesQueue { advanceQueue() }
        if wasQueued { return }
        downloadSession.getTasksWithCompletionHandler { _, _, downloadTasks in
            for dt in downloadTasks {
                guard let info = Self.parseTaskKey(dt.taskDescription), info.id == itemId else { continue }
                let key = "\(info.id)|\(info.track)"   // in-memory cache key (not the scoped task desc)
                dt.cancel(byProducingResumeData: { data in
                    // Cancelling produces a `.cancelled` error the delegate ignores, so
                    // this doesn't trip retry/fail. Store resume data (memory + disk) to
                    // continue from here, even after the app is relaunched.
                    if let data {
                        self.withCacheLock { self.pausedResumeData[key] = data }
                        self.persistPausedResume(key: key, data: data)
                    }
                })
            }
        }
    }

    /// Resume a paused download, continuing each incomplete track from its resume data
    /// (or restarting it from the original URL if none was produced).
    func resumeDownload(itemId: String, advancesQueue: Bool = true) {
        guard let task = activeDownloads[itemId], task.isPaused else { return }
        // Batch 496 (REVIEW 2026-11-11 D2): Resume puts the book back in the queue at its place;
        // it continues (`startQueuedBook`) when a slot is free. The paused mark and resume blobs
        // stay until then, so a relaunch in between still continues from them.
        task.isPaused = false
        task.isQueued = true
        saveQueue()
        if advancesQueue { advanceQueue() }
    }

    /// Batch 496 (D2): whether a book that has already transferred something can continue from
    /// its resume blobs / track URLs alone. False sends it back through `enqueueDownload`,
    /// which refetches the item and skips the tracks already on disk.
    func canContinueFromSavedState(itemId: String) -> Bool {
        guard let manifest = manifest(for: itemId) else { return false }
        for idx in manifest.tracks.indices {
            if fileManager.fileExists(atPath: trackFileURL(itemId: itemId, trackIndex: idx).path) { continue }
            let key = "\(itemId)|\(idx)"
            let hasBlob = Self.shouldUseResumeBlob(withCacheLock { pausedResumeData[key] })
            let hasURL = withCacheLock { trackURLs[key] } != nil
            if !hasBlob && !hasURL { return false }
        }
        return true
    }

    /// The pre-Batch 496 body of `resumeDownload`: continues each incomplete track from its
    /// resume data (or restarts it from the original URL if none was produced).
    func continueFromSavedState(itemId: String) {
        markPaused(itemId, false)
        deletePersistedPausedResume(forItem: itemId)   // consumed on resume
        guard let manifest = manifest(for: itemId) else { return }
        for idx in manifest.tracks.indices {
            let dest = trackFileURL(itemId: itemId, trackIndex: idx)
            if fileManager.fileExists(atPath: dest.path) { continue }   // already downloaded
            let key = "\(itemId)|\(idx)"
            let cachedResumeData = withCacheLock { pausedResumeData[key] }
            // Item 9 (REVIEW-2026-09-09-REMAINING.md): a blob that won't parse is dropped
            // and this track falls through to the restart-from-`trackURLs` branch below,
            // rather than handing `downloadTask(withResumeData:)` a truncated blob.
            let resumeData = Self.shouldUseResumeBlob(cachedResumeData) ? cachedResumeData : nil
            if cachedResumeData != nil && resumeData == nil {
                withCacheLock { pausedResumeData[key] = nil }
            }
            let newTask: URLSessionDownloadTask
            if let resumeData {
                newTask = downloadSession.downloadTask(withResumeData: resumeData)
                withCacheLock { pausedResumeData[key] = nil }
            } else if let url = withCacheLock({ trackURLs[key] }) {
                var request = AuthStore.shared.authorizedRequest(url: url)
                request.allowsCellularAccess = allowsCellularAccess(forItem: itemId)
                newTask = downloadSession.downloadTask(with: request)
            } else {
                continue
            }
            newTask.taskDescription = taskDesc(itemId: itemId, track: idx)
            newTask.resume()
        }
    }

    /// Batch 496 (REVIEW 2026-11-11 D5): the Downloads page's multi-select Remove. One storage
    /// walk at the end instead of one per book.
    func removeDownloads(itemIds: [String]) {
        guard !itemIds.isEmpty else { return }
        for itemId in itemIds { removeDownload(itemId: itemId, userInitiated: true, refreshesStorage: false) }
        refreshStorageUsed(force: true)
    }

    func removeDownload(itemId: String, userInitiated: Bool = true, refreshesStorage: Bool = true) {
        // Review Low (removing the playing book, 30 October 2026): the player reads this
        // book's files, so stop it first (the same public `stop()` the account paths use)
        // rather than delete files under it. Only when it is playing from local files.
        let player = AudioPlayerService.shared
        if player.currentItemId == itemId,
           player.currentSession?.audioTracks?.contains(where: { $0.contentUrl?.hasPrefix("file://") == true }) == true {
            player.stop()
            // Review 3 Medium 6: the view model owns currentBook / full player / prefetch.
            NotificationCenter.default.post(name: .shelfheadPlayingDownloadRemoved, object: nil, userInfo: ["itemId": itemId])
        }
        // Review Low (auto-download, 30 October 2026): remember a deliberate removal.
        if userInitiated { markUserRemoved([itemId], true) }
        let itemDir = downloadDirectory(for: itemId)
        try? fileManager.removeItem(at: itemDir)
        downloadedItems.remove(itemId)
        // Batch 499 (F21): removing a download is the listener's say; the pin goes with it.
        if keptDownloads.remove(itemId) != nil { saveKeptDownloads() }
        completedTracksCache.removeValue(forKey: itemId)
        // Files are gone — drop the cached size immediately rather than let a stale
        // figure show for the moment before `refreshStorageUsed()`'s walk lands.
        itemStorageBytes.removeValue(forKey: itemId)
        // Item 10 (REVIEW-2026-09-09.md): the cover file went with the directory, so the
        // in-memory flag has to go with it — otherwise `localCoverURL(for:)` would keep
        // handing out a `file://` URL for a cover that no longer exists.
        itemsWithLocalCover.remove(itemId)
        clearProgressThrottleState(itemId: itemId)
        withCacheLock { manifests.removeValue(forKey: itemId) }
        markPaused(itemId, false)
        deletePersistedPausedResume(forItem: itemId)
        saveDownloadedItems()
        // Disk state just changed (a directory was removed) — must walk now regardless
        // of when the last screen-appearance walk ran, so the freed bytes and this
        // item's dropped `itemStorageBytes` entry are reflected promptly rather than
        // possibly waiting out the throttle.
        if refreshesStorage { refreshStorageUsed(force: true) }
    }

    /// ARCH-5: previously iterated only `downloadedItems`, so any directory this
    /// dictionary didn't know about — a failed download from before `failDownload`
    /// existed to clean up after itself, or any other orphan — survived "Remove All
    /// Downloads" untouched, even though `refreshStorageUsed()`'s real recursive disk
    /// walk counted its bytes anyway. Removing `downloadsRoot()` wholesale (then
    /// recreating + re-applying backup exclusion/file protection) reclaims everything
    /// under it regardless of whether this dictionary ever knew about it.
    func removeAllDownloads(persist: Bool = true) {
        // Review 2 Low (Remove All while playing, 30 October 2026): same guard as
        // `removeDownload` — stop a book playing from local files before its files go.
        let player = AudioPlayerService.shared
        if player.currentSession?.audioTracks?.contains(where: { $0.contentUrl?.hasPrefix("file://") == true }) == true {
            player.stop()
            // Review 3 Medium 6: no itemId means any current book.
            NotificationCenter.default.post(name: .shelfheadPlayingDownloadRemoved, object: nil)
        }
        // Review Medium 28 (30 October 2026): stop in-flight downloads first, otherwise
        // their rows stay on "Downloading" forever with nothing left to finish them.
        cancelAllActiveDownloads()
        // Review Low (auto-download, 30 October 2026): everything removed here was removed
        // on purpose, so auto-download must not fetch it straight back.
        // Review 2 Low (purged keys, 30 October 2026): `persist: false` (account removal) must
        // not re-create the user-removed / downloaded / failed keys `AccountStore.remove` purged.
        if persist { markUserRemoved(downloadedItems, true) }
        try? fileManager.removeItem(at: downloadsRoot())
        try? fileManager.createDirectory(at: downloadsRoot(), withIntermediateDirectories: true)
        excludeFromBackup(downloadsRoot())
        protectDownloadedFile(at: downloadsRoot())
        clearInMemoryDownloadState()
        UserDefaults.standard.removeObject(forKey: pausedItemsKey())
        // Persisted (rather than purged) because the account stays signed in: an empty
        // list under the *current* scope is the correct end state here. Account removal
        // deliberately does NOT do this — see `deleteDownloads(forScopeKey:wasActiveScope:)`.
        if persist {
            saveDownloadedItems()
            saveFailedDownloads()
        }
        // Every download just got deleted — force past the throttle so "Storage used"
        // and every row's size reflect the empty state immediately.
        refreshStorageUsed(force: true)
    }

    /// Every in-memory collection that describes "what this account has on disk".
    ///
    /// Extracted so account removal can reach exactly the same end state as
    /// `removeAllDownloads()` without also re-persisting empty lists under whichever
    /// scope happens to be current by then (item 12 follow-up). All of these are keyed by
    /// bare item id with no scope in the key, so they only ever describe one account at a
    /// time and must be dropped whenever that account's tree goes away — otherwise
    /// `isDownloaded(itemId:)` keeps answering `true` for books whose files are gone,
    /// which is what `BookDetailView`, `DownloadsView`, the Library `downloadedOnly`
    /// filter and CarPlay's Downloads tab all render from.
    ///
    /// `activeDownloads` is deliberately not in here, matching the previous inline body:
    /// in-flight transfers are stopped by `cancelAllActiveDownloads()`, which every
    /// caller of this pairs with (`AuthViewModel.stopPlaybackAndTransfers()` on the
    /// account paths, `reloadForActiveScope()`'s own `activeDownloads.removeAll()` after
    /// a switch).
    func clearInMemoryDownloadState() {
        downloadedItems.removeAll()
        keptDownloads.removeAll()
        failedDownloads.removeAll()
        completedTracksCache.removeAll()
        itemsWithLocalCover.removeAll()
        itemStorageBytes.removeAll()
        lastProgressPublishAt.removeAll()
        withCacheLock {
            manifests.removeAll()
            lastProgressHopAt.removeAll()
        }
    }
}
