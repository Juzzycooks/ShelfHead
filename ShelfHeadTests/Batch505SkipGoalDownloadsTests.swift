import XCTest
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11 S3, S4, S5, S6): pins the Playback page regrouping, the shared
/// daily-goal choices, the Downloads toolbar and swipe footer, and the cover-cache row's move.
///
/// The layout checks read Swift source (via `#filePath`), like `QuickWinsSettingsTests`, and
/// skip rather than fail when the source can't be read.
@MainActor
final class Batch505SkipGoalDownloadsTests: XCTestCase {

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

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: - S4: one set of daily-goal choices

    func testDailyGoalChoicesArePresetsThenOff() {
        XCTAssertEqual(DailyListeningGoal.choices(current: 30), [15, 30, 45, 60, 90, 0])
        XCTAssertEqual(DailyListeningGoal.choices(current: 0), [15, 30, 45, 60, 90, 0])
    }

    /// A stored value that isn't a preset (an import, an older version) is offered in order,
    /// so the Settings picker never shows a blank selection.
    func testCustomDailyGoalIsOfferedInOrder() {
        XCTAssertEqual(DailyListeningGoal.choices(current: 20), [15, 20, 30, 45, 60, 90, 0])
        XCTAssertEqual(DailyListeningGoal.choices(current: 120), [15, 30, 45, 60, 90, 120, 0])
    }

    func testDailyGoalLabelsCarryTheValue() {
        XCTAssertTrue(DailyListeningGoal.valueLabel(45).contains("45"))
        XCTAssertFalse(DailyListeningGoal.valueLabel(0).contains("0"))
        XCTAssertTrue(DailyListeningGoal.buttonTitle(30).contains("30"))
        XCTAssertNotEqual(DailyListeningGoal.buttonTitle(0), DailyListeningGoal.buttonTitle(30))
    }

    func testGoalSearchLandsOnTheSettingsRow() {
        let hit = SettingsSearchIndex.results(for: "goal").first { $0.row == SettingsRow.dailyGoal }
        XCTAssertEqual(hit?.page, .playback)
        XCTAssertTrue(SettingsRow.dailyGoal.hasPrefix("playback."))
    }

    func testStatsAndSettingsShareTheGoalChoices() throws {
        let stats = try source("Views/StatsView.swift")
        let playback = try source("Views/Settings/PlaybackSettingsSection.swift")
        XCTAssertEqual(occurrences(of: "[15, 30, 45, 60, 90]", in: stats), 1,
                       "Only DailyListeningGoal.presets should list the goal minutes.")
        XCTAssertTrue(stats.contains("DailyListeningGoal.choices(current: dailyGoalMinutes)"))
        XCTAssertTrue(playback.contains("DailyListeningGoal.choices(current: dailyGoalMinutes)"))
        XCTAssertEqual(occurrences(of: ".settingsRowAnchor(SettingsRow.dailyGoal)", in: playback), 1)
        XCTAssertFalse(stats.contains("Image(systemName: \"ellipsis.circle\")"),
                       "The goals menu should be a labelled button, not a bare ellipsis.")
    }

    // MARK: - S3: Skipping section, Cellular Data, the chapter tick

    func testPlaybackAnchorsAreKeptOnce() throws {
        let text = try source("Views/Settings/PlaybackSettingsSection.swift")
        for row in ["SettingsRow.autoSkipIntroOutro", "SettingsRow.chapterSkip", "SettingsRow.cellularStreaming",
                    "SettingsRow.haptics", "SettingsRow.smartRewind", "SettingsRow.keepScreenAwake"] {
            XCTAssertEqual(occurrences(of: ".settingsRowAnchor(\(row))", in: text), 1, "\(row) should be anchored once")
        }
    }

    func testBothSkipMechanismsShareTheSkippingSection() throws {
        let text = try source("Views/Settings/PlaybackSettingsSection.swift")
        guard let autoSkip = text.range(of: ".settingsRowAnchor(SettingsRow.autoSkipIntroOutro)"),
              let trims = text.range(of: ".settingsRowAnchor(SettingsRow.chapterSkip)"),
              let header = text.range(of: "RetroSectionHeader(title: \"Skipping\")"),
              let playbackHeader = text.range(of: "RetroSectionHeader(title: \"Playback\")") else {
            return XCTFail("Skipping section not found")
        }
        // Playback's header closes the section before; both skip rows come after it and
        // before the Skipping header that closes their section.
        XCTAssertLessThan(playbackHeader.lowerBound, autoSkip.lowerBound)
        XCTAssertLessThan(autoSkip.lowerBound, trims.lowerBound)
        XCTAssertLessThan(trims.lowerBound, header.lowerBound)
    }

    /// `Haptics.impact` returns early when Haptic feedback is off, so the chapter tick is
    /// disabled with it.
    func testChapterTickFollowsTheHapticsSwitch() throws {
        let text = try source("Views/Settings/PlaybackSettingsSection.swift")
        XCTAssertTrue(text.contains(".disabled(!hapticsEnabled)"))
        let haptics = try source("Extensions/Extensions.swift")
        XCTAssertTrue(haptics.contains("guard SettingsStore.hapticsEnabled else { return }"))
    }

    // MARK: - S5: Downloads toolbar and footer

    func testSwipeHintNamesSendOnlyWhenOffered() {
        let withSend = DownloadedBooksSwipeHint.text(canSendAny: true)
        let without = DownloadedBooksSwipeHint.text(canSendAny: false)
        XCTAssertNotEqual(withSend, without)
        XCTAssertTrue(withSend.count > without.count)
    }

    func testReceiveAndSettingsAreInOneMoreMenu() throws {
        let text = try source("Views/DownloadsView.swift")
        XCTAssertTrue(text.contains("Label(\"More\", systemImage: \"ellipsis\")"))
        XCTAssertFalse(text.contains("LibraryRouteLink(.downloadsSettings(showsDownloadedBooksLink: false)"),
                       "The settings gear should be a More menu item now.")
        XCTAssertTrue(text.contains(".navigationDestination(isPresented: $showDownloadSettings)"))
    }

    // MARK: - S6: the Storage row clears the cover cache

    func testCoverCacheActionLivesInStorage() throws {
        let text = try source("Views/DownloadsView.swift")
        XCTAssertEqual(occurrences(of: ".settingsRowAnchor(SettingsRow.imageCache)", in: text), 1)
        XCTAssertFalse(text.contains("caption: \"Clear it under Preferences\""))
        guard let storage = text.range(of: "private struct DownloadStorageSection"),
              let anchor = text.range(of: ".settingsRowAnchor(SettingsRow.imageCache)") else {
            return XCTFail("Storage section or anchor not found")
        }
        XCTAssertLessThan(storage.lowerBound, anchor.lowerBound, "The cover-cache anchor should be in Storage.")
        let hit = SettingsSearchIndex.results(for: "cover cache").first { $0.row == SettingsRow.imageCache }
        XCTAssertEqual(hit?.page, .downloads)
    }
}
