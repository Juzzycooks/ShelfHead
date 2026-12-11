// BookDetailView's About/Details section, the recap card, metadata helpers and genre chips.
// Split out of BookDetailView.swift in Batch 512 (code organisation only, no behaviour change).

import SwiftUI
import AppIntents

extension BookDetailView {
    // MARK: - Details Section

    // Stage 5 (REDESIGN_PROPOSAL_2026-08-26.md §6.2): About/Details/Genres used to
    // each be their own `.shelfCardStyle()` box — a card fill for what's really just
    // prose and a short metadata list, the exact "card inside a surface" pattern
    // point 2 (`DESIGN_DIRECTION.md`) already named and fixed elsewhere (Home,
    // Settings). Un-carded here too: content now sits directly on the background,
    // grouped by `RetroSectionHeader` instead of a fill, matching every other
    // migrated section's header language on this screen at once (About/Details/
    // Genres previously used a fourth, bare `.headline` spelling nowhere else in the
    // app used for a section header). This also makes the jacket header the only
    // elevated/carded thing above the pinned play bar, which is the right hierarchy
    // for a screen whose job is "decide, then play" — the cover is the one object,
    // everything beneath it is reference material.
    /// Batch 428: whether to offer the on-device "Previously On…" (iOS 26+, a book with transcript
    /// text, away ≥ 3 days, not already offered since that last listen).
    func updateRecapOffer(for detailed: LibraryItem) {
        guard #available(iOS 26.0, *), !detailed.isPodcast,
              PlayerView.hasSearchableTranscript(TranscriptionCenter.shared.state(for: detailed.id)),
              let record = detailed.mediaProgress, let ms = record.lastUpdate else { return }
        let lastListened = Date(timeIntervalSince1970: Double(ms) / 1000)
        recapOfferShown = RecapPlanner.shouldOffer(
            lastListened: lastListened, now: Date(),
            frontier: TranscriptionCenter.shared.frontier(for: detailed.id),
            lastOfferedAt: BookIntelligence.lastOfferedAt(itemId: detailed.id))
    }

    /// "Where you left off" recap — a template sentence shown instantly, upgraded
    /// in place to an on-device FoundationModels rewrite if/when one lands (see
    /// `RecapGenerator`). Hidden entirely for podcasts and books with no progress.
    private var recapCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            // TY-2 (V4): a panel title inside a card, so `cardTitle` with no glyph.
            Typo.cardTitle(Text("Where you left off"))
                .foregroundStyle(Color.shelfCream)

            if let recapText {
                Text(recapText)
                    .font(.body)
                    .foregroundStyle(Color.shelfCream)
                    .contentTransition(.opacity)
            }

            if recapIsGenerated {
                Typo.fine(Text("Written on device"))
                    .foregroundStyle(Color.shelfMuted)
                    .transition(.opacity)
            }

            // Batch 428: back after a few days, with a transcript: offer the on-device recap.
            if recapOfferShown {
                Button {
                    Haptics.selection()
                    showIntelligenceRecap = true
                } label: {
                    Label("Previously On\u{2026}", systemImage: "sparkles")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(Color.shelfAmberTextOnSurface)
                .onAppear { BookIntelligence.markOffered(itemId: displayItem.id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .shelfCardStyle()
        // AN-7 (docs/design-review.md, Round 6): the template sentence is upgraded
        // to an on-device model rewrite up to ~10s after this card first appears
        // (see the `.task` above). Without this, the swap is a hard cut and the
        // card's height jump reads as a glitch. Scoped to `recapText` alone so the
        // first template assignment — which only *inserts* this card, it doesn't
        // change `recapText` on an already-mounted card — isn't animated; only the
        // later upgrade is. `.shelfAnimation` already folds in the Reduce Motion
        // check, so no local `@Environment(\.accessibilityReduceMotion)` is needed.
        .shelfAnimation(.easeInOut(duration: 0.3), value: recapText)
    }

    var detailsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            if recapText != nil {
                recapCard
            }

            // Pass 3 item 5 (REVIEW_2026-09-04_UI.md): `!isEmpty` was enough to let a
            // scrap of server metadata become a whole About section — one real library
            // rendered the heading with the words "Chapter 84" under it and nothing
            // else. `MediaMetadata.isMeaningfulDescription` (a plain 20-character floor)
            // fixed the general case; P-4 (REVIEW_2026-09-14_DESIGN.md) tightens this
            // screen's own gate further — see `shouldShowDescription` below — applied to
            // the HTML-stripped text so markup can't pad a short description over the
            // line.
            if Self.shouldShowDescription(strippedDescription) {
                VStack(alignment: .leading, spacing: 8) {
                    RetroSectionHeader(title: LocalizedStringResource("bookDetail.about", defaultValue: "About", comment: "Book detail section header above the book\u{2019}s description (not the app\u{2019}s About page)"))

                    Text(strippedDescription)
                        .font(.body)
                        .foregroundStyle(Color.shelfMuted)
                        .lineLimit(descriptionExpanded ? nil : 6)
                        .shelfAnimation(.easeInOut(duration: 0.2), value: descriptionExpanded)

                    // Offer expand/collapse only for long synopses (avoids a pointless
                    // toggle on a one-line description).
                    if strippedDescription.count > 280 {
                        Button {
                            descriptionExpanded.toggle()
                        } label: {
                            // Critique 2026-10-05 (Book Detail, 2nd): the `Typo.rowTitle` role itself
                            // (the comment here claimed it, the code spelled the numbers out).
                            // Amber stays because this is an action; 44pt target.
                            Typo.rowTitle(descriptionExpanded ? Text("Show less") : Text("Show more"))
                                .foregroundStyle(Color.shelfAmberText)
                                .frame(minHeight: 44, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Genre chips (tap to browse the library by that genre)
            if let genres = displayItem.media?.metadata?.genres, !genres.isEmpty {
                genresSection(genres)
            }

            // Metadata grid
            let metadata = buildMetadata()
            if !metadata.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    RetroSectionHeader(title: LocalizedStringResource("Details", comment: "Book detail section header for metadata"))

                    ForEach(metadata, id: \.0) { label, value in
                        // HIG audit 2026-09-17 M5: the fixed 80pt label column crowded and
                        // truncated at accessibility Dynamic Type sizes. Mirrors the house
                        // pattern for size-conditional layout (`dynamicTypeSize.isAccessibilitySize`,
                        // e.g. `LibraryView.smartFilterChip`) — stack label above value instead
                        // of forcing them into one fixed-width row.
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: 2) {
                                Typo.supporting(Text(label))
                                    .foregroundStyle(Color.shelfMuted)
                                Typo.supporting(Text(value))
                                    .foregroundStyle(Color.shelfCream)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            HStack {
                                Typo.supporting(Text(label))
                                    .foregroundStyle(Color.shelfMuted)
                                    .frame(width: 80, alignment: .leading)
                                Typo.supporting(Text(value))
                                    .foregroundStyle(Color.shelfCream)
                                Spacer()
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// P-4 (REVIEW_2026-09-14_DESIGN.md): whether the About section is worth showing.
    /// Stricter than the general-purpose `MediaMetadata.isMeaningfulDescription` (a
    /// flat 20-character floor, still used elsewhere) — real servers were seen putting
    /// a bare chapter heading into the description field (e.g. "Chapter 84"), and this
    /// screen specifically wants that junk gone even when it happens to clear the
    /// lower floor. Pure and `static` (no `self`, no I/O) so it can be unit-tested
    /// directly — this project's established pattern for a fix that needs a
    /// regression test (see `DownloadManager.shouldReclaimOrphanDirectory`); see
    /// `BookDetailDescriptionTests`.
    static func shouldShowDescription(_ text: String?) -> Bool {
        guard let text else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 40 else { return false }
        if trimmed.range(of: "^chapter\\s+\\d+$", options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }
        // The plain "Chapter N" case above only matters once digits/whitespace push
        // the trimmed string to 40+ characters; the far more common short form is
        // already caught by the length floor. Kept as its own explicit check (rather
        // than folded away as "redundant") because it's exactly what the review named.
        return true
    }

    private func buildMetadata() -> [(String, String)] {
        var metadata: [(String, String)] = []
        if let year = displayItem.media?.metadata?.publishedYear, !year.isEmpty {
            metadata.append((String(localized: "Year", comment: "Book detail metadata label: year published"), year))
        }
        if let publisher = displayItem.media?.metadata?.publisher, !publisher.isEmpty {
            metadata.append((String(localized: "Publisher", comment: "Book detail metadata label"), publisher))
        }
        // Genres are rendered as tappable chips (genresSection), not a text row.
        if let language = displayItem.media?.metadata?.language, !language.isEmpty {
            metadata.append((String(localized: "Language", comment: "Book detail metadata label"), language.capitalized))
        }
        // Batch 490 (REVIEW 2026-11-11 L9): size on the server and the number of audio files.
        if let size = Self.sizeText(bytes: displayItem.size) {
            metadata.append((String(localized: "Size", comment: "Book detail metadata label: size of the book on the server"), size))
        }
        if let files = Self.audioFileCountText(displayItem.media?.numAudioFiles ?? displayItem.media?.audioFiles?.count) {
            metadata.append((String(localized: "Files", comment: "Book detail metadata label: number of audio files"), files))
        }
        return metadata
    }

    /// Batch 490 (REVIEW 2026-11-11 F19): the intent the Siri tip shows, for this book.
    static func playIntent(for item: LibraryItem) -> PlayAudiobookIntent {
        let intent = PlayAudiobookIntent()
        intent.book = AudiobookEntity(from: item)
        return intent
    }

    /// Batch 490 (REVIEW 2026-11-11 L9): pure. A trimmed, non-empty subtitle, or nil.
    static func displaySubtitle(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Batch 490 (REVIEW 2026-11-11 L9): pure. Whether the book has a real author to link to,
    /// judged on the metadata rather than on the (localised) "Unknown Author" fallback.
    static func hasAuthor(_ raw: String?) -> Bool {
        guard let raw else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Batch 490 (REVIEW 2026-11-11 L9): pure. "1.2 GB", or nil for a missing or zero size.
    static func sizeText(bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Batch 490 (REVIEW 2026-11-11 L9): pure. A formatted count ("12", "1,024"), or nil for
    /// none. Formatted here so no raw Int goes into a localised string.
    static func audioFileCountText(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count.formatted()
    }

    // MARK: - Genre chips

    private func genresSection(_ genres: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RetroSectionHeader(title: LocalizedStringResource("Genres"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(genres, id: \.self) { genre in
                        NavigationLink(destination: GenreBooksView(genre: genre)) {
                            Typo.supporting(Text(genre), weight: .medium)
                                // Critique 2026-10-05 (Book Detail): neutral (Deck Well fill, cream
                                // text) — amber is reserved for actions and live state here.
                                .foregroundStyle(Color.shelfCream)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.shelfSurface, in: Capsule())
                                // ~35 pt chip → 44 pt hit area, vertically only so neighbours
                                // in the row don't steal each other's taps.
                                .contentShape(VerticalOutsetRect(amount: 5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Browse \(genre)")
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
