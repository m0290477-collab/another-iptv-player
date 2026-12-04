import SwiftUI
import GRDB
import GRDBQuery

struct LiveStreamsView: View {
    let playlist: Playlist
    var onOpenSettings: () -> Void = {}
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var debouncedQuery = ""

    @State private var displayCategories: [DBCategory] = []
    @State private var displayItemsByCategory: [String: [LiveStreamWithCategory]] = [:]

    @State private var showingCategoryPicker = false
    @State private var pendingScrollTarget: String? = nil

    /// Ondo rail selection: "all" or a category id.
    @State private var selectedCategoryId: String = "all"

    private var railItems: [LiveStreamWithCategory] {
        if selectedCategoryId == "all" {
            return displayCategories.flatMap { displayItemsByCategory[$0.id] ?? [] }
        }
        return displayItemsByCategory[selectedCategoryId] ?? []
    }

    private var livePlaybackQueue: [DBLiveStream] {
        displayCategories.flatMap { displayItemsByCategory[$0.id]?.map(\.stream) ?? [] }
    }

    private var pickerEntries: [CategoryPickerSheet.Entry] {
        contentStore.liveCategories.map { cat in
            CategoryPickerSheet.Entry(
                id: cat.id,
                name: cat.name,
                count: contentStore.liveStreamsByCategoryId[cat.id]?.count ?? 0
            )
        }
    }

    private var liveChannelSections: [LiveChannelCategorySection] {
        displayCategories.compactMap { cat in
            let streams = displayItemsByCategory[cat.id]?.map(\.stream) ?? []
            guard !streams.isEmpty else { return nil }
            return LiveChannelCategorySection(id: cat.id, title: cat.name, streams: streams)
        }
    }

    private func liveQueueIndex(for stream: DBLiveStream) -> Int? {
        livePlaybackQueue.firstIndex(where: { $0.streamId == stream.streamId })
    }

    var body: some View {
        Group {
            if displayCategories.isEmpty {
                if contentStore.isLoading || playlist.id != contentStore.activePlaylistId {
                    VStack(spacing: 16) {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text(contentStore.loadingMessage ?? L("live.empty.preparing"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError = contentStore.loadError, debouncedQuery.isEmpty {
                    CatalogLoadErrorView(message: loadError) {
                        Task { await contentStore.loadPlaylist(playlist) }
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "tv.slash")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text(debouncedQuery.isEmpty ? L("live.empty.no_category") : L("list.no_result"))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            OndoPageTitle(title: L("dashboard.live"))
                            Text(L("noir.channels_on_air_format", livePlaybackQueue.count))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Ondo.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        NavigationLink {
                            FavoritesView(playlist: playlist, initialType: "live")
                        } label: {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(Ondo.textPrimary)
                                .frame(width: 42, height: 42)
                                .background(Ondo.surfaceRaised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("favorites.title"))
                        OndoHeaderIconButton(icon: "gearshape.fill", action: onOpenSettings)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                    Button {
                        NotificationCenter.default.post(name: .superXOpenSearch, object: nil)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Ondo.textTertiary)
                            Text(L("live.search_placeholder"))
                                .font(.system(size: 15, weight: .regular))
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
                    .accessibilityLabel(L("dashboard.search"))
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    if debouncedQuery.isEmpty {
                        OndoChipRail(
                            items: [(id: "all", title: L("search.all"))] + displayCategories.map { (id: $0.id, title: $0.name) },
                            selection: $selectedCategoryId
                        )
                        .padding(.top, 14)
                    }

                    OndoLiveChannelList(
                        playlist: playlist,
                        items: railItems,
                        onStreamSelected: { stream, history in
                            presentLiveSelection(LivePlayerSelection(stream: stream, history: history))
                        }
                    )
                }
            }
        }
        .ondoBackground()
        .ondoTabClearance()
        .task(id: debouncedQuery) { await recomputeFilter() }
        .task(id: contentStore.streamsLoaded) { await recomputeFilter() }
        .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")) { await recomputeFilter() }
    }

    private func presentLiveSelection(_ selection: LivePlayerSelection) {
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: livePlaybackQueue,
                sections: liveChannelSections,
                initialStream: selection.stream,
                initialHistory: selection.history,
                subtitle: nil
            )
        }
    }

    private func presentHistoryItem(_ item: DBWatchHistory) {
        guard let url = historyURL(for: item) else { return }
        if item.type == "series" {
            playerOverlay.present(playlistId: playlist.id) {
                HistorySeriesPlayerShell(playlist: playlist, history: item, url: url)
            }
        } else if item.type == "live" {
            let stream = liveStream(for: item) ?? DBLiveStream(
                streamId: Int(item.streamId) ?? 0,
                name: item.title,
                streamIcon: item.imageURL,
                categoryId: nil,
                sortIndex: 0,
                playlistId: item.playlistId
            )
            playerOverlay.present(playlistId: playlist.id) {
                LivePlayerShell(
                    playlist: playlist,
                    queue: livePlaybackQueue,
                    sections: liveChannelSections,
                    initialStream: stream,
                    initialHistory: item,
                    subtitle: nil
                )
            }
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

    private var contentList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ContinueWatchingRow(
                    playlist: playlist,
                    typeFilter: "live",
                    destination: {
                        WatchHistoryListView(playlist: playlist, typeFilter: "live") { item in
                            presentHistoryItem(item)
                        }
                    },
                    onPlay: { item in
                        presentHistoryItem(item)
                    }
                )

                LazyVStack(spacing: 0) {
                    ForEach(displayCategories) { category in
                        LiveCategoryShelfRow(
                            playlist: playlist,
                            category: category,
                            items: displayItemsByCategory[category.id] ?? [],
                            onStreamSelected: { stream, history in
                                presentLiveSelection(LivePlayerSelection(stream: stream, history: history))
                            },
                            isStreamsLoading: !contentStore.streamsLoaded
                        )
                        .equatable()
                        .id(category.id)
                    }
                }
            }
            .refreshable {
                // SwiftUI, ScrollView yeniden çizilince refreshable task'ını iptal
                // edebiliyor; iptal child URLSession isteklerine yayılıp "cancelled"
                // hatası üretiyordu. Bağımsız Task iptalden etkilenmez; await task.value
                // spinner'ı iş bitene dek tutar.
                let work = Task { await contentStore.refreshFromNetwork(playlist: playlist, only: .live) }
                await work.value
            }
            .onChange(of: pendingScrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(target, anchor: .top)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    pendingScrollTarget = nil
                }
            }
        }
    }

    private func historyURL(for item: DBWatchHistory) -> URL? {
        let builder = PlaybackURLBuilder(playlist: playlist)
        switch item.type {
        case "live":
            return builder.liveURL(streamId: Int(item.streamId) ?? 0)
        case "vod":
            // MovieDetailView stores streamId as string, builder needs int
            return builder.movieURL(streamId: Int(item.streamId) ?? 0, containerExtension: nil)
        case "series":
            // EpisodeId might be an integer or string in different IPTV setups
            return builder.seriesURL(streamId: item.streamId, containerExtension: nil)
        default:
            return nil
        }
    }

    private func recomputeFilter() async {
        guard playlist.id == contentStore.activePlaylistId else {
            displayCategories = []; displayItemsByCategory = [:]; return
        }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
        let allCats = contentStore.liveCategories.filter { !hidden.contains($0.id) }
        let allByCategory = contentStore.liveStreamsByCategoryId
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)

        if q.isEmpty {
            displayCategories = allCats
            displayItemsByCategory = allByCategory
            return
        }

        let result = await Task.detached(priority: .userInitiated) {
            var cats: [DBCategory] = []
            var byCategory: [String: [LiveStreamWithCategory]] = [:]
            for cat in allCats {
                let catMatch = CatalogTextSearch.matches(search: q, text: cat.name)
                let items = allByCategory[cat.id] ?? []
                let filtered = catMatch ? items : items.filter { CatalogTextSearch.matches(search: q, text: $0.stream.name) }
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

    private func liveStream(for item: DBWatchHistory) -> DBLiveStream? {
        let streamId = Int(item.streamId) ?? 0
        if let match = livePlaybackQueue.first(where: { $0.streamId == streamId }) {
            return match
        }
        // Lazy arama: eager flatMap+map tüm katalogu iki kez kopyalayıp tap gecikmesine
        // onlarca ms ekliyordu; .lazy.joined() ara dizi kurmaz, .first eşleşmede durur.
        return contentStore.liveStreamsByCategoryId.values
            .lazy
            .joined()
            .first(where: { $0.stream.streamId == streamId })?
            .stream
    }
}

// MARK: - Category shelf (horizontal preview)
private enum CategoryShelf {
    static let prefetchHeadCount = 32
}

struct LiveCategoryShelfRow: View, Equatable {
    let playlist: Playlist
    let category: DBCategory
    let items: [LiveStreamWithCategory]
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil
    var isStreamsLoading: Bool = false

    static func == (lhs: LiveCategoryShelfRow, rhs: LiveCategoryShelfRow) -> Bool {
        lhs.playlist.id == rhs.playlist.id &&
        lhs.category == rhs.category &&
        lhs.items == rhs.items &&
        lhs.isStreamsLoading == rhs.isStreamsLoading
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                LiveCategoryDetailView(playlist: playlist, category: category)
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
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Ondo.gold)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)

            if items.isEmpty {
                if isStreamsLoading {
                    Color.clear.frame(height: posterMetrics.liveShelfIcon + 30)
                } else {
                    Text(L("live.empty.no_channel_in_category"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(items) { item in
                            LiveStreamCard(
                                playlistId: playlist.id,
                                stream: item.stream,
                                width: posterMetrics.liveShelfLabelWidth,
                                iconSize: posterMetrics.liveShelfIcon,
                                imageLoadProfile: .shelf
                            ) { stream, history in
                                onStreamSelected?(stream, history)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onAppear {
                    prefetchIcons(from: items)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func prefetchIcons(from list: [LiveStreamWithCategory]) {
        let urls = list.prefix(CategoryShelf.prefetchHeadCount)
            .compactMap { $0.stream.streamIcon }
            .compactMap { URL(string: $0) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.liveShelfIcon,
            height: posterMetrics.liveShelfIcon,
            loadProfile: .shelf
        )
    }
}

struct LiveStreamCard: View {
    let playlistId: UUID
    let stream: DBLiveStream
    var width: CGFloat = 120
    var iconSize: CGFloat = 120
    var imageLoadProfile: ImageLoadProfile = .standard
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil

    @Environment(\.epgSnapshot) private var epgSnapshot
    @FocusState private var isTileFocused: Bool

    var body: some View {
        Button(action: {
            onStreamSelected?(stream, nil)
        }) {
            VStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Ondo.surface)
                    CachedImage(
                        url: stream.streamIcon.flatMap { URL(string: $0) },
                        width: iconSize,
                        height: iconSize,
                        cornerRadius: 12,
                        iconName: "tv",
                        loadProfile: imageLoadProfile
                    )
                }
                .frame(width: iconSize, height: iconSize)
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(Ondo.liveRed)
                        .frame(width: 10, height: 10)
                        .padding(8)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Ondo.accentGradient, lineWidth: isTileFocused ? 2.5 : 0)
                }
                .shadow(color: Ondo.accentEnd.opacity(isTileFocused ? 0.55 : 0), radius: 14, y: 4)

                Text(stream.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: width)
                    .foregroundStyle(Ondo.textPrimary)

                if let snapshot = epgSnapshot {
                    EPGNowNextLine(nowNext: snapshot[EPGChannelKey.forXtream(stream)],
                                   width: width, reserveSpace: true)
                }
            }
        }
        .buttonStyle(.plain)
        .focused($isTileFocused)
    }
}

// MARK: - Category Detail View
struct LiveCategoryDetailView: View {
    let playlist: Playlist
    let category: DBCategory

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [LiveStreamWithCategory] = []

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    private var currentStreams: [DBLiveStream] { displayItems.map(\.stream) }

    var body: some View {
        LiveCategoryContent(
            playlist: playlist,
            items: displayItems,
            onStreamSelected: { stream, history in
                let selection = LivePlayerSelection(stream: stream, history: history)
                playerOverlay.present(playlistId: playlist.id) {
                    LivePlayerShell(
                        playlist: playlist,
                        queue: currentStreams,
                        sections: [LiveChannelCategorySection(id: category.id, title: category.name, streams: currentStreams)],
                        initialStream: selection.stream,
                        initialHistory: selection.history,
                        subtitle: category.name
                    )
                }
            }
        )
        .equatable()
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("live.search_placeholder"))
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
        let base = contentStore.liveStreamsByCategoryId[category.id] ?? []
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { displayItems = base; return }
        let result = await Task.detached(priority: .userInitiated) {
            let filtered = base.filter { CatalogTextSearch.matches(search: q, text: $0.stream.name) }
            return CatalogTextSearch.sortLiveByRelevance(filtered, search: q)
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

struct LiveCategoryContent: View, Equatable {
    let playlist: Playlist
    let items: [LiveStreamWithCategory]
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil

    /// Cheap signature compare (ignores the selection closure) so a parent @Published
    /// re-render doesn't force SwiftUI to re-process a huge channel list. Internal
    /// @State updates still invalidate normally.
    static func == (lhs: LiveCategoryContent, rhs: LiveCategoryContent) -> Bool {
        lhs.playlist.id == rhs.playlist.id
            && lhs.items.count == rhs.items.count
            && lhs.items.first?.stream.streamId == rhs.items.first?.stream.streamId
            && lhs.items.last?.stream.streamId == rhs.items.last?.stream.streamId
    }

    @Environment(\.posterMetrics) private var posterMetrics

    @AppStorage(LiveSortOption.storageKey) private var sortOption: LiveSortOption = .defaultOrder
    /// Screen-local toggle filters (catch-up / EPG).
    @State private var filter: LiveStreamFilter = []
    /// Sort/filter output, recomputed off the main thread on input changes.
    @State private var displayItems: [LiveStreamWithCategory] = []
    /// Paginated render count so a huge catalog doesn't build one giant ForEach.
    @State private var visibleCount = Self.pageSize

    private static let pageSize = 90

    /// Cheap O(1) change signal for `items`; avoids O(n) array equality in `.task(id:)`
    /// on every update pass, which froze navigation on huge lists ("All Channels").
    private var itemsToken: Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        hasher.combine(items.first?.stream.streamId)
        hasher.combine(items.last?.stream.streamId)
        return hasher.finalize()
    }

    private var isFilterActive: Bool {
        sortOption != .defaultOrder || !filter.isEmpty
    }

    private func recompute() async {
        let source = items
        let sort = sortOption
        let activeFilter = filter
        let result = await Task.detached(priority: .userInitiated) {
            sort.apply(to: LiveStreamFilter.apply(source, activeFilter))
        }.value
        displayItems = result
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
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(L("list.no_channel"))
                        .foregroundColor(.secondary)
                    Spacer()
                }
            } else {
                let columns = [
                    GridItem(.adaptive(minimum: posterMetrics.liveGridIconSize), spacing: posterMetrics.gridSpacing)
                ]
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        ForEach(Array(displayItems.prefix(visibleCount).enumerated()), id: \.element.stream.streamId) { index, item in
                            LiveStreamCard(
                                playlistId: playlist.id,
                                stream: item.stream,
                                width: posterMetrics.liveGridIconSize,
                                iconSize: posterMetrics.liveGridIconSize,
                                imageLoadProfile: .grid,
                                onStreamSelected: onStreamSelected
                            )
                            .onAppear { if index >= visibleCount - 15 { loadMore() } }
                        }
                    }
                    .padding()

                    if visibleCount < displayItems.count {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                }
            }
        }
        .ondoBackground()
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                sortFilterMenu
            }
        }
        .task(id: itemsToken) { await recompute() }
        .task(id: sortOption) { await recompute() }
        .task(id: filter.rawValue) { await recompute() }
    }

    private var sortFilterMenu: some View {
        Menu {
            Picker(L("sort.title"), selection: $sortOption) {
                ForEach(LiveSortOption.allCases) { option in
                    Label(L(option.titleKey), systemImage: option.systemImage).tag(option)
                }
            }

            Section(L("filter.title")) {
                Button {
                    filter.formSymmetricDifference(.catchup)
                } label: {
                    if filter.contains(.catchup) {
                        Label(L("filter.catchup"), systemImage: "checkmark")
                    } else {
                        Text(L("filter.catchup"))
                    }
                }
                Button {
                    filter.formSymmetricDifference(.hasEPG)
                } label: {
                    if filter.contains(.hasEPG) {
                        Label(L("filter.has_epg"), systemImage: "checkmark")
                    } else {
                        Text(L("filter.has_epg"))
                    }
                }
                if !filter.isEmpty {
                    Button(role: .destructive) {
                        filter = []
                    } label: {
                        Label(L("filter.clear"), systemImage: "xmark.circle")
                    }
                }
            }
        } label: {
            Image(systemName: isFilterActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.body.weight(.semibold))
        }
        .accessibilityLabel(L("sort.title"))
    }

    private func prefetch(_ list: [LiveStreamWithCategory]) {
        let urls = list.prefix(ListImagePrefetch.maxBatch)
            .compactMap { $0.stream.streamIcon }
            .compactMap { URL(string: $0) }
        ListImagePrefetch.start(urls: urls, width: posterMetrics.liveGridIconSize, height: posterMetrics.liveGridIconSize, loadProfile: .grid)
    }
}

// MARK: - All Live (flat, sortable/filterable browse)

/// Flat grid of every channel across categories. Reuses `LiveCategoryContent`, so
/// it inherits the sort menu and catch-up/EPG filters for free.
struct AllLiveView: View {
    let playlist: Playlist

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [LiveStreamWithCategory] = []

    private var currentStreams: [DBLiveStream] { displayItems.map(\.stream) }

    var body: some View {
        LiveCategoryContent(
            playlist: playlist,
            items: displayItems,
            onStreamSelected: { stream, history in
                let all = currentStreams
                playerOverlay.present(playlistId: playlist.id) {
                    LivePlayerShell(
                        playlist: playlist,
                        queue: all,
                        sections: [LiveChannelCategorySection(id: "all", title: L("browse.all_live"), streams: all)],
                        initialStream: stream,
                        initialHistory: history,
                        subtitle: L("browse.all_live")
                    )
                }
            }
        )
        .equatable()
        .navigationTitle(L("browse.all_live"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("live.search_placeholder"))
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
        .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")) { await recompute() }
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
        let source = contentStore.liveStreams
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        // All work off the main thread; the catalog can be very large.
        let result = await Task.detached(priority: .userInitiated) {
            let base = source.filter { !hidden.contains($0.stream.categoryId ?? "") }
            if q.isEmpty { return base }
            let filtered = base.filter { CatalogTextSearch.matches(search: q, text: $0.stream.name) }
            return CatalogTextSearch.sortLiveByRelevance(filtered, search: q)
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

struct LivePlayerSelection: Identifiable {
    let id = UUID()
    let stream: DBLiveStream
    let history: DBWatchHistory?
}

struct LivePlayerShell: View {
    let playlist: Playlist
    let queue: [DBLiveStream]
    let sections: [LiveChannelCategorySection]
    let subtitle: String?
    private let initialStream: DBLiveStream
    private let initialHistory: DBWatchHistory?

    @State private var session: LivePlaybackSession
    @State private var showChannelSidePanel: Bool = false
    @State private var isFavorite = false
    @Environment(\.playerOverlayPresentationID) private var overlayPresentationID

    init(
        playlist: Playlist,
        queue: [DBLiveStream],
        sections: [LiveChannelCategorySection],
        initialStream: DBLiveStream,
        initialHistory: DBWatchHistory?,
        subtitle: String?
    ) {
        self.playlist = playlist
        self.queue = queue
        self.sections = sections
        self.subtitle = subtitle
        self.initialStream = initialStream
        self.initialHistory = initialHistory
        // Sections shell ömrü boyunca değişmez; her body değerlendirmesinde (kanal zap,
        // panel aç/kapa) on binlerce kanalı yeniden map'lemek yerine bir kez kur.
        self.panelSections = sections.map { section in
            ChannelPanelSection(
                id: section.id,
                title: section.title,
                items: section.streams.map { stream in
                    ChannelPanelItem(
                        id: String(stream.streamId),
                        name: stream.name,
                        iconURL: stream.streamIcon.flatMap { URL(string: $0) }
                    )
                }
            )
        }
        let initialURL = PlaybackURLBuilder(playlist: playlist).liveURL(streamId: initialStream.streamId)
        _session = State(initialValue: LivePlaybackSession(
            stream: initialStream,
            url: initialURL,
            resumeTimeMs: initialHistory?.lastTimeMs
        ))
    }

    private var currentIndex: Int? {
        queue.firstIndex(where: { $0.streamId == session.stream.streamId })
    }

    /// Category name of the channel on screen, shown under the title. Derived from the
    /// current stream so it updates on zap, and never echoes the channel name itself.
    private var liveSubtitle: String? {
        if let categoryId = session.stream.categoryId,
           let name = PlaylistContentStore.shared.liveCategories.first(where: { $0.id == categoryId })?.name,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let subtitle, subtitle != session.stream.name { return subtitle }
        return nil
    }

    private let panelSections: [ChannelPanelSection]

    var body: some View {
        if let url = session.url {
            ZStack(alignment: .bottom) {
                PlayerView(
                    url: url,
                    title: session.stream.name,
                    subtitle: liveSubtitle,
                    artworkURL: session.stream.streamIcon.flatMap { URL(string: $0) },
                    isLiveStream: true,
                    playlistId: playlist.id,
                    streamId: String(session.stream.streamId),
                    type: "live",
                    resumeTimeMs: session.resumeTimeMs,
                    epgChannelKey: EPGChannelKey.forXtream(session.stream),
                    canGoToPreviousChannel: (currentIndex ?? 0) > 0,
                    canGoToNextChannel: {
                        guard let index = currentIndex else { return false }
                        return index < queue.count - 1
                    }(),
                    onPreviousChannel: { jump(offset: -1) },
                    onNextChannel: { jump(offset: 1) },
                    channelPanelSections: panelSections,
                    currentChannelPanelItemId: String(session.stream.streamId),
                    onSelectChannelPanelItem: { id in selectPanelItem(id: id) },
                    isLiveChannelSidePanelVisible: showChannelSidePanel,
                    onToggleLiveChannelSidePanel: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showChannelSidePanel.toggle()
                        }
                    },
                    onVideoSurfaceTap: {
                        guard showChannelSidePanel else { return }
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showChannelSidePanel = false
                        }
                    },
                    isFavorite: isFavorite,
                    onToggleFavorite: toggleFavorite
                )

                if showChannelSidePanel, !sections.isEmpty {
                    LiveChannelSidePanel(
                        sections: panelSections,
                        currentItemId: String(session.stream.streamId),
                        onSelectChannel: { id in selectPanelItem(id: id) }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .task(id: "\(playlist.id.uuidString)-\(session.stream.streamId)") {
                await refreshFavorite()
            }
            .onChange(of: overlayPresentationID) { _, _ in
                applyInitialSelectionIfNeeded()
            }
        }
    }

    private func applyInitialSelectionIfNeeded() {
        let targetURL = PlaybackURLBuilder(playlist: playlist).liveURL(streamId: initialStream.streamId)
        let targetResume = initialHistory?.lastTimeMs
        guard session.stream.streamId != initialStream.streamId
                || session.url != targetURL
                || session.resumeTimeMs != targetResume else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            showChannelSidePanel = false
            session = LivePlaybackSession(
                stream: initialStream,
                url: targetURL,
                resumeTimeMs: targetResume
            )
        }
    }

    private func selectPanelItem(id: String) {
        guard let streamId = Int(id) else { return }
        guard let stream = queue.first(where: { $0.streamId == streamId })
            ?? sections.flatMap(\.streams).first(where: { $0.streamId == streamId }) else { return }
        switchTo(stream: stream, resumeTimeMs: nil)
    }

    private func jump(offset: Int) {
        guard let index = currentIndex else { return }
        let target = index + offset
        guard target >= 0, target < queue.count else { return }
        let targetStream = queue[target]
        switchTo(stream: targetStream, resumeTimeMs: nil)
    }

    private func switchTo(stream: DBLiveStream, resumeTimeMs: Int?) {
        let targetURL = PlaybackURLBuilder(playlist: playlist).liveURL(streamId: stream.streamId)
        if session.stream.streamId == stream.streamId, session.url == targetURL {
            return
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            session = LivePlaybackSession(
                stream: stream,
                url: targetURL,
                resumeTimeMs: resumeTimeMs
            )
        }
    }

    private func refreshFavorite() async {
        let streamId = session.stream.streamId
        let value = (try? await AppDatabase.shared.read { db in
            try DBFavorite
                .filter(Column("streamId") == streamId
                    && Column("playlistId") == playlist.id
                    && Column("type") == "live")
                .fetchCount(db) > 0
        }) ?? false
        guard !Task.isCancelled, session.stream.streamId == streamId else { return }
        isFavorite = value
    }

    private func toggleFavorite() {
        let streamId = session.stream.streamId
        let nextValue = !isFavorite
        isFavorite = nextValue
        Task {
            do {
                try await AppDatabase.shared.write { db in
                    if nextValue {
                        try DBFavorite(
                            streamId: streamId, playlistId: playlist.id, type: "live"
                        ).insert(db)
                    } else {
                        try DBFavorite
                            .filter(Column("streamId") == streamId
                                && Column("playlistId") == playlist.id
                                && Column("type") == "live")
                            .deleteAll(db)
                    }
                }
            } catch {
                if session.stream.streamId == streamId { isFavorite.toggle() }
            }
        }
    }
}

struct LivePlaybackSession: Equatable {
    var stream: DBLiveStream
    var url: URL?
    var resumeTimeMs: Int?
}

// MARK: - Ondo channel rows (build 102)

/// Ondo channel rows for the Live TV tab: rounded logo tile on a dark
/// surface, bold channel name, current programme, white progress bar and a
/// "Next: …" line per row. Sort/filter behaviour mirrors `LiveCategoryContent`.
struct OndoLiveChannelList: View {
    let playlist: Playlist
    let items: [LiveStreamWithCategory]
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil

    @AppStorage(LiveSortOption.storageKey) private var sortOption: LiveSortOption = .defaultOrder
    @State private var filter: LiveStreamFilter = []
    @State private var displayItems: [LiveStreamWithCategory] = []
    @State private var visibleCount = Self.pageSize

    private static let pageSize = 90

    private var itemsToken: Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        hasher.combine(items.first?.stream.streamId)
        hasher.combine(items.last?.stream.streamId)
        return hasher.finalize()
    }

    private var isFilterActive: Bool {
        sortOption != .defaultOrder || !filter.isEmpty
    }

    private func recompute() async {
        let source = items
        let sort = sortOption
        let activeFilter = filter
        let result = await Task.detached(priority: .userInitiated) {
            sort.apply(to: LiveStreamFilter.apply(source, activeFilter))
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
        visibleCount = min(Self.pageSize, result.count)
    }

    private func loadMore() {
        guard visibleCount < displayItems.count else { return }
        visibleCount = min(visibleCount + Self.pageSize, displayItems.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    Picker(L("sort.title"), selection: $sortOption) {
                        ForEach(LiveSortOption.allCases) { option in
                            Label(L(option.titleKey), systemImage: option.systemImage).tag(option)
                        }
                    }
                    Section(L("filter.title")) {
                        Button {
                            filter.formSymmetricDifference(.catchup)
                        } label: {
                            if filter.contains(.catchup) {
                                Label(L("filter.catchup"), systemImage: "checkmark")
                            } else {
                                Text(L("filter.catchup"))
                            }
                        }
                        Button {
                            filter.formSymmetricDifference(.hasEPG)
                        } label: {
                            if filter.contains(.hasEPG) {
                                Label(L("filter.has_epg"), systemImage: "checkmark")
                            } else {
                                Text(L("filter.has_epg"))
                            }
                        }
                        if !filter.isEmpty {
                            Button(role: .destructive) {
                                filter = []
                            } label: {
                                Label(L("filter.clear"), systemImage: "xmark.circle")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(L(sortOption.titleKey))
                            .font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(isFilterActive ? Ondo.textPrimary : Ondo.textSecondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            if displayItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(L("list.no_channel"))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayItems.prefix(visibleCount).enumerated()), id: \.element.stream.streamId) { index, item in
                            OndoLiveChannelRow(
                                stream: item.stream
                            ) { stream in
                                onStreamSelected?(stream, nil)
                            }
                            .onAppear { if index >= visibleCount - 15 { loadMore() } }
                        }

                        if visibleCount < displayItems.count {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                        }

                        Text(L("noir.showing_format", min(visibleCount, displayItems.count), displayItems.count))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Ondo.textTertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 16)
                    }
                }
            }
        }
        .task(id: itemsToken) { await recompute() }
        .task(id: sortOption) { await recompute() }
        .task(id: filter.rawValue) { await recompute() }
    }
}

struct OndoLiveChannelRow: View {
    let stream: DBLiveStream
    var onSelect: ((DBLiveStream) -> Void)? = nil

    @Environment(\.epgSnapshot) private var epgSnapshot
    @FocusState private var isRowFocused: Bool

    private var nowNext: EPGNowNext? {
        epgSnapshot?[EPGChannelKey.forXtream(stream)] ?? nil
    }

    var body: some View {
        Button {
            onSelect?(stream)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: Ondo.tileRadius, style: .continuous)
                        .fill(Ondo.surfaceRaised)
                    CachedImage(
                        url: stream.streamIcon.flatMap { URL(string: $0) },
                        width: 42,
                        height: 42,
                        cornerRadius: 9,
                        iconName: "tv",
                        loadProfile: .grid
                    )
                }
                .frame(width: 58, height: 58)
                .overlay(alignment: .topTrailing) {
                    if nowNext?.now != nil {
                        Circle()
                            .fill(Ondo.liveRed)
                            .frame(width: 9, height: 9)
                            .padding(5)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(stream.name)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Ondo.textPrimary)
                        .lineLimit(1)
                    if let now = nowNext?.now {
                        HStack(spacing: 5) {
                            Text(now.title)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Ondo.textPrimary)
                                .lineLimit(1)
                            Text("· \(EPGTimeFormat.time(now.start))")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Ondo.textTertiary)
                        }
                        if let fraction = now.progress(at: Date()) {
                            OndoProgressBar(fraction: fraction)
                                .padding(.top, 3)
                        }
                        if let next = nowNext?.next {
                            Text("\(L("noir.next_format", next.title)) · \(EPGTimeFormat.time(next.start))")
                                .font(.system(size: 12))
                                .foregroundStyle(Ondo.textTertiary)
                                .lineLimit(1)
                                .padding(.top, 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if nowNext?.now != nil {
                    OndoLiveBadge()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Ondo.surface, in: RoundedRectangle(cornerRadius: Ondo.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Ondo.cardRadius, style: .continuous)
                    .strokeBorder(Ondo.accentGradient, lineWidth: isRowFocused ? 2 : 0)
            }
            .shadow(color: Ondo.accentEnd.opacity(isRowFocused ? 0.45 : 0), radius: 12, y: 4)
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isRowFocused)
    }
}
