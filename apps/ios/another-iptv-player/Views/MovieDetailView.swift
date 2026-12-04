import SwiftUI
import Foundation
import Combine
import GRDB
import GRDBQuery

struct MovieDetailView: View {
    let playlist: Playlist
    var movie: DBVODStream
    /// Oynatıcıda önceki/sonraki film için kuyruk. Boşsa tek film olarak açılır.
    var queue: [DBVODStream] = []

    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var enlargedImage: IdentifiableURL?
    @State private var showNavTitle: Bool = false
    @State private var pendingMovieDetail: DBVODStream?
    @State private var plotExpanded = false
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @Query<VODByIDRequest> private var movieRecord: DBVODStream?
    @Query<IsFavoriteRequest> private var isFavorite: Bool
    @Query<WatchHistoryRequest> private var watchHistory: DBWatchHistory?

    init(playlist: Playlist, movie: DBVODStream, queue: [DBVODStream] = []) {
        self.playlist = playlist
        self.movie = movie
        self.queue = queue
        _movieRecord = Query(VODByIDRequest(streamId: movie.streamId, playlistId: playlist.id), in: \.appDatabase)
        _isFavorite = Query(IsFavoriteRequest(streamId: movie.streamId, playlistId: playlist.id, type: "vod"), in: \.appDatabase)
        _watchHistory = Query(WatchHistoryRequest(streamId: String(movie.streamId), playlistId: playlist.id, type: "vod"), in: \.appDatabase)
    }

    private var currentMovie: DBVODStream {
        movieRecord ?? movie
    }

    private var resumeMs: Int? {
        guard let h = watchHistory, h.lastTimeMs > 5000 else { return nil }
        // Bitmiş (≥%98) filmde "Devam et" son saniyelere ışınlıyordu; nil dönünce
        // birincil aksiyon baştan izlemeye düşer (resumeProgress ile tutarlı).
        if h.durationMs > 0, Double(h.lastTimeMs) / Double(h.durationMs) >= 0.98 { return nil }
        return h.lastTimeMs
    }

    private var resumeProgress: Double? {
        guard let h = watchHistory, h.durationMs > 0 else { return nil }
        let p = Double(h.lastTimeMs) / Double(h.durationMs)
        return (p > 0.02 && p < 0.98) ? p : nil
    }

    private var trailerURL: URL? {
        guard let raw = currentMovie.youtubeTrailer?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased().hasPrefix("http") { return URL(string: raw) }
        return URL(string: "https://www.youtube.com/watch?v=\(raw)")
    }

    private var backdropURL: URL? {
        currentMovie.backdropPath.flatMap { URL(string: $0) } ?? posterURL
    }

    private var posterURL: URL? {
        currentMovie.streamIcon.flatMap { URL(string: $0) }
    }

    /// Meta line under the title: year \u{00B7} duration (real fields only).
    /// The rating renders separately as a gold star + gold number (build 103).
    private var heroMetaLine: String {
        var parts: [String] = []
        if let year = DetailFormatting.year(from: currentMovie.releaseDate), !year.isEmpty {
            parts.append(year)
        }
        if let runtime = currentMovie.duration?.trimmingCharacters(in: .whitespaces), !runtime.isEmpty {
            parts.append(runtime)
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// Rating shown in gold next to the title (real fields only).
    private var ratingText: String? {
        if let rating10 = currentMovie.rating5Based.map({ $0 * 2 }), rating10 > 0 {
            return String(format: "%.1f", rating10)
        }
        if let rating = currentMovie.rating?.trimmingCharacters(in: .whitespaces), !rating.isEmpty {
            return rating
        }
        return nil
    }

    private var genreLine: String {
        DetailFormatting.genreList(currentMovie.genre).joined(separator: " \u{00B7} ")
    }

    private var qualityText: String? {
        guard let ext = currentMovie.containerExtension?.trimmingCharacters(in: .whitespacesAndNewlines), !ext.isEmpty else { return nil }
        return ext.uppercased()
    }

    /// Same-category titles for the "More Like This" row (mockup 06).
    private var moreLikeThis: [DBVODStream] {
        guard let categoryId = currentMovie.categoryId else { return [] }
        let items = contentStore.vodStreamsByCategoryId[categoryId] ?? []
        return Array(items.map(\.stream).filter { $0.streamId != currentMovie.streamId }.prefix(12))
    }

    var body: some View {
        Group {
            if isLoading && !currentMovie.metadataLoaded {
                ProgressView(L("detail.loading_movie"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = errorMessage {
                errorView(error)
            } else {
                contentScroll
            }
        }
        .navigationTitle(showNavTitle ? currentMovie.name : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: toggleFavorite) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundColor(isFavorite ? Ondo.gold : .primary)
                }
            }
        }
        .fullScreenCover(item: $enlargedImage) { wrapper in
            FullscreenImageViewer(url: wrapper.url)
        }
        .navigationDestination(item: $pendingMovieDetail) { nextMovie in
            MovieDetailView(playlist: playlist, movie: nextMovie, queue: queue)
        }
        .task {
            if !currentMovie.metadataLoaded {
                await fetchMovieInfo()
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
                Task { await fetchMovieInfo() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var contentScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                heroHeader

                VStack(alignment: .leading, spacing: 22) {
                    // Mockup 103: wide gold Play pill + charcoal "My List" pill.
                    HStack(spacing: 12) {
                        OndoPlayButton(
                            title: resumeMs != nil ? L("detail.resume") : L("detail.watch_now"),
                            icon: "play.fill"
                        ) {
                            presentMoviePlayer(resume: true)
                        }

                        Button(action: toggleFavorite) {
                            HStack(spacing: 7) {
                                Image(systemName: isFavorite ? "heart.fill" : "plus")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(isFavorite ? Ondo.gold : .white)
                                Text(L("noir.my_list"))
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 20)
                            .frame(height: 52)
                            .background(Ondo.surfaceRaised, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if let resumeProgress {
                        VStack(alignment: .leading, spacing: 6) {
                            OndoProgressBar(fraction: resumeProgress)
                            if let resumeMs {
                                Text(DetailFormatting.formatMs(resumeMs))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Ondo.textSecondary)
                            }
                        }
                    }

                    actionsRow

                    if let remoteURL = PlaybackURLBuilder(playlist: playlist).movieURL(
                        streamId: currentMovie.streamId,
                        containerExtension: currentMovie.containerExtension
                    ) {
                        DownloadButton(
                            id: DownloadManager.idFor(vod: playlist.id, streamId: currentMovie.streamId),
                            playlistId: playlist.id,
                            streamId: String(currentMovie.streamId),
                            type: "vod",
                            title: currentMovie.name,
                            secondaryTitle: currentMovie.genre,
                            imageURL: currentMovie.streamIcon,
                            remoteURL: remoteURL,
                            containerExtension: currentMovie.containerExtension
                        )
                    }

                    if let plot = currentMovie.plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
                        plotBlock(plot)
                    }

                    metaRows
                }
                .padding(.horizontal, 20)

                if !moreLikeThis.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        OndoSectionHeader(title: L("noir.more_like_this"))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(moreLikeThis) { item in
                                    Button {
                                        pendingMovieDetail = item
                                    } label: {
                                        OndoPosterCell(
                                            imageURL: item.streamIcon.flatMap { URL(string: $0) },
                                            title: item.name,
                                            subtitle: DetailFormatting.year(from: item.releaseDate),
                                            yearBadge: DetailFormatting.year(from: item.releaseDate),
                                            iconName: "film"
                                        )
                                        .frame(width: 104)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .background(Ondo.bg.ignoresSafeArea())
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

    // MARK: - Ondo hero (backdrop + overlapping poster card)

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            backdropLayer
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.45),
                    .init(color: Ondo.bg.opacity(0.82), location: 0.82),
                    .init(color: Ondo.bg, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            HStack(alignment: .bottom, spacing: 16) {
                Button {
                    if let posterURL { enlargedImage = IdentifiableURL(url: posterURL) }
                } label: {
                    CachedImage(
                        url: posterURL,
                        width: 104,
                        height: 156,
                        cornerRadius: Ondo.posterRadius,
                        contentMode: .fill,
                        iconName: "film",
                        loadProfile: .high
                    )
                }
                .buttonStyle(.plain)
                .disabled(posterURL == nil)

                VStack(alignment: .leading, spacing: 7) {
                    Text(currentMovie.name)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Ondo.textPrimary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let ratingText {
                        HStack(spacing: 5) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Ondo.gold)
                            Text(ratingText)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(Ondo.gold)
                        }
                    }
                    if !heroMetaLine.isEmpty {
                        Text(heroMetaLine)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(2)
                    }
                    if !genreLine.isEmpty {
                        Text(genreLine)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(1)
                    }
                    if let qualityText {
                        HStack(spacing: 6) {
                            OndoMetaChip(text: qualityText)
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 400)
    }

    @ViewBuilder
    private var backdropLayer: some View {
        if let backdropURL {
            GeometryReader { proxy in
                CachedImage(
                    url: backdropURL,
                    width: proxy.size.width,
                    height: 400,
                    cornerRadius: 0,
                    contentMode: .fill,
                    iconName: "film",
                    loadProfile: .high
                )
                .frame(width: proxy.size.width, height: 400)
                .blur(radius: currentMovie.backdropPath == nil ? 24 : 0)
                .opacity(currentMovie.backdropPath == nil ? 0.55 : 1)
            }
            .frame(height: 400)
        } else {
            Ondo.surface.frame(height: 400)
        }
    }

    // MARK: - Circle actions (only actions this screen already has)

    @ViewBuilder
    private var actionsRow: some View {
        // "My List" now lives in the charcoal pill next to Play (build 103);
        // this row keeps only Restart / Trailer when they exist.
        if resumeMs != nil || trailerURL != nil {
        HStack(alignment: .top, spacing: 26) {
            if resumeMs != nil {
                OndoCircleAction(
                    icon: "arrow.counterclockwise",
                    label: L("detail.restart")
                ) {
                    presentMoviePlayer(resume: false)
                }
            }
            if let trailerURL {
                Link(destination: trailerURL) {
                    VStack(spacing: 7) {
                        Image(systemName: "play.rectangle.on.rectangle")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 54, height: 54)
                            .background(Ondo.surface, in: Circle())
                        Text(L("movie.trailer"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        }
    }

    // MARK: - Overview

    private func plotBlock(_ plot: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            OndoSectionHeader(title: L("movie.plot"))
            Text(plot)
                .font(.system(size: 15))
                .foregroundStyle(Ondo.textSecondary)
                .lineLimit(plotExpanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)
            if plot.count > 240 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { plotExpanded.toggle() }
                } label: {
                    Text(plotExpanded ? L("detail.show_less") : L("detail.show_more"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Ondo.gold)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Metadata rows (gray label / white value, real fields only)

    @ViewBuilder
    private var metaRows: some View {
        let director = currentMovie.director?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cast = currentMovie.cast?.trimmingCharacters(in: .whitespacesAndNewlines)
        let genre = currentMovie.genre?.trimmingCharacters(in: .whitespacesAndNewlines)
        let release = currentMovie.releaseDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let duration = currentMovie.duration?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rating = currentMovie.rating?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (director?.isEmpty == false) || (cast?.isEmpty == false) || (genre?.isEmpty == false)
            || (release?.isEmpty == false) || (duration?.isEmpty == false) || (rating?.isEmpty == false)
            || qualityText != nil {
            VStack(alignment: .leading, spacing: 13) {
                if let director, !director.isEmpty {
                    OndoMetaRow(label: L("movie.director"), value: director)
                }
                if let cast, !cast.isEmpty {
                    OndoMetaRow(label: L("movie.cast"), value: cast)
                }
                if let genre, !genre.isEmpty {
                    OndoMetaRow(label: L("movie.genre"), value: genre)
                }
                if let release, !release.isEmpty {
                    OndoMetaRow(label: L("movie.release_date"), value: release)
                }
                if let duration, !duration.isEmpty {
                    OndoMetaRow(label: L("movie.duration"), value: duration)
                }
                if let rating, !rating.isEmpty {
                    OndoMetaRow(label: L("movie.rating"), value: rating)
                }
                if let qualityText {
                    OndoMetaRow(label: L("noir.quality"), value: qualityText)
                }
            }
        }
    }

    private func presentMoviePlayer(resume: Bool) {
        Task {
            let localURL = await DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(vod: playlist.id, streamId: currentMovie.streamId)
            )
            await MainActor.run {
                presentMoviePlayer(resume: resume, localOverrideURL: localURL)
            }
        }
    }

    private func presentMoviePlayer(resume: Bool, localOverrideURL: URL?) {
        // resumeMs sınırlı (bitmiş film → nil); ham lastTimeMs kullanmak bitmiş filmde
        // "İzle"ye basınca bile sona sıçratıyordu.
        let r = resume ? resumeMs : nil
        let originStreamId = currentMovie.streamId
        let navigateToDetail: (String, String) -> Void = { type, id in
            guard type == "vod" else {
                playerOverlay.dismiss()
                return
            }
            if let vId = Int(id), vId == originStreamId {
                playerOverlay.dismiss()
                return
            }
            Task {
                if let vId = Int(id),
                   let movie = try? await AppDatabase.shared.read({ db in
                    try DBVODStream.filter(Column("streamId") == vId && Column("playlistId") == playlist.id).fetchOne(db)
                }) {
                    await MainActor.run {
                        playerOverlay.dismiss()
                        pendingMovieDetail = movie
                    }
                } else {
                    await MainActor.run { playerOverlay.dismiss() }
                }
            }
        }
        // İndirilmiş dosya varsa queue'yu atla, tek film olarak local dosyadan oyna.
        if localOverrideURL == nil, !queue.isEmpty {
            playerOverlay.present(playlistId: playlist.id) {
                VODPlayerShell(
                    playlist: playlist,
                    queue: queue,
                    initialMovie: currentMovie,
                    initialResumeMs: r,
                    onNavigateToDetail: navigateToDetail
                )
            }
            return
        }
        let url: URL = {
            if let localOverrideURL { return localOverrideURL }
            return PlaybackURLBuilder(playlist: playlist).movieURL(
                streamId: currentMovie.streamId,
                containerExtension: currentMovie.containerExtension
            ) ?? URL(fileURLWithPath: "/dev/null")
        }()
        guard url.path != "/dev/null" else { return }
        let parts = [currentMovie.genre, currentMovie.releaseDate].compactMap { $0 }.filter { !$0.isEmpty }
        playerOverlay.present(skipDownloadCheck: localOverrideURL != nil, playlistId: playlist.id) {
            PlayerView(
                url: url,
                title: currentMovie.name,
                subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
                artworkURL: currentMovie.streamIcon.flatMap { URL(string: $0) },
                isLiveStream: false,
                playlistId: playlist.id,
                streamId: String(currentMovie.streamId),
                type: "vod",
                resumeTimeMs: r,
                containerExtension: currentMovie.containerExtension,
                onNavigateToDetail: navigateToDetail
            )
        }
    }

    private func fetchMovieInfo() async {
        isLoading = true
        errorMessage = nil
        let client = XtreamAPIClient(playlist: playlist)
        do {
            let response = try await client.getVODInfo(vodId: movie.streamId)

            // @Query destekli currentMovie'yi MAIN actor'da kopyala: write closure'ı
            // GRDB'nin arka plan writer kuyruğunda koşar ve SwiftUI property-wrapper
            // state'ini oradan okumak veri yarışıdır.
            let base = await MainActor.run { currentMovie }
            let saved: DBVODStream = try await AppDatabase.shared.write { db in
                var updatedMovie = base
                updatedMovie.metadataLoaded = true
                if let i = response.info {
                    updatedMovie.cast = i.cast
                    updatedMovie.director = i.director
                    updatedMovie.genre = i.genre
                    updatedMovie.plot = i.plot
                    updatedMovie.releaseDate = i.releaseDate
                    updatedMovie.rating = i.rating
                    updatedMovie.backdropPath = i.backdropPath?.first
                    updatedMovie.youtubeTrailer = i.youtubeTrailer
                    updatedMovie.duration = i.duration
                    updatedMovie.tmdbId = i.tmdbId
                    updatedMovie.kinopoiskURL = i.kinopoiskURL
                    
                    if let rString = i.rating, let rDouble = Double(rString) {
                         updatedMovie.rating5Based = rDouble / 2.0
                    }
                }
                try updatedMovie.update(db)
                return updatedMovie
            }

            await MainActor.run {
                PlaylistContentStore.shared.applyVODMetadata(saved)
                self.isLoading = false
            }
        } catch {
            await MainActor.run {
                self.errorMessage = error.localizedDescription
                self.isLoading = false
            }
        }
    }

    private func toggleFavorite() {
        Task {
            do {
                try await AppDatabase.shared.write { db in
                    if isFavorite {
                        try DBFavorite
                            .filter(Column("streamId") == movie.streamId && Column("playlistId") == playlist.id && Column("type") == "vod")
                            .deleteAll(db)
                    } else {
                        let fav = DBFavorite(streamId: movie.streamId, playlistId: playlist.id, type: "vod")
                        try fav.insert(db)
                    }
                }
            } catch {
                print("Failed to toggle favorite: \(error)")
            }
        }
    }

}
