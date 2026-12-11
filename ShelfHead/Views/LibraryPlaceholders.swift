// Placeholder grid tiles and list rows for Library slots whose page isn't loaded yet.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

// MARK: - Placeholder slots (Library browse plan §5, 2026-10-05)

/// What a placeholder slot says, for VoiceOver and the glyph. Pure, pinned by
/// `LibrarySelectionCopyTests`.
enum LibraryPlaceholderCopy {
    /// "Book 1,451, loading" / "…, couldn't load" / "…, not loaded, offline".
    static func accessibilityLabel(index: Int, state: LibraryPageWindow.PlaceholderState,
                                   offline: Bool, locale: Locale = .current) -> String {
        let number = (max(index, 0) + 1).formatted(IntegerFormatStyle<Int>.number.locale(locale))
        switch state {
        case .failed: return String(localized: "Book \(number), couldn\u{2019}t load", comment: "VoiceOver label of a Library slot whose page failed to load; %@ is the formatted book position")
        case .loading: return String(localized: "Book \(number), loading", comment: "VoiceOver label of a Library slot still loading; %@ is the formatted book position")
        case .notRequested:
            return offline
                ? String(localized: "Book \(number), not loaded, offline", comment: "VoiceOver label of a Library slot that is not loaded because the device is offline; %@ is the formatted book position")
                : String(localized: "Book \(number), loading", comment: "VoiceOver label of a Library slot still loading; %@ is the formatted book position")
        }
    }

    /// The glyph on an unloaded slot: failed → retry, offline → offline, otherwise none.
    static func systemImage(state: LibraryPageWindow.PlaceholderState, offline: Bool) -> String? {
        if state == .failed { return "exclamationmark.arrow.circlepath" }
        if offline && state != .loading { return "wifi.slash" }
        return nil
    }
}

/// An unloaded grid slot: `SkeletonTile`'s look, with `CassetteTile`'s exact height (a
/// square cover plus the caption reserve), so a page landing doesn't move the layout.
/// A failed page's slots retry on tap (plan §5).
struct LibraryPlaceholderTile: View {
    let index: Int
    let state: LibraryPageWindow.PlaceholderState
    let offline: Bool
    let compact: Bool
    let onRetry: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        let glyph = LibraryPlaceholderCopy.systemImage(state: state, offline: offline)
        let canRetry = state == .failed && !offline
        Button {
            if canRetry { Haptics.selection(); onRetry() }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                RoundedRectangle(cornerRadius: Radius.chip)
                    .fill(Color.shelfSurface)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let glyph {
                            Typo.metadata(Image(systemName: glyph))
                                .foregroundStyle(Color.shelfMuted)
                        }
                    }
                // Same hidden caption block as `CassetteTile.captionReserve`, with the
                // skeleton bars drawn over it.
                VStack(alignment: .leading, spacing: 2) {
                    Typo.rowTitle(Text("Ag")).lineLimit(compact ? 1 : 2, reservesSpace: true)
                    if !compact { Typo.fine(Text("Ag")).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 3).fill(Color.shelfSurface).frame(width: 70, height: 9)
                        if !compact {
                            RoundedRectangle(cornerRadius: 3).fill(Color.shelfSurface).frame(width: 46, height: 8)
                        }
                    }
                    .padding(.top, 3)
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            .opacity(state == .loading && pulse ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(canRetry)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LibraryPlaceholderCopy.accessibilityLabel(index: index, state: state, offline: offline))
        .accessibilityHint(canRetry ? Text("Double-tap to try again") : Text(verbatim: ""))
        .accessibilityAddTraits(canRetry ? .isButton : [])
        .accessibilityRemoveTraits(canRetry ? [] : .isButton)
    }
}

/// An unloaded list slot, the height of `LibraryListRow` (52 pt cover, 4 pt padding).
struct LibraryPlaceholderRow: View {
    let index: Int
    let state: LibraryPageWindow.PlaceholderState
    let offline: Bool
    let onRetry: () -> Void

    var body: some View {
        let glyph = LibraryPlaceholderCopy.systemImage(state: state, offline: offline)
        let canRetry = state == .failed && !offline
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: Radius.chip)
                .fill(Color.shelfSurface)
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(Color.shelfSurface).frame(width: 140, height: 10)
                RoundedRectangle(cornerRadius: 3).fill(Color.shelfSurface).frame(width: 90, height: 8)
            }
            Spacer(minLength: 8)
            if let glyph {
                Typo.supporting(Image(systemName: glyph))
                    .foregroundStyle(Color.shelfMuted)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { if canRetry { Haptics.selection(); onRetry() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LibraryPlaceholderCopy.accessibilityLabel(index: index, state: state, offline: offline))
        .accessibilityHint(canRetry ? Text("Double-tap to try again") : Text(verbatim: ""))
        .accessibilityAddTraits(canRetry ? .isButton : [])
        .accessibilityAction { if canRetry { onRetry() } }
    }
}
