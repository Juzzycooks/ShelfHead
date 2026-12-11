import SwiftUI
import XCTest
@testable import ShelfHead

/// Batch 504: the full player's artwork slot — where the dismiss drag listens while live
/// captions (a scrolling list) fill it, and how big the flat column's cover may grow at
/// regular width (an upright iPad). Both decisions are pure helpers on `PlayerView`.
final class PlayerArtworkLayoutTests: XCTestCase {

    // MARK: - Dismiss drag mask

    func testFixedLayoutCoverKeepsTheDismissDrag() {
        XCTAssertEqual(PlayerView.artworkDismissDragMask(scrollingColumn: false, showsCaptions: false), .all)
    }

    func testCaptionsTurnTheDismissDragOffOnTheSlot() {
        XCTAssertEqual(PlayerView.artworkDismissDragMask(scrollingColumn: false, showsCaptions: true), .subviews)
    }

    func testScrollingColumnStillTurnsItOff() {
        // H1 / Batch 490 G1: unchanged.
        XCTAssertEqual(PlayerView.artworkDismissDragMask(scrollingColumn: true, showsCaptions: false), .subviews)
        XCTAssertEqual(PlayerView.artworkDismissDragMask(scrollingColumn: true, showsCaptions: true), .subviews)
    }

    // MARK: - Flat column cover

    func testCompactWidthKeepsThePhoneCover() {
        let layout = PlayerView.flatColumnCoverLayout(horizontalSizeClass: .compact)
        XCTAssertEqual(layout.maxSide, 306)
        XCTAssertFalse(layout.centred)
    }

    func testUnknownWidthKeepsThePhoneCover() {
        let layout = PlayerView.flatColumnCoverLayout(horizontalSizeClass: nil)
        XCTAssertEqual(layout.maxSide, 306)
        XCTAssertFalse(layout.centred)
    }

    func testRegularWidthGrowsAndCentresTheCover() {
        let layout = PlayerView.flatColumnCoverLayout(horizontalSizeClass: .regular)
        XCTAssertEqual(layout.maxSide, 520)
        XCTAssertTrue(layout.centred)
    }

    func testRegularWidthCapMatchesTheSideBySideCover() {
        let fold = PlayerFold.sideBySide(in: CGSize(width: 1366, height: 1024), horizontalSizeClass: .regular)
        XCTAssertEqual(PlayerView.flatColumnCoverLayout(horizontalSizeClass: .regular).maxSide, fold?.maxCoverSide)
    }
}
