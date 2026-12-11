// Sending a finished download to a nearby device, and adopting one that arrived.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

// MARK: - Nearby transfer (Batch 500)

/// Sending a finished download to another of the listener's devices over the local network
/// (`NearbyTransferService`), and adopting one that arrived. Both halves go through the same state a
/// normal download does, so a transferred book is indistinguishable from one fetched from the server.
extension DownloadManager {
    enum NearbyAdoptError: Error, Equatable {
        case scopeChanged
        case alreadyDownloaded
        case badManifest
        case unexpectedFiles
        case moveFailed
    }

    /// Cheap, disk-free check for showing "Send to Nearby Device": finished and not transferring,
    /// paused or failed. (`transferableFiles` is the real check, made when the send starts.)
    func canSendNearby(itemId: String) -> Bool {
        isDownloaded(itemId: itemId) && activeDownloads[itemId] == nil && failedDownloads[itemId] == nil
    }

    /// The files to send for a fully downloaded book or episode: `manifest.json`, `cover.jpg` when
    /// there is one, and every track the manifest lists. Nil unless the item is finished and not
    /// transferring, paused or failed, or a file the manifest names is missing from the disk.
    func transferableFiles(for itemId: String) -> [URL]? {
        guard isDownloaded(itemId: itemId),
              activeDownloads[itemId] == nil,
              failedDownloads[itemId] == nil,
              let book = manifest(for: itemId) else { return nil }
        let dir = downloadDirectory(for: itemId)
        let manifestURL = dir.appendingPathComponent(NearbyValidation.manifestName)
        guard fileManager.fileExists(atPath: manifestURL.path) else { return nil }
        var urls = [manifestURL]
        let cover = coverFileURL(for: itemId)
        if fileManager.fileExists(atPath: cover.path) { urls.append(cover) }
        for track in book.tracks.sorted(by: { $0.index < $1.index }) {
            guard let url = localFileURL(itemId: itemId, trackIndex: track.index) else { return nil }
            urls.append(url)
        }
        return urls
    }

    /// Takes a fully received staging directory into the downloads for the active account.
    /// Validates the manifest and the file set, moves the files into `downloadDirectory(for:)`,
    /// applies the usual file protection and records the item as downloaded.
    func adoptTransferredDownload(itemId: String, stagingDirectory: URL) throws {
        guard hasBootstrapped, loadedScopeKey == currentScopeKey() else { throw NearbyAdoptError.scopeChanged }
        guard !isDownloaded(itemId: itemId), activeDownloads[itemId] == nil else { throw NearbyAdoptError.alreadyDownloaded }

        let manifestURL = stagingDirectory.appendingPathComponent(NearbyValidation.manifestName)
        guard let data = try? Data(contentsOf: manifestURL),
              let book = try? JSONDecoder().decode(DownloadedBook.self, from: data),
              book.id == itemId, !book.tracks.isEmpty else { throw NearbyAdoptError.badManifest }

        let names = Set((try? fileManager.contentsOfDirectory(atPath: stagingDirectory.path)) ?? [])
        let trackNames = book.tracks.map { NearbyValidation.trackFileName(index: $0.index, originalFilename: $0.filename) }
        guard Set(trackNames).count == trackNames.count,
              NearbyValidation.validateReceivedFiles(names, trackFileNames: trackNames) == nil else {
            throw NearbyAdoptError.unexpectedFiles
        }

        let destination = downloadDirectory(for: itemId)
        try? fileManager.createDirectory(at: downloadsRoot(), withIntermediateDirectories: true)
        excludeFromBackup(downloadsRoot())
        // Leftovers of an earlier failed or cancelled attempt: nothing is downloading this item.
        if fileManager.fileExists(atPath: destination.path) { try? fileManager.removeItem(at: destination) }
        do {
            try fileManager.moveItem(at: stagingDirectory, to: destination)
        } catch {
            ShelfLog.error(.downloads, "Nearby transfer: couldn't move \(itemId) into place: \(error.localizedDescription)")
            throw NearbyAdoptError.moveFailed
        }
        protectDownloadedFile(at: destination)
        for name in names { protectDownloadedFile(at: destination.appendingPathComponent(name)) }

        // Mirror `finalizeIfComplete`.
        withCacheLock { manifests[itemId] = book }
        completedTracksCache.removeValue(forKey: itemId)
        downloadedItems.insert(itemId)
        saveDownloadedItems()
        if failedDownloads.removeValue(forKey: itemId) != nil { saveFailedDownloads() }
        refreshLocalCoverPresence(itemId: itemId)
        itemStorageBytes[itemId] = Self.diskUsage(of: destination)
        refreshStorageUsed(force: true)
    }

    /// Free space the system will let this app use, for the receiver's "does it fit" check.
    nonisolated func availableCapacityForImportantUsage() -> Int64? {
        let probe = applicationSupportDownloadsRoot()
        let url = fileManager.fileExists(atPath: probe.path) ? probe : URL(fileURLWithPath: NSHomeDirectory())
        return (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

}
