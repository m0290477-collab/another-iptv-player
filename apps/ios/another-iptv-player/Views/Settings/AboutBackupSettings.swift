import SwiftUI
import UIKit
import GRDB
import UniformTypeIdentifiers

// MARK: - Build 95 (Settings team, Worker 9): About, Support & Backup/Data
//
// Extracted VERBATIM from Views/Components/SettingsComponents.swift
// (build 95 extraction pass; the coordinator deletes the old copies
// from the monolith). Same struct names, signatures, keys, stores
// and actions — reorganize only, nothing dropped:
//   ICloudSyncSettingsSection, BackupSettingsSection,
//   SupportSettingsSection (+ its FAQView destination),
//   DangerZoneSection.
// Backup & Data page order is settled in SettingsHubView:
// iCloud sync status -> backup/restore actions -> Danger Zone LAST.
// Support carries NO contact row: the owner has never provided a
// support address, and none is invented here (see the
// SupportSettingsSection header note carried over below).

/// Build 93 (C6#1): iCloud sync status, shown on Settings ▸
/// Backup & Data. Before build 93 the sync service ran with no
/// user interface anywhere — no status, no last-sync time, no
/// mention that it exists. This is a STATUS section, honestly:
/// sync follows iCloud account availability on the device and
/// cannot be switched off in-app, so there is no toggle to
/// offer. The playlists note is the other half of the finding:
/// favorites and history are keyed by playlist, and the app's
/// sync does not carry the playlists themselves — but their
/// credentials are mirrored into synchronizable Keychain items
/// (CredentialStore), so the note states exactly that: they
/// sync only through the user's own iCloud Keychain. (Build 96
/// corrected the earlier "this device only" wording — it was
/// false for the credentials.)
struct ICloudSyncSettingsSection: View {
    @State private var isActive = false
    @State private var lastSynced: Date?
    /// Build 96 (Settings #15): a manual sync run is in flight.
    @State private var isSyncing = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.icloud.title"), thisPlaylist: false)) {
            HStack(spacing: 12) {
                SettingsIconTile(
                    systemImage: isActive ? "icloud.fill" : "icloud.slash.fill",
                    tint: isActive ? AppTheme.accent : .gray
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(isActive ? L("settings.icloud.on") : L("settings.icloud.off"))
                    if isActive {
                        if let lastSynced {
                            Text(L("settings.icloud.last_synced_format",
                                   lastSynced.formatted(date: .abbreviated, time: .shortened)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L("settings.icloud.never_synced"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(L("settings.icloud.off_desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if isActive {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "arrow.triangle.2.circlepath", tint: AppTheme.accent)
                    Text(L("settings.icloud.covers"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "iphone", tint: .gray)
                    Text(L("settings.icloud.playlists_note"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                // Build 96 (Settings #15): Sync Now — runs the
                // service's existing upload paths (favorites +
                // watch history syncs; the settings leg re-pushes
                // through its own defaults-change debounce) and
                // re-reads the status afterwards. Before build 96
                // this section was status-only: a user whose
                // favorites hadn't appeared on a second device
                // had no action to take here.
                Button {
                    runSyncNow()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "arrow.triangle.2.circlepath", tint: AppTheme.accent)
                        Text(L("settings.icloud.sync_now"))
                            .foregroundColor(.primary)
                        Spacer()
                        if isSyncing { ProgressView() }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isSyncing)
            }
        }
        .settingsCardRows()
        .task { refresh() }
    }

    private func refresh() {
        isActive = ICloudSyncService.shared.isSyncActive
        lastSynced = ICloudSyncService.shared.lastSyncedAt
    }

    private func runSyncNow() {
        isSyncing = true
        Task {
            ICloudSyncService.shared.startIfNeeded()
            await ICloudSyncService.shared.syncFavorites()
            await ICloudSyncService.shared.syncWatchHistory()
            // The settings leg stamps its last-sync key from its
            // debounced push; give it a beat, then re-read the
            // status this section renders.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            refresh()
            isSyncing = false
        }
    }
}

// MARK: - Backup & Reset (C5 + C3)

/// C5 + C3 as ONE coherent pair of flows over the single
/// `SuperXBackupFile` format:
/// - "Export settings (no passwords)": preferences + playlists as
///   JSON, passwords EXCLUDED; import re-prompts for each Xtream
///   password before the playlist becomes usable.
/// - "Export full backup (with passwords)": the C3 local-file
///   export — credentials included, behind a plain-text warning
///   alert before the share sheet is even offered.
/// Import accepts either file. Reset to Defaults sits here too.
struct BackupSettingsSection: View {
    let playlists: [Playlist]

    @State private var settingsExportURL: URL?
    @State private var fullExportURL: URL?
    @State private var showFullWarning = false
    @State private var fullExportReady = false
    @State private var showImporter = false
    @State private var importMessage: String?
    @State private var showImportResult = false
    @State private var pendingPasswordDTOs: [BackupPlaylistDTO] = []
    @State private var enteredPasswords: [Int: String] = [:]
    @State private var showPasswordPrompt = false
    @State private var showResetConfirm = false
    @State private var showResetDone = false
    // Build 61 (B3, S5): import is two-step — a decoded, validated
    // file waits here behind a summary + explicit confirm before
    // anything is applied.
    @State private var pendingImportFile: SuperXBackupFile?
    @State private var showImportSummary = false
    @State private var importSummaryText = ""
    /// Source playlist id → target playlist id, built as imported
    /// playlists land; the library apply maps through it.
    @State private var libraryIdMap: [String: UUID] = [:]
    /// Build 93 (C6#6): the confirmed file, held UNAPPLIED while
    /// its Xtream passwords are being entered. Before build 93
    /// the import applied settings (and the credential-free
    /// playlists) BEFORE the password sheet, so cancelling the
    /// sheet silently left a half-applied import. Now nothing is
    /// applied until the sheet's Save — a cancel discards the
    /// whole import and says so.
    @State private var pendingPasswordFile: SuperXBackupFile?
    /// Build 96 (Settings #16): when the user last took a backup
    /// out through either export ShareLink (seconds since 1970;
    /// 0 = never). Device-local by design — it is NOT in the
    /// iCloud whitelist, because a backup taken on another
    /// device says nothing about this one.
    @AppStorage("backup.lastExportAt") private var lastExportAt: Double = 0

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.backup.title"), thisPlaylist: false)) {
            if let settingsExportURL {
                ShareLink(item: settingsExportURL) {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "square.and.arrow.up", tint: AppTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings.backup.export_settings"))
                                .foregroundColor(.primary)
                            Text(L("settings.backup.export_settings.desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                // Build 96 (Settings #16): stamp the export when
                // the user actually takes the share sheet.
                .simultaneousGesture(TapGesture().onEnded { stampExport() })
            }

            Button {
                showFullWarning = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "exclamationmark.lock.fill", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.backup.export_full"))
                            .foregroundColor(.primary)
                        Text(L("settings.backup.export_full.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)

            if fullExportReady, let fullExportURL {
                ShareLink(item: fullExportURL) {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "square.and.arrow.up.fill", tint: .orange)
                        Text(L("settings.backup.export_full.confirm"))
                            .foregroundColor(AppTheme.accent)
                    }
                }
                .simultaneousGesture(TapGesture().onEnded { stampExport() })
            }

            // Build 96 (Settings #16): the scope truth, on the
            // section itself — a backup carries playlists,
            // library, customization and watch history, but NOT
            // downloaded video files; users routinely assume
            // otherwise. The Downloads screen already detects
            // the missing files after a restore and offers
            // re-download.
            Text(L("settings.backup.excludes_downloads"))
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                showImporter = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "square.and.arrow.down", tint: AppTheme.accentRed)
                    Text(L("settings.backup.import"))
                        .foregroundColor(.primary)
                }
            }
            .buttonStyle(.plain)

            Button(role: .destructive) {
                showResetConfirm = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "arrow.counterclockwise", tint: .red)
                    Text(L("settings.reset.title"))
                }
            }
            .buttonStyle(.plain)

            // Build 96 (Settings #16): the section's memory —
            // when a backup last left this device (or Never).
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "clock", tint: .gray)
                Text(lastExportText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .settingsCardRows()
        .task(id: playlists.count) { await prepareSettingsExport() }
        .alert(L("settings.backup.full_warning.title"), isPresented: $showFullWarning) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("settings.backup.export_full.confirm")) {
                Task {
                    await prepareFullExport()
                    fullExportReady = true
                }
            }
        } message: {
            Text(L("settings.backup.full_warning.message"))
        }
        // Build 61 (B3, S5): the summary + confirm step — nothing
        // from the file is applied until the user confirms here.
        .alert(L("backup.import.summary_title"), isPresented: $showImportSummary) {
            Button(L("common.cancel"), role: .cancel) { pendingImportFile = nil }
            Button(L("settings.backup.import")) {
                if let file = pendingImportFile {
                    pendingImportFile = nil
                    Task { await performImport(file) }
                }
            }
        } message: {
            Text(importSummaryText)
        }
        .alert(L("settings.reset.title"), isPresented: $showResetConfirm) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("settings.reset.title"), role: .destructive) {
                AppPreferenceKeys.resetToDefaults()
                showResetDone = true
            }
        } message: {
            Text(L("settings.reset.message"))
        }
        .alert(L("settings.reset.title"), isPresented: $showResetDone) {
            Button(L("common.ok"), role: .cancel) { }
        } message: {
            Text(L("settings.reset.done"))
        }
        .alert(L("settings.backup.import"), isPresented: $showImportResult) {
            Button(L("common.ok"), role: .cancel) { }
        } message: {
            Text(importMessage ?? "")
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        // Build 93 (C6#6): a swipe-dismiss of the password sheet
        // is a cancel too — the pending file is still unapplied,
        // so it is discarded with the same "nothing was applied"
        // message. (The sheet's Save clears the pending file
        // BEFORE dismissing, so this only fires on a real cancel.)
        .sheet(isPresented: $showPasswordPrompt, onDismiss: {
            if pendingPasswordFile != nil {
                cancelPendingImport()
            }
        }) {
            passwordPromptSheet
        }
    }

    // MARK: Export preparation

    /// Build 96 (Settings #16): the "Last backup" line's text.
    private var lastExportText: String {
        guard lastExportAt > 0 else { return L("settings.backup.never") }
        let date = Date(timeIntervalSince1970: lastExportAt)
        return L("settings.backup.last_format",
                 date.formatted(date: .abbreviated, time: .shortened))
    }

    private func stampExport() {
        lastExportAt = Date().timeIntervalSince1970
    }

    private func writeTempFile(_ file: SuperXBackupFile, name: String) -> URL? {
        guard let data = try? file.encodedData() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    private func prepareSettingsExport() async {
        var file = SuperXBackupFile.make(playlists: playlists, includeCredentials: false)
        // Build 61 (B3, S5): the export also carries the library —
        // favorites (both stores) + watch-later lists.
        file.library = await BackupService.collectLibrary(playlistIds: playlists.map(\.id))
        // Build 92 (X3 F1): …and the per-playlist customization +
        // followed teams the exact-key settings half cannot see.
        file.customization = BackupService.collectCustomization(playlistIds: playlists.map(\.id))
        settingsExportURL = writeTempFile(file, name: "superx-settings.json")
    }

    private func prepareFullExport() async {
        var file = SuperXBackupFile.make(playlists: playlists, includeCredentials: true)
        file.library = await BackupService.collectLibrary(playlistIds: playlists.map(\.id))
        file.customization = BackupService.collectCustomization(playlistIds: playlists.map(\.id))
        fullExportURL = writeTempFile(file, name: "superx-full-backup.json")
    }

    // MARK: Import

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else {
            importMessage = L("settings.backup.import.failed")
            showImportResult = true
            return
        }
        Task { await importFile(at: url) }
    }

    private func importFile(at url: URL) async {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        // Build 61 (B3, S5): validate FIRST — an unreadable or
        // non-Super X file fails here with the graceful error and
        // nothing is applied. A valid file goes to the summary +
        // confirm step; `performImport` runs only on confirm.
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(SuperXBackupFile.self, from: data),
              file.format == "superx-backup" else {
            importMessage = L("settings.backup.import.failed")
            showImportResult = true
            return
        }
        let favoriteCount = (file.library?.favorites.count ?? 0) + (file.library?.m3uFavorites.count ?? 0)
        let watchlistCount = file.library?.watchlist.reduce(0) { $0 + $1.movieIds.count } ?? 0
        if let library = file.library {
            // Build 93 (C6#2): the summary counts watch history
            // too — before build 93 the file didn't carry it and
            // the summary's silence hid the exclusion.
            importSummaryText = L(
                "backup.import.summary_history_format",
                file.playlists.count, favoriteCount, watchlistCount,
                library.history.count, file.settings.count
            )
        } else {
            importSummaryText = L(
                "backup.import.summary_format",
                file.playlists.count, favoriteCount, watchlistCount, file.settings.count
            )
        }
        pendingImportFile = file
        showImportSummary = true
    }

    /// Routes a confirmed backup file: when it needs Xtream
    /// passwords (a credential-free file with Xtream playlists),
    /// the password sheet comes FIRST and nothing is applied
    /// until its Save (build 93, C6#6 — previously settings and
    /// the credential-free playlists were already applied by
    /// then, so cancelling the sheet silently half-applied the
    /// import). Files needing no passwords finish immediately.
    private func performImport(_ file: SuperXBackupFile) async {
        let needsPassword = file.playlists.filter {
            !file.includesCredentials && $0.kind != PlaylistKind.m3u.rawValue
        }
        if needsPassword.isEmpty {
            await finishImport(file, pendingDTOs: [], entered: [:])
        } else {
            pendingPasswordDTOs = needsPassword
            pendingPasswordFile = file
            enteredPasswords = [:]
            showPasswordPrompt = true
        }
    }

    /// Applies a confirmed backup file in full: settings, then
    /// playlists (passwords from the file itself, from the sheet,
    /// or none for M3U), then the library + customization through
    /// the source→target id map. Runs ONLY when the import is
    /// committed — never before the password step completes.
    private func finishImport(
        _ file: SuperXBackupFile,
        pendingDTOs: [BackupPlaylistDTO],
        entered: [Int: String]
    ) async {
        file.applySettings()
        libraryIdMap = [:]

        var importedCount = 0
        for dto in file.playlists {
            let password: String
            if file.includesCredentials {
                password = dto.password ?? ""
            } else if dto.kind == PlaylistKind.m3u.rawValue {
                password = ""
            } else if let index = pendingDTOs.firstIndex(where: {
                $0.id == dto.id && $0.serverURL == dto.serverURL && $0.username == dto.username
            }) {
                password = entered[index] ?? ""
            } else {
                password = ""
            }
            if await saveImported(dto.makePlaylist(password: password)) {
                importedCount += 1
            }
            await recordLibraryMapping(for: dto)
        }
        let libraryResult = await applyPendingLibrary(file)
        applyPendingCustomization(file)
        importMessage = importDoneMessage(playlists: importedCount, library: libraryResult)
        showImportResult = true
    }

    /// The honest end-of-import summary. With a library, the
    /// counts include the restored watch history (build 93,
    /// C6#2); without one, the older format stands.
    private func importDoneMessage(
        playlists: Int, library: BackupService.ApplyResult?
    ) -> String {
        if let library {
            return L("backup.import.done_history_format", playlists,
                     library.favoritesImported, library.watchlistImported,
                     library.historyImported)
        }
        return L("settings.backup.import.done_format", playlists)
    }

    /// Build 93 (C6#6): cancelling the password step cancels the
    /// WHOLE import — the pending file was never applied, so the
    /// end state is exactly "nothing from the file was applied",
    /// and the result message says so.
    private func cancelPendingImport() {
        pendingPasswordFile = nil
        pendingPasswordDTOs = []
        enteredPasswords = [:]
        showPasswordPrompt = false
        importMessage = L("backup.import.cancelled")
        showImportResult = true
    }

    /// Maps one imported DTO's source id onto the playlist that
    /// now exists locally (same identity rule `saveImported`
    /// dedupes by: kind + server + username).
    private func recordLibraryMapping(for dto: BackupPlaylistDTO) async {
        guard let sourceId = dto.id else { return }
        let target = try? await AppDatabase.shared.read { db in
            try Playlist.fetchAll(db).first {
                $0.kind.rawValue == dto.kind
                    && $0.serverURL == dto.serverURL
                    && $0.username == dto.username
            }
        }
        if let target = target ?? nil {
            libraryIdMap[sourceId] = target.id
        }
    }

    /// Applies the file's library (favorites + watch-later) when
    /// it has one; nil when the file carries no library.
    private func applyPendingLibrary(_ file: SuperXBackupFile) async -> BackupService.ApplyResult? {
        guard let library = file.library else { return nil }
        return await BackupService.applyLibrary(library, playlistIdMap: libraryIdMap)
    }

    /// Build 92 (X3 F1): applies the file's customization
    /// (per-playlist defaults values + followed teams) through
    /// the same id map as the library; a no-op for files written
    /// before build 92.
    private func applyPendingCustomization(_ file: SuperXBackupFile) {
        guard let customization = file.customization else { return }
        _ = BackupService.applyCustomization(customization, playlistIdMap: libraryIdMap)
    }

    /// Saves one imported playlist unless an identical record
    /// (same kind + server + username) already exists. Returns
    /// whether a row was written.
    private func saveImported(_ playlist: Playlist) async -> Bool {
        do {
            let exists = try await AppDatabase.shared.read { db in
                try Playlist.fetchAll(db).contains {
                    $0.kind == playlist.kind
                        && $0.serverURL == playlist.serverURL
                        && $0.username == playlist.username
                }
            }
            guard !exists else { return false }
            // N1 (B13): an imported playlist joins the keychain
            // restore mirror like any other save path.
            // Build 66 (W2, item 6): mirror FIRST (the Keychain is
            // the working store), then write the row with the
            // legacy password column blanked.
            CredentialStore.mirror(playlist)
            var stored = playlist
            stored.password = ""
            // Build 96 (VAULT): same blanking for the dead EPG
            // URL fields — never persisted (see M3UImporter).
            stored.m3uEpgURL = nil
            stored.epgURLOverride = nil
            try await AppDatabase.shared.write { db in try stored.save(db) }
            return true
        } catch {
            return false
        }
    }

    private var passwordPromptSheet: some View {
        NavigationStack {
            // Build 66 (W10): List, not Form — same sections,
            // bindings and save path, on the hub pages' card
            // treatment (insetGrouped + card rows + shared header).
            List {
                Section {
                    // Build 93 (C6#6): the copy now matches the
                    // atomic flow — nothing is imported until Save.
                    Text(L("backup.import.passwords.message"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .settingsCardRows()
                ForEach(Array(pendingPasswordDTOs.enumerated()), id: \.offset) { index, dto in
                    Section(header: SettingsSectionHeader(title: dto.name)) {
                        Text(dto.username)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        SecureField(L("settings.playlist.password"), text: Binding(
                            get: { enteredPasswords[index] ?? "" },
                            set: { enteredPasswords[index] = $0 }
                        ))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    }
                    .settingsCardRows()
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .cinematicScrollBackground()
            .navigationTitle(L("settings.backup.import.passwords_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Build 93 (C6#6): Cancel abandons the whole
                    // import — nothing from the file has been
                    // applied yet, and the result message says so.
                    Button(L("common.cancel")) { cancelPendingImport() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        // Build 93 (C6#6): Save is what COMMITS
                        // the import — the whole file (settings,
                        // every playlist, library, customization)
                        // applies now, in `finishImport`. The
                        // pending file is cleared BEFORE the sheet
                        // dismisses so the sheet's onDismiss doesn't
                        // read the commit as a cancel.
                        let file = pendingPasswordFile
                        let dtos = pendingPasswordDTOs
                        let entered = enteredPasswords
                        pendingPasswordFile = nil
                        pendingPasswordDTOs = []
                        enteredPasswords = [:]
                        showPasswordPrompt = false
                        if let file {
                            Task { await finishImport(file, pendingDTOs: dtos, entered: entered) }
                        }
                    }
                }
            }
        }
    }
}

/// Item 13 (the missing half): the in-app FAQ and the diagnostics
/// copy action. Privacy Policy / Terms already live in
/// PrivacyLegalSection (verified) and are not duplicated here.
/// There is deliberately NO contact row — the owner has not named
/// a support destination. Diagnostics carry app version, OS,
/// device model and playlist count/kinds ONLY — no server URLs,
/// no usernames, no credentials.
struct SupportSettingsSection: View {
    let playlists: [Playlist]

    @State private var diagnosticsCopied = false
    @State private var copyResetTask: Task<Void, Never>?
    /// F3 (B13): connection & speed test state.
    @State private var speedTestRunning = false
    @State private var speedOutcome: ConnectionSpeedTestService.Outcome?
    @State private var speedTestServerName: String?

    /// The playlist the speed test measures: the ACTIVE one (the
    /// content stores' active id), falling back to the first
    /// saved playlist. Nil when there is nothing to test.
    private var speedTestPlaylist: Playlist? {
        let activeId = PlaylistContentStore.shared.activePlaylistId ?? M3UContentStore.shared.activePlaylistId
        if let activeId, let active = playlists.first(where: { $0.id == activeId }) {
            return active
        }
        return playlists.first
    }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("support.title"), thisPlaylist: false)) {
            NavigationLink {
                FAQView()
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "questionmark.circle.fill", tint: AppTheme.accent)
                    Text(L("support.faq.title"))
                }
            }

            // F3: connection & speed test against the ACTIVE
            // provider's server only (see ConnectionSpeedTestService).
            Button {
                runSpeedTest()
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "speedometer", tint: AppTheme.accentRed)
                    Text(L("speedtest.run"))
                        .foregroundColor(.primary)
                    Spacer()
                    if speedTestRunning { ProgressView() }
                }
            }
            .buttonStyle(.plain)
            .disabled(speedTestRunning || speedTestPlaylist == nil)

            if let outcome = speedOutcome {
                speedTestResultRows(outcome)
            }

            Button {
                copyDiagnostics()
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "doc.on.doc.fill", tint: .gray)
                    Text(L("support.diagnostics.copy"))
                        .foregroundColor(.primary)
                    Spacer()
                    if diagnosticsCopied {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.bold))
                            .foregroundColor(AppTheme.statusSuccess)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .settingsCardRows()
        .onDisappear { copyResetTask?.cancel() }
    }

    // MARK: - F3: connection & speed test

    private func runSpeedTest() {
        guard let playlist = speedTestPlaylist else { return }
        // G5: with no network path the verdict is known without
        // a 20-second timeout — report it immediately.
        if OfflineState.shared.isOffline {
            speedTestServerName = playlist.name
            speedOutcome = ConnectionSpeedTestService.Outcome(
                verdict: .unreachable, responseTimeMs: nil, throughputMbps: nil, sampledBytes: 0)
            return
        }
        speedTestRunning = true
        speedOutcome = nil
        speedTestServerName = playlist.name
        Task {
            let outcome = await ConnectionSpeedTestService.run(playlist: playlist)
            speedOutcome = outcome
            speedTestRunning = false
        }
    }

    @ViewBuilder
    private func speedTestResultRows(_ outcome: ConnectionSpeedTestService.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: outcome.verdict == .unreachable ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(outcome.verdict == .good ? AppTheme.statusSuccess : (outcome.verdict == .weak ? AppTheme.statusWarning : AppTheme.statusError))
                Text(L(verdictKey(outcome.verdict)))
                    .font(.subheadline.weight(.semibold))
                if let name = speedTestServerName {
                    Text(name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let ms = outcome.responseTimeMs {
                Text(L("speedtest.response_format", ms))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let mbps = outcome.throughputMbps {
                Text(L("speedtest.throughput_format", String(format: "%.1f", mbps)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // The method, labeled in small text: the sample came
            // from the provider's own server, capped — approximate
            // by construction, never a general internet speed.
            Text(L("speedtest.method_format", String(format: "%.1f", Double(outcome.sampledBytes) / 1_000_000)))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 52)
    }

    private func verdictKey(_ verdict: ConnectionSpeedTestService.Verdict) -> String {
        switch verdict {
        case .good: return "speedtest.verdict.good"
        case .weak: return "speedtest.verdict.weak"
        case .unreachable: return "speedtest.verdict.unreachable"
        }
    }

    private func copyDiagnostics() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        let xtreamCount = playlists.filter { $0.kind == .xtream }.count
        let m3uCount = playlists.count - xtreamCount
        var text = """
        Super X \(version) (\(build))
        iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)
        \(L("support.diagnostics.playlists_format", playlists.count, xtreamCount, m3uCount))
        \(L("support.diagnostics.language_format", LocalizationManager.shared.effectiveLanguageCode))
        """
        // G6 (B13): MetricKit's plain-language summary joins the
        // diagnostics ONLY when iOS has actually delivered
        // diagnostic payloads — nil keeps the text unchanged.
        if let metricKitSummary = MetricKitService.summaryForDiagnostics() {
            text += "\n" + metricKitSummary
        }
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        diagnosticsCopied = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { diagnosticsCopied = false }
        }
    }
}

/// The FAQ screen: real questions and answers about how this app
/// actually works (bring-your-own-provider, local-only data,
/// expiry, downloads, the PIN, backups).
struct FAQView: View {
    private let questionCount = 6

    var body: some View {
        List {
            ForEach(1...questionCount, id: \.self) { index in
                Section {
                    Text(L("support.faq.a\(index)"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } header: {
                    Text(L("support.faq.q\(index)"))
                        .font(.headline)
                        .foregroundColor(.primary)
                        .textCase(nil)
                }
                .settingsCardRows()
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .cinematicScrollBackground()
        .navigationTitle(L("support.faq.title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// T6: the danger zone — "Sign out of all playlists" and "Erase
/// all app data", EACH behind a double confirmation (an
/// explanatory alert, then a second final confirm).
///
/// Erase is complete: it runs the ONE shared wipe
/// (`AccountDataDeletion.deleteAllLocalData` — playlists +
/// content, both favorite stores, watch history, downloads
/// metadata AND files, EPG, PIN, hidden categories, watchlist,
/// per-playlist stores) and then removes the ENTIRE UserDefaults
/// persistent domain (every app setting), resetting the
/// in-memory language/accent stores so the gate that follows is
/// a genuine first-run state.
///
/// Stores cleared by Erase (audited by grep over
/// @AppStorage / UserDefaults / GRDB tables):
/// GRDB tables (via AccountDataDeletion): playlist, category,
/// liveStream, vodStream, series, season, episode, favorite,
/// m3uFavorite, m3uChannel, watchHistory, downloadedItem,
/// epgProgramme, epgChannel, epgSource + staging tables.
/// UserDefaults: the whole persistent domain — every
/// @AppStorage preference, HiddenCategoryStore,
/// CategoryOrderStore, WatchlistStore, ProviderExpiryStore,
/// PlaylistHealthStore, PlaylistLibraryStore,
/// ParentalControlStore locks, gate drafts/session keys,
/// subtitle/audio-delay/track-preference stores, widget and
/// intent keys. Keychain: the parental PIN. Files: download
/// files + resume data, the Nuke image caches, URLCache.
/// In-memory: both content stores unloaded, EPG store reset,
/// widget snapshot emptied.
struct DangerZoneSection: View {
    let onExitToGate: () -> Void

    @State private var showSignOutFirst = false
    @State private var showSignOutFinal = false
    @State private var showEraseFirst = false
    @State private var showEraseFinal = false
    /// The PIN guard the old Privacy & Legal "Delete Account" row
    /// carried (round 15, C5) moves here with the erase: with a
    /// parental PIN set, the PIN comes before both confirmations.
    @State private var showPINForErase = false
    @State private var isWorking = false
    @State private var showError = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("danger.title"), thisPlaylist: false)) {
            Button(role: .destructive) {
                showSignOutFirst = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "rectangle.portrait.and.arrow.right", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("danger.sign_out_all"))
                        Text(L("danger.sign_out_all.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if isWorking { Spacer(); ProgressView() }
                }
            }
            .buttonStyle(.plain)
            .disabled(isWorking)

            Button(role: .destructive) {
                if PINStore.hasPIN {
                    showPINForErase = true
                } else {
                    showEraseFirst = true
                }
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "trash.fill", tint: .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("danger.erase"))
                        Text(L("danger.erase.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if isWorking { Spacer(); ProgressView() }
                }
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
        }
        .settingsCardRows()
        .sheet(isPresented: $showPINForErase) {
            PINEntrySheet(message: L("pin.guard.delete_account")) {
                DispatchQueue.main.async { showEraseFirst = true }
            }
        }
        // Sign out of all playlists: confirmation 1 of 2.
        .alert(L("danger.sign_out_all"), isPresented: $showSignOutFirst) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("danger.continue"), role: .destructive) {
                DispatchQueue.main.async { showSignOutFinal = true }
            }
        } message: {
            Text(L("danger.sign_out_all.message"))
        }
        // Sign out of all playlists: confirmation 2 of 2 (final).
        .alert(L("danger.sign_out_all.final_title"), isPresented: $showSignOutFinal) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("danger.sign_out_all.final_confirm"), role: .destructive) {
                Task { await signOutAll() }
            }
        } message: {
            Text(L("danger.sign_out_all.final_message"))
        }
        // Erase all app data: confirmation 1 of 2.
        .alert(L("danger.erase"), isPresented: $showEraseFirst) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("danger.continue"), role: .destructive) {
                DispatchQueue.main.async { showEraseFinal = true }
            }
        } message: {
            Text(L("danger.erase.message"))
        }
        // Erase all app data: confirmation 2 of 2 (final).
        .alert(L("danger.erase.final_title"), isPresented: $showEraseFinal) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("danger.erase.final_confirm"), role: .destructive) {
                Task { await eraseAll() }
            }
        } message: {
            Text(L("danger.erase.final_message"))
        }
        .alert(L("common.error"), isPresented: $showError) {
            Button(L("common.ok"), role: .cancel) {}
        } message: {
            Text(L("danger.error_message"))
        }
    }

    /// Removes every saved playlist and all of its per-playlist
    /// data through the shared per-playlist deletion path; app
    /// settings themselves are kept. Ends at the gate with no
    /// active playlist.
    private func signOutAll() async {
        isWorking = true
        let playlists = (try? await AppDatabase.shared.read { db in
            try Playlist.fetchAll(db)
        }) ?? []
        var succeeded = true
        for playlist in playlists {
            if !(await AccountDataDeletion.deletePlaylistData(playlist)) {
                succeeded = false
            }
            await ParentalControlStore.shared.removeAll(playlistId: playlist.id)
        }
        await PlaylistContentStore.shared.unload()
        await M3UContentStore.shared.unload()
        isWorking = false
        if succeeded {
            onExitToGate()
        } else {
            showError = true
        }
    }

    /// The full erase described in the type header.
    private func eraseAll() async {
        isWorking = true
        let wiped = await AccountDataDeletion.deleteAllLocalData()
        await ParentalControlStore.shared.removeAllEverywhere()
        // Every remaining UserDefaults key — the entire app
        // domain, no key list to fall behind the tree.
        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
        }
        // The in-memory stores that mirror defaults must not
        // repaint the erased values back. Build 92 (B4): the
        // factory default is `.flame`, not `.blue`.
        AccentThemeStore.shared.preset = .crimson
        LocalizationManager.shared.selectedLanguage = "system"
        isWorking = false
        if wiped {
            onExitToGate()
        } else {
            showError = true
        }
    }
}
