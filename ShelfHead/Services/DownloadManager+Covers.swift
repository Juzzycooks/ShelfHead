// Downloaded books' local cover files, and refreshing them when the server's cover changes.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    /// A locally-cached cover file (saved at download time) so downloaded books
    /// show their artwork with no network. Nil if not cached.
    ///
    /// **Prefer `localCoverURL(for:)` below.** This one still hits the disk (one
    /// `fileExists` per call), which is fine for a one-off caller but not for the render
    /// path: `shelfCoverURL` (Extensions.swift) calls into here for every visible grid
    /// tile on every `LibraryView.body` pass and about twice a second for the book in the
    /// player, which is the `fileExists`-in-`body` problem item 10
    /// (REVIEW-2026-09-09.md) names. Kept working, and kept as the source of truth the
    /// in-memory set is seeded and re-synced from.
    func localCoverURL(itemId: String) -> URL? {
        // Fast path: only downloaded items can have a cached cover. This avoids a
        // filesystem stat for every non-downloaded cell during fast grid scrolling
        // (shelfCoverURL calls this for every cover).
        guard downloadedItems.contains(itemId) else { return nil }
        let cover = coverFileURL(for: itemId)
        return fileManager.fileExists(atPath: cover.path) ? cover : nil
    }

    /// Where a downloaded book's cover lives. `nonisolated` so the detached cover-write
    /// task in `enqueueDownload` and the seeding helpers can both build the same path.
    nonisolated func coverFileURL(for itemId: String) -> URL {
        downloadDirectory(for: itemId).appendingPathComponent("cover.jpg")
    }

    /// Writes cover bytes atomically to `itemId`'s `cover.jpg`, applying the same file
    /// protection class every other downloaded file gets, and reports whether the write
    /// actually landed. `nonisolated`, like `coverFileURL` above — called from the
    /// detached cover-fetch tasks in both `enqueueDownload` (first download) and
    /// `refreshLocalCoverIfStale` (cover-versioning fix: re-fetching a replaced cover),
    /// which previously would have had to duplicate this write-plus-protect block.
    nonisolated func writeCoverFile(_ data: Data, itemId: String) -> Bool {
        guard !data.isEmpty else { return false }
        let coverFile = coverFileURL(for: itemId)
        guard (try? data.write(to: coverFile, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: coverFile.path
        )
        return FileManager.default.fileExists(atPath: coverFile.path)
    }

    /// Cheap, synchronous, **memory-only** cover lookup — no filesystem access at all, so
    /// it is safe to call from a SwiftUI `body` (which is where `shelfCoverURL`, and
    /// therefore every cover in the app, calls it from). Item 10 (REVIEW-2026-09-09.md).
    ///
    /// Unlike `localCoverURL(itemId:)` this does not require the book to be in
    /// `downloadedItems`: the cover is fetched in parallel with the audio and written
    /// atomically, so a book still downloading can legitimately already have complete
    /// local artwork, and there's no reason to make it wait for the last track.
    func localCoverURL(for itemId: String) -> URL? {
        guard itemsWithLocalCover.contains(itemId) else { return nil }
        return coverFileURL(for: itemId)
    }

    /// The same answer as `localCoverURL(for:)` without building a `URL` — for callers
    /// that only need to branch on it.
    func hasLocalCover(itemId: String) -> Bool {
        itemsWithLocalCover.contains(itemId)
    }

    /// Records that `itemId`'s cover is now on disk. Called from the detached cover-write
    /// task in `enqueueDownload` the moment the write lands.
    func recordLocalCover(itemId: String) {
        // Guarded rather than an unconditional `insert`: Observation doesn't compare
        // values, so re-inserting an id already in the set would still invalidate every
        // view reading it for no change at all.
        guard !itemsWithLocalCover.contains(itemId) else { return }
        itemsWithLocalCover.insert(itemId)
    }

    /// Re-reads one item's cover presence from disk (one stat). For the moments where
    /// something other than this class may have changed the answer — a completed
    /// download, a repair — never from a view body.
    func refreshLocalCoverPresence(itemId: String) {
        let exists = fileManager.fileExists(atPath: coverFileURL(for: itemId).path)
        if exists {
            recordLocalCover(itemId: itemId)
        } else if itemsWithLocalCover.contains(itemId) {
            itemsWithLocalCover.remove(itemId)
        }
    }

    // MARK: - Cover-versioning fix: refreshing a downloaded book's local cover

    /// True only when there's an actual reason to believe the on-disk cover is stale:
    /// both versions are known and the server's is strictly newer, OR the manifest
    /// predates cover versioning entirely (`manifestVersion == nil`) — a one-time refresh
    /// for books downloaded before this build, since there's no recorded version to
    /// compare against. A `nil` server version means nothing new is known, so this stays
    /// conservative and answers `false` rather than refreshing speculatively.
    ///
    /// Pure and `nonisolated` — no I/O, no actor-isolated state — so it's unit-testable
    /// as a truth table without a real manifest or download.
    nonisolated static func shouldRefreshLocalCover(manifestVersion: Int?, serverVersion: Int?) -> Bool {
        guard let serverVersion else { return false }
        guard let manifestVersion else { return true }
        return serverVersion > manifestVersion
    }

    /// Called (via `CoverVersions.onVersionObserved`, wired in `init()`) whenever the
    /// server reports a newer `updatedAt` for an item than this launch had already seen.
    /// Ignores items that aren't downloaded, and items with no cover fetched yet, and
    /// items already attempted this launch — see `coverRefreshAttempted`.
    @MainActor
    func refreshLocalCoverIfStale(itemId: String, serverUpdatedAt: Int?) {
        guard hasLocalCover(itemId: itemId) else { return }
        guard !coverRefreshAttempted.contains(itemId) else { return }
        guard let book = manifest(for: itemId),
              Self.shouldRefreshLocalCover(manifestVersion: book.coverUpdatedAt, serverVersion: serverUpdatedAt)
        else { return }
        coverRefreshAttempted.insert(itemId)

        guard AuthStore.shared.isConfigured,
              let coverURL = URL(string: "\(AuthStore.shared.serverURL)/api/items/\(percentEncodedPathComponent(itemId))/cover?width=600")
        else { return }
        // Not a background-transfer delegate path (same reasoning as the initial cover
        // fetch in `enqueueDownload`), so the `DownloadManager` exception in CLAUDE.md
        // for `URLSessionDownloadDelegate` transfers doesn't apply — this goes through
        // `AudiobookshelfAPI.authorizedData(for:)`, same as every other authenticated
        // fetch.
        // `DownloadManager.shared` is a singleton that lives for the app's lifetime, same
        // as the equivalent detached cover-fetch task in `enqueueDownload` above — an
        // implicit strong `self` capture here isn't a retention concern.
        Task.detached(priority: .utility) {
            guard let data = try? await AudiobookshelfAPI.shared.authorizedData(for: coverURL), !data.isEmpty,
                  self.writeCoverFile(data, itemId: itemId)
            else { return }
            await MainActor.run {
                self.finishCoverRefresh(itemId: itemId, serverUpdatedAt: serverUpdatedAt)
            }
        }
    }

    /// Main-actor half of `refreshLocalCoverIfStale`: updates the manifest's recorded
    /// version and makes the new bitmap actually show up on screen.
    ///
    /// `shelfCoverURL` bakes the manifest's `coverUpdatedAt` into the local cover's URL
    /// (`coverCacheBustedURL`), so bumping it here is what turns "same file path,
    /// different bytes" into "different URL" for every URL-keyed cache tier. That alone
    /// doesn't repaint an already-rendered tile, though: nothing about the *set* of
    /// downloaded covers changed (the item was already in `itemsWithLocalCover`), so
    /// `@Observable`'s change tracking has nothing to fire on for a currently-visible
    /// `CoverImageView` that already read that property this render. The remove+reinsert
    /// below is a deliberate poke — `recordLocalCover`'s own comment already notes that
    /// Observation's generated setter notifies on every assignment, not just a value
    /// change — which is what makes those tiles actually call `shelfCoverURL` again
    /// (picking up the new versioned URL) instead of only refreshing on some unrelated
    /// redraw.
    @MainActor
    private func finishCoverRefresh(itemId: String, serverUpdatedAt: Int?) {
        guard var book = manifest(for: itemId) else { return }
        let previousURL = coverCacheBustedURL(base: coverFileURL(for: itemId), version: book.coverUpdatedAt)
        book.coverUpdatedAt = serverUpdatedAt
        withCacheLock { manifests[itemId] = book }
        writeManifest(book, for: itemId)
        cachedDownloadedLibraryItems = nil
        CoverImageCache.evict(url: previousURL)
        itemsWithLocalCover.remove(itemId)
        itemsWithLocalCover.insert(itemId)
    }
}
