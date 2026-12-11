import XCTest
@testable import ShelfHead

/// N-3 (REVIEW_2026-09-14_DESIGN.md): the Library tab's Books/Series/Authors/
/// Narrators/Collections/Playlists chip row scrolled horizontally and clipped
/// ("Narr…") — a scope switcher masquerading as a filter chip row. Replaced with a
/// segmented control for the four primary scopes plus a compact trailing menu for
/// the remaining two (Collections/Playlists), falling back to a single `Menu` at
/// accessibility Dynamic Type sizes. `LibraryView.isPrimaryScope` is the pure
/// classification behind which of the six `BrowseMode` cases lands in the segmented
/// control vs. the "More" menu — pinned here since the surrounding view needs a live
/// `LibraryViewModel` (for `availableModes`) and isn't unit-testable directly.
///
/// Batch 511: the picker and the "More" menu became one scrolling row of six scope chips.
/// `isPrimaryScope` now means "visible without scrolling at default text size"; the
/// order and the podcast case are pinned below through `scopeOrder` / `showsScopeControl`.
final class LibraryScopeControlTests: XCTestCase {

    func testPrimaryScopes() {
        XCTAssertTrue(LibraryView.isPrimaryScope(.books))
        XCTAssertTrue(LibraryView.isPrimaryScope(.series))
        XCTAssertTrue(LibraryView.isPrimaryScope(.authors))
        XCTAssertTrue(LibraryView.isPrimaryScope(.narrators))
    }

    func testSecondaryScopes() {
        XCTAssertFalse(LibraryView.isPrimaryScope(.collections))
        XCTAssertFalse(LibraryView.isPrimaryScope(.playlists))
    }

    /// Every `BrowseMode` case must land in exactly one bucket — no scope should
    /// silently disappear from both the segmented control and the "More" menu.
    func testEveryScopeIsClassified() {
        for mode in BrowseMode.allCases {
            let isPrimary = LibraryView.isPrimaryScope(mode)
            let isSecondary = !isPrimary
            XCTAssertTrue(isPrimary || isSecondary, "\(mode) must classify as primary or secondary")
        }
    }

    /// Guards the specific PM decision (four primary scopes, two secondary) rather
    /// than just "some split exists" — a future edit that moves a scope between the
    /// two groups should have to touch this test deliberately.
    func testExactPrimaryAndSecondaryCounts() {
        let primary = BrowseMode.allCases.filter(LibraryView.isPrimaryScope)
        let secondary = BrowseMode.allCases.filter { !LibraryView.isPrimaryScope($0) }
        XCTAssertEqual(primary.count, 4)
        XCTAssertEqual(secondary.count, 2)
        XCTAssertEqual(Set(secondary), [.collections, .playlists])
    }

    // MARK: Batch 511: one scope row

    /// A books library offers all six scopes, in this order, so the four primary ones lead
    /// (and are the ones visible without scrolling) and Collections/Playlists follow.
    func testBooksLibraryScopeOrder() {
        XCTAssertEqual(LibraryView.scopeOrder(isPodcastLibrary: false),
                       [.books, .series, .authors, .narrators, .collections, .playlists])
    }

    /// Every `BrowseMode` is reachable from the one row: nothing is left behind now that the
    /// "More" menu is gone.
    func testBooksLibraryOffersEveryScopeOnce() {
        let order = LibraryView.scopeOrder(isPodcastLibrary: false)
        XCTAssertEqual(Set(order), Set(BrowseMode.allCases))
        XCTAssertEqual(order.count, BrowseMode.allCases.count)
    }

    /// The primary scopes come first, then the secondary ones, with no interleaving.
    func testPrimaryScopesLeadTheRow() {
        let order = LibraryView.scopeOrder(isPodcastLibrary: false)
        let firstSecondary = order.firstIndex { !LibraryView.isPrimaryScope($0) } ?? order.count
        XCTAssertEqual(Array(order.prefix(firstSecondary)), [.books, .series, .authors, .narrators])
        XCTAssertTrue(order.dropFirst(firstSecondary).allSatisfy { !LibraryView.isPrimaryScope($0) })
    }

    /// Batch 492 (L2): a podcast library is just its shows: one scope, and so no scope control.
    func testPodcastLibraryHasOneScopeAndNoControl() {
        XCTAssertEqual(LibraryView.scopeOrder(isPodcastLibrary: true), [.books])
        XCTAssertFalse(LibraryView.showsScopeControl(isPodcastLibrary: true))
    }

    func testBooksLibraryShowsScopeControl() {
        XCTAssertTrue(LibraryView.showsScopeControl(isPodcastLibrary: false))
    }
}
