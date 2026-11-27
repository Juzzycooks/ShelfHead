import XCTest
@testable import ShelfHead

// Batch 499 (REVIEW 2026-11-11 F12 / F17): the pure decisions behind the new Shortcuts actions
// and the Continue Listening / Daily Goal widgets.
final class ShortcutsActionsAndWidgetsTests: XCTestCase {

    // MARK: Sleep timer modes

    func testSleepTimerMinutesModeKeepsValidation() {
        XCTAssertEqual(StartSleepTimerIntent.outcome(mode: .minutes, minutes: 45, hasChapters: false), .set(.minutes(45)))
        XCTAssertEqual(StartSleepTimerIntent.outcome(mode: .minutes, minutes: 500, hasChapters: false), .set(.minutes(180)))
        XCTAssertEqual(StartSleepTimerIntent.outcome(mode: .minutes, minutes: 0, hasChapters: true), .tooLow)
    }

    func testSleepTimerEndOfChapterNeedsChapters() {
        XCTAssertEqual(StartSleepTimerIntent.outcome(mode: .endOfChapter, minutes: 30, hasChapters: true), .set(.endOfChapter))
        XCTAssertEqual(StartSleepTimerIntent.outcome(mode: .endOfChapter, minutes: 30, hasChapters: false), .needsChapters)
    }

    func testSleepTimerOffIgnoresMinutesAndChapters() {
        XCTAssertEqual(StartSleepTimerIntent.outcome(mode: .off, minutes: 0, hasChapters: false), .set(.off))
    }

    // MARK: Chapters, bookmark, speed

    func testChapterActionNeverStartsAColdBook() {
        let go = PlaybackCoordinator.chapterIntentAction
        XCTAssertEqual(go(false, false, true, true, true), .noBook)
        XCTAssertEqual(go(true, true, true, true, true), .needsPlayFirst)
        XCTAssertEqual(go(true, false, false, true, true), .noChapters)
        XCTAssertEqual(go(true, false, true, true, false), .atLastChapter)
        XCTAssertEqual(go(true, false, true, false, false), .go, "previous is fine on the last chapter")
        XCTAssertEqual(go(true, false, true, true, true), .go)
    }

    func testBookmarkNeedsBookPositionAndNoRecapMontage() {
        XCTAssertTrue(PlaybackCoordinator.canBookmark(hasBook: true, time: 12, isTransientOverride: false))
        XCTAssertFalse(PlaybackCoordinator.canBookmark(hasBook: false, time: 12, isTransientOverride: false))
        XCTAssertFalse(PlaybackCoordinator.canBookmark(hasBook: true, time: 0, isTransientOverride: false))
        XCTAssertFalse(PlaybackCoordinator.canBookmark(hasBook: true, time: 12, isTransientOverride: true))
    }

    func testSpeedValidationRejectsOutOfRangeAndRoundsToFiveHundredths() {
        XCTAssertEqual(SetPlaybackSpeedIntent.validatedSpeed(0.5), 0.5)
        XCTAssertEqual(SetPlaybackSpeedIntent.validatedSpeed(3.0), 3.0)
        XCTAssertEqual(SetPlaybackSpeedIntent.validatedSpeed(1.27), 1.25)
        XCTAssertNil(SetPlaybackSpeedIntent.validatedSpeed(0.4))
        XCTAssertNil(SetPlaybackSpeedIntent.validatedSpeed(10))
        XCTAssertNil(SetPlaybackSpeedIntent.validatedSpeed(.nan))
    }

    func testSpeedLabel() {
        XCTAssertEqual(SetPlaybackSpeedIntent.speedLabel(2), "2\u{00d7}")
        XCTAssertEqual(SetPlaybackSpeedIntent.speedLabel(1.25), "1.25\u{00d7}")
    }

    func testListeningProfileChoiceMapsAndOmitsBedtimeStory() {
        XCTAssertEqual(ListeningProfileChoice.commute.profile, .driving)
        XCTAssertEqual(ListeningProfileChoice.off.profile, .off)
        XCTAssertFalse(ListeningProfileChoice.allCases.map(\.profile).contains(.bedtimeStory))
    }

    func testCurrentBookSummaryLine() {
        XCTAssertEqual(GetCurrentAudiobookIntent.summaryLine(chapter: nil, position: 65, duration: 0), (65.0).formattedTime)
        XCTAssertTrue(GetCurrentAudiobookIntent.summaryLine(chapter: "Chapter 3", position: 65, duration: 600).hasPrefix("Chapter 3, "))
    }

    // MARK: Continue Listening

    private func book(_ id: String, at time: Double, of duration: Double = 1000, stamp: Double) -> SharedLibrary.PinnableBook {
        .init(id: id, title: id, author: "A", currentTime: time, duration: duration,
              updatedAt: Date(timeIntervalSince1970: stamp))
    }

    func testContinueListeningOrdersByRecencyAndDropsUnstartedAndFinished() {
        let payload = SharedLibrary.Payload(books: [
            book("queued", at: 0, stamp: 900),
            book("old", at: 10, stamp: 100),
            book("done", at: 999.5, stamp: 800),
            book("new", at: 10, stamp: 500),
        ])
        XCTAssertEqual(ContinueListeningLayout.books(from: payload, limit: 4).map(\.id), ["new", "old"])
        XCTAssertEqual(ContinueListeningLayout.books(from: payload, limit: 1).map(\.id), ["new"])
        XCTAssertTrue(ContinueListeningLayout.books(from: payload, limit: 0).isEmpty)
    }

    func testContinueListeningCapacitiesAndLink() {
        XCTAssertEqual(ContinueListeningLayout.capacity(columns: .small), 1)
        XCTAssertEqual(ContinueListeningLayout.capacity(columns: .medium), 4)
        XCTAssertEqual(ContinueListeningLayout.link(for: book("abc", at: 1, stamp: 1))?.absoluteString, "shelfhead://book/abc")
    }

    // MARK: Goal widget

    private func day(_ offset: Int, from now: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: offset, to: now)!
    }

    func testGoalDisplayToday() {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let d = SharedListeningGoal.display(.init(todaySeconds: 900, goalMinutes: 30, streakDays: 4, savedAt: now), now: now, calendar: cal)
        XCTAssertEqual(d.minutesToday, 15)
        XCTAssertEqual(d.fraction, 0.5, accuracy: 0.001)
        XCTAssertFalse(d.goalMet)
        XCTAssertEqual(d.streakDays, 4)
        let met = SharedListeningGoal.display(.init(todaySeconds: 4000, goalMinutes: 30, streakDays: 4, savedAt: now), now: now, calendar: cal)
        XCTAssertTrue(met.goalMet)
        XCTAssertEqual(met.fraction, 1)
    }

    func testGoalDisplayStaleFigureResetsAndOldStreakLapses() {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let yesterday = day(-1, from: now, calendar: cal)
        let y = SharedListeningGoal.display(.init(todaySeconds: 3000, goalMinutes: 30, streakDays: 6, savedAt: yesterday), now: now, calendar: cal)
        XCTAssertEqual(y.minutesToday, 0)
        XCTAssertEqual(y.streakDays, 6, "yesterday's streak is still alive until today ends")
        let old = SharedListeningGoal.display(.init(todaySeconds: 3000, goalMinutes: 30, streakDays: 6, savedAt: day(-3, from: now, calendar: cal)), now: now, calendar: cal)
        XCTAssertEqual(old.streakDays, 0)
    }

    func testGoalOffHasNoFraction() {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let d = SharedListeningGoal.display(.init(todaySeconds: 3000, goalMinutes: 0, streakDays: 1, savedAt: now), now: now, calendar: cal)
        XCTAssertEqual(d.fraction, 0)
        XCTAssertFalse(d.goalMet)
    }
}
