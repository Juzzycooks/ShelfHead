import Foundation

/// Podcast episode endpoints (episode progress, played state). Routes go through `send(...)` so they
/// share auth headers and the 401 refresh-and-retry.
extension AudiobookshelfAPI {

    /// Marks one podcast episode played or unplayed on the server.
    /// `PATCH /api/me/progress/:libraryItemId/:episodeId` with `{ isFinished }`
    /// (ApiRouter `createUpdateMediaProgress`; checked against the server source).
    /// Returns the progress record afterwards via `GET /api/me/progress/:id/:episodeId`
    /// so the caller can update its cache; nil if that read fails (the PATCH already succeeded).
    func setEpisodeFinished(itemId: String, episodeId: String, isFinished: Bool) async throws -> MediaProgress? {
        struct Body: Encodable { let isFinished: Bool }
        _ = try await send(path: "/api/me/progress/\(Self.encodedSegment(itemId))/\(Self.encodedSegment(episodeId))", method: "PATCH",
                           body: try JSONEncoder().encode(Body(isFinished: isFinished)))
        let data = try? await send(path: "/api/me/progress/\(Self.encodedSegment(itemId))/\(Self.encodedSegment(episodeId))", method: "GET")
        return data.flatMap { try? JSONDecoder().decode(MediaProgress.self, from: $0) }
    }

    /// Batch 499 (REVIEW 2026-11-11 F4a): the newest unfinished episodes across a podcast library.
    /// `GET /api/libraries/:id/recent-episodes?limit=&page=` (`LibraryController.getRecentEpisodes`:
    /// 404 for a book library; a missing `limit` means 0, so one is always sent). The response is
    /// `{ episodes: [...], limit, page }`, newest `publishedAt` first, finished episodes left out
    /// (`libraryItemsPodcastFilters.getRecentEpisodes`).
    func getRecentEpisodes(libraryId: String, limit: Int = 15, page: Int = 0) async throws -> [SearchGroups.EpisodeMatch] {
        let data = try await send(path: "/api/libraries/\(Self.encodedSegment(libraryId))/recent-episodes?limit=\(limit)&page=\(page)", method: "GET")
        return Self.decodeRecentEpisodes(data)
    }

    /// Each episode in that response carries its show as `podcast` (`metadata`, `coverPath`; its
    /// own episode list is emptied by the server), `libraryItemId` and `libraryId`. The show is
    /// rebuilt as a minimal `LibraryItem` (id, library, title/author, cover) so the result is the
    /// same `EpisodeMatch` Library search already plays. One episode that doesn't decode is
    /// dropped alone. Pure; pinned by `Batch499LibraryHomeTests`.
    nonisolated static func decodeRecentEpisodes(_ data: Data) -> [SearchGroups.EpisodeMatch] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["episodes"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        var matches: [SearchGroups.EpisodeMatch] = []
        for var row in rows {
            guard let itemId = row["libraryItemId"] as? String, !itemId.isEmpty else { continue }
            let podcast = row.removeValue(forKey: "podcast") as? [String: Any]
            var media: [String: Any] = [:]
            if let metadata = podcast?["metadata"] { media["metadata"] = metadata }
            if let cover = podcast?["coverPath"] { media["coverPath"] = cover }
            var itemJSON: [String: Any] = ["id": itemId, "mediaType": "podcast", "media": media]
            if let libraryId = row["libraryId"] as? String { itemJSON["libraryId"] = libraryId }
            guard let itemData = try? JSONSerialization.data(withJSONObject: itemJSON),
                  let episodeData = try? JSONSerialization.data(withJSONObject: row),
                  let item = try? JSONDecoder().decode(LibraryItem.self, from: itemData),
                  let episode = try? JSONDecoder().decode(PodcastEpisode.self, from: episodeData) else { continue }
            let match = SearchGroups.EpisodeMatch(item: item, episode: episode)
            if seen.insert(match.id).inserted { matches.append(match) }
        }
        return matches
    }

    /// Same percent-encoding as the file-private `pc` in AudiobookshelfAPI.swift.
    private static func encodedSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }
}
