import Foundation
import CryptoKit

// MARK: - Nearby transfer wire protocol (Batch 500)
//
// Send a finished download from one of the listener's devices to another over the local network,
// with no server traffic. This file is the pure half: the framing, the messages and every decision
// the receiving side makes about what it is willing to accept. `NearbyTransferService` owns the
// sockets. Everything here is `nonisolated` (the app target defaults to the main actor) so it can
// run on the transfer's private queue and be unit-tested without a network.
//
// Frame: 1 byte type, 4 byte big-endian payload length, payload. Payloads are at most 1 MiB.
//
// Conversation (sender S, receiver R, over TLS with a pre-shared key from R's 6-digit code):
//   S: hello            R: hello  (or decline "different account")
//   S: offer            R: accept | decline(reason)
//   S: fileStart, data..., fileEnd(sha256)   (once per file)
//   R: done | error     (after the book has been adopted into the downloads)

nonisolated enum NearbyTransfer {
    /// Bonjour service type; must match `NSBonjourServices` in Info.plist.
    static let serviceType = "_shelfhead-xfer._tcp"
    static let protocolVersion = 1
    /// Largest frame payload either side will buffer.
    static let maxPayload = 1 << 20
    /// Bytes of file per data frame. Well under `maxPayload`.
    static let chunkSize = 256 * 1024
    /// TXT record key carrying the account fingerprint.
    static let txtFingerprintKey = "fp"
    /// Identity string handed to TLS as the PSK identity.
    static let pskIdentity = "ShelfHeadNearbyTransfer"
    /// Context string HMAC'd with the passcode to make the PSK.
    static let pskContext = "ShelfHead nearby transfer v1"
    /// Free space the receiver wants left over after the book lands.
    static let freeSpaceMargin: Int64 = 100 * 1024 * 1024
    /// Sanity caps on an offer, so a hostile sender can't make the receiver plan for nonsense.
    static let maxFiles = 5_000
    static let maxFileBytes: Int64 = 64 * 1024 * 1024 * 1024

    /// The tag two devices compare to tell they are signed in to the same account: the first 16
    /// hex characters of SHA-256 of the server's own id for the user, so the raw id never goes
    /// on the network.
    ///
    /// Batch 509: it used to be derived from the download scope key. That key contains the
    /// saved account's id, a UUID made on each device, so two devices signed in to the same
    /// account never produced the same tag and the sender could not list any receiver. The
    /// server's user id is the same on every device and doesn't depend on which address
    /// (LAN or remote) each device reaches the server by.
    static func accountFingerprint(serverUserId: String) -> String {
        String(sha256Hex(Data(("shelfhead-nearby|" + serverUserId).utf8)).prefix(16))
    }

    /// Pure: the tag for the signed-in account. Without a stored server user id (not expected:
    /// every sign-in path stores one) it falls back to a tag of the device-local scope key,
    /// which matches no other device, so nothing is offered rather than the wrong account.
    static func accountFingerprint(serverUserId: String?, scopeKey: String) -> String {
        if let id = serverUserId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return accountFingerprint(serverUserId: id)
        }
        return String(sha256Hex(Data(scopeKey.utf8)).prefix(16))
    }

    static func sha256Hex(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// A random six-digit code, zero padded. The receiver shows it; the sender types it.
    static func generatePasscode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(format: "%06d", Int.random(in: 0...999_999, using: &generator))
    }

    static func isValidPasscode(_ text: String) -> Bool {
        text.count == 6 && text.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    /// The TLS pre-shared key for a passcode: HMAC-SHA256 of a fixed context keyed by the code,
    /// the same shape as Apple's TicTacToe sample.
    static func preSharedKey(passcode: String) -> Data {
        let key = SymmetricKey(data: Data(passcode.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: Data(pskContext.utf8), using: key)
        return Data(code)
    }
}

// MARK: - Frames

nonisolated enum NearbyFrameType: UInt8, Sendable {
    case hello = 1, offer, accept, decline, fileStart, data, fileEnd, done, error
}

nonisolated struct NearbyFrame: Equatable, Sendable {
    var type: NearbyFrameType
    var payload: Data

    init(_ type: NearbyFrameType, _ payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }

    init<T: Encodable>(_ type: NearbyFrameType, message: T) throws {
        self.type = type
        self.payload = try JSONEncoder().encode(message)
    }

    func decode<T: Decodable>(_ kind: T.Type) throws -> T {
        try JSONDecoder().decode(kind, from: payload)
    }
}

nonisolated enum NearbyFrameError: Error, Equatable {
    case payloadTooLarge(Int)
    case unknownType(UInt8)
}

nonisolated enum NearbyFrameCodec {
    static let headerLength = 5

    static func encode(_ frame: NearbyFrame) throws -> Data {
        guard frame.payload.count <= NearbyTransfer.maxPayload else {
            throw NearbyFrameError.payloadTooLarge(frame.payload.count)
        }
        var out = Data(capacity: headerLength + frame.payload.count)
        out.append(frame.type.rawValue)
        var length = UInt32(frame.payload.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(frame.payload)
        return out
    }
}

/// Streaming decoder: feed it whatever chunks the socket hands over, in any split, and it returns
/// each complete frame. A bad header (unknown type, oversized length) throws before the payload is
/// buffered, and leaves the parser failed: the connection must be dropped.
nonisolated struct NearbyFrameParser {
    private var buffer = Data()
    private var failed = false

    init() {}

    var bufferedByteCount: Int { buffer.count }

    mutating func append(_ chunk: Data) throws -> [NearbyFrame] {
        guard !failed else { throw NearbyFrameError.payloadTooLarge(-1) }
        buffer.append(chunk)
        var frames: [NearbyFrame] = []
        while buffer.count >= NearbyFrameCodec.headerLength {
            let base = buffer.startIndex
            let typeByte = buffer[base]
            guard let type = NearbyFrameType(rawValue: typeByte) else {
                failed = true
                throw NearbyFrameError.unknownType(typeByte)
            }
            var length: UInt32 = 0
            for i in 1...4 { length = (length << 8) | UInt32(buffer[base + i]) }
            guard Int(length) <= NearbyTransfer.maxPayload else {
                failed = true
                throw NearbyFrameError.payloadTooLarge(Int(length))
            }
            let total = NearbyFrameCodec.headerLength + Int(length)
            guard buffer.count >= total else { break }
            let payload = Data(buffer[(base + NearbyFrameCodec.headerLength)..<(base + total)])
            frames.append(NearbyFrame(type, payload))
            buffer = Data(buffer[(base + total)...])
        }
        return frames
    }
}

// MARK: - Messages

nonisolated struct NearbyHello: Codable, Equatable, Sendable {
    var protocolVersion: Int
    var accountFingerprint: String
}

nonisolated struct NearbyFileEntry: Codable, Equatable, Sendable {
    var name: String
    var size: Int64
}

nonisolated struct NearbyOffer: Codable, Equatable, Sendable {
    var itemId: String
    var title: String
    var files: [NearbyFileEntry]

    var totalBytes: Int64 { files.reduce(0) { $0 &+ max($1.size, 0) } }
}

nonisolated struct NearbyDecline: Codable, Equatable, Sendable {
    var reason: String
}

nonisolated struct NearbyFileStart: Codable, Equatable, Sendable {
    var name: String
    var size: Int64
}

nonisolated struct NearbyFileEnd: Codable, Equatable, Sendable {
    var sha256: String
}

nonisolated struct NearbyErrorMessage: Codable, Equatable, Sendable {
    var message: String
}

// MARK: - Receiver-side validation

nonisolated enum NearbyValidation {
    /// What the receiver tells the sender, and the user, when it says no.
    enum Rejection: Equatable, Sendable {
        case differentAccount
        case unsupportedVersion
        case unsafeName(String)
        case unexpectedFile(String)
        case duplicateFile(String)
        case missingManifest
        case badSize
        case tooManyFiles
        case notEnoughSpace
        case alreadyDownloaded
        case missingItemId

        /// Short user-facing wording; also what travels in the `decline` frame.
        var reason: String {
            switch self {
            case .differentAccount: return "Different account"
            case .unsupportedVersion: return "Update ShelfHead on both devices"
            case .unsafeName, .unexpectedFile, .duplicateFile, .missingManifest, .badSize, .tooManyFiles, .missingItemId:
                return "Unexpected files"
            case .notEnoughSpace: return "Not enough space"
            case .alreadyDownloaded: return "Already on this device"
            }
        }
    }

    /// A single, plain path component: non-empty, not "." or "..", with no separators or NUL.
    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        for scalar in name.unicodeScalars {
            if scalar == "/" || scalar == "\\" || scalar.value == 0 { return false }
        }
        return (name as NSString).lastPathComponent == name
    }

    static let manifestName = "manifest.json"
    static let coverName = "cover.jpg"

    /// The on-disk name `DownloadManager.trackFileURL` gives a track: `track_<index>.<ext>`, the
    /// extension taken from the manifest's original filename, "m4b" when it has none.
    static func trackFileName(index: Int, originalFilename: String) -> String {
        let ext = (originalFilename as NSString).pathExtension.lowercased()
        return "track_\(index).\(ext.isEmpty ? "m4b" : ext)"
    }

    /// `track_<digits>.<short alphanumeric extension>`, which also covers the legacy `.audio` files.
    static func isTrackFileName(_ name: String) -> Bool {
        guard name.hasPrefix("track_"), isSafeFileName(name) else { return false }
        let rest = name.dropFirst("track_".count)
        guard let dot = rest.firstIndex(of: ".") else { return false }
        let digits = rest[rest.startIndex..<dot]
        let ext = rest[rest.index(after: dot)...]
        return !digits.isEmpty && digits.count <= 6 && digits.allSatisfy({ $0.isASCII && $0.isNumber })
            && !ext.isEmpty && ext.count <= 8 && ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    static func isExpectedFileName(_ name: String) -> Bool {
        name == manifestName || name == coverName || isTrackFileName(name)
    }

    /// Whether `available` bytes of free space can take `total` bytes and still leave the margin.
    static func hasRoom(total: Int64, available: Int64?, margin: Int64 = NearbyTransfer.freeSpaceMargin) -> Bool {
        guard let available else { return true }   // unknown capacity: let the write itself fail
        let (needed, overflow) = total.addingReportingOverflow(margin)
        return !overflow && available >= needed
    }

    /// The hello check: same protocol version and same account.
    static func validateHello(_ hello: NearbyHello, ownFingerprint: String) -> Rejection? {
        guard hello.protocolVersion == NearbyTransfer.protocolVersion else { return .unsupportedVersion }
        guard hello.accountFingerprint == ownFingerprint else { return .differentAccount }
        return nil
    }

    /// The offer check. `nil` means accept.
    static func validateOffer(_ offer: NearbyOffer, alreadyDownloaded: Bool, availableBytes: Int64?) -> Rejection? {
        guard !offer.itemId.isEmpty else { return .missingItemId }
        guard !offer.files.isEmpty, offer.files.count <= NearbyTransfer.maxFiles else { return .tooManyFiles }
        var seen = Set<String>()
        var total: Int64 = 0
        for file in offer.files {
            guard isSafeFileName(file.name) else { return .unsafeName(file.name) }
            guard isExpectedFileName(file.name) else { return .unexpectedFile(file.name) }
            guard seen.insert(file.name).inserted else { return .duplicateFile(file.name) }
            guard file.size >= 0, file.size <= NearbyTransfer.maxFileBytes else { return .badSize }
            total += file.size
        }
        guard seen.contains(manifestName) else { return .missingManifest }
        if alreadyDownloaded { return .alreadyDownloaded }
        guard hasRoom(total: total, available: availableBytes) else { return .notEnoughSpace }
        return nil
    }

    /// After the manifest has arrived: the received file names must be exactly the manifest, the
    /// optional cover, and one file per manifest track. Returns the first name that doesn't belong,
    /// or a missing track's expected name, as a rejection.
    static func validateReceivedFiles(_ names: Set<String>, trackFileNames: [String]) -> Rejection? {
        let expected = Set(trackFileNames).union([manifestName, coverName])
        if let stray = names.subtracting(expected).sorted().first { return .unexpectedFile(stray) }
        if let missing = Set(trackFileNames).subtracting(names).sorted().first { return .unexpectedFile(missing) }
        return nil
    }

    /// Whether what was received for one file matches what `fileStart`/`fileEnd` announced.
    static func fileMatches(announcedSize: Int64, receivedBytes: Int64, announcedSHA256: String, computedSHA256: String) -> Bool {
        announcedSize == receivedBytes && announcedSHA256.lowercased() == computedSHA256.lowercased()
    }
}
