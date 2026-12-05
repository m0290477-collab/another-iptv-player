import Foundation

/// Build 96 (TMDB-ready): a small read-only TMDB API v3 client,
/// built DORMANT. It exists so the day the owner supplies a free
/// TMDB Developer key (stored via `TMDBAPIKeyStore`), the catalog's
/// already-persisted `tmdbId`s immediately unlock honest rating
/// provenance and TMDB artwork — with no further plumbing.
///
/// DORMANCY CONTRACT (the whole point of this build):
///   - No key in `TMDBAPIKeyStore` → `isEnabled == false` →
///     `TMDBEnrichment.details(...)` returns nil from its FIRST
///     line, before any cache read or request is built, and
///     `TMDBClient.lookup(...)` refuses to build a request at all.
///   - Zero network calls, zero UI change, zero new visible
///     surfaces while dormant. The detail pages consult the
///     enrichment state exactly like the cast-photo resolver's:
///     when it is nil (always, today), every surface renders
///     precisely what it rendered before this build.
///
/// API shapes are TMDB's documented v3 contract (verified against
/// developer.themoviedb.org): `api_key` query parameter on
/// `GET /3/movie/{id}` and `GET /3/tv/{id}`; `vote_average`
/// (number), `vote_count` (integer), `poster_path` / `backdrop_path`
/// (path fragments such as "/abc.jpg", fed to the existing
/// `ArtworkURL.tmdbURL(from:size:)` sizing chokepoint — w780
/// posters, "original" backdrops, per the Build 94/95 discipline).
/// No "recommendations" endpoint is used or planned — that feature
/// is struck permanently.

// MARK: - Kind

enum TMDBKind: String, Codable, Equatable {
    case movie
    case tv

    /// The v3 path segment is the raw value itself
    /// ("movie" / "tv").
    var pathSegment: String { rawValue }
}

// MARK: - Details (domain model)

/// The few TMDB fields this app consumes, mapped off the wire.
/// Title/overview/tagline exist in the payload but are NOT mapped:
/// the provider record stays the catalog's source of truth for
/// text metadata in this build.
struct TMDBDetails: Equatable, Codable {
    let tmdbId: Int
    let kind: TMDBKind
    let voteAverage: Double?
    let voteCount: Int?
    let posterPath: String?
    let backdropPath: String?

    /// The rating, provenance attached: source `.tmdb`, with the
    /// vote count as its evidence. Nil when TMDB carries no
    /// usable score (the app's fail-closed rule — a value outside
    /// (0, 10] or a zero vote count is treated as absent, never
    /// rescaled or invented).
    var sourcedRating: SourcedRating? {
        ContentRating.tmdbSourcedRating(voteAverage: voteAverage, voteCount: voteCount)
    }
}

// MARK: - Client

enum TMDBClient {
    private static let baseURL = "https://api.themoviedb.org/3"
    private static let userAgent = "SuperX/2.4 (iOS; TMDB lookup)"

    /// The dormancy gate. Everything in this file — and every
    /// caller — keys off this one property.
    static var isEnabled: Bool {
        TMDBAPIKeyStore.apiKey != nil
    }

    // MARK: Attribution (TMDB Terms ¶3)

    /// TMDB's terms require, ONCE THE API IS ACTUALLY USED, its
    /// logo plus this notice in an About/Credits-type section:
    /// "You shall use the TMDB logo to identify your use of the
    /// TMDB APIs" and the notice below (verified wording, TMDB
    /// FAQ / Terms ¶3 — see reports/b96-decisions.md §4).
    ///
    /// This build renders NOTHING: with no key the API is never
    /// used, so no attribution is owed and no fake UI ships. The
    /// hook is this pair — `attributionRequired` is true exactly
    /// when a key exists (i.e. exactly when the duty switches
    /// on), and `termsNotice` is the verified text. The day a key
    /// is supplied, the Settings About section (the app's
    /// Credits-type surface) renders the TMDB logo + `termsNotice`
    /// behind `attributionRequired`, with localized strings added
    /// in the same change.
    static var attributionRequired: Bool { isEnabled }
    static let termsNotice = "This product uses the TMDB API but is not endorsed or certified by TMDB."

    /// The outcome of one lookup. `.found` and `.notFound` are
    /// COMPLETED resolutions (the enrichment layer may cache
    /// them); `.failed` is transient (offline, timeout, HTTP 429
    /// rate-limit, 5xx, undecodable payload) and is NEVER cached,
    /// so the next open retries — the CastPhotoResolver v1→v2
    /// lesson.
    enum LookupResult {
        case found(TMDBDetails)
        case notFound
        case failed
    }

    /// One details lookup by TMDB id. Non-throwing by design
    /// (the resolver precedent): every failure collapses into the
    /// result enum.
    static func lookup(kind: TMDBKind, id: Int) async -> LookupResult {
        // Defense in depth: even a direct caller cannot make this
        // client touch the network without a key.
        guard let apiKey = TMDBAPIKeyStore.apiKey, id > 0 else { return .failed }

        var components = URLComponents(string: "\(baseURL)/\(kind.pathSegment)/\(id)")
        components?.queryItems = [URLQueryItem(name: "api_key", value: apiKey)]
        guard let url = components?.url else { return .failed }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        if http.statusCode == 404 { return .notFound }
        guard http.statusCode == 200 else { return .failed }
        guard let wire = try? JSONDecoder().decode(TMDBDetailsResponse.self, from: data) else { return .failed }

        return .found(TMDBDetails(
            tmdbId: id,
            kind: kind,
            voteAverage: wire.voteAverage,
            voteCount: wire.voteCount,
            posterPath: wire.posterPath,
            backdropPath: wire.backdropPath
        ))
    }

    /// The wire shape — only the documented fields this client
    /// consumes. All optional: TMDB omits artwork paths for
    /// entries that have none.
    private struct TMDBDetailsResponse: Decodable {
        let voteAverage: Double?
        let voteCount: Int?
        let posterPath: String?
        let backdropPath: String?

        enum CodingKeys: String, CodingKey {
            case voteAverage = "vote_average"
            case voteCount = "vote_count"
            case posterPath = "poster_path"
            case backdropPath = "backdrop_path"
        }
    }
}

// MARK: - Enrichment (cache + in-flight dedup, CastPhotoResolver-shaped)

/// Resolves `TMDBDetails` for catalog records by their stored
/// `tmdbId`, behind the dormancy gate. Mirrors
/// `CastPhotoResolver`: an actor with a shared instance, a
/// persistent UserDefaults cache of COMPLETED resolutions only,
/// and per-key in-flight task dedup.
///
/// Cache policy (TMDB Terms): cached TMDB data may be kept at
/// most 6 months. Entries therefore carry their resolution date
/// and are treated as absent — and dropped — once older than
/// `cacheLifetime` (180 days, inside the 6-month cap). The cache
/// holds metadata only (vote + artwork paths); TMDB image bytes
/// themselves flow through the app's shared Nuke pipeline like
/// every other artwork URL.
actor TMDBEnrichment {
    static let shared = TMDBEnrichment()

    /// 180 days — inside TMDB's 6-month cache cap, enforced from
    /// day one.
    private static let cacheLifetime: TimeInterval = 180 * 24 * 60 * 60
    private static let cacheKey = "tmdb.cache.v1"

    private struct CacheEntry: Codable {
        /// Nil = a completed negative resolution (TMDB has no
        /// such id — HTTP 404), cached so a bad panel-supplied id
        /// is not re-asked every open.
        let details: TMDBDetails?
        let storedAt: Date
    }

    private enum Resolution {
        case resolved(TMDBDetails?)
        case failed
    }

    private var cache: [String: CacheEntry] = [:]
    private var inFlight: [String: Task<Resolution, Never>] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let decoded = try? JSONDecoder().decode([String: CacheEntry].self, from: data) {
            // Prune anything already past the cap on load.
            let now = Date()
            cache = decoded.filter { now.timeIntervalSince($0.value.storedAt) < Self.cacheLifetime }
        }
    }

    /// The one entry point. `tmdbId` is the catalog record's
    /// stored string (the Xtream contract carries it as text);
    /// anything unparseable, zero, or negative resolves to nil
    /// without any work.
    func details(kind: TMDBKind, tmdbId: String?) async -> TMDBDetails? {
        // DORMANCY GATE: no key → nil immediately. No cache read,
        // no request, no state change. This line is the proof the
        // whole layer is inert until the owner supplies a key.
        guard TMDBClient.isEnabled else { return nil }

        guard let raw = tmdbId?.trimmingCharacters(in: .whitespacesAndNewlines),
              let id = Int(raw), id > 0 else { return nil }
        let key = "\(kind.rawValue):\(id)"

        if let entry = cache[key] {
            if Date().timeIntervalSince(entry.storedAt) < Self.cacheLifetime {
                return entry.details
            }
            cache.removeValue(forKey: key)
            persistCache()
        }

        if let task = inFlight[key] {
            switch await task.value {
            case .resolved(let details): return details
            case .failed: return nil
            }
        }

        let task = Task<Resolution, Never> {
            switch await TMDBClient.lookup(kind: kind, id: id) {
            case .found(let details): return .resolved(details)
            case .notFound: return .resolved(nil)
            case .failed: return .failed
            }
        }
        inFlight[key] = task
        let resolution = await task.value
        inFlight.removeValue(forKey: key)

        switch resolution {
        case .resolved(let details):
            cache[key] = CacheEntry(details: details, storedAt: Date())
            persistCache()
            return details
        case .failed:
            return nil
        }
    }

    private func persistCache() {
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }
}
