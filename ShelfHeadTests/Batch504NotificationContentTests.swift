import XCTest
import UserNotifications
@testable import ShelfHead

/// Batch 504: how loud each local notification is and how it groups. A series auto-download of
/// five books used to be five chiming notifications; download-complete is now passive, silent and
/// threaded. The kinds the listener asked to be told about keep their sound. Routing fields
/// (category + userInfo) are pinned too, so `NotificationRoute.url` still gets what it reads.
@MainActor
final class Batch504NotificationContentTests: XCTestCase {
    private typealias Factory = NotificationContentFactory

    // MARK: Download complete

    func testDownloadCompleteIsPassiveAndSilent() {
        let content = Factory.downloadComplete(title: "Dune", itemId: "li_1")
        XCTAssertEqual(content.interruptionLevel, .passive)
        XCTAssertNil(content.sound)
    }

    func testDownloadCompleteSharesOneThread() {
        let a = Factory.downloadComplete(title: "Book 1", itemId: "li_1")
        let b = Factory.downloadComplete(title: "Book 2", itemId: "li_2")
        XCTAssertEqual(a.threadIdentifier, Factory.ThreadID.downloads.rawValue)
        XCTAssertEqual(a.threadIdentifier, b.threadIdentifier)
    }

    func testDownloadCompleteKeepsRouting() {
        let content = Factory.downloadComplete(title: "Dune", itemId: "li_1")
        XCTAssertEqual(content.categoryIdentifier, NotificationRoute.Category.downloadComplete.rawValue)
        XCTAssertEqual(NotificationRoute.Payload(userInfo: content.userInfo), NotificationRoute.Payload(itemId: "li_1"))
        XCTAssertFalse(content.title.isEmpty)
        XCTAssertTrue(content.body.contains("Dune"))
    }

    // MARK: The others keep their sound

    func testDailyReminderKeepsSoundAndDefaultLevel() {
        let content = Factory.dailyReminder()
        XCTAssertNotNil(content.sound)
        XCTAssertEqual(content.interruptionLevel, .active)
        XCTAssertEqual(content.threadIdentifier, Factory.ThreadID.dailyReminder.rawValue)
        XCTAssertEqual(content.categoryIdentifier, NotificationRoute.Category.dailyReminder.rawValue)
    }

    func testReleaseReminderKeepsSoundAndRouting() {
        let content = Factory.releaseReminder(title: "Book 5", seriesName: "The Expanse", sequenceLabel: "Book 5")
        XCTAssertNotNil(content.sound)
        XCTAssertEqual(content.interruptionLevel, .active)
        XCTAssertEqual(content.threadIdentifier, Factory.ThreadID.releaseReminders.rawValue)
        XCTAssertEqual(content.categoryIdentifier, NotificationRoute.Category.releaseReminder.rawValue)
        XCTAssertEqual(NotificationRoute.Payload(userInfo: content.userInfo),
                       NotificationRoute.Payload(seriesName: "The Expanse"))
    }

    func testHouseholdRecommendationKeepsSoundAndRouting() {
        let content = Factory.householdRecommendation(sender: "Sam", bookTitle: "Dune",
                                                      itemId: "li_1", serverFingerprint: "fp")
        XCTAssertNotNil(content.sound)
        XCTAssertEqual(content.interruptionLevel, .active)
        XCTAssertEqual(content.threadIdentifier, Factory.ThreadID.household.rawValue)
        XCTAssertEqual(content.categoryIdentifier, NotificationRoute.Category.householdRecommendation.rawValue)
        XCTAssertEqual(NotificationRoute.Payload(userInfo: content.userInfo),
                       NotificationRoute.Payload(itemId: "li_1", serverFingerprint: "fp"))
    }

    // MARK: Threads

    func testEachKindHasItsOwnThread() {
        let ids = Factory.ThreadID.allCases.map(\.rawValue)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(ids.contains(""))
    }
}
