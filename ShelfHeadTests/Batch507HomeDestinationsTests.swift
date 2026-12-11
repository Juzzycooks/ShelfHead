import XCTest
@testable import ShelfHead

/// Batch 507 (scan 2026-12-11 B11): Mixtapes and Want to Read moved out of Library's "More" scope
/// chip onto Home as two BROWSE rows. Pins the pure decisions: they ship visible (the structural
/// cap's allowlist), where the one-time seed places them, the podcast-library gate the chip had,
/// and the BROWSE header rule for bare rows. The rows and the seed's `UserDefaults` round trip are
/// left to a device check, as for the Smart Filters seed (`SmartFilterShelfTests`).
@MainActor
final class Batch507HomeDestinationsTests: XCTestCase {

    private let mixtapes = HomeView.mixtapesKey
    private let wantToRead = HomeView.wantToReadKey

    func testKeysAreDistinctFromEveryOtherHomeKey() {
        let others = ["LabelContinueListening", "LabelContinueSeries", "LabelRecentlyAdded",
                      "LabelDiscover", "LabelListenAgain", HomeView.bSideKey, HomeView.downloadedShelfKey,
                      HomeView.narratorShelfKey, HomeView.weekStatsKey, HomeView.smartFiltersKey,
                      HomeView.otherServersKey, HomeView.releaseRadarKey, HomeView.householdKey,
                      HomeView.latestEpisodesKey]
        XCTAssertNotEqual(mixtapes, wantToRead)
        XCTAssertFalse(others.contains(mixtapes))
        XCTAssertFalse(others.contains(wantToRead))
    }

    /// Without this the structural cap would hide both rows the first time an existing install sees them.
    func testBothRowsAreDefaultVisible() {
        XCTAssertTrue(HomeView.defaultVisibleBrowseKeys.contains(mixtapes))
        XCTAssertTrue(HomeView.defaultVisibleBrowseKeys.contains(wantToRead))
    }

    func testSeedVersionCoversStepThree() {
        XCTAssertGreaterThanOrEqual(SettingsStore.currentHomeShelfSeedVersion, 3)
    }

    func testOfferedOnlyOutsidePodcastLibraries() {
        XCTAssertTrue(HomeState.offersBrowseDestinations(isPodcastLibrary: false))
        XCTAssertFalse(HomeState.offersBrowseDestinations(isPodcastLibrary: true))
    }

    func testBrowseHeaderShowsAboveEveryBareRow() {
        XCTAssertTrue(HomeState.browseNeedsOwnHeader(firstKey: mixtapes))
        XCTAssertTrue(HomeState.browseNeedsOwnHeader(firstKey: wantToRead))
        XCTAssertTrue(HomeState.browseNeedsOwnHeader(firstKey: HomeView.bSideKey))
        XCTAssertFalse(HomeState.browseNeedsOwnHeader(firstKey: nil))
        XCTAssertFalse(HomeState.browseNeedsOwnHeader(firstKey: "LabelRecentlyAdded"))
    }

    // MARK: - Seed step 3 placement

    /// The order `SettingsMigrator` step 2 seeds on a fresh install: the rows land under B-Side.
    func testPlacedUnderBSideInTheSeededDefaultOrder() {
        let saved = ["LabelContinueSeries", HomeView.bSideKey, "LabelRecentlyAdded", HomeView.downloadedShelfKey]
        XCTAssertEqual(SettingsStore.seededBrowseDestinationOrder(saved: saved),
                       ["LabelContinueSeries", HomeView.bSideKey, mixtapes, wantToRead,
                        "LabelRecentlyAdded", HomeView.downloadedShelfKey])
    }

    /// A user who dragged B-Side above Next in Series still gets the rows below both.
    func testLatestAnchorWins() {
        let saved = [HomeView.bSideKey, "LabelContinueSeries", "LabelRecentlyAdded"]
        XCTAssertEqual(SettingsStore.seededBrowseDestinationOrder(saved: saved),
                       [HomeView.bSideKey, "LabelContinueSeries", mixtapes, wantToRead, "LabelRecentlyAdded"])
    }

    func testIdempotentAndKeepsAUserPlacement() {
        let saved = ["LabelRecentlyAdded", wantToRead, HomeView.bSideKey, mixtapes]
        XCTAssertEqual(SettingsStore.seededBrowseDestinationOrder(saved: saved), saved)
        let once = SettingsStore.seededBrowseDestinationOrder(saved: ["LabelContinueSeries", "LabelRecentlyAdded"])
        XCTAssertEqual(SettingsStore.seededBrowseDestinationOrder(saved: once), once)
    }

    /// Want to Read already placed by the user, Mixtapes new: Mixtapes goes under B-Side, Want to
    /// Read stays where the user put it.
    func testOnlyTheMissingRowIsInserted() {
        let saved = [wantToRead, "LabelContinueSeries", HomeView.bSideKey]
        XCTAssertEqual(SettingsStore.seededBrowseDestinationOrder(saved: saved),
                       [wantToRead, "LabelContinueSeries", HomeView.bSideKey, mixtapes])
    }

    /// Showing is a no-op on a hidden set that never had the keys, and unhides them if it did.
    func testSeedVisibilityShowsBothRows() {
        let hidden: Set<String> = ["LabelDiscover", mixtapes, wantToRead]
        var seeded = SettingsStore.seededHomeVisibility(hidden: hidden, showing: mixtapes)
        seeded = SettingsStore.seededHomeVisibility(hidden: seeded, showing: wantToRead)
        XCTAssertEqual(seeded, ["LabelDiscover"])
    }
}
