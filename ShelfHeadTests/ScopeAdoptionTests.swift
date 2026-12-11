import XCTest
@testable import ShelfHead

/// Batch 509: pins the pure half of the http <-> https scope adoption. An account that signs
/// out over http and back in over https gets its old account id back
/// (`AccountStore.identityKey` is scheme-insensitive), but the raw download scope key includes
/// the scheme, so its downloads and queued progress disappeared. The fix records an alias
/// (`ScopeAliases`, `[raw: adopted]`) that `DownloadPaths.scopeKey` follows.
///
/// Nothing here writes `ScopeAliases` or `UserDefaults`: every function under test takes
/// the alias map as a parameter.
final class ScopeAdoptionTests: XCTestCase {

    private let id = "11111111-2222-3333-4444-555555555555"
    private let otherId = "99999999-8888-7777-6666-555555555555"
    private let http = "http://abs.example.com"
    private let https = "https://abs.example.com"

    private func raw(_ server: String, _ account: String) -> String {
        DownloadPaths.rawScopeKey(serverURL: server, accountId: account)
    }

    // MARK: Key format

    func testRawScopeKeyMatchesTheFormatEveryEarlierBuildUsed() {
        let expected = Data("\(https)|\(id)".utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(raw(https, id), expected)
    }

    func testRawScopeKeyDiffersByScheme() {
        XCTAssertNotEqual(raw(http, id), raw(https, id))
    }

    func testResolvedScopeKeyFollowsOneHop() {
        let a = raw(https, id), b = raw(http, id)
        XCTAssertEqual(DownloadPaths.resolvedScopeKey(a, aliases: [a: b]), b)
        // One hop only, even through a hand-made chain or cycle.
        XCTAssertEqual(DownloadPaths.resolvedScopeKey(a, aliases: [a: b, b: "c"]), b)
        XCTAssertEqual(DownloadPaths.resolvedScopeKey(a, aliases: [a: b, b: a]), b)
    }

    func testResolvedScopeKeyWithoutAliasIsTheRawKey() {
        let a = raw(https, id)
        XCTAssertEqual(DownloadPaths.resolvedScopeKey(a, aliases: [:]), a)
        XCTAssertEqual(DownloadPaths.resolvedScopeKey(a, aliases: ["other": "x"]), a)
        XCTAssertEqual(DownloadPaths.resolvedScopeKey(a, aliases: [a: ""]), a)
    }

    func testDecodeScopeKeyRoundTrips() {
        let decoded = DownloadPaths.decodeScopeKey(raw(https, id))
        XCTAssertEqual(decoded?.serverURL, https)
        XCTAssertEqual(decoded?.accountId, id)
    }

    func testDecodeScopeKeySplitsAtTheLastBar() {
        let odd = "https://abs.example.com/a|b"
        let decoded = DownloadPaths.decodeScopeKey(raw(odd, id))
        XCTAssertEqual(decoded?.serverURL, odd)
        XCTAssertEqual(decoded?.accountId, id)
    }

    func testDecodeScopeKeyRejectsNonKeys() {
        XCTAssertNil(DownloadPaths.decodeScopeKey("unscoped"))
        XCTAssertNil(DownloadPaths.decodeScopeKey(".DS_Store"))
        XCTAssertNil(DownloadPaths.decodeScopeKey(""))
        XCTAssertNil(DownloadPaths.decodeScopeKey(Data("no bar here".utf8).base64EncodedString()))
        XCTAssertNil(DownloadPaths.decodeScopeKey(Data("|\(id)".utf8).base64EncodedString()))
        XCTAssertNil(DownloadPaths.decodeScopeKey(Data("\(https)|".utf8).base64EncodedString()))
    }

    func testIdentityAddressIgnoresSchemeAndDefaultPort() {
        XCTAssertEqual(AccountStore.identityAddress(http), AccountStore.identityAddress(https))
        XCTAssertEqual(AccountStore.identityAddress("http://abs.example.com:80"),
                       AccountStore.identityAddress("https://abs.example.com:443"))
        XCTAssertNotEqual(AccountStore.identityAddress("http://abs.example.com:13378"),
                          AccountStore.identityAddress(https))
    }

    // MARK: siblingSchemeAdoption

    private func decide(_ server: String, _ account: String,
                        currentHasData: Bool = false,
                        _ candidates: [DownloadPaths.ScopeCandidate],
                        aliases: [String: String] = [:]) -> DownloadPaths.ScopeAdoption {
        DownloadPaths.siblingSchemeAdoption(serverURL: server, accountId: account,
                                            currentHasData: currentHasData,
                                            candidates: candidates, aliases: aliases)
    }

    func testAdoptsTheHttpScopeAfterReSigningInOverHttps() {
        let result = decide(https, id, [.init(key: raw(http, id), hasData: true)])
        XCTAssertEqual(result, .adopt(raw: raw(https, id), target: raw(http, id)))
    }

    func testAdoptsTheHttpsScopeAfterReSigningInOverHttp() {
        let result = decide(http, id, [.init(key: raw(https, id), hasData: true)])
        XCTAssertEqual(result, .adopt(raw: raw(http, id), target: raw(https, id)))
    }

    func testNeverAdoptsAnotherAccountsScope() {
        let result = decide(https, id, [.init(key: raw(http, otherId), hasData: true)])
        XCTAssertEqual(result, .keep(.noSibling))
    }

    func testNeverAdoptsAnotherHostPortOrPath() {
        let candidates: [DownloadPaths.ScopeCandidate] = [
            .init(key: raw("http://other.example.com", id), hasData: true),
            .init(key: raw("http://abs.example.com:13378", id), hasData: true),
            .init(key: raw("http://abs.example.com/abs", id), hasData: true),
        ]
        for candidate in candidates {
            XCTAssertEqual(decide(https, id, [candidate]), .keep(.noSibling), candidate.key)
        }
    }

    func testKeepsBothWhenTheCurrentScopeHasData() {
        let result = decide(https, id, currentHasData: true, [.init(key: raw(http, id), hasData: true)])
        XCTAssertEqual(result, .keep(.currentScopeHasData))
    }

    func testIgnoresACandidateWithNoData() {
        let result = decide(https, id, [.init(key: raw(http, id), hasData: false)])
        XCTAssertEqual(result, .keep(.noSibling))
    }

    func testIgnoresTheCurrentKeyItself() {
        let result = decide(https, id, [.init(key: raw(https, id), hasData: true)])
        XCTAssertEqual(result, .keep(.noSibling))
    }

    func testRefusesToGuessBetweenTwoSiblings() {
        let result = decide(https, id, [
            .init(key: raw(http, id), hasData: true),
            .init(key: raw("http://abs.example.com:80", id), hasData: true),
        ])
        XCTAssertEqual(result, .keep(.ambiguous))
    }

    func testDuplicateCandidatesCountOnce() {
        let key = raw(http, id)
        let result = decide(https, id, [.init(key: key, hasData: true), .init(key: key, hasData: true)])
        XCTAssertEqual(result, .adopt(raw: raw(https, id), target: key))
    }

    func testAnExistingAliasIsNeverReplaced() {
        let result = decide(https, id, [.init(key: raw(http, id), hasData: true)],
                            aliases: [raw(https, id): "somewhere"])
        XCTAssertEqual(result, .keep(.alreadyAliased))
    }

    func testTargetIsResolvedThroughExistingAliases() {
        // http -> https was adopted earlier; now an http:80 sign-in finds the http scope.
        let a = raw(http, id), b = raw(https, id)
        let result = decide("http://abs.example.com:80", id, [.init(key: a, hasData: true)], aliases: [a: b])
        XCTAssertEqual(result, .adopt(raw: raw("http://abs.example.com:80", id), target: b))
    }

    func testATargetThatResolvesBackToTheCurrentKeyIsNotAdopted() {
        let a = raw(http, id), b = raw(https, id)
        let result = decide(https, id, [.init(key: a, hasData: true)], aliases: [a: b])
        XCTAssertEqual(result, .keep(.alreadyAliased))
    }

    func testNoAccountMeansNoAdoption() {
        let candidates: [DownloadPaths.ScopeCandidate] = [.init(key: raw(http, "unknown"), hasData: true)]
        XCTAssertEqual(decide(https, "unknown", candidates), .keep(.noAccount))
        XCTAssertEqual(decide("", id, candidates), .keep(.noAccount))
        XCTAssertEqual(decide(https, "", candidates), .keep(.noAccount))
    }

    // MARK: aliasKeys

    func testAliasKeysBelongingToAnAccount() {
        let mine = raw(https, id), myTarget = raw(http, id)
        let theirs = raw(https, otherId), theirTarget = raw(http, otherId)
        let aliases = [mine: myTarget, theirs: theirTarget]
        XCTAssertEqual(DownloadPaths.aliasKeys(aliases, belongingTo: id), [mine])
        XCTAssertEqual(DownloadPaths.aliasKeys(aliases, belongingTo: otherId), [theirs])
        XCTAssertEqual(DownloadPaths.aliasKeys(aliases, belongingTo: "nobody"), [])
    }

    // MARK: Data check

    func testJsonCollectionHasContent() {
        XCTAssertFalse(DownloadManager.jsonCollectionHasContent(Data("[]".utf8)))
        XCTAssertFalse(DownloadManager.jsonCollectionHasContent(Data("{}".utf8)))
        XCTAssertTrue(DownloadManager.jsonCollectionHasContent(Data("[1]".utf8)))
        XCTAssertTrue(DownloadManager.jsonCollectionHasContent(Data("{\"a\":1}".utf8)))
        // Anything that can't be read is treated as data, so adoption is declined rather
        // than hiding something.
        XCTAssertTrue(DownloadManager.jsonCollectionHasContent(Data("not json".utf8)))
        XCTAssertTrue(DownloadManager.jsonCollectionHasContent(Data("42".utf8)))
    }

    // MARK: Queues follow the alias

    func testPendingProgressRescopedMovesAliasedEntries() {
        let old = raw(http, id), new = raw(https, id)
        let entry = PendingProgressQueue.Entry(scope: old, itemId: "book", currentTime: 10, duration: 100, updatedAt: 5)
        let other = PendingProgressQueue.Entry(scope: "elsewhere", itemId: "book", currentTime: 3, duration: 100, updatedAt: 1)
        let result = PendingProgressQueue.rescoped(["\(old)|book": entry, "elsewhere|book": other], aliases: [old: new])
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result["\(new)|book"], entry.settingScope(new))
        XCTAssertEqual(result["elsewhere|book"], other)
        XCTAssertNil(result["\(old)|book"])
    }

    func testPendingProgressRescopedKeepsTheNewerOnCollision() {
        let old = raw(http, id), new = raw(https, id)
        let moved = PendingProgressQueue.Entry(scope: old, itemId: "book", currentTime: 10, duration: 100, updatedAt: 5)
        let newer = PendingProgressQueue.Entry(scope: new, itemId: "book", currentTime: 50, duration: 100, updatedAt: 9)
        var result = PendingProgressQueue.rescoped(["\(old)|book": moved, "\(new)|book": newer], aliases: [old: new])
        XCTAssertEqual(result, ["\(new)|book": newer])

        let older = PendingProgressQueue.Entry(scope: new, itemId: "book", currentTime: 1, duration: 100, updatedAt: 2)
        result = PendingProgressQueue.rescoped(["\(old)|book": moved, "\(new)|book": older], aliases: [old: new])
        XCTAssertEqual(result, ["\(new)|book": moved.settingScope(new)])
    }

    func testPendingProgressRescopedKeepsEbookEntriesApart() {
        let old = raw(http, id), new = raw(https, id)
        let ebook = PendingProgressQueue.Entry.ebook(scope: old, itemId: "book", location: "3", progress: 0.2, updatedAt: 5)
        let result = PendingProgressQueue.rescoped(["\(old)|book|ebook": ebook], aliases: [old: new])
        XCTAssertEqual(result, ["\(new)|book|ebook": ebook.settingScope(new)])
    }

    func testPendingProgressRescopedWithoutAliasesIsUnchanged() {
        let entry = PendingProgressQueue.Entry(scope: "s", itemId: "book", currentTime: 10, duration: 100, updatedAt: 5)
        let entries = ["s|book": entry]
        XCTAssertEqual(PendingProgressQueue.rescoped(entries, aliases: [:]), entries)
        XCTAssertEqual(PendingProgressQueue.rescoped(entries, aliases: ["x": "y"]), entries)
    }

    func testOfflineSessionsRescoped() {
        let old = raw(http, id), new = raw(https, id)
        let session = OfflineListeningSession(id: "a", scope: old, itemId: "book", startTime: 0, currentTime: 60,
                                              duration: 100, timeListening: 60, startedAt: 1, updatedAt: 2)
        let other = OfflineListeningSession(id: "b", scope: "elsewhere", itemId: "book", startTime: 0, currentTime: 5,
                                            duration: 100, timeListening: 5, startedAt: 1, updatedAt: 2)
        let result = OfflineListeningPlan.rescoped([session, other], aliases: [old: new])
        XCTAssertEqual(result.map(\.scope), [new, "elsewhere"])
        XCTAssertEqual(result.map(\.id), ["a", "b"])
        XCTAssertEqual(result[0].timeListening, 60)
        XCTAssertEqual(OfflineListeningPlan.rescoped([session], aliases: [:]), [session])
    }

    func testPendingBookmarksRescoped() {
        let old = raw(http, id), new = raw(https, id)
        let moved = PendingBookmarkQueue.Entry(scope: old, itemId: "book", time: 12.5, title: "Mark",
                                               operation: .create, updatedAt: 5)
        let other = PendingBookmarkQueue.Entry(scope: "elsewhere", itemId: "book", time: 3, title: "X",
                                               operation: .delete, updatedAt: 1)
        let result = PendingBookmarkQueue.rescoped(["k1": moved, "k2": other], aliases: [old: new])
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result["k2"], other)
        XCTAssertEqual(result.values.filter { $0.scope == new }.map(\.title), ["Mark"])
        XCTAssertTrue(result.values.allSatisfy { $0.scope != old })
    }

    func testPendingBookmarksRescopedKeepsTheNewerOnCollision() throws {
        let old = raw(http, id), new = raw(https, id)
        let moved = PendingBookmarkQueue.Entry(scope: old, itemId: "book", time: 12, title: "Old",
                                               operation: .create, updatedAt: 5)
        let existing = PendingBookmarkQueue.Entry(scope: new, itemId: "book", time: 12, title: "New",
                                                  operation: .update, updatedAt: 9)
        // Seed the existing entry under its canonical key by rescoping it alone first.
        let seeded = PendingBookmarkQueue.rescoped(["seed": existing.withScope(old)], aliases: [old: new])
        let canonicalKey = try XCTUnwrap(seeded.keys.first)
        let result = PendingBookmarkQueue.rescoped(["m": moved, canonicalKey: existing], aliases: [old: new])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[canonicalKey]?.title, "New")
    }

    func testPendingBookmarksRescopedWithoutAliasesIsUnchanged() {
        let entry = PendingBookmarkQueue.Entry(scope: "s", itemId: "book", time: 1, title: "", operation: .create, updatedAt: 1)
        XCTAssertEqual(PendingBookmarkQueue.rescoped(["k": entry], aliases: [:]), ["k": entry])
    }
}

private extension PendingBookmarkQueue.Entry {
    func withScope(_ scope: String) -> PendingBookmarkQueue.Entry {
        PendingBookmarkQueue.Entry(scope: scope, itemId: itemId, time: time, title: title,
                                   operation: operation, updatedAt: updatedAt)
    }
}
