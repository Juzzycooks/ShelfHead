// BookDetailView's podcast episode list section and its played/unplayed helpers.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    // MARK: - Chapters Section

    // MARK: - Podcast Episodes Section

    /// A podcast show's episode list, in place of the book Play/download/chapters UI —
    /// each episode is its own independent listen (own audio file, own progress),
    /// started via `PlayerViewModel.startEpisodePlayback`. Batch 499 (REVIEW 2026-11-11 F4c):
    /// each row also has a download control (`EpisodeDownloadButton`); a downloaded episode
    /// plays from the device. Episodes that aren't downloaded still stream.
    var episodesSection: some View {
        // L3: Unplayed/All and Newest/Oldest (view-local, like Apple Podcasts' show page).
        let episodes = PodcastEpisodeList.visible(
            displayItem.media?.episodes ?? [], filter: episodeFilter, order: episodeOrder,
            isFinished: { isEpisodeFinished($0) })
        let total = displayItem.media?.episodes?.count ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Typo.cardTitle(Text("Episodes (\(episodes.count))"))
                    .foregroundStyle(Color.shelfCream)
                Spacer(minLength: 0)
                if total > 0 {
                    Menu {
                        Picker("Show", selection: $episodeFilter) {
                            Text("Unplayed").tag(PodcastEpisodeList.Filter.unplayed)
                            Text("All Episodes").tag(PodcastEpisodeList.Filter.all)
                        }
                        Picker("Order", selection: $episodeOrder) {
                            Text("Newest First").tag(PodcastEpisodeList.Order.newestFirst)
                            Text("Oldest First").tag(PodcastEpisodeList.Order.oldestFirst)
                        }
                    } label: {
                        Label("Filter and Sort Episodes", systemImage: "line.3.horizontal.decrease.circle")
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .foregroundStyle(Color.shelfAmberText)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
            }

            if episodes.isEmpty {
                Typo.metadata(Text(total == 0 ? "No episodes found for this podcast."
                                              : "No unplayed episodes."))
                    .foregroundStyle(Color.shelfMuted)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(episodes) { episode in
                        let finished = isEpisodeFinished(episode)
                        PodcastEpisodeRow(
                            episode: episode,
                            progress: libraryViewModel.progressFor(episodeId: episode.id),
                            isFinishedOverride: finished,
                            isNowPlaying: playerViewModel.currentBook?.id == displayItem.id
                                && playerViewModel.currentEpisode?.id == episode.id,
                            onTap: {
                            Haptics.selection()
                            // UI-10 / L3: the player is an overlay; close a presenting sheet first.
                            closeSheetIfModal()
                            // Critique 2026-10-06 (harden): an episode tap that replaces the
                            // loaded book (or another episode) offers "Playing instead of …
                            // Undo"; the pinned bar already names what it replaces.
                            Task { await playerViewModel.startPlaybackOfferingUndo(for: displayItem, episode: episode) }
                            },
                            downloadItem: displayItem,   // Batch 499 (F4c)
                            onShowDetails: { episodeDetails = episode }   // Batch 505 (B4)
                        )
                        // L3: mark played/unplayed. Play Next / Add to Up Next queue this episode
                        // (an Up Next entry can carry one, so two episodes of a show can be queued).
                        .contextMenu {
                            if !(playerViewModel.currentBook?.id == displayItem.id
                                 && playerViewModel.currentEpisode?.id == episode.id) {
                                Button {
                                    playerViewModel.playNext(displayItem, episode: episode)   // Batch 495 (V7): playNext gives the feedback
                                } label: {
                                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                                }
                                Button {
                                    playerViewModel.addToQueue(displayItem, episode: episode)   // Batch 495 (V7): addToQueue gives the feedback
                                } label: {
                                    Label("Add to Up Next", systemImage: "text.badge.plus")
                                }
                            }
                            Button {
                                setEpisode(episode, finished: !finished)
                            } label: {
                                if finished {
                                    Label("Mark as Unplayed", systemImage: "circle")
                                } else {
                                    Label("Mark as Played", systemImage: "checkmark.circle")
                                }
                            }
                            // Batch 505 (scan 2026-12-11 B4): the row shows two lines of notes and
                            // a tap plays, so the full notes open from here (and the row's ⓘ).
                            Button {
                                episodeDetails = episode
                            } label: {
                                Label("Details", systemImage: "info.circle")
                            }
                        }
                        if episode.id != episodes.last?.id {
                            Divider().background(Color.shelfSurface)
                        }
                    }
                }
            }
        }
        .padding(16)
        .shelfCardStyle()
        .sheet(item: $episodeDetails) { episode in
            PodcastEpisodeDetailsSheet(episode: episode, showTitle: displayItem.title)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    /// Server progress, overridden locally right after a mark so the row updates at once.
    private func isEpisodeFinished(_ episode: PodcastEpisode) -> Bool {
        episodePlayedOverride[episode.id] ?? libraryViewModel.progressFor(episodeId: episode.id)?.isFinished ?? false
    }

    private func setEpisode(_ episode: PodcastEpisode, finished: Bool) {
        let itemId = displayItem.id
        episodePlayedOverride[episode.id] = finished
        Haptics.selection()
        Task {
            do {
                if let progress = try await AudiobookshelfAPI.shared.setEpisodeFinished(
                    itemId: itemId, episodeId: episode.id, isFinished: finished) {
                    libraryViewModel.applyRemoteProgress(progress)
                }
            } catch {
                episodePlayedOverride[episode.id] = nil
                ShelfLog.error(.sync, "Mark episode \(finished ? "played" : "unplayed") failed: \(error.localizedDescription)")
            }
        }
    }
}
