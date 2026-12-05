import SwiftUI

// Build 95 (Settings team, Worker 6 — Downloads & Storage):
// `StorageSettingsSection` and `DownloadsSettingsSection`,
// extracted from Views/Components/SettingsComponents.swift
// (old line ranges 2270–2445 and 2949–3024) and reworked for
// the overlap audit:
//
//   • Download-storage size had THREE displays: the Downloads
//     settings page's per-playlist "storage used" row, the
//     Storage page's downloads breakdown row, and the Downloads
//     library (dashboard + two more rows on the same screen).
//     ONE home per surface now: the Storage page breakdown is
//     the settings home for disk usage, and the library's
//     Storage Dashboard is the library's only size display.
//     The settings-page row and both repeated library rows are
//     removed (see DownloadsSections.swift).
//   • Row order — Downloads page: download behaviour first
//     (Wi-Fi only, auto-download next episode), downloaded-
//     content management second (Delete All Downloads).
//     Storage page: usage breakdown first, cache controls
//     second (image-cache limit, Clear Cache — moved out of
//     the cache breakdown row into its own row), cleanup
//     actions last (clear watch / search history).
//
// Same struct names, same signatures, same @AppStorage keys
// and stores — reorganised only, no control dropped. Shared
// helpers (`ScopedSectionHeader`, `SettingsIconTile`,
// `settingsCardRows()`, `ImageCacheLimit`, `L`) stay in the
// monolith / their own files and are used, never redefined.

struct StorageSettingsSection: View {
    @State private var cacheBytes: Int64 = 0
    /// Build 93 (C6#4): the rest of the footprint — before build
    /// 93 this page showed only the cache figure, so it could not
    /// answer "what is Super X using on my phone?" while the
    /// downloads total sat on another page and the catalog /
    /// database size was shown nowhere.
    @State private var downloadsBytes: Int64 = 0
    @State private var databaseBytes: Int64 = 0
    @AppStorage(ImageCacheLimit.defaultsKey) private var imageCacheLimitMB = ImageCacheLimit.defaultMB
    /// Build 61 (B10, F2): the two clear-history confirmations.
    @State private var showClearWatchHistory = false
    @State private var showClearSearchHistory = false
    @State private var searchHistoryCount = SearchHistoryStore.queries.count

    private var totalBytes: Int64 { cacheBytes + downloadsBytes + databaseBytes }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("storage.title"), thisPlaylist: false)) {
            // — Usage breakdown (real figures from the real
            // services, in full, display only) —

            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "internaldrive", tint: .gray)
                Text(L("storage.total"))
                    .fontWeight(.semibold)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "arrow.down.circle", tint: .gray)
                Text(L("storage.downloads"))
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: downloadsBytes, countStyle: .file))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "cylinder.split.1x2", tint: .gray)
                Text(L("storage.database"))
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: databaseBytes, countStyle: .file))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "photo.stack", tint: .gray)
                Text(L("storage.cache"))
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                    .foregroundColor(.secondary)
            }

            // — Cache controls —

            // Build 93 (C6#4): the cache cap, previously a fixed
            // internal figure the user could neither see nor
            // change — now a real control over the pipeline's
            // limits (see `ImageCacheLimit`).
            Picker(selection: $imageCacheLimitMB) {
                ForEach(ImageCacheLimit.presetsMB, id: \.self) { mb in
                    Text("\(mb) MB").tag(mb)
                }
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "gauge.with.dots.needle.50percent", tint: .gray)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("storage.image_cache_limit"))
                        Text(L("storage.image_cache_limit.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .pickerStyle(.menu)
            .onChange(of: imageCacheLimitMB) { _, newValue in
                ImageCacheLimit.apply(limitMB: newValue)
                refresh()
            }

            // Build 95: Clear Cache as its own cache-control row
            // (it used to sit inside the cache breakdown row
            // above). Same action — `StorageService.clearCache()`
            // touches Library/Caches + URLCache only, never
            // downloads, the database or settings — and still
            // disabled at zero.
            Button {
                StorageService.clearCache()
                refresh()
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "trash", tint: .gray)
                    Text(L("storage.clear_cache"))
                        .foregroundColor(.primary)
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .disabled(cacheBytes == 0)

            // — Cleanup actions (last) —

            // F2: Clear watch history — empties the watchHistory
            // table, which is the single store behind Continue
            // Watching / Continue Series / Recent Channels.
            Button {
                showClearWatchHistory = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "clock.arrow.circlepath", tint: .gray)
                    Text(L("storage.clear_watch_history"))
                        .foregroundColor(.primary)
                    Spacer()
                }
            }
            .buttonStyle(.plain)

            // F2: Clear search history — the SAME SearchHistoryStore
            // the in-search clear calls (O6 single instance).
            Button {
                showClearSearchHistory = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "magnifyingglass", tint: .gray)
                    Text(L("storage.clear_search_history"))
                        .foregroundColor(.primary)
                    Spacer()
                    if searchHistoryCount > 0 {
                        Text("\(searchHistoryCount)")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(searchHistoryCount == 0)
        }
        .settingsCardRows()
        .task {
            refresh()
            searchHistoryCount = SearchHistoryStore.queries.count
        }
        .alert(L("storage.clear_watch_history.confirm_title"), isPresented: $showClearWatchHistory) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("storage.clear_watch_history"), role: .destructive) {
                Task { await WatchHistoryClearing.clearAll() }
            }
        } message: {
            Text(L("storage.clear_watch_history.confirm_message"))
        }
        .alert(L("storage.clear_search_history.confirm_title"), isPresented: $showClearSearchHistory) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("storage.clear_search_history"), role: .destructive) {
                SearchHistoryStore.clear()
                searchHistoryCount = 0
            }
        } message: {
            Text(L("storage.clear_search_history.confirm_message"))
        }
    }

    private func refresh() {
        cacheBytes = StorageService.cacheSizeBytes()
        downloadsBytes = StorageService.downloadsSizeBytes()
        databaseBytes = Self.databaseFootprintBytes()
    }

    /// Build 93 (C6#4): the catalog/database footprint — the
    /// live GRDB file plus its WAL/SHM sidecars. The path
    /// mirrors `Persistence.databaseFileURL()`'s own
    /// construction (Application Support / <bundle id> /
    /// Database / db.sqlite); that function is private to the
    /// persistence layer, so the path is rebuilt here from the
    /// same parts.
    private static func databaseFootprintBytes() -> Int64 {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: false
        ) else { return 0 }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.irqus.superx"
        let directory = appSupport
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("Database", isDirectory: true)
        var total: Int64 = 0
        for name in ["db.sqlite", "db.sqlite-wal", "db.sqlite-shm"] {
            let url = directory.appendingPathComponent(name)
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attributes[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }
}

/// The legacy Downloads group: download behaviour first
/// (Wi-Fi only — "download.wifi_only"; auto-download next
/// episode — "downloads.autoDownloadNextEpisode", the key
/// DownloadManager reads), then downloaded-content management
/// (Delete All Downloads for this playlist). The downloads
/// library itself (with the storage-cap picker and the Storage
/// Dashboard) stays DownloadsView, linked from the same hub
/// page. Build 95: the per-playlist "storage used" row that sat
/// between them is REMOVED — download disk usage has one
/// settings home, the Storage page breakdown (and the library's
/// dashboard in DownloadsView); the byte count is still loaded
/// here because it gates Delete All Downloads exactly as before.
struct DownloadsSettingsSection: View {
    let playlist: Playlist

    @AppStorage("download.wifi_only") private var downloadWifiOnly = false
    @AppStorage("downloads.autoDownloadNextEpisode") private var autoDownloadNextEpisode = false
    /// Build 96 (Settings #11): the storage cap's current value,
    /// DISPLAY ONLY — the picker's one home stays the Downloads
    /// library (DownloadsSections); this binding is never
    /// written from here, it only shows the user that a cap
    /// exists and what it is. Same key, same default as
    /// DownloadsView's binding.
    @AppStorage("download.storage_cap_gb") private var storageCapGB: Int = 20
    /// Build 96 (Settings #10): auto-delete watched downloads
    /// window in days (0 = off), enforced by DownloadsView on
    /// open against the finished-history (≥98%) set.
    @AppStorage("downloads.autoDeleteWatchedDays") private var autoDeleteWatchedDays = 0
    @State private var downloadUsedBytes: Int64 = 0
    @State private var showingDeleteAllDownloadsAlert = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("download.title"), thisPlaylist: true)) {
            Toggle(isOn: $downloadWifiOnly) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "wifi", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("download.wifi_only.title"))
                        Text(L("download.wifi_only.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $autoDownloadNextEpisode) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "arrow.down.to.line.compact", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("download.auto_next.title"))
                        Text(L("download.auto_next.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Build 96 (Settings #11): the cap, visible from
            // Settings at last — a display row only (see the
            // binding note above); the Downloads library below
            // (one door down on this same hub page) is where it
            // is changed.
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "externaldrive.fill", tint: AppTheme.accent)
                Text(L("downloadcap.title"))
                Spacer()
                Text(DetailFormatting.fileSizeText(Int64(storageCapGB) * 1_000_000_000))
                    .foregroundColor(.secondary)
            }

            // Build 96 (Settings #10): auto-delete watched —
            // DownloadsView deletes finished (≥98% watched)
            // downloads older than this window when it opens.
            SettingsPickerRow(
                systemImage: "timer",
                tint: AppTheme.accent,
                title: L("downloads.auto_delete.title"),
                selection: $autoDeleteWatchedDays
            ) {
                Text(L("common.off")).tag(0)
                ForEach([7, 30], id: \.self) { days in
                    Text(L("downloads.auto_delete.days_format", days)).tag(days)
                }
            }

            if downloadUsedBytes > 0 {
                Button(role: .destructive) {
                    showingDeleteAllDownloadsAlert = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "trash", tint: AppTheme.live)
                        Text(L("download.delete_all"))
                    }
                }
            }
        }
        .settingsCardRows()
        .task { await refreshDownloadUsage() }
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
    }

    private func refreshDownloadUsage() async {
        let pid = playlist.id
        let bytes = await Task.detached(priority: .utility) {
            DownloadStorage.usedBytes(playlistId: pid)
        }.value
        await MainActor.run { downloadUsedBytes = bytes }
    }
}
