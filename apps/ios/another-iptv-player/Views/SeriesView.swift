import SwiftUI
import Foundation
import Combine
import GRDB
import GRDBQuery

struct SeriesView: View {
    let playlist: Playlist
    var onOpenSettings: () -> Void = {}
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var pendingSeriesDetail: DBSeries?

    private var pickerEntries: [CategoryPickerSheet.Entry] {
        contentStore.seriesCategories.map { cat in
            CategoryPickerSheet.Entry(
                id: cat.id,
                name: cat.name,
                count: contentStore.seriesItemsByCategoryId[cat.id]?.count ?? 0
            )
        }
    }

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var isSearchActive = false

    @State private var displayCategories: [DBCategory] = []
    @State private var displayItemsByCategory: [String: [SeriesWithCategory]] = [:]
    @State private var recentlyAddedSeries: [DBSeries] = []

    @State private var showingCategoryPicker = false
    @State private var pendingScrollTarget: String? = nil

    /// Ondo chip-rail selection: "all" or a category id.
    @State private var selectedCategoryId: String = "all"
    @AppStorage(SeriesSortOption.storageKey) private var sortOption: SeriesSortOption = .defaultOrder

    private var totalCount: Int {
        displayCategories.reduce(0) { $0 + (displayItemsByCategory[$1.id]?.count ?? 0) }
    }

    private var wallItems: [SeriesWithCategory] {
        if selectedCategoryId == "all" {
            return displayCategories.flatMap { displayItemsByCategory[$0.id] ?? [] }
        }
        return displayItemsByCategory[selectedCategoryId] ?? []
    }

    var body: some View {
        Group {
            if displayCategories.isEmpty {
                if contentStore.isLoading || playlist.id != contentStore.activePlaylistId {
                    VStack(spacing: 16) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text(contentStore.loadingMessage ?? L("series.empty.preparing"))
                            .font(.subheadline)
                            .foregroundStyle(Ondo.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError = contentStore.loadError, debouncedQuery.isEmpty {
                    CatalogLoadErrorView(message: loadError) {
                        Task { await contentStore.loadPlaylist(playlist) }
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "play.tv")
                            .font(.largeTitle)
                            .foregroundStyle(Ondo.textTertiary)
                        Text(debouncedQuery.isEmpty ? L("live.empty.no_category") : L("list.no_result"))
                            .foregroundStyle(Ondo.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top, spacing: 4) {
                            VStack(alignment: .leading, spacing: 3) {
                                OndoPageTitle(title: L("dashboard.series"))
                                Text(L("noir.titles_count_format", totalCount))
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(Ondo.textSecondary)
                            }
                            Spacer()
                            NavigationLink {
                                FavoritesView(playlist: playlist, initialType: "series")
                            } label: {
                                Image(systemName: "heart")
                                    .font(.system(size: 19, weight: .semibold))
                                    .foregroundStyle(Ondo.textPrimary)
                                    .frame(width: 42, height: 42)
                                    .background(Ondo.surfaceRaised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            OndoHeaderIconButton(icon: "gearshape", action: onOpenSettings)
                        }

                        Button {
                            NotificationCenter.default.post(name: .superXOpenSearch, object: nil)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Ondo.textTertiary)
                                Text(L("series.search_placeholder"))
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Ondo.textTertiary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 50)
                            .background(Ondo.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 16)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                    if debouncedQuery.isEmpty {
                        OndoChipRail(
                            items: [(id: "all", title: L("search.all"))] + displayCategories.map { (id: $0.id, title: $0.name) },
                            selection: $selectedCategoryId
                        )
                        .padding(.top, 14)

                        HStack {
                            Spacer()
                            Menu {
                                Picker(L("sort.title"), selection: $sortOption) {
                                    ForEach(SeriesSortOption.allCases) { option in
                                        Label(L(option.titleKey), systemImage: option.systemImage).tag(option)
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(L(sortOption.titleKey))
                                        .font(.system(size: 13, weight: .semibold))
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(Ondo.textPrimary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Ondo.surface, in: Capsule())
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .padding(.bottom, 10)
                    }

                    SeriesCategoryContent(
                        playlist: playlist,
                        items: wallItems,
                        wallStyle: true,
                        onContinuePlay: { item in presentSeriesHistoryItem(item) }
                    )
                        .equatable()
                }
            }
        }
        .ondoBackground()
        .ondoTabClearance()
        .searchable(text: $searchText, isPresented: $isSearchActive, prompt: L("series.search_placeholder"))
        .onChange(of: searchText) { _, new in
            debounceTask?.cancel()
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = new }
            }
        }
        .onChange(of: isSearchActive) { _, active in
            if !active { searchText = ""; debouncedQuery = "" }
        }
        .task(id: debouncedQuery) { await recomputeFilter() }
        .task(id: contentStore.streamsLoaded) { await recomputeFilter() }
        .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")) { await recomputeFilter() }
        .transaction { $0.animation = nil }
        .navigationDestination(item: $pendingSeriesDetail) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
    }

    private func presentSeriesHistoryItem(_ item: DBWatchHistory) {
        Task {
            let localURL = await DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(episode: playlist.id, episodeId: item.streamId)
            )
            await MainActor.run {
                presentSeriesHistoryItem(item, localOverrideURL: localURL)
            }
        }
    }

    private func presentSeriesHistoryItem(_ item: DBWatchHistory, localOverrideURL: URL?) {
        let url: URL? = localOverrideURL ?? buildURL(for: item)
        guard let url else { return }
        let navigateToDetail: (String, String) -> Void = { type, id in
            Task {
                if let sId = Int(id),
                   let series = try? await AppDatabase.shared.read({ db in
                    try DBSeries.filter(Column("seriesId") == sId && Column("playlistId") == playlist.id).fetchOne(db)
                }) {
                    await MainActor.run {
                        playerOverlay.dismiss()
                        pendingSeriesDetail = series
                    }
                }
            }
        }
        if item.type == "series" {
            playerOverlay.present(skipDownloadCheck: localOverrideURL != nil, playlistId: playlist.id) {
                HistorySeriesPlayerShell(playlist: playlist, history: item, url: url, onNavigateToDetail: navigateToDetail)
            }
        } else {
            playerOverlay.present(skipDownloadCheck: localOverrideURL != nil, playlistId: playlist.id) {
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
                    resumeTimeMs: item.lastTimeMs,
                    containerExtension: item.containerExtension,
                    onNavigateToDetail: navigateToDetail
                )
            }
        }
    }

    private func recomputeFilter() async {
        guard playlist.id == contentStore.activePlaylistId else {
            displayCategories = []; displayItemsByCategory = [:]; recentlyAddedSeries = []; return
        }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        let allCats = contentStore.seriesCategories.filter { !hidden.contains($0.id) }
        let allByCategory = contentStore.seriesItemsByCategoryId
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)

        if q.isEmpty {
            displayCategories = allCats
            displayItemsByCategory = allByCategory
            let visibleCatIds = Set(allCats.map(\.id))
            let allSeries = contentStore.seriesItems
            recentlyAddedSeries = await Task.detached(priority: .userInitiated) {
                allSeries
                    .lazy
                    .filter { visibleCatIds.contains($0.series.categoryId ?? "") }
                    .compactMap { item -> (DBSeries, Int)? in
                        guard let ts = item.series.lastModified.flatMap(Int.init) else { return nil }
                        return (item.series, ts)
                    }
                    .sorted { $0.1 > $1.1 }
                    .prefix(20)
                    .map(\.0)
            }.value
            return
        }
        recentlyAddedSeries = []

        let result = await Task.detached(priority: .userInitiated) {
            var cats: [DBCategory] = []
            var byCategory: [String: [SeriesWithCategory]] = [:]
            for cat in allCats {
                let catMatch = CatalogTextSearch.matches(search: q, text: cat.name)
                let items = allByCategory[cat.id] ?? []
                let filtered = catMatch ? items : items.filter { CatalogTextSearch.matches(search: q, text: $0.series.name) }
                if catMatch || !filtered.isEmpty {
                    cats.append(cat)
                    byCategory[cat.id] = filtered
                }
            }
            return (cats, byCategory)
        }.value

        guard !Task.isCancelled else { return }
        displayCategories = result.0
        displayItemsByCategory = result.1
    }

    private func buildURL(for item: DBWatchHistory) -> URL? {
        let builder = PlaybackURLBuilder(playlist: playlist)
        // Series tab olduğu için series varsayımı
        return builder.seriesURL(streamId: item.streamId, containerExtension: item.containerExtension)
    }
}

// MARK: - Recently Added shelf

struct RecentlyAddedSeriesShelf: View, Equatable {
    let playlist: Playlist
    let items: [DBSeries]

    static func == (lhs: RecentlyAddedSeriesShelf, rhs: RecentlyAddedSeriesShelf) -> Bool {
        lhs.playlist.id == rhs.playlist.id && lhs.items == rhs.items
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                RecentlyAddedSeriesDetailView(playlist: playlist, items: items)
            } label: {
                HStack(alignment: .center, spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Ondo.accentGradient)
                        .frame(width: 4, height: 21)
                    Text(L("recently_added.title"))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(Ondo.textPrimary)
                        .lineLimit(1)
                    Text("\(items.count)")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(Ondo.gold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Ondo.surfaceRaised, in: Capsule())
                    Spacer()
                    Text(L("noir.see_all"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ondo.gold)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { series in
                        NavigationLink {
                            SeriesDetailView(playlist: playlist, series: series)
                        } label: {
                            SeriesCard(
                                playlistId: playlist.id,
                                stream: series,
                                posterWidth: posterMetrics.shelfPosterWidth,
                                posterHeight: posterMetrics.shelfPosterHeight,
                                imageLoadProfile: .shelf
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
            .frame(height: posterMetrics.shelfRowTotalHeight)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Recently Added Detail View
struct RecentlyAddedSeriesDetailView: View {
    let playlist: Playlist
    let items: [DBSeries]

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?

    private var wrapped: [SeriesWithCategory] {
        items.map { SeriesWithCategory(series: $0, categoryName: "") }
    }

    private var displayItems: [SeriesWithCategory] {
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return wrapped }
        return wrapped.filter { CatalogTextSearch.matches(search: q, text: $0.series.name) }
    }

    var body: some View {
        SeriesCategoryContent(playlist: playlist, items: displayItems)
            .equatable()
            .navigationTitle(L("recently_added.title"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("series.search_placeholder"))
            .onChange(of: searchText) { _, new in
                debounceTask?.cancel()
                debounceTask = Task {
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { debouncedQuery = new }
                }
            }
            .onDisappear { debounceTask?.cancel(); debounceTask = nil }
    }
}

// MARK: - Category shelf
private enum SeriesCategoryShelf {
    static let prefetchHeadCount = 32
}

struct SeriesCategoryShelfRow: View, Equatable {
    let playlist: Playlist
    let category: DBCategory
    let items: [SeriesWithCategory]
    var isStreamsLoading: Bool = false

    static func == (lhs: SeriesCategoryShelfRow, rhs: SeriesCategoryShelfRow) -> Bool {
        lhs.playlist.id == rhs.playlist.id &&
        lhs.category == rhs.category &&
        lhs.items == rhs.items &&
        lhs.isStreamsLoading == rhs.isStreamsLoading
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                SeriesCategoryDetailView(playlist: playlist, category: category)
            } label: {
                HStack(alignment: .center, spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Ondo.accentGradient)
                        .frame(width: 4, height: 21)
                    Text(category.name)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(Ondo.textPrimary)
                        .lineLimit(1)
                    Text("\(items.count)")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(Ondo.gold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Ondo.surfaceRaised, in: Capsule())
                    Spacer()
                    Text(L("noir.see_all"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ondo.gold)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            if items.isEmpty {
                if isStreamsLoading {
                    Color.clear.frame(height: posterMetrics.shelfRowTotalHeight)
                } else {
                    Text(L("series.empty.no_in_category"))
                        .font(.caption)
                        .foregroundStyle(Ondo.textSecondary)
                        .padding(.horizontal, 20)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            NavigationLink {
                                SeriesDetailView(playlist: playlist, series: item.series)
                            } label: {
                                SeriesCard(
                                    playlistId: playlist.id,
                                    stream: item.series,
                                    posterWidth: posterMetrics.shelfPosterWidth,
                                    posterHeight: posterMetrics.shelfPosterHeight,
                                    imageLoadProfile: .shelf
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .frame(height: posterMetrics.shelfRowTotalHeight)
                .onAppear {
                    prefetchCovers(from: items)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func prefetchCovers(from list: [SeriesWithCategory]) {
        let urls = list.prefix(SeriesCategoryShelf.prefetchHeadCount)
            .compactMap { $0.series.cover }
            .compactMap { URL(string: $0) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }
}

struct SeriesCard: View {
    let playlistId: UUID
    let stream: DBSeries
    var categoryName: String? = nil
    var posterWidth: CGFloat = 160
    var posterHeight: CGFloat = 240
    var imageLoadProfile: ImageLoadProfile = .standard
    /// Kart başına @Query açmak yerine üst view'dan geçilir (nil = progress bar gizli)
    var watchProgress: Double? = nil

    var body: some View {
        VStack {
            ZStack(alignment: .topTrailing) {
                CachedImage(
                    url: stream.cover.flatMap { URL(string: $0) },
                    width: posterWidth,
                    height: posterHeight,
                    contentMode: SwiftUI.ContentMode.fill,
                    iconName: "play.tv",
                    loadProfile: imageLoadProfile
                )

                if let progress = watchProgress, progress > 0 {
                    Rectangle()
                        .fill(Ondo.accentGradient)
                        .frame(height: 4)
                        .frame(width: posterWidth * progress)
                        .frame(maxWidth: posterWidth, alignment: .leading)
                        .background(Color.black.opacity(0.3))
                        .cornerRadius(2)
                        .padding(.bottom, 2)
                        .padding(.horizontal, 4)
                }

                PosterRatingBadge(rating: stream.rating)
                    .padding(6)

                if watchProgress == nil,
                   let year = DetailFormatting.year(from: stream.releaseDate), !year.isEmpty {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(year)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Ondo.accentGradient, in: Capsule())
                                .padding(6)
                        }
                    }
                    .frame(width: posterWidth, height: posterHeight)
                }
            }

            Text(stream.name)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: posterWidth)
                .foregroundStyle(Ondo.textPrimary)

            if let catName = categoryName {
                Text(catName)
                    .font(.system(size: 10))
                    .foregroundStyle(Ondo.textSecondary)
                    .lineLimit(1)
                    .frame(width: posterWidth)
            }
        }
    }
}

// MARK: - Category Detail View
struct SeriesCategoryDetailView: View {
    let playlist: Playlist
    let category: DBCategory

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [SeriesWithCategory] = []

    var body: some View {
        SeriesCategoryContent(playlist: playlist, items: displayItems)
            .equatable()
            .navigationTitle(category.name)
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("series.search_placeholder"))
            .onChange(of: searchText) { _, new in
                debounceTask?.cancel()
                debounceTask = Task {
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { debouncedQuery = new }
                }
            }
            .onDisappear { debounceTask?.cancel(); debounceTask = nil }
            .task(id: debouncedQuery) { await recomputeItems() }
            .task(id: contentStore.streamsLoaded) { await recomputeItems() }
    }

    private func recomputeItems() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; return }
        let base = contentStore.seriesItemsByCategoryId[category.id] ?? []
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { displayItems = base; return }
        let result = await Task.detached(priority: .userInitiated) {
            let filtered = base.filter { CatalogTextSearch.matches(search: q, text: $0.series.name) }
            return CatalogTextSearch.sortSeriesByRelevance(filtered, search: q)
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

// MARK: - Continue watching wide card (tab root, latest in-progress episode)

/// Strong-style wide card above the series grid: charcoal surface, backdrop,
/// series title, episode (S/E) line and a gold progress bar. Data is the
/// existing watch-history record; tapping resumes via the root's presenter.
private struct SeriesContinueWatchingCard: View {
    let item: DBWatchHistory
    let onPlay: () -> Void

    private var seriesTitle: String {
        if let secondary = item.secondaryTitle, !secondary.isEmpty {
            return secondary
        }
        return item.title
    }

    private var episodeLine: String? {
        guard let secondary = item.secondaryTitle, !secondary.isEmpty,
              !item.title.isEmpty, item.title != secondary else { return nil }
        return item.title
    }

    private var progress: Double? {
        guard item.durationMs > 0 else { return nil }
        return Double(item.lastTimeMs) / Double(item.durationMs)
    }

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 0) {
                CachedImage(
                    url: item.imageURL.flatMap { URL(string: $0) },
                    width: UIScreen.main.bounds.width - 64,
                    height: 150,
                    cornerRadius: 12,
                    contentMode: .fill,
                    iconName: "play.tv",
                    loadProfile: .high
                )
                .frame(maxWidth: .infinity)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(seriesTitle)
                            .font(.system(size: 19, weight: .bold, design: .rounded))
                            .foregroundStyle(Ondo.textPrimary)
                            .lineLimit(1)
                        if let episodeLine {
                            Text(episodeLine)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Ondo.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 38, height: 38)
                        .background(Ondo.accentGradient, in: Circle())
                }
                .padding(.top, 13)

                if let progress {
                    OndoProgressBar(fraction: progress)
                        .padding(.top, 12)
                }
            }
            .padding(12)
            .background(Ondo.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SeriesCategoryContent: View, Equatable {
    let playlist: Playlist
    let items: [SeriesWithCategory]
    /// Tab-root rendering (build 102 Ondo grid); see VODCategoryContent.wallStyle.
    var wallStyle: Bool = false
    /// Tab root only: tapping the continue-watching card resumes this history
    /// item (wired by SeriesView to its existing history presenter).
    var onContinuePlay: ((DBWatchHistory) -> Void)? = nil

    /// Cheap signature compare so a parent @Published re-render doesn't force SwiftUI
    /// to re-process a huge item list. Internal @State/@Query updates still invalidate.
    static func == (lhs: SeriesCategoryContent, rhs: SeriesCategoryContent) -> Bool {
        lhs.playlist.id == rhs.playlist.id
            && lhs.items.count == rhs.items.count
            && lhs.items.first?.series.seriesId == rhs.items.first?.series.seriesId
            && lhs.items.last?.series.seriesId == rhs.items.last?.series.seriesId
    }

    @Environment(\.posterMetrics) private var posterMetrics
    @Query<WatchProgressMapRequest> private var progressMap: [String: Double]
    /// Latest in-progress series episode, for the tab root's continue card.
    @Query<RecentWatchHistoryRequest> private var recentSeriesHistory: [DBWatchHistory]

    @AppStorage(SeriesSortOption.storageKey) private var sortOption: SeriesSortOption = .defaultOrder
    /// Screen-local: genres are specific to the currently shown list.
    @State private var genreFilter: Set<String> = []
    /// Sort/filter output, recomputed off the main thread on input changes.
    @State private var displayItems: [SeriesWithCategory] = []
    /// Genres present in the full list, precomputed to keep the menu O(1) to build.
    @State private var genres: [String] = []
    /// Paginated render count so a huge catalog doesn't build one giant ForEach.
    @State private var visibleCount = Self.pageSize

    private static let pageSize = 90

    init(playlist: Playlist, items: [SeriesWithCategory], wallStyle: Bool = false, onContinuePlay: ((DBWatchHistory) -> Void)? = nil) {
        self.playlist = playlist
        self.items = items
        self.wallStyle = wallStyle
        self.onContinuePlay = onContinuePlay
        _progressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "series"), in: \.appDatabase)
        _recentSeriesHistory = Query(RecentWatchHistoryRequest(playlistId: playlist.id, limit: 1, type: "series"), in: \.appDatabase)
    }

    private var categoryGridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Ondo poster grid: 3 flexible columns with normal (non-wall) spacing.
    private var wallColumns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]
    }

    /// Release year for the poster cell's gold badge (nil when unknown).
    private func cellYear(for item: SeriesWithCategory) -> String? {
        guard let year = DetailFormatting.year(from: item.series.releaseDate), !year.isEmpty else { return nil }
        return year
    }

    /// Secondary line under a poster cell: year (else category name) + rating.
    private func cellSubtitle(for item: SeriesWithCategory) -> String? {
        var parts: [String] = []
        if let year = cellYear(for: item) {
            parts.append(year)
        } else if !item.categoryName.isEmpty {
            parts.append(item.categoryName)
        }
        if let rating = item.series.rating?.trimmingCharacters(in: .whitespaces), !rating.isEmpty {
            parts.append("\u{2605} \(rating)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// Cheap O(1) change signal for `items`; avoids O(n) array equality in `.task(id:)`.
    private var itemsToken: Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        hasher.combine(items.first?.series.seriesId)
        hasher.combine(items.last?.series.seriesId)
        return hasher.finalize()
    }

    private var isFilterActive: Bool {
        sortOption != .defaultOrder || !genreFilter.isEmpty
    }

    private func recompute() async {
        let source = items
        let sort = sortOption
        let filter = genreFilter
        let (result, allGenres) = await Task.detached(priority: .userInitiated) { () -> ([SeriesWithCategory], [String]) in
            let sorted = sort.apply(to: SeriesGenre.filter(source, selection: filter))
            return (sorted, SeriesGenre.available(in: source))
        }.value
        displayItems = result
        genres = allGenres
        visibleCount = min(Self.pageSize, result.count)
        prefetch(result)
    }

    private func loadMore() {
        guard visibleCount < displayItems.count else { return }
        visibleCount = min(visibleCount + Self.pageSize, displayItems.count)
    }

    var body: some View {
        Group {
            if displayItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "play.tv")
                        .font(.largeTitle)
                        .foregroundStyle(Ondo.textTertiary)
                    Text(L("series.empty.no_series"))
                        .foregroundStyle(Ondo.textSecondary)
                    Spacer()
                }
            } else {
                ScrollView {
                    if wallStyle, let continueItem = recentSeriesHistory.first, let onContinuePlay {
                        SeriesContinueWatchingCard(item: continueItem) {
                            onContinuePlay(continueItem)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 20)
                    }

                    LazyVGrid(columns: wallStyle ? wallColumns : categoryGridColumns, spacing: wallStyle ? 18 : posterMetrics.gridRowSpacing) {
                        ForEach(Array(displayItems.prefix(visibleCount).enumerated()), id: \.element.series.seriesId) { index, item in
                            NavigationLink(destination: SeriesDetailView(playlist: playlist, series: item.series)) {
                                OndoPosterCell(
                                    imageURL: item.series.cover.flatMap { URL(string: $0) },
                                    title: item.series.name,
                                    subtitle: cellSubtitle(for: item),
                                    yearBadge: cellYear(for: item),
                                    progress: progressMap[String(item.series.seriesId)],
                                    iconName: "play.tv"
                                )
                            }
                            .buttonStyle(.plain)
                            .onAppear { if index >= visibleCount - 15 { loadMore() } }
                        }
                    }
                    .padding(.horizontal, wallStyle ? 20 : 16)
                    .padding(.top, wallStyle ? 2 : 16)

                    if visibleCount < displayItems.count {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }

                    if wallStyle {
                        Text(L("noir.showing_format", min(visibleCount, displayItems.count), displayItems.count))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    }
                }
            }
        }
        .toolbar {
            if !wallStyle {
                ToolbarItem(placement: .navigationBarTrailing) {
                    sortFilterMenu
                }
            }
        }
        .task(id: itemsToken) { await recompute() }
        .task(id: sortOption) { await recompute() }
        .task(id: genreFilter) { await recompute() }
    }

    private var sortFilterMenu: some View {
        Menu {
            Picker(L("sort.title"), selection: $sortOption) {
                ForEach(SeriesSortOption.allCases) { option in
                    Label(L(option.titleKey), systemImage: option.systemImage).tag(option)
                }
            }

            if !genres.isEmpty {
                Section(L("filter.genre")) {
                    ForEach(genres, id: \.self) { genre in
                        Button {
                            toggleGenre(genre)
                        } label: {
                            if genreFilter.contains(genre) {
                                Label(genre, systemImage: "checkmark")
                            } else {
                                Text(genre)
                            }
                        }
                    }
                    if !genreFilter.isEmpty {
                        Button(role: .destructive) {
                            genreFilter.removeAll()
                        } label: {
                            Label(L("filter.clear"), systemImage: "xmark.circle")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: isFilterActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.body.weight(.semibold))
        }
        .accessibilityLabel(L("sort.title"))
    }

    private func toggleGenre(_ genre: String) {
        if genreFilter.contains(genre) {
            genreFilter.remove(genre)
        } else {
            genreFilter.insert(genre)
        }
    }

    private func prefetch(_ list: [SeriesWithCategory]) {
        let urls = list.prefix(ListImagePrefetch.maxBatch)
            .compactMap { $0.series.cover }
            .compactMap { URL(string: $0) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.categoryGridPosterWidth,
            height: posterMetrics.categoryGridPosterHeight,
            contentMode: .fill,
            loadProfile: .grid
        )
    }
}

// MARK: - All Series (flat, sortable/filterable browse)

/// Flat grid of every series across categories. Reuses `SeriesCategoryContent`, so
/// it inherits the sort menu and genre filter for free.
struct AllSeriesView: View {
    let playlist: Playlist

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [SeriesWithCategory] = []

    var body: some View {
        SeriesCategoryContent(playlist: playlist, items: displayItems)
            .equatable()
            .navigationTitle(L("browse.all_series"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("series.search_placeholder"))
            .onChange(of: searchText) { _, new in
                debounceTask?.cancel()
                debounceTask = Task {
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { debouncedQuery = new }
                }
            }
            .onDisappear { debounceTask?.cancel(); debounceTask = nil }
            .task(id: debouncedQuery) { await recompute() }
            .task(id: contentStore.streamsLoaded) { await recompute() }
            .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")) { await recompute() }
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        let source = contentStore.seriesItems
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        // All work off the main thread; the catalog can be very large.
        let result = await Task.detached(priority: .userInitiated) {
            let base = source.filter { !hidden.contains($0.series.categoryId ?? "") }
            if q.isEmpty { return base }
            let filtered = base.filter { CatalogTextSearch.matches(search: q, text: $0.series.name) }
            return CatalogTextSearch.sortSeriesByRelevance(filtered, search: q)
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

// MARK: - Series Detail View (Lazy Loading Seasons)
struct SeriesDetailView: View {
    let playlist: Playlist
    var series: DBSeries

    @Environment(\.posterMetrics) private var posterMetrics
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var plotExpanded = false
    @State private var selectedSeasonId: String?
    @State private var enlargedImage: IdentifiableURL?
    @State private var showNavTitle: Bool = false
    @State private var selectedEpisode: (DBEpisode, DBWatchHistory?)?
    @State private var episodeNavPrevious: DBEpisode?
    @State private var episodeNavNext: DBEpisode?
    @Query<SeriesByIDRequest> private var seriesRecord: DBSeries?
    @Query<SeasonsRequest> private var seasons: [DBSeason]
    @Query<IsFavoriteRequest> private var isFavorite: Bool
    @Query<LatestSeriesWatchHistoryRequest> private var watchHistory: DBWatchHistory?

    init(playlist: Playlist, series: DBSeries) {
        self.playlist = playlist
        self.series = series
        _seriesRecord = Query(SeriesByIDRequest(seriesId: series.seriesId, playlistId: playlist.id), in: \.appDatabase)
        _seasons = Query(SeasonsRequest(seriesId: series.seriesId, playlistId: playlist.id), in: \.appDatabase)
        _isFavorite = Query(IsFavoriteRequest(streamId: series.seriesId, playlistId: playlist.id, type: "series"), in: \.appDatabase)
        _watchHistory = Query(LatestSeriesWatchHistoryRequest(seriesId: String(series.seriesId), playlistId: playlist.id), in: \.appDatabase)
    }

    private var currentSeries: DBSeries {
        seriesRecord ?? series
    }

    /// Ondo meta line under the title: year · seasons · runtime (real data only).
    private var heroMetaText: String {
        var parts: [String] = []
        if let year = DetailFormatting.year(from: currentSeries.releaseDate), !year.isEmpty {
            parts.append(year)
        }
        if !seasons.isEmpty {
            parts.append("\(seasons.count) \(L("series.seasons"))")
        }
        if let runtime = DetailFormatting.seriesRuntime(currentSeries.episodeRunTime), !runtime.isEmpty {
            parts.append(runtime)
        }
        return parts.joined(separator: " · ")
    }

    private var heroRating10: Double? {
        currentSeries.rating5Based.map { $0 * 2 }
    }

    /// Episode count of the selected season, shown as the section header's pill.
    private var selectedSeasonEpisodeCount: Int? {
        guard let sid = selectedSeasonId else { return nil }
        return seasons.first(where: { $0.id == sid })?.episodeCount
    }

    /// Binding adapter so OndoSegmentedPills drives the existing season state.
    private var seasonSelectionBinding: Binding<String> {
        Binding(
            get: { selectedSeasonId ?? seasons.first?.id ?? "" },
            set: { selectedSeasonId = $0 }
        )
    }

    private var trailerURL: URL? {
        guard let raw = currentSeries.youtubeTrailer?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased().hasPrefix("http") { return URL(string: raw) }
        return URL(string: "https://www.youtube.com/watch?v=\(raw)")
    }

    private var hasResume: Bool {
        guard let h = watchHistory else { return false }
        return h.lastTimeMs > 5000
    }

    private var resumeProgress: Double? {
        guard let h = watchHistory, h.durationMs > 0 else { return nil }
        let p = Double(h.lastTimeMs) / Double(h.durationMs)
        return (p > 0.02 && p < 0.98) ? p : nil
    }

    private var resumeSubtitle: String? {
        guard let h = watchHistory, hasResume else { return nil }
        let time = DetailFormatting.formatMs(h.lastTimeMs)
        return h.title.isEmpty ? time : "\(h.title) · \(time)"
    }

    /// "18 min left" line under the resume progress bar (real history data only).
    private var resumeRemainingText: String? {
        guard let h = watchHistory, hasResume, h.durationMs > h.lastTimeMs else { return nil }
        return L("detail.remaining_format", DetailFormatting.formatMs(h.durationMs - h.lastTimeMs))
    }

    var body: some View {
        Group {
            if isLoading && !currentSeries.seasonsLoaded {
                ProgressView(L("detail.loading_series"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = errorMessage {
                errorView(error)
            } else {
                contentScroll
            }
        }
        .navigationTitle(showNavTitle ? currentSeries.name : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: {
                    Task { await toggleFavorite() }
                }) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundColor(isFavorite ? Ondo.liveRed : Ondo.textPrimary)
                }
            }
        }
        .fullScreenCover(item: $enlargedImage) { wrapper in
            FullscreenImageViewer(url: wrapper.url)
        }
        .task {
            if !currentSeries.seasonsLoaded {
                await fetchSeriesInfo()
            }
        }
    }

    private func presentEpisodeOverlay(ep: DBEpisode, history: DBWatchHistory?) {
        Task {
            let localURL = await DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(episode: playlist.id, episodeId: ep.episodeId ?? ep.id)
            )
            await MainActor.run {
                presentEpisodeOverlay(ep: ep, history: history, localOverrideURL: localURL)
            }
        }
    }

    private func presentEpisodeOverlay(ep: DBEpisode, history: DBWatchHistory?, localOverrideURL: URL?) {
        let remoteURL = PlaybackURLBuilder(playlist: playlist).seriesURL(
            streamId: ep.episodeId ?? ep.id, containerExtension: ep.containerExtension
        )
        guard let url = localOverrideURL ?? remoteURL else { return }
        let cover = ep.cover.flatMap { URL(string: $0) } ?? currentSeries.cover.flatMap { URL(string: $0) }
        playerOverlay.present(onDismiss: { selectedEpisode = nil }, skipDownloadCheck: localOverrideURL != nil, playlistId: playlist.id) {
            PlayerView(
                url: url,
                title: ep.title ?? L("detail.episode_fallback"),
                subtitle: currentSeries.name,
                artworkURL: cover,
                isLiveStream: false,
                playlistId: playlist.id,
                streamId: ep.episodeId ?? ep.id,
                type: "series",
                seriesId: String(currentSeries.seriesId),
                resumeTimeMs: history?.lastTimeMs,
                containerExtension: ep.containerExtension,
                canGoToPreviousEpisode: episodeNavPrevious != nil,
                canGoToNextEpisode: episodeNavNext != nil,
                onPreviousEpisode: { selectAdjacentEpisode(goBack: true) },
                onNextEpisode: { selectAdjacentEpisode(goBack: false) },
                onNavigateToDetail: { _, _ in }
            )
            .task(id: ep.id) {
                await loadEpisodeNeighbors(for: ep)
            }
        }
    }

    private func errorView(_ error: String) -> some View {
        VStack(spacing: 16) {
            Text(L("common.error"))
                .font(.headline)
            Text(error)
                .foregroundColor(.red)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button(L("common.try_again")) {
                Task { await fetchSeriesInfo() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var contentScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ondoBackdrop

                ondoHeaderRow
                    .padding(.top, -64)

                playSection

                circleActions

                if let plot = currentSeries.plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
                    ondoOverview(plot: plot)
                }

                ondoMetaRows

                seasonsSection
            }
            .padding(.bottom, 40)
        }
        .ondoBackground()
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Bool.self) { geo in
            geo.contentOffset.y > 240
        } action: { _, newValue in
            if showNavTitle != newValue {
                withAnimation(.easeInOut(duration: 0.18)) { showNavTitle = newValue }
            }
        }
        .ignoresSafeArea(edges: .top)
    }

    // MARK: Ondo detail blocks

    /// Full-width backdrop fading into the black page (poster used as fallback).
    private var ondoBackdrop: some View {
        let url = currentSeries.backdropPath.flatMap { URL(string: $0) }
            ?? currentSeries.cover.flatMap { URL(string: $0) }
        return ZStack(alignment: .bottom) {
            if let url {
                GeometryReader { proxy in
                    CachedImage(
                        url: url,
                        width: proxy.size.width,
                        height: 290,
                        cornerRadius: 0,
                        contentMode: .fill,
                        iconName: "play.tv",
                        loadProfile: .high
                    )
                    .frame(width: proxy.size.width, height: 290)
                }
                .frame(height: 290)
            } else {
                Color.clear.frame(height: 290)
            }
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.35),
                    .init(color: Ondo.bg.opacity(0.75), location: 0.8),
                    .init(color: Ondo.bg, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 290)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 290)
    }

    /// Poster + title + meta, overlapping the backdrop's lower edge.
    private var ondoHeaderRow: some View {
        HStack(alignment: .bottom, spacing: 16) {
            CachedImage(
                url: currentSeries.cover.flatMap { URL(string: $0) },
                width: 104,
                height: 156,
                cornerRadius: Ondo.posterRadius,
                contentMode: .fill,
                iconName: "play.tv",
                loadProfile: .high
            )
            .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
            .onTapGesture {
                if let url = currentSeries.cover.flatMap({ URL(string: $0) }) {
                    enlargedImage = IdentifiableURL(url: url)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(currentSeries.name)
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(Ondo.textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                if !heroMetaText.isEmpty {
                    Text(heroMetaText)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Ondo.textSecondary)
                        .lineLimit(2)
                }

                if let rating10 = heroRating10, rating10 > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Ondo.gold)
                        Text(String(format: "%.1f", rating10))
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Ondo.textPrimary)
                    }
                } else if let ratingText = currentSeries.rating, !ratingText.isEmpty {
                    RatingLabel(rating: ratingText, style: .standard)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 20)
    }

    /// Play / Resume pill + progress bar with remaining time (real history only).
    private var playSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            OndoPlayButton(title: hasResume ? L("detail.resume") : L("detail.watch")) {
                if hasResume { resumeLatestEpisode() } else { playFirstEpisode() }
            }

            if let progress = resumeProgress {
                HStack(spacing: 12) {
                    OndoProgressBar(fraction: progress)
                    if let remaining = resumeRemainingText {
                        Text(remaining)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(1)
                    }
                }
            }

            if hasResume, let subtitle = resumeSubtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ondo.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 20)
    }

    /// Circle actions for the actions this screen already has: favorite + trailer.
    private var circleActions: some View {
        HStack(alignment: .top, spacing: 30) {
            OndoCircleAction(
                icon: isFavorite ? "heart.fill" : "heart",
                label: L("favorites.title"),
                isActive: isFavorite
            ) {
                Task { await toggleFavorite() }
            }
            if let trailerURL {
                OndoCircleAction(icon: "play.rectangle.on.rectangle", label: L("movie.trailer")) {
                    openURL(trailerURL)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
    }

    private func ondoOverview(plot: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(plot)
                .font(.system(size: 15.5))
                .foregroundStyle(Ondo.textPrimary.opacity(0.92))
                .lineLimit(plotExpanded ? nil : 4)
                .fixedSize(horizontal: false, vertical: true)

            if plot.count > 240 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { plotExpanded.toggle() }
                } label: {
                    Text(plotExpanded ? L("detail.show_less") : L("detail.show_more"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ondo.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    /// Gray label / white value rows (cast, genre, release, director).
    @ViewBuilder
    private var ondoMetaRows: some View {
        let cast = currentSeries.cast?.trimmingCharacters(in: .whitespacesAndNewlines)
        let genre = currentSeries.genre?.trimmingCharacters(in: .whitespacesAndNewlines)
        let director = currentSeries.director?.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = DetailFormatting.year(from: currentSeries.releaseDate)
        if (cast?.isEmpty == false) || (genre?.isEmpty == false) || (director?.isEmpty == false) || (year?.isEmpty == false) {
            VStack(alignment: .leading, spacing: 14) {
                if let cast, !cast.isEmpty {
                    OndoMetaRow(label: L("movie.cast"), value: cast)
                }
                if let genre, !genre.isEmpty {
                    OndoMetaRow(label: L("movie.genre"), value: genre)
                }
                if let year, !year.isEmpty {
                    OndoMetaRow(label: L("movie.release_date"), value: year)
                }
                if let director, !director.isEmpty {
                    OndoMetaRow(label: L("movie.director"), value: director)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private var seasonsSection: some View {
        if seasons.isEmpty {
            Text(currentSeries.seasonsLoaded ? L("series.no_seasons_info") : L("series.loading_seasons"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                OndoSectionHeader(title: L("series.seasons"), count: selectedSeasonEpisodeCount)

                ScrollView(.horizontal, showsIndicators: false) {
                    OndoSegmentedPills(
                        items: seasons.map { (id: $0.id, title: $0.name ?? L("series.season_format", $0.seasonNumber)) },
                        selection: seasonSelectionBinding
                    )
                    .padding(.horizontal, 20)
                }
                .onAppear {
                    if selectedSeasonId == nil {
                        Task { selectedSeasonId = await resolveInitialSeasonId(from: seasons) }
                    }
                }
                .onChange(of: seasons) { _, newSeasons in
                    if selectedSeasonId == nil {
                        Task { selectedSeasonId = await resolveInitialSeasonId(from: newSeasons) }
                    }
                }

                if let sid = selectedSeasonId {
                    if let season = seasons.first(where: { $0.id == sid }),
                       let overview = season.overview?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !overview.isEmpty {
                        Text(overview)
                            .font(.system(size: 14))
                            .foregroundStyle(Ondo.textSecondary)
                            .padding(.horizontal, 20)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    EpisodesPanel(
                        seasonId: sid,
                        playlist: playlist,
                        seriesId: String(currentSeries.seriesId),
                        seriesName: currentSeries.name,
                        seriesCover: currentSeries.cover
                    ) { ep, history in
                        selectedEpisode = (ep, history)
                        presentEpisodeOverlay(ep: ep, history: history)
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private func resumeLatestEpisode() {
        guard let history = watchHistory else { return }
        Task {
            if let ep = try? await AppDatabase.shared.read({ db in
                try DBEpisode.filter(Column("episodeId") == history.streamId || Column("id") == history.streamId).fetchOne(db)
            }) {
                await MainActor.run {
                    selectedEpisode = (ep, history)
                    presentEpisodeOverlay(ep: ep, history: history)
                }
            }
        }
    }

    private func playFirstEpisode() {
        Task {
            guard let firstSeasonId = seasons.first?.id else { return }
            if let first = try? await AppDatabase.shared.read({ db in
                try DBEpisode
                    .filter(Column("seasonId") == firstSeasonId)
                    .order(Column("episodeNum"))
                    .fetchOne(db)
            }) {
                await MainActor.run {
                    selectedEpisode = (first, nil)
                    presentEpisodeOverlay(ep: first, history: nil)
                }
            }
        }
    }

    // Sezon kapakları hiçbir yerde render edilmiyor; prefetch etmek yalnızca boşa ağ
    // trafiği ve pil tüketiyordu (bkz. inceleme bulgusu). Kapaklar ileride gösterilirse
    // render parametreleriyle birebir aynı prefetch yeniden eklenmeli.

    /// En son izlenen bölümün sezonunu döner; izlenmiş bölüm yoksa ilk sezonu döner.
    private func resolveInitialSeasonId(from seasons: [DBSeason]) async -> String? {
        guard let history = watchHistory else {
            return seasons.first?.id
        }
        let streamId = history.streamId
        if let episode = try? await AppDatabase.shared.read({ db in
            try DBEpisode
                .filter(Column("episodeId") == streamId || Column("id") == streamId)
                .fetchOne(db)
        }), seasons.contains(where: { $0.id == episode.seasonId }) {
            return episode.seasonId
        }
        return seasons.first?.id
    }

    private func loadEpisodeNeighbors(for ep: DBEpisode) async {
        let playId = ep.episodeId ?? ep.id
        let ctx = try? await AppDatabase.shared.read { db in
            try SeriesPlaybackOrdering.navigationContext(
                playlistId: playlist.id,
                playbackStreamId: playId,
                seriesIdHint: String(currentSeries.seriesId),
                db: db
            )
        }
        await MainActor.run {
            let oldPrev = episodeNavPrevious
            let oldNext = episodeNavNext
            episodeNavPrevious = ctx?.previous
            episodeNavNext = ctx?.next
            let neighborsChanged =
                oldPrev?.id != episodeNavPrevious?.id || oldNext?.id != episodeNavNext?.id
            if neighborsChanged,
               let sel = selectedEpisode,
               (sel.0.episodeId ?? sel.0.id) == playId
            {
                presentEpisodeOverlay(ep: sel.0, history: sel.1)
            }
        }
    }

    private func selectAdjacentEpisode(goBack: Bool) {
        let target = goBack ? episodeNavPrevious : episodeNavNext
        guard let ep = target else { return }
        Task {
            let sid = ep.episodeId ?? ep.id
            let hist: DBWatchHistory? = try? await AppDatabase.shared.read { db in
                try DBWatchHistory
                    .filter(
                        Column("streamId") == sid && Column("playlistId") == playlist.id && Column("type") == "series"
                    )
                    .fetchOne(db)
            }
            await MainActor.run {
                selectedEpisode = (ep, hist)
                presentEpisodeOverlay(ep: ep, history: hist)
            }
        }
    }

    private func fetchSeriesInfo() async {
        isLoading = true
        errorMessage = nil
        let client = XtreamAPIClient(playlist: playlist)
        do {
            let info = try await client.getSeriesInfo(seriesId: series.seriesId)
            
            try await AppDatabase.shared.write { db in
                let episodesBySeason = info.episodesBySeasonNumber

                for (seasonNum, apiSeason) in info.resolvedSeasons {
                    let seasonId = DBSeason.scopedId(playlistId: playlist.id, seriesId: series.seriesId, seasonNumber: seasonNum)
                    let eps = episodesBySeason[seasonNum] ?? []

                    let dbSeason = DBSeason(
                        id: seasonId,
                        seasonNumber: seasonNum,
                        name: apiSeason?.name,
                        overview: apiSeason?.overview,
                        cover: apiSeason?.cover,
                        airDate: apiSeason?.airDate,
                        episodeCount: eps.isEmpty ? apiSeason?.episodeCount : eps.count,
                        voteAverage: apiSeason?.voteAverage,
                        seriesId: series.seriesId,
                        playlistId: playlist.id
                    )
                    try dbSeason.save(db)

                    for ep in eps {
                        let dbEp = DBEpisode(
                            id: DBEpisode.scopedId(playlistId: playlist.id, panelEpisodeId: ep.id),
                            episodeId: ep.id,
                            episodeNum: ep.episodeNum,
                            title: ep.title,
                            containerExtension: ep.containerExtension,
                            info: ep.info?.plot,
                            cover: ep.info?.movieImage ?? ep.info?.cover,
                            duration: ep.info?.duration,
                            rating: ep.info?.rating,
                            seasonId: seasonId
                        )
                        try dbEp.save(db)
                    }
                }
                
                // Update series metadata in DB
                var updatedSeries = series
                updatedSeries.seasonsLoaded = true
                if let i = info.info {
                    updatedSeries.cast = i.cast
                    updatedSeries.director = i.director
                    updatedSeries.genre = i.genre
                    updatedSeries.plot = i.plot
                    updatedSeries.releaseDate = i.releaseDate
                    updatedSeries.rating = i.rating
                    updatedSeries.lastModified = i.lastModified
                    updatedSeries.rating5Based = i.rating5Based
                    updatedSeries.backdropPath = i.backdropPath?.first
                    updatedSeries.youtubeTrailer = i.youtubeTrailer
                    updatedSeries.episodeRunTime = i.episodeRunTime
                }
                try updatedSeries.update(db)
            }
            
            await MainActor.run { self.isLoading = false }
        } catch {
            await MainActor.run {
                self.errorMessage = error.localizedDescription
                self.isLoading = false
            }
        }
    }

    private func toggleFavorite() async {
        do {
            try await AppDatabase.shared.write { db in
                if isFavorite {
                    try DBFavorite
                        .filter(Column("streamId") == series.seriesId && Column("playlistId") == playlist.id && Column("type") == "series")
                        .deleteAll(db)
                } else {
                    let fav = DBFavorite(streamId: series.seriesId, playlistId: playlist.id, type: "series")
                    try fav.insert(db)
                }
            }
        } catch {
            print("Failed to toggle favorite: \(error)")
        }
    }

}

/// @Query + `.id(seasonId)` ScrollView kaydırma konumunu sıfırlıyordu; sezon değişince aynı panelde abonelik yenilenir.
private final class SeasonEpisodesObserver: ObservableObject {
    @Published private(set) var episodes: [DBEpisode] = []
    /// İlk yayın gelene dek true olmaz — "bu sezonda bölüm yok" metni yükleme
    /// sırasında yanıp sönmesin diye panel önce yükleme durumunu gösterir.
    @Published private(set) var hasLoaded = false
    private var cancellable: AnyCancellable?

    func load(seasonId: String, db: AppDatabase) {
        cancellable?.cancel()
        hasLoaded = false
        episodes = []
        cancellable = EpisodesRequest(seasonId: seasonId)
            .publisher(in: db)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                self?.episodes = list
                self?.hasLoaded = true
            }
    }

    deinit {
        cancellable?.cancel()
    }
}

struct EpisodesPanel: View {
    let seasonId: String
    let playlist: Playlist
    let seriesId: String
    let seriesName: String
    let seriesCover: String?
    var onEpisodeSelected: (DBEpisode, DBWatchHistory?) -> Void

    @Environment(\.appDatabase) private var appDatabase
    @Environment(\.posterMetrics) private var posterMetrics
    @StateObject private var observer = SeasonEpisodesObserver()

    var body: some View {
        Group {
            if !observer.hasLoaded {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
            } else if observer.episodes.isEmpty {
                Text(L("series.no_episodes_in_season"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(observer.episodes.enumerated()), id: \.element.id) { index, episode in
                        EpisodeDetailRow(
                            playlist: playlist,
                            episode: episode,
                            index: index,
                            seriesId: seriesId,
                            seriesName: seriesName,
                            seriesCover: seriesCover
                        ) { ep, history in
                            onEpisodeSelected(ep, history)
                        }
                    }
                }
                .onChange(of: observer.episodes) { _, newValue in
                    let urls = newValue.compactMap(\.cover).compactMap { URL(string: $0) }
                    ListImagePrefetch.start(urls: urls, width: 128, height: 72, contentMode: .fill, loadProfile: .grid)
                }
                .onAppear {
                    let urls = observer.episodes.compactMap(\.cover).compactMap { URL(string: $0) }
                    ListImagePrefetch.start(urls: urls, width: 128, height: 72, contentMode: .fill, loadProfile: .grid)
                }
            }
        }
        .onAppear {
            observer.load(seasonId: seasonId, db: appDatabase)
        }
        .onChange(of: seasonId) { _, newId in
            observer.load(seasonId: newId, db: appDatabase)
        }
    }
}

private struct EpisodeDetailRow: View {
    let playlist: Playlist
    let episode: DBEpisode
    let index: Int
    let seriesId: String
    let seriesName: String
    let seriesCover: String?
    var onStreamSelected: (DBEpisode, DBWatchHistory?) -> Void

    @Environment(\.posterMetrics) private var posterMetrics
    @Query<WatchHistoryRequest> private var watchHistory: DBWatchHistory?

    init(
        playlist: Playlist,
        episode: DBEpisode,
        index: Int,
        seriesId: String,
        seriesName: String,
        seriesCover: String?,
        onStreamSelected: @escaping (DBEpisode, DBWatchHistory?) -> Void
    ) {
        self.playlist = playlist
        self.episode = episode
        self.index = index
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seriesCover = seriesCover
        self.onStreamSelected = onStreamSelected
        _watchHistory = Query(WatchHistoryRequest(streamId: episode.episodeId ?? episode.id, playlistId: playlist.id, type: "series"), in: \.appDatabase)
    }

    private var remoteURL: URL? {
        PlaybackURLBuilder(playlist: playlist).seriesURL(
            streamId: episode.episodeId ?? episode.id,
            containerExtension: episode.containerExtension
        )
    }

    /// Watch fraction for this episode from its history record (nil = untouched).
    private var watchFraction: Double? {
        guard let history = watchHistory, history.durationMs > 0 else { return nil }
        return Double(history.lastTimeMs) / Double(history.durationMs)
    }

    private var isWatched: Bool {
        (watchFraction ?? 0) >= 0.95
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
                ZStack(alignment: .bottomLeading) {
                    CachedImage(
                        url: episode.cover.flatMap { URL(string: $0) },
                        width: 128,
                        height: 72,
                        cornerRadius: 10,
                        contentMode: .fill,
                        iconName: "play.rectangle.fill",
                        loadProfile: .grid
                    )

                    Image(systemName: "play.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 24, height: 24)
                        .background(Ondo.accentGradient, in: Circle())
                        .padding(6)

                    if let progress = watchFraction, progress > 0.02, progress < 0.95 {
                        OndoProgressBar(fraction: progress)
                            .padding(.horizontal, 7)
                            .padding(.bottom, 5)
                    }
                }
                .frame(width: 128, height: 72)
                .contentShape(Rectangle())
                .onTapGesture {
                    onStreamSelected(episode, watchHistory)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(episodeTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Ondo.textPrimary)
                        .lineLimit(2)

                    FlowMetaRow(episode: episode)

                    if let plot = episode.info?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
                        Text(plot)
                            .font(.system(size: 13))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onStreamSelected(episode, watchHistory)
                }

                if isWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Ondo.gold)
                        .accessibilityLabel(L("detail.watched"))
                }

                if let remoteURL {
                    DownloadButton(
                        id: DownloadManager.idFor(episode: playlist.id, episodeId: episode.episodeId ?? episode.id),
                        playlistId: playlist.id,
                        streamId: episode.episodeId ?? episode.id,
                        type: "episode",
                        title: episodeTitle,
                        secondaryTitle: seriesName,
                        imageURL: episode.cover ?? seriesCover,
                        remoteURL: remoteURL,
                        containerExtension: episode.containerExtension,
                        seriesId: seriesId,
                        // seasonId "<playlistUUID>_<seriesId>_<seasonNum>" — son bileşen
                        // sezon numarası. Geçilmeyince DownloadsView S02E01'i S01E02'nin
                        // önüne diziyordu (hepsi season 0 sayılıyordu).
                        seasonNumber: episode.seasonId.split(separator: "_").last.flatMap { Int($0) },
                        episodeNumber: episode.episodeNum,
                        compact: true
                    )
                }
        }
        .padding(12)
        .background(Ondo.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 20)
    }

    private var episodeTitle: String {
        let num = episode.episodeNum.map { "\($0). " } ?? "\(index + 1). "
        let raw = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = raw.isEmpty ? L("detail.episode_fallback") : raw
        return "\(num)\(title)"
    }

    private func formatWatchMs(_ ms: Int) -> String {
        let totalSeconds = max(ms, 0) / 1000
        let h = totalSeconds / 3600
        let m = (totalSeconds % 3600) / 60
        let s = totalSeconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}


private struct FlowMetaRow: View {
    let episode: DBEpisode

    var body: some View {
        HStack(spacing: 8) {
            if let d = episode.duration?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                Text(d)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Ondo.textSecondary)
            }
            if ContentRating.displayText(episode.rating) != nil {
                RatingLabel(rating: episode.rating, style: .compact)
            }
        }
    }
}
