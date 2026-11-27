import Foundation

/// Batch 441: server calls for the Library Doctor. Endpoints confirmed against the ABS server source
/// (`server/routers/ApiRouter.js`, `LibraryItemController.js`, `SearchController.js`, `Book.js`, master
/// branch, 28 Oct 2026) and, for the read-only ones, the local test server:
///
/// - `GET /api/search/covers?title=&author=&provider=` -> `{ "results": ["https://...jpg", ...] }`
///   (plain URL strings; no permission check beyond being signed in).
/// - `POST /api/items/:id/cover` `{ "url": "..." }` -> `{ success, cover }`. The item middleware needs
///   `canUpdate` for POST/PATCH and `uploadCover` additionally needs `canUpload`; either failing is a 403.
/// - `PATCH /api/items/:id/media` `{ "metadata": { "series": [{ "name", "sequence" }] } }`. The series
///   array REPLACES the book's series list (series not named are removed from the book), and `sequence`
///   must be a JSON **string**: a number is stored as null. So `setSeriesSequence` always sends the
///   book's full current list read from the expanded item.
/// - `POST /api/items/:id/chapters` `{ "chapters": [{ "id", "start", "end", "title" }] }` ->
///   `{ success, updated }` (title non-empty string, start and end numbers, else 400).
extension AudiobookshelfAPI {

    /// Every book in `libraryId`, paged 200 at a time, capped at 10,000. `progress` receives
    /// (loaded, total) after each page.
    func fetchAllLibraryItems(libraryId: String, progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> [LibraryItem] {
        var all: [LibraryItem] = []
        var page = 0
        while all.count < 10_000 {
            try Task.checkCancellation()
            let response = try await getLibraryItems(libraryId: libraryId, limit: 200, page: page,
                                                     sort: LibrarySort.title.rawValue)
            guard !response.results.isEmpty else { break }
            all.append(contentsOf: response.results)
            progress?(all.count, response.total)
            page += 1
            if all.count >= response.total { break }
        }
        return all
    }

    /// Cover candidates (image URLs) from one metadata provider ("audible", "google", ...).
    func searchCovers(title: String, author: String?, provider: String) async throws -> [URL] {
        struct Response: Decodable { let results: [String]? }
        var items = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "provider", value: provider)]
        if let author, !author.isEmpty { items.append(URLQueryItem(name: "author", value: author)) }
        let response: Response = try await get("/api/search/covers", queryItems: items)
        return (response.results ?? []).compactMap { URL(string: $0) }
            .filter { $0.scheme == "https" || $0.scheme == "http" }
    }

    /// Makes the server download `url` and use it as the item's cover.
    func setCover(itemId: String, url: URL) async throws {
        struct Body: Encodable { let url: String }
        let body = try JSONEncoder().encode(Body(url: url.absoluteString))
        _ = try await send(path: "/api/items/\(doctorPathComponent(itemId))/cover", method: "POST", body: body)
    }

    /// Sets the sequence of the book's entry for the series `seriesName`, keeping its other series.
    /// Reads the expanded item first because the server replaces the whole series list.
    func setSeriesSequence(itemId: String, seriesName: String, sequence: String) async throws {
        struct SeriesBody: Encodable { let name: String; let sequence: String? }
        struct MetadataBody: Encodable { let series: [SeriesBody] }
        struct Body: Encodable { let metadata: MetadataBody }

        let current = try await getItem(itemId: itemId)
        let refs = current.media?.metadata?.series ?? []
        var list: [SeriesBody] = []
        var replaced = false
        for ref in refs {
            guard let name = ref.name else { continue }
            if name.caseInsensitiveCompare(seriesName) == .orderedSame {
                list.append(SeriesBody(name: name, sequence: sequence))
                replaced = true
            } else {
                list.append(SeriesBody(name: name, sequence: ref.sequence.map(SeriesSequenceFormat.string)))
            }
        }
        if !replaced { list.append(SeriesBody(name: seriesName, sequence: sequence)) }
        let data = try JSONEncoder().encode(Body(metadata: MetadataBody(series: list)))
        _ = try await send(path: "/api/items/\(doctorPathComponent(itemId))/media", method: "PATCH", body: data)
    }

    /// Replaces the book's chapters on the server.
    func setChapters(itemId: String, chapters: [Chapter]) async throws {
        struct ChapterBody: Encodable { let id: Int; let start: Double; let end: Double; let title: String }
        struct Body: Encodable { let chapters: [ChapterBody] }
        let body = Body(chapters: chapters.enumerated().map {
            ChapterBody(id: $0.offset, start: $0.element.start, end: $0.element.end, title: $0.element.title)
        })
        _ = try await send(path: "/api/items/\(doctorPathComponent(itemId))/chapters", method: "POST",
                           body: try JSONEncoder().encode(body))
    }

    // MARK: - Batch 499 (REVIEW 2026-11-11 F10): provider match and chapter lookup

    /// Batch 499 (F10): `GET /api/search/books?title=&author=&provider=` -> a JSON array of
    /// `{ title, subtitle, author, narrator, publisher, publishedYear, description, cover, asin, isbn,
    /// series: [{ series, sequence }], ... }` (`SearchController.findBooks`, master 27 Nov 2026).
    func searchBookMatches(title: String, author: String?, provider: String) async throws -> [ProviderBookMatch] {
        var items = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "provider", value: provider)]
        if let author, !author.isEmpty { items.append(URLQueryItem(name: "author", value: author)) }
        let lossy: LossyArray<ProviderBookMatch> = try await get("/api/search/books", queryItems: items)
        return lossy.elements
    }

    /// Batch 499 (F10): writes the result the listener picked. Not `POST /api/items/:id/match`: that route
    /// re-runs the provider search and applies its FIRST result (`Scanner.quickMatchLibraryItem`,
    /// `results[0]`, read 27 Nov 2026), which need not be the one previewed. The web client's Match tab
    /// writes the chosen result the same way: `PATCH /api/items/:id/media` `{ metadata }` (string keys,
    /// `authors: [{ name }]`, `narrators: [String]`; `Book.updateFromRequest`,
    /// `LibraryItemController.updateMedia`), then `POST /api/items/:id/cover { url }` when asked.
    /// Series are left alone. `provider` is kept for the call site; the write doesn't need it.
    func applyBookMatch(itemId: String, provider: String, match: ProviderBookMatch,
                        overrideCover: Bool) async throws -> BookMatchOutcome {
        let metadata = ProviderBookMatch.mediaMetadataPayload(for: match)
        let coverURL = overrideCover ? match.cover.flatMap(URL.init(string:)) : nil
        guard !metadata.isEmpty || coverURL != nil else {
            return .noMatch(String(localized: "That result has nothing to apply.", comment: "Library Doctor match: the picked provider result had no usable fields"))
        }
        if !metadata.isEmpty {
            let body = try JSONSerialization.data(withJSONObject: ["metadata": metadata])
            _ = try await send(path: "/api/items/\(doctorPathComponent(itemId))/media", method: "PATCH", body: body)
        }
        if let coverURL { try await setCover(itemId: itemId, url: coverURL) }
        return .updated
    }

    /// Batch 499 (F10): `GET /api/search/chapters?asin=&region=` -> Audnexus's chapter object, or HTTP 200
    /// `{ "error": "Chapters not found" }` / `{ "error": "Invalid ASIN" }` (`SearchController.findChapters`).
    func findChapters(asin: String, region: String) async throws -> ProviderChapterLookup {
        try await get("/api/search/chapters", queryItems: [
            URLQueryItem(name: "asin", value: asin.uppercased()),
            URLQueryItem(name: "region", value: region.lowercased())
        ])
    }

    // MARK: - Batch 499 (REVIEW 2026-11-11 F9): public listening link

    /// Batch 499 (F9): the book's current share, if any. `GET /api/items/:id?expanded=1&include=share`
    /// adds `mediaItemShare` for admins on a book (`LibraryItemController.findOne`); null when not shared.
    func fetchItemShare(itemId: String) async throws -> ItemShare? {
        struct Response: Decodable { let mediaItemShare: ItemShare? }
        let response: Response = try await get("/api/items/\(doctorPathComponent(itemId))", queryItems: [
            URLQueryItem(name: "expanded", value: "1"), URLQueryItem(name: "include", value: "share")
        ])
        return response.mediaItemShare
    }

    /// Batch 499 (F9): `POST /api/share/mediaitem` `{ slug, expiresAt, mediaItemType: "book", mediaItemId,
    /// isDownloadable }` -> 201 with the share. Admin only (403 otherwise); 409 when the book is already shared
    /// or the slug is taken; `expiresAt` is epoch milliseconds, 0 meaning never (`ShareController.createMediaItemShare`).
    func createItemShare(itemId: String, slug: String, expiresAt: Date?, isDownloadable: Bool) async throws -> ItemShare {
        struct Body: Encodable {
            let slug: String
            let expiresAt: Double
            let mediaItemType: String
            let mediaItemId: String
            let isDownloadable: Bool
        }
        let body = Body(slug: slug, expiresAt: expiresAt.map { ($0.timeIntervalSince1970 * 1000).rounded() } ?? 0,
                        mediaItemType: "book", mediaItemId: itemId, isDownloadable: isDownloadable)
        return try await post("/api/share/mediaitem", body: body)
    }

    /// Batch 499 (F9): `DELETE /api/share/mediaitem/:id` (admin only; 204).
    func deleteItemShare(shareId: String) async throws {
        _ = try await send(path: "/api/share/mediaitem/\(doctorPathComponent(shareId))", method: "DELETE")
    }

    /// Batch 499 (F9): the public page, `<server>/share/<slug>` (`PublicRouter`, and the web client's
    /// ShareModal builds the same). Nil when the server address can't make a URL.
    nonisolated func publicShareURL(slug: String) -> URL? {
        ListeningLink.publicURL(serverURL: store.serverURL, slug: slug)
    }

    private func doctorPathComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? value
    }
}

// MARK: - Batch 499 models and pure helpers

/// Batch 499 (F10): one provider search result. Every field is optional and decoded leniently, because
/// providers (Audible, Google, Open Library, custom) differ in which they fill and in string vs number.
struct ProviderBookMatch: Decodable, Identifiable, Equatable {
    var title: String?
    var subtitle: String?
    var author: String?
    var narrator: String?
    var publisher: String?
    var publishedYear: String?
    var description: String?
    var cover: String?
    var asin: String?
    var isbn: String?
    var seriesText: String?

    var id: String { [asin, isbn, title, author, publishedYear].compactMap { $0 }.joined(separator: "|") }

    /// Batch 499 (F10): the `metadata` object for `PATCH /api/items/:id/media` from a picked result. Only
    /// fields the provider filled are sent, so an empty field never blanks the book's own value. Authors and
    /// narrators arrive as one comma-separated string from every provider (`BookFinder`).
    static func mediaMetadataPayload(for match: ProviderBookMatch) -> [String: Any] {
        func clean(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return trimmed
        }
        func names(_ value: String?) -> [String] {
            (clean(value) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var metadata: [String: Any] = [:]
        let strings: [(String, String?)] = [("title", match.title), ("subtitle", match.subtitle),
                                            ("publisher", match.publisher), ("publishedYear", match.publishedYear),
                                            ("description", match.description), ("isbn", match.isbn), ("asin", match.asin)]
        for (key, value) in strings { if let value = clean(value) { metadata[key] = value } }
        let authors = names(match.author)
        if !authors.isEmpty { metadata["authors"] = authors.map { ["name": $0] } }
        let narrators = names(match.narrator)
        if !narrators.isEmpty { metadata["narrators"] = narrators }
        return metadata
    }

    private enum CodingKeys: String, CodingKey {
        case title, subtitle, author, narrator, publisher, publishedYear, description, cover, asin, isbn, series
    }
    private struct SeriesEntry: Decodable {
        var series: String?
        var sequence: String?
        private enum CodingKeys: String, CodingKey { case series, sequence }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            series = try? c.decodeIfPresent(String.self, forKey: .series)
            if let text = try? c.decodeIfPresent(String.self, forKey: .sequence) { sequence = text }
            else if let number = try? c.decodeIfPresent(Double.self, forKey: .sequence) { sequence = SeriesSequenceFormat.string(number) }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            if let value = try? c.decodeIfPresent(String.self, forKey: key) { return value.isEmpty ? nil : value }
            if let value = try? c.decodeIfPresent(Int.self, forKey: key) { return String(value) }
            return nil
        }
        title = text(.title); subtitle = text(.subtitle); author = text(.author); narrator = text(.narrator)
        publisher = text(.publisher); publishedYear = text(.publishedYear); description = text(.description)
        cover = text(.cover); asin = text(.asin); isbn = text(.isbn)
        if let entries = try? c.decodeIfPresent([SeriesEntry].self, forKey: .series) {
            seriesText = entries.compactMap { entry -> String? in
                guard let name = entry.series, !name.isEmpty else { return nil }
                return entry.sequence.map { "\(name) #\($0)" } ?? name
            }.joined(separator: ", ")
        }
    }

    init(title: String?, author: String? = nil, asin: String? = nil, isbn: String? = nil, publishedYear: String? = nil) {
        self.title = title; self.author = author; self.asin = asin; self.isbn = isbn; self.publishedYear = publishedYear
    }
}

/// Batch 499 (F10): what `POST /api/items/:id/match` said.
enum BookMatchOutcome: Equatable {
    case updated, unchanged
    case noMatch(String)
}

/// Batch 499 (F10): Audnexus's chapters for an ASIN, as relayed by `GET /api/search/chapters`.
struct ProviderChapterLookup: Decodable, Equatable {
    struct Entry: Decodable, Equatable {
        var title: String?
        var startOffsetSec: Double?
        var startOffsetMs: Double?
        var lengthMs: Double?
    }
    var asin: String?
    var chapters: [Entry]?
    var runtimeLengthSec: Double?
    var error: String?
}

/// Batch 499 (F9): `mediaItemShare` on an expanded item, and the response of creating one.
struct ItemShare: Decodable, Equatable {
    let id: String
    let slug: String
    var isDownloadable: Bool?
    /// ISO-8601 text from the server; nil or null means the link never expires.
    var expiresAt: String?

    private enum CodingKeys: String, CodingKey { case id, slug, isDownloadable, expiresAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = try c.decode(String.self, forKey: .slug)
        isDownloadable = try? c.decodeIfPresent(Bool.self, forKey: .isDownloadable)
        if let text = try? c.decodeIfPresent(String.self, forKey: .expiresAt) { expiresAt = text }
        else if let ms = try? c.decodeIfPresent(Double.self, forKey: .expiresAt), ms > 0 {
            expiresAt = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: ms / 1000))
        }
    }

    var expiryDate: Date? {
        guard let expiresAt else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: expiresAt) ?? ISO8601DateFormatter().date(from: expiresAt)
    }
}

/// Batch 499 (F9): pure helpers for the listening link.
enum ListeningLink {
    /// Who may create or delete a share: admins only (`req.user.isAdminOrUp` in `ShareController`).
    static func canCreate(user: User?) -> Bool { user?.isAdmin == true }

    /// How long the link lasts.
    enum Lifetime: CaseIterable, Equatable {
        case day, week, month, never
        var seconds: TimeInterval? {
            switch self {
            case .day: return 86_400
            case .week: return 7 * 86_400
            case .month: return 30 * 86_400
            case .never: return nil
            }
        }
    }

    static func expiry(for lifetime: Lifetime, now: Date) -> Date? {
        lifetime.seconds.map { now.addingTimeInterval($0) }
    }

    /// A URL-safe lowercase slug for a new share: letters and digits from `seed`, then a random suffix so
    /// two books with one title never collide (the server answers 409 for a taken slug).
    static func makeSlug(title: String, randomSuffix: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
        var base = ""
        var lastWasDash = true
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                base.unicodeScalars.append(scalar); lastWasDash = false
            } else if !lastWasDash {
                base.append("-"); lastWasDash = true
            }
        }
        while base.hasSuffix("-") { base.removeLast() }
        base = String(base.prefix(30))
        while base.hasSuffix("-") { base.removeLast() }
        return base.isEmpty ? randomSuffix : "\(base)-\(randomSuffix)"
    }

    /// `<server>/share/<slug>`, tolerant of a trailing slash on the server address.
    static func publicURL(serverURL: String, slug: String) -> URL? {
        var base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty, !slug.isEmpty else { return nil }
        return URL(string: "\(base)/share/\(slug)")
    }

    /// The plain sentence for a failed create or delete.
    static func message(for error: Error) -> String {
        switch error {
        case APIError.forbidden:
            return String(localized: "Only a server admin can create a listening link.", comment: "Listening link error: not an admin")
        case APIError.notFound:
            return String(localized: "This server is too old to share books by link. Update Audiobookshelf to use this.", comment: "Listening link error: the server has no share endpoint")
        case APIError.httpError(409):
            return String(localized: "That link name is already taken, or this book is already shared. Try again.", comment: "Listening link error: HTTP 409")
        default:
            return error.localizedDescription
        }
    }
}

/// Batch 499 (F10): pure planning for "Find chapters".
enum ProviderChapterPlanner {
    /// Chapters from an Audnexus lookup, clipped to the book's length, sorted, the first at 0. Empty when
    /// the lookup carries fewer than two usable chapters. A chapter that starts past the book is dropped.
    static func chapters(from lookup: ProviderChapterLookup, bookDuration: Double) -> [Chapter] {
        guard lookup.error == nil, bookDuration.isFinite, bookDuration > 0 else { return [] }
        var starts: [(start: Double, title: String)] = []
        for entry in lookup.chapters ?? [] {
            let start = entry.startOffsetSec ?? entry.startOffsetMs.map { $0 / 1000 }
            guard let start, start.isFinite, start >= 0, start < bookDuration else { continue }
            let title = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            starts.append((start, title))
        }
        starts.sort { $0.start < $1.start }
        guard starts.count >= 2 else { return [] }
        starts[0].start = 0
        return starts.enumerated().map { index, entry in
            let end = index + 1 < starts.count ? starts[index + 1].start : bookDuration
            return Chapter(id: index, start: entry.start, end: end,
                           title: entry.title.isEmpty ? String(localized: "Chapter \(index + 1)", comment: "Generated chapter title. %lld is the chapter's number") : entry.title)
        }
    }

    /// Provider length against the book's: nil when they agree to within 2 minutes or 1%, else the
    /// difference in seconds, so the preview can warn that the chapters may not line up.
    static func lengthMismatch(providerSeconds: Double?, bookDuration: Double) -> Double? {
        guard let providerSeconds, providerSeconds > 0, bookDuration > 0 else { return nil }
        let diff = abs(providerSeconds - bookDuration)
        return diff <= max(120, bookDuration * 0.01) ? nil : diff
    }

    /// The Audible region codes Audnexus accepts.
    static let regions = ["us", "ca", "uk", "au", "fr", "de", "jp", "it", "in", "es", "br"]

    /// An ASIN is 10 letters or digits.
    static func isValidASIN(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 10 && trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}
