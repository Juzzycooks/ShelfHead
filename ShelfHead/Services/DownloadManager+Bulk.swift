// Bulk downloads (Library multi-select), the free-space check and the automatic-download gates.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation
import UIKit

extension DownloadManager {
    // MARK: Bulk download (library multi-select)

    /// Bytes available on the downloads volume, or nil when it can't be read (the planner
    /// then fails open, like `hasSpaceAvailable`).
    func availableBytes() -> Int64? {
        volumeAvailableBytes()
    }

    /// Batch 496 (REVIEW 2026-11-11 D4): the same reading, callable off the main thread, for
    /// Settings › Downloads' "Free on this iPhone" row. Displaying it to the person is the
    /// disk-space required reason 85F4.1 (PrivacyInfo.xcprivacy).
    nonisolated func volumeAvailableBytes() -> Int64? {
        guard let values = try? downloadsRoot().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return available
    }

    /// Plans a multi-book download. Checked once up front so 50 calls to `downloadBook`
    /// don't overwrite the same banner 50 times. Pure: all state arrives as parameters.
    /// Eligible books beyond `cap` are reported as skipped (`.overCap`), never queued.
    nonisolated static func bulkDownloadPlan(items: [LibraryItem],
                                             isDownloaded: (String) -> Bool,
                                             isDownloading: (String) -> Bool,
                                             wifiOnly: Bool,
                                             onWiFi: Bool,
                                             freeBytes: Int64?,
                                             cap: Int = 50) -> BulkDownloadPlan {
        var toDownload: [LibraryItem] = []
        var skipped: [BulkDownloadPlan.Skipped] = []
        var seen = Set<String>()
        for item in items {
            guard seen.insert(item.id).inserted else { continue }   // duplicate selection
            if item.isPodcast { skipped.append(.init(itemId: item.id, reason: .podcast)) }
            else if isDownloaded(item.id) { skipped.append(.init(itemId: item.id, reason: .alreadyDownloaded)) }
            else if isDownloading(item.id) { skipped.append(.init(itemId: item.id, reason: .inFlight)) }
            else if toDownload.count >= max(cap, 0) { skipped.append(.init(itemId: item.id, reason: .overCap)) }
            else { toDownload.append(item) }
        }
        var totalBytes: Int64 = 0
        var unknown = 0
        for item in toDownload {
            if let size = item.size, size > 0 { totalBytes += Int64(size) } else { unknown += 1 }
        }
        var refusal: BulkDownloadPlan.Refusal?
        if toDownload.isEmpty {
            refusal = .nothingToDownload
        } else if let free = freeBytes, totalBytes > 0, free <= totalBytes + 10_000_000 {
            refusal = .insufficientSpace
        }
        return BulkDownloadPlan(toDownload: toDownload, skipped: skipped, totalKnownBytes: totalBytes,
                                unknownSizeCount: unknown, wifiOnly: wifiOnly, refusal: refusal,
                                waitsForWiFi: wifiOnly && !onWiFi)
    }

    /// Convenience that feeds the planner from live state.
    func bulkDownloadPlan(for items: [LibraryItem]) -> BulkDownloadPlan {
        Self.bulkDownloadPlan(items: items,
                              isDownloaded: { self.isDownloaded(itemId: $0) },
                              isDownloading: { self.isDownloading(itemId: $0) },
                              wifiOnly: SettingsStore.wifiOnlyDownloads,
                              onWiFi: NetworkMonitor.shared.isOnWiFi,
                              freeBytes: availableBytes())
    }

    /// Enqueues every book in the plan through `downloadBook`. A refused plan sets
    /// `downloadError` once and queues nothing; per-book synchronous failures are
    /// collapsed into a single `downloadError` at the end.
    func downloadBooks(_ plan: BulkDownloadPlan) {
        if let message = plan.refusal?.message {
            downloadError = message
            return
        }
        let prior = downloadError
        var failures = 0
        for item in plan.toDownload {
            downloadError = nil
            downloadBook(item, announceWait: false)
            if downloadError != nil { failures += 1 }
        }
        if failures > 0 {
            downloadError = failures == 1 ? String(localized: "1 book couldn\u{2019}t be queued for download.")
                                          : String(localized: "\(failures) books couldn\u{2019}t be queued for download.", comment: "%lld is a number of books (2 or more)")
        } else {
            downloadError = prior
            // D1: the whole selection was accepted; say once that it will wait.
            if plan.waitsForWiFi { downloadInfo = DownloadPolicyStatus.willDownloadOnWiFiMessage }
        }
    }

    /// Whether the volume containing the downloads folder reports at least `bytes`
    /// available. Fails open (returns true) if the check itself can't be performed, so
    /// a filesystem quirk never blocks a download outright — this is a best-effort
    /// heads-up, not a hard guarantee (the actual write can still fail).
    func hasSpaceAvailable(atLeast bytes: Int64) -> Bool {
        guard let values = try? downloadsRoot().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let available = values.volumeAvailableCapacityForImportantUsage else {
            return true
        }
        // Ask for a little headroom beyond the raw file size (manifest/track overhead).
        return available > bytes + 10_000_000
    }

    /// True when download *policies* (Wi-Fi-only, charging-only) currently permit an
    /// automatic download. Manual downloads bypass the charging rule.
    var autoDownloadPolicyAllows: Bool {
        liveAutoDownloadDeferral() == nil
    }

    /// Polish pass (DL-3): the gate that would hold an automatic download back right now.
    private func liveAutoDownloadDeferral() -> AutoDownloadDeferral? {
        let state = UIDevice.current.batteryState
        return DownloadPolicyStatus.autoDownloadDeferral(
            wifiOnly: SettingsStore.wifiOnlyDownloads, onWiFi: NetworkMonitor.shared.isOnWiFi,
            chargingOnly: SettingsStore.downloadWhileChargingOnly,
            isCharging: state == .charging || state == .full)
    }

    func noteCoverCacheCleared() { coverCacheRevision += 1 }

    /// Polish pass (DL-3): what the Downloads screen should say, re-checked against the
    /// live gates so a line recorded on cellular disappears once Wi-Fi is back, even
    /// before the next auto-download pass runs.
    var currentAutoDownloadDeferral: AutoDownloadDeferral? {
        autoDownloadDeferral == nil ? nil : liveAutoDownloadDeferral()
    }

    private func noteAutoDownloadGate() -> Bool {
        let deferral = liveAutoDownloadDeferral()
        if autoDownloadDeferral != deferral { autoDownloadDeferral = deferral }
        return deferral == nil
    }

    /// Auto-downloads the given items if enabled and current policies allow it.
    func autoDownloadIfEnabled(_ items: [LibraryItem]) {
        guard SettingsStore.autoDownloadContinueListening, noteAutoDownloadGate() else { return }
        let removed = loadUserRemovedItems()
        let failed = Set(failedDownloads.keys)
        for item in items where Self.shouldAutoDownload(itemId: item.id, isDownloaded: isDownloaded(itemId: item.id),
                                                        isDownloading: isDownloading(itemId: item.id),
                                                        userRemoved: removed, failed: failed) {
            downloadBook(item, automatic: true)
        }
    }

    /// Policy-gated single download used by automatic flows (e.g. series auto-download).
    /// Silently no-ops when Wi-Fi/charging policy isn't met (no error toast).
    func autoDownloadIfAllowed(_ item: LibraryItem) {
        guard noteAutoDownloadGate(),
              Self.shouldAutoDownload(itemId: item.id, isDownloaded: isDownloaded(itemId: item.id),
                                      isDownloading: isDownloading(itemId: item.id),
                                      userRemoved: loadUserRemovedItems(), failed: Set(failedDownloads.keys)) else { return }
        downloadBook(item, automatic: true)
    }
}
