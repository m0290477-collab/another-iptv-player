import SwiftUI
import GRDB
import GRDBQuery

/// The app's ONE favorites surface (Xtream playlists).
///
/// Round 10 redesign (owner, build 46): the old header stacked a
/// segmented picker on an ultra-thin-material band, and its system
/// `.searchable` field hit the same double-mount glitch that broke
/// the Search page — the field now is the shared in-view
/// `CatalogSearchField`, the type switch is the shared pill style,
/// and each type gets a designed empty state. All data plumbing
/// (queries, filtering, the favorites play queue) is unchanged.
struct FavoritesView: View {
    let playlist: Playlist

    /// Build 65 (Favorites style 2 'Shelves by Type'): the type
    /// is no longer a switch — all three shelves render in one
    /// scroll. Build 95 (W8): the shelf ORDER is fixed app-wide
    /// (Live · Movies · Series, the tab order) on every favorites
    /// surface, so the caller's `initialType` no longer floats
    /// its shelf to the top — the same favorites always render
    /// in the same order, however the user arrived here. The
    /// value is still stored for call-site compatibility.
    @State private var selectedType: String
    @State private var searchText = ""
    @Environment(\.posterMetrics) private var posterMetrics
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @Query<FavoriteLiveRequest> private var favoriteLive: [LiveStreamWithCategory]
    @Query<FavoriteVODRequest> private var favoriteVODs: [VODWithCategory]
    @Query<FavoriteSeriesRequest> private var favoriteSeries: [SeriesWithCategory]
    @Query<WatchProgressMapRequest> private var vodProgressMap: [String: Double]
    @Query<WatchProgressMapRequest> private var seriesProgressMap: [String: Double]

    // Build 93 (C7#1 — the F6 unification, surface only): this
    // page is the ONE saved surface. The stores stay separate
    // (Favorites DB, WatchlistStore — no merge, no migration);
    // what unifies is the SURFACE: Watch Later renders here
    // alongside the favorite shelves, with its existing
    // cards/actions.
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var watchlistStore = WatchlistStore.shared

    /// shahid-style: true when this page is the My List TAB's root —
    /// the tab bar stays visible and the title reads "My List".
    var isTabRoot: Bool = false

    init(playlist: Playlist, initialType: String = "vod", isTabRoot: Bool = false) {
        self.playlist = playlist
        self.isTabRoot = isTabRoot
        self._selectedType = State(initialValue: initialType)
        _favoriteLive = Query(FavoriteLiveRequest(playlistId: playlist.id), in: \.appDatabase)
        _favoriteVODs = Query(FavoriteVODRequest(playlistId: playlist.id), in: \.appDatabase)
        _favoriteSeries = Query(FavoriteSeriesRequest(playlistId: playlist.id), in: \.appDatabase)
        _vodProgressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "vod"), in: \.appDatabase)
        _seriesProgressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "series"), in: \.appDatabase)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Round 10 header: the shared search field + type pills,
            // one tidy block under the (large) navigation title.
            VStack(spacing: AppTheme.spacingCardGap) {
                CatalogSearchField(text: $searchText, placeholder: L("favorites.search_placeholder"))

                // Build 61 (B8, J1): custom favorite groups live in
                // the Library alongside Favorites + Watch Later.
                NavigationLink {
                    FavoriteGroupsView(playlist: playlist)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(AppTheme.fontCardTitle)
                        Text(L("groups.title"))
                            .font(AppTheme.fontCardTitle)
                            .lineLimit(1)
                            .layoutPriority(1)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius))
                    .contentShape(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous))
                }
                .buttonStyle(PressOpacityButtonStyle())
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.top, 4)
            .padding(.bottom, 12)

            // Build 96 (F10): the sibling-tab state pattern,
            // mirrored from LiveStreamsView — until now this page
            // rendered straight from its queries, so a catalog
            // load FAILURE (or the first load) read as "you have
            // no favorites". Loading and error now get their real
            // surfaces before the shelves can claim empty.
            favoritesCatalogState
        }
        .navigationTitle(isTabRoot ? L("dashboard.my_list") : L("favorites.title"))
        .navigationBarTitleDisplayMode(.large)
        // Build 92 (a17 F4): the ONE tab-bar rule — a pushed
        // screen hides the tab bar. M3UFavoritesView has always
        // done this; FavoritesView was the exception that kept
        // the bar floating over its content.
        .toolbar(isTabRoot ? .visible : .hidden, for: .tabBar)
        // Build 96 (Settings #9): bulk management — Remove All
        // favorites for this playlist (the per-item path below,
        // looped), behind a confirmation that states the total
        // count. Watch Later entries are NOT favorites and
        // are never touched by it.
        .toolbar {
            if !rawFavorites.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            showRemoveAllConfirm = true
                        } label: {
                            Label(L("favorites.remove_all"), systemImage: "star.slash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert(L("favorites.remove_all"), isPresented: $showRemoveAllConfirm) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("favorites.remove_all"), role: .destructive) {
                removeAllFavorites()
            }
        } message: {
            Text(L("favorites.remove_all.message_format", rawFavorites.count))
        }
        .cinematicBackground()
        .task { await loadRawFavorites() }
        // Build 95 (ERRORS): reload on the favorite ID SETS, not
        // their counts — a swap (one favorite removed, another
        // added) keeps the count identical, and the count-only
        // trigger left `rawFavorites` (the unavailable-favorites
        // derivation below) stale until the next cold load.
        .onChange(of: favoriteLive.map(\.stream.streamId)) { _, _ in Task { await loadRawFavorites() } }
        .onChange(of: favoriteVODs.map(\.stream.streamId)) { _, _ in Task { await loadRawFavorites() } }
        .onChange(of: favoriteSeries.map(\.series.seriesId)) { _, _ in Task { await loadRawFavorites() } }
    }

    // Build 96 fix round 1: extracted from `body` — the combined
    // loading/error/shelves expression exceeded the type
    // checker's budget inline (Codemagic #104). Behavior is
    // identical: the same three states in the same order.
    private var isCatalogPreparing: Bool {
        contentStore.isLoading || playlist.id != contentStore.activePlaylistId
            || (!contentStore.streamsLoaded && contentStore.loadError == nil)
    }

    @ViewBuilder
    private var favoritesCatalogState: some View {
        if isCatalogPreparing {
            VStack(spacing: 16) {
                BrandedLoader()
                Text(contentStore.loadingMessage ?? L("live.empty.preparing"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError = contentStore.loadError {
            CatalogLoadErrorView(message: loadError) {
                Task { await contentStore.loadPlaylist(playlist) }
            }
        } else {
            shelvesScroll

            // Build 61 (B8, R6): favorites whose catalog entry has
            // vanished stay listed here, marked unavailable — user
            // data is never silently deleted.
            if !unavailableFavorites.isEmpty {
                unavailableSection
            }
        }
    }

    // MARK: - Build 61 (B8, R6): unavailable favorites

    @State private var rawFavorites: [DBFavorite] = []
    /// Build 96 (Settings #9): the Remove All confirmation.
    @State private var showRemoveAllConfirm = false
    @ObservedObject private var snapshotStore = FavoriteSnapshotStore.shared

    /// Build 96 (Settings #9): Remove All — every DBFavorite row
    /// for this playlist through the exact per-item removal the
    /// unavailable section uses (row delete + snapshot cleanup).
    private func removeAllFavorites() {
        let all = rawFavorites
        for favorite in all {
            removeFavorite(streamId: favorite.streamId, type: favorite.type)
            FavoriteSnapshotStore.shared.remove(playlistId: playlist.id, type: favorite.type, streamId: favorite.streamId)
        }
        rawFavorites = []
    }

    private func loadRawFavorites() async {
        let pid = playlist.id
        let rows = try? await AppDatabase.shared.read { db in
            try DBFavorite.filter(Column("playlistId") == pid).fetchAll(db)
        }
        rawFavorites = rows ?? []
    }

    private var unavailableFavorites: [DBFavorite] {
        // Build 65: with shelves, unavailable favorites from ALL
        // types list together (was: only the selected type's).
        let liveIds = Set(favoriteLive.map(\.stream.streamId))
        let vodIds = Set(favoriteVODs.map(\.stream.streamId))
        let seriesIds = Set(favoriteSeries.map(\.series.seriesId))
        return rawFavorites.filter { favorite in
            switch favorite.type {
            case "live": return !liveIds.contains(favorite.streamId)
            case "vod": return !vodIds.contains(favorite.streamId)
            case "series": return !seriesIds.contains(favorite.streamId)
            default: return false
            }
        }
    }

    private var unavailableSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Build 95 (TYPO): the unavailable header uses this
            // page's ONE shelf-header style (accent bar +
            // fontSectionTitle), like every shelf above it.
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(AppTheme.accent)
                    .frame(width: 3, height: 18)
                Text(L("groups.unavailable"))
                    .font(AppTheme.fontSectionTitle)
            }
            // Build 95 (ERRORS): the row id must be type-scoped —
            // the same numeric streamId routinely exists as a live
            // channel AND a movie/series, and keying the rows by
            // streamId alone collided those rows (one rendering
            // over / replacing the other).
            ForEach(unavailableFavorites, id: \.unavailableRowId) { favorite in
                let snap = snapshotStore.snapshot(playlistId: playlist.id, type: favorite.type, streamId: favorite.streamId)
                HStack(spacing: 12) {
                    CachedImage(
                        url: snap?.imageURL.flatMap { ArtworkURL.url(from: $0) },
                        width: 44, height: 44,
                        cornerRadius: AppTheme.smallCornerRadius,
                        iconName: "exclamationmark.triangle"
                    )
                    Text(snap?.title ?? L("groups.unavailable"))
                        .font(AppTheme.fontCardTitle)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button(role: .destructive) {
                        removeFavorite(streamId: favorite.streamId, type: favorite.type)
                        FavoriteSnapshotStore.shared.remove(playlistId: playlist.id, type: favorite.type, streamId: favorite.streamId)
                        rawFavorites.removeAll { $0.streamId == favorite.streamId && $0.type == favorite.type }
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
            }
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .padding(.vertical, 12)
    }

    // MARK: - Search filtering (because the favorites lists are small, filtering per render is enough)

    private var trimmedQuery: String { searchText.trimmingCharacters(in: .whitespaces) }

    private var displayedLive: [LiveStreamWithCategory] {
        guard !trimmedQuery.isEmpty else { return favoriteLive }
        return favoriteLive.filter { CatalogTextSearch.matches(search: trimmedQuery, text: $0.stream.name) }
    }

    private var displayedVODs: [VODWithCategory] {
        guard !trimmedQuery.isEmpty else { return favoriteVODs }
        return favoriteVODs.filter { CatalogTextSearch.matches(search: trimmedQuery, text: $0.stream.name) }
    }

    private var displayedSeries: [SeriesWithCategory] {
        guard !trimmedQuery.isEmpty else { return favoriteSeries }
        return favoriteSeries.filter { CatalogTextSearch.matches(search: trimmedQuery, text: $0.series.name) }
    }

    // MARK: - Build 93 (C7#1): Watch Later data

    /// Watch Later movies for this page: the store's ids
    /// resolved against the loaded catalog in watchlist
    /// order — WatchlistView's exact resolution — then this
    /// page's search filter. (Entries whose catalog record
    /// vanished stay managed in WatchlistView itself, which
    /// renders them from their snapshots.)
    private var displayedWatchlistMovies: [DBVODStream] {
        let ids = watchlistStore.movieIds(playlistId: playlist.id)
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        var found: [Int: DBVODStream] = [:]
        for item in contentStore.vodStreams where wanted.contains(item.stream.streamId) {
            found[item.stream.streamId] = item.stream
        }
        let resolved = ids.compactMap { found[$0] }
        // Build 95 (W8): one appearance per item on this screen —
        // a movie that is BOTH a favorite and Watch Later renders
        // once, in the Favorite Movies shelf; the Watch Later
        // shelf below carries only what the favorite shelves do
        // not already show. (It stays listed in WatchlistView
        // itself either way — nothing is removed, only deduped
        // on this surface.)
        let favoriteIds = Set(favoriteVODs.map(\.stream.streamId))
        let deduped = resolved.filter { !favoriteIds.contains($0.streamId) }
        guard !trimmedQuery.isEmpty else { return deduped }
        return deduped.filter { CatalogTextSearch.matches(search: trimmedQuery, text: $0.name) }
    }

    /// Watch Later series — the same resolution over the
    /// series catalog (WatchlistSeriesView's pattern).
    private var displayedWatchlistSeries: [DBSeries] {
        let ids = watchlistStore.seriesIds(playlistId: playlist.id)
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        var found: [Int: DBSeries] = [:]
        for item in contentStore.seriesItems where wanted.contains(item.series.seriesId) {
            found[item.series.seriesId] = item.series
        }
        let resolved = ids.compactMap { found[$0] }
        // Build 95 (W8): same one-appearance rule as the movies
        // above — a series that is also a favorite renders once,
        // in the Favorite Series shelf.
        let favoriteIds = Set(favoriteSeries.map(\.series.seriesId))
        let deduped = resolved.filter { !favoriteIds.contains($0.seriesId) }
        guard !trimmedQuery.isEmpty else { return deduped }
        return deduped.filter { CatalogTextSearch.matches(search: trimmedQuery, text: $0.name) }
    }

    /// Anything at all on the saved surface — favorites or
    /// Watch Later.
    private var hasAnySaved: Bool {
        hasAnyDisplayed
            || !displayedWatchlistMovies.isEmpty
            || !displayedWatchlistSeries.isEmpty
    }

    /// C1 (Round 15): unfavorite directly from this grid — same
    /// DBFavorite rows the detail screens toggle.
    private func removeFavorite(streamId: Int, type: String) {
        let pid = playlist.id
        Task {
            try? await AppDatabase.shared.write { db in
                try DBFavorite
                    .filter(Column("streamId") == streamId && Column("playlistId") == pid && Column("type") == type)
                    .deleteAll(db)
            }
        }
    }

    private func presentFavoriteLive(stream: DBLiveStream, history: DBWatchHistory?) {
        // Like all other live entry points, LivePlayerShell: so prev/next channel and the side panel work
        // between favorites (a bare PlayerView was losing these).
        let queue = displayedLive.map(\.stream)
        let sections = [LiveChannelCategorySection(
            id: "favorites",
            title: L("favorites.title"),
            streams: queue
        )]
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: queue,
                sections: sections,
                initialStream: stream,
                initialHistory: history,
                subtitle: nil
            )
        }
    }

    // MARK: - Build 65: Shelves by Type

    /// Build 95 (W8): the ONE shelf order — Live · Movies ·
    /// Series, matching the tab order and every other favorites
    /// surface (M3U favorites, custom groups).
    private var shelfOrder: [String] {
        ["live", "vod", "series"]
    }

    private var hasAnyDisplayed: Bool {
        !displayedLive.isEmpty || !displayedVODs.isEmpty || !displayedSeries.isEmpty
    }

    @ViewBuilder
    private var shelvesScroll: some View {
        if !hasAnySaved {
            emptyState(
                icon: "star.slash",
                message: trimmedQuery.isEmpty ? L("favorites.empty.all") : L("list.no_result")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.spacingShelfGap) {
                    ForEach(shelfOrder, id: \.self) { type in
                        switch type {
                        case "live":
                            if !displayedLive.isEmpty { liveShelf }
                        case "vod":
                            if !displayedVODs.isEmpty { vodShelf }
                        default:
                            if !displayedSeries.isEmpty { seriesShelf }
                        }
                    }
                    // Build 93 (C7#1): the rest of the saved
                    // surface — Watch Later (its own shelves,
                    // verbatim) — in the same scroll, below the
                    // favorite shelves. Each renders only when
                    // it has something to show.
                    if !displayedWatchlistMovies.isEmpty {
                        WatchlistShelf(playlist: playlist, items: displayedWatchlistMovies)
                    }
                    if !displayedWatchlistSeries.isEmpty {
                        watchlistSeriesShelf
                    }
                }
                .padding(.vertical, 6)
                .padding(.bottom, 18)
            }
        }
    }

    private func shelfHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(AppTheme.accent)
                .frame(width: 3, height: 18)
            Text(title)
                .font(AppTheme.fontSectionTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .layoutPriority(1)
            // Build 95 (TYPO): counts render through the ONE
            // count format (locale-grouped, never truncated).
            Text(DetailFormatting.countText(count))
                .font(AppTheme.fontBadge)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }

    /// Favorite Channels shelf. Build 95 (W8): the Live tab's
    /// own wide `LiveChannelTile` in a horizontal rail — the
    /// same card the Live shelves/grids use — replacing the
    /// build-80 logo rows, so each content type renders with
    /// its tab's card everywhere on the favorites surfaces
    /// (live tile here, poster cards on the shelves below).
    /// Play still goes through `presentFavoriteLive`, so the
    /// favorites play queue is unchanged.
    private var liveShelf: some View {
        VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            shelfHeader(L("favorites.shelf.channels"), count: displayedLive.count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(displayedLive) { item in
                        LiveChannelTile(
                            playlistId: playlist.id,
                            stream: item.stream,
                            imageLoadProfile: .shelf,
                            // Build 98 (A4): the favourites page —
                            // the badge is on by construction.
                            isFavorite: true
                        ) { stream, history in
                            presentFavoriteLive(stream: stream, history: history)
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                removeFavorite(streamId: item.stream.streamId, type: "live")
                            } label: {
                                Label(L("favorites.remove"), systemImage: "star.slash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
        }
        .sectionAppear()
    }

    /// Favorite Movies shelf: a poster rail (same cards, menus
    /// and detail navigation the grid used).
    private var vodShelf: some View {
        VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            shelfHeader(L("favorites.shelf.movies"), count: displayedVODs.count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(displayedVODs) { item in
                        NavigationLink(destination: MovieDetailView(playlist: playlist, movie: item.stream, queue: displayedVODs.map(\.stream))) {
                            VODStreamCard(
                                playlistId: playlist.id,
                                stream: item.stream,
                                categoryName: item.categoryName,
                                posterWidth: posterMetrics.shelfPosterWidth,
                                posterHeight: posterMetrics.shelfPosterHeight,
                                imageLoadProfile: ImageLoadProfile.shelf,
                                watchProgress: vodProgressMap[String(item.stream.streamId)]
                            )
                        }
                        .contextMenu {
                            // Build 61 (B8, C2/J1): Watch Later +
                            // groups ride the same menu.
                            VODCardMenuItems(playlist: playlist, movie: item.stream)
                            Button(role: .destructive) {
                                removeFavorite(streamId: item.stream.streamId, type: "vod")
                            } label: {
                                Label(L("favorites.remove"), systemImage: "star.slash")
                            }
                        }
                        // Build 92 (X3 F4): Watch Later as a VoiceOver action.
                        .vodCardAccessibilityActions(playlist: playlist, movie: item.stream)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
        }
        .sectionAppear()
    }

    /// Favorite Series shelf: a poster rail, same treatment.
    private var seriesShelf: some View {
        VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            shelfHeader(L("favorites.shelf.series"), count: displayedSeries.count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(displayedSeries) { item in
                        NavigationLink(destination: SeriesDetailView(playlist: playlist, series: item.series)) {
                            SeriesCard(
                                playlistId: playlist.id,
                                stream: item.series,
                                categoryName: item.categoryName,
                                posterWidth: posterMetrics.shelfPosterWidth,
                                posterHeight: posterMetrics.shelfPosterHeight,
                                imageLoadProfile: ImageLoadProfile.shelf,
                                watchProgress: seriesProgressMap[String(item.series.seriesId)]
                            )
                        }
                        .contextMenu {
                            // Build 61 (B8, C2/J1): Watch Later +
                            // groups ride the same menu.
                            SeriesCardMenuItems(playlist: playlist, series: item.series)
                            Button(role: .destructive) {
                                removeFavorite(streamId: item.series.seriesId, type: "series")
                            } label: {
                                Label(L("favorites.remove"), systemImage: "star.slash")
                            }
                        }
                        // Build 92 (X3 F4): Watch Later as a VoiceOver action.
                        .seriesCardAccessibilityActions(playlist: playlist, series: item.series)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
        }
        .sectionAppear()
    }

    // MARK: - Build 93 (C7#1): Watch Later series shelf

    /// Watch Later series — the Series tab's own watchlist
    /// shelf verbatim: the shared CatalogShelfRow with the
    /// shared poster card and the series progress map, its
    /// See-all opening the existing WatchlistSeriesView.
    private var watchlistSeriesShelf: some View {
        CatalogShelfRow(
            title: L("watchlist.title"),
            items: displayedWatchlistSeries,
            rowHeight: posterMetrics.shelfPosterHeight + 46
        ) {
            WatchlistSeriesView(playlist: playlist)
        } cell: { series in
            NavigationLink {
                SeriesDetailView(playlist: playlist, series: series)
            } label: {
                seriesPosterCard(
                    series,
                    posterWidth: posterMetrics.shelfPosterWidth,
                    posterHeight: posterMetrics.shelfPosterHeight,
                    imageLoadProfile: .shelf,
                    isNew: false,
                    watchProgress: seriesProgressMap[String(series.seriesId)]
                )
            }
            .buttonStyle(.plain)
        }
    }

    /// Round 10: the designed empty state, shown both with no
    /// favorites at all and when the search matches none.
    /// Build 95 (HEADERS, empty-states cross-note): this helper
    /// now DELEGATES to the shared EmptyStateView (DesignSystemB7)
    /// so the page inherits the upgraded medallion treatment
    /// instead of its own hand-rolled glyph circle + gray text.
    /// The helper's signature is unchanged, so its one call site
    /// (`shelvesScroll`) works as before — same icon, same
    /// message, no action; presentation only.
    private func emptyState(icon: String, message: String) -> some View {
        EmptyStateView(iconName: icon, message: message)
    }
}

/// Build 95 (ERRORS): type-scoped identity for a raw favorite row —
/// (streamId, type) is the favorite table's real key; streamId alone
/// is not unique across live/vod/series.
private extension DBFavorite {
    var unavailableRowId: String { "\(type):\(streamId)" }
}
