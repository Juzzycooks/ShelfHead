import XCTest
import UserNotifications
@testable import ShelfHead

// =============================================================================
// ShelfHead • Batch507NotificationPresentationTests
// =============================================================================
//
// Batch 507: with ShelfHead open, the passive download-complete notification goes
// to Notification Centre only (no banner, no sound), like the daily reminder; the
// Downloads screen already shows the finished book. Other kinds are unchanged.
final class Batch507NotificationPresentationTests: XCTestCase {

    private func options(_ category: NotificationRoute.Category) -> UNNotificationPresentationOptions {
        NotificationRoute.foregroundPresentation(categoryIdentifier: category.rawValue)
    }

    func testDownloadCompleteIsListOnlyInTheForeground() {
        XCTAssertEqual(options(.downloadComplete), [.list])
        XCTAssertFalse(options(.downloadComplete).contains(.banner))
        XCTAssertFalse(options(.downloadComplete).contains(.sound))
    }

    func testDailyReminderStaysListOnly() {
        XCTAssertEqual(options(.dailyReminder), [.list])
    }

    func testOtherKindsKeepBannerListAndSound() {
        XCTAssertEqual(options(.releaseReminder), [.banner, .list, .sound])
        XCTAssertEqual(options(.householdRecommendation), [.banner, .list, .sound])
    }

    func testUnknownCategoryKeepsTheBanner() {
        XCTAssertEqual(NotificationRoute.foregroundPresentation(categoryIdentifier: "someone.else"),
                       [.banner, .list, .sound])
    }
}
