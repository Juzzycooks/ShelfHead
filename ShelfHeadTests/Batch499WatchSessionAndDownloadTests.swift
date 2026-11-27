import XCTest
@testable import ShelfHead

/// Batch 499 (REVIEW 2026-11-11 F28b, F30): the iPhone half of "Download to Apple Watch" and
/// the dedicated Watch session for SSO accounts.
final class Batch499WatchSessionAndDownloadTests: XCTestCase {

    // MARK: F30 stash

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testFreshStashForTheCurrentAccountIsUsable() {
        XCTAssertTrue(WatchOwnSignInStash.isUsable(refreshToken: "r", stashAccountId: "a", currentAccountId: "a",
                                                   createdAt: t0, now: t0.addingTimeInterval(60)))
    }

    func testStashWithoutARefreshTokenIsNotUsable() {
        XCTAssertFalse(WatchOwnSignInStash.isUsable(refreshToken: "", stashAccountId: "a", currentAccountId: "a",
                                                    createdAt: t0, now: t0))
    }

    func testStashForAnotherAccountIsNotUsable() {
        XCTAssertFalse(WatchOwnSignInStash.isUsable(refreshToken: "r", stashAccountId: "a", currentAccountId: "b",
                                                    createdAt: t0, now: t0))
    }

    func testStashExpires() {
        XCTAssertFalse(WatchOwnSignInStash.isUsable(refreshToken: "r", stashAccountId: "a", currentAccountId: "a",
                                                    createdAt: t0, now: t0.addingTimeInterval(WatchOwnSignInStash.timeToLive + 1)))
        XCTAssertTrue(WatchOwnSignInStash.isUsable(refreshToken: "r", stashAccountId: "a", currentAccountId: "a",
                                                   createdAt: t0, now: t0.addingTimeInterval(WatchOwnSignInStash.timeToLive)))
    }

    func testOwnSignInIsOfferedOnlyToSSOAccountsWithoutAnOwnSession() {
        XCTAssertTrue(WatchSetupModel.offersOwnSignIn(usesSingleSignOn: true, status: .thisAccount(isBorrowed: true)))
        XCTAssertTrue(WatchSetupModel.offersOwnSignIn(usesSingleSignOn: true, status: .notSetUp))
        XCTAssertTrue(WatchSetupModel.offersOwnSignIn(usesSingleSignOn: true, status: .expired))
        XCTAssertFalse(WatchSetupModel.offersOwnSignIn(usesSingleSignOn: true, status: .thisAccount(isBorrowed: false)))
        XCTAssertFalse(WatchSetupModel.offersOwnSignIn(usesSingleSignOn: true, status: .ownSignInSameServer))
        XCTAssertFalse(WatchSetupModel.offersOwnSignIn(usesSingleSignOn: false, status: .notSetUp))
    }

    // MARK: F28b

    func testDownloadToWatchNeedsAnInstalledWatchApp() {
        XCTAssertTrue(WatchSessionManager.canSendDownloadToWatch(isSupported: true, isActivated: true, isWatchAppInstalled: true))
        XCTAssertFalse(WatchSessionManager.canSendDownloadToWatch(isSupported: true, isActivated: true, isWatchAppInstalled: false))
        XCTAssertFalse(WatchSessionManager.canSendDownloadToWatch(isSupported: true, isActivated: false, isWatchAppInstalled: true))
        XCTAssertFalse(WatchSessionManager.canSendDownloadToWatch(isSupported: false, isActivated: true, isWatchAppInstalled: true))
    }

    func testDownloadRequestExpiresAfterAWeek() {
        let r = WatchDownloadRequest(itemId: "li_1", title: "T", author: "A", requestedAt: 1_000)
        XCTAssertTrue(WatchDownloadRequest.isStillWanted(r, now: 1_000 + WatchDownloadRequest.maxAge))
        XCTAssertFalse(WatchDownloadRequest.isStillWanted(r, now: 1_000 + WatchDownloadRequest.maxAge + 1))
        XCTAssertFalse(WatchDownloadRequest.isStillWanted(WatchDownloadRequest(itemId: "", title: "", author: "", requestedAt: 1_000), now: 1_000))
    }

    func testDownloadRequestRoundTripsThroughJSON() throws {
        let r = WatchDownloadRequest(itemId: "li_1", title: "T", author: "A", requestedAt: 5)
        XCTAssertEqual(try JSONDecoder().decode(WatchDownloadRequest.self, from: JSONEncoder().encode(r)), r)
    }
}
