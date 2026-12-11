// Account/server scoping: scope keys, scheme adoption, scoped defaults keys, paths, reload and migration.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Storage (account/server scoped)

    /// Filesystem/pipe-safe key for the active (server + user) scope. `"unscoped"` until an
    /// account is configured — reloadForActiveScope() re-reads once it is.
    // `nonisolated`: pure computation over external singletons (`AuthStore`,
    // `AccountStore`), no main-actor state — called synchronously from
    // `DownloadSessionDelegate.isForeignScope` on the background delegate queue, as
    // well as from every path/key helper below.
    nonisolated func currentScopeKey() -> String {
        let server = AuthStore.shared.serverURL
        let live = server.isEmpty ? nil : Self.scopeKey(serverURL: server, accountId: AccountStore.currentAccountId ?? "unknown")
        return Self.resolveScopeKey(liveKey: live,
                                    lastActiveKey: UserDefaults.standard.string(forKey: Self.lastActiveScopeDefaultsKey))
    }

    /// The scope `reloadForActiveScope()` last loaded for a signed-in account, removed when
    /// a reload finds nobody signed in.
    nonisolated static let lastActiveScopeDefaultsKey = "shelfhead_lastActiveDownloadScope"

    /// Review finding High 1/2 (30 October 2026): `AuthStore` is in memory only and is
    /// seeded by `ContentView.task` or `configureFromKeychainIfNeeded`. A headless launch
    /// (background URLSession relaunch, BG refresh) bootstraps downloads before either runs,
    /// so the scope used to read `"unscoped"`: every finished track was cancelled as foreign
    /// and the downloaded-items list was loaded (and could be saved) under the wrong key.
    /// The live server/account wins; until it's known, the last signed-in scope stands in.
    nonisolated static func resolveScopeKey(liveKey: String?, lastActiveKey: String?) -> String {
        if let liveKey { return liveKey }
        if let lastActiveKey, !lastActiveKey.isEmpty { return lastActiveKey }
        return "unscoped"
    }

    // MARK: Batch 509: adopting the other scheme's scope (http <-> https)

    /// Serialises the adoption decision and its write, so a sign-in and a reload racing each
    /// other can't both decide (they would decide the same thing, but one write is cleaner).
    private nonisolated static let scopeAdoptionLock = NSLock()

    /// Batch 509 (HANDOFF "Known limits", http -> https): the raw scope key includes the
    /// scheme, so an account signed out over http and signed back in over https got its id
    /// back but not its downloads, queued progress, transcripts or anything else keyed by
    /// scope. This records an alias from the new raw key to the old scope
    /// (`ScopeAliases`, followed by `DownloadPaths.scopeKey`) when
    /// `DownloadPaths.siblingSchemeAdoption` says it is the same account on the same server
    /// and the new key holds nothing yet.
    ///
    /// Nothing is moved, renamed or deleted, so there is no half-finished state: the alias is
    /// one `UserDefaults` write, before which the new key is used and after which the old one
    /// is. Idempotent (an existing alias is never replaced). Background transfers keep working:
    /// their task descriptions carry the old scope, which becomes the current one, and an
    /// adoption is declined while the new key has any download folder, queue, paused or failed
    /// record, which is what any transfer started under it leaves behind first.
    ///
    /// Called by `AccountStore.upsert` on every sign-in (before anything is written under the
    /// new key) and at the top of `bootstrapIfNeeded` / `reloadForActiveScope` for the
    /// current account (which repairs an install that already signed in over the other
    /// scheme with an earlier build). Returns whether an alias was written.
    @discardableResult
    nonisolated func adoptSiblingSchemeScopeIfNeeded(serverURL: String, accountId: String) -> Bool {
        guard !serverURL.isEmpty, !accountId.isEmpty, accountId != "unknown" else { return false }
        Self.scopeAdoptionLock.lock()
        defer { Self.scopeAdoptionLock.unlock() }
        let aliases = ScopeAliases.all()
        let raw = DownloadPaths.rawScopeKey(serverURL: serverURL, accountId: accountId)
        // Cheap exit for every ordinary call (already decided).
        guard aliases[raw] == nil else { return false }
        // Only scopes made for this account id are worth a disk check.
        let candidateKeys = Set(existingScopeDirectoryNames()).union(AccountStore.retainedScopeKeys())
            .filter { $0 != raw && DownloadPaths.decodeScopeKey($0)?.accountId == accountId }
        guard !candidateKeys.isEmpty else { return false }
        let candidates = candidateKeys.sorted().map {
            DownloadPaths.ScopeCandidate(key: $0, hasData: scopeHasDownloadData($0))
        }
        let decision = DownloadPaths.siblingSchemeAdoption(
            serverURL: serverURL, accountId: accountId,
            currentHasData: scopeHasDownloadData(raw),
            candidates: candidates, aliases: aliases)
        switch decision {
        case .keep(let reason):
            if reason == .currentScopeHasData || reason == .ambiguous {
                ShelfLog.info(.storage, "Kept separate download scopes for this server under two schemes (\(reason)).")
            }
            return false
        case .adopt(let rawKey, let target):
            guard ScopeAliases.add(raw: rawKey, target: target) else { return false }
            ShelfLog.info(.storage, "Adopted this account's download scope from the server's other address scheme.")
            // Anything queued under the raw key before the alias (only possible on an install
            // that signed in over the new scheme with an earlier build) follows it, so it is
            // drained to the server instead of ageing out unseen. Collisions keep the newer
            // entry, the queues' own rule.
            Task.detached {
                await PendingProgressQueue.shared.rescope(from: rawKey, to: target)
                await OfflineListeningStore.shared.rescope(from: rawKey, to: target)
                await PendingBookmarkQueue.shared.rescope(from: rawKey, to: target)
            }
            return true
        }
    }

    /// The current account, for the bootstrap/reload call sites.
    nonisolated func adoptSiblingSchemeScopeForCurrentAccountIfNeeded() {
        let server = AuthStore.shared.serverURL
        guard !server.isEmpty, let accountId = AccountStore.currentAccountId else { return }
        adoptSiblingSchemeScopeIfNeeded(serverURL: server, accountId: accountId)
    }

    /// Batch 509: whether anything a download leaves behind is stored under `scope`: an item
    /// folder (any non-hidden entry) or a paused resume blob on disk, in the current or the
    /// pre-Application Support location, or a downloaded/queued/paused/failed/pinned record
    /// in `UserDefaults`. Errs towards `true`: a record whose shape can't be read counts as
    /// data, since saying "has data" only ever keeps things as they are.
    nonisolated func scopeHasDownloadData(_ scope: String) -> Bool {
        let defaults = UserDefaults.standard
        if let paused = defaults.stringArray(forKey: Self.pausedItemsKey(scope: scope)), !paused.isEmpty { return true }
        for key in [Self.downloadedItemsKey(scope: scope), Self.downloadQueueKey(scope: scope),
                    Self.failedDownloadsKey(scope: scope), Self.keepDownloadedKey(scope: scope)] {
            guard let data = defaults.data(forKey: key) else { continue }
            if Self.jsonCollectionHasContent(data) { return true }
        }
        let roots = [downloadsRoot(scopeKey: scope), legacyDownloadsRoot().appendingPathComponent("accounts/\(scope)")]
        for root in roots {
            let entries = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
            if entries.contains(where: { !$0.hasPrefix(".") }) { return true }
            let paused = (try? fileManager.contentsOfDirectory(atPath: root.appendingPathComponent(".paused").path)) ?? []
            if paused.contains(where: { !$0.hasPrefix(".") }) { return true }
        }
        return false
    }

    /// Batch 509: whether a stored JSON array/dictionary has anything in it. Anything that
    /// isn't an empty array or dictionary counts as content. Pure.
    nonisolated static func jsonCollectionHasContent(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return true }
        if let array = object as? [Any] { return !array.isEmpty }
        if let dictionary = object as? [String: Any] { return !dictionary.isEmpty }
        return true
    }

    /// Static so callers that don't have this scope active (e.g. `AccountStore.remove`,
    /// deleting an account that isn't the current one) can still compute the same key
    /// `currentScopeKey()` would produce for an arbitrary server/account pair.
    /// `nonisolated`: static members of a `@MainActor` type are main-actor-isolated by
    /// default too; this is pure string manipulation, safe to call from anywhere.
    nonisolated static func scopeKey(serverURL: String, accountId: String) -> String {
        // §8 decomposition (REVIEW_2026-08-12.md): pure string logic moved to
        // `DownloadPaths` — see that type's doc comment. Signature unchanged.
        DownloadPaths.scopeKey(serverURL: serverURL, accountId: accountId)
    }

    // MARK: Scoped `UserDefaults` keys (one source of truth)

    /// Every `UserDefaults.standard` key this class writes per download scope, derived in
    /// exactly one place.
    ///
    /// Fix 5 (REVIEW-2026-09-09.md): `purgeScopedDefaults` below used to spell its two
    /// keys out as string literals, independently of the functions that *write* them — so
    /// when `shelfhead_failedDownloads.<scope>` was added later, account deletion never
    /// learned to purge it and the removed account's failed-download records (including
    /// book titles) stayed in `UserDefaults` forever. That's exactly the unbounded
    /// per-account key growth this purge exists to prevent. Every builder below and the
    /// purge now read this one list, so a new scoped key can't be added without the purge
    /// picking it up automatically.
    nonisolated static func scopedDefaultsKeys(scope: String) -> [String] {
        [
            downloadedItemsKey(scope: scope),
            pausedItemsKey(scope: scope),
            failedDownloadsKey(scope: scope),
            userRemovedItemsKey(scope: scope),
            applicationSupportMigrationKey(scope: scope),
            downloadQueueKey(scope: scope),
            keepDownloadedKey(scope: scope)   // Batch 499 (F21)
        ]
    }

    /// Batch 499 (F21): the pinned ("Keep Downloaded") ids, `Set<String>` as JSON.
    nonisolated static func keepDownloadedKey(scope: String) -> String { "shelfhead_keepDownloaded.\(scope)" }

    /// Batch 496 (REVIEW 2026-11-11 D2): the download queue's order and per-book flags
    /// (`[DownloadQueueRecord]` as JSON), so it survives a relaunch.
    nonisolated static func downloadQueueKey(scope: String) -> String { "shelfhead_downloadQueue.\(scope)" }

    nonisolated static func downloadedItemsKey(scope: String) -> String { "shelfhead_downloadedItems.\(scope)" }
    nonisolated static func pausedItemsKey(scope: String) -> String { "shelfhead_pausedDownloads.\(scope)" }
    nonisolated static func failedDownloadsKey(scope: String) -> String { "shelfhead_failedDownloads.\(scope)" }
    /// Review Low (auto-download, 30 October 2026): ids the user deliberately removed, so
    /// auto-download doesn't quietly fetch them again.
    nonisolated static func userRemovedItemsKey(scope: String) -> String { "shelfhead_userRemovedDownloads.\(scope)" }
    /// The one-shot "this scope's downloads have been moved to Application Support" flag
    /// (see `migrateDownloadsToApplicationSupportIfNeeded()`). Included in the purge list
    /// because it's per-scope too: keeping it after the account is gone serves no purpose,
    /// and re-adding the same server+account later should re-run the (now no-op) migration
    /// rather than trust a flag left over from a deleted account.
    nonisolated static func applicationSupportMigrationKey(scope: String) -> String {
        "shelfhead_downloadsMigratedToAppSupport.\(scope)"
    }

    /// Removes the scoped `UserDefaults` entries for an account that's being deleted
    /// entirely (not just switched away from). Without this, every account ever added
    /// leaves permanent `shelfhead_downloadedItems.*`/`shelfhead_pausedDownloads.*`/
    /// `shelfhead_failedDownloads.*` keys behind in `UserDefaults.standard` — unbounded
    /// growth over the life of the app.
    /// `nonisolated`: called by `AccountStore` during account deletion, no main-actor
    /// state touched.
    nonisolated static func purgeScopedDefaults(serverURL: String, accountId: String) {
        let scope = scopeKey(serverURL: serverURL, accountId: accountId)
        for key in scopedDefaultsKeys(scope: scope) {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Legacy (pre-3.1) unscoped root: `Documents/ShelfHead/Downloads`.
    private nonisolated func legacyDownloadsRoot() -> URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShelfHead/Downloads")
    }

    /// Housekeeping batch (REVIEW_2026-08-12.md, §10 "files to change" table + item 15 of
    /// the fix sequencing): the *current* (post-3.1, pre-this-fix) scoped root also lived
    /// under `Documents` — `Documents/ShelfHead/Downloads/accounts/<scope>`. That's the
    /// wrong directory per Apple's Data Storage Guidelines: downloaded audio/covers/
    /// manifests are re-downloadable from the user's own server, not user-generated
    /// content, so they belong under `Library/Application Support`, not `Documents`
    /// (`Documents` is for content the user created and would expect to find via the
    /// Files app / iTunes file sharing — one `UIFileSharingEnabled` plist key away from
    /// exposing every downloaded audiobook there, which this app deliberately doesn't
    /// enable, but the directory choice should be correct on its own regardless).
    /// `legacyScopedDownloadsRoot()` — the *previous* value `downloadsRoot()` returned,
    /// kept only as the source side of `migrateDownloadsToApplicationSupportIfNeeded()`
    /// below, exactly mirroring how `legacyDownloadsRoot()` above is kept only for the
    /// unscoped→scoped migration it feeds.
    private nonisolated func legacyScopedDownloadsRoot() -> URL {
        legacyDownloadsRoot().appendingPathComponent("accounts/\(currentScopeKey())")
    }

    /// New base: `Library/Application Support/ShelfHead/Downloads`. Still gets
    /// `excludeFromBackup`/`protectDownloadedFile` applied by `reloadForActiveScope()`
    /// exactly as before — `Application Support`, like `Documents`, is included in
    /// backups by default, so the exclusion is still required, just on the corrected
    /// base directory.
    nonisolated func applicationSupportDownloadsRoot() -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShelfHead/Downloads")
    }

    /// Marks a directory excluded from iCloud/iTunes-Finder backups. The exclusion is
    /// recursive (applies to everything already inside, and anything added later), so
    /// it only needs to be (re-)applied to the root, not per file. Downloaded audio can
    /// be tens of GB and is trivially re-downloadable from the user's own server, so
    /// backing it up wastes the user's iCloud storage and risks App Review rejection
    /// under the iOS Data Storage Guidelines.
    nonisolated func excludeFromBackup(_ directory: URL) {
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Applies `.completeUntilFirstUserAuthentication` file-protection to a downloaded
    /// file (or directory), rather than leaving it on whatever iOS's implicit default
    /// happens to be. That class is a deliberate middle ground, not the strictest
    /// option: `.complete` would make the file unreadable the instant the device locks,
    /// which would silently kill lock-screen/background audio playback mid-book — a
    /// regression far worse than the threat being mitigated.
    /// `.completeUntilFirstUserAuthentication` still blocks access before the *first*
    /// unlock since boot
    /// (so a downloaded audiobook can't be pulled off a freshly-booted, still-locked
    /// phone) while staying readable for the rest of the device's uptime, including
    /// while locked later — which is exactly what background playback needs. Safe to
    /// call on a path that doesn't exist yet (a `try?`, matching this file's existing
    /// tolerance for best-effort filesystem attribute calls); callers apply it after
    /// the file/directory in question actually exists on disk.
    nonisolated func protectDownloadedFile(at url: URL) {
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    /// Scoped root: `Application Support/ShelfHead/Downloads/accounts/<scope>`. The
    /// `accounts` segment keeps scope folders unambiguous vs. legacy item-id folders
    /// during migration. Moved off `Documents` (see `applicationSupportDownloadsRoot()`'s
    /// doc comment) — every other download path (`downloadDirectory(for:)`,
    /// `pausedResumeDir()`, `localCoverURL`, `manifest(for:)`) derives from this one
    /// function, so correcting the base here is sufficient; nothing else needed to
    /// change its own path-building logic.
    nonisolated func downloadsRoot() -> URL {
        downloadsRoot(scopeKey: currentScopeKey())
    }

    /// S5 (REVIEW_2026-08-20_UI_SECURITY.md): scoped variant taking an explicit key
    /// rather than always reading `currentScopeKey()` — needed by
    /// `deleteAllPersistedPausedResumeBlobs(scopeKey:)` to target an account that isn't
    /// necessarily the one currently signed in.
    nonisolated func downloadsRoot(scopeKey: String) -> URL {
        applicationSupportDownloadsRoot().appendingPathComponent("accounts/\(scopeKey)")
    }

    // Not `private`: exercised directly by `DownloadPathsTests` (SEC-1) via
    // `@testable import`, which can't reach `private`/`fileprivate` declarations.
    nonisolated func downloadDirectory(for itemId: String) -> URL {
        // Audiobookshelf ids are UUIDs in practice, so this isn't exploitable via a
        // compromised server today — but the threat model this file adopts elsewhere
        // (a hostile server controls `LibraryItem.id` completely) is worth actually
        // closing, and hardening it is free. Every other download path
        // (`trackFileURL`, `localCoverURL`, etc.) derives from this function, so
        // sanitising once here covers all of them.
        let dir = downloadsRoot().appendingPathComponent(sanitizedPathComponent(itemId))
        // SEC-1: defense in depth on top of `sanitizedPathComponent`'s own guarantees
        // (below) — assert the result never actually resolves outside
        // `downloadsRoot()`, so a future change to the sanitiser (or a case it
        // doesn't anticipate) can't silently regress into a traversal instead of
        // being caught here. `standardizedFileURL` resolves any `.`/`..` components
        // before the comparison.
        let root = downloadsRoot().standardizedFileURL.path
        let resolved = dir.standardizedFileURL.path
        guard resolved == root || resolved.hasPrefix(root + "/") else {
            // Unreachable in practice given the sanitiser below, but fail safe to a
            // clearly-scoped fallback directory rather than ever returning a path
            // outside the downloads root.
            return downloadsRoot().appendingPathComponent("id_" + safeIdentifierHash(itemId))
        }
        return dir
    }

    /// Collapses a server-supplied id into something safe to use as a single path
    /// component: percent-encodes it, then also flattens any remaining `/` (which
    /// percent-encoding of `.urlPathAllowed` doesn't escape, since `/` is a valid path
    /// separator character for that character set) so it can't be read as multiple
    /// path segments (e.g. a crafted id containing `../`).
    ///
    /// SEC-1: `.` and `..` survive that flattening unchanged (`.urlPathAllowed`
    /// explicitly permits `.` unescaped, and neither string contains a `/` to begin
    /// with) — so `itemId == ".."` previously resolved to `downloadsRoot()`'s own
    /// parent directory, and `removeDownload(itemId: "..")` calling
    /// `fileManager.removeItem(at:)` on the result deleted **every account's**
    /// downloads; `itemId == "."` resolved to the scope root and wiped the current
    /// account's entire download folder plus its `.paused` resume state. Reject both
    /// explicitly (and, for completeness, an empty result) and fall back to a
    /// collision-resistant encoding of the raw id instead of ever returning something
    /// that could be interpreted as "here" or "up one level."
    nonisolated func sanitizedPathComponent(_ itemId: String) -> String {
        // §8 decomposition (REVIEW_2026-08-12.md): pure string logic moved to
        // `DownloadPaths` — see that type's doc comment (this is the exact SEC-1 fix,
        // now testable independent of `DownloadManager`/`FileManager`). Signature and
        // every call site (including `DownloadPathsTests.swift`) unchanged.
        DownloadPaths.sanitizedPathComponent(itemId)
    }

    /// Base64-encodes `value` into a string that's always safe as a single path
    /// component — used as `sanitizedPathComponent`'s fallback for an id that would
    /// otherwise sanitize to `.`, `..`, or empty. Not reversible-in-practice back to
    /// the original id (nor does anything need it to be); just collision-resistant and
    /// filesystem-safe.
    private nonisolated func safeIdentifierHash(_ value: String) -> String {
        // §8 decomposition: moved to `DownloadPaths`. Signature unchanged.
        DownloadPaths.safeIdentifierHash(value)
    }

    /// Percent-encodes a value for use as exactly one URL path segment — stricter than
    /// the shared `percentEncodedPathComponent` (Extensions.swift), which uses
    /// `.urlPathAllowed` and (as the comment on `sanitizedPathComponent` above notes)
    /// deliberately leaves `/` un-escaped, since that helper is meant for building a
    /// path that's *allowed* to span multiple segments. The audio-download URL built
    /// from this (`.../file/<ino>/download`) substitutes a server-supplied `item.id`
    /// and `ino` into what must stay a single segment each — an id or ino containing
    /// `/` (or `../`) must be escaped, not read as a path separator, or a
    /// compromised/malicious server response could point the request somewhere other
    /// than the intended `/file/<ino>/download` endpoint. Removing `/` from the
    /// allowed set (vs. reusing `.urlPathAllowed` as-is) is the only difference.
    nonisolated func strictPathComponentEncode(_ value: String) -> String {
        // §8 decomposition: moved to `DownloadPaths`. Signature unchanged.
        DownloadPaths.strictPathComponentEncode(value)
    }

    // The active scope's keys, all three built from `scopedDefaultsKeys(scope:)`'s
    // builders rather than their own literals — see that function's doc comment.
    private nonisolated func downloadedItemsKey() -> String { Self.downloadedItemsKey(scope: currentScopeKey()) }
    nonisolated func pausedItemsKey() -> String { Self.pausedItemsKey(scope: currentScopeKey()) }
    private nonisolated func userRemovedItemsKey() -> String { Self.userRemovedItemsKey(scope: currentScopeKey()) }

    /// Review Low (auto-download, 30 October 2026): per-scope set of items the user removed.
    nonisolated func loadUserRemovedItems() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: userRemovedItemsKey()) ?? [])
    }
    nonisolated func markUserRemoved(_ itemIds: Set<String>, _ removed: Bool) {
        guard !itemIds.isEmpty else { return }
        var set = loadUserRemovedItems()
        let updated = removed ? set.union(itemIds) : set.subtracting(itemIds)
        guard updated != set else { return }
        set = updated
        UserDefaults.standard.set(Array(set), forKey: userRemovedItemsKey())
    }

    /// Review Low (auto-download, 30 October 2026): whether an automatic flow may start this
    /// book. Skips books the user removed (until they download it by hand again) and books
    /// with a failed record (a retry is the user's call, not a loop).
    nonisolated static func shouldAutoDownload(itemId: String, isDownloaded: Bool, isDownloading: Bool,
                                               userRemoved: Set<String>, failed: Set<String>) -> Bool {
        !isDownloaded && !isDownloading && !userRemoved.contains(itemId) && !failed.contains(itemId)
    }

    /// Background-task description carries the scope so a task that completes after an
    /// account switch can be rejected rather than stored into the wrong account.
    nonisolated func taskDesc(itemId: String, track: Int) -> String { "\(currentScopeKey())|\(itemId)|\(track)" }

    /// Parse a task description ("scope|itemId|track", or legacy "itemId|track") into the
    /// in-memory cache identity (itemId, track).
    // `static` since it doesn't touch instance state — lets tests exercise this parsing
    // logic directly without instantiating `DownloadManager.shared` (which does real
    // filesystem/UserDefaults work in `init()`). `nonisolated` since it's also called
    // (as `Self.parseTaskKey`) from `cancelDownload`/`pauseDownload`'s `URLSession`
    // completion-handler closures, which run on a background queue.
    nonisolated static func parseTaskKey(_ desc: String?) -> (id: String, track: Int)? {
        guard let desc else { return nil }
        let p = desc.split(separator: "|").map(String.init)
        if p.count == 3, let t = Int(p[2]) { return (p[1], t) }
        if p.count == 2, let t = Int(p[1]) { return (p[0], t) }
        return nil
    }

    /// Reloads when the scope resolved since the last load (a headless launch that
    /// bootstrapped before the Keychain seed). BG refresh calls this after seeding.
    func reloadIfScopeChanged() {
        guard hasBootstrapped, loadedScopeKey != currentScopeKey() else { return }
        reloadForActiveScope()
    }

    func loadDownloadedItems() {
        loadedScopeKey = currentScopeKey()
        // Batch 499 (F21): this scope's pins, kept only while the item is still downloaded.
        if let data = UserDefaults.standard.data(forKey: Self.keepDownloadedKey(scope: currentScopeKey())),
           let kept = try? JSONDecoder().decode(Set<String>.self, from: data) {
            keptDownloads = kept
        } else {
            keptDownloads = []
        }
        if let data = UserDefaults.standard.data(forKey: downloadedItemsKey()),
           let items = try? JSONDecoder().decode(Set<String>.self, from: data) {
            downloadedItems = items
        } else {
            downloadedItems = []   // nothing for this scope — don't keep the previous account's set
        }
        // UI-9: this is the account-switch/bootstrap path, which reassigns
        // `downloadedItems` directly rather than going through `saveDownloadedItems()`.
        cachedDownloadedLibraryItems = nil
        // Item 10 (REVIEW-2026-09-09.md): seed the in-memory cover-presence set for this
        // scope. One stat per downloaded book, once per scope load (bootstrap / account
        // switch) — which is the entire point: it replaces one stat per cover per
        // `LibraryView.body` pass. Assigned as a whole set rather than inserted id by id
        // so Observation sees a single change, not N.
        itemsWithLocalCover = Set(
            downloadedItems.filter { fileManager.fileExists(atPath: coverFileURL(for: $0).path) }
        )
    }

    func saveDownloadedItems() {
        guard loadedScopeKey == currentScopeKey() else {
            ShelfLog.info(.downloads, "Skipped saving downloaded items: scope changed since they were loaded.")
            return
        }
        if let data = try? JSONEncoder().encode(downloadedItems) {
            UserDefaults.standard.set(data, forKey: downloadedItemsKey())
        }
        // UI-9: every real mutation of `downloadedItems` (add, remove, remove-all)
        // already calls this immediately afterward, so invalidating the cache here
        // covers all of them in one place instead of at each call site individually.
        cachedDownloadedLibraryItems = nil
    }

    // MARK: - Scope reload + one-time migration

    private static let migratedKey = "shelfhead_downloadsMigratedToScoped"

    /// Reload downloaded/paused state for the currently-active account. Call after login
    /// and on account switch (the caller should also `cancelAllActiveDownloads()` first).
    func reloadForActiveScope() {
        // Batch 509: first, so every scope read below (and the remembered last-active scope)
        // already names the adopted scope when this account came back under the other scheme.
        adoptSiblingSchemeScopeForCurrentAccountIfNeeded()
        pendingProgressConflict = nil   // Review 6 Low (conflict across accounts)
        snoozedConflicts.removeAll()    // Polish pass (DL-6)
        lastRaisedConflicts.removeAll()
        // P3-4: bump before any synchronous state mutation below, so a reload that
        // starts later (even one that finishes its own synchronous section before
        // this one's async `adoptInFlightDownloads` completion fires) always wins —
        // see `reloadGeneration`'s doc comment on `bootstrapIfNeeded()`.
        reloadGeneration += 1
        let generation = reloadGeneration
        // High 1/2: remember this scope for headless launches (see `resolveScopeKey`).
        // Forget it when nobody is signed in, so a signed-out app doesn't keep the old one.
        if AuthStore.shared.serverURL.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.lastActiveScopeDefaultsKey)
        } else {
            UserDefaults.standard.set(currentScopeKey(), forKey: Self.lastActiveScopeDefaultsKey)
        }
        migrateLegacyDownloadsIfNeeded()
        migrateDownloadsToApplicationSupportIfNeeded()
        // Re-applied on every reload (login/switch/relaunch) — cheap, and it's how a
        // build that predates this fix gets existing downloads excluded from backup
        // without the user needing to redownload anything.
        try? fileManager.createDirectory(at: downloadsRoot(), withIntermediateDirectories: true)
        excludeFromBackup(downloadsRoot())
        // Same "re-applied on every reload, cheap, retroactively covers pre-fix
        // installs" reasoning as the backup exclusion just above, but for file
        // protection instead of iCloud backup.
        protectDownloadedFile(at: downloadsRoot())
        // Batch 496 (D2): the queue is rebuilt for the new scope once adoption finishes.
        queueRestored = false
        downloadQueue = []
        activeDownloads.removeAll()
        completedTracksCache.removeAll()
        lastProgressPublishAt.removeAll()
        withCacheLock {
            manifests.removeAll()
            lastProgressHopAt.removeAll()
        }
        // `loadDownloadedItems()` reseeds `itemsWithLocalCover` for the new scope (item
        // 10) — the previous account's cover flags must not survive a switch, for the
        // same reason its `downloadedItems` must not.
        loadDownloadedItems()
        loadFailedDownloads()
        migrateRawNamedDownloadFoldersIfNeeded()
        restorePausedDownloads()
        // NEW-1 (follow-up review, 14 Aug 2026): see `bootstrapIfNeeded()`'s comment —
        // same sequencing bug, same fix. `refreshStorageUsed()` moves into the
        // completion too, so it accounts for disk state *after* the sweep runs
        // rather than possibly-mid-sweep.
        adoptInFlightDownloads(generation: generation) { [weak self] liveTaskItemIds in
            self?.restoreQueue(liveTaskItemIds: liveTaskItemIds)   // Batch 496 (D2)
            self?.sweepOrphanedDownloadDirectories(additionallyExcluding: liveTaskItemIds)
            // The scope just changed (or the sweep just deleted orphans) — force past
            // the throttle so this account's real totals replace the previous scope's
            // stale figures immediately, rather than possibly waiting out a walk that
            // ran moments ago for a different account entirely.
            self?.refreshStorageUsed(force: true)
        }
    }

    /// `downloadDirectory(for:)` started sanitizing item ids (percent-encoding,
    /// flattening `/`) after some installs already had downloads on disk under the raw,
    /// unsanitized item id. For Audiobookshelf's UUID-style ids `sanitizedPathComponent`
    /// is the identity function, so this never bites in practice — but if any server
    /// ever hands out an id containing a space, a non-ASCII character, or anything else
    /// that gets percent-encoded, the two would silently diverge: `downloadedItems`
    /// (UserDefaults) still says the book is downloaded, `localFileURL()` looks in the
    /// now-differently-named folder and comes up empty, and the audio sits on disk
    /// forever — invisible to storage accounting and impossible to remove from the UI.
    /// One-time-per-reload sweep: if the sanitized folder is missing but a raw-named
    /// one exists for the same id, move it into place.
    private func migrateRawNamedDownloadFoldersIfNeeded() {
        for itemId in downloadedItems {
            let sanitizedDir = downloadDirectory(for: itemId)
            guard !fileManager.fileExists(atPath: sanitizedDir.path) else { continue }
            let rawDir = downloadsRoot().appendingPathComponent(itemId)
            guard rawDir.path != sanitizedDir.path, fileManager.fileExists(atPath: rawDir.path) else { continue }
            try? fileManager.moveItem(at: rawDir, to: sanitizedDir)
        }
    }

    /// Move any pre-3.1 unscoped downloads into the current account's scope, once.
    /// Moves (never delete-then-copy) and skips when the destination already exists.
    private func migrateLegacyDownloadsIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: Self.migratedKey) else { return }
        guard currentScopeKey() != "unscoped" else { return }   // wait for a real account
        let legacy = legacyDownloadsRoot()
        let scoped = downloadsRoot()
        try? fileManager.createDirectory(at: scoped, withIntermediateDirectories: true)
        excludeFromBackup(scoped)
        if let children = try? fileManager.contentsOfDirectory(at: legacy, includingPropertiesForKeys: [.isDirectoryKey]) {
            for child in children {
                let name = child.lastPathComponent
                if name == "accounts" { continue }
                var isDir: ObjCBool = false
                fileManager.fileExists(atPath: child.path, isDirectory: &isDir)
                guard isDir.boolValue else { continue }
                if name == ".paused" {
                    let dstPaused = scoped.appendingPathComponent(".paused")
                    try? fileManager.createDirectory(at: dstPaused, withIntermediateDirectories: true)
                    if let files = try? fileManager.contentsOfDirectory(at: child, includingPropertiesForKeys: nil) {
                        for f in files {
                            let dst = dstPaused.appendingPathComponent(f.lastPathComponent)
                            if !fileManager.fileExists(atPath: dst.path) { try? fileManager.moveItem(at: f, to: dst) }
                        }
                    }
                    try? fileManager.removeItem(at: child)
                    continue
                }
                let dst = scoped.appendingPathComponent(name)
                if !fileManager.fileExists(atPath: dst.path) { try? fileManager.moveItem(at: child, to: dst) }
            }
        }
        // Move the global index/paused keys into this scope's keys.
        if let data = UserDefaults.standard.data(forKey: "shelfhead_downloadedItems") {
            UserDefaults.standard.set(data, forKey: downloadedItemsKey())
            UserDefaults.standard.removeObject(forKey: "shelfhead_downloadedItems")
        }
        if let arr = UserDefaults.standard.stringArray(forKey: "shelfhead_pausedDownloads") {
            UserDefaults.standard.set(arr, forKey: pausedItemsKey())
            UserDefaults.standard.removeObject(forKey: "shelfhead_pausedDownloads")
        }
        UserDefaults.standard.set(true, forKey: Self.migratedKey)
    }

    /// Housekeeping batch (REVIEW_2026-08-12.md): moves a *previously-migrated* scoped
    /// download tree — `Documents/ShelfHead/Downloads/accounts/<scope>`, where
    /// `downloadsRoot()` itself used to point before this fix — into the corrected
    /// `Application Support`-based location `downloadsRoot()` now returns. Distinct from
    /// `migrateLegacyDownloadsIfNeeded()` above (which only ever ran once, globally,
    /// before per-account scoping existed): this one is keyed *per scope*, since
    /// different accounts on the same device reach this migration independently as each
    /// becomes the active account, exactly like `downloadedItemsKey()`/`pausedItemsKey()`
    /// are already per-scope.
    ///
    /// A brand-new install (or one that's never run `migrateLegacyDownloadsIfNeeded()`
    /// before, i.e. `Self.migratedKey` was never set) doesn't need this step at all: by
    /// the time this function runs, `migrateLegacyDownloadsIfNeeded()` immediately above
    /// has already moved everything straight from the pre-3.1 unscoped `Documents` root
    /// into the current (now `Application Support`-based) `downloadsRoot()`, since that
    /// function also reads `downloadsRoot()` for its destination. This function only has
    /// real work to do for installs that already completed the *old* scoped migration on
    /// a previous version and therefore have data sitting in the old
    /// `Documents`-based scoped location.
    private func migrateDownloadsToApplicationSupportIfNeeded() {
        let scope = currentScopeKey()
        guard scope != "unscoped" else { return }   // wait for a real account
        let migratedKey = Self.applicationSupportMigrationKey(scope: scope)
        guard !UserDefaults.standard.bool(forKey: migratedKey) else { return }
        let oldScoped = legacyScopedDownloadsRoot()
        let newScoped = downloadsRoot()
        guard oldScoped.path != newScoped.path else {
            // Can't happen given the two base directories differ, but guards against a
            // future change accidentally collapsing them into the same path, which
            // would otherwise make the move-and-remove below destroy the very data
            // it's meant to preserve.
            UserDefaults.standard.set(true, forKey: migratedKey)
            return
        }
        try? fileManager.createDirectory(at: newScoped, withIntermediateDirectories: true)
        excludeFromBackup(newScoped)
        if let children = try? fileManager.contentsOfDirectory(at: oldScoped, includingPropertiesForKeys: [.isDirectoryKey]) {
            for child in children {
                let name = child.lastPathComponent
                if name == ".paused" {
                    let dstPaused = newScoped.appendingPathComponent(".paused")
                    try? fileManager.createDirectory(at: dstPaused, withIntermediateDirectories: true)
                    if let files = try? fileManager.contentsOfDirectory(at: child, includingPropertiesForKeys: nil) {
                        for f in files {
                            let dst = dstPaused.appendingPathComponent(f.lastPathComponent)
                            if !fileManager.fileExists(atPath: dst.path) { try? fileManager.moveItem(at: f, to: dst) }
                        }
                    }
                    try? fileManager.removeItem(at: child)
                    continue
                }
                let dst = newScoped.appendingPathComponent(name)
                if !fileManager.fileExists(atPath: dst.path) { try? fileManager.moveItem(at: child, to: dst) }
            }
            // Best-effort cleanup of the now-(hopefully-)empty old scoped directory —
            // `try?` since a leftover file this didn't anticipate (or a permissions
            // hiccup) shouldn't block the migration from being marked done; anything
            // left behind here is orphaned but harmless (already excluded from backup,
            // and `downloadsRoot()` never points at it again).
            try? fileManager.removeItem(at: oldScoped)
        }
        UserDefaults.standard.set(true, forKey: migratedKey)
    }
}
