// The background URLSession download logic (`enqueueDownload`).
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Download Logic (background URLSession)

    /// Review Medium 27 (30 October 2026): true while the download is still tracked and not
    /// cancelled. Used after each `await` in `enqueueDownload`.
    /// Review 2 Low (cancel-then-restart, 30 October 2026): also requires the entry to be the
    /// same start (`runId`), so a cancel followed by a fresh start of the same book doesn't
    /// let the old `enqueueDownload` carry on alongside the new one.
    private nonisolated func downloadStillWanted(itemId: String, runId: UUID) async -> Bool {
        await MainActor.run {
            Self.isSameLiveRun(entry: activeDownloads[itemId].map { ($0.runId, $0.isCancelled) }, runId: runId)
        }
    }

    /// Pure decision behind `downloadStillWanted` and the retry re-check.
    nonisolated static func isSameLiveRun(entry: (runId: UUID, isCancelled: Bool)?, runId: UUID) -> Bool {
        guard let entry else { return false }
        return entry.runId == runId && !entry.isCancelled
    }

    /// Fetches the item, writes the manifest up front, then enqueues a background
    /// download task per audio file. Completion is handled by the session delegate
    /// (so it survives app suspension/relaunch).
    ///
    /// ARCH-6 (follow-up review, 14 Aug 2026): `nonisolated`, per the original
    /// review's ask — this used to be a plain (main-actor-isolated, inherited from
    /// `DownloadManager`'s own `@MainActor`) `private func`, so its several `await
    /// MainActor.run { … }` blocks were no-op hops: the surrounding function was
    /// already running on the main actor, so wrapping something in
    /// `MainActor.run` from inside it didn't move that work anywhere. That meant
    /// `createDirectory`, the full manifest JSON encode + atomic write, and a
    /// `fileExists` check per track all ran on the main thread for every single
    /// download start. Every other call this function makes was confirmed
    /// nonisolated-safe already: `AuthStore` (its own `@unchecked Sendable` class
    /// with internal locking), `AudiobookshelfAPI` (its own actor), `SettingsStore`
    /// (a plain enum reading `UserDefaults` directly), and this file's own
    /// `fileManager`/`writeManifest`/`trackFileURL`/`excludeFromBackup`/
    /// `protectDownloadedFile`/`taskDesc`/`downloadsRoot`/`withCacheLock`-guarded
    /// caches (all already `nonisolated`). The one genuine exception is
    /// `downloadSession` itself — a plain (main-actor-isolated) `lazy var` — hopped
    /// once before the per-track loop below instead of per-iteration.
    ///
    /// Fix 9 (REVIEW-2026-09-09.md): `nonisolated` on its own is **no longer sufficient**
    /// to keep any of that off the main thread — with `NonisolatedNonsendingByDefault`
    /// (on via `SWIFT_APPROACHABLE_CONCURRENCY`) a plain `nonisolated async` function runs
    /// wherever its caller runs. Originally worked around by requiring `downloadBook` (the
    /// only caller) to start this with `Task.detached`, with an `assert` below as the
    /// backstop against a future caller forgetting to detach.
    ///
    /// Item 27 (perf review): `@concurrent` states the same "runs off any actor" contract
    /// at the declaration instead of at the call site, so `downloadBook` now starts this
    /// with a plain `Task { }`. If `@concurrent` turns out not to compile in this
    /// project's Swift 5 language mode / `SWIFT_STRICT_CONCURRENCY = targeted` setup,
    /// revert by removing the `@concurrent` attribute below and changing `downloadBook`'s
    /// `Task { await self.enqueueDownload(item, runId: runId) }` back to
    /// `Task.detached { await self.enqueueDownload(item) }`. The `assert` stays either way.
    @concurrent
    nonisolated func enqueueDownload(itemId: String, title: String, runId: UUID) async {
        #if DEBUG
        assert(!Thread.isMainThread,
               "enqueueDownload must run off the main actor — it's marked @concurrent and started from downloadBook; if this fires, that contract broke.")
        #endif
        // Batch 496 (D2): takes the id and title rather than a `LibraryItem`, because a book the
        // queue restored after a relaunch has only those. The body below used nothing else.
        let item = (id: itemId, title: title)
        // Batch 499 (REVIEW 2026-11-11 F4c): an episode's download key is composite; the server
        // only knows the show's id and the episode's id, so every server call below uses these.
        let episodeRef = EpisodeDownloadKey.parse(itemId)
        let serverItemId = episodeRef?.itemId ?? itemId
        guard AuthStore.shared.isConfigured else {
            await MainActor.run {
                // Review 3 Low (enqueue runId): only the live run may drop the row.
                if Self.isSameLiveRun(entry: activeDownloads[item.id].map { ($0.runId, $0.isCancelled) }, runId: runId) {
                    _ = activeDownloads.removeValue(forKey: item.id)
                }
                downloadError = "You\u{2019}re not signed in."
            }
            return
        }
        let serverURL = AuthStore.shared.serverURL

        do {
            let detail = try await AudiobookshelfAPI.shared.getItem(itemId: serverItemId)
            // Review Medium 27 (30 October 2026): the user may have cancelled while the
            // details loaded; bail before anything is created on disk.
            guard await downloadStillWanted(itemId: item.id, runId: runId) else { return }
            // Batch 499 (F4c): an episode is one audio file of the show, found by episode id.
            let audioFiles: [AudioFile] = episodeRef.map { ref in
                EpisodeDownloadKey.audioFile(in: detail, episodeId: ref.episodeId).map { [$0] } ?? []
            } ?? (detail.media?.audioFiles ?? [])
            guard !audioFiles.isEmpty else {
                await MainActor.run {
                    // Review 3 Low (enqueue runId)
                    if Self.isSameLiveRun(entry: activeDownloads[item.id].map { ($0.runId, $0.isCancelled) }, runId: runId) {
                        _ = activeDownloads.removeValue(forKey: item.id)
                    }
                    downloadError = String(localized: "No audio files were returned for “\(item.title)”.", comment: "%@ is the book title")
                }
                return
            }
            let ordered = audioFiles.sorted { ($0.index ?? 0) < ($1.index ?? 0) }

            let itemDir = downloadDirectory(for: item.id)
            try? fileManager.createDirectory(at: itemDir, withIntermediateDirectories: true)
            excludeFromBackup(downloadsRoot())
            // File-protection class is applied recursively-by-convention here (every
            // write into `itemDir` below re-applies it to the specific file it just
            // wrote, since the OS doesn't propagate a directory's protection class to
            // files created inside it after the fact) — see `protectDownloadedFile`.
            protectDownloadedFile(at: itemDir)

            // Build + persist the manifest immediately so completion checks work even
            // if the app is relaunched in the background mid-download.
            var tracks: [DownloadedBook.DownloadedTrack] = []
            var offset: Double = 0
            for (index, file) in ordered.enumerated() {
                let dur = file.duration ?? 0
                tracks.append(.init(index: index, startOffset: offset, duration: dur,
                                    filename: file.metadata?.filename ?? "track_\(index)"))
                offset += dur
            }
            // Batch 499 (F4c): the position an episode starts from is the listener's server progress
            // for it, handed over by `downloadEpisode` (the item payload carries none for an episode).
            let episodeSeed: MediaProgress? = episodeRef == nil ? nil : await MainActor.run { episodeSeeds[item.id] }
            var manifest = DownloadedBook(
                id: item.id, title: detail.title, author: detail.authorName,
                narrator: detail.narratorName, duration: detail.duration,
                chapters: detail.chapters, tracks: tracks,
                currentTime: detail.currentTime,
                lastUpdate: detail.mediaProgress?.lastUpdate.map(Double.init),
                // Item 11 (REVIEW-2026-09-09-REMAINING.md): `detail.chapters` is the
                // already-filtered list — any chapter the server sent in an unusable
                // shape was dropped when this payload decoded. Recording how many were
                // dropped is the only way the offline book can still explain why its
                // chapter list is short; there is no server payload to re-derive it from
                // once the download is playing offline.
                droppedChapterCount: detail.droppedChapterCount,
                // Cover-versioning fix: the cover about to be fetched below is whatever
                // the server had at this `updatedAt` — recording it here means a later
                // artwork replacement (a newer `updatedAt` seen through `CoverVersions`)
                // is detectable by `shouldRefreshLocalCover` without a separate fetch
                // just to find out.
                coverUpdatedAt: detail.updatedAt
            )
            if let episodeRef, let episode = detail.media?.episodes?.first(where: { $0.id == episodeRef.episodeId }) {
                manifest = DownloadedBook(
                    id: item.id, title: episode.title ?? item.title, author: detail.title,
                    narrator: nil, duration: episode.duration ?? ordered.first?.duration ?? 0,
                    chapters: [], tracks: tracks,
                    currentTime: episodeSeed?.currentTime ?? 0,
                    lastUpdate: episodeSeed?.lastUpdate.map(Double.init),
                    droppedChapterCount: 0, coverUpdatedAt: detail.updatedAt,
                    episodeId: episodeRef.episodeId, podcastItemId: episodeRef.itemId,
                    publishedAt: episode.publishedAt)
            }
            // Batch 422: the manifest doesn't carry the book's language, so record it for
            // the transcriber (overnight runs never see the LibraryItem).
            if episodeRef == nil, let language = detail.media?.metadata?.language, !language.isEmpty {
                TranscriptStore.updateMeta(itemId: item.id) { $0.bookLanguage = language }
            }
            // The manifest write is load-bearing, not best-effort: `finalizeIfComplete`,
            // `completedTrackCount`, and every relaunch-time reconstruction of "is this
            // book downloaded" all read the manifest back off disk. A `try?`-and-forge-
            // ahead here used to mean a full disk / permissions failure would silently
            // start downloading tracks for a book with no manifest to ever mark complete
            // — after relaunch (or even immediately, since `manifest(for:)` re-reads from
            // disk on a cache miss) the in-progress download would just vanish with no
            // error shown. Treat a failed manifest write as a failed download instead.
            guard writeManifest(manifest, for: item.id) else {
                await MainActor.run {
                    // Review 4 Low (manifest failure guard): only the live run may drop the row.
                    guard Self.isSameLiveRun(entry: activeDownloads[item.id].map { ($0.runId, $0.isCancelled) }, runId: runId) else { return }
                    _ = activeDownloads.removeValue(forKey: item.id)
                    downloadError = String(localized: "Couldn\u{2019}t start the download for “\(item.title)” (couldn\u{2019}t save its manifest).", comment: "%@ is the book title")
                }
                return
            }
            withCacheLock { manifests[item.id] = manifest }

            // Cache the cover art for offline display (best-effort; build the remote
            // URL directly so we don't pick up a not-yet-written local file). Token rides
            // in the Authorization header, not the query string. A failed cover write is
            // deliberately left as `try?`/best-effort (unlike the manifest above): the
            // only consequence is falling back to a network fetch for the cover image
            // next time it's shown, not a book that silently isn't downloaded.
            //
            // ARCH-6: fired as its own detached task rather than `await`ed inline — this
            // used to block the track-enqueue loop below behind a full cover fetch
            // (network round trip + disk write) before the first audio byte ever started
            // downloading. The cover and the tracks don't depend on each other, so there's
            // no reason for one to serialize behind the other; `protectDownloadedFile`
            // and the file write are both nonisolated/thread-safe already.
            let coverItemId = item.id
            if let coverURL = URL(string: "\(serverURL)/api/items/\(percentEncodedPathComponent(serverItemId))/cover?width=600") {
                Task.detached(priority: .utility) {
                    // Item 6 (REVIEW-2026-09-09 remaining, integration sweep): this was a
                    // raw `URLSession.shared.data(for:)` that ignored the HTTP status, so
                    // an expired token's 401 body (HTML/JSON) was written to disk as
                    // `cover.jpg` and served as the offline cover until the book was
                    // re-downloaded. `authorizedData` refreshes-and-retries once on 401
                    // and throws on any non-2xx, so only a real image reaches the write.
                    // Not a background-transfer delegate path, so the DownloadManager
                    // exception in CLAUDE.md doesn't apply here.
                    guard let coverData = try? await AudiobookshelfAPI.shared.authorizedData(for: coverURL), !coverData.isEmpty else { return }
                    // Cover-versioning fix: extracted into `writeCoverFile` so
                    // `refreshLocalCoverIfStale`'s re-fetch of a replaced cover writes
                    // the file identically (same atomic write, same protection class)
                    // instead of duplicating this block.
                    guard self.writeCoverFile(coverData, itemId: coverItemId) else { return }
                    // Item 10 (REVIEW-2026-09-09.md): record the cover in memory the
                    // moment it lands, so `localCoverURL(for:)` — the accessor
                    // `shelfCoverURL` is meant to use from a SwiftUI `body` — never has
                    // to stat the disk to find out. Only hops when the write actually
                    // succeeded; a failed cover write leaves the flag clear and the
                    // remote URL keeps being used, exactly as before.
                    await MainActor.run { self.recordLocalCover(itemId: coverItemId) }
                }
            }

            // Enqueue a background task per missing track.
            //
            // ARCH-6: `downloadSession` is a plain (main-actor-isolated) `lazy var` —
            // the one dependency in this now-`nonisolated` function that actually
            // needs a hop. Hoisted once here, outside the loop, instead of per
            // iteration: one real hop per download start, not one per track.
            // Batch 496 (D2): also read whether the listener paused the book while it was
            // starting; the pause found no tasks to cancel then, so none are created now.
            let (session, pausedWhileStarting) = await MainActor.run {
                (downloadSession, activeDownloads[item.id]?.isPaused == true)
            }
            // Review Medium 27: re-check after the hop, and undo what was written above if
            // the user cancelled in the meantime (cancel's own cleanup may already have run).
            guard await downloadStillWanted(itemId: item.id, runId: runId) else {
                await MainActor.run {
                    // Review 5 Low (enqueue cleanup): a newer run now owns the directory.
                    if let current = activeDownloads[item.id], current.runId != runId { return }
                    if !downloadedItems.contains(item.id) { try? fileManager.removeItem(at: itemDir) }
                    withCacheLock { manifests.removeValue(forKey: item.id) }
                }
                return
            }
            for (index, file) in ordered.enumerated() {
                let dest = trackFileURL(itemId: item.id, trackIndex: index)
                if fileManager.fileExists(atPath: dest.path) { continue }
                // `percentEncodedPathComponent` (Extensions.swift) uses `.urlPathAllowed`,
                // which permits `/` through unescaped — fine for building a multi-segment
                // path, wrong here where `item.id`/`ino` must each collapse to exactly one
                // path segment. `strictPathComponentEncode` closes that gap for this
                // audio-download URL (the cover URL above already only needs the weaker
                // guarantee, since Audiobookshelf ids in practice never contain `/`, but
                // hardening this call site — which is a raw file byte-stream, higher value
                // to an attacker than a cover thumbnail — is free).
                guard let ino = file.ino,
                      let url = URL(string: "\(serverURL)/api/items/\(strictPathComponentEncode(serverItemId))/file/\(strictPathComponentEncode(ino))/download") else { continue }
                let key = "\(item.id)|\(index)"
                withCacheLock { trackURLs[key] = url }
                if pausedWhileStarting { continue }   // Batch 496 (D2): Resume starts it from `trackURLs`
                var request = AuthStore.shared.authorizedRequest(url: url)
                // The session-level `allowsCellularAccess` was previously always true —
                // "Download on Wi-Fi only" was only checked once at enqueue time, so a
                // download that started on Wi-Fi kept going over cellular after the user
                // left the house. Per-request is the fix that also covers retries below.
                request.allowsCellularAccess = allowsCellularAccess(forItem: item.id)
                let task = session.downloadTask(with: request)
                task.taskDescription = taskDesc(itemId: item.id, track: index)
                task.resume()
            }

            // If everything was already on disk, finalize now.
            await MainActor.run { finalizeIfComplete(itemId: item.id) }
        } catch {
            await MainActor.run {
                // Review 3 Low (enqueue runId)
                if Self.isSameLiveRun(entry: activeDownloads[item.id].map { ($0.runId, $0.isCancelled) }, runId: runId) {
                    _ = activeDownloads.removeValue(forKey: item.id)
                }
                // Polish pass (DL-5): log the detail, show a sentence.
                ShelfLog.error(.downloads, "Couldn't start download for \(item.id): \(error.localizedDescription)")
                downloadError = DownloadFailureCopy.isOutOfSpace(error)
                    ? DownloadFailureCopy.outOfSpace
                    : String(localized: "Couldn\u{2019}t start the download. Check your connection and try again.", comment: "Download failure toast")
            }
        }
    }
}
