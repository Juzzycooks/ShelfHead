import XCTest
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11, Browsing B2/B6/B9): the pure pieces behind Collections and
/// Playlists row art, the Narrators book count, and the author/narrator page header art.
@MainActor
final class Batch505BrowseTests: XCTestCase {

    // MARK: B2 row art

    func testCoverIDsKeepFirstFourInOrder() {
        XCTAssertEqual(ListRowArtwork.coverIDs(["a", "b", "c", "d", "e", "f"]), ["a", "b", "c", "d"])
    }

    func testCoverIDsDropRepeatsBeforeCapping() {
        // Two episodes of one show share an item id (and a cover): one cell, not two.
        XCTAssertEqual(ListRowArtwork.coverIDs(["show", "show", "b", "c", "b", "d", "e"]), ["show", "b", "c", "d"])
    }

    func testCoverIDsSkipEmptyIdsAndHandleEmptyList() {
        XCTAssertEqual(ListRowArtwork.coverIDs(["", "a"]), ["a"])
        XCTAssertEqual(ListRowArtwork.coverIDs([]), [])
    }

    func testListArtworkHasNoPhotoOrCount() {
        let art = ListRowArtwork.artwork(for: ["a", "b"])
        XCTAssertNil(art.photoURL)
        XCTAssertNil(art.bookCount)
        XCTAssertEqual(art.coverIDs, ["a", "b"])
    }

    func testEmptyListArtworkFallsBackToPlaceholder() {
        // `BrowseRowArt` draws its placeholder glyph when there are no cover ids.
        XCTAssertTrue(ListRowArtwork.artwork(for: []).coverIDs.isEmpty)
    }

    // MARK: B6 narrator count

    func testNarratorCountUsesServerTotal() {
        XCTAssertEqual(BrowseArtworkStore.narratorBookCount(total: 37, firstPage: 4), 37)
    }

    func testNarratorCountNeverBelowThePageItCameWith() {
        XCTAssertEqual(BrowseArtworkStore.narratorBookCount(total: 0, firstPage: 3), 3)
    }

    func testNarratorCountNilWhenNothingCameBack() {
        XCTAssertNil(BrowseArtworkStore.narratorBookCount(total: 0, firstPage: 0))
    }

    // MARK: B9 page header art

    func testHeaderPrefersAuthorPhoto() {
        let photo = URL(string: "https://abs.example.com/api/authors/a1/image")!
        let stored = BrowseArtwork(photoURL: photo, coverIDs: ["x"], bookCount: 5)
        let art = BrowseArtwork.personHeader(stored: stored, bookIds: ["b1", "b2"])
        XCTAssertEqual(art.photoURL, photo)
        XCTAssertTrue(art.coverIDs.isEmpty)
    }

    func testHeaderFallsBackToPageCoversWithoutPhoto() {
        let stored = BrowseArtwork(photoURL: nil, coverIDs: ["x"], bookCount: 5)
        let art = BrowseArtwork.personHeader(stored: stored, bookIds: ["b1", "b2", "b3", "b4", "b5"])
        XCTAssertNil(art.photoURL)
        XCTAssertEqual(art.coverIDs, ["b1", "b2", "b3", "b4"])
    }

    func testNarratorHeaderUsesPageCovers() {
        let art = BrowseArtwork.personHeader(stored: nil, bookIds: ["n1"])
        XCTAssertNil(art.photoURL)
        XCTAssertEqual(art.coverIDs, ["n1"])
    }

    // MARK: VoiceOver labels unchanged by the new art

    func testRowLabelsStillNameKindAndCount() {
        XCTAssertTrue(CollectionsBrowseView.rowAccessibilityLabel(name: "Hugo", bookCount: 3).contains("Hugo"))
        XCTAssertTrue(PlaylistsBrowseView.rowAccessibilityLabel(name: "Commute", itemCount: 1).contains("Commute"))
    }
}
