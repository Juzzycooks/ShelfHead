import XCTest
@testable import ShelfHead_Watch

/// Batch 509: standalone playback of a fresh book never seeded the chapter-skip tracker,
/// so the first tick had no previous position and the first chapter's start trim never
/// applied (the iPhone seeds it in `AudioPlayerService.startPlayback`).
/// `WatchChapterSkipRule.initialTickTime` is that seed; these pin it and its hand-off to
/// `WatchChapterSkipRule.target` on the first tick.
@MainActor
final class Batch509WatchChapterSkipSeedTests: XCTestCase {
    private let book: [WatchChapterSkipRule.Bounds] = [
        .init(start: 0, end: 600), .init(start: 600, end: 1200), .init(start: 1200, end: 1800)
    ]

    func testAStartAtTheTopOfTheBookSeedsJustBeforeTheFirstChapter() {
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: 0, startOffset: 0), -0.01)
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: 0, startOffset: 0.4), -0.01)
    }

    func testAResumeElsewhereSeedsTheResumePosition() {
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: 0, startOffset: 0.5), 0.5)
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: 0, startOffset: 812), 812)
    }

    func testNoChaptersSeedsTheStartOffset() {
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: nil, startOffset: 0), 0)
    }

    func testAFirstChapterThatDoesNotStartAtZeroIsMeasuredFromItsOwnStart() {
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: 3, startOffset: 3.2), 2.99, accuracy: 0.0001)
        XCTAssertEqual(WatchChapterSkipRule.initialTickTime(firstChapterStart: 3, startOffset: 0), 0)
    }

    // MARK: First tick after the seed

    func testAFreshBooksFirstTickTrimsTheFirstChapter() {
        let seed = WatchChapterSkipRule.initialTickTime(firstChapterStart: book.first?.start, startOffset: 0)
        XCTAssertEqual(WatchChapterSkipRule.target(chapters: book, previousTime: seed, currentTime: 1,
                                                   start: 15, end: 0), 15)
    }

    func testAResumedBooksFirstTickDoesNotTrim() {
        let seed = WatchChapterSkipRule.initialTickTime(firstChapterStart: book.first?.start, startOffset: 605)
        XCTAssertNil(WatchChapterSkipRule.target(chapters: book, previousTime: seed, currentTime: 606,
                                                 start: 15, end: 0))
    }

    func testWithTrimsOffAFreshBookDoesNotSkip() {
        let seed = WatchChapterSkipRule.initialTickTime(firstChapterStart: book.first?.start, startOffset: 0)
        XCTAssertNil(WatchChapterSkipRule.target(chapters: book, previousTime: seed, currentTime: 1,
                                                 start: 0, end: 0))
    }

    /// A Watch that has never received the iPhone's settings (signed in on its own, never
    /// reachable) loads all-zero settings: trims off.
    func testNeverReceivedSettingsMeanTrimsOff() throws {
        let suite = "Batch509WatchChapterSkipSeedTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let resolved = WatchChapterSkipSettings.load(from: defaults).resolved(forItem: "li_1")
        XCTAssertEqual(resolved.start, 0)
        XCTAssertEqual(resolved.end, 0)
    }
}
