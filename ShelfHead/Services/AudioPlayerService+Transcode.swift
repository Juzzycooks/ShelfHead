// The transcode fallback for files the device can't decode (Batch 499, F11).
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation

extension AudioPlayerService {
    // MARK: - Transcode fallback (Batch 499, REVIEW 2026-11-11 F11)

    /// Whether an AVPlayerItem failure means "the device can't decode this file" (so an HLS
    /// transcode is worth one try) rather than a network/auth failure. Checked against Apple's
    /// `AVError` docs: `fileFormatNotRecognized`, `decoderNotFound`, `formatUnsupported`,
    /// `undecodableMediaData`, `incompatibleAsset`. The error (or its underlying error) must be in
    /// `AVFoundationErrorDomain`. Deliberately excluded: `failedToLoadMediaData`,
    /// `contentIsNotAuthorized`, `serverIncorrectlyConfigured` and URL errors, which a transcode won't fix.
    nonisolated static func isFormatFailure(_ error: Error?) -> Bool {
        guard let error else { return false }
        let codes: Set<Int> = [
            AVError.Code.fileFormatNotRecognized.rawValue, AVError.Code.decoderNotFound.rawValue,
            AVError.Code.formatUnsupported.rawValue, AVError.Code.undecodableMediaData.rawValue,
            AVError.Code.incompatibleAsset.rawValue
        ]
        var current: NSError? = error as NSError
        var depth = 0
        while let ns = current, depth < 4 {
            if ns.domain == AVFoundationErrorDomain, codes.contains(ns.code) { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// One retry, streamed books only: not a local file, still a direct-play session (ABS
    /// `playMethod` 0 = direct play, 1 = direct stream, 2 = transcode, 3 = local), not a podcast
    /// episode (the episode id isn't carried on `PlaybackSession`), and not already retried.
    nonisolated static func shouldRetryWithTranscode(
        error: Error?, isLocalFile: Bool, playMethod: Int?, mediaType: String?, alreadyRetried: Bool
    ) -> Bool {
        guard !isLocalFile, !alreadyRetried, isFormatFailure(error) else { return false }
        guard mediaType != "podcast" else { return false }
        return playMethod == nil || playMethod == 0 || playMethod == 1
    }

    /// Closes the failed direct session and plays the server's HLS stream from the same spot.
    /// The server also closes any open session for this user + device when a new one starts
    /// (`PlaybackSessionManager.startSession`), so the explicit close is belt and braces.
    func retryWithTranscode() {
        guard let failed = currentSession, let itemId = currentItemId else { return }
        transcodeRetriedSessionId = failed.id
        let resumeAt = currentTime
        ShelfLog.error(.playback, "Direct play failed on format; retrying once with a server transcode")
        Task { @MainActor in
            guard let fresh = try? await AudiobookshelfAPI.shared.startPlaybackSession(itemId: itemId, forceTranscode: true),
                  self.currentSession?.id == failed.id else {
                // Transcode unavailable (no ffmpeg, offline): the existing failure state stands.
                return
            }
            // The new session's id is marked so a second failure doesn't loop.
            self.transcodeRetriedSessionId = fresh.id
            self.startPlayback(session: fresh, startTime: resumeAt)
        }
    }
}
