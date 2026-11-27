import XCTest
@testable import ShelfHead_Watch

/// Batch 499 (REVIEW 2026-11-11 F15, F17): the Watch App Intents' decision and the complication's relevance.
final class Batch499WatchIntentTests: XCTestCase {
    private typealias Router = WatchRemoteCommandRouter

    func testNothingLoadedNeverActs() {
        for action: Router.IntentAction in [.resume, .pause, .toggle, .skipForward, .skipBackward, .sleepTimer(.minutes(15))] {
            XCTAssertEqual(Router.intentOutcome(for: action, hasBook: false, isPlaying: false), .nothingLoaded)
        }
    }

    func testResumeAndPauseAreNoOpsInTheStateTheyAsk() {
        XCTAssertEqual(Router.intentOutcome(for: .resume, hasBook: true, isPlaying: true), .alreadyInState)
        XCTAssertEqual(Router.intentOutcome(for: .resume, hasBook: true, isPlaying: false), .performed)
        XCTAssertEqual(Router.intentOutcome(for: .pause, hasBook: true, isPlaying: false), .alreadyInState)
        XCTAssertEqual(Router.intentOutcome(for: .pause, hasBook: true, isPlaying: true), .performed)
    }

    func testSkipsToggleAndSleepActOnALoadedBook() {
        for action: Router.IntentAction in [.toggle, .skipForward, .skipBackward, .sleepTimer(.endOfChapter)] {
            XCTAssertEqual(Router.intentOutcome(for: action, hasBook: true, isPlaying: false), .performed)
        }
    }

    func testSleepMinutesAreClamped() {
        XCTAssertEqual(Router.clampedSleepMinutes(0), 1)
        XCTAssertEqual(Router.clampedSleepMinutes(-5), 1)
        XCTAssertEqual(Router.clampedSleepMinutes(45), 45)
        XCTAssertEqual(Router.clampedSleepMinutes(1000), 180)
    }

    func testRelevanceScore() {
        XCTAssertNil(WatchComplicationSnapshot.relevanceScore(isPlaying: true, age: 0, hasBook: false))
        XCTAssertEqual(WatchComplicationSnapshot.relevanceScore(isPlaying: true, age: 100_000, hasBook: true), 10)
        XCTAssertEqual(WatchComplicationSnapshot.relevanceScore(isPlaying: false, age: 3600, hasBook: true), 4)
        XCTAssertNil(WatchComplicationSnapshot.relevanceScore(isPlaying: false, age: 7 * 3600, hasBook: true))
    }
}
