import XCTest
@testable import ShelfHead

/// Batch 511 (Home declutter): pins the pure decisions behind Home's lighter header, the BROWSE
/// chip row (B-Side, Mixtapes, Want to Read) and the content gates on Mixtapes and Want to Read.
/// The views themselves (chip styling, the 12pt greeting gap, the accessibility-size fallback on
/// screen) are left to a device check.
@MainActor
final class Batch511HomeDeclutterTests: XCTestCase {

    private let bSide = HomeView.bSideKey
    private let mixtapes = HomeView.mixtapesKey
    private let wantToRead = HomeView.wantToReadKey

    // MARK: - Header

    func testHeaderIsTheGreetingAlone() {
        for hour in [0, 6, 13, 19, 23] {
            XCTAssertEqual(HomeState.headerLines(hour: hour), [HomeState.greeting(hour: hour)])
        }
    }

    // MARK: - Chip keys

    func testChipKeysAreTheThreeBrowseDestinations() {
        XCTAssertEqual(HomeBrowseChips.keys, [bSide, mixtapes, wantToRead])
    }

    // MARK: - Content gates

    func testMixtapesWaitsForAMixtape() {
        XCTAssertFalse(HomeBrowseChips.showsMixtapes(mixtapeCount: 0))
        XCTAssertTrue(HomeBrowseChips.showsMixtapes(mixtapeCount: 1))
    }

    func testWantToReadWaitsForAConnectionOrEntries() {
        XCTAssertFalse(HomeBrowseChips.showsWantToRead(isReadingSiteConnected: false, listCount: 0))
        XCTAssertTrue(HomeBrowseChips.showsWantToRead(isReadingSiteConnected: true, listCount: 0))
        XCTAssertTrue(HomeBrowseChips.showsWantToRead(isReadingSiteConnected: false, listCount: 3))
    }

    func testCustomiseNoteOnlyWhileWaiting() {
        XCTAssertNotNil(HomeBrowseChips.customiseNote(forKey: mixtapes, hasMixtapes: false, hasWantToRead: true))
        XCTAssertNil(HomeBrowseChips.customiseNote(forKey: mixtapes, hasMixtapes: true, hasWantToRead: false))
        XCTAssertNotNil(HomeBrowseChips.customiseNote(forKey: wantToRead, hasMixtapes: true, hasWantToRead: false))
        XCTAssertNil(HomeBrowseChips.customiseNote(forKey: wantToRead, hasMixtapes: false, hasWantToRead: true))
        // B-Side has no gate of its own here (it is offered only while there are unstarted books).
        XCTAssertNil(HomeBrowseChips.customiseNote(forKey: bSide, hasMixtapes: false, hasWantToRead: false))
        XCTAssertNil(HomeBrowseChips.customiseNote(forKey: "LabelRecentlyAdded", hasMixtapes: false, hasWantToRead: false))
    }

    // MARK: - Blocks

    /// The seeded default order: the three sit together under Next in Series and become one row there.
    func testConsecutiveChipKeysCollapseIntoOneRow() {
        let keys = ["LabelContinueSeries", bSide, mixtapes, wantToRead, "LabelRecentlyAdded"]
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: keys, collapsesChips: true),
                       [.section("LabelContinueSeries"), .chips([bSide, mixtapes, wantToRead]),
                        .section("LabelRecentlyAdded")])
    }

    /// Dragged apart in Customise Home: one row, at the first one's place, in the user's order.
    func testSeparatedChipKeysGoToTheFirstOnesPlace() {
        let keys = [wantToRead, "LabelContinueSeries", "LabelRecentlyAdded", bSide]
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: keys, collapsesChips: true),
                       [.chips([wantToRead, bSide]), .section("LabelContinueSeries"),
                        .section("LabelRecentlyAdded")])
    }

    /// Only the keys passed in (visible, with content) become chips: a hidden or empty one is absent.
    func testOnlyVisibleChipsAppear() {
        let keys = ["LabelContinueSeries", bSide, "LabelRecentlyAdded"]
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: keys, collapsesChips: true),
                       [.section("LabelContinueSeries"), .chips([bSide]), .section("LabelRecentlyAdded")])
    }

    func testNoChipKeysNoChipRow() {
        let keys = ["LabelContinueSeries", "LabelRecentlyAdded"]
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: keys, collapsesChips: true),
                       keys.map { HomeBrowseChips.Block.section($0) })
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: [], collapsesChips: true), [])
    }

    /// Accessibility text sizes: the stacked rows, each in its own place, as before Batch 511.
    func testAccessibilitySizesKeepStackedRows() {
        let keys = [wantToRead, "LabelContinueSeries", bSide, mixtapes]
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: keys, collapsesChips: false),
                       keys.map { HomeBrowseChips.Block.section($0) })
    }

    /// The BROWSE header rule still sees a chip key first when the chip row leads BROWSE.
    func testBrowseHeaderAboveALeadingChipRow() {
        let keys = [mixtapes, "LabelRecentlyAdded"]
        XCTAssertTrue(HomeState.browseNeedsOwnHeader(firstKey: keys.first))
        XCTAssertEqual(HomeBrowseChips.blocks(visibleKeys: keys, collapsesChips: true).first, .chips([mixtapes]))
    }
}
