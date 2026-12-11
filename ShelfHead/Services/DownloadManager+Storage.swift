// The orphan-directory sweep, storage accounting and simple download-state queries.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    /// ARCH-5: any directory under `downloadsRoot()` not accounted for by
    /// `downloadedItems`, `activeDownloads`, or `failedDownloads` is an orphan — disk
    /// usage accounting still counts its bytes, but nothing in the UI can see it,
    /// retry it, or delete it. Swept once per scope reload; a single non-recursive
    /// directory listing, not a walk.
    /// - Parameter liveTaskItemIds: raw item ids of every in-flight (running or
    ///   suspended) background task the caller's `adoptInFlightDownloads` call just
    ///   found, independent of whether each one made it into `activeDownloads` — a
    ///   second, more conservative guard against deleting a directory for a task
    ///   that's genuinely still live (NEW-1, follow-up review, 14 Aug 2026).
    func sweepOrphanedDownloadDirectories(additionallyExcluding liveTaskItemIds: Set<String> = []) {
        let root = downloadsRoot()
        guard let entries = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        // NEW-2 (follow-up review, 14 Aug 2026): directory names are the *sanitized*
        // item id (see `downloadDirectory(for:)`), but `downloadedItems`/
        // `activeDownloads`/`failedDownloads` all key on the *raw* item id. The
        // previous comment here claimed a sanitized-vs-raw mismatch was "the separate
        // scenario `migrateRawNamedDownloadFoldersIfNeeded()` already handles" — the
        // opposite is true: that function runs immediately before this sweep (see
        // both call sites) and renames a raw-named folder *into* this exact sanitized
        // form, so for any id that isn't already path-safe (a space, non-ASCII
        // character, `%`, `#`, …) the two combined to guarantee the folder looked
        // orphaned and got deleted, right after being correctly migrated. Comparing
        // through the same sanitizer on both sides fixes it for the general case, not
        // just Audiobookshelf's current UUID-only ids.
        let known = Set(
            downloadedItems.union(activeDownloads.keys).union(failedDownloads.keys)
                .map(sanitizedPathComponent)
        )
        let liveTaskDirNames = Set(liveTaskItemIds.map(sanitizedPathComponent))
        for entry in entries {
            guard entry.lastPathComponent != ".paused" else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: entry.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard !known.contains(entry.lastPathComponent) else { continue }
            // NEW-1 hardening: even with the sweep now sequenced strictly after
            // adoption completes, don't delete a directory whose id was just seen as
            // a live background task — belt-and-suspenders alongside the sequencing
            // fix itself, for any future call site that doesn't thread this through.
            guard !liveTaskDirNames.contains(entry.lastPathComponent) else { continue }
            // P3-1 (third-pass review, 14 Aug 2026): this used to exempt ANY directory
            // holding a manifest, unconditionally — but `enqueueDownload` writes the
            // manifest before creating a single download task (`writeManifest(...)`,
            // checked before the per-track loop), so every real download directory has
            // one from the instant it's created. That made the exemption match every
            // genuine orphan too, turning ARCH-5's reclamation into a permanent no-op:
            // "leaving it for a later sweep," as the old comment here put it, doesn't
            // help when every future sweep reaches the exact same evidence and makes
            // the exact same call, forever — there was no condition under which the
            // guard would ever stop applying.
            //
            // Replaced the blanket exemption with an age test: a manifest younger than
            // `recentManifestGracePeriod` still reads as "in progress, from a source
            // this reload doesn't happen to know about" (a task belonging to a
            // different scope this reload correctly excluded, or one that just started
            // moments ago) — genuinely ambiguous, so it's left alone. Past that age, a
            // directory with no live task and no `known` entry has had a full day to
            // either complete or fail visibly; it isn't ambiguous anymore, it's
            // abandoned, and gets reclaimed like the sweep was always meant to.
            let manifestURL = entry.appendingPathComponent("manifest.json")
            let manifestModified = (try? fileManager.attributesOfItem(atPath: manifestURL.path))?[.modificationDate] as? Date
            guard Self.shouldReclaimOrphanDirectory(manifestModificationDate: manifestModified) else { continue }
            ShelfLog.info(.downloads, "Removing orphaned download directory: \(entry.lastPathComponent)")
            try? fileManager.removeItem(at: entry)
        }
    }

    /// P3-1 (third-pass review, 14 Aug 2026): the pure "is this manifest old enough to
    /// treat as abandoned" decision, split out of `sweepOrphanedDownloadDirectories`
    /// specifically so it can be unit-tested without touching the real filesystem or
    /// this class's instance state — see `DownloadOrphanSweepTests`. The `known`/
    /// `liveTaskDirNames` exclusions above this call are simple `Set` membership checks
    /// already covered by inspection; this is the one piece of logic in the sweep that
    /// actually has a decision boundary (the grace period) worth a real test.
    ///
    /// `nil` (no manifest at all) is always reclaimable — the only case that produces a
    /// directory with no manifest is a manifest write that itself failed, which
    /// `enqueueDownload` already treats as a failed download and cleans up after
    /// itself; anything found here with no manifest is stale by construction, not
    /// merely "recent."
    static func shouldReclaimOrphanDirectory(manifestModificationDate: Date?, now: Date = Date()) -> Bool {
        guard let manifestModificationDate else { return true }
        return now.timeIntervalSince(manifestModificationDate) >= recentManifestGracePeriod
    }

    /// Cancel every in-flight download. Called on account switch / logout so a retry
    /// can't send the new account's token to the previous server's URL.
    func cancelAllActiveDownloads() {
        for itemId in Array(activeDownloads.keys) {
            cancelDownload(itemId: itemId)
        }
        // Batch 496 (REVIEW 2026-11-11 D2): the waiting books go too, so signing back in to
        // this account doesn't quietly start what this cancelled. Keyed by the scope the queue
        // was loaded for: the account-change caller runs after the active scope has moved on.
        if let scope = queueLoadedScope {
            UserDefaults.standard.removeObject(forKey: Self.downloadQueueKey(scope: scope))
        }
        downloadQueue = []
    }

    var formattedStorageUsed: String {
        ByteCountFormatter.string(fromByteCount: totalStorageBytes, countStyle: .file)
    }

    var formattedSignedOutScopesStorage: String {
        ByteCountFormatter.string(fromByteCount: signedOutScopesStorageBytes, countStyle: .file)
    }

    /// Walks each signed-out scope's download tree off the main thread. The caller
    /// supplies the scopes (`AuthViewModel.signedOutServerScopeKeys`), since which
    /// scopes are "signed out" depends on the saved-account list `AuthViewModel` holds.
    func measureSignedOutScopes(_ scopes: Set<String>) {
        // Critique 2026-10-06 (polish): a newer call wins. Without the generation check an
        // older walk finishing late (e.g. the one started before Remove) could put the
        // freed bytes back on screen.
        signedOutMeasureGeneration += 1
        let generation = signedOutMeasureGeneration
        guard !scopes.isEmpty else { signedOutScopesStorageBytes = 0; return }
        let roots = scopes.map { downloadsRoot(scopeKey: $0) }
        Task.detached(priority: .utility) {
            let bytes = roots.reduce(Int64(0)) { $0 + Self.diskUsage(of: $1) }
            await MainActor.run { [weak self] in
                guard let self, self.signedOutMeasureGeneration == generation else { return }
                self.signedOutScopesStorageBytes = bytes
            }
        }
    }

    /// How soon a screen-appearance-triggered `refreshStorageUsed()` call may re-walk
    /// after the previous one started. Callers that know disk state actually changed
    /// (a download finishing, a removal, an account switch — see each call site's own
    /// comment) pass `force: true` and bypass this entirely.
    private static let storageWalkMinimumInterval: TimeInterval = 10

    /// Recomputes `totalStorageBytes` (and `otherScopesStorageBytes`, and
    /// `itemStorageBytes`) off the calling thread. Call on view appear and after
    /// anything that changes what's on disk (a download finishing, removal,
    /// remove-all, deleting an account's scope).
    ///
    /// `force` bypasses the throttle below (see `shouldStartStorageWalk`): pass `true`
    /// from any call site where disk state just changed and the walk must run to stay
    /// correct (every mutation call site in this file does this). Leave it `false` (the
    /// default) at "screen appeared" call sites (`DownloadsView`/`DownloadsSettingsView`'s
    /// root `.task`s, and `bootstrapIfNeeded()`'s launch-time call), where a walk that
    /// already ran moments ago for the same reason would be redundant.
    func refreshStorageUsed(force: Bool = false) {
        let now = Date()
        guard Self.shouldStartStorageWalk(
            lastStartedAt: lastStorageWalkStartedAt, now: now, force: force,
            minimumInterval: Self.storageWalkMinimumInterval
        ) else { return }
        lastStorageWalkStartedAt = now
        let root = downloadsRoot()
        // Fix 5 (REVIEW-2026-09-09.md): the parent of every scope, walked in the same
        // detached task so the "other accounts" figure costs one extra off-main walk on
        // the same schedule rather than a second refresh path of its own.
        let accountsRoot = applicationSupportDownloadsRoot().appendingPathComponent("accounts", isDirectory: true)
        // Snapshot the current scope's known item ids before hopping off-main: the
        // detached walk below needs this set to attribute each file it finds to the
        // item-id subdirectory it lives under (the same convention
        // `downloadDirectory(for:)` uses when writing), and `downloadedItems` is
        // main-actor state that can't be touched from the detached task itself.
        let knownItemIds = downloadedItems
        // `.detached`, not a plain `Task { }`: since this method is now main-actor
        // isolated, a plain `Task { }` created here would inherit the main actor and
        // run the (potentially large) recursive disk walk below on the main thread —
        // exactly the synchronous-disk-walk-on-main regression this method's doc
        // comment says it exists to avoid. `.detached` guarantees the walk itself runs
        // off-main; only the final assignment hops back via `MainActor.run`.
        Task.detached(priority: .utility) {
            let (bytes, perItem) = Self.diskUsageByItem(of: root, knownItemIds: knownItemIds)
            let allScopes = Self.diskUsage(of: accountsRoot)
            // The current scope lives inside `accounts/`, so it's already counted in
            // `allScopes` — subtract rather than walk the siblings individually.
            let others = max(0, allScopes - bytes)
            await MainActor.run { [weak self] in
                self?.totalStorageBytes = bytes
                self?.otherScopesStorageBytes = others
                self?.itemStorageBytes = perItem
                self?.enforceStorageCap()   // Batch 499 (F21): sizes are known now
            }
        }
    }

    /// Pure decision behind `refreshStorageUsed()`'s throttle, extracted per this
    /// project's "extract the decision, test the decision" precedent (same as
    /// `shouldReclaimOrphanDirectory`) so the interval math is pinned by a test rather
    /// than only exercised by whichever screens happen to appear in what order during
    /// manual testing. `force` always short-circuits to `true`: a caller that knows disk
    /// state changed must never be silently skipped just because a screen-appearance
    /// walk happened to run moments ago.
    nonisolated static func shouldStartStorageWalk(
        lastStartedAt: Date?, now: Date, force: Bool, minimumInterval: TimeInterval
    ) -> Bool {
        guard !force else { return true }
        guard let lastStartedAt else { return true }
        return now.timeIntervalSince(lastStartedAt) >= minimumInterval
    }

    nonisolated static func diskUsage(of root: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    /// Like `diskUsage(of:)`, but also attributes each file's size to the item-id
    /// subdirectory it lives directly under — building the per-item byte counts
    /// alongside the same total, in the same single pass over `root`, rather than a
    /// second recursive walk. `knownItemIds` is the current scope's `downloadedItems`
    /// as of when the walk started (see `refreshStorageUsed()`'s snapshot above).
    ///
    /// The reverse mapping from an on-disk directory name back to an item id can't be
    /// derived by undoing `sanitizedPathComponent(_:)` (its hash-collision fallback
    /// isn't reversible), so this instead builds the forward mapping once — item id ->
    /// sanitized directory name, the exact same function `downloadDirectory(for:)` uses
    /// to write there — for every id already known to be downloaded, then looks each
    /// directory name up in that table while it walks. A directory that doesn't match
    /// any known item (one still downloading, a failed download's leftovers, or an
    /// orphan awaiting the next sweep) still counts toward `total` but is simply
    /// unattributed — `DownloadsView` only ever looks this dictionary up for items it
    /// already knows are downloaded, so there's no row that would want that entry.
    private nonisolated static func diskUsageByItem(
        of root: URL,
        knownItemIds: Set<String>
    ) -> (total: Int64, perItem: [String: Int64]) {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else {
            return (0, [:])
        }
        var dirNameToItemId: [String: String] = [:]
        dirNameToItemId.reserveCapacity(knownItemIds.count)
        for itemId in knownItemIds {
            dirNameToItemId[DownloadPaths.sanitizedPathComponent(itemId)] = itemId
        }
        let rootPath = root.standardizedFileURL.path
        var total: Int64 = 0
        var perItem: [String: Int64] = [:]
        for case let fileURL as URL in enumerator {
            guard let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }
            let bytes = Int64(size)
            total += bytes
            let path = fileURL.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let relative = path.dropFirst(rootPath.count + 1)
            guard let dirName = relative.split(separator: "/", maxSplits: 1).first,
                  let itemId = dirNameToItemId[String(dirName)] else { continue }
            perItem[itemId, default: 0] += bytes
        }
        return (total, perItem)
    }

    func isDownloaded(itemId: String) -> Bool {
        downloadedItems.contains(itemId)
    }

    func isDownloading(itemId: String) -> Bool {
        activeDownloads[itemId] != nil
    }

    func progress(for itemId: String) -> Double {
        activeDownloads[itemId]?.progress ?? 0
    }
}
