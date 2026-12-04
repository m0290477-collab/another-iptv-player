import Foundation

/// Build 81 (items 5a/5b): provider artwork URL handling.
///
/// Panels hand back artwork strings in rough shape — surrounding
/// whitespace, literal spaces or other unencoded characters in the
/// path (titles with spaces are common in Xtream poster paths).
/// `URL(string:)` returns nil for those, so every surface that
/// built its URL with the strict parser rendered the placeholder
/// for an image the provider DID supply. This helper is the one
/// lenient front door: trim, try strict, then retry once with the
/// illegal characters percent-encoded.
enum ArtworkURL {
    static func url(from raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Build 94 (B6, sharpness lever 2): a TMDB image — a bare
        // TMDB path or an image.tmdb.org URL carrying a small size
        // token — is served at the mid grid size (w500) by default;
        // detail/hero call sites use posterURL/backdropURL below
        // for w780 / original. Non-TMDB values are never rewritten.
        if let tmdb = tmdbURL(from: trimmed, size: "w500") { return tmdb }
        if let url = URL(string: trimmed), isFetchable(url) { return url }
        // Second chance: encode the characters URL(string:) rejects
        // (spaces and friends) while leaving the URL's structural
        // characters — scheme, host, path slashes, query — intact.
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: " ")
        if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed),
           let url = URL(string: encoded), isFetchable(url) {
            return url
        }
        return nil
    }

    /// Build 95 (security): artwork strings come from untrusted
    /// playlist/panel data — only http(s) may ever be fetched. Other
    /// schemes (file:, data:, smb:, …) are refused here, at the one
    /// chokepoint every artwork surface flows through.
    private static func isFetchable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    // MARK: - TMDB size upgrades (Build 94, B6 — sharpness lever 2)

    /// Detail / large-surface poster: TMDB w780 when the value is
    /// genuinely a TMDB image, the plain parsed URL otherwise.
    static func posterURL(from raw: String?) -> URL? {
        tmdbURL(from: raw, size: "w780") ?? url(from: raw)
    }

    /// Build 95 (IMG posters): the size-aware poster front door
    /// for grid / shelf / search surfaces. A surface wider than
    /// `largePosterThreshold` points is a LARGE poster surface:
    /// on a 2x/3x display it needs more pixels than TMDB w500
    /// carries (200 pt iPad grid/shelf posters need 400–600 px;
    /// the Large poster-size preference pushes them to 236 pt),
    /// so it is served w780 via `posterURL(from:)`. At or under
    /// the threshold the default `url(from:)` (TMDB w500) already
    /// covers the display pixels — small grid/shelf posters keep
    /// w500 for bandwidth discipline; nothing is blanket-upgraded.
    /// Non-TMDB values resolve identically in both branches (the
    /// plain parsed URL), and the nil/fallback behaviour matches
    /// `url(from:)` exactly, so `??` chains keep their semantics.
    static let largePosterThreshold: CGFloat = 170

    static func posterURL(from raw: String?, displayWidth: CGFloat) -> URL? {
        displayWidth > largePosterThreshold ? posterURL(from: raw) : url(from: raw)
    }

    /// Hero backdrop: TMDB "original" when the value is genuinely
    /// a TMDB image, the plain parsed URL otherwise.
    static func backdropURL(from raw: String?) -> URL? {
        tmdbURL(from: raw, size: "original") ?? url(from: raw)
    }

    // MARK: - TMDB enrichment preference (Build 96, TMDB-ready)

    /// The enrichment front doors: when a TMDB poster/backdrop
    /// path is supplied (resolved by `TMDBEnrichment` for the
    /// record's stored `tmdbId` — only possible once a TMDB API
    /// key exists), it wins, sized by the SAME discipline as the
    /// provider path (w780 hero/detail poster, threshold-aware
    /// grid poster, "original" backdrop) through the existing
    /// `tmdbURL(from:size:)` chokepoint. When `tmdbPath` is nil —
    /// always, while no key is configured — these return exactly
    /// what the provider-only functions return, so every `??`
    /// chain and fallback below the call site is untouched.
    static func posterURL(providerRaw: String?, tmdbPath: String?) -> URL? {
        if let tmdb = tmdbURL(from: tmdbPath, size: "w780") { return tmdb }
        return posterURL(from: providerRaw)
    }

    static func posterURL(providerRaw: String?, tmdbPath: String?, displayWidth: CGFloat) -> URL? {
        if let tmdb = tmdbURL(from: tmdbPath, size: displayWidth > largePosterThreshold ? "w780" : "w500") { return tmdb }
        return posterURL(from: providerRaw, displayWidth: displayWidth)
    }

    static func backdropURL(providerRaw: String?, tmdbPath: String?) -> URL? {
        if let tmdb = tmdbURL(from: tmdbPath, size: "original") { return tmdb }
        return backdropURL(from: providerRaw)
    }

    /// Builds a TMDB image URL at `size` ("w500", "w780",
    /// "original", …) from a value that is GENUINELY a TMDB image:
    ///   - a bare TMDB path ("/abc123.jpg") — panels return these
    ///     in `backdrop_path` / cover fields (see XtreamModels);
    ///     the old code turned them into host-less relative URLs
    ///     that could never load at any size;
    ///   - a full https://image.tmdb.org/t/p/<size>/… URL — only
    ///     the size segment is replaced.
    /// Anything else (panel CDN URLs, arbitrary provider artwork)
    /// returns nil so callers fall back untouched: no size tokens
    /// are ever fabricated for non-TMDB hosts.
    static func tmdbURL(from raw: String?, size: String) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Bare TMDB path: "/<file>.jpg|jpeg|png|webp", no host.
        // Build 95 (errors): the file must be the path's ONLY
        // component. TMDB image paths are always a single file
        // name ("/abc123.jpg"); a multi-component leading-slash
        // value ("/posters/abc.jpg") is a host-relative path on
        // the PROVIDER's server, and rewriting it onto
        // image.tmdb.org fabricated a wrong-host URL for an
        // asset TMDB never had. Those now fall through to the
        // plain parse, like every other non-TMDB value.
        if trimmed.hasPrefix("/"), !trimmed.hasPrefix("//") {
            let lower = trimmed.lowercased()
            guard [".jpg", ".jpeg", ".png", ".webp"].contains(where: { lower.hasSuffix($0) }),
                  !trimmed.dropFirst().contains("/"),
                  !trimmed.contains(" "), !trimmed.contains("?") else { return nil }
            return URL(string: "https://image.tmdb.org/t/p/\(size)\(trimmed)")
        }

        // Full TMDB URL: rewrite only the /t/p/<size>/ segment.
        guard let url = URL(string: trimmed),
              url.host?.lowercased() == "image.tmdb.org" else { return nil }
        var components = url.pathComponents // ["/", "t", "p", "<size>", "<file>", …]
        guard components.count >= 5,
              components[1] == "t", components[2] == "p" else { return nil }
        components[3] = size
        // pathComponents[0] is the root "/" itself; re-join the
        // rest under a single leading slash.
        let path = "/" + components.dropFirst().joined(separator: "/")
        return URL(string: "https://image.tmdb.org\(path)")
    }
}

/// Build 81 (item 5b): a session-scoped memo of artwork URLs that
/// have already failed to load.
///
/// The Nuke pipeline deliberately keeps NO negative cache (see
/// IPTVRemoteImagePipeline in CachedImage.swift), so a dead poster
/// URL re-issued a fresh request — up to the loader's 5 s timeout —
/// every single time its cell scrolled back on screen, competing
/// for the loader's connections-per-host with the posters that
/// could actually load. That retry storm is a provable part of
/// "posters are hard to open". CachedImage now consults this memo
/// before issuing a request: a URL inside its block window renders
/// its (designed) placeholder immediately instead of re-hammering
/// the CDN; after the window the URL is retried, so a transient
/// failure is never a life sentence; a success anywhere clears
/// the entry.
///
/// Build 89 (item 7): the flat 15-minute TTL was itself a root
/// cause of "posters never appear". On a cold Movies open,
/// hundreds of requests to the one panel host queued behind
/// Nuke's serial task queues and blew the 5 s request timeout;
/// every timed-out poster — including mainstream titles whose
/// URLs were perfectly valid — was then memoised for a flat
/// 15 minutes, which is the whole testing session: the tab
/// showed title cards with no retry. The memo is now a bounded
/// backoff ladder keyed on CONSECUTIVE failures: the first
/// failure blocks a URL for only 30 s (a transient storm clears
/// and the poster retries on the next appearance), the second
/// for 90 s, and only a URL that keeps failing earns the long
/// 5-minute block that keeps genuinely dead URLs from hammering
/// the host. Cancellations never reach this memo at all —
/// CachedImage filters them out before recording (a cell that
/// scrolled off is not a failed URL).
final class ArtworkFailureMemo {
    static let shared = ArtworkFailureMemo()

    private struct Entry {
        var consecutiveFailures: Int
        var lastFailureAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()
    /// Hard bound on memo size (performance guard): the whole
    /// catalog is ~37k items, and the memo must never grow
    /// without limit inside a long session.
    private let maxEntries = 4096

    /// The block window for a URL that has failed `count` times
    /// in a row. Short for the transient case, long only for
    /// URLs that demonstrably keep failing.
    private func blockDuration(consecutiveFailures count: Int) -> TimeInterval {
        if count <= 1 { return 30 }
        if count == 2 { return 90 }
        return 300
    }

    private func isBlocked(_ entry: Entry, now: Date) -> Bool {
        now.timeIntervalSince(entry.lastFailureAt) <= blockDuration(consecutiveFailures: entry.consecutiveFailures)
    }

    func isFailed(_ url: URL) -> Bool {
        let key = url.absoluteString
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return false }
        if !isBlocked(entry, now: Date()) {
            entries.removeValue(forKey: key)
            return false
        }
        return true
    }

    /// Build 90 (F4): seconds until the block for `url` lifts
    /// (0 when the URL is not currently blocked). CachedImage's
    /// visible-cell retry sleeps for exactly this long and then
    /// retries in place, instead of the cell sitting on its
    /// placeholder until an unrelated re-render. Read-only: an
    /// expired entry is left for `isFailed` to reap.
    func remainingBlockDuration(for url: URL) -> TimeInterval {
        let key = url.absoluteString
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return 0 }
        let elapsed = Date().timeIntervalSince(entry.lastFailureAt)
        let remaining = blockDuration(consecutiveFailures: entry.consecutiveFailures) - elapsed
        return remaining > 0 ? remaining : 0
    }

    func recordFailure(_ url: URL) {
        let key = url.absoluteString
        let now = Date()
        lock.lock()
        if entries[key] == nil, entries.count >= maxEntries {
            // Bound the map: drop every entry whose block has
            // already expired; if it is still full of live
            // entries, reset — the memo is only a retry
            // throttle, so the worst case of a reset is a dead
            // URL being retried once early.
            entries = entries.filter { isBlocked($0.value, now: now) }
            if entries.count >= maxEntries { entries.removeAll() }
        }
        var entry = entries[key] ?? Entry(consecutiveFailures: 0, lastFailureAt: now)
        entry.consecutiveFailures += 1
        entry.lastFailureAt = now
        entries[key] = entry
        lock.unlock()
    }

    func recordSuccess(_ url: URL) {
        lock.lock()
        entries.removeValue(forKey: url.absoluteString)
        lock.unlock()
    }
}
