import XCTest
@testable import ShelfHead

/// Batch 499 (REVIEW 2026-11-11 F21 + F4c): the storage cap's choice of what to remove, the
/// "Keep Downloaded" pin's effect on auto-delete finished, and the composite key a downloaded
/// podcast episode is tracked under.
final class Batch499DownloadsCapEpisodesTests: XCTestCase {

    private func c(_ id: String, _ gb: Double, finished: Bool = true, at: Double? = nil,
                   pinned: Bool = false, playing: Bool = false) -> StorageCapPlan.Candidate {
        .init(id: id, bytes: Int64(gb * 1_000_000_000), isFinished: finished, finishedAt: at, isPinned: pinned, isPlaying: playing)
    }

    // MARK: StorageCapPlan

    func testCapIsOffForZeroOrNegative() {
        XCTAssertNil(StorageCapPlan.capBytes(gigabytes: 0))
        XCTAssertNil(StorageCapPlan.capBytes(gigabytes: -3))
        XCTAssertEqual(StorageCapPlan.capBytes(gigabytes: 10), 10_000_000_000)
    }

    func testNothingRemovedWhenUnderTheCapOrCapOff() {
        let list = [c("a", 2, at: 1), c("b", 3, at: 2)]
        XCTAssertEqual(StorageCapPlan.plan(candidates: list, capBytes: 10_000_000_000),
                       .init(remove: [], freedBytes: 0, stillOverBy: 0))
        XCTAssertEqual(StorageCapPlan.plan(candidates: list, capBytes: nil).remove, [])
    }

    func testRemovesOldestFinishedFirstUntilUnderTheCap() {
        let list = [c("new", 4, at: 300), c("old", 4, at: 100), c("mid", 4, at: 200)]
        let outcome = StorageCapPlan.plan(candidates: list, capBytes: 9_000_000_000)   // 12 GB, cap 9
        XCTAssertEqual(outcome.remove, ["old"])
        XCTAssertEqual(outcome.freedBytes, 4_000_000_000)
        XCTAssertEqual(outcome.stillOverBy, 0)
        let tighter = StorageCapPlan.plan(candidates: list, capBytes: 5_000_000_000)
        XCTAssertEqual(tighter.remove, ["old", "mid"])
    }

    func testNeverRemovesUnfinishedPinnedPlayingOrTransferring() {
        let list = [c("unfinished", 5, finished: false, at: 1), c("pinned", 5, at: 2, pinned: true),
                    c("playing", 5, at: 3, playing: true), c("ok", 1, at: 4)]
        let outcome = StorageCapPlan.plan(candidates: list, capBytes: 2_000_000_000)
        XCTAssertEqual(outcome.remove, ["ok"])
        // 16 GB total, 1 GB freed, cap 2 GB: still 13 GB over, and the plan says so.
        XCTAssertEqual(outcome.stillOverBy, 13_000_000_000)
    }

    func testUndatedFinishedGoLastAndTiesBreakById() {
        let list = [c("undated", 3), c("dated", 3, at: 50), c("b", 3, at: 50)]
        XCTAssertEqual(StorageCapPlan.plan(candidates: list, capBytes: 3_000_000_000).remove, ["b", "dated"])
        XCTAssertEqual(StorageCapPlan.plan(candidates: list, capBytes: 0).remove, ["b", "dated", "undated"])
    }

    func testMessageNamesWhatWasRemovedAndTheShortfall() {
        let one = StorageCapPlan.message(removedTitles: ["Dune"], freedBytes: 1_000_000_000, stillOverBy: 0)
        XCTAssertTrue(one.contains("Dune"))
        let short = StorageCapPlan.message(removedTitles: ["Dune"], freedBytes: 1_000_000_000, stillOverBy: 2_000_000_000)
        XCTAssertNotEqual(one, short)
        let none = StorageCapPlan.message(removedTitles: [], freedBytes: 0, stillOverBy: 2_000_000_000)
        XCTAssertFalse(none.isEmpty)
    }

    // MARK: Keep Downloaded and auto-delete finished

    func testPinnedDownloadIsNeverAnAutoDeleteCandidate() {
        let ids = AutoDeletePlan.candidates(downloaded: ["a", "b"], serverFinished: ["a", "b"], playingId: nil,
                                            kept: [], alreadyPending: [], pinned: ["a"])
        XCTAssertEqual(ids, ["b"])
        // The default (no pins) is unchanged.
        XCTAssertEqual(AutoDeletePlan.candidates(downloaded: ["a", "b"], serverFinished: ["a", "b"], playingId: nil,
                                                 kept: [], alreadyPending: []), ["a", "b"])
    }

    func testKeptSuffixOnTheRowDetail() {
        XCTAssertEqual(DownloadRowDetail.keptText("1h 2m", isKept: false), "1h 2m")
        XCTAssertTrue(DownloadRowDetail.keptText("1h 2m", isKept: true)?.hasPrefix("1h 2m") == true)
        XCTAssertNotNil(DownloadRowDetail.keptText(nil, isKept: true))
        XCTAssertNil(DownloadRowDetail.keptText(nil, isKept: false))
    }

    // MARK: EpisodeDownloadKey

    func testEpisodeKeyRoundTrips() {
        let key = EpisodeDownloadKey.key(itemId: "li_abc", episodeId: "ep_123")
        XCTAssertEqual(key, "li_abc~ep~ep_123")
        let parsed = EpisodeDownloadKey.parse(key)
        XCTAssertEqual(parsed?.itemId, "li_abc")
        XCTAssertEqual(parsed?.episodeId, "ep_123")
        XCTAssertTrue(EpisodeDownloadKey.isEpisode(key))
    }

    func testBookIdsAndMalformedKeysAreNotEpisodes() {
        XCTAssertNil(EpisodeDownloadKey.parse("li_abc"))
        XCTAssertNil(EpisodeDownloadKey.parse("~ep~ep_1"))
        XCTAssertNil(EpisodeDownloadKey.parse("li_abc~ep~"))
        XCTAssertFalse(EpisodeDownloadKey.isEpisode("5f3c1c2e-uuid"))
    }

    func testEpisodeKeyHasNoTaskDescriptionSeparatorAndIsASinglePathComponent() {
        let key = EpisodeDownloadKey.key(itemId: "li_abc", episodeId: "ep_123")
        XCTAssertFalse(key.contains("|"))
        XCTAssertFalse(key.contains("/"))
        XCTAssertEqual(DownloadPaths.sanitizedPathComponent(key), key)
    }

    // MARK: Manifest

    func testBookManifestWithoutEpisodeFieldsStillDecodes() throws {
        let json = """
        {"id":"b1","title":"T","author":"A","duration":10,"chapters":[],"tracks":[],"currentTime":1}
        """
        let book = try JSONDecoder().decode(DownloadedBook.self, from: Data(json.utf8))
        XCTAssertFalse(book.isEpisode)
        XCTAssertNil(book.asEpisodeEntry())
    }

    func testEpisodeManifestRoundTripsAndBuildsAnOfflineSession() throws {
        let key = EpisodeDownloadKey.key(itemId: "li_abc", episodeId: "ep_1")
        let book = DownloadedBook(
            id: key, title: "Episode One", author: "The Show", narrator: nil, duration: 600, chapters: [],
            tracks: [.init(index: 0, startOffset: 0, duration: 600, filename: "e1.mp3")],
            currentTime: 42, lastUpdate: 1_000, droppedChapterCount: 0, coverUpdatedAt: nil,
            episodeId: "ep_1", podcastItemId: "li_abc", publishedAt: 5)
        let decoded = try JSONDecoder().decode(DownloadedBook.self, from: JSONEncoder().encode(book))
        XCTAssertTrue(decoded.isEpisode)
        let entry = try XCTUnwrap(decoded.asEpisodeEntry())
        XCTAssertEqual(entry.item.id, "li_abc")
        XCTAssertTrue(entry.item.isPodcast)
        XCTAssertEqual(entry.episode.id, "ep_1")
        XCTAssertEqual(entry.episode.title, "Episode One")
        let session = decoded.episodeLocalSession { _ in URL(string: "file:///tmp/e1.mp3") }
        XCTAssertEqual(session.id, "offline-\(key)")
        XCTAssertEqual(session.libraryItemId, key)
        XCTAssertEqual(session.currentTime, 42)
        XCTAssertEqual(session.audioTracks?.count, 1)
    }
}
