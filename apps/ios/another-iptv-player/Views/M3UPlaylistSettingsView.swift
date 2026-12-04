import SwiftUI
import GRDB
import UniformTypeIdentifiers

/// M3U playlist için Noir ayar hub'ı (build 101). Xtream'in auth/abonelik
/// bölümleri yok; detaylar alt sayfalarda yaşar.
struct M3UPlaylistSettingsView: View {
    let playlist: Playlist
    let onDismiss: () -> Void

    @State private var channelCount: Int = 0
    @State private var groupCount: Int = 0
    @State private var historyCount: Int = 0

    @State private var isSyncing = false
    @State private var syncMessage: String?
    @State private var errorMessage: String?
    @State private var showError = false
    @State private var showFileImporter = false

    @State private var filterAdultContent: Bool
    @State private var showClearHistoryAlert = false

    @AppStorage("player.pipEnabled") private var pipEnabled = true
    @AppStorage("player.continuePlayingInBackground") private var continuePlayingInBackground = true
    @AppStorage("player.speedUpOnLongPress") private var speedUpOnLongPress = true
    @AppStorage("player.autoPlayNextEpisode") private var autoPlayNextEpisode = true
    @AppStorage("download.wifi_only") private var downloadWifiOnly = false
    @State private var downloadUsedBytes: Int64 = 0
    @State private var showingDeleteAllDownloadsAlert = false

    @ObservedObject private var locale = LocalizationManager.shared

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

    private var accountSubtitle: String {
        if playlist.serverURL.isEmpty { return "M3U · \(L("playlists.local_file"))" }
        return "M3U · \(URL(string: playlist.serverURL)?.host ?? playlist.serverURL)"
    }

    var body: some View {
        Form {
            Section {
                OndoPageTitle(title: L("dashboard.settings"))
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
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.allowedFileTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert(L("common.error"), isPresented: $showError, actions: {
            Button(L("common.ok"), role: .cancel) { }
        }, message: {
            Text(errorMessage ?? L("common.unknown_error"))
        })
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
            await fetchStats()
            await refreshDownloadUsage()
        }
        .refreshable {
            await fetchStats()
            await refreshDownloadUsage()
        }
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

    // MARK: - Account detail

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

                if !playlist.serverURL.isEmpty {
                    Button {
                        Task { await refreshFromURL() }
                    } label: {
                        HStack {
                            Text(L("settings.m3u.refresh_url"))
                            Spacer()
                            if isSyncing { ProgressView() }
                        }
                    }
                    .disabled(isSyncing)
                }

                Button {
                    showFileImporter = true
                } label: {
                    HStack {
                        Text(L("settings.m3u.refresh_file"))
                        Spacer()
                        Image(systemName: "doc.badge.arrow.up")
                    }
                }
                .disabled(isSyncing)

                if isSyncing, let msg = syncMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .listRowBackground(Noir.panel)

            Section(header: NoirMicroLabel(text: L("settings.playlist.info.title"))) {
                HStack {
                    Text(L("settings.playlist.name")); Spacer()
                    Text(playlist.name).foregroundColor(.secondary)
                }
                HStack {
                    Text(L("settings.playlist.type")); Spacer()
                    Text(L("settings.m3u.type_label")).foregroundColor(.secondary)
                }
                if !playlist.serverURL.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("settings.m3u.source_url"))
                        Text(playlist.serverURL)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .lineLimit(3)
                    }
                } else {
                    HStack {
                        Text(L("settings.m3u.source")); Spacer()
                        Text(L("playlists.local_file")).foregroundColor(.secondary)
                    }
                }
            }
            .listRowBackground(Noir.panel)

            // EPG veri ayarları — rehber ekranı yok; hesap detayının içinde.
            M3UEPGSettingsSection(playlist: playlist)

            Section(header: NoirMicroLabel(text: L("settings.stats.title"))) {
                HStack {
                    Text(L("settings.stats.channel_count")); Spacer()
                    Text("\(channelCount)").foregroundColor(.secondary)
                }
                HStack {
                    Text(L("settings.stats.group_count")); Spacer()
                    Text("\(groupCount)").foregroundColor(.secondary)
                }
                HStack {
                    Text(L("settings.stats.history_count")); Spacer()
                    Text(L("settings.stats.history_items_format", historyCount)).foregroundColor(.secondary)
                }
            }
            .listRowBackground(Noir.panel)

            Section(header: NoirMicroLabel(text: L("settings.content_management.title"))) {
                Toggle(isOn: $filterAdultContent) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.filter_adult.title"))
                        Text(L("settings.filter_adult.m3u_desc"))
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

    // MARK: - File Picker

    private static var allowedFileTypes: [UTType] {
        var types: [UTType] = [.plainText, .data]
        if let m3u = UTType(filenameExtension: "m3u") { types.insert(m3u, at: 0) }
        if let m3u8 = UTType(filenameExtension: "m3u8") { types.insert(m3u8, at: 0) }
        return types
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            errorMessage = err.localizedDescription
            showError = true
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await refreshFromLocalFile(url: url) }
        }
    }

    // MARK: - Sync

    private func refreshFromURL() async {
        isSyncing = true
        syncMessage = L("settings.m3u.downloading")
        defer {
            isSyncing = false
            syncMessage = nil
        }
        do {
            let content = try await M3UService().fetchRemote(urlString: playlist.serverURL)
            syncMessage = L("settings.m3u.parsing")
            let parsed = try await M3UParser.parseAsync(content)
            syncMessage = L("settings.m3u.saving")
            try await M3UImporter.replace(
                playlist: playlist,
                channels: parsed.channels,
                epgURL: parsed.epgURL
            )
            await fetchStats()
            await M3UContentStore.shared.reloadIfActive(playlist: playlist)
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func refreshFromLocalFile(url: URL) async {
        isSyncing = true
        syncMessage = L("settings.m3u.reading_file")
        defer {
            isSyncing = false
            syncMessage = nil
        }
        do {
            let content = try await M3UService().readLocalAsync(url: url)
            syncMessage = L("settings.m3u.parsing")
            let parsed = try await M3UParser.parseAsync(content)
            syncMessage = L("settings.m3u.saving")
            try await M3UImporter.replace(
                playlist: playlist,
                channels: parsed.channels,
                epgURL: parsed.epgURL,
                clearServerURL: true
            )
            await fetchStats()
            await M3UContentStore.shared.reloadIfActive(playlist: playlist)
        } catch {
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func fetchStats() async {
        do {
            let pid = playlist.id
            let stats = try await AppDatabase.shared.read { db -> (Int, Int, Int) in
                let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM m3uChannel WHERE playlistId = ?", arguments: [pid]) ?? 0
                let groups = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT groupTitle) FROM m3uChannel WHERE playlistId = ?", arguments: [pid]) ?? 0
                let history = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watchHistory WHERE playlistId = ?", arguments: [pid]) ?? 0
                return (count, groups, history)
            }
            await MainActor.run {
                self.channelCount = stats.0
                self.groupCount = stats.1
                self.historyCount = stats.2
            }
        } catch {
            print("M3U stats fetch error: \(error)")
        }
    }

    // MARK: - Adult Filter / History

    private func saveFilterSetting(newValue: Bool) async {
        var updated = playlist
        updated.filterAdultContent = newValue
        do {
            try await AppDatabase.shared.write { db in
                try updated.save(db)
            }
            await M3UContentStore.shared.reloadIfActive(playlist: updated)
        } catch {
            errorMessage = L("misc.save_setting_error", error.localizedDescription)
            showError = true
        }
    }

    private func clearHistory() async {
        do {
            let pid = playlist.id
            try await AppDatabase.shared.write { db in
                try db.execute(sql: "DELETE FROM watchHistory WHERE playlistId = ?", arguments: [pid])
            }
            await fetchStats()
        } catch {
            errorMessage = L("misc.history_delete_error", error.localizedDescription)
            showError = true
        }
    }
}
