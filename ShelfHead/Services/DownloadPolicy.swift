// Pure download policy, copy and plan helpers: wait reasons, policy status, failure copy,
// bulk, auto-delete and storage-cap plans.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

// MARK: - Polish pass (DL-1, DL-2, DL-3, DL-5): pure copy/decision helpers

/// Polish pass (DL-1): why an in-flight download isn't moving, as the row should say it.
enum DownloadWaitReason: Equatable {
    case wifi, network
}

/// Polish pass (DL-3): why the last automatic download was held back.
enum AutoDownloadDeferral: Equatable {
    case wifi, power

    var message: String {
        switch self {
        case .wifi: return String(localized: "Auto-downloads are waiting for Wi\u{2011}Fi.", comment: "Downloads screen: automatic downloads are held back by the Wi-Fi-only setting")
        case .power: return String(localized: "Auto-downloads are waiting until this iPhone is charging.", comment: "Downloads screen: automatic downloads are held back by the charging-only setting")
        }
    }
}

enum DownloadPolicyStatus {
    /// Polish pass (DL-1): `nil` when the download is paused (the row says "Paused") or
    /// nothing is blocking it. Offline outranks Wi-Fi-only: with no network at all the
    /// honest thing to say is "network". The charging-only setting only gates *starting*
    /// automatic downloads (`autoDownloadPolicyAllows`), never one already running, so
    /// there is no "Waiting for power" for an active row.
    nonisolated static func waitReason(isPaused: Bool, wifiOnly: Bool, isConnected: Bool, isOnWiFi: Bool,
                                       cellularOverridden: Bool = false) -> DownloadWaitReason? {
        guard !isPaused else { return nil }
        if !isConnected { return .network }
        if wifiOnly && !cellularOverridden && !isOnWiFi { return .wifi }
        return nil
    }

    /// D1 (REVIEW 2026-11-11): whether a request made now will sit waiting for Wi-Fi (true)
    /// rather than start moving bytes. The same condition `waitReason` turns into the row's
    /// "Waiting for Wi-Fi" status, so the row says so from the first moment.
    nonisolated static func waitsForWiFi(wifiOnly: Bool, onWiFi: Bool, cellularOverridden: Bool) -> Bool {
        wifiOnly && !cellularOverridden && !onWiFi
    }

    /// D1: the `allowsCellularAccess` value for a track request. Wi-Fi-only disallows
    /// cellular unless the user chose "Download Now" for this one book.
    nonisolated static func allowsCellularAccess(wifiOnly: Bool, cellularOverridden: Bool) -> Bool {
        !wifiOnly || cellularOverridden
    }

    /// D1: the informational toast shown when a request is accepted but will wait.
    nonisolated static var willDownloadOnWiFiMessage: String {
        String(localized: "Will download on Wi\u{2011}Fi.", comment: "Toast: a download was accepted while Wi-Fi-only is on and the device isn't on Wi-Fi")
    }

    /// D1: "Download Now on Mobile Data (412 MB)"; without a known size, no parenthetical.
    nonisolated static func downloadNowTitle(bytes: Int64) -> String {
        guard bytes > 0 else { return String(localized: "Download Now on Mobile Data", comment: "Downloads row action: override Wi-Fi-only for one book") }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "Download Now on Mobile Data (\(size))", comment: "Downloads row action: override Wi-Fi-only for one book. %@ is a file size such as 412 MB")
    }

    /// D1: the confirmation message that names the size before using mobile data.
    nonisolated static func downloadNowMessage(title: String, bytes: Int64) -> String {
        guard bytes > 0 else {
            return String(localized: "This will use mobile data to download \u{201C}\(title)\u{201D}, even though Wi-Fi-only is on.", comment: "Confirmation. %@ is the book title")
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return String(localized: "This will use about \(size) of mobile data to download \u{201C}\(title)\u{201D}, even though Wi-Fi-only is on.", comment: "Confirmation. First %@ is a file size such as 412 MB, second is the book title")
    }

    /// Polish pass (DL-3): the single source of the auto-download gates (Wi-Fi, then power).
    nonisolated static func autoDownloadDeferral(wifiOnly: Bool, onWiFi: Bool, chargingOnly: Bool, isCharging: Bool) -> AutoDownloadDeferral? {
        if wifiOnly && !onWiFi { return .wifi }
        if chargingOnly && !isCharging { return .power }
        return nil
    }

    /// Polish pass (DL-2): the expected total for the "120 MB of 1.4 GB" line. When every
    /// track has reported, the sum of their sizes is exact; before that it is extrapolated
    /// from the book-level fraction (needs a little progress to be meaningful). 0 = unknown.
    nonisolated static func expectedTotalBytes(knownExpectedSum: Int64, tracksReported: Int, totalTracks: Int,
                                               written: Int64, progress: Double) -> Int64 {
        if totalTracks > 0, tracksReported >= totalTracks { return knownExpectedSum }
        guard progress >= 0.01, written > 0 else { return 0 }
        return Int64(Double(written) / progress)
    }

    /// Polish pass (DL-2): a remaining-time estimate, only once the smoothed speed is
    /// trustworthy (at least `minSamples` one-second-plus samples) and the answer is
    /// plausible (under two days). Otherwise nil, and the row shows bytes only.
    nonisolated static func etaSeconds(remainingBytes: Int64, bytesPerSecond: Double, samples: Int, minSamples: Int = 5) -> TimeInterval? {
        guard samples >= minSamples, bytesPerSecond > 1_000, remainingBytes > 0 else { return nil }
        let seconds = Double(remainingBytes) / bytesPerSecond
        return seconds <= 48 * 3600 ? seconds : nil
    }

    /// Smoothing for the speed estimate (exponential moving average).
    nonisolated static func smoothedSpeed(previous: Double, samples: Int, instant: Double) -> Double {
        samples == 0 ? instant : 0.3 * instant + 0.7 * previous
    }
}

enum DownloadFailureCopy {
    static let notFound = String(localized: "This book\u{2019}s files aren\u{2019}t on the server any more.", comment: "Download failure reason")
    static let outOfSpace = String(localized: "Not enough storage. Free up space and try again.", comment: "Download failure reason")
    static let signInAgain = String(localized: "Your sign-in has expired. Sign in again, then try again.", comment: "Download failure reason")
    static let serverBusy = String(localized: "Your server is busy. Try again in a moment.", comment: "Download failure reason")
    static let serverRefused = String(localized: "Your server couldn\u{2019}t send this book. Try again later.", comment: "Download failure reason")
    static let connection = String(localized: "The connection kept dropping. Check your connection and try again.", comment: "Download failure reason")
    static let generic = String(localized: "The download didn\u{2019}t finish. Try again.", comment: "Download failure reason")

    /// Polish pass (DL-5): house-style sentence for an HTTP failure. The code itself is
    /// never shown (the caller logs it).
    nonisolated static func message(forHTTPStatus code: Int) -> String {
        switch code {
        case 404, 410: return notFound
        case 401, 403: return signInAgain
        case 429, 500, 502, 503, 504: return serverBusy
        default: return serverRefused
        }
    }

    /// True for a full disk: Cocoa's write-out-of-space (640), POSIX ENOSPC (28), or either
    /// as the underlying error.
    nonisolated static func isOutOfSpace(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return true }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return isOutOfSpace(underlying) }
        return false
    }

    /// Polish pass (DL-5): sentence for a transport/disk error. Never includes the system
    /// description or code.
    nonisolated static func message(for error: Error) -> String {
        if isOutOfSpace(error) { return outOfSpace }
        if error is URLError { return connection }
        return generic
    }
}
/// Result of `DownloadManager.bulkDownloadPlan`: what to queue, what was skipped and why,
/// and whether the whole action is refused.
struct BulkDownloadPlan: Equatable {
    struct Skipped: Equatable {
        enum Reason: Equatable { case alreadyDownloaded, inFlight, podcast, overCap }
        let itemId: String
        let reason: Reason
    }
    enum Refusal: Equatable {
        case insufficientSpace, nothingToDownload

        var message: String {
            switch self {
            case .insufficientSpace: return String(localized: "Not enough free space for these downloads.")
            case .nothingToDownload: return String(localized: "Nothing to download. These books are already downloaded or downloading.")
            }
        }
    }

    /// Above this many books the UI asks first.
    static let confirmationThreshold = 5

    let toDownload: [LibraryItem]
    let skipped: [Skipped]
    let totalKnownBytes: Int64
    let unknownSizeCount: Int
    let wifiOnly: Bool
    let refusal: Refusal?
    /// D1: true when Wi-Fi-only is on and the device isn't on Wi-Fi: the books are queued
    /// and wait, rather than the whole selection being refused.
    var waitsForWiFi: Bool = false

    static func == (lhs: BulkDownloadPlan, rhs: BulkDownloadPlan) -> Bool {
        lhs.toDownload.map(\.id) == rhs.toDownload.map(\.id) && lhs.skipped == rhs.skipped
            && lhs.totalKnownBytes == rhs.totalKnownBytes && lhs.unknownSizeCount == rhs.unknownSizeCount
            && lhs.wifiOnly == rhs.wifiOnly && lhs.refusal == rhs.refusal
            && lhs.waitsForWiFi == rhs.waitsForWiFi
    }

    var needsConfirmation: Bool { toDownload.count > Self.confirmationThreshold }
    var overCapCount: Int { skipped.filter { $0.reason == .overCap }.count }

    /// e.g. "Download 12 books? About 4.8 GB. Respects your Wi-Fi-only setting."
    var summary: String {
        if let refusal { return refusal.message }
        let n = toDownload.count
        // One whole localized sentence per clause (no word-by-word assembly), joined by a space.
        var parts: [String] = [
            n == 1 ? String(localized: "Download 1 book?")
                   : String(localized: "Download \(n) books?", comment: "Bulk download confirmation. %lld is the number of books (2 or more)")
        ]
        if totalKnownBytes > 0 {
            let size = ByteCountFormatter.string(fromByteCount: totalKnownBytes, countStyle: .file)
            parts.append(unknownSizeCount > 0
                ? String(localized: "About \(size) plus \(unknownSizeCount) of unknown size.", comment: "Bulk download size estimate. First %@ is a file size such as 4.8 GB, then %lld is how many books have an unknown size")
                : String(localized: "About \(size).", comment: "Bulk download size estimate. %@ is a file size such as 4.8 GB"))
        }
        if wifiOnly { parts.append(String(localized: "Respects your Wi-Fi-only setting.")) }
        let already = skipped.filter { $0.reason == .alreadyDownloaded || $0.reason == .inFlight }.count
        if already > 0 { parts.append(String(localized: "\(already) already downloaded or downloading.", comment: "Bulk download note. %lld is a number of books")) }
        let podcasts = skipped.filter { $0.reason == .podcast }.count
        if podcasts > 0 {
            parts.append(podcasts == 1 ? String(localized: "1 podcast can\u{2019}t be downloaded.")
                                       : String(localized: "\(podcasts) podcasts can\u{2019}t be downloaded.", comment: "Bulk download note. %lld is a number of podcasts (2 or more)"))
        }
        if overCapCount > 0 { parts.append(String(localized: "Only the first \(n) will be downloaded; \(overCapCount) left out.", comment: "Bulk download cap note. First %lld is how many will be downloaded, second is how many are left out")) }
        let text = LocalizedText.sentences(parts)
        return text
    }
}

/// Batch 495 (REVIEW 2026-11-11 D6): the pure half of "Auto-delete finished downloads". Pinned by
/// `Batch495DownloadsAutoDeleteTests`.
nonisolated enum AutoDeletePlan {
    /// How long the Undo toast stays up (`MainTabView`); the files go when it does.
    static let undoWindow: Double = 8
    /// The removal happens anyway this long after it was scheduled if the toast never cleared
    /// (no screen showed it). Generous, so VoiceOver's persistent toast isn't cut short.
    static let fallbackDelay: Double = 120

    /// Downloaded books the server says are finished, minus the one playing, books kept with
    /// Undo, and books already waiting. Sorted so the toast's order is stable.
    /// Batch 499 (F21): `pinned` ("Keep Downloaded") is never a candidate either.
    static func candidates(downloaded: Set<String>, serverFinished: Set<String>, playingId: String?,
                           kept: Set<String>, alreadyPending: Set<String>, pinned: Set<String> = []) -> [String] {
        downloaded.intersection(serverFinished)
            .subtracting(kept)
            .subtracting(pinned)
            .subtracting(alreadyPending)
            .filter { $0 != playingId }
            .sorted()
    }

    /// Forgets a kept book once the server says it isn't finished any more (it's being listened
    /// to again), so finishing it next time removes it as usual. Books the server didn't report
    /// on (another account's, or no progress row) stay kept.
    static func prunedKept(_ kept: Set<String>, finishedById: [String: Bool]) -> Set<String> {
        kept.filter { finishedById[$0] != false }
    }

    /// The toast text, or nil when there's nothing pending.
    static func message(titles: [String]) -> String? {
        guard !titles.isEmpty else { return nil }
        if titles.count == 1 {
            let title = titles[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty {
                return String(localized: "Removing 1 finished download.", comment: "Auto-delete toast, one book with no known title")
            }
            return String(localized: "Removing the finished download of \u{201C}\(title)\u{201D}.",
                          comment: "Auto-delete toast with an Undo button. %@ is the book title.")
        }
        let count = titles.count.formatted()
        return String(localized: "Removing \(count) finished downloads.",
                      comment: "Auto-delete toast with an Undo button. %@ is a number of books (2 or more).")
    }
}
// MARK: - Storage cap (Batch 499, REVIEW 2026-11-11 F21)

/// "Keep downloads under N GB": which downloads to remove, oldest finished first. Pure; pinned by
/// `StorageCapPlanTests`. Only a finished, unpinned download that isn't playing or transferring is
/// ever a candidate, so an unfinished book is never removed to make room.
nonisolated enum StorageCapPlan {
    struct Candidate: Equatable {
        let id: String
        let bytes: Int64
        let isFinished: Bool
        /// Epoch ms the listener finished it, when known; undated finished downloads go last.
        let finishedAt: Double?
        let isPinned: Bool
        /// Loaded in the player, or still transferring.
        let isPlaying: Bool
    }

    struct Outcome: Equatable {
        let remove: [String]
        let freedBytes: Int64
        /// How far over the cap the downloads still are after removing `remove`.
        let stillOverBy: Int64
    }

    /// The cap in bytes, or nil when it is off (0 or less).
    static func capBytes(gigabytes: Int) -> Int64? {
        gigabytes > 0 ? Int64(gigabytes) * 1_000_000_000 : nil
    }

    static func plan(candidates: [Candidate], capBytes: Int64?) -> Outcome {
        guard let capBytes else { return Outcome(remove: [], freedBytes: 0, stillOverBy: 0) }
        var total = candidates.reduce(Int64(0)) { $0 + max(0, $1.bytes) }
        guard total > capBytes else { return Outcome(remove: [], freedBytes: 0, stillOverBy: 0) }
        let eligible = candidates
            .filter { $0.isFinished && !$0.isPinned && !$0.isPlaying && $0.bytes > 0 }
            .sorted { lhs, rhs in
                switch (lhs.finishedAt, rhs.finishedAt) {
                case let (l?, r?): return l == r ? lhs.id < rhs.id : l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.id < rhs.id
                }
            }
        var remove: [String] = []
        var freed: Int64 = 0
        for candidate in eligible where total > capBytes {
            remove.append(candidate.id)
            total -= candidate.bytes
            freed += candidate.bytes
        }
        return Outcome(remove: remove, freedBytes: freed, stillOverBy: max(0, total - capBytes))
    }

    /// The toast after a pass: what was removed, and, if it still isn't under, by how much.
    static func message(removedTitles: [String], freedBytes: Int64, stillOverBy: Int64) -> String {
        let freed = ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
        let over = ByteCountFormatter.string(fromByteCount: stillOverBy, countStyle: .file)
        if removedTitles.isEmpty {
            return String(localized: "Downloads are \(over) over your storage limit. Only finished downloads that aren\u{2019}t kept can be removed.",
                          comment: "Toast when the download storage cap is exceeded but nothing can be removed. %@ is a size like 1.2 GB")
        }
        let base: String
        if removedTitles.count == 1, let title = removedTitles.first?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            base = String(localized: "Removed \u{201C}\(title)\u{201D} (\(freed)) to stay under your storage limit.",
                          comment: "Toast after the download storage cap removed one finished download. First %@ is the title, second a size")
        } else {
            let count = removedTitles.count.formatted()
            base = String(localized: "Removed \(count) finished downloads (\(freed)) to stay under your storage limit.",
                          comment: "Toast after the download storage cap removed several finished downloads. First %@ is a count, second a size")
        }
        if stillOverBy > 0 {
            return base + " " + String(localized: "Still \(over) over.", comment: "Appended to the storage cap toast when removing finished downloads wasn\u{2019}t enough. %@ is a size")
        }
        return base
    }
}
