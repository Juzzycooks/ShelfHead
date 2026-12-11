import XCTest
@testable import ShelfHead

/// Batch 509: SSO accounts around sign-out and an ended session.
///
/// - Sign Out moves on to the next saved server only when it can sign in with nobody at the
///   keys. A saved server that isn't the live one keeps no tokens, so for an SSO server
///   that is never the case; the candidate is still the most recently used one, and an
///   older password server is not tried in its place.
/// - A session the server ended at launch reopens the sign-in form leading with SSO when it
///   was an SSO account (`ServerConnectionRules.leadsWithSingleSignOn`).
@MainActor
final class SSOSessionRoutingTests: XCTestCase {

    private let sso = ServerAccount(id: "S", serverURL: "https://sso.example.com", username: "demo",
                                    usesSingleSignOn: true)
    private let legacySSO = ServerAccount(id: "L", serverURL: "https://legacy.example.com", username: "demo")
    private let password = ServerAccount(id: "P", serverURL: "https://pw.example.com", username: "demo")
    private let current = ServerAccount(id: "C", serverURL: "https://current.example.com", username: "demo")

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    /// Where Sign Out goes, with the stored passwords given per account id.
    private func switchTarget(accounts: [ServerAccount], lastUsed: [String: Date],
                              storedPasswords: [String: String]) -> ServerAccount? {
        guard let next = AuthViewModel.nextAccountAfterSignOut(signingOutId: current.id, accounts: accounts,
                                                               lastUsed: lastUsed) else { return nil }
        let method = AuthViewModel.reauthenticationMethod(for: next, storedPassword: storedPasswords[next.id])
        return AuthViewModel.switchesAutomaticallyAfterSignOut(method) ? next : nil
    }

    // MARK: - Sign Out

    func testSignOutStillSwitchesToAPasswordServer() {
        let target = switchTarget(accounts: [current, password], lastUsed: [:], storedPasswords: ["P": "pw"])
        XCTAssertEqual(target?.id, "P")
    }

    func testSignOutFromOneSSOServerToAnotherLandsOnTheSignInList() {
        // Two saved servers, both SSO: the other one has no stored session to use.
        XCTAssertNil(switchTarget(accounts: [current, sso], lastUsed: [:], storedPasswords: [:]))
        // An SSO account saved before `usesSingleSignOn` existed has an empty password entry.
        XCTAssertNil(switchTarget(accounts: [current, legacySSO], lastUsed: [:], storedPasswords: ["L": ""]))
    }

    func testAnSSOCandidateIsNotSkippedForAnOlderPasswordServer() {
        // The SSO server was used last, so it is the candidate; it can't sign in silently, so
        // Sign Out lands on the list rather than signing in somewhere less recent.
        let target = switchTarget(accounts: [current, password, sso],
                                  lastUsed: ["P": date(100), "S": date(200)],
                                  storedPasswords: ["P": "pw"])
        XCTAssertNil(target)
        // With the password server used last, it is the one signed in to.
        let other = switchTarget(accounts: [current, password, sso],
                                 lastUsed: ["P": date(300), "S": date(200)],
                                 storedPasswords: ["P": "pw"])
        XCTAssertEqual(other?.id, "P")
    }

    // MARK: - Ended session prefill

    func testPrefillDefaultsToPasswordAndTellsTheTwoApart() {
        let plain = AuthViewModel.SessionEndedPrefill(serverURL: "https://abs.example.com", username: "demo",
                                                      customHeaders: [:])
        XCTAssertFalse(plain.usesSingleSignOn)
        let ssoPrefill = AuthViewModel.SessionEndedPrefill(serverURL: "https://abs.example.com", username: "demo",
                                                           customHeaders: [:], usesSingleSignOn: true)
        // `LoginView` keys the form on the prefill, so the two must not compare equal.
        XCTAssertNotEqual(plain, ssoPrefill)
    }

    func testFormLeadsWithSSOOnlyForAnEndedSSOSessionOnItsOwnServer() {
        XCTAssertTrue(ServerConnectionRules.leadsWithSingleSignOn(
            endedSessionUsesSSO: true, endedSessionServerURL: "https://abs.example.com",
            formServerURL: "https://abs.example.com"))
        // Stray whitespace from editing doesn't count as a different server.
        XCTAssertTrue(ServerConnectionRules.leadsWithSingleSignOn(
            endedSessionUsesSSO: true, endedSessionServerURL: "https://abs.example.com",
            formServerURL: " https://abs.example.com\n"))
        // A password session, no ended session, or a different server: the keyboard comes up as before.
        XCTAssertFalse(ServerConnectionRules.leadsWithSingleSignOn(
            endedSessionUsesSSO: false, endedSessionServerURL: "https://abs.example.com",
            formServerURL: "https://abs.example.com"))
        XCTAssertFalse(ServerConnectionRules.leadsWithSingleSignOn(
            endedSessionUsesSSO: true, endedSessionServerURL: nil, formServerURL: "https://abs.example.com"))
        XCTAssertFalse(ServerConnectionRules.leadsWithSingleSignOn(
            endedSessionUsesSSO: true, endedSessionServerURL: "https://abs.example.com",
            formServerURL: "https://other.example.com"))
    }
}
