// BookDetailView's detail loading and refresh, the failed-load Retry row, the mini player and
// Undo toast registrations, progress actions and the share card set-up.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    /// Polish pass (J3-4 / CR-3): the detail fetch used to be silent on failure and the spinner
    /// also waited on bookmarks. Now a failed fetch falls back to the local download manifest
    /// (so a downloaded book still shows chapters offline), else shows a Retry row, and the
    /// spinner clears as soon as the detail is settled — bookmarks load after.
    func loadDetail() async {
        detailLoadFailed = false
        isLoading = true
        // Strip the description's HTML once here, not in body — NSAttributedString
        // HTML parsing is expensive and was running on every re-render.
        strippedDescription = (item.description ?? "").strippingHTML
        var detailed = await libraryViewModel.getItemDetail(itemId: item.id)
        if Task.isCancelled { return }
        if detailed == nil {
            // Offline / unreachable: a downloaded book carries its chapters in the manifest.
            if let local = DownloadManager.shared.libraryItem(for: item.id) {
                // Only adopt the manifest copy when it adds chapters the row item lacks, so
                // it never replaces richer metadata the caller already passed in.
                if item.chapters.isEmpty, !local.chapters.isEmpty { detailed = local }
            } else {
                detailLoadFailed = true
            }
        }
        if let detailed {
            detailedItem = detailed
            TranscriptionCenter.shared.noteBookLanguage(detailed.media?.metadata?.language, for: detailed.id)
            if let d = detailed.description, !d.isEmpty {
                strippedDescription = d.strippingHTML
            }
            updateRecapOffer(for: detailed)
            if !detailed.isPodcast, let f = RecapGenerator.facts(for: detailed, description: strippedDescription) {
                recapText = RecapGenerator.templateRecap(f)
                Task {
                    if let m = await RecapGenerator.modelRecap(f) {
                        recapText = m
                        recapIsGenerated = true
                    }
                }
            }
        }
        isLoading = false
        await reloadBookmarks(itemId: item.id)
    }

    /// "Couldn’t load details · Retry", shown when the detail fetch failed and there is no
    /// local copy to fall back on (Polish pass J3-4).
    var detailLoadFailedRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(Color.shelfMuted)
                .accessibilityHidden(true)
            Typo.supporting(Text("Couldn’t load the full details. Check your connection and try again."))
                .foregroundStyle(Color.shelfMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Haptics.selection()
                Task { await loadDetail() }
            } label: {
                Typo.supporting(Text("Retry"), weight: .semibold)
                    .foregroundStyle(Color.shelfAmberText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retry loading details")
        }
        .padding(.horizontal, 4)
    }

    /// Critique 2026-10-06 (distill): whether this screen's pinned bar should replace the mini
    /// player. In a sheet (root or pushed inside one) the sheet already covers the mini player.
    var suppressesMiniPlayer: Bool {
        MiniPlayerSuppression.detailSuppresses(
            isPodcast: displayItem.isPodcast,
            isEbookOnly: displayItem.isEbookOnly,
            inSheet: isPresentedModally || inheritedSheetDismiss != nil)
    }

    /// Registers this screen with `PlayerViewModel.miniPlayerSuppression` while it is on screen
    /// and its bar has a play control; releases it otherwise. The release waits one run-loop
    /// turn and quotes its token, so pushing book → book (the old one disappears, the new one
    /// appears) never shows the mini player for a frame, and a quick return to this screen
    /// isn't undone by its own late release. Animated unless Reduce Motion is on.
    func updateMiniPlayerSuppression() {
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.25)
        let owner = miniPlayerSuppressionOwner
        let player = playerViewModel
        if isOnScreen && suppressesMiniPlayer {
            guard miniPlayerSuppressionToken == nil else { return }
            withAnimation(animation) {
                miniPlayerSuppressionToken = player.miniPlayerSuppression.register(owner, tab: shelfTabIndex)
            }
        } else if let token = miniPlayerSuppressionToken {
            miniPlayerSuppressionToken = nil
            DispatchQueue.main.async {
                withAnimation(animation) {
                    player.miniPlayerSuppression.release(owner, token: token)
                }
            }
        }
    }

    /// Critique 2026-10-06 (harden): whether this screen shows the single-book Undo toast. In a
    /// sheet (root or pushed inside one) always; pushed in a tab while it is the registered host.
    var hostsProgressUndo: Bool {
        isPresentedModally || inheritedSheetDismiss != nil || progressToastToken != nil
    }

    /// Registers this pushed screen as the Undo toast's host while it is on screen, so
    /// `ContentView`'s root copy (which would land on the pinned bar) stands down. Same
    /// token-checked, one-run-loop-deferred release as `updateMiniPlayerSuppression()`.
    func updateProgressToastHost() {
        let inSheet = isPresentedModally || inheritedSheetDismiss != nil
        let owner = miniPlayerSuppressionOwner
        let player = playerViewModel
        if isOnScreen && !inSheet {
            guard progressToastToken == nil else { return }
            progressToastToken = player.progressToastHosts.register(owner, tab: shelfTabIndex)
        } else if let token = progressToastToken {
            progressToastToken = nil
            DispatchQueue.main.async {
                player.progressToastHosts.release(owner, token: token)
            }
        }
    }

    /// Runs a progress mutation, then refreshes the detail so the UI reflects it.
    func runProgressAction(_ action: @escaping () async -> Bool) {
        Task {
            _ = await action()
            if let refreshed = await libraryViewModel.getItemDetail(itemId: item.id) {
                detailedItem = refreshed
            }
        }
    }

    /// Loads the cover, builds the card data, and opens the swipeable style picker.
    @MainActor
    func presentShare() async {
        async let coverA = ShareCardRenderer.loadCover(itemId: displayItem.id)
        async let statsA = AudiobookshelfAPI.shared.getListeningStats()
        async let sessionsA = AudiobookshelfAPI.shared.getListeningSessions(itemsPerPage: 100)
        let cover = await coverA
        let statsModel = try? await statsA
        let sessions = (try? await sessionsA) ?? []
        let duration = displayItem.duration
        let progress = min(max(resolvedProgress, 0), 1)
        let listened = duration * progress
        let speed = SettingsStore.resolvedSpeed(forItem: displayItem.id)
        let speedStr = speed == speed.rounded() ? "\(Int(speed))×" : "\(speed)×"
        let progressData = ProgressShareData(
            progress: progress,
            listened: listened.formattedDuration,
            remaining: "\(max(duration - listened, 0).formattedDuration) remaining",
            speed: speedStr,
            chapters: displayChapters.count
        )
        let stats = ListeningStatistics.from(stats: statsModel, sessions: sessions,
                                             finishedBooks: libraryViewModel.finishedBooksCount,
                                             streak: libraryViewModel.listeningStreak)
        let completion = resolvedFinished ? CompletionShareData(
            totalTime: duration.formattedDuration,
            finishedInDays: nil,
            bookNumber: libraryViewModel.finishedBooksCount) : nil
        let ctx = ShareCardContext(
            itemId: displayItem.id,
            serverId: AuthStore.shared.serverURL,
            userId: AccountStore.currentAccountId ?? "",
            cover: cover,
            title: displayItem.title,
            author: displayItem.authorName,
            narrator: displayItem.narratorName,
            quote: nil,
            chapter: nil,
            progress: progressData,
            completion: completion,
            statistics: stats,
            isFinished: resolvedFinished
        )
        shareSession = ShareSession(context: ctx)
    }
}
