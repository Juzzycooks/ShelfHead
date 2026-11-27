import XCTest
@testable import ShelfHead

/// Batch 499 (REVIEW 2026-11-11 F16): pure helpers behind CarPlay's Collections, Playlists and Up Next.
final class CarPlayCollectionsUpNextTests: XCTestCase {

    private func item(_ id: String, mediaType: String = "book") -> ShelfHead.LibraryItem {
        let metadata = MediaMetadata(
            title: id, subtitle: nil, authorName: nil, narratorName: nil,
            seriesName: nil, description: nil, publishedYear: nil, publisher: nil,
            language: nil, genres: nil, isbn: nil, asin: nil, series: nil)
        let media = Media(
            metadata: metadata, coverPath: nil, duration: 3600, chapters: nil, audioFiles: nil,
            numChapters: nil, numAudioFiles: nil, episodes: nil, ebookFile: nil)
        return ShelfHead.LibraryItem(
            id: id, ino: nil, libraryId: nil, mediaType: mediaType, media: media,
            numFiles: nil, size: nil, addedAt: nil, updatedAt: nil, mediaProgress: nil)
    }

    func testPlayableBookListsDropsPodcastOnlyAndEmptyLists() {
        let result = CarPlayCoordinator.playableBookLists([
            (id: "a", name: "Road trip", books: [item("1"), item("2", mediaType: "podcast")]),
            (id: "b", name: "Shows", books: [item("3", mediaType: "podcast")]),
            (id: "c", name: "Empty", books: [])
        ])
        XCTAssertEqual(result.map(\.id), ["a"])
        XCTAssertEqual(result.first?.books.map(\.id), ["1"])
    }

    func testPlaylistBooksSkipsEpisodeRows() {
        let entries = [
            PlaylistEntry(item: item("1"), episodeId: nil),
            PlaylistEntry(item: item("2"), episodeId: "ep")
        ]
        XCTAssertEqual(CarPlayCoordinator.playlistBooks(entries).map(\.id), ["1"])
    }

    func testUpNextEntriesAreBooksOnlyAndRespectTheItemCap() {
        let entries = (1...12).map { UpNextEntry(item: item("\($0)")) }
        XCTAssertEqual(CarPlayCoordinator.upNextEntriesForCarPlay(entries, chapterRowCount: 10, maxTotal: 100).count, 8)
        XCTAssertEqual(CarPlayCoordinator.upNextEntriesForCarPlay(entries, chapterRowCount: 10, maxTotal: 12).count, 2)
        XCTAssertTrue(CarPlayCoordinator.upNextEntriesForCarPlay(entries, chapterRowCount: 12, maxTotal: 12).isEmpty)
        XCTAssertTrue(CarPlayCoordinator.upNextEntriesForCarPlay(entries, chapterRowCount: 20, maxTotal: 12).isEmpty)
    }
}
