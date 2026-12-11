// The persisted download-queue record and the queue's pure decisions.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation
import UIKit

/// Batch 496 (REVIEW 2026-11-11 D2): one book in the persisted download queue
/// (`DownloadManager.downloadQueueKey`). Enough to show and restart a waiting book after a
/// relaunch, when it may have no manifest yet.
nonisolated struct DownloadQueueRecord: Codable, Equatable {
    let itemId: String
    var title: String
    var sizeBytes: Int64
    /// Started by auto-download (queues behind hand-started books).
    var automatic: Bool
    var paused: Bool
    /// Its first start ran, so tracks may already be on disk.
    var started: Bool
}

/// Batch 496 (REVIEW 2026-11-11 D2): the pure decisions behind the download queue, pinned by
/// `Batch496DownloadsQueueTests`. A book is "running" when it is neither waiting nor paused.
nonisolated enum DownloadQueuePlan {
    /// Books transferring at once while the app is in the foreground. Two keeps one large book
    /// from holding up everything behind it without splitting the connection many ways.
    static let maxConcurrentBooks = 2

    /// Batch 497: whether a battery-state change should try to admit waiting books: only when
    /// "charging only" is on and the phone went from not charging to charging or full.
    static func batteryChangeWarrantsAdvance(from previous: UIDevice.BatteryState, to current: UIDevice.BatteryState,
                                             chargingOnly: Bool) -> Bool {
        guard chargingOnly else { return false }
        let wasCharging = previous == .charging || previous == .full
        let isCharging = current == .charging || current == .full
        return isCharging && !wasCharging
    }

    struct Entry: Equatable {
        let id: String
        var isQueued: Bool
        var isPaused: Bool
        var hasStarted: Bool
        var isAutomatic: Bool

        init(id: String, isQueued: Bool, isPaused: Bool = false, hasStarted: Bool = false, isAutomatic: Bool = false) {
            self.id = id
            self.isQueued = isQueued
            self.isPaused = isPaused
            self.hasStarted = hasStarted
            self.isAutomatic = isAutomatic
        }

        var isRunning: Bool { !isQueued && !isPaused }
    }

    /// Where a new book goes. An automatic book goes to the end; a hand-started one goes ahead
    /// of the first automatic book that hasn't started transferring (waiting or paused), so
    /// auto-downloads never hold up something the listener asked for.
    static func insertionIndex(automatic: Bool, queue: [Entry]) -> Int {
        guard !automatic else { return queue.count }
        return queue.firstIndex { $0.isAutomatic && !$0.isRunning } ?? queue.count
    }

    /// Download Next: the book moves to just before the first waiting book. Running and paused
    /// books keep their places.
    static func movedToFront(_ id: String, in queue: [Entry]) -> [Entry] {
        guard let from = queue.firstIndex(where: { $0.id == id }) else { return queue }
        var result = queue
        let entry = result.remove(at: from)
        let to = result.firstIndex { $0.isQueued } ?? result.count
        result.insert(entry, at: min(to, from))
        return result
    }

    /// Waiting books to start now, in queue order. `limit` nil means no limit (the app is in
    /// the background). Offline, a book that has never started is left waiting: its first step
    /// is fetching the item from the server, which would only fail. An automatic book that has
    /// never started also waits while the auto-download policy (Wi-Fi only, charging only)
    /// says no, exactly as it would have been held back before it joined the queue.
    static func booksToStart(_ queue: [Entry], limit: Int?, isConnected: Bool,
                             automaticAllowed: Bool = true) -> [String] {
        let running = queue.filter(\.isRunning).count
        var slots = limit.map { max(0, $0 - running) } ?? Int.max
        var result: [String] = []
        for entry in queue where entry.isQueued && slots > 0 {
            if !isConnected && !entry.hasStarted { continue }
            if !automaticAllowed && entry.isAutomatic && !entry.hasStarted { continue }
            result.append(entry.id)
            slots -= 1
        }
        return result
    }

    /// 1-based place among the waiting books, or nil when the book isn't waiting.
    static func waitingPosition(of id: String, in queue: [Entry]) -> Int? {
        let waiting = queue.filter(\.isQueued)
        return waiting.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    /// "Queued · 3rd", the row status for a waiting book.
    static func queuedLabel(position: Int, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .ordinal
        let ordinal = formatter.string(from: NSNumber(value: position)) ?? position.formatted()
        return String(localized: "Queued \u{00B7} \(ordinal)",
                      comment: "Download row status for a book waiting its turn. %@ is its place in the queue as an ordinal, e.g. 3rd.")
    }

    /// The queue after `activeDownloads` changed: ids no longer tracked go, tracked ids the
    /// queue didn't know are appended in the order given.
    static func syncedOrder(_ order: [String], tracked: [String]) -> [String] {
        let trackedSet = Set(tracked)
        var seen = Set<String>()
        var result: [String] = []
        for id in order where trackedSet.contains(id) && seen.insert(id).inserted { result.append(id) }
        for id in tracked where seen.insert(id).inserted { result.append(id) }
        return result
    }

    /// After a relaunch: books the saved queue doesn't name (already transferring before it
    /// was saved, or from a build without the queue) first, then the saved order.
    static func restoredOrder(saved: [String], untracked: [String]) -> [String] {
        syncedOrder(untracked + saved, tracked: untracked + saved)
    }

    enum RestoreAction: Equatable {
        /// Finished, failed or now a repair: not part of the queue any more.
        case drop
        /// Already rebuilt (paused restore or in-flight adoption). `requeue` puts a book that
        /// was waiting to continue (resumed, but not yet started again) back in line.
        case keep(requeue: Bool)
        /// Only the record knows it: recreate it as waiting, or paused.
        case create(paused: Bool)
    }

    static func restoreAction(record: DownloadQueueRecord, isDownloaded: Bool, isFailed: Bool,
                              existing: (isPaused: Bool, isRepair: Bool)?, hasLiveTasks: Bool) -> RestoreAction {
        if isDownloaded || isFailed { return .drop }
        guard let existing else { return .create(paused: record.paused) }
        if existing.isRepair { return .drop }
        if existing.isPaused && !record.paused && !hasLiveTasks { return .keep(requeue: true) }
        return .keep(requeue: false)
    }
}
