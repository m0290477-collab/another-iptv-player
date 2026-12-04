import SwiftUI

/// Grup (group-title) başlıklı yatay raflar. Xtream Canlı TV görünümü ile aynı desen.
struct M3UChannelsView: View {
    static let hiddenCategoryType = "m3u"

    let playlist: Playlist
    @ObservedObject private var store = M3UContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var isSearchActive = false

    /// Arama sonrası filtrelenmiş gruplar.
    @State private var displayGroups: [String] = []
    @State private var displayChannelsByGroup: [String: [DBM3UChannel]] = [:]

    /// Kategori atlama: picker sheet açık mı, ve en son talep edilen grup (scrollTo için).
    @State private var showingCategoryPicker = false
    @State private var pendingScrollTarget: String? = nil

    /// Shelf listesinde gösterilecek gruplar (gizlenenler çıkarılır). Picker tüm grupları görür.
    private var visibleShelfGroups: [String] {
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: Self.hiddenCategoryType)
        return displayGroups.filter { !hidden.contains($0) }
    }

    /// Ondo rail selection: nil = all groups.
    @State private var selectedGroup: String? = nil
    @State private var visibleCount = 90

    private var displayedChannels: [DBM3UChannel] {
        if let group = selectedGroup, visibleShelfGroups.contains(group) {
            return displayChannelsByGroup[group] ?? []
        }
        return visibleShelfGroups.flatMap { displayChannelsByGroup[$0] ?? [] }
    }

    var body: some View {
        Group {
            if store.isLoading && store.channels.isEmpty {
                VStack(spacing: 16) {
                    ProgressView().scaleEffect(1.2)
                    Text(L("m3u.loading"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.channels.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tv.slash")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(L("m3u.empty.no_channel"))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleShelfGroups.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(L("list.no_result"))
                        .foregroundColor(.secondary)
                    Spacer()
                }
            } else {
                channelsLayout
            }
        }
        .ondoBackground()
        .ondoTabClearance()
        .searchable(text: $searchText, isPresented: $isSearchActive, prompt: L("m3u.search_placeholder"))
        .onChange(of: searchText) { _, new in
            debounceTask?.cancel()
            // Boş aramaya geçişte debounce bekletme yok — tam listeyi anında göster.
            let trimmed = new.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                debouncedQuery = ""
                applyFull()
                return
            }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = new }
            }
        }
        .onChange(of: isSearchActive) { _, active in
            if !active {
                debounceTask?.cancel()
                searchText = ""
                debouncedQuery = ""
                applyFull()
            }
        }
        .task(id: debouncedQuery) { await recomputeFilter() }
        .onChange(of: store.channels) { _, _ in
            // Store güncellendikçe mevcut aramayı yeniden uygula (boşsa tam liste).
            Task { await recomputeFilter() }
        }
        .onAppear { applyFull() }
    }

    /// Tam liste görüntüsüne anında dön (debounce atla).
    private func applyFull() {
        guard playlist.id == store.activePlaylistId else { return }
        displayGroups = store.groupNames
        displayChannelsByGroup = store.channelsByGroup
    }

    private var channelsLayout: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    OndoPageTitle(title: L("dashboard.live"))
                    Text(L("noir.channels_on_air_format", store.channels.count))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Ondo.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                NavigationLink {
                    M3UFavoritesView(playlist: playlist)
                } label: {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Ondo.textPrimary)
                        .frame(width: 42, height: 42)
                        .background(Ondo.surfaceRaised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("favorites.title"))
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            Button {
                isSearchActive = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Ondo.textTertiary)
                    Text(L("m3u.search_placeholder"))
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
                    items: [(id: "all", title: L("search.all"))] + visibleShelfGroups.map {
                        (id: $0, title: M3UContentStore.displayName(forGroup: $0))
                    },
                    selection: Binding(
                        get: { selectedGroup ?? "all" },
                        set: { selectedGroup = $0 == "all" ? nil : $0 }
                    )
                )
                .padding(.top, 14)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(displayedChannels.prefix(visibleCount).enumerated()), id: \.element.id) { index, channel in
                        OndoM3UChannelRow(channel: channel) { ch in
                            present(ch, queue: displayedChannels)
                        }
                        .onAppear {
                            if index >= visibleCount - 15 {
                                visibleCount = min(visibleCount + 90, displayedChannels.count)
                            }
                        }
                    }

                    if visibleCount < displayedChannels.count {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }

                    Text(L("noir.showing_format", min(visibleCount, displayedChannels.count), displayedChannels.count))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Ondo.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 16)
                }
            }
            .refreshable {
                // Bağımsız Task: refreshable iptali isteklere yayılmasın (bkz. LiveStreamsView).
                let work = Task { await refreshCatalog() }
                await work.value
            }
        }
    }

    /// Pull-to-refresh: URL tabanlı playlist'te tam yeniden indirme + import (ayarlardaki
    /// yenilemeyle aynı yol); yerel dosyalı playlist'te yalnızca DB'den yeniden yükleme
    /// (dosya yeniden seçilmeden içerik değişemez).
    private func refreshCatalog() async {
        let url = playlist.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            await store.reloadIfActive(playlist: playlist)
            return
        }
        do {
            let content = try await M3UService().fetchRemote(urlString: url)
            let parsed = try await M3UParser.parseAsync(content)
            try await M3UImporter.replace(
                playlist: playlist,
                channels: parsed.channels,
                epgURL: parsed.epgURL
            )
            await store.reloadIfActive(playlist: playlist)
        } catch {
            // Store'un hata alanına yaz; başarısız yenileme mevcut içeriği bozmaz.
            store.loadError = error.localizedDescription
        }
    }

    // MARK: - Filter

    private func recomputeFilter() async {
        guard playlist.id == store.activePlaylistId else {
            displayGroups = []; displayChannelsByGroup = [:]; return
        }
        let groups = store.groupNames
        let byGroup = store.channelsByGroup
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)

        if q.isEmpty {
            displayGroups = groups
            displayChannelsByGroup = byGroup
            return
        }

        let result = await Task.detached(priority: .userInitiated) {
            var outGroups: [String] = []
            var outBy: [String: [DBM3UChannel]] = [:]
            for g in groups {
                let groupMatch = CatalogTextSearch.matches(search: q, text: g)
                let items = byGroup[g] ?? []
                let filtered = groupMatch ? items : items.filter { CatalogTextSearch.matches(search: q, text: $0.name) }
                if groupMatch || !filtered.isEmpty {
                    outGroups.append(g)
                    outBy[g] = filtered
                }
            }
            return (outGroups, outBy)
        }.value

        guard !Task.isCancelled else { return }
        displayGroups = result.0
        displayChannelsByGroup = result.1
    }

    // MARK: - Playback

    private func present(_ channel: DBM3UChannel) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { return }
        let queue = queueForChannel(channel)
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: queue
            )
        }
    }

    private func present(_ channel: DBM3UChannel, queue: [DBM3UChannel]) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { return }
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: queue
            )
        }
    }

    /// Prev/next için aynı grubun kanal listesini queue olarak kullan.
    /// Anahtar, store'un grupladığı KANONİK etiket olmalı — L() ile localize edilmiş
    /// etiket store anahtarıyla eşleşmez ve queue tek kanala düşer (prev/next ölür).
    private func queueForChannel(_ channel: DBM3UChannel) -> [DBM3UChannel] {
        let key = channel.groupTitle?.trimmingCharacters(in: .whitespaces).nonEmptyOrNil
            ?? M3UContentStore.ungroupedLabel
        return displayChannelsByGroup[key] ?? [channel]
    }

    /// Continue Watching row'undan gelen kaydı oynatır. Kanal reimport sonrası kaybolmuşsa alert.
    private func presentHistoryItem(_ item: DBWatchHistory) {
        guard let channel = store.channels.first(where: { $0.id == item.streamId }) else {
            // Kanal silinmiş olabilir (playlist'ten kalktı). Sessizce yut, Continue row
            // bir sonraki refresh'te güncellenecek.
            return
        }
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { return }
        let queue = queueForChannel(channel)
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: queue,
                resumeTimeMs: item.type == "live" ? nil : item.lastTimeMs
            )
        }
    }
}

private extension String {
    var nonEmptyOrNil: String? { isEmpty ? nil : self }
}

// MARK: - Group shelf (horizontal preview)

private enum M3UShelf {
    /// Kart göründüğünde kaç sonraki logoyu önden yükleyelim.
    static let lookAhead = 10
    /// İlk açılışta kullanıcı kaydırmadan önce görünür pencere için hazırlık.
    static let initialWarmup = 6
}

struct M3UGroupShelfRow: View, Equatable {
    let playlist: Playlist
    let group: String
    let items: [DBM3UChannel]
    var onChannelSelected: ((DBM3UChannel) -> Void)? = nil

    static func == (lhs: M3UGroupShelfRow, rhs: M3UGroupShelfRow) -> Bool {
        lhs.playlist.id == rhs.playlist.id &&
        lhs.group == rhs.group &&
        lhs.items == rhs.items
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink {
                M3UGroupDetailView(playlist: playlist, group: group)
            } label: {
                HStack(alignment: .center, spacing: 9) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Ondo.accentGradient)
                        .frame(width: 4, height: 21)
                    Text(M3UContentStore.displayName(forGroup: group))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(Ondo.textPrimary)
                        .lineLimit(1)
                    Text("\(items.count)")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(Ondo.gold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Ondo.surfaceRaised, in: Capsule())
                        .monospacedDigit()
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
                Text(L("live.empty.no_channel_in_category"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, channel in
                            M3UChannelCard(
                                channel: channel,
                                width: posterMetrics.liveShelfLabelWidth,
                                iconSize: posterMetrics.liveShelfIcon,
                                imageLoadProfile: .shelf,
                                onChannelSelected: onChannelSelected
                            )
                            .onAppear { prefetchAhead(from: index) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onAppear {
                    // Sadece başlangıçta görünür pencereyi ısıt; gerisi scroll'da yüklenir.
                    prefetchAhead(from: -1, count: M3UShelf.initialWarmup)
                }
            }
        }
        .padding(.vertical, 6)
    }

    /// `index` kartı görünür olduğunda `index+1 ..< index+1+count` aralığını prefetch eder.
    /// Nuke memory cache zaten dedupe ettiği için çakışan çağrılar ucuz.
    private func prefetchAhead(from index: Int, count: Int = M3UShelf.lookAhead) {
        let start = max(0, index + 1)
        let end = min(items.count, start + count)
        guard start < end else { return }
        let urls = items[start..<end]
            .compactMap { $0.tvgLogo }
            .compactMap { URL(string: $0) }
        guard !urls.isEmpty else { return }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.liveShelfIcon,
            height: posterMetrics.liveShelfIcon,
            loadProfile: .shelf
        )
    }
}

// MARK: - Channel card

struct M3UChannelCard: View {
    let channel: DBM3UChannel
    var width: CGFloat = 120
    var iconSize: CGFloat = 120
    var imageLoadProfile: ImageLoadProfile = .standard
    var onChannelSelected: ((DBM3UChannel) -> Void)? = nil

    @Environment(\.epgSnapshot) private var epgSnapshot
    @FocusState private var isTileFocused: Bool

    var body: some View {
        Button {
            onChannelSelected?(channel)
        } label: {
            VStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Ondo.surface)
                    CachedImage(
                        url: channel.tvgLogo.flatMap { URL(string: $0) },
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

                Text(channel.name)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: width)
                    .foregroundStyle(Ondo.textPrimary)

                if let snapshot = epgSnapshot {
                    EPGNowNextLine(nowNext: snapshot[EPGChannelKey.forM3U(channel)],
                                   width: width, reserveSpace: true)
                }
            }
        }
        .buttonStyle(.plain)
        .focused($isTileFocused)
        .contextMenu {
            // Store'u @ObservedObject ile gözlemek, tek bir favori değişiminde lazy
            // stack'in yaşattığı BİNLERCE kartı yeniden render ediyordu. Favori durumu
            // yalnız burada gerekli; menü her açılışta yeniden kurulduğundan anlık
            // okumak yeterli.
            let isFavorite = M3UFavoriteStore.shared.isFavorite(channelId: channel.id)
            Button {
                Task { await M3UFavoriteStore.shared.toggle(channel: channel) }
            } label: {
                Label(isFavorite ? L("favorites.remove") : L("favorites.add"),
                      systemImage: isFavorite ? "star.slash" : "star")
            }
            // Sadece VOD-tipi kanallar (mp4/mkv/... veya /vod/, /movie/ path'i) indirilebilir.
            // Live HLS/TS akışları tek-dosyalı download'a uygun değil.
            if let url = M3UParser.sanitizedURL(from: channel.url) {
                let cls = M3UStreamClassifier.classify(url: url, groupTitle: channel.groupTitle)
                if !cls.isLive {
                    M3UDownloadMenuItems(
                        id: DownloadManager.idFor(m3uChannel: channel.playlistId, channelId: channel.id),
                        playlistId: channel.playlistId,
                        streamId: channel.id,
                        title: channel.name,
                        secondaryTitle: channel.groupTitle,
                        imageURL: channel.tvgLogo,
                        remoteURL: url,
                        containerExtension: cls.containerExtension
                    )
                }
            }
        }
    }
}

// MARK: - Group detail (grid)

struct M3UGroupDetailView: View {
    let playlist: Playlist
    let group: String

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [DBM3UChannel] = []

    @ObservedObject private var store = M3UContentStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    var body: some View {
        M3UGroupGridContent(
            items: displayItems,
            onChannelSelected: { channel in
                present(channel)
            }
        )
        .navigationTitle(M3UContentStore.displayName(forGroup: group))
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
        .onChange(of: store.channels) { _, _ in Task { await recomputeItems() } }
    }

    private func recomputeItems() async {
        guard playlist.id == store.activePlaylistId else { displayItems = []; return }
        let base = store.channelsByGroup[group] ?? []
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { displayItems = base; return }
        let result = await Task.detached(priority: .userInitiated) {
            base.filter { CatalogTextSearch.matches(search: q, text: $0.name) }
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }

    private func present(_ channel: DBM3UChannel) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { return }
        // Bu detay ekranında queue = bu grubun tüm kanalları (arama varsa filtrelenmiş).
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: displayItems
            )
        }
    }
}

struct M3UGroupGridContent: View {
    let items: [DBM3UChannel]
    var onChannelSelected: ((DBM3UChannel) -> Void)? = nil

    @Environment(\.posterMetrics) private var posterMetrics

    /// Grid kartı göründükçe bir sonraki satır/pencereyi önden indir.
    private func prefetchAhead(from index: Int, count: Int = 16) {
        let start = max(0, index + 1)
        let end = min(items.count, start + count)
        guard start < end else { return }
        let urls = items[start..<end]
            .compactMap { $0.tvgLogo }
            .compactMap { URL(string: $0) }
        guard !urls.isEmpty else { return }
        ListImagePrefetch.start(urls: urls, width: posterMetrics.liveGridIconSize, height: posterMetrics.liveGridIconSize, loadProfile: .grid)
    }

    var body: some View {
        Group {
            if items.isEmpty {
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
                    GridItem(.adaptive(minimum: posterMetrics.liveGridIconSize),
                             spacing: posterMetrics.gridSpacing)
                ]
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, channel in
                            M3UChannelCard(
                                channel: channel,
                                width: posterMetrics.liveGridIconSize,
                                iconSize: posterMetrics.liveGridIconSize,
                                imageLoadProfile: .grid,
                                onChannelSelected: onChannelSelected
                            )
                            .onAppear { prefetchAhead(from: index) }
                        }
                    }
                    .padding()
                }
            }
        }
        .ondoBackground()
    }
}

// MARK: - Player shell

/// M3U oynatma — canlı kanalda önceki/sonraki kanal, VOD'da tek oynatım (prev/next gizli).
/// Queue genellikle mevcut grubun kanal listesidir; boş bırakılırsa navigation pasif.
/// `resumeTimeMs` sadece ilk kanal açılırken kullanılır (Continue Watching girişleri için).
struct M3UPlayerShell: View {
    let playlist: Playlist
    let initialResumeMs: Int?
    private let initialChannel: DBM3UChannel
    private let initialQueue: [DBM3UChannel]
    /// Panelden başka bir kategoriye geçiş yapıldığında queue yeniden üretildiği için `@State`.
    @State private var queue: [DBM3UChannel]
    /// Playlist'in tüm canlı kanallarından (store yüklüyse) veya queue'dan (fallback) türetilen panel modeli.
    /// `.task(id:)` içinde, off-main hesaplanıp cache'lenir — body her render olduğunda yeniden üretilmez.
    @State private var livePanelSections: [ChannelPanelSection] = []
    @State private var currentIndex: Int
    @State private var resumeTimeMs: Int?
    @State private var showChannelSidePanel: Bool = false
    @Environment(\.playerOverlayPresentationID) private var overlayPresentationID
    @ObservedObject private var favorites = M3UFavoriteStore.shared
    @ObservedObject private var m3uStore = M3UContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared

    init(
        playlist: Playlist,
        channel: DBM3UChannel,
        queue: [DBM3UChannel] = [],
        resumeTimeMs: Int? = nil
    ) {
        self.playlist = playlist
        self.initialResumeMs = resumeTimeMs
        self.initialChannel = channel
        let resolvedQueue: [DBM3UChannel]
        let resolvedIndex: Int
        if let idx = queue.firstIndex(where: { $0.id == channel.id }) {
            resolvedQueue = queue
            resolvedIndex = idx
        } else {
            resolvedQueue = [channel]
            resolvedIndex = 0
        }
        self.initialQueue = resolvedQueue
        _queue = State(initialValue: resolvedQueue)
        _currentIndex = State(initialValue: resolvedIndex)
        _resumeTimeMs = State(initialValue: resumeTimeMs)
    }

    private var channel: DBM3UChannel { queue[currentIndex] }

    var body: some View {
        if let url = M3UParser.sanitizedURL(from: channel.url) {
            let classification = M3UStreamClassifier.classify(url: url, groupTitle: channel.groupTitle)
            let activeChannel = channel
            // Queue tek elemansa prev/next anlamsız; aksi hâlde live (showLiveChannelSkip) ve
            // VOD (showVODQueueSkip) için callback'leri ikisi de açık bırakılır. PlayerView
            // `type` + `isLive` kombinasyonundan hangi UI'ı göstereceğine karar veriyor.
            let hasQueueNav = queue.count > 1
            let panelSections = classification.isLive ? livePanelSections : []
            ZStack(alignment: .bottom) {
                PlayerView(
                    url: url,
                    title: activeChannel.name,
                    subtitle: activeChannel.groupTitle,
                    artworkURL: activeChannel.tvgLogo.flatMap { URL(string: $0) },
                    isLiveStream: classification.isLive,
                    playlistId: playlist.id,
                    streamId: activeChannel.id,
                    type: classification.playbackType,
                    resumeTimeMs: resumeTimeMs,
                    containerExtension: classification.containerExtension,
                    userAgent: activeChannel.userAgent,
                    epgChannelKey: classification.isLive ? EPGChannelKey.forM3U(activeChannel) : nil,
                    canGoToPreviousChannel: hasQueueNav && currentIndex > 0,
                    canGoToNextChannel: hasQueueNav && currentIndex < queue.count - 1,
                    onPreviousChannel: hasQueueNav ? { jump(offset: -1) } : nil,
                    onNextChannel: hasQueueNav ? { jump(offset: 1) } : nil,
                    channelPanelSections: panelSections,
                    currentChannelPanelItemId: activeChannel.id,
                    onSelectChannelPanelItem: { id in selectPanelItem(id: id) },
                    isLiveChannelSidePanelVisible: showChannelSidePanel,
                    onToggleLiveChannelSidePanel: panelSections.isEmpty ? nil : {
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
                    isFavorite: favorites.isFavorite(channelId: activeChannel.id),
                    onToggleFavorite: {
                        Task { await favorites.toggle(channel: activeChannel) }
                    }
                )

                if showChannelSidePanel, !panelSections.isEmpty {
                    LiveChannelSidePanel(
                        sections: panelSections,
                        currentItemId: activeChannel.id,
                        onSelectChannel: { id in selectPanelItem(id: id) }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .task(id: panelSectionsCacheKey) { await recomputeLivePanelSections() }
            .onChange(of: overlayPresentationID) { _, _ in
                applyInitialSelectionIfNeeded()
            }
        }
    }

    private func applyInitialSelectionIfNeeded() {
        guard channel.id != initialChannel.id
                || queue.map(\.id) != initialQueue.map(\.id)
                || resumeTimeMs != initialResumeMs else { return }
        guard let targetIndex = initialQueue.firstIndex(where: { $0.id == initialChannel.id }) else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            showChannelSidePanel = false
            queue = initialQueue
            currentIndex = targetIndex
            resumeTimeMs = initialResumeMs
        }
    }

    /// Store'daki playlist id, grup sayısı ve gizli kategori sürümü değiştiğinde `.task(id:)`
    /// yeniden tetiklensin diye birleşik anahtar.
    private var panelSectionsCacheKey: String {
        "\(m3uStore.activePlaylistId?.uuidString ?? "none")-\(m3uStore.groupNames.count)-\(playlist.id.uuidString)-\(hiddenStore.version)"
    }

    private func recomputeLivePanelSections() async {
        let useStore = m3uStore.activePlaylistId == playlist.id && !m3uStore.groupNames.isEmpty
        let snapshotNames = useStore ? m3uStore.groupNames : []
        let snapshotByGroup = useStore ? m3uStore.channelsByGroup : [:]
        let snapshotQueue = useStore ? [] : queue
        // Store anahtarlarıyla ve hidden-category id'leriyle tutarlı kalması için
        // kanonik etiket; başlıklar render sırasında displayName ile localize edilir.
        let ungroupedLabel = M3UContentStore.ungroupedLabel
        let hiddenIds = hiddenStore.hiddenIds(playlistId: playlist.id, type: M3UChannelsView.hiddenCategoryType)

        let result = await Task.detached(priority: .userInitiated) { () -> [ChannelPanelSection] in
            let raw: [ChannelPanelSection]
            if !snapshotNames.isEmpty {
                raw = Self.buildLivePanelSectionsFromStore(names: snapshotNames, byGroup: snapshotByGroup)
            } else {
                raw = Self.buildLivePanelSections(queue: snapshotQueue, ungroupedLabel: ungroupedLabel)
            }
            return raw.filter { !hiddenIds.contains($0.id) }
        }.value

        guard !Task.isCancelled else { return }
        livePanelSections = result
    }

    private func jump(offset: Int) {
        let target = currentIndex + offset
        guard target >= 0, target < queue.count else { return }
        currentIndex = target
        resumeTimeMs = nil
    }

    private func selectPanelItem(id: String) {
        if let idx = queue.firstIndex(where: { $0.id == id }) {
            currentIndex = idx
            resumeTimeMs = nil
            return
        }
        // Farklı kategoriden seçim yapıldı — queue'yu o kategorinin kanallarından yeniden üret.
        guard let section = livePanelSections.first(where: { section in
            section.items.contains(where: { $0.id == id })
        }) else { return }
        let channelsById = Dictionary(uniqueKeysWithValues: m3uStore.channels.map { ($0.id, $0) })
        let newQueue = section.items.compactMap { channelsById[$0.id] }
        guard let newIdx = newQueue.firstIndex(where: { $0.id == id }) else { return }
        queue = newQueue
        currentIndex = newIdx
        resumeTimeMs = nil
    }

    nonisolated private static func buildLivePanelSections(queue: [DBM3UChannel], ungroupedLabel: String) -> [ChannelPanelSection] {
        var groupOrder: [String] = []
        var groups: [String: [DBM3UChannel]] = [:]
        for channel in queue {
            guard let url = M3UParser.sanitizedURL(from: channel.url) else { continue }
            let classification = M3UStreamClassifier.classify(url: url, groupTitle: channel.groupTitle)
            guard classification.isLive else { continue }
            let raw = channel.groupTitle?.trimmingCharacters(in: .whitespaces)
            let key = (raw?.isEmpty == false ? raw! : ungroupedLabel)
            if groups[key] == nil {
                groupOrder.append(key)
                groups[key] = []
            }
            groups[key]?.append(channel)
        }
        return groupOrder.map { key in
            ChannelPanelSection(
                id: key,
                title: M3UContentStore.displayName(forGroup: key),
                items: (groups[key] ?? []).map { ch in
                    ChannelPanelItem(
                        id: ch.id,
                        name: ch.name,
                        iconURL: ch.tvgLogo.flatMap { URL(string: $0) }
                    )
                }
            )
        }
    }

    /// Store zaten playlist'i gruplamış; her kategori için sadece canlı kanalları filtrelemek yeterli.
    nonisolated private static func buildLivePanelSectionsFromStore(
        names: [String],
        byGroup: [String: [DBM3UChannel]]
    ) -> [ChannelPanelSection] {
        var result: [ChannelPanelSection] = []
        result.reserveCapacity(names.count)
        for name in names {
            let groupChannels = byGroup[name] ?? []
            var items: [ChannelPanelItem] = []
            items.reserveCapacity(groupChannels.count)
            for ch in groupChannels {
                guard let url = M3UParser.sanitizedURL(from: ch.url) else { continue }
                let classification = M3UStreamClassifier.classify(url: url, groupTitle: ch.groupTitle)
                guard classification.isLive else { continue }
                items.append(
                    ChannelPanelItem(
                        id: ch.id,
                        name: ch.name,
                        iconURL: ch.tvgLogo.flatMap { URL(string: $0) }
                    )
                )
            }
            if !items.isEmpty {
                result.append(ChannelPanelSection(id: name, title: M3UContentStore.displayName(forGroup: name), items: items))
            }
        }
        return result
    }
}

/// M3U kanallarının canlı yayın mı yoksa VOD (film/dizi) mu olduğunu tespit eder.
/// Seek bar, resume, control-center davranışları buna bağlı.
enum M3UStreamClassifier {
    struct Classification {
        /// `PlayerView.isLiveStream`'e verilir — false ise seek bar görünür, resume çalışır.
        let isLive: Bool
        /// `PlayerView.type` — watch history için ("live" | "vod").
        let playbackType: String
        /// URL'de belirgin bir dosya uzantısı varsa (mp4/mkv/...) player'a bilgi olarak iletilir.
        let containerExtension: String?
    }

    /// VOD göstergeleri: dosya uzantıları ve Xtream tarzı yollar.
    nonisolated private static let vodExtensions: Set<String> = ["mp4", "mkv", "avi", "mov", "webm", "flv", "m4v", "wmv", "3gp"]
    nonisolated private static let vodPathHints: [String] = ["/movie/", "/movies/", "/series/", "/vod/", "/films/", "/film/"]

    nonisolated static func classify(url: URL, groupTitle: String?) -> Classification {
        let path = url.path.lowercased()
        let ext = url.pathExtension.lowercased()

        if vodPathHints.contains(where: path.contains) {
            return Classification(isLive: false, playbackType: "vod", containerExtension: ext.isEmpty ? nil : ext)
        }
        if vodExtensions.contains(ext) {
            return Classification(isLive: false, playbackType: "vod", containerExtension: ext)
        }
        // Bilinen live indikatörleri veya uzantısız Xtream-style: canlı varsay.
        return Classification(isLive: true, playbackType: "live", containerExtension: ext.isEmpty ? nil : ext)
    }
}

// MARK: - Ondo M3U channel row (build 102)

struct OndoM3UChannelRow: View {
    let channel: DBM3UChannel
    var onSelect: ((DBM3UChannel) -> Void)? = nil

    @Environment(\.epgSnapshot) private var epgSnapshot
    @FocusState private var isRowFocused: Bool

    private var nowNext: EPGNowNext? {
        epgSnapshot?[EPGChannelKey.forM3U(channel)] ?? nil
    }

    var body: some View {
        Button {
            onSelect?(channel)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: Ondo.tileRadius, style: .continuous)
                        .fill(Ondo.surfaceRaised)
                    CachedImage(
                        url: channel.tvgLogo.flatMap { URL(string: $0) },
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
                    Text(channel.name)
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
        .contextMenu {
            let isFavorite = M3UFavoriteStore.shared.isFavorite(channelId: channel.id)
            Button {
                Task { await M3UFavoriteStore.shared.toggle(channel: channel) }
            } label: {
                Label(isFavorite ? L("favorites.remove") : L("favorites.add"),
                      systemImage: isFavorite ? "star.slash" : "star")
            }
        }
    }
}
