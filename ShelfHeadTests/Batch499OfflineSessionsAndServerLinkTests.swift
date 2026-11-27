import XCTest
@testable import ShelfHead

/// Batch 499 (REVIEW 2026-11-11 F6 and F26): offline listening sessions and `shelfhead://addserver`.
final class Batch499OfflineSessionsAndServerLinkTests: XCTestCase {

    // MARK: F6 recording and merging

    private func record(_ s: [OfflineListeningSession], item: String = "li_1", scope: String = "A",
                        ct: Double, listened: Double, nowMs: Double, id: String = "id-new") -> [OfflineListeningSession] {
        OfflineListeningPlan.recording(into: s, scope: scope, itemId: item, currentTime: ct, duration: 3600,
                                       listened: listened, nowMs: nowMs, newId: { id })
    }

    func testFirstSampleStartsASession() {
        let s = record([], ct: 100, listened: 30, nowMs: 1_000_000, id: "a")
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].id, "a")
        XCTAssertEqual(s[0].timeListening, 30)
        XCTAssertEqual(s[0].startTime, 70)
        XCTAssertEqual(s[0].currentTime, 100)
        XCTAssertEqual(s[0].startedAt, 1_000_000 - 30_000)
    }

    func testDownloadedEpisodeIsNotRecorded() {
        // Review: an offline podcast episode plays under "<show>~ep~<episode>", which isn't a library item.
        XCTAssertTrue(record([], item: EpisodeDownloadKey.key(itemId: "li_pod", episodeId: "ep_1"),
                             ct: 100, listened: 30, nowMs: 1_000_000).isEmpty)
    }

    func testSampleWithinGapMergesAndKeepsId() {
        var s = record([], ct: 100, listened: 30, nowMs: 1_000_000, id: "a")
        s = record(s, ct: 130, listened: 30, nowMs: 1_030_000, id: "b")
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].id, "a")
        XCTAssertEqual(s[0].timeListening, 60)
        XCTAssertEqual(s[0].currentTime, 130)
        XCTAssertEqual(s[0].updatedAt, 1_030_000)
    }

    func testLongPauseOtherBookOrOtherAccountStartNewSessions() {
        let base = record([], ct: 100, listened: 30, nowMs: 1_000_000, id: "a")
        let later = record(base, ct: 200, listened: 30, nowMs: 1_000_000 + 31 * 60_000, id: "b")
        XCTAssertEqual(later.map(\.id), ["a", "b"])
        XCTAssertEqual(record(base, item: "li_2", ct: 5, listened: 5, nowMs: 1_010_000, id: "c").count, 2)
        XCTAssertEqual(record(base, scope: "B", ct: 5, listened: 5, nowMs: 1_010_000, id: "d").count, 2)
    }

    func testNothingListenedIsNotRecorded() {
        XCTAssertTrue(record([], ct: 100, listened: 0, nowMs: 1).isEmpty)
        XCTAssertTrue(record([], ct: 100, listened: -3, nowMs: 1).isEmpty)
        XCTAssertTrue(record([], ct: .nan, listened: 5, nowMs: 1).isEmpty)
    }

    func testOneSampleIsCapped() {
        XCTAssertEqual(record([], ct: 9000, listened: 99_999, nowMs: 10_000_000)[0].timeListening, 3600)
    }

    func testStoreIsCappedOldestFirst() {
        var s: [OfflineListeningSession] = []
        for i in 0..<(OfflineListeningPlan.maxStored + 5) {
            s = record(s, item: "li_\(i)", ct: 10, listened: 5, nowMs: Double(1000 + i), id: "id\(i)")
        }
        XCTAssertEqual(s.count, OfflineListeningPlan.maxStored)
        XCTAssertFalse(s.contains { $0.id == "id0" })
        XCTAssertTrue(s.contains { $0.id == "id\(OfflineListeningPlan.maxStored + 4)" })
    }

    // MARK: F6 upload decisions

    func testUploadableIsScopedAndSkipsHeldBooks() {
        var s = record([], item: "li_1", scope: "A", ct: 10, listened: 5, nowMs: 2000, id: "1")
        s = record(s, item: "li_2", scope: "A", ct: 10, listened: 5, nowMs: 1000, id: "2")
        s = record(s, item: "li_3", scope: "B", ct: 10, listened: 5, nowMs: 3000, id: "3")
        let todo = OfflineListeningPlan.uploadable(s, activeScope: "A", heldItemIds: ["li_2"])
        XCTAssertEqual(todo.map(\.id), ["1"])
        XCTAssertEqual(OfflineListeningPlan.uploadable(s, activeScope: "A", heldItemIds: []).map(\.id), ["2", "1"])
    }

    func testRemainingDropsSuccessAndPermanentFailuresOnly() {
        var s = record([], item: "a", ct: 1, listened: 5, nowMs: 1000, id: "ok")
        s = record(s, item: "b", ct: 1, listened: 5, nowMs: 1000, id: "gone")
        s = record(s, item: "c", ct: 1, listened: 5, nowMs: 1000, id: "retry")
        s = record(s, item: "d", ct: 1, listened: 5, nowMs: 1000, id: "absent")
        let results = [
            LocalSessionResult(id: "ok", success: true, error: nil),
            LocalSessionResult(id: "gone", success: false, error: "Media item not found"),
            LocalSessionResult(id: "retry", success: false, error: "boom"),
        ]
        let sent = Set(["ok", "gone", "retry", "absent"])
        XCTAssertEqual(OfflineListeningPlan.remaining(after: s, sentIds: sent, results: results).map(\.id), ["retry", "absent"])
        XCTAssertEqual(OfflineListeningPlan.remaining(after: s, sentIds: sent, results: nil).count, 4)
    }

    func testRequestBodyShapeAndLocalDay() throws {
        let s = record([], ct: 100, listened: 30, nowMs: 1_700_000_000_000, id: "abc")
        let tz = TimeZone(identifier: "Pacific/Auckland")!
        let req = LocalSessionsRequest.make(from: s, clientVersion: "7.9", model: "iPhone", timeZone: tz)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as! [String: Any]
        let item = (json["sessions"] as! [[String: Any]])[0]
        XCTAssertEqual(item["id"] as? String, "abc")
        XCTAssertEqual(item["libraryItemId"] as? String, "li_1")
        XCTAssertEqual(item["playMethod"] as? Int, 3)
        XCTAssertEqual(item["timeListening"] as? Double, 30)
        XCTAssertEqual(item["date"] as? String, "2023-11-15")   // 22:13 UTC on the 14th is the 15th in Auckland
        XCTAssertEqual(item["dayOfWeek"] as? String, "Wednesday")
        XCTAssertEqual((json["deviceInfo"] as! [String: Any])["clientName"] as? String, "ShelfHead")
    }

    // MARK: F6 store

    func testStoreSettleKeepsTimeAddedDuringUpload() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("b499-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = OfflineListeningStore(fileURL: file)
        await store.record(scope: "A", itemId: "li_1", currentTime: 10, duration: 100, listened: 5)
        let sent = await store.all()
        await store.record(scope: "A", itemId: "li_1", currentTime: 20, duration: 100, listened: 7)
        await store.settle(sent: sent, results: [LocalSessionResult(id: sent[0].id, success: true, error: nil)])
        let left = await store.all()
        XCTAssertEqual(left.count, 1)
        XCTAssertEqual(left[0].timeListening, 12)
        // A reopened store reads the same file.
        let again = OfflineListeningStore(fileURL: file)
        let reread = await again.all()
        XCTAssertEqual(reread.count, 1)
    }

    // MARK: F26 server link

    func testBuildAndParseRoundTrip() throws {
        let url = try XCTUnwrap(ServerShareLink.url(serverURL: "https://abs.example.com/", username: "sam"))
        XCTAssertEqual(url.scheme, "shelfhead")
        XCTAssertEqual(url.host, "addserver")
        let c = try XCTUnwrap(ServerShareLink.connection(from: url))
        XCTAssertEqual(c.serverURL, "https://abs.example.com")
        XCTAssertEqual(c.username, "sam")
    }

    func testUsernameOptionalAndPortAndPathKept() throws {
        let url = try XCTUnwrap(ServerShareLink.url(serverURL: "http://192.168.1.5:13378/abs", username: "sam", includeUsername: false))
        let c = try XCTUnwrap(ServerShareLink.connection(from: url))
        XCTAssertEqual(c.serverURL, "http://192.168.1.5:13378/abs")
        XCTAssertEqual(c.username, "")
    }

    func testStrictAddressValidation() {
        for bad in ["", "   ", "ftp://x.com", "javascript:alert(1)", "file:///etc/passwd", "abs.example.com",
                    "https://user:pw@abs.example.com", "https://user@abs.example.com",
                    "https://abs.example.com?token=abc", "https://abs.example.com/#x",
                    "https://", "https://abs example.com", "https://abs.example.com\n",
                    "https://" + String(repeating: "a", count: 600) + ".com"] {
            if bad == "https://abs.example.com\n" {
                // Trimmed whitespace is fine; an embedded one is not.
                XCTAssertEqual(ServerShareLink.validatedServerURL(bad), "https://abs.example.com")
            } else {
                XCTAssertNil(ServerShareLink.validatedServerURL(bad), bad)
            }
        }
        XCTAssertEqual(ServerShareLink.validatedServerURL("HTTPS://Abs.Example.com///"), "HTTPS://Abs.Example.com")
        XCTAssertNil(ServerShareLink.url(serverURL: "https://u:p@x.com", username: "sam"))
    }

    func testParseRejectsOtherHostsAndBadAddresses() {
        XCTAssertNil(ServerShareLink.connection(from: URL(string: "shelfhead://library?url=https://x.com")!))
        XCTAssertNil(ServerShareLink.connection(from: URL(string: "shelfhead://addserver")!))
        XCTAssertNil(ServerShareLink.connection(from: URL(string: "shelfhead://addserver?url=ftp://x.com")!))
        XCTAssertNil(ServerShareLink.connection(from: URL(string: "https://addserver?url=https://x.com")!))
        XCTAssertTrue(ServerShareLink.isAddServerLink(URL(string: "shelfhead://addserver?url=bad")!))
        XCTAssertFalse(ServerShareLink.isAddServerLink(URL(string: "shelfhead://search")!))
    }

    func testBadUsernameIsDroppedButAddressStillOpens() throws {
        let long = String(repeating: "u", count: 200)
        let url = try XCTUnwrap(URL(string: "shelfhead://addserver?url=https://x.com&user=\(long)"))
        let c = try XCTUnwrap(ServerShareLink.connection(from: url))
        XCTAssertEqual(c.username, "")
        let ctl = try XCTUnwrap(URL(string: "shelfhead://addserver?url=https://x.com&user=a%0Ab"))
        XCTAssertEqual(ServerShareLink.connection(from: ctl)?.username, "")
    }
}
