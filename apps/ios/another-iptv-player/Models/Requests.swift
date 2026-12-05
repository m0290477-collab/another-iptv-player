import Foundation
import GRDB
import GRDBQuery
import Combine

struct PlaylistRequest: Queryable, Equatable {
    static var defaultValue: [Playlist]? { nil }
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[Playlist]?, Never> {
        // Round 16 (R7): per-query prints removed (production
        // logging fired on every playlist observation).
        return ValueObservation
            .tracking { db in
                try Playlist.fetchAll(db)
            }
            .publisher(in: appDatabase.reader)
            .map { $0 as [Playlist]? }
            .catch { _ in
                return Just([] as [Playlist]?)
            }
            .eraseToAnyPublisher()
    }
}

struct LiveStreamsRequest: Queryable, Equatable {
    static var defaultValue: [LiveStreamWithCategory] { [] }
    
    let playlistId: UUID
    let categoryId: String?
    let searchText: String?
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[LiveStreamWithCategory], Never> {
        ValueObservation
            .tracking { db in
                // Round 14 (B10): explicit card columns instead of
                // `liveStream.*` (the live table has no heavy columns).
                var sql = """
                SELECT liveStream.streamId, liveStream.name, liveStream.streamIcon,
                       liveStream.epgChannelId, liveStream.categoryId, liveStream.sortIndex,
                       liveStream.playlistId, liveStream.tvArchive, liveStream.tvArchiveDuration,
                       liveStream.channelNumber,
                       COALESCE(category.name, ?) AS categoryName
                FROM liveStream
                LEFT JOIN category ON liveStream.categoryId = category.id
                             AND liveStream.playlistId = category.playlistId
                             AND category.type = 'live'
                WHERE liveStream.playlistId = ?
                """
                var arguments: [DatabaseValueConvertible] = [L("content.uncategorized"), playlistId]
                
                if let catId = categoryId {
                    sql += " AND liveStream.categoryId = ?"
                    arguments.append(catId)
                }
                
                if let search = searchText, !search.isEmpty {
                    sql += " AND localized_contains(liveStream.name, ?)"
                    arguments.append(search)
                    
                    sql += """
                     ORDER BY 
                        localized_equals(liveStream.name, ?) DESC,
                        localized_starts_with(liveStream.name, ?) DESC,
                        liveStream.name COLLATE NOCASE ASC
                    """
                    arguments.append(contentsOf: [search, search])
                } else {
                    sql += " ORDER BY liveStream.sortIndex"
                }
                
                return try LiveStreamWithCategory.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            }
            .publisher(in: appDatabase.reader)
            // Build 95 (speed, DB team): ValueObservation refetches
            // on ANY write to the tracked tables — including detail
            // saves whose changed columns this list query returns as
            // NULL. removeDuplicates (here and in the VOD / Series /
            // Favorite list requests below) keeps an identical
            // refetch from re-publishing a ~7–22k-element array and
            // re-rendering the whole screen. Results are unchanged.
            .removeDuplicates()
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

struct VODStreamsRequest: Queryable, Equatable {
    static var defaultValue: [VODWithCategory] { [] }
    
    let playlistId: UUID
    let categoryId: String?
    let searchText: String?
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[VODWithCategory], Never> {
        ValueObservation
            .tracking { db in
                // Round 14 (B10): narrowed to card columns; heavy text
                // (plot/cast/director) and detail-only fields return as
                // NULL / false — the full record is fetched on demand
                // by `VODByIDRequest` for the detail screen.
                var sql = """
                SELECT vodStream.streamId, vodStream.name, vodStream.streamIcon,
                       vodStream.categoryId, vodStream.rating, vodStream.containerExtension,
                       NULL AS director, NULL AS cast, NULL AS plot,
                       vodStream.genre, vodStream.releaseDate, vodStream.rating5Based,
                       vodStream.backdropPath, NULL AS youtubeTrailer, vodStream.duration,
                       NULL AS tmdbId, NULL AS kinopoiskURL, 0 AS metadataLoaded,
                       vodStream.added, vodStream.sortIndex, vodStream.playlistId,
                       COALESCE(category.name, ?) AS categoryName
                FROM vodStream
                LEFT JOIN category ON vodStream.categoryId = category.id
                             AND vodStream.playlistId = category.playlistId
                             AND category.type = 'vod'
                WHERE vodStream.playlistId = ?
                """
                var arguments: [DatabaseValueConvertible] = [L("content.uncategorized"), playlistId]
                
                if let catId = categoryId {
                    sql += " AND vodStream.categoryId = ?"
                    arguments.append(catId)
                }
                
                if let search = searchText, !search.isEmpty {
                    sql += " AND localized_contains(vodStream.name, ?)"
                    arguments.append(search)
                    
                    sql += """
                     ORDER BY 
                        localized_equals(vodStream.name, ?) DESC,
                        localized_starts_with(vodStream.name, ?) DESC,
                        vodStream.name COLLATE NOCASE ASC
                    """
                    arguments.append(contentsOf: [search, search])
                } else {
                    sql += " ORDER BY vodStream.sortIndex"
                }
                
                return try VODWithCategory.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            }
            .publisher(in: appDatabase.reader)
            .removeDuplicates()
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

struct SeriesRequest: Queryable, Equatable {
    static var defaultValue: [SeriesWithCategory] { [] }
    
    let playlistId: UUID
    let categoryId: String?
    let searchText: String?
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[SeriesWithCategory], Never> {
        ValueObservation
            .tracking { db in
                // Round 14 (B10): narrowed to card columns; heavy text
                // (plot/cast/director) and the trailer id return as
                // NULL — the full record is fetched on demand by
                // `SeriesByIDRequest` for the detail screen.
                var sql = """
                SELECT series.seriesId, series.name, series.cover,
                       NULL AS plot, NULL AS cast, NULL AS director,
                       series.genre, series.releaseDate, series.rating, series.lastModified,
                       series.rating5Based, series.backdropPath, NULL AS youtubeTrailer,
                       series.episodeRunTime, series.categoryId, series.sortIndex,
                       series.seasonsLoaded, series.playlistId,
                       COALESCE(category.name, ?) AS categoryName
                FROM series
                LEFT JOIN category ON series.categoryId = category.id
                             AND series.playlistId = category.playlistId
                             AND category.type = 'series'
                WHERE series.playlistId = ?
                """
                var arguments: [DatabaseValueConvertible] = [L("content.uncategorized"), playlistId]
                
                if let catId = categoryId {
                    sql += " AND series.categoryId = ?"
                    arguments.append(catId)
                }
                
                if let search = searchText, !search.isEmpty {
                    sql += " AND localized_contains(series.name, ?)"
                    arguments.append(search)
                    
                    sql += """
                     ORDER BY 
                        localized_equals(series.name, ?) DESC,
                        localized_starts_with(series.name, ?) DESC,
                        series.name COLLATE NOCASE ASC
                    """
                    arguments.append(contentsOf: [search, search])
                } else {
                    sql += " ORDER BY series.sortIndex"
                }
                
                return try SeriesWithCategory.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            }
            .publisher(in: appDatabase.reader)
            .removeDuplicates()
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

struct SeriesByIDRequest: Queryable, Equatable {
    static var defaultValue: DBSeries? { nil }
    
    let seriesId: Int
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<DBSeries?, Never> {
        ValueObservation
            .tracking { db in
                try DBSeries
                    .filter(Column("seriesId") == seriesId && Column("playlistId") == playlistId)
                    .fetchOne(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just(nil) }
            .eraseToAnyPublisher()
    }
}

struct SeasonsRequest: Queryable, Equatable {
    static var defaultValue: [DBSeason] { [] }
    
    let seriesId: Int
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[DBSeason], Never> {
        ValueObservation
            .tracking { db in
                try DBSeason
                    .filter(Column("seriesId") == seriesId && Column("playlistId") == playlistId)
                    .order(Column("seasonNumber"))
                    .fetchAll(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

struct EpisodesRequest: Queryable, Equatable {
    static var defaultValue: [DBEpisode] { [] }
    
    let seasonId: String
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[DBEpisode], Never> {
        ValueObservation
            .tracking { db in
                try DBEpisode
                    .filter(Column("seasonId") == seasonId)
                    .order(Column("episodeNum"))
                    .fetchAll(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}
struct VODByIDRequest: Queryable, Equatable {
    static var defaultValue: DBVODStream? { nil }
    
    let streamId: Int
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<DBVODStream?, Never> {
        ValueObservation
            .tracking { db in
                try DBVODStream
                    .filter(Column("streamId") == streamId && Column("playlistId") == playlistId)
                    .fetchOne(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just(nil) }
            .eraseToAnyPublisher()
    }
}

// MARK: - Favorites

struct IsFavoriteRequest: Queryable, Equatable {
    static var defaultValue: Bool { false }
    
    let streamId: Int
    let playlistId: UUID
    let type: String
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<Bool, Never> {
        ValueObservation
            .tracking { db in
                let count = try DBFavorite
                    .filter(Column("streamId") == streamId)
                    .filter(Column("playlistId") == playlistId)
                    .filter(Column("type") == type)
                    .fetchCount(db)
                return count > 0
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just(false) }
            .eraseToAnyPublisher()
    }
}

struct FavoriteVODRequest: Queryable, Equatable {
    static var defaultValue: [VODWithCategory] { [] }
    
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[VODWithCategory], Never> {
        ValueObservation
            .tracking { db in
                // Round 14 (B10): same card-column narrowing as
                // `VODStreamsRequest`.
                let sql = """
                SELECT vodStream.streamId, vodStream.name, vodStream.streamIcon,
                       vodStream.categoryId, vodStream.rating, vodStream.containerExtension,
                       NULL AS director, NULL AS cast, NULL AS plot,
                       vodStream.genre, vodStream.releaseDate, vodStream.rating5Based,
                       vodStream.backdropPath, NULL AS youtubeTrailer, vodStream.duration,
                       NULL AS tmdbId, NULL AS kinopoiskURL, 0 AS metadataLoaded,
                       vodStream.added, vodStream.sortIndex, vodStream.playlistId,
                       COALESCE(category.name, ?) AS categoryName
                FROM favorite
                JOIN vodStream ON favorite.streamId = vodStream.streamId
                               AND favorite.playlistId = vodStream.playlistId
                LEFT JOIN category ON vodStream.categoryId = category.id
                             AND vodStream.playlistId = category.playlistId
                             AND category.type = 'vod'
                WHERE favorite.playlistId = ? AND favorite.type = 'vod'
                ORDER BY favorite.createdAt DESC
                """
                return try VODWithCategory.fetchAll(db, sql: sql, arguments: [L("content.uncategorized"), playlistId])
            }
            .publisher(in: appDatabase.reader)
            .removeDuplicates()
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

struct FavoriteSeriesRequest: Queryable, Equatable {
    static var defaultValue: [SeriesWithCategory] { [] }
    
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[SeriesWithCategory], Never> {
        ValueObservation
            .tracking { db in
                // Round 14 (B10): same card-column narrowing as
                // `SeriesRequest`.
                let sql = """
                SELECT series.seriesId, series.name, series.cover,
                       NULL AS plot, NULL AS cast, NULL AS director,
                       series.genre, series.releaseDate, series.rating, series.lastModified,
                       series.rating5Based, series.backdropPath, NULL AS youtubeTrailer,
                       series.episodeRunTime, series.categoryId, series.sortIndex,
                       series.seasonsLoaded, series.playlistId,
                       COALESCE(category.name, ?) AS categoryName
                FROM favorite
                JOIN series ON favorite.streamId = series.seriesId
                           AND favorite.playlistId = series.playlistId
                LEFT JOIN category ON series.categoryId = category.id
                             AND series.playlistId = category.playlistId
                             AND category.type = 'series'
                WHERE favorite.playlistId = ? AND favorite.type = 'series'
                ORDER BY favorite.createdAt DESC
                """
                return try SeriesWithCategory.fetchAll(db, sql: sql, arguments: [L("content.uncategorized"), playlistId])
            }
            .publisher(in: appDatabase.reader)
            .removeDuplicates()
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

struct FavoriteLiveRequest: Queryable, Equatable {
    static var defaultValue: [LiveStreamWithCategory] { [] }
    
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[LiveStreamWithCategory], Never> {
        ValueObservation
            .tracking { db in
                // Round 14 (B10): explicit card columns, as in
                // `LiveStreamsRequest`.
                let sql = """
                SELECT liveStream.streamId, liveStream.name, liveStream.streamIcon,
                       liveStream.epgChannelId, liveStream.categoryId, liveStream.sortIndex,
                       liveStream.playlistId, liveStream.tvArchive, liveStream.tvArchiveDuration,
                       liveStream.channelNumber,
                       COALESCE(category.name, ?) AS categoryName
                FROM favorite
                JOIN liveStream ON favorite.streamId = liveStream.streamId
                               AND favorite.playlistId = liveStream.playlistId
                LEFT JOIN category ON liveStream.categoryId = category.id
                             AND liveStream.playlistId = category.playlistId
                             AND category.type = 'live'
                WHERE favorite.playlistId = ? AND favorite.type = 'live'
                ORDER BY favorite.createdAt DESC
                """
                return try LiveStreamWithCategory.fetchAll(db, sql: sql, arguments: [L("content.uncategorized"), playlistId])
            }
            .publisher(in: appDatabase.reader)
            .removeDuplicates()
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

// MARK: - Watch History

struct WatchHistoryRequest: Queryable, Equatable {
    static var defaultValue: DBWatchHistory? { nil }
    
    let streamId: String
    let playlistId: UUID
    let type: String
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<DBWatchHistory?, Never> {
        ValueObservation
            .tracking { db in
                try DBWatchHistory
                    .filter(Column("streamId") == streamId && Column("playlistId") == playlistId && Column("type") == type)
                    .fetchOne(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just(nil) }
            .eraseToAnyPublisher()
    }
}

struct RecentWatchHistoryRequest: Queryable, Equatable {
    static var defaultValue: [DBWatchHistory] { [] }
    
    let playlistId: UUID
    var limit: Int = 20
    var type: String? = nil
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[DBWatchHistory], Never> {
        ValueObservation
            .tracking { db in
                var request = DBWatchHistory.filter(Column("playlistId") == playlistId)
                
                if let type = type {
                    request = request.filter(Column("type") == type)
                }
                
                return try request
                    .order(Column("lastWatchedAt").desc)
                    .limit(limit)
                    .fetchAll(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just([]) }
            .eraseToAnyPublisher()
    }
}

/// Returns all watch progress for a playlist in a single query.
/// This is used instead of opening a separate @Query per card: streamId → progress (0…1)
struct WatchProgressMapRequest: Queryable, Equatable {
    static var defaultValue: [String: Double] { [:] }
    let playlistId: UUID
    let type: String

    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<[String: Double], Never> {
        ValueObservation
            .tracking { db in
                // Build 95 (speed, DB team): only the three columns
                // the map is built from. The old fetch decoded full
                // DBWatchHistory rows (title / secondaryTitle /
                // imageURL / dates included) for every history row
                // of the playlist on every observation refetch.
                // Same filter, same clamped ratio, same dictionary
                // (later rows still win on a duplicate streamId,
                // exactly as the old unordered fetch reduced).
                let rows = try Row.fetchAll(db, sql: """
                    SELECT streamId, lastTimeMs, durationMs FROM watchHistory
                    WHERE playlistId = ? AND type = ? AND durationMs > 0
                    """, arguments: [playlistId, type])
                return rows.reduce(into: [String: Double]()) { dict, row in
                    let streamId: String = row["streamId"]
                    let lastTimeMs: Int = row["lastTimeMs"]
                    let durationMs: Int = row["durationMs"]
                    guard durationMs > 0 else { return }
                    dict[streamId] = min(max(Double(lastTimeMs) / Double(durationMs), 0), 1)
                }
            }
            .publisher(in: appDatabase.reader)
            .removeDuplicates()
            .catch { _ in Just([:]) }
            .eraseToAnyPublisher()
    }
}

struct LatestSeriesWatchHistoryRequest: Queryable, Equatable {
    static var defaultValue: DBWatchHistory? { nil }
    
    let seriesId: String
    let playlistId: UUID
    
    func publisher(in appDatabase: AppDatabase) -> AnyPublisher<DBWatchHistory?, Never> {
        ValueObservation
            .tracking { db in
                try DBWatchHistory
                    .filter(Column("seriesId") == seriesId && Column("playlistId") == playlistId && Column("type") == "series")
                    .order(Column("lastWatchedAt").desc)
                    .fetchOne(db)
            }
            .publisher(in: appDatabase.reader)
            .catch { _ in Just(nil) }
            .eraseToAnyPublisher()
    }
}
