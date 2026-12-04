import Foundation

// MARK: - Safe Decoder Extension
extension KeyedDecodingContainer {
    func decodeFlexibleStringIfPresent(forKey key: K) -> String? {
        if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
            return stringValue
        } else if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
            return String(intValue)
        } else if let doubleValue = try? decodeIfPresent(Double.self, forKey: key) {
            return String(doubleValue)
        }
        return nil
    }
    
    func decodeFlexibleIntIfPresent(forKey key: K) -> Int? {
        if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
            return intValue
        } else if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
            // Panels also send integer fields as float-strings
            // ("3600.0") or padded (" 42") — a strict Int() parse
            // dropped those to nil.
            let trimmed = stringValue.trimmingCharacters(in: .whitespaces)
            if let intValue = Int(trimmed) { return intValue }
            return Double(trimmed).map { Int($0) }
        } else if let doubleValue = try? decodeIfPresent(Double.self, forKey: key) {
            return Int(doubleValue)
        }
        return nil
    }

    func decodeFlexibleDoubleIfPresent(forKey key: K) -> Double? {
        if let doubleValue = try? decodeIfPresent(Double.self, forKey: key) {
            return doubleValue
        } else if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(intValue)
        } else if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
            // Panels commonly send rating fields as strings
            // ("4.5"); a strict Double decode dropped them to nil.
            return Double(stringValue.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

// MARK: - Auth
struct XtreamAuthResponse: Codable {
    let userInfo: XtreamUserInfo?
    let serverInfo: XtreamServerInfo?
    
    enum CodingKeys: String, CodingKey {
        case userInfo = "user_info"
        case serverInfo = "server_info"
    }
    
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        userInfo = try? container?.decodeIfPresent(XtreamUserInfo.self, forKey: .userInfo)
        serverInfo = try? container?.decodeIfPresent(XtreamServerInfo.self, forKey: .serverInfo)
    }
}

struct XtreamUserInfo: Codable {
    let username: String?
    let password: String?
    let message: String?
    let auth: Int?
    let status: String?
    let expDate: String?
    let isTrial: String?
    let activeCons: String?
    let createdAt: String?
    let maxConnections: String?
    /// e.g. ["m3u8", "ts", "rtmp"] — used to prefer a seekable `.m3u8` timeshift
    /// extension when available. Some panels send this as a comma-joined string
    /// rather than a JSON array, so decoding is tolerant (nil = unknown).
    let allowedOutputFormats: [String]?

    enum CodingKeys: String, CodingKey {
        case username, password, message, auth, status
        case expDate = "exp_date"
        case isTrial = "is_trial"
        case activeCons = "active_cons"
        case createdAt = "created_at"
        case maxConnections = "max_connections"
        case allowedOutputFormats = "allowed_output_formats"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        username = container?.decodeFlexibleStringIfPresent(forKey: .username)
        password = container?.decodeFlexibleStringIfPresent(forKey: .password)
        message = container?.decodeFlexibleStringIfPresent(forKey: .message)
        auth = container?.decodeFlexibleIntIfPresent(forKey: .auth)
        status = container?.decodeFlexibleStringIfPresent(forKey: .status)
        expDate = container?.decodeFlexibleStringIfPresent(forKey: .expDate)
        isTrial = container?.decodeFlexibleStringIfPresent(forKey: .isTrial)
        activeCons = container?.decodeFlexibleStringIfPresent(forKey: .activeCons)
        createdAt = container?.decodeFlexibleStringIfPresent(forKey: .createdAt)
        maxConnections = container?.decodeFlexibleStringIfPresent(forKey: .maxConnections)
        allowedOutputFormats = try? container?.decodeIfPresent([String].self, forKey: .allowedOutputFormats)
    }
}

struct XtreamServerInfo: Codable {
    let url: String?
    let port: String?
    let httpsPort: String?
    let serverProtocol: String?
    let rtmpPort: String?
    let timezone: String?
    let timeNow: String?
    /// Unix epoch (UTC) of the panel's "now" — used to derive the panel's UTC
    /// offset when `timezone` is missing or an invalid IANA name.
    let timestampNow: Int?

    enum CodingKeys: String, CodingKey {
        case url, port
        case httpsPort = "https_port"
        case serverProtocol = "server_protocol"
        case rtmpPort = "rtmp_port"
        case timezone
        case timeNow = "time_now"
        case timestampNow = "timestamp_now"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        url = container?.decodeFlexibleStringIfPresent(forKey: .url)
        port = container?.decodeFlexibleStringIfPresent(forKey: .port)
        httpsPort = container?.decodeFlexibleStringIfPresent(forKey: .httpsPort)
        serverProtocol = container?.decodeFlexibleStringIfPresent(forKey: .serverProtocol)
        rtmpPort = container?.decodeFlexibleStringIfPresent(forKey: .rtmpPort)
        timezone = container?.decodeFlexibleStringIfPresent(forKey: .timezone)
        timeNow = container?.decodeFlexibleStringIfPresent(forKey: .timeNow)
        timestampNow = container?.decodeFlexibleIntIfPresent(forKey: .timestampNow)
    }
}

// MARK: - Category
struct XtreamCategory: Codable, Identifiable {
    let categoryId: String?
    let categoryName: String?
    let parentId: Int?
    
    // Deterministic fallback: generating a new UUID on every access both broke the SwiftUI diff
    // and made every re-sync add a new duplicate category row to the DB
    // (the id is the upsert key).
    var id: String { categoryId ?? "noid-\(categoryName ?? "")" }
    
    enum CodingKeys: String, CodingKey {
        case categoryId = "category_id"
        case categoryName = "category_name"
        case parentId = "parent_id"
    }
    
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        categoryId = container?.decodeFlexibleStringIfPresent(forKey: .categoryId)
        categoryName = container?.decodeFlexibleStringIfPresent(forKey: .categoryName)
        parentId = container?.decodeFlexibleIntIfPresent(forKey: .parentId)
    }
}

// MARK: - Streams
struct XtreamLiveStream: Codable, Identifiable {
    let streamId: Int?
    let streamIcon: String?
    let epgChannelId: String?
    let name: String?
    let categoryId: String?
    let isAdult: Int?
    /// Catch-up flags — present in raw `get_live_streams` JSON, previously undecoded.
    let tvArchive: Int?
    let tvArchiveDuration: Int?
    /// Build 61 (B8, H5): the provider's channel number (`num`),
    /// present in raw get_live_streams JSON, previously undecoded.
    let num: Int?

    var id: Int { streamId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case streamId = "stream_id"
        case streamIcon = "stream_icon"
        case epgChannelId = "epg_channel_id"
        case name
        case categoryId = "category_id"
        case isAdult = "is_adult"
        case tvArchive = "tv_archive"
        case tvArchiveDuration = "tv_archive_duration"
        case num
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        streamId = container?.decodeFlexibleIntIfPresent(forKey: .streamId)
        streamIcon = container?.decodeFlexibleStringIfPresent(forKey: .streamIcon)
        epgChannelId = container?.decodeFlexibleStringIfPresent(forKey: .epgChannelId)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        categoryId = container?.decodeFlexibleStringIfPresent(forKey: .categoryId)
        isAdult = container?.decodeFlexibleIntIfPresent(forKey: .isAdult)
        tvArchive = container?.decodeFlexibleIntIfPresent(forKey: .tvArchive)
        tvArchiveDuration = container?.decodeFlexibleIntIfPresent(forKey: .tvArchiveDuration)
        num = container?.decodeFlexibleIntIfPresent(forKey: .num)
    }
}

struct XtreamVODStream: Codable, Identifiable {
    let streamId: Int?
    let name: String?
    let streamIcon: String?
    let categoryId: String?
    let rating: String?
    let containerExtension: String?
    let isAdult: Int?
    let added: String?
    /// `rating_5based` is part of the get_vod_streams payload but
    /// was never decoded — list-imported movies kept a nil
    /// rating5Based until (unless) a detail fetch filled it, so
    /// Top Rated / rating sorts silently ignored the panel's
    /// 5-based score for every catalog movie.
    let rating5Based: Double?

    var id: Int { streamId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case streamId = "stream_id"
        case name
        case streamIcon = "stream_icon"
        case categoryId = "category_id"
        case rating
        case containerExtension = "container_extension"
        case isAdult = "is_adult"
        case added
        case rating5Based = "rating_5based"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        streamId = container?.decodeFlexibleIntIfPresent(forKey: .streamId)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        streamIcon = container?.decodeFlexibleStringIfPresent(forKey: .streamIcon)
        categoryId = container?.decodeFlexibleStringIfPresent(forKey: .categoryId)
        rating = container?.decodeFlexibleStringIfPresent(forKey: .rating)
        containerExtension = container?.decodeFlexibleStringIfPresent(forKey: .containerExtension)
        isAdult = container?.decodeFlexibleIntIfPresent(forKey: .isAdult)
        added = container?.decodeFlexibleStringIfPresent(forKey: .added)
        rating5Based = container?.decodeFlexibleDoubleIfPresent(forKey: .rating5Based)
    }
}

struct XtreamSeries: Codable, Identifiable {
    let seriesId: Int?
    let name: String?
    let cover: String?
    let plot: String?
    let cast: String?
    let director: String?
    let genre: String?
    let releaseDate: String?
    let rating: String?
    let categoryId: String?
    let youtubeTrailer: String?
    let lastModified: String?
    /// Same drop as VOD: `rating_5based` and `backdrop_path` are
    /// in the get_series payload but were never decoded, so a
    /// list-imported series had no 5-based rating and no backdrop
    /// until its detail page was opened.
    let rating5Based: Double?
    let backdropPath: [String]?

    var id: Int { seriesId ?? 0 }

    enum CodingKeys: String, CodingKey {
        case seriesId = "series_id"
        case name, cover, plot, cast, director, genre, rating
        case categoryId = "category_id"
        case releaseDate = "releaseDate"
        case youtubeTrailer = "youtube_trailer"
        case lastModified = "last_modified"
        case rating5Based = "rating_5based"
        case backdropPath = "backdrop_path"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        seriesId = container?.decodeFlexibleIntIfPresent(forKey: .seriesId)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        cover = container?.decodeFlexibleStringIfPresent(forKey: .cover)
        plot = container?.decodeFlexibleStringIfPresent(forKey: .plot)
        cast = container?.decodeFlexibleStringIfPresent(forKey: .cast)
        director = container?.decodeFlexibleStringIfPresent(forKey: .director)
        genre = container?.decodeFlexibleStringIfPresent(forKey: .genre)
        rating = container?.decodeFlexibleStringIfPresent(forKey: .rating)
        categoryId = container?.decodeFlexibleStringIfPresent(forKey: .categoryId)
        releaseDate = container?.decodeFlexibleStringIfPresent(forKey: .releaseDate)
        youtubeTrailer = container?.decodeFlexibleStringIfPresent(forKey: .youtubeTrailer)
        lastModified = container?.decodeFlexibleStringIfPresent(forKey: .lastModified)
        rating5Based = container?.decodeFlexibleDoubleIfPresent(forKey: .rating5Based)
        backdropPath = Self.decodeBackdropPaths(container)
    }

    /// Mirrors `XtreamSeriesDetails.decodeBackdropPaths`: panels
    /// send `backdrop_path` as an array (first element often an
    /// empty string) or as a plain string; normalize to non-empty
    /// trimmed values, nil when nothing usable remains.
    private static func decodeBackdropPaths(
        _ container: KeyedDecodingContainer<CodingKeys>?
    ) -> [String]? {
        guard let container else { return nil }
        var raw: [String] = []
        if let arr = try? container.decodeIfPresent([String].self, forKey: .backdropPath) {
            raw = arr
        } else if let s = container.decodeFlexibleStringIfPresent(forKey: .backdropPath) {
            raw = [s]
        }
        let cleaned = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }
}

// MARK: - Error-Safe Decodable
struct FailableDecodable<Base: Decodable>: Decodable {
    let base: Base?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.base = try? container.decode(Base.self)
    }
}

// MARK: - Series Info
struct XtreamSeriesInfoResponse: Codable {
    let seasons: [XtreamSeason]?
    let info: XtreamSeriesDetails?
    let episodes: [String: [XtreamEpisode]]?

    enum CodingKeys: String, CodingKey {
        case seasons, info, episodes
    }

    /// Build 66 (W4, item 5a): tolerant per-field decoding, mirroring
    /// the FailableDecodable pattern used for catalog lists. Panels
    /// send this payload in messy shapes — `episodes` as `[]` instead
    /// of a dictionary, `seasons` as an object keyed by season number
    /// instead of an array, `info` as `[]` instead of an object — and
    /// the old synthesized decode failed the WHOLE response on any
    /// one of them. Each top-level field now decodes independently:
    /// a malformed field lands as nil and the others survive.
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        seasons = Self.decodeSeasons(container)
        info = container.flatMap { c in
            (try? c.decodeIfPresent(XtreamSeriesDetails.self, forKey: .info)) ?? nil
        }
        episodes = Self.decodeEpisodes(container)
    }

    private static func decodeSeasons(
        _ container: KeyedDecodingContainer<CodingKeys>?
    ) -> [XtreamSeason]? {
        guard let container else { return nil }
        // Array form (lossy per element, like the catalog lists).
        if let array = (try? container.decodeIfPresent(
            [FailableDecodable<XtreamSeason>].self, forKey: .seasons)) ?? nil {
            return array.compactMap { $0.base }
        }
        // Object form: { "1": {…season…}, "2": {…} } — order by the
        // numeric key so the array matches panel order as closely
        // as the payload allows.
        if let object = (try? container.decodeIfPresent(
            [String: FailableDecodable<XtreamSeason>].self, forKey: .seasons)) ?? nil {
            let orderedKeys = object.keys.sorted {
                (Int($0.trimmingCharacters(in: .whitespaces)) ?? Int.max)
                    < (Int($1.trimmingCharacters(in: .whitespaces)) ?? Int.max)
            }
            return orderedKeys.compactMap { object[$0]?.base }
        }
        return nil
    }

    private static func decodeEpisodes(
        _ container: KeyedDecodingContainer<CodingKeys>?
    ) -> [String: [XtreamEpisode]]? {
        guard let container else { return nil }
        // Dictionary form (lossy per episode). The `[]` array form
        // fails this decode and lands as nil — same as absent.
        if let dict = (try? container.decodeIfPresent(
            [String: [FailableDecodable<XtreamEpisode>]].self, forKey: .episodes)) ?? nil {
            return dict.mapValues { $0.compactMap { $0.base } }
        }
        return nil
    }
}

extension XtreamSeriesInfoResponse {
    /// Episodes regrouped by numeric season, since panels key the dictionary
    /// inconsistently ("1", "01", " 1" all mean season 1).
    var episodesBySeasonNumber: [Int: [XtreamEpisode]] {
        var grouped: [Int: [XtreamEpisode]] = [:]
        for (key, eps) in episodes ?? [:] {
            guard let number = Int(key.trimmingCharacters(in: .whitespaces)) else { continue }
            grouped[number, default: []].append(contentsOf: eps)
        }
        return grouped
    }

    /// Every season worth persisting: the ones the panel declares, plus one for
    /// each episode bucket the `seasons` array fails to cover. The two are
    /// routinely out of sync (a panel may list season 1 while keying its
    /// episodes under "2"), and an uncovered bucket would otherwise be dropped.
    var resolvedSeasons: [(number: Int, metadata: XtreamSeason?)] {
        var order: [Int] = []
        var metadata: [Int: XtreamSeason] = [:]

        for season in seasons ?? [] {
            guard let number = season.seasonNumber else { continue }
            if metadata[number] == nil { order.append(number) }
            metadata[number] = season
        }

        for number in episodesBySeasonNumber.keys.sorted() where metadata[number] == nil {
            order.append(number)
        }

        return order.map { ($0, metadata[$0]) }
    }
}

struct XtreamSeriesDetails: Codable {
    let name: String?
    let cover: String?
    let plot: String?
    let cast: String?
    let director: String?
    let genre: String?
    let releaseDate: String?
    let rating: String?
    let lastModified: String?
    let rating5Based: Double?
    let backdropPath: [String]?
    let youtubeTrailer: String?
    let episodeRunTime: String?
    /// Build 61 (B8, metadata completion): get_series_info also
    /// returns the category id — previously undecoded.
    let categoryId: String?
    /// Build 96 (TMDB-ready): get_series_info's TMDB id, decoded
    /// exactly as the movie path decodes it in `XtreamVODInfo`
    /// (flexible string — panels send it as text or number).
    /// Series records carried no TMDB id at any layer before
    /// this; it is persisted on detail open (see the series
    /// enrichment closure in SeriesDetailView) and keys the
    /// dormant TMDB enrichment.
    let tmdbId: String?

    enum CodingKeys: String, CodingKey {
        case name, cover, plot, cast, director, genre, rating
        case releaseDate = "releaseDate"
        case lastModified = "last_modified"
        case rating5Based = "rating_5based"
        case backdropPath = "backdrop_path"
        case youtubeTrailer = "youtube_trailer"
        case episodeRunTime = "episode_run_time"
        case categoryId = "category_id"
        case tmdbId = "tmdb_id"
    }
    
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        cover = container?.decodeFlexibleStringIfPresent(forKey: .cover)
        plot = container?.decodeFlexibleStringIfPresent(forKey: .plot)
        cast = container?.decodeFlexibleStringIfPresent(forKey: .cast)
        director = container?.decodeFlexibleStringIfPresent(forKey: .director)
        genre = container?.decodeFlexibleStringIfPresent(forKey: .genre)
        rating = container?.decodeFlexibleStringIfPresent(forKey: .rating)
        releaseDate = container?.decodeFlexibleStringIfPresent(forKey: .releaseDate)
        lastModified = container?.decodeFlexibleStringIfPresent(forKey: .lastModified)
        rating5Based = container?.decodeFlexibleDoubleIfPresent(forKey: .rating5Based)
        backdropPath = Self.decodeBackdropPaths(container)
        youtubeTrailer = container?.decodeFlexibleStringIfPresent(forKey: .youtubeTrailer)
        episodeRunTime = container?.decodeFlexibleStringIfPresent(forKey: .episodeRunTime)
        categoryId = container?.decodeFlexibleStringIfPresent(forKey: .categoryId)
        tmdbId = container?.decodeFlexibleStringIfPresent(forKey: .tmdbId)
    }

    /// Round 19 (R19-2): panels are inconsistent about
    /// `backdrop_path` — most return an ARRAY of URLs whose FIRST
    /// element is often an empty string, some return a plain STRING,
    /// and some return relative TMDB paths. The old strict
    /// `[String]` decode plus `backdropPath?.first` at the call
    /// sites let an empty/unloadable value reach the image loader
    /// (which then failed and showed the warning placeholder).
    /// Normalize here: accept array or string, trim, drop empties.
    fileprivate static func decodeBackdropPaths(
        _ container: KeyedDecodingContainer<CodingKeys>?
    ) -> [String]? {
        guard let container else { return nil }
        var raw: [String] = []
        if let arr = try? container.decodeIfPresent([String].self, forKey: .backdropPath) {
            raw = arr
        } else if let s = container.decodeFlexibleStringIfPresent(forKey: .backdropPath) {
            raw = [s]
        }
        let cleaned = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }

}

struct XtreamSeason: Codable, Identifiable {
    let name: String?
    let seasonNumber: Int?
    let cover: String?
    let overview: String?
    let airDate: String?
    let episodeCount: Int?
    let voteAverage: Double?
    
    // Xtream uses season number for some things, but let's give a default ID
    var id: String { "\(seasonNumber ?? 0)" }
    
    enum CodingKeys: String, CodingKey {
        case name
        case seasonNumber = "season_number"
        case cover
        case overview
        case airDate = "air_date"
        case episodeCount = "episode_count"
        case voteAverage = "vote_average"
    }
    
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        seasonNumber = container?.decodeFlexibleIntIfPresent(forKey: .seasonNumber)
        cover = container?.decodeFlexibleStringIfPresent(forKey: .cover)
        overview = container?.decodeFlexibleStringIfPresent(forKey: .overview)
        airDate = container?.decodeFlexibleStringIfPresent(forKey: .airDate)
        episodeCount = container?.decodeFlexibleIntIfPresent(forKey: .episodeCount)
        voteAverage = container?.decodeFlexibleDoubleIfPresent(forKey: .voteAverage)
    }
}

struct XtreamEpisode: Codable, Identifiable {
    let id: String? // "1234"
    let episodeNum: Int?
    let title: String?
    let containerExtension: String?
    let info: XtreamEpisodeInfo?
    // Build 81 (item 5a): many panels carry the episode still at
    // the TOP level of the episode object (`cover`, `cover_big` or
    // `image`) rather than inside `info` — build 80 and earlier
    // never read them, so those stills were dropped at parse time
    // and the cards fell back to placeholders even though the data
    // carried a picture.
    let cover: String?
    let coverBig: String?
    let image: String?

    enum CodingKeys: String, CodingKey {
        case id
        case episodeNum = "episode_num"
        case title
        case containerExtension = "container_extension"
        case info
        case cover
        case coverBig = "cover_big"
        case image
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        id = container?.decodeFlexibleStringIfPresent(forKey: .id)
        episodeNum = container?.decodeFlexibleIntIfPresent(forKey: .episodeNum)
        title = container?.decodeFlexibleStringIfPresent(forKey: .title)
        containerExtension = container?.decodeFlexibleStringIfPresent(forKey: .containerExtension)
        info = try? container?.decodeIfPresent(XtreamEpisodeInfo.self, forKey: .info)
        cover = container?.decodeFlexibleStringIfPresent(forKey: .cover)
        coverBig = container?.decodeFlexibleStringIfPresent(forKey: .coverBig)
        image = container?.decodeFlexibleStringIfPresent(forKey: .image)
    }
}

extension XtreamEpisode {
    /// Build 81 (item 5a): the episode's still, resolved from
    /// EVERY field panels actually use for it — `info.movie_image`,
    /// `info.cover`, `info.cover_big`, then the episode object's
    /// own top-level `cover` / `cover_big` / `image`. First
    /// non-empty wins. Before build 81 the DB write read only the
    /// first two, so stills carried in any other field were lost
    /// at import even though the payload contained them.
    var stillURLString: String? {
        let candidates = [info?.movieImage, info?.cover, info?.coverBig, cover, coverBig, image]
        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

struct XtreamEpisodeInfo: Codable {
    let plot: String?
    let duration: String?
    let rating: String?
    let cover: String?
    let movieImage: String?
    // Build 81 (item 5a): `cover_big` inside `info` is the
    // standard episode-still field on many panels and was never
    // decoded — the single biggest parse-side cause of missing
    // episode stills (see XtreamEpisode.stillURLString).
    let coverBig: String?

    enum CodingKeys: String, CodingKey {
        case plot, duration, rating, cover
        case movieImage = "movie_image"
        case coverBig = "cover_big"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        plot = container?.decodeFlexibleStringIfPresent(forKey: .plot)
        duration = container?.decodeFlexibleStringIfPresent(forKey: .duration)
        rating = container?.decodeFlexibleStringIfPresent(forKey: .rating)
        cover = container?.decodeFlexibleStringIfPresent(forKey: .cover)
        movieImage = container?.decodeFlexibleStringIfPresent(forKey: .movieImage)
        coverBig = container?.decodeFlexibleStringIfPresent(forKey: .coverBig)
    }
}
// MARK: - VOD Info
struct XtreamVODInfoResponse: Codable {
    let info: XtreamVODInfo?
    let movieData: XtreamVODMovieData?

    enum CodingKeys: String, CodingKey {
        case info
        case movieData = "movie_data"
    }

    /// Build 66 (W4, item 5a): tolerant per-field decoding, mirroring
    /// the FailableDecodable pattern used for catalog lists. Panels
    /// sometimes send `info` / `movie_data` as `[]` instead of an
    /// object; the old synthesized decode failed the WHOLE response
    /// on that. Each field now decodes independently — a malformed
    /// field lands as nil and the other survives.
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        info = container.flatMap { c in
            (try? c.decodeIfPresent(XtreamVODInfo.self, forKey: .info)) ?? nil
        }
        movieData = container.flatMap { c in
            (try? c.decodeIfPresent(XtreamVODMovieData.self, forKey: .movieData)) ?? nil
        }
    }
}

struct XtreamVODInfo: Codable {
    let name: String?
    let movieImage: String?
    let coverBig: String?
    let plot: String?
    let cast: String?
    let director: String?
    let genre: String?
    let releaseDate: String?
    let rating: String?
    let backdropPath: [String]?
    let youtubeTrailer: String?
    let duration: String?
    let durationSecs: Int?
    let tmdbId: String?
    let kinopoiskURL: String?
    // Build 61 (B8, metadata completion): the remaining fields
    // get_vod_info commonly returns, previously undecoded. All
    // optional — panels that omit them decode nil and the detail
    // page simply shows nothing for them.
    let actors: String?
    let descriptionText: String?
    let originalName: String?
    let age: String?
    let mpaaRating: String?
    let country: String?
    let bitrate: String?
    let status: String?
    let rating5Based: Double?

    enum CodingKeys: String, CodingKey {
        case name, plot, cast, director, genre, rating, duration
        case movieImage = "movie_image"
        case coverBig = "cover_big"
        case releaseDate = "releasedate"
        case backdropPath = "backdrop_path"
        case youtubeTrailer = "youtube_trailer"
        case durationSecs = "duration_secs"
        case tmdbId = "tmdb_id"
        case kinopoiskURL = "kinopoisk_url"
        case actors
        case descriptionText = "description"
        case originalName = "o_name"
        case age
        case mpaaRating = "mpaa_rating"
        case country
        case bitrate
        case status
        case rating5Based = "rating_5based"
    }

    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        movieImage = container?.decodeFlexibleStringIfPresent(forKey: .movieImage)
        coverBig = container?.decodeFlexibleStringIfPresent(forKey: .coverBig)
        plot = container?.decodeFlexibleStringIfPresent(forKey: .plot)
        cast = container?.decodeFlexibleStringIfPresent(forKey: .cast)
        director = container?.decodeFlexibleStringIfPresent(forKey: .director)
        genre = container?.decodeFlexibleStringIfPresent(forKey: .genre)
        releaseDate = container?.decodeFlexibleStringIfPresent(forKey: .releaseDate)
        rating = container?.decodeFlexibleStringIfPresent(forKey: .rating)
        backdropPath = Self.decodeBackdropPaths(container)
        youtubeTrailer = container?.decodeFlexibleStringIfPresent(forKey: .youtubeTrailer)
        duration = container?.decodeFlexibleStringIfPresent(forKey: .duration)
        durationSecs = container?.decodeFlexibleIntIfPresent(forKey: .durationSecs)
        tmdbId = container?.decodeFlexibleStringIfPresent(forKey: .tmdbId)
        kinopoiskURL = container?.decodeFlexibleStringIfPresent(forKey: .kinopoiskURL)
        actors = container?.decodeFlexibleStringIfPresent(forKey: .actors)
        descriptionText = container?.decodeFlexibleStringIfPresent(forKey: .descriptionText)
        originalName = container?.decodeFlexibleStringIfPresent(forKey: .originalName)
        age = container?.decodeFlexibleStringIfPresent(forKey: .age)
        mpaaRating = container?.decodeFlexibleStringIfPresent(forKey: .mpaaRating)
        country = container?.decodeFlexibleStringIfPresent(forKey: .country)
        bitrate = container?.decodeFlexibleStringIfPresent(forKey: .bitrate)
        status = container?.decodeFlexibleStringIfPresent(forKey: .status)
        rating5Based = container?.decodeFlexibleDoubleIfPresent(forKey: .rating5Based)
    }

    /// Round 19 (R19-2): panels are inconsistent about
    /// `backdrop_path` — most return an ARRAY of URLs whose FIRST
    /// element is often an empty string, some return a plain STRING,
    /// and some return relative TMDB paths. The old strict
    /// `[String]` decode plus `backdropPath?.first` at the call
    /// sites let an empty/unloadable value reach the image loader
    /// (which then failed and showed the warning placeholder).
    /// Normalize here: accept array or string, trim, drop empties.
    fileprivate static func decodeBackdropPaths(
        _ container: KeyedDecodingContainer<CodingKeys>?
    ) -> [String]? {
        guard let container else { return nil }
        var raw: [String] = []
        if let arr = try? container.decodeIfPresent([String].self, forKey: .backdropPath) {
            raw = arr
        } else if let s = container.decodeFlexibleStringIfPresent(forKey: .backdropPath) {
            raw = [s]
        }
        let cleaned = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : cleaned
    }

}

struct XtreamVODMovieData: Codable {
    let streamId: Int?
    let name: String?
    let added: String?
    let categoryId: String?
    let containerExtension: String?
    let customSid: String?
    let directSource: String?
    
    enum CodingKeys: String, CodingKey {
        case name, added
        case streamId = "stream_id"
        case categoryId = "category_id"
        case containerExtension = "container_extension"
        case customSid = "custom_sid"
        case directSource = "direct_source"
    }
    
    init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        streamId = container?.decodeFlexibleIntIfPresent(forKey: .streamId)
        name = container?.decodeFlexibleStringIfPresent(forKey: .name)
        added = container?.decodeFlexibleStringIfPresent(forKey: .added)
        categoryId = container?.decodeFlexibleStringIfPresent(forKey: .categoryId)
        containerExtension = container?.decodeFlexibleStringIfPresent(forKey: .containerExtension)
        customSid = container?.decodeFlexibleStringIfPresent(forKey: .customSid)
        directSource = container?.decodeFlexibleStringIfPresent(forKey: .directSource)
    }
}
