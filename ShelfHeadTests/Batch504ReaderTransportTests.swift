import XCTest
@testable import ShelfHead

/// Batch 504: the EPUB reader's bottom row shows skip back and play/pause only while the book
/// being read is the one loaded in the player, so a tap there can never act on a different book.
final class Batch504ReaderTransportTests: XCTestCase {

    func testLoadedBookWithReadAlongShowsEverything() {
        let v = EPUBReaderControls.visible(readAlongAvailable: true, isThisBookLoaded: true)
        XCTAssertEqual(v, .init(transport: true, followAlong: true, listenFromHere: true))
        XCTAssertTrue(v.hasAudioKeys)
    }

    func testOtherBookLoadedShowsOnlyListenFromHere() {
        let v = EPUBReaderControls.visible(readAlongAvailable: true, isThisBookLoaded: false)
        XCTAssertFalse(v.transport)
        XCTAssertFalse(v.followAlong)
        XCTAssertTrue(v.listenFromHere)
    }

    func testLoadedBookWithoutReadAlongStillGetsTransport() {
        let v = EPUBReaderControls.visible(readAlongAvailable: false, isThisBookLoaded: true)
        XCTAssertEqual(v, .init(transport: true, followAlong: false, listenFromHere: false))
        XCTAssertTrue(v.hasAudioKeys)
    }

    func testNothingLoadedNoReadAlongShowsNoAudioKeys() {
        let v = EPUBReaderControls.visible(readAlongAvailable: false, isThisBookLoaded: false)
        XCTAssertEqual(v, .init(transport: false, followAlong: false, listenFromHere: false))
        XCTAssertFalse(v.hasAudioKeys)
    }
}
