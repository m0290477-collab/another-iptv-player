import Foundation
import GRDB
import Security

/// Build 96 (VAULT, proposal P-1): SQLCipher encryption of the
/// on-disk database, with a safe one-time migration of existing
/// plaintext installs.
///
/// Design invariants, in priority order:
///
///  1. DATA LOSS IS THE ONE UNACCEPTABLE OUTCOME. Every failure
///     path leaves a readable store in place: the untouched
///     plaintext file, or the untouched encrypted file. The
///     plaintext original is destroyed only AFTER an encrypted
///     copy has been exported, verified (integrity check,
///     per-table row counts, applied-migration set) AND opened
///     through the real migrator — and the swap itself rolls
///     back if a file move fails.
///  2. A healthy encrypted file opened WITHOUT the key fails
///     exactly like corruption (`SQLITE_NOTADB` — page 1 is
///     salt+HMAC, there is no `SQLite format 3\0` header). So
///     format is detected from the file HEADER, never from an
///     open attempt, and no code path may repair/reset/move a
///     file that lacks the plaintext header (see Persistence's
///     probe and the `.sealedEncrypted` outcome).
///  3. The key lives in the Keychain as a raw item with
///     `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and is
///     deliberately NOT synchronizable: the database file never
///     leaves this device (the Database directory is excluded
///     from backups since build 95), so its key must not either.
///     A restored/new device rebuilds its database from the
///     synchronizable CredentialStore mirror and mints a fresh
///     key. The passphrase is fetched INSIDE GRDB's
///     `prepareDatabase` closure (the GRDB/SQLCipher vendor
///     pattern), never held in a long-lived property.
///  4. When anything about the vault is unavailable (Keychain
///     refuses to mint, conversion fails, an encrypted store's
///     key is missing), the launch proceeds in plaintext mode —
///     or, for a keyless encrypted store, in the non-destructive
///     in-memory preserve mode — and the vault retries on the
///     next launch. Encryption must never become the reason the
///     app cannot open.
nonisolated enum DatabaseVault {

    // MARK: - Launch state

    /// What format this launch's on-disk store is being opened
    /// as. Decided once per launch by `prepare(databaseURL:)`
    /// (and re-decided by `retryStorageOpen()`), BEFORE any pool
    /// or safety-layer open. `.undetermined` (previews, unit
    /// tests, any open that happens outside `makeShared`) never
    /// applies a passphrase and never touches the Keychain.
    enum LaunchMode {
        case undetermined
        case encrypted
        case plaintextFallback
    }

    nonisolated(unsafe) private(set) static var launchMode: LaunchMode = .undetermined

    /// True when the on-disk store is encrypted but its Keychain
    /// key could not be fetched. Persistence checks this right
    /// after `prepare` and goes straight to the preserve +
    /// in-memory path — the file is never probed, repaired or
    /// reset in this state.
    nonisolated(unsafe) private(set) static var keyUnavailableForEncryptedStore = false

    /// Diagnostics, mirroring Persistence's other one-launch
    /// flags: true when this launch performed the one-time
    /// plaintext→encrypted conversion.
    nonisolated(unsafe) private(set) static var didEncryptStoreThisLaunch = false

    // MARK: - File format detection

    enum StoreFormat {
        case missing
        case empty
        case plaintext
        case encryptedOrForeign
    }

    private static let sqliteMagic = Data("SQLite format 3\0".utf8)

    /// Classifies the store by its first 16 bytes ONLY. A
    /// plaintext SQLite file (WAL mode included — the main file
    /// always carries the header) starts with the magic; a
    /// SQLCipher file does not. A truncated non-empty file reads
    /// as `.encryptedOrForeign`, which every caller treats as
    /// "preserve, never touch" — the safe direction.
    static func storeFormat(at url: URL) -> StoreFormat {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .encryptedOrForeign }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? nil
        guard let header, !header.isEmpty else { return .empty }
        return header == sqliteMagic ? .plaintext : .encryptedOrForeign
    }

    // MARK: - Key store (Keychain)

    private static let keyService = "com.irqus.superx.database-vault"
    private static let keyAccount = "db-key-v1"

    private static func keyMatchQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyService,
            kSecAttrAccount as String: keyAccount,
            // Match the item regardless of how it was created;
            // the ADD below pins synchronizable=false explicitly.
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
    }

    /// The stored passphrase (a 64-character hex string encoding
    /// 32 random bytes), or nil when no key exists / the
    /// Keychain refuses. Never logged.
    static func fetchKey() -> String? {
        var query = keyMatchQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    /// Fetches the key, minting a fresh random one when none
    /// exists. Returns nil when the Keychain refuses (locked,
    /// entitlement, OS error) — callers treat that as "vault
    /// unavailable this launch", never as an app failure.
    static func fetchOrCreateKey() -> String? {
        if let existing = fetchKey() { return existing }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return nil
        }
        let key = bytes.map { String(format: "%02x", Int($0)) }.joined()
        guard let data = key.data(using: .utf8) else { return nil }
        var attributes = keyMatchQuery()
        attributes[kSecAttrSynchronizable as String] = false
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return fetchKey()
        }
        guard status == errSecSuccess else {
            Log.error("DatabaseVault", "key mint failed: OSStatus \(status)")
            return nil
        }
        return key
    }

    /// The account-erase path (AccountDataDeletion): the erased
    /// setup's key goes with it, like the playlist credential
    /// mirror beside it.
    static func deleteKey() {
        SecItemDelete(keyMatchQuery() as CFDictionary)
    }

    /// The account-erase path (AccountDataDeletion): deletes
    /// the store file AND its -wal/-shm sidecars. Must run
    /// together with `deleteKey()`: an encrypted file left
    /// behind without its key is indistinguishable from
    /// corruption, so `prepare` would classify it
    /// `.encryptedOrForeign`, find no key, and preserve it
    /// in-memory-only on every later launch — the app could
    /// never persist again until reinstall. With the file
    /// gone, the next launch classifies the store `.missing`,
    /// mints a fresh key, and the store is born encrypted:
    /// a true fresh install.
    static func deleteStoreFiles(at databaseURL: URL) {
        removeFileAndSidecars(databaseURL)
    }

    // MARK: - GRDB wiring

    /// Applies the SQLCipher passphrase to a freshly opened
    /// connection. Called from `prepareDatabase` closures —
    /// i.e. once per connection, fetching the key at the last
    /// moment (the vendor pattern). No-op unless this launch
    /// runs in encrypted mode, so in-memory stores, previews
    /// and tests never touch the Keychain.
    static func applyPassphraseIfNeeded(_ db: Database) throws {
        guard launchMode == .encrypted, let key = fetchKey() else { return }
        try db.usePassphrase(key)
    }

    /// The minimal disk configuration for opens that need no
    /// app SQL functions: the DatabaseSafety layer (migration
    /// diff, WAL checkpoint, repair) and the vault's own
    /// verification opens. Carries the passphrase exactly when
    /// the launch mode says the on-disk file is encrypted, so
    /// the same helper serves both eras. The explicit-key
    /// variant exists for the conversion's verification open,
    /// which runs BEFORE the launch mode flips to `.encrypted`.
    static func diskConfiguration(readonly: Bool) -> Configuration {
        diskConfiguration(readonly: readonly, passphrase: nil)
    }

    static func diskConfiguration(readonly: Bool, passphrase: String?) -> Configuration {
        var config = Configuration()
        config.readonly = readonly
        config.prepareDatabase { db in
            if let passphrase {
                try db.usePassphrase(passphrase)
            } else {
                try DatabaseVault.applyPassphraseIfNeeded(db)
            }
        }
        return config
    }

    // MARK: - Launch preparation

    private static let exportFileName = "db-vault-export.sqlite"
    private static let plaintextAsideName = "db-vault-plaintext.sqlite"

    /// Runs FIRST in `Persistence.makeShared()`, before the
    /// safety layer and before any pool open. Decides the launch
    /// mode and performs the one-time conversion when the store
    /// is still plaintext. Never throws: every failure lands in
    /// a mode where the app opens a readable store.
    static func prepare(databaseURL: URL) {
        // Legacy plaintext credential purge: installs from
        // builds ≤ 95 can still hold a full M3U credential URL
        // under this UserDefaults key. No writer has existed
        // since build 66 (the gate's M3U URL is view state
        // only) — delete any leftover so it cannot outlive the
        // vault.
        UserDefaults.standard.removeObject(forKey: "gate.draft.m3u.url")

        let fm = FileManager.default
        let directory = databaseURL.deletingLastPathComponent()

        // Recover an interrupted conversion swap: if a previous
        // launch died between the two swap moves, the user's
        // plaintext database survives ONLY under the aside name.
        // Put it back before anything classifies the store as a
        // fresh install.
        let asideURL = directory.appendingPathComponent(plaintextAsideName)
        if !fm.fileExists(atPath: databaseURL.path), fm.fileExists(atPath: asideURL.path) {
            try? fm.moveItem(at: asideURL, to: databaseURL)
        }
        // A leftover export candidate is always disposable: the
        // live file is authoritative, the export is re-derived.
        removeFileAndSidecars(directory.appendingPathComponent(exportFileName))

        keyUnavailableForEncryptedStore = false
        switch storeFormat(at: databaseURL) {
        case .missing, .empty:
            // Fresh install: mint the key first so the store is
            // BORN encrypted. If the Keychain refuses, the store
            // is born plaintext and converts on a later launch.
            launchMode = fetchOrCreateKey() != nil ? .encrypted : .plaintextFallback
        case .encryptedOrForeign:
            if fetchKey() != nil {
                launchMode = .encrypted
            } else {
                // Healthy encrypted store, unavailable key: the
                // file must not be probed, repaired or reset.
                // Persistence sees the flag and preserves it.
                launchMode = .plaintextFallback
                keyUnavailableForEncryptedStore = true
            }
        case .plaintext:
            _ = convertPlaintextStore(at: databaseURL)
        }
    }

    /// Runs after ANY successful disk-backed open in encrypted
    /// mode (normal open, G1 restore, Q20 repair). Deletes the
    /// PLAINTEXT sidecar copies left by builds ≤ 95 — pre-migration
    /// backups, failed/restore set-asides, the repair file, the
    /// corrupt set-aside, an interrupted conversion's aside —
    /// because encrypting only `db.sqlite` while full plaintext
    /// copies sit beside it would defeat the vault. This era's
    /// own sidecars are byte copies of the encrypted file (no
    /// plaintext header) and are kept untouched.
    static func finalizeAfterSuccessfulOpen(databaseURL: URL) {
        guard launchMode == .encrypted else { return }
        let fm = FileManager.default
        let directory = databaseURL.deletingLastPathComponent()
        let prefixes = [DatabaseSafety.backupPrefix, "db-failed-", "db-repair", "db.corrupt", plaintextAsideName]
        let entries = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in entries where prefixes.contains(where: { name.hasPrefix($0) }) {
            let url = directory.appendingPathComponent(name)
            if storeFormat(at: url) == .plaintext {
                removeFileAndSidecars(url)
                Log.info("DatabaseVault", "removed legacy plaintext sidecar: \(name)")
            }
        }
    }

    // MARK: - One-time plaintext → encrypted conversion

    private enum VaultError: Error {
        case sourceIntegrityCheckFailed
        case verificationFailed
    }

    /// Copy-verify-swap conversion of the live plaintext store.
    /// On success the launch mode flips to `.encrypted` and the
    /// plaintext original is destroyed (only now — after the
    /// copy verified AND opened through the real migrator). On
    /// ANY failure the launch mode drops to `.plaintextFallback`,
    /// the live file is the untouched (or rolled-back) plaintext
    /// store, and the conversion retries next launch.
    @discardableResult
    static func convertPlaintextStore(at databaseURL: URL) -> Bool {
        guard let key = fetchOrCreateKey() else {
            launchMode = .plaintextFallback
            Log.error("DatabaseVault", "vault key unavailable — store stays plaintext this launch, conversion retries next launch")
            return false
        }
        let fm = FileManager.default
        let directory = databaseURL.deletingLastPathComponent()
        let exportURL = directory.appendingPathComponent(exportFileName)
        removeFileAndSidecars(exportURL)
        do {
            try performConversion(databaseURL: databaseURL, exportURL: exportURL, key: key)
        } catch {
            launchMode = .plaintextFallback
            removeFileAndSidecars(exportURL)
            Log.error("DatabaseVault", "plaintext→encrypted conversion failed (\(error.localizedDescription)) — plaintext store kept untouched, retry next launch")
            return false
        }
        // Swap. Every connection to both files is closed at this
        // point (performConversion's queues/pools are scoped to
        // it). The plaintext original moves aside FIRST and is
        // destroyed only once the encrypted copy is in place.
        let asideURL = directory.appendingPathComponent(plaintextAsideName)
        removeFileAndSidecars(asideURL)
        do {
            try fm.moveItem(at: databaseURL, to: asideURL)
            try fm.moveItem(at: exportURL, to: databaseURL)
        } catch {
            if !fm.fileExists(atPath: databaseURL.path), fm.fileExists(atPath: asideURL.path) {
                try? fm.moveItem(at: asideURL, to: databaseURL)
            }
            launchMode = .plaintextFallback
            removeFileAndSidecars(exportURL)
            Log.error("DatabaseVault", "conversion swap failed (\(error.localizedDescription)) — plaintext store kept, retry next launch")
            return false
        }
        removeFileAndSidecars(asideURL)
        launchMode = .encrypted
        didEncryptStoreThisLaunch = true
        Log.info("DatabaseVault", "store encrypted with SQLCipher — plaintext original destroyed after verification")
        return true
    }

    /// Export + verify, with all GRDB objects scoped to this
    /// function so the caller's swap runs with no open
    /// connections to either file.
    private static func performConversion(databaseURL: URL, exportURL: URL, key: String) throws {
        // 1. Snapshot the source for verification, then flush
        //    the WAL so the file copy semantics are exact.
        let source = try DatabaseQueue(path: databaseURL.path)
        let snapshot = try source.read { db in try verificationSnapshot(db) }
        guard snapshot.integrity == "ok" else {
            // Do not encrypt corruption — the normal corruption
            // path (probe → repair/reset) owns that file.
            throw VaultError.sourceIntegrityCheckFailed
        }
        try source.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }

        // 2. The vendor recipe (GRDB README, "encrypt a
        //    clear-text database"): create the encrypted queue
        //    at a distinct path, then export into it from the
        //    plaintext connection via sqlcipher_export.
        let exportQueue = try DatabaseQueue(
            path: exportURL.path,
            configuration: diskConfiguration(readonly: false, passphrase: key)
        )
        try source.inDatabase { db in
            try db.execute(
                sql: """
                    ATTACH DATABASE ? AS encrypted KEY ?;
                    SELECT sqlcipher_export('encrypted');
                    DETACH DATABASE encrypted;
                    """,
                arguments: [exportQueue.path, key]
            )
        }
        try exportQueue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }

        // 3. Verify the copy WITH the key before anything is
        //    swapped: integrity, per-table row counts and the
        //    applied-migration set must equal the source's, and
        //    the REAL migrator must run against the copy — a
        //    migration failure surfaces here, while the
        //    plaintext original is still the live store.
        guard verifyEncryptedCopy(at: exportURL, expected: snapshot, key: key) else {
            throw VaultError.verificationFailed
        }
    }

    private static func verifyEncryptedCopy(at url: URL, expected: VerificationSnapshot, key: String) -> Bool {
        do {
            let pool = try DatabasePool(
                path: url.path,
                configuration: diskConfiguration(readonly: false, passphrase: key)
            )
            let actual = try pool.read { db in try verificationSnapshot(db) }
            guard actual.integrity == "ok",
                  actual.counts == expected.counts,
                  actual.migrations == expected.migrations
            else {
                Log.error("DatabaseVault", "encrypted copy verification mismatch — conversion aborted")
                return false
            }
            _ = try AppDatabase(pool)
            return true
        } catch {
            Log.error("DatabaseVault", "encrypted copy verification failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Verification snapshot

    private struct VerificationSnapshot {
        var integrity: String?
        var counts: [String: Int]
        var migrations: Set<String>
    }

    /// The tables whose row counts prove the export carried the
    /// user's data. Intersected with the file's actual tables:
    /// a store written by an older build may predate some of
    /// them (its migrations have not run yet at this point in
    /// the launch) — the export copies the schema wholesale, so
    /// the intersection is identical on both sides.
    private static let verificationTables = [
        "playlist", "category", "liveStream", "vodStream", "series",
        "season", "episode", "downloadedItem", "watchHistory",
        "favorite", "m3uChannel", "m3uFavorite",
    ]

    private static func verificationSnapshot(_ db: Database) throws -> VerificationSnapshot {
        let existing = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        var counts: [String: Int] = [:]
        for table in verificationTables where existing.contains(table) {
            counts[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
        }
        return VerificationSnapshot(
            integrity: try String.fetchOne(db, sql: "PRAGMA integrity_check"),
            counts: counts,
            migrations: try AppDatabase.appliedMigrationIdentifiers(db)
        )
    }

    // MARK: - Helpers

    private static func removeFileAndSidecars(_ url: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        try? fm.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
        try? fm.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
    }
}
