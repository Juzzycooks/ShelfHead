import XCTest
import AVFoundation
@testable import ShelfHead

// Batch 499 (REVIEW 2026-11-11 F11): pins the "retry the stream as a transcode" decision.
final class TranscodeFallbackTests: XCTestCase {
    private func avError(_ code: AVError.Code) -> NSError {
        NSError(domain: AVFoundationErrorDomain, code: code.rawValue)
    }

    func testFormatErrorsCount() {
        for code in [AVError.Code.fileFormatNotRecognized, .decoderNotFound, .formatUnsupported,
                     .undecodableMediaData, .incompatibleAsset] {
            XCTAssertTrue(AudioPlayerService.isFormatFailure(avError(code)), "\(code)")
        }
    }

    func testNetworkAndAuthErrorsDoNot() {
        XCTAssertFalse(AudioPlayerService.isFormatFailure(avError(.contentIsNotAuthorized)))
        XCTAssertFalse(AudioPlayerService.isFormatFailure(avError(.failedToLoadMediaData)))
        XCTAssertFalse(AudioPlayerService.isFormatFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        XCTAssertFalse(AudioPlayerService.isFormatFailure(nil))
    }

    func testUnderlyingFormatErrorCounts() {
        let wrapped = NSError(domain: "Other", code: 1, userInfo: [NSUnderlyingErrorKey: avError(.decoderNotFound)])
        XCTAssertTrue(AudioPlayerService.isFormatFailure(wrapped))
    }

    func testRetryRules() {
        let e = avError(.fileFormatNotRecognized)
        XCTAssertTrue(AudioPlayerService.shouldRetryWithTranscode(error: e, isLocalFile: false, playMethod: 0, mediaType: "book", alreadyRetried: false))
        XCTAssertFalse(AudioPlayerService.shouldRetryWithTranscode(error: e, isLocalFile: true, playMethod: 0, mediaType: "book", alreadyRetried: false))
        XCTAssertFalse(AudioPlayerService.shouldRetryWithTranscode(error: e, isLocalFile: false, playMethod: 2, mediaType: "book", alreadyRetried: false))
        XCTAssertFalse(AudioPlayerService.shouldRetryWithTranscode(error: e, isLocalFile: false, playMethod: 0, mediaType: "book", alreadyRetried: true))
        XCTAssertFalse(AudioPlayerService.shouldRetryWithTranscode(error: e, isLocalFile: false, playMethod: 0, mediaType: "podcast", alreadyRetried: false))
    }

    func testTranscodeRequestBody() {
        let direct = PlaybackSessionRequest()
        XCTAssertTrue(direct.forceDirectPlay); XCTAssertFalse(direct.forceTranscode)
        let t = PlaybackSessionRequest(forceTranscode: true)
        XCTAssertFalse(t.forceDirectPlay); XCTAssertTrue(t.forceTranscode)
    }
}
