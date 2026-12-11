import XCTest
@testable import ShelfHead

/// Batch 509 (iPad book link, theory-based): pins `LinkRouteSequence`, the "newest link wins" rule
/// `MainTabView` uses so a book/series/author link that is still resolving over the network can't
/// land after a newer link and undo it.
final class LinkRouteSequenceTests: XCTestCase {

    func testFreshTicketIsCurrent() {
        var routes = LinkRouteSequence()
        let ticket = routes.begin()
        XCTAssertTrue(routes.isCurrent(ticket))
    }

    /// A book link (async fetch) followed by a `search`/`downloads` link (acts at once): when the
    /// fetch finishes, the book must not reopen over the newer link's landing.
    func testLaterLinkSupersedesOneStillResolving() {
        var routes = LinkRouteSequence()
        let book = routes.begin()
        routes.begin()   // the newer link
        XCTAssertFalse(routes.isCurrent(book))
    }

    /// Batch 501's capture order (series → library → book): the series link's resolve finishing
    /// after the book link must not clear the book from Library's detail column.
    func testSeriesResolvingLateDoesNotUndoBookLink() {
        var routes = LinkRouteSequence()
        // `handleDeepLink` takes a ticket, then the series opener its own.
        routes.begin()
        let series = routes.begin()
        routes.begin()             // shelfhead://library
        routes.begin()             // shelfhead://book/<id> → handleDeepLink
        let book = routes.begin()  // → openBook
        XCTAssertFalse(routes.isCurrent(series), "the stale series route is dropped")
        XCTAssertTrue(routes.isCurrent(book), "the book route still acts")
    }

    /// `handleDeepLink` then the opener it calls each take a ticket; the opener's, taken last, is
    /// the one that stays current.
    func testOpenerTicketTakenAfterHandleDeepLinkStaysCurrent() {
        var routes = LinkRouteSequence()
        let outer = routes.begin()
        let opener = routes.begin()
        XCTAssertFalse(routes.isCurrent(outer))
        XCTAssertTrue(routes.isCurrent(opener))
    }

    func testTicketsIncrease() {
        var routes = LinkRouteSequence()
        let first = routes.begin()
        let second = routes.begin()
        XCTAssertLessThan(first, second)
        XCTAssertEqual(routes.latest, second)
    }
}
