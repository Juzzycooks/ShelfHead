import XCTest
@testable import ShelfHead

/// Batch 499 (REVIEW 2026-11-11 F24, F9, F10): the pure decisions behind the full transcript view, the
/// listening link and Library Doctor's provider match / chapter lookup.
final class Batch499TranscriptShareMatchTests: XCTestCase {

    private func segment(_ start: Double, _ end: Double) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: "x", wordStarts: [], wordOffsets: [])
    }

    // MARK: F24

    func testCurrentIndexHoldsThroughPausesAndIsNilBeforeFirst() {
        let segs = [segment(5, 8), segment(20, 25)]
        XCTAssertNil(FullTranscriptFollow.currentIndex(segments: segs, time: 1))
        XCTAssertEqual(FullTranscriptFollow.currentIndex(segments: segs, time: 6), 0)
        XCTAssertEqual(FullTranscriptFollow.currentIndex(segments: segs, time: 15), 0)
        XCTAssertEqual(FullTranscriptFollow.currentIndex(segments: segs, time: 100), 1)
        XCTAssertNil(FullTranscriptFollow.currentIndex(segments: [], time: 3))
    }

    func testScrollTargetOnlyWhileFollowingAndOnChange() {
        XCTAssertEqual(FullTranscriptFollow.scrollTarget(isFollowing: true, previous: 1, current: 2), 2)
        XCTAssertNil(FullTranscriptFollow.scrollTarget(isFollowing: true, previous: 2, current: 2))
        XCTAssertNil(FullTranscriptFollow.scrollTarget(isFollowing: false, previous: 1, current: 2))
        XCTAssertNil(FullTranscriptFollow.scrollTarget(isFollowing: true, previous: 1, current: nil))
    }

    func testBackToNowAndVoiceOverDefault() {
        XCTAssertTrue(FullTranscriptFollow.showsBackToNow(isFollowing: false, isLive: true, current: 4))
        XCTAssertFalse(FullTranscriptFollow.showsBackToNow(isFollowing: true, isLive: true, current: 4))
        XCTAssertFalse(FullTranscriptFollow.showsBackToNow(isFollowing: false, isLive: false, current: 4))
        XCTAssertFalse(FullTranscriptFollow.showsBackToNow(isFollowing: false, isLive: true, current: nil))
        XCTAssertFalse(FullTranscriptFollow.startsFollowing(voiceOverRunning: true))
        XCTAssertTrue(FullTranscriptFollow.startsFollowing(voiceOverRunning: false))
    }

    // MARK: F9

    func testOnlyAdminsMayCreateLinks() {
        XCTAssertFalse(ListeningLink.canCreate(user: nil))
    }

    func testSlugIsUrlSafeAndKeepsSuffix() {
        XCTAssertEqual(ListeningLink.makeSlug(title: "The Hobbit: There & Back Again!", randomSuffix: "ab12cd"),
                       "the-hobbit-there-back-again-ab12cd")
        XCTAssertEqual(ListeningLink.makeSlug(title: "日本語", randomSuffix: "ab12cd"), "ab12cd")
        XCTAssertEqual(ListeningLink.makeSlug(title: "Café Noir", randomSuffix: "z"), "cafe-noir-z")
        let long = ListeningLink.makeSlug(title: String(repeating: "word ", count: 20), randomSuffix: "q")
        XCTAssertLessThanOrEqual(long.count, 32)
        XCTAssertFalse(long.contains("--"))
    }

    func testPublicURLAndExpiry() {
        XCTAssertEqual(ListeningLink.publicURL(serverURL: "https://abs.example.com/", slug: "my-book")?.absoluteString,
                       "https://abs.example.com/share/my-book")
        XCTAssertNil(ListeningLink.publicURL(serverURL: "", slug: "x"))
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(ListeningLink.expiry(for: .day, now: now), now.addingTimeInterval(86_400))
        XCTAssertNil(ListeningLink.expiry(for: .never, now: now))
    }

    func testShareDecodesDateStringAndMillis() throws {
        let a = try JSONDecoder().decode(ItemShare.self, from: Data(#"{"id":"s1","slug":"a","expiresAt":"2030-01-01T00:00:00.000Z","isDownloadable":true}"#.utf8))
        XCTAssertNotNil(a.expiryDate)
        XCTAssertEqual(a.isDownloadable, true)
        let b = try JSONDecoder().decode(ItemShare.self, from: Data(#"{"id":"s2","slug":"b","expiresAt":null}"#.utf8))
        XCTAssertNil(b.expiryDate)
    }

    // MARK: F10

    func testChapterLookupBuildsClippedSortedChapters() {
        let lookup = ProviderChapterLookup(asin: "B000000000", chapters: [
            .init(title: "Two", startOffsetSec: 100, startOffsetMs: nil, lengthMs: nil),
            .init(title: "One", startOffsetSec: 0, startOffsetMs: nil, lengthMs: nil),
            .init(title: "Past", startOffsetSec: nil, startOffsetMs: 900_000, lengthMs: nil)
        ], runtimeLengthSec: 300, error: nil)
        let chapters = ProviderChapterPlanner.chapters(from: lookup, bookDuration: 300)
        XCTAssertEqual(chapters.map(\.title), ["One", "Two"])
        XCTAssertEqual(chapters.map(\.start), [0, 100])
        XCTAssertEqual(chapters.map(\.end), [100, 300])
    }

    func testChapterLookupNeedsTwoChaptersAndNoError() {
        let one = ProviderChapterLookup(asin: nil, chapters: [.init(title: "A", startOffsetSec: 0, startOffsetMs: nil, lengthMs: nil)],
                                        runtimeLengthSec: nil, error: nil)
        XCTAssertTrue(ProviderChapterPlanner.chapters(from: one, bookDuration: 100).isEmpty)
        let failed = ProviderChapterLookup(asin: nil, chapters: nil, runtimeLengthSec: nil, error: "Chapters not found")
        XCTAssertTrue(ProviderChapterPlanner.chapters(from: failed, bookDuration: 100).isEmpty)
    }

    func testLengthMismatchAndASIN() {
        XCTAssertNil(ProviderChapterPlanner.lengthMismatch(providerSeconds: 36_000, bookDuration: 36_050))
        XCTAssertEqual(ProviderChapterPlanner.lengthMismatch(providerSeconds: 30_000, bookDuration: 36_000), 6_000)
        XCTAssertNil(ProviderChapterPlanner.lengthMismatch(providerSeconds: nil, bookDuration: 36_000))
        XCTAssertTrue(ProviderChapterPlanner.isValidASIN(" B0123ABCDE "))
        XCTAssertFalse(ProviderChapterPlanner.isValidASIN("B012"))
        XCTAssertFalse(ProviderChapterPlanner.isValidASIN("B012-ABCDE"))
    }

    func testProviderMatchDecodesLeniently() throws {
        let json = #"[{"title":"A","author":"B","publishedYear":2019,"asin":"B000000000","series":[{"series":"S","sequence":2}]},{"title":"C"}]"#
        let lossy = try JSONDecoder().decode(LossyArray<ProviderBookMatch>.self, from: Data(json.utf8))
        XCTAssertEqual(lossy.elements.count, 2)
        XCTAssertEqual(lossy.elements[0].publishedYear, "2019")
        XCTAssertEqual(lossy.elements[0].seriesText, "S #2")
        XCTAssertNil(lossy.elements[1].asin)
    }

    // MARK: F10 review: the picked result is applied with PATCH /media, not /match (which takes results[0])

    func testMediaMetadataPayloadSendsOnlyFilledFields() throws {
        let json = #"{"title":" Dune ","subtitle":"","author":"Frank Herbert, Brian Herbert","narrator":"Scott Brick","publishedYear":"1965","asin":"B00B7NPRY8","cover":"https://example.com/c.jpg"}"#
        let match = try JSONDecoder().decode(ProviderBookMatch.self, from: Data(json.utf8))
        let payload = ProviderBookMatch.mediaMetadataPayload(for: match)
        XCTAssertEqual(payload["title"] as? String, "Dune")
        XCTAssertNil(payload["subtitle"], "an empty field must never blank the book's own value")
        XCTAssertNil(payload["publisher"])
        XCTAssertNil(payload["cover"], "the cover goes through its own endpoint")
        XCTAssertEqual(payload["publishedYear"] as? String, "1965")
        XCTAssertEqual(payload["asin"] as? String, "B00B7NPRY8")
        XCTAssertEqual((payload["authors"] as? [[String: String]])?.map { $0["name"] }, ["Frank Herbert", "Brian Herbert"])
        XCTAssertEqual(payload["narrators"] as? [String], ["Scott Brick"])
    }

    func testMediaMetadataPayloadEmptyForBlankResult() throws {
        let match = try JSONDecoder().decode(ProviderBookMatch.self, from: Data(#"{"title":"  "}"#.utf8))
        XCTAssertTrue(ProviderBookMatch.mediaMetadataPayload(for: match).isEmpty)
    }
}
