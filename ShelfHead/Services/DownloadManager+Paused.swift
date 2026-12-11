// Persisting paused downloads' resume data across relaunches, and restoring them.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Persisted paused downloads

    private nonisolated func pausedResumeDir() -> URL { pausedResumeDir(scopeKey: currentScopeKey()) }
    /// S5 (REVIEW_2026-08-20_UI_SECURITY.md): scoped variant used by
    /// `deleteAllPersistedPausedResumeBlobs(scopeKey:)` below, which needs to sweep an
    /// account that isn't necessarily the currently-active one (e.g. a saved account row
    /// being removed in Settings while a different account is signed in).
    private nonisolated func pausedResumeDir(scopeKey: String) -> URL {
        downloadsRoot(scopeKey: scopeKey).appendingPathComponent(".paused")
    }
    nonisolated func pausedResumeFile(key: String) -> URL {
        // SEC-1: sanitize the itemId component of "itemId|trackIndex" the same way
        // `downloadDirectory(for:)` sanitizes it — this previously built its filename
        // straight from the raw, unsanitized key, inconsistent with every other
        // download-related path in this file, and a `.`/`..`/`/`-containing id would
        // sanitize safely for the download directory but not for this one. (The
        // in-memory `pausedResumeData` cache key elsewhere in this file stays the raw,
        // un-sanitized itemId — only this on-disk filename needs to change — so a
        // pathological id whose sanitized form differs from its raw form would fail to
        // round-trip its resume data across a relaunch. Audiobookshelf ids are UUIDs in
        // practice, so `sanitizedPathComponent` is the identity function here and this
        // never bites; the resume-data round trip degrading to "restart this track
        // from scratch" for a hostile id is an acceptable trade for closing the actual
        // traversal.)
        let parts = key.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let filename = parts.count == 2
            ? "\(sanitizedPathComponent(parts[0]))__\(parts[1])"
            : sanitizedPathComponent(key)
        return pausedResumeDir().appendingPathComponent(filename + ".resume")
    }
    private nonisolated func loadPausedItems() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: pausedItemsKey()) ?? [])
    }
    nonisolated func markPaused(_ itemId: String, _ paused: Bool) {
        var set = loadPausedItems()
        if paused { set.insert(itemId) } else { set.remove(itemId) }
        UserDefaults.standard.set(Array(set), forKey: pausedItemsKey())
    }
    nonisolated func persistPausedResume(key: String, data: Data) {
        try? fileManager.createDirectory(at: pausedResumeDir(), withIntermediateDirectories: true)
        let file = pausedResumeFile(key: key)
        // Item 9 (REVIEW-2026-09-09-REMAINING.md): `.atomic`, matching `writeManifest` and
        // the cover write — this was the one store in this file that wrote in place. A
        // resume blob is written from `cancel(byProducingResumeData:)`'s callback, i.e.
        // exactly when the app is being backgrounded or suspended, which is precisely when
        // a non-atomic write can be cut short. A truncated blob is not inert: it is
        // restored on the next launch and handed to `downloadTask(withResumeData:)`, which
        // then throws or silently restarts the track from zero. `.atomic` means the file
        // at `file` is either the previous blob or the complete new one, never a prefix.
        // (`shouldUseResumeBlob` below is the read-side half of the same fix, for blobs
        // truncated by anything an atomic rename can't cover — a full disk, a filesystem
        // corruption, a blob written by a build from before this fix.)
        try? data.write(to: file, options: .atomic)
        // This resume-data blob is opaque system data, but it embeds the original
        // request — including the Authorization header — so it deserves the same
        // protection as the audio/manifest files it'll eventually help reconstruct.
        // (Applied after the write: `.atomic` replaces the file via a rename, so an
        // attribute set on a pre-existing file at this path wouldn't survive it.)
        protectDownloadedFile(at: file)
    }

    /// Whether a `URLSessionDownloadTask` resume blob is safe to hand to
    /// `downloadSession.downloadTask(withResumeData:)`.
    ///
    /// Item 9 (REVIEW-2026-09-09-REMAINING.md). Resume data is documented as opaque, but
    /// on every shipping Apple platform it is a serialized property list (a binary
    /// `bplist00` today; XML historically) whose keys name the partially-downloaded temp
    /// file. That matters here because a bplist's object-offset table and trailer live at
    /// the *end* of the file: a blob truncated by an interrupted write parses as garbage
    /// rather than as a shorter-but-valid blob, and feeding it to
    /// `downloadTask(withResumeData:)` produces either an immediate
    /// `NSURLErrorCannotOpenFile`/`.dataLengthExceedsMaximum`-class failure or a task that
    /// quietly restarts from byte zero — in the first case burning a retry, in the second
    /// re-downloading the whole track while the UI claims it resumed.
    ///
    /// Deliberately strict: the blob must parse as a property list whose root is a
    /// **non-empty dictionary**, which is the shape `URLSession` resume data always has
    /// (`NSURLSessionResumeInfoVersion`, `NSURLSessionResumeCurrentRequest`,
    /// `NSURLSessionResumeInfoTempFileName`, …). Neither half of that is
    /// belt-and-braces, and both were established by probing the real serializer rather
    /// than assumed:
    ///
    /// * `PropertyListSerialization` also reads old-style OpenStep/ASCII plists, under
    ///   which a *single bare token* is a valid plist — so a one-byte torn write, or the
    ///   literal eight bytes `bplist00`, parse happily as the **string** they spell. A
    ///   parse-only check would therefore wave through the most badly truncated blobs of
    ///   all. Requiring a dictionary root rejects those.
    /// * That same parser treats input consisting only of whitespace as an **empty**
    ///   dictionary, so `!isEmpty` on the parsed dictionary is what rejects a blob whose
    ///   bytes survived but whose contents didn't. An empty dictionary would in any case
    ///   be useless to `downloadTask(withResumeData:)`.
    ///
    /// Both binary and XML encodings still pass, and every prefix of a realistically
    /// shaped resume blob is rejected.
    ///
    /// The cost of a false negative is bounded and correct — the callers all fall back to
    /// re-requesting the track from `trackURLs`, which is what happens today whenever no
    /// resume data was produced at all — so the worst case is re-downloading one track,
    /// never a wrong or missing file. The cost of a false positive is the bug above.
    ///
    /// Pure and `static` so it can be unit-tested without disk or instance state — same
    /// precedent as `shouldReclaimOrphanDirectory` / `failureAction`; see
    /// `DownloadResumeBlobTests`.
    nonisolated static func shouldUseResumeBlob(_ data: Data?) -> Bool {
        guard let data, !data.isEmpty else { return false }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dictionary = plist as? [String: Any] else {
            return false
        }
        return !dictionary.isEmpty
    }
    nonisolated func deletePersistedPausedResume(forItem itemId: String) {
        guard let files = try? fileManager.contentsOfDirectory(at: pausedResumeDir(), includingPropertiesForKeys: nil) else { return }
        // Matches the sanitized filename `pausedResumeFile(key:)` above now writes.
        let prefix = sanitizedPathComponent(itemId) + "__"
        for f in files where f.lastPathComponent.hasPrefix(prefix) { try? fileManager.removeItem(at: f) }
    }

    /// S5 (REVIEW_2026-08-20_UI_SECURITY.md): deletes every persisted `.resume` blob for
    /// `scopeKey` — not just one item's, the way `deletePersistedPausedResume(forItem:)`
    /// above does on a per-item cancel. Each blob embeds its original download request,
    /// including the `Authorization` header (see `persistPausedResume`'s own comment), so
    /// leaving them behind after a sign-out or a token rotation means an old bearer value
    /// is still sitting on disk — Data-Protected, but outside the Keychain — after the app
    /// itself no longer considers it current.
    ///
    /// Call sites: `AuthViewModel.tearDownAccountScopedState(reason:)` — the one routine
    /// sign-out, account switch and account removal now share (Fix 5,
    /// REVIEW-2026-09-09.md) — which passes the still-active `currentScopeKey()` for
    /// sign-out and switch (it runs before `AuthStore.shared.clear()` changes what that
    /// resolves to) and an explicit scope key for the account row being removed, which
    /// may not be the currently-active one (mirrors why
    /// `DownloadManager.scopeKey(serverURL:accountId:)` is `static`). Also
    /// `AudiobookshelfAPI.performRefresh()` (the OIDC/refresh-token rotation path).
    nonisolated func deleteAllPersistedPausedResumeBlobs(scopeKey: String) {
        let dir = pausedResumeDir(scopeKey: scopeKey)
        guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "resume" { try? fileManager.removeItem(at: f) }
    }

    /// Restore paused downloads across relaunch: reload their captured resume data and
    /// rebuild paused entries (from the on-disk manifest) so they show as paused and can
    /// be resumed, instead of being silently lost when the app process is killed.
    func restorePausedDownloads() {
        let paused = loadPausedItems()
        guard !paused.isEmpty else { return }
        if let files = try? fileManager.contentsOfDirectory(at: pausedResumeDir(), includingPropertiesForKeys: nil) {
            for f in files where f.pathExtension == "resume" {
                let key = f.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "__", with: "|")
                let data = try? Data(contentsOf: f)
                // Item 9 (REVIEW-2026-09-09-REMAINING.md): validate before caching. A
                // truncated blob (written non-atomically by a build from before the
                // `.atomic` fix above, or by a write that ran out of disk) would otherwise
                // be restored here and fed straight to `downloadTask(withResumeData:)`.
                // Delete it too, so the next launch doesn't re-read the same bad file:
                // dropping it is not data loss, `resumeDownload` just re-requests the
                // track from `trackURLs` exactly as it does when no resume data existed.
                guard Self.shouldUseResumeBlob(data), let data else {
                    ShelfLog.info(.downloads, "Discarding unusable paused-resume blob for \(key); the track will restart instead.")
                    try? fileManager.removeItem(at: f)
                    continue
                }
                withCacheLock { pausedResumeData[key] = data }
            }
        }
        for itemId in paused {
            guard !isDownloaded(itemId: itemId), let manifest = manifest(for: itemId) else {
                markPaused(itemId, false); continue
            }
            let total = manifest.tracks.count
            let task = DownloadTask(itemId: itemId, title: manifest.title)
            task.isPaused = true
            task.progress = total > 0 ? Double(completedTrackCount(itemId: itemId)) / Double(total) : 0
            activeDownloads[itemId] = task
        }
    }

    /// Touch the session so it's recreated (and reconnects to outstanding tasks)
    /// on launch and when the system delivers background events. Also runs the
    /// one-time main-actor bootstrap that used to live in `init()` — see
    /// `bootstrapIfNeeded()`'s comment. Called from `ShelfHeadApp.init()` on every
    /// launch (main actor), and again from `AppDelegate`'s background-session-relaunch
    /// handler (also always main-thread, per `UIApplicationDelegate`'s contract) —
    /// `bootstrapIfNeeded()`'s guard makes the second call a no-op.
    func ensureSessionReady() {
        _ = downloadSession
        bootstrapIfNeeded()
        installQueueObserversIfNeeded()   // Batch 496 (D2)
        // Batch 406: the one Live Activity hook. Runs at launch, on a background-session
        // relaunch and from background refresh; from then on the controller follows
        // `activeDownloads`/`downloadedItems`/`failedDownloads` itself (start, progress,
        // pause, cancel, finish, fail), so no other path in this file needs a call.
        LiveActivityController.shared.observeDownloads(of: self)
    }
}
