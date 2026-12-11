import XCTest
import Network
@testable import ShelfHead

/// Batch 500: the pure half of nearby transfer (framing, messages, receiver-side validation).
final class Batch500NearbyTransferTests: XCTestCase {

    // MARK: Framing

    func testEncodeDecodeRoundTrip() throws {
        let frame = try NearbyFrame(.offer, message: NearbyOffer(itemId: "abc", title: "T", files: [NearbyFileEntry(name: "manifest.json", size: 12)]))
        let bytes = try NearbyFrameCodec.encode(frame)
        XCTAssertEqual(bytes[0], NearbyFrameType.offer.rawValue)
        XCTAssertEqual(Array(bytes[1...4]), [0, 0] + withUnsafeBytes(of: UInt16(frame.payload.count).bigEndian, Array.init))
        var parser = NearbyFrameParser()
        let frames = try parser.append(bytes)
        XCTAssertEqual(frames, [frame])
        XCTAssertEqual(try frames[0].decode(NearbyOffer.self).itemId, "abc")
        XCTAssertEqual(parser.bufferedByteCount, 0)
    }

    func testEmptyPayloadFrame() throws {
        var parser = NearbyFrameParser()
        XCTAssertEqual(try parser.append(NearbyFrameCodec.encode(NearbyFrame(.done))), [NearbyFrame(.done)])
    }

    func testParserByteByByte() throws {
        let frames = [NearbyFrame(.data, Data((0..<300).map { UInt8($0 % 256) })), NearbyFrame(.accept), NearbyFrame(.data, Data([1, 2, 3]))]
        let stream = try frames.reduce(Data()) { $0 + (try NearbyFrameCodec.encode($1)) }
        var parser = NearbyFrameParser()
        var out: [NearbyFrame] = []
        for byte in stream { out += try parser.append(Data([byte])) }
        XCTAssertEqual(out, frames)
    }

    func testParserArbitrarySplitsAndCoalescedFrames() throws {
        let frames = (0..<20).map { NearbyFrame(.data, Data(repeating: UInt8($0), count: $0 * 37)) }
        let stream = try frames.reduce(Data()) { $0 + (try NearbyFrameCodec.encode($1)) }
        for size in [1, 2, 5, 7, 64, 999, stream.count] {
            var parser = NearbyFrameParser()
            var out: [NearbyFrame] = []
            var offset = 0
            while offset < stream.count {
                let end = min(offset + size, stream.count)
                out += try parser.append(stream.subdata(in: offset..<end))
                offset = end
            }
            XCTAssertEqual(out, frames, "chunk size \(size)")
        }
    }

    func testParserKeepsPartialFrameBuffered() throws {
        let bytes = try NearbyFrameCodec.encode(NearbyFrame(.data, Data(repeating: 9, count: 10)))
        var parser = NearbyFrameParser()
        XCTAssertTrue(try parser.append(bytes.prefix(8)).isEmpty)
        XCTAssertEqual(parser.bufferedByteCount, 8)
        XCTAssertEqual(try parser.append(bytes.dropFirst(8)).count, 1)
    }

    func testOversizedLengthRejectedBeforeBuffering() {
        var header = Data([NearbyFrameType.data.rawValue])
        var length = UInt32(NearbyTransfer.maxPayload + 1).bigEndian
        withUnsafeBytes(of: &length) { header.append(contentsOf: $0) }
        var parser = NearbyFrameParser()
        XCTAssertThrowsError(try parser.append(header)) {
            XCTAssertEqual($0 as? NearbyFrameError, .payloadTooLarge(NearbyTransfer.maxPayload + 1))
        }
        XCTAssertThrowsError(try parser.append(Data([0])))   // stays failed
    }

    func testMaxPayloadAcceptedAndEncodeRejectsOversize() throws {
        let ok = NearbyFrame(.data, Data(count: NearbyTransfer.maxPayload))
        var parser = NearbyFrameParser()
        XCTAssertEqual(try parser.append(NearbyFrameCodec.encode(ok)).count, 1)
        XCTAssertThrowsError(try NearbyFrameCodec.encode(NearbyFrame(.data, Data(count: NearbyTransfer.maxPayload + 1))))
    }

    func testChunkSizeFitsInAFrame() {
        XCTAssertLessThanOrEqual(NearbyTransfer.chunkSize, NearbyTransfer.maxPayload)
    }

    func testUnknownTypeRejected() {
        var parser = NearbyFrameParser()
        XCTAssertThrowsError(try parser.append(Data([200, 0, 0, 0, 0]))) {
            XCTAssertEqual($0 as? NearbyFrameError, .unknownType(200))
        }
    }

    // MARK: Fingerprint, passcode, key

    func testFingerprintStableAndDoesNotLeakScope() {
        let scope = DownloadPaths.scopeKey(serverURL: "https://abs.example.com", accountId: "local-uuid-1")
        let a = NearbyTransfer.accountFingerprint(serverUserId: "usr_abc123", scopeKey: scope)
        XCTAssertEqual(a, NearbyTransfer.accountFingerprint(serverUserId: "usr_abc123", scopeKey: scope))
        XCTAssertEqual(a.count, 16)
        XCTAssertTrue(a.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        XCTAssertFalse(scope.contains(a)); XCTAssertFalse(a.contains("example")); XCTAssertFalse(a.contains("abc123"))
        XCTAssertNotEqual(a, NearbyTransfer.accountFingerprint(serverUserId: "usr_other", scopeKey: scope))
        // Batch 509: two devices hold different local account ids (so different scope keys),
        // and may reach the server by different addresses. The tag must still match.
        let otherDevice = DownloadPaths.scopeKey(serverURL: "http://192.168.1.20:13378", accountId: "local-uuid-2")
        XCTAssertNotEqual(scope, otherDevice)
        XCTAssertEqual(a, NearbyTransfer.accountFingerprint(serverUserId: " usr_abc123 ", scopeKey: otherDevice))
        // With no stored user id the tag is device-local, so it matches nothing elsewhere.
        XCTAssertNotEqual(NearbyTransfer.accountFingerprint(serverUserId: nil, scopeKey: scope),
                          NearbyTransfer.accountFingerprint(serverUserId: "", scopeKey: otherDevice))
        // Known SHA-256 of "abc".
        XCTAssertEqual(NearbyTransfer.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testPasscodeShapeAndKey() {
        for _ in 0..<50 { XCTAssertTrue(NearbyTransfer.isValidPasscode(NearbyTransfer.generatePasscode())) }
        XCTAssertTrue(NearbyTransfer.isValidPasscode("000123"))
        for bad in ["12345", "1234567", "12a456", "", "١٢٣٤٥٦"] { XCTAssertFalse(NearbyTransfer.isValidPasscode(bad), bad) }
        XCTAssertEqual(NearbyTransfer.preSharedKey(passcode: "123456"), NearbyTransfer.preSharedKey(passcode: "123456"))
        XCTAssertNotEqual(NearbyTransfer.preSharedKey(passcode: "123456"), NearbyTransfer.preSharedKey(passcode: "123457"))
        XCTAssertEqual(NearbyTransfer.preSharedKey(passcode: "123456").count, 32)
    }

    // MARK: Filenames

    func testSafeFileNames() {
        for good in ["manifest.json", "cover.jpg", "track_0.m4b", "a b.txt"] { XCTAssertTrue(NearbyValidation.isSafeFileName(good), good) }
        for bad in ["", ".", "..", "../x", "a/b", "a\\b", "/etc/passwd", "a\u{0}b", "x/", "..\\x"] { XCTAssertFalse(NearbyValidation.isSafeFileName(bad), bad) }
    }

    func testExpectedFileNames() {
        for good in ["manifest.json", "cover.jpg", "track_0.m4b", "track_12.mp3", "track_3.audio"] {
            XCTAssertTrue(NearbyValidation.isExpectedFileName(good), good)
        }
        for bad in ["evil.sh", "track_.m4b", "track_a.m4b", "track_1", "track_1.m4b/../x", "Manifest.json", "cover.png", "track_1.", ".hidden", "track_1.m4b.sh!"] {
            XCTAssertFalse(NearbyValidation.isExpectedFileName(bad), bad)
        }
    }

    func testTrackFileNameMatchesDownloadManagerConvention() {
        XCTAssertEqual(NearbyValidation.trackFileName(index: 3, originalFilename: "Part 3.MP3"), "track_3.mp3")
        XCTAssertEqual(NearbyValidation.trackFileName(index: 0, originalFilename: "noext"), "track_0.m4b")
    }

    // MARK: Hello and offer

    private func offer(_ files: [(String, Int64)], id: String = "item") -> NearbyOffer {
        NearbyOffer(itemId: id, title: "T", files: files.map { NearbyFileEntry(name: $0.0, size: $0.1) })
    }

    func testHelloChecks() {
        let own = "aaaaaaaaaaaaaaaa"
        XCTAssertNil(NearbyValidation.validateHello(NearbyHello(protocolVersion: 1, accountFingerprint: own), ownFingerprint: own))
        XCTAssertEqual(NearbyValidation.validateHello(NearbyHello(protocolVersion: 1, accountFingerprint: "bbbbbbbbbbbbbbbb"), ownFingerprint: own), .differentAccount)
        XCTAssertEqual(NearbyValidation.validateHello(NearbyHello(protocolVersion: 99, accountFingerprint: own), ownFingerprint: own), .unsupportedVersion)
    }

    func testOfferAccepted() {
        let o = offer([("manifest.json", 10), ("cover.jpg", 5), ("track_0.m4b", 1000)])
        XCTAssertNil(NearbyValidation.validateOffer(o, alreadyDownloaded: false, availableBytes: 1_000_000_000))
        XCTAssertEqual(o.totalBytes, 1015)
    }

    func testOfferRejections() {
        let free: Int64 = 1_000_000_000
        func check(_ o: NearbyOffer, downloaded: Bool = false, space: Int64? = free) -> NearbyValidation.Rejection? {
            NearbyValidation.validateOffer(o, alreadyDownloaded: downloaded, availableBytes: space)
        }
        XCTAssertEqual(check(offer([("manifest.json", 1), ("../evil", 1)])), .unsafeName("../evil"))
        XCTAssertEqual(check(offer([("manifest.json", 1), ("a/b", 1)])), .unsafeName("a/b"))
        XCTAssertEqual(check(offer([("manifest.json", 1), ("..", 1)])), .unsafeName(".."))
        XCTAssertEqual(check(offer([("manifest.json", 1), ("run.sh", 1)])), .unexpectedFile("run.sh"))
        XCTAssertEqual(check(offer([("manifest.json", 1), ("manifest.json", 1)])), .duplicateFile("manifest.json"))
        XCTAssertEqual(check(offer([("track_0.m4b", 1)])), .missingManifest)
        XCTAssertEqual(check(offer([])), .tooManyFiles)
        XCTAssertEqual(check(offer([("manifest.json", -1)])), .badSize)
        XCTAssertEqual(check(offer([("manifest.json", Int64.max)])), .badSize)
        XCTAssertEqual(check(offer([("manifest.json", 1)], id: "")), .missingItemId)
        XCTAssertEqual(check(offer([("manifest.json", 1)]), downloaded: true), .alreadyDownloaded)
        XCTAssertEqual(NearbyValidation.Rejection.alreadyDownloaded.reason, "Already on this device")
        // Space: needs total + margin.
        let big = offer([("manifest.json", 1), ("track_0.m4b", 500_000_000)])
        XCTAssertEqual(check(big, space: 500_000_000), .notEnoughSpace)
        XCTAssertEqual(check(big, space: 500_000_001 + NearbyTransfer.freeSpaceMargin - 1), .notEnoughSpace)
        XCTAssertNil(check(big, space: 500_000_001 + NearbyTransfer.freeSpaceMargin))
        XCTAssertNil(check(big, space: nil))
    }

    func testHasRoomOverflowSafe() {
        XCTAssertFalse(NearbyValidation.hasRoom(total: Int64.max, available: Int64.max))
    }

    func testReceivedFileSetMustMatchManifest() {
        let tracks = ["track_0.m4b", "track_1.m4b"]
        XCTAssertNil(NearbyValidation.validateReceivedFiles(["manifest.json", "cover.jpg", "track_0.m4b", "track_1.m4b"], trackFileNames: tracks))
        XCTAssertNil(NearbyValidation.validateReceivedFiles(["manifest.json", "track_0.m4b", "track_1.m4b"], trackFileNames: tracks))
        XCTAssertEqual(NearbyValidation.validateReceivedFiles(["manifest.json", "track_0.m4b", "track_1.m4b", "track_2.m4b"], trackFileNames: tracks), .unexpectedFile("track_2.m4b"))
        XCTAssertEqual(NearbyValidation.validateReceivedFiles(["manifest.json", "track_0.m4b"], trackFileNames: tracks), .unexpectedFile("track_1.m4b"))
    }

    func testFileMatchChecksSizeAndSHA() {
        let hash = NearbyTransfer.sha256Hex(Data("hello".utf8))
        XCTAssertTrue(NearbyValidation.fileMatches(announcedSize: 5, receivedBytes: 5, announcedSHA256: hash, computedSHA256: hash.uppercased()))
        XCTAssertFalse(NearbyValidation.fileMatches(announcedSize: 5, receivedBytes: 4, announcedSHA256: hash, computedSHA256: hash))
        XCTAssertFalse(NearbyValidation.fileMatches(announcedSize: 5, receivedBytes: 5, announcedSHA256: hash, computedSHA256: NearbyTransfer.sha256Hex(Data("hellp".utf8))))
    }

    func testServiceTypeMatchesInfoPlist() {
        XCTAssertEqual(NearbyTransfer.serviceType, "_shelfhead-xfer._tcp")
        let services = Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
        XCTAssertTrue(services?.contains(NearbyTransfer.serviceType) ?? true)
    }
}

/// Loopback: a receiver engine and a sender engine talking over TLS-PSK on 127.0.0.1 inside the
/// test process. Needs no second device; does not exercise Bonjour discovery or peer-to-peer Wi-Fi.
final class Batch500NearbyLoopbackTests: XCTestCase {
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock(); private var value: T
        init(_ v: T) { value = v }
        func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
        func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    }

    private func makeFiles() throws -> (dir: URL, urls: [URL]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("loopback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (name, size) in [("manifest.json", 200), ("cover.jpg", 5_000), ("track_0.m4b", 3 * 1024 * 1024 + 17)] {
            let url = dir.appendingPathComponent(name)
            try Data((0..<size).map { _ in UInt8.random(in: 0...255) }).write(to: url)
            urls.append(url)
        }
        return (dir, urls)
    }

    private func startReceiver(code: String, fingerprint: String, adopted: Box<[String: Data]>, adoptedId: Box<String?>,
                               events: Box<[String]>, onPort: @escaping @Sendable (UInt16) -> Void,
                               onFinish: @escaping @Sendable () -> Void) -> NearbyReceiverEngine {
        let hooks = NearbyReceiverEngine.Hooks(
            check: { _ in (false, 10_000_000_000) },
            adopt: { itemId, staging in
                var copy: [String: Data] = [:]
                for name in (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? [] {
                    copy[name] = try? Data(contentsOf: staging.appendingPathComponent(name))
                }
                adopted.set(copy); adoptedId.set(itemId)
                try? FileManager.default.removeItem(at: staging)
                return nil
            })
        let engine = NearbyReceiverEngine(passcode: code, fingerprint: fingerprint, deviceName: "Loopback", hooks: hooks) { event in
            switch event {
            case .listening(let port): onPort(port)
            case .finished: events.set(events.get() + ["finished"]); onFinish()
            case .failed(let m): events.set(events.get() + ["failed:\(m)"])
            case .declined(let r): events.set(events.get() + ["declined:\(r)"])
            default: break
            }
        }
        engine.start()
        return engine
    }

    func testTransferOverLoopbackMatchesBytes() throws {
        let (dir, urls) = try makeFiles()
        defer { try? FileManager.default.removeItem(at: dir) }
        let adopted = Box<[String: Data]>([:]), adoptedId = Box<String?>(nil), events = Box<[String]>([])
        let port = Box<UInt16>(0)
        let listening = expectation(description: "listening")
        let received = expectation(description: "received")
        let sent = expectation(description: "sent")
        let receiver = startReceiver(code: "424242", fingerprint: "fp1", adopted: adopted, adoptedId: adoptedId, events: events,
                                     onPort: { port.set($0); listening.fulfill() }, onFinish: { received.fulfill() })
        defer { receiver.stop() }
        wait(for: [listening], timeout: 10)
        XCTAssertNotEqual(port.get(), 0)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port.get())!)
        let result = Box<String>("")
        let sender = NearbySenderEngine(endpoint: endpoint, passcode: "424242", fingerprint: "fp1", itemId: "book-1", title: "T", files: urls) { event in
            switch event {
            case .finished: result.set("finished"); sent.fulfill()
            case .failed(let f): result.set("failed:\(f)"); sent.fulfill()
            case .declined(let r): result.set("declined:\(r)"); sent.fulfill()
            case .progress: break
            }
        }
        sender.start()
        wait(for: [received, sent], timeout: 30)
        XCTAssertEqual(result.get(), "finished")
        XCTAssertEqual(adoptedId.get(), "book-1")
        for url in urls {
            XCTAssertEqual(adopted.get()[url.lastPathComponent], try Data(contentsOf: url), url.lastPathComponent)
        }
    }

    func testWrongCodeIsRefused() throws {
        let (dir, urls) = try makeFiles()
        defer { try? FileManager.default.removeItem(at: dir) }
        let adopted = Box<[String: Data]>([:]), adoptedId = Box<String?>(nil), events = Box<[String]>([])
        let port = Box<UInt16>(0)
        let listening = expectation(description: "listening")
        let receiver = startReceiver(code: "111111", fingerprint: "fp1", adopted: adopted, adoptedId: adoptedId, events: events,
                                     onPort: { port.set($0); listening.fulfill() }, onFinish: {})
        defer { receiver.stop() }
        wait(for: [listening], timeout: 10)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port.get())!)
        let done = expectation(description: "sender ended")
        let result = Box<String>("")
        let sender = NearbySenderEngine(endpoint: endpoint, passcode: "222222", fingerprint: "fp1", itemId: "book-1", title: "T", files: urls) { event in
            if case .failed(let f) = event { result.set("\(f)") } else { result.set("other") }
            done.fulfill()
        }
        sender.start()
        wait(for: [done], timeout: 30)
        XCTAssertEqual(result.get(), "wrongCode")
        XCTAssertNil(adoptedId.get())
    }

    func testDifferentAccountIsDeclined() throws {
        let (dir, urls) = try makeFiles()
        defer { try? FileManager.default.removeItem(at: dir) }
        let adopted = Box<[String: Data]>([:]), adoptedId = Box<String?>(nil), events = Box<[String]>([])
        let port = Box<UInt16>(0)
        let listening = expectation(description: "listening")
        let receiver = startReceiver(code: "333333", fingerprint: "fpA", adopted: adopted, adoptedId: adoptedId, events: events,
                                     onPort: { port.set($0); listening.fulfill() }, onFinish: {})
        defer { receiver.stop() }
        wait(for: [listening], timeout: 10)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port.get())!)
        let done = expectation(description: "sender ended")
        let result = Box<String>("")
        let sender = NearbySenderEngine(endpoint: endpoint, passcode: "333333", fingerprint: "fpB", itemId: "book-1", title: "T", files: urls) { event in
            switch event {
            case .declined(let r): result.set("declined:\(r)")
            case .failed(let f): result.set("failed:\(f)")
            default: result.set("other")
            }
            done.fulfill()
        }
        sender.start()
        wait(for: [done], timeout: 30)
        // The receiver drops a mismatched hello; the sender sees a decline or a closed connection.
        XCTAssertTrue(result.get() == "declined:Different account" || result.get().hasPrefix("failed:"), result.get())
        XCTAssertNil(adoptedId.get())
    }
}
