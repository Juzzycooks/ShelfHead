// The select-mode action bar and the bulk Remove Download plan.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

// MARK: - Select mode action bar (Library browse plan §3.2, 2026-10-05)

/// The bulk actions along the bottom while selecting: Up Next, Download, Remove (Batch 496,
/// D5), Mark Finished, each an icon with a text label. Its own view so the per-book download reads
/// (which change at transfer-callback rate) invalidate only this bar, not the Library body
/// (the same reason as `LibraryGridTile`, Item 10).
///
/// It is a floating glass pill (the player's floating-chip family), not a hand-built copy of
/// the system toolbar.
struct LibrarySelectionBar: View {
    let selected: [LibraryItem]
    /// Hidden when the result set is already "Downloaded only" (plan §5).
    let showsDownload: Bool
    /// Server reachable (Download and Mark Finished need it; Up Next is local).
    let serverReachable: Bool
    let isMarkingFinished: Bool
    let markingCount: Int
    let onUpNext: () -> Void
    let onDownload: () -> Void
    /// Batch 496 (REVIEW 2026-11-11 D5).
    let onRemoveDownloads: () -> Void
    let onMarkFinished: () -> Void
    @State private var downloadManager = DownloadManager.shared

    var body: some View {
        let count = selected.count
        // Batch 496 (D5): Remove works offline (it only touches this device), so only the
        // selection's downloaded count and a running Mark Finished turn it off.
        let downloadedCount = selected.filter { downloadManager.isDownloaded(itemId: $0.id) }.count
        // Plan §3.2 "Disabled states": Download is off when every selected book is already
        // downloaded or downloading, or is a podcast (podcasts aren't downloadable).
        let anyDownloadable = selected.contains {
            !$0.isPodcast && !downloadManager.isDownloaded(itemId: $0.id) && !downloadManager.isDownloading(itemId: $0.id)
        }
        let status = LibraryView.selectionStatusLine(
            isMarkingFinished: isMarkingFinished, markingCount: markingCount, serverReachable: serverReachable
        )
        VStack(spacing: Space.s) {
            if let status {
                HStack(spacing: 6) {
                    if isMarkingFinished {
                        ProgressView().controlSize(.small).shelfSpinner()
                    } else {
                        Image(systemName: "wifi.slash").accessibilityHidden(true)
                    }
                    Typo.supporting(Text(status))
                }
                .foregroundStyle(Color.shelfMuted)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
            HStack(spacing: 0) {
                actionButton(.upNext, count: count, enabled: count > 0 && !isMarkingFinished,
                             disabledHint: nil, action: onUpNext)
                if showsDownload {
                    actionButton(.download, count: count,
                                 enabled: count > 0 && serverReachable && anyDownloadable && !isMarkingFinished,
                                 disabledHint: !serverReachable
                                    ? String(localized: "Needs your server", comment: "VoiceOver hint on a disabled bulk action in the Library select bar")
                                    : (count > 0 && !anyDownloadable
                                        ? String(localized: "Already downloaded or downloading", comment: "VoiceOver hint on the disabled bulk Download action")
                                        : nil),
                                 action: onDownload)
                }
                actionButton(.removeDownload, count: downloadedCount,
                             enabled: downloadedCount > 0 && !isMarkingFinished,
                             disabledHint: count > 0 && downloadedCount == 0
                                ? String(localized: "None of these are downloaded", comment: "VoiceOver hint on the disabled bulk Remove Download action")
                                : nil,
                             action: onRemoveDownloads)
                actionButton(.markFinished, count: count,
                             enabled: count > 0 && serverReachable && !isMarkingFinished,
                             disabledHint: !serverReachable
                                ? String(localized: "Needs your server", comment: "VoiceOver hint on a disabled bulk action in the Library select bar")
                                : nil,
                             action: onMarkFinished)
            }
            .padding(.horizontal, Space.s)
            .glassPill(Capsule(), interactive: false)
        }
        .padding(.horizontal, Space.pageH)
        .padding(.top, Space.s)
        .padding(.bottom, Space.s)
    }

    private func actionButton(_ action: LibraryView.BulkAction, count: Int, enabled: Bool,
                              disabledHint: String?, action perform: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            perform()
        } label: {
            VStack(spacing: 3) {
                Typo.metadata(Image(systemName: action.systemImage))
                Typo.fine(Text(action.title), weight: .medium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Color.shelfCream)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(LibraryView.bulkActionLabel(action, count: count))
        .accessibilityHint(enabled ? "" : (disabledHint ?? ""))
    }
}

/// Batch 496 (REVIEW 2026-11-11 D5): what a bulk Remove Download will remove: the selected books
/// that are downloaded (each once, in selection order) and their size on disk. The size is the
/// measured one where `DownloadManager` has it, else the server's figure for the book, else 0
/// (the dialog then leaves the size out). Pure, pinned by `Batch496LibraryBulkRemoveTests`.
nonisolated struct BulkRemovalPlan: Equatable {
    let itemIds: [String]
    let totalBytes: Int64
    var count: Int { itemIds.count }

    static func make(_ candidates: [(id: String, serverSize: Int?)],
                     isDownloaded: (String) -> Bool,
                     storedBytes: [String: Int64]) -> BulkRemovalPlan {
        var ids: [String] = []
        var seen = Set<String>()
        var total: Int64 = 0
        for candidate in candidates where isDownloaded(candidate.id) && seen.insert(candidate.id).inserted {
            ids.append(candidate.id)
            if let stored = storedBytes[candidate.id], stored > 0 {
                total += stored
            } else if let size = candidate.serverSize, size > 0 {
                total += Int64(size)
            }
        }
        return BulkRemovalPlan(itemIds: ids, totalBytes: total)
    }
}
