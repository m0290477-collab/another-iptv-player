import SwiftUI
import GRDB
import GRDBQuery

/// Ondo Home (build 102): header with playlist name / search / avatar / gear,
/// one large rounded hero card, an "in Progress" row, a poster Trending rail
/// and Live Now — same data and navigation as the build-101 Home.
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
            VStack(alignment: .leading, spacing: 28) {
                header
                hero

                OndoInProgressRow(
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
            }
            .padding(.top, 12)
        }
        .scrollIndicators(.hidden)
        .ondoBackground()
        .ondoTabClearance()
        .navigationDestination(item: $pendingMovieDetail) { movie in
            MovieDetailView(playlist: playlist, movie: movie)
        }
        .navigationDestination(item: $pendingSeriesDetail) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        .task(id: contentStore.streamsLoaded) { buildFeatured() }
        .onAppear { buildFeatured() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            OndoWordmark()

            Button(action: onSwitchAccount) {
                HStack(spacing: 4) {
                    Text(playlist.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Ondo.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Ondo.textSecondary)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            OndoHeaderIconButton(icon: "magnifyingglass") {
                NotificationCenter.default.post(name: .superXOpenSearch, object: nil)
            }

            Button(action: onSwitchAccount) {
                OndoAvatar(name: playlist.name)
            }
            .buttonStyle(.plain)

            OndoHeaderIconButton(icon: "gearshape.fill", action: onOpenSettings)
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Hero

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            TabView(selection: $heroIndex) {
                ForEach(Array(featured.enumerated()), id: \.element.id) { index, item in
                    CachedImage(
                        url: item.imageURL,
                        width: UIScreen.main.bounds.width - 40,
                        height: 460,
                        cornerRadius: Ondo.heroRadius,
                        contentMode: .fill,
                        iconName: item.isSeries ? "play.tv" : "film",
                        loadProfile: .high
                    )
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: 460)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.42),
                    .init(color: Color.black.opacity(0.55), location: 0.72),
                    .init(color: Color.black.opacity(0.88), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 460)
            .clipShape(RoundedRectangle(cornerRadius: Ondo.heroRadius))
            .allowsHitTesting(false)

            if let item = featured[safe: heroIndex] {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.title)
                        .font(.system(size: 32, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.6), radius: 10, y: 3)
                    if !item.metaLine.isEmpty {
                        Text(item.metaLine)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        Button {
                            playFeatured(item)
                        } label: {
                            OndoHeroPlayLabel(title: L("movie.play"))
                        }
                        .buttonStyle(.plain)

                        Button {
                            toggleFavorite(item)
                        } label: {
                            OndoHeroSecondaryLabel(
                                title: L("noir.my_list"),
                                icon: favoriteKeys.contains(item.favoriteKey) ? "checkmark" : "plus"
                            )
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        HStack(spacing: 5) {
                            ForEach(featured.indices, id: \.self) { i in
                                if i == heroIndex {
                                    Capsule()
                                        .fill(Ondo.accentGradient)
                                        .frame(width: 16, height: 6)
                                } else {
                                    Capsule()
                                        .fill(Color.white.opacity(0.35))
                                        .frame(width: 6, height: 6)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
            }
        }
        .frame(height: 460)
        .clipShape(RoundedRectangle(cornerRadius: Ondo.heroRadius))
        .padding(.horizontal, 20)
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
                OndoSectionHeader(title: L("noir.trending"), count: movies.count)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(movies) { movie in
                            NavigationLink {
                                MovieDetailView(playlist: playlist, movie: movie)
                            } label: {
                                OndoPosterCell(
                                    imageURL: movie.streamIcon.flatMap { URL(string: $0) },
                                    title: movie.name,
                                    subtitle: trendingSubtitle(for: movie),
                                    yearBadge: DetailFormatting.year(from: movie.releaseDate),
                                    iconName: "film"
                                )
                                .frame(width: 108)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private func trendingSubtitle(for movie: DBVODStream) -> String? {
        let parts = [DetailFormatting.year(from: movie.releaseDate),
                     movie.rating.map { "★ \($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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
                OndoSectionHeader(title: L("noir.live_now"), count: streams.count)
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
                            .overlay(alignment: .topLeading) {
                                OndoLiveBadge()
                                    .padding(6)
                                    .allowsHitTesting(false)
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

// MARK: - In Progress row (Ondo style, same history data as ContinueWatchingRow)

private struct OndoInProgressRow<Destination: View>: View {
    let playlist: Playlist
    @Query<RecentWatchHistoryRequest> private var historyItems: [DBWatchHistory]
    @ViewBuilder let destination: () -> Destination
    var onPlay: (DBWatchHistory) -> Void

    init(
        playlist: Playlist,
        @ViewBuilder destination: @escaping () -> Destination,
        onPlay: @escaping (DBWatchHistory) -> Void
    ) {
        self.playlist = playlist
        self.destination = destination
        self.onPlay = onPlay
        _historyItems = Query(
            RecentWatchHistoryRequest(playlistId: playlist.id, limit: 10, type: nil),
            in: \.appDatabase
        )
    }

    var body: some View {
        if !historyItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                NavigationLink {
                    destination()
                } label: {
                    HStack(alignment: .center, spacing: 9) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Ondo.accentGradient)
                            .frame(width: 4, height: 21)
                        Text(L("continue_watching.title"))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundStyle(Ondo.textPrimary)
                            .lineLimit(1)
                        Text("\(historyItems.count)")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Ondo.gold)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Ondo.surfaceRaised, in: Capsule())
                        Spacer()
                        HStack(spacing: 3) {
                            Text(L("noir.see_all"))
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Ondo.gold)
                    }
                    .padding(.horizontal, 20)
                }
                .buttonStyle(.plain)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(historyItems) { item in
                            OndoHistoryCard(item: item)
                                .onTapGesture {
                                    onPlay(item)
                                }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }
}

private struct OndoHistoryCard: View {
    let item: DBWatchHistory

    private var remainingText: String? {
        guard item.type != "live", item.durationMs > item.lastTimeMs, item.durationMs > 0 else { return nil }
        let remainingMin = max(1, Int(((Double(item.durationMs - item.lastTimeMs) / 1000) / 60).rounded()))
        return L("detail.remaining_format", "\(remainingMin) MIN")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottom) {
                CachedImage(
                    url: item.imageURL.flatMap { URL(string: $0) },
                    width: 260,
                    height: 146,
                    cornerRadius: Ondo.cardRadius,
                    contentMode: .fill,
                    iconName: item.type == "live" ? "tv" : "film"
                )

                if item.type != "live" && item.durationMs > 0 {
                    VStack(alignment: .leading, spacing: 7) {
                        if let remainingText {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text(remainingText)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.7), radius: 6, y: 2)
                        }
                        OndoProgressBar(fraction: Double(item.lastTimeMs) / Double(item.durationMs))
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .frame(width: 260, height: 146)

            Text(item.title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Ondo.textPrimary)
                .lineLimit(1)
                .padding(.top, 8)
            if let subtitle = item.secondaryTitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Ondo.textSecondary)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
        }
        .frame(width: 260, alignment: .leading)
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
