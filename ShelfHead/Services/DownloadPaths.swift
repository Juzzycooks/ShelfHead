import Foundation

/// §8 decomposition (REVIEW_2026-08-12.md): the review's proposed `DownloadPaths` type
/// — "pure and injectable... the single place SEC-1 is fixed and tested." `DownloadManager`
/// (1,800+ lines) still owns the filesystem-URL-building side of this (`downloadsRoot()`,
/// `downloadDirectory(for:)`, `currentScopeKey()`), since those depend on live singletons
/// (`AuthStore`, `AccountStore`) and the instance's `FileManager` — extracting those too
/// would mean either injecting those dependencies through a much wider surface or
/// duplicating singleton access in a second type, neither of which is a safe change to
/// make blind, with no compiler available this session to catch a mistake in code this
/// behaviorally critical.
///
/// What genuinely IS pure, dependency-free string manipulation — and so what's safe to
/// mechanically move into its own type with zero behavior risk — is extracted here:
/// deriving a filesystem-safe scope key from a server+account pair, and sanitizing a
/// server-supplied item id into a single safe path component (SEC-1's fix). Every one of
/// these functions has no side effects and no dependency on `self`.
///
/// `DownloadManager`'s own `scopeKey(serverURL:accountId:)`, `sanitizedPathComponent(_:)`,
/// `strictPathComponentEncode(_:)`, and `safeIdentifierHash(_:)` now forward to this type
/// — their signatures, and every existing call site (including `DownloadPathsTests.swift`,
/// which exercises them via `DownloadManager.shared`), are unchanged.
enum DownloadPaths {
    /// Filesystem/pipe-safe key for a (server, account) pair. Base64 of `"<serverURL>|<accountId>"`,
    /// with the three characters base64 can produce that aren't safe unescaped in a path
    /// component (`/`, `+`, `=`) replaced/stripped.
    ///
    /// Batch 509: followed through `ScopeAliases` (one hop). An account that was signed in
    /// over http, signed out, and signed back in over https (or the other way round) gets its
    /// old id back (`AccountStore.identityKey` is scheme-insensitive) but a different raw key,
    /// because the raw key includes the scheme. When that account adopted its other-scheme
    /// scope (`DownloadManager.adoptSiblingSchemeScopeIfNeeded`), this returns the adopted key,
    /// so every store keyed by scope (downloads, queues, transcripts, chapters, caches...)
    /// finds its data again without a single file or record being moved. With no alias
    /// recorded (every install that never hit the case) the result is the raw key, unchanged.
    static func scopeKey(serverURL: String, accountId: String) -> String {
        resolvedScopeKey(rawScopeKey(serverURL: serverURL, accountId: accountId),
                         aliases: ScopeAliases.all())
    }

    /// Batch 509: the key exactly as every build before this one computed it (no alias).
    /// Pure. Used to name an alias, and by tests.
    static func rawScopeKey(serverURL: String, accountId: String) -> String {
        let raw = "\(serverURL)|\(accountId)"
        return Data(raw.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Batch 509: `raw` followed through `aliases` once. One hop only: an alias is always
    /// written pointing at a key that is itself not aliased (`siblingSchemeAdoption` resolves
    /// the target first), so a chain can't form, and a hand-made cycle can't loop. Pure.
    static func resolvedScopeKey(_ raw: String, aliases: [String: String]) -> String {
        guard let target = aliases[raw], !target.isEmpty else { return raw }
        return target
    }

    /// Batch 509: the `(serverURL, accountId)` a raw scope key was made from, or nil when it
    /// isn't one (`"unscoped"`, a hidden folder, anything that doesn't decode). The account
    /// id is everything after the last `|` (a UUID never contains one; a URL could). Pure.
    static func decodeScopeKey(_ key: String) -> (serverURL: String, accountId: String)? {
        var base64 = key.replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64), let raw = String(data: data, encoding: .utf8),
              let bar = raw.lastIndex(of: "|") else { return nil }
        let server = String(raw[..<bar])
        let id = String(raw[raw.index(after: bar)...])
        guard !server.isEmpty, !id.isEmpty else { return nil }
        return (server, id)
    }

    // MARK: Batch 509: adopting the other scheme's scope

    /// One existing scope that might be this account's under the other scheme, as the I/O
    /// side found it: its key (a directory name under `accounts/` or a retained scope) and
    /// whether anything is stored under it (downloads, queue, paused or failed records).
    struct ScopeCandidate: Equatable {
        let key: String
        let hasData: Bool
    }

    /// What `siblingSchemeAdoption` decided.
    enum ScopeAdoption: Equatable {
        /// Record `raw -> target` in `ScopeAliases`.
        case adopt(raw: String, target: String)
        /// Leave everything as it is.
        case keep(Reason)

        enum Reason: Equatable {
            /// No usable server or account id (signed out, `"unknown"` placeholder).
            case noAccount
            /// `raw` already resolves somewhere: the decision was made before.
            case alreadyAliased
            /// The current key already has downloads of its own. Both stay; nothing merges.
            case currentScopeHasData
            /// No other-scheme scope with data belongs to this account.
            case noSibling
            /// More than one does (e.g. `http://host` and `http://host:80` both with data).
            /// Not guessed at.
            case ambiguous
        }
    }

    /// Batch 509: whether the account `(serverURL, accountId)` should adopt an existing scope
    /// made for the same server under another scheme. Pure; the I/O (listing scopes, checking
    /// for data, writing the alias) lives in `DownloadManager.adoptSiblingSchemeScopeIfNeeded`.
    ///
    /// Adopts only when every one of these holds, so two different accounts are never merged
    /// and nothing that exists is hidden:
    /// - the candidate was made for the *same account id* (ids are local UUIDs, handed back on
    ///   re-sign-in only for the same server + username, `AccountStore.resolveNewAccountId`);
    /// - its server address is the same once scheme, default port, host case and trailing
    ///   slash are set aside (`AccountStore.identityAddress`): another port, another path or
    ///   another host is another server;
    /// - its server address actually differs from this one (otherwise it *is* this scope);
    /// - it has data, and exactly one such candidate exists;
    /// - the current raw key has no data of its own (if both do, both are kept as they are:
    ///   the user keeps seeing this scope's downloads, and the other one stays listed under
    ///   Settings > Downloads from signed-out servers, exactly as before this batch).
    static func siblingSchemeAdoption(serverURL: String, accountId: String,
                                      currentHasData: Bool,
                                      candidates: [ScopeCandidate],
                                      aliases: [String: String]) -> ScopeAdoption {
        guard !serverURL.isEmpty, !accountId.isEmpty, accountId != "unknown" else { return .keep(.noAccount) }
        let raw = rawScopeKey(serverURL: serverURL, accountId: accountId)
        if aliases[raw] != nil { return .keep(.alreadyAliased) }
        if currentHasData { return .keep(.currentScopeHasData) }
        let address = AccountStore.identityAddress(serverURL)
        var seen = Set<String>()
        var matches: [String] = []
        for candidate in candidates where candidate.hasData && seen.insert(candidate.key).inserted {
            guard candidate.key != raw,
                  let decoded = decodeScopeKey(candidate.key),
                  decoded.accountId == accountId,
                  decoded.serverURL != serverURL,
                  AccountStore.identityAddress(decoded.serverURL) == address else { continue }
            matches.append(candidate.key)
        }
        guard !matches.isEmpty else { return .keep(.noSibling) }
        guard matches.count == 1 else { return .keep(.ambiguous) }
        let target = resolvedScopeKey(matches[0], aliases: aliases)
        guard target != raw else { return .keep(.alreadyAliased) }
        return .adopt(raw: raw, target: target)
    }

    /// Batch 509: the alias entries that belong to `accountId` (either side was made for it),
    /// for `AccountStore.remove` to drop with the account. Pure.
    static func aliasKeys(_ aliases: [String: String], belongingTo accountId: String) -> [String] {
        aliases.filter { raw, target in
            decodeScopeKey(raw)?.accountId == accountId || decodeScopeKey(target)?.accountId == accountId
        }.map(\.key)
    }

    /// Collapses a server-supplied id into something safe to use as a single path
    /// component: percent-encodes it, then also flattens any remaining `/` (which
    /// percent-encoding of `.urlPathAllowed` doesn't escape, since `/` is a valid path
    /// separator character for that character set) so it can't be read as multiple path
    /// segments (e.g. a crafted id containing `../`).
    ///
    /// SEC-1: `.` and `..` survive that flattening unchanged (`.urlPathAllowed`
    /// explicitly permits `.` unescaped, and neither string contains a `/` to begin
    /// with) — so `itemId == ".."` previously resolved to the downloads root's own
    /// parent directory, and removing it deleted every account's downloads; `itemId ==
    /// "."` resolved to the scope root itself and wiped the current account's entire
    /// download folder plus its `.paused` resume state. Both (and an empty result) are
    /// rejected explicitly, falling back to a collision-resistant encoding of the raw id
    /// instead of ever returning something that could be interpreted as "here" or "up
    /// one level."
    static func sanitizedPathComponent(_ itemId: String) -> String {
        let flattened = percentEncodedPathComponent(itemId).replacingOccurrences(of: "/", with: "_")
        guard !flattened.isEmpty, flattened != ".", flattened != ".." else {
            return "id_" + safeIdentifierHash(itemId)
        }
        return flattened
    }

    /// Base64-encodes `value` into a string that's always safe as a single path
    /// component — `sanitizedPathComponent`'s fallback for an id that would otherwise
    /// sanitize to `.`, `..`, or empty. Not reversible-in-practice back to the original
    /// id (nor does anything need it to be); just collision-resistant and filesystem-safe.
    static func safeIdentifierHash(_ value: String) -> String {
        Data(value.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Percent-encodes a value for use as exactly one URL path segment — stricter than
    /// the shared `percentEncodedPathComponent` (`Extensions.swift`), which uses
    /// `.urlPathAllowed` and deliberately leaves `/` un-escaped, since that helper is
    /// meant for building a path that's *allowed* to span multiple segments. A request
    /// URL built by substituting a server-supplied id into a single path segment (e.g.
    /// `.../file/<ino>/download`) must escape `/` (or `../`), not read it as a path
    /// separator, or a compromised/malicious server response could redirect the request
    /// somewhere other than the intended endpoint. Removing `/` from the allowed set
    /// (vs. reusing `.urlPathAllowed` as-is) is the only difference.
    static func strictPathComponentEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

/// Batch 509: which raw scope keys stand for another, existing scope (`[raw: target]`), in
/// `UserDefaults.standard` under one key. Written only by
/// `DownloadManager.adoptSiblingSchemeScopeIfNeeded` (adds) and `AccountStore.remove` (drops
/// the removed account's entries). An alias is one small write, so there is nothing to
/// half-finish: before it lands the old key is used, after it the adopted one; no file moves.
///
/// Read on every `DownloadPaths.scopeKey` call (hot: path helpers, delegate callbacks), so the
/// dictionary is cached in memory behind a lock; every write goes through here and updates it.
enum ScopeAliases {
    static let defaultsKey = "shelfhead_downloadScopeAliases"
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: String]?

    static func all() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let cache { return cache }
        let loaded = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        cache = loaded
        return loaded
    }

    /// Records `raw -> target`. Never overwrites an existing entry for `raw` (the first
    /// decision stands), so a repeat call is a no-op. Returns whether it wrote.
    @discardableResult
    static func add(raw: String, target: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var map = cache ?? (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:])
        guard map[raw] == nil, !raw.isEmpty, !target.isEmpty, raw != target else { return false }
        map[raw] = target
        UserDefaults.standard.set(map, forKey: defaultsKey)
        cache = map
        return true
    }

    static func remove(rawKeys: [String]) {
        guard !rawKeys.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var map = cache ?? (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:])
        for key in rawKeys { map.removeValue(forKey: key) }
        if map.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(map, forKey: defaultsKey)
        }
        cache = map
    }
}
