import SwiftUI
import GRDB
import GRDBQuery

// MARK: - Build 95 (Settings team, Worker 8): Parental & Locks
//
// Extracted from Views/Components/SettingsComponents.swift
// (build 95 extraction pass; the coordinator deletes the old
// copies from the monolith). Same struct names, signatures,
// keys and stores — reorganize only, nothing dropped:
//   ParentalPINSection        (monolith lines 993-1062)
//   AppLockSection            (monolith lines 1075-1175)
//   AdultFilterSettingsSection(monolith lines 3031-3106)
//   LockedCategoriesSection   (monolith lines 2087-2219)
//
// File order IS the Parental & Locks page order:
//   PIN management -> App lock -> Adult filter -> Locked
//   categories. COORDINATOR: SettingsHubView's
//   parentalLocksDestination still lists the old order
//   (Adult -> PIN -> AppLock -> Locked); reorder it to match
//   this file when the monolith copies are deleted.
//
// ONE PIN STORY (the build-95 fix in this file): there is a
// single PIN, stored by `PINStore` (Keychain), and it gates
// Settings (the hub gate + the lock-settings toggle), the
// parental controls (adult-filter OFF guard, locked
// categories) and the app lock. Set / change / remove for
// that PIN lives in exactly ONE section — ParentalPINSection
// below. AppLockSection no longer offers its own PIN
// set/change/remove: the old build-61 AppLockService PIN was
// a second, separate PIN (separate Keychain item, separate
// sheets, copy that said "separate from the parental PIN"),
// which is precisely the two-PIN story the owner ordered
// gone. One honest leftover, flagged in
// reports/b95-settings-parental.md:
//   1. A LEGACY AppLockService PIN set before build 95 can
//      still exist on a device. AppLockSection keeps ONE
//      removal-only row for it (shown only while one exists)
//      so no stored credential is left unmanageable; it can
//      never be set or changed from Settings again.
// The build-95 model-layer follow-up has now landed
// (build 96): AppLockService.engageLock() / AppLockView verify
// PINStore at lock time, with legacy migration — a correct
// legacy PIN is accepted once through the legacy path, stored
// into PINStore, and the legacy item is deleted. Face ID /
// device passcode (always offered) is unaffected.
//
// COORDINATOR: `PINSetupSheet` (SettingsComponents.swift:910)
// is `private` (file-scoped) in the monolith, so this file
// cannot see it until the deletion pass drops that one
// `private` keyword. It stays in the monolith — used here,
// not redefined — like PINEntrySheet, SettingsIconTile,
// ScopedSectionHeader and .settingsCardRows().
//
// New / changed copy keys used below (EN source in the
// manifest for the 10-locale pass): pin.shared.desc,
// applock.enable.shared_desc, applock.shared_pin_note,
// applock.legacy_pin_note. The old applock.note ("separate
// from the parental PIN") is deliberately no longer used.

// MARK: - Parental PIN (the ONE PIN — management lives here)

/// C3/C5: the Parental PIN group shared by both settings screens —
/// set/change/remove the Keychain PIN and the "Lock settings with
/// PIN" toggle. The guards themselves live where the guarded
/// actions live (the screens' filter toggle, PrivacyLegalSection).
///
/// Build 95 (Worker 8): this section is the ONLY place the app's
/// single PIN is set, changed or removed. That one PIN (PINStore)
/// gates Settings, the adult-filter and locked-category guards
/// below, and the app lock — AppLockSection references it and
/// manages nothing. The footer row says so in the UI.
struct ParentalPINSection: View {
    @AppStorage("pin.lockSettings") private var lockSettings = false
    @State private var hasPIN = PINStore.hasPIN
    @State private var showSetup = false
    @State private var showRemoveEntry = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("pin.title"), thisPlaylist: false)) {
            if hasPIN {
                Button {
                    showSetup = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "lock.rotation", tint: .gray)
                        Text(L("pin.change"))
                            .foregroundColor(.primary)
                    }
                }
                .buttonStyle(.plain)

                Toggle(isOn: $lockSettings) {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "lock.fill", tint: AppTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("pin.lock_settings"))
                            Text(L("pin.lock_settings.desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button(role: .destructive) {
                    showRemoveEntry = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "lock.open.fill", tint: .red)
                        Text(L("pin.remove"))
                    }
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    showSetup = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "lock.fill", tint: AppTheme.accent)
                        Text(L("pin.set"))
                            .foregroundColor(.primary)
                    }
                }
                .buttonStyle(.plain)
            }

            // Build 95: the one-PIN story, stated where the PIN
            // is managed — this PIN also unlocks the app lock
            // below; there is no second PIN to set anywhere.
            Text(L("pin.shared.desc"))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsCardRows()
        .sheet(isPresented: $showSetup) {
            PINSetupSheet { hasPIN = PINStore.hasPIN }
        }
        .sheet(isPresented: $showRemoveEntry) {
            PINEntrySheet(message: L("pin.remove")) {
                PINStore.clearPIN()
                lockSettings = false
                hasPIN = false
            }
        }
        .onAppear { hasPIN = PINStore.hasPIN }
    }
}

// MARK: - App-open lock (build 61, B15, W1)

/// W1: the APP-open lock group, shown directly under the parental
/// PIN group in both settings screens. This lock guards opening
/// the app itself (cold start + return from background).
/// Unlock is by Face ID / Touch ID with the device passcode always
/// available as fallback, or by the app PIN when one is set — the
/// passcode path is what guarantees the user can never be locked
/// out permanently, so turning the lock on requires at least one
/// working unlock method (device auth evaluable, or set a PIN
/// first — the toggle routes there).
///
/// Build 95 (Worker 8, ONE PIN): the PIN half of that unlock is
/// THE PIN — the single PINStore PIN managed in ParentalPINSection
/// above. This section sets, changes and removes NO PIN of its
/// own; the build-61 separate app PIN (AppLockService's own
/// Keychain hash) is retired as a managed credential (its setup
/// sheet, AppPINSetupSheet, was deleted in build 96 after a
/// whole-app grep found zero call sites). The one exception is
/// removal-only: a legacy app PIN stored before build 95 still
/// gets a Remove row (verified through the legacy
/// AppPINEntrySheet, which checks the legacy PIN only and never
/// migrates it) so it can always be cleared; once gone, it
/// cannot be recreated here. Build 96: the runtime now verifies
/// the ONE PIN too — AppLockService.verifyPIN checks PINStore
/// first and migrates a correct legacy entry into PINStore,
/// deleting the legacy item, so the lock screen's PIN path is
/// no longer legacy-only.
struct AppLockSection: View {
    @AppStorage(AppLockService.enabledKey) private var appLockEnabled = false
    /// Build 96 (Settings #17): the relock delay (seconds) —
    /// AppLockService consults it when the app backgrounds.
    @AppStorage(AppLockService.relockDelayKey) private var relockDelaySeconds = 0
    @ObservedObject private var lockService = AppLockService.shared
    /// The ONE PIN (PINStore) — read for the enable gate and the
    /// reference copy; managed only in ParentalPINSection.
    @State private var hasPIN = PINStore.hasPIN
    /// A pre-build-95 AppLockService PIN, if one is still stored.
    @State private var hasLegacyPIN = AppLockService.hasLegacyPIN
    @State private var showSetup = false
    @State private var showRemoveLegacyEntry = false
    @State private var pendingEnable = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("applock.title"), thisPlaylist: false)) {
            Toggle(isOn: Binding(get: { appLockEnabled }, set: { setEnabled($0) })) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "lock.shield.fill", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("applock.enable"))
                        Text(L("applock.enable.shared_desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Build 96 (Settings #17): when the lock re-engages
            // after backgrounding — immediately (the historical
            // behaviour) or after a short grace window.
            if appLockEnabled {
                SettingsPickerRow(
                    systemImage: "timer",
                    tint: AppTheme.accent,
                    title: L("applock.relock.title"),
                    selection: $relockDelaySeconds
                ) {
                    Text(L("applock.relock.immediately")).tag(0)
                    Text(L("player.sleep_timer.minutes", 1)).tag(60)
                    Text(L("player.sleep_timer.minutes", 5)).tag(300)
                }
            }

            if hasLegacyPIN {
                Button(role: .destructive) {
                    showRemoveLegacyEntry = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "lock.open.fill", tint: .red)
                        Text(L("applock.pin_remove"))
                    }
                }
                .buttonStyle(.plain)

                Text(L("applock.legacy_pin_note"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text(L("applock.shared_pin_note"))
                .font(.caption)
                .foregroundColor(.secondary)
            Text(L("applock.passcode_note"))
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .settingsCardRows()
        .sheet(isPresented: $showSetup) {
            // The SHARED PIN setup (PINStore) from the monolith —
            // the same sheet ParentalPINSection presents; enabling
            // resumes once the one PIN exists.
            PINSetupSheet {
                hasPIN = PINStore.hasPIN
                if pendingEnable, PINStore.hasPIN {
                    appLockEnabled = true
                }
                pendingEnable = false
            }
        }
        .sheet(isPresented: $showRemoveLegacyEntry) {
            AppPINEntrySheet {
                AppLockService.clearPIN()
                hasLegacyPIN = false
            }
        }
        .onAppear {
            hasPIN = PINStore.hasPIN
            hasLegacyPIN = AppLockService.hasLegacyPIN
        }
    }

    /// Turning the lock on requires a working unlock method: when
    /// the device offers neither biometrics nor a passcode AND no
    /// PIN exists yet, route to the shared PIN setup first and
    /// enable only once the PIN is stored.
    private func setEnabled(_ newValue: Bool) {
        guard newValue else {
            appLockEnabled = false
            return
        }
        if PINStore.hasPIN || AppLockService.hasPIN || lockService.canUseDeviceOwnerAuthentication() {
            appLockEnabled = true
        } else {
            pendingEnable = true
            showSetup = true
        }
    }
}

// MARK: - Adult filter

/// The per-playlist adult-content filter. Turning it OFF is
/// guarded by THE PIN (PINStore — the single PIN managed in
/// ParentalPINSection above) whenever one is set; the copy and
/// the guard already spoke of that one PIN and are unchanged.
struct AdultFilterSettingsSection: View {
    let playlist: Playlist

    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @State private var filterAdultContent: Bool
    @State private var showPINForFilterOff = false
    @State private var suppressNextFilterSave = false

    init(playlist: Playlist) {
        self.playlist = playlist
        _filterAdultContent = State(initialValue: playlist.filterAdultContent)
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
    }

    private var currentPlaylist: Playlist {
        allPlaylists?.first(where: { $0.id == playlist.id }) ?? playlist
    }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.parental_controls.title"), thisPlaylist: false)) {
            Toggle(isOn: $filterAdultContent) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "shield.fill", tint: AppTheme.live)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.parental_controls.title"))
                        Text(L(playlist.kind == .m3u ? "settings.filter_adult.m3u_desc" : "settings.filter_adult.xtream_desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: filterAdultContent) { _, newValue in
                if suppressNextFilterSave {
                    suppressNextFilterSave = false
                    return
                }
                if newValue == false, PINStore.hasPIN {
                    suppressNextFilterSave = true
                    filterAdultContent = true
                    showPINForFilterOff = true
                    return
                }
                Task { await saveFilterSetting(newValue: newValue) }
            }
        }
        .settingsCardRows()
        .sheet(isPresented: $showPINForFilterOff) {
            PINEntrySheet(message: L("pin.guard.filter_off")) {
                suppressNextFilterSave = true
                filterAdultContent = false
                Task { await saveFilterSetting(newValue: false) }
            }
        }
    }

    private func saveFilterSetting(newValue: Bool) async {
        var updated = currentPlaylist
        updated.filterAdultContent = newValue
        // Build 96 (VAULT): whole-row save — blank the legacy
        // password column explicitly, like every funnel save
        // since build 66 (the struct can carry a
        // Keychain-restored in-memory password).
        updated.password = ""
        do {
            try await AppDatabase.shared.write { db in
                try updated.save(db)
            }
            if updated.kind == .m3u {
                await M3UContentStore.shared.reloadIfActive(playlist: updated)
            } else {
                // Legacy Xtream behaviour: a filter change
                // re-downloads the contents automatically.
                try? await PlaylistContentStore.shared.syncFromNetworkReplacingLocal(playlist: updated) { _ in }
                await PlaylistContentStore.shared.reloadFromDatabaseIfActive(playlistId: updated.id)
            }
        } catch {
            Log.error("Settings", "Adult filter save error: \(error.localizedDescription)")
        }
    }
}

// MARK: - Locked categories

/// Build 61 (B3, item 5): the per-playlist locked-categories
/// group. Locking is free; UNlocking (per category or all for
/// the session) verifies THE PIN (PINStore — the single PIN
/// managed in ParentalPINSection above). With no PIN set the
/// section says to set one above first — literally true in the
/// build-95 page order (PIN management is the first section).
struct LockedCategoriesSection: View {
    let playlist: Playlist

    /// One lockable category row; `key` is unique across types
    /// (the same category id can exist under live and vod).
    private struct CategoryLockRow: Identifiable {
        let type: String
        let id: String
        let name: String
        var key: String { "\(type)|\(id)" }
    }

    @ObservedObject private var parentalStore = ParentalControlStore.shared
    @State private var categories: [CategoryLockRow] = []
    /// Build 96 (Settings #18a): the category search — filters
    /// the already-loaded list by name; no new data.
    @State private var categorySearch = ""
    @State private var hasPIN = PINStore.hasPIN
    @State private var showPINForUnlockAll = false
    /// A lock toggle switched OFF, waiting for PIN verification.
    @State private var pendingUnlock: (type: String, id: String)?
    @State private var showPINForPendingUnlock = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("parental.locked.title"), thisPlaylist: true)) {
            if !hasPIN {
                Text(L("parental.locked.need_pin"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if categories.isEmpty {
                Text(L("parental.locked.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                // Build 96 (Settings #18a): at real catalog scale
                // (100+ categories) the flat list was unusable —
                // a search field over the loaded names. Shown
                // only when the list is long enough to need it.
                if categories.count > 10 {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(L("search.placeholder"), text: $categorySearch)
                            .autocorrectionDisabled()
                    }
                }
                ForEach(filteredCategories, id: \.key) { category in
                    Toggle(isOn: lockBinding(for: category)) {
                        HStack(spacing: 12) {
                            SettingsIconTile(
                                systemImage: parentalStore.isLocked(playlistId: playlist.id, type: category.type, categoryId: category.id)
                                    ? "lock.fill" : "lock.open.fill",
                                tint: .gray
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.name)
                                    .lineLimit(1)
                                Text(L(typeTitleKey(category.type)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if parentalStore.hasAnyLock(playlistId: playlist.id) {
                    Button {
                        showPINForUnlockAll = true
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconTile(systemImage: "lock.open.fill", tint: AppTheme.accent)
                            Text(L("parental.locked.unlock_session"))
                                .foregroundColor(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .settingsCardRows()
        .task { await loadCategories() }
        .onAppear { hasPIN = PINStore.hasPIN }
        .sheet(isPresented: $showPINForUnlockAll) {
            PINEntrySheet(message: L("parental.locked.enter_pin")) {
                parentalStore.unlockAllForSession(playlistId: playlist.id)
            }
        }
        .sheet(isPresented: $showPINForPendingUnlock) {
            PINEntrySheet(message: L("parental.locked.enter_pin")) {
                if let pending = pendingUnlock {
                    parentalStore.setLocked(false, playlistId: playlist.id, type: pending.type, categoryId: pending.id)
                    pendingUnlock = nil
                }
            }
        }
    }

    /// Build 96 (Settings #18a): the loaded categories under
    /// the search text (name match, case-insensitive — the same
    /// `CatalogTextSearch` the catalog surfaces use).
    private var filteredCategories: [CategoryLockRow] {
        let q = categorySearch.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return categories }
        return categories.filter { CatalogTextSearch.matches(search: q, text: $0.name) }
    }

    private func typeTitleKey(_ type: String) -> String {
        switch type {
        case "live": return "dashboard.live"
        case "vod": return "dashboard.movies"
        case "series": return "dashboard.series"
        default: return "dashboard.channels"
        }
    }

    /// Locking applies immediately; UNlocking a category here
    /// requires the PIN first (the toggle snaps back until the
    /// PIN sheet verifies).
    private func lockBinding(for category: CategoryLockRow) -> Binding<Bool> {
        Binding(
            get: { parentalStore.isLocked(playlistId: playlist.id, type: category.type, categoryId: category.id) },
            set: { newValue in
                if newValue {
                    parentalStore.setLocked(true, playlistId: playlist.id, type: category.type, categoryId: category.id)
                } else {
                    pendingUnlock = (type: category.type, id: category.id)
                    showPINForPendingUnlock = true
                }
            }
        )
    }

    private func loadCategories() async {
        let pid = playlist.id
        if playlist.kind == .m3u {
            // M3U categories are the channels' group titles — the
            // same ids the M3U category picker uses (type "m3u").
            let groups = (try? await AppDatabase.shared.read { db in
                try String.fetchAll(
                    db,
                    sql: "SELECT DISTINCT groupTitle FROM m3uChannel WHERE playlistId = ? AND groupTitle IS NOT NULL AND groupTitle != '' ORDER BY groupTitle",
                    arguments: [pid]
                )
            }) ?? []
            categories = groups.map { CategoryLockRow(type: "m3u", id: $0, name: $0) }
        } else {
            let rows = (try? await AppDatabase.shared.read { db in
                try DBCategory
                    .filter(Column("playlistId") == pid)
                    .order(Column("sortIndex"))
                    .fetchAll(db)
            }) ?? []
            categories = rows.map { CategoryLockRow(type: $0.type, id: $0.id, name: $0.name) }
        }
    }
}
