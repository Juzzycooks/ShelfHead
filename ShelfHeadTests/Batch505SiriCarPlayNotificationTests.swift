import XCTest
import UserNotifications
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11 W11): the daily reminder's plan. Seven weekly repeating triggers
/// keep it daily with no help from the app; listening today (before the reminder time) leaves
/// today's weekday out, covered by one-shots on that weekday for the next weeks.
final class Batch505DailyReminderPlannerTests: XCTestCase {
    private typealias Planner = DailyReminderPlanner

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: Next fire date

    func testNoListeningBeforeTheTimeFiresToday() {
        let next = Planner.nextFireDate(now: date(11, 8), hour: 19, minute: 30, listenedToday: false, calendar: calendar)
        XCTAssertEqual(next, date(11, 19, 30))
    }

    func testListeningBeforeTheTimeMovesItToTomorrow() {
        let next = Planner.nextFireDate(now: date(11, 8), hour: 19, minute: 30, listenedToday: true, calendar: calendar)
        XCTAssertEqual(next, date(12, 19, 30))
    }

    func testAfterTheTimeItIsTomorrowEitherWay() {
        XCTAssertEqual(Planner.nextFireDate(now: date(11, 20), hour: 19, minute: 0, listenedToday: false, calendar: calendar),
                       date(12, 19))
        XCTAssertEqual(Planner.nextFireDate(now: date(11, 20), hour: 19, minute: 0, listenedToday: true, calendar: calendar),
                       date(12, 19))
    }

    func testTomorrowCrossesTheMonth() {
        let next = Planner.nextFireDate(now: date(31, 8), hour: 7, minute: 0, listenedToday: true, calendar: calendar)
        XCTAssertEqual(next, calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 7)))
    }

    // MARK: Plan

    func testNoSkipIsSevenRepeatingWeekdays() {
        let plan = Planner.plan(now: date(11, 8), hour: 19, minute: 0, listenedToday: false, calendar: calendar)
        XCTAssertFalse(plan.skipsToday)
        XCTAssertEqual(plan.requests.count, 7)
        XCTAssertTrue(plan.requests.allSatisfy(\.repeats))
        XCTAssertEqual(Set(plan.requests.compactMap(\.dateComponents.weekday)), Set(1...7))
        XCTAssertTrue(plan.requests.allSatisfy { $0.dateComponents.hour == 19 && $0.dateComponents.minute == 0 })
    }

    func testSkipLeavesTodayOutAndCoversItWithOneShots() {
        let now = date(11, 8)
        let today = calendar.component(.weekday, from: now)
        let plan = Planner.plan(now: now, hour: 19, minute: 15, listenedToday: true, calendar: calendar)
        XCTAssertTrue(plan.skipsToday)
        XCTAssertEqual(plan.nextFire, date(12, 19, 15))

        let repeating = plan.requests.filter(\.repeats)
        XCTAssertEqual(repeating.count, 6)
        XCTAssertFalse(repeating.contains { $0.dateComponents.weekday == today })

        let oneShots = plan.requests.filter { !$0.repeats }
        XCTAssertEqual(oneShots.count, Planner.skipWeeksCovered)
        let fires = oneShots.compactMap { calendar.date(from: $0.dateComponents) }
        XCTAssertEqual(fires, [date(18, 19, 15), date(25, 19, 15),
                               calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 19, minute: 15))!,
                               calendar.date(from: DateComponents(year: 2027, month: 1, day: 8, hour: 19, minute: 15))!])
        XCTAssertTrue(fires.allSatisfy { calendar.component(.weekday, from: $0) == today })
    }

    func testListeningAfterTheTimeSkipsNothing() {
        let plan = Planner.plan(now: date(11, 21), hour: 19, minute: 0, listenedToday: true, calendar: calendar)
        XCTAssertFalse(plan.skipsToday)
        XCTAssertEqual(plan.requests.filter(\.repeats).count, 7)
        XCTAssertTrue(plan.requests.allSatisfy(\.repeats))
    }

    func testIdentifiersAreKnownAndUnique() {
        let all = Planner.allIdentifiers
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertTrue(all.contains(Planner.legacyIdentifier))
        XCTAssertEqual(all.count, 1 + 7 + Planner.skipWeeksCovered)
        for listened in [false, true] {
            let plan = Planner.plan(now: date(11, 8), hour: 19, minute: 0, listenedToday: listened, calendar: calendar)
            XCTAssertTrue(Set(plan.requests.map(\.identifier)).isSubset(of: Set(all)))
            XCTAssertFalse(plan.requests.contains { $0.identifier == Planner.legacyIdentifier })
        }
    }

    func testSignatureIsStableAndNamesWhatChanged() {
        let a = Planner.plan(now: date(11, 8), hour: 19, minute: 0, listenedToday: false, calendar: calendar)
        let laterSameDay = Planner.plan(now: date(11, 9), hour: 19, minute: 0, listenedToday: false, calendar: calendar)
        let nextDay = Planner.plan(now: date(12, 9), hour: 19, minute: 0, listenedToday: false, calendar: calendar)
        let skip = Planner.plan(now: date(11, 8), hour: 19, minute: 0, listenedToday: true, calendar: calendar)
        let sig = a.signature(hour: 19, minute: 0, bookTitle: "Dune")
        XCTAssertEqual(sig, laterSameDay.signature(hour: 19, minute: 0, bookTitle: "Dune"))
        // No skip looks the same every day, so a daily foreground doesn't rewrite anything.
        XCTAssertEqual(sig, nextDay.signature(hour: 19, minute: 0, bookTitle: "Dune"))
        XCTAssertNotEqual(sig, skip.signature(hour: 19, minute: 0, bookTitle: "Dune"))
        XCTAssertNotEqual(sig, a.signature(hour: 19, minute: 0, bookTitle: "Emma"))
        XCTAssertNotEqual(sig, a.signature(hour: 19, minute: 0, bookTitle: nil))
        XCTAssertNotEqual(sig, a.signature(hour: 20, minute: 0, bookTitle: "Dune"))
    }

    // MARK: Listened today

    func testServerStatsCountOnlyForToday() {
        let now = date(11, 18)
        XCTAssertTrue(Planner.listenedToday(serverTodaySeconds: 120, serverSavedAt: date(11, 7), lastPlaybackAt: nil,
                                            snapshotIsPlaying: false, snapshotUpdatedAt: nil, now: now, calendar: calendar))
        XCTAssertFalse(Planner.listenedToday(serverTodaySeconds: 120, serverSavedAt: date(10, 22), lastPlaybackAt: nil,
                                             snapshotIsPlaying: false, snapshotUpdatedAt: nil, now: now, calendar: calendar))
        XCTAssertFalse(Planner.listenedToday(serverTodaySeconds: 0, serverSavedAt: date(11, 7), lastPlaybackAt: nil,
                                             snapshotIsPlaying: false, snapshotUpdatedAt: nil, now: now, calendar: calendar))
    }

    func testLocalPlaybackStampCountsOnlyForToday() {
        let now = date(11, 18)
        XCTAssertTrue(Planner.listenedToday(serverTodaySeconds: nil, serverSavedAt: nil, lastPlaybackAt: date(11, 6),
                                            snapshotIsPlaying: false, snapshotUpdatedAt: nil, now: now, calendar: calendar))
        XCTAssertFalse(Planner.listenedToday(serverTodaySeconds: nil, serverSavedAt: nil, lastPlaybackAt: date(10, 23),
                                             snapshotIsPlaying: false, snapshotUpdatedAt: nil, now: now, calendar: calendar))
    }

    func testPlayingSnapshotCountsButAPausedOneDoesNot() {
        let now = date(11, 18)
        XCTAssertTrue(Planner.listenedToday(serverTodaySeconds: nil, serverSavedAt: nil, lastPlaybackAt: nil,
                                            snapshotIsPlaying: true, snapshotUpdatedAt: date(11, 17), now: now, calendar: calendar))
        XCTAssertFalse(Planner.listenedToday(serverTodaySeconds: nil, serverSavedAt: nil, lastPlaybackAt: nil,
                                             snapshotIsPlaying: false, snapshotUpdatedAt: date(11, 17), now: now, calendar: calendar))
        XCTAssertFalse(Planner.listenedToday(serverTodaySeconds: nil, serverSavedAt: nil, lastPlaybackAt: nil,
                                             snapshotIsPlaying: true, snapshotUpdatedAt: date(10, 17), now: now, calendar: calendar))
    }

    // MARK: Book title

    func testBookTitleIsNamedUnlessMissingOrFinished() {
        XCTAssertEqual(Planner.reminderBookTitle(title: "Dune", currentTime: 100, duration: 1000), "Dune")
        XCTAssertEqual(Planner.reminderBookTitle(title: "Dune (Unabridged)", currentTime: 100, duration: 1000), "Dune")
        XCTAssertNil(Planner.reminderBookTitle(title: nil, currentTime: 0, duration: 0))
        XCTAssertNil(Planner.reminderBookTitle(title: "  ", currentTime: 0, duration: 0))
        XCTAssertNil(Planner.reminderBookTitle(title: "Dune", currentTime: 999.9, duration: 1000))
        XCTAssertEqual(Planner.reminderBookTitle(title: "Dune", currentTime: 0, duration: 0), "Dune")
    }

    // MARK: Content

    func testDailyReminderNamesTheBookOrFallsBack() {
        let named = NotificationContentFactory.dailyReminder(bookTitle: "Dune")
        XCTAssertTrue(named.body.contains("Dune"))
        let generic = NotificationContentFactory.dailyReminder(bookTitle: nil)
        XCTAssertEqual(generic.body, NotificationContentFactory.dailyReminder().body)
        XCTAssertEqual(NotificationContentFactory.dailyReminder(bookTitle: "   ").body, generic.body)
        XCTAssertFalse(generic.body.isEmpty)
        // Routing and loudness unchanged by naming the book.
        XCTAssertEqual(named.categoryIdentifier, NotificationRoute.Category.dailyReminder.rawValue)
        XCTAssertEqual(named.threadIdentifier, NotificationContentFactory.ThreadID.dailyReminder.rawValue)
        XCTAssertNotNil(named.sound)
    }
}

/// Batch 505 (scan 2026-12-11 W10): the release reminder leads with the book.
final class Batch505ReleaseReminderContentTests: XCTestCase {
    func testTitleNamesTheBookAndBodyTheSeries() {
        let content = NotificationContentFactory.releaseReminder(title: "Leviathan Falls", seriesName: "The Expanse",
                                                                 sequenceLabel: "Book 9")
        XCTAssertTrue(content.title.contains("Leviathan Falls"))
        XCTAssertNotEqual(content.title, "Out today")
        XCTAssertTrue(content.body.contains("The Expanse"))
        XCTAssertTrue(content.body.contains("Book 9"))
        XCTAssertFalse(content.body.contains("Leviathan Falls"))
    }
}

/// Batch 505 (scan 2026-12-11 W2 and W7): what Siri says for Get Current Audiobook, and the
/// skip intents' optional seconds.
final class Batch505SiriAndNotificationTests: XCTestCase {
    private typealias Intent = GetCurrentAudiobookIntent
    private let en = Locale(identifier: "en_US")

    func testSpokenDurationUsesWordsNotClockTimes() {
        let elapsed = Intent.spokenDuration(3723, locale: en)   // 1:02:03
        XCTAssertTrue(elapsed.contains("1 hour"), elapsed)
        XCTAssertTrue(elapsed.contains("2 minutes"), elapsed)
        XCTAssertFalse(elapsed.contains(":"), elapsed)
        XCTAssertFalse(elapsed.contains("second"), elapsed)
    }

    func testSpokenDurationRoundsToTheMinute() {
        let left = Intent.spokenDuration(34_200 - 3723, locale: en)   // 9:30:00 − 1:02:03 = 8:27:57
        XCTAssertTrue(left.contains("8 hours"), left)
        XCTAssertTrue(left.contains("28 minutes"), left)
    }

    func testSpokenDurationUnderAMinuteIsSeconds() {
        XCTAssertTrue(Intent.spokenDuration(45, locale: en).contains("45 seconds"))
        XCTAssertTrue(Intent.spokenDuration(0, locale: en).contains("0"))
        XCTAssertFalse(Intent.spokenDuration(-5, locale: en).contains("-"))
        XCTAssertFalse(Intent.spokenDuration(.nan, locale: en).isEmpty)
    }

    func testSpokenLineWithChapterAndLength() {
        let line = Intent.spokenLine(title: "Dune", chapter: "Chapter 3", position: 3723, duration: 34_200, locale: en)
        let elapsed = Intent.spokenDuration(3723, locale: en)
        let left = Intent.spokenDuration(34_200 - 3723, locale: en)
        XCTAssertEqual(line, "Dune, Chapter 3. \(elapsed) in, \(left) left.")
        XCTAssertFalse(line.contains("/"))
    }

    func testSpokenLineDropsWhatIsUnknown() {
        let elapsed = Intent.spokenDuration(65, locale: en)
        XCTAssertEqual(Intent.spokenLine(title: "Dune", chapter: nil, position: 65, duration: 0, locale: en),
                       "Dune. \(elapsed) in.")
        XCTAssertEqual(Intent.spokenLine(title: "Dune", chapter: "  ", position: 65, duration: 0, locale: en),
                       "Dune. \(elapsed) in.")
        XCTAssertEqual(Intent.spokenLine(title: "Dune", chapter: "Prologue", position: 65, duration: 0, locale: en),
                       "Dune, Prologue. \(elapsed) in.")
        let left = Intent.spokenDuration(600 - 65, locale: en)
        XCTAssertEqual(Intent.spokenLine(title: "Dune", chapter: nil, position: 65, duration: 600, locale: en),
                       "Dune. \(elapsed) in, \(left) left.")
        // At the very end there is nothing left to say.
        XCTAssertFalse(Intent.spokenLine(title: "Dune", chapter: nil, position: 600, duration: 600, locale: en)
            .contains("left"))
    }

    func testSkipSecondsEmptyMeansTheConfiguredInterval() {
        XCTAssertEqual(SkipIntentSeconds.choice(nil), .configuredInterval)
    }

    func testSkipSecondsInRange() {
        XCTAssertEqual(SkipIntentSeconds.choice(1), .seconds(1))
        XCTAssertEqual(SkipIntentSeconds.choice(45), .seconds(45))
        XCTAssertEqual(SkipIntentSeconds.choice(3600), .seconds(3600))
    }

    func testSkipSecondsOutOfRangeIsReportedNotClamped() {
        XCTAssertEqual(SkipIntentSeconds.choice(0), .outOfRange)
        XCTAssertEqual(SkipIntentSeconds.choice(-30), .outOfRange)
        XCTAssertEqual(SkipIntentSeconds.choice(3601), .outOfRange)
    }
}

/// Batch 505 (scan 2026-12-11 W1): CarPlay Library rows that need the server are disabled
/// offline or after a failed fetch, and the tab is rebuilt when that changes.
@MainActor
final class Batch505CarPlayLibraryRowTests: XCTestCase {
    private typealias Coordinator = CarPlayCoordinator

    func testServerRowsNeedAConnection() {
        XCTAssertEqual(Coordinator.libraryRowBlock(needsKeyboard: false, keyboardAvailable: true,
                                                   needsServer: true, serverAvailable: false), .needsConnection)
        XCTAssertEqual(Coordinator.libraryRowBlock(needsKeyboard: false, keyboardAvailable: true,
                                                   needsServer: true, serverAvailable: true), .none)
    }

    func testOfflineRowsStayLive() {
        // Downloaded and Bookmarks.
        XCTAssertEqual(Coordinator.libraryRowBlock(needsKeyboard: false, keyboardAvailable: false,
                                                   needsServer: false, serverAvailable: false), .none)
    }

    func testSearchKeepsItsKeyboardRuleAndConnectionWins() {
        XCTAssertEqual(Coordinator.libraryRowBlock(needsKeyboard: true, keyboardAvailable: false,
                                                   needsServer: true, serverAvailable: true), .keyboardLimited)
        XCTAssertEqual(Coordinator.libraryRowBlock(needsKeyboard: true, keyboardAvailable: false,
                                                   needsServer: true, serverAvailable: false), .needsConnection)
        XCTAssertEqual(Coordinator.libraryRowBlock(needsKeyboard: true, keyboardAvailable: true,
                                                   needsServer: true, serverAvailable: true), .none)
    }

    func testRebuildWhenTheConnectionChangedOrTheFetchFailed() {
        XCTAssertTrue(Coordinator.libraryNeedsRebuild(builtOnline: false, isOnlineNow: true, loadFailed: false))
        XCTAssertTrue(Coordinator.libraryNeedsRebuild(builtOnline: true, isOnlineNow: false, loadFailed: false))
        XCTAssertTrue(Coordinator.libraryNeedsRebuild(builtOnline: true, isOnlineNow: true, loadFailed: true))
        XCTAssertFalse(Coordinator.libraryNeedsRebuild(builtOnline: true, isOnlineNow: true, loadFailed: false))
        XCTAssertFalse(Coordinator.libraryNeedsRebuild(builtOnline: false, isOnlineNow: false, loadFailed: false))
        XCTAssertFalse(Coordinator.libraryNeedsRebuild(builtOnline: nil, isOnlineNow: true, loadFailed: true))
    }
}
