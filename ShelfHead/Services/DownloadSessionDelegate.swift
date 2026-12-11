// The background download session's delegate, which forwards events to `DownloadManager`.
// Split out of DownloadManager.swift in Batch 512 (no behaviour change).

import Foundation

/// Delegate for the background download session. Forwards events to `DownloadManager`.
///
/// NOTE: TLS is validated normally (default handling). We deliberately do NOT blanket-
/// trust the server certificate — that would let anyone with a self-signed cert MITM a
/// download and capture the bearer token. The rest of the app already validates TLS via
/// `URLSession.shared`, so this keeps downloads consistent. Plain-HTTP LAN servers are
/// still reachable via the App Transport Security exception (no cert involved).
// Not `private`: `integrityFailureReason` below is pure and unit-tested directly
// (`DownloadIntegrityTests`, ARCH-4) via `@testable import ShelfHead`, which can only
// reach `internal`-or-broader declarations — `private`/`fileprivate` stay invisible
// even through `@testable`. Everything else about this type is still
// implementation detail only `DownloadManager` (same file) constructs or calls.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate {
    /// Parse "scope|itemId|track" (or legacy "itemId|track") from a task description.
    private func parse(_ task: URLSessionTask) -> (scope: String, id: String, track: Int)? {
        guard let desc = task.taskDescription else { return nil }
        let p = desc.split(separator: "|").map(String.init)
        if p.count == 3, let t = Int(p[2]) { return (p[0], p[1], t) }
        if p.count == 2, let t = Int(p[1]) { return ("", p[0], t) }   // legacy in-flight task
        return nil
    }

    /// A task whose scope no longer matches the active account (e.g. it completed after
    /// an account switch) must not be stored into the current account.
    private func isForeignScope(_ info: (scope: String, id: String, track: Int)) -> Bool {
        !info.scope.isEmpty && info.scope != DownloadManager.shared.currentScopeKey()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let info = parse(downloadTask), !isForeignScope(info) else { return }
        DownloadManager.shared.trackProgress(itemId: info.id, written: totalBytesWritten, expected: totalBytesExpectedToWrite, trackIndex: info.track)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let info = parse(downloadTask) else { return }
        // Reject a completion that belongs to a different account (account switched mid-download).
        if isForeignScope(info) { downloadTask.cancel(); return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if http.statusCode == 401 {
                // Access token expired mid-download — refresh and re-enqueue the track
                // rather than hard-failing (audiobooks can take longer than a token's life).
                DownloadManager.shared.handleAuthFailure(itemId: info.id, trackIndex: info.track)
            } else {
                // Review Medium 25 (30 October 2026): a transient 429/5xx on one track no
                // longer fails the whole book on the first hit; it is retried a few times.
                DownloadManager.shared.handleHTTPStatusFailure(
                    itemId: info.id, trackIndex: info.track, statusCode: http.statusCode,
                    retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) })
            }
            return
        }
        // A 200-range status code doesn't guarantee a valid audio file is actually
        // sitting at `location` — validate it before trusting it (see
        // `integrityFailureReason`) rather than moving a possibly-corrupt/wrong file
        // into place and (if it's the book's last track) marking the whole book
        // "downloaded" on the strength of it.
        if let failure = Self.integrityFailureReason(at: location, response: downloadTask.response as? HTTPURLResponse) {
            DownloadManager.shared.trackFailed(itemId: info.id, message: failure)
            return
        }
        // Must move the temp file synchronously while `location` is still valid.
        DownloadManager.shared.storeFinishedTrack(from: location, itemId: info.id, trackIndex: info.track)
    }

    /// Redirect gate for the background download session. Refuses to follow any
    /// redirect whose host doesn't match the currently-configured Audiobookshelf
    /// server: `newRequest` carries forward the original request's Authorization
    /// header, and URLSession will happily follow a redirect to a different host with
    /// that header still attached unless a delegate explicitly says otherwise. This app
    /// only ever talks to the user's own configured server (see the TLS-trust comment
    /// above this class), so a same-download redirect landing on a different host means
    /// something is actually wrong — a captive portal intercepting the connection, a
    /// misconfigured reverse proxy, or a hostile middlebox — and the right response is
    /// to refuse the redirect outright (`completionHandler(nil)` cancels following it,
    /// which surfaces as a normal failed-download error) rather than silently handing
    /// the bearer token to whatever host is on the other end.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let redirectHost = request.url?.host,
              let configuredHost = URL(string: AuthStore.shared.serverURL)?.host,
              redirectHost.caseInsensitiveCompare(configuredHost) == .orderedSame else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    /// Cheap, synchronous sanity checks on a just-finished download, run while
    /// `location`'s temp file still exists. None of this decodes the audio — that
    /// would be expensive and format-specific — but it catches the common corrupt-
    /// download shapes for near-zero cost: (a) a zero-byte file (connection dropped
    /// right after headers), (b) a size that doesn't match the server-declared
    /// `Content-Length` (a transfer that was truncated but still reported HTTP
    /// success), and (c) an HTML/JSON error or login page served with a 200 status —
    /// unlike the binary audio containers Audiobookshelf serves, those start with
    /// `<` or `{`, so a file starting that way is essentially never a real track.
    static func integrityFailureReason(at location: URL, response: HTTPURLResponse?) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: location.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return String(localized: "Couldn\u{2019}t check the downloaded file. Try again.", comment: "Download failure reason")
        }
        if size == 0 {
            return String(localized: "The server sent an empty file. Try again.", comment: "Download failure reason")
        }
        // ARCH-4: a *resumed* download (`downloadTask(withResumeData:)`, used by both
        // pause/resume across relaunch and the dropped-connection retry path) issues a
        // byte-`Range` request, so the response here is 206 Partial Content whose own
        // `Content-Length` is only the *remaining* bytes still to come at the time the
        // range request was made — not the full track size. But `location`'s file is
        // the fully reassembled track (URLSession stitches the resumed bytes onto what
        // was already downloaded before handing this callback the finished file), so
        // `size` is always larger than a 206's `Content-Length`. Comparing them
        // directly rejected every resumed download as "incomplete," which meant
        // pause/resume across relaunch and the retry-on-dropped-connection path
        // (`maxRetries = 6`) could never actually complete a track. The real total for
        // a 206 lives in `Content-Range: bytes <start>-<end>/<total>` instead.
        if let response {
            let expectedTotal: Int64?
            if response.statusCode == 206 {
                expectedTotal = response.value(forHTTPHeaderField: "Content-Range")?
                    .split(separator: "/").last.flatMap { Int64($0) }
            } else if response.expectedContentLength > 0 {
                expectedTotal = response.expectedContentLength
            } else {
                expectedTotal = nil
            }
            if let expectedTotal, expectedTotal != size {
                // Polish pass (DL-5): byte counts go to the log, not the user.
                ShelfLog.error(.downloads, "Download incomplete: expected \(expectedTotal) bytes, got \(size)")
                return String(localized: "The download didn\u{2019}t finish properly. Try again.", comment: "Download failure reason")
            }
        }
        guard let handle = try? FileHandle(forReadingFrom: location) else {
            return String(localized: "Couldn\u{2019}t check the downloaded file. Try again.", comment: "Download failure reason")
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        if let first = head.first, first == UInt8(ascii: "<") || first == UInt8(ascii: "{") {
            return String(localized: "The server sent an error page instead of the audio. Try again, or check your server.", comment: "Download failure reason")
        }
        return nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let info = parse(task), !isForeignScope(info) else { return }
        if (error as? URLError)?.code == .cancelled { return }
        let ns = error as NSError
        // A dropped connection usually provides resume data — continue from where we
        // left off rather than failing/restarting.
        let resumeData = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        // Polish pass (DL-5): the system description and code go to the log; the user
        // gets a sentence ("The connection kept dropping…", or the out-of-space hint).
        ShelfLog.error(.downloads, "Track \(info.id)|\(info.track) transfer error \(ns.domain) \(ns.code): \(error.localizedDescription)")
        let detail = DownloadFailureCopy.message(for: error)
        #if DEBUG
        print("[Download] track \(info.id)|\(info.track) error code \(ns.code): \(error.localizedDescription)")
        #endif
        DownloadManager.shared.retryOrFail(itemId: info.id, trackIndex: info.track,
                                           resumeData: resumeData, message: detail)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // `Task { @MainActor in }`, not `DispatchQueue.main.async`: `backgroundCompletionHandler`
        // is main-actor state, and a plain `DispatchQueue.main.async` closure isn't proven
        // to the compiler to run on the main actor even though it happens to execute on
        // the main thread.
        Task { @MainActor in
            // Batch 496 (REVIEW 2026-11-11 D2): the app was woken for finished transfers, so
            // hand any waiting books to the system now, before it suspends again.
            DownloadManager.shared.advanceQueue(inBackground: true)
            DownloadManager.shared.backgroundCompletionHandler?()
            DownloadManager.shared.backgroundCompletionHandler = nil
        }
    }
}
