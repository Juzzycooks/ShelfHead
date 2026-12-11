// Starting a download (`downloadBook`) and the first-in-first-out download queue.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation
import UIKit

extension DownloadManager {
    // MARK: - Public API

    func downloadBook(_ item: LibraryItem, automatic: Bool = false, announceWait: Bool = true) {
        guard activeDownloads[item.id] == nil, !isDownloaded(itemId: item.id) else { return }
        // Review Low (auto-download, 30 October 2026): a manual download lifts the
        // "user removed this" mark so auto-download treats the book normally again.
        if !automatic { markUserRemoved([item.id], false) }
        // Honor the "Download on Wi-Fi only" setting for manual downloads too
        // (previously it only gated auto-downloads).
        // D1 (REVIEW 2026-11-11): an automatic start is still held back (it re-runs on the
        // next pass), but a manual one is accepted and waits: its tasks are created with
        // `allowsCellularAccess = false`, which the background session holds until Wi-Fi.
        let waitsForWiFi = DownloadPolicyStatus.waitsForWiFi(wifiOnly: SettingsStore.wifiOnlyDownloads,
                                                             onWiFi: NetworkMonitor.shared.isOnWiFi,
                                                             cellularOverridden: false)
        if automatic && waitsForWiFi { return }
        clearCellularOverride(itemId: item.id)   // a fresh start never inherits an old override
        // Check free space up front when the server told us the book's size — without
        // this, a multi-GB audiobook on a nearly-full device only fails after the
        // entire file has downloaded (at the final move-into-place step).
        if let sizeBytes = item.size, sizeBytes > 0, !hasSpaceAvailable(atLeast: Int64(sizeBytes)) {
            // Review 7 Low (auto toast): no toast for automatic starts (they re-run on every Home load).
            if !automatic { downloadError = String(localized: "Not enough free space to download “\(item.title)”.", comment: "%@ is the book title") }
            return
        }
        let startedTask = DownloadTask(itemId: item.id, title: item.title)
        if let sizeBytes = item.size, sizeBytes > 0 { startedTask.knownSizeBytes = Int64(sizeBytes) }
        // Batch 496 (REVIEW 2026-11-11 D2): every book joins the queue; `advanceQueue` starts it
        // when a slot is free. Hand-started books go ahead of waiting automatic ones.
        startedTask.isQueued = true
        startedTask.isAutomatic = automatic
        let index = DownloadQueuePlan.insertionIndex(automatic: automatic, queue: queueEntries())
        downloadQueue.insert(item.id, at: min(index, downloadQueue.count))
        activeDownloads[item.id] = startedTask
        if waitsForWiFi && announceWait { downloadInfo = DownloadPolicyStatus.willDownloadOnWiFiMessage }
        saveQueue()
        advanceQueue()
    }

    // MARK: - Download queue (Batch 496, REVIEW 2026-11-11 D2)
    //
    // Before this batch every `downloadBook` call started all of a book's tracks at once, so
    // a Library bulk plan of 30 books meant hundreds of concurrent tasks sharing the
    // session's six connections and no book finishing early. Now books wait in a FIFO queue
    // (`downloadQueue`) and `advanceQueue` starts at most `maxConcurrentBooks` while the app
    // is in the foreground. When the app goes to the background every waiting book is handed
    // to the background session at once, because the system rate-limits tasks started from the
    // background and the delay grows each time the app is relaunched for session events
    // ("Downloading files in the background"). The queue is rebuilt after a relaunch from
    // `downloadQueueKey`, the manifests and the session's outstanding tasks (`restoreQueue`).

    /// Queue entries in queue order, for the pure planner. Repairs and cancelled entries are
    /// not part of the queue.
    func queueEntries() -> [DownloadQueuePlan.Entry] {
        downloadQueue.compactMap { id in
            guard let task = activeDownloads[id], !task.isRepair, !task.isCancelled else { return nil }
            return DownloadQueuePlan.Entry(id: id, isQueued: task.isQueued, isPaused: task.isPaused,
                                           hasStarted: task.hasStarted, isAutomatic: task.isAutomatic)
        }
    }

    /// Rows for the Downloads screen: queue order, then anything outside the queue (a repair)
    /// by title.
    var orderedActiveDownloads: [DownloadTask] {
        let queued = downloadQueue.compactMap { activeDownloads[$0] }
        let inQueue = Set(downloadQueue)
        let rest = activeDownloads.values
            .filter { !inQueue.contains($0.id) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return queued + rest
    }

    /// 1-based place among the books still waiting ("Queued · 2nd"), or nil when not waiting.
    func queuePosition(of itemId: String) -> Int? {
        DownloadQueuePlan.waitingPosition(of: itemId, in: queueEntries())
    }

    /// Download Next: moves a waiting book ahead of every other waiting book.
    func downloadNext(itemId: String) {
        guard activeDownloads[itemId]?.isQueued == true else { return }
        downloadQueue = DownloadQueuePlan.movedToFront(itemId, in: queueEntries()).map(\.id)
        saveQueue()
    }

    /// Whether Pause All / Resume All have anything to act on.
    var canPauseAll: Bool { queueEntries().contains { !$0.isPaused } }
    var canResumeAll: Bool { queueEntries().contains { $0.isPaused } }

    /// Pause All: every transferring and waiting book, without letting the queue start the
    /// next one in between.
    func pauseAllDownloads() {
        for entry in queueEntries() where !entry.isPaused {
            pauseDownload(itemId: entry.id, advancesQueue: false)
        }
        saveQueue()
    }

    /// Resume All: every paused book goes back to waiting in its place; the queue then starts
    /// as many as it allows.
    func resumeAllDownloads() {
        for entry in queueEntries() where entry.isPaused {
            resumeDownload(itemId: entry.id, advancesQueue: false)
        }
        advanceQueue()
    }

    /// Cancel All: the same per-book cancel the account switch uses, for every queue entry.
    /// A repair in progress is left alone (cancelling it would not delete the book, but it
    /// isn't one of the rows this button names).
    func cancelAllQueuedDownloads() {
        for entry in queueEntries() { cancelDownload(itemId: entry.id) }
    }

    /// Coalesces bursts of `activeDownloads` changes into one sync + advance per main-actor turn.
    func scheduleQueueSync() {
        guard !queueSyncScheduled else { return }
        queueSyncScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.queueSyncScheduled = false
            guard self.queueRestored else { return }
            self.syncQueue()
            self.advanceQueue()
        }
    }

    /// Drops ids that left `activeDownloads` and appends any tracked entry the queue doesn't
    /// know (an adopted transfer, a retry started some other way).
    private func syncQueue() {
        let tracked = activeDownloads.values
            .filter { !$0.isRepair && !$0.isCancelled }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map(\.id)
        let synced = DownloadQueuePlan.syncedOrder(downloadQueue, tracked: tracked)
        if synced != downloadQueue { downloadQueue = synced }
        saveQueue()
    }

    /// Persists the queue for this account. Only once the queue has been restored for the
    /// active scope, so a save can never write one account's queue under another's key.
    func saveQueue() {
        let scope = currentScopeKey()
        guard queueRestored, queueLoadedScope == scope else { return }
        let records: [DownloadQueueRecord] = downloadQueue.compactMap { id in
            guard let task = activeDownloads[id], !task.isRepair, !task.isCancelled else { return nil }
            return DownloadQueueRecord(itemId: id, title: task.title, sizeBytes: task.knownSizeBytes,
                                       automatic: task.isAutomatic, paused: task.isPaused,
                                       started: task.hasStarted)
        }
        let key = Self.downloadQueueKey(scope: scope)
        if records.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func loadQueueRecords() -> [DownloadQueueRecord] {
        guard let data = UserDefaults.standard.data(forKey: Self.downloadQueueKey(scope: currentScopeKey())),
              let records = try? JSONDecoder().decode([DownloadQueueRecord].self, from: data) else { return [] }
        return records
    }

    /// Rebuilds the queue after launch or an account switch, once `restorePausedDownloads` and
    /// in-flight adoption have recreated what they can. Waiting books (which have no session
    /// tasks and, if never started, no manifest) exist only in the saved records, so they are
    /// recreated here.
    func restoreQueue(liveTaskItemIds: Set<String>) {
        let records = loadQueueRecords()
        var restoredIds: [String] = []
        for record in records where !restoredIds.contains(record.itemId) {
            let existing = activeDownloads[record.itemId]
            let action = DownloadQueuePlan.restoreAction(
                record: record,
                isDownloaded: isDownloaded(itemId: record.itemId),
                isFailed: failedDownloads[record.itemId] != nil,
                existing: existing.map { (isPaused: $0.isPaused, isRepair: $0.isRepair) },
                hasLiveTasks: liveTaskItemIds.contains(record.itemId))
            switch action {
            case .drop:
                continue
            case .keep(let requeue):
                guard let existing else { continue }
                existing.isAutomatic = record.automatic
                existing.hasStarted = true
                if existing.knownSizeBytes == 0 { existing.knownSizeBytes = record.sizeBytes }
                if requeue {
                    existing.isPaused = false
                    existing.isQueued = true
                }
            case .create(let paused):
                let task = DownloadTask(itemId: record.itemId, title: manifest(for: record.itemId)?.title ?? record.title)
                task.isAutomatic = record.automatic
                task.hasStarted = record.started
                task.knownSizeBytes = record.sizeBytes
                task.isPaused = paused
                task.isQueued = !paused
                if let manifest = manifest(for: record.itemId), !manifest.tracks.isEmpty {
                    task.progress = Double(completedTrackCount(itemId: record.itemId)) / Double(manifest.tracks.count)
                }
                activeDownloads[record.itemId] = task
            }
            restoredIds.append(record.itemId)
        }
        // Entries the records don't name (a transfer from before this batch, or one adopted
        // from the session) have already started, by definition.
        let restoredSet = Set(restoredIds)
        let untracked = activeDownloads.values
            .filter { !$0.isRepair && !$0.isCancelled && !restoredSet.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.isPaused != rhs.isPaused { return !lhs.isPaused }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        for task in untracked { task.hasStarted = true }
        downloadQueue = DownloadQueuePlan.restoredOrder(saved: restoredIds, untracked: untracked.map(\.id))
        queueLoadedScope = currentScopeKey()
        queueRestored = true
        saveQueue()
        // Woken in the background for session events: wait for `urlSessionDidFinishEvents`,
        // so a book whose last track is about to be delivered isn't fetched again.
        if UIApplication.shared.applicationState != .background { advanceQueue() }
    }

    /// Starts waiting books while there is a free slot. In the background there is no limit:
    /// every waiting book is handed to the session at once (see the MARK comment above), under
    /// a background-task assertion so the item fetch that precedes each start can finish.
    func advanceQueue(inBackground: Bool? = nil) {
        guard queueRestored else { return }
        let background = inBackground ?? (UIApplication.shared.applicationState == .background)
        let ids = DownloadQueuePlan.booksToStart(queueEntries(),
                                                 limit: background ? nil : DownloadQueuePlan.maxConcurrentBooks,
                                                 isConnected: NetworkMonitor.shared.isConnected,
                                                 automaticAllowed: autoDownloadPolicyAllows)
        guard !ids.isEmpty else { return }
        let starts = ids.compactMap { startQueuedBook(itemId: $0) }
        saveQueue()
        guard background, !starts.isEmpty else { return }
        let assertion = RetryBackgroundTask()
        assertion.id = UIApplication.shared.beginBackgroundTask(withName: "ShelfHead.downloadQueue") {
            // Called synchronously on the main thread just before suspension
            // (UIApplication.beginBackgroundTask(withName:expirationHandler:)).
            MainActor.assumeIsolated { assertion.end() }
        }
        Task { @MainActor in
            for start in starts { await start.value }
            assertion.end()
        }
    }

    /// Admits one waiting book. A first start fetches the item and creates its tasks
    /// (`enqueueDownload`); a book that has transferred before continues from its resume blobs
    /// and track URLs when it can, and otherwise starts again (tracks on disk are skipped).
    @discardableResult
    func startQueuedBook(itemId: String) -> Task<Void, Never>? {
        guard let entry = activeDownloads[itemId], entry.isQueued, !entry.isPaused, !entry.isCancelled else { return nil }
        entry.isQueued = false
        if !entry.hasStarted {
            entry.hasStarted = true
            return launchEnqueue(entry)
        }
        let runId = entry.runId
        let previousStart = entry.startTask
        return Task { @MainActor [weak self] in
            await previousStart?.value
            guard let self else { return }
            @MainActor func stillWanted() -> Bool {
                guard let current = self.activeDownloads[itemId], current === entry else { return false }
                return current.runId == runId && !current.isCancelled && !current.isPaused && !current.isQueued
            }
            guard stillWanted() else { return }
            // Already transferring (e.g. tasks the system kept across a relaunch): nothing to do.
            if await self.hasAnyLiveTask(itemId: itemId) { return }
            guard stillWanted() else { return }
            if self.canContinueFromSavedState(itemId: itemId) {
                self.continueFromSavedState(itemId: itemId)
            } else if NetworkMonitor.shared.isConnected {
                self.markPaused(itemId, false)
                self.deletePersistedPausedResume(forItem: itemId)
                self.withCacheLock { self.pausedResumeData = self.pausedResumeData.filter { !$0.key.hasPrefix("\(itemId)|") } }
                await self.launchEnqueue(entry).value
            } else {
                // Offline and nothing to continue from: wait in place for the connection.
                entry.isQueued = true
                self.saveQueue()
            }
        }
    }

    private func launchEnqueue(_ entry: DownloadTask) -> Task<Void, Never> {
        let task = startEnqueueDownload(itemId: entry.id, title: entry.title, runId: entry.runId)
        entry.startTask = task
        return task
    }

    /// Whether the session holds any unfinished task for this book.
    private func hasAnyLiveTask(itemId: String) async -> Bool {
        await withCheckedContinuation { cont in
            downloadSession.getAllTasks { tasks in
                cont.resume(returning: tasks.contains {
                    $0.state != .completed && Self.parseTaskKey($0.taskDescription)?.id == itemId
                })
            }
        }
    }

    /// Installed once: background hands every waiting book over; becoming active and a
    /// restored connection let the queue continue.
    func installQueueObserversIfNeeded() {
        guard !queueObserversInstalled else { return }
        queueObserversInstalled = true
        let center = NotificationCenter.default
        // Observers live as long as the process (the manager is a singleton), so the tokens are dropped.
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DownloadManager.shared.advanceQueue(inBackground: true) }
        }
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DownloadManager.shared.advanceQueue() }
        }
        NetworkMonitor.shared.addConnectivityRestoredObserver {
            Task { @MainActor in DownloadManager.shared.advanceQueue() }
        }
        // Batch 497: moving from mobile data onto Wi-Fi releases automatic books held back by
        // "Wi-Fi only" (hand-started ones already wait inside the session for Wi-Fi).
        NetworkMonitor.shared.addWiFiGainedObserver {
            Task { @MainActor in DownloadManager.shared.advanceQueue() }
        }
        // Batch 497 (REVIEW 2026-11-11 D2 follow-up): plugging the phone in releases waiting
        // automatic books held back by "charging only". The app already turns battery monitoring
        // on at launch (ShelfHeadApp), which the notification requires.
        DownloadManager.shared.lastBatteryState = UIDevice.current.batteryState
        _ = center.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let state = UIDevice.current.batteryState
                let previous = DownloadManager.shared.lastBatteryState
                DownloadManager.shared.lastBatteryState = state
                if DownloadQueuePlan.batteryChangeWarrantsAdvance(
                    from: previous, to: state, chargingOnly: SettingsStore.downloadWhileChargingOnly) {
                    DownloadManager.shared.advanceQueue()
                }
            }
        }
    }
}
