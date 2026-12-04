import SwiftUI
import GRDB

// MARK: - Build 96 (Settings-fix team): Hidden channels
//
// The management surface for `HiddenChannelStore` (Models/
// HiddenChannelStore.swift). Until now the store's primitives
// were only ever called in the HIDE direction from channel
// menus — a hidden channel had no unhide path anywhere in
// Settings (the Build 95 settings flag). This section lists
// every channel hidden for THIS playlist and unhides them,
// one by one or all at once.
//
// It follows `LockedCategoriesSection` (ParentalSettings.swift)
// exactly: a per-playlist Section with a ScopedSectionHeader,
// .settingsCardRows(), @State rows loaded in .task from GRDB
// via AppDatabase.shared.read, branching on playlist.kind
// (.m3u -> DBM3UChannel + the store's M3U calls; otherwise
// Xtream -> DBLiveStream + the store's Xtream calls).
//
// A hidden ID whose catalog row no longer exists (the channel
// was dropped by a catalog refresh after it was hidden) STILL
// gets a row — with the parental.hidden_channels.unknown_format
// fallback name — and is still unhide-able; otherwise it would
// stay hidden forever with no way to clear it.

struct HiddenChannelsSection: View {
    let playlist: Playlist

    /// One hidden-channel row. `id` is the unified string form
    /// (String(streamId) for Xtream, the channelId itself for
    /// M3U); exactly one of `xtreamId` / `m3uId` is non-nil,
    /// matching the playlist's kind, so the unhide action calls
    /// the store with the right ID type (Int vs String).
    private struct HiddenChannelRow: Identifiable {
        let id: String
        let name: String
        let xtreamId: Int?
        let m3uId: String?
    }

    @ObservedObject private var hiddenStore = HiddenChannelStore.shared
    @State private var rows: [HiddenChannelRow] = []

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("parental.hidden_channels.title"), thisPlaylist: true)) {
            if rows.isEmpty {
                Text(L("parental.hidden_channels.empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "eye.slash.fill", tint: .gray)
                        Text(row.name)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            unhide(row)
                        } label: {
                            Text(L("parental.hidden_channels.unhide"))
                                .foregroundColor(AppTheme.accent)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if rows.count > 1 {
                    Button {
                        unhideAll()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconTile(systemImage: "eye.fill", tint: AppTheme.accent)
                            Text(L("parental.hidden_channels.unhide_all"))
                                .foregroundColor(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .settingsCardRows()
        // Reload whenever the store mutates (its `version` bumps
        // on every hide/unhide, here or anywhere else in the
        // app); the unhide actions below also reload explicitly.
        .task(id: hiddenStore.version) { await loadRows() }
    }

    // MARK: - Actions

    private func unhide(_ row: HiddenChannelRow) {
        if let m3uId = row.m3uId {
            hiddenStore.setHiddenM3U(false, playlistId: playlist.id, channelId: m3uId)
        } else if let xtreamId = row.xtreamId {
            hiddenStore.setHidden(false, playlistId: playlist.id, streamId: xtreamId)
        }
        Task { await loadRows() }
    }

    private func unhideAll() {
        if playlist.kind == .m3u {
            for channelId in hiddenStore.hiddenM3UIds(playlistId: playlist.id) {
                hiddenStore.setHiddenM3U(false, playlistId: playlist.id, channelId: channelId)
            }
        } else {
            for streamId in hiddenStore.hiddenIds(playlistId: playlist.id) {
                hiddenStore.setHidden(false, playlistId: playlist.id, streamId: streamId)
            }
        }
        Task { await loadRows() }
    }

    // MARK: - Loading

    private func loadRows() async {
        let pid = playlist.id
        if playlist.kind == .m3u {
            let hiddenIds = hiddenStore.hiddenM3UIds(playlistId: pid)
            guard !hiddenIds.isEmpty else {
                rows = []
                return
            }
            let channels = (try? await AppDatabase.shared.read { db in
                try DBM3UChannel
                    .filter(Column("playlistId") == pid)
                    .fetchAll(db)
            }) ?? []
            let nameById = Dictionary(channels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            rows = hiddenIds
                .map { channelId in
                    HiddenChannelRow(
                        id: channelId,
                        name: nameById[channelId] ?? L("parental.hidden_channels.unknown_format", channelId),
                        xtreamId: nil,
                        m3uId: channelId
                    )
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } else {
            let hiddenIds = hiddenStore.hiddenIds(playlistId: pid)
            guard !hiddenIds.isEmpty else {
                rows = []
                return
            }
            let streams = (try? await AppDatabase.shared.read { db in
                try DBLiveStream
                    .filter(Column("playlistId") == pid)
                    .fetchAll(db)
            }) ?? []
            let nameById = Dictionary(streams.map { ($0.streamId, $0.name) }, uniquingKeysWith: { first, _ in first })
            rows = hiddenIds
                .map { streamId in
                    HiddenChannelRow(
                        id: String(streamId),
                        name: nameById[streamId] ?? L("parental.hidden_channels.unknown_format", String(streamId)),
                        xtreamId: streamId,
                        m3uId: nil
                    )
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}
