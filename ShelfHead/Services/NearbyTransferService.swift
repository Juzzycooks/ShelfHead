import Foundation
import Network
import Security
import CryptoKit
import Observation
import UIKit

// MARK: - Nearby transfer engine (Batch 500)
//
// Sends a finished download from this device to another one signed in to the same account, over
// the local network, with no server traffic. The pure half (framing, messages, validation) is in
// `NearbyTransferProtocol.swift`; this file owns the sockets and the observable state the sheet
// reads.
//
// Transport: Network.framework's classic API (`NWListener`, `NWBrowser`, `NWConnection`, iOS 12/13+),
// Bonjour type `_shelfhead-xfer._tcp`, `includePeerToPeer`. Security follows Apple's "Building a
// custom peer-to-peer protocol" sample: TLS 1.2 with a pre-shared key derived from a six-digit code
// the receiver shows and the sender types. A wrong code fails the TLS handshake.
//
// The engines are `nonisolated` classes that do all their work on one private serial queue and
// report back through `@Sendable` callbacks; the `@Observable @MainActor` models below hop to the
// main actor for state. Files move in 256 KiB chunks, never whole.

/// Why a send ended without the book arriving.
nonisolated enum NearbySendFailure: Equatable, Sendable {
    case wrongCode
    case cannotConnect
    case connectionLost
    case fileUnreadable
    case remote(String)
}

// MARK: - Connection parameters

nonisolated enum NearbyTransferNetwork {
    /// kDNSServiceErr_PolicyDenied: Local Network access was refused in Settings.
    static let dnsPolicyDenied: Int32 = -65570

    /// TLS 1.2 + PSK (`TLS_PSK_WITH_AES_128_GCM_SHA256`) over TCP, peer-to-peer allowed.
    static func parameters(passcode: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let psk = NearbyTransfer.preSharedKey(passcode: passcode)
        let identity = Data(NearbyTransfer.pskIdentity.utf8)
        let pskData = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identityData = identity.withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions,
                                                pskData as __DispatchData,
                                                identityData as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions,
                                                    tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }

    static func isPermissionDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == dnsPolicyDenied }
        return false
    }

    static func sendFrame(_ frame: NearbyFrame, on connection: NWConnection,
                          completion: @escaping @Sendable (Bool) -> Void) {
        guard let data = try? NearbyFrameCodec.encode(frame) else { completion(false); return }
        connection.send(content: data, contentContext: .defaultMessage, isComplete: false,
                        completion: .contentProcessed { error in completion(error == nil) })
    }
}

// MARK: - Receiving

nonisolated final class NearbyReceiverEngine: @unchecked Sendable {
    enum Event: Sendable {
        case listening(port: UInt16)
        case listenFailed(message: String, permissionDenied: Bool)
        case peerConnected
        case receiving(title: String, received: Int64, total: Int64)
        case finished(title: String)
        case failed(String)
        case declined(String)
        /// Too many connections failed their handshake: the caller should issue a fresh code.
        case tooManyBadAttempts
    }

    struct Hooks: Sendable {
        /// (itemId) -> (already downloaded, free bytes)
        var check: @Sendable (String) async -> (alreadyDownloaded: Bool, availableBytes: Int64?)
        /// (itemId, staging directory) -> nil on success, else a short reason.
        var adopt: @Sendable (String, URL) async -> String?
    }

    private static let maxBadAttempts = 5
    private static let idleTimeout: TimeInterval = 45

    private let queue = DispatchQueue(label: "com.shelfhead.nearby.receive")
    private let passcode: String
    private let fingerprint: String
    private let deviceName: String
    private let hooks: Hooks
    private let onEvent: @Sendable (Event) -> Void

    private var listener: NWListener?
    private var connection: NWConnection?
    private var stopped = false
    private var badAttempts = 0

    // Per-connection state (queue only).
    private var parser = NearbyFrameParser()
    private var pending: [NearbyFrame] = []
    private var blocked = false
    private var sawHello = false
    private var offer: NearbyOffer?
    private var accepted = false
    private var receivedNames = Set<String>()
    private var current: NearbyFileStart?
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var currentBytes: Int64 = 0
    private var totalReceived: Int64 = 0
    private var staging: URL?
    private var idleToken = 0

    init(passcode: String, fingerprint: String, deviceName: String, hooks: Hooks,
         onEvent: @escaping @Sendable (Event) -> Void) {
        self.passcode = passcode
        self.fingerprint = fingerprint
        self.deviceName = deviceName
        self.hooks = hooks
        self.onEvent = onEvent
    }

    func start() {
        queue.async { [self] in
            Self.sweepStaleStaging()
            do {
                let listener = try NWListener(using: NearbyTransferNetwork.parameters(passcode: passcode))
                listener.service = NWListener.Service(
                    name: deviceName, type: NearbyTransfer.serviceType, domain: nil,
                    txtRecord: NWTXTRecord([NearbyTransfer.txtFingerprintKey: fingerprint]))
                listener.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready:
                        onEvent(.listening(port: listener.port?.rawValue ?? 0))
                    case .failed(let error):
                        ShelfLog.error(.network, "Nearby receive: listener failed: \(error)")
                        onEvent(.listenFailed(message: error.localizedDescription,
                                              permissionDenied: NearbyTransferNetwork.isPermissionDenied(error)))
                    case .waiting(let error):
                        if NearbyTransferNetwork.isPermissionDenied(error) {
                            onEvent(.listenFailed(message: error.localizedDescription, permissionDenied: true))
                        }
                    default: break
                    }
                }
                listener.newConnectionHandler = { [self] connection in accept(connection) }
                self.listener = listener
                listener.start(queue: queue)
            } catch {
                onEvent(.listenFailed(message: error.localizedDescription, permissionDenied: false))
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            listener?.cancel(); listener = nil
            dropConnection(removeStaging: true)
        }
    }

    // MARK: Connection lifecycle (queue)

    private func accept(_ new: NWConnection) {
        guard !stopped, connection == nil else { new.cancel(); return }   // one book at a time
        connection = new
        resetConnectionState()
        new.stateUpdateHandler = { [weak self, weak new] state in
            guard let self, let new, self.connection === new else { return }
            switch state {
            case .ready:
                self.onEvent(.peerConnected)
                self.armIdleTimer()
                self.receiveNext()
            case .failed, .cancelled:
                if !self.sawHello { self.noteBadAttempt() }
                else if !self.finishedCleanly { self.fail("The connection was lost.", notifyPeer: false) }
                else { self.dropConnection(removeStaging: false) }
            default: break
            }
        }
        new.start(queue: queue)
        armIdleTimer()
    }

    private var finishedCleanly = false

    private func resetConnectionState() {
        parser = NearbyFrameParser(); pending = []; blocked = false; sawHello = false
        offer = nil; accepted = false; receivedNames = []; current = nil; handle = nil
        hasher = SHA256(); currentBytes = 0; totalReceived = 0; staging = nil; finishedCleanly = false
    }

    private func noteBadAttempt() {
        dropConnection(removeStaging: true)
        badAttempts += 1
        if badAttempts >= Self.maxBadAttempts { onEvent(.tooManyBadAttempts) }
    }

    private func dropConnection(removeStaging: Bool) {
        idleToken += 1
        try? handle?.close(); handle = nil
        if removeStaging, let staging { try? FileManager.default.removeItem(at: staging) }
        staging = nil
        let old = connection
        connection = nil
        old?.stateUpdateHandler = nil
        old?.cancel()
    }

    private func armIdleTimer() {
        idleToken += 1
        let token = idleToken
        queue.asyncAfter(deadline: .now() + Self.idleTimeout) { [weak self] in
            guard let self, self.idleToken == token, self.connection != nil else { return }
            if self.sawHello { self.fail("The other device stopped responding.", notifyPeer: true) }
            else { self.noteBadAttempt() }
        }
    }

    private func fail(_ message: String, notifyPeer: Bool) {
        guard let connection else { return }
        ShelfLog.info(.network, "Nearby receive: failed: \(message)")
        if notifyPeer, let frame = try? NearbyFrame(.error, message: NearbyErrorMessage(message: message)) {
            NearbyTransferNetwork.sendFrame(frame, on: connection) { _ in }
        }
        onEvent(.failed(message))
        dropConnection(removeStaging: true)
    }

    // MARK: Receive loop (queue)

    private func receiveNext() {
        guard let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: NearbyTransfer.chunkSize + 64) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.connection === connection else { return }
            if let data, !data.isEmpty {
                self.armIdleTimer()
                do {
                    self.pending.append(contentsOf: try self.parser.append(data))
                } catch {
                    self.fail("The other device sent something unexpected.", notifyPeer: true)
                    return
                }
            }
            if error != nil || isComplete {
                if !self.sawHello { self.noteBadAttempt() }
                else if !self.finishedCleanly { self.fail("The connection was lost.", notifyPeer: false) }
                return
            }
            self.drain()
        }
    }

    private func drain() {
        while !blocked, !pending.isEmpty {
            let frame = pending.removeFirst()
            guard handleFrame(frame) else { return }
        }
        if !blocked, connection != nil { receiveNext() }
    }

    /// Returns false when the connection was torn down.
    private func handleFrame(_ frame: NearbyFrame) -> Bool {
        guard let connection else { return false }
        switch frame.type {
        case .hello:
            guard !sawHello, let hello = try? frame.decode(NearbyHello.self) else {
                fail("The other device sent something unexpected.", notifyPeer: true); return false
            }
            if let rejection = NearbyValidation.validateHello(hello, ownFingerprint: fingerprint) {
                decline(rejection); return false
            }
            sawHello = true
            if let reply = try? NearbyFrame(.hello, message: NearbyHello(protocolVersion: NearbyTransfer.protocolVersion,
                                                                          accountFingerprint: fingerprint)) {
                NearbyTransferNetwork.sendFrame(reply, on: connection) { _ in }
            }
        case .offer:
            guard sawHello, offer == nil, let incoming = try? frame.decode(NearbyOffer.self) else {
                fail("The other device sent something unexpected.", notifyPeer: true); return false
            }
            blocked = true
            Task { [hooks] in
                let state = await hooks.check(incoming.itemId)
                self.queue.async { self.finishOffer(incoming, state.alreadyDownloaded, state.availableBytes) }
            }
        case .fileStart:
            guard accepted, current == nil, let offer, let start = try? frame.decode(NearbyFileStart.self),
                  let entry = offer.files.first(where: { $0.name == start.name }), entry.size == start.size,
                  !receivedNames.contains(start.name), let staging else {
                fail("The other device sent something unexpected.", notifyPeer: true); return false
            }
            let url = staging.appendingPathComponent(start.name)
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let opened = try? FileHandle(forWritingTo: url) else {
                fail("Couldn\u{2019}t save the files on this device.", notifyPeer: true); return false
            }
            handle = opened; current = start; hasher = SHA256(); currentBytes = 0
        case .data:
            guard let current, let handle else {
                fail("The other device sent something unexpected.", notifyPeer: true); return false
            }
            currentBytes += Int64(frame.payload.count)
            guard currentBytes <= current.size else {
                fail("The other device sent something unexpected.", notifyPeer: true); return false
            }
            do { try handle.write(contentsOf: frame.payload) } catch {
                fail("Couldn\u{2019}t save the files on this device.", notifyPeer: true); return false
            }
            hasher.update(data: frame.payload)
            totalReceived += Int64(frame.payload.count)
            if let offer { onEvent(.receiving(title: offer.title, received: totalReceived, total: offer.totalBytes)) }
        case .fileEnd:
            guard let current, let end = try? frame.decode(NearbyFileEnd.self) else {
                fail("The other device sent something unexpected.", notifyPeer: true); return false
            }
            try? handle?.close(); handle = nil
            let computed = NearbyTransfer.hex(hasher.finalize())
            guard NearbyValidation.fileMatches(announcedSize: current.size, receivedBytes: currentBytes,
                                               announcedSHA256: end.sha256, computedSHA256: computed) else {
                fail("A file didn\u{2019}t arrive intact.", notifyPeer: true); return false
            }
            receivedNames.insert(current.name)
            self.current = nil
            if let offer, receivedNames.count == offer.files.count { return completeTransfer(offer) }
        case .accept, .decline, .done, .error:
            fail("The other device sent something unexpected.", notifyPeer: true); return false
        }
        return true
    }

    private func finishOffer(_ incoming: NearbyOffer, _ alreadyDownloaded: Bool, _ available: Int64?) {
        blocked = false
        guard let connection else { return }
        if let rejection = NearbyValidation.validateOffer(incoming, alreadyDownloaded: alreadyDownloaded,
                                                          availableBytes: available) {
            decline(rejection); return
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NearbyTransfer-\(UUID().uuidString)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            fail("Couldn\u{2019}t save the files on this device.", notifyPeer: true); return
        }
        staging = dir
        offer = incoming
        accepted = true
        NearbyTransferNetwork.sendFrame(NearbyFrame(.accept), on: connection) { _ in }
        onEvent(.receiving(title: incoming.title, received: 0, total: incoming.totalBytes))
        drain()
    }

    private func decline(_ rejection: NearbyValidation.Rejection) {
        guard let connection else { return }
        ShelfLog.info(.network, "Nearby receive: declined (\(rejection.reason))")
        if let frame = try? NearbyFrame(.decline, message: NearbyDecline(reason: rejection.reason)) {
            NearbyTransferNetwork.sendFrame(frame, on: connection) { _ in }
        }
        onEvent(.declined(rejection.reason))
        // Let the decline frame leave before the socket closes.
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self, weak connection] in
            guard let self, self.connection === connection else { return }
            self.dropConnection(removeStaging: true)
        }
    }

    /// Every offered file is in. Adopt on the main actor, then tell the sender.
    private func completeTransfer(_ offer: NearbyOffer) -> Bool {
        guard let staging else { return false }
        blocked = true
        Task { [hooks] in
            let failure = await hooks.adopt(offer.itemId, staging)
            self.queue.async {
                self.blocked = false
                guard let connection = self.connection else { return }
                if let failure {
                    self.fail(failure, notifyPeer: true)
                } else {
                    self.finishedCleanly = true
                    self.staging = nil   // moved into the downloads
                    self.onEvent(.finished(title: offer.title))
                    NearbyTransferNetwork.sendFrame(NearbyFrame(.done), on: connection) { _ in
                        self.queue.asyncAfter(deadline: .now() + 0.3) {
                            guard self.connection === connection else { return }
                            self.dropConnection(removeStaging: false)
                        }
                    }
                }
            }
        }
        return false
    }

    /// Staging directories left behind by a crash or a kill mid-transfer.
    private static func sweepStaleStaging() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path) else { return }
        for name in entries where name.hasPrefix("NearbyTransfer-") {
            try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(name))
        }
    }
}

// MARK: - Sending

nonisolated final class NearbySenderEngine: @unchecked Sendable {
    enum Event: Sendable {
        case progress(sent: Int64, total: Int64)
        case declined(String)
        case finished
        case failed(NearbySendFailure)
    }

    private let queue = DispatchQueue(label: "com.shelfhead.nearby.send")
    private let connection: NWConnection
    private let fingerprint: String
    private let itemId: String
    private let title: String
    private let files: [URL]
    private let onEvent: @Sendable (Event) -> Void

    private var parser = NearbyFrameParser()
    private var ended = false
    private var gotHelloReply = false
    private var sizes: [Int64] = []
    private var total: Int64 = 0
    private var sent: Int64 = 0
    private var index = 0
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var lastEmit = Date.distantPast

    init(endpoint: NWEndpoint, passcode: String, fingerprint: String, itemId: String, title: String,
         files: [URL], onEvent: @escaping @Sendable (Event) -> Void) {
        self.connection = NWConnection(to: endpoint, using: NearbyTransferNetwork.parameters(passcode: passcode))
        self.fingerprint = fingerprint
        self.itemId = itemId
        self.title = title
        self.files = files
        self.onEvent = onEvent
    }

    func start() {
        queue.async { [self] in
            connection.stateUpdateHandler = { [self] state in
                guard !ended else { return }
                switch state {
                case .ready:
                    sendHello()
                    receiveNext()
                case .failed(let error):
                    if gotHelloReply { end(.failed(.connectionLost)) }
                    else if case .tls = error { end(.failed(.wrongCode)) }
                    else { end(.failed(.cannotConnect)) }
                case .waiting(let error):
                    ShelfLog.info(.network, "Nearby send: waiting: \(error)")
                    // A failed PSK handshake parks the connection here rather than failing it.
                    if !gotHelloReply, case .tls = error { end(.failed(.wrongCode)) }
                default: break
                }
            }
            connection.start(queue: queue)
            // A wrong code or an unreachable device can leave the handshake pending.
            queue.asyncAfter(deadline: .now() + 20) { [self] in
                if !ended, !gotHelloReply { end(.failed(.cannotConnect)) }
            }
        }
    }

    func cancel() {
        queue.async { [self] in
            guard !ended else { return }
            ended = true
            teardown()
        }
    }

    private func teardown() {
        try? handle?.close(); handle = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func end(_ event: Event) {
        guard !ended else { return }
        ended = true
        teardown()
        onEvent(event)
    }

    private func sendHello() {
        guard let frame = try? NearbyFrame(.hello, message: NearbyHello(protocolVersion: NearbyTransfer.protocolVersion,
                                                                         accountFingerprint: fingerprint)) else { return }
        NearbyTransferNetwork.sendFrame(frame, on: connection) { _ in }
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            guard !ended else { return }
            if let data, !data.isEmpty {
                do {
                    for frame in try parser.append(data) { handle(frame); if ended { return } }
                } catch {
                    end(.failed(.connectionLost)); return
                }
            }
            if error != nil || isComplete {
                if gotHelloReply { end(.failed(.connectionLost)) } else { end(.failed(.wrongCode)) }
                return
            }
            receiveNext()
        }
    }

    private func handle(_ frame: NearbyFrame) {
        switch frame.type {
        case .hello:
            gotHelloReply = true
            sendOffer()
        case .accept:
            beginFile()
        case .decline:
            let reason = (try? frame.decode(NearbyDecline.self))?.reason ?? "Declined"
            end(.declined(reason))
        case .done:
            end(.finished)
        case .error:
            end(.failed(.remote((try? frame.decode(NearbyErrorMessage.self))?.message ?? "The other device reported a problem.")))
        default:
            end(.failed(.connectionLost))
        }
    }

    private func sendOffer() {
        var entries: [NearbyFileEntry] = []
        for url in files {
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber else {
                end(.failed(.fileUnreadable)); return
            }
            entries.append(NearbyFileEntry(name: url.lastPathComponent, size: size.int64Value))
        }
        sizes = entries.map(\.size)
        total = sizes.reduce(0, +)
        guard let frame = try? NearbyFrame(.offer, message: NearbyOffer(itemId: itemId, title: title, files: entries)) else {
            end(.failed(.fileUnreadable)); return
        }
        NearbyTransferNetwork.sendFrame(frame, on: connection) { _ in }
    }

    // MARK: Streaming files

    private func beginFile() {
        guard !ended else { return }
        guard index < files.count else { return }   // all sent; wait for the receiver's `done`
        let url = files[index]
        guard let opened = try? FileHandle(forReadingFrom: url),
              let frame = try? NearbyFrame(.fileStart, message: NearbyFileStart(name: url.lastPathComponent, size: sizes[index])) else {
            end(.failed(.fileUnreadable)); return
        }
        handle = opened
        hasher = SHA256()
        NearbyTransferNetwork.sendFrame(frame, on: connection) { [self] ok in
            queue.async { [self] in if ok { pump() } else { end(.failed(.connectionLost)) } }
        }
    }

    private func pump() {
        guard !ended, let handle else { return }
        let chunk: Data
        do { chunk = try handle.read(upToCount: NearbyTransfer.chunkSize) ?? Data() } catch {
            end(.failed(.fileUnreadable)); return
        }
        if chunk.isEmpty {
            try? handle.close(); self.handle = nil
            let digest = NearbyTransfer.hex(hasher.finalize())
            guard let frame = try? NearbyFrame(.fileEnd, message: NearbyFileEnd(sha256: digest)) else {
                end(.failed(.fileUnreadable)); return
            }
            index += 1
            NearbyTransferNetwork.sendFrame(frame, on: connection) { [self] ok in
                queue.async { [self] in if ok { beginFile() } else { end(.failed(.connectionLost)) } }
            }
            return
        }
        hasher.update(data: chunk)
        NearbyTransferNetwork.sendFrame(NearbyFrame(.data, chunk), on: connection) { [self] ok in
            queue.async { [self] in
                guard ok else { end(.failed(.connectionLost)); return }
                sent += Int64(chunk.count)
                let now = Date()
                if now.timeIntervalSince(lastEmit) > 0.1 {
                    lastEmit = now
                    onEvent(.progress(sent: sent, total: total))
                }
                pump()
            }
        }
    }
}

// MARK: - Discovery

/// A receiver found on the network whose account fingerprint matches ours.
struct NearbyReceiver: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
}

nonisolated final class NearbyBrowserEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shelfhead.nearby.browse")
    private let fingerprint: String
    private let onReceivers: @Sendable ([NearbyReceiver]) -> Void
    private let onPermissionDenied: @Sendable () -> Void
    private var browser: NWBrowser?

    init(fingerprint: String, onReceivers: @escaping @Sendable ([NearbyReceiver]) -> Void,
         onPermissionDenied: @escaping @Sendable () -> Void) {
        self.fingerprint = fingerprint
        self.onReceivers = onReceivers
        self.onPermissionDenied = onPermissionDenied
    }

    func start() {
        queue.async { [self] in
            let parameters = NWParameters()
            parameters.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: NearbyTransfer.serviceType, domain: nil), using: parameters)
            browser.stateUpdateHandler = { [self] state in
                switch state {
                case .failed(let error), .waiting(let error):
                    if NearbyTransferNetwork.isPermissionDenied(error) { onPermissionDenied() }
                default: break
                }
            }
            browser.browseResultsChangedHandler = { [self] results, _ in
                let matching: [NearbyReceiver] = results.compactMap { result in
                    guard case .bonjour(let txt) = result.metadata,
                          txt[NearbyTransfer.txtFingerprintKey] == fingerprint,
                          case .service(let name, _, _, _) = result.endpoint else { return nil }
                    return NearbyReceiver(id: "\(result.endpoint)", name: name, endpoint: result.endpoint)
                }
                onReceivers(matching.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            }
            self.browser = browser
            browser.start(queue: queue)
        }
    }

    func stop() {
        queue.async { [self] in
            browser?.cancel(); browser = nil
        }
    }
}

// MARK: - Observable models

/// What the receive sheet shows.
@Observable @MainActor
final class NearbyReceiveModel {
    enum Phase: Equatable {
        case starting
        case waiting
        case connected
        case receiving(title: String, fraction: Double)
        case failed(String, permissionDenied: Bool)
    }

    private(set) var phase: Phase = .starting
    private(set) var passcode = NearbyTransfer.generatePasscode()
    /// The last book to arrive, and the last decline or failure, until the next one starts.
    private(set) var lastReceivedTitle: String?
    private(set) var notice: String?

    @ObservationIgnored private var engine: NearbyReceiverEngine?
    @ObservationIgnored private var running = false
    /// Batch 509: this account's nearby tag, resolved once when receiving starts.
    @ObservationIgnored private var accountTag: String?

    func start() {
        guard !running else { return }
        let scope = DownloadManager.shared.currentScopeKey()
        guard DownloadManager.isDeletableScopeKey(scope) else {
            phase = .failed(String(localized: "Sign in to a server first."), permissionDenied: false)
            return
        }
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        phase = .starting
        // Batch 509: the account tag comes from the server's user id (Keychain), not the scope.
        Task { @MainActor [weak self] in
            let fingerprint = await NearbyAccountTag.current(scopeKey: scope)
            guard let self, self.running, self.engine == nil else { return }
            self.accountTag = fingerprint
            self.launch(scope: scope, fingerprint: fingerprint)
        }
    }

    func stop() {
        guard running else { return }
        running = false
        engine?.stop(); engine = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func launch(scope: String, fingerprint: String) {
        phase = .starting
        let manager = DownloadManager.shared
        let hooks = NearbyReceiverEngine.Hooks(
            check: { itemId in
                await MainActor.run {
                    (manager.isDownloaded(itemId: itemId) || manager.isDownloading(itemId: itemId),
                     manager.availableCapacityForImportantUsage())
                }
            },
            adopt: { itemId, staging in
                await MainActor.run {
                    do {
                        try manager.adoptTransferredDownload(itemId: itemId, stagingDirectory: staging)
                        return nil
                    } catch let error as DownloadManager.NearbyAdoptError {
                        switch error {
                        case .alreadyDownloaded: return "Already on this device"
                        case .scopeChanged: return "The account changed on the other device."
                        default: return "The files didn\u{2019}t look right."
                        }
                    } catch {
                        return "The files didn\u{2019}t look right."
                    }
                }
            })
        let engine = NearbyReceiverEngine(
            passcode: passcode,
            fingerprint: fingerprint,
            deviceName: UIDevice.current.name,
            hooks: hooks,
            onEvent: { [weak self] event in
                guard let self else { return }
                Task { @MainActor in self.handle(event) }
            })
        self.engine = engine
        engine.start()
    }

    private func handle(_ event: NearbyReceiverEngine.Event) {
        guard running else { return }
        switch event {
        case .listening:
            if phase == .starting { phase = .waiting }
        case .listenFailed(let message, let denied):
            ShelfLog.error(.network, "Nearby receive: \(message)")
            phase = .failed(denied
                            ? String(localized: "ShelfHead needs Local Network access. Turn it on in Settings > Privacy & Security > Local Network.")
                            : String(localized: "Couldn\u{2019}t start. Check that Wi-Fi is on."),
                            permissionDenied: denied)
        case .peerConnected:
            notice = nil
            if phase == .waiting { phase = .connected }
        case .receiving(let title, let received, let total):
            phase = .receiving(title: title, fraction: total > 0 ? min(Double(received) / Double(total), 1) : 0)
        case .finished(let title):
            lastReceivedTitle = title
            notice = nil
            phase = .waiting
            Haptics.success()
        case .failed(let message):
            notice = NearbyWireText.display(message)
            phase = .waiting
        case .declined(let reason):
            notice = NearbyWireText.display(reason)
            phase = .waiting
        case .tooManyBadAttempts:
            // Somebody keeps guessing: swap the code and start over.
            engine?.stop(); engine = nil
            passcode = NearbyTransfer.generatePasscode()
            notice = String(localized: "Too many wrong codes. Here is a new one.")
            // The tag was resolved when receiving started; without one there is nothing running.
            if let accountTag { launch(scope: DownloadManager.shared.currentScopeKey(), fingerprint: accountTag) }
        }
    }
}

/// What the send sheet shows.
@Observable @MainActor
final class NearbySendModel {
    enum Phase: Equatable {
        case choosing
        case sending(fraction: Double)
        case sent
        case failed(String)
    }

    let itemId: String
    let title: String
    private(set) var phase: Phase = .choosing
    private(set) var receivers: [NearbyReceiver] = []
    private(set) var permissionDenied = false

    @ObservationIgnored private var browser: NearbyBrowserEngine?
    @ObservationIgnored private var sender: NearbySenderEngine?

    init(itemId: String, title: String) {
        self.itemId = itemId
        self.title = title
    }

    /// Batch 509: resolved once per sheet from the server's user id (see `NearbyAccountTag`).
    @ObservationIgnored private var fingerprint: String?
    @ObservationIgnored private var wantsBrowsing = false

    func startBrowsing() {
        guard browser == nil, !wantsBrowsing else { return }
        wantsBrowsing = true
        UIApplication.shared.isIdleTimerDisabled = true
        let scope = DownloadManager.shared.currentScopeKey()
        Task { @MainActor [weak self] in
            let tag = await NearbyAccountTag.current(scopeKey: scope)
            guard let self, self.wantsBrowsing, self.browser == nil else { return }
            self.fingerprint = tag
            self.beginBrowsing(fingerprint: tag)
        }
    }

    private func beginBrowsing(fingerprint: String) {
        let engine = NearbyBrowserEngine(
            fingerprint: fingerprint,
            onReceivers: { [weak self] found in
                guard let self else { return }
                Task { @MainActor in self.receivers = found }
            },
            onPermissionDenied: { [weak self] in
                guard let self else { return }
                Task { @MainActor in self.permissionDenied = true }
            })
        browser = engine
        engine.start()
    }

    func stop() {
        wantsBrowsing = false
        browser?.stop(); browser = nil
        sender?.cancel(); sender = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func backToChoosing() {
        sender?.cancel(); sender = nil
        phase = .choosing
    }

    func send(to receiver: NearbyReceiver, code: String) {
        // A receiver can only be listed once the tag is known, so this is always set here.
        guard NearbyTransfer.isValidPasscode(code), let fingerprint else { return }
        guard let files = DownloadManager.shared.transferableFiles(for: itemId) else {
            phase = .failed(String(localized: "This download isn\u{2019}t finished, so it can\u{2019}t be sent."))
            return
        }
        phase = .sending(fraction: 0)
        let engine = NearbySenderEngine(
            endpoint: receiver.endpoint, passcode: code, fingerprint: fingerprint, itemId: itemId, title: title,
            files: files, onEvent: { [weak self] event in
                guard let self else { return }
                Task { @MainActor in self.handle(event) }
            })
        sender = engine
        engine.start()
    }

    private func handle(_ event: NearbySenderEngine.Event) {
        guard sender != nil else { return }
        switch event {
        case .progress(let sent, let total):
            phase = .sending(fraction: total > 0 ? min(Double(sent) / Double(total), 1) : 0)
        case .finished:
            sender = nil
            phase = .sent
            Haptics.success()
        case .declined(let reason):
            sender = nil
            phase = .failed(NearbyWireText.display(reason))
        case .failed(let failure):
            sender = nil
            switch failure {
            case .wrongCode: phase = .failed(String(localized: "That code didn\u{2019}t match."))
            case .cannotConnect: phase = .failed(String(localized: "Couldn\u{2019}t connect. Check the code, and that both devices are on the same Wi-Fi."))
            case .connectionLost: phase = .failed(String(localized: "The connection was lost."))
            case .fileUnreadable: phase = .failed(String(localized: "Couldn\u{2019}t read this download."))
            case .remote(let message): phase = .failed(NearbyWireText.display(message))
            }
        }
    }
}

/// Batch 500 review: decline reasons and error messages travel between devices as fixed English
/// text (the two devices may use different languages), so they are translated here, on the device
/// that shows them. An unknown text (a newer peer) is shown as it arrived.
enum NearbyWireText {
    static func display(_ wire: String) -> String {
        switch wire {
        case "Different account": return String(localized: "That device is signed in to a different account.")
        case "Update ShelfHead on both devices": return String(localized: "Update ShelfHead on both devices")
        case "Unexpected files": return String(localized: "Unexpected files")
        case "Not enough space": return String(localized: "Not enough space")
        case "Already on this device": return String(localized: "Already on this device")
        case "Declined": return String(localized: "Declined")
        case "The connection was lost.": return String(localized: "The connection was lost.")
        case "The other device stopped responding.": return String(localized: "The other device stopped responding.")
        case "The other device sent something unexpected.": return String(localized: "The other device sent something unexpected.")
        case "The other device reported a problem.": return String(localized: "The other device reported a problem.")
        case "Couldn\u{2019}t save the files on this device.": return String(localized: "Couldn\u{2019}t save the files on this device.")
        case "A file didn\u{2019}t arrive intact.": return String(localized: "A file didn\u{2019}t arrive intact.")
        case "The files didn\u{2019}t look right.": return String(localized: "The files didn\u{2019}t look right.")
        case "The account changed on the other device.": return String(localized: "The account changed on the other device.")
        default: return wire
        }
    }
}

/// Batch 509: the signed-in account's nearby tag, read from the Keychain's stored server user id.
enum NearbyAccountTag {
    static func current(scopeKey: String) async -> String {
        let userId = try? await KeychainService.shared.get(.userId)
        return NearbyTransfer.accountFingerprint(serverUserId: userId ?? nil, scopeKey: scopeKey)
    }
}
