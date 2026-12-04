import SwiftUI
import GRDB

/// Noir Home (build 101): full-bleed shuffled hero, Continue Watching,
/// Trending with ghost numerals and Live Now — the v2 mockup 02 layout.
struct HomeView: View {
    let playlist: Playlist
    let onSwitchAccount: () -> Void
    let onOpenSettings: () -> Void

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Environment(\.posterMetrics) private var posterMetrics

    @State private var featured: [HomeFeatured] = []
    @State private var heroIndex = 0
    @State private var favoriteKeys: Set<String> = []
    @State private var pendingMovieDetail: DBVODStream?
    @State private var pendingSeriesDetail: DBSeries?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                hero

                ContinueWatchingRow(
                    playlist: playlist,
                    destination: {
                        WatchHistoryListView(playlist: playlist, typeFilter: nil) { item in
                            presentHistoryItem(item)
                        }
                    },
                    onPlay: { item in
                        presentHistoryItem(item)
                    }
                )

                trendingSection
                liveNowSection

                Color.clear.frame(height: Noir.dockClearance)
            }
        }
        .ignoresSafeArea(edges: .top)
        .scrollIndicators(.hidden)
        .noirBackground()
        .navigationDestination(item: $pendingMovieDetail) { movie in
            MovieDetailView(playlist: playlist, movie: movie)
        }
        .navigationDestination(item: $pendingSeriesDetail) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        .task(id: contentStore.streamsLoaded) { buildFeatured() }
        .onAppear { buildFeatured() }
    }

    // MARK: - Hero

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            TabView(selection: $heroIndex) {
                ForEach(Array(featured.enumerated()), id: \.element.id) { index, item in
                    CachedImage(
                        url: item.imageURL,
                        width: UIScreen.main.bounds.width,
                        height: 486,
                        cornerRadius: 0,
                        contentMode: .fill,
                        iconName: item.isSeries ? "play.tv" : "film",
                        loadProfile: .high
                    )
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 486)

            LinearGradient(
                stops: [
                    .init(color: Noir.bg.opacity(0.34), location: 0),
                    .init(color: .clear, location: 0.30),
                    .init(color: .clear, location: 0.46),
                    .init(color: Noir.bg.opacity(0.88), location: 0.82),
                    .init(color: Noir.bg, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 486)
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    NoirWordmark()
                    Spacer()
                    HStack(spacing: 8) {
                        NoirAccountPill(name: playlist.name, action: onSwitchAccount)
                        NoirGlassIconButton(icon: "gearshape.fill", action: onOpenSettings)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 58)

                Spacer()

                if let item = featured[safe: heroIndex] {
                    VStack(alignment: .leading, spacing: 10) {
                        NoirMicroLabel(text: L("noir.featured"), accent: true)
                        Text(item.title)
                            .font(.system(size: 42, weight: .black))
                            .tracking(-0.8)
                            .textCase(.uppercase)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.6), radius: 10, y: 3)
                        if !item.metaLine.isEmpty {
                            Text(item.metaLine)
                                .font(.system(size: 10.5, weight: .bold))
                                .tracking(1.8)
                                .textCase(.uppercase)
                                .foregroundStyle(Color.white.opacity(0.75))
                                .lineLimit(1)
                        }
                        HStack(spacing: 10) {
                            Button {
                                playFeatured(item)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 13, weight: .bold))
                                    Text(L("movie.play"))
                                        .font(.system(size: 14.5, weight: .heavy))
                                }
                                .foregroundStyle(.black)
                                .padding(.horizontal, 22)
                                .frame(height: 44)
                                .background(Color.white, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                toggleFavorite(item)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: favoriteKeys.contains(item.favoriteKey) ? "checkmark" : "plus")
                                        .font(.system(size: 12, weight: .bold))
                                    Text(L("noir.my_list"))
                                        .font(.system(size: 13.5, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .background(.ultraThinMaterial, in: Capsule())
                                .background(Color.black.opacity(0.25), in: Capsule())
                                .overlay(Capsule().strokeBorder(Noir.glassBorder, lineWidth: 1))
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            HStack(spacing: 5) {
                                ForEach(featured.indices, id: \.self) { i in
                                    Capsule()
                                        .fill(i == heroIndex ? Color.white : Color.white.opacity(0.35))
                                        .frame(width: i == heroIndex ? 16 : 6, height: 6)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)
                }
            }
            .frame(height: 486)
        }
        .frame(height: 486)
    }

    private func buildFeatured() {
        guard playlist.id == contentStore.activePlaylistId else { return }
        let hiddenVod = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        let hiddenSeries = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        var pool: [HomeFeatured] = []
        for item in contentStore.vodStreams where !hiddenVod.contains(item.stream.categoryId ?? "") {
            if item.stream.backdropPath != nil || item.stream.streamIcon != nil {
                pool.append(.movie(item.stream))
            }
        }
        for item in contentStore.seriesItems where !hiddenSeries.contains(item.series.categoryId ?? "") {
            if item.series.backdropPath != nil || item.series.cover != nil {
                pool.append(.series(item.series))
            }
        }
        // Owner rule: featured picks shuffle on each entry.
        featured = Array(pool.shuffled().prefix(5))
        heroIndex = 0
        Task { await loadFavoriteKeys() }
    }

    private func playFeatured(_ item: HomeFeatured) {
        switch item {
        case .movie(let movie):
            playerOverlay.present(playlistId: playlist.id) {
                VODPlayerShell(
                    playlist: playlist,
                    queue: [movie],
                    initialMovie: movie,
                    initialResumeMs: nil
                )
            }
        case .series(let series):
            pendingSeriesDetail = series
        }
    }

    // MARK: - Favorites (hero My List)

    private func favoriteType(for item: HomeFeatured) -> String {
        item.isSeries ? "series" : "vod"
    }

    private func loadFavoriteKeys() async {
        let ids = featured.map { (type: favoriteType(for: $0), streamId: $0.streamId, key: $0.favoriteKey) }
        guard !ids.isEmpty else { return }
        let pid = playlist.id
        let found = try? await AppDatabase.shared.read { db -> Set<String> in
            var out = Set<String>()
            for entry in ids {
                let count = try DBFavorite
                    .filter(Column("streamId") == entry.streamId && Column("playlistId") == pid && Column("type") == entry.type)
                    .fetchCount(db)
                if count > 0 { out.insert(entry.key) }
            }
            return out
        }
        if let found { favoriteKeys = found }
    }

    private func toggleFavorite(_ item: HomeFeatured) {
        let key = item.favoriteKey
        let isFav = favoriteKeys.contains(key)
        if isFav { favoriteKeys.remove(key) } else { favoriteKeys.insert(key) }
        let type = favoriteType(for: item)
        let streamId = item.streamId
        let pid = playlist.id
        Task {
            try? await AppDatabase.shared.write { db in
                if isFav {
                    try DBFavorite
                        .filter(Column("streamId") == streamId && Column("playlistId") == pid && Column("type") == type)
                        .deleteAll(db)
                } else {
                    try DBFavorite(streamId: streamId, playlistId: pid, type: type).insert(db)
                }
            }
        }
    }

    // MARK: - Trending

    private var trendingMovies: [DBVODStream] {
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        let visible = contentStore.vodStreams
            .filter { !hidden.contains($0.stream.categoryId ?? "") }
            .map(\.stream)
        let rated = visible.filter { ($0.rating5Based ?? 0) > 0 }
        let source = rated.isEmpty ? visible : rated.sorted { ($0.rating5Based ?? 0) > ($1.rating5Based ?? 0) }
        return Array(source.prefix(10))
    }

    @ViewBuilder
    private var trendingSection: some View {
        let movies = trendingMovies
        if !movies.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                NoirSectionHeader(title: L("noir.trending"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(movies.enumerated()), id: \.element.id) { index, movie in
                            NavigationLink {
                                MovieDetailView(playlist: playlist, movie: movie)
                            } label: {
                                HStack(alignment: .bottom, spacing: -14) {
                                    NoirGhostNumber(value: index + 1, size: 56, highlighted: index == 0)
                                        .offset(y: 6)
                                    NoirPosterCell(
                                        imageURL: movie.streamIcon.flatMap { URL(string: $0) },
                                        title: movie.name,
                                        ratingText: movie.rating,
                                        iconName: "film",
                                        cornerRadius: 6
                                    )
                                    .frame(width: 92)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    // MARK: - Live Now

    private var visibleLiveStreams: [LiveStreamWithCategory] {
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
        return contentStore.liveStreams.filter { !hidden.contains($0.stream.categoryId ?? "") }
    }

    @ViewBuilder
    private var liveNowSection: some View {
        let streams = visibleLiveStreams
        if !streams.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                NoirSectionHeader(title: L("noir.live_now"))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(streams.prefix(14))) { item in
                            LiveStreamCard(
                                playlistId: playlist.id,
                                stream: item.stream,
                                width: posterMetrics.liveShelfLabelWidth,
                                iconSize: posterMetrics.liveShelfIcon,
                                imageLoadProfile: .shelf
                            ) { stream, history in
                                presentLive(stream: stream, history: history)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private var liveSections: [LiveChannelCategorySection] {
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
        return contentStore.liveCategories
            .filter { !hidden.contains($0.id) }
            .compactMap { cat in
                let streams = contentStore.liveStreamsByCategoryId[cat.id]?.map(\.stream) ?? []
                guard !streams.isEmpty else { return nil }
                return LiveChannelCategorySection(id: cat.id, title: cat.name, streams: streams)
            }
    }

    private func presentLive(stream: DBLiveStream, history: DBWatchHistory?) {
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: visibleLiveStreams.map(\.stream),
                sections: liveSections,
                initialStream: stream,
                initialHistory: history,
                subtitle: nil
            )
        }
    }

    // MARK: - History playback (mirrors LiveStreamsView's handler)

    private func presentHistoryItem(_ item: DBWatchHistory) {
        guard let url = historyURL(for: item) else { return }
        if item.type == "series" {
            playerOverlay.present(playlistId: playlist.id) {
                HistorySeriesPlayerShell(playlist: playlist, history: item, url: url)
            }
        } else if item.type == "live" {
            let stream = visibleLiveStreams.first(where: { $0.stream.streamId == Int(item.streamId) })?.stream
                ?? DBLiveStream(
                    streamId: Int(item.streamId) ?? 0,
                    name: item.title,
                    streamIcon: item.imageURL,
                    categoryId: nil,
                    sortIndex: 0,
                    playlistId: item.playlistId
                )
            presentLive(stream: stream, history: item)
        } else {
            playerOverlay.present(playlistId: playlist.id) {
                PlayerView(
                    url: url,
                    title: item.title,
                    subtitle: item.secondaryTitle,
                    artworkURL: item.imageURL.flatMap { URL(string: $0) },
                    isLiveStream: false,
                    playlistId: playlist.id,
                    streamId: item.streamId,
                    type: item.type,
                    seriesId: item.seriesId,
                    resumeTimeMs: item.lastTimeMs
                )
            }
        }
    }

    private func historyURL(for item: DBWatchHistory) -> URL? {
        let builder = PlaybackURLBuilder(playlist: playlist)
        switch item.type {
        case "live":
            return builder.liveURL(streamId: Int(item.streamId) ?? 0)
        case "vod":
            return builder.movieURL(streamId: Int(item.streamId) ?? 0, containerExtension: nil)
        case "series":
            return builder.seriesURL(streamId: item.streamId, containerExtension: nil)
        default:
            return nil
        }
    }
}

// MARK: - Featured item

enum HomeFeatured: Identifiable {
    case movie(DBVODStream)
    case series(DBSeries)

    var id: String {
        switch self {
        case .movie(let m): return "vod-\(m.id)"
        case .series(let s): return "series-\(s.id)"
        }
    }

    var isSeries: Bool {
        if case .series = self { return true }
        return false
    }

    var streamId: Int {
        switch self {
        case .movie(let m): return m.streamId
        case .series(let s): return s.seriesId
        }
    }

    var favoriteKey: String { id }

    var title: String {
        switch self {
        case .movie(let m): return m.name
        case .series(let s): return s.name
        }
    }

    var imageURL: URL? {
        switch self {
        case .movie(let m): return (m.backdropPath ?? m.streamIcon).flatMap { URL(string: $0) }
        case .series(let s): return (s.backdropPath ?? s.cover).flatMap { URL(string: $0) }
        }
    }

    var metaLine: String {
        switch self {
        case .movie(let m):
            return [DetailFormatting.year(from: m.releaseDate),
                    DetailFormatting.genreList(m.genre).first,
                    m.rating.map { "★ \($0)" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .series(let s):
            return [DetailFormatting.year(from: s.releaseDate),
                    DetailFormatting.genreList(s.genre).first,
                    s.rating.map { "★ \($0)" }]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
