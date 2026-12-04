import Foundation
import GRDB

/// Build 61 (B3, S5): the library half of backup/restore —
/// favorites (both stores) and the Watch Later list — carried by
/// the ONE existing backup format (`SuperXBackupFile` in
/// SettingsComponents.swift, extended with optional fields so old
/// backup files still decode and old readers ignore the library).
///
/// Exactly the fields the app already stores are exported —
/// nothing new is persisted anywhere, and no credential of any
/// kind is part of this service (playlist definitions and their
/// password handling stay with the existing C5/C3 flows).
///
/// Mapping rule: favorites and watch-later entries are keyed by
/// playlist UUID, which changes when a backup is imported onto a
/// fresh install. Every playlist DTO therefore also carries its
/// source `id`, and import builds a source→target id map from the
/// playlists actually present after the playlist import step;
/// library entries whose playlist cannot be mapped are skipped
/// and reported in the import result — never attached to the
/// wrong playlist.
enum BackupService {

    // MARK: - DTOs (exactly the stored fields)

    /// One `DBFavorite` row (favorite table).
    struct FavoriteDTO: Codable, Equatable {
        var streamId: Int
        var playlistId: String
        var type: String // "live", "vod", "series"
        var createdAt: TimeInterval
    }

    /// One `DBM3UFavorite` row (m3uFavorite table).
    struct M3UFavoriteDTO: Codable, Equatable {
        var channelId: String
        var playlistId: String
        var createdAt: TimeInterval
    }

    /// One playlist's Watch Later list (`WatchlistStore`:
    /// VOD streamIds in insertion order).
    struct WatchlistDTO: Codable, Equatable {
        var playlistId: String
        var movieIds: [Int]
    }

    /// Build 61 (B8, J1): one favorite group, mirroring
    /// `FavoriteGroupStore.Group` field-for-field (including the R6
    /// display snapshots). Optional in the payload so pre-B8 backup
    /// files still decode.
    struct GroupItemDTO: Codable, Equatable {
        var type: String
        var itemId: String
        var title: String
        var imageURL: String?
    }

    struct GroupDTO: Codable, Equatable {
        var id: String
        var name: String
        var items: [GroupItemDTO] = []
    }

    struct GroupsDTO: Codable, Equatable {
        var playlistId: String
        var groups: [GroupDTO] = []
    }

    /// Build 61 (B8, C2): one playlist's series Watch Later list.
    struct SeriesWatchlistDTO: Codable, Equatable {
        var playlistId: String
        var seriesIds: [Int]
    }

    /// Build 93 (C6#2): one `DBWatchHistory` row — resume
    /// position, duration and the listing metadata, exactly the
    /// fields the row stores. Before build 93 the file backup
    /// silently excluded watch history (it only travelled via
    /// iCloud sync), so a file restore lost every Continue
    /// Watching row and resume position with no warning anywhere.
    /// The row's own `id` is NOT carried: it embeds the source
    /// playlist's UUID ("<playlistId>_<type>_<streamId>", the
    /// format every write site uses), so import rebuilds it from
    /// the target playlist id — carrying it verbatim would strand
    /// the restored rows under the old playlist's identity.
    struct HistoryDTO: Codable, Equatable {
        var playlistId: String
        var streamId: String
        var type: String // "live", "vod", "series"
        var lastTimeMs: Int
        var durationMs: Int
        var lastWatchedAt: TimeInterval
        var seriesId: String?
        var title: String
        var secondaryTitle: String?
        var imageURL: String?
        var containerExtension: String?
    }

    struct LibraryDTO: Codable, Equatable {
        var favorites: [FavoriteDTO] = []
        var m3uFavorites: [M3UFavoriteDTO] = []
        var watchlist: [WatchlistDTO] = []
        // Build 61 (B8) additive fields — defaulted, so old backup
        // files decode unchanged.
        var groups: [GroupsDTO] = []
        var seriesWatchlist: [SeriesWatchlistDTO] = []
        // Build 93 (C6#2) additive field — defaulted, so backup
        // files written before build 93 decode unchanged (and
        // honestly restore no history: theirs never carried any).
        var history: [HistoryDTO] = []
    }

    // MARK: - Export

    /// Reads the current library for the given playlists from the
    /// two favorite tables and the watchlist store.
    static func collectLibrary(playlistIds: [UUID]) async -> LibraryDTO {
        var library = LibraryDTO()
        let favorites = (try? await AppDatabase.shared.read { db in
            try DBFavorite.fetchAll(db)
        }) ?? []
        library.favorites = favorites.map {
            FavoriteDTO(streamId: $0.streamId,
                        playlistId: $0.playlistId.uuidString,
                        type: $0.type,
                        createdAt: $0.createdAt.timeIntervalSince1970)
        }
        let m3uFavorites = (try? await AppDatabase.shared.read { db in
            try DBM3UFavorite.fetchAll(db)
        }) ?? []
        library.m3uFavorites = m3uFavorites.map {
            M3UFavoriteDTO(channelId: $0.channelId,
                           playlistId: $0.playlistId.uuidString,
                           createdAt: $0.createdAt.timeIntervalSince1970)
        }
        // Build 93 (C6#2): watch history rides the file too —
        // every row in the table, mapped like the favorites above
        // (the id-map at import decides what can land).
        let history = (try? await AppDatabase.shared.read { db in
            try DBWatchHistory.fetchAll(db)
        }) ?? []
        library.history = history.map {
            HistoryDTO(playlistId: $0.playlistId.uuidString,
                       streamId: $0.streamId,
                       type: $0.type,
                       lastTimeMs: $0.lastTimeMs,
                       durationMs: $0.durationMs,
                       lastWatchedAt: $0.lastWatchedAt.timeIntervalSince1970,
                       seriesId: $0.seriesId,
                       title: $0.title,
                       secondaryTitle: $0.secondaryTitle,
                       imageURL: $0.imageURL,
                       containerExtension: $0.containerExtension)
        }
        for id in playlistIds {
            let ids = await WatchlistStore.shared.movieIds(playlistId: id)
            if !ids.isEmpty {
                library.watchlist.append(WatchlistDTO(playlistId: id.uuidString, movieIds: ids))
            }
            // Build 61 (B8): series Watch Later + favorite groups.
            let seriesIds = await WatchlistStore.shared.seriesIds(playlistId: id)
            if !seriesIds.isEmpty {
                library.seriesWatchlist.append(SeriesWatchlistDTO(playlistId: id.uuidString, seriesIds: seriesIds))
            }
            let groups = await FavoriteGroupStore.shared.groups(playlistId: id)
            if !groups.isEmpty {
                library.groups.append(GroupsDTO(
                    playlistId: id.uuidString,
                    groups: groups.map { group in
                        GroupDTO(id: group.id, name: group.name, items: group.items.map {
                            GroupItemDTO(type: $0.type, itemId: $0.itemId, title: $0.title, imageURL: $0.imageURL)
                        })
                    }
                ))
            }
        }
        return library
    }

    // MARK: - Import

    struct ApplyResult: Equatable {
        var favoritesImported: Int = 0
        var watchlistImported: Int = 0
        var skippedUnmapped: Int = 0
        // Build 61 (B8) additive counters.
        var groupsImported: Int = 0
        var seriesWatchlistImported: Int = 0
        // Build 93 (C6#2) additive counter.
        var historyImported: Int = 0
    }

    /// Applies a backup's library through the id map (source
    /// playlist UUID string → target playlist UUID). Existing
    /// rows are never duplicated: favorites are inserted only
    /// when the same (playlist, stream, type) / (playlist,
    /// channel) row is absent, and watch-later ids are unioned
    /// into the target playlist's existing list.
    static func applyLibrary(_ library: LibraryDTO, playlistIdMap: [String: UUID]) async -> ApplyResult {
        var result = ApplyResult()

        let favDTOs = library.favorites
        let m3uDTOs = library.m3uFavorites
        let importedFavorites = (try? await AppDatabase.shared.write { db -> Int in
            var count = 0
            for dto in favDTOs {
                guard let target = playlistIdMap[dto.playlistId] else { continue }
                let exists = try DBFavorite
                    .filter(Column("playlistId") == target)
                    .filter(Column("streamId") == dto.streamId)
                    .filter(Column("type") == dto.type)
                    .fetchCount(db) > 0
                guard !exists else { continue }
                try DBFavorite(streamId: dto.streamId,
                               playlistId: target,
                               type: dto.type,
                               createdAt: Date(timeIntervalSince1970: dto.createdAt)).insert(db)
                count += 1
            }
            for dto in m3uDTOs {
                guard let target = playlistIdMap[dto.playlistId] else { continue }
                let exists = try DBM3UFavorite
                    .filter(Column("playlistId") == target)
                    .filter(Column("channelId") == dto.channelId)
                    .fetchCount(db) > 0
                guard !exists else { continue }
                try DBM3UFavorite(channelId: dto.channelId,
                                  playlistId: target,
                                  createdAt: Date(timeIntervalSince1970: dto.createdAt)).insert(db)
                count += 1
            }
            return count
        }) ?? 0
        result.favoritesImported = importedFavorites
        result.skippedUnmapped += library.favorites.filter { playlistIdMap[$0.playlistId] == nil }.count
        result.skippedUnmapped += library.m3uFavorites.filter { playlistIdMap[$0.playlistId] == nil }.count

        // Build 93 (C6#2): watch history — rows are rebuilt under
        // the TARGET playlist's identity (the stored id embeds the
        // playlist UUID), and merged last-writer-wins on
        // `lastWatchedAt`, the same rule the iCloud history sync
        // uses: a row already on this device with a newer stamp
        // keeps its position; anything else takes the backup's.
        let historyDTOs = library.history
        let importedHistory = (try? await AppDatabase.shared.write { db -> Int in
            var count = 0
            for dto in historyDTOs {
                guard let target = playlistIdMap[dto.playlistId] else { continue }
                let rowId = "\(target.uuidString)_\(dto.type)_\(dto.streamId)"
                let incoming = DBWatchHistory(
                    id: rowId,
                    playlistId: target,
                    streamId: dto.streamId,
                    type: dto.type,
                    lastTimeMs: dto.lastTimeMs,
                    durationMs: dto.durationMs,
                    lastWatchedAt: Date(timeIntervalSince1970: dto.lastWatchedAt),
                    seriesId: dto.seriesId,
                    title: dto.title,
                    secondaryTitle: dto.secondaryTitle,
                    imageURL: dto.imageURL,
                    containerExtension: dto.containerExtension
                )
                if let existing = try DBWatchHistory.fetchOne(db, key: rowId),
                   incoming.lastWatchedAt <= existing.lastWatchedAt {
                    continue
                }
                try incoming.save(db)
                count += 1
            }
            return count
        }) ?? 0
        result.historyImported = importedHistory
        result.skippedUnmapped += historyDTOs.filter { playlistIdMap[$0.playlistId] == nil }.count

        // Watch Later: union into the target playlist's list.
        // Written through the store's own UserDefaults key format
        // ("watchlist.vod.<playlistId>", see WatchlistStore) —
        // the store reads UserDefaults on every access, so the
        // merged list is live immediately.
        for dto in library.watchlist {
            guard let target = playlistIdMap[dto.playlistId] else {
                result.skippedUnmapped += 1
                continue
            }
            let key = "watchlist.vod.\(target.uuidString)"
            let existing = UserDefaults.standard.array(forKey: key) as? [Int] ?? []
            var merged = existing
            var added = 0
            for id in dto.movieIds where !merged.contains(id) {
                merged.append(id)
                added += 1
            }
            if added > 0 {
                UserDefaults.standard.set(merged, forKey: key)
                result.watchlistImported += added
            }
        }

        // Build 61 (B8): series Watch Later — same union rule through
        // the store's own key format ("watchlist.series.<playlistId>").
        for dto in library.seriesWatchlist {
            guard let target = playlistIdMap[dto.playlistId] else {
                result.skippedUnmapped += 1
                continue
            }
            let key = "watchlist.series.\(target.uuidString)"
            let existing = UserDefaults.standard.array(forKey: key) as? [Int] ?? []
            var merged = existing
            var added = 0
            for id in dto.seriesIds where !merged.contains(id) {
                merged.append(id)
                added += 1
            }
            if added > 0 {
                UserDefaults.standard.set(merged, forKey: key)
                result.seriesWatchlistImported += added
            }
        }

        // Build 61 (B8, J1): favorite groups — union-merged into the
        // target playlist's store (group ids are UUIDs, stable
        // across devices; items union by identity).
        for dto in library.groups {
            guard let target = playlistIdMap[dto.playlistId] else {
                result.skippedUnmapped += 1
                continue
            }
            let storeGroups = dto.groups.map { group in
                FavoriteGroupStore.Group(id: group.id, name: group.name, items: group.items.map {
                    FavoriteGroupStore.Item(type: $0.type, itemId: $0.itemId, title: $0.title, imageURL: $0.imageURL)
                })
            }
            await FavoriteGroupStore.shared.mergeImported(storeGroups, playlistId: target)
            result.groupsImported += storeGroups.count
        }
        return result
    }

    // MARK: - Customization (build 92, X3 F1)

    /// The per-playlist UserDefaults key prefixes the portable
    /// backup never carried before build 92: every store keyed
    /// `"<prefix><playlistId>…"` was invisible to the settings
    /// half (which iterates exact keys only), so a file restore
    /// silently dropped the user's hidden categories, category /
    /// channel order, hidden channels, pins, parental category
    /// locks, manual episode marks and audio-only choices. The
    /// prefixes below are exactly the stores' key formats; values
    /// are id lists only — no URLs, no credentials, and the
    /// parental PIN itself stays Keychain-only, NEVER exported
    /// (only the locked category ids travel).
    static let customizationKeyPrefixes: [String] = [
        "hidden_categories.",
        "category_order.",
        "channel_order.",
        "hidden_channels.",
        "hidden_m3u_channels.",
        "pinned.live.",
        "pinned.m3u.",
        "parental.locked.",
        "episodes.manually_watched.",
        "episodes.manually_unwatched.",
        "audioonly.on.",
        "audioonly.off."
    ]

    /// One captured defaults value. The key is stored as a
    /// template — the source playlist's UUID replaced by
    /// "{playlist}" — so import can substitute the target id
    /// through the same source→target map the library uses.
    /// Values are the stores' own array shapes: `[String]` id
    /// lists, or `[Int]` for the stores that persist numeric ids
    /// (pinned Xtream channels, audio-only choices).
    struct CustomizationEntryDTO: Codable, Equatable {
        var playlistId: String
        var keyTemplate: String
        var strings: [String]? = nil
        var ints: [Int]? = nil
    }

    struct CustomizationDTO: Codable, Equatable {
        var entries: [CustomizationEntryDTO] = []
    }

    /// Captures every whitelisted per-playlist defaults value for
    /// the given playlists.
    static func collectCustomization(playlistIds: [UUID]) -> CustomizationDTO {
        var dto = CustomizationDTO()
        let wanted = Set(playlistIds.map(\.uuidString))
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys {
            guard let prefix = customizationKeyPrefixes.first(where: { key.hasPrefix($0) })
            else { continue }
            let rest = key.dropFirst(prefix.count)
            guard rest.count >= 36 else { continue }
            let idString = String(rest.prefix(36))
            guard wanted.contains(idString), UUID(uuidString: idString) != nil else { continue }
            var entry = CustomizationEntryDTO(
                playlistId: idString,
                keyTemplate: prefix + "{playlist}" + String(rest.dropFirst(36))
            )
            if let strings = defaults.stringArray(forKey: key) {
                entry.strings = strings
            } else if let ints = defaults.array(forKey: key) as? [Int] {
                entry.ints = ints
            } else {
                continue
            }
            dto.entries.append(entry)
        }
        dto.entries.sort { $0.keyTemplate < $1.keyTemplate }
        return dto
    }

    struct CustomizationApplyResult: Equatable {
        var entriesApplied: Int = 0
        var skippedUnmapped: Int = 0
    }

    /// Applies a backup's customization through the id map.
    /// Defaults values REPLACE the target playlist's values for
    /// the same key (the restore semantics `applySettings` uses
    /// for plain preferences); entries whose playlist cannot be
    /// mapped are skipped and counted, never written under a
    /// wrong id.
    static func applyCustomization(
        _ dto: CustomizationDTO, playlistIdMap: [String: UUID]
    ) -> CustomizationApplyResult {
        var result = CustomizationApplyResult()
        let defaults = UserDefaults.standard
        for entry in dto.entries {
            guard let target = playlistIdMap[entry.playlistId] else {
                result.skippedUnmapped += 1
                continue
            }
            let key = entry.keyTemplate.replacingOccurrences(
                of: "{playlist}", with: target.uuidString
            )
            if let strings = entry.strings {
                defaults.set(strings, forKey: key)
                result.entriesApplied += 1
            } else if let ints = entry.ints {
                defaults.set(ints, forKey: key)
                result.entriesApplied += 1
            }
        }
        return result
    }
}
