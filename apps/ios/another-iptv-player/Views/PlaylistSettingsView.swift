import SwiftUI
import GRDB

/// Noir Settings hub (build 101, round-1 approved mockup 12): grouped cards —
/// Account / Appearance / General / About. All detailed settings live on
/// subpages so no base functionality is lost.
struct PlaylistSettingsView: View {
    let playlist: Playlist
    let onDismiss: () -> Void

    @State private var authResponse: XtreamAuthResponse?
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Katalog yenileme (syncContents) hatası — playlist bilgi hatasından (errorMessage)
    /// ayrı tutulur; eskiden ikisi karışıyor ve "Try Again" yanlış işlemi tetikliyordu.
    @State private var syncError: String?

    @State private var isPasswordRevealed = false

    @State private var isSyncing = false
    @State private var progressMessage: String?

    @State private var liveCount: Int = 0
    @State private var vodCount: Int = 0
    @State private var seriesCount: Int = 0
    @State private var historyCount: Int = 0

    @State private var filterAdultContent: Bool
    @State private var showClearHistoryAlert = false

    @AppStorage("player.pipEnabled") private var pipEnabled = true
    @AppStorage("player.continuePlayingInBackground") private var continuePlayingInBackground = true
    @AppStorage("player.speedUpOnLongPress") private var speedUpOnLongPress = true
    @AppStorage("player.autoPlayNextEpisode") private var autoPlayNextEpisode = true
    @AppStorage("download.wifi_only") private var downloadWifiOnly = false

    @State private var downloadUsedBytes: Int64 = 0
    @State private var showingDeleteAllDownloadsAlert = false

    init(playlist: Playlist, onDismiss: @escaping () -> Void) {
        self.playlist = playlist
        self.onDismiss = onDismiss
        _filterAdultContent = State(initialValue: playlist.filterAdultContent)
    }

    private var versionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        return L("noir.settings.version_format", short, build, L("noir.free_forever"))
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    OndoPageTitle(title: L("dashboard.settings"))
                    if let userInfo = authResponse?.userInfo {
                        Text("\(L("settings.playlist.subscription")) · \(calculateRemainingDays(expDate: userInfo.expDate))")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 6)
                .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4))
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            Section {
                NavigationLink {
                    accountDetail
                } label: {
                    HStack(spacing: 12) {
                        OndoAvatar(name: playlist.name, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(playlist.name)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(Noir.textPrimary)
                                .lineLimit(1)
                            Text(accountSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Button {
                    onDismiss()
                } label: {
                    hubRow(icon: "plus", title: L("noir.add_account"), subtitle: L("noir.add_account.subtitle"), chevron: true)
                }
            } header: {
                NoirMicroLabel(text: L("noir.settings.account"))
            }
            .listRowBackground(Noir.panel)

            Section {
                hubRow(icon: "paintbrush.fill", title: L("noir.settings.theme"), value: L("noir.settings.theme_value"))
                hubRow(icon: "swirl.circle.fill", title: L("noir.settings.accent"), value: L("noir.settings.accent_value"))
                NavigationLink {
                    SubtitleAppearanceSettingsPage()
                } label: {
                    hubRow(icon: "captions.bubble.fill", title: L("noir.settings.subtitle_appearance"), subtitle: L("noir.settings.subtitle_appearance.subtitle"))
                }
            } header: {
                NoirMicroLabel(text: L("noir.settings.appearance"))
            }
            .listRowBackground(Noir.panel)

            Section {
                NavigationLink {
                    NoirLanguagePage()
                } label: {
                    hubRow(icon: "globe", title: L("settings.language.title"))
                }
                NavigationLink {
                    storageDetail
                } label: {
                    hubRow(
                        icon: "arrow.down.circle.fill",
                        title: L("noir.settings.storage"),
                        subtitle: ByteCountFormatter.string(fromByteCount: downloadUsedBytes, countStyle: .file)
                    )
                }
                NavigationLink {
                    playbackDetail
                } label: {
                    hubRow(icon: "play.circle.fill", title: L("noir.settings.playback"))
                }
            } header: {
                NoirMicroLabel(text: L("noir.settings.general"))
            }
            .listRowBackground(Noir.panel)

            Section {
                NavigationLink {
                    NoirInfoTextPage(title: L("noir.settings.privacy"), text: L("noir.privacy.text"))
                } label: {
                    hubRow(icon: "lock.shield.fill", title: L("noir.settings.privacy"))
                }
                NavigationLink {
                    NoirInfoTextPage(title: L("noir.settings.terms"), text: L("noir.terms.text"))
                } label: {
                    hubRow(icon: "doc.text.fill", title: L("noir.settings.terms"))
                }
                HStack {
                    Text(L("settings.about.version"))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Noir.textPrimary)
                    Spacer()
                    Text(versionText)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 2)
            } header: {
                NoirMicroLabel(text: L("settings.about.title"))
            }
            .listRowBackground(Noir.panel)

            Section {
                Text(L("noir.settings.footer"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Noir.microGray)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
            .listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden)
        .background(Noir.bg.ignoresSafeArea())
        .tint(Noir.accentEnd)
        .alert(L("history.clear.title"), isPresented: $showClearHistoryAlert) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("common.confirm_delete_yes"), role: .destructive) {
                Task { await clearHistory() }
            }
        } message: {
            Text(L("history.clear.message.all"))
        }
        .alert(L("download.delete_all"), isPresented: $showingDeleteAllDownloadsAlert) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("common.confirm_delete_yes"), role: .destructive) {
                Task {
                    await DownloadManager.shared.deleteAll(playlistId: playlist.id)
                    await refreshDownloadUsage()
                }
            }
        } message: {
            Text(L("download.delete_all.message"))
        }
        .task {
            await fetchAuthInfo()
            await fetchLocalStats()
            await refreshDownloadUsage()
        }
        .refreshable {
            await fetchAuthInfo()
            await fetchLocalStats()
            await refreshDownloadUsage()
        }
    }

    private var accountSubtitle: String {
        let source = playlist.serverURL.isEmpty ? L("playlists.local_file") : (URL(string: playlist.serverURL)?.host ?? playlist.serverURL)
        return "Xtream · \(source)"
    }

    private func hubRow(icon: String, title: String, subtitle: String? = nil, value: String? = nil, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Noir.textPrimary)
                .frame(width: 30, height: 30)
                .background(Noir.tile, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Noir.textPrimary)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 6)
            if let value {
                Text(value)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Noir.microGray)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    // MARK: - Account detail (switch / refresh / info / stats / content)

    private var accountDetail: some View {
        Form {
            Section {
                Button {
                    onDismiss()
                } label: {
                    HStack {
                        Text(L("settings.back_to_list"))
                        Spacer()
                        Image(systemName: "list.bullet.rectangle")
                    }
                }

                Button(action: {
                    Task { await syncContents() }
                }) {
                    HStack {
                        Text(L("settings.refresh_all"))
                        Spacer()
                        if isSyncing {
                            ProgressView()
                        }
                    }
                }
                .disabled(isSyncing)

                if isSyncing, let msg = progressMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                if let syncError {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(syncError)
                            .font(.caption)
                            .foregroundColor(.red)
                        Button(L("common.try_again")) {
                            Task { await syncContents() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
            }
            .listRowBackground(Noir.panel)

            // — Playlist & Abonelik Bilgileri (birleşik) —
            Section(header: HStack {
                Text(L("settings.playlist.info.title"))
                Spacer()
                if authResponse?.userInfo != nil {
                    Button(action: {
                        Task { await fetchAuthInfo() }
                    }) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .textCase(.none)
                }
            }) {
                HStack {
                    Text(L("settings.playlist.name"))
                    Spacer()
                    Text(playlist.name)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(L("settings.playlist.server_url"))
                    Spacer()
                    Text(playlist.serverURL)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(L("settings.playlist.username"))
                    Spacer()
                    Text(playlist.username)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text(L("settings.playlist.password"))
                    Spacer()
                    if isPasswordRevealed {
                        Text(playlist.password)
                            .foregroundColor(.secondary)
                    } else {
                        Text(String(repeating: "•", count: playlist.password.count))
                            .foregroundColor(.secondary)
                    }

                    Button(action: {
                        isPasswordRevealed.toggle()
                    }) {
                        Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                            .foregroundColor(.accentColor)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BorderlessButtonStyle())
                    .accessibilityLabel(isPasswordRevealed ? L("settings.hide_password") : L("settings.show_password"))
                }

                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView(L("settings.playlist.fetching_info"))
                        Spacer()
                    }
                } else if let error = errorMessage {
                    Text(L("settings.playlist.info_error", error))
                        .foregroundColor(.red)
                    Button(L("common.try_again")) {
                        Task { await fetchAuthInfo() }
                    }
                } else if let userInfo = authResponse?.userInfo {
                    HStack {
                        Text(L("settings.playlist.subscription"))
                        Spacer()
                        Text(calculateRemainingDays(expDate: userInfo.expDate))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L("settings.playlist.active_connection"))
                        Spacer()
                        Text(userInfo.activeCons ?? L("settings.playlist.unknown"))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L("settings.playlist.max_connection"))
                        Spacer()
                        Text(userInfo.maxConnections ?? L("settings.playlist.unlimited"))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .listRowBackground(Noir.panel)

            // — İçerik İstatistikleri + Sunucu Bilgileri —
            if authResponse?.userInfo != nil {
                Section(header: NoirMicroLabel(text: L("settings.stats.title"))) {
                    HStack {
                        Text(L("settings.stats.live_count"))
                        Spacer()
                        Text("\(liveCount)")
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L("settings.stats.movie_count"))
                        Spacer()
                        Text("\(vodCount)")
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L("settings.stats.series_count"))
                        Spacer()
                        Text("\(seriesCount)")
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text(L("settings.stats.history_count"))
                        Spacer()
                        Text(L("settings.stats.history_items_format", historyCount))
                            .foregroundColor(.secondary)
                    }
                }
                .listRowBackground(Noir.panel)

                if authResponse?.serverInfo?.timezone != nil
                    || (authResponse?.userInfo?.message.map { !$0.isEmpty } ?? false) {
                    Section(header: NoirMicroLabel(text: L("settings.server.title"))) {
                        if let timeZone = authResponse?.serverInfo?.timezone {
                            HStack {
                                Text(L("settings.server.timezone"))
                                Spacer()
                                Text(timeZone)
                                    .foregroundColor(.secondary)
                            }
                        }

                        if let message = authResponse?.userInfo?.message, !message.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L("settings.server.message"))
                                Text(message)
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .listRowBackground(Noir.panel)
                }

                // EPG veri ayarları — rehber ekranı yok (sahibi kesti); bu bölüm
                // yalnızca oynatıcının now/next verisini yapılandırır, hesap
                // detayının içinde yaşar, hub'da satırı yoktur.
                XtreamEPGSettingsSection(playlist: playlist)

                // — İçerik Yönetimi —
                Section(header: NoirMicroLabel(text: L("settings.content_management.title"))) {
                    Toggle(isOn: $filterAdultContent) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("settings.filter_adult.title"))
                            Text(L("settings.filter_adult.xtream_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: filterAdultContent) { _, newValue in
                        Task { await saveFilterSetting(newValue: newValue) }
                    }

                    Button(role: .destructive) {
                        showClearHistoryAlert = true
                    } label: {
                        HStack {
                            Text(L("history.clear.button_entry"))
                            Spacer()
                            Image(systemName: "trash")
                        }
                    }
                    .disabled(historyCount == 0)
                }
                .listRowBackground(Noir.panel)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Noir.bg.ignoresSafeArea())
        .tint(Noir.accentEnd)
        .toggleStyle(SwitchToggleStyle(tint: Noir.accentEnd))
        .navigationTitle(playlist.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Storage & Downloads detail

    private var storageDetail: some View {
        Form {
            Section(header: NoirMicroLabel(text: L("download.title"))) {
                NavigationLink {
                    DownloadsView(playlist: playlist)
                } label: {
                    HStack {
                        Text(L("download.title"))
                        Spacer()
                        Image(systemName: "arrow.down.circle")
                    }
                }

                Toggle(isOn: $downloadWifiOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("download.wifi_only.title"))
                        Text(L("download.wifi_only.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text(L("download.storage_used"))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: downloadUsedBytes, countStyle: .file))
                        .foregroundColor(.secondary)
                }

                if downloadUsedBytes > 0 {
                    Button(role: .destructive) {
                        showingDeleteAllDownloadsAlert = true
                    } label: {
                        HStack {
                            Text(L("download.delete_all"))
                            Spacer()
                            Image(systemName: "trash")
                        }
                    }
                }
            }
            .listRowBackground(Noir.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Noir.bg.ignoresSafeArea())
        .tint(Noir.accentEnd)
        .toggleStyle(SwitchToggleStyle(tint: Noir.accentEnd))
        .navigationTitle(L("noir.settings.storage"))
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Playback detail

    private var playbackDetail: some View {
        Form {
            Section(header: NoirMicroLabel(text: L("settings.player.title"))) {
                Toggle(isOn: $pipEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.pip.title"))
                        Text(L("settings.player.pip.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $continuePlayingInBackground) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.background.title"))
                        Text(L("settings.player.background.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $speedUpOnLongPress) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.longpress.title"))
                        Text(L("settings.player.longpress.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $autoPlayNextEpisode) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.autonext.title"))
                        Text(L("settings.player.autonext.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(Noir.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Noir.bg.ignoresSafeArea())
        .tint(Noir.accentEnd)
        .toggleStyle(SwitchToggleStyle(tint: Noir.accentEnd))
        .navigationTitle(L("noir.settings.playback"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func refreshDownloadUsage() async {
        let pid = playlist.id
        let bytes = await Task.detached(priority: .utility) {
            DownloadStorage.usedBytes(playlistId: pid)
        }.value
        await MainActor.run { downloadUsedBytes = bytes }
    }

    private func fetchLocalStats() async {
        do {
            let pid = playlist.id
            let counts = try await AppDatabase.shared.read { db in
                let live = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM liveStream WHERE playlistId = ?", arguments: [pid]) ?? 0
                let vod = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM vodStream WHERE playlistId = ?", arguments: [pid]) ?? 0
                let series = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM series WHERE playlistId = ?", arguments: [pid]) ?? 0
                let history = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watchHistory WHERE playlistId = ?", arguments: [pid]) ?? 0
                return (live, vod, series, history)
            }

            await MainActor.run {
                self.liveCount = counts.0
                self.vodCount = counts.1
                self.seriesCount = counts.2
                self.historyCount = counts.3
            }
        } catch {
            print("Stats fetch error: \(error)")
        }
    }

    private func clearHistory() async {
        do {
            let pid = playlist.id
            try await AppDatabase.shared.write { db in
                try db.execute(sql: "DELETE FROM watchHistory WHERE playlistId = ?", arguments: [pid])
            }
            await fetchLocalStats()
            // Continue watching row in Dashboard will update via GRDB watcher if implemented,
            // or on next disappear/appear.
        } catch {
            print("History clear error: \(error)")
        }
    }

    private func fetchAuthInfo() async {
        isLoading = true
        errorMessage = nil
        let client = XtreamAPIClient(playlist: playlist)
        do {
            let response = try await client.verify()
            await MainActor.run {
                self.authResponse = response
                self.isLoading = false
            }
            // Refresh the cached panel timezone (used for timeshift start-time
            // conversion) whenever it changed.
            if let tz = response.serverInfo?.timezone?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tz.isEmpty, tz != playlist.serverTimezone {
                var updated = playlist
                updated.serverTimezone = tz
                try? await AppDatabase.shared.write { db in try updated.save(db) }
            }
        } catch {
            await MainActor.run {
                self.errorMessage = error.localizedDescription
                self.isLoading = false
            }
        }
    }

    private func calculateRemainingDays(expDate: String?) -> String {
        guard let expDateStr = expDate, let timestamp = TimeInterval(expDateStr) else {
            return L("settings.playlist.unlimited_or_unknown")
        }

        if timestamp == 0 {
            return L("settings.playlist.unlimited")
        }

        let displayDate = Date(timeIntervalSince1970: timestamp)
        let calendar = Calendar.current
        let components = calendar.dateComponents([.day], from: Date(), to: displayDate)

        if let days = components.day {
            if days < 0 {
                return L("settings.playlist.expired")
            }
            return L("common.days_format", days)
        }
        return L("settings.playlist.unknown")
    }

    private func saveFilterSetting(newValue: Bool) async {
        var updated = playlist
        updated.filterAdultContent = newValue
        do {
            try await AppDatabase.shared.write { db in
                try updated.save(db)
            }
            // Filtre değişince içerikleri otomatik yeniden indir
            await syncContents()
        } catch {
            await MainActor.run {
                self.syncError = L("misc.save_setting_error", error.localizedDescription)
            }
        }
    }

    private func syncContents() async {
        isSyncing = true
        syncError = nil
        print("--- REFRESH SETTINGS: SYNC STARTED (SQLITE) ---")
        let totalStartTime = Date()

        do {
            try await PlaylistContentStore.shared.syncFromNetworkReplacingLocal(playlist: playlist) { msg in
                progressMessage = msg
            }
            print("--- REFRESH TOTAL TIME: \(Date().timeIntervalSince(totalStartTime)) seconds ---")
            await fetchLocalStats()
            await PlaylistContentStore.shared.reloadFromDatabaseIfActive(playlistId: playlist.id)
            await MainActor.run {
                self.isSyncing = false
                self.progressMessage = nil
            }
        } catch {
            await MainActor.run {
                self.syncError = L("misc.refresh_error", error.localizedDescription)
                self.isSyncing = false
                self.progressMessage = nil
            }
        }
    }
}

// MARK: - Shared Noir settings pages

/// Language picker hosted on its own page (the picker itself is a Form section).
struct NoirLanguagePage: View {
    var body: some View {
        Form {
            LanguagePickerSection()
        }
        .scrollContentBackground(.hidden)
        .background(Noir.bg.ignoresSafeArea())
        .tint(Noir.accentEnd)
        .navigationTitle(L("settings.language.title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Plain-text info page (Privacy / Terms) with factual, on-device statements.
struct NoirInfoTextPage: View {
    let title: String
    let text: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                NoirMicroLabel(text: title, accent: true)
                Text(text)
                    .font(.system(size: 15))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .noirBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
