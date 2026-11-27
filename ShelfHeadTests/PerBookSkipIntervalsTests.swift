import XCTest
@testable import ShelfHead

// Batch 499 (REVIEW 2026-11-11 F22): the per-book skip interval resolver and its JSON map.
final class PerBookSkipIntervalsTests: XCTestCase {
    func testNoOverrideUsesGlobals() {
        let r = SkipIntervals.resolve(override: nil, globalBack: 15, globalForward: 30)
        XCTAssertEqual(r, SkipIntervals(back: 15, forward: 30))
    }

    func testOverrideWins() {
        let r = SkipIntervals.resolve(override: SkipIntervals(back: 5, forward: 60), globalBack: 15, globalForward: 30)
        XCTAssertEqual(r, SkipIntervals(back: 5, forward: 60))
    }

    func testUnusableOverrideValueFallsBackPerField() {
        let r = SkipIntervals.resolve(override: SkipIntervals(back: 0, forward: 9999), globalBack: 15, globalForward: 30)
        XCTAssertEqual(r, SkipIntervals(back: 15, forward: 30))
    }

    func testMapRoundTrip() {
        let map = ["a": SkipIntervals(back: 10, forward: 45), "b": SkipIntervals(back: 5, forward: 5)]
        XCTAssertEqual(SkipIntervals.decodeMap(SkipIntervals.encodeMap(map)), map)
    }

    func testBadJSONDecodesToEmpty() {
        XCTAssertTrue(SkipIntervals.decodeMap("not json").isEmpty)
        XCTAssertTrue(SkipIntervals.decodeMap(nil).isEmpty)
        XCTAssertTrue(SkipIntervals.decodeMap("{\"a\":[1]}").isEmpty)
    }

    func testEffectiveForViews() {
        let json = SkipIntervals.encodeMap(["x": SkipIntervals(back: 10, forward: 60)])
        XCTAssertEqual(SkipIntervals.effective(json: json, itemId: "x", globalBack: 15, globalForward: 30), SkipIntervals(back: 10, forward: 60))
        XCTAssertEqual(SkipIntervals.effective(json: json, itemId: "y", globalBack: 15, globalForward: 30), SkipIntervals(back: 15, forward: 30))
        XCTAssertEqual(SkipIntervals.effective(json: json, itemId: nil, globalBack: 15, globalForward: 30), SkipIntervals(back: 15, forward: 30))
    }
}
