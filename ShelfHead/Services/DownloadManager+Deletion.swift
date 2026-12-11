// Deleting a whole account scope's downloads, and reclaiming orphaned scope folders.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

extension DownloadManager {
    // MARK: - Per-scope deletion (account removal)

    /// Deletes one account's entire download tree, named by its scope key rather than by
    /// "whatever is active right now."
    ///
    /// Fix 5 (REVIEW-2026-09-09.md): removing a saved account purged its scoped
    /// `UserDefaults` keys and its paused-resume blobs but never touched
    /// `Downloads/accounts/<scope>` itself. Nothing else walks a non-active scope —
    /// `refreshStorageUsed()` and `removeAllDownloads()` both only ever see the current
    /// one — so a removed account's downloads became invisible *and* unreclaimable:
    /// potentially many gigabytes that only deleting the whole app would recover.
    ///
    /// Delegates to `removeAllDownloads()` when the scope being deleted is *still* the
    /// active one, since that path also has to recreate the root with its
    /// backup-exclusion and file-protection attributes.
    ///
    /// `wasActiveScope` is how the caller says "this scope was the active one when the
    /// removal started", and it exists because the `scopeKey == currentScopeKey()` test
    /// below cannot detect that case on its own. Item 12 follow-up
    /// (REVIEW-2026-09-09-REMAINING.md): `AuthViewModel.removeAccount(_:)` reaches here
    /// only after `AccountStore.remove` has called `clearCurrent()`, so `currentScopeKey()`
    /// has already degraded to `<server>|unknown` and the comparison always failed —
    /// removing the account you were signed in as deleted the tree with a bare
    /// `removeItem` and left `downloadedItems`, `manifests`, `failedDownloads`,
    /// `itemsWithLocalCover` and the completed-track cache still describing books whose
    /// files no longer exist. Every "is this downloaded?" surface kept saying yes until
    /// something else happened to call `reloadForActiveScope()`.
    ///
    /// Pass `nil` (the default) to keep the old "compare against the live scope"
    /// behaviour for callers that have nothing better to offer.
    func deleteDownloads(forScopeKey scopeKey: String, wasActiveScope: Bool? = nil) {
        // `"unscoped"` is the placeholder `currentScopeKey()` returns before an account is
        // configured; deleting that directory here would be deleting a shared bucket, not
        // one account's data. An empty key would resolve to the `accounts/` parent itself.
        guard Self.isDeletableScopeKey(scopeKey) else { return }
        let activeScopeKey = currentScopeKey()
        if scopeKey == activeScopeKey {
            // Still the scope future downloads would use, so the root has to come back.
            removeAllDownloads(persist: false)   // Review 2 Low (purged keys): the account is going away
            return
        }
        try? fileManager.removeItem(at: downloadsRoot(scopeKey: scopeKey))
        TranscriptStore.deleteAll(forScopeKey: scopeKey)   // Phase 1: the removed account's transcripts go too
        ChapterOverrideStore.deleteAll(forScopeKey: scopeKey)   // Batch 427: so do chapters made on this device
        if Self.scopeDeletionClearsLiveState(scopeKey: scopeKey, activeScopeKey: activeScopeKey,
                                             wasActiveScope: wasActiveScope) {
            // The caller vouched that these caches describe the scope just deleted. Drop
            // them, but deliberately do NOT `saveDownloadedItems()`/`saveFailedDownloads()`
            // afterwards the way `removeAllDownloads()` does: those write under
            // `currentScopeKey()`, which is now the `<server>|unknown` placeholder, and
            // would mint exactly the kind of permanent per-scope `UserDefaults` key that
            // `purgeScopedDefaults` exists to prevent. This scope's own persisted keys are
            // already gone — `AccountStore.remove` purges all four before the teardown
            // that calls this runs.
            //
            // The removed account's root is deliberately not recreated either: nobody is
            // going to download into a deleted account, and an empty directory here would
            // only be picked up by the orphan sweep later.
            clearInMemoryDownloadState()
        }
        // An account's entire tree was just removed from disk (or, for the active
        // scope, delegated to `removeAllDownloads()` above, which forces its own
        // walk) — force past the throttle rather than risk a stale total.
        refreshStorageUsed(force: true)
    }

    /// `deleteDownloads`'s guard, extracted so the two keys that must never be treated as
    /// one account's tree are pinned by a test rather than by an inline `guard`.
    nonisolated static func isDeletableScopeKey(_ scopeKey: String) -> Bool {
        !scopeKey.isEmpty && scopeKey != "unscoped"
    }

    /// Whether deleting `scopeKey`'s tree also has to drop the in-memory download caches,
    /// which are keyed by bare item id and therefore only ever describe the active scope.
    ///
    /// Pure decision, extracted per this project's "extract the decision, test the
    /// decision" precedent — the point being that a caller's `wasActiveScope` has to win
    /// over the live comparison, because the live comparison is exactly what
    /// `AccountStore.clearCurrent()` has already broken by the time account removal gets
    /// here. `nil` means "the caller doesn't know", and falls back to the comparison.
    nonisolated static func scopeDeletionClearsLiveState(
        scopeKey: String, activeScopeKey: String, wasActiveScope: Bool?
    ) -> Bool {
        if let wasActiveScope { return wasActiveScope }
        return scopeKey == activeScopeKey
    }

    /// Directory name of every download scope currently on disk under `accounts/`.
    nonisolated func existingScopeDirectoryNames() -> [String] {
        let parent = applicationSupportDownloadsRoot().appendingPathComponent("accounts", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return entries.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }.map(\.lastPathComponent)
    }

    /// Pure decision, extracted so the dangerous part of the sweep below is testable
    /// without a real `accounts/` directory — same "extract the decision, test the
    /// decision" precedent as `shouldReclaimOrphanDirectory`.
    ///
    /// `knownScopeKeys` must contain `currentScopeKey`, and that's checked here rather
    /// than trusted: `knownScopeKeys` is derived from the saved-account list, which comes
    /// out of the Keychain and returns `[]` on any decode/read failure. Reading an empty
    /// list as "every scope on disk is an orphan" would delete every download on the
    /// device, so a list that doesn't even contain the account we're signed in as is
    /// treated as untrustworthy and nothing is reclaimed.
    nonisolated static func shouldReclaimScopeDirectory(
        _ name: String, knownScopeKeys: Set<String>, currentScopeKey: String
    ) -> Bool {
        guard canRunOrphanScopeSweep(knownScopeKeys: knownScopeKeys, currentScopeKey: currentScopeKey) else {
            return false
        }
        guard name != currentScopeKey, name != "unscoped", !name.hasPrefix(".") else { return false }
        return !knownScopeKeys.contains(name)
    }

    /// Whether the orphan sweep can be trusted to run at all, split out of
    /// `shouldReclaimScopeDirectory` so the answer is a single named thing that
    /// `reclaimOrphanedDownloadScopes` can also check up front and log about.
    ///
    /// The rule is unchanged: the saved-account list has to contain the account we are
    /// signed in as before it can be believed, because `AccountStore.accounts()` returns
    /// `[]` on any Keychain read/decode failure and reading that as "every scope on disk
    /// is an orphan" would delete every download on the device.
    ///
    /// Item 12 follow-up (REVIEW-2026-09-09-REMAINING.md): this is `false` for the whole
    /// of a *current-account* removal, and now says so out loud rather than by accident.
    /// `AccountStore.remove` has cleared the current-account id before the sweep is
    /// reached, so `currentScopeKey` is the `<server>|unknown` placeholder and no saved
    /// account can match it — and that is the right answer, since with nobody signed in
    /// there is nothing left to vouch for the list. The residue is reclaimed by the next
    /// removal made while signed in. `AuthViewModel` skips the call entirely in that
    /// case; this guard is the backstop for any other caller.
    nonisolated static func canRunOrphanScopeSweep(
        knownScopeKeys: Set<String>, currentScopeKey: String
    ) -> Bool {
        knownScopeKeys.contains(currentScopeKey)
    }

    /// Reclaims download trees belonging to no saved account — the accumulated residue of
    /// accounts removed by a build that predates `deleteDownloads(forScopeKey:)` above.
    /// Called from the account-lifecycle cleanup routine on account *removal* only (see
    /// `AuthViewModel.tearDownAccountScopedState(reason:)`): sign-out deliberately keeps
    /// downloads, and it is also the one moment where the saved-account list is genuinely
    /// authoritative *and* verifiably intact (it still contains the active account).
    @discardableResult
    func reclaimOrphanedDownloadScopes(knownScopeKeys callerKnownScopeKeys: Set<String>) -> Int {
        let current = currentScopeKey()
        // Explicit rather than implied by every per-directory decision returning `false`:
        // the sweep is a no-op whenever the saved-account list can't be vouched for,
        // which includes the whole of a current-account removal (see
        // `canRunOrphanScopeSweep`).
        // Batch 509: the trust check uses the caller's list only. Alias keys must never be
        // what vouches for the list, or an empty (failed) saved-account read could pass the
        // check through an alias whose target is the current scope.
        guard Self.canRunOrphanScopeSweep(knownScopeKeys: callerKnownScopeKeys, currentScopeKey: current) else {
            ShelfLog.info(.storage, "Skipped the orphaned-scope sweep: no signed-in account to verify the saved-account list against.")
            return 0
        }
        // Batch 509: once the list is trusted, both sides of every scope alias count as
        // known. The target is the adopted scope (normally already known through the saved
        // account); the raw side may hold transcripts or chapters made under it before the
        // alias. Only ever adds keys, so this can make the sweep keep more, never delete more.
        let aliases = ScopeAliases.all()
        let knownScopeKeys = callerKnownScopeKeys.union(aliases.keys).union(aliases.values)
        let reclaimable = existingScopeDirectoryNames().filter {
            Self.shouldReclaimScopeDirectory($0, knownScopeKeys: knownScopeKeys, currentScopeKey: current)
        }
        TranscriptStore.reclaimOrphanedScopes(knownScopeKeys: knownScopeKeys)   // Phase 1: same sweep for transcripts
        ChapterOverrideStore.reclaimOrphanedScopes(knownScopeKeys: knownScopeKeys)   // Batch 427
        guard !reclaimable.isEmpty else { return 0 }
        for scope in reclaimable {
            try? fileManager.removeItem(at: downloadsRoot(scopeKey: scope))
            ShelfLog.info(.storage, "Reclaimed orphaned download scope directory")
        }
        // Reclaimed directories are gone from disk — force past the throttle so
        // `otherScopesStorageBytes` drops right away instead of possibly waiting out
        // a recent screen-appearance walk.
        refreshStorageUsed(force: true)
        return reclaimable.count
    }
}
