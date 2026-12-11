// Download verification and repair, and the local track-file paths.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Download verification & repair

    /// A Sendable snapshot of one track's expected on-disk location, so the actual
    /// `FileHandle` reads (Item 25, perf review) can run inside a `Task.detached`
    /// closure without capturing `self` or any main-actor state.
    private struct TrackVerificationTarget: Sendable {
        let trackIndex: Int
        let filename: String
        let fileURL: URL
    }

    /// The pure classification step shared by `verifyDownload` (sync) and
    /// `verifyDownloadAsync` (off-main) — kept as one function so the two entry points
    /// can never disagree on the health classification for the same on-disk state.
    private nonisolated static func classifyTracks(_ targets: [TrackVerificationTarget]) -> [DownloadTrackHealth] {
        targets.map { target in
            DownloadTrackHealth(trackIndex: target.trackIndex, filename: target.filename,
                                 issue: fileHealthIssue(at: target.fileURL))
        }
    }

    private nonisolated func verificationTargets(for itemId: String, manifest: DownloadedBook) -> [TrackVerificationTarget] {
        manifest.tracks.map { track in
            TrackVerificationTarget(trackIndex: track.index, filename: track.filename,
                                     fileURL: trackFileURL(itemId: itemId, trackIndex: track.index))
        }
    }

    /// Re-runs a disk-only health check any time after a download has finished (not
    /// just once at download time). Corruption after the fact — a killed app mid-write
    /// to an unrelated file, a flaky external-storage file provider, manual tampering —
    /// can leave a track that reported success originally in a bad state later, and
    /// nothing else in this file ever looks at a finished file again.
    ///
    /// Synchronous and `nonisolated`, but per Item 25 (perf review) that only means it
    /// runs wherever it's *called from* — every existing call site (`DownloadHealthView`'s
    /// per-row buttons, and formerly `repairDownload` below) invokes it directly from a
    /// `@MainActor` context, so its per-track `FileHandle` reads still run on the main
    /// thread. `repairDownload` has been switched to `verifyDownloadAsync` below, which
    /// does the same classification off-main; `DownloadHealthView`'s three call sites
    /// are out of this pass's file scope (Views/Diagnostics/DownloadHealthView.swift) —
    /// switching them to `await verifyDownloadAsync(itemId:)` inside their existing
    /// `Task { }` blocks would close the remaining gap.
    nonisolated func verifyDownload(itemId: String) -> DownloadHealthReport {
        guard let manifest = manifest(for: itemId) else {
            return DownloadHealthReport(itemId: itemId, tracks: [])
        }
        let targets = verificationTargets(for: itemId, manifest: manifest)
        return DownloadHealthReport(itemId: itemId, tracks: Self.classifyTracks(targets))
    }

    /// Off-main counterpart to `verifyDownload(itemId:)` (Item 25, perf review): the
    /// manifest lookup and path resolution are cheap and stay on the caller's actor, but
    /// the actual per-track `FileHandle` reads (`classifyTracks` → `fileHealthIssue`) run
    /// inside a `Task.detached`, so a manual repair's health pass no longer blocks the
    /// main thread for every track in the book. Result semantics are identical to
    /// `verifyDownload` — both funnel through the same `classifyTracks`.
    nonisolated func verifyDownloadAsync(itemId: String) async -> DownloadHealthReport {
        guard let manifest = manifest(for: itemId) else {
            return DownloadHealthReport(itemId: itemId, tracks: [])
        }
        let targets = verificationTargets(for: itemId, manifest: manifest)
        let results = await Task.detached(priority: .utility) {
            Self.classifyTracks(targets)
        }.value
        return DownloadHealthReport(itemId: itemId, tracks: results)
    }

    /// Same checks as `DownloadSessionDelegate.integrityFailureReason` (zero-byte /
    /// HTML-JSON-error-page sniff), minus the `Content-Length` comparison — there's no
    /// `HTTPURLResponse` to compare against for a file that isn't actively downloading.
    /// Not `private`: `DownloadIntegrityTests` calls this directly to pin the
    /// classification independent of the async/sync split above (Item 25).
    nonisolated static func fileHealthIssue(at url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return String(localized: "Missing", comment: "Download file health issue: the file is missing") }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return String(localized: "Couldn\u{2019}t read the file", comment: "Download file health issue")
        }
        if size == 0 { return String(localized: "Empty file", comment: "Download file health issue") }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return String(localized: "Couldn\u{2019}t read the file", comment: "Download file health issue") }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        if let first = head.first, first == UInt8(ascii: "<") || first == UInt8(ascii: "{") {
            return String(localized: "Looks like an error page, not audio", comment: "Download file health issue")
        }
        return nil
    }

    /// Re-downloads only the tracks `verifyDownload` flagged as broken, reusing the same
    /// background-session/redirect-gate/integrity-check machinery as a normal download
    /// (the delegate's `didFinishDownloadingTo` → `storeFinishedTrack` → `finalizeIfComplete`
    /// chain already handles a repaired track exactly like a first-time one). Requires a
    /// fresh call to the server for each broken track's `ino` — the manifest doesn't store
    /// it, only the original per-track filename/duration/offset — so this needs network
    /// access; if it's unreachable, the pre-repair report is returned unchanged rather than
    /// failing silently.
    @discardableResult
    func repairDownload(itemId: String) async -> DownloadHealthReport {
        // Item 25 (perf review): was the synchronous `verifyDownload`, whose per-track
        // `FileHandle` reads ran on this (main-actor) function's own thread. Switched to
        // the async variant, which does that work inside a `Task.detached`.
        let before = await verifyDownloadAsync(itemId: itemId)
        guard !before.isHealthy, AuthStore.shared.isConfigured else { return before }
        // Batch 499 (F4c): an episode repairs from its show's item, against its one audio file.
        let episodeRef = EpisodeDownloadKey.parse(itemId)
        let serverItemId = episodeRef?.itemId ?? itemId
        guard let detail = try? await AudiobookshelfAPI.shared.getItem(itemId: serverItemId) else { return before }
        let audioFiles: [AudioFile] = episodeRef.map { ref in
            EpisodeDownloadKey.audioFile(in: detail, episodeId: ref.episodeId).map { [$0] } ?? []
        } ?? (detail.media?.audioFiles ?? [])
        guard !audioFiles.isEmpty else { return before }
        // Same sort as `enqueueDownload` — track indices in the manifest are positional
        // (0..<count after sorting), not the server's own `file.index` field, so the
        // broken track's index must be looked up positionally in this same ordering.
        let ordered = audioFiles.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        let serverURL = AuthStore.shared.serverURL

        // Fix 9 (REVIEW-2026-09-09.md): this block used to be wrapped in `await
        // MainActor.run { }`, which was a no-op that read as if this function ran
        // off-main — `repairDownload` is not `nonisolated`, so it is already main-actor
        // isolated (inherited from the class) from its first line to its last, and the
        // wrapper bought nothing but an extra suspension point. Removing it also removes
        // the misreading. (The disk work this function does *before* here used to be
        // `verifyDownload`'s per-track `FileHandle` reads, genuinely on the main actor;
        // Item 25 switched this call to `verifyDownloadAsync`, which detaches that work,
        // so this is no longer a residual for the repair path specifically.)
        var createdRepairEntry = false   // Review 7 Low (repair stuck)
        if activeDownloads[itemId] == nil {
            createdRepairEntry = true
            let title = manifest(for: itemId)?.title ?? itemId
            let task = DownloadTask(itemId: itemId, title: title)
            // Fix 3 (REVIEW-2026-09-09.md): a repair's re-download must not be
            // treated as a partial first-time download if it fails — see
            // `failureAction(isRepair:isInDownloadedItems:completedTracks:totalTracks:)`.
            task.isRepair = true
            activeDownloads[itemId] = task
        }
        activeDownloads[itemId]?.isPaused = false
        // Item 10: a repair is the one moment the app re-examines a downloaded book's
        // files, so re-sync the in-memory cover flag while we're here — one stat, and it
        // catches a `cover.jpg` that went missing alongside the broken tracks.
        refreshLocalCoverPresence(itemId: itemId)

        var startedTasks = 0
        for broken in before.brokenTracks {
            let index = broken.trackIndex
            guard index >= 0, index < ordered.count else { continue }
            let file = ordered[index]
            let dest = trackFileURL(itemId: itemId, trackIndex: index)
            try? fileManager.removeItem(at: dest)
            guard let ino = file.ino,
                  let url = URL(string: "\(serverURL)/api/items/\(strictPathComponentEncode(serverItemId))/file/\(strictPathComponentEncode(ino))/download") else { continue }
            let key = "\(itemId)|\(index)"
            withCacheLock { trackURLs[key] = url }
            var request = AuthStore.shared.authorizedRequest(url: url)
            request.allowsCellularAccess = allowsCellularAccess(forItem: itemId)
            let downloadTask = downloadSession.downloadTask(with: request)
            downloadTask.taskDescription = taskDesc(itemId: itemId, track: index)
            downloadTask.resume()
            startedTasks += 1
        }
        // Review 7 Low (repair stuck): nothing started, so no delegate callback will ever clear the entry.
        if startedTasks == 0 {
            if createdRepairEntry { activeDownloads[itemId] = nil }
            downloadError = String(localized: "Couldn\u{2019}t repair this download. Try again, or delete and re-download it.")
        }
        return before
    }

    /// The real container extension for a track (from the manifest's original
    /// filename), e.g. "m4b"/"mp3". AVFoundation needs a recognizable extension to
    /// identify a *local* file's format — a generic ".audio" name fails to play.
    private nonisolated func trackExtension(itemId: String, trackIndex: Int) -> String {
        let name = manifest(for: itemId)?.tracks.first(where: { $0.index == trackIndex })?.filename ?? ""
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty ? "m4b" : ext
    }

    /// Destination file for a downloaded track, named with its real extension.
    nonisolated func trackFileURL(itemId: String, trackIndex: Int) -> URL {
        downloadDirectory(for: itemId)
            .appendingPathComponent("track_\(trackIndex).\(trackExtension(itemId: itemId, trackIndex: trackIndex))")
    }

    // `nonisolated`: touches only disk state (via `trackFileURL`/`fileManager`), not any
    // main-actor UI state, and is called synchronously from `AudioPlayerService` to
    // resolve local playback URLs — keeping this callable off the main actor avoids a
    // hard dependency on every caller already being on the main actor.
    nonisolated func localFileURL(itemId: String, trackIndex: Int) -> URL? {
        let target = trackFileURL(itemId: itemId, trackIndex: trackIndex)
        if fileManager.fileExists(atPath: target.path) { return target }
        // Migrate a legacy ".audio" file (which AVPlayer can't identify) to the real
        // extension so it becomes playable without a re-download.
        let legacy = downloadDirectory(for: itemId).appendingPathComponent("track_\(trackIndex).audio")
        if fileManager.fileExists(atPath: legacy.path) {
            try? fileManager.moveItem(at: legacy, to: target)
            return fileManager.fileExists(atPath: target.path) ? target : legacy
        }
        return nil
    }
}
