import XCTest
@testable import ShelfHead

/// Batch 505 (W3, W6): the shared playback snapshot's sleep timer fields and finished-book
/// rule, which the Control Centre sleep timer and the playback widgets read. Pure functions
/// only; the widget views and the App Group I/O aren't exercised here.
final class Batch505WidgetSnapshotTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - W3: snapshot fields stay backward compatible

    func testRecordWithoutSleepDetailDecodesToNil() throws {
        let json = """
        {"itemId":"1","title":"T","author":"A","currentTime":0,"duration":100,\
        "isPlaying":true,"updatedAt":719528400,"sleepTimerActive":true}
        """.data(using: .utf8)!
        let snapshot = try JSONDecoder().decode(SharedPlayback.Snapshot.self, from: json)
        XCTAssertEqual(snapshot.sleepTimerActive, true)
        XCTAssertNil(snapshot.sleepTimerEndDate)
        XCTAssertNil(snapshot.sleepTimerKind)
        XCTAssertNil(snapshot.sleepTimerWallRemaining)
        // An older app build's armed timer: the control falls back to "On".
        XCTAssertEqual(snapshot.sleepTimerControlDisplay(now: now), .on)
    }

    func testUnknownKindDoesNotFailTheRecord() throws {
        let json = """
        {"itemId":"1","title":"T","author":"A","currentTime":0,"duration":100,\
        "isPlaying":true,"updatedAt":719528400,"sleepTimerActive":true,\
        "sleepTimerKind":"somethingNew","sleepTimerWallRemaining":120}
        """.data(using: .utf8)!
        let snapshot = try JSONDecoder().decode(SharedPlayback.Snapshot.self, from: json)
        XCTAssertEqual(snapshot.title, "T")
        XCTAssertNil(snapshot.sleepTimerKind)
        XCTAssertEqual(snapshot.sleepTimerWallRemaining, 120)
    }

    func testSleepDetailRoundTrips() throws {
        let end = now.addingTimeInterval(600)
        let original = SharedPlayback.Snapshot(
            itemId: "1", title: "T", author: "A", currentTime: 10, duration: 100,
            isPlaying: true, updatedAt: now, sleepTimerActive: true,
            sleepTimerEndDate: end, sleepTimerKind: .countdown, sleepTimerWallRemaining: 600)
        let decoded = try JSONDecoder().decode(SharedPlayback.Snapshot.self,
                                               from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
    }

    // MARK: - W3: what the control says

    func testOffShowsNothing() {
        XCTAssertNil(SharedPlayback.sleepTimerControlDisplay(
            active: false, kind: .countdown, endDate: now.addingTimeInterval(60), wallRemaining: 60, now: now))
    }

    func testRunningCountdownShowsItsEndToTheMinute() {
        let end = now.addingTimeInterval(25 * 60 + 20)
        let display = SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .countdown, endDate: end, wallRemaining: 25 * 60 + 20, now: now)
        guard case .until(let shown)? = display else { return XCTFail("expected .until, got \(String(describing: display))") }
        XCTAssertEqual(shown.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60), 0)
        XCTAssertLessThanOrEqual(abs(shown.timeIntervalSince(end)), 30)
    }

    func testCountdownTicksDoNotChangeTheDisplay() {
        // A second later the countdown has one second less: same end, same display, so the
        // app doesn't reload the control on every tick.
        let a = SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .countdown, endDate: now.addingTimeInterval(600), wallRemaining: 600, now: now)
        let b = SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .countdown, endDate: now.addingTimeInterval(600), wallRemaining: 599,
            now: now.addingTimeInterval(1))
        XCTAssertEqual(a, b)
    }

    func testPausedCountdownShowsMinutesLeftRoundedUp() {
        XCTAssertEqual(SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .countdown, endDate: nil, wallRemaining: 61, now: now), .minutesLeft(2))
        XCTAssertEqual(SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .countdown, endDate: nil, wallRemaining: 5, now: now), .minutesLeft(1))
    }

    func testPassedEndIsStaleAndSaysOn() {
        XCTAssertEqual(SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .countdown, endDate: now.addingTimeInterval(-5), wallRemaining: 10, now: now), .on)
    }

    func testChapterAndBookTimersNameWhereTheyStop() {
        XCTAssertEqual(SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .chapter, endDate: now.addingTimeInterval(300), wallRemaining: 300, now: now), .chapterEnd)
        XCTAssertEqual(SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: .endOfBook, endDate: nil, wallRemaining: 3000, now: now), .bookEnd)
    }

    /// The app feeds the control from the Live Activity's own pure function; pin that the
    /// two agree for a plain countdown, playing and paused.
    func testLiveActivityStateFeedsTheControl() {
        let playing = LiveActivityController.sleepState(
            option: .minutes(30), remaining: 1800, hasMediaTarget: false, isPlaying: true,
            rate: 1.5, currentTime: 0, duration: 0, title: "", now: now)
        guard case .until? = SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: playing?.kind, endDate: playing?.endDate,
            wallRemaining: playing?.pausedRemaining, now: now) else { return XCTFail("expected .until") }

        let paused = LiveActivityController.sleepState(
            option: .minutes(30), remaining: 1800, hasMediaTarget: false, isPlaying: false,
            rate: 1, currentTime: 0, duration: 0, title: "", now: now)
        XCTAssertEqual(SharedPlayback.sleepTimerControlDisplay(
            active: true, kind: paused?.kind, endDate: paused?.endDate,
            wallRemaining: paused?.pausedRemaining, now: now), .minutesLeft(30))
    }

    // MARK: - W6: finished books

    func testPausedAtTheEndIsFinished() {
        XCTAssertTrue(SharedPlayback.isFinished(currentTime: 36_000, duration: 36_000, isPlaying: false))
        XCTAssertTrue(SharedPlayback.isFinished(currentTime: 35_975, duration: 36_000, isPlaying: false))
        // Short book: the 2 s floor.
        XCTAssertTrue(SharedPlayback.isFinished(currentTime: 98.5, duration: 100, isPlaying: false))
    }

    func testPausedMinutesFromTheEndOfALongBookIsNotFinished() {
        // 0.5% of 10 h is 3 min; the 30 s cap keeps this a paused book.
        XCTAssertFalse(SharedPlayback.isFinished(currentTime: 36_000 - 120, duration: 36_000, isPlaying: false))
    }

    func testPlayingOrEmptyIsNeverFinished() {
        XCTAssertFalse(SharedPlayback.isFinished(currentTime: 100, duration: 100, isPlaying: true))
        XCTAssertFalse(SharedPlayback.isFinished(currentTime: 0, duration: 0, isPlaying: false))
        XCTAssertFalse(SharedPlayback.isFinished(currentTime: .nan, duration: 100, isPlaying: false))
    }

    func testSnapshotConvenienceMatches() {
        let snapshot = SharedPlayback.Snapshot(itemId: "1", title: "T", author: "A", currentTime: 100,
                                               duration: 100, isPlaying: false, updatedAt: now)
        XCTAssertTrue(snapshot.isFinished)
    }
}
