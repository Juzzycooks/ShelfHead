import XCTest
@testable import ShelfHead

/// Batch 505 (scan 2026-12-11 B4, B5, B7, B10): the pure decisions behind the episode Details
/// sheet, Book Detail's grouped ⋯ menu, the shared library switcher and the Search tab's
/// landing page.
@MainActor
final class Batch505BrowsingTests: XCTestCase {

    // MARK: - B4 episode details

    func testDetailsButtonNeedsNotesAndAHost() {
        XCTAssertTrue(PodcastEpisodeList.offersDetailsButton(notes: "Show notes", canShowDetails: true))
        XCTAssertFalse(PodcastEpisodeList.offersDetailsButton(notes: nil, canShowDetails: true))
        XCTAssertFalse(PodcastEpisodeList.offersDetailsButton(notes: "", canShowDetails: true))
        XCTAssertFalse(PodcastEpisodeList.offersDetailsButton(notes: "Show notes", canShowDetails: false))
    }

    func testNotesSourcePrefersDescriptionThenSubtitle() {
        XCTAssertEqual(PodcastEpisodeDetailsSheet.notesSource(description: "<p>Full</p>", subtitle: "Short"), "<p>Full</p>")
        XCTAssertEqual(PodcastEpisodeDetailsSheet.notesSource(description: nil, subtitle: "Short"), "Short")
        XCTAssertEqual(PodcastEpisodeDetailsSheet.notesSource(description: "  \n ", subtitle: "Short"), "Short")
        XCTAssertNil(PodcastEpisodeDetailsSheet.notesSource(description: "", subtitle: " "))
        XCTAssertNil(PodcastEpisodeDetailsSheet.notesSource(description: nil, subtitle: nil))
    }

    // MARK: - B5 Book Detail menu

    private func rows(ebook: Bool = false, devices: Bool = false, social: Bool = false, podcast: Bool = false,
                      ebookOnly: Bool = false, admin: Bool = false, watch: Bool = false,
                      iconRow: Bool = false) -> BookDetailSendShareRows {
        BookDetailSendShareRows.make(hasEbookFile: ebook, hasEReaderDevices: devices, isSocialAvailable: social,
                                     isPodcast: podcast, isEbookOnly: ebookOnly, canCreateListeningLink: admin,
                                     canSendToWatch: watch, shareProgressInIconRow: iconRow)
    }

    func testShareProgressAloneStaysAtTopLevel() {
        let r = rows()
        XCTAssertEqual(r, BookDetailSendShareRows(shareProgress: true))
        XCTAssertEqual(r.count, 1)
        XCTAssertFalse(r.usesSubmenu)
    }

    func testShareProgressInIconRowLeavesTheGroupEmpty() {
        let r = rows(iconRow: true)
        XCTAssertEqual(r.count, 0)
        XCTAssertFalse(r.usesSubmenu)
    }

    func testTwoOrMoreRowsFoldIntoSubmenu() {
        let r = rows(social: true, admin: true, watch: true)
        XCTAssertEqual(r, BookDetailSendShareRows(recommend: true, listeningLink: true, watch: true, shareProgress: true))
        XCTAssertTrue(r.usesSubmenu)
    }

    func testRowConditionsMatchTheFlatMenu() {
        // E-reader needs both the file and a device.
        XCTAssertFalse(rows(ebook: true).eReader)
        XCTAssertFalse(rows(devices: true).eReader)
        XCTAssertTrue(rows(ebook: true, devices: true).eReader)
        // Podcasts get none of Recommend, Listening Link or Watch.
        let podcast = rows(social: true, podcast: true, admin: true, watch: true)
        XCTAssertFalse(podcast.recommend)
        XCTAssertFalse(podcast.listeningLink)
        XCTAssertFalse(podcast.watch)
        // An ebook-only item has no audio to link or send to the Watch, but can be recommended.
        let ebookOnly = rows(social: true, ebookOnly: true, admin: true, watch: true)
        XCTAssertTrue(ebookOnly.recommend)
        XCTAssertFalse(ebookOnly.listeningLink)
        XCTAssertFalse(ebookOnly.watch)
    }

    // MARK: - B7 library switcher

    private func library(_ id: String) -> ShelfHead.Library {
        ShelfHead.Library(id: id, name: id.uppercased(), mediaType: "book", icon: nil, folders: nil)
    }

    func testSwitcherSelectsAnotherLibrary() {
        let libraries = [library("a"), library("b")]
        XCTAssertEqual(LibrarySwitcherMenu.libraryToSelect(id: "b", in: libraries, currentId: "a")?.id, "b")
    }

    func testSwitcherIgnoresCurrentAndUnknown() {
        let libraries = [library("a"), library("b")]
        XCTAssertNil(LibrarySwitcherMenu.libraryToSelect(id: "a", in: libraries, currentId: "a"))
        XCTAssertNil(LibrarySwitcherMenu.libraryToSelect(id: "z", in: libraries, currentId: "a"))
        XCTAssertNil(LibrarySwitcherMenu.libraryToSelect(id: nil, in: libraries, currentId: "a"))
    }

    // MARK: - B10 Search tab landing

    func testLandingIsEmptyWithNothingToOffer() {
        XCTAssertEqual(SearchLanding.sections(recent: [], genres: nil, tags: nil), [])
        XCTAssertEqual(SearchLanding.sections(recent: [], genres: [], tags: []), [])
    }

    func testLandingSectionsInOrder() {
        XCTAssertEqual(SearchLanding.sections(recent: ["dune"], genres: ["Fantasy"], tags: ["cosy"]),
                       [.recent, .genres, .tags])
        XCTAssertEqual(SearchLanding.sections(recent: [], genres: ["Fantasy"], tags: nil), [.genres])
        XCTAssertEqual(SearchLanding.sections(recent: ["dune"], genres: [], tags: ["cosy"]), [.recent, .tags])
    }

    func testFacetNamesSortedTrimmedAndUnique() {
        XCTAssertEqual(SearchLanding.facetNames(["Sci-Fi", " Fantasy ", "", "Fantasy", "biography"]),
                       ["biography", "Fantasy", "Sci-Fi"])
    }
}
