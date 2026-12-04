import Foundation
import GRDB
import CryptoKit

/// The single gateway that writes M3U channels to the database. Both the add and refresh flows use the same path.
///
/// The whole operation runs in a single transaction on GRDB's write queue:
/// - The playlist is saved (with an optional update).
/// - The old `m3uChannel` records are deleted.
/// - The new channels are batch-written by `sortIndex`.
///
/// The channel ID is **deterministic** (SHA256 of `playlistId:url`). After a reimport the same URL gets the same ID,
/// so favorites and watch history are preserved.
enum M3UImporter {

    /// Full refresh for playlist + channels. Deletes the old records, writes the new ones.
    ///
    /// - Parameter clearServerURL: In a local-file import the playlist URL is cleared (a refresh asks for the file again).
    static func replace(
        playlist: Playlist,
        channels: [ParsedM3UChannel],
        epgURL: String?,
        clearServerURL: Bool = false
    ) async throws {
        var updated = playlist
        // Build 96 (VAULT): the parsed EPG URL is no longer
        // persisted. It has had no reader since EPG's removal
        // in build 80, and a provider-supplied x-tvg-url can
        // embed credentials. Callers keep using their in-memory
        // copy; only the on-disk field stops being written
        // (existing values are scrubbed by the b96 migration,
        // and the CredentialStore mirror below now mirrors the
        // nil as well).
        updated.m3uEpgURL = nil
        if clearServerURL { updated.serverURL = "" }

        // Build 66 (W2, item 6) + N1 (B13): mirror into the
        // synchronizable keychain at the store layer (every M3U
        // add/edit/refresh path funnels through this gateway),
        // then blank the legacy database password column before
        // the row is written — the Keychain is the working store.
        // (An M3U playlist's password is empty by definition; its
        // URL is the playlist definition and stays in serverURL.)
        CredentialStore.mirror(updated)
        updated.password = ""

        let pid = playlist.id
        try await AppDatabase.shared.write { db in
            try updated.save(db)
            try db.execute(sql: "DELETE FROM m3uChannel WHERE playlistId = ?", arguments: [pid])
            // The same URL can appear in multiple groups (like "ALL" + a country group) — previously
            // INSERT OR REPLACE collapsed them all into a single row and channels silently
            // disappeared from groups. The first occurrence keeps its old URL-based identity (so favorites
            // and watch history survive a reimport); later duplicates become separate rows with a deterministic
            // `#n` suffix.
            var urlOccurrences: [String: Int] = [:]
            urlOccurrences.reserveCapacity(channels.count)
            // Build 95 (speed): chunked multi-row INSERT, replacing
            // the old one-`save(db)`-per-channel loop — the same
            // pattern PlaylistContentStore.bulkInsert established
            // for the Xtream refresh path (Round 12). Per-row saves
            // meant one prepared statement + one Codable encode per
            // channel (~310k statements on the largest imports);
            // 400-row chunks cut the statement count ~400×
            // (400 × 16 columns = 6,400 binds ≤ 32,766). Semantics
            // are preserved exactly: the same rows, in the same
            // order, with the same values `DBM3UChannel.save` wrote
            // (every column is listed explicitly), and
            // `INSERT OR REPLACE` mirrors save()'s last-wins
            // outcome on a primary-key conflict.
            var rows: [[DatabaseValueConvertible]] = []
            rows.reserveCapacity(channels.count)
            for (index, ch) in channels.enumerated() {
                let trimmedURL = ch.url.trimmingCharacters(in: .whitespacesAndNewlines)
                let occurrence = urlOccurrences[trimmedURL, default: 0]
                urlOccurrences[trimmedURL] = occurrence + 1
                rows.append([
                    stableChannelID(playlistId: pid, url: ch.url, fallbackIndex: index, occurrence: occurrence),
                    pid,
                    ch.name,
                    ch.url,
                    opt(ch.tvgId),
                    opt(ch.tvgName),
                    opt(ch.tvgLogo),
                    opt(ch.tvgCountry),
                    opt(ch.groupTitle),
                    opt(ch.userAgent),
                    opt(ch.referrer),
                    index,
                    opt(ch.catchup),
                    // Build 96 (VAULT): catchupSource is no
                    // longer persisted (write-only column, never
                    // read; the URL template can embed the
                    // channel's credentials). Parsed value is
                    // dropped here, at the single write funnel.
                    DatabaseValue.null,
                    opt(ch.catchupDays),
                    opt(ch.tvgChno)
                ])
            }
            try bulkInsert(
                db: db,
                table: "m3uChannel",
                columns: ["id", "playlistId", "name", "url", "tvgId", "tvgName", "tvgLogo",
                          "tvgCountry", "groupTitle", "userAgent", "referrer", "sortIndex",
                          "catchup", "catchupSource", "catchupDays", "tvgChno"],
                rows: rows
            )
        }
    }

    // MARK: - Batch writing (Build 95, speed)

    /// Chunked multi-row INSERT OR REPLACE — a copy of the pattern
    /// proven in `PlaylistContentStore.bulkInsert` (Round 12),
    /// kept private to this importer so the two gateways stay
    /// independent.
    private static func bulkInsert(
        db: Database, table: String, columns: [String], rows: [[DatabaseValueConvertible]]
    ) throws {
        guard !rows.isEmpty else { return }
        let chunkSize = 400
        let columnList = columns.joined(separator: ", ")
        let oneRow = "(" + columns.map { _ in "?" }.joined(separator: ", ") + ")"
        var start = 0
        while start < rows.count {
            let end = min(start + chunkSize, rows.count)
            let chunk = rows[start..<end]
            let sql = "INSERT OR REPLACE INTO \(table) (\(columnList)) VALUES "
                + chunk.map { _ in oneRow }.joined(separator: ", ")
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

    /// Deterministic channel ID generation: after a reimport the same URL gets the same ID.
    /// If the URL is empty, sortIndex is used as a fallback (rare, but a safeguard).
    /// `occurrence`: which repetition of the same URL this is (0 = first). The first occurrence produces the same identity
    /// as the old format; duplicates are distinguished with the `#n` suffix and, as long as the playlist order
    /// does not change, get the same identity on reimport too.
    static func stableChannelID(playlistId: UUID, url: String, fallbackIndex: Int = 0, occurrence: Int = 0) -> String {
        var key: String
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            key = "\(playlistId.uuidString):__idx:\(fallbackIndex)"
        } else {
            key = "\(playlistId.uuidString):\(trimmed)"
        }
        if occurrence > 0 {
            key += "#\(occurrence)"
        }
        let data = Data(key.utf8)
        let digest = SHA256.hash(data: data)
        // Build 95 (speed): hex-encode through a digit table. The
        // old `String(format: "%02x")` per byte ran 32 printf-style
        // formatting calls per channel — ~10M on a 310k-channel
        // import — for output that is byte-identical to this.
        var hexBytes: [UInt8] = []
        hexBytes.reserveCapacity(64)
        for byte in digest {
            hexBytes.append(hexTable[Int(byte >> 4)])
            hexBytes.append(hexTable[Int(byte & 0x0F)])
        }
        return String(decoding: hexBytes, as: UTF8.self)
    }

    private static let hexTable: [UInt8] = Array("0123456789abcdef".utf8)
}
