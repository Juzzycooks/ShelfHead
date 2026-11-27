import XCTest
@testable import ShelfHead_Watch

/// Batch 499 (REVIEW 2026-11-11 F6): the Watch's offline listening sessions (a local download has no
/// server session, so its listening time used to reach no stats).
final class Batch499OfflineSessionsWatchTests: XCTestCase {

    private func record(_ s: [WatchOfflineListeningSession], item: String = "li_1", ct: Double, listened: Double,
                        nowMs: Double, id: String = "new") -> [WatchOfflineListeningSession] {
        WatchOfflineListeningPlan.recording(into: s, itemId: item, currentTime: ct, duration: 3600,
                                            listened: listened, nowMs: nowMs, newId: { id })
    }

    func testMergeWithinGapAndSplitAfterIt() {
        var s = record([], ct: 100, listened: 30, nowMs: 1_000_000, id: "a")
        s = record(s, ct: 130, listened: 30, nowMs: 1_030_000, id: "b")
        XCTAssertEqual(s.map(\.id), ["a"])
        XCTAssertEqual(s[0].timeListening, 60)
        s = record(s, ct: 500, listened: 10, nowMs: 1_030_000 + 31 * 60_000, id: "c")
        XCTAssertEqual(s.map(\.id), ["a", "c"])
    }

    func testNothingListenedIsNotRecorded() {
        XCTAssertTrue(record([], ct: 10, listened: 0, nowMs: 1).isEmpty)
    }

    func testHeldBookSkippedAndSettleRules() {
        var s = record([], item: "a", ct: 1, listened: 5, nowMs: 1000, id: "1")
        s = record(s, item: "b", ct: 1, listened: 5, nowMs: 2000, id: "2")
        XCTAssertEqual(WatchOfflineListeningPlan.uploadable(s, heldItemId: "a").map(\.id), ["2"])
        let results = [WatchLocalSessionResult(id: "1", success: true, error: nil),
                       WatchLocalSessionResult(id: "2", success: false, error: "Library not found")]
        XCTAssertTrue(WatchOfflineListeningPlan.remaining(after: s, sentIds: ["1", "2"], results: results).isEmpty)
        XCTAssertEqual(WatchOfflineListeningPlan.remaining(after: s, sentIds: ["1", "2"], results: nil).count, 2)
    }

    func testRequestBody() throws {
        let s = record([], ct: 100, listened: 30, nowMs: 1_700_000_000_000, id: "abc")
        let req = WatchLocalSessionsRequest.make(from: s, clientVersion: "7.9", timeZone: TimeZone(identifier: "UTC")!)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as! [String: Any]
        let item = (json["sessions"] as! [[String: Any]])[0]
        XCTAssertEqual(item["playMethod"] as? Int, 3)
        XCTAssertEqual(item["date"] as? String, "2023-11-14")
        XCTAssertEqual(item["dayOfWeek"] as? String, "Tuesday")
    }
}
