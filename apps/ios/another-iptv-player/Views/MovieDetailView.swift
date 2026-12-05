import SwiftUI
import Foundation
import Combine
import GRDB
import GRDBQuery

/// Build 93 (C2#1/#2): the ONE `get_vod_info` → `DBVODStream`
/// metadata mapping. Until now the mapping lived inline in the
/// detail page's fetch, so it was the only enrichment path in the
/// app — facets, year sort and people features stayed hollow for
/// every movie whose page was never opened. The VOD category
/// pages' bounded page enrichment (VODCategoryContent) applies
/// the exact same mapping, so both paths persist identical data.
///
/// Build 93 also persists the three fields the response always
/// decoded and the old inline save discarded: `mpaaRating`,
/// `age` and `originalName` (C2#2 — the columns exist since the
/// b93AddVODAgeRatingAndOriginalTitle migration).
enum VODInfoApplier {
    /// Build 95 (errors): a field is overwritten ONLY when the
    /// response actually carries a non-empty value for it.
    /// Panels routinely return partial `get_vod_info` payloads
    /// (a field absent, or present as an empty string), and the
    /// old unconditional assignment ERASED data the record
    /// already held — the catalog list's own rating, or fuller
    /// metadata persisted by an earlier fetch / the category
    /// pages' enrichment — so a movie could lose its rating,
    /// cast or plot by being opened. The same fail-closed rule
    /// the `rating5Based` assignment below already used now
    /// covers every field.
    private static func set(_ newValue: String?, into field: inout String?) {
        guard let value = newValue,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        field = value
    }

    static func apply(_ info: XtreamVODInfo?, to movie: inout DBVODStream) {
        guard let i = info else { return }
        // Build 61 (B8, metadata completion): `actors`
        // is the panel's alternate cast field and
        // `description` its alternate plot field — used
        // only when the primary field is absent.
        set(i.cast ?? i.actors, into: &movie.cast)
        set(i.director, into: &movie.director)
        set(i.genre, into: &movie.genre)
        set(i.plot ?? i.descriptionText, into: &movie.plot)
        set(i.releaseDate, into: &movie.releaseDate)
        set(i.rating, into: &movie.rating)
        set(i.country, into: &movie.country)
        if let providerRating5 = i.rating5Based {
            movie.rating5Based = providerRating5
        }
        if let backdrop = i.backdropPath?.first {
            movie.backdropPath = backdrop
        }
        set(i.youtubeTrailer, into: &movie.youtubeTrailer)
        // Round 14 (B7): runtime is formatted from the
        // panel's real `duration_secs`; the raw duration
        // string is only a fallback.
        // Build 95 (errors): the fallback no longer stores
        // the raw panel string verbatim — its usual shapes
        // ("01:42:00", a bare minute count) rendered as-is
        // in the hero while the `duration_secs` path showed
        // the localized "1h 42m", so the same page showed
        // two different runtime formats depending on which
        // field the panel happened to send. The raw value
        // now goes through the one duration formatter.
        if let formatted = DetailFormatting.runtimeFromSeconds(i.durationSecs) {
            movie.duration = formatted
        } else if let formatted = DetailFormatting.movieRuntime(fromRawDuration: i.duration) {
            movie.duration = formatted
        }
        set(i.tmdbId, into: &movie.tmdbId)
        set(i.kinopoiskURL, into: &movie.kinopoiskURL)
        // Round 14 (B7): the provider's own `rating5Based`
        // is NEVER overwritten with a value derived from
        // the 0–10 `rating` string — the old code halved
        // `rating` into it, corrupting the one
        // normalization point for every fetched movie.
        // Build 93 (C2#2): the age classification + original
        // title — persisted now, displayed on the detail page.
        set(i.mpaaRating, into: &movie.mpaaRating)
        set(i.age, into: &movie.age)
        set(i.originalName, into: &movie.originalName)
    }
}

struct MovieDetailView: View {
    let playlist: Playlist
    var movie: DBVODStream
    /// The queue for the previous/next movie in the player. If empty, it opens as a single movie.
    var queue: [DBVODStream] = []

    @Environment(\.posterMetrics) private var posterMetrics
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var watchlistStore = WatchlistStore.shared
    @State private var isLoading = false
    /// Build 96 (TMDB-ready): TMDB enrichment for this record,
    /// resolved by the task below keyed on the record's stored
    /// `tmdbId`. Nil while no TMDB API key is configured — i.e.
    /// always, until the owner supplies one — in which case the
    /// hero below renders exactly as it did before this build.
    @State private var tmdbDetails: TMDBDetails?
    /// Round 14 (B7): a metadata fetch failure no longer replaces the
    /// page with an error screen — the detail renders fully from the
    /// local record and the failure only arms a quiet retry row.
    @State private var metadataFetchFailed = false
    /// Round 15 (C7) related-title computations (More Like This
    /// scoring, franchise group, duplicate editions) run once per
    /// movie in a task, never per body pass.
    @State private var moreLikeThisItems: [DBVODStream] = []
    @State private var franchiseItems: [DBVODStream] = []
    @State private var editions: [DBVODStream] = []
    /// Build 92 (feature): "More from this director" — every OTHER
    /// movie in the catalog with the same director (stored
    /// metadata, computed in computeRelated); empty hides the
    /// shelf. `directorName` is the director the shelf is for.
    @State private var directorItems: [DBVODStream] = []
    @State private var directorName: String?
    /// Build 92 (feature): the filmography sheet's person — set by
    /// the director block / cast row taps.
    @State private var filmographyPerson: PersonFilmographyTarget?
    /// C7: pre-download size from the server's Content-Length, when
    /// it provides one (nil = unknown = row hidden, never estimated).
    @State private var downloadSizeText: String?
    /// Build 93 (C2#6): per-edition file sizes from HEAD fetches,
    /// keyed by edition ROW id — editions share one streamId, so
    /// the streamId cannot key them. Fail-closed: an edition whose
    /// size is unknown simply shows no size.
    @State private var editionSizes: [String: String] = [:]
    /// Build 93 (C2#3): the movie watched-state store (the
    /// EpisodeWatchStore semantics, applied to movies).
    @ObservedObject private var movieWatchStore = MovieWatchStore.shared
    /// One navigation route for genre + people browsing — a single
    /// `navigationDestination(item:)` per type is all SwiftUI allows.
    @State private var pendingRoute: MovieDetailRoute?
    @State private var enlargedImage: IdentifiableURL?
    /// Build 96 (Detail #8): the trailer presents in-app (Safari
    /// sheet) instead of handing out to the browser.
    @State private var trailerPresented = false
    /// Build 96 (Detail #13): the on-disk size of THIS movie's
    /// completed download, read from the local file itself —
    /// shown instead of the pre-download HEAD probe once the
    /// file is actually on the device.
    @State private var downloadedSizeText: String?
    /// Build 96 (Detail #10): the More Like This rationale — the
    /// scorer's top shared genre or person across the shelf,
    /// computed in computeRelated from the same intersections
    /// that admitted the titles. (kind, value): kind is "genre"
    /// or "person"; nil hides the line.
    @State private var moreLikeThisRationale: (kind: String, value: String)?
    @State private var showNavTitle: Bool = false
    @State private var pendingMovieDetail: DBVODStream?
    // Build 61 (B8, from B3's flags): parental-lock guard for the
    // VOD detail-open path — mirrors LiveStreamsView's live guard.
    @State private var parentalBlocked = false
    @State private var showParentalPIN = false
    /// Build 63 (item 6): a Play tap that cannot build a stream
    /// URL must SAY so — build 62 returned silently here.
    @State private var showPlayFailure = false
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Query<VODByIDRequest> private var movieRecord: DBVODStream?
    @Query<IsFavoriteRequest> private var isFavorite: Bool
    @Query<WatchHistoryRequest> private var watchHistory: DBWatchHistory?
    /// Build 96 (Detail #13): this movie's download record, for
    /// the downloaded-state size row.
    @Query<DownloadedItemByIDRequest> private var downloadedItem: DBDownloadedItem?

    init(playlist: Playlist, movie: DBVODStream, queue: [DBVODStream] = []) {
        self.playlist = playlist
        self.movie = movie
        self.queue = queue
        _movieRecord = Query(VODByIDRequest(streamId: movie.streamId, playlistId: playlist.id), in: \.appDatabase)
        _isFavorite = Query(IsFavoriteRequest(streamId: movie.streamId, playlistId: playlist.id, type: "vod"), in: \.appDatabase)
        _watchHistory = Query(WatchHistoryRequest(streamId: String(movie.streamId), playlistId: playlist.id, type: "vod"), in: \.appDatabase)
        _downloadedItem = Query(DownloadedItemByIDRequest(id: DownloadManager.idFor(vod: playlist.id, streamId: movie.streamId)), in: \.appDatabase)
    }

    private var currentMovie: DBVODStream {
        movieRecord ?? movie
    }

    private var resumeMs: Int? {
        guard let h = watchHistory, h.lastTimeMs > 5000 else { return nil }
        // On a finished (≥98%) movie, "Continue" was teleporting to the last seconds; when it returns nil,
        // the primary action falls back to watching from the start (consistent with resumeProgress).
        if h.durationMs > 0, Double(h.lastTimeMs) / Double(h.durationMs) >= 0.98 { return nil }
        return h.lastTimeMs
    }

    private var resumeProgress: Double? {
        guard let h = watchHistory, h.durationMs > 0 else { return nil }
        let p = Double(h.lastTimeMs) / Double(h.durationMs)
        return (p > 0.02 && p < 0.98) ? p : nil
    }

    /// Build 93 (C2#2): the provider's age classification — the
    /// MPAA code when present, else the panel's free-form age.
    /// Nil when no detail fetch ever stored one (honest absence).
    private var ageRatingText: String? {
        for raw in [currentMovie.mpaaRating, currentMovie.age] {
            if let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    /// Build 93 (C2#7): the share payload — the title (and year
    /// when stored) as plain text. No URL is invented: the app
    /// has no public page for a provider title to link to.
    /// Build 96 (Detail #12): the line now also carries the
    /// first stored genre and the ONE normalized rating when
    /// they exist — still built only from stored fields, still
    /// no URL and no artwork (the image cache exposes no file
    /// to share; a bare title looked broken in Messages).
    private var shareText: String {
        var title = currentMovie.name
        if let year = DetailFormatting.year(from: currentMovie.releaseDate) {
            title += " (\(year))"
        }
        var parts = [title]
        if let genre = DetailFormatting.genreList(currentMovie.genre).first {
            parts.append(genre)
        }
        if let rating = ContentRating.normalizedDisplayText(
            rating: currentMovie.rating,
            rating5Based: currentMovie.rating5Based
        ) {
            parts.append("★\(rating)")
        }
        return parts.joined(separator: " · ")
    }

    /// Build 96 (Detail #5): the subtitle files the user already
    /// imported for THIS movie (ImportedSubtitleStore) — the one
    /// subtitle-availability fact the app knows truthfully today.
    /// Embedded track lists stay unshown: the Xtream payload
    /// carries none and no stream probe exists (fail-closed).
    private var importedSubtitleNames: [String] {
        ImportedSubtitleStore.subtitleFiles(for: ImportedSubtitleStore.contentKey(
            playlistId: playlist.id, type: "vod", streamId: String(currentMovie.streamId)
        )).map(\.lastPathComponent)
    }

    /// Build 93 (C2#3): history-implied watched state for this
    /// movie (the episodes' ≥90% rule).
    private var movieHistoryWatched: Bool {
        guard let h = watchHistory else { return false }
        return MovieWatched.historyWatched(lastTimeMs: h.lastTimeMs, durationMs: h.durationMs)
    }

    /// Build 93 (C2#3): the effective watched state — a manual
    /// verdict wins over the history rule, exactly like episodes.
    private var movieIsWatched: Bool {
        MovieWatched.isWatched(
            manual: movieWatchStore.manualVerdict(playlistId: playlist.id, streamId: movie.streamId),
            lastTimeMs: watchHistory?.lastTimeMs ?? 0,
            durationMs: watchHistory?.durationMs ?? 0
        )
    }

    /// Round 15 (C7): the trailer tile appears ONLY when the stored
    /// value actually validates as a YouTube reference — a full
    /// youtube.com / youtu.be URL, or a bare 11-character video id.
    /// Panel junk ("N/A", other hosts, arbitrary text) yields no tile.
    private var trailerURL: URL? {
        guard let raw = currentMovie.youtubeTrailer?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased().hasPrefix("http") {
            guard let url = URL(string: raw),
                  let host = url.host?.lowercased(),
                  host.contains("youtube.com") || host.contains("youtu.be") else { return nil }
            return url
        }
        let idCharset = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard raw.count == 11, raw.unicodeScalars.allSatisfy({ idCharset.contains($0) }) else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(raw)")
    }

    private var heroConfig: DetailHeroConfig {
        DetailHeroConfig(
            title: currentMovie.name,
            backdropURL: ArtworkURL.backdropURL(providerRaw: currentMovie.backdropPath, tmdbPath: tmdbDetails?.backdropPath),
            posterURL: ArtworkURL.posterURL(providerRaw: currentMovie.streamIcon, tmdbPath: tmdbDetails?.posterPath),
            year: DetailFormatting.year(from: currentMovie.releaseDate),
            releaseDate: currentMovie.releaseDate,
            runtime: currentMovie.duration?.trimmingCharacters(in: .whitespaces),
            // Round 14 (B7): the hero reads the ONE normalization
            // point — the same value the poster badge and the Top
            // Movies ranking use.
            rating10: ContentRating.normalizedRating10(
                rating: currentMovie.rating,
                rating5Based: currentMovie.rating5Based
            ),
            ratingText: currentMovie.rating,
            // Build 96 (TMDB-ready): carried provenance (see
            // DetailHeroConfig.ratingAttribution) — not rendered
            // yet; the hero's number above stays the provider's.
            ratingAttribution: tmdbDetails?.sourcedRating,
            // Build 96 (Detail #11): the age classification rides
            // in the hero meta row now (see DetailHeroConfig).
            ageRating: ageRatingText,

            posterIconName: "film",
            backdropIconName: "film"
        )
    }

    private var moreLikeThisSection: some View {
        // Build 95 (beauty): shelf rhythm loosened a step
        // (12 → 14 header gap and card gap) — shelves breathe
        // without changing the page's section order or stack.
        VStack(alignment: .leading, spacing: 14) {
            DetailSectionHeader(title: L("detail.more_like_this"))
                .padding(.horizontal, AppTheme.spacingScreenMargin)

            // Build 96 (Detail #10): the rationale line — the
            // scorer's top shared genre/person across the shelf,
            // computed from the same intersections that admitted
            // the titles (see computeRelated). Absent when the
            // shelf shares neither (year/category-only admits are
            // impossible since the build-95 ≥3 gate, but the line
            // still fails closed rather than inventing a reason).
            if let rationale = moreLikeThisRationale {
                Text(rationale.kind == "genre"
                     ? L("detail.more_like_this_reason_genre", rationale.value)
                     : L("detail.more_like_this_reason_person", rationale.value))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(moreLikeThisItems.enumerated()), id: \.element.id) { index, item in
                        Button {
                            pendingMovieDetail = item
                        } label: {
                            // Build 88: the shared poster card
                            // (CatalogComponents) — one card
                            // language across the Movies surfaces.
                            moviePosterCard(
                                item,
                                posterWidth: posterMetrics.searchCardWidth,
                                posterHeight: posterMetrics.searchCardHeight,
                                imageLoadProfile: .shelf,
                                isNew: false
                            )
                        }
                        // Build 81 (item 8): poster-card press feedback.
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 95 (FX-APP W7): one-shot card
                        // entrance, matching the browse grids —
                        // the modifier caps the stagger internally
                        // (index ≥ 10 renders already-shown), so
                        // recycled shelf cells never replay a wave.
                        .cardEntrance(index: index)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
            .onAppear { prefetchDetailShelf(moreLikeThisItems) }
            .onDisappear { stopDetailShelf(moreLikeThisItems) }
        }
    }

    /// Build 90: warm a detail shelf's exact render request
    /// (moviePosterCard's chain — icon, then the stored
    /// backdrop — at search-card size, .fill, .shelf); both
    /// shelves on this page rendered cold before. Retracted
    /// when the shelf leaves.
    private func prefetchDetailShelf(_ items: [DBVODStream]) {
        let urls = items.compactMap {
            ArtworkURL.url(from: $0.streamIcon) ?? ArtworkURL.url(from: $0.backdropPath)
        }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.searchCardWidth,
            height: posterMetrics.searchCardHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func stopDetailShelf(_ items: [DBVODStream]) {
        let urls = items.compactMap {
            ArtworkURL.url(from: $0.streamIcon) ?? ArtworkURL.url(from: $0.backdropPath)
        }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.searchCardWidth,
            height: posterMetrics.searchCardHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    /// C7 franchise shelf: the other entries of this movie's
    /// collection (same normalized base title), in release order.
    private var franchiseSection: some View {
        // Build 95 (beauty): same 12 → 14 shelf rhythm as
        // More Like This, so every shelf on the page matches.
        VStack(alignment: .leading, spacing: 14) {
            DetailSectionHeader(title: L("detail.collection"))
                .padding(.horizontal, AppTheme.spacingScreenMargin)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(franchiseItems.enumerated()), id: \.element.id) { index, item in
                        Button {
                            pendingMovieDetail = item
                        } label: {
                            // Build 88: the shared poster card
                            // (CatalogComponents).
                            moviePosterCard(
                                item,
                                posterWidth: posterMetrics.searchCardWidth,
                                posterHeight: posterMetrics.searchCardHeight,
                                imageLoadProfile: .shelf,
                                isNew: false
                            )
                        }
                        // Build 81 (item 8): poster-card press feedback.
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 95 (FX-APP W7): one-shot card
                        // entrance, as on the More Like This shelf.
                        .cardEntrance(index: index)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
            .onAppear { prefetchDetailShelf(franchiseItems) }
            .onDisappear { stopDetailShelf(franchiseItems) }
        }
    }

    /// Build 92 (feature): "More from this director" — the OTHER
    /// movies in the user's own catalog listing the same director
    /// in their stored metadata (computed in computeRelated; the
    /// first listed director that has any). Factual lookup only —
    /// no scoring, no recommendation.
    private var directorSection: some View {
        // Build 95 (beauty): same 12 → 14 shelf rhythm as the
        // other shelves on this page.
        VStack(alignment: .leading, spacing: 14) {
            DetailSectionHeader(title: L("detail.more_from_director_format", directorName ?? ""))
                .padding(.horizontal, AppTheme.spacingScreenMargin)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(directorItems.enumerated()), id: \.element.id) { index, item in
                        Button {
                            pendingMovieDetail = item
                        } label: {
                            moviePosterCard(
                                item,
                                posterWidth: posterMetrics.searchCardWidth,
                                posterHeight: posterMetrics.searchCardHeight,
                                imageLoadProfile: .shelf,
                                isNew: false
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 95 (FX-APP W7): one-shot card
                        // entrance, as on the More Like This shelf.
                        .cardEntrance(index: index)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
            .onAppear { prefetchDetailShelf(directorItems) }
            .onDisappear { stopDetailShelf(directorItems) }
        }
    }

    /// C7 duplicate editions: the same normalized title + year exists
    /// more than once in the catalog (different categories / file
    /// types). Each row is labeled ONLY with real data — the edition's
    /// own category name and container extension.
    /// Build 93 (C2#6): rows were indistinguishable when two editions
    /// shared a category (two "Movies • MKV" rows) — each row now
    /// also carries the edition's own rating and, when a HEAD fetch
    /// learns it, its file size (fail-closed: unknown size shows
    /// nothing, never an estimate).
    private var editionsSection: some View {
        // Build 95 (ORG): header spacing 12, the same rhythm as
        // every other section on this page (was 10).
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader(title: L("detail.versions"))
                .padding(.horizontal, AppTheme.spacingScreenMargin)

            VStack(spacing: 8) {
                ForEach(Array(editions.enumerated()), id: \.element.id) { index, edition in
                    Button {
                        if edition.streamId != currentMovie.streamId {
                            pendingMovieDetail = edition
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: edition.streamId == currentMovie.streamId ? "checkmark.circle.fill" : "film")
                                .foregroundStyle(edition.streamId == currentMovie.streamId ? AppTheme.accent : .secondary)
                            Text(MovieCatalogNaming.categoryName(for: edition, in: contentStore) ?? "")
                                .font(AppTheme.fontCardTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            // Build 96 (Detail #18): the edition's
                            // own rating5Based rides along, so the
                            // row shows the ONE normalized value
                            // the hero shows — never a second truth.
                            RatingLabel(rating: edition.rating, rating5Based: edition.rating5Based, style: .compact)
                            Spacer(minLength: 8)
                            if let size = editionSizes[edition.id] {
                                Text(size)
                                    .font(AppTheme.fontMetadata)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            if let ext = edition.containerExtension?.trimmingCharacters(in: .whitespaces), !ext.isEmpty {
                                Text(ext.uppercased())
                                    .font(AppTheme.fontBadge)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 15)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                                .fill(AppTheme.elevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                                .strokeBorder(AppTheme.cardBorderColor, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    // Build 95 (FX-APP W7): one-shot card entrance
                    // for the edition rows, as on the poster
                    // shelves above (index-capped internally).
                    .cardEntrance(index: index)
                }
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
        }
        // Build 93 (C2#6): learn each edition's file size.
        .task(id: editions.map(\.id)) { await loadEditionSizes() }
    }

    /// Build 92 (a03): the detail hero's height derives from the
    /// page's OWN container height — 45% of it, clamped to a sane
    /// band — so it adapts to any window (Split View, Stage
    /// Manager, rotation) instead of the old fixed 380 pt that
    /// hard-fit one phone size.
    private static func detailHeroHeight(for size: CGSize) -> CGFloat {
        // shahid-style: a taller full-bleed detail hero (~58%).
        min(max(size.height * 0.58, 340), 640)
    }

    var body: some View {
        // Round 14 (B7): the page ALWAYS renders from the local
        // record — a slow or failed metadata fetch never blocks the
        // detail page or playback.
        // Build 92 (a03): the page measures its OWN container so
        // the hero height follows the window (see detailHeroHeight).
        GeometryReader { geo in
            contentScroll(heroHeight: Self.detailHeroHeight(for: geo.size))
        }
        .navigationTitle(showNavTitle ? currentMovie.name : "")
        .navigationBarTitleDisplayMode(.inline)
        // Build 92 (a17): a pushed detail page hides the tab bar,
        // matching the browse pages it is pushed from (they all
        // carry `.toolbar(.hidden, for: .tabBar)`; this page was
        // the odd one out).
        .toolbar(.hidden, for: .tabBar)
        // Build 93 (C2#7): share the title (and year) as text.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel(L("detail.share"))
            }
        }
        // Round 10 / build 78: the favorite action lives in the
        // glass action row under the Play button
        // (DetailGlassActionsRow) — the toolbar star is gone so
        // the action exists exactly once on this page.
        .fullScreenCover(item: $enlargedImage) { wrapper in
            // Build 96 (Detail #17): backdrop first (the art on
            // screen), poster second, title as caption — the
            // viewer pages between them. The tapped wrapper URL
            // is the backdrop-preferred hero art (DetailHero).
            FullscreenImageViewer(
                url: wrapper.url,
                title: currentMovie.name,
                additionalURLs: [heroConfig.backdropURL, heroConfig.posterURL].compactMap { $0 }
            )
        }
        .navigationDestination(item: $pendingMovieDetail) { nextMovie in
            MovieDetailView(playlist: playlist, movie: nextMovie, queue: queue)
        }
        .navigationDestination(item: $pendingRoute) { route in
            switch route {
            case .genre(let genre):
                MovieGenreGridView(playlist: playlist, initialGenre: genre)
            case .person(let person):
                PersonTitlesView(playlist: playlist, person: person)
            }
        }
        .task {
            // Build 61 (B8): parental guard + NEW-badge clearing.
            if ParentalControlStore.shared.isBlocked(
                playlistId: playlist.id, type: "vod", categoryId: currentMovie.categoryId
            ) {
                parentalBlocked = true
                showParentalPIN = true
            }
            FirstSeenStore.shared.markOpened(playlistId: playlist.id, itemKey: "vod:\(currentMovie.streamId)")
            if !currentMovie.metadataLoaded {
                await fetchMovieInfo()
            }
        }
        // Build 92 (feature): cast & director filmography sheet —
        // every OTHER title in the user's own catalog with the
        // tapped person (see PersonFilmographySheet).
        .sheet(item: $filmographyPerson) { target in
            PersonFilmographySheet(
                playlist: playlist,
                person: target.name,
                excludeVodStreamId: currentMovie.streamId
            )
        }
        .sheet(isPresented: $showParentalPIN) {
            PINEntrySheet(message: L("parental.locked.enter_pin")) {
                if let categoryId = currentMovie.categoryId {
                    ParentalControlStore.shared.unlockForSession(
                        playlistId: playlist.id, type: "vod", categoryId: categoryId
                    )
                }
                parentalBlocked = false
            }
        }
        // Build 63 (item 6): the play-failure alert (existing
        // playback error copy — no new strings).
        .alert(L("playback.error.failed_to_start"), isPresented: $showPlayFailure) {
            Button(L("common.ok")) { showPlayFailure = false }
        }
        .overlay {
            if parentalBlocked {
                VStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L("parental.locked.title"))
                        .font(.headline)
                    Button(L("parental.locked.enter_pin")) { showParentalPIN = true }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
            }
        }
        .task(id: currentMovie.streamId) { await computeRelated() }
        .task(id: currentMovie.streamId) { await fetchDownloadSize() }
        // Build 96 (TMDB-ready): resolves instantly to nil while
        // no TMDB key exists (the enrichment actor's dormancy
        // gate); with a key, it fires when the detail fetch
        // persists the record's `tmdbId` and the @Query-backed
        // `currentMovie` picks it up.
        .task(id: currentMovie.tmdbId) {
            tmdbDetails = await TMDBEnrichment.shared.details(kind: .movie, tmdbId: currentMovie.tmdbId)
        }
        // Build 96 (Detail #13): the on-disk size of a completed
        // download, recomputed when the download record's status
        // changes (the file's own bytes, never the HEAD probe).
        .task(id: downloadedItem?.status) { await refreshDownloadedSize() }

        .cinematicBackground()
    }

    private func contentScroll(heroHeight: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.spacingShelfGap) {
                DetailHero(config: heroConfig, heroHeight: heroHeight) { url in
                    enlargedImage = IdentifiableURL(url: url)
                }

                // Round 14 (B1/B7): genre chips navigate to the
                // Movies tab's genre-filtered grid.
                GenreChipRow(genres: DetailFormatting.genreList(currentMovie.genre)) { genre in
                    pendingRoute = .genre(genre)
                }
                // Build 95 (FX-APP W7): one-shot section entrance —
                // the first content row under the hero joins the
                // page's staggered reading-order entrances (the
                // hero's own art settle lives in DetailHero; no
                // second hero animation is added here).
                .sectionAppear()

                // Build 96 (Detail #11): the provider's age
                // classification (build 93 C2#2) no longer renders
                // as this stray bordered row under the genre chips
                // — it is a chip in the HERO meta row now, passed
                // through heroConfig.ageRating. Same stored value,
                // same fail-closed rule (absent → no chip).

                DetailActionBar(
                    primaryTitle: resumeMs != nil ? L("detail.resume") : L("detail.watch_now"),
                    primarySubtitle: resumeMs.map { DetailFormatting.formatMs($0) },
                    primaryIcon: resumeMs != nil ? "play.circle.fill" : "play.fill",
                    progress: resumeProgress,
                    onPrimary: { presentMoviePlayer(resume: true) },
                    restartTitle: resumeMs != nil ? L("detail.restart") : nil,
                    onRestart: resumeMs != nil ? { presentMoviePlayer(resume: false) } : nil,
                    // C7: the trailer renders as its own tile below
                    // (backdrop + play badge) — not the action bar's
                    // text link — so it exists exactly once here.
                    trailerURL: nil
                )
                // Build 95 (FX-APP W7): one-shot section entrance
                // for the action bar, in reading order.
                .sectionAppear()

                // Build 78 (Style 1): favorite / download /
                // watchlist as the picked mockup's round glass
                // trio — the same three actions the square favorite
                // row, the download pill and the full-width
                // watchlist row performed (watchlist stays a state
                // SEPARATE from Favorites, with its own surface on
                // the Movies tab).
                DetailGlassActionsRow(
                    isFavorite: isFavorite,
                    onToggleFavorite: toggleFavorite,
                    isWatchlisted: watchlistStore.contains(playlistId: playlist.id, streamId: currentMovie.streamId),
                    onToggleWatchlist: {
                        // R6: the toggle carries a display snapshot
                        // so a later-vanished entry stays listed,
                        // marked unavailable (unchanged behavior).
                        watchlistStore.toggleMovie(
                            playlistId: playlist.id, streamId: currentMovie.streamId,
                            title: currentMovie.name, imageURL: currentMovie.streamIcon
                        )
                    }
                ) {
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
                            containerExtension: currentMovie.containerExtension,
                            glassCircle: true
                        )
                    } else {
                        EmptyView()
                    }
                }
                // Build 88 (mockup elevation): a soft accent glow
                // under the glass action trio — accent ONLY from
                // the existing token.
                // Build 95 (beauty): softened (0.22 → 0.16,
                // radius 16 → 14) — the page's one warm glow
                // belongs to the hero; this stays a whisper.
                .shadow(color: AppTheme.accent.opacity(0.16), radius: 14, x: 0, y: 4)
                // The same tight spacing as the trailer row; neutralizing the VStack spacing 20 with -10
                // DetailActionBar içindeki 10pt ritme hizalar.
                .padding(.top, -10)
                // Build 95 (FX-APP W7): one-shot section entrance
                // for the glass action trio, after the action bar.
                .sectionAppear()

                // Build 61 (B8, J1): add to a custom favorite group.
                FavoriteGroupMenuItems(
                    playlist: playlist,
                    item: FavoriteGroupStore.Item(
                        type: "vod",
                        itemId: String(currentMovie.streamId),
                        title: currentMovie.name,
                        imageURL: currentMovie.streamIcon
                    )
                )
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.top, -8)

                // Build 93 (C2#3): the movie watched toggle — the
                // episode semantics (a manual verdict over the
                // ≥90% history rule). The label flips with the
                // effective state, so the row also READS as the
                // watched indicator on this page.
                // Build 95 (ORG): moved UP into the action cluster
                // (Play bar → glass trio → favorite-group menu →
                // this toggle), mirroring the series page's
                // mark-watched row placement — it previously sat
                // below the loading/retry status rows, splitting
                // the page's actions into two places.
                Button {
                    movieWatchStore.setWatched(
                        !movieIsWatched,
                        playlistId: playlist.id,
                        streamId: movie.streamId,
                        historyWatched: movieHistoryWatched
                    )
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: movieIsWatched ? "eye.slash" : "checkmark.circle")
                            .font(.footnote.weight(.semibold))
                        Text(movieIsWatched ? L("series.mark_unwatched") : L("series.mark_watched"))
                            .font(.footnote.weight(.semibold))
                        Spacer()
                    }
                    .foregroundStyle(AppTheme.accent)
                    .contentShape(Rectangle())
                    // Build 95 (FX-APP W7, re-applied at merge on
                    // the toggle's ORG-relocated cluster position):
                    // the watched/unwatched label + icon swap eases
                    // with the app-wide content token instead of
                    // hard-cutting; nil under Reduce Motion.
                    .animation(Motion.animate(Motion.contentIn), value: movieIsWatched)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.top, -8)

                // Build 96 (Detail #13): once the download is
                // COMPLETE the row reports the actual on-disk
                // state ("Downloaded · 1.4 GB", read from the
                // local file) instead of the pre-download HEAD
                // probe, which previously showed identically
                // before and after and confirmed nothing.
                if downloadedItem?.downloadStatus == .completed, let downloadedSizeText {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(AppTheme.fontMetadata)
                            .foregroundStyle(AppTheme.statusSuccess)
                        Text(L("detail.downloaded_size_format", downloadedSizeText))
                            .font(AppTheme.fontMetadata)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, -12)
                } else if let downloadSizeText {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle")
                            .font(AppTheme.fontMetadata)
                        Text(downloadSizeText)
                            .font(AppTheme.fontMetadata)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, -12)
                }

                // Build 93 (C2#5): while the metadata fetch is in
                // flight the page SAYS so. `isLoading` was written
                // by the fetch and read by nothing — an unenriched
                // movie opened as a half-empty page with no signal
                // that more was coming.
                if isLoading && !currentMovie.metadataLoaded {
                    HStack(spacing: 8) {
                        BrandedLoader(size: 22)
                        Text(L("detail.loading_movie"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, -8)
                }

                if metadataFetchFailed && !currentMovie.metadataLoaded {
                    // B7: non-blocking retry — a quiet row, never a
                    // page takeover.
                    Button {
                        Task { await fetchMovieInfo() }
                    } label: {
                        Label(L("common.try_again"), systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(PressOpacityButtonStyle())
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, -8)
                }

                // Build 78: the trailer card exists ONLY with a
                // validated trailer URL AND artwork to show — the
                // empty black box from the owner's recording is
                // gone by construction.
                // Build 96 (Detail #8): a valid trailer with NO
                // artwork no longer loses its trailer access —
                // the tile renders with a designed gradient +
                // play-badge placeholder instead of artwork, and
                // tapping opens the trailer IN-APP (Safari sheet)
                // rather than handing out to the browser.
                if let trailerURL {
                    trailerTile(url: trailerURL)
                        // Build 95 (FX-APP W7): one-shot section
                        // entrance for the trailer card.
                        .sectionAppear()
                        .sheet(isPresented: $trailerPresented) {
                            SafariView(url: trailerURL)
                                .ignoresSafeArea()
                        }
                }

                if let plot = currentMovie.plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
                    DetailPlotBlock(plot: plot)
                        .padding(.top, 4)
                        // Build 95 (FX-APP W7): one-shot section
                        // entrance for the plot block — it also
                        // softens the block's arrival when the
                        // metadata fetch lands it after first paint.
                        .sectionAppear()
                }

                if let director = currentMovie.director?.trimmingCharacters(in: .whitespacesAndNewlines), !director.isEmpty {
                    // C7: director names are tappable — they browse
                    // that person's titles in this catalog.
                    // Build 92 (feature): the browse is now the
                    // filmography SHEET (every OTHER title with
                    // that person), not a push.
                    DetailInfoTextBlock(label: L("movie.director"), value: director) { person in
                        filmographyPerson = PersonFilmographyTarget(name: person)
                    }
                    // Build 95 (FX-APP W7): one-shot section
                    // entrance for the metadata blocks, in reading
                    // order (director → release → country →
                    // original title → format).
                    .sectionAppear()
                }

                if let cast = currentMovie.cast?.trimmingCharacters(in: .whitespacesAndNewlines), !cast.isEmpty {
                    // Build 65 (Cinematic detail) / build 78
                    // (shared component): the cast renders as the
                    // mockup's round-avatar row. Provider data
                    // carries cast NAMES only; each avatar starts
                    // as a monogram of the REAL name and swaps in
                    // a real photo ONLY when the build-80
                    // CastPhotoResolver verifies one for that name
                    // (Wikidata/Wikipedia, wrong-person-guarded —
                    // see DetailCastRow/CastAvatarView). Tapping
                    // still browses that person's titles (the C7
                    // person route), and the full list scrolls —
                    // nothing is clipped away.
                    DetailCastRow(names: DetailFormatting.peopleList(cast)) { person in
                        // Build 92 (feature): filmography sheet,
                        // as the director block above.
                        filmographyPerson = PersonFilmographyTarget(name: person)
                    }
                    // Build 81 (item 8): cast row fades/rises in.
                    .sectionAppear()
                }

                // Build 61 (B8, metadata completion): the remaining
                // get_vod_info field the provider returned — country
                // — shown ONLY when present.
                // Build 95 (dedup): the standalone Release Date block
                // that stood here is REMOVED — the hero meta row
                // (DetailHeroMetaRow via heroConfig) already renders
                // the date exactly once: the FULL releaseDate string
                // as its calendar chip when the record carries one,
                // the bare year otherwise. No information is lost;
                // the repetition is. (The "meta.release_date" key
                // was removed from all locales in build 96 — zero
                // references remained.)
                if let country = currentMovie.country?.trimmingCharacters(in: .whitespacesAndNewlines), !country.isEmpty {
                    DetailInfoTextBlock(label: L("meta.country"), value: country)
                        // Build 95 (FX-APP W7): section entrance,
                        // as the director block above.
                        .sectionAppear()
                }

                // Build 93 (C2#2): the title in its original
                // language — shown only when the provider stored
                // one AND it differs from the display title.
                if let original = currentMovie.originalName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !original.isEmpty, original != currentMovie.name {
                    DetailInfoTextBlock(label: L("meta.original_title"), value: original)
                        // Build 95 (FX-APP W7): section entrance,
                        // as the director block above.
                        .sectionAppear()
                }

                // Build 96 (Detail #5): imported-subtitle
                // availability — the file names the user already
                // imported for this title, from
                // ImportedSubtitleStore. Embedded audio/subtitle
                // track lists are NOT shown: the payload carries
                // none and no probe exists (fail-closed).
                if !importedSubtitleNames.isEmpty {
                    DetailInfoTextBlock(
                        label: L("player.subtitle_import.section"),
                        value: importedSubtitleNames.joined(separator: ", ")
                    )
                    .sectionAppear()
                }

                // B7: the container extension is real record data —
                // shown on the detail page.
                // Build 95 (dedup): ONLY when there is no Versions
                // list — when editions.count > 1 the editionsSection
                // directly below renders every edition's extension,
                // including the current edition's own row (the
                // checkmarked one, same record, same
                // containerExtension), so a standalone Format block
                // would repeat that row's value verbatim.
                if editions.count <= 1, let ext = currentMovie.containerExtension?.trimmingCharacters(in: .whitespaces), !ext.isEmpty {
                    DetailInfoTextBlock(label: L("movie.format"), value: ext.uppercased())
                        // Build 95 (FX-APP W7): section entrance,
                        // as the director block above.
                        .sectionAppear()
                }

                if editions.count > 1 {
                    editionsSection
                        // Build 90: the build-81 section entrance
                        // the cast / More Like This sections on
                        // this page already carry (EffectsGate-
                        // stilled under Reduce Motion).
                        .sectionAppear()
                }

                if !franchiseItems.isEmpty {
                    franchiseSection
                        // Build 90: section entrance, as above.
                        .sectionAppear()
                }

                // Build 92 (feature): More from this director —
                // every OTHER movie in the catalog with the same
                // director, from stored metadata (see
                // computeRelated). A factual lookup shelf, not a
                // recommendation.
                if directorName != nil, !directorItems.isEmpty {
                    directorSection
                        .sectionAppear()
                }

                // Build 61 (B8, J2): More Like This renders only
                // with at least 3 same-genre matches.
                // Build 96 (Detail #10): the render threshold is
                // now ≥1 — admission is already gated by the
                // scorer's ≥3-point rule (build 95 errors fix: one
                // real genre match or equivalent), so a short
                // honest shelf beats no shelf at all.
                if !moreLikeThisItems.isEmpty {
                    moreLikeThisSection
                        // Build 81 (item 8): section entrance.
                        .sectionAppear()
                }
            }
            // Build 88 (F3): raised from 48 so the last section
            // always clears the floating tab bar.
            .padding(.bottom, 88)
        }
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

    /// Build 78: the trailer tile's artwork — the movie's real
    /// backdrop (poster fallback), the same chain the tile always
    /// used, hoisted into one place. Build 96 (Detail #8): nil no
    /// longer suppresses the tile — the tile renders its gradient
    /// placeholder instead (a trailer card with NO image at all
    /// was an empty black box on the owner's recording; an absent
    /// card silently dropped a valid trailer).
    private var trailerImageURL: URL? {
        ArtworkURL.backdropURL(from: currentMovie.backdropPath)
            ?? currentMovie.streamIcon.flatMap { ArtworkURL.posterURL(from: $0) }
    }

    /// C7 trailer tile (build 78 form): the movie's real backdrop
    /// (poster fallback) as a 16:9 card with the mockup's big glass
    /// play button. Build 96 (Detail #8): tapping presents the
    /// trailer in-app (Safari sheet — see the call site), and a
    /// movie with a valid trailer but NO artwork gets the same
    /// tile over a designed gradient placeholder — never an
    /// absent tile, never a black box.
    private func trailerTile(url: URL) -> some View {
        // Build 92 (a03): the tile sizes from its OWN container
        // (GeometryReader held to the 16:9 aspect), never the
        // device screen — the old `UIScreen.main` read hard-fit
        // one phone and broke under Split View / rotation.
        GeometryReader { geo in
            let tileWidth = geo.size.width
            let tileHeight = tileWidth * 9 / 16
            Button {
                trailerPresented = true
            } label: {
                ZStack {
                    if let trailerImageURL {
                        CachedImage(
                            url: trailerImageURL,
                            width: tileWidth,
                            height: tileHeight,
                            cornerRadius: AppTheme.cornerRadius,
                            contentMode: .fill,
                            iconName: "film",
                            // Build 95 (images): this tile is a
                            // FULL-WIDTH 16:9 surface — ~1,170 px wide
                            // on a 3x phone, wider on iPad — but it
                            // loaded on the .standard profile, whose
                            // 640 px decode cap forced every trailer
                            // backdrop to upscale soft. It now uses the
                            // same .high profile (2048 px cap) as the
                            // hero backdrop it mirrors; the source was
                            // already backdropURL (TMDB original).
                            loadProfile: .high
                        )
                    } else {
                        // Build 96 (Detail #8): no-artwork tile —
                        // the hero's no-art wash (accent easing
                        // into the surface) + a film glyph, so the
                        // trailer stays reachable and designed.
                        LinearGradient(
                            stops: [
                                .init(color: AppTheme.accent.opacity(0.32), location: 0),
                                .init(color: AppTheme.surface, location: 1)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "film")
                            .font(.largeTitle)
                            .foregroundStyle(.white.opacity(0.35))
                    }
                    // Build 95 (beauty): the trailer's glass play
                    // button gains the hero chips' hairline white
                    // rim and a soft drop shadow, so it sits ON
                    // the artwork like a designed control.
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 56, height: 56)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    Image(systemName: "play.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    VStack {
                        Spacer()
                        HStack {
                            Text(L("detail.trailer"))
                                .font(AppTheme.fontBadge)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.black.opacity(0.62)))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                                )
                            Spacer()
                        }
                        .padding(12)
                    }
                }
                .frame(height: tileHeight)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                // Build 95 (beauty): hairline rim over the clip
                // so the tile's edge reads cleanly on the page.
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                )
            }
            .buttonStyle(PressScaleButtonStyle())
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }

    /// C7 computations over the in-memory catalog, run once per
    /// movie off the main thread:
    /// - More Like This scoring: shared genres (3 pts each) + shared
    ///   cast/director (2 pts each) + year proximity (up to 2 pts,
    ///   decaying over a decade); ties break by normalized rating,
    ///   then recency. THE one More Like This implementation.
    /// - Franchise group: same normalized base title, ≥2 members.
    /// - Duplicate editions: same normalized title + release year.
    /// - Director shelf (build 92): every OTHER movie listing the
    ///   same director — the first listed director that has any —
    ///   best rated first. A factual metadata lookup, no scoring.
    private func computeRelated() async {
        let snapshot = contentStore.vodStreams.map(\.stream)
        let source = currentMovie
        let result = await Task.detached(priority: .utility) {
            () -> (more: [DBVODStream], franchise: [DBVODStream], editions: [DBVODStream], directorItems: [DBVODStream], directorName: String?, rationale: (kind: String, value: String)?) in
            let myGenres = Set(DetailFormatting.genreList(source.genre).map { $0.lowercased() })
            let myPeople = Set(
                (DetailFormatting.peopleList(source.cast) + DetailFormatting.peopleList(source.director))
                    .map { $0.lowercased() }
            )
            let myYear = DetailFormatting.releaseYear(from: source.releaseDate)
            let myCategory = source.categoryId

            var scored: [(movie: DBVODStream, score: Double, rating: Double, added: Int)] = []
            scored.reserveCapacity(64)
            // Build 95 (errors): two admission bugs let wrong
            // titles onto this shelf. (1) Any positive score
            // admitted a candidate, and year proximity ALONE
            // scores up to 2 pts (plus 0.5 for sharing the
            // provider category) — so an unrelated movie from
            // the same year, or anything in the same category,
            // qualified as "More Like This"; when the source
            // had no genre/people metadata at all, the shelf
            // was effectively random same-year titles. The
            // series page's implementation of this same scorer
            // already gates at ≥3 (one real genre match) and
            // returns nothing when there is nothing to group
            // by — the movie page now matches it. (2) Another
            // EDITION of the same title (same normalized name,
            // different streamId) scored at the maximum and
            // topped the shelf — the title recommending itself;
            // editions belong to the Editions/Franchise
            // shelves below, never here.
            let myNameKey = MovieCatalogNaming.normalizedTitle(source.name)
            for candidate in snapshot where candidate.streamId != source.streamId {
                if !myNameKey.isEmpty,
                   MovieCatalogNaming.normalizedTitle(candidate.name) == myNameKey { continue }
                var score = 0.0
                let genres = Set(DetailFormatting.genreList(candidate.genre).map { $0.lowercased() })
                score += 3.0 * Double(genres.intersection(myGenres).count)
                let people = Set(
                    (DetailFormatting.peopleList(candidate.cast) + DetailFormatting.peopleList(candidate.director))
                        .map { $0.lowercased() }
                )
                score += 2.0 * Double(people.intersection(myPeople).count)
                if let myYear, let year = DetailFormatting.releaseYear(from: candidate.releaseDate) {
                    let diff = abs(myYear - year)
                    if diff < 10 { score += 2.0 * (1.0 - Double(diff) / 10.0) }
                }
                // Same provider category stays a weak signal (the
                // round-10 relation), far below a real genre match.
                if let myCategory, candidate.categoryId == myCategory { score += 0.5 }
                guard score >= 3 else { continue }
                scored.append((
                    movie: candidate,
                    score: score,
                    rating: ContentRating.normalizedRating10(rating: candidate.rating, rating5Based: candidate.rating5Based) ?? -1,
                    added: candidate.added.flatMap(Int.init) ?? Int.min
                ))
            }
            scored.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                if a.rating != b.rating { return a.rating > b.rating }
                return a.added > b.added
            }
            // Build 95 (dedup): NOT prefixed here — the cross-shelf
            // dedup at the end of this computation filters this
            // list, then caps it, so excluded titles backfill
            // instead of shrinking the shelf.
            var more = Array(scored.map(\.movie))

            let base = MovieCatalogNaming.franchiseBase(source.name)
            var franchise: [DBVODStream] = []
            if !base.isEmpty {
                franchise = snapshot
                    .filter { $0.streamId != source.streamId && MovieCatalogNaming.franchiseBase($0.name) == base }
                    .sorted { a, b in
                        let ya = DetailFormatting.releaseYear(from: a.releaseDate) ?? Int.max
                        let yb = DetailFormatting.releaseYear(from: b.releaseDate) ?? Int.max
                        if ya != yb { return ya < yb }
                        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                    }
            }

            let nameKey = MovieCatalogNaming.normalizedTitle(source.name)
            var editions: [DBVODStream] = []
            if !nameKey.isEmpty {
                editions = snapshot
                    .filter {
                        MovieCatalogNaming.normalizedTitle($0.name) == nameKey
                            && DetailFormatting.releaseYear(from: $0.releaseDate) == myYear
                    }
                    .sorted { $0.streamId < $1.streamId }
            }

            // Build 92 (feature): the director shelf — exact
            // person match over the stored director fields.
            var directorItems: [DBVODStream] = []
            var directorName: String? = nil
            for director in DetailFormatting.peopleList(source.director) {
                let key = director.lowercased()
                let matches = snapshot.filter { candidate in
                    candidate.streamId != source.streamId
                        && DetailFormatting.peopleList(candidate.director)
                            .contains { $0.lowercased() == key }
                }
                if !matches.isEmpty {
                    directorName = director
                    directorItems = matches.sorted { a, b in
                        let r1 = ContentRating.normalizedRating10(rating: a.rating, rating5Based: a.rating5Based) ?? -1
                        let r2 = ContentRating.normalizedRating10(rating: b.rating, rating5Based: b.rating5Based) ?? -1
                        if r1 != r2 { return r1 > r2 }
                        let t1 = a.added.flatMap(Int.init) ?? Int.min
                        let t2 = b.added.flatMap(Int.init) ?? Int.min
                        return t1 > t2
                    }
                    break
                }
            }
            // Build 95 (dedup): a title appears in AT MOST ONE
            // shelf on this page. The shelves overlap by
            // construction: a duplicate edition (same normalized
            // title + year) also matches the franchise base, a
            // sequel by the same director also lands in the
            // director shelf, and both score into More Like This
            // on shared genre/people/year — so the same poster
            // card could render two or three times on one page.
            // Priority follows the page's own section order —
            // Versions (editions) > Collection (franchise) > More
            // from this director > More Like This — and identity
            // is the catalog ROW id (editions can share a
            // streamId, so streamId cannot key this). No shelf
            // loses its identity: each keeps every title not
            // already claimed by a higher-priority shelf, and
            // More Like This backfills from the full scored list
            // before its cap is applied.
            let editionIDs = Set(editions.map(\.id))
            franchise = franchise.filter { !editionIDs.contains($0.id) }
            let franchiseIDs = Set(franchise.map(\.id))
            directorItems = directorItems.filter {
                !editionIDs.contains($0.id) && !franchiseIDs.contains($0.id)
            }
            let claimedIDs = editionIDs
                .union(franchiseIDs)
                .union(Set(directorItems.map(\.id)))
            more = Array(more.filter { !claimedIDs.contains($0.id) }.prefix(15))

            // Build 96 (Detail #10): the shelf's rationale — the
            // genre shared with the most shelf titles (ties break
            // by the source's own genre order), else the person
            // shared with the most. Counted from the FINAL shelf
            // and the scorer's own inputs, so the line can only
            // ever state a relation that actually admitted titles.
            var rationale: (kind: String, value: String)? = nil
            let sourceGenres = DetailFormatting.genreList(source.genre)
            var genreCounts: [String: Int] = [:]
            for item in more {
                for genre in Set(DetailFormatting.genreList(item.genre).map { $0.lowercased() })
                where myGenres.contains(genre) {
                    genreCounts[genre, default: 0] += 1
                }
            }
            if let topGenre = sourceGenres.first(where: {
                (genreCounts[$0.lowercased()] ?? 0) == (genreCounts.values.max() ?? 0)
                    && (genreCounts[$0.lowercased()] ?? 0) > 0
            }) {
                rationale = (kind: "genre", value: topGenre)
            } else {
                let sourcePeople = DetailFormatting.peopleList(source.cast) + DetailFormatting.peopleList(source.director)
                var peopleCounts: [String: Int] = [:]
                for item in more {
                    let people = Set(
                        (DetailFormatting.peopleList(item.cast) + DetailFormatting.peopleList(item.director))
                            .map { $0.lowercased() }
                    )
                    for person in people where myPeople.contains(person) {
                        peopleCounts[person, default: 0] += 1
                    }
                }
                if let topPerson = sourcePeople.first(where: {
                    (peopleCounts[$0.lowercased()] ?? 0) == (peopleCounts.values.max() ?? 0)
                        && (peopleCounts[$0.lowercased()] ?? 0) > 0
                }) {
                    rationale = (kind: "person", value: topPerson)
                }
            }

            return (more, franchise, editions, Array(directorItems.prefix(15)), directorName, rationale)
        }.value
        guard !Task.isCancelled else { return }
        moreLikeThisItems = result.more
        franchiseItems = result.franchise
        editions = result.editions
        directorItems = result.directorItems
        directorName = result.directorName
        moreLikeThisRationale = result.rationale
    }

    /// C7: one HEAD request for the movie's remote file; the size is
    /// shown only when the server actually sends a Content-Length.
    private func fetchDownloadSize() async {
        downloadSizeText = nil
        guard let url = PlaybackURLBuilder(playlist: playlist).movieURL(
            streamId: currentMovie.streamId,
            containerExtension: currentMovie.containerExtension
        ) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        // Build 96 (headers, F5): HEAD probes carry the playlist's
        // headers + UA like playback; a gated panel otherwise
        // refuses and the size silently never shows.
        playlist.applyCustomHeaders(to: &request)
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.expectedContentLength > 0 else { return }
        // Build 95 (TYPO): the ONE file-size format (DetailFormatting).
        let size = DetailFormatting.fileSizeText(http.expectedContentLength)
        guard !Task.isCancelled else { return }
        downloadSizeText = L("download.file_size_format", size)
    }

    /// Build 96 (Detail #13): the completed download's size from
    /// the LOCAL FILE's own bytes (via its stored relative path),
    /// so the detail row confirms real on-disk state. Any failure
    /// (no record, not completed, file gone) leaves the text nil
    /// and the HEAD-probe row in charge — never an estimate.
    private func refreshDownloadedSize() async {
        downloadedSizeText = nil
        guard let item = downloadedItem, item.downloadStatus == .completed,
              let fileURL = try? DownloadStorage.absoluteURL(forRelativePath: item.localPath),
              let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let bytes = (attrs[.size] as? NSNumber)?.int64Value, bytes > 0 else { return }
        guard !Task.isCancelled else { return }
        downloadedSizeText = DetailFormatting.fileSizeText(bytes)
    }

    /// Build 93 (C2#6): the same HEAD approach as fetchDownloadSize,
    /// once per edition row — each edition is a different remote
    /// file (its own extension), so each gets its own probe.
    /// Sequential and cancellable; a failed probe leaves that
    /// edition's size unknown (no row decoration, no retry loop).
    private func loadEditionSizes() async {
        let builder = PlaybackURLBuilder(playlist: playlist)
        for edition in editions where editionSizes[edition.id] == nil {
            if Task.isCancelled { return }
            guard let url = builder.movieURL(
                streamId: edition.streamId,
                containerExtension: edition.containerExtension
            ) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            request.timeoutInterval = 8
            // Build 96 (headers, F5): playlist headers + UA, as in fetchDownloadSize.
            playlist.applyCustomHeaders(to: &request)
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  http.expectedContentLength > 0 else { continue }
            // Build 95 (TYPO): the ONE file-size format (DetailFormatting).
            editionSizes[edition.id] = DetailFormatting.fileSizeText(http.expectedContentLength)
        }
    }

    private func presentMoviePlayer(resume: Bool) {
        Task {
            // Build 63 (item 6): bounded lookup — Play presents
            // within ~1.5 s worst case, streaming from the remote
            // URL if the local-file check can't answer in time.
            let localURL = await DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(vod: playlist.id, streamId: currentMovie.streamId),
                timeout: 1.5
            )
            await MainActor.run {
                presentMoviePlayer(resume: resume, localOverrideURL: localURL)
            }
        }
    }

    private func presentMoviePlayer(resume: Bool, localOverrideURL: URL?) {
        // resumeMs is limited (finished movie → nil); using the raw lastTimeMs was jumping to the end
        // even when "Watch" was pressed on a finished movie.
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
        // If there is a downloaded file, skip the queue and play as a single movie from the local file.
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
        guard url.path != "/dev/null" else {
            // Build 63 (item 6): was a silent return — the tap
            // looked dead. Surface the plain failure instead.
            showPlayFailure = true
            return
        }
        // Build 95 (TYPO): the player subtitle carried the raw
        // ISO release date; it now carries the year, the same
        // date granularity every other meta line uses.
        let parts = [currentMovie.genre, DetailFormatting.year(from: currentMovie.releaseDate)].compactMap { $0 }.filter { !$0.isEmpty }
        playerOverlay.present(skipDownloadCheck: localOverrideURL != nil, playlistId: playlist.id) {
            PlayerView(
                url: url,
                title: currentMovie.name,
                subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
                // Build 95 (images): the player / Now Playing
                // artwork gets the detail-grade poster (TMDB
                // w780 via posterURL), not the w500 grid default
                // `url(from:)` serves — the player surface is far
                // larger than a grid cell. Non-TMDB values pass
                // through posterURL untouched, as before.
                artworkURL: currentMovie.streamIcon.flatMap { ArtworkURL.posterURL(from: $0) },
                isLiveStream: false,
                playlistId: playlist.id,
                streamId: String(currentMovie.streamId),
                type: "vod",
                resumeTimeMs: r,
                containerExtension: currentMovie.containerExtension,
                // Build 61 (B10, G2): playlist User-Agent to the engine load path.
                userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                // Build 61 (FA, F-2/G2): custom headers alongside the UA.
                customHeaders: playlist.customHeaders,
                onNavigateToDetail: navigateToDetail
            )
        }
    }

    private func fetchMovieInfo() async {
        isLoading = true
        metadataFetchFailed = false
        let client = XtreamAPIClient(playlist: playlist)
        do {
            let response = try await client.getVODInfo(vodId: movie.streamId)

            // Copy the @Query-backed currentMovie on the MAIN actor: the write closure
            // runs on GRDB's background writer queue, and reading SwiftUI property-wrapper
            // state from there is a data race.
            let base = await MainActor.run { currentMovie }
            let saved: DBVODStream = try await AppDatabase.shared.write { db in
                var updatedMovie = base
                updatedMovie.metadataLoaded = true
                // Build 93: the mapping is the ONE shared
                // VODInfoApplier (the category pages' bounded
                // enrichment persists identical data).
                VODInfoApplier.apply(response.info, to: &updatedMovie)
                try updatedMovie.update(db)
                return updatedMovie
            }

            await MainActor.run {
                PlaylistContentStore.shared.applyVODMetadata(saved)
                self.isLoading = false
            }
        } catch {
            // Round 14 (B7): failure is non-blocking — the page keeps
            // rendering from the local record; only the quiet retry
            // row appears.
            await MainActor.run {
                self.metadataFetchFailed = true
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
                // Build 61 (B8, R6): snapshot for the unavailable state.
                if isFavorite {
                    FavoriteSnapshotStore.shared.remove(playlistId: playlist.id, type: "vod", streamId: movie.streamId)
                } else {
                    FavoriteSnapshotStore.shared.record(playlistId: playlist.id, type: "vod", streamId: movie.streamId, title: movie.name, imageURL: movie.streamIcon)
                }
            } catch {
                Log.error("MovieDetail", "Failed to toggle favorite: \(error.localizedDescription)")
            }
        }
    }

}
