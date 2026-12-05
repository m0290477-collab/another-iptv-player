import Foundation
import GRDB

/// Fetches all Xtream content (categories, live, VOD, series) and writes it to the
/// database together with the playlist. Shared by the Xtream add/edit flow and the
/// M3U flow's Xtream auto-detection.
enum XtreamImporter {

    /// Full sync: downloads everything from the panel, then saves playlist + content.
    /// The playlist row is saved before content so it stays visible even if a later
    /// step fails. `progress` receives localized status messages on the main actor.
    static func syncAndSave(
        playlist: Playlist,
        client: XtreamAPIClient,
        progress: @escaping @MainActor (String) -> Void
    ) async throws {
        // Round 16 (R7): the sync progress prints are removed
        // (production logging on every sync); the timing locals
        // that only fed those prints went with them.

        // The six endpoints are independent — waiting sequentially made the total time the SUM
        // of six round trips; fetching in parallel cuts the time by more than half on slow panels.
        progress(L("add_playlist.fetching_categories"))
        async let liveCatsTask = client.getLiveCategories()
        async let vodCatsTask = client.getVODCategories()
        async let seriesCatsTask = client.getSeriesCategories()
        async let liveStreamsTask = client.getLiveStreams()
        async let vodsTask = client.getVODStreams()
        async let seriesTask = client.getSeries()
        let (liveCats, vodCats, seriesCats, liveStreams, vods, series) = try await (
            liveCatsTask, vodCatsTask, seriesCatsTask, liveStreamsTask, vodsTask, seriesTask
        )
        // Build 66 (W2, item 6): the Keychain is the primary
        // password store — mirror FIRST (capturing the in-memory
        // password), then save the playlist row with the legacy
        // database column blanked. The row is still saved before
        // content so it shows up in the list even if content
        // insertion fails.
        // N1 (B13): mirroring happens at the store layer — every
        // Xtream add/edit path funnels through this gateway.
        CredentialStore.mirror(playlist)
        var storedPlaylist = playlist
        storedPlaylist.password = ""
        try await AppDatabase.shared.write { db in
            try storedPlaylist.save(db)
        }

        progress(L("add_playlist.saving_db"))

        // Adult content filter
        let filterAdult = playlist.filterAdultContent
        let adultLiveCatIds   = filterAdult ? AdultContentFilter.adultCategoryIds(from: liveCats)   : []
        let adultVodCatIds    = filterAdult ? AdultContentFilter.adultCategoryIds(from: vodCats)    : []
        let adultSeriesCatIds = filterAdult ? AdultContentFilter.adultCategoryIds(from: seriesCats) : []

        // 2. Save content (upsert avoids conflicts).
        //
        // Build 95 (speed): chunked multi-row upserts, replacing
        // the old one-`save(db)`-per-row loops — the same fix
        // PlaylistContentStore applied to the refresh path in
        // Round 12, brought to this add/edit gateway. Per-row
        // saves meant one prepared statement + one Codable encode
        // per row (~100k statements on a large catalog); 400-row
        // chunks cut the statement count ~400× (worst table:
        // 400 × 25 vodStream columns = 10,000 binds ≤ 32,766).
        // Semantics are preserved exactly:
        // - the same adult filtering, and the same ORIGINAL
        //   enumerated sortIndex (skipped rows still consume
        //   their index);
        // - every column the DB records wrote is listed, with
        //   the same values (detail-only metadata columns stay
        //   at the fresh-record defaults — NULL / false — exactly
        //   like the old constructions);
        // - `ON CONFLICT … DO UPDATE` is save()'s insert-or-update
        //   outcome WITHOUT the delete an `INSERT OR REPLACE`
        //   would perform — a REPLACE on `series` would fire the
        //   season/episode ON DELETE CASCADE on re-sync and wipe
        //   loaded seasons, which save() never did;
        // - a panel payload that repeats an id keeps save()'s
        //   last-wins outcome via `lastWins` below (a multi-row
        //   upsert statement itself may not touch the same row
        //   twice, so duplicates are collapsed before chunking).
        let pid = playlist.id
        try await AppDatabase.shared.write { db in
            // Build 95 (errors): a re-sync of an EXISTING playlist
            // (edit sheet, gate duplicate-account merge) previously
            // only upserted: streams/categories the panel had
            // REMOVED stayed in the local catalog forever, so stored
            // counts diverged from the panel and dead titles kept
            // surfacing. Delete this playlist's old catalog rows
            // first — the same replace semantics
            // PlaylistContentStore's sync uses — inside this one
            // transaction, so a failure mid-write rolls the deletes
            // back with the inserts.
            try db.execute(sql: "DELETE FROM category WHERE playlistId = ?", arguments: [pid])
            try db.execute(sql: "DELETE FROM liveStream WHERE playlistId = ?", arguments: [pid])
            try db.execute(sql: "DELETE FROM vodStream WHERE playlistId = ?", arguments: [pid])
            try db.execute(sql: "DELETE FROM series WHERE playlistId = ?", arguments: [pid])
            // Categories (live, then vod, then series — the old
            // save order).
            var categoryEntries: [(key: String, row: [DatabaseValueConvertible])] = []
            for (type, cats) in [("live", liveCats), ("vod", vodCats), ("series", seriesCats)] {
                for (index, cat) in cats.enumerated() {
                    if filterAdult, let name = cat.categoryName, AdultContentFilter.isAdultCategoryName(name) { continue }
                    categoryEntries.append((
                        key: "\(type)\u{0}\(cat.id)",
                        row: [cat.id, cat.categoryName ?? L("content.unnamed"), opt(cat.parentId), type, index, pid]
                    ))
                }
            }
            try bulkUpsert(
                db: db, table: "category",
                columns: ["id", "name", "parentId", "type", "sortIndex", "playlistId"],
                conflictTarget: ["id", "playlistId", "type"],
                rows: lastWins(categoryEntries)
            )

            // Live Streams
            var liveEntries: [(key: String, row: [DatabaseValueConvertible])] = []
            liveEntries.reserveCapacity(liveStreams.count)
            for (index, stream) in liveStreams.enumerated() {
                if filterAdult, AdultContentFilter.isAdultLiveStream(stream, adultCategoryIds: adultLiveCatIds) { continue }
                liveEntries.append((
                    key: "\(stream.id)",
                    row: [stream.id, stream.name ?? L("content.unnamed"), opt(stream.streamIcon),
                          opt(stream.epgChannelId), opt(stream.categoryId), index, pid,
                          stream.tvArchive ?? 0, stream.tvArchiveDuration ?? 0, opt(stream.num)]
                ))
            }
            try bulkUpsert(
                db: db, table: "liveStream",
                columns: ["streamId", "name", "streamIcon", "epgChannelId", "categoryId",
                          "sortIndex", "playlistId", "tvArchive", "tvArchiveDuration", "channelNumber"],
                conflictTarget: ["streamId", "playlistId"],
                rows: lastWins(liveEntries)
            )

            // VODs — the detail-only metadata columns and
            // `country` / `mpaaRating` / `age` / `originalName`
            // stay NULL and `metadataLoaded` false, exactly what
            // the old DBVODStream construction + save() wrote —
            // with one exception (build 95, errors): `rating5Based`
            // now comes from the payload, as in
            // PlaylistContentStore.
            var vodEntries: [(key: String, row: [DatabaseValueConvertible])] = []
            vodEntries.reserveCapacity(vods.count)
            for (index, stream) in vods.enumerated() {
                if filterAdult, AdultContentFilter.isAdultVODStream(stream, adultCategoryIds: adultVodCatIds) { continue }
                vodEntries.append((
                    key: "\(stream.id)",
                    row: [stream.id, stream.name ?? L("content.unnamed"), opt(stream.streamIcon),
                          opt(stream.categoryId), opt(stream.rating), opt(stream.containerExtension),
                          DatabaseValue.null, DatabaseValue.null, DatabaseValue.null, DatabaseValue.null,
                          DatabaseValue.null, opt(stream.rating5Based), DatabaseValue.null, DatabaseValue.null,
                          DatabaseValue.null, DatabaseValue.null, DatabaseValue.null,
                          false, opt(stream.added), index, pid,
                          DatabaseValue.null, DatabaseValue.null, DatabaseValue.null, DatabaseValue.null]
                ))
            }
            try bulkUpsert(
                db: db, table: "vodStream",
                columns: ["streamId", "name", "streamIcon", "categoryId", "rating", "containerExtension",
                          "director", "cast", "plot", "genre", "releaseDate", "rating5Based", "backdropPath",
                          "youtubeTrailer", "duration", "tmdbId", "kinopoiskURL", "metadataLoaded",
                          "added", "sortIndex", "playlistId", "country", "mpaaRating", "age", "originalName"],
                conflictTarget: ["streamId", "playlistId"],
                rows: lastWins(vodEntries)
            )

            // Series — including the Build 92 (X2 #1) mapping:
            // the get_series payload carries cast / director /
            // releaseDate / youtube_trailer and DBSeries has the
            // columns; all four are mapped here, at the one
            // construction site, exactly as the old per-row
            // construction mapped them.
            var seriesEntries: [(key: String, row: [DatabaseValueConvertible])] = []
            seriesEntries.reserveCapacity(series.count)
            for (index, s) in series.enumerated() {
                if filterAdult, let cid = s.categoryId, adultSeriesCatIds.contains(cid) { continue }
                seriesEntries.append((
                    key: "\(s.id)",
                    row: [s.id, s.name ?? L("content.unnamed"), opt(s.cover), opt(s.plot), opt(s.cast),
                          opt(s.director), opt(s.genre), opt(s.releaseDate), opt(s.rating), opt(s.lastModified),
                          opt(s.rating5Based), opt(s.backdropPath?.first), opt(s.youtubeTrailer), DatabaseValue.null,
                          opt(s.categoryId), index, false, pid]
                ))
            }
            try bulkUpsert(
                db: db, table: "series",
                columns: ["seriesId", "name", "cover", "plot", "cast", "director", "genre", "releaseDate",
                          "rating", "lastModified", "rating5Based", "backdropPath", "youtubeTrailer",
                          "episodeRunTime", "categoryId", "sortIndex", "seasonsLoaded", "playlistId"],
                conflictTarget: ["seriesId", "playlistId"],
                rows: lastWins(seriesEntries)
            )
        }

    }

    // MARK: - Batch writing (Build 95, speed)

    /// Collapses duplicate primary keys to their LAST occurrence,
    /// preserving ascending order — the exact final state the old
    /// per-row `save()` loop produced (each later save updated the
    /// row the earlier one inserted, sortIndex included).
    private static func lastWins(
        _ entries: [(key: String, row: [DatabaseValueConvertible])]
    ) -> [[DatabaseValueConvertible]] {
        guard entries.count > 1 else { return entries.map { $0.row } }
        var lastPosition: [String: Int] = [:]
        lastPosition.reserveCapacity(entries.count)
        for (position, entry) in entries.enumerated() {
            lastPosition[entry.key] = position
        }
        var rows: [[DatabaseValueConvertible]] = []
        rows.reserveCapacity(lastPosition.count)
        for (position, entry) in entries.enumerated() where lastPosition[entry.key] == position {
            rows.append(entry.row)
        }
        return rows
    }

    /// Chunked multi-row `INSERT … ON CONFLICT … DO UPDATE` —
    /// the batched equivalent of GRDB's per-row `save()`. The
    /// update list is every non-conflict-target column, matching
    /// save()'s full-row update.
    private static func bulkUpsert(
        db: Database, table: String, columns: [String],
        conflictTarget: [String], rows: [[DatabaseValueConvertible]]
    ) throws {
        guard !rows.isEmpty else { return }
        let chunkSize = 400
        let columnList = columns.joined(separator: ", ")
        let oneRow = "(" + columns.map { _ in "?" }.joined(separator: ", ") + ")"
        let conflictList = conflictTarget.joined(separator: ", ")
        let updateList = columns
            .filter { !conflictTarget.contains($0) }
            .map { "\($0) = excluded.\($0)" }
            .joined(separator: ", ")
        var start = 0
        while start < rows.count {
            let end = min(start + chunkSize, rows.count)
            let chunk = rows[start..<end]
            let sql = "INSERT INTO \(table) (\(columnList)) VALUES "
                + chunk.map { _ in oneRow }.joined(separator: ", ")
                + " ON CONFLICT(\(conflictList)) DO UPDATE SET \(updateList)"
            var args: [DatabaseValueConvertible] = []
            args.reserveCapacity(chunk.count * columns.count)
            for row in chunk { args.append(contentsOf: row) }
            try db.execute(sql: sql, arguments: StatementArguments(args))
            start = end
        }
    }

    /// nil → SQL NULL for the flat argument arrays (same helper
    /// shape as PlaylistContentStore's).
    private static func opt(_ value: String?) -> DatabaseValueConvertible {
        value.map { $0 as DatabaseValueConvertible } ?? DatabaseValue.null
    }

    private static func opt(_ value: Int?) -> DatabaseValueConvertible {
        value.map { $0 as DatabaseValueConvertible } ?? DatabaseValue.null
    }

    private static func opt(_ value: Double?) -> DatabaseValueConvertible {
        value.map { $0 as DatabaseValueConvertible } ?? DatabaseValue.null
    }
}
