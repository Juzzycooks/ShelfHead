// Callbacks from the background session delegate: progress, finished tracks, retries and failures.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation
import UIKit

extension DownloadManager {
    // MARK: - Delegate callbacks (called from the background session delegate)

    // `nonisolated`: called directly and synchronously from `DownloadSessionDelegate`'s
    // `URLSessionDownloadDelegate` methods, which run on the background session's
    // delegate queue, not main. The actual `activeDownloads`/`downloadError` mutations
    // (main-actor state) are funneled through `Task { @MainActor in }` rather than
    // `DispatchQueue.main.async`, since the latter doesn't prove main-actor isolation to
    // the compiler for the property accesses inside.
    nonisolated func trackProgress(itemId: String, written: Int64, expected: Int64, trackIndex: Int? = nil) {
        let fraction = expected > 0 ? Double(written) / Double(expected) : 0
        let now = Date()
        // Polish pass (DL-2): remember this track's bytes so the hop below can publish a
        // book-level "written of expected". Updated on every callback (a dictionary write
        // under the lock); the sum over tracks is only computed when the hop is taken.
        if let trackIndex {
            withCacheLock {
                trackBytes[itemId, default: [:]][trackIndex] = (written, expected)
            }
        }
        // Item 10 (REVIEW-2026-09-09.md), write side. Two gates, in the two places they
        // can each do the most good:
        //
        // 1. Here, on the delegate queue: should this callback hop to the main actor at
        //    all? This is the gate that removes the per-callback `Task` allocation, the
        //    `cacheLock` acquisition inside it and the main-actor hop itself — the cost
        //    that was being paid dozens of times a second per download regardless of
        //    whether the progress bar moved a single pixel.
        // 2. In the hop below: should the `@Observable` `progress` actually be written?
        //    Observation doesn't compare values, so writing the same (or a lower) number
        //    still invalidates every view reading it — and `LibraryView`/`BookDetailView`
        //    read exactly this. Hence the separate percentage-level check.
        //
        // The book-level number can only be computed on the main actor (it needs
        // `completedTrackCount`'s cache), which is why gate 1 is time-only.
        let shouldHop: Bool = withCacheLock {
            guard Self.shouldHopForProgress(
                fraction: fraction, lastHopAt: lastProgressHopAt[itemId], now: now) else { return false }
            lastProgressHopAt[itemId] = now
            return true
        }
        guard shouldHop else { return }
        // Polish pass (DL-2): byte totals for the hop (zeros when the caller gave no track).
        let byteTotals: (written: Int64, expected: Int64, tracks: Int) = withCacheLock {
            guard let perTrack = trackBytes[itemId] else { return (0, 0, 0) }
            var w: Int64 = 0, e: Int64 = 0
            for value in perTrack.values { w += value.written; e += max(value.expected, 0) }
            return (w, e, perTrack.count)
        }
        Task { @MainActor in
            guard let task = self.activeDownloads[itemId], !task.isPaused,
                  let manifest = self.manifest(for: itemId) else { return }
            let total = max(manifest.tracks.count, 1)
            let done = self.completedTrackCount(itemId: itemId)
            let computed = min(1.0, (Double(done) + fraction) / Double(total))
            guard Self.shouldPublishProgress(
                previous: task.progress, next: computed,
                lastPublishedAt: self.lastProgressPublishAt[itemId] ?? .distantPast,
                now: now) else { return }
            self.lastProgressPublishAt[itemId] = now
            // Only advance — several tracks download in parallel, so a single track's
            // fraction can otherwise make the bar jump backward. (`shouldPublishProgress`
            // already refuses a value that doesn't move it forward; the `max` stays as
            // the belt-and-braces version of the same rule at the point of the write.)
            task.progress = max(task.progress, computed)
            // Polish pass (DL-2): bytes + ETA ride the same throttled publish.
            if byteTotals.tracks > 0 {
                let expectedTotal = DownloadPolicyStatus.expectedTotalBytes(
                    knownExpectedSum: byteTotals.expected, tracksReported: byteTotals.tracks,
                    totalTracks: total, written: byteTotals.written, progress: task.progress)
                task.record(written: byteTotals.written, expected: expectedTotal, at: now)
            }
        }
    }

    /// Item 10 (REVIEW-2026-09-09.md): ~4 Hz — at most one published progress change per
    /// download per 250 ms. Chosen to be under a display refresh interval's worth of
    /// perceptible difference for a progress bar while being an order of magnitude fewer
    /// re-renders than `didWriteData`'s own callback rate.
    nonisolated static let progressPublishInterval: TimeInterval = 0.25

    /// Pure decision (gate 1): should a `didWriteData` callback hop to the main actor?
    ///
    /// Rate-limited per item rather than per track on purpose — the published number is
    /// per *book*, so six parallel tracks reporting at once are six callbacks with one
    /// possible visible outcome between them.
    ///
    /// A callback whose track has just finished (`fraction >= 1`) always gets through:
    /// that's the last thing that track will ever report, and it's the one that carries
    /// the book to its next whole-track boundary. Extracted and `static` so the boundary
    /// is testable without a live download — same "extract the decision, test the
    /// decision" precedent as `shouldReclaimOrphanDirectory`.
    nonisolated static func shouldHopForProgress(fraction: Double, lastHopAt: Date?, now: Date) -> Bool {
        if fraction >= 1.0 { return true }
        guard let lastHopAt else { return true }   // first callback for this download
        return now.timeIntervalSince(lastHopAt) >= progressPublishInterval
    }

    /// Pure decision (gate 2): should `next` actually be written to the observable
    /// `DownloadTask.progress`?
    ///
    /// - Completion always lands (once): 100% is the one value the UI must not miss, and
    ///   `finalizeIfComplete` writing it as well is not something to rely on here.
    /// - A value that doesn't move the bar forward never publishes. Parallel tracks each
    ///   report their own fraction, so this is the common case, and Observation would
    ///   otherwise re-render every reader for a write of the same number.
    /// - Otherwise the whole percentage must have changed **and** at least
    ///   `progressPublishInterval` must have passed. Requiring both is what makes this a
    ///   coalescer rather than just a rate limiter: a fast download publishes at 4 Hz
    ///   carrying whatever the latest value is, and a slow one publishes on the percent
    ///   change (the elapsed-time half being long satisfied) instead of 4× a second.
    nonisolated static func shouldPublishProgress(
        previous: Double, next: Double, lastPublishedAt: Date, now: Date
    ) -> Bool {
        if next >= 1.0 { return previous < 1.0 }
        guard next > previous else { return false }
        guard Int(next * 100) > Int(previous * 100) else { return false }
        return now.timeIntervalSince(lastPublishedAt) >= progressPublishInterval
    }

    /// Drops one item's progress-throttle bookkeeping. Called from every path that ends a
    /// download (completion, cancel, failure, removal) so neither map outlives the
    /// download it describes — and so a book downloaded a second time starts from a clean
    /// slate rather than inheriting a stale "last published at" that would suppress its
    /// first tick.
    func clearProgressThrottleState(itemId: String) {
        lastProgressPublishAt.removeValue(forKey: itemId)
        withCacheLock {
            lastProgressHopAt.removeValue(forKey: itemId)
            trackBytes.removeValue(forKey: itemId)
        }
    }

    /// Move the finished temp file into place. Called synchronously on the delegate
    /// queue while `location` is still valid. `nonisolated`: this MUST run synchronously,
    /// not hop to the main actor first — `URLSession` deletes the temp file at `location`
    /// as soon as this delegate call returns, so there's no `await`ing back to main
    /// before doing the move. Only the disk/cache-lock-protected helpers it calls
    /// (`downloadDirectory`, `trackFileURL`, `fileManager`, `protectDownloadedFile`) are
    /// touched here; the main-actor bookkeeping afterward is hopped via
    /// `Task { @MainActor in }`.
    nonisolated func storeFinishedTrack(from location: URL, itemId: String, trackIndex: Int) {
        let dir = downloadDirectory(for: itemId)
        let dest = trackFileURL(itemId: itemId, trackIndex: trackIndex)
        // Move the temp file into place, surfacing a failure (full disk, permissions)
        // instead of silently continuing to a "complete" check that can never pass.
        do {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: dest.path) { try? fileManager.removeItem(at: dest) }
            try fileManager.moveItem(at: location, to: dest)
        } catch {
            // Polish pass (DL-5): a sentence, not the system description; log the detail.
            ShelfLog.error(.downloads, "Couldn't save track \(trackIndex) of \(itemId): \(error.localizedDescription)")
            trackFailed(itemId: itemId, message: DownloadFailureCopy.isOutOfSpace(error)
                ? DownloadFailureCopy.outOfSpace
                : String(localized: "Couldn\u{2019}t save this book to your device. Try again.", comment: "Download failure reason"))
            return
        }
        // Applied after the move (not before, since `moveItem` writes into `dest` fresh —
        // a protection attribute set on a not-yet-existent path would be a no-op).
        protectDownloadedFile(at: dest)
        Task { @MainActor in
            let key = "\(itemId)|\(trackIndex)"
            self.withCacheLock {
                self.retryCounts[key] = nil
                self.trackURLs[key] = nil
            }
            // ARCH-6: keep the in-memory completed-tracks cache current instead of
            // invalidating it wholesale — the whole point is avoiding a re-walk here.
            self.completedTracksCache[itemId, default: []].insert(trackIndex)
            self.finalizeIfComplete(itemId: itemId)
        }
    }

    // `nonisolated`: called from `storeFinishedTrack` (background delegate queue, see
    // above) as well as from the delegate's `didFinishDownloadingTo`/`didCompleteWithError`
    // forwarding. Hops to the main actor for the `activeDownloads`/`downloadError` writes.
    nonisolated func trackFailed(itemId: String, message: String) {
        Task { @MainActor in
            // Review 5 Low (trackFailed): a late failure after cancel must not toast or
            // tear down a newer run. Delegate callbacks carry no runId, so this checks
            // the live entry only.
            guard let entry = self.activeDownloads[itemId], !entry.isCancelled else { return }
            self.failDownload(itemId: itemId, message: message)
        }
    }

    /// On a dropped connection, resume from where we stopped (up to `maxRetries`),
    /// otherwise surface the failure. `nonisolated`: called synchronously from
    /// `DownloadSessionDelegate.urlSession(_:task:didCompleteWithError:)` on the
    /// background delegate queue; hops to the main actor internally.
    nonisolated func retryOrFail(itemId: String, trackIndex: Int, resumeData: Data?, message: String) {
        Task { @MainActor in
            let key = "\(itemId)|\(trackIndex)"
            // Don't retry if this track already finished, or the whole download was cancelled.
            guard self.activeDownloads[itemId] != nil else { return }
            let attempts = self.withCacheLock { self.retryCounts[key] ?? 0 }

            if attempts < self.maxRetries {
                self.withCacheLock { self.retryCounts[key] = attempts + 1 }
                let task: URLSessionDownloadTask
                // Item 9 (REVIEW-2026-09-09-REMAINING.md): the resume blob here comes
                // straight out of `NSURLSessionDownloadTaskResumeData` in the error's
                // userInfo rather than off disk, but the same rule applies — an
                // unparseable blob would burn one of the `maxRetries` on a task that
                // can't start, where restarting the track from `trackURLs` (the branch
                // below, already the no-resume-data path) actually makes progress.
                if let resumeData, Self.shouldUseResumeBlob(resumeData) {
                    // Continue from where it dropped.
                    task = self.downloadSession.downloadTask(withResumeData: resumeData)
                } else if let url = self.withCacheLock({ self.trackURLs[key] }) {
                    // No resume data (e.g. a TLS reset) — restart the track from scratch.
                    // `trackProgress`'s `max(task.progress, computed)` exists to stop
                    // parallel tracks from jittering the bar backward, but that same
                    // floor would otherwise keep crediting the book's progress for bytes
                    // this restart just discarded. Floor it back down to what's actually
                    // still on disk (fully completed tracks only) before the restart begins.
                    if let manifest = self.manifest(for: itemId) {
                        let total = max(manifest.tracks.count, 1)
                        let done = self.completedTrackCount(itemId: itemId)
                        let floor = Double(done) / Double(total)
                        if let current = self.activeDownloads[itemId]?.progress, current > floor {
                            self.activeDownloads[itemId]?.progress = floor
                        }
                    }
                    var request = AuthStore.shared.authorizedRequest(url: url)
                    request.allowsCellularAccess = allowsCellularAccess(forItem: itemId)
                    task = self.downloadSession.downloadTask(with: request)
                } else {
                    self.failPermanently(itemId: itemId, message: message)
                    return
                }
                task.taskDescription = self.taskDesc(itemId: itemId, track: trackIndex)
                // Resume immediately — a delayed retry can't fire while the app is
                // suspended, and the background session already paces connectivity.
                task.resume()
                return
            }
            self.failPermanently(itemId: itemId, message: message)
        }
    }

    /// A track returned HTTP 401 (access token expired mid-download). Refresh the token
    /// and re-enqueue the track with a fresh Authorization header, up to `maxRetries`.
    /// `nonisolated`: called synchronously from `DownloadSessionDelegate.
    /// urlSession(_:downloadTask:didFinishDownloadingTo:)` on the background delegate
    /// queue; the body below already hops to `@MainActor` for everything it touches.
    nonisolated func handleAuthFailure(itemId: String, trackIndex: Int) {
        let key = "\(itemId)|\(trackIndex)"
        Task { @MainActor in
            guard activeDownloads[itemId] != nil, activeDownloads[itemId]?.isCancelled != true else { return }
            let attempts = withCacheLock { retryCounts[key] ?? 0 }
            guard attempts < maxRetries else {
                failPermanently(itemId: itemId, message: DownloadFailureCopy.signInAgain)
                return
            }
            withCacheLock { retryCounts[key] = attempts + 1 }
            await AudiobookshelfAPI.shared.ensureFreshAccessToken(force: true)
            // Re-check: the download may have been cancelled while the refresh was in flight.
            guard activeDownloads[itemId] != nil, activeDownloads[itemId]?.isCancelled != true,
                  let url = withCacheLock({ trackURLs[key] }) else {
                return
            }
            var request = AuthStore.shared.authorizedRequest(url: url)
            request.allowsCellularAccess = allowsCellularAccess(forItem: itemId)
            let task = downloadSession.downloadTask(with: request)
            task.taskDescription = taskDesc(itemId: itemId, track: trackIndex)
            task.resume()
        }
    }

    /// Review Medium 25 (30 October 2026): what to do with a track that came back with an
    /// HTTP error other than 401.
    nonisolated enum HTTPStatusRetryDecision: Equatable {
        case retry(delay: TimeInterval)
        case fail
    }

    /// Pure retry-versus-fail decision. Only 429 and transient 5xx (500/502/503/504) are
    /// retried, at most `maxAttempts` times, with exponential backoff (2, 4, 8 s) that a
    /// server `Retry-After` (seconds, capped at 60) can lengthen. Anything else (404, 403,
    /// 501 ...) is a real failure.
    nonisolated static func httpStatusRetryDecision(statusCode: Int, attempts: Int, retryAfter: TimeInterval?,
                                                    maxAttempts: Int = 3) -> HTTPStatusRetryDecision {
        guard [429, 500, 502, 503, 504].contains(statusCode), attempts >= 0, attempts < maxAttempts else { return .fail }
        let backoff = 2.0 * pow(2.0, Double(attempts))
        let delay = max(backoff, min(max(retryAfter ?? 0, 0), 60))
        return .retry(delay: delay)
    }

    /// Review Medium 25: whether a first-time download that failed should keep its finished
    /// tracks (so Retry only fetches the missing ones) instead of deleting the directory.
    nonisolated static func shouldKeepPartialTracks(completedTracks: Int) -> Bool {
        completedTracks > 0
    }

    /// Called from the delegate on a non-2xx, non-401 response. Hops to the main actor.
    nonisolated func handleHTTPStatusFailure(itemId: String, trackIndex: Int, statusCode: Int, retryAfter: TimeInterval?) {
        let key = "\(itemId)|\(trackIndex)"
        Task { @MainActor in
            guard activeDownloads[itemId] != nil, activeDownloads[itemId]?.isCancelled != true else { return }
            // Polish pass (DL-5): never show the code; log it.
            ShelfLog.error(.downloads, "Track \(trackIndex) of \(itemId) returned HTTP \(statusCode)")
            let message = DownloadFailureCopy.message(forHTTPStatus: statusCode)
            let attempts = withCacheLock { retryCounts[key] ?? 0 }
            switch Self.httpStatusRetryDecision(statusCode: statusCode, attempts: attempts, retryAfter: retryAfter) {
            case .fail:
                failDownload(itemId: itemId, message: message)
            case .retry(let delay):
                withCacheLock { retryCounts[key] = attempts + 1 }
                // Review 2 Medium 7 (30 October 2026): a suspended app would freeze this wait
                // and could later let the orphan sweep delete the partial tracks. Ask for
                // background time (delay is at most 60 s). If iOS ends it early, the
                // expiration handler cuts the wait short and the download is recorded as a
                // retryable failure (finished tracks kept) rather than left stranded.
                //
                // The expiration handler runs synchronously on the main thread just before
                // suspension, and the task must be ended inside it or iOS kills the app
                // (UIApplication.beginBackgroundTask(withName:expirationHandler:) docs). So the
                // failure is recorded and the task ended there, not after the sleep returns.
                let runId = activeDownloads[itemId]?.runId
                let sleeper = Task { try? await Task.sleep(for: .seconds(delay)) }
                let bgTask = RetryBackgroundTask()
                bgTask.id = UIApplication.shared.beginBackgroundTask(withName: "ShelfHead.downloadRetry") {
                    sleeper.cancel()
                    MainActor.assumeIsolated {
                        if let current = self.activeDownloads[itemId], current.runId == runId,
                           !current.isCancelled, !current.isPaused {
                            self.failDownload(itemId: itemId, message: message)
                        }
                        bgTask.end()
                    }
                }
                await sleeper.value
                bgTask.end()
                // Re-check: cancelled, restarted (different run), paused or failed by the
                // expiration handler while waiting.
                guard !sleeper.isCancelled, let current = activeDownloads[itemId], current.runId == runId,
                      !current.isCancelled, !current.isPaused else { return }
                // Review 2 Low (pause during retry): a pause then resume while waiting already
                // restarted this track; don't start a duplicate.
                if await hasLiveTask(itemId: itemId, trackIndex: trackIndex) { return }
                guard let current = activeDownloads[itemId], current.runId == runId,
                      !current.isCancelled, !current.isPaused else { return }
                guard let url = withCacheLock({ trackURLs[key] }) else {
                    failDownload(itemId: itemId, message: message)
                    return
                }
                var request = AuthStore.shared.authorizedRequest(url: url)
                request.allowsCellularAccess = allowsCellularAccess(forItem: itemId)
                let task = downloadSession.downloadTask(with: request)
                task.taskDescription = taskDesc(itemId: itemId, track: trackIndex)
                task.resume()
            }
        }
    }

    /// Review 2 Medium 7: one background-task id, ended exactly once from whichever of the
    /// expiration handler or the finished wait gets there first (both on the main thread).
    @MainActor final class RetryBackgroundTask {
        var id: UIBackgroundTaskIdentifier = .invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    /// Review 2 Low (pause during retry): whether the session already has a task for this track.
    private func hasLiveTask(itemId: String, trackIndex: Int) async -> Bool {
        let desc = taskDesc(itemId: itemId, track: trackIndex)
        return await withCheckedContinuation { cont in
            downloadSession.getAllTasks { tasks in
                cont.resume(returning: tasks.contains { $0.taskDescription == desc && $0.state != .completed })
            }
        }
    }

    private func failPermanently(itemId: String, message: String) {
        // Polish pass (DL-5): callers now pass a complete sentence, so no wrapper prefix.
        failDownload(itemId: itemId, message: message)
    }

    /// What `failDownload` should do with a download that has just failed for good.
    /// Fix 3 (REVIEW-2026-09-09.md): the old body had no such distinction — it always
    /// deleted the item directory.
    enum DownloadFailureAction: Equatable {
        /// Every track is already on disk: this is a late callback for a download that
        /// actually finished. Do nothing.
        case ignore
        /// A failed *repair* (or any future partial re-fetch of a book that's already
        /// in `downloadedItems`): report it, but leave the item directory, its
        /// `manifest.json`, its cached cover and its healthy tracks exactly as they are.
        case keepFiles
        /// A first-time download that never completed: report it, delete the partial
        /// directory, and drop the id from `downloadedItems` in the same step.
        case discardFiles
    }

    /// The directory half of the failure decision, shared by `failDownload` and
    /// `cancelDownload` so both enforce one rule: **never delete an item directory for
    /// an id that's still in `downloadedItems`** unless the id is dropped from
    /// `downloadedItems` at the same time. `downloadBook` refuses to start a download
    /// for an already-downloaded id, so "in `downloadedItems` *and* has a live task" is
    /// precisely the repair case (the `isRepair` flag catches it directly; the
    /// `downloadedItems` check also catches a second broken track's failure arriving
    /// after the first one already removed the `DownloadTask`).
    ///
    /// Pure and `static` so the decision can be unit-tested without the filesystem or
    /// this class's live state — same precedent as `shouldReclaimOrphanDirectory`; see
    /// `DownloadRepairFailureTests`.
    static func shouldRemoveItemDirectoryOnFailure(isRepair: Bool, isInDownloadedItems: Bool) -> Bool {
        !isRepair && !isInDownloadedItems
    }

    /// Pure decision for `failDownload`, split out for the same reason as
    /// `shouldReclaimOrphanDirectory` (unit-testable without disk or instance state).
    /// `totalTracks == 0` means there's no readable manifest, which the pre-fix guard
    /// also treated as "nothing to fail" (`0 < 0` is false) — preserved deliberately.
    static func failureAction(isRepair: Bool, isInDownloadedItems: Bool,
                              completedTracks: Int, totalTracks: Int) -> DownloadFailureAction {
        guard totalTracks > 0, completedTracks < totalTracks else { return .ignore }
        return shouldRemoveItemDirectoryOnFailure(isRepair: isRepair, isInDownloadedItems: isInDownloadedItems)
            ? .discardFiles
            : .keepFiles
    }

    /// ARCH-5: the shared "give up on this download" path for both `trackFailed` (an
    /// unrecoverable per-callback failure — a bad HTTP status, a disk write error) and
    /// `failPermanently` (retries exhausted). Previously each independently just
    /// dropped the item from `activeDownloads` and posted a toast: sibling tracks kept
    /// downloading into the same item directory, the partial directory was never
    /// deleted, and the item landed in neither `activeDownloads` nor `downloadedItems`
    /// — invisible to `DownloadsView`, with no retry and no way to reclaim the bytes
    /// even via "Remove All Downloads" (which only ever walked `downloadedItems`).
    ///
    /// Fix 3 (REVIEW-2026-09-09.md): what happens after the failure is recorded is now
    /// `failureAction(...)`'s call, because deleting the directory unconditionally was
    /// actively destructive for a failed repair. `repairDownload` deletes only the
    /// broken track files and re-enqueues them through this same session/delegate, so a
    /// re-download that failed (a server rescan changed the file's `ino` → HTTP 404,
    /// retries exhausted, auth expired) arrived here with `completedTracks <
    /// totalTracks` satisfied and removed `downloadDirectory(for:)` — every healthy
    /// track, the cached cover and `manifest.json`, which is the only store of offline
    /// progress. It also never removed the id from `downloadedItems`, so `isDownloaded`
    /// stayed true while `localSession(for:)` returned nil: a book the UI showed as
    /// downloaded and could not play.
    private func failDownload(itemId: String, message: String) {
        let bookManifest = manifest(for: itemId)
        let completedBefore = completedTrackCount(itemId: itemId)
        let action = Self.failureAction(
            isRepair: activeDownloads[itemId]?.isRepair == true,
            isInDownloadedItems: downloadedItems.contains(itemId),
            completedTracks: completedBefore,
            totalTracks: bookManifest?.tracks.count ?? 0
        )
        guard action != .ignore else { return }   // already finished
        let title = bookManifest?.title ?? itemId

        activeDownloads.removeValue(forKey: itemId)
        completedTracksCache.removeValue(forKey: itemId)
        withCacheLock {
            retryCounts = retryCounts.filter { !$0.key.hasPrefix("\(itemId)|") }
            trackURLs = trackURLs.filter { !$0.key.hasPrefix("\(itemId)|") }
            pausedResumeData = pausedResumeData.filter { !$0.key.hasPrefix("\(itemId)|") }
        }
        markPaused(itemId, false)
        deletePersistedPausedResume(forItem: itemId)
        clearProgressThrottleState(itemId: itemId)
        ShelfLog.error(.downloads, "Download failed for \(itemId): \(message)")

        guard action == .discardFiles else {
            // Failed repair. Nothing to clean up and nothing to cancel: the broken track
            // `repairDownload` deleted before re-enqueueing is simply still missing, so
            // `verifyDownload` reports it as "Missing" again and Download Health shows
            // "needs repair" — the honest state — with no extra bookkeeping to restore.
            // Sibling repair tasks for this book's other broken tracks are deliberately
            // left running; the blanket cancel below exists only to stop a task writing
            // into a directory that's about to be deleted, and this one isn't.
            //
            // Deliberately not recorded in `failedDownloads`: that collection means "a
            // download that produced no usable book", and both of its actions
            // (`retryFailedDownload`, `removeFailedDownload`) operate on the whole book.
            // A toast naming the book plus the restored needs-repair state is the right
            // signal for a book that is still perfectly playable apart from one track.
            downloadError = String(localized: "Couldn't repair \u{201C}\(title)\u{201D}. \(message) It still needs repair.", comment: "First %@ is the book title, second a detail message")
            return
        }

        withCacheLock { manifests.removeValue(forKey: itemId) }
        downloadError = String(localized: "Couldn't download \u{201C}\(title)\u{201D}. \(message)", comment: "First %@ is the book title, second a detail message")
        failedDownloads[itemId] = DownloadFailure(itemId: itemId, title: title, message: message)
        saveFailedDownloads()

        // Cancel every remaining sibling task so one that's still mid-flight doesn't
        // keep writing into a directory this is about to delete out from under it,
        // then remove the partial directory once they've actually stopped.
        downloadSession.getAllTasks { tasks in
            for task in tasks where Self.parseTaskKey(task.taskDescription)?.id == itemId {
                task.cancel()
            }
            Task { @MainActor in
                // Review 4 Low (cleanup hop): the entry was removed above, so any entry now
                // is a newer run (Retry) that owns the folder; leave it alone.
                if self.activeDownloads[itemId] != nil { return }
                // Review Medium 25 (30 October 2026): one failed track used to delete every
                // finished track too. Keep them; the failed record makes the book
                // retryable, and `enqueueDownload` skips tracks already on disk, so Retry
                // only re-fetches the missing ones. `removeFailedDownload` reclaims the
                // bytes if the user dismisses instead.
                if Self.shouldKeepPartialTracks(completedTracks: completedBefore) {
                    self.refreshStorageUsed(force: true)
                    return
                }
                // `removeDownload` rather than a bare `removeItem`: it already deletes
                // the item directory, drops the id from `downloadedItems`, clears the
                // manifest/completed-track caches, persists and re-counts storage — all
                // in one place. Reusing it is what keeps "directory gone" and "id gone
                // from `downloadedItems`" from coming apart, which is the half of fix 3
                // the old bare `removeItem` here got wrong.
                self.removeDownload(itemId: itemId, userInitiated: false)
            }
        }
    }

    func completedTrackCount(itemId: String) -> Int {
        completedTracks(for: itemId).count
    }

    private func completedTracks(for itemId: String) -> Set<Int> {
        if let cached = completedTracksCache[itemId] { return cached }
        guard let manifest = manifest(for: itemId) else { return [] }
        let dir = downloadDirectory(for: itemId)
        let onDisk = Set(manifest.tracks.indices.filter { idx in
            fileManager.fileExists(atPath: trackFileURL(itemId: itemId, trackIndex: idx).path)
                || fileManager.fileExists(atPath: dir.appendingPathComponent("track_\(idx).audio").path)
        })
        completedTracksCache[itemId] = onDisk
        return onDisk
    }

    func finalizeIfComplete(itemId: String) {
        // A late track-finish arriving after cancellation must not re-mark the item downloaded.
        guard activeDownloads[itemId]?.isCancelled != true else { return }
        guard let manifest = manifest(for: itemId) else { return }
        let total = manifest.tracks.count
        let done = completedTrackCount(itemId: itemId)
        activeDownloads[itemId]?.progress = total > 0 ? Double(done) / Double(total) : 0
        if total > 0 && done == total {
            activeDownloads.removeValue(forKey: itemId)
            downloadedItems.insert(itemId)
            saveDownloadedItems()
            // Review Low (failed record, 30 October 2026): a later successful download of
            // a book that once failed must not leave its stale "failed" row behind.
            if failedDownloads.removeValue(forKey: itemId) != nil { saveFailedDownloads() }
            markPaused(itemId, false)
            deletePersistedPausedResume(forItem: itemId)
            clearProgressThrottleState(itemId: itemId)
            // Item 10: the cover is fetched by its own detached task in
            // `enqueueDownload`, which normally records itself — this covers the ordering
            // where the audio finished first (or the record hop was skipped because the
            // app was relaunched in between). One stat, once per completed download.
            refreshLocalCoverPresence(itemId: itemId)
            // Opt-in "download complete" notification (no-op unless enabled + authorized).
            NotificationManager.notifyDownloadComplete(title: manifest.title, itemId: manifest.podcastItemId ?? itemId)   // Batch 499 (F4c): an episode's tap opens its show
            // Give this item's row an immediate size rather than waiting for
            // `refreshStorageUsed()`'s full (`.detached`, async) walk over every
            // downloaded item to land — scoped to just the directory that changed, so
            // it's one small, synchronous stat pass (a handful of files: tracks, cover,
            // manifest), not the per-render, whole-library walk this feature exists to
            // avoid. `refreshStorageUsed()` below still runs and will overwrite this
            // with the authoritative figure once its walk completes.
            itemStorageBytes[itemId] = Self.diskUsage(of: downloadDirectory(for: itemId))
            // A download just finished — disk state changed, so force past the
            // throttle rather than let the authoritative totals lag behind the
            // synchronous single-item stat just above.
            refreshStorageUsed(force: true)
            // Batch 499 (F21): the storage walk above is asynchronous, so the cap is applied from
            // its completion (`refreshStorageUsed`), not here.
        }
    }
}
