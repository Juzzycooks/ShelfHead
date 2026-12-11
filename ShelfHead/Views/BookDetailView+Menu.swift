// BookDetailView's ⋯ (more options) menu: its sections and rows, Send to E-reader, Share
// Progress, plus the pure `BookDetailSendShareRows` the menu reads.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI

extension BookDetailView {
    /// Nav-bar miscellany menu contents; shared by the legacy Menu and the iOS 27 system
    /// overflow menu (iPhone Duo §2).
    ///
    /// Batch 505 (scan 2026-12-11 B5): the menu had grown back to about eleven flat rows. It is
    /// now four groups, each a `Section` (a menu draws a separator between sections): queue,
    /// send and share, lists, progress. The send-and-share rows fold into one "Send & Share"
    /// submenu when there are two or more of them (`BookDetailSendShareRows`); a lone row stays
    /// at the top level, since a submenu of one only adds a tap. Every row keeps its own
    /// condition and label. Reset Progress (destructive) stays last. Batch 449's icon row is
    /// unchanged.
    @ViewBuilder var moreOptionsMenuContent: some View {
        Section { queueMenuRows }
        sendShareMenuSection
        Section { listMenuRows }
        Section { progressMenuRows }
    }

    /// Another book is loaded: Batch 449's icon row (Play Next, Up Next, Share) shows.
    private var showsQueueIconRow: Bool {
        playerViewModel.currentBook != nil && playerViewModel.currentBook?.id != displayItem.id
    }

    @ViewBuilder private var queueMenuRows: some View {
        // Batch 449: the menu had grown to seven rows. When another book is playing, the two Up
        // Next actions and Share sit in one row of icons at the top (`ControlGroup` inside a menu,
        // iOS 15+), so the list itself is three rows. Download Series left the menu: the series
        // page (the series link in the header) has Download All.
        if showsQueueIconRow {
            ControlGroup {
                Button {
                    playerViewModel.playNext(displayItem)
                } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
                Button {
                    playerViewModel.addToQueue(displayItem)
                } label: {
                    Label(String(localized: "Up Next", comment: "Book Detail menu: short label for Add to Up Next in the row of icons"),
                          systemImage: "text.badge.plus")
                }
                .accessibilityLabel("Add to Up Next")
                shareProgressButton(title: String(localized: "Share", comment: "Book Detail menu: short label for Share Progress in the row of icons"))
            }
        }

        // Series action (best-effort; see nextInSeries).
        if displayItem.seriesName != nil {
            Button {
                Task {
                    // Critique 2026-10-06 (harden): a miss used to do nothing at all.
                    if let next = await libraryViewModel.nextInSeries(after: displayItem) {
                        playerViewModel.addToQueue(next)
                    } else {
                        menuNotice = Self.noNextInSeriesNotice
                    }
                }
            } label: {
                Label("Queue Next in Series", systemImage: "books.vertical")
            }
        }
    }

    /// Batch 505 (B5): which send-and-share rows this book offers, from the same conditions
    /// each row had before.
    private var sendShareRows: BookDetailSendShareRows {
        BookDetailSendShareRows.make(
            hasEbookFile: displayItem.media?.ebookFile != nil,
            hasEReaderDevices: !eReaderDevices.isEmpty,
            isSocialAvailable: householdStore.isSocialAvailable,
            isPodcast: displayItem.isPodcast,
            isEbookOnly: displayItem.isEbookOnly,
            canCreateListeningLink: ListeningLink.canCreate(user: authViewModel.currentUser),
            canSendToWatch: WatchSessionManager.shared.canSendDownloadToWatch,
            shareProgressInIconRow: showsQueueIconRow)
    }

    @ViewBuilder private var sendShareMenuSection: some View {
        let rows = sendShareRows
        if rows.usesSubmenu {
            Section {
                Menu {
                    sendShareMenuRows(rows)
                } label: {
                    Label(String(localized: "Send & Share", comment: "Book Detail menu: submenu holding Send to E-reader, Recommend, Listening Link, Download to Apple Watch and Share Progress"),
                          systemImage: "square.and.arrow.up.on.square")
                }
            }
        } else if rows.count > 0 {
            Section { sendShareMenuRows(rows) }
        }
    }

    @ViewBuilder private func sendShareMenuRows(_ rows: BookDetailSendShareRows) -> some View {
        // Batch 490 (REVIEW 2026-11-11 F11a): email the ebook to an e-reader the server's admin has set up.
        // Only with an ebook file here and at least one device the server offers this user.
        if rows.eReader {
            Button {
                showEReaderDialog = true
            } label: {
                Label("Send to E-reader…", systemImage: "paperplane")
            }
        }

        // Batch 454: send this book to people in your household.
        if rows.recommend {
            Button {
                showRecommend = true
            } label: {
                Label("Recommend to…", systemImage: "person.2")
            }
        }

        // Batch 499 (REVIEW 2026-11-11 F9): a public link a friend can listen through without an account.
        // Admins only (the server refuses anyone else), so it is hidden for everyone else.
        if rows.listeningLink {
            Button {
                showListeningLink = true
            } label: {
                Label("Share a Listening Link…", systemImage: "link")
            }
        }

        // Batch 499 (REVIEW 2026-11-11 F28b): ask a paired Watch with the app to download this book itself.
        if rows.watch {
            Button {
                let sent = WatchSessionManager.shared.sendDownloadRequestToWatch(
                    itemId: displayItem.id, title: displayItem.title, author: displayItem.authorName)
                menuNotice = sent ? String(localized: "Sent to your Apple Watch. It downloads there with its own connection.",
                                           comment: "Notice after choosing Download to Apple Watch on Book Detail")
                                  : String(localized: "Couldn’t reach your Apple Watch. Try again.",
                                           comment: "Notice when Download to Apple Watch could not be queued")
            } label: {
                Label("Download to Apple Watch", systemImage: "applewatch.and.arrow.forward")
            }
        }

        // Nothing else playing: no icon row, so Share Progress is a row of its own here.
        if rows.shareProgress {
            shareProgressButton(title: String(localized: "Share Progress"))
        }
    }

    @ViewBuilder private var listMenuRows: some View {
        // REVIEW 2026-11-11 F2: playlists are the user's own; collections need the server's update permission.
        if ListEditing.offersAddToPlaylist(isPodcast: displayItem.isPodcast) {
            Button {
                addToListKind = .playlist
            } label: {
                Label("Add to Playlist…", systemImage: "music.note.list")
            }
        }
        if ListEditing.offersAddToCollection(user: authViewModel.currentUser, isPodcast: displayItem.isPodcast) {
            Button {
                addToListKind = .collection
            } label: {
                Label("Add to Collection…", systemImage: "rectangle.stack.badge.plus")
            }
        }
    }

    @ViewBuilder private var progressMenuRows: some View {
        if resolvedFinished {
            Button {
                runProgressAction { await libraryViewModel.markUnfinished(item: displayItem) }
            } label: {
                Label("Mark as Not Finished", systemImage: "circle")
            }
        } else {
            Button {
                runProgressAction { await libraryViewModel.markFinished(item: displayItem) }
            } label: {
                Label("Mark as Finished", systemImage: "checkmark.circle")
            }
        }

        if resolvedProgress > 0 || resolvedFinished {
            Button(role: .destructive) {
                showResetConfirm = true
            } label: {
                Label("Reset Progress", systemImage: "arrow.counterclockwise")
            }
        }
    }

    /// Batch 490 (REVIEW 2026-11-11 F11a): `POST /api/emails/send-ebook-to-device`. Success and failure both
    /// show as the same toast the other menu actions use; a failure is one plain sentence (the server's reason,
    /// usually an unfinished mail setup, isn't something the app can fix).
    func sendToEReader(_ device: EReaderDevice) {
        let itemId = displayItem.id
        Task {
            do {
                try await AudiobookshelfAPI.shared.sendEbookToDevice(itemId: itemId, deviceName: device.name)
                menuNotice = String(localized: "Sent to \(device.name).", comment: "Toast after emailing an ebook to an e-reader; %@ is the device name")
            } catch {
                menuNotice = String(localized: "Couldn’t send that to \(device.name). Check that your server can send email, then try again.", comment: "Toast when emailing an ebook to an e-reader fails; %@ is the device name")
            }
        }
    }

    private func shareProgressButton(title: String) -> some View {
        Button {
            Task { await presentShare() }
        } label: {
            Label(title, systemImage: "square.and.arrow.up")
        }
        .accessibilityLabel("Share Progress")
    }

    var moreOptionsMenu: some View {
        Menu {
            moreOptionsMenuContent
        } label: {
            // LG-2 (docs/visual-design-review.md, Round V1): plain symbol, not the
            // circle variant — the glass toolbar container already draws the ring.
            Label("More options", systemImage: "ellipsis")
        }
        .monochromeToolbarItem()
    }
}

/// Batch 505 (scan 2026-12-11 B5): the send-and-share rows Book Detail's ⋯ menu offers, from
/// the same conditions each row had when the menu was flat. Pure; pinned by `Batch505BrowsingTests`.
struct BookDetailSendShareRows: Equatable {
    var eReader = false
    var recommend = false
    var listeningLink = false
    var watch = false
    /// Share Progress, when it isn't already in Batch 449's icon row.
    var shareProgress = false

    var count: Int { [eReader, recommend, listeningLink, watch, shareProgress].filter { $0 }.count }
    /// Two or more rows fold into the "Send & Share" submenu; one stays at the top level.
    var usesSubmenu: Bool { count >= 2 }

    static func make(hasEbookFile: Bool, hasEReaderDevices: Bool, isSocialAvailable: Bool,
                     isPodcast: Bool, isEbookOnly: Bool, canCreateListeningLink: Bool,
                     canSendToWatch: Bool, shareProgressInIconRow: Bool) -> BookDetailSendShareRows {
        BookDetailSendShareRows(
            eReader: hasEbookFile && hasEReaderDevices,
            recommend: isSocialAvailable && !isPodcast,
            listeningLink: canCreateListeningLink && !isPodcast && !isEbookOnly,
            watch: !isPodcast && !isEbookOnly && canSendToWatch,
            shareProgress: !shareProgressInIconRow)
    }
}
