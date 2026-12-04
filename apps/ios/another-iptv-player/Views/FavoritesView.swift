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
            // Noir tabs with counts (mockup 09) instead of a segmented picker.
            HStack(spacing: 22) {
                favTab(title: L("dashboard.movies"), count: favoriteVODs.count, tag: "vod")
                favTab(title: L("dashboard.series"), count: favoriteSeries.count, tag: "series")
                favTab(title: L("dashboard.live"), count: favoriteLive.count, tag: "live")
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 6)

            Rectangle().fill(Noir.hairline).frame(height: 1)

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
        .noirBackground()
        .navigationTitle(L("noir.my_list"))
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: L("favorites.search_placeholder"))
    }

    private func favTab(title: String, count: Int, tag: String) -> some View {
        Button {
            selectedType = tag
        } label: {
            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 13.5, weight: selectedType == tag ? .heavy : .semibold))
                    Text("\(count)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(selectedType == tag ? Noir.accentStart : Noir.microGray)
                }
                .foregroundStyle(selectedType == tag ? Noir.textPrimary : Noir.inactive)
                .lineLimit(1)
                Rectangle()
                    .fill(selectedType == tag ? Noir.accentGradient : LinearGradient(colors: [.clear], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2.5)
                    .clipShape(Capsule())
            }
        }
        .buttonStyle(.plain)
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
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(Noir.textPrimary)
                                        .lineLimit(1)
                                    Text(item.categoryName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Noir.microGray)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Noir.liveRed)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(Noir.hairline).frame(height: 1)
                    }
                    Color.clear.frame(height: Noir.dockClearance)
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
                LazyVGrid(columns: wallColumns, spacing: 2.5) {
                    ForEach(displayedVODs) { item in
                        NavigationLink(destination: MovieDetailView(playlist: playlist, movie: item.stream)) {
                            NoirPosterCell(
                                imageURL: item.stream.streamIcon.flatMap { URL(string: $0) },
                                title: item.stream.name,
                                ratingText: item.stream.rating,
                                progress: vodProgressMap[String(item.stream.streamId)],
                                showFavoriteBadge: true,
                                iconName: "film"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Color.clear.frame(height: Noir.dockClearance)
            }
        }
    }

    @ViewBuilder
    private var seriesGrid: some View {
        if displayedSeries.isEmpty {
            emptyState(icon: "play.tv", message: trimmedQuery.isEmpty ? L("favorites.empty.series") : L("list.no_result"))
        } else {
            ScrollView {
                LazyVGrid(columns: wallColumns, spacing: 2.5) {
                    ForEach(displayedSeries) { item in
                        NavigationLink(destination: SeriesDetailView(playlist: playlist, series: item.series)) {
                            NoirPosterCell(
                                imageURL: item.series.cover.flatMap { URL(string: $0) },
                                title: item.series.name,
                                ratingText: item.series.rating,
                                progress: seriesProgressMap[String(item.series.seriesId)],
                                showFavoriteBadge: true,
                                iconName: "play.tv"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                Color.clear.frame(height: Noir.dockClearance)
            }
        }
    }

    private var wallColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 2.5),
            GridItem(.flexible(), spacing: 2.5),
            GridItem(.flexible(), spacing: 2.5)
        ]
    }
    
    private func emptyState(icon: String, message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text(message)
                .font(.callout)
                .foregroundColor(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }
}
