import XCTest
@testable import ShelfHead

/// Batch 511 (owner: "the app feels cluttered"): optional features take a Settings root row only
/// once set up; until then they are listed on More Features. Reading Sites and Release Radar are
/// one Services page; Recent Changes and Diagnostics live in About › Support.
final class Batch511SettingsDeclutterTests: XCTestCase {

    private func pages(_ setup: SettingsSetupState, watch: Bool = true, tools: Bool = true) -> [[SettingsPage]] {
        SettingsView.rootGroups(showsServerTools: tools, showsAppleWatch: watch, setup: setup).map(\.pages)
    }

    private func titles(_ setup: SettingsSetupState, watch: Bool = true) -> [String] {
        SettingsView.rootGroups(showsServerTools: true, showsAppleWatch: watch, setup: setup)
            .map { String(localized: $0.title) }
    }

    private static let householdOnly = SettingsSetupState(household: true)

    // MARK: - Root rows per set-up state

    func testNothingSetUp() {
        XCTAssertEqual(pages(.nothing), [
            [.account, .downloads, .serverTools],
            [.playback, .sleepTimer, .sound, .transcripts],
            [.appleWatch, .moreFeatures],
            [.appearance, .systemPrivacy],
        ])
    }

    /// No Watch and nothing set up: Sharing & Services would be More Features alone, so the group
    /// goes and More Features ends the App group.
    func testNothingSetUpWithoutAWatchFoldsMoreFeaturesIntoApp() {
        XCTAssertEqual(titles(.nothing, watch: false), ["Server", "Listening", "App"])
        XCTAssertEqual(pages(.nothing, watch: false), [
            [.account, .downloads, .serverTools],
            [.playback, .sleepTimer, .sound, .transcripts],
            [.appearance, .systemPrivacy, .moreFeatures],
        ])
    }

    func testEverythingSetUp() {
        XCTAssertEqual(pages(.everything), [
            [.account, .downloads, .serverTools, .kids],
            [.playback, .sleepTimer, .sound, .transcripts],
            [.household, .services, .appleWatch],
            [.appearance, .systemPrivacy],
        ])
        XCTAssertFalse(pages(.everything).joined().contains(.moreFeatures))
    }

    func testHouseholdOnly() {
        XCTAssertEqual(pages(Self.householdOnly)[2], [.household, .appleWatch, .moreFeatures])
        XCTAssertEqual(pages(Self.householdOnly, watch: false)[2], [.household, .moreFeatures])
        XCTAssertFalse(pages(Self.householdOnly).joined().contains(.kids))
    }

    func testEitherServiceShowsTheServicesRow() {
        for setup in [SettingsSetupState(readingSites: true), SettingsSetupState(releaseRadar: true)] {
            XCTAssertTrue(setup.services)
            XCTAssertTrue(pages(setup)[2].contains(.services))
        }
        XCTAssertFalse(SettingsSetupState.nothing.services)
    }

    func testKidsRowNeedsAChildProfileOrThePicker() {
        XCTAssertEqual(pages(SettingsSetupState(kids: true))[0], [.account, .downloads, .serverTools, .kids])
        XCTAssertEqual(pages(SettingsSetupState(kids: true), tools: false)[0], [.account, .downloads, .kids])
    }

    /// Every combination: no group is empty, none is a lone odd row, none has more than four.
    func testNoGroupIsEmptyALoneRowOrTooLong() {
        for setup in Self.allStates {
            for watch in [true, false] {
                for tools in [true, false] {
                    for group in pages(setup, watch: watch, tools: tools) {
                        XCTAssertGreaterThanOrEqual(group.count, 2, "\(setup) watch=\(watch) tools=\(tools): \(group)")
                        XCTAssertLessThanOrEqual(group.count, 4, "\(setup) watch=\(watch) tools=\(tools): \(group)")
                    }
                }
            }
        }
    }

    /// Every page is reachable exactly once from the root or More Features (Features & Tips and
    /// Support from About; Recent Changes and Diagnostics from Support).
    func testEveryPageIsReachableOnce() {
        let fromElsewhere: Set<SettingsPage> = [.featuresTips, .support, .recentChanges, .diagnostics]
        for setup in Self.allStates {
            let root = pages(setup).joined().filter { $0 != .moreFeatures }
            let more = OptionalSettingsFeature.unset(in: setup).map(\.page)
            let reached = root + more
            XCTAssertEqual(reached.count, Set(reached).count, "\(setup): a page is listed twice")
            // Reading Sites and Release Radar both open Services.
            let normalised = Set(reached.map { $0.isServicesEntryPoint ? SettingsPage.services : $0 })
            XCTAssertEqual(normalised,
                           Set(SettingsPage.allCases).subtracting(fromElsewhere)
                               .subtracting([.moreFeatures, .readingSites, .releaseRadar]),
                           "\(setup)")
        }
    }

    // MARK: - More Features

    func testMoreFeaturesLists() {
        XCTAssertEqual(OptionalSettingsFeature.unset(in: .nothing), [.household, .kids, .readingSites, .releaseRadar])
        XCTAssertEqual(OptionalSettingsFeature.unset(in: .everything), [])
        XCTAssertEqual(OptionalSettingsFeature.unset(in: Self.householdOnly), [.kids, .readingSites, .releaseRadar])
        // One service in use puts Services on the root, so both leave the list.
        XCTAssertEqual(OptionalSettingsFeature.unset(in: SettingsSetupState(releaseRadar: true)), [.household, .kids])
    }

    func testMoreFeaturesOpenTheSamePages() {
        XCTAssertEqual(OptionalSettingsFeature.allCases.map(\.page), [.household, .kids, .readingSites, .releaseRadar])
        XCTAssertTrue(SettingsPage.readingSites.isServicesEntryPoint)
        XCTAssertTrue(SettingsPage.releaseRadar.isServicesEntryPoint)
        XCTAssertFalse(SettingsPage.services.isServicesEntryPoint)
    }

    func testMoreFeaturesSubtitleNamesWhatIsWaiting() {
        let summary = OptionalSettingsFeature.summary(of: [.kids, .readingSites])
        XCTAssertTrue(summary.contains("Kids & Profiles"))
        XCTAssertTrue(summary.contains("Reading Sites"))
    }

    // MARK: - Search

    func testHouseholdSearchLandsOnHouseholdWhetherOrNotItIsSetUp() {
        for hasMore in [true, false] {
            var state = SettingsSearchEntry.LiveState()
            state.isInHousehold = !hasMore
            state.hasMoreFeatures = hasMore
            let results = SettingsSearchIndex.results(for: "household", state: state)
            XCTAssertTrue(results.contains { $0.page == .household }, "hasMoreFeatures=\(hasMore)")
        }
    }

    func testServicesSearchesLandOnServices() {
        for query in ["release radar", "hardcover", "goodreads"] {
            let results = SettingsSearchIndex.results(for: query)
            XCTAssertTrue(results.contains { $0.page == .services }, query)
            XCTAssertFalse(results.contains { $0.page == .readingSites || $0.page == .releaseRadar }, query)
        }
    }

    func testKidsSearchStillFindsKids() {
        XCTAssertTrue(SettingsSearchIndex.results(for: "kids").contains { $0.page == .kids })
    }

    func testFeedbackSearchLandsOnSupport() {
        let results = SettingsSearchIndex.results(for: "feedback")
        XCTAssertTrue(results.contains { $0.row == SettingsRow.feedbackReport && $0.page == .support })
        XCTAssertTrue(results.contains { $0.row == SettingsRow.sendFeedback && $0.page == .support })
    }

    func testMoreFeaturesEntryHidesWhenEverythingIsSetUp() {
        var state = SettingsSearchEntry.LiveState()
        XCTAssertTrue(SettingsSearchIndex.results(for: "more features", state: state).contains { $0.page == .moreFeatures })
        state.hasMoreFeatures = false
        XCTAssertFalse(SettingsSearchIndex.results(for: "more features", state: state).contains { $0.page == .moreFeatures })
    }

    func testDroppedFeaturesTipsEntriesAreGone() {
        for query in ["cassette wall", "passport", "b-side"] {
            XCTAssertFalse(SettingsSearchIndex.results(for: query).contains { $0.page == .featuresTips }, query)
        }
    }

    // MARK: - Helpers

    private static var allStates: [SettingsSetupState] {
        var out: [SettingsSetupState] = []
        for h in [false, true] {
            for k in [false, true] {
                for r in [false, true] {
                    for rr in [false, true] {
                        out.append(SettingsSetupState(household: h, kids: k, readingSites: r, releaseRadar: rr))
                    }
                }
            }
        }
        return out
    }
}
