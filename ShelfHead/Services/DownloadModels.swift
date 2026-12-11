// Download value types: track health, health reports, progress conflicts, `DownloadTask`,
// the playing-download-removed notification and episode download keys.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation
import Observation

// MARK: - Download health

/// One track's on-disk health, from `DownloadManager.verifyDownload`.
struct DownloadTrackHealth: Identifiable {
    var id: Int { trackIndex }
    let trackIndex: Int
    let filename: String
    /// Nil when the track file is fine; otherwise a short, user-facing reason.
    let issue: String?
}

/// Result of a `DownloadManager.verifyDownload` pass over one downloaded book.
struct DownloadHealthReport {
    let itemId: String
    let tracks: [DownloadTrackHealth]
    var brokenTracks: [DownloadTrackHealth] { tracks.filter { $0.issue != nil } }
    var isHealthy: Bool { brokenTracks.isEmpty }
}

/// A downloaded book whose local and server progress diverged too much for
/// `DownloadManager.reconcile(serverProgress:)` to resolve silently — see that
/// method's doc comment for when this fires.
/// `Sendable` (fix 2.1, REVIEW-2026-09-09.md): the alert's button closures now capture
/// this value into a `Task` to hand it to `DownloadManager.resolveProgressConflict(_:
/// keepLocal:)`, so it crosses a concurrency boundary. All-`let` `String`/`Double`
/// fields, so the conformance is free.
struct ProgressConflict: Identifiable, Sendable {
    let itemId: String
    let title: String
    let localTime: Double
    let serverTime: Double
    let duration: Double
    /// Polish pass (DL-6): epoch milliseconds each side last wrote its position (nil when
    /// unknown), so the alert can say "This iPhone: 2 hours ago · Server: yesterday".
    /// In-memory only (this value is never persisted); defaulted so existing
    /// constructions keep compiling.
    var localLastUpdate: Double? = nil
    var serverLastUpdate: Double? = nil
    var id: String { itemId }

    /// Polish pass (DL-6): what "Ask Me Later" remembers about a conflict. While both
    /// sides still read exactly this, `reconcile` does not ask again.
    struct Stamp: Equatable, Sendable {
        let localTime: Double
        let serverTime: Double
        let localLastUpdate: Double
        let serverLastUpdate: Double
    }
    var stamp: Stamp {
        Stamp(localTime: localTime, serverTime: serverTime,
              localLastUpdate: localLastUpdate ?? 0, serverLastUpdate: serverLastUpdate ?? 0)
    }

    /// Pure decision: should `reconcile` raise the prompt for a conflict whose current
    /// state is `current`, given what (if anything) the user snoozed? Raised again only
    /// when either side's position or timestamp has changed since the snooze.
    nonisolated static func shouldRaise(snoozed: Stamp?, current: Stamp) -> Bool {
        guard let snoozed else { return true }
        return snoozed != current
    }

    /// Polish pass (DL-6): "This iPhone: 2 hours ago · Server: yesterday". A side with no
    /// timestamp is left out; nil when neither has one.
    nonisolated static func lastPlayedSummary(localLastUpdate: Double?, serverLastUpdate: Double?,
                                              now: Date = Date()) -> String? {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        func ago(_ ms: Double?) -> String? {
            guard let ms, ms > 0 else { return nil }
            return formatter.localizedString(for: Date(timeIntervalSince1970: ms / 1000), relativeTo: now)
        }
        let local = ago(localLastUpdate).map { String(localized: "This device: \($0)", comment: "Progress conflict alert; %@ is a relative time such as '2 hours ago'") }
        let server = ago(serverLastUpdate).map { String(localized: "Server: \($0)", comment: "Progress conflict alert; %@ is a relative time such as 'yesterday'") }
        let parts = [local, server].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}
// MARK: - Download Task

@Observable
final class DownloadTask: Identifiable {
    let id: String
    let title: String
    var progress: Double = 0
    var isCancelled = false
    var isPaused = false
    /// Fix 3 (REVIEW-2026-09-09.md): true when this task was created by
    /// `DownloadManager.repairDownload` re-fetching only the tracks `verifyDownload`
    /// flagged as broken, rather than by a first-time `downloadBook`. The book's other
    /// tracks, its cached cover and its `manifest.json` are already on disk and must
    /// survive a failed repair, so `failDownload`/`cancelDownload` consult this (and
    /// `downloadedItems` membership, which covers a sibling failure arriving after this
    /// task has already been dropped) before deleting anything.
    var isRepair = false
    /// Batch 496 (REVIEW 2026-11-11 D2): waiting in the download queue for a free slot (no
    /// session tasks yet). A separate flag rather than a state enum so every existing reader
    /// of `isPaused` keeps compiling; a queued book is neither paused nor transferring.
    var isQueued = false
    /// Batch 496 (D2): its first start (`enqueueDownload`) has already run, so a later
    /// admission continues from resume data / the files already on disk.
    @ObservationIgnored var hasStarted = false
    /// Batch 496 (D2): started by auto-download, so it queues behind books started by hand.
    @ObservationIgnored var isAutomatic = false
    /// Batch 496 (D2): the in-flight first start, so a quick pause-then-resume waits for it
    /// instead of starting a second one alongside.
    @ObservationIgnored var startTask: Task<Void, Never>?
    /// Review 2 Low (cancel-then-restart, 30 October 2026): unique per start, so async work
    /// begun for one start can tell it from a cancel-then-restart of the same book.
    let runId = UUID()

    /// Polish pass (DL-2): in-memory byte counts for "120 MB of 1.4 GB" (0 = unknown),
    /// published together with `progress` so they share its 0.25 s throttle.
    var bytesWritten: Int64 = 0
    /// D1: the server-reported total (0 = unknown), set at start so "Download Now on Mobile Data (412 MB)" can name a size before any track reports.
    var knownSizeBytes: Int64 = 0
    /// D1: the user chose "Download Now" for this book, so its tasks may use mobile data. Observable mirror of the manager's lock-protected set.
    var cellularOverride = false
    var bytesExpected: Int64 = 0
    /// Polish pass (DL-2): smoothed bytes/second and the sample bookkeeping behind it.
    /// Ignored by Observation: only the published `etaSeconds` is view state.
    var etaSeconds: TimeInterval?
    @ObservationIgnored private var speed: Double = 0
    @ObservationIgnored private var speedSamples = 0
    @ObservationIgnored private var lastSample: (at: Date, bytes: Int64)?

    /// Polish pass (DL-2): folds one published reading into the smoothed speed and ETA.
    /// A sample only counts once at least a second has passed since the last one, so the
    /// estimate isn't driven by 0.25 s bursts; shorter gaps accumulate into the next.
    func record(written: Int64, expected: Int64, at now: Date) {
        bytesWritten = max(bytesWritten, written)
        bytesExpected = expected
        guard let last = lastSample else { lastSample = (now, written); return }
        let dt = now.timeIntervalSince(last.at)
        guard dt >= 1 else { return }
        let delta = written - last.bytes
        lastSample = (now, written)
        guard delta >= 0 else { return }   // a track restarted; skip this sample
        speed = DownloadPolicyStatus.smoothedSpeed(previous: speed, samples: speedSamples, instant: Double(delta) / dt)
        speedSamples += 1
        etaSeconds = expected > 0
            ? DownloadPolicyStatus.etaSeconds(remainingBytes: max(expected - bytesWritten, 0), bytesPerSecond: speed, samples: speedSamples)
            : nil
    }

    init(itemId: String, title: String) {
        self.id = itemId
        self.title = title
    }
}
extension Notification.Name {
    /// Review 3 Medium 6: posted when a download whose files are playing is removed.
    /// `userInfo["itemId"]` is the book; absent means Remove All.
    static let shelfheadPlayingDownloadRemoved = Notification.Name("shelfhead.playingDownloadRemoved")
}
// MARK: - Episode download keys (Batch 499, REVIEW 2026-11-11 F4c)

/// A downloaded podcast episode is tracked by `DownloadManager` under one composite string, so the
/// queue, manifests, scoping, health checks and orphan sweep that are keyed by "item id" keep
/// working. `"<show item id>~ep~<episode id>"`: `~` is left alone by the path sanitiser, `|` (the
/// background task description's separator) is not used, and Audiobookshelf ids never contain it.
nonisolated enum EpisodeDownloadKey {
    static let separator = "~ep~"

    static func key(itemId: String, episodeId: String) -> String { itemId + separator + episodeId }

    /// The show's id and the episode's id, or nil for a book's id.
    static func parse(_ key: String) -> (itemId: String, episodeId: String)? {
        guard let range = key.range(of: separator) else { return nil }
        let item = String(key[..<range.lowerBound])
        let episode = String(key[range.upperBound...])
        guard !item.isEmpty, !episode.isEmpty else { return nil }
        return (item, episode)
    }

    static func isEpisode(_ key: String) -> Bool { parse(key) != nil }

    /// The episode's audio file in an expanded show payload.
    static func audioFile(in item: LibraryItem, episodeId: String) -> AudioFile? {
        item.media?.episodes?.first(where: { $0.id == episodeId })?.audioFile
    }
}
