import Foundation

/// Batch 441: drives the Library Doctor screen. Loads the whole library once (through
/// `AudiobookshelfAPI.fetchAllLibraryItems`, the same paged fetch the smart filters use), runs
/// `LibraryDoctor` over it, and applies confirmed fixes. Nothing is ever deleted; each write goes
/// through `AudiobookshelfAPI`, then that one item is re-fetched and the findings recomputed.
@MainActor
@Observable
final class LibraryDoctorViewModel {

    enum Phase: Equatable {
        case idle
        case checkingAccess
        /// The signed-in user can't update the library.
        case notPermitted
        case scanning(loaded: Int, total: Int)
        case ready
        case failed(String)
    }

    /// A write waiting for the user's confirmation, with its before and after.
    struct PendingChange: Identifiable, Equatable {
        enum Kind: Equatable {
            case cover(URL)
            case sequence(series: String, value: String)
            case chapters([Chapter])
            // Batch 499 (REVIEW 2026-11-11 F10): apply a provider match to the item.
            case match(provider: String, result: ProviderBookMatch, overrideCover: Bool)
        }
        let id = UUID()
        let itemId: String
        let title: String
        let kind: Kind
        let before: String
        let after: String

        static func == (a: PendingChange, b: PendingChange) -> Bool { a.id == b.id }
    }

    var phase: Phase = .idle
    private(set) var findings: [DoctorFinding] = []
    private(set) var scannedCount = 0
    /// Set while a write is in flight.
    var isApplying = false
    /// A message about the last write, shown in the fix sheet.
    var actionError: String?

    // Cover search
    var coverCandidates: [URL] = []
    var isSearchingCovers = false
    var coverSearchNote: String?

    // Batch 499 (F10): provider match and chapter lookup
    var matchResults: [ProviderBookMatch] = []
    var isSearchingMatches = false
    var matchNote: String?
    var chapterLookupChapters: [Chapter] = []
    var chapterLookupNote: String?
    var chapterLookupMismatch: Double?
    var isLookingUpChapters = false

    private var items: [String: LibraryItem] = [:]
    private var order: [String] = []
    private var scanTask: Task<Void, Never>?
    private let libraryId: String?

    init(libraryId: String?) { self.libraryId = libraryId }

    var grouped: [(kind: DoctorFindingKind, findings: [DoctorFinding])] {
        DoctorFindingKind.allCases.compactMap { kind in
            let list = findings.filter { $0.kind == kind }
            return list.isEmpty ? nil : (kind, list)
        }
    }

    func item(_ id: String) -> LibraryItem? { items[id] }

    func title(_ id: String) -> String {
        items[id]?.media?.metadata?.title ?? items[id]?.title ?? id
    }

    // MARK: Scan

    func start(user: User?) {
        guard phase == .idle || phase == .notPermitted || isFailed else { return }
        scanTask?.cancel()
        scanTask = Task { await run(user: user) }
    }

    func rescan() {
        scanTask?.cancel()
        scanTask = Task { await run(user: nil, skipAccessCheck: true) }
    }

    func cancel() { scanTask?.cancel() }

    private var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    private func run(user: User?, skipAccessCheck: Bool = false) async {
        guard let libraryId else { phase = .failed(String(localized: "No library is selected.")); return }
        if !skipAccessCheck {
            phase = .checkingAccess
            var resolved = user
            if resolved?.permissions == nil && resolved?.type == nil {
                resolved = try? await AudiobookshelfAPI.shared.getCurrentUser()
            }
            guard resolved?.canUpdateLibrary == true else { phase = .notPermitted; return }
        }
        phase = .scanning(loaded: 0, total: 0)
        do {
            let fetched = try await AudiobookshelfAPI.shared.fetchAllLibraryItems(libraryId: libraryId) { [weak self] loaded, total in
                Task { @MainActor [weak self] in
                    guard let self, case .scanning = self.phase else { return }
                    self.phase = .scanning(loaded: loaded, total: total)
                }
            }
            try Task.checkCancellation()
            items = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            order = fetched.map(\.id)
            scannedCount = fetched.count
            recompute()
            phase = .ready
        } catch is CancellationError {
            if case .scanning = phase { phase = .idle }
        } catch {
            if (error as? URLError)?.code == .cancelled { phase = .idle; return }
            phase = Self.phase(for: error)
        }
    }

    private static func phase(for error: Error) -> Phase {
        if case APIError.forbidden = error { return .notPermitted }
        return .failed(error.localizedDescription)
    }

    private func recompute() {
        let books = order.compactMap { items[$0] }
        findings = LibraryDoctor.diagnose(items: books)
    }

    // MARK: Cover fix

    func searchCovers(for itemId: String) async {
        coverCandidates = []
        coverSearchNote = nil
        guard let item = items[itemId], let title = item.media?.metadata?.title else { return }
        isSearchingCovers = true
        defer { isSearchingCovers = false }
        let author = item.media?.metadata?.authorName
        var found: [URL] = []
        var failedProviders = 0
        for provider in ["audible", "google"] {
            do {
                for url in try await AudiobookshelfAPI.shared.searchCovers(title: title, author: author, provider: provider)
                where !found.contains(url) {
                    found.append(url)
                }
            } catch {
                failedProviders += 1
            }
            if found.count >= 12 { break }
        }
        coverCandidates = Array(found.prefix(24))
        if found.isEmpty {
            coverSearchNote = failedProviders == 2
                ? String(localized: "Cover search failed. Check the server\u{2019}s connection to Audible and Google.")
                : String(localized: "No covers found for this title.")
        }
    }

    func proposeCover(itemId: String, url: URL) -> PendingChange {
        PendingChange(itemId: itemId, title: title(itemId), kind: .cover(url),
                      before: String(localized: "No cover"), after: url.host ?? url.absoluteString)
    }

    // MARK: Sequence fix

    func proposeSequence(itemId: String, series: String, value: String) -> PendingChange? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard let number = Double(trimmed.replacingOccurrences(of: ",", with: ".")), number.isFinite, number >= 0 else { return nil }
        let formatted = SeriesSequenceFormat.string(number)
        return PendingChange(itemId: itemId, title: title(itemId), kind: .sequence(series: series, value: formatted),
                             before: String(localized: "\(series): no number"),
                             after: "\(series) #\(formatted)")
    }

    func proposedSequence(for finding: DoctorFinding) -> String {
        if case .setSequence(_, _, let value)? = finding.fix { return SeriesSequenceFormat.string(value) }
        return ""
    }

    // MARK: Chapter fix

    /// The chapters accepted on this device for the book, if any.
    func localChapters(itemId: String) -> [Chapter]? {
        guard let override = ChapterOverrideStore.load(itemId: itemId), !override.chapters.isEmpty else { return nil }
        return override.chapters
    }

    func proposeChapters(itemId: String) -> PendingChange? {
        guard let chapters = localChapters(itemId: itemId) else { return nil }
        let current = items[itemId]?.media?.chapters?.count ?? items[itemId]?.media?.numChapters ?? 0
        return PendingChange(itemId: itemId, title: title(itemId), kind: .chapters(chapters),
                             before: String(localized: "\(current) chapters on the server"),
                             after: String(localized: "\(chapters.count) chapters from this device"))
    }

    // MARK: Match (Batch 499, REVIEW 2026-11-11 F10)

    /// Providers offered for "Match this book" (`value` is what the server's `provider` parameter takes).
    static let matchProviders: [(value: String, label: LocalizedStringResource)] = [
        ("audible", "Audible"), ("google", "Google Books"), ("openlibrary", "Open Library")
    ]

    func searchMatches(itemId: String, provider: String, title: String, author: String) async {
        matchResults = []
        matchNote = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchingMatches = true
        defer { isSearchingMatches = false }
        do {
            let found = try await AudiobookshelfAPI.shared.searchBookMatches(
                title: trimmed, author: author.trimmingCharacters(in: .whitespacesAndNewlines), provider: provider)
            matchResults = Array(found.prefix(20))
            if found.isEmpty { matchNote = String(localized: "No matches found. Try a shorter title or another provider.", comment: "Library Doctor match search: nothing found") }
        } catch {
            matchNote = Self.message(for: error)
        }
    }

    /// The confirmation for applying `result`: what the book says now against what the provider says.
    func proposeMatch(itemId: String, provider: String, result: ProviderBookMatch, overrideCover: Bool) -> PendingChange {
        let item = items[itemId]
        let nowTitle = item?.media?.metadata?.title ?? title(itemId)
        let nowAuthor = item?.media?.metadata?.authorName ?? ""
        return PendingChange(itemId: itemId, title: title(itemId),
                             kind: .match(provider: provider, result: result, overrideCover: overrideCover),
                             before: Self.matchSummary(title: nowTitle, author: nowAuthor),
                             after: Self.matchSummary(title: result.title ?? nowTitle, author: result.author ?? ""))
    }

    nonisolated static func matchSummary(title: String, author: String) -> String {
        author.isEmpty ? title : "\(title) \u{2014} \(author)"
    }

    // MARK: Find chapters (Batch 499, F10)

    func asin(for id: String) -> String? { items[id]?.media?.metadata?.asin }

    func authorName(for id: String) -> String { items[id]?.media?.metadata?.authorName ?? "" }

    func bookDuration(_ id: String) -> Double { items[id]?.duration ?? 0 }

    func lookUpChapters(itemId: String, asin: String, region: String) async {
        chapterLookupChapters = []
        chapterLookupNote = nil
        chapterLookupMismatch = nil
        guard ProviderChapterPlanner.isValidASIN(asin) else {
            chapterLookupNote = String(localized: "An ASIN is 10 letters and numbers, like B0XXXXXXXX.", comment: "Library Doctor chapter lookup: invalid ASIN")
            return
        }
        isLookingUpChapters = true
        defer { isLookingUpChapters = false }
        do {
            let lookup = try await AudiobookshelfAPI.shared.findChapters(
                asin: asin.trimmingCharacters(in: .whitespacesAndNewlines), region: region)
            if lookup.error != nil {
                chapterLookupNote = String(localized: "No chapters were found for that ASIN in this region.", comment: "Library Doctor chapter lookup: not found")
                return
            }
            let duration = bookDuration(itemId)
            let chapters = ProviderChapterPlanner.chapters(from: lookup, bookDuration: duration)
            if chapters.isEmpty {
                chapterLookupNote = String(localized: "The provider has no usable chapters for this book.", comment: "Library Doctor chapter lookup: nothing usable")
                return
            }
            chapterLookupChapters = chapters
            chapterLookupMismatch = ProviderChapterPlanner.lengthMismatch(providerSeconds: lookup.runtimeLengthSec, bookDuration: duration)
        } catch {
            chapterLookupNote = Self.message(for: error)
        }
    }

    func proposeLookedUpChapters(itemId: String) -> PendingChange? {
        guard chapterLookupChapters.count >= 2 else { return nil }
        let current = items[itemId]?.media?.chapters?.count ?? items[itemId]?.media?.numChapters ?? 0
        return PendingChange(itemId: itemId, title: title(itemId), kind: .chapters(chapterLookupChapters),
                             before: String(localized: "\(current) chapters on the server"),
                             after: String(localized: "\(chapterLookupChapters.count) chapters from the provider"))
    }

    // MARK: Apply

    /// Sends the confirmed change. Returns true on success.
    @discardableResult
    func apply(_ change: PendingChange) async -> Bool {
        guard !isApplying else { return false }
        isApplying = true
        actionError = nil
        defer { isApplying = false }
        let api = AudiobookshelfAPI.shared
        do {
            switch change.kind {
            case .cover(let url):
                try await api.setCover(itemId: change.itemId, url: url)
            case .sequence(let series, let value):
                try await api.setSeriesSequence(itemId: change.itemId, seriesName: series, sequence: value)
            case .chapters(let chapters):
                try await api.setChapters(itemId: change.itemId, chapters: chapters)
            case .match(let provider, let result, let overrideCover):
                let outcome = try await api.applyBookMatch(itemId: change.itemId, provider: provider,
                                                          match: result, overrideCover: overrideCover)
                if case .noMatch(let warning) = outcome {
                    actionError = warning
                    return false
                }
            }
        } catch {
            actionError = Self.message(for: error)
            ShelfLog.error(.network, "Library Doctor write failed: \(error.localizedDescription)")
            return false
        }
        // Refresh just this item, then recheck. A failed refresh leaves the write done but the list stale.
        if let fresh = try? await api.getItem(itemId: change.itemId) {
            items[change.itemId] = fresh
            recompute()
        }
        return true
    }

    static func message(for error: Error) -> String {
        if case APIError.forbidden = error {
            return String(localized: "The server says this account isn\u{2019}t allowed to do that. Changing covers needs the upload permission; metadata and chapters need the update permission.")
        }
        return error.localizedDescription
    }
}
