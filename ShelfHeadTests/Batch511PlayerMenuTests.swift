import XCTest
@testable import ShelfHead

/// Batch 511: the full player's ⋯ menu, trimmed from about 12 top-level rows to at most six.
/// Pins the menu's composition (`PlayerView.playerMenuRows`), what its Share submenu holds
/// (`PlayerView.playerShareActions`) and the Playback Settings sheet's scope line.
@MainActor
final class Batch511PlayerMenuTests: XCTestCase {

    private typealias Row = PlayerView.PlayerMenuRow
    private typealias Share = PlayerView.PlayerShareAction

    // MARK: Top-level rows

    func testCommonCaseIsAtMostSixRows() {
        // A downloaded book with a transcript: the most rows the menu ever has.
        let rows = PlayerView.playerMenuRows(exploreStory: .tools)
        XCTAssertLessThanOrEqual(rows.count, 6)
        XCTAssertEqual(rows, [.iconRow, .exploreStory, .drivingMode, .upNext, .listeningProfile, .playbackSettings])
    }

    func testExploreTheStoryIsOneRowInEveryVisibleState() {
        let states: [PlayerView.ExploreStoryMenuRow] = [.tools, .offer, .transcribing(percent: nil),
                                                        .transcribing(percent: 42)]
        for state in states {
            let rows = PlayerView.playerMenuRows(exploreStory: state)
            XCTAssertEqual(rows.filter { $0 == .exploreStory }.count, 1, "\(state)")
            XCTAssertEqual(rows.count, 6, "\(state)")
        }
    }

    func testNoTranscriptSlotDropsTheRowOnly() {
        // A podcast, a book that isn't downloaded, or a device that can't transcribe (iOS below 26).
        XCTAssertEqual(PlayerView.playerMenuRows(exploreStory: .hidden),
                       [.iconRow, .drivingMode, .upNext, .listeningProfile, .playbackSettings])
    }

    func testListeningRowsAreAlwaysThereInOrder() {
        for state: PlayerView.ExploreStoryMenuRow in [.hidden, .tools, .offer] {
            let rows = PlayerView.playerMenuRows(exploreStory: state)
            XCTAssertEqual(Array(rows.suffix(4)), [.drivingMode, .upNext, .listeningProfile, .playbackSettings])
            XCTAssertEqual(rows.first, .iconRow)
        }
    }

    func testPodcastPathEndToEnd() {
        let exploreStory = PlayerView.exploreStoryMenuRow(isPodcast: true, state: .complete,
                                                          canTranscribe: true, isDownloaded: true)
        XCTAssertEqual(PlayerView.playerMenuRows(exploreStory: exploreStory).count, 5)
    }

    // MARK: Share submenu

    func testPlainBookSharesProgressClipAndSharePlay() {
        XCTAssertEqual(PlayerView.playerShareActions(hasBook: true, isPodcast: false, isSocialAvailable: false),
                       [.shareProgress, .clip, .listenTogether])
    }

    func testHouseholdAddsBookClubBeforeSharePlay() {
        XCTAssertEqual(PlayerView.playerShareActions(hasBook: true, isPodcast: false, isSocialAvailable: true),
                       [.shareProgress, .clip, .postToBookClub, .listenTogether])
    }

    func testPodcastKeepsAPlainShareButton() {
        // One action: the icon row shows Share… as a button, not a one-item submenu.
        XCTAssertEqual(PlayerView.playerShareActions(hasBook: true, isPodcast: true, isSocialAvailable: true),
                       [.shareProgress])
        XCTAssertEqual(PlayerView.playerShareActions(hasBook: false, isPodcast: false, isSocialAvailable: true),
                       [.shareProgress])
    }

    func testKidsProfileHasNoBookClub() {
        // `isSocialAvailable` is false on a kid's profile and outside a household.
        let actions = PlayerView.playerShareActions(hasBook: true, isPodcast: false, isSocialAvailable: false)
        XCTAssertFalse(actions.contains(.postToBookClub))
    }

    func testShareChoicesNeverChangeTheRowCount() {
        // Household, SharePlay and kids' rules live inside the Share submenu only.
        XCTAssertEqual(PlayerView.playerMenuRows(exploreStory: .tools).filter { $0 == .iconRow }.count, 1)
    }

    // MARK: Playback Settings sheet

    func testScopeLineSeparatesGlobalFromPerBook() {
        XCTAssertTrue(PlaybackSettingsSheet.appliesToEveryBook(.sound))
        XCTAssertFalse(PlaybackSettingsSheet.appliesToEveryBook(.skipping))
    }
}
