import XCTest
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11 P3, P5): the Listening Profile confirmation toast and the
/// Volume & Tone Reset row.
@MainActor
final class Batch505ProfileSummaryAndSoundResetTests: XCTestCase {

    private func state(speed: Double = 1.0, boost: Double = 0, timer: SleepTimerOption = .off,
                       pending: Bool = false, fadeOut: Bool = false, screenAwake: Bool = false,
                       haptics: Bool = true, wifiOnly: Bool = false, autoplay: Bool = true,
                       series: Bool = false, bed: AmbientBed? = nil) -> ListeningProfileState {
        ListeningProfileState(speed: speed, volumeBoostDB: boost, sleepTimer: timer,
                              chapterEndTimerPending: pending, sleepFadeOut: fadeOut,
                              keepScreenAwake: screenAwake, chapterHaptics: haptics,
                              wifiOnlyDownloads: wifiOnly, autoplayNext: autoplay,
                              autoContinueSeries: series, ambientBed: bed)
    }

    // MARK: P3 — what changed

    func testNothingChangedListsNothing() {
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(), after: state()), [])
    }

    func testSleepProfileListsSpeedTimerAndFadeOutInOrder() {
        let before = state(speed: 1.0, timer: .off, fadeOut: false)
        let after = state(speed: 0.75, timer: .minutes(30), fadeOut: true)
        XCTAssertEqual(ListeningProfileSummary.changes(before: before, after: after),
                       [.speed(0.75), .sleepTimer(.minutes(30)), .fadeOut(true)])
    }

    func testOnlyRealDifferencesAreListed() {
        // Work over settings that already match it: only the speed moved.
        let before = state(speed: 1.0, haptics: false, wifiOnly: true)
        let after = state(speed: 1.25, haptics: false, wifiOnly: true)
        XCTAssertEqual(ListeningProfileSummary.changes(before: before, after: after), [.speed(1.25)])
    }

    func testBoostComparedInWholeDecibels() {
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(boost: 6.0), after: state(boost: 6.2)), [])
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(boost: 0), after: state(boost: 6)), [.volumeBoost(6)])
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(boost: 6), after: state(boost: 0)), [.volumeBoost(0)])
    }

    func testPendingChapterTimerCountsAsEndOfChapter() {
        // Bedtime Story with no book loaded: the timer arms on play, and the toast says so.
        let after = state(timer: .off, pending: true)
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(), after: after), [.sleepTimer(.endOfChapter)])
        // Already armed for real: a pending flag on top changes nothing the listener sees.
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(timer: .endOfChapter),
                                                       after: state(timer: .off, pending: true)), [])
    }

    func testTurningOffReportsTimerCancelled() {
        XCTAssertEqual(ListeningProfileSummary.changes(before: state(timer: .minutes(30)), after: state(timer: .off)),
                       [.sleepTimer(.off)])
    }

    func testSpeedText() {
        XCTAssertEqual(ListeningProfileSummary.speedText(1.0), "1×")
        XCTAssertEqual(ListeningProfileSummary.speedText(0.75), "0.75×")
        XCTAssertEqual(ListeningProfileSummary.speedText(1.25), "1.25×")
    }

    func testPartsCapAtThreeThenCountTheRest() {
        let changes: [ListeningProfileSummary.Change] = [
            .speed(1.0), .volumeBoost(0), .fadeOut(true), .screenAwake(false), .autoplayNext(false),
        ]
        let parts = ListeningProfileSummary.parts(for: changes)
        XCTAssertEqual(parts.count, 4)
        XCTAssertEqual(parts.first, "1×")
        XCTAssertEqual(parts.last, "+2 more")
    }

    func testPartsUncappedAtThree() {
        let parts = ListeningProfileSummary.parts(for: [.speed(0.75), .sleepTimer(.minutes(30)), .fadeOut(true)])
        XCTAssertEqual(parts, ["0.75×", "timer 30 min", "fade-out on"])
    }

    func testLineNamesTheProfileAndWhatChanged() {
        let line = ListeningProfileSummary.line(profile: .sleep,
                                                before: state(speed: 1.0),
                                                after: state(speed: 0.75, timer: .minutes(30)))
        XCTAssertTrue(line.hasPrefix("\(ListeningProfile.sleep.label): "), line)
        XCTAssertTrue(line.contains("0.75×"), line)
        XCTAssertTrue(line.contains("timer 30 min"), line)
    }

    func testLineWhenNothingChanged() {
        XCTAssertEqual(ListeningProfileSummary.line(profile: .work, before: state(), after: state()),
                       "\(ListeningProfile.work.label) on")
        XCTAssertEqual(ListeningProfileSummary.line(profile: .off, before: state(), after: state()),
                       "Listening profile off")
    }

    func testLineForOffSaysWhatWentBack() {
        let line = ListeningProfileSummary.line(profile: .off, before: state(speed: 1.0, boost: 6),
                                                after: state(speed: 1.5, boost: 0))
        XCTAssertTrue(line.hasPrefix("Profile off: "), line)
        XCTAssertTrue(line.contains("1.5×"), line)
        XCTAssertTrue(line.contains("boost off"), line)
    }

    // MARK: P5 — Reset row

    func testResetDisabledOnlyAtDefaults() {
        XCTAssertTrue(AudioSettingsSection.isAtDefaults(volumeBoostDB: 0, bassDB: 0, trebleDB: 0))
        XCTAssertFalse(AudioSettingsSection.isAtDefaults(volumeBoostDB: 3, bassDB: 0, trebleDB: 0))
        XCTAssertFalse(AudioSettingsSection.isAtDefaults(volumeBoostDB: 0, bassDB: -2, trebleDB: 0))
        XCTAssertFalse(AudioSettingsSection.isAtDefaults(volumeBoostDB: 0, bassDB: 0, trebleDB: 1))
    }

    func testResetDefaultsMatchTheFlatReadout() {
        XCTAssertEqual(AudioSettingsSection.defaultVolumeBoostDB, 0)
        XCTAssertEqual(AudioSettingsSection.toneLabel(AudioSettingsSection.defaultToneDB), "Flat")
    }

    // MARK: - Batch 506: Undo on the switch toast

    func testUndoTargetIsThePreviousProfile() {
        XCTAssertEqual(ListeningProfileManager.undoTarget(previous: .off, picked: .sleep), .off)
        XCTAssertEqual(ListeningProfileManager.undoTarget(previous: .sleep, picked: .off), .sleep)
    }

    func testUndoTargetIsNilWhenNothingChanged() {
        XCTAssertNil(ListeningProfileManager.undoTarget(previous: .sleep, picked: .sleep))
    }
}
