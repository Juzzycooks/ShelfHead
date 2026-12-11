// Listen Together helpers: the SharePlay item identity and the coordinator delegate that names items.
// Split out of AudioPlayerService.swift in Batch 512 (no behaviour change).

import Foundation
import AVFoundation

// MARK: - Listen Together helpers (Batch 456)

/// Batch 456: the logical identity of a playable item across SharePlay participants. Each device
/// plays its own URL (streaming, downloaded, different token), so the coordinator matches items by
/// this string instead: `"<libraryItemId>#<trackIndex>"`.
nonisolated enum ListenTogetherIdentifier {
    static func encode(itemId: String, trackIndex: Int) -> String { "\(itemId)#\(max(0, trackIndex))" }

    /// Splits on the LAST `#` so an item id is never mis-parsed; nil for anything malformed.
    static func parse(_ identifier: String) -> (itemId: String, trackIndex: Int)? {
        guard let hash = identifier.lastIndex(of: "#") else { return nil }
        let id = String(identifier[..<hash])
        guard !id.isEmpty, let index = Int(identifier[identifier.index(after: hash)...]), index >= 0 else { return nil }
        return (id, index)
    }
}

/// Batch 456: the `AVPlayerPlaybackCoordinatorDelegate` that names player items. The coordinator may
/// call it off the main thread, so the map is lock-guarded and never touches player state; an item
/// that was never registered gets a unique id (it can never match another participant's).
nonisolated final class ListenTogetherItemIdentifiers: NSObject, AVPlayerPlaybackCoordinatorDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let table = NSMapTable<AVPlayerItem, NSString>.weakToStrongObjects()

    func set(_ identifier: String, for item: AVPlayerItem) {
        lock.lock(); defer { lock.unlock() }
        table.setObject(identifier as NSString, forKey: item)
    }

    func playbackCoordinator(_ coordinator: AVPlayerPlaybackCoordinator, identifierFor playerItem: AVPlayerItem) -> String {
        lock.lock(); defer { lock.unlock() }
        return (table.object(forKey: playerItem) as String?) ?? UUID().uuidString
    }
}
