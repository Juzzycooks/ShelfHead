import Foundation
import Observation
import UIKit   // UIDevice battery state for the charging-only download policy

@MainActor
@Observable
final class DownloadManager {
    // `DownloadSessionDelegate`'s `URLSessionDownloadDelegate` callbacks run on a
    // background delegate queue (not main) and must reach `DownloadManager.shared`
    // synchronously — in particular `didFinishDownloadingTo` must move the
    // just-finished temp file into place *before returning*, since the system deletes
    // it right after the delegate call returns, which rules out hopping to the main
    // actor first. Plain `nonisolated` (not `(unsafe)`) is sufficient here: an
    // instance of a `@MainActor`-isolated class is itself Sendable-safe to reference
    // from any isolation domain (its *mutable state* still can't be touched without
    // hopping to main, which is exactly what's enforced elsewhere — see the
    // `nonisolated` instance members below). `(unsafe)` was flagged by the compiler
    // as unnecessary for that reason. This does require `init()` itself to be
    // `nonisolated` too (see its comment) — a `nonisolated static let` still can't
    // call a main-actor-isolated initializer.
    nonisolated static let shared = DownloadManager()

    /// P3-1 (third-pass review, 14 Aug 2026): how young a directory's `manifest.json`
    /// has to be for `sweepOrphanedDownloadDirectories` to leave it alone even though
    /// it isn't in `known`/`liveTaskItemIds` — see that function's own doc comment for
    /// why an unconditional exemption made ARCH-5's reclamation a permanent no-op.
    static let recentManifestGracePeriod: TimeInterval = 24 * 3600

    var activeDownloads: [String: DownloadTask] = [:] {
        didSet {
            // Batch 496 (REVIEW 2026-11-11 D2): a book finishing, failing or being cancelled frees
            // a queue slot. Every removal path ends here, so the queue advances from one place.
            guard oldValue.count != activeDownloads.count
                    || oldValue.keys.contains(where: { activeDownloads[$0] == nil }) else { return }
            scheduleQueueSync()
        }
    }
    /// Batch 496 (REVIEW 2026-11-11 D2): the download queue, first in first out. Holds every
    /// non-repair entry of `activeDownloads` (transferring, paused and waiting), in the order
    /// the listener sees them. At most `DownloadQueuePlan.maxConcurrentBooks` transfer at once
    /// while the app is in the foreground. Persisted per account (`downloadQueueKey`).
    var downloadQueue: [String] = []
    @ObservationIgnored var queueRestored = false
    @ObservationIgnored var queueLoadedScope: String?
    @ObservationIgnored var queueSyncScheduled = false
    @ObservationIgnored var queueObserversInstalled = false
    var downloadedItems: Set<String> = []
    /// Batch 499 (REVIEW 2026-11-11 F21): downloads the listener pinned with "Keep Downloaded".
    /// Auto-delete finished and the storage cap never remove one; only the listener can (an
    /// explicit Remove also unpins it). Per account (`keepDownloadedKey`), observed so rows update.
    var keptDownloads: Set<String> = []
    /// Surfaced to the UI (as a toast) when a download fails, so failures aren't silent.
    var downloadError: String?
    /// D1 (REVIEW 2026-11-11): a non-error note ("Will download on Wi‑Fi."), shown as an info toast.
    var downloadInfo: String?
    /// Batch 495 (REVIEW 2026-11-11 D6): "Removing the finished download of …", shown by `MainTabView`
    /// as a toast with Undo. Auto-delete finished only removes the files once this toast has gone
    /// (`AutoDeletePlan`), so Undo just forgets the plan. Clearing it (timeout, swipe, Undo) is
    /// what commits or drops the pending removal.
    var autoDeleteUndoMessage: String? {
        didSet {
            guard autoDeleteUndoMessage == nil, oldValue != nil else { return }
            // The toast's Undo button clears the message *then* runs its handler, so wait one
            // turn: an Undo in the same tap has emptied `pendingAutoDelete` by then.
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.commitPendingAutoDelete()
            }
        }
    }
    /// Batch 495 (D6): finished downloads waiting out the Undo window, oldest first, with titles.
    @ObservationIgnored var pendingAutoDelete: [(id: String, title: String)] = []
    @ObservationIgnored var pendingAutoDeleteScope: String?
    /// Batch 495 (D6): commits anyway if the toast never clears (e.g. a background refresh that
    /// no screen showed). A relaunch in between simply leaves the files for the next refresh.
    @ObservationIgnored var autoDeleteFallbackTask: Task<Void, Never>?
    /// Batch 495 (D6): books the listener kept with Undo. Auto-delete leaves them alone until the
    /// server says they're no longer finished (a re-listen), then they're forgotten.
    @ObservationIgnored var autoDeleteKept: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: DownloadManager.autoDeleteKeptDefaultsKey) ?? [])
    nonisolated static let autoDeleteKeptDefaultsKey = "shelfhead_autoDeleteKept"
    /// Set by `reconcile(serverProgress:)` when a downloaded book's local and server
    /// progress diverge too much to resolve silently via last-write-wins — see that
    /// method's doc comment. `MainTabView` presents this as an alert regardless of
    /// which tab is active, since reconciliation runs from `LibraryViewModel.loadUserProgress()`
    /// on any library load/refresh, not from a specific screen.
    var pendingProgressConflict: ProgressConflict?

    // `FileManager` is safe to use from any thread, and this is read from the
    // `nonisolated` disk-I/O helpers below (which run synchronously on the background
    // download-delegate queue) as well as from main-actor code. A *computed* property
    // rather than a stored `let`: Swift 6 treats a stored `nonisolated` property as
    // needing its value type to be `Sendable`, and `FileManager` isn't (even though
    // it's safe in practice) — a computed property has no stored backing to check, so
    // it sidesteps that without needing `nonisolated(unsafe)`. `.default` is itself a
    // thread-safe shared singleton, so recomputing this on every access is free.
    nonisolated var fileManager: FileManager { .default }
    /// In-memory cache of manifests, keyed by item id. `nonisolated(unsafe)` (and
    /// Observation-ignored) because it's read/written from both main-actor UI code and
    /// the background download-delegate callbacks/off-main download Tasks — it is NOT
    /// main-actor state, it's protected instead by `cacheLock`, which remains load-bearing
    /// here (see that property's doc comment for why it can't simply become main-actor
    /// state: `storeFinishedTrack` must read/write this cache synchronously on the
    /// delegate's background queue, before the delegate call returns).
    @ObservationIgnored nonisolated(unsafe) var manifests: [String: DownloadedBook] = [:]

    /// Serializes access to the three in-memory caches (manifests / trackURLs / retryCounts),
    /// which are touched from the main thread, the background download-delegate callbacks,
    /// and off-main download Tasks. Recursive so a locked accessor (e.g. `manifest(for:)`)
    /// can be called from within another locked section without deadlocking.
    ///
    /// This lock is still load-bearing after `@MainActor` was added to this class: it
    /// protects state that genuinely must be read/written synchronously from the
    /// background `URLSessionDownloadDelegate` queue (see `storeFinishedTrack`'s doc
    /// comment) — that access can't be routed through the main actor without breaking
    /// the "move the temp file before the delegate call returns" contract `URLSession`
    /// imposes. It is NOT protecting main-actor-only state (`activeDownloads`,
    /// `downloadedItems`, `downloadError`, etc.), which is left as ordinary main-actor
    /// `var`s and no longer needs (or uses) this lock.
    @ObservationIgnored private nonisolated let cacheLock = NSRecursiveLock()
    @discardableResult
    nonisolated func withCacheLock<T>(_ body: () -> T) -> T {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return body()
    }

    /// Stored by the app delegate so we can tell the system we're done after a
    /// background download completes while the app was suspended.
    var backgroundCompletionHandler: (() -> Void)?

    /// Background session: downloads continue when the app is suspended or closed, and
    /// the system manages connectivity/retries. Safe here because the server uses a
    /// trusted (Let's Encrypt) certificate, so the daemon validates TLS normally.
    /// Dropped connections are additionally resumed via resume-data retry (see retryOrFail).
    /// The identifier must stay stable so the session reconnects to in-flight tasks on relaunch.
    @ObservationIgnored private lazy var sessionDelegate = DownloadSessionDelegate()
    @ObservationIgnored lazy var downloadSession: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: "com.shelfhead.download")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false                  // run now, don't defer for power/Wi-Fi
        // Session-level default; "Download on Wi-Fi only" is actually enforced per
        // request (`request.allowsCellularAccess`) at every task-creation call site
        // below, since that setting can change mid-download and the config here is
        // fixed once the lazy session is built. One residual gap: a task recreated
        // from `downloadTask(withResumeData:)` (a dropped-connection retry) can't take
        // a URLRequest, so it carries whatever cellular policy was in effect when that
        // resume data was originally generated — this is a URLSession API limitation,
        // not something a request flag can override. The same limitation applies to the
        // Authorization header baked into that resume data: there's no public API to
        // swap in a fresh bearer token for a `withResumeData:` task, so if the token
        // rotates while a dropped-connection retry is using stale resume data, the retry
        // rides on the old token. In practice this is self-healing — a stale/expired
        // token gets a 401 back, which `didFinishDownloadingTo` already routes to
        // `handleAuthFailure` to refresh the token and re-enqueue with a brand-new
        // `AuthStore.shared.authorizedRequest(url:)` (bypassing resume data entirely).
        // Every other retry/resume path in this file that *can* take a URLRequest
        // (`retryOrFail`'s no-resume-data branch, `resumeDownload`, `handleAuthFailure`)
        // already rebuilds it fresh via `authorizedRequest(url:)` rather than reusing
        // anything from the failed attempt. What resume-data-based retries can't rebuild
        // a request for, they also can't be redirected off-host with the stale token
        // silently attached — `DownloadSessionDelegate.urlSession(_:task:
        // willPerformHTTPRedirection:newRequest:completionHandler:)` below refuses any
        // redirect whose host doesn't match the configured server, regardless of which
        // path (fresh request or resume data) originated the task.
        config.allowsCellularAccess = true
        config.httpMaximumConnectionsPerHost = 6        // download multi-file books in parallel
        config.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
    }()
    /// Resume-retry attempts keyed by "itemId|trackIndex". `nonisolated(unsafe)`: see
    /// `manifests` above — guarded by `cacheLock`, read/written from the background
    /// delegate queue.
    @ObservationIgnored nonisolated(unsafe) var retryCounts: [String: Int] = [:]
    /// Original download URL per "itemId|trackIndex", so a track can be restarted
    /// from scratch when the failure provides no resume data (e.g. a TLS reset).
    /// `nonisolated(unsafe)`: see `manifests` above.
    @ObservationIgnored nonisolated(unsafe) var trackURLs: [String: URL] = [:]
    /// Resume data captured when a download is paused, keyed by "itemId|trackIndex".
    /// `nonisolated(unsafe)`: see `manifests` above.
    @ObservationIgnored nonisolated(unsafe) var pausedResumeData: [String: Data] = [:]
    /// When each in-flight download last hopped to the main actor to publish progress,
    /// keyed by item id. Read/written on the background download-delegate queue under
    /// `cacheLock`, exactly like the three caches above (`nonisolated(unsafe)` for the
    /// same reason, and `@ObservationIgnored` because it is throttle bookkeeping, not
    /// state any view should ever be re-rendered for).
    ///
    /// Item 10 (REVIEW-2026-09-09.md): `didWriteData` fires several times a second per
    /// in-flight track, with up to `httpMaximumConnectionsPerHost` (6) tracks in flight,
    /// and every one of those callbacks used to allocate a main-actor `Task`, take
    /// `cacheLock` and write an `@Observable` property. This is what lets the *callback*
    /// be dropped, rather than only the write it would have made.
    @ObservationIgnored nonisolated(unsafe) var lastProgressHopAt: [String: Date] = [:]
    nonisolated let maxRetries = 6

    /// `nonisolated` deliberately: `static let shared` (above) needs to construct this
    /// instance without requiring main-actor context, since `shared` itself must be
    /// reachable from `DownloadSessionDelegate`'s background delegate-queue callbacks.
    /// The real per-launch setup this used to do inline (`loadDownloadedItems()`,
    /// `restorePausedDownloads()`) touches main-actor-isolated state (`downloadedItems`,
    /// `activeDownloads`), so it can't live here anymore — it moved to `ensureSessionReady()`,
    /// which is `@MainActor` and already guaranteed to run once, early, on the main
    /// actor at launch (see `ShelfHeadApp.init()`).
    private nonisolated init() {
        // Cover-versioning fix: `CoverVersions.record` (called from `LibraryItem.init(
        // from:)`, AudiobookshelfModels.swift) fires this the moment it sees an item's
        // `updatedAt` move forward — i.e. the server reports newer artwork than this
        // launch had already seen. Hops to main since `refreshLocalCoverIfStale` reads
        // main-actor state (`manifests` via the lock is fine off-main, but
        // `hasLocalCover`/`coverRefreshAttempted` aren't). `DownloadManager.shared` is
        // referenced only inside the closure body, never evaluated here, so this can't
        // recursively re-enter `DownloadManager`'s own `static let shared` init.
        CoverVersions.onVersionObserved = { itemId, updatedAt in
            Task { @MainActor in
                DownloadManager.shared.refreshLocalCoverIfStale(itemId: itemId, serverUpdatedAt: updatedAt)
            }
        }
    }

    /// One-time main-actor bootstrap, run from `ensureSessionReady()` the first time
    /// it's called rather than from `init()` — see that property's comment for why.
    var hasBootstrapped = false
    /// P3-4 (third-pass review, 14 Aug 2026): `bootstrapIfNeeded()` and
    /// `reloadForActiveScope()` both kick off an async `adoptInFlightDownloads` call
    /// whose completion adopts in-flight tasks and then runs
    /// `sweepOrphanedDownloadDirectories`. Both call sites can genuinely overlap —
    /// `reloadForActiveScope()` is called from `ContentView` on every foreground/login
    /// and from `DownloadHealthView`'s manual "reload" action, so a second reload can
    /// start (a fast account switch, a background-session relaunch racing a foreground
    /// reload, or a user tapping reload twice) before the first's `getAllTasks`
    /// round-trip has returned. Without a guard, the *first* reload's completion fires
    /// later, using a `liveTaskItemIds` snapshot and `adoptInFlight` call that are now
    /// stale — `activeDownloads`/`downloadedItems` already belong to whatever scope
    /// the *second* reload set up. That stale completion could adopt phantom tasks
    /// into the new scope, or — now that P3-1 restored real reclamation — sweep a
    /// genuine, freshly-active download for the new scope as an "orphan."
    ///
    /// Each reload captures the generation counter it started at; a completion whose
    /// generation no longer matches the current one was superseded by a later reload
    /// and must do nothing at all — not adopt, not sweep, not refresh storage — since
    /// every one of those actions assumes state that's since been replaced.
    var reloadGeneration = 0
    func bootstrapIfNeeded() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true
        // Batch 509: see `reloadForActiveScope`. A no-op on a headless launch (no server yet).
        adoptSiblingSchemeScopeForCurrentAccountIfNeeded()
        reloadGeneration += 1
        let generation = reloadGeneration
        loadDownloadedItems()
        // Per-item-size-at-launch fix: rows anywhere that read `itemStorageBytes`
        // (this tab's `DownloadedBooksSection`, Library's `downloadedOnly` filter) used
        // to show duration-only until the Downloads screen's Storage section happened
        // to scroll into view and ran its own `.task` — on a long downloads list, that
        // could be never. `refreshStorageUsed()` is already a `.detached`, off-main,
        // best-effort walk, so kicking it off here alongside the manifest load is
        // cheap and gets real sizes landing during launch rather than on first scroll.
        // Not `force: true`: this is the very first walk of the process (the throttle's
        // `lastStorageWalkStartedAt` is still `nil` here), so it always runs regardless;
        // `hasBootstrapped`'s guard above is what keeps the background-relaunch path
        // (`ensureSessionReady()` called again from the AppDelegate relaunch handler)
        // from calling this a second time, not the throttle.
        refreshStorageUsed()
        loadFailedDownloads()
        restorePausedDownloads()
        // NEW-1 (follow-up review, 14 Aug 2026): `adoptInFlightDownloads()` is
        // asynchronous (it queries the background `URLSession` for outstanding
        // tasks, then hops back to the main actor) — calling the sweep on the very
        // next synchronous line here ran it *before* adoption had populated
        // anything, so a download the background daemon resumed (running, not
        // paused) wasn't yet in `activeDownloads`, looked orphaned, and got its
        // partial files + manifest deleted out from under it. The sweep now runs
        // from adoption's own completion instead, strictly after `activeDownloads`
        // reflects every in-flight task this call found.
        adoptInFlightDownloads(generation: generation) { [weak self] liveTaskItemIds in
            // Batch 496 (D2): before the sweep, so a waiting book's partial folder counts as known.
            self?.restoreQueue(liveTaskItemIds: liveTaskItemIds)
            self?.sweepOrphanedDownloadDirectories(additionallyExcluding: liveTaskItemIds)
        }
    }

    /// CRIT-2: `ensureSessionReady()` recreating the background `URLSession` correctly
    /// reattaches the delegate to tasks still running in the system daemon after a
    /// relaunch, but nothing previously rebuilt `activeDownloads` from those tasks —
    /// `restorePausedDownloads()` (above) only reconstructs entries for *paused* ids,
    /// `continue`-ing past everything actually still downloading. Every guard in this
    /// file keys off `activeDownloads[itemId] != nil`
    /// (`trackProgress`/`retryOrFail`/`handleAuthFailure`/`downloadBook`), so a
    /// still-running-but-unadopted download: showed no progress/row in Downloads (looked
    /// dead), silently dropped a subsequent connection failure instead of retrying,
    /// silently dropped a mid-download 401, and let the user start a duplicate download
    /// racing the original onto the same destination paths. Queries the live background
    /// session for its outstanding tasks and reinstates one `DownloadTask` per distinct
    /// item id found, seeded with real progress from disk.
    /// NEW-1 (follow-up review, 14 Aug 2026): takes an optional `completion`, run on
    /// the main actor strictly after `activeDownloads` has been updated with every
    /// in-flight task this call found — callers use it to sequence
    /// `sweepOrphanedDownloadDirectories()` so it never runs while adoption is still
    /// pending. `completion` is passed the raw item ids of every live (running or
    /// suspended) task found, *whether or not* `adoptInFlight` actually adopted each
    /// one (it skips ids that fail its own `manifest(for:)` lookup, already-downloaded
    /// ids, etc.) — the sweep uses this as a second, independent guard against
    /// deleting a directory for a task that's genuinely still live, even in a case
    /// `adoptInFlight` itself didn't turn into an `activeDownloads` entry.
    ///
    /// Previously this returned early (before ever scheduling the `Task { @MainActor
    /// in ... } `) whenever no in-flight tasks were found — the common case on a
    /// normal cold launch — which meant a caller relying on this to *sequence*
    /// something afterward would simply never see that continuation run at all.
    /// Fixed by always hopping to the main actor and always invoking `completion`
    /// exactly once, regardless of whether there was anything to adopt.
    ///
    /// - Parameter generation: the caller's `reloadGeneration` snapshot at the moment
    ///   it started this reload (P3-4, third-pass review, 14 Aug 2026). Checked right
    ///   before touching any state, on the main actor, immediately before both
    ///   `adoptInFlight` and `completion` run — if a later reload has bumped
    ///   `reloadGeneration` in the meantime, this call was superseded mid-flight and
    ///   both are skipped entirely, since acting on a stale `getAllTasks` snapshot
    ///   against a scope's state that's since moved on is exactly the race that made
    ///   the sweep unsafe to run unconditionally.
    func adoptInFlightDownloads(generation: Int, then completion: (@MainActor (_ liveTaskItemIds: Set<String>) -> Void)? = nil) {
        downloadSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let scope = self.currentScopeKey()
            var itemIds: [String] = []
            var seen = Set<String>()
            var recoveredURLs: [String: URL] = [:]
            for task in tasks {
                guard task.state == .running || task.state == .suspended,
                      let info = Self.parseScopedTaskKey(task.taskDescription),
                      // Same rejection `DownloadSessionDelegate.isForeignScope` applies
                      // to a completing task: a task whose description carries a scope
                      // (not the legacy no-scope form) that doesn't match the currently
                      // active account must not be adopted into it.
                      info.scope.isEmpty || info.scope == scope else { continue }
                // Review Medium 26 (30 October 2026): `trackURLs` is memory-only, so after a
                // relaunch a 401 re-enqueue / restart had no URL and the row stuck.
                // Rebuild it from the live task's original request.
                if let url = Self.sanitizedTrackURL(task.originalRequest?.url) {
                    recoveredURLs["\(info.id)|\(info.track)"] = url
                }
                guard !seen.contains(info.id) else { continue }
                seen.insert(info.id)
                itemIds.append(info.id)
            }
            // Real build error: `itemIds` is a local `var` (built up via `.append` in the
            // loop above) inside this synchronous completion closure, and referencing a
            // `var` from the nested `Task { @MainActor in ... }` closure — itself a
            // separate concurrently-executing closure — requires it to be captured as an
            // immutable value first. Copying to a `let` just before the `Task` gives it
            // its own independent snapshot (an `[String]` is a value type, so this is a
            // real copy, not a reference), which the concurrency checker accepts.
            let idsToAdopt = itemIds
            let urlsToRestore = recoveredURLs
            Task { @MainActor in
                // P3-4: a later reload superseded this one before this completion got
                // a chance to run — its `idsToAdopt`/`liveTaskItemIds` describe a
                // background-session snapshot for a scope that's no longer current.
                guard self.reloadGeneration == generation else { return }
                if !urlsToRestore.isEmpty {
                    self.withCacheLock {
                        for (key, url) in urlsToRestore where self.trackURLs[key] == nil { self.trackURLs[key] = url }
                    }
                }
                if !idsToAdopt.isEmpty {
                    self.adoptInFlight(itemIds: idsToAdopt)
                }
                completion?(Set(idsToAdopt))
            }
        }
    }

    /// Parses "scope|itemId|track" (or legacy "itemId|track") the same way
    /// `DownloadSessionDelegate.parse` does — duplicated rather than shared because
    /// that method is `private` to a different type, and this is the one other place
    /// in the file that needs the scope component (`Self.parseTaskKey` below
    /// deliberately drops it, since none of its other callers need it).
    // Not `private`: exercised directly by `DownloadManagerScopeTests` (`@testable
    // import` still can't reach `private`/`fileprivate` declarations).
    nonisolated static func parseScopedTaskKey(_ desc: String?) -> (scope: String, id: String, track: Int)? {
        guard let desc else { return nil }
        let p = desc.split(separator: "|").map(String.init)
        if p.count == 3, let t = Int(p[2]) { return (p[0], p[1], t) }
        if p.count == 2, let t = Int(p[1]) { return ("", p[0], t) }
        return nil
    }

    /// Review Medium 26 (30 October 2026): the URL to re-request a track from, taken from an
    /// adopted task's original request. Download URLs carry the token in the Authorization
    /// header, not the query, but any `token` query item is dropped defensively so a
    /// streaming-style URL is never replayed or stored.
    nonisolated static func sanitizedTrackURL(_ url: URL?) -> URL? {
        guard let url, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let items = comps.queryItems {
            let kept = items.filter { $0.name.lowercased() != "token" }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        return comps.url
    }

    private func adoptInFlight(itemIds: [String]) {
        for itemId in itemIds {
            // Don't clobber anything already tracked (e.g. a paused entry
            // `restorePausedDownloads()` just reinstated) or already finished.
            guard activeDownloads[itemId] == nil, !isDownloaded(itemId: itemId) else { continue }
            guard let manifest = manifest(for: itemId) else { continue }
            let task = DownloadTask(itemId: itemId, title: manifest.title)
            let total = max(manifest.tracks.count, 1)
            task.progress = Double(completedTrackCount(itemId: itemId)) / Double(total)
            activeDownloads[itemId] = task
        }
    }

    // Stored properties of the sections now in the DownloadManager+<Topic>.swift extension
    // files (Batch 512): an extension can't declare stored instance properties.

    /// The server progress an episode's manifest starts from, by download key; read once by
    /// `enqueueDownload` when it writes the manifest. In memory only (a relaunch mid-queue
    /// simply starts the episode from 0:00 offline).
    @ObservationIgnored var episodeSeeds: [String: MediaProgress] = [:]

    /// Polish pass (DL-3): why the last automatic download was deferred, or nil. Set when
    /// an auto-download call is gated, cleared when one is allowed. In-memory only.
    var autoDownloadDeferral: AutoDownloadDeferral?

    /// Batch 497: bumped after the cover cache is cleared, so Settings › Downloads › Storage
    /// re-measures its cover-cache row, bar and free-space figure at once.
    var coverCacheRevision = 0

    /// Batch 497: last battery state seen by the queue's observer.
    var lastBatteryState: UIDevice.BatteryState = .unknown

    /// Book ids the user chose to download on mobile data despite Wi-Fi-only. Read from the
    /// nonisolated task-creation paths, so guarded by `cacheLock`. Never persisted.
    @ObservationIgnored nonisolated(unsafe) var cellularOverrideIds = Set<String>()

    /// A download that failed permanently (retries exhausted, or an unrecoverable
    /// error) and needs an explicit user action rather than silently vanishing. Before
    /// this existed, a failed download was dropped from `activeDownloads` and never
    /// added to `downloadedItems` either — invisible to `DownloadsView` (which renders
    /// exactly those two collections), with no retry and no way to reclaim the bytes
    /// it still occupied on disk.
    struct DownloadFailure: Codable, Identifiable {
        var id: String { itemId }
        let itemId: String
        let title: String
        let message: String
    }

    var failedDownloads: [String: DownloadFailure] = [:]

    /// Cached total bytes used by all downloaded audio (kept current by `refreshStorageUsed()`).
    /// `@Observable`-tracked, so views reading it re-render when it changes — unlike the old
    /// `totalStorageUsed()`/`formattedStorageUsed()` pair, which did a full recursive
    /// `FileManager.enumerator` disk walk (stat-ing every file) synchronously on whatever
    /// thread called them, including from inside a SwiftUI `body` — and `DownloadsView`
    /// observes `activeDownloads`, whose progress updates continuously while downloading,
    /// so that walk re-ran on every progress tick.
    var totalStorageBytes: Int64 = 0

    /// Bytes held by download scopes that AREN'T the active account's — i.e. every other
    /// saved (or previously-removed) account's tree under `Downloads/accounts/`.
    ///
    /// Fix 5 (REVIEW-2026-09-09.md): storage accounting only ever walked the current
    /// scope, so another account's downloads — and in particular a *removed* account's
    /// orphaned tree — were invisible in Settings > Downloads while still occupying the
    /// device. Kept as a separate figure rather than folded into `totalStorageBytes`
    /// because "Storage used" sits next to "Remove All Downloads", which acts on the
    /// current account only; conflating them would make that button look broken.
    var otherScopesStorageBytes: Int64 = 0

    /// Critique 2026-10-06 (harden): bytes held by download scopes kept for servers the user signed out of
    /// (`AccountStore.retainedScopeKeys`, minus any saved again). Already part of
    /// `otherScopesStorageBytes`; measured separately so Settings › Downloads can show it
    /// as its own removable row. Set by `measureSignedOutScopes(_:)`.
    var signedOutScopesStorageBytes: Int64 = 0

    @ObservationIgnored var signedOutMeasureGeneration = 0

    /// Cached on-disk byte count per downloaded item in the *current* scope, keyed by
    /// item id — Batch 318 follow-up: `DownloadsView`'s per-row detail line
    /// (`DownloadRowDetail.text(forDuration:bytes:)`) wants a size next to the
    /// duration, but a filesystem stat per row on every `body` pass was exactly the
    /// per-row walk that batch deferred. Populated as a side effect of the SAME
    /// recursive walk `refreshStorageUsed()` already does over `downloadsRoot()` — no
    /// second walk of the whole tree — by attributing each file to the item-id
    /// subdirectory it lives directly under (see `diskUsageByItem(of:knownItemIds:)`).
    /// Additionally kept fresh *between* those (async, `.detached`) walks by two cheap
    /// updates scoped to a single item's own directory: `finalizeIfComplete` (a
    /// download just finished — stat just that directory rather than wait for the next
    /// full walk) and `removeDownload`/`clearInMemoryDownloadState` (files just went
    /// away, so the entry is simply dropped). Rebuilt wholesale — not patched — by
    /// every `refreshStorageUsed()` call, so an account switch (`reloadForActiveScope`,
    /// which reassigns `downloadedItems` for the new scope before calling
    /// `refreshStorageUsed()`) replaces this dictionary for the new scope exactly like
    /// `totalStorageBytes` does, rather than leaking the previous account's entries.
    /// `@Observable`-tracked, like `totalStorageBytes`, so a row's size appears the
    /// moment it's known without any other redraw needing to happen along.
    ///
    /// Per-item-size-at-launch fix: first populated by `bootstrapIfNeeded()`'s own
    /// `refreshStorageUsed()` call at launch, then kept current by `DownloadsView`'s and
    /// `DownloadsSettingsView`'s root `.task`s (screen appearance) alongside the
    /// mutation call sites below — not, as before, solely by the Storage section
    /// scrolling into view, which a long downloads list could delay indefinitely.
    var itemStorageBytes: [String: Int64] = [:]

    /// Timestamp the most recent `refreshStorageUsed()` walk actually started, used by
    /// `shouldStartStorageWalk` to throttle redundant walks — e.g. the Downloads tab and
    /// its "Download Settings" push destination both appearing within the same second of
    /// navigation shouldn't each kick off their own full recursive disk walk.
    /// `@ObservationIgnored`: throttle bookkeeping, not state any view should re-render
    /// for.
    @ObservationIgnored var lastStorageWalkStartedAt: Date?

    /// Item ids known to have a `cover.jpg` on disk.
    ///
    /// Item 10 (REVIEW-2026-09-09.md): the in-memory half of the cover lookup, so a
    /// SwiftUI `body` never has to stat the filesystem to find out whether a book has
    /// local artwork. Maintained at the four moments the answer can change: the cover
    /// write landing (`enqueueDownload`'s detached cover task), a scope load
    /// (`loadDownloadedItems`), a download completing (`finalizeIfComplete`), and a
    /// removal (`removeDownload`/`removeAllDownloads`) — plus a re-sync on repair.
    ///
    /// Deliberately **not** `@ObservationIgnored`, unlike the progress-throttle
    /// bookkeeping: it changes at most once per download, and being observed is exactly
    /// what makes a just-downloaded book's artwork appear rather than waiting for some
    /// unrelated redraw to happen along.
    var itemsWithLocalCover: Set<String> = []

    /// Item ids this launch has already attempted a cover refresh for, so a burst of
    /// `CoverVersions.record` calls for the same item (re-visiting its detail page,
    /// several shelves carrying it) triggers at most one network re-fetch per item per
    /// launch. Bookkeeping only — not `@ObservationIgnored`-worthy state a view should
    /// redraw for, same category as `lastProgressHopAt` above.
    @ObservationIgnored var coverRefreshAttempted: Set<String> = []

    /// UI-9 (REVIEW_2026-08-12.md): `downloadedLibraryItems()` is called from
    /// `DownloadsView.body`, so with the view visible it re-ran on *every* re-render —
    /// including every progress tick from any in-progress download — doing N
    /// `asLibraryItem()` allocations plus an O(N log N) **locale-aware**
    /// `localizedCaseInsensitiveCompare` sort, one of the more expensive comparators in
    /// Foundation. Cached here and invalidated by `saveDownloadedItems()`/
    /// `loadDownloadedItems()` below — the two functions every real mutation of
    /// `downloadedItems` already routes through (`removeDownload`, `removeAllDownloads`,
    /// `finalizeIfComplete` on download completion, and `reloadForActiveScope`'s account
    /// switch), so a future mutation site that forgets to invalidate directly still
    /// can't leave this stale as long as it persists the change the normal way.
    var cachedDownloadedLibraryItems: [LibraryItem]?

    /// When each finished download finished, as the server reported it on the last `reconcile`
    /// (epoch ms). A download with no entry is still treated as finished if its own position is
    /// at the end (see `storageCapCandidates`), just ordered after the dated ones.
    @ObservationIgnored var serverFinishedStamps: [String: Double] = [:]

    @ObservationIgnored var lastCapShortfallNotified: Int64 = 0

    /// Polish pass (DL-6): conflicts the user answered "Ask Me Later", keyed by item id,
    /// with the state they were in. In-memory (a relaunch asks again, which is fine).
    @ObservationIgnored var snoozedConflicts: [String: ProgressConflict.Stamp] = [:]

    /// The state each conflict was in when last raised, so `snoozeConflict` doesn't depend
    /// on `pendingProgressConflict` still being set (the alert's `isPresented` setter nils
    /// it as the alert dismisses, possibly before the button's action runs).
    @ObservationIgnored var lastRaisedConflicts: [String: ProgressConflict.Stamp] = [:]

    /// Polish pass (DL-2): per-track (written, expected) bytes for in-flight downloads,
    /// guarded by `cacheLock` and cleared with the throttle state. In-memory only.
    @ObservationIgnored nonisolated(unsafe) var trackBytes: [String: [Int: (written: Int64, expected: Int64)]] = [:]

    /// When each item's `DownloadTask.progress` was last actually published.
    /// `@ObservationIgnored`, deliberately: this is the throttle's own bookkeeping, and
    /// letting Observation see it would re-invalidate every view reading `activeDownloads`
    /// on precisely the ticks the throttle exists to suppress.
    @ObservationIgnored var lastProgressPublishAt: [String: Date] = [:]

    /// ARCH-6: in-memory cache of which track indices are already on disk for a book,
    /// keyed by item id. Previously every call to `completedTrackCount` re-ran a fresh
    /// `FileManager.fileExists` walk over every track (two checks each, for the
    /// current and legacy filename convention) — for a 120-track audiobook that's
    /// ~240 syscalls per call, and `trackProgress` (which calls this) fires several
    /// times a second per in-flight track while up to `httpMaximumConnectionsPerHost`
    /// (6) tracks download in parallel — precisely while the user might be scrolling
    /// Downloads watching progress. Lazily seeded per item on first access (one real
    /// FS walk), then kept current by `storeFinishedTrack` inserting the newly-landed
    /// index directly instead of forcing a re-walk. Main-actor-only state, since every
    /// caller of `completedTrackCount`/`completedTracks(for:)` already is (see their
    /// call sites) — `verifyDownload`'s real per-file health check is untouched by
    /// this, since that's a integrity check, not an existence check.
    var completedTracksCache: [String: Set<Int>] = [:]

    /// The scope `downloadedItems` was last loaded from. High 2: a save under a different
    /// scope would overwrite that account's list with this one's.
    var loadedScopeKey: String?
}
