import SwiftUI
import GRDBQuery

struct FavoritesView: View {
    let playlist: Playlist

    @State private var selectedType: String
    @State private var searchText = ""
    @Environment(\.posterMetrics) private var posterMetrics
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    
    @Query<FavoriteLiveRequest> private var favoriteLive: [LiveStreamWithCategory]
    @Query<FavoriteVODRequest> private var favoriteVODs: [VODWithCategory]
    @Query<FavoriteSeriesRequest> private var favoriteSeries: [SeriesWithCategory]
    @Query<WatchProgressMapRequest> private var vodProgressMap: [String: Double]
    @Query<WatchProgressMapRequest> private var seriesProgressMap: [String: Double]

    init(playlist: Playlist, initialType: String = "vod") {
        self.playlist = playlist
        self._selectedType = State(initialValue: initialType)
        _favoriteLive = Query(FavoriteLiveRequest(playlistId: playlist.id), in: \.appDatabase)
        _favoriteVODs = Query(FavoriteVODRequest(playlistId: playlist.id), in: \.appDatabase)
        _favoriteSeries = Query(FavoriteSeriesRequest(playlistId: playlist.id), in: \.appDatabase)
        _vodProgressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "vod"), in: \.appDatabase)
        _seriesProgressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "series"), in: \.appDatabase)
    }
    
    private var gridColumns: [GridItem] {
        if selectedType == "live" {
            return [GridItem(.adaptive(minimum: posterMetrics.liveGridIconSize), spacing: posterMetrics.gridSpacing)]
        }
        return [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }
    
    var body: some View {
        VStack(spacing: 0) {
            OndoPageTitle(title: L("noir.my_list"))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)

            // Ondo segmented pills with counts, bound to the existing type state.
            OndoSegmentedPills(
                items: [
                    (id: "vod", title: "\(L("dashboard.movies")) (\(favoriteVODs.count))"),
                    (id: "series", title: "\(L("dashboard.series")) (\(favoriteSeries.count))"),
                    (id: "live", title: "\(L("dashboard.live")) (\(favoriteLive.count))")
                ],
                selection: $selectedType
            )
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Group {
                if selectedType == "live" {
                    liveGrid
                } else if selectedType == "vod" {
                    vodGrid
                } else {
                    seriesGrid
                }
            }
        }
        .ondoBackground()
        .navigationTitle(L("noir.my_list"))
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: L("favorites.search_placeholder"))
    }

    // MARK: - Search filtering (favori listeleri küçük olduğundan render başına filtre yeterli)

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

    private func presentFavoriteLive(stream: DBLiveStream, history: DBWatchHistory?) {
        // Diğer tüm canlı giriş noktaları gibi LivePlayerShell: favoriler arası
        // önceki/sonraki kanal ve yan panel çalışsın (çıplak PlayerView bunları kaybediyordu).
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
    
    @ViewBuilder
    private var liveGrid: some View {
        if displayedLive.isEmpty {
            emptyState(icon: "tv", message: trimmedQuery.isEmpty ? L("favorites.empty.live") : L("list.no_result"))
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(displayedLive) { item in
                        Button {
                            presentFavoriteLive(stream: item.stream, history: nil)
                        } label: {
                            HStack(spacing: 13) {
                                CachedImage(
                                    url: item.stream.streamIcon.flatMap { URL(string: $0) },
                                    width: 46,
                                    height: 46,
                                    cornerRadius: 12,
                                    iconName: "tv",
                                    loadProfile: .grid
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.stream.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Ondo.textPrimary)
                                        .lineLimit(1)
                                    Text(item.categoryName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Ondo.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                OndoLiveBadge()
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Ondo.liveRed)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(Ondo.hairline).frame(height: 1)
                    }
                    Color.clear.frame(height: Ondo.tabClearance)
                }
            }
        }
    }

    @ViewBuilder
    private var vodGrid: some View {
        if displayedVODs.isEmpty {
            emptyState(icon: "film", message: trimmedQuery.isEmpty ? L("favorites.empty.movie") : L("list.no_result"))
        } else {
            ScrollView {
                LazyVGrid(columns: wallColumns, spacing: 16) {
                    ForEach(displayedVODs) { item in
                        NavigationLink(destination: MovieDetailView(playlist: playlist, movie: item.stream)) {
                            OndoPosterCell(
                                imageURL: item.stream.streamIcon.flatMap { URL(string: $0) },
                                title: item.stream.name,
                                subtitle: item.categoryName,
                                progress: vodProgressMap[String(item.stream.streamId)],
                                showFavoriteBadge: true,
                                iconName: "film"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                Color.clear.frame(height: Ondo.tabClearance)
            }
        }
    }

    @ViewBuilder
    private var seriesGrid: some View {
        if displayedSeries.isEmpty {
            emptyState(icon: "play.tv", message: trimmedQuery.isEmpty ? L("favorites.empty.series") : L("list.no_result"))
        } else {
            ScrollView {
                LazyVGrid(columns: wallColumns, spacing: 16) {
                    ForEach(displayedSeries) { item in
                        NavigationLink(destination: SeriesDetailView(playlist: playlist, series: item.series)) {
                            OndoPosterCell(
                                imageURL: item.series.cover.flatMap { URL(string: $0) },
                                title: item.series.name,
                                subtitle: item.categoryName,
                                progress: seriesProgressMap[String(item.series.seriesId)],
                                showFavoriteBadge: true,
                                iconName: "play.tv"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                Color.clear.frame(height: Ondo.tabClearance)
            }
        }
    }

    private var wallColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]
    }
    
    private func emptyState(icon: String, message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundColor(Ondo.textTertiary)
            Text(message)
                .font(.callout)
                .foregroundColor(Ondo.textSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }
}
