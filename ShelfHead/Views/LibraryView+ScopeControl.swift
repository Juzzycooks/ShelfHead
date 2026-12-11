// `LibraryView`'s browse-scope switcher and the scope chip row it shows.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

extension LibraryView {
    // MARK: - Browse mode switcher

    /// N-3 (REVIEW_2026-09-14_DESIGN.md): the review's finding on the horizontally
    /// scrolling chip row this used to be — "Books / Series / Authors / Narrators
    /// scroll horizontally, 'Narr…' clipped. Four scopes, not filters." These six
    /// `BrowseMode` cases pick *what set of things* you're browsing (a scope), which
    /// is a different kind of control than `activeFilterChips` below it (which narrows
    /// *within* a scope) — the scrolling-chip treatment made the two look identical
    /// and let the primary scopes clip off-screen with no visual hint more existed.
    ///
    /// Chose a segmented `Picker` over `.searchable`/`.searchScopes` for the primary
    /// four: `.searchScopes` only renders while the search field is active/focused
    /// (SwiftUI hides scope bars until the user taps into search), so it can't stand
    /// in for a permanently visible scope switcher here — this screen needs the
    /// control available with an empty, unfocused search field, which is the normal
    /// state when just browsing. A segmented control has no such requirement and
    /// shows every primary scope at once, un-clipped, at default text sizes.
    ///
    /// Collections/Playlists (never clipped in the old row, but also never the
    /// reviewer's focus — "Reviewer counted four") move to a compact trailing `Menu`
    /// per the PM's call, so the segmented control stays four items wide instead of
    /// six (six segments is where a segmented control starts truncating labels again,
    /// the exact defect being fixed). At accessibility Dynamic Type sizes a segmented
    /// control truncates unreadably regardless of item count, so this falls back to
    /// `browseModeMenu` — a single `Menu` listing all six — the same fallback shape
    /// `LibraryFilterSheet`'s R4 fix already uses for its Smart Filter grid.
    /// Batch 511: the picker + "More" menu above are history; see `browseModeSwitcher`.
    /// LG-5 (docs/visual-design-review.md, V5): true where `safeAreaBar` exists (iOS 26.0,
    /// Apple docs `View/safeAreaBar(edge:alignment:spacing:content:)`).
    var usesScopeBar: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// Batch 511 (owner: "the app feels cluttered"): the four-segment picker plus the separate
    /// "More" chip for Collections and Playlists were two controls doing one job. They're one
    /// now: `LibraryScopeChipRow`, a single horizontally scrolling row of the six scopes in the
    /// DESIGN.md scope-chip style (Deck Well capsule, amber when active). Chosen over a
    /// five-segment picker with a "More" menu segment because HIG Segmented controls asks for
    /// "no more than about five segments on iPhone", SwiftUI's segmented `Picker` can't hold a
    /// `Menu` segment (it would be a hand-built control), and a segmented control squeezes and
    /// truncates in the narrow Library sidebar column (iPhone Duo / iPad split view, Batches
    /// 418/421) where a scrolling row simply scrolls. N-3's objection to the old chip row was
    /// clipping with no hint that more existed: at default text size the first four scopes fit
    /// on a 375 pt iPhone and the start of "Collections" peeks in at the trailing edge, and the
    /// selected scope is always scrolled into view. At accessibility sizes the `browseModeMenu`
    /// fallback stays; a podcast library still has one scope and no switcher.
    @ViewBuilder
    var browseModeSwitcher: some View {
        if !Self.showsScopeControl(isPodcastLibrary: libraryViewModel.isPodcastLibrary) {
            EmptyView()   // Batch 492 (REVIEW 2026-11-11 L2): one scope, so no switcher
        } else if dynamicTypeSize.isAccessibilitySize {
            browseModeMenu
        } else {
            // The haptic fires inside the row, only on a genuine tap of a different scope, not on
            // the `availableModes` fallback-to-Books below (which sets `browseMode` directly).
            LibraryScopeChipRow(scopes: availableModes, selection: $browseMode)
                .padding(.vertical, 4)
        }
    }

    /// Accessibility-size fallback (`dynamicTypeSize.isAccessibilitySize`) for the
    /// whole switcher: a segmented control truncates badly at large Dynamic Type, so
    /// this lists all six `availableModes` in one `Menu` instead — same shape as the
    /// library switcher `Menu` in `.toolbar` below.
    private var browseModeMenu: some View {
        Menu {
            ForEach(availableModes) { mode in
                Button {
                    Haptics.selection()
                    browseMode = mode
                } label: {
                    HStack {
                        Label(mode.label, systemImage: mode.icon)
                        if browseMode == mode {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: browseMode.icon)
                    .font(.system(size: modeIconSize, weight: .semibold))
                Typo.rowTitle(Text(browseMode.label))
                Image(systemName: "chevron.up.chevron.down")
                    // VD-7 (docs/design-review.md, Round 4): sits beside `Typo.rowTitle`'s
                    // text and `modeIconSize` (both already scaling) in this same capsule
                    // — this glyph was the one unscaled member of the trio.
                    .scaledFont(11, weight: .semibold)
            }
            .foregroundStyle(Color.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.shelfAmber))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, Space.pageH)
        .padding(.vertical, 8)
        .accessibilityLabel("Browsing \(browseMode.label)")
        .accessibilityHint("Double tap to choose a different browse scope")
    }
}

// MARK: - Scope row (Batch 511)

/// Batch 511: the Library's one scope control: Books, Series, Authors, Narrators, Collections
/// and Playlists as a single horizontally scrolling row of capsules (DESIGN.md "Chips: Scope",
/// a Deck Well capsule that turns amber when active). Text only, no glyphs (HIG Segmented
/// controls: prefer text or images, not a mix). The row scrolls the selected scope into view
/// when it changes (a deep link, the Smart Filters shelf, the accessibility-size menu) and when
/// it appears. For VoiceOver it's one tab-bar container (`AccessibilityTraits.isTabBar`, iOS 17)
/// named "Browse scope", so each scope reads as a tab with its position and selected state.
private struct LibraryScopeChipRow: View {
    let scopes: [BrowseMode]
    @Binding var selection: BrowseMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s) {
                    ForEach(scopes) { mode in
                        chip(mode)
                    }
                }
            }
            // Page-margin aligned at rest, but the row scrolls out to the screen edge, so a
            // half-shown "Collections" at the trailing edge says the row goes on.
            .contentMargins(.horizontal, Space.pageH, for: .scrollContent)
            .onAppear { proxy.scrollTo(selection.id) }
            .onChange(of: selection) { _, mode in
                // `anchor` nil: the least scrolling that shows the whole chip.
                if reduceMotion {
                    proxy.scrollTo(mode.id)
                } else {
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(mode.id) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Browse scope"))
        .accessibilityAddTraits(.isTabBar)
    }

    private func chip(_ mode: BrowseMode) -> some View {
        let isSelected = mode == selection
        return Button {
            // A tap on the scope you're already in does nothing (as the segmented picker did).
            guard mode != selection else { return }
            Haptics.selection()
            selection = mode
        } label: {
            // Semibold in both states, so a chip doesn't change width when it's selected.
            Typo.chip(Text(mode.label), weight: .semibold)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isSelected ? Color.onAccent : Color.shelfCream)
                .padding(.horizontal, Space.m)
                .padding(.vertical, 6)
                .background(Capsule().fill(isSelected ? Color.shelfAmber : Color.shelfSurface))
                .frame(minHeight: 44)   // 44 pt target; the capsule itself stays chip-sized
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
