import Foundation

/// Build 80 (item 10): cast photos from FREE, key-less public
/// sources — Wikidata + Wikipedia — at the owner's decision
/// (provider cast data carries names only, so detail pages showed
/// monograms).
///
/// Resolution for one name:
///  1. `wbsearchentities` finds candidate entities for the name.
///  2. Each candidate is verified through `wbgetentities`
///     (claims + enwiki sitelink):
///       - instance of (P31) must include Q5 (human), AND
///       - occupation (P106) must include an acting occupation
///         (Q33999 actor, Q10800557 film actor, Q2259451 stage
///         actor) or the English description must say actor/
///         actress, AND
///       - an image must exist: P18 (Wikimedia Commons file), or
///         the enwiki article's lead thumbnail as the fallback for
///         the SAME verified entity.
///  3. WRONG-PERSON GUARD: a photo is used ONLY when exactly ONE
///     candidate passes every check. Zero or 2+ qualifying
///     candidates → NO photo (the monogram stays). A missing photo
///     is acceptable; a wrong person's photo is a defect.
///
/// Results (photo AND no-photo) persist in UserDefaults keyed by
/// the normalized name, so repeat visits never re-query. Lookups
/// run only when a detail page with cast is opened, are deduped
/// in flight, and never block rendering — the cast row shows
/// monograms immediately and swaps photos in as they arrive.
actor CastPhotoResolver {
    static let shared = CastPhotoResolver()

    /// Persistent cache: normalized name → image URL string for
    /// a verified photo; a resolved NO-PHOTO result is stored as
    /// `neg:<unixSeconds>` (build 96, Detail #1) so it EXPIRES —
    /// build 95 kept verified negatives forever, so a photo added
    /// to Wikidata later (or a name that only failed the
    /// exactly-one-candidate guard while data was thin) could
    /// never surface on that device. Legacy `""` entries (the
    /// pre-build-96 negative marker, whose age is unknowable)
    /// are treated as already expired and re-resolved once.
    private var cache: [String: String]
    private var inFlight: [String: Task<Resolution, Never>] = [:]

    /// Build 96 (Detail #1): how long a verified NO-PHOTO result
    /// is trusted before the name is looked up again.
    private static let negativeTTL: TimeInterval = 30 * 24 * 3600
    private static let negativePrefix = "neg:"

    /// Build 95 (errors): the key moves v1 → v2. The v1 cache
    /// persisted EVERY nil result as a permanent no-photo —
    /// including names whose one lookup merely hit a transient
    /// network failure or a Wikimedia rate-limit (a cast row
    /// fires a burst of lookups at once) — so those people kept
    /// initials forever even though a photo exists (the mixed
    /// photo/initials cast rows in the owner's frames). v1
    /// entries cannot be told apart from verified negatives,
    /// so the cache starts over under v2 and, from now on,
    /// only COMPLETED resolutions are persisted (see
    /// `Resolution.failed`).
    private static let cacheKey = "castphoto.cache.v2"
    /// Build 95 (errors): Q10798782 (television actor) added —
    /// TV cast members (the common detail-page case) often
    /// carry only that occupation on Wikidata and previously
    /// failed the actor gate unless their English description
    /// happened to rescue them.
    private static let actorOccupations: Set<String> = ["Q33999", "Q10800557", "Q2259451", "Q10798782"]

    init() {
        cache = UserDefaults.standard.dictionary(forKey: Self.cacheKey) as? [String: String] ?? [:]
    }

    /// The outcome of one lookup. `failed` (a request failed —
    /// offline, timeout, rate-limit, undecodable response) is
    /// kept strictly apart from `noPhoto` (the lookup completed
    /// and verified there is no usable photo): only completed
    /// outcomes may be persisted, otherwise one bad moment
    /// poisons the name for the life of the cache.
    private enum Resolution {
        case photo(URL)
        case noPhoto
        case failed
    }

    /// The verified photo URL for a cast name, or nil (monogram).
    func photo(for name: String) async -> URL? {
        let key = Self.normalize(name)
        guard !key.isEmpty else { return nil }
        if let cached = cache[key] {
            if cached.isEmpty || cached.hasPrefix(Self.negativePrefix) {
                // A negative entry: honoured only inside its TTL.
                // An expired (or legacy un-timestamped) entry is
                // dropped and the name re-resolves below.
                if Self.negativeIsFresh(cached) { return nil }
                cache[key] = nil
                UserDefaults.standard.set(cache, forKey: Self.cacheKey)
            } else {
                return URL(string: cached)
            }
        }
        if let task = inFlight[key] {
            switch await task.value {
            case .photo(let url): return url
            case .noPhoto, .failed: return nil
            }
        }
        let queryName = Self.queryName(from: name)
        let task = Task<Resolution, Never> { await self.resolve(queryName: queryName) }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        switch result {
        case .photo(let url):
            cache[key] = url.absoluteString
            UserDefaults.standard.set(cache, forKey: Self.cacheKey)
            return url
        case .noPhoto:
            // Build 96 (Detail #1): timestamped negative — see
            // the cache declaration. Only COMPLETED resolutions
            // reach this write (build 95's `.failed` rule).
            cache[key] = Self.negativePrefix + String(Int(Date().timeIntervalSince1970))
            UserDefaults.standard.set(cache, forKey: Self.cacheKey)
            return nil
        case .failed:
            // Not persisted: the next detail open retries.
            return nil
        }
    }

    // MARK: - Resolution

    private func resolve(queryName: String) async -> Resolution {
        guard let searchData = await fetchJSON(
            "https://www.wikidata.org/w/api.php?action=wbsearchentities&search=\(Self.encode(queryName))&language=en&format=json&limit=5"
        ),
        let search = try? JSONDecoder().decode(WikiSearchResponse.self, from: searchData) else {
            return .failed
        }
        let candidateIds = search.search.map(\.id).filter { !$0.isEmpty }
        guard !candidateIds.isEmpty else { return .noPhoto }

        var qualifying: [URL] = []
        var anyFetchFailed = false
        for id in candidateIds {
            switch await verifiedPhoto(entityId: id) {
            case .photo(let url):
                qualifying.append(url)
            case .rejected:
                break
            case .fetchFailed:
                anyFetchFailed = true
            }
        }
        // The guard: exactly ONE fully-verified person may supply
        // the photo; ambiguity resolves to NO photo.
        if qualifying.count == 1, let url = qualifying.first {
            return .photo(url)
        }
        // No photo AND at least one candidate could not even be
        // fetched: the verdict is unknown, not negative — leave
        // the name uncached so a later open can retry.
        if qualifying.isEmpty && anyFetchFailed {
            return .failed
        }
        return .noPhoto
    }

    /// The per-candidate verdict: `.photo` when the entity is a
    /// human actor WITH an image (P18 first; the enwiki lead image
    /// of the same entity as fallback), `.rejected` when the
    /// entity was fetched and verified to fail a gate or carry
    /// no image, `.fetchFailed` when a request failed and no
    /// verdict was possible.
    private enum CandidateResult {
        case photo(URL)
        case rejected
        case fetchFailed
    }

    private func verifiedPhoto(entityId: String) async -> CandidateResult {
        guard let data = await fetchJSON(
            "https://www.wikidata.org/w/api.php?action=wbgetentities&ids=\(entityId)&props=claims%7Cdescriptions%7Csitelinks&languages=en&format=json"
        ),
        let response = try? JSONDecoder().decode(WikiEntitiesResponse.self, from: data),
        let entity = response.entities[entityId] else {
            return .fetchFailed
        }
        // Person gate: instance of Q5 (human).
        guard entity.claims["P31"]?.contains(where: { $0.mainsnak.datavalue?.entityId == "Q5" }) == true else {
            return .rejected
        }
        // Actor gate: an acting occupation, or an English
        // description that says actor/actress.
        let occupations = Set((entity.claims["P106"] ?? []).compactMap { $0.mainsnak.datavalue?.entityId })
        let description = entity.descriptions["en"]?.value.lowercased() ?? ""
        let isActor = !occupations.isDisjoint(with: Self.actorOccupations)
            || description.contains("actor") || description.contains("actress")
        guard isActor else { return .rejected }

        // Image: P18 → Wikimedia Commons file path.
        if let fileName = entity.claims["P18"]?.first?.mainsnak.datavalue?.stringValue,
           !fileName.isEmpty {
            let encoded = Self.encode(fileName.replacingOccurrences(of: " ", with: "_"))
            // Build 95 (img integration): width 336 (2x the
            // 168 px @3x the 56 pt cast circle crops from), so
            // landscape-ratio photos keep enough height for the
            // aspect-fill crop instead of upscaling soft.
            if let url = URL(string: "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=336") {
                return .photo(url)
            }
            return .rejected
        }
        // Fallback: the SAME entity's English Wikipedia article
        // lead image (identity stays anchored to the verified
        // entity — no new wrong-person risk).
        if let title = entity.sitelinks["enwiki"]?.title, !title.isEmpty {
            let encoded = Self.encode(title.replacingOccurrences(of: " ", with: "_"))
            guard let summaryData = await fetchJSON("https://en.wikipedia.org/api/rest_v1/page/summary/\(encoded)") else {
                return .fetchFailed
            }
            guard let summary = try? JSONDecoder().decode(WikiSummaryResponse.self, from: summaryData) else {
                return .fetchFailed
            }
            if summary.type != "disambiguation",
               let thumb = summary.thumbnail?.source, !thumb.isEmpty,
               let url = URL(string: thumb) {
                return .photo(url)
            }
        }
        return .rejected
    }

    // MARK: - Helpers

    private func fetchJSON(_ urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("SuperX/2.4 (iOS; cast photo lookup)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }
        return data
    }

    /// Build 96 (Detail #1): is a stored negative entry still
    /// inside its TTL? Legacy `""` entries carry no timestamp
    /// and are never fresh; a malformed `neg:` value is likewise
    /// treated as expired rather than trusted forever.
    private static func negativeIsFresh(_ value: String) -> Bool {
        guard value.hasPrefix(negativePrefix),
              let stamp = TimeInterval(String(value.dropFirst(negativePrefix.count))) else {
            return false
        }
        return Date().timeIntervalSince1970 - stamp < negativeTTL
    }

    private static func normalize(_ name: String) -> String {
        name.lowercased()
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The lookup name: provider cast strings sometimes carry a
    /// parenthetical note ("Name (voice)") — query the bare name.
    private static func queryName(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let paren = trimmed.firstIndex(of: "(") {
            return String(trimmed[..<paren]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}

// MARK: - Wire models (defensive, all optional where the API varies)

private struct WikiSearchResponse: Decodable {
    struct Hit: Decodable { let id: String }
    let search: [Hit]
}

private struct WikiEntitiesResponse: Decodable {
    struct Entity: Decodable {
        struct Claim: Decodable {
            struct Snak: Decodable {
                /// A claim's datavalue: entity-valued claims (P31,
                /// P106) carry an object with an id; P18 carries a
                /// plain string (the Commons file name). Decode
                /// leniently into one of the two slots.
                struct DataValue: Decodable {
                    struct EntityId: Decodable { let id: String? }
                    let entityId: String?
                    let stringValue: String?
                    enum CodingKeys: String, CodingKey { case value }
                    init(from decoder: Decoder) throws {
                        let container = try decoder.container(keyedBy: CodingKeys.self)
                        if let text = try? container.decode(String.self, forKey: .value) {
                            stringValue = text
                            entityId = nil
                        } else if let object = try? container.decode(EntityId.self, forKey: .value) {
                            entityId = object.id
                            stringValue = nil
                        } else {
                            stringValue = nil
                            entityId = nil
                        }
                    }
                }
                let datavalue: DataValue?
            }
            let mainsnak: Snak
        }
        struct Description: Decodable { let value: String }
        struct Sitelink: Decodable { let title: String? }
        let claims: [String: [Claim]]
        let descriptions: [String: Description]
        let sitelinks: [String: Sitelink]

        enum CodingKeys: String, CodingKey { case claims, descriptions, sitelinks }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Missing pieces decode as empty — the gates then
            // simply fail closed (no photo) for that entity.
            claims = try container.decodeIfPresent([String: [Claim]].self, forKey: .claims) ?? [:]
            descriptions = try container.decodeIfPresent([String: Description].self, forKey: .descriptions) ?? [:]
            sitelinks = try container.decodeIfPresent([String: Sitelink].self, forKey: .sitelinks) ?? [:]
        }
    }
    let entities: [String: Entity]
}

private struct WikiSummaryResponse: Decodable {
    struct Thumbnail: Decodable { let source: String? }
    let type: String?
    let thumbnail: Thumbnail?
}
