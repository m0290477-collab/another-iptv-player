import SwiftUI

/// Build 61 (B8, J1 + R6): custom favorite groups surface.
///
/// Lives in the Library area alongside Favorites and Watch Later
/// (reachable from FavoritesView). Groups are created / renamed /
/// deleted here; items are added from each item's own menus (live
/// card menu, movie & series detail pages) and removed here.
///
/// R6: a group item whose catalog entry has vanished STAYS listed,
/// rendered from its add-time snapshot with an "unavailable" mark —
/// user data is never silently deleted. Available items navigate /
/// play through the same paths the Favorites surface uses.
struct FavoriteGroupsView: View {
    let playlist: Playlist

    @ObservedObject private var groupStore = FavoriteGroupStore.shared
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var showCreateGroup = false
    @State private var newGroupName = ""
    @State private var renamingGroup: FavoriteGroupStore.Group?
    @State private var renameText = ""
    @State private var pendingMovie: DBVODStream?
    @State private var pendingSeries: DBSeries?

    private var groups: [FavoriteGroupStore.Group] {
        groupStore.groups(playlistId: playlist.id)
    }

    var body: some View {
        Group {
            if groups.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(AppTheme.elevated))
                    Text(L("groups.empty"))
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Button {
                        showCreateGroup = true
                    } label: {
                        Label(L("groups.create"), systemImage: "plus")
                    }
                    // Build 95 (W7 cross-note, buttons worker): the
                    // empty state's primary CTA takes the shared
                    // brand style instead of the stock
                    // `.borderedProminent` + tint.
                    .buttonStyle(BrandPrimaryButtonStyle())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups) { group in
                        if group.items.isEmpty {
                            // Build 95 (W8): an empty group renders
                            // NO section header — one compact row
                            // carries its name, the shared
                            // group-empty caption and the same
                            // rename/delete menu, so the group
                            // stays manageable without a headed,
                            // content-less section.
                            Section {
                                emptyGroupRow(group)
                            }
                        } else {
                            Section {
                                ForEach(orderedItems(group)) { item in
                                    itemRow(group: group, item: item)
                                }
                            } header: {
                                HStack {
                                    Text(group.name)
                                    Spacer()
                                    groupMenu(group)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(L("groups.title"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showCreateGroup = true
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                }
                .accessibilityLabel(L("groups.create"))
            }
        }
        .alert(L("groups.create"), isPresented: $showCreateGroup) {
            TextField(L("groups.name_placeholder"), text: $newGroupName)
            Button(L("common.cancel"), role: .cancel) { newGroupName = "" }
            Button(L("groups.create")) {
                let name = newGroupName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    groupStore.createGroup(playlistId: playlist.id, name: name)
                }
                newGroupName = ""
            }
        }
        .alert(L("groups.rename"), isPresented: Binding(
            get: { renamingGroup != nil },
            set: { if !$0 { renamingGroup = nil } }
        )) {
            TextField(L("groups.name_placeholder"), text: $renameText)
            Button(L("common.cancel"), role: .cancel) { renamingGroup = nil }
            Button(L("common.save")) {
                if let group = renamingGroup {
                    let name = renameText.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty {
                        groupStore.renameGroup(playlistId: playlist.id, groupId: group.id, name: name)
                    }
                }
                renamingGroup = nil
            }
        }
        .navigationDestination(item: $pendingMovie) { movie in
            MovieDetailView(playlist: playlist, movie: movie)
        }
        .navigationDestination(item: $pendingSeries) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        .cinematicBackground()
    }

    // MARK: - Build 95 (W8): group ordering + shared group chrome

    /// Build 95 (W8): items inside a group render in the app's
    /// ONE type order — Live · Movies · Series ("m3uLive" counts
    /// as Live) — stable within a type, so a mixed custom group
    /// reads the same way the Favorites shelves do. Custom
    /// groups themselves keep their creation order: on the
    /// Favorites screen they are a separate destination (the
    /// folder link above the type shelves), never interleaved
    /// with the type shelves.
    private func orderedItems(_ group: FavoriteGroupStore.Group) -> [FavoriteGroupStore.Item] {
        func rank(_ type: String) -> Int {
            switch type {
            case "live", "m3uLive": return 0
            case "vod": return 1
            case "series": return 2
            default: return 3
            }
        }
        return group.items.enumerated()
            .sorted { a, b in
                let ra = rank(a.element.type), rb = rank(b.element.type)
                return ra != rb ? ra < rb : a.offset < b.offset
            }
            .map(\.element)
    }

    /// The rename/delete menu shared by a group's section
    /// header and an empty group's compact row — one menu,
    /// defined once.
    private func groupMenu(_ group: FavoriteGroupStore.Group) -> some View {
        Menu {
            Button {
                renameText = group.name
                renamingGroup = group
            } label: {
                Label(L("groups.rename"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                groupStore.deleteGroup(playlistId: playlist.id, groupId: group.id)
            } label: {
                Label(L("groups.delete"), systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(AppTheme.accent)
        }
    }

    /// Build 95 (W8): an empty group's single row — folder
    /// glyph, name, the group-empty caption, and the group
    /// menu. Rendered headerless (see the List above).
    private func emptyGroupRow(_ group: FavoriteGroupStore.Group) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 52, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(L("groups.group_empty"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            groupMenu(group)
        }
        .contentShape(Rectangle())
    }

    // MARK: - Item rows (R6-aware)

    /// The catalog record for a group item, when it still exists.
    private enum Resolved {
        case live(DBLiveStream)
        case vod(DBVODStream)
        case series(DBSeries)
        case unavailable
    }

    private func resolve(_ item: FavoriteGroupStore.Item) -> Resolved {
        switch item.type {
        case "live":
            guard let streamId = Int(item.itemId),
                  let stream = contentStore.liveStreams.first(where: { $0.stream.streamId == streamId })?.stream
            else { return .unavailable }
            return .live(stream)
        case "vod":
            guard let streamId = Int(item.itemId),
                  let movie = contentStore.vodStreams.first(where: { $0.stream.streamId == streamId })?.stream
            else { return .unavailable }
            return .vod(movie)
        case "series":
            guard let seriesId = Int(item.itemId),
                  let series = contentStore.seriesItems.first(where: { $0.series.seriesId == seriesId })?.series
            else { return .unavailable }
            return .series(series)
        default:
            return .unavailable
        }
    }

    @ViewBuilder
    private func itemRow(group: FavoriteGroupStore.Group, item: FavoriteGroupStore.Item) -> some View {
        let resolved = resolve(item)
        // Build 95 (W8): per-type art, matching the Favorites
        // shelves — live gets the wide logo treatment (.fit),
        // movies and series get poster-aspect art (.fill).
        let isLiveType = item.type == "live" || item.type == "m3uLive"
        HStack(spacing: 12) {
            CachedImage(
                url: item.imageURL.flatMap { ArtworkURL.url(from: $0) },
                width: isLiveType ? 52 : 30,
                height: isLiveType ? 38 : 44,
                cornerRadius: AppTheme.smallCornerRadius,
                contentMode: isLiveType ? .fit : .fill,
                iconName: isLiveType ? "tv" : (item.type == "vod" ? "film" : "play.tv"),
                // Build 95 (images, placeholders): pass the item's
                // own title so the placeholder carries the designed
                // identity (CachedImage renders the title text only
                // on slots ≥80×100, so this row's 44 pt slot keeps
                // the icon-only form — the identity is supplied
                // either way, per the C9 call-site rule).
                title: item.title
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if case .unavailable = resolved {
                    Label(L("groups.unavailable"), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.statusWarning)
                }
            }
            Spacer(minLength: 8)
            Button(role: .destructive) {
                groupStore.removeItem(playlistId: playlist.id, groupId: group.id, item: item)
            } label: {
                Image(systemName: "minus.circle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("groups.remove_item"))
        }
        .contentShape(Rectangle())
        .onTapGesture {
            switch resolved {
            case .live(let stream):
                let live = LiveChannelCategorySection.xtreamLiveQueue()
                playerOverlay.present(playlistId: playlist.id) {
                    LivePlayerShell(playlist: playlist, queue: live.queue, sections: live.sections,
                                    initialStream: stream, initialHistory: nil, subtitle: nil)
                }
            case .vod(let movie):
                pendingMovie = movie
            case .series(let series):
                pendingSeries = series
            case .unavailable:
                break // R6: stays listed, honestly marked; nothing to open.
            }
        }
    }
}

/// Shared J1 "add to group" menu content for item menus/detail pages:
/// one toggle row per existing group (checkmarked when the item is
/// already a member). Group CREATION lives on FavoriteGroupsView —
/// menus never spawn alert flows.
struct FavoriteGroupMenuItems: View {
    let playlist: Playlist
    let item: FavoriteGroupStore.Item
    /// Context menus cannot host a NavigationLink reliably; callers
    /// inside one pass false and the row simply appears once at least
    /// one group exists (creation lives on FavoriteGroupsView).
    var allowCreateLink: Bool = true

    @ObservedObject private var groupStore = FavoriteGroupStore.shared

    var body: some View {
        let groups = groupStore.groups(playlistId: playlist.id)
        if groups.isEmpty {
            if allowCreateLink {
                NavigationLink {
                    FavoriteGroupsView(playlist: playlist)
                } label: {
                    Label(L("groups.add_to_group"), systemImage: "folder.badge.plus")
                }
            }
        } else {
            Menu {
                ForEach(groups) { group in
                    Button {
                        groupStore.toggle(playlistId: playlist.id, groupId: group.id, item: item)
                    } label: {
                        Label(
                            group.name,
                            systemImage: groupStore.contains(playlistId: playlist.id, groupId: group.id, item: item)
                                ? "checkmark.circle.fill" : "folder"
                        )
                    }
                }
            } label: {
                Label(L("groups.add_to_group"), systemImage: "folder.badge.plus")
            }
        }
    }
}
