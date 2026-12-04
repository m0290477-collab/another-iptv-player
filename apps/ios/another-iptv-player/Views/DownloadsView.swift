import SwiftUI
import GRDB
import GRDBQuery

/// İndirilen ve indirilmekte olan içerikleri listeler. Tamamlananlarda tıklayınca local dosyadan oynatır.
struct DownloadsView: View {
    let playlist: Playlist

    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @ObservedObject private var manager = DownloadManager.shared
    @Query<AllDownloadsRequest> private var items: [DBDownloadedItem]
    @State private var searchText: String = ""
    @State private var debouncedQuery: String = ""
    @State private var isSearchActive: Bool = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var pendingMovieDetail: DBVODStream?
    @State private var pendingSeriesDetail: DBSeries?
    /// "Tamamlandı" görünen ama dosyası diskte olmayan kayıt (cihaz geri yükleme sonrası
    /// tipik durum — Downloads klasörü yedeğe girmez). Alert ile yeniden indirme önerilir.
    @State private var missingFileItem: DBDownloadedItem?
    /// Noir filter tabs (mockup 10): all / movies / series.
    @State private var typeFilter: String = "all"
    @State private var storageUsedBytes: Int64 = 0
    @State private var storageTotalBytes: Int64 = 0

    init(playlist: Playlist) {
        self.playlist = playlist
        _items = Query(AllDownloadsRequest(playlistId: playlist.id), in: \.appDatabase)
    }

    private func matchesTypeFilter(_ item: DBDownloadedItem) -> Bool {
        switch typeFilter {
        case "vod": return item.type == "vod"
        case "episode": return item.type == "episode"
        default: return true
        }
    }

    private var filteredItems: [DBDownloadedItem] {
        let q = debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { item in
            CatalogTextSearch.matches(search: q, text: item.title)
                || CatalogTextSearch.matches(search: q, text: item.secondaryTitle ?? "")
        }
    }

    private var inProgress: [DBDownloadedItem] { filteredItems.filter { $0.downloadStatus == .downloading && matchesTypeFilter($0) } }
    /// Kuyruk `createdAt` artan sırayla gösterilir — sıradaki (en eski) en üstte.
    /// `AllDownloadsRequest` varsayılan olarak desc döner, burada özellikle ters çeviriyoruz.
    private var queued: [DBDownloadedItem] {
        filteredItems
            .filter { $0.downloadStatus == .queued && matchesTypeFilter($0) }
            .sorted { $0.createdAt < $1.createdAt }
    }
    private var completed: [DBDownloadedItem] { filteredItems.filter { $0.downloadStatus == .completed } }
    private var failed: [DBDownloadedItem] { filteredItems.filter { $0.downloadStatus == .failed && matchesTypeFilter($0) } }

    private var completedMovies: [DBDownloadedItem] {
        completed.filter { $0.type == "vod" }
    }

    /// Tamamlanan bölümleri seri bazlı gruplar. Anahtar seriesId + secondaryTitle pair'i,
    /// böylece seriesId nil ise ada göre gruplayabiliriz.
    private var completedEpisodeGroups: [(title: String, episodes: [DBDownloadedItem])] {
        let episodes = completed.filter { $0.type == "episode" }
        let grouped = Dictionary(grouping: episodes) { $0.secondaryTitle ?? $0.seriesId ?? "-" }
        return grouped
            .map { (key, items) in
                let sorted = items.sorted { lhs, rhs in
                    let ls = lhs.seasonNumber ?? 0, rs = rhs.seasonNumber ?? 0
                    if ls != rs { return ls < rs }
                    return (lhs.episodeNumber ?? 0) < (rhs.episodeNumber ?? 0)
                }
                return (key, sorted)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        Group {
            if items.isEmpty {
                ContentUnavailableView(
                    L("download.empty.title"),
                    systemImage: "arrow.down.circle",
                    description: Text(L("download.empty.message"))
                )
            } else if filteredItems.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                VStack(spacing: 0) {
                    storageHeader
                    filterTabs
                    List {
                    if !inProgress.isEmpty {
                        Section(L("download.status.downloading")) {
                            ForEach(inProgress) { item in
                                actionableRow(item)
                            }
                        }
                    }
                    if !queued.isEmpty {
                        Section(L("download.status.queued")) {
                            ForEach(queued) { item in
                                actionableRow(item)
                            }
                        }
                    }
                    if !failed.isEmpty {
                        Section(L("download.status.failed")) {
                            ForEach(failed) { item in
                                actionableRow(item)
                            }
                        }
                    }
                    if typeFilter != "episode" && !completedMovies.isEmpty {
                        Section(L("dashboard.movies")) {
                            ForEach(completedMovies) { item in
                                actionableRow(item)
                            }
                        }
                    }

                    if typeFilter != "vod" {
                        ForEach(completedEpisodeGroups, id: \.title) { group in
                            Section(group.title) {
                                ForEach(group.episodes) { item in
                                    actionableRow(item)
                                }
                            }
                        }
                    }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
        }
        .noirBackground()
        .noirDockClearance()
        .task { await refreshStorage() }
        .navigationTitle(L("download.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, isPresented: $isSearchActive, prompt: L("download.search_placeholder"))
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
        .navigationDestination(item: $pendingMovieDetail) { movie in
            MovieDetailView(playlist: playlist, movie: movie)
        }
        .navigationDestination(item: $pendingSeriesDetail) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        .alert(
            L("download.missing_file.title"),
            isPresented: Binding(
                get: { missingFileItem != nil },
                set: { if !$0 { missingFileItem = nil } }
            ),
            presenting: missingFileItem
        ) { item in
            Button(L("download.retry")) {
                redownload(item)
            }
            Button(L("common.cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("download.missing_file.message"))
        }
    }

    // MARK: - Noir header + filter tabs (mockup 10)

    private var storageHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(ByteCountFormatter.string(fromByteCount: storageUsedBytes, countStyle: .file))
                        .font(.system(size: 34, weight: .black))
                        .tracking(-0.6)
                        .foregroundStyle(Noir.textPrimary)
                    Text(L("noir.used"))
                        .font(.system(size: 15, weight: .black))
                        .textCase(.uppercase)
                        .foregroundStyle(Noir.microGray)
                }
                Spacer()
                if storageTotalBytes > 0 {
                    NoirMicroLabel(text: L(
                        "noir.storage.summary_format",
                        ByteCountFormatter.string(fromByteCount: storageTotalBytes, countStyle: .file),
                        ByteCountFormatter.string(fromByteCount: max(0, storageTotalBytes - storageUsedBytes), countStyle: .file)
                    ))
                }
            }
            if storageTotalBytes > 0 {
                NoirGradientProgress(fraction: Double(storageUsedBytes) / Double(storageTotalBytes), height: 6)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private var filterTabs: some View {
        HStack(spacing: 22) {
            downloadTab(title: L("search.all"), count: items.count, tag: "all")
            downloadTab(title: L("dashboard.movies"), count: items.filter { $0.type == "vod" }.count, tag: "vod")
            downloadTab(title: L("dashboard.series"), count: items.filter { $0.type == "episode" }.count, tag: "episode")
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func downloadTab(title: String, count: Int, tag: String) -> some View {
        Button {
            typeFilter = tag
        } label: {
            VStack(spacing: 7) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 13.5, weight: typeFilter == tag ? .heavy : .semibold))
                    Text("\(count)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(typeFilter == tag ? Noir.accentStart : Noir.microGray)
                }
                .foregroundStyle(typeFilter == tag ? Noir.textPrimary : Noir.inactive)
                .lineLimit(1)
                Rectangle()
                    .fill(typeFilter == tag ? Noir.accentGradient : LinearGradient(colors: [.clear], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2.5)
                    .clipShape(Capsule())
            }
        }
        .buttonStyle(.plain)
    }

    private func refreshStorage() async {
        let pid = playlist.id
        let (used, total) = await Task.detached(priority: .utility) { () -> (Int64, Int64) in
            let usedBytes = DownloadStorage.usedBytes(playlistId: pid)
            let free = DownloadStorage.availableCapacityBytes() ?? 0
            return (usedBytes, usedBytes + free)
        }.value
        storageUsedBytes = used
        storageTotalBytes = total
    }

    /// Dosyası kaybolmuş kaydı aynı id ile yeniden kuyruğa alır (failed retry ile aynı yol).
    private func redownload(_ item: DBDownloadedItem) {
        guard let url = URL(string: item.remoteURL) else { return }
        Task {
            await manager.enqueue(
                id: item.id,
                playlistId: item.playlistId,
                streamId: item.streamId,
                type: item.type,
                title: item.title,
                secondaryTitle: item.secondaryTitle,
                imageURL: item.imageURL,
                remoteURL: url,
                containerExtension: item.containerExtension,
                seriesId: item.seriesId,
                seasonNumber: item.seasonNumber,
                episodeNumber: item.episodeNumber
            )
        }
    }

    /// Tek tap = birincil aksiyon (tekrar dene/oynat),
    /// trailing swipe = sil/iptal. Bu pattern tüm download statülerine uygulanır.
    @ViewBuilder
    private func actionableRow(_ item: DBDownloadedItem) -> some View {
        Button {
            performPrimaryAction(item)
        } label: {
            row(item)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            switch item.downloadStatus {
            case .downloading, .queued:
                Button(role: .destructive) {
                    manager.cancel(id: item.id)
                } label: {
                    Label(L("download.cancel"), systemImage: "xmark")
                }
            case .completed, .failed:
                Button(role: .destructive) {
                    Task { await manager.delete(id: item.id) }
                } label: {
                    Label(L("download.delete"), systemImage: "trash")
                }
            }
        }
    }

    private func performPrimaryAction(_ item: DBDownloadedItem) {
        switch item.downloadStatus {
        case .downloading, .queued:
            break
        case .failed:
            // Retry: sadece aynı id ile yeniden enqueue. Manager zaten failed row'un üzerine yazar.
            guard let url = URL(string: item.remoteURL) else { return }
            Task {
                await manager.enqueue(
                    id: item.id,
                    playlistId: item.playlistId,
                    streamId: item.streamId,
                    type: item.type,
                    title: item.title,
                    secondaryTitle: item.secondaryTitle,
                    imageURL: item.imageURL,
                    remoteURL: url,
                    containerExtension: item.containerExtension,
                    seriesId: item.seriesId,
                    seasonNumber: item.seasonNumber,
                    episodeNumber: item.episodeNumber
                )
            }
        case .completed:
            play(item)
        }
    }

    @ViewBuilder
    private func row(_ item: DBDownloadedItem) -> some View {
        HStack(spacing: 13) {
            CachedImage(
                url: item.imageURL.flatMap { URL(string: $0) },
                width: 56, height: 78,
                cornerRadius: 6,
                contentMode: .fill,
                iconName: item.type == "episode" ? "play.tv" : "film",
                loadProfile: .grid
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Noir.textPrimary)
                    .lineLimit(2)
                if let sub = item.secondaryTitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 12))
                        .foregroundStyle(Noir.microGray)
                        .lineLimit(1)
                }
                footer(for: item)
            }
            Spacer()
            primaryActionIcon(for: item)
        }
        .padding(.vertical, 4)
    }

    /// Satırın birincil aksiyonunu görsel olarak bildirir (tıklanabilir değil — tüm satır butondur).
    @ViewBuilder
    private func primaryActionIcon(for item: DBDownloadedItem) -> some View {
        switch item.downloadStatus {
        case .downloading:
            let p = manager.progress[item.id]
            VStack(alignment: .trailing, spacing: 3) {
                Text("\(Int((p?.fraction ?? 0) * 100))%")
                    .font(.system(size: 21, weight: .black))
                    .foregroundStyle(Noir.accentGradient)
                if let p, p.totalBytes > 0 {
                    NoirMicroLabel(text: ByteCountFormatter.string(fromByteCount: p.totalBytes, countStyle: .file), size: 8.5)
                }
            }
        case .queued:
            NoirMicroLabel(text: L("download.status.queued"))
        case .failed:
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.orange)
        case .completed:
            VStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.green)
                NoirMicroLabel(text: L("noir.saved"), size: 8.5)
            }
        }
    }

    @ViewBuilder
    private func footer(for item: DBDownloadedItem) -> some View {
        switch item.downloadStatus {
        case .downloading:
            let p = manager.progress[item.id]
            let fraction = p?.fraction ?? 0
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(Noir.accentStart)
                HStack {
                    Text(L("download.downloading_format", Int(fraction * 100)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if let p, p.totalBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: p.totalBytes, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case .queued:
            Text(L("download.status.queued"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .completed:
            Text(ByteCountFormatter.string(fromByteCount: Int64(item.totalBytes), countStyle: .file))
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .failed:
            Text(item.errorMessage ?? L("common.unknown_error"))
                .font(.caption2)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private func play(_ item: DBDownloadedItem) {
        Task {
            guard let localURL = try? DownloadStorage.absoluteURL(forRelativePath: item.localPath),
                  FileManager.default.fileExists(atPath: localURL.path) else {
                // Sessizce yutma: satır "tamamlandı" görünürken hiçbir şey olmaması
                // kullanıcıya donmuş gibi gelir. Alert + yeniden indirme yolu sun.
                await MainActor.run { missingFileItem = item }
                return
            }

            // Bölüm ise history.type "series", film ise "vod" olarak DB'de saklanır.
            let historyType = item.type == "episode" ? "series" : "vod"
            let existingHistory: DBWatchHistory? = try? await AppDatabase.shared.read { db in
                try DBWatchHistory
                    .filter(
                        Column("playlistId") == playlist.id
                        && Column("type") == historyType
                        && Column("streamId") == item.streamId
                    )
                    .fetchOne(db)
            }

            await MainActor.run {
                if item.type == "episode" {
                    // Diziye ait — HistorySeriesPlayerShell hem resume hem de bir sonraki/önceki
                    // bölüme geçişi yönetir (sıralama dizinin kendi episode order'ı, indirme sırası değil).
                    let history = existingHistory ?? DBWatchHistory(
                        id: "\(playlist.id)_series_\(item.streamId)",
                        playlistId: playlist.id,
                        streamId: item.streamId,
                        type: "series",
                        lastTimeMs: 0,
                        durationMs: 0,
                        lastWatchedAt: Date(),
                        seriesId: item.seriesId,
                        title: item.title,
                        secondaryTitle: item.secondaryTitle,
                        imageURL: item.imageURL,
                        containerExtension: item.containerExtension
                    )
                    playerOverlay.present(skipDownloadCheck: true, playlistId: playlist.id) {
                        HistorySeriesPlayerShell(
                            playlist: playlist,
                            history: history,
                            url: localURL,
                            onNavigateToDetail: navigateToSeriesDetail
                        )
                    }
                } else {
                    // Film — prev/next yok, sadece local oynatım + resume.
                    playerOverlay.present(skipDownloadCheck: true, playlistId: playlist.id) {
                        PlayerView(
                            url: localURL,
                            title: item.title,
                            subtitle: item.secondaryTitle,
                            artworkURL: item.imageURL.flatMap { URL(string: $0) },
                            isLiveStream: false,
                            playlistId: playlist.id,
                            streamId: item.streamId,
                            type: "vod",
                            seriesId: item.seriesId,
                            resumeTimeMs: existingHistory?.lastTimeMs,
                            containerExtension: item.containerExtension,
                            onNavigateToDetail: navigateToMovieDetail
                        )
                    }
                }
            }
        }
    }

    /// Player'da başlığa tıklandığında film detayına git.
    private func navigateToMovieDetail(type: String, id: String) {
        guard type == "vod", let vId = Int(id) else { return }
        Task {
            guard let movie = try? await AppDatabase.shared.read({ db in
                try DBVODStream
                    .filter(Column("streamId") == vId && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }) else { return }
            await MainActor.run {
                playerOverlay.dismiss()
                pendingMovieDetail = movie
            }
        }
    }

    /// Player'da başlığa tıklandığında dizi detayına git.
    private func navigateToSeriesDetail(type: String, id: String) {
        guard let sId = Int(id) else { return }
        Task {
            guard let series = try? await AppDatabase.shared.read({ db in
                try DBSeries
                    .filter(Column("seriesId") == sId && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }) else { return }
            await MainActor.run {
                playerOverlay.dismiss()
                pendingSeriesDetail = series
            }
        }
    }
}
