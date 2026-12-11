import XCTest
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11 S1, S2, S7, S9): pins the Settings wording and order fixes.
///
/// S1: "Remember password" is the setting's one name, and "stay signed in" still finds it.
/// S2: Account & Security runs Current Account, Servers, Security, Advanced, then the
/// connections export; the search entries still land on their rows.
/// S9: the single-purpose pages don't repeat their title as a section header.
///
/// The order and header checks read Swift source (via `#filePath`), like
/// `QuickWinsSettingsTests`, and skip rather than fail when the source can't be read.
final class Batch505SettingsWordingTests: XCTestCase {

    private var appSourceFolder: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ShelfHead", isDirectory: true)
    }

    private func source(_ relativePath: String) throws -> String {
        let url = appSourceFolder.appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw XCTSkip("\(relativePath) not readable at \(url.path)")
        }
        return text
    }

    private func entries() -> [SettingsSearchEntry] {
        var state = SettingsSearchEntry.LiveState()
        state.savedServerCount = 2
        return SettingsSearchIndex.entries(includesClassicLockScreen: true, state: state)
    }

    // MARK: - S1

    func testOldNameStillFindsRememberPassword() {
        let hits = SettingsSearchIndex.results(for: "stay signed in", in: entries())
        XCTAssertEqual(hits.map(\.row), [SettingsRow.staySignedIn])
        XCTAssertEqual(hits.first?.page, .account)
    }

    func testRememberPasswordFindsTheToggle() {
        let hits = SettingsSearchIndex.results(for: "remember password", in: entries())
        XCTAssertTrue(hits.contains { $0.row == SettingsRow.staySignedIn && $0.page == .account })
    }

    func testFeedbackReportUsesTheOneName() {
        let labels = FeedbackDiagnostics.settingKeys.map(\.0)
        XCTAssertTrue(FeedbackDiagnostics.settingKeys.contains { $0.0 == "Remember password" && $0.1 == SettingsKeys.storePassword })
        XCTAssertFalse(labels.contains { $0.localizedCaseInsensitiveContains("stay signed in") })
    }

    // MARK: - S2

    func testAdvancedFindsTokenAndHeaders() {
        let rows = Set(SettingsSearchIndex.results(for: "advanced", in: entries()).compactMap(\.row))
        XCTAssertTrue(rows.contains(SettingsRow.customHeaders))
        XCTAssertTrue(rows.contains(SettingsRow.streamToken))
    }

    func testConnectionsEntryStillLandsOnItsRow() {
        let hits = SettingsSearchIndex.results(for: "connections", in: entries())
        XCTAssertTrue(hits.contains { $0.row == SettingsRow.importExport && $0.page == .account })
    }

    func testAccountSecuritySectionOrder() throws {
        let text = try source("Views/Settings/AccountSecuritySettingsView.swift")
        let markers = [
            "RetroSectionHeader(title: \"Current Account\")",
            "RetroSectionHeader(title: \"Servers\")",
            ".settingsRowAnchor(SettingsRow.appLock)",
            ".settingsRowAnchor(SettingsRow.staySignedIn)",
            "RetroSectionHeader(title: \"Security\")",
            ".settingsRowAnchor(SettingsRow.streamToken)",
            ".settingsRowAnchor(SettingsRow.customHeaders)",
            "RetroSectionHeader(title: \"Advanced\")",
            ".settingsRowAnchor(SettingsRow.importExport)",
            "RetroSectionHeader(title: \"Export & Import Connections\")",
            ".settingsRowAnchor(SettingsRow.signOut)",
        ]
        var cursor = text.startIndex
        for marker in markers {
            guard let range = text.range(of: marker, range: cursor..<text.endIndex) else {
                return XCTFail("\(marker) is missing or out of order in Account & Security.")
            }
            cursor = range.upperBound
        }
        XCTAssertFalse(text.contains("RetroSectionHeader(title: \"Reverse Proxy Headers\")"),
                       "The headers go by one name, Custom HTTP Headers.")
        XCTAssertFalse(text.contains("settingRow(\"key.fill\", \"Stay signed in (save password)\")"))
    }

    // MARK: - S9

    func testSinglePurposePagesDontRepeatTheirTitleAsAHeader() throws {
        let pages: [(file: String, title: String)] = [
            // Batch 511: Release Radar is now the second section of Services, so its header is
            // needed and the file left this list.
            ("Views/Settings/SleepTimerSettingsSection.swift", "Sleep Timer"),
            ("Views/Settings/HouseholdSettingsView.swift", "Household"),
            ("Views/Settings/TranscriptsSettingsView.swift", "Transcripts"),
        ]
        for page in pages {
            let text = try source(page.file)
            XCTAssertFalse(text.contains("RetroSectionHeader(title: \"\(page.title)\")"),
                           "\(page.file) repeats its page title as a section header.")
        }
    }
}
