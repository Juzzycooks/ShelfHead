import XCTest
@testable import ShelfHead

/// Batch 507: the Downloads page's episode line read "1 podcast episodes" for a single
/// downloaded episode. Pins `DownloadCountCopy.podcastEpisodes(_:)`, which splits one from
/// several the same way `DownloadCountCopy.books(_:)` does.
final class Batch507EpisodeCountCopyTests: XCTestCase {

    func testOneEpisodeIsSingular() {
        XCTAssertEqual(DownloadCountCopy.podcastEpisodes(1), "1 podcast episode")
    }

    func testSeveralEpisodesArePlural() {
        XCTAssertEqual(DownloadCountCopy.podcastEpisodes(2), "2 podcast episodes")
        XCTAssertEqual(DownloadCountCopy.podcastEpisodes(120), "120 podcast episodes")
    }

    func testZeroEpisodesIsPlural() {
        // The row is hidden at zero, but the helper still reads correctly.
        XCTAssertEqual(DownloadCountCopy.podcastEpisodes(0), "0 podcast episodes")
    }
}
