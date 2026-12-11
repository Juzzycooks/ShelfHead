// Library scrolling: scroll-to-top on tab re-tap, the Books scroll tracker and the position
// scrubber's overlay and placement.
// Split out of LibraryView.swift in Batch 512 (no behaviour change).

import SwiftUI

// MARK: - Scroll to top on tab re-tap

/// Critique 2026-10-05 (Library): tab re-tap only scrolled the Books grid/list to the top;
/// every other scope reset navigation but left its scroll position. Wrap a scroll container
/// (any depth below) and give it the id of its first row.
private struct ScrollsToTopOnSignal<ID: Hashable>: ViewModifier {
    let signal: Int
    let firstID: ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content.onChange(of: signal) { _, _ in
                guard let firstID else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                    proxy.scrollTo(firstID, anchor: .top)
                }
            }
        }
    }
}

extension View {
    func scrollsToTop<ID: Hashable>(signal: Int, firstID: ID?) -> some View {
        modifier(ScrollsToTopOnSignal(signal: signal, firstID: firstID))
    }
}

// MARK: - Books scroll tracking (Library browse plan §3.1, §6.3, 2026-10-05)

/// The Books grid/list's scroll state: the top visible slot, whether the user is scrolling,
/// and the debounced page-load request. An observable object rather than `@State` values on
/// `LibraryView`, so a scroll re-renders only the scrubber overlay that reads it.
@MainActor
@Observable
final class LibraryScrollTracker {
    /// Top-most visible slot index (0-based).
    var topIndex: Int = 0
    /// True while scrolling and for 1.5 s after it stops (plan §3.1 "Rest").
    private(set) var isScrolling = false

    /// List rows currently on screen (iOS 17 has no visible-row API for `List`).
    @ObservationIgnored var visibleRows: Set<Int> = []
    /// iOS 18+: the scroll phase says a gesture is still in progress, so don't fade.
    @ObservationIgnored private var phaseActive = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?

    /// How long the scrubber lingers after scrolling stops, as the system indicator does.
    static let lingerNanoseconds: UInt64 = 1_500_000_000
    /// Library browse plan §3.1 (2026-10-05): the dwell before a page fetch.
    static let dwellNanoseconds: UInt64 = 300_000_000

    /// Scroll position moved (any OS): show, and fade 1.5 s after the last movement unless
    /// the iOS 18 scroll phase says a gesture is still going.
    func noteActivity() {
        if !isScrolling { isScrolling = true }
        if !phaseActive { scheduleHide() }
    }

    /// iOS 18+ (`onScrollPhaseChange`, iOS 18.0): scrolling started or stopped.
    func phaseChanged(isScrolling scrolling: Bool) {
        phaseActive = scrolling
        if scrolling {
            hideTask?.cancel()
            if !isScrolling { isScrolling = true }
        } else {
            scheduleHide()
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: LibraryScrollTracker.lingerNanoseconds)
            guard !Task.isCancelled, let self else { return }
            if self.isScrolling { self.isScrolling = false }
        }
    }

    /// Runs `work` once nothing newer has been requested for the dwell interval. The latest
    /// request wins, so a fling or a scrubber drag fetches only where it comes to rest.
    func scheduleFetch(_ work: @escaping @MainActor () -> Void) {
        fetchTask?.cancel()
        fetchTask = Task {
            try? await Task.sleep(nanoseconds: LibraryScrollTracker.dwellNanoseconds)
            guard !Task.isCancelled else { return }
            work()
        }
    }

    /// Back to the top with nothing pending (sort, filter, library or account change).
    func reset() {
        fetchTask?.cancel()
        visibleRows = []
        if topIndex != 0 { topIndex = 0 }
    }
}

/// iOS 18+: drive the scrubber's show/hide from the scroll phase (`onScrollPhaseChange(_:)`,
/// iOS 18.0, Apple docs). On iOS 17 the tracker falls back to "show on position change,
/// fade 1.5 s after the last change" (plan §6.3).
struct LibraryScrollPhaseTracking: ViewModifier {
    let tracker: LibraryScrollTracker

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, newPhase in
                tracker.phaseChanged(isScrolling: newPhase.isScrolling)
            }
        } else {
            content
        }
    }
}

/// The only reader of `LibraryScrollTracker`'s observed state, so a scroll re-renders this
/// and not `LibraryView`. Hosts `LibraryPositionScrubber` (plan §3.1).
///
/// Hit testing: the scrubber lays itself out 120 pt wide (room for its bubble) with a
/// full-frame content shape. This overlay gives it a 44 pt frame on the trailing edge and
/// limits hit testing to that strip, so taps on tiles under the bubble's side still land
/// while the scrubber is visible. The bubble still draws outside the strip (no clipping).
struct LibraryScrubberOverlay: View {
    let tracker: LibraryScrollTracker
    let count: Int
    let columns: Int
    /// VoiceOver on: always shown and focusable (plan §3.1 "Always present for VoiceOver").
    let alwaysVisible: Bool
    let onJump: (Int) -> Void

    var body: some View {
        let visible = alwaysVisible || tracker.isScrolling
        LibraryPositionScrubber(
            count: count,
            currentIndex: min(max(tracker.topIndex, 0), max(count - 1, 0)),
            onJump: onJump,
            isVisible: visible,
            columns: columns,
            pageSize: LibraryPageWindow.defaultPageSize
        )
        .frame(width: 44, alignment: .trailing)
        .contentShape(Rectangle())
        .allowsHitTesting(visible)
    }
}

/// iPhone Duo (§5, docs/iphone-duo-readiness-2026-10-22.md): overlays the position
/// scrubber on the trailing edge, as before, unless the toolbar is a vertical side bar on
/// that edge (`toolbarVerticalEdge`, iOS 27.1: the outer display's vertical bars; nil when
/// bars are horizontal). Then the scrubber moves to the leading edge so the two don't
/// stack up. Older systems and SDKs keep the trailing placement.
struct LibraryScrubberPlacement<Scrubber: View>: ViewModifier {
    @ViewBuilder let scrubber: Scrubber

    func body(content: Content) -> some View {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            content.modifier(ToolbarEdgeScrubberPlacement(scrubber: scrubber))
        } else {
            content.overlay(alignment: .trailing) { scrubber }
        }
        #else
        content.overlay(alignment: .trailing) { scrubber }
        #endif
    }
}

#if canImport(SwiftUI, _version: 8.0.85)
/// iPhone Duo (§5): the iOS 27.1 half of `LibraryScrubberPlacement`, a separate view so
/// the 27.1-only environment key is read only where it exists.
@available(iOS 27.1, *)
private struct ToolbarEdgeScrubberPlacement<Scrubber: View>: ViewModifier {
    let scrubber: Scrubber
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        let moved = toolbarVerticalEdge == .trailing
        content.overlay(alignment: moved ? .leading : .trailing) {
            // `LibraryPositionScrubber` (RetroComponents) draws its thumb on its trailing
            // edge and its bubble 52 pt before it. Flipping the layout direction mirrors
            // both, offsets included (checked with `ImageRenderer`: a trailing-aligned
            // view with `offset(x: -50)` lands at the mirrored position under RTL), so
            // the thumb hugs the leading edge with the bubble inboard of it.
            scrubber.environment(\.layoutDirection,
                                 moved ? (layoutDirection == .leftToRight ? .rightToLeft : .leftToRight) : layoutDirection)
        }
    }
}
#endif
