import XCTest
@testable import ShelfHead

/// Batch 508: Book Detail's Transcript row no longer depends on the Transcripts setting
/// (off by default since Batch 507), only on the device and on there being something to
/// transcribe or show.
final class Batch508TranscriptRowTests: XCTestCase {
    func testADownloadedBookShowsTheRow() {
        XCTAssertTrue(BookTranscriptRow.showsRow(canTranscribe: true, isDownloaded: true, hasTranscript: false))
    }

    func testAnExistingTranscriptShowsTheRowWithoutTheDownload() {
        XCTAssertTrue(BookTranscriptRow.showsRow(canTranscribe: true, isDownloaded: false, hasTranscript: true))
    }

    func testAStreamedBookWithNoTranscriptHasNoRow() {
        XCTAssertFalse(BookTranscriptRow.showsRow(canTranscribe: true, isDownloaded: false, hasTranscript: false))
    }

    func testADeviceThatCannotTranscribeHasNoRow() {
        XCTAssertFalse(BookTranscriptRow.showsRow(canTranscribe: false, isDownloaded: true, hasTranscript: true))
    }
}
