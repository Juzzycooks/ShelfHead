import XCTest
@testable import ShelfHead

/// Batch 507: Transcripts and Transcribe While Charging default to off for new installs, and an
/// existing install that ran on the old `true` default keeps them on.
@MainActor
final class TranscriptDefaultsMigrationTests: XCTestCase {

    // MARK: Shipping defaults

    private func registeredDefault(_ key: String) -> Any? {
        SettingsStore.registerDefaults()
        return UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)[key]
    }

    func testTranscriptsAreOffByDefault() {
        XCTAssertEqual(registeredDefault(SettingsKeys.transcriptsEnabled) as? Bool, false)
    }

    func testTranscribeWhileChargingIsOffByDefault() {
        XCTAssertEqual(registeredDefault(SettingsKeys.transcribeWhileCharging) as? Bool, false)
    }

    // MARK: What counts as an existing install

    func testAnyEarlierMigrationMarkerMeansExistingInstall() {
        XCTAssertTrue(SettingsStore.isExistingInstallForTranscriptDefaults(
            hasSettingsSchemaVersion: true, hasLegacyHomeDefaultsFlag: false, hasHomeShelfSeedVersion: false))
        XCTAssertTrue(SettingsStore.isExistingInstallForTranscriptDefaults(
            hasSettingsSchemaVersion: false, hasLegacyHomeDefaultsFlag: true, hasHomeShelfSeedVersion: false))
        XCTAssertTrue(SettingsStore.isExistingInstallForTranscriptDefaults(
            hasSettingsSchemaVersion: false, hasLegacyHomeDefaultsFlag: false, hasHomeShelfSeedVersion: true))
    }

    func testNoMarkerMeansFreshInstall() {
        XCTAssertFalse(SettingsStore.isExistingInstallForTranscriptDefaults(
            hasSettingsSchemaVersion: false, hasLegacyHomeDefaultsFlag: false, hasHomeShelfSeedVersion: false))
    }

    // MARK: What gets written

    func testFreshInstallWritesNothing() {
        XCTAssertEqual(SettingsStore.transcriptDefaultsToPin(
            isExistingInstall: false, storedTranscriptsEnabled: nil, storedTranscribeWhileCharging: nil), [:])
    }

    func testExistingInstallOnTheOldDefaultKeepsBothOn() {
        XCTAssertEqual(SettingsStore.transcriptDefaultsToPin(
            isExistingInstall: true, storedTranscriptsEnabled: nil, storedTranscribeWhileCharging: nil),
            [SettingsKeys.transcriptsEnabled: true, SettingsKeys.transcribeWhileCharging: true])
    }

    func testExplicitChoicesAreNeverOverwritten() {
        XCTAssertEqual(SettingsStore.transcriptDefaultsToPin(
            isExistingInstall: true, storedTranscriptsEnabled: false, storedTranscribeWhileCharging: false), [:])
        XCTAssertEqual(SettingsStore.transcriptDefaultsToPin(
            isExistingInstall: true, storedTranscriptsEnabled: true, storedTranscribeWhileCharging: true), [:])
    }

    func testOnlyTheUnsetKeyIsPinned() {
        XCTAssertEqual(SettingsStore.transcriptDefaultsToPin(
            isExistingInstall: true, storedTranscriptsEnabled: false, storedTranscribeWhileCharging: nil),
            [SettingsKeys.transcribeWhileCharging: true])
        XCTAssertEqual(SettingsStore.transcriptDefaultsToPin(
            isExistingInstall: true, storedTranscriptsEnabled: nil, storedTranscribeWhileCharging: false),
            [SettingsKeys.transcriptsEnabled: true])
    }

    /// The step runs once per install: by the time any test runs, the host app's launch has
    /// already run it, so a second call is a no-op.
    func testMigrationRunsOnlyOnce() {
        SettingsStore.registerDefaults()
        XCTAssertEqual(UserDefaults.standard.integer(forKey: SettingsKeys.transcriptDefaultsVersion),
                       SettingsStore.currentTranscriptDefaultsVersion)
        XCTAssertFalse(SettingsStore.runTranscriptDefaultsMigrationIfNeeded())
    }
}
