import SwiftUI
import Foundation
import Combine
import GRDB
import GRDBQuery

/// Combined recompute trigger for `SeriesView` (round 8, audit A2 — the
/// `HomeRecomputeToken` pattern): one Equatable token over both inputs
/// `recomputeFilter()` reads, so the two passes run once per real change
/// instead of once per `.task(id:)` modifier.
private struct SeriesRecomputeToken: Equatable {
    let loaded: Bool
    let hidden: Set<String>
    /// Round 20 (R20-5): the series row count, so the pass re-runs
    /// the moment the series fetch publishes (the store publishes
    /// live → vod → series progressively) instead of waiting for
    /// `streamsLoaded`, which only flips after the LAST type lands.
    var seriesCount: Int = 0
    var rankingsStamp: String = ""
    /// Saved category drag order (CategoryOrderStore): a reorder in
    /// the picker must re-run the pass that sorts the shelves.
    var order: [String] = []
}

/// Round 14 (B8): per-series in-progress state for the Series tab
/// shelves, derived from REAL watch history in one DB pass — the
/// latest episode's progress fraction and its season/episode numbers
/// for the "S# • E#" position line.
struct SeriesProgressInfo: Equatable {
    let progress: Double
    let seasonNumber: Int?
    let episodeNumber: Int?

    var positionText: String? {
        guard let episodeNumber else { return nil }
        if let seasonNumber {
            return "S\(seasonNumber) • E\(episodeNumber)"
        }
        return "E\(episodeNumber)"
    }
}

struct SeriesView: View {
    let playlist: Playlist
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @ObservedObject private var orderStore = CategoryOrderStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var pendingSeriesDetail: DBSeries?

    private var pickerEntries: [CategoryPickerSheet.Entry] {
        // Build 61 (B8, Z6): empty categories are not jump targets
        // unless the user shows empty categories.
        let visible = EmptyCategoryVisibility.visible(contentStore.seriesCategories) {
            contentStore.seriesItemsByCategoryId[$0.id]?.count ?? 0
        }
        let ordered = orderStore.applyOrder(visible, playlistId: playlist.id, type: "series") { $0.id }
        // Build 95 (ORG, W5): the jump list mirrors the shelves —
        // a provider that lists the same category NAME twice gets
        // ONE entry, the first category of that name (the shelf
        // the shelves stack renders and the scroll target that
        // exists), carrying the merged count of every category
        // sharing the name. (The Movies tab's build-95 W4 fix,
        // same defect.)
        var seenNames = Set<String>()
        var entries: [CategoryPickerSheet.Entry] = []
        for cat in ordered {
            let nameKey = seriesCategoryNameKey(cat.name)
            guard seenNames.insert(nameKey).inserted else { continue }
            // Build 96 (ERRORS-X, X-13): the PROCESSED shelf
            // count — the exact source the category shelves
            // render and badge (`shelfItemsByCategory`, the
            // build-80 deduped/merged shelf buckets published
            // by `recomputeFilter`, keyed by the first category
            // of each name, exactly like this entry). The raw
            // merged bucket sum this replaced also counted
            // series an earlier rail already showed, so the
            // picker could claim more items than the shelf it
            // jumps to.
            let shelfCount = shelfItemsByCategory[cat.id]?.count ?? 0
            entries.append(CategoryPickerSheet.Entry(id: cat.id, name: seriesCategoryDisplayName(cat.name), count: shelfCount))
        }
        return entries
    }

    /// Build 95 (ORG, W5): the category chips row's categories —
    /// the display categories with duplicate NAMES collapsed to
    /// the first of each name, exactly the merge the shelves
    /// stack renders (build 80, item 12), so a category never
    /// appears twice on this screen (once as a chip, once merged
    /// away below). Hidden and (by default) empty categories are
    /// already excluded from `displayCategories`.
    private var chipCategories: [DBCategory] {
        var seenNames = Set<String>()
        return displayCategories.filter {
            seenNames.insert(seriesCategoryNameKey($0.name)).inserted
        }.map { category in
            // Build 96 (Series #2): chips render `category.name`
            // inside the shared SectionCategoryChips component —
            // hand it a display copy carrying the CLEANED name
            // (id and all other fields untouched; the stored
            // record is never mutated).
            var copy = category
            copy.name = seriesCategoryDisplayName(category.name)
            return copy
        }
    }

    /// Build 95 (ORG, W5): a category's items for the chip grid —
    /// for a name the provider listed more than once, the merged
    /// items of every category sharing that name (deduplicated
    /// by series id, first category first), matching the merged
    /// shelf below; a uniquely named category keeps its own
    /// bucket untouched.
    private func mergedCategoryItems(for category: DBCategory) -> [SeriesWithCategory] {
        let nameKey = seriesCategoryNameKey(category.name)
        let sameName = displayCategories.filter {
            seriesCategoryNameKey($0.name) == nameKey
        }
        guard sameName.count > 1 else { return displayItemsByCategory[category.id] ?? [] }
        var seen = Set<Int>()
        var merged: [SeriesWithCategory] = []
        for cat in sameName {
            for item in displayItemsByCategory[cat.id] ?? [] where seen.insert(item.series.seriesId).inserted {
                merged.append(item)
            }
        }
        return merged
    }

    // Round 5: the native `.searchable` is GONE (same treatment Live got
    // in round 3 and Movies got this round) — the tab's ONE search entry
    // is the HomeSearchBar in the header, opening the global SearchView.
    // Build 80 (item 4) SUPERSEDES this: a REAL CatalogSearchField in
    // the header now filters this tab in place.

    // Round 5: unified content pattern — filter chips.
    // Round 8 (D-4/D-5): the Favorites and History chips were removed —
    // they duplicated the nav-bar star's FavoritesView and the Continue
    // Watching row, now the ONE entry for each. Remaining chips are
    // pure orderings: All (shelves) and Newest (the catalog's
    // `lastModified` ordering, extended cut). Their grids/queries went.
    @State private var selectedChip: ContentChip = .all
    /// Build 65 (inside-sections): category chip selection — nil
    /// shows the shelf stack; a category id swaps it for that
    /// category's poster grid.
    @State private var selectedCategoryId: String? = nil
    @State private var categoryVisibleCount = 90

    @State private var displayCategories: [DBCategory] = []
    @State private var displayItemsByCategory: [String: [SeriesWithCategory]] = [:]
    // Build 80 (item 12): deduped SHELF presentation (see VODView).
    @State private var shelfCategories: [DBCategory] = []
    @State private var shelfItemsByCategory: [String: [SeriesWithCategory]] = [:]
    @State private var recentlyAddedSeries: [DBSeries] = []
    // Build 90: the old `newestSeries` state was removed — it
    // was computed every recompute pass and read NOWHERE (the
    // Newest grid paginates `newestAll`; the shelves use
    // recentlyAddedSeries). Dead state, dead per-pass work.
    @State private var topRatedSeries: [DBSeries] = []
    // Build 91 (O5, owner — "المفروض عشوائي كل ما تدخل"): the
    // hero pick was the deterministic head of the ranked pool,
    // so the Series tab showed the SAME picture on every
    // entry. The eligible pool's order is now shuffled ONCE
    // per entry and pinned by series id for the whole visit
    // (applyHeroOrderPin at the end of recomputeFilter — the
    // B-HOME pattern from HomeView): recompute passes re-apply
    // the pin instead of re-dealing, so the hero never jumps
    // while browsing. The shelves keep their ranked order;
    // Continue Watching never shuffles.
    @State private var heroOrderPin: [Int] = []
    @State private var heroEntryShufflePending = true
    /// B8: seriesId (string key) → in-progress state for shelf cards.
    @State private var progressBySeriesId: [String: SeriesProgressInfo] = [:]
    /// Build 61 (B8, C5): per-series watched % over loaded episodes.
    @State private var watchedPercentBySeriesId: [String: Int] = [:]
    /// Build 61 (B8, C2): the series Watch Later list, resolved
    /// against the loaded catalog in watchlist order.
    @ObservedObject private var watchlistStore = WatchlistStore.shared

    /// Build 95 (speed, grids): memoized in state, refreshed by
    /// the watchlistToken task below — as a computed property this
    /// re-ran a full-catalog scan (~8.5k records) on EVERY body
    /// evaluation, including scroll-anchor state writes during
    /// scrolling (the Movies tab's identical fix).
    @State private var watchlistSeries: [DBSeries] = []

    /// O(1) change signal for the watchlist resolution: the
    /// store's mutation version plus the catalog's load state and
    /// size.
    private var watchlistToken: String {
        "\(watchlistStore.version)#\(contentStore.streamsLoaded)#\(contentStore.seriesItems.count)"
    }

    private func resolveWatchlistSeries() {
        let ids = watchlistStore.seriesIds(playlistId: playlist.id)
        guard !ids.isEmpty else { watchlistSeries = []; return }
        let wanted = Set(ids)
        var found: [Int: DBSeries] = [:]
        for item in contentStore.seriesItems where wanted.contains(item.series.seriesId) {
            found[item.series.seriesId] = item.series
        }
        watchlistSeries = ids.compactMap { found[$0] }
    }
    /// Full `lastModified`-desc ordering for the paginated Newest
    /// grid (the shared ranking is capped at 60).
    @State private var newestAll: [DBSeries] = []
    @State private var newestVisibleCount = 90
    private static let newestPageSize = 90
    // Build 88 (Part 2-B): the round-15 shelf replay token is
    // gone with the shelves it fed. Build 95 (FX-APP W6): the
    // shared CatalogShelfRow owns NO entrance — the call sites
    // below carry it (sectionAppear on the lead shelves,
    // shelfEntrance on the category shelves).

    init(playlist: Playlist) {
        self.playlist = playlist
    }

    @State private var showingCategoryPicker = false
    @State private var pendingScrollTarget: String? = nil
    // Build 61 fixer (O9): scroll restoration for the Series shelf
    // list — the category shelf at the top anchor, persisted per
    // playlist via ScrollAnchorStore. Applies to the All (shelves)
    // chip only; the Newest grid keeps its own behaviour.
    @State private var scrollAnchorID: String? = nil
    // Build 80 (item 4): REAL in-tab search state — same fix as the
    // Movies tab (the old bar was a fake field opening a sheet; the
    // tab itself filtered nothing).
    @State private var tabSearchText = ""
    @State private var tabDebouncedQuery = ""
    @State private var tabSearchResults: [SeriesWithCategory] = []
    @State private var tabSearchVisibleCount = 90
    /// Build 92 (a03 pattern): the tab's OWN container width,
    /// tracked at runtime by the `.onGeometryChange` on the
    /// body — the featured hero sizes from it, never from the
    /// device screen.
    @State private var tabContainerWidth: CGFloat = 0
    /// Build 90 (RC2a): per-shelf window-prefetch batches the
    /// category shelves started, keyed by category id, so a
    /// shelf's disappearance retracts them too (build 89 and
    /// earlier retracted only the head batch — see
    /// stopSeriesPrefetch).
    @State private var seriesWindowPrefetchURLs: [String: [URL]] = [:]

    var body: some View {
        Group {
            if displayCategories.isEmpty {
                // Round 20 (R20-5): the Home tab's round-12 guard,
                // which this tab never got. Phase 1 of the catalog
                // load sets isLoading=false with categories only,
                // while streamsLoaded stays false until ALL of phase
                // 2 lands — the old condition fell through to
                // "No category found" for that whole window on every
                // cold open (owner recording, build 54). Until the
                // streams have actually loaded (and there is no error
                // to show instead), an empty display set means
                // LOADING, not empty.
                if contentStore.isLoading || playlist.id != contentStore.activePlaylistId
                    || (!contentStore.streamsLoaded && contentStore.loadError == nil) {
                    VStack(spacing: 16) {
                        BrandedLoader()
                        Text(contentStore.loadingMessage ?? L("series.empty.preparing"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError = contentStore.loadError {
                    CatalogLoadErrorView(message: loadError) {
                        Task { await contentStore.loadPlaylist(playlist) }
                    }
                } else {
                    VStack(spacing: 16) {
                        // Build 95 (beauty): the empty state gets the
                        // app's card language — the section glyph sits
                        // in an elevated medallion with the shared
                        // hairline border, tinted with the section
                        // color, instead of a bare gray icon floating
                        // on the background.
                        Image(systemName: "play.tv")
                            .font(.largeTitle)
                            .foregroundStyle(SectionTheme.series)
                            .frame(width: 76, height: 76)
                            .background(Circle().fill(AppTheme.elevated))
                            .overlay(Circle().strokeBorder(AppTheme.cardBorderColor, lineWidth: 1))
                        // Build 96 (Series #12): this branch
                        // borrowed the LIVE tab's string and
                        // offered no action. It now names this
                        // section and offers the same refresh the
                        // pull-to-refresh gesture runs.
                        Text(L("series.empty.no_categories"))
                            .foregroundColor(.secondary)
                        Button(L("series.empty.refresh")) {
                            Task { await contentStore.refreshFromNetwork(playlist: playlist, only: .series) }
                        }
                        .buttonStyle(.bordered)
                        .tint(SectionTheme.series)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                // Build 89 (item 3): the header (search field +
                // count + chips) is the FIRST element of the scroll
                // content — the owner ordered the top block to move
                // with scrolling. This is NOT the build-80 construct
                // that left the field dead in build 81:
                // (1) the header sits OUTSIDE the ScrollViewReader —
                // the reader wraps only the content branches below
                // it, so no scrollTo/anchor machinery touches it;
                // (2) the bound .scrollPosition(id:) anchor and
                // restoreScrollAnchor's position re-assertion are
                // GONE — restoration is a one-shot proxy.scrollTo
                // fired on appear / chip / category changes only,
                // and top-shelf persistence is a passive visibility
                // report (onScrollTargetVisibilityChange on the
                // shelves stack) that never moves the scroll view;
                // (3) the header's tree position is fixed — first
                // child of the content stack, outside every
                // conditional branch — so the recompute pass cannot
                // churn the field's identity. The search wiring
                // (the debounce + filter tasks on the outer Group)
                // is byte-identical to build 88.
                ScrollView {
                    VStack(spacing: 0) {
                        tabHeader

                        ScrollViewReader { proxy in
                        VStack(spacing: 0) {
                        // The chips swap the scroll content — All keeps
                        // the shelves; Newest renders its grid.
                        // Build 80 (item 4): an active in-tab search
                        // replaces the chip content entirely; clearing
                        // the field restores it exactly.
                        if !tabDebouncedQuery.isEmpty {
                            tabSearchResultsGrid
                        } else {
                        switch selectedChip {
                        case .all:
                            // Build 65 (inside-sections design):
                            // the Series tab gains the featured
                            // hero it never had (the Movies tab's
                            // B7 hero is the model), then the
                            // category chips; a chip selection
                            // swaps the shelves for that category's
                            // poster grid.
                            if let featured = featuredSeries {
                                SeriesFeaturedHero(playlist: playlist, series: featured, containerWidth: tabContainerWidth) {
                                    pendingSeriesDetail = featured
                                } onPlay: {
                                    presentFeaturedSeriesPlayer(featured)
                                }
                                // Build 95 (FX-APP W6): a featured-item
                                // change CROSSFADES on the shared hero
                                // token, keyed on the item's identity —
                                // the hero art itself is untouched
                                // (HeroPosterCard still shows it
                                // complete, no crop change).
                                .id(featured.seriesId)
                                .transition(.opacity)
                                .animation(Motion.animate(Motion.heroSwap), value: featured.seriesId)
                            }

                            if chipCategories.count > 1 {
                                SectionCategoryChips(
                                    categories: chipCategories,
                                    selectedCategoryId: $selectedCategoryId
                                )
                                .padding(.bottom, 8)
                            }

                            if let selectedCategoryId,
                               let category = displayCategories.first(where: { $0.id == selectedCategoryId }) {
                                categoryGrid(for: category)
                            } else {
                            ContinueWatchingRow(
                                playlist: playlist,
                                typeFilter: "series",
                                destination: {
                                    WatchHistoryListView(playlist: playlist, typeFilter: "series") { item in
                                        presentSeriesHistoryItem(item)
                                    }
                                },
                                onPlay: { item in
                                    presentSeriesHistoryItem(item)
                                }
                            )
                            // Build 95 (FX-APP W6): one-shot section
                            // entrance, the detail page's own pattern
                            // in this file — the row sits in the plain
                            // (non-lazy) stack, so its state persists
                            // and the entrance never replays on scroll.
                            .sectionAppear()

                            // Build 88 (Part 2-B): the tab's shelves
                            // are the SHARED catalog components
                            // (Views/CatalogComponents.swift) — the
                            // same PosterCardView / CatalogShelfRow
                            // the Movies tab renders. Data inputs
                            // (rankings, dedupe, progress) are the
                            // unchanged build-87 state above; only
                            // the rendering moved.
                            // Build 95 (ORG, W5): the tab's section
                            // order — hero → category chips → Continue
                            // Watching → Recently Added → Popular
                            // Series → Watchlist → per-category
                            // shelves. This is the Movies tab's
                            // arrangement exactly: Continue Watching
                            // (resume) directly after the hero/chips,
                            // the two discovery shelves next, and the
                            // personal Watchlist shelf after them,
                            // before the category shelves. (Builds
                            // 88–94 rendered Popular above Recently
                            // Added on this tab.) There is no genre
                            // section on the tab — genre browsing
                            // lives in the detail pages' genre-chip
                            // landing (SeriesGenreGridView) and the
                            // category grids' genre filter, exactly
                            // as on the Movies tab.
                            if !recentlyAddedSeries.isEmpty {
                                CatalogShelfRow(
                                    title: L("recently_added.title"),
                                    items: recentlyAddedSeries,
                                    rowHeight: posterMetrics.shelfRowTotalHeight + 18,
                                    destination: { RecentlyAddedSeriesDetailView(playlist: playlist, items: recentlyAddedSeries) },
                                    cell: { series in
                                        NavigationLink {
                                            SeriesDetailView(playlist: playlist, series: series)
                                        } label: {
                                            seriesPosterCard(
                                                series,
                                                posterWidth: posterMetrics.shelfPosterWidth,
                                                posterHeight: posterMetrics.shelfPosterHeight,
                                                imageLoadProfile: .shelf,
                                                // Build 95 (dedup) had
                                                // hardcoded this false
                                                // (was true on EVERY
                                                // card). Build 96
                                                // (Series #5): the
                                                // FirstSeenStore badge —
                                                // only series that are
                                                // actually new chip.
                                                isNew: isNewBadge(series),
                                                captionText: seriesShelfCaption(series),
                                                watchProgress: progressBySeriesId[String(series.seriesId)]?.progress,
                                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId]
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        // Build 96 (Series #14): the
                                        // card menu pair, as in
                                        // SeriesCategoryContent.
                                        .contextMenu {
                                            SeriesCardMenuItems(playlist: playlist, series: series)
                                        }
                                        .seriesCardAccessibilityActions(playlist: playlist, series: series)
                                    }
                                )
                                // Build 90: head prefetch for this
                                // shelf too — the category shelves
                                // below always had it; the tab's
                                // three lead shelves never did, so
                                // their cards cold-loaded on open.
                                .onAppear { prefetchSeriesCovers(recentlyAddedSeries) }
                                .onDisappear { stopSeriesPrefetch(recentlyAddedSeries) }
                                // Build 95 (FX-APP W6, re-applied at
                                // merge on the shelf's ORG-swapped
                                // position): section entrance.
                                .sectionAppear()
                            }

                            if topRatedSeries.count >= 3 {
                                CatalogShelfRow(
                                    title: L("home.popular_series"),
                                    items: topRatedSeries,
                                    rowHeight: posterMetrics.shelfRowTotalHeight + 18,
                                    destination: { AllSeriesView(playlist: playlist, titleOverride: L("home.popular_series"), ratingSorted: true) },
                                    cell: { series in
                                        NavigationLink {
                                            SeriesDetailView(playlist: playlist, series: series)
                                        } label: {
                                            // Ranked shelf: the ranked
                                            // card (the mockup's big
                                            // numerals), as before —
                                            // rank, real season/episode
                                            // counts, normalized rating.
                                            RankedPosterCard(
                                                rank: (topRatedSeries.firstIndex(of: series) ?? 0) + 1,
                                                // Build 89 (item 7): the
                                                // same artwork chain
                                                // seriesPosterCard uses —
                                                // the stored backdrop is
                                                // the fallback when the
                                                // cover field is empty or
                                                // unusable. This call site
                                                // passed the cover ONLY.
                                                imageURL: ArtworkURL.posterURL(from: series.cover, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: series.backdropPath, displayWidth: posterMetrics.shelfPosterWidth),
                                                title: series.name,
                                                ratingText: ContentRating.normalizedDisplayText(
                                                    rating: series.rating,
                                                    rating5Based: series.rating5Based
                                                ),
                                                metaText: contentStore.seriesSeasonEpisodeCounts[series.seriesId].map {
                                                    // Build 92 (a15): the episode
                                                    // count reads through the
                                                    // plural-aware stringsdict key
                                                    // (detail.episode_count_plural),
                                                    // as the Episodes header does —
                                                    // "1 episodes" is gone.
                                                    "\(L("series.seasons_count_format", $0.seasons)) • \(L("detail.episode_count_plural", $0.episodes))"
                                                },
                                                posterWidth: posterMetrics.shelfPosterWidth,
                                                posterHeight: posterMetrics.shelfPosterHeight,
                                                iconName: "play.tv"
                                            )
                                            .tint(SectionTheme.series)
                                        }
                                        .buttonStyle(PressScaleButtonStyle())
                                        // Build 96 (Series #14): the
                                        // card menu pair, as in
                                        // SeriesCategoryContent.
                                        .contextMenu {
                                            SeriesCardMenuItems(playlist: playlist, series: series)
                                        }
                                        .seriesCardAccessibilityActions(playlist: playlist, series: series)
                                    }
                                )
                                // Build 90: head prefetch (see the
                                // Recently Added shelf above).
                                .onAppear { prefetchSeriesCovers(topRatedSeries) }
                                .onDisappear { stopSeriesPrefetch(topRatedSeries) }
                                // Build 95 (FX-APP W6): one-shot
                                // section entrance per shelf (see the
                                // Continue Watching row above) — whole
                                // shelf only, never per-cell (the
                                // build-89 Movies ghosting lesson).
                                .sectionAppear()
                            }

                            // Build 61 (B8, C2): series Watch Later shelf.
                            if !watchlistSeries.isEmpty {
                                CatalogShelfRow(
                                    title: L("watchlist.title"),
                                    items: watchlistSeries,
                                    rowHeight: posterMetrics.shelfRowTotalHeight,
                                    destination: { WatchlistSeriesView(playlist: playlist) },
                                    cell: { series in
                                        NavigationLink {
                                            SeriesDetailView(playlist: playlist, series: series)
                                        } label: {
                                            seriesPosterCard(
                                                series,
                                                posterWidth: posterMetrics.shelfPosterWidth,
                                                posterHeight: posterMetrics.shelfPosterHeight,
                                                imageLoadProfile: .shelf,
                                                // Build 96 (Series #5/#6/#7):
                                                // the FirstSeen badge, the
                                                // position caption + progress
                                                // and the counts — this shelf
                                                // passed NONE of them, unlike
                                                // every other shelf.
                                                isNew: isNewBadge(series),
                                                captionText: seriesShelfCaption(series),
                                                watchProgress: progressBySeriesId[String(series.seriesId)]?.progress,
                                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId]
                                            )
                                        }
                                        .buttonStyle(PressScaleButtonStyle())
                                        // Build 96 (Series #14): the
                                        // card menu pair, as in
                                        // SeriesCategoryContent.
                                        .contextMenu {
                                            SeriesCardMenuItems(playlist: playlist, series: series)
                                        }
                                        .seriesCardAccessibilityActions(playlist: playlist, series: series)
                                    }
                                )
                                // Build 90: head prefetch (see the
                                // Top Rated shelf above).
                                .onAppear { prefetchSeriesCovers(watchlistSeries) }
                                .onDisappear { stopSeriesPrefetch(watchlistSeries) }
                                // Build 95 (FX-APP W6): section entrance.
                                .sectionAppear()
                            }

                            LazyVStack(spacing: 0) {
                                ForEach(Array(shelfCategories.enumerated()), id: \.element.id) { shelfIndex, category in
                                    let categoryItems = shelfItemsByCategory[category.id] ?? []
                                    let seriesItems = categoryItems.map(\.series)
                                    CatalogShelfRow(
                                        title: seriesCategoryDisplayName(category.name),
                                        count: seriesItems.isEmpty ? nil : seriesItems.count,
                                        items: seriesItems,
                                        rowHeight: posterMetrics.shelfRowTotalHeight + 18,
                                        destination: { SeriesCategoryDetailView(playlist: playlist, category: category) },
                                        cell: { series in
                                            NavigationLink {
                                                SeriesDetailView(playlist: playlist, series: series)
                                            } label: {
                                                seriesPosterCard(
                                                    series,
                                                    posterWidth: posterMetrics.shelfPosterWidth,
                                                    posterHeight: posterMetrics.shelfPosterHeight,
                                                    imageLoadProfile: .shelf,
                                                    isNew: isNewBadge(series),
                                                    captionText: seriesShelfCaption(series),
                                                    watchProgress: progressBySeriesId[String(series.seriesId)]?.progress,
                                                    seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId]
                                                )
                                            }
                                            .buttonStyle(PressScaleButtonStyle())
                                            // Build 96 (Series #14): the
                                            // card menu pair, as in
                                            // SeriesCategoryContent.
                                            .contextMenu {
                                                SeriesCardMenuItems(playlist: playlist, series: series)
                                            }
                                            .seriesCardAccessibilityActions(playlist: playlist, series: series)
                                            // Round 20 (R20-5): warm the
                                            // covers just ahead of the
                                            // visible cell.
                                            .onAppear {
                                                if let index = seriesItems.firstIndex(of: series) {
                                                    prefetchSeriesWindow(seriesItems, after: index, shelfKey: category.id)
                                                }
                                            }
                                        }
                                    )
                                    .id(category.id)
                                    // Build 95 (FX-APP W6): the shared
                                    // shelf entrance, whole-shelf only —
                                    // ShelfEntranceModifier renders
                                    // indices ≥ 12 already-shown and
                                    // caps its stagger at 8, so shelves
                                    // deep in the lazy stack never
                                    // replay a wave while scrolling.
                                    .shelfEntrance(index: shelfIndex)
                                    .onAppear { prefetchSeriesCovers(seriesItems) }
                                    .onDisappear { stopSeriesPrefetch(seriesItems, shelfKey: category.id) }
                                }
                            }
                            .scrollTargetLayout()
                            // Build 89 (item 3): passive top-shelf
                            // tracking for the O9 restore — the first
                            // visible shelf id is saved exactly as
                            // the build-61 bound anchor saved it, but
                            // this report never moves the scroll view
                            // (the bound .scrollPosition(id:) is
                            // gone; see the note at the branch top).
                            // Guarded to the All chip, as the old
                            // save was.
                            .onScrollTargetVisibilityChange(idType: String.self) { visibleIds in
                                if selectedChip == .all, let first = visibleIds.first {
                                    scrollAnchorID = first
                                    ScrollAnchorStore.save(first, surface: "series", playlistId: playlist.id)
                                }
                            }
                            } // Build 65: end of the All (shelves) branch of the category-chip swap.
                        case .newest:
                            newestGrid
                        }
                        }

                        // Build 88 (F3): bottom clearance — the
                        // floating tab bar must never cover the
                        // last rows of any content branch above
                        // (shelves, Newest grid, category grid,
                        // in-tab search results).
                        Color.clear
                            .frame(height: 84)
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
                        // Build 89 (item 3): O9 restoration — a
                        // one-shot scrollTo on appearance and on
                        // chip/category changes only; it never fires
                        // during scrolling, so it cannot fight the
                        // user or the search field (see the note at
                        // the top of this branch).
                        .onAppear { restoreScrollAnchor(proxy: proxy) }
                        .onChange(of: displayCategories.map(\.id)) { _, _ in restoreScrollAnchor(proxy: proxy) }
                        .onChange(of: selectedChip) { _, _ in restoreScrollAnchor(proxy: proxy) }
                        // Build 95 (FX-APP W6): the chip / category /
                        // search content swaps above fade through the
                        // shared contentIn token instead of hard-
                        // cutting — opacity only, stilled by
                        // Motion.animate under Reduce Motion /
                        // motion-off (the Live/M3U swap pattern).
                        .animation(Motion.animate(Motion.contentIn), value: selectedChip)
                        .animation(Motion.animate(Motion.contentIn), value: selectedCategoryId)
                        .animation(Motion.animate(Motion.contentIn), value: tabDebouncedQuery)
                        } // ScrollViewReader
                    }
                }
                .refreshable {
                    // Independent Task: so the refreshable cancellation doesn't propagate to the requests (see LiveStreamsView).
                    let work = Task { await contentStore.refreshFromNetwork(playlist: playlist, only: .series) }
                    await work.value
                }
            }
        }
        .toolbar {
            // Round 8 (D-3): NO toolbar grid icon — AllSeriesView was
            // reachable twice from this tab (here + the Popular Series
            // shelf's "See all"). The shelf entry stays as the ONE path.
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingCategoryPicker = true
                } label: {
                    // Build 95 (W9): the bare stock toolbar glyph
                    // becomes a glass chip in the app's chip
                    // language — elevated capsule, primary glyph.
                    // Same action, same sheet, same label.
                    Image(systemName: "list.bullet.indent")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(AppTheme.elevated))
                }
                .disabled(contentStore.seriesCategories.isEmpty)
                .accessibilityLabel(L("list.jump_to_category"))
            }
        }
        .sheet(isPresented: $showingCategoryPicker) {
            CategoryPickerSheet(
                title: L("category_picker.title"),
                entries: pickerEntries,
                playlistId: playlist.id,
                type: "series"
            ) { id in
                showingCategoryPicker = false
                // Build 96 (Series #1 / P0-7): the scroll anchors
                // exist ONLY in the All-chip shelf stack — a pick
                // made from the Newest chip or a selected category
                // chip used to set a target that was never rendered,
                // so the sheet dismissed and nothing happened.
                // Reset to the shelves state first, then scroll.
                selectedChip = .all
                selectedCategoryId = nil
                pendingScrollTarget = id
            }
        }
        // Round 8 (audit A2): ONE recompute trigger — the same combined
        // token round 7 gave Home. The two separate `.task(id:)` modifiers
        // that used to sit here (streamsLoaded + the hidden set) fired
        // back-to-back at catalog load, so the two full-catalog passes
        // inside recomputeFilter ran twice in a row. One token change =
        // one run; the outputs are rule-identical.
        .task(id: SeriesRecomputeToken(
            loaded: contentStore.streamsLoaded,
            hidden: hiddenStore.hiddenIds(playlistId: playlist.id, type: "series"),
            seriesCount: contentStore.seriesItems.count,
            rankingsStamp: "\(contentStore.sharedTopRatedSeries.count)-\(contentStore.sharedNewestSeries.count)-\(contentStore.sharedTopRatedSeries.first?.seriesId ?? -1)-\(contentStore.sharedNewestSeries.first?.seriesId ?? -1)",
            order: orderStore.orderedIds(playlistId: playlist.id, type: "series")
        )) { await recomputeFilter() }
        // Build 91 (O5): appearing after a disappearance is a
        // new ENTRY — the next recompute finalization
        // re-shuffles the hero pool (applyHeroOrderPin).
        .onAppear { heroEntryShufflePending = true }
        // Build 80 (item 4): 280 ms debounce, then the detached
        // filter pass over the tab's display set.
        .task(id: tabSearchText) {
            let text = tabSearchText
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, tabSearchText == text else { return }
            tabDebouncedQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
            tabSearchVisibleCount = 90
        }
        .task(id: tabSearchToken) { await recomputeTabSearch() }
        // Build 95 (speed, grids): refresh the memoized watchlist
        // resolution only when its inputs change (see watchlistToken).
        .task(id: watchlistToken) { resolveWatchlistSeries() }
        .onChange(of: selectedCategoryId) { _, _ in categoryVisibleCount = 90 }
        .transaction { $0.animation = nil }
        .navigationDestination(item: $pendingSeriesDetail) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        .cinematicBackground()
        // Build 92 (a03 pattern): feed the container width the
        // featured hero sizes from (see SeriesFeaturedHero).
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { _, newWidth in
            tabContainerWidth = newWidth
        }
    }

    /// Build 80 (item 4): in-tab search recompute triggers.
    private var tabSearchToken: String {
        "\(tabDebouncedQuery)#\(displayCategories.count)#\(contentStore.seriesItems.count)#\(contentStore.streamsLoaded)"
    }

    /// Build 80 (item 4): filter the tab's OWN display set by title
    /// in ONE detached pass (same pattern as the Movies tab).
    private func recomputeTabSearch() async {
        let q = tabDebouncedQuery
        guard !q.isEmpty else { tabSearchResults = []; return }
        let categories = displayCategories
        let byCategory = displayItemsByCategory
        let result = await Task.detached(priority: .userInitiated) { () -> [SeriesWithCategory] in
            var seen = Set<Int>()
            var matches: [SeriesWithCategory] = []
            for category in categories {
                for item in byCategory[category.id] ?? [] {
                    guard seen.insert(item.series.seriesId).inserted else { continue }
                    // Build 96 (Series #13): match the record's
                    // real fields — name + genre + cast (all
                    // populated at import/detail) — not the name
                    // alone, then rank with the SAME relevance
                    // sort the category page's search uses
                    // instead of raw category order.
                    let fields = [item.series.name, item.series.genre, item.series.cast]
                        .compactMap { $0 }
                    if fields.contains(where: { CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0) }) {
                        matches.append(item)
                    }
                }
            }
            return CatalogTextSearch.sortSeriesByRelevance(matches, search: q)
        }.value
        guard !Task.isCancelled, tabDebouncedQuery == q else { return }
        tabSearchResults = result
    }

    /// Build 90: page-in prefetch for the tab's own grids —
    /// warm the newly revealed slice with the grid's exact
    /// render request (SeriesCard's chain at grid size, .fill,
    /// .grid), the treatment SeriesCategoryContent's grid gets
    /// from its loadMore; the tab's own grids paged in cold.
    private func prefetchGridCovers(_ list: [DBSeries], startingAt start: Int) {
        guard start < list.count else { return }
        let urls = list.dropFirst(start).prefix(ListImagePrefetch.maxBatch)
            .compactMap { seriesArtworkURL($0, displayWidth: posterMetrics.categoryGridPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.categoryGridPosterWidth,
            height: posterMetrics.categoryGridPosterHeight,
            contentMode: .fill,
            loadProfile: .grid
        )
    }

    /// Build 95 (speed, grids): identity of the search-grid item
    /// 15 before the render end — its appearance pages in the next
    /// slice (replaces the enumerated index trigger).
    private var tabSearchLoadMoreThresholdId: String? {
        let index = tabSearchVisibleCount - 15
        guard index >= 0, index < tabSearchResults.count else { return nil }
        return tabSearchResults[index].id
    }

    /// Build 80 (item 4): in-tab search results grid (the tab's own
    /// cards + detail destination, 90-per-page pagination).
    private var tabSearchResultsGrid: some View {
        Group {
            if tabSearchResults.isEmpty {
                // Build 95 (W9 cross-note): stock search
                // unavailable view → shared medallion empty state
                // (same no-result string the app's other search
                // surfaces use).
                EmptyStateView(iconName: "magnifyingglass", message: L("list.no_result"))
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: posterGridColumns, spacing: posterMetrics.gridRowSpacing) {
                    // Build 95 (speed, grids): prefix slice +
                    // identity page-in trigger + prefetch mapping
                    // only the ≤24-item slice it warms (the Movies
                    // tab's identical fix).
                    ForEach(tabSearchResults.prefix(tabSearchVisibleCount)) { item in
                        NavigationLink {
                            SeriesDetailView(playlist: playlist, series: item.series)
                        } label: {
                            // Build 92 (a04 F3): shared PosterCardView.
                            // Build 95 (ORG, W5): the tab's grids
                            // speak ONE card — this grid rendered
                            // the bare card while the Newest and
                            // category grids render
                            // SeriesGridPosterCard (poster + the
                            // counts/position lines).
                            SeriesGridPosterCard(
                                series: item.series,
                                posterWidth: posterMetrics.categoryGridPosterWidth,
                                posterHeight: posterMetrics.categoryGridPosterHeight,
                                watchProgress: progressBySeriesId[String(item.series.seriesId)]?.progress,
                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[item.series.seriesId],
                                positionText: progressBySeriesId[String(item.series.seriesId)]?.positionText,
                                watchedPercent: watchedPercentBySeriesId[String(item.series.seriesId)],
                                isNew: isNewBadge(item.series)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Series #14): the card menu pair,
                        // as in SeriesCategoryContent.
                        .contextMenu {
                            SeriesCardMenuItems(playlist: playlist, series: item.series)
                        }
                        .seriesCardAccessibilityActions(playlist: playlist, series: item.series)
                        .onAppear {
                            if item.id == tabSearchLoadMoreThresholdId {
                                let oldCount = tabSearchVisibleCount
                                tabSearchVisibleCount = min(tabSearchVisibleCount + 90, tabSearchResults.count)
                                if tabSearchVisibleCount > oldCount {
                                    prefetchGridCovers(
                                        Array(tabSearchResults.dropFirst(oldCount).prefix(ListImagePrefetch.maxBatch)).map(\.series),
                                        startingAt: 0
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if tabSearchVisibleCount < tabSearchResults.count {
                    BrandedLoader(size: 28)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
        }
    }

    /// O9 restore: once the shelves exist (All chip), jump back to
    /// the persisted first-visible shelf — only when it is still in
    /// the list. Build 89 (item 3): the jump is a one-shot
    /// `proxy.scrollTo` — the build-61 bound `.scrollPosition(id:)`
    /// assignment (which re-asserted the position on every publish)
    /// is gone, so the equality guard went with it; scrolling to
    /// the anchor already on screen is a visual no-op.
    private func restoreScrollAnchor(proxy: ScrollViewProxy) {
        guard selectedChip == .all,
              !displayCategories.isEmpty,
              let saved = ScrollAnchorStore.anchor(surface: "series", playlistId: playlist.id),
              displayCategories.contains(where: { $0.id == saved })
        else { return }
        scrollAnchorID = saved
        proxy.scrollTo(saved, anchor: .top)
    }

    /// Round 5 elite header, reordered in round 7 by the owner's direct
    /// order ("search must be at the top"): the tab's ONE search entry
    /// is the FIRST element under the title, then the REAL visible
    /// series total, then the filter chips.
    private var tabHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Build 80 (item 4): REAL text field bound to the tab's
            // own query (see VODView) — typing filters this tab.
            // Build 89 (item 3): the header scrolls with the content
            // (owner's order); the screen-margin inset is unchanged,
            // matching the count line and chips below.
            CatalogSearchField(text: $tabSearchText, placeholder: L("home.search_placeholder"))
            .padding(.top, 4)
            .padding(.horizontal, 16)

            Text(L("home.count_series", CatalogCountFormatter.string(displayCategories.reduce(0) { $0 + (displayItemsByCategory[$1.id]?.count ?? 0) })))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                // Round 15 (C12): animated numeric counter.
                .contentTransition(.numericText())
                .animation(Motion.tabFade, value: displayItemsByCategory.values.reduce(0) { $0 + $1.count })
                .padding(.horizontal, 16)

            ContentChipsRow(chips: [.all, .newest], selection: $selectedChip)

            // Build 95 (beauty): a single hairline closes the
            // header block — the shared card-border color, faded
            // at both edges so it reads as a soft highlight rather
            // than a hard rule. One static gradient in the header
            // only; nothing per-cell.
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.clear, AppTheme.cardBorderColor, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 1)
                .padding(.horizontal, 16)
        }
        .padding(.bottom, 10)
    }

    /// Build 96 (Series #4/#5): the ONE NEW-badge source for
    /// every series card on this tab — `FirstSeenStore`'s R5
    /// rollup (the series itself new within the 7-day window,
    /// or any of its recorded episodes new; clears on open via
    /// the detail page's `markOpened`). The build-94 surfaces
    /// each fed the chip differently (slice membership here,
    /// hardcoded true/false elsewhere), so the same series
    /// could be NEW on one row and unbadged one tap away.
    /// Per-episode novelty is claimed only for episodes the
    /// store has actually recorded (detail-open / catalog
    /// passes) — never inferred for unopened series.
    private func isNewBadge(_ series: DBSeries) -> Bool {
        FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: series.seriesId)
    }

    /// The shared poster card's caption override for one
    /// series on the tab's shelves: the in-progress position
    /// when there is one (the live signal SeriesCard always
    /// prioritised); nil lets the card show the record's own
    /// "year • first genre" line.
    private func seriesShelfCaption(_ series: DBSeries) -> String? {
        progressBySeriesId[String(series.seriesId)]?.positionText
    }

    /// Build 90 (RC5): the ONE artwork resolution the tab's
    /// cards render — the record's cover, then its stored
    /// backdrop (seriesPosterCard's chain). The prefetchers
    /// below resolve through this same chain: they used to warm
    /// the cover field only, so a series living on its backdrop
    /// was never warmed and cold-loaded on first appearance.
    private func seriesArtworkURL(_ series: DBSeries, displayWidth: CGFloat) -> URL? {
        ArtworkURL.posterURL(from: series.cover, displayWidth: displayWidth) ?? ArtworkURL.posterURL(from: series.backdropPath, displayWidth: displayWidth)
    }

    // Build 88 (Part 2-B): cover prefetch for the category
    // shelves, carried over from the deleted
    // SeriesCategoryShelfRow (rounds 7/9/20 behaviour) — the
    // shared shelf owns no prefetch, so the tab keeps warming
    // exactly what its cells render: the cover at shelf size,
    // head batch + the window ahead of the visible cell, with
    // the head batch retracted when the shelf leaves.
    // Build 90: the Top Rated / Recently Added / Watchlist
    // shelves attach the same head prefetch (they had none),
    // and category-shelf window batches are retracted too.
    private func prefetchSeriesCovers(_ list: [DBSeries]) {
        let urls = list.prefix(16)
            .compactMap { seriesArtworkURL($0, displayWidth: posterMetrics.shelfPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func prefetchSeriesWindow(_ list: [DBSeries], after index: Int, shelfKey: String) {
        let start = index + 1
        guard start < list.count else { return }
        let urls = list[start..<min(start + ListImagePrefetch.scrollWindow, list.count)]
            .compactMap { seriesArtworkURL($0, displayWidth: posterMetrics.shelfPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
        // Build 90 (RC2a): remember the batch under its shelf
        // so stopSeriesPrefetch can retract it.
        var tracked = seriesWindowPrefetchURLs[shelfKey] ?? []
        for url in urls where !tracked.contains(url) {
            tracked.append(url)
        }
        seriesWindowPrefetchURLs[shelfKey] = tracked
    }

    private func stopSeriesPrefetch(_ list: [DBSeries], shelfKey: String? = nil) {
        let urls = list.prefix(16)
            .compactMap { seriesArtworkURL($0, displayWidth: posterMetrics.shelfPosterWidth) }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
        // Build 90 (RC2a): retract this shelf's window batches
        // too, chunked to the prefetcher's batch cap.
        guard let shelfKey, let windows = seriesWindowPrefetchURLs[shelfKey] else { return }
        seriesWindowPrefetchURLs[shelfKey] = nil
        for chunkStart in stride(from: 0, to: windows.count, by: ListImagePrefetch.maxBatch) {
            ListImagePrefetch.stop(
                urls: Array(windows[chunkStart..<min(chunkStart + ListImagePrefetch.maxBatch, windows.count)]),
                width: posterMetrics.shelfPosterWidth,
                height: posterMetrics.shelfPosterHeight,
                contentMode: .fill,
                loadProfile: .shelf
            )
        }
    }

    @Environment(\.posterMetrics) private var posterMetrics

    private var posterGridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Build 95 (speed, grids): identity of the Newest-grid item
    /// 15 before the render end (see tabSearchLoadMoreThresholdId).
    private var newestLoadMoreThresholdId: String? {
        let index = newestVisibleCount - 15
        guard index >= 0, index < newestAll.count else { return nil }
        return newestAll[index].id
    }

    private var newestGrid: some View {
        Group {
            if newestAll.isEmpty {
                // Build 95 (W9 cross-note): shared medallion
                // empty state, same icon + string.
                EmptyStateView(iconName: "clock.badge.xmark", message: L("list.no_result"))
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: posterGridColumns, spacing: posterMetrics.gridRowSpacing) {
                    // Build 95 (speed, grids): prefix slice +
                    // identity page-in trigger (see
                    // tabSearchResultsGrid).
                    ForEach(newestAll.prefix(newestVisibleCount)) { series in
                        NavigationLink {
                            SeriesDetailView(playlist: playlist, series: series)
                        } label: {
                            // Build 92 (a04 F3): the shared-card grid
                            // cell (poster card + signal lines).
                            SeriesGridPosterCard(
                                series: series,
                                posterWidth: posterMetrics.categoryGridPosterWidth,
                                posterHeight: posterMetrics.categoryGridPosterHeight,
                                watchProgress: progressBySeriesId[String(series.seriesId)]?.progress,
                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId],
                                positionText: progressBySeriesId[String(series.seriesId)]?.positionText,
                                watchedPercent: watchedPercentBySeriesId[String(series.seriesId)],
                                isNew: isNewBadge(series)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Series #14): the card menu pair,
                        // as in SeriesCategoryContent.
                        .contextMenu {
                            SeriesCardMenuItems(playlist: playlist, series: series)
                        }
                        .seriesCardAccessibilityActions(playlist: playlist, series: series)
                        .onAppear {
                            if series.id == newestLoadMoreThresholdId {
                                let oldCount = newestVisibleCount
                                newestVisibleCount = min(newestVisibleCount + Self.newestPageSize, newestAll.count)
                                if newestVisibleCount > oldCount {
                                    prefetchGridCovers(newestAll, startingAt: oldCount)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if newestVisibleCount < newestAll.count {
                    BrandedLoader(size: 28)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
        }
    }

    /// The hero's ELIGIBLE pool, in ranked order — the
    /// build-65 rule unchanged: the top-rated series that
    /// have artwork, else the newest series with artwork
    /// (the Movies hero's B6/B7 fallback rule, real records
    /// only). Build 91 (O5): this pool is what gets shuffled
    /// per entry — eligibility itself did not change, only
    /// which eligible series leads.
    private var heroPool: [DBSeries] {
        let top = topRatedSeries.filter { $0.backdropPath != nil || $0.cover != nil }
        if !top.isEmpty { return dedupeHeroEditions(top) }
        return dedupeHeroEditions(recentlyAddedSeries.filter { $0.backdropPath != nil || $0.cover != nil })
    }

    /// Build 98 (D): one edition per title in the hero pool —
    /// the Movies hero's rule (see VODView.dedupeHeroEditions).
    private func dedupeHeroEditions(_ pool: [DBSeries]) -> [DBSeries] {
        var seen = Set<String>()
        return pool.filter {
            seen.insert(MovieCatalogNaming.editionKey(name: $0.name, releaseDate: $0.releaseDate)).inserted
        }
    }

    /// Build 65 hero pick, build 91 (O5): the head of the
    /// visit's pinned shuffle of the eligible pool — the
    /// first pinned id still in the pool, else the pool's
    /// ranked head (the pre-91 deterministic pick, kept as
    /// the no-pin fallback). Read-only: the pin itself is
    /// maintained by applyHeroOrderPin in the recompute pass.
    private var featuredSeries: DBSeries? {
        let pool = heroPool
        guard !pool.isEmpty else { return nil }
        for id in heroOrderPin {
            if let match = pool.first(where: { $0.seriesId == id }) {
                return match
            }
        }
        return pool.first
    }

    /// Build 91 (O5): the hero order pin — the B-HOME pattern
    /// from HomeView, run at the END of recomputeFilter over
    /// the finalized pool. On a fresh entry the pool order is
    /// shuffled ONCE and pinned by series id; every later
    /// recompute in the same visit re-applies the pin
    /// (survivors keep their pinned order; newcomers append
    /// in ranked order and join the pin), so a mid-visit
    /// catalog refresh can neither re-deal the hero nor swap
    /// the picture under the user. A one-series pool has no
    /// order to pin — the entry shuffle stays pending until
    /// a real pool lands (Home's rule).
    private func applyHeroOrderPin() {
        let pool = heroPool
        guard pool.count > 1 else {
            if pool.count == 1 {
                heroOrderPin = pool.map(\.seriesId)
            }
            return
        }
        if heroEntryShufflePending {
            heroOrderPin = pool.map(\.seriesId).shuffled()
            heroEntryShufflePending = false
            return
        }
        let poolIds = Set(pool.map(\.seriesId))
        var nextPin = heroOrderPin.filter { poolIds.contains($0) }
        let pinnedIds = Set(nextPin)
        for series in pool where !pinnedIds.contains(series.seriesId) {
            nextPin.append(series.seriesId)
        }
        heroOrderPin = nextPin
    }

    /// Build 65: the hero's Play runs the SAME episode pipeline
    /// Home's featured Play uses: resume the in-progress
    /// episode, else the next unwatched, else S1E1. The target
    /// episode is resolved here and presented through the base
    /// history shell — `presentSeriesHistoryItem`, the exact
    /// presentation Continue Watching uses, whose
    /// `HistorySeriesPlayerShell` carries playback, resume and
    /// episode prev/next.
    private func presentFeaturedSeriesPlayer(_ series: DBSeries) {
        Task {
            // Episodes must exist locally; fetch them exactly
            // like the detail screen does when `seasonsLoaded`
            // is false (the ONE shared SeriesInfoLoader).
            if !series.seasonsLoaded {
                _ = try? await SeriesInfoLoader.fetchAndSave(playlist: playlist, seriesId: series.seriesId)
            }
            let history = try? await AppDatabase.shared.read { db in
                try DBWatchHistory
                    .filter(
                        Column("seriesId") == String(series.seriesId)
                            && Column("playlistId") == playlist.id
                            && Column("type") == "series"
                    )
                    .order(Column("lastWatchedAt").desc)
                    .fetchOne(db)
            }
            if let history {
                let watched = try? await AppDatabase.shared.read { db in
                    try DBEpisode
                        .filter(Column("episodeId") == history.streamId || Column("id") == history.streamId)
                        .fetchOne(db)
                }
                if watched != nil {
                    // The detail screen's own resume rule: a
                    // finished episode (>=98%) advances to the
                    // NEXT episode; a barely-started one (<=5 s)
                    // replays ITSELF from the start; anything in
                    // between resumes where it stopped.
                    let isFinished = history.durationMs > 0
                        && Double(history.lastTimeMs) / Double(history.durationMs) >= 0.98
                    if !isFinished {
                        var resume = history
                        if resume.lastTimeMs <= 5000 { resume.lastTimeMs = 0 }
                        await MainActor.run { presentSeriesHistoryItem(resume) }
                        return
                    }
                    let next = try? await AppDatabase.shared.read { db in
                        try SeriesPlaybackOrdering.navigationContext(
                            playlistId: playlist.id,
                            playbackStreamId: history.streamId,
                            seriesIdHint: String(series.seriesId),
                            db: db
                        ).next
                    }
                    if let next {
                        await MainActor.run { presentFeaturedEpisode(next, in: series) }
                        return
                    }
                    // Finished with no next episode: fall through
                    // to the first episode (restart the series).
                }
            }
            let first = try? await AppDatabase.shared.read { db in
                try SeriesPlaybackOrdering.firstEpisode(
                    seriesId: series.seriesId,
                    playlistId: playlist.id,
                    db: db
                )
            }
            if let first {
                await MainActor.run { presentFeaturedEpisode(first, in: series) }
            }
        }
    }

    /// Presents one episode of a featured series through the
    /// base history shell by synthesizing the history row that
    /// shell consumes — the DownloadsView pattern for an episode
    /// with no watch history of its own. The synthesized row is
    /// handed to `presentSeriesHistoryItem` unpersisted; the
    /// player writes the real history row as playback runs.
    private func presentFeaturedEpisode(_ episode: DBEpisode, in series: DBSeries) {
        let sid = episode.episodeId ?? episode.id
        let title: String = {
            // Same title guard the shells apply: some panels bake
            // the number into the title itself ("1. Pilot"), and
            // prefixing unconditionally would double it.
            let raw = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let t = raw.isEmpty ? L("detail.episode_fallback") : raw
            guard let n = episode.episodeNum, !t.hasPrefix("\(n).") else { return t }
            return "\(n). " + t
        }()
        let history = DBWatchHistory(
            id: "\(playlist.id)_series_\(sid)",
            playlistId: playlist.id,
            streamId: sid,
            type: "series",
            lastTimeMs: 0,
            durationMs: 0,
            lastWatchedAt: Date(),
            seriesId: String(series.seriesId),
            title: title,
            secondaryTitle: series.name,
            imageURL: episode.cover ?? series.cover,
            containerExtension: episode.containerExtension
        )
        presentSeriesHistoryItem(history)
    }

    /// Build 65 (inside-sections): the poster grid for a selected
    /// category chip — the category's own bucket, paginated like
    /// the Newest grid, cells identical to it.
    private func categoryGrid(for category: DBCategory) -> some View {
        // Build 95 (ORG, W5): the merged same-name bucket, so the
        // chip grid shows exactly what the merged shelf below
        // holds for this name (see mergedCategoryItems).
        let items = mergedCategoryItems(for: category)
        // Build 95 (speed, grids): the page-in threshold identity
        // for THIS category's slice (see tabSearchLoadMoreThresholdId).
        let thresholdIndex = categoryVisibleCount - 15
        let thresholdId: String? = (thresholdIndex >= 0 && thresholdIndex < items.count)
            ? items[thresholdIndex].id : nil
        return Group {
            if items.isEmpty {
                // Build 95 (W9 cross-note): shared medallion
                // empty state, same icon + string.
                EmptyStateView(iconName: "play.tv.slash", message: L("list.no_result"))
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: posterGridColumns, spacing: posterMetrics.gridRowSpacing) {
                    // Build 95 (speed, grids): prefix slice +
                    // identity page-in trigger + sliced prefetch
                    // map (see tabSearchResultsGrid).
                    ForEach(items.prefix(categoryVisibleCount)) { item in
                        NavigationLink {
                            SeriesDetailView(playlist: playlist, series: item.series)
                        } label: {
                            // Build 92 (a04 F3): the shared-card grid
                            // cell (poster card + signal lines).
                            SeriesGridPosterCard(
                                series: item.series,
                                posterWidth: posterMetrics.categoryGridPosterWidth,
                                posterHeight: posterMetrics.categoryGridPosterHeight,
                                watchProgress: progressBySeriesId[String(item.series.seriesId)]?.progress,
                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[item.series.seriesId],
                                positionText: progressBySeriesId[String(item.series.seriesId)]?.positionText,
                                watchedPercent: watchedPercentBySeriesId[String(item.series.seriesId)],
                                isNew: isNewBadge(item.series)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Series #14): the card menu pair,
                        // as in SeriesCategoryContent.
                        .contextMenu {
                            SeriesCardMenuItems(playlist: playlist, series: item.series)
                        }
                        .seriesCardAccessibilityActions(playlist: playlist, series: item.series)
                        .onAppear {
                            if item.id == thresholdId {
                                let oldCount = categoryVisibleCount
                                categoryVisibleCount = min(categoryVisibleCount + 90, items.count)
                                if categoryVisibleCount > oldCount {
                                    prefetchGridCovers(
                                        Array(items.dropFirst(oldCount).prefix(ListImagePrefetch.maxBatch)).map(\.series),
                                        startingAt: 0
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if categoryVisibleCount < items.count {
                    BrandedLoader(size: 28)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            }
        }
    }

    private func presentSeriesHistoryItem(_ item: DBWatchHistory) {
        Task {
            // Build 92 (a04 F2 companion): the BOUNDED lookup —
            // this call was the tab's last unbounded local-file
            // check, able to stall the history Play tap.
            let localURL = await DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(episode: playlist.id, episodeId: item.streamId),
                timeout: 1.5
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
                    artworkURL: item.imageURL.flatMap { ArtworkURL.url(from: $0) },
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

    /// Round 5: with the native search bar removed there is no in-tab
    /// query anymore — the display set is simply every visible category
    /// with its series, exactly what the old empty-query path produced
    /// (the same simplification Live got in round 3).
    private func recomputeFilter() async {
        guard playlist.id == contentStore.activePlaylistId else {
            displayCategories = []; displayItemsByCategory = [:]; recentlyAddedSeries = []; topRatedSeries = []; newestAll = []; progressBySeriesId = [:]; shelfCategories = []; shelfItemsByCategory = [:]; return
        }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        let allCats = orderStore.applyOrder(
            contentStore.seriesCategories.filter { !hidden.contains($0.id) },
            playlistId: playlist.id, type: "series"
        ) { $0.id }
        let allByCategory = contentStore.seriesItemsByCategoryId

        // Build 61 (B8, Z6): empty categories hidden by default once
        // the catalog is loaded (Appearance toggle restores them).
        displayCategories = contentStore.streamsLoaded
            ? EmptyCategoryVisibility.visible(allCats) { allByCategory[$0.id]?.count ?? 0 }
            : allCats
        // Build 99 (speed): skip the write when the store's
        // memoized grouping is unchanged (see the Movies tab).
        if displayItemsByCategory != allByCategory { displayItemsByCategory = allByCategory }
        let visibleCatIds = Set(allCats.map(\.id))
        let allSeries = contentStore.seriesItems
        // Round 14 (B10): rankings come from the store's shared
        // arrays (computed once), filtered by visible categories.
        // The store's Newest ordering already uses the tolerant
        // `lastModified` parser (round 15, C8).
        let sharedTop = contentStore.sharedTopRatedSeries
        let sharedNewest = contentStore.sharedNewestSeries
        // Build 99 (speed): locals until the dedupe pass
        // finalizes them (see the Movies tab's recompute).
        let topRatedPreDedupe = Array(sharedTop.filter { visibleCatIds.contains($0.categoryId ?? "") }.prefix(15))
        let recentPreDedupe = Array(sharedNewest.filter { visibleCatIds.contains($0.categoryId ?? "") }.prefix(20))

        // The Newest GRID paginates past the shared cap, so it keeps
        // a full ordering (tolerant timestamp parsing, C8).
        let byModifiedDesc = await Task.detached(priority: .userInitiated) {
            // Build 96 (Series #11): a series whose `lastModified`
            // does not parse used to be DROPPED here — it could
            // never appear under Newest, and an all-untimestamped
            // catalog showed a false "no results". Untimestamped
            // records now sort AFTER every timestamped one, in
            // the provider's own order (`sortIndex` — an ordering
            // the record really carries, never an invented date).
            allSeries
                .filter { visibleCatIds.contains($0.series.categoryId ?? "") }
                .map { item -> (series: DBSeries, ts: Int, sortIndex: Int) in
                    (item.series,
                     CatalogTimestampParsing.epochSeconds(from: item.series.lastModified) ?? Int.min,
                     item.series.sortIndex)
                }
                .sorted { a, b in
                    if a.ts != b.ts { return a.ts > b.ts }
                    return a.sortIndex < b.sortIndex
                }
                .map(\.series)
        }.value
        guard !Task.isCancelled else { return }
        // Build 99 (speed): local until the final publish block.
        let newestLocal = byModifiedDesc

        // Build 80 (item 12): dedupe the tab's catalog rails in
        // RENDER order, first rail wins (Top → Recently Added →
        // category shelves) — same rules as the Movies tab: same-id
        // or same-NAME duplicate category rails merge into the
        // first rail of that name, an item shown in an earlier rail
        // never repeats later, exact repeats inside one rail
        // collapse; different encodes are different ids and stay.
        // Chips and per-category grids keep the full display data.
        let catsSnapshot = displayCategories
        let itemsSnapshot = displayItemsByCategory
        let topSnapshot = topRatedPreDedupe
        let recentSnapshot = recentPreDedupe
        let deduped = await Task.detached(priority: .userInitiated) { () -> (top: [DBSeries], recent: [DBSeries], shelfCats: [DBCategory], shelfItems: [String: [SeriesWithCategory]]) in
            var seen = Set<Int>()
            func take(_ items: [DBSeries]) -> [DBSeries] {
                var out: [DBSeries] = []
                for item in items where seen.insert(item.seriesId).inserted { out.append(item) }
                return out
            }
            let top = take(topSnapshot)
            let recent = take(recentSnapshot)
            var shelfCats: [DBCategory] = []
            var shelfItems: [String: [SeriesWithCategory]] = [:]
            var firstIdByName: [String: String] = [:]
            for category in catsSnapshot {
                let nameKey = seriesCategoryNameKey(category.name)
                let targetId: String
                if let existing = firstIdByName[nameKey] {
                    targetId = existing
                } else {
                    firstIdByName[nameKey] = category.id
                    targetId = category.id
                    shelfCats.append(category)
                    shelfItems[category.id] = []
                }
                for item in itemsSnapshot[category.id] ?? [] where seen.insert(item.series.seriesId).inserted {
                    shelfItems[targetId, default: []].append(item)
                }
            }
            shelfCats = shelfCats.filter { !(shelfItems[$0.id]?.isEmpty ?? true) }
            return (top, recent, shelfCats, shelfItems)
        }.value
        guard !Task.isCancelled else { return }
        // Build 99 (speed): ONE publish block for the detached
        // segments' outputs (was ~6 waves of separate writes);
        // the two biggest outputs are equality-guarded.
        if newestAll != newestLocal { newestAll = newestLocal }
        newestVisibleCount = min(Self.newestPageSize, newestLocal.count)
        topRatedSeries = deduped.top
        recentlyAddedSeries = deduped.recent
        shelfCategories = deduped.shelfCats
        if shelfItemsByCategory != deduped.shelfItems { shelfItemsByCategory = deduped.shelfItems }

        // Build 91 (O5): the hero order pin runs over the
        // finalized shelves data — the hero pool reads the
        // arrays assigned above.
        applyHeroOrderPin()

        await loadProgressBySeries()
    }

    /// B8: one DB pass — the latest history row per series, joined to
    /// its episode record for the real season/episode numbers.
    private func loadProgressBySeries() async {
        let pid = playlist.id
        let result = try? await AppDatabase.shared.read { db -> [String: SeriesProgressInfo] in
            let rows = try DBWatchHistory
                .filter(Column("playlistId") == pid && Column("type") == "series" && Column("durationMs") > 0)
                .order(Column("lastWatchedAt").desc)
                .fetchAll(db)
            var latest: [String: DBWatchHistory] = [:]
            for row in rows {
                guard let sid = row.seriesId, latest[sid] == nil else { continue }
                latest[sid] = row
            }
            var out: [String: SeriesProgressInfo] = [:]
            for (sid, history) in latest {
                let progress = min(max(Double(history.lastTimeMs) / Double(history.durationMs), 0), 1)
                // Build 96 (Series #6): a FINISHED latest episode
                // (≥98%) used to drop the series from this map
                // entirely — no bar, no position, no watched
                // state, exactly when the series was completed.
                // It now stays, clamped to a full bar, with its
                // position caption; the grids' watched-% line
                // (100% over loaded episodes) names the state.
                guard progress > 0.02 else { continue }
                let episode = try DBEpisode
                    .filter(Column("episodeId") == history.streamId || Column("id") == history.streamId)
                    .fetchOne(db)
                let seasonNumber = episode.flatMap { ep in
                    ep.seasonId.split(separator: "_").last.flatMap { Int($0) }
                }
                out[sid] = SeriesProgressInfo(
                    progress: progress,
                    seasonNumber: seasonNumber,
                    episodeNumber: episode?.episodeNum
                )
            }
            return out
        }
        guard !Task.isCancelled else { return }
        // Build 99 (speed): both history dicts publish in ONE
        // block after both reads land (was two separate waves,
        // each re-diffing every series card mid-pass).
        let percents = await loadWatchedPercents()
        guard !Task.isCancelled, let percents else { return }
        progressBySeriesId = result ?? [:]
        watchedPercentBySeriesId = percents
    }

    /// Build 61 (B8, C5): watched % per series over its LOADED
    /// episodes (episodes land in the DB when a series is opened or
    /// refreshed). Series with no loaded episodes get no entry —
    /// their cards show no percentage rather than a fabricated 0%.
    /// Build 99 (speed): returns the map instead of publishing
    /// it, so the caller can publish both history dicts in one
    /// block; nil means the pass was cancelled mid-read.
    private func loadWatchedPercents() async -> [String: Int]? {
        let pid = playlist.id
        let result = try? await AppDatabase.shared.read { db -> [String: Int] in
            let seasons = try DBSeason.filter(Column("playlistId") == pid).fetchAll(db)
            guard !seasons.isEmpty else { return [:] }
            let seasonSeries = Dictionary(seasons.map { ($0.id, $0.seriesId) }, uniquingKeysWith: { first, _ in first })
            let episodes = try DBEpisode.filter(seasonSeries.keys.contains(Column("seasonId"))).fetchAll(db)
            let history = try DBWatchHistory
                .filter(Column("playlistId") == pid && Column("type") == "series")
                .fetchAll(db)
            let historyByKey = Dictionary(history.map { ($0.streamId, $0) }, uniquingKeysWith: { first, _ in first })
            var totals: [Int: Int] = [:]
            var watchedCounts: [Int: Int] = [:]
            for episode in episodes {
                guard let seriesId = seasonSeries[episode.seasonId] else { continue }
                totals[seriesId, default: 0] += 1
                let key = episode.episodeId ?? episode.id
                let row = historyByKey[key]
                let manual = EpisodeWatchStore.manualVerdict(playlistId: pid, episodeKey: key)
                if EpisodeWatched.isWatched(manual: manual, lastTimeMs: row?.lastTimeMs ?? 0, durationMs: row?.durationMs ?? 0) {
                    watchedCounts[seriesId, default: 0] += 1
                }
            }
            var out: [String: Int] = [:]
            for (seriesId, total) in totals where total > 0 {
                let watched = watchedCounts[seriesId] ?? 0
                if watched > 0 {
                    out[String(seriesId)] = Int((Double(watched) / Double(total) * 100).rounded())
                }
            }
            return out
        }
        guard !Task.isCancelled else { return nil }
        return result ?? [:]
    }

    private func buildURL(for item: DBWatchHistory) -> URL? {
        let builder = PlaybackURLBuilder(playlist: playlist)
        // Because it is the Series tab, the series assumption
        return builder.seriesURL(streamId: item.streamId, containerExtension: item.containerExtension)
    }
}

// MARK: - Build 88: shared catalog poster card (series)

/// The Series tab's poster card for one record — the shared
/// PosterCardView fed exactly as `moviePosterCard` feeds the
/// Movies tab: the artwork chain resolved to ONE url (cover,
/// then the stored backdrop — build 82 item 6), the normalized
/// rating, and the caller's NEW-slice flag. The caption is the
/// caller's line when it passes one (the in-progress position
/// on the tab's shelves); otherwise the record's own
/// "year • first genre" line, as SeriesCard always showed.
/// Build 95 (TYPO): the ONE seasons/episodes counts format for
/// every Series surface in this file — the ranked shelf meta, the
/// grid/card extra line and the detail stats line all render
/// through here ("1 season • 110 episodes" form, via the same two
/// keys), so the counts can never drift in wording or separator.
func seriesCountsText(seasons: Int, episodes: Int) -> String {
    "\(L("series.seasons_count_format", seasons)) • \(L("detail.episode_count_plural", episodes))"
}

/// Build 96 (Series #2): the ONE presentation formatter for
/// provider series-category names — the series equivalent of
/// `M3UContentStore.displayName(forGroup:)`, which Xtream
/// categories never had, so chips/shelves/picker/pages rendered
/// the raw panel string ("Arabic Series :"). Display-only: the
/// stored `DBCategory.name` is never touched. Rules: trim,
/// collapse internal whitespace runs, and strip a dangling
/// trailing separator (`:` / `|`) left by a truncated/suffixed
/// panel name. The cleaned name, lowercased, is also the
/// dedupe key everywhere categories merge by name, so
/// "Arabic Series :" and "Arabic Series" are ONE category on
/// every surface.
func seriesCategoryDisplayName(_ raw: String) -> String {
    var s = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    while let last = s.last, last == ":" || last == "：" || last == "|" {
        s = String(s.dropLast()).trimmingCharacters(in: .whitespaces)
    }
    return s.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : s
}

/// Build 96 (Series #2): the name-merge key for category
/// dedupe — the CLEANED name, lowercased (see above).
/// Build 98 (E): the key now folds through the SHARED cleaning
/// (`CatalogDisplayTitle.cleaned`, applied after the series
/// display cleaning) — build 97's key collapsed whitespace and
/// dangling separators only, so a bracketed twin ("Arabic
/// Series [HD]") keyed apart from "Arabic Series" while the
/// Movies tab's surfaces already merged on the cleaned name.
/// One rule on all three tabs: cleaned name, lowercased. The
/// DISPLAY name stays `seriesCategoryDisplayName` (above).
func seriesCategoryNameKey(_ raw: String) -> String {
    CatalogDisplayTitle.cleaned(seriesCategoryDisplayName(raw)).lowercased()
}

func seriesPosterCard(
    _ series: DBSeries,
    posterWidth: CGFloat,
    posterHeight: CGFloat,
    imageLoadProfile: ImageLoadProfile,
    isNew: Bool,
    captionText: String? = nil,
    watchProgress: Double? = nil,
    seasonEpisodeCounts: SeriesSeasonEpisodeCounts? = nil
) -> PosterCardView {
    var captionParts: [String] = []
    // Build 95 (dedup): skip the year when the provider title
    // already embeds it — the title above the caption is the
    // single place that year appears; the genre stays. Mirrors
    // the moviePosterCard rule in CatalogComponents.
    if let year = DetailFormatting.year(from: series.releaseDate),
       !series.name.contains(year) {
        captionParts.append(year)
    }
    if let genre = series.genre?.split(separator: ",").first {
        let trimmed = genre.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { captionParts.append(trimmed) }
    }
    // Build 96 (Series #7): the season/episode counts join the
    // default caption when the caller has them in hand and no
    // position caption overrides the line — the grids' own
    // priority (position first, counts otherwise). A nil entry
    // (episodes never loaded) stays blank, never a fake 0.
    if captionText == nil, let counts = seasonEpisodeCounts {
        captionParts.append(seriesCountsText(seasons: counts.seasons, episodes: counts.episodes))
    }
    return PosterCardView(
        imageURL: ArtworkURL.posterURL(from: series.cover, displayWidth: posterWidth) ?? ArtworkURL.posterURL(from: series.backdropPath, displayWidth: posterWidth),
        title: series.name,
        yearText: captionText ?? (captionParts.isEmpty ? nil : captionParts.joined(separator: " • ")),
        ratingText: ContentRating.normalizedDisplayText(rating: series.rating, rating5Based: series.rating5Based),
        isNew: isNew,
        iconName: "play.tv",
        posterWidth: posterWidth,
        posterHeight: posterHeight,
        imageLoadProfile: imageLoadProfile,
        watchProgress: watchProgress
    )
}

/// Build 92 (a04 F3): the series GRID cell — the shared
/// PosterCardView (via `seriesPosterCard`, the ONE card language
/// the Movies grids also speak) plus the extra signal lines the
/// legacy SeriesCard stacked under its meta line: the in-progress
/// position (else the real season/episode counts) and the watched
/// percentage. Every series grid renders THIS; the tab's shelves
/// keep the bare `seriesPosterCard`. (SeriesCard itself survives
/// only for its out-of-file callers on Home/Favorites.)
struct SeriesGridPosterCard: View {
    let series: DBSeries
    let posterWidth: CGFloat
    let posterHeight: CGFloat
    var watchProgress: Double? = nil
    var seasonEpisodeCounts: SeriesSeasonEpisodeCounts? = nil
    var positionText: String? = nil
    var watchedPercent: Int? = nil
    /// Build 96 (Series #5): the FirstSeenStore badge, fed by
    /// the caller — this card hardcoded `isNew: false`, so grid
    /// cards never badged while shelf cards did.
    var isNew: Bool = false

    /// The one extra line: the position first (the live signal),
    /// else the real counts — SeriesCard's own priority, with the
    /// plural-aware episode key (a15).
    private var extraLine: String? {
        if let positionText { return positionText }
        if let counts = seasonEpisodeCounts {
            return seriesCountsText(seasons: counts.seasons, episodes: counts.episodes)
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            seriesPosterCard(
                series,
                posterWidth: posterWidth,
                posterHeight: posterHeight,
                imageLoadProfile: .grid,
                isNew: isNew,
                watchProgress: watchProgress
            )

            if let extraLine {
                // Build 95 (beauty): 4 pt above the first signal
                // line so it breathes against the poster card's
                // own caption block (the card's internal rhythm
                // is 6 pt); the watched-% line below keeps its
                // tight 2 pt grouping with this line.
                Text(extraLine)
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(positionText != nil ? AppTheme.accent : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: posterWidth, alignment: .leading)
                    .padding(.top, 4)
            }

            if let watchedPercent, watchedPercent > 0 {
                Text(L("series.progress.percent_format", watchedPercent))
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: posterWidth, alignment: .leading)
                    .padding(.top, 2)
            }
        }
    }
}

// MARK: - Series featured hero

/// Build 65: the Series tab's featured hero — the exact visual
/// language of the Movies tab's `MovieFeaturedHero` (backdrop,
/// gradient, badge, big title, real rating/year/genre line, Play
/// + Details), over the series' own artwork and data.
struct SeriesFeaturedHero: View {
    let playlist: Playlist
    let series: DBSeries
    /// Build 96 (Series #15): the counts lookup for the meta
    /// line — the same store dictionary the shelves read.
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    /// Build 92 (a03 pattern): the hosting tab's container width
    /// (tracked by SeriesView's `.onGeometryChange`) — the card
    /// sizes from the CONTAINER, capped at the same 560 pt the
    /// other heroes use, never from `UIScreen.main`.
    let containerWidth: CGFloat
    let onDetails: () -> Void
    let onPlay: () -> Void

    // Build 87 (item 16, owner-picked design 4): the Series
    // tab hero is the design-4 poster card, centered (the
    // tab features ONE item — no peek neighbours exist).
    // HeroPosterCard owns the art chain (backdrop → poster
    // on failure → the designed title card), the centered
    // title/star/meta block and the Play/Details actions;
    // the existing onPlay/onDetails wiring is unchanged.

    private var metaLine: String? {
        var parts: [String] = []
        if let genre = series.genre?.split(separator: ",").first {
            parts.append(genre.trimmingCharacters(in: .whitespaces))
        }
        // Build 95 (dedup): skip the year when the provider title
        // already embeds it (e.g. "… (2026)") — the hero title is
        // the single place that year appears; genre and runtime,
        // which the title does not carry, stay. Mirrors the
        // Movies hero meta-line rule in VODView.
        if let year = DetailFormatting.year(from: series.releaseDate),
           !series.name.contains(year) {
            parts.append(year)
        }
        if let runtime = DetailFormatting.seriesRuntime(series.episodeRunTime) {
            // Build 96 (X-5): `episodeRunTime` is the panel's
            // nominal PER-EPISODE runtime — label it as such so
            // the hero line does not read as a total runtime.
            parts.append("\(runtime) · \(L("detail.runtime_per_episode"))")
        }
        // Build 96 (Series #15): the season/episode counts join
        // the meta line when the store has them (nil entry —
        // episodes never loaded — stays absent, never a fake 0).
        if let counts = contentStore.seriesSeasonEpisodeCounts[series.seriesId] {
            parts.append(seriesCountsText(seasons: counts.seasons, episodes: counts.episodes))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var body: some View {
        HeroPosterCard(
            title: series.name,
            backdropURL: series.backdropPath.flatMap { ArtworkURL.backdropURL(from: $0) },
            posterURL: series.cover.flatMap { ArtworkURL.posterURL(from: $0) },
            ratingText: ContentRating.normalizedDisplayText(rating: series.rating, rating5Based: series.rating5Based),
            metaLine: metaLine,
            iconName: "play.tv",
            width: min(max(containerWidth - 32, 0) * 0.78, 560),
            onPlay: onPlay,
            onDetails: onDetails
        )
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .tint(SectionTheme.series)
    }
}

// Build 88 (Part 2-B): PopularSeriesShelf was replaced by the shared
// CatalogShelfRow (ranked) in SeriesView — see Views/CatalogComponents.swift.

// MARK: - Recently Added shelf

// Build 88 (Part 2-B): RecentlyAddedSeriesShelf was replaced by the shared
// CatalogShelfRow in SeriesView — see Views/CatalogComponents.swift.

// MARK: - Recently Added Detail View
/// Build 88 (Part 2-B): the "See all" page is the shared
/// CatalogGridView — poster grid, in-section search and the
/// "N of N" count line; the grid owns the header, the search,
/// the navigation chrome and the bottom clearance.
struct RecentlyAddedSeriesDetailView: View {
    let playlist: Playlist
    let items: [DBSeries]

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        CatalogGridView(
            title: L("recently_added.title"),
            items: items,
            searchPlaceholder: L("series.search_placeholder"),
            itemTitle: { $0.name },
            emptySystemImage: "tv",
            // Build 95 (speed-images): the seriesPosterCard chain
            // below, verbatim, so prefetch keys match render keys.
            itemArtworkURL: { ArtworkURL.url(from: $0.cover) ?? ArtworkURL.url(from: $0.backdropPath) },
            prefetchKeyPrefix: "catalog-recent-series",
            cell: { series in
                NavigationLink {
                    SeriesDetailView(playlist: playlist, series: series)
                } label: {
                    seriesPosterCard(
                        series,
                        posterWidth: posterMetrics.categoryGridPosterWidth,
                        posterHeight: posterMetrics.categoryGridPosterHeight,
                        imageLoadProfile: .grid,
                        // Build 95 (dedup) removed the hardcoded
                        // true (chip on EVERY card). Build 96
                        // (Series #5/#7): the FirstSeenStore badge
                        // (only actually-new series chip) + the
                        // counts line, as on the tab's shelves.
                        isNew: FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: series.seriesId),
                        seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId]
                    )
                }
                .buttonStyle(PressScaleButtonStyle())
                // Build 96 (Series #14): the card menu pair.
                .contextMenu {
                    SeriesCardMenuItems(playlist: playlist, series: series)
                }
                .seriesCardAccessibilityActions(playlist: playlist, series: series)
            }
        )
    }
}

// MARK: - Category shelf
// Build 88 (Part 2-B): SeriesCategoryShelfRow was replaced by
// the shared CatalogShelfRow in SeriesView. The shared shelf
// owns NO prefetch — SeriesView attaches its own per shelf
// (see prefetchSeriesCovers in SeriesView). See
// Views/CatalogComponents.swift.

struct SeriesCard: View {
    let playlistId: UUID
    let stream: DBSeries
    var categoryName: String? = nil
    var posterWidth: CGFloat = 160
    var posterHeight: CGFloat = 240
    var imageLoadProfile: ImageLoadProfile = .standard
    /// Passed from the upper view instead of opening a @Query per card (nil = progress bar hidden)
    var watchProgress: Double? = nil
    /// Round 14 (B8): real season/episode counts computed by
    /// PlaylistContentStore — nil (entry absent) shows NOTHING, never
    /// a fabricated 0.
    var seasonEpisodeCounts: SeriesSeasonEpisodeCounts? = nil
    /// B8: "S# • E#" of the latest in-progress episode, from real
    /// watch history; nil when the series isn't in progress.
    var positionText: String? = nil
    /// Build 61 (B8, C5): watched-episode percentage over the
    /// series' loaded episodes; nil when unknown or nothing watched.
    var watchedPercent: Int? = nil

    /// "2024 • Fantasy" — built only from fields the record actually
    /// carries (release year, first genre); nil when neither exists.
    private var metaLine: String? {
        var parts: [String] = []
        if let year = DetailFormatting.year(from: stream.releaseDate) {
            parts.append(year)
        }
        if let genre = stream.genre?.split(separator: ",").first {
            let g = genre.trimmingCharacters(in: .whitespaces)
            if !g.isEmpty { parts.append(g) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    /// The one extra line under the meta line: the in-progress
    /// position when there is one (it is the more useful signal),
    /// else the real season/episode counts.
    /// Build 92 (a15): the episode count reads through the
    /// plural-aware stringsdict key (detail.episode_count_plural).
    private var extraLine: String? {
        if let positionText { return positionText }
        if let counts = seasonEpisodeCounts {
            return seriesCountsText(seasons: counts.seasons, episodes: counts.episodes)
        }
        return nil
    }

    var body: some View {
        VStack {
            ZStack(alignment: .topTrailing) {
                CachedImage(
                    // Build 81 (items 5b/5c): lenient artwork URL +
                    // title card fallback — see VODStreamCard.
                    // Build 82 (item 6, symmetric): the record's
                    // stored backdrop is the fallback when the
                    // cover field is empty/unusable.
                    url: ArtworkURL.posterURL(from: stream.cover, displayWidth: posterWidth) ?? ArtworkURL.posterURL(from: stream.backdropPath, displayWidth: posterWidth),
                    width: posterWidth,
                    height: posterHeight,
                    contentMode: SwiftUI.ContentMode.fill,
                    iconName: "play.tv",
                    loadProfile: imageLoadProfile,
                    title: stream.name
                )

                if let progress = watchProgress, progress > 0 {
                    Rectangle()
                        .fill(AppTheme.accent)
                        .frame(height: 4)
                        .frame(width: posterWidth * progress)
                        .frame(maxWidth: posterWidth, alignment: .leading)
                        .background(Color.black.opacity(0.3))
                        .cornerRadius(2)
                        .padding(.bottom, 2)
                        .padding(.horizontal, 4)
                }

                // B7: badge shows the ONE normalized rating value.
                // Build 95 (ERRORS): pass the pre-normalized text verbatim —
                // the raw init(rating:) re-parses it as a number, which fails
                // for non-Latin-digit locales and hid the badge (same fix as
                // VODStreamCard in VODView).
                PosterRatingBadge(normalizedText: ContentRating.normalizedDisplayText(
                    rating: stream.rating,
                    rating5Based: stream.rating5Based
                ))
                    .padding(8)
            }

            // Round 15 (C9): left-aligned card titles on the shared
            // font tokens (matching RankedPosterCard).
            Text(stream.name)
                .font(AppTheme.fontPosterTitle)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
                .frame(width: posterWidth, alignment: .leading)
                .foregroundColor(.primary)

            if let metaLine {
                Text(metaLine)
                    .font(AppTheme.fontMetadata)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: posterWidth, alignment: .leading)
            }

            if let extraLine {
                Text(extraLine)
                    .font(AppTheme.fontMetadata)
                    .foregroundColor(positionText != nil ? AppTheme.accent : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: posterWidth, alignment: .leading)
            }

            // Build 61 (B8, C5): per-series watched percentage.
            if let watchedPercent, watchedPercent > 0 {
                Text(L("series.progress.percent_format", watchedPercent))
                    .font(AppTheme.fontMetadata)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: posterWidth, alignment: .leading)
            }

            if let catName = categoryName {
                Text(catName)
                    .font(AppTheme.fontMetadata)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: posterWidth, alignment: .leading)
            }
        }
    }
}

// MARK: - Category Detail View
struct SeriesCategoryDetailView: View {
    let playlist: Playlist
    let category: DBCategory

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [SeriesWithCategory] = []

    var body: some View {
        SeriesCategoryContent(playlist: playlist, items: displayItems)
            .equatable()
            .navigationTitle(seriesCategoryDisplayName(category.name))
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
        // Build 63 (item 15): a non-empty query searches the FULL
        // series catalog (hidden categories excluded, exactly as
        // AllSeriesView) — a title filed under another category
        // can now surface from this category's search; the empty
        // query above keeps the category bucket untouched.
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        let source = contentStore.seriesItems
        let result = await Task.detached(priority: .userInitiated) {
            let visible = source.filter { !hidden.contains($0.series.categoryId ?? "") }
            let filtered = visible.filter { CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0.series.name) }
            return CatalogTextSearch.sortSeriesByRelevance(filtered, search: q)
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

struct SeriesCategoryContent: View, Equatable {
    let playlist: Playlist
    let items: [SeriesWithCategory]
    /// Round 14 (B1): a genre chip on a series detail page lands
    /// here with that genre pre-applied to the existing genre filter.
    var initialGenre: String? = nil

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
    @ObservedObject private var contentStore = PlaylistContentStore.shared

    @AppStorage(SeriesSortOption.storageKey) private var sortOption: SeriesSortOption = .defaultOrder
    @State private var showSortSheet = false
    /// Screen-local: genres are specific to the currently shown list.
    @State private var genreFilter: Set<String> = []
    /// Sort/filter output, recomputed off the main thread on input changes.
    @State private var displayItems: [SeriesWithCategory] = []
    /// Genres present in the full list, precomputed to keep the menu O(1) to build.
    @State private var genres: [String] = []
    /// Paginated render count so a huge catalog doesn't build one giant ForEach.
    @State private var visibleCount = Self.pageSize

    private static let pageSize = 90

    init(playlist: Playlist, items: [SeriesWithCategory], initialGenre: String? = nil) {
        self.playlist = playlist
        self.items = items
        self.initialGenre = initialGenre
        _progressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "series"), in: \.appDatabase)
    }

    private var categoryGridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Cheap O(1) change signal for `items`; avoids O(n) array equality in `.task(id:)`.
    private var itemsToken: Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        hasher.combine(items.first?.series.seriesId)
        hasher.combine(items.last?.series.seriesId)
        return hasher.finalize()
    }

    // Build 61 (B8, C1): year + rating facets (genre already lives
    // in `genreFilter` above; countries don't exist on series
    // records, so no country facet is offered — honestly absent).
    @State private var facetSelection = CatalogFacetSelection()
    @State private var facetYears: [Int] = []
    @State private var facetHasRatings = false

    private var isFilterActive: Bool {
        sortOption != .defaultOrder || !genreFilter.isEmpty || !facetSelection.isEmpty
    }

    private func recompute() async {
        let source = items
        let sort = sortOption
        let filter = genreFilter
        let facets = facetSelection
        let (result, allGenres, years) = await Task.detached(priority: .userInitiated) { () -> ([SeriesWithCategory], [String], [Int]) in
            let genreFiltered = SeriesGenre.filter(source, selection: filter)
            let sorted = sort.apply(to: facets.apply(to: genreFiltered))
            return (sorted, SeriesGenre.available(in: source),
                    CatalogFacets.seriesFacets(in: source.map(\.series)).years)
        }.value
        displayItems = result
        genres = allGenres
        facetYears = years
        facetHasRatings = items.contains {
            ContentRating.normalizedRating10(rating: $0.series.rating, rating5Based: $0.series.rating5Based) != nil
        }
        visibleCount = min(Self.pageSize, result.count)
        prefetch(result)
    }

    /// Build 95 (speed, grids): seriesId of the item 15 before
    /// the render end — its appearance pages in the next slice
    /// (the old enumerated `index >= visibleCount - 15` trigger).
    private var loadMoreThresholdSeriesId: Int? {
        let index = visibleCount - 15
        guard index >= 0, index < displayItems.count else { return nil }
        return displayItems[index].series.seriesId
    }

    private func loadMore() {
        guard visibleCount < displayItems.count else { return }
        let pageStart = visibleCount
        visibleCount = min(visibleCount + Self.pageSize, displayItems.count)
        // Round 20 (R20-5): warm the page that is about to be
        // revealed — the old flow only ever prefetched the grid's
        // first 24 covers (at recompute), so every paged-in page
        // painted cold during fast scrolling.
        prefetch(displayItems, startingAt: pageStart)
    }

    var body: some View {
        Group {
            if displayItems.isEmpty {
                EmptyStateView(iconName: "play.tv", message: L("series.empty.no_series"))
            } else {
                ScrollView {
                    LazyVGrid(columns: categoryGridColumns, spacing: posterMetrics.gridRowSpacing) {
                        // Build 95 (speed, grids): prefix slice +
                        // identity page-in trigger — the old
                        // Array(prefix)+enumerated rebuilt two
                        // O(visibleCount) arrays on every body pass,
                        // and this view's body re-runs on every
                        // watch-progress @Query tick.
                        ForEach(displayItems.prefix(visibleCount), id: \.series.seriesId) { item in
                            NavigationLink(destination: SeriesDetailView(playlist: playlist, series: item.series)) {
                                // Build 92 (a04 F3): the shared-card
                                // grid cell (poster card + counts line).
                                SeriesGridPosterCard(
                                    series: item.series,
                                    posterWidth: posterMetrics.categoryGridPosterWidth,
                                    posterHeight: posterMetrics.categoryGridPosterHeight,
                                    watchProgress: progressMap[String(item.series.seriesId)],
                                    seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[item.series.seriesId],
                                    // Build 96 (Series #5): the ONE
                                    // FirstSeenStore badge, here too.
                                    isNew: FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: item.series.seriesId)
                                )
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            // Build 61 (B8, C2/J1): long-press —
                            // Watch Later + favorite groups.
                            .contextMenu {
                                SeriesCardMenuItems(playlist: playlist, series: item.series)
                            }
                            // Build 92 (X3 F4): the same menu's flat
                            // handler as a VoiceOver action.
                            .seriesCardAccessibilityActions(playlist: playlist, series: item.series)
                            .onAppear { if item.series.seriesId == loadMoreThresholdSeriesId { loadMore() } }
                        }
                    }
                    .padding()

                    if visibleCount < displayItems.count {
                        BrandedLoader(size: 28)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                sortFilterMenu
            }
        }
        .task(id: itemsToken) { await recompute() }
        .task(id: sortOption) { await recompute() }
        .task(id: genreFilter) { await recompute() }
        .task(id: facetSelection) { await recompute() }
        .task(id: initialGenre) {
            if let initialGenre, genreFilter.isEmpty {
                genreFilter = [initialGenre]
            }
        }
        .cinematicBackground()
    }

    /// Round 10 (point 13): the raw popover `Menu` is now the
    /// styled `SortFilterSheet` bottom sheet — same state, same
    /// options, same toggle/clear behavior.
    private var sortFilterMenu: some View {
        Button {
            showSortSheet = true
        } label: {
            // Build 95 (W9): the bare stock toolbar glyph becomes
            // a glass chip in the app's chip language — elevated
            // capsule; the glyph keeps its active/inactive pair
            // and takes the accent tint while a filter is active.
            // Same action, same sheet, same state.
            Image(systemName: isFilterActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isFilterActive ? AppTheme.accent : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(AppTheme.elevated))
        }
        .accessibilityLabel(L("sort.title"))
        .sheet(isPresented: $showSortSheet) {
            SortFilterSheet(
                sortRows: SeriesSortOption.allCases.map { option in
                    SortFilterSheet.Row(
                        id: option.rawValue,
                        title: L(option.titleKey),
                        systemImage: option.systemImage,
                        isSelected: sortOption == option
                    ) { sortOption = option }
                },
                filterTitle: L("filter.title"),
                filterRows: genres.map { genre in
                    SortFilterSheet.Row(
                        id: "genre-\(genre)",
                        title: genre,
                        isSelected: genreFilter.contains(genre)
                    ) { toggleGenre(genre) }
                } + facetRows,
                // Round 14 (B1): Clear resets the SORT as well as the
                // genre filter. B8: facets clear with them.
                onClearFilters: (sortOption == .defaultOrder && genreFilter.isEmpty && facetSelection.isEmpty) ? nil : {
                    sortOption = .defaultOrder
                    genreFilter.removeAll()
                    facetSelection.clear()
                }
            )
        }
    }

    /// Build 61 (B8, C1): year + rating-floor rows, built only from
    /// values present in this list.
    /// Build 92 (a03 pattern): the silent `prefix(12)` cap is GONE —
    /// a year past the twelfth was unselectable while series from
    /// it sat in the list (the Movies facet fix, same defect).
    private var facetRows: [SortFilterSheet.Row] {
        var rows: [SortFilterSheet.Row] = []
        for year in facetYears {
            rows.append(SortFilterSheet.Row(
                id: "year-\(year)", title: String(year),
                isSelected: facetSelection.years.contains(year)
            ) {
                if facetSelection.years.contains(year) { facetSelection.years.remove(year) } else { facetSelection.years.insert(year) }
            })
        }
        if facetHasRatings {
            for floor in [7.0, 8.0, 9.0] {
                rows.append(SortFilterSheet.Row(
                    id: "rating-\(floor)", title: L("filter.rating_min_format", Int(floor)),
                    isSelected: facetSelection.minRating == floor
                ) { facetSelection.minRating = facetSelection.minRating == floor ? nil : floor })
            }
        }
        return rows
    }

    private func toggleGenre(_ genre: String) {
        if genreFilter.contains(genre) {
            genreFilter.remove(genre)
        } else {
            genreFilter.insert(genre)
        }
    }

    private func prefetch(_ list: [SeriesWithCategory], startingAt: Int = 0) {
        // Build 90 (RC5): resolve the same chain the grid cards
        // render (cover, then the stored backdrop — SeriesCard)
        // instead of the cover field alone.
        let urls = list.dropFirst(startingAt).prefix(ListImagePrefetch.maxBatch)
            .compactMap { ArtworkURL.posterURL(from: $0.series.cover, displayWidth: posterMetrics.categoryGridPosterWidth) ?? ArtworkURL.posterURL(from: $0.series.backdropPath, displayWidth: posterMetrics.categoryGridPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.categoryGridPosterWidth,
            height: posterMetrics.categoryGridPosterHeight,
            contentMode: .fill,
            loadProfile: .grid
        )
    }
}

// MARK: - All Series (flat browse)

/// Flat grid of every series across categories — the Top Rated
/// shelf's "See all". Build 88 (Part 2-B): renders through the
/// shared CatalogGridView (poster grid, in-section search,
/// "N of N"); this view keeps only the data rule it always had
/// (hidden categories excluded). The grid's own search replaces
/// the page's old searchable + relevance-sort plumbing.
/// Build 95 (ORG, W5): the Series tab's Popular shelf passes its
/// OWN title (`titleOverride`) and `ratingSorted` — its See-all
/// page now carries the shelf's title and the shelf's rating
/// order over the full list, the Movies tab's Top Movies
/// convention (MovieGenreGridView: full catalog, rating order,
/// shelf title). The defaults keep the Home rail's call site
/// byte-identical in behaviour: "All Series", catalog order.
struct AllSeriesView: View {
    let playlist: Playlist
    var titleOverride: String? = nil
    var ratingSorted: Bool = false

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @State private var displayItems: [DBSeries] = []
    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        CatalogGridView(
            title: titleOverride ?? L("browse.all_series"),
            items: displayItems,
            searchPlaceholder: L("series.search_placeholder"),
            itemTitle: { $0.name },
            emptySystemImage: "tv",
            // Build 95 (speed-images): the seriesPosterCard chain
            // below, verbatim, so prefetch keys match render keys.
            itemArtworkURL: { ArtworkURL.url(from: $0.cover) ?? ArtworkURL.url(from: $0.backdropPath) },
            prefetchKeyPrefix: "catalog-all-series",
            cell: { series in
                NavigationLink {
                    SeriesDetailView(playlist: playlist, series: series)
                } label: {
                    seriesPosterCard(
                        series,
                        posterWidth: posterMetrics.categoryGridPosterWidth,
                        posterHeight: posterMetrics.categoryGridPosterHeight,
                        imageLoadProfile: .grid,
                        // Build 96 (Series #5/#7): the ONE
                        // FirstSeenStore badge (was a different
                        // newest-20 slice than the tab's) + counts.
                        isNew: FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: series.seriesId),
                        seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId]
                    )
                }
                .buttonStyle(PressScaleButtonStyle())
                // Build 96 (Series #14): the card menu pair.
                .contextMenu {
                    SeriesCardMenuItems(playlist: playlist, series: series)
                }
                .seriesCardAccessibilityActions(playlist: playlist, series: series)
            }
        )
        .task(id: contentStore.streamsLoaded) { await recompute() }
        .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")) { await recompute() }
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        let source = contentStore.seriesItems
        let sorted = ratingSorted
        // All work off the main thread; the catalog can be very large.
        let result = await Task.detached(priority: .userInitiated) {
            let visible = source.filter { !hidden.contains($0.series.categoryId ?? "") }.map(\.series)
            guard sorted else { return visible }
            // Build 95 (ORG, W5): the shelf's own order over the
            // full list — normalized rating desc, unrated last,
            // name as the tiebreak (the store ranking's rule).
            return visible.sorted { a, b in
                let r1 = ContentRating.normalizedRating10(rating: a.rating, rating5Based: a.rating5Based) ?? -1
                let r2 = ContentRating.normalizedRating10(rating: b.rating, rating5Based: b.rating5Based) ?? -1
                if r1 != r2 { return r1 > r2 }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

// MARK: - Series info loading (the ONE pipeline)

/// Build 92 (a04 F2): the ONE series-info fetch/save pipeline.
/// It existed as near-verbatim copies — Series Detail and
/// HistorySeriesPlayerShell — that had already drifted apart
/// (the detail copy enriched the series metadata and refreshed
/// counts; fixes landed in one copy and not the others). Now
/// the shared core lives here exactly once: fetch → save
/// seasons/episodes → ghost-episode cleanup → mark the series
/// `seasonsLoaded`, in one transaction. The fetch/save error
/// is THROWN so each caller surfaces it its own way (the
/// detail page's error state, the history shell's alert).
/// `enrichSeries` is Series Detail's
/// metadata update: when provided, the series it returns is saved
/// (update) INSTEAD of the plain seasonsLoaded flip.
enum SeriesInfoLoader {
    static func fetchAndSave(
        playlist: Playlist,
        seriesId: Int,
        enrichSeries: ((XtreamSeriesInfoResponse) -> DBSeries)? = nil
    ) async throws -> XtreamSeriesInfoResponse {
        let client = XtreamAPIClient(playlist: playlist)
        let info = try await client.getSeriesInfo(seriesId: seriesId)
        let episodesBySeason = info.episodesBySeasonNumber

        try await AppDatabase.shared.write { db in
            // Round 15 (C8): ghost-episode cleanup — the fetched
            // set is collected first, then this series' stored
            // episodes absent from it are deleted in the same
            // transaction.
            var fetchedEpisodeIds = Set<String>()
            for (seasonNum, apiSeason) in info.resolvedSeasons {
                let seasonId = DBSeason.scopedId(playlistId: playlist.id, seriesId: seriesId, seasonNumber: seasonNum)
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
                    seriesId: seriesId,
                    playlistId: playlist.id
                )
                try dbSeason.save(db)

                for ep in eps {
                    let dbEp = DBEpisode(
                        id: DBEpisode.scopedId(playlistId: playlist.id, panelEpisodeId: ep.id, seasonId: seasonId, episodeNum: ep.episodeNum, title: ep.title),
                        episodeId: ep.id,
                        episodeNum: ep.episodeNum,
                        title: ep.title,
                        containerExtension: ep.containerExtension,
                        info: ep.info?.plot,
                        cover: ep.stillURLString,
                        duration: ep.info?.duration,
                        rating: ep.info?.rating,
                        seasonId: seasonId
                    )
                    fetchedEpisodeIds.insert(dbEp.id)
                    try dbEp.save(db)
                }
            }

            let storedSeasonIds = try DBSeason
                .filter(Column("seriesId") == seriesId && Column("playlistId") == playlist.id)
                .fetchAll(db)
                .map(\.id)
            if !storedSeasonIds.isEmpty {
                let stored = try DBEpisode
                    .filter(storedSeasonIds.contains(Column("seasonId")))
                    .fetchAll(db)
                for stale in stored where !fetchedEpisodeIds.contains(stale.id) {
                    try stale.delete(db)
                }
            }

            if let enrichSeries {
                try enrichSeries(info).update(db)
            } else if var storedSeries = try DBSeries
                .filter(Column("seriesId") == seriesId && Column("playlistId") == playlist.id)
                .fetchOne(db) {
                // So it isn't fetched again on the next open.
                storedSeries.seasonsLoaded = true
                try storedSeries.save(db)
            }
        }
        return info
    }
}

// MARK: - Series Detail View (Lazy Loading Seasons)
struct SeriesDetailView: View {
    let playlist: Playlist
    var series: DBSeries

    @Environment(\.posterMetrics) private var posterMetrics
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @State private var isLoading = false
    /// Build 96 (TMDB-ready): TMDB enrichment for this record,
    /// resolved by the task below keyed on the record's stored
    /// `tmdbId`. Nil while no TMDB API key is configured — i.e.
    /// always, until the owner supplies one — in which case the
    /// hero below renders exactly as it did before this build.
    @State private var tmdbDetails: TMDBDetails?
    @State private var errorMessage: String?
    @State private var selectedSeasonId: String?
    @State private var enlargedImage: IdentifiableURL?
    @State private var showNavTitle: Bool = false
    @State private var selectedEpisode: (DBEpisode, DBWatchHistory?)?
    @State private var episodeNavPrevious: DBEpisode?
    @State private var episodeNavNext: DBEpisode?
    /// The episode the watch history points at (for the
    /// "Continue • Episode N" label and the download row) and the
    /// series' first episode (the no-history download target) —
    /// both resolved from the database, never assumed.
    @State private var resumeEpisode: DBEpisode?
    @State private var firstEpisode: DBEpisode?
    /// Build 82 (item 3): the first episode of the season the
    /// user has SELECTED with the season chips — the Play
    /// button's target whenever the on-screen season is not
    /// the resume episode's own season.
    @State private var selectedSeasonFirstEpisode: DBEpisode?
    /// Round 14 (B1): series Play surfaces a VISIBLE failure when no
    /// episode resolves — never a silent no-op.
    @State private var showPlayFailure = false
    /// Round 14 (B3): the "Play next unwatched" target — the episode
    /// after the latest watched one in chain order, when one exists.
    @State private var nextUnwatchedEpisode: DBEpisode?
    /// Round 15 (C8): episodes present in the DB that weren't in the
    /// known-ID set from the previous detail open (first open only
    /// records the baseline).
    @State private var newEpisodeCount = 0
    // Build 61 (B8): C5 watched progress, J2 More Like This, C2
    // watch-later store, parental guard state.
    @State private var seriesWatchedProgress: (watched: Int, total: Int)?
    /// Build 92 (X2 #4): the library stats line's data — season /
    /// episode counts from the same DB pass as the watched
    /// progress, plus the total runtime text. The runtime is set
    /// ONLY when every episode's duration string parsed (see
    /// loadSeriesWatchedProgress); nil runtime = counts alone.
    @State private var seriesLibraryStats: (seasons: Int, episodes: Int, totalRuntime: String?)?
    /// Build 93 (C3): per-season watched counts from the same
    /// pass as seriesWatchedProgress — drives the season header's
    /// mark-season-watched toggle label.
    @State private var seasonWatchedCounts: [String: (watched: Int, total: Int)] = [:]
    /// Build 93 (C3): the selected season's total file size —
    /// set ONLY when EVERY episode's size was learned via HEAD
    /// (the same all-or-nothing honesty as the runtime total);
    /// nil = the season header shows no size.
    @State private var selectedSeasonSizeText: String?
    @State private var moreLikeThisSeries: [DBSeries] = []
    /// Build 92 (feature): "More from this director" — every OTHER
    /// series in the catalog with the same director (stored
    /// metadata, computed alongside More Like This); empty hides
    /// the shelf. `directorName` is the director the shelf is for.
    @State private var directorSeriesItems: [DBSeries] = []
    @State private var directorName: String?
    /// Build 92 (feature): the filmography sheet's person — set by
    /// the About section's director / cast taps.
    @State private var filmographyPerson: PersonFilmographyTarget?
    @State private var pendingSeriesDetail: DBSeries?
    @State private var parentalBlocked = false
    @State private var showParentalPIN = false
    @ObservedObject private var watchlistStore = WatchlistStore.shared
    @ObservedObject private var episodeWatchStore = EpisodeWatchStore.shared
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    /// One navigation route for genre + people browsing (single
    /// destination registration per type, as SwiftUI requires).
    @State private var pendingRoute: MovieDetailRoute?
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

    private var heroConfig: DetailHeroConfig {
        DetailHeroConfig(
            title: currentSeries.name,
            backdropURL: ArtworkURL.backdropURL(providerRaw: currentSeries.backdropPath, tmdbPath: tmdbDetails?.backdropPath),
            posterURL: ArtworkURL.posterURL(providerRaw: currentSeries.cover, tmdbPath: tmdbDetails?.posterPath),
            year: DetailFormatting.year(from: currentSeries.releaseDate),
            releaseDate: currentSeries.releaseDate,
            runtime: DetailFormatting.seriesRuntime(currentSeries.episodeRunTime),
            // Build 96 (X-5): the series runtime is per-episode;
            // movies pass no qualifier and render bare.
            runtimeQualifier: L("detail.runtime_per_episode"),

            // B7: the hero reads the ONE rating normalization point.
            rating10: ContentRating.normalizedRating10(
                rating: currentSeries.rating,
                rating5Based: currentSeries.rating5Based
            ),
            ratingText: currentSeries.rating,
            // Build 96 (TMDB-ready): carried provenance (see
            // DetailHeroConfig.ratingAttribution) — not rendered
            // yet; the hero's number above stays the provider's.
            ratingAttribution: tmdbDetails?.sourcedRating,
            posterIconName: "play.tv",
            backdropIconName: "play.tv"
        )
    }

    private var trailerURL: URL? {
        // C7 validation, same rule as the movie side: only a real
        // YouTube URL or a bare 11-char video id produces a trailer.
        guard let raw = currentSeries.youtubeTrailer?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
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

    private var hasResume: Bool {
        guard let h = watchHistory else { return false }
        return h.lastTimeMs > 5000
    }

    /// Round 14 (B8): the ONE finished threshold — ≥98%. A
    /// finished latest episode means the primary
    /// action moves to the NEXT episode, not a resume into the last
    /// seconds.
    private var resumeIsFinished: Bool {
        guard let h = watchHistory, h.durationMs > 0 else { return false }
        return Double(h.lastTimeMs) / Double(h.durationMs) >= 0.98
    }

    /// Seasons in chain order (season 0 last — see
    /// SeriesPlaybackOrdering): the first entry is the first REGULAR
    /// season whenever one exists.
    private var orderedSeasons: [DBSeason] {
        SeriesPlaybackOrdering.orderedSeasons(seasons)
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

    /// Build 93 (C2#7): the share payload — the title (and year
    /// when stored) as plain text, the movie page's rule.
    private var shareText: String {
        if let year = DetailFormatting.year(from: currentSeries.releaseDate) {
            return "\(currentSeries.name) (\(year))"
        }
        return currentSeries.name
    }

    /// Build 93 (C3): the episode the panel opens scrolled to —
    /// the in-progress resume episode, when it belongs to the
    /// season on screen. A finished episode is not a scroll
    /// target (the next unwatched is the interesting row then,
    /// and it follows immediately in the list anyway).
    private var episodeScrollTargetId: String? {
        guard hasResume, !resumeIsFinished,
              let resume = resumeEpisode,
              resume.seasonId == selectedSeasonId else { return nil }
        return resume.id
    }

    var body: some View {
        Group {
            if isLoading && !currentSeries.seasonsLoaded {
                VStack(spacing: 12) {
                    BrandedLoader()
                    Text(L("detail.loading_series"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = errorMessage {
                errorView(error)
            } else {
                // Build 92 (a03 pattern): the content measures its
                // OWN container so the hero height follows the
                // window (see detailHeroHeight), never a fixed
                // 380 pt.
                GeometryReader { geo in
                    contentScroll(heroHeight: Self.detailHeroHeight(for: geo.size))
                }
            }
        }
        .navigationTitle(showNavTitle ? currentSeries.name : "")
        .navigationBarTitleDisplayMode(.inline)
        // Build 93 (C3): a pushed detail page hides the floating
        // tab bar — the movie detail page's build-92 (a17) fix,
        // which this page never received (it compensated with
        // 96 pt of bottom padding instead; now 88, the movie
        // page's clearance).
        .toolbar(.hidden, for: .tabBar)
        // Build 93 (C2#7): share the title (and year) as text —
        // no invented URL.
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
            FullscreenImageViewer(url: wrapper.url)
        }
        // Round 14 (B1): the visible Play failure.
        .alert(L("series.no_seasons_info"), isPresented: $showPlayFailure) {
            Button(L("common.ok"), role: .cancel) {}
        }
        .navigationDestination(item: $pendingRoute) { route in
            switch route {
            case .genre(let genre):
                SeriesGenreGridView(playlist: playlist, genre: genre)
            case .person(let person):
                PersonTitlesView(playlist: playlist, person: person)
            }
        }
        // Build 61 (B8, J2): More Like This target.
        .navigationDestination(item: $pendingSeriesDetail) { next in
            SeriesDetailView(playlist: playlist, series: next)
        }
        .task {
            // Build 61 (B8): parental guard for the series
            // detail-open path + NEW-badge clearing (R2/R5).
            if ParentalControlStore.shared.isBlocked(
                playlistId: playlist.id, type: "series", categoryId: currentSeries.categoryId
            ) {
                parentalBlocked = true
                showParentalPIN = true
            }
            FirstSeenStore.shared.markOpened(playlistId: playlist.id, itemKey: "series:\(currentSeries.seriesId)")
            if !currentSeries.seasonsLoaded {
                await fetchSeriesInfo()
            }
        }
        .task(id: currentSeries.seasonsLoaded) { await loadSeriesWatchedProgress() }
        .task(id: episodeWatchStore.version) { await loadSeriesWatchedProgress() }
        .task(id: currentSeries.seriesId) { await computeMoreLikeThis() }
        // Build 96 (TMDB-ready): resolves instantly to nil while
        // no TMDB key exists (the enrichment actor's dormancy
        // gate); with a key, it fires when the series-info fetch
        // persists the record's `tmdbId` and the @Query-backed
        // `currentSeries` picks it up.
        .task(id: currentSeries.tmdbId) {
            tmdbDetails = await TMDBEnrichment.shared.details(kind: .tv, tmdbId: currentSeries.tmdbId)
        }
        .sheet(isPresented: $showParentalPIN) {
            PINEntrySheet(message: L("parental.locked.enter_pin")) {
                if let categoryId = currentSeries.categoryId {
                    ParentalControlStore.shared.unlockForSession(
                        playlistId: playlist.id, type: "series", categoryId: categoryId
                    )
                }
                parentalBlocked = false
            }
        }
        // Build 92 (feature): cast & director filmography sheet —
        // every OTHER title in the user's own catalog with the
        // tapped person (see PersonFilmographySheet).
        .sheet(item: $filmographyPerson) { target in
            PersonFilmographySheet(
                playlist: playlist,
                person: target.name,
                excludeSeriesId: currentSeries.seriesId
            )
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
        .task(id: watchHistory?.streamId) { await loadResumeEpisode() }
        // Build 93 (C3): the selected season's total size (HEAD
        // probes, all-or-nothing — see loadSelectedSeasonSize).
        .task(id: selectedSeasonId) { await loadSelectedSeasonSize() }
        .task(id: seasonPlayTargetKey) { await loadSelectedSeasonFirstEpisode() }
        .task(id: watchHistory?.streamId) { await loadNextUnwatched() }
        .task(id: seasons.first?.id) { await loadFirstEpisode() }
        .task(id: currentSeries.seasonsLoaded) {
            if currentSeries.seasonsLoaded {
                await detectNewEpisodes()
            }
        }
        .cinematicBackground()
    }

    /// Build 92 (a03 pattern): hero height from the page's own
    /// container height — 45% of it, clamped to a sane band —
    /// the same rule the movie detail page now uses, replacing
    /// the fixed 380 pt that hard-fit one phone size.
    private static func detailHeroHeight(for size: CGSize) -> CGFloat {
        min(max(size.height * 0.45, 320), 540)
    }

    /// Build 82 (item 3): the season currently on screen (the
    /// chip selection), when one is selected.
    private var selectedSeason: DBSeason? {
        guard let sid = selectedSeasonId else { return nil }
        return seasons.first { $0.id == sid }
    }

    /// Build 92 (X2 #6): the selected season's meta line — air
    /// year + vote average in the app's rating style (gold star,
    /// one decimal, app locale). Renders nothing when the season
    /// carries neither value.
    @ViewBuilder
    private var selectedSeasonMetaLine: some View {
        if let season = selectedSeason {
            let year = DetailFormatting.year(from: season.airDate)
            let vote = Self.seasonVoteText(season.voteAverage)
            if year != nil || vote != nil {
                HStack(spacing: 8) {
                    if let year {
                        Text(year)
                    }
                    if year != nil && vote != nil {
                        Text("•")
                            .foregroundStyle(.tertiary)
                    }
                    if let vote {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.ratingGold.opacity(0.95))
                            Text(vote)
                        }
                    }
                }
                .font(AppTheme.fontMetadata.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            }
        }
    }

    /// Build 92 (X2 #6): a season vote average as display text —
    /// the same honesty rule as `ContentRating.parseRating10`
    /// (only a value in (0, 10] is a score; anything else is
    /// absent, never rescaled), formatted with the app's locale
    /// at one decimal.
    private static func seasonVoteText(_ value: Double?) -> String? {
        guard let value, value > 0, value <= 10 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = AppTheme.appLocale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        formatter.minimumFractionDigits = 0
        formatter.roundingMode = .halfUp
        return formatter.string(from: NSNumber(value: value))
    }

    /// Whether the saved resume point belongs to the season on
    /// screen. While the resume episode is still resolving, the
    /// answer stays "yes" — the legacy resume behaviour holds
    /// until the record proves it points at another season.
    private var resumeAppliesToSelectedSeason: Bool {
        guard hasResume else { return false }
        guard let sid = selectedSeasonId, let resume = resumeEpisode else { return true }
        return resume.seasonId == sid
    }

    /// Build 82 (item 3): Play targets the SELECTED season
    /// whenever the on-screen season is not the resume
    /// episode's season — the button must never silently play
    /// a different season than the one the user is looking at
    /// (the owner's build-81 video: chips on Season 3, the
    /// button still played Season 1 Episode 1).
    private var playTargetsSelectedSeason: Bool {
        selectedSeason != nil && !resumeAppliesToSelectedSeason
    }

    /// The big Play button's label (point 20): "Continue • Episode
    /// N" with the REAL episode number from the resumed episode's
    /// record; "Play Episode 1" when there is no history but the
    /// series has seasons; the previous generic labels otherwise.
    /// Round 14 (B8): a FINISHED latest episode (≥98%) labels the
    /// button with the NEXT episode instead of "Continue".
    /// Build 82 (item 3): when the on-screen season is not the
    /// resume season, the label names the SELECTED season and
    /// its first episode ("Play S3 · Episode 1").
    private var primaryActionTitle: String {
        if playTargetsSelectedSeason, let season = selectedSeason {
            if let ep = selectedSeasonFirstEpisode, let num = ep.episodeNum {
                return L("detail.play_season_episode", season.seasonNumber, num)
            }
            return L("detail.play_season", season.seasonNumber)
        }
        if hasResume {
            if resumeIsFinished {
                if let num = nextUnwatchedEpisode?.episodeNum {
                    return L("detail.continue_episode", num)
                }
                return L("detail.play_next_unwatched")
            }
            if let num = resumeEpisode?.episodeNum {
                return L("detail.continue_episode", num)
            }
            return L("detail.resume")
        }
        return seasons.isEmpty ? L("detail.watch") : L("detail.play_episode_1")
    }

    /// The download row's target: the resumed episode when there is
    /// one, else the first episode — nil (row omitted) until one
    /// actually resolves from the database.
    private var downloadTargetEpisode: DBEpisode? {
        resumeEpisode ?? firstEpisode
    }

    private func loadResumeEpisode() async {
        guard let history = watchHistory else { resumeEpisode = nil; return }
        let streamId = history.streamId
        let ep = try? await AppDatabase.shared.read { db in
            try DBEpisode.filter(Column("episodeId") == streamId || Column("id") == streamId).fetchOne(db)
        }
        resumeEpisode = ep ?? nil
    }

    private func loadFirstEpisode() async {
        // Round 14 (B8): the first episode comes from the chain
        // ordering — season 0 is skipped whenever a season ≥ 1
        // exists (it stays manually reachable in the episode list).
        let ep = try? await AppDatabase.shared.read { db in
            try SeriesPlaybackOrdering.firstEpisode(
                seriesId: currentSeries.seriesId,
                playlistId: playlist.id,
                db: db
            )
        }
        firstEpisode = ep ?? nil
    }

    /// B3: the next unwatched episode = the chain successor of the
    /// latest watched episode.
    private func loadNextUnwatched() async {
        guard let history = watchHistory else { nextUnwatchedEpisode = nil; return }
        let ctx = try? await AppDatabase.shared.read { db in
            try SeriesPlaybackOrdering.navigationContext(
                playlistId: playlist.id,
                playbackStreamId: history.streamId,
                seriesIdHint: String(currentSeries.seriesId),
                db: db
            )
        }
        nextUnwatchedEpisode = ctx?.next ?? nil
    }

    private func playNextUnwatched() {
        guard let next = nextUnwatchedEpisode else {
            // B1: a Play tap that resolves nothing must SAY so.
            showPlayFailure = true
            return
        }
        selectedEpisode = (next, nil)
        presentEpisodeOverlay(ep: next, history: nil)
    }

    /// Build 93 (C3): restart the in-progress episode from the
    /// beginning — the same episode presented with NO history
    /// (the shells start at 0 when history is nil), the movie
    /// page's `presentMoviePlayer(resume: false)` equivalent.
    private func restartResumeEpisode() {
        guard let ep = resumeEpisode else { return }
        selectedEpisode = (ep, nil)
        presentEpisodeOverlay(ep: ep, history: nil)
    }

    /// Round 15 (C8): new-episode detection by episode-ID diff at
    /// detail open. The known set lives in UserDefaults per playlist
    /// + series; the FIRST open only records the baseline.
    private func detectNewEpisodes() async {
        let key = "series.known_episode_ids.\(playlist.id.uuidString).\(currentSeries.seriesId)"
        let sid = currentSeries.seriesId
        let pid = playlist.id
        let current = try? await AppDatabase.shared.read { db -> Set<String> in
            let seasonIds = try DBSeason
                .filter(Column("seriesId") == sid && Column("playlistId") == pid)
                .fetchAll(db)
                .map(\.id)
            guard !seasonIds.isEmpty else { return [] }
            let episodes = try DBEpisode
                .filter(seasonIds.contains(Column("seasonId")))
                .fetchAll(db)
            return Set(episodes.map { $0.episodeId ?? $0.id })
        }
        guard let current, !current.isEmpty else { return }
        let known = UserDefaults.standard.stringArray(forKey: key).map(Set.init)
        if let known {
            newEpisodeCount = current.subtracting(known).count
        } else {
            newEpisodeCount = 0
        }
        UserDefaults.standard.set(Array(current), forKey: key)
    }

    /// Round 14 (B8): enqueue EVERY episode of a season through the
    /// existing DownloadManager queue (the same call the per-episode
    /// DownloadButton makes).
    private func downloadSeason(_ season: DBSeason) {
        let pid = playlist.id
        let seriesName = currentSeries.name
        let seriesCover = currentSeries.cover
        let seriesIdString = String(currentSeries.seriesId)
        Task {
            let episodes = (try? await AppDatabase.shared.read { db in
                try DBEpisode
                    .filter(Column("seasonId") == season.id)
                    .fetchAll(db)
            }) ?? []
            for episode in SeriesPlaybackOrdering.orderedEpisodes(episodes) {
                let streamId = episode.episodeId ?? episode.id
                // Build 96 (VAULT): no URL is built here — the
                // pump rebuilds it from the row's identity.
                // (Previously an unbuildable URL silently skipped
                // the episode; now its row enqueues and fails
                // visibly in the pump instead.)
                await DownloadManager.shared.enqueue(
                    id: DownloadManager.idFor(episode: pid, episodeId: streamId),
                    playlistId: pid,
                    streamId: streamId,
                    type: "episode",
                    title: episode.title ?? seriesName,
                    secondaryTitle: seriesName,
                    imageURL: episode.cover ?? seriesCover,
                    containerExtension: episode.containerExtension,
                    seriesId: seriesIdString,
                    seasonNumber: season.seasonNumber,
                    episodeNumber: episode.episodeNum
                )
            }
        }
    }

    private func presentEpisodeOverlay(ep: DBEpisode, history: DBWatchHistory?) {
        Task {
            // Build 63 (item 6): bounded lookup, same rule as the
            // movie Play path — the tap can never die silently
            // inside this await again.
            async let localURLTask = DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(episode: playlist.id, episodeId: ep.episodeId ?? ep.id),
                timeout: 1.5
            )
            // Build 64 (A3-ii): the navigation context is resolved
            // BEFORE presenting, in parallel with the download
            // lookup — the presented player's prev/next flags are
            // correct from the first frame and an episode tap
            // produces exactly ONE presentation / ONE engine load.
            // (Build 63 loaded neighbors in the presented player's
            // `.task` and RE-PRESENTED the same episode when they
            // landed — always, on first tap — paying the bounded
            // race twice and arming the retry ladder on a fresh
            // load; with churn teardown the second load could
            // no-op silently.)
            async let neighborsTask = fetchEpisodeNavigationContext(for: ep)
            let localURL = await localURLTask
            let ctx = await neighborsTask
            await MainActor.run {
                episodeNavPrevious = ctx?.previous
                episodeNavNext = ctx?.next
                presentEpisodeOverlay(ep: ep, history: history, localOverrideURL: localURL)
            }
        }
    }

    /// The DB navigation-context fetch, shared by the
    /// pre-presentation resolution and the state-only refresh.
    private func fetchEpisodeNavigationContext(for ep: DBEpisode) async -> SeriesPlaybackOrdering.NavigationContext? {
        let playId = ep.episodeId ?? ep.id
        return try? await AppDatabase.shared.read { db in
            try SeriesPlaybackOrdering.navigationContext(
                playlistId: playlist.id,
                playbackStreamId: playId,
                seriesIdHint: String(currentSeries.seriesId),
                db: db
            )
        }
    }

    private func presentEpisodeOverlay(ep: DBEpisode, history: DBWatchHistory?, localOverrideURL: URL?) {
        // A new episode's player must never render the PREVIOUS
        // episode's next-episode numbers: clear the pair here; the
        // presented player's neighbor load fills in this episode's.
        let remoteURL = PlaybackURLBuilder(playlist: playlist).seriesURL(
            streamId: ep.episodeId ?? ep.id, containerExtension: ep.containerExtension
        )
        // Build 63 (item 16): this guard was the episode path's
        // last silent death — a switch tap (episode list, next /
        // previous) whose URL failed to build vanished with no
        // feedback at all, the exact failure shape B1 outlawed on
        // the neighbouring paths. It now surfaces the same
        // play-failure alert they use.
        guard let url = localOverrideURL ?? remoteURL else {
            showPlayFailure = true
            return
        }
        let cover = ep.cover.flatMap { ArtworkURL.url(from: $0) } ?? currentSeries.cover.flatMap { ArtworkURL.url(from: $0) }
        // Build 95 (TYPO): the player title matches the series
        // shell's one format ("N. Title" —
        // HistorySeriesPlayerShell); the guard keeps a panel title
        // that already bakes the number in from doubling it.
        let rawPlayerTitle = ep.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let basePlayerTitle = rawPlayerTitle.isEmpty ? L("detail.episode_fallback") : rawPlayerTitle
        let playerTitle: String = {
            if let num = ep.episodeNum, !basePlayerTitle.hasPrefix("\(num).") {
                return "\(num). \(basePlayerTitle)"
            }
            return basePlayerTitle
        }()
        playerOverlay.present(onDismiss: { selectedEpisode = nil }, skipDownloadCheck: localOverrideURL != nil, playlistId: playlist.id) {
            PlayerView(
                url: url,
                title: playerTitle,
                subtitle: currentSeries.name,
                artworkURL: cover,
                isLiveStream: false,
                playlistId: playlist.id,
                streamId: ep.episodeId ?? ep.id,
                type: "series",
                seriesId: String(currentSeries.seriesId),
                resumeTimeMs: history?.lastTimeMs,
                containerExtension: ep.containerExtension,
                // Build 92 (a04 F1): the playlist's User-Agent +
                // custom headers ride EVERY series playback —
                // this detail-page shell was the one series path
                // still dropping them (HistorySeriesPlayerShell
                // passes both), so a UA/header-gated provider
                // played from the shell but failed from an
                // episode tap here.
                userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                customHeaders: playlist.customHeaders,
                canGoToPreviousEpisode: episodeNavPrevious != nil,
                canGoToNextEpisode: episodeNavNext != nil,
                onPreviousEpisode: { selectAdjacentEpisode(goBack: true) },
                onNextEpisode: { selectAdjacentEpisode(goBack: false) },
                // Round 8 (F-7): the inert `onNavigateToDetail: { _, _ in }`
                // that used to sit here is REMOVED, not wired — this
                // player is presented FROM SeriesDetailView, so the
                // title tap's "go to detail" has nowhere to go: closing
                // the player already lands on this series' detail. With
                // the parameter nil the title tap is inert by design
                // (the history/VOD shells pass real closures because
                // they are NOT already on the detail screen).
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
                .foregroundColor(AppTheme.statusError)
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

    /// Build 92 (X2 #4): the library stats line under the hero —
    /// "3 Seasons • 24 Episodes • 18h 20m" — ALWAYS visible once
    /// the series' episodes are in the DB (unlike the watched
    /// -progress block below it, which needs a watched episode).
    /// Build 95 (dedup): this line is the page's ONE display of
    /// both the season count and the episode count — the
    /// Episodes section header no longer repeats the episode
    /// count, and no other block on the page shows either count.
    /// The runtime segment appears only when every episode's
    /// duration parsed (see loadSeriesWatchedProgress); the
    /// counts use the same plural-aware keys the series cards
    /// render, so the line and the cards can never disagree in
    /// form.
    @ViewBuilder
    private var seriesStatsLine: some View {
        if let stats = seriesLibraryStats {
            let parts = [
                seriesCountsText(seasons: stats.seasons, episodes: stats.episodes),
                stats.totalRuntime
            ].compactMap { $0 }
            Text(parts.joined(separator: " • "))
                .font(AppTheme.fontMetadata.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, -8)
        }
    }

    /// Build 93 (C3): the mark-series row under the stats line.
    /// The label flips on the effective counts: a fully-watched
    /// series offers "mark unwatched", anything else offers
    /// "mark watched".
    @ViewBuilder
    private var markSeriesRow: some View {
        let total = seriesWatchedProgress?.total ?? 0
        let allWatched = total > 0 && seriesWatchedProgress?.watched == total
        Button {
            setSeriesWatched(!allWatched)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: allWatched ? "eye.slash" : "checkmark.circle")
                    .font(.footnote.weight(.semibold))
                Text(allWatched ? L("series.mark_series_unwatched") : L("series.mark_series_watched"))
                    .font(.footnote.weight(.semibold))
                Spacer()
            }
            .foregroundStyle(AppTheme.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
        .padding(.horizontal, 16)
        .padding(.top, -10)
    }

    /// Build 93 (C3): the (episodeKey, historyWatched) pairs a
    /// bulk verdict applies to — one season's episodes, or the
    /// whole series' when `seasonId` is nil. Computed from the
    /// DB exactly as loadSeriesWatchedProgress computes its
    /// counts, so the verdicts land on the same identities.
    private func episodeVerdictPairs(seasonId: String?) async -> [(key: String, historyWatched: Bool)] {
        let pid = playlist.id
        let sid = currentSeries.seriesId
        let rows = try? await AppDatabase.shared.read { db -> [(key: String, historyWatched: Bool)] in
            let seasonRows = try DBSeason
                .filter(Column("seriesId") == sid && Column("playlistId") == pid)
                .fetchAll(db)
            let seasonIds = seasonId.map { [$0] } ?? seasonRows.map(\.id)
            guard !seasonIds.isEmpty else { return [] }
            let episodes = try DBEpisode
                .filter(seasonIds.contains(Column("seasonId")))
                .fetchAll(db)
            let history = try DBWatchHistory
                .filter(Column("playlistId") == pid && Column("type") == "series" && Column("seriesId") == String(sid))
                .fetchAll(db)
            let historyByKey = Dictionary(history.map { ($0.streamId, $0) }, uniquingKeysWith: { first, _ in first })
            return episodes.map { episode in
                let key = episode.episodeId ?? episode.id
                let row = historyByKey[key]
                return (key, EpisodeWatched.historyWatched(lastTimeMs: row?.lastTimeMs ?? 0, durationMs: row?.durationMs ?? 0))
            }
        }
        return rows ?? []
    }

    /// Build 93 (C3): apply a bulk verdict through the ONE
    /// episode store — the same override semantics as the
    /// per-episode toggle (a verdict equal to the history-implied
    /// state clears the override instead of storing it). The
    /// store's version bump re-runs loadSeriesWatchedProgress,
    /// so every count on this page refreshes from the result.
    private func applyWatchedVerdict(_ watched: Bool, to pairs: [(key: String, historyWatched: Bool)]) {
        for pair in pairs {
            episodeWatchStore.setWatched(watched, playlistId: playlist.id, episodeKey: pair.key, historyWatched: pair.historyWatched)
        }
    }

    private func setSeasonWatched(_ season: DBSeason, watched: Bool) {
        Haptics.success()
        Task {
            let pairs = await episodeVerdictPairs(seasonId: season.id)
            applyWatchedVerdict(watched, to: pairs)
        }
    }

    private func setSeriesWatched(_ watched: Bool) {
        Haptics.success()
        Task {
            let pairs = await episodeVerdictPairs(seasonId: nil)
            applyWatchedVerdict(watched, to: pairs)
        }
    }

    /// Build 93 (C3): the selected season's total file size.
    /// HEAD-probes the season's episodes through the shared size
    /// cache (sequential, cached across rows/seasons) and shows
    /// a total ONLY when every episode answered — the runtime
    /// total's all-or-nothing rule: a partial sum dressed as a
    /// total would be a false claim. Fail-closed throughout.
    private func loadSelectedSeasonSize() async {
        selectedSeasonSizeText = nil
        guard let sid = selectedSeasonId else { return }
        let episodes = (try? await AppDatabase.shared.read { db in
            try DBEpisode
                .filter(Column("seasonId") == sid)
                .fetchAll(db)
        }) ?? []
        guard !episodes.isEmpty else { return }
        let builder = PlaybackURLBuilder(playlist: playlist)
        var total: Int64 = 0
        for episode in episodes {
            if Task.isCancelled { return }
            guard let url = builder.seriesURL(
                streamId: episode.episodeId ?? episode.id,
                containerExtension: episode.containerExtension
            ), let size = await RemoteFileSizeCache.shared.size(for: url, playlist: playlist) else {
                selectedSeasonSizeText = nil
                return
            }
            total += size
        }
        guard !Task.isCancelled else { return }
        selectedSeasonSizeText = RemoteFileSizeCache.text(for: total)
    }

    private func contentScroll(heroHeight: CGFloat) -> some View {
        // Build 93 (C3): the reader exists for ONE job — opening
        // a long season scrolled to the in-progress episode (the
        // proxy is handed to the episodes panel).
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                DetailHero(config: heroConfig, heroHeight: heroHeight) { url in
                    enlargedImage = IdentifiableURL(url: url)
                }
                // Build 88 (Part 2-B): the approved mockup's
                // ambient accent under-glow beneath the hero —
                // a soft shadow only; the hero's own art chain
                // (DetailHero) is untouched.
                .shadow(color: AppTheme.accent.opacity(0.16), radius: 28, y: 14)

                // Round 14 (B1): genre chips navigate to the Series
                // tab's genre-filtered grid.
                GenreChipRow(genres: DetailFormatting.genreList(currentSeries.genre)) { genre in
                    pendingRoute = .genre(genre)
                }

                DetailActionBar(
                    primaryTitle: primaryActionTitle,
                    // Build 82 (item 3): in selected-season mode the
                    // resume subtitle/progress/icon do not apply —
                    // the button plays that season's first episode.
                    primarySubtitle: (playTargetsSelectedSeason || resumeIsFinished) ? nil : resumeSubtitle,
                    primaryIcon: hasResume && !playTargetsSelectedSeason ? "play.circle.fill" : "play.fill",
                    progress: (playTargetsSelectedSeason || resumeIsFinished) ? nil : resumeProgress,
                    onPrimary: {
                        if playTargetsSelectedSeason {
                            playSelectedSeasonFirstEpisode()
                        } else if hasResume && resumeIsFinished {
                            playNextUnwatched()
                        } else if hasResume {
                            resumeLatestEpisode()
                        } else {
                            playFirstEpisode()
                        }
                    },
                    // Build 93 (C3): Restart-from-beginning for
                    // the in-progress episode — the movie page's
                    // restart, which series never had (an
                    // in-progress episode could only resume or
                    // jump to the NEXT episode). Offered exactly
                    // when the primary button resumes: a live
                    // resume in the on-screen season.
                    restartTitle: (hasResume && !resumeIsFinished && !playTargetsSelectedSeason && resumeEpisode != nil)
                        ? L("detail.restart") : nil,
                    onRestart: (hasResume && !resumeIsFinished && !playTargetsSelectedSeason && resumeEpisode != nil)
                        ? { restartResumeEpisode() } : nil,
                    trailerURL: trailerURL
                )

                // Round 14 (B3): "Play next unwatched" — shown while
                // the primary button resumes the current episode;
                // once that episode is finished the primary button
                // itself becomes this action (B8), so the row hides.
                if hasResume, !resumeIsFinished, let next = nextUnwatchedEpisode {
                    Button {
                        selectedEpisode = (next, nil)
                        presentEpisodeOverlay(ep: next, history: nil)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "forward.end.fill")
                                .font(.footnote.weight(.semibold))
                            Text(L("detail.play_next_unwatched"))
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                        }
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                                .fill(AppTheme.elevated)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                                .strokeBorder(AppTheme.cardBorderColor, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(PressOpacityButtonStyle())
                    .padding(.horizontal, 16)
                    .padding(.top, -10)
                }

                // Build 78 (Style 1): favorite / download /
                // watchlist as the picked mockup's round glass
                // trio — the same three actions the square row, the
                // download button and the full-width Watch Later
                // row performed (Watch Later stays the SAME
                // WatchlistStore as movies, separate from
                // Favorites, with its own surface on the Series
                // tab). The download targets the resumed episode,
                // else episode 1 — and the slot stays empty until
                // one resolves, never a dead button.
                DetailGlassActionsRow(
                    isFavorite: isFavorite,
                    onToggleFavorite: { Task { await toggleFavorite() } },
                    isWatchlisted: watchlistStore.containsSeries(playlistId: playlist.id, seriesId: currentSeries.seriesId),
                    onToggleWatchlist: {
                        Haptics.success()
                        watchlistStore.toggleSeries(
                            playlistId: playlist.id, seriesId: currentSeries.seriesId,
                            title: currentSeries.name, imageURL: currentSeries.cover
                        )
                    }
                ) {
                    if let ep = downloadTargetEpisode,
                       let remoteURL = PlaybackURLBuilder(playlist: playlist).seriesURL(
                           streamId: ep.episodeId ?? ep.id,
                           containerExtension: ep.containerExtension
                       ) {
                        DownloadButton(
                            id: DownloadManager.idFor(episode: playlist.id, episodeId: ep.episodeId ?? ep.id),
                            playlistId: playlist.id,
                            streamId: ep.episodeId ?? ep.id,
                            type: "episode",
                            title: ep.title ?? currentSeries.name,
                            secondaryTitle: currentSeries.name,
                            imageURL: ep.cover ?? currentSeries.cover,
                            remoteURL: remoteURL,
                            containerExtension: ep.containerExtension,
                            seriesId: String(currentSeries.seriesId),
                            seasonNumber: ep.seasonId.split(separator: "_").last.flatMap { Int($0) },
                            episodeNumber: ep.episodeNum,
                            glassCircle: true
                        )
                    } else {
                        EmptyView()
                    }
                }
                .padding(.top, -10)

                // Build 61 (B8, J1): add to a custom favorite group.
                FavoriteGroupMenuItems(
                    playlist: playlist,
                    item: FavoriteGroupStore.Item(
                        type: "series",
                        itemId: String(currentSeries.seriesId),
                        title: currentSeries.name,
                        imageURL: currentSeries.cover
                    )
                )
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.top, -6)

                // Build 92 (X2 #4): the library stats line —
                // always visible, directly above the progress
                // block it complements.
                seriesStatsLine

                // Build 93 (C3): mark the whole series watched /
                // unwatched — the per-episode manual verdicts
                // applied in bulk (same store, same semantics).
                if seriesLibraryStats != nil {
                    markSeriesRow
                }

                // Build 61 (B8, C5): watched-episode progress for
                // this series (auto ≥90% + manual toggles), shown
                // only when the series has episodes and at least one
                // is watched — otherwise nothing is claimed.
                if let progress = seriesWatchedProgress, progress.watched > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("series.progress.title"))
                                .font(.footnote.weight(.semibold))
                            Spacer()
                            Text(L("series.progress.format", progress.watched, progress.total))
                                .font(AppTheme.fontMetadata)
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(progress.watched) / Double(max(progress.total, 1)))
                            .tint(AppTheme.accent)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, -4)
                }

                // Build 78 (Style 1): the round-10 Episodes/About
                // segmented picker is GONE — the picked family is
                // one scroll, like the movie page: seasons +
                // episode cards first, then the About blocks
                // (Story, Director, Cast) below them. Nothing the
                // About tab held is lost; it renders under the
                // episodes whenever the record carries any of its
                // fields.
                // Build 81 (item 8): detail sections fade/rise in
                // once as the page assembles.
                seasonsSection(scrollProxy: proxy)
                    .sectionAppear()

                if hasAboutContent {
                    aboutSection
                        .sectionAppear()
                }

                // Build 61 (B8, J2): More Like This — series from
                // the loaded catalog sharing genres/people/year
                // with this one (build 92, X2 #5: the movie side's
                // scoring), excluding this one; hidden below 3
                // matches.
                if moreLikeThisSeries.count >= 3 {
                    moreLikeThisSection
                        // Build 81 (item 8): section entrance.
                        .sectionAppear()
                }

                // Build 92 (feature): More from this director —
                // every OTHER series in the catalog with the same
                // director, from stored metadata (see
                // computeMoreLikeThis). A factual lookup shelf,
                // not a recommendation.
                if directorName != nil, !directorSeriesItems.isEmpty {
                    directorSeriesSection
                        .sectionAppear()
                }
            }
            // Build 88 (F3): 48 → 96 — this page does not hide
            // the floating tab bar, so the last episode / More
            // Like This rows need full clearance under it.
            // Build 93 (C3): the tab bar hides on this page now
            // (see body) — 88, the movie detail page's clearance.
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
    }

    /// Build 78: the About blocks render below the episode list
    /// when the record carries any of their fields (each block
    /// still omits itself when its own field is empty).
    private var hasAboutContent: Bool {
        func nonEmpty(_ s: String?) -> Bool {
            !(s?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        // Build 95 (dedup): the stored release date is NOT About
        // content — the hero's meta row already shows it (the
        // full date when the record carries one, else the year),
        // so it must not render a second time down here.
        return nonEmpty(currentSeries.plot) || nonEmpty(currentSeries.director) || nonEmpty(currentSeries.cast)
    }

    /// The About content: Story / Director / Cast from the series
    /// record's own fields — each block omitted when its field is
    /// empty, exactly as before the tabs existed.
    @ViewBuilder
    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let plot = currentSeries.plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
                DetailPlotBlock(plot: plot)
            }

            if let director = currentSeries.director?.trimmingCharacters(in: .whitespacesAndNewlines), !director.isEmpty {
                // C7: people names are tappable, as on movie detail.
                // Build 92 (feature): the browse is now the
                // filmography SHEET (every OTHER title with that
                // person), not a push.
                DetailInfoTextBlock(label: L("movie.director"), value: director) { person in
                    filmographyPerson = PersonFilmographyTarget(name: person)
                }
            }

            if let cast = currentSeries.cast?.trimmingCharacters(in: .whitespacesAndNewlines), !cast.isEmpty {
                // Build 78: cast renders as the family's shared
                // monogram row (as on the movie page), not name
                // chips — names stay tappable (C7 person route,
                // build 92: the filmography sheet).
                DetailCastRow(names: DetailFormatting.peopleList(cast)) { person in
                    filmographyPerson = PersonFilmographyTarget(name: person)
                }
            }

            // Build 95 (dedup): NO release-date block here — the
            // hero chip already shows the record's full release
            // date (DetailHeroMetaRow renders `releaseDate` when
            // it is longer than a bare year, the year otherwise).
            // The build-93 block below the cast repeated that
            // exact string a second time on the same page; the
            // date now appears exactly once, in the hero.
        }
    }

    // MARK: - Build 61 (B8): watched progress, More Like This
    // (The C2 Watch Later toggle moved into the build-78 glass
    // action row — same WatchlistStore call, round form.)

    private var moreLikeThisSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader(title: L("detail.more_like_this"))
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(moreLikeThisSeries) { item in
                        Button {
                            pendingSeriesDetail = item
                        } label: {
                            // Build 92 (a04 F3): the shared poster
                            // card — the legacy SeriesCard path is
                            // gone from this shelf too.
                            seriesPosterCard(
                                item,
                                posterWidth: posterMetrics.searchCardWidth,
                                posterHeight: posterMetrics.searchCardHeight,
                                imageLoadProfile: .shelf,
                                // Build 96 (Series #5/#7): the ONE
                                // FirstSeenStore badge + counts.
                                isNew: FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: item.seriesId),
                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[item.seriesId]
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
            .onAppear { prefetchMoreLikeThis() }
            .onDisappear { stopPrefetchMoreLikeThis() }
        }
    }

    /// Build 90: warm the More Like This cards' exact render
    /// request (the shared card's chain — cover, then the stored
    /// backdrop — at search-card size, .fill, .shelf); the
    /// section rendered cold before. Retracted on disappear.
    private func prefetchMoreLikeThis() {
        let urls = moreLikeThisSeries.compactMap {
            ArtworkURL.posterURL(from: $0.cover, displayWidth: posterMetrics.searchCardWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.searchCardWidth)
        }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.searchCardWidth,
            height: posterMetrics.searchCardHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func stopPrefetchMoreLikeThis() {
        let urls = moreLikeThisSeries.compactMap {
            ArtworkURL.posterURL(from: $0.cover, displayWidth: posterMetrics.searchCardWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.searchCardWidth)
        }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.searchCardWidth,
            height: posterMetrics.searchCardHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    /// Build 92 (feature): "More from this director" — the OTHER
    /// series in the user's own catalog listing the same director
    /// in their stored metadata (computed in computeMoreLikeThis;
    /// the first listed director that has any). Factual lookup
    /// only — no scoring, no recommendation.
    private var directorSeriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            DetailSectionHeader(title: L("detail.more_from_director_format", directorName ?? ""))
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(directorSeriesItems) { item in
                        Button {
                            pendingSeriesDetail = item
                        } label: {
                            seriesPosterCard(
                                item,
                                posterWidth: posterMetrics.searchCardWidth,
                                posterHeight: posterMetrics.searchCardHeight,
                                imageLoadProfile: .shelf,
                                // Build 96 (Series #5/#7): the ONE
                                // FirstSeenStore badge + counts.
                                isNew: FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: item.seriesId),
                                seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[item.seriesId]
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollClipDisabled()
            .shelfEdgeFade()
            .onAppear { prefetchDirectorSeries() }
            .onDisappear { stopPrefetchDirectorSeries() }
        }
    }

    /// Build 92: warm the director shelf's exact render request
    /// (the shared card's chain at search-card size, .shelf), as
    /// the More Like This shelf does. Retracted on disappear.
    private func prefetchDirectorSeries() {
        let urls = directorSeriesItems.compactMap {
            ArtworkURL.posterURL(from: $0.cover, displayWidth: posterMetrics.searchCardWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.searchCardWidth)
        }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.searchCardWidth,
            height: posterMetrics.searchCardHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func stopPrefetchDirectorSeries() {
        let urls = directorSeriesItems.compactMap {
            ArtworkURL.posterURL(from: $0.cover, displayWidth: posterMetrics.searchCardWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.searchCardWidth)
        }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.searchCardWidth,
            height: posterMetrics.searchCardHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    /// J2: related series from the loaded catalog, excluding this
    /// one. Build 92 (X2 #5): the scoring now matches the movie
    /// side's `computeRelated` weights exactly — shared genres
    /// (3 pts each) + shared cast/director (2 pts each) + release
    /// -year proximity (up to 2 pts, decaying over a decade) —
    /// with the same ≥3 gate, so one genre, or people + year,
    /// qualifies and a lone shared person does not. Factual
    /// grouping on shared recorded attributes only: no behaviour
    /// signals, nothing inferred about the user.
    /// Build 92 (feature): the same pass also computes the
    /// director shelf — every OTHER series listing the same
    /// director (the first listed director that has any), best
    /// rated first. Independent of the scoring rule: a series with
    /// no genre still gets its director shelf.
    private func computeMoreLikeThis() async {
        let snapshot = contentStore.seriesItems.map(\.series)
        let source = currentSeries
        let result = await Task.detached(priority: .utility) {
            () -> (more: [DBSeries], directorItems: [DBSeries], directorName: String?) in
            // The director shelf: exact person match over the
            // stored director fields (factual lookup, no scoring).
            var directorItems: [DBSeries] = []
            var directorName: String? = nil
            for director in DetailFormatting.peopleList(source.director) {
                let key = director.lowercased()
                let matches = snapshot.filter { candidate in
                    candidate.seriesId != source.seriesId
                        && DetailFormatting.peopleList(candidate.director)
                            .contains { $0.lowercased() == key }
                }
                if !matches.isEmpty {
                    directorName = director
                    directorItems = matches.sorted { a, b in
                        let r1 = ContentRating.normalizedRating10(rating: a.rating, rating5Based: a.rating5Based) ?? -1
                        let r2 = ContentRating.normalizedRating10(rating: b.rating, rating5Based: b.rating5Based) ?? -1
                        if r1 != r2 { return r1 > r2 }
                        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                    }
                    break
                }
            }

            let myGenres = Set(DetailFormatting.genreList(source.genre).map { $0.lowercased() })
            let myPeople = Set(
                (DetailFormatting.peopleList(source.cast) + DetailFormatting.peopleList(source.director))
                    .map { $0.lowercased() }
            )
            let myYear = DetailFormatting.releaseYear(from: source.releaseDate)
            // Year proximity alone peaks at 2 pts — below the ≥3
            // gate — so with neither genres nor people recorded
            // there is nothing to group by.
            guard !myGenres.isEmpty || !myPeople.isEmpty else {
                return ([], Array(directorItems.prefix(15)), directorName)
            }
            var scored: [(series: DBSeries, score: Double, rating: Double)] = []
            for candidate in snapshot where candidate.seriesId != source.seriesId {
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
                guard score >= 3 else { continue }
                scored.append((
                    candidate, score,
                    ContentRating.normalizedRating10(rating: candidate.rating, rating5Based: candidate.rating5Based) ?? -1
                ))
            }
            scored.sort { a, b in
                if a.score != b.score { return a.score > b.score }
                if a.rating != b.rating { return a.rating > b.rating }
                return a.series.name.localizedCaseInsensitiveCompare(b.series.name) == .orderedAscending
            }
            return (Array(scored.prefix(15).map(\.series)), Array(directorItems.prefix(15)), directorName)
        }.value
        guard !Task.isCancelled else { return }
        moreLikeThisSeries = result.more
        directorSeriesItems = result.directorItems
        directorName = result.directorName
    }

    /// C5 (+R5): watched/total over the series' CURRENT episode set
    /// (the post-refresh DB rows — episodes added by a refresh count
    /// in the denominator as soon as they land). Watched = history
    /// ≥90% or a manual EpisodeWatchStore verdict.
    private func loadSeriesWatchedProgress() async {
        let pid = playlist.id
        let sid = currentSeries.seriesId
        let data = try? await AppDatabase.shared.read { db -> (episodes: [DBEpisode], history: [DBWatchHistory], seasonCount: Int) in
            let seasonRows = try DBSeason
                .filter(Column("seriesId") == sid && Column("playlistId") == pid)
                .fetchAll(db)
            let seasonIds = seasonRows.map(\.id)
            let episodes = seasonIds.isEmpty ? [] : try DBEpisode
                .filter(seasonIds.contains(Column("seasonId")))
                .fetchAll(db)
            let history = try DBWatchHistory
                .filter(Column("playlistId") == pid && Column("type") == "series" && Column("seriesId") == String(sid))
                .fetchAll(db)
            return (episodes, history, seasonRows.count)
        }
        guard let data else { return }
        let historyByKey = Dictionary(data.history.map { ($0.streamId, $0) }, uniquingKeysWith: { first, _ in first })
        var watched = 0
        // Build 93 (C3): the same pass buckets per season — the
        // season header's mark-season toggle reads its label
        // from these counts.
        var perSeason: [String: (watched: Int, total: Int)] = [:]
        for episode in data.episodes {
            let key = episode.episodeId ?? episode.id
            let manual = EpisodeWatchStore.shared.manualVerdict(playlistId: pid, episodeKey: key)
            let row = historyByKey[key]
            let isWatched = EpisodeWatched.isWatched(manual: manual, lastTimeMs: row?.lastTimeMs ?? 0, durationMs: row?.durationMs ?? 0)
            if isWatched {
                watched += 1
            }
            var counts = perSeason[episode.seasonId] ?? (watched: 0, total: 0)
            counts.total += 1
            if isWatched { counts.watched += 1 }
            perSeason[episode.seasonId] = counts
        }
        guard !Task.isCancelled else { return }
        seasonWatchedCounts = perSeason
        seriesWatchedProgress = data.episodes.isEmpty ? nil : (watched, data.episodes.count)
        // Build 92 (X2 #4): the stats line's counts ride this
        // same pass. The total runtime is ALL-OR-NOTHING: one
        // episode whose duration string doesn't parse (panels
        // send "42m", "00:42:00", "42 min", bare minutes…)
        // drops the runtime entirely — a partial sum dressed as
        // a total would be a false claim about the series.
        if data.episodes.isEmpty {
            seriesLibraryStats = nil
        } else {
            var totalSeconds: Int? = 0
            for episode in data.episodes {
                guard let seconds = Self.episodeDurationSeconds(episode.duration) else {
                    totalSeconds = nil
                    break
                }
                totalSeconds = (totalSeconds ?? 0) + seconds
            }
            seriesLibraryStats = (
                seasons: data.seasonCount,
                episodes: data.episodes.count,
                totalRuntime: DetailFormatting.runtimeFromSeconds(totalSeconds)
            )
        }
    }

    /// Build 92 (X2 #4): a stored episode duration string as
    /// seconds, strictly. Accepts the shapes panels actually
    /// send — colon forms ("42:00", "1:42:00"), unit forms
    /// ("42m", "42 min", "1h 5m", "2520s") and bare minutes
    /// ("42", the Xtream episode convention). Anything else
    /// (empty, zero, free text) is nil, which suppresses the
    /// series total rather than guessing at it.
    // Build 95 (TYPO): internal (was private) so EpisodeDetailRow
    // formats its duration through this ONE parser instead of
    // rendering the panel's raw string.
    static func episodeDurationSeconds(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.contains(":") {
            let parts = raw.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 || parts.count == 3,
                  parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return nil }
            let nums = parts.compactMap { Int($0) }
            guard nums.count == parts.count else { return nil }
            let total = nums.count == 3
                ? nums[0] * 3600 + nums[1] * 60 + nums[2]
                : nums[0] * 60 + nums[1]
            return total > 0 ? total : nil
        }
        let compact = raw.lowercased().replacingOccurrences(of: " ", with: "")
        func unitValue(_ text: String, suffixes: [String]) -> Int? {
            for suffix in suffixes where text.hasSuffix(suffix) {
                let digits = text.dropLast(suffix.count)
                guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
                return Int(digits)
            }
            return nil
        }
        if compact.contains("h") {
            // "1h5m" / "1h" (spaces already stripped; split omits
            // the empty tail of the trailing-"h" form).
            let halves = compact.split(separator: "h")
            guard halves.count == 1 || halves.count == 2,
                  !halves[0].isEmpty, halves[0].allSatisfy(\.isNumber),
                  let hours = Int(halves[0]) else { return nil }
            var minutes = 0
            if halves.count == 2 {
                guard let m = unitValue(String(halves[1]), suffixes: ["mins", "min", "m"]) else { return nil }
                minutes = m
            }
            let total = hours * 3600 + minutes * 60
            return total > 0 ? total : nil
        }
        if let minutes = unitValue(compact, suffixes: ["mins", "min", "m"]) {
            return minutes > 0 ? minutes * 60 : nil
        }
        if let seconds = unitValue(compact, suffixes: ["s"]) {
            return seconds > 0 ? seconds : nil
        }
        guard compact.allSatisfy(\.isNumber), let minutes = Int(compact) else { return nil }
        return minutes > 0 ? minutes * 60 : nil
    }

    @ViewBuilder
    private func seasonsSection(scrollProxy: ScrollViewProxy) -> some View {
        if seasons.isEmpty {
            Text(currentSeries.seasonsLoaded ? L("series.no_seasons_info") : L("series.loading_seasons"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding()
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    DetailSectionHeader(title: L("series.seasons"))
                    // Round 15 (C8): new-episode badge from the
                    // episode-ID diff at detail open.
                    if newEpisodeCount > 0 {
                        Text(L("series.new_episodes_format", newEpisodeCount))
                            .font(AppTheme.fontBadge)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.accent))
                    }
                    Spacer()
                    if let sid = selectedSeasonId,
                       let s = seasons.first(where: { $0.id == sid }) {
                        // Build 93 (C3): the season's total file
                        // size — present only when every episode's
                        // HEAD probe answered (all-or-nothing, see
                        // loadSelectedSeasonSize).
                        if let selectedSeasonSizeText {
                            Text(selectedSeasonSizeText)
                                .font(AppTheme.fontMetadata.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        // Build 93 (C3): mark the whole season
                        // watched / unwatched — the per-episode
                        // verdicts applied in bulk; the label
                        // flips on the season's effective counts.
                        Menu {
                            let counts = seasonWatchedCounts[s.id]
                            let allWatched = (counts?.total ?? 0) > 0 && counts?.watched == counts?.total
                            Button {
                                setSeasonWatched(s, watched: !allWatched)
                            } label: {
                                Label(
                                    allWatched ? L("series.mark_season_unwatched") : L("series.mark_season_watched"),
                                    systemImage: allWatched ? "eye.slash" : "checkmark.circle"
                                )
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                        }
                        .accessibilityLabel(L("common.more_actions"))
                        // Build 95 (dedup): the episode count lives
                        // ONLY in the library stats line under the
                        // hero (seriesStatsLine) — the Episodes
                        // header no longer repeats it (build 78 had
                        // moved it there; build 92's stats line
                        // then showed it a second time).
                        // Round 14 (B8): download the whole season
                        // through the existing download queue.
                        Button {
                            downloadSeason(s)
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                        }
                        .buttonStyle(PressOpacityButtonStyle())
                        .accessibilityLabel(L("series.download_season"))
                    }
                }
                .padding(.horizontal, 16)

                DetailSeasonTabBar(seasons: seasons, selectedId: $selectedSeasonId)
                    // Build 95 (FX-APP W6): the season chips' fill /
                    // foreground swap springs on the shared chipSwap
                    // token (the PillChipButton pattern). Build 82's
                    // law stands: the selection ASSIGNMENT and the
                    // centering scroll stay instant — this animates
                    // only the chips' own colors, never their layout
                    // or the scroll, so the double-animation glitch
                    // build 82 removed cannot return.
                    .animation(Motion.animate(Motion.chipSwap), value: selectedSeasonId)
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

                // Build 92 (X2 #6): the selected season's own
                // meta — its air year and the panel's season vote
                // average, both persisted on every info fetch but
                // never displayed until now. (NOT the season
                // `overview` deleted in build 47 — different
                // fields.) Each part renders only when the record
                // carries it.
                selectedSeasonMetaLine

                if let sid = selectedSeasonId {
                    // Round 11 (owner, build 47): the season `overview`
                    // line that used to render here is DELETED. On real
                    // panels that field carries the season's cover URL,
                    // so the page showed a raw `http://…_small.jpg`
                    // string as text under the season pill. The owner
                    // ordered it gone entirely — not rendered as text
                    // and not turned into an image in its place.
                    EpisodesPanel(
                        seasonId: sid,
                        playlist: playlist,
                        seriesId: String(currentSeries.seriesId),
                        seriesName: currentSeries.name,
                        seriesCover: currentSeries.cover,
                        seasonCount: seasons.count,
                        seriesEpisodeTotal: seriesLibraryStats?.episodes,
                        // Build 93 (C3): open scrolled to the
                        // in-progress episode (see EpisodesPanel).
                        scrollProxy: scrollProxy,
                        scrollTargetEpisodeId: episodeScrollTargetId
                    ) { ep, history in
                        selectedEpisode = (ep, history)
                        presentEpisodeOverlay(ep: ep, history: history)
                    }
                    // Build 95 (FX-APP W6): a season swap fades the
                    // panel's content through the shared contentIn
                    // token instead of hard-cutting — the panel as
                    // a whole only; episode rows themselves carry
                    // no per-row animation (long list, the system
                    // owns those transitions).
                    .animation(Motion.animate(Motion.contentIn), value: sid)
                }
            }
            .padding(.top, 8)
        }
    }

    private func resumeLatestEpisode() {
        guard let history = watchHistory else {
            showPlayFailure = true
            return
        }
        Task {
            if let ep = try? await AppDatabase.shared.read({ db in
                try DBEpisode.filter(Column("episodeId") == history.streamId || Column("id") == history.streamId).fetchOne(db)
            }) {
                await MainActor.run {
                    selectedEpisode = (ep, history)
                    presentEpisodeOverlay(ep: ep, history: history)
                }
            } else {
                // B1: the resume target no longer resolves — say so
                // visibly instead of swallowing the tap.
                await MainActor.run { showPlayFailure = true }
            }
        }
    }

    /// Build 82 (item 3): the Play button's season target —
    /// reloads with the chip selection, and again once the
    /// series info lands (seasonsLoaded), which is when the
    /// season's episode rows reach the database.
    private var seasonPlayTargetKey: String {
        "\(selectedSeasonId ?? "none")|\(currentSeries.seasonsLoaded)"
    }

    private func loadSelectedSeasonFirstEpisode() async {
        guard let sid = selectedSeasonId else {
            selectedSeasonFirstEpisode = nil
            return
        }
        let ep = try? await AppDatabase.shared.read { db in
            let episodes = try DBEpisode
                .filter(Column("seasonId") == sid)
                .fetchAll(db)
            return SeriesPlaybackOrdering.orderedEpisodes(episodes).first
        }
        selectedSeasonFirstEpisode = ep ?? nil
    }

    /// Build 82 (item 3): Play in selected-season mode — plays
    /// the SELECTED season's first episode, and only that. If
    /// the season's episodes have not resolved yet it resolves
    /// at tap time; a season with no episodes fails VISIBLY
    /// (the B1 no-silent-failure surface) — it never falls
    /// back to another season's episode.
    private func playSelectedSeasonFirstEpisode() {
        if let ep = selectedSeasonFirstEpisode {
            selectedEpisode = (ep, nil)
            presentEpisodeOverlay(ep: ep, history: nil)
            return
        }
        guard let sid = selectedSeasonId else {
            showPlayFailure = true
            return
        }
        Task {
            let ep = try? await AppDatabase.shared.read { db in
                let episodes = try DBEpisode
                    .filter(Column("seasonId") == sid)
                    .fetchAll(db)
                return SeriesPlaybackOrdering.orderedEpisodes(episodes).first
            }
            await MainActor.run {
                if let ep {
                    selectedSeasonFirstEpisode = ep
                    selectedEpisode = (ep, nil)
                    presentEpisodeOverlay(ep: ep, history: nil)
                } else {
                    showPlayFailure = true
                }
            }
        }
    }

    private func playFirstEpisode() {
        Task {
            // B8: chain ordering — season 0 skipped when a regular
            // season exists.
            let first = try? await AppDatabase.shared.read { db in
                try SeriesPlaybackOrdering.firstEpisode(
                    seriesId: currentSeries.seriesId,
                    playlistId: playlist.id,
                    db: db
                )
            }
            await MainActor.run {
                if let first {
                    selectedEpisode = (first, nil)
                    presentEpisodeOverlay(ep: first, history: nil)
                } else {
                    // B1: visible failure, never a silent no-op.
                    showPlayFailure = true
                }
            }
        }
    }

    // Season covers are not rendered anywhere; prefetching them was only wasting network
    // traffic and battery (see the review finding). If the covers are shown in the future,
    // a prefetch exactly matching the render parameters must be re-added.

    /// Returns the season of the most recently watched episode; if there is no watched episode, it returns the first season.
    /// Round 15 (C8): "first" means the first REGULAR season — season
    /// 0's tab sits last and is never the landing tab when a regular
    /// season exists.
    private func resolveInitialSeasonId(from seasons: [DBSeason]) async -> String? {
        guard let history = watchHistory else {
            return SeriesPlaybackOrdering.orderedSeasons(seasons).first?.id
        }
        let streamId = history.streamId
        if let episode = try? await AppDatabase.shared.read({ db in
            try DBEpisode
                .filter(Column("episodeId") == streamId || Column("id") == streamId)
                .fetchOne(db)
        }), seasons.contains(where: { $0.id == episode.seasonId }) {
            return episode.seasonId
        }
        // Build 92 (a04 F7): the fallback goes through the chain
        // order too — the raw query order put season 0
        // ("Specials") FIRST, so a history record whose episode
        // no longer resolves landed the page on Specials.
        return SeriesPlaybackOrdering.orderedSeasons(seasons).first?.id
    }

    /// Build 64 (A3-ii): STATE-ONLY neighbor refresh for the
    /// already-presented player. Build 63 re-presented the same
    /// episode whenever the neighbors changed (always on first
    /// tap) — a second presentation and a second engine load for
    /// one tap. Neighbors are now resolved BEFORE presentation
    /// (see `presentEpisodeOverlay`); this refresh only keeps the
    /// state the prev/next closures read (`selectAdjacentEpisode`)
    /// current, and never presents.
    private func loadEpisodeNeighbors(for ep: DBEpisode) async {
        let ctx = await fetchEpisodeNavigationContext(for: ep)
        await MainActor.run {
            episodeNavPrevious = ctx?.previous
            episodeNavNext = ctx?.next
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
        do {
            // Build 92 (a04 F2): the fetch/save/ghost-cleanup
            // pipeline is the ONE shared SeriesInfoLoader — this
            // page used to carry one of three near-verbatim
            // copies. This page's own extras stay here: the
            // metadata enrichment (the closure below, unchanged),
            // the counts refresh and the first-seen recording.
            let info = try await SeriesInfoLoader.fetchAndSave(
                playlist: playlist, seriesId: series.seriesId
            ) { info in
                // Update series metadata in DB.
                var updatedSeries = series
                updatedSeries.seasonsLoaded = true
                if let i = info.info {
                    // Build 95 (errors, cross-team C2 — adopted from
                    // the Details worker's movie-side fix in
                    // VODInfoApplier): a field is overwritten ONLY
                    // when the response actually carries a non-empty
                    // value for it. Panels routinely return partial
                    // `get_series_info` payloads (a field absent, or
                    // present as an empty string), and the old
                    // unconditional assignment ERASED metadata the
                    // record already held — the catalog list's own
                    // rating, or fuller data persisted by an earlier
                    // fetch — so a series could lose its rating,
                    // cast, plot or backdrop by being opened.
                    func keep(_ newValue: String?, into field: inout String?) {
                        guard let value = newValue,
                              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        field = value
                    }
                    keep(i.cast, into: &updatedSeries.cast)
                    keep(i.director, into: &updatedSeries.director)
                    keep(i.genre, into: &updatedSeries.genre)
                    keep(i.plot, into: &updatedSeries.plot)
                    keep(i.releaseDate, into: &updatedSeries.releaseDate)
                    keep(i.rating, into: &updatedSeries.rating)
                    keep(i.lastModified, into: &updatedSeries.lastModified)
                    if let rating5Based = i.rating5Based {
                        updatedSeries.rating5Based = rating5Based
                    }
                    keep(i.backdropPath?.first, into: &updatedSeries.backdropPath)
                    keep(i.youtubeTrailer, into: &updatedSeries.youtubeTrailer)
                    keep(i.episodeRunTime, into: &updatedSeries.episodeRunTime)
                    // Build 96 (TMDB-ready): persist the series'
                    // TMDB id under the same overwrite-only-on-
                    // non-empty rule as every field above.
                    keep(i.tmdbId, into: &updatedSeries.tmdbId)
                }
                return updatedSeries
            }

            // B8: the store's season/episode counts now include this
            // series — refresh them for the tab shelves.
            await PlaylistContentStore.shared.refreshSeriesSeasonEpisodeCounts()
            // Build 61 (B8, R1/R5): record episode first-seen from
            // this fetched set — new episodes badge the series.
            let episodeKeys = (info.episodes ?? [:]).values.flatMap { eps in
                eps.compactMap { ep in ep.id.map { "episode:\(series.seriesId):\($0)" } }
            }
            if !episodeKeys.isEmpty {
                await FirstSeenStore.shared.record(playlistId: playlist.id, itemKeys: episodeKeys)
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
            // Build 61 (B8, R6): snapshot for the unavailable state.
            if isFavorite {
                FavoriteSnapshotStore.shared.remove(playlistId: playlist.id, type: "series", streamId: series.seriesId)
            } else {
                FavoriteSnapshotStore.shared.record(playlistId: playlist.id, type: "series", streamId: series.seriesId, title: series.name, imageURL: series.cover)
            }
        } catch {
            Log.error("Series", "Failed to toggle favorite: \(error.localizedDescription)")
        }
    }

}

/// @Query + `.id(seasonId)` was resetting the ScrollView scroll position; when the season changes, the subscription is renewed in the same panel.
private final class SeasonEpisodesObserver: ObservableObject {
    @Published private(set) var episodes: [DBEpisode] = []
    /// It does not become true until the first publication arrives — so the "no episodes in this season" text doesn't
    /// flicker during loading, the panel first shows the loading state.
    @Published private(set) var hasLoaded = false
    /// Build 92 (a04 F5): a season switch is reloading while the
    /// PREVIOUS season's list stays on screen (the panel shows a
    /// small indicator next to the Episodes header).
    @Published private(set) var isReloading = false
    private var cancellable: AnyCancellable?

    func load(seasonId: String, db: AppDatabase) {
        cancellable?.cancel()
        // Build 92 (a04 F5): a season SWITCH no longer clears the
        // list or resets hasLoaded — the whole panel used to
        // collapse to a lone spinner on every chip tap. The
        // previous season stays visible (isReloading set) until
        // the new season's first publication replaces it; only
        // the very first load starts from the spinner state.
        isReloading = !episodes.isEmpty
        cancellable = EpisodesRequest(seasonId: seasonId)
            .publisher(in: db)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                // Build 92 (a04 F6): publish in the PLAYBACK
                // chain's order (episode number, then the chain's
                // title/id tiebreakers) so the visible list and
                // the prev/next chain can never disagree — the
                // raw request order floated NULL episode numbers
                // first.
                self?.episodes = SeriesPlaybackOrdering.orderedEpisodes(list)
                self?.hasLoaded = true
                self?.isReloading = false
            }
    }

    deinit {
        cancellable?.cancel()
    }
}

/// Build 78 (Style 1): the wide-card episode thumbnail size —
/// ONE 16:9 size for the card render and the panel's prefetch, so
/// the Nuke request matches the surface exactly (the old portrait
/// 100×150 poster-metrics size belonged to the pre-card row).
private enum EpisodeCardMetrics {
    static let thumbWidth: CGFloat = 128
    static let thumbHeight: CGFloat = 72
}

/// Build 93 (C3): remote file sizes via HEAD — the approach the
/// movie pages use (fetchDownloadSize), shared and cached so an
/// episode row, its season total and a re-render never probe the
/// same file twice, and concurrent probes of one URL share a
/// single request. Fail-closed: a server that won't answer (or
/// answers without a Content-Length) yields nil — no size is
/// ever displayed for it, and nils are NOT cached, so a later
/// surface may retry.
/// Build 96 (headers, F5): probes now carry the owning
/// playlist's headers + UA; the cache key stays URL-only, since
/// a file's size does not depend on headers.
actor RemoteFileSizeCache {
    static let shared = RemoteFileSizeCache()

    private var cache: [String: Int64] = [:]
    private var inFlight: [String: Task<Int64?, Never>] = [:]

    func size(for url: URL, playlist: Playlist) async -> Int64? {
        let key = url.absoluteString
        if let cached = cache[key] { return cached }
        if let task = inFlight[key] { return await task.value }
        let task = Task<Int64?, Never> { await Self.headSize(url, playlist: playlist) }
        inFlight[key] = task
        let value = await task.value
        inFlight[key] = nil
        if let value { cache[key] = value }
        return value
    }

    /// The display string for a URL's size, when it is known.
    func text(for url: URL, playlist: Playlist) async -> String? {
        guard let bytes = await size(for: url, playlist: playlist) else { return nil }
        return Self.text(for: bytes)
    }

    static func text(for bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    private static func headSize(_ url: URL, playlist: Playlist) async -> Int64? {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        // Build 96 (headers, F5): the playlist's headers + UA,
        // as on the movie pages — a gated panel refuses the bare
        // HEAD and the episode size silently never shows.
        playlist.applyCustomHeaders(to: &request)
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.expectedContentLength > 0 else { return nil }
        return http.expectedContentLength
    }
}

struct EpisodesPanel: View {
    let seasonId: String
    let playlist: Playlist
    let seriesId: String
    let seriesName: String
    let seriesCover: String?
    /// Build 95 (fix round 1): the detail page's season count
    /// and series-wide episode total, passed down so the
    /// restored per-season count in the header can apply the
    /// OPPONENTS condition without reaching into the parent
    /// view's state.
    var seasonCount: Int = 1
    var seriesEpisodeTotal: Int? = nil
    /// Build 93 (C3): scroll-to-episode support — the detail
    /// page's ScrollViewReader proxy + the in-progress episode's
    /// row id (nil = no target). Declared BEFORE the selection
    /// closure so the call site's trailing closure still binds.
    var scrollProxy: ScrollViewProxy? = nil
    var scrollTargetEpisodeId: String? = nil
    var onEpisodeSelected: (DBEpisode, DBWatchHistory?) -> Void

    @Environment(\.appDatabase) private var appDatabase
    @StateObject private var observer = SeasonEpisodesObserver()
    /// Build 93 (C3): the (season, target) pair already scrolled
    /// to — the scroll happens ONCE per pair, never on re-render.
    @State private var scrolledTargetKey: String?

    var body: some View {
        Group {
            if !observer.hasLoaded {
                BrandedLoader(size: 28)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else if observer.episodes.isEmpty {
                Text(L("series.no_episodes_in_season"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    // Build 78 (Style 1): the picked mockup's
                    // Episodes header — the title only.
                    // Build 95 (dedup): the episode count that used
                    // to ride this header is GONE — the library
                    // stats line under the hero ("N Seasons • M
                    // Episodes • runtime", seriesStatsLine) is the
                    // page's ONE episode-count display: it is
                    // visible in every loaded state (single- or
                    // multi-season, whichever season is selected),
                    // while this header's per-season count repeated
                    // the same total whenever the series had one
                    // season (or the selected season was the whole
                    // series). The episodes themselves still list
                    // below, unchanged.
                    HStack(alignment: .firstTextBaseline) {
                        DetailSectionHeader(title: L("detail.episodes"))
                        // Build 95 (lead restore, OPPONENTS' Fix 6
                        // condition): the per-season count returns
                        // ONLY when it carries information the stats
                        // line does not — a multi-season series whose
                        // selected season is not the whole series.
                        // Single-season series keep exactly ONE
                        // episode count on the page (the stats line).
                        if seasonCount > 1,
                           observer.episodes.count != seriesEpisodeTotal {
                            Text(L("detail.episode_count_plural", observer.episodes.count))
                                .font(AppTheme.fontMetadata.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                        }
                        Spacer()
                        // Build 92 (a04 F5): while a season switch
                        // reloads, the previous list stays visible
                        // under this small indicator.
                        if observer.isReloading {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 16)

                    // Build 78: episodes are wide CARDS now —
                    // spaced surfaces, no divider rows.
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(observer.episodes, id: \.id) { episode in
                            EpisodeDetailRow(
                                playlist: playlist,
                                episode: episode,
                                seriesId: seriesId,
                                seriesName: seriesName,
                                seriesCover: seriesCover
                            ) { ep, history in
                                onEpisodeSelected(ep, history)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: observer.episodes) { _, newValue in
                    prefetchStills(newValue)
                    scrollToTargetIfNeeded(newValue)
                }
                .onAppear {
                    prefetchStills(observer.episodes)
                    scrollToTargetIfNeeded(observer.episodes)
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

    /// Build 93 (C3): scroll ONCE to the in-progress episode
    /// when the list lands — a 24-episode season used to open at
    /// episode 1 every visit, leaving the user to scroll past
    /// every watched episode by hand. Only when the target is
    /// in this list and isn't already the first row; a short
    /// beat lets the lazy stack lay out around the target
    /// before the scroll lands.
    private func scrollToTargetIfNeeded(_ episodes: [DBEpisode]) {
        guard let scrollProxy, let target = scrollTargetEpisodeId else { return }
        let key = "\(seasonId)|\(target)"
        guard scrolledTargetKey != key else { return }
        guard let index = episodes.firstIndex(where: { $0.id == target }), index > 0 else { return }
        scrolledTargetKey = key
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            withAnimation(.easeInOut(duration: 0.3)) {
                scrollProxy.scrollTo(target, anchor: .center)
            }
        }
    }

    /// Build 90 (RC5): warm exactly what the episode cards
    /// render — each episode's own still at the card's 128×72
    /// request; an episode with NO usable still renders the
    /// SERIES cover in the same box (EpisodeDetailRow's chain),
    /// so the cover joins the batch once when any episode
    /// needs it. (Before: stills only — cover-fallback rows
    /// cold-loaded inside a "prefetched" panel.)
    private func prefetchStills(_ episodes: [DBEpisode]) {
        var urls: [URL] = []
        var needsSeriesCover = false
        for episode in episodes {
            if let url = ArtworkURL.url(from: episode.cover) {
                urls.append(url)
            } else {
                needsSeriesCover = true
            }
        }
        if needsSeriesCover, let coverURL = ArtworkURL.url(from: seriesCover) {
            urls.append(coverURL)
        }
        ListImagePrefetch.start(urls: urls, width: EpisodeCardMetrics.thumbWidth, height: EpisodeCardMetrics.thumbHeight, contentMode: .fill, loadProfile: .grid)
    }
}

private struct EpisodeDetailRow: View {
    let playlist: Playlist
    let episode: DBEpisode
    let seriesId: String
    let seriesName: String
    let seriesCover: String?
    var onStreamSelected: (DBEpisode, DBWatchHistory?) -> Void

    @Query<WatchHistoryRequest> private var watchHistory: DBWatchHistory?

    init(
        playlist: Playlist,
        episode: DBEpisode,
        seriesId: String,
        seriesName: String,
        seriesCover: String?,
        onStreamSelected: @escaping (DBEpisode, DBWatchHistory?) -> Void
    ) {
        self.playlist = playlist
        self.episode = episode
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

    // Build 61 (B8, C5): watched verdict + manual toggle.
    @ObservedObject private var episodeWatchStore = EpisodeWatchStore.shared

    private var episodeKey: String { episode.episodeId ?? episode.id }

    private var historyWatched: Bool {
        guard let history = watchHistory else { return false }
        return EpisodeWatched.historyWatched(lastTimeMs: history.lastTimeMs, durationMs: history.durationMs)
    }

    private var isWatched: Bool {
        EpisodeWatched.isWatched(
            manual: episodeWatchStore.manualVerdict(playlistId: playlist.id, episodeKey: episodeKey),
            lastTimeMs: watchHistory?.lastTimeMs ?? 0,
            durationMs: watchHistory?.durationMs ?? 0
        )
    }

    /// Build 78 (Style 1): the thumbnail is the episode's OWN
    /// still. Build 81 (item 5a, owner override): an episode with
    /// NO still of its own now falls back to the SERIES cover —
    /// the owner explicitly ordered pictures on the cards ("كل
    /// الصور ماكو") over build 78's no-fallback rule; the styled
    /// number + title card renders only when the series has no
    /// cover either. (The parse side also widened — see
    /// XtreamEpisode.stillURLString — so far fewer episodes reach
    /// this fallback than in build 80.)
    private var stillURL: URL? {
        ArtworkURL.url(from: episode.cover)
    }

    /// Build 81 (item 5a): the series-cover fallback image.
    private var seriesCoverURL: URL? {
        ArtworkURL.url(from: seriesCover)
    }

    /// Build 89 (item 7): the still's LOAD failure also falls
    /// back to the series cover. The build-81 chain only covered
    /// a MISSING still (`stillURL ?? seriesCoverURL` at selection
    /// time): a still URL that exists but fails on the wire left
    /// the card on CachedImage's icon placeholder even though the
    /// series cover was available. The hero's swap pattern
    /// (HeroPosterCard) applied here: the failure hook flips the
    /// flag, `thumbURL` re-resolves to the cover, and when the
    /// cover is absent too the card reaches its styled
    /// number + title fallback instead of the bare icon.
    @State private var stillLoadFailed = false

    /// Build 93 (C3): this episode's file size from a HEAD probe
    /// (the movie pages' approach, via the shared cache) — nil
    /// until known, and nil forever when the server won't say
    /// (fail-closed: no size, no display, no estimate).
    @State private var fileSizeText: String?

    /// Build 96 (Detail #7): the episode plot expands in place —
    /// it was hard-clipped at 3 lines with no way to read the
    /// rest anywhere (the card's tap plays the episode).
    @State private var plotExpanded = false

    private var thumbURL: URL? {
        if let stillURL, !stillLoadFailed { return stillURL }
        return seriesCoverURL
    }

    /// Build 96 (Detail #16): true when the box shows the
    /// SERIES cover standing in for a missing/failed episode
    /// still — the thumbnail marks that case so a fallback is
    /// never indistinguishable from a real still.
    private var isCoverFallback: Bool {
        thumbURL != nil && (stillURL == nil || stillLoadFailed)
    }

    /// "EP 3" — a code, not prose: identical in every language
    /// (the same treatment the old S01E03 code had).
    private var episodeBadgeText: String? {
        episode.episodeNum.map { "EP \($0)" }
    }

    /// Build 95 (TYPO) parsed the duration through the detail
    /// page's one parser but rendered it as a raw h:mm:ss clock
    /// ("00:29:02"). Build 96 (Detail #7): the parsed value now
    /// renders through the app's runtime formatter ("29m" /
    /// "1h 5m"), as Netflix/Apple TV present episode lengths.
    /// A string the parser cannot read still renders raw rather
    /// than being dropped or guessed at. (The remaining-time
    /// label below keeps the clock format — it IS a countdown.)
    private var durationText: String? {
        guard let d = episode.duration?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else { return nil }
        guard let seconds = SeriesDetailView.episodeDurationSeconds(d) else { return d }
        return DetailFormatting.runtimeFromSeconds(seconds) ?? d
    }

    /// Build 95 (TYPO): the ONE h:mm:ss clock format for this
    /// surface's durations (episode duration + remaining time) —
    /// always three fields, app locale, matching the spec's
    /// "00:29:02" example.
    static func formatHMS(_ totalSeconds: Int) -> String {
        let h = totalSeconds / 3600
        let m = (totalSeconds % 3600) / 60
        let sec = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", locale: AppTheme.appLocale, h, m, sec)
    }

    /// In-progress fraction for the card's progress bar — the
    /// same 2%…98% window the resume logic uses (a finished
    /// episode shows the Watched label instead, never a full bar).
    private var watchProgress: Double? {
        guard let history = watchHistory, history.durationMs > 0 else { return nil }
        let p = Double(history.lastTimeMs) / Double(history.durationMs)
        return (p > 0.02 && p < 0.98) ? p : nil
    }

    /// Build 95 (dedup): the title as the card's text column
    /// shows it — a leading "N." the panel baked into the
    /// record's title is stripped when N is this episode's own
    /// number, because the meta line's EP badge already carries
    /// that number: the episode number appears exactly once in
    /// the text column. (Downloads and the no-art fallback card
    /// keep the raw title — see rawEpisodeTitle.)
    private var displayEpisodeTitle: String {
        let raw = rawEpisodeTitle
        guard let num = episode.episodeNum else { return raw }
        for prefix in ["\(num). ", "\(num)."] where raw.hasPrefix(prefix) {
            let stripped = String(raw.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespaces)
            return stripped.isEmpty ? raw : stripped
        }
        return raw
    }

    /// The episode's own title, unprefixed — the number rides the
    /// meta line and the fallback card now, not the title text.
    private var rawEpisodeTitle: String {
        let raw = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? L("detail.episode_fallback") : raw
    }

    /// Build 95 (PRO polish): the ONE selection path for the
    /// card's three tap regions (card, thumbnail, text column) —
    /// the selection haptic rides it, so every region gives the
    /// same feedback and none can fire without it.
    private func selectEpisode() {
        Haptics.selection()
        onStreamSelected(episode, watchHistory)
    }

    var body: some View {
        // Build 78 (Style 1): the episode is a wide CARD — a
        // surface holding the episode's own 16:9 still, the
        // mockup's meta line and progress, and the same tap
        // targets, download button and watched context menu the
        // divider row had.
        HStack(alignment: .top, spacing: 12) {
            thumbnail

            textColumn

            if let remoteURL {
                DownloadButton(
                    id: DownloadManager.idFor(episode: playlist.id, episodeId: episode.episodeId ?? episode.id),
                    playlistId: playlist.id,
                    streamId: episode.episodeId ?? episode.id,
                    type: "episode",
                    title: rawEpisodeTitle,
                    secondaryTitle: seriesName,
                    imageURL: episode.cover ?? seriesCover,
                    remoteURL: remoteURL,
                    containerExtension: episode.containerExtension,
                    seriesId: seriesId,
                    // seasonId "<playlistUUID>_<seriesId>_<seasonNum>" — the last component
                    // is the season number. When it wasn't parsed, DownloadsView was sorting S02E01
                    // ahead of S01E02 (all of them counted as season 0).
                    seasonNumber: episode.seasonId.split(separator: "_").last.flatMap { Int($0) },
                    episodeNumber: episode.episodeNum,
                    compact: true
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                // Build 95 (PRO polish): the in-progress episode
                // (the resume target) sits on the elevated surface
                // as well as carrying the accent edge below — a
                // clear current-episode state at a glance.
                .fill(watchProgress != nil ? AppTheme.elevated : AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(
                    watchProgress != nil ? AppTheme.accent.opacity(0.45) : AppTheme.cardBorderColor,
                    lineWidth: watchProgress != nil ? 1 : 0.5
                )
        )
        // Build 88 (Part 2-B): the approved mockup's lifted
        // card — a soft drop shadow under every episode card;
        // an in-progress episode additionally carries the
        // accent edge above (its progress bar rides the text
        // column, as before).
        .shadow(color: AppTheme.cardShadowColor, radius: AppTheme.cardShadowRadius, y: AppTheme.cardShadowY)
        // Build 92 (a04 F9): the WHOLE card is the play target —
        // the tap used to live only on the thumbnail and the
        // text column, so the card's padding, the gaps between
        // them and the trailing edge were dead zones. The
        // download button keeps its own hits (a real Button
        // wins its own frame); the inner gestures stay and win
        // in their own regions, so nothing double-fires.
        .contentShape(Rectangle())
        .onTapGesture {
            selectEpisode()
        }
        // Build 95 (PRO polish) added a press settle here,
        // observed with a simultaneous DragGesture(minimum
        // Distance: 0). Build 97 REMOVES it: on the owner's
        // phone that observation pattern ate taps and blocked
        // scrolling on every surface that used it, and iOS has
        // no arena-free press observer for non-Button surfaces
        // (see PosterShineModifier's note in DesignSystemB7).
        // The whole-card tap above and the download button keep
        // their own feedback; nothing here observes presses.
        // Build 61 (B8, C5): manual watched toggle on the episode card.
        .contextMenu {
            Button {
                Haptics.success()
                episodeWatchStore.setWatched(
                    !isWatched, playlistId: playlist.id,
                    episodeKey: episodeKey, historyWatched: historyWatched
                )
            } label: {
                Label(
                    isWatched ? L("series.mark_unwatched") : L("series.mark_watched"),
                    systemImage: isWatched ? "eye.slash" : "checkmark.circle"
                )
            }
        }
        // Build 93 (C3): learn this episode's file size for the
        // meta line (cached + deduped by RemoteFileSizeCache).
        .task(id: episode.id) {
            if let remoteURL {
                fileSizeText = await RemoteFileSizeCache.shared.text(for: remoteURL, playlist: playlist)
            }
        }
    }

    /// The card's 16:9 still box. With the episode's OWN still
    /// (or, build 81, the series cover standing in for it): the
    /// image + the mockup's accent-ringed play badge. With
    /// neither: the styled fallback — the episode's NUMBER +
    /// TITLE on the elevated surface. The EP badge/label rides
    /// the card's meta line in every variant.
    @ViewBuilder
    private var thumbnail: some View {
        ZStack {
            if let thumbURL {
                CachedImage(
                    url: thumbURL,
                    width: EpisodeCardMetrics.thumbWidth,
                    height: EpisodeCardMetrics.thumbHeight,
                    cornerRadius: AppTheme.smallCornerRadius,
                    contentMode: .fill,
                    iconName: "play.rectangle.fill",
                    loadProfile: .grid,
                    // Build 89 (item 7): a failed still swaps to
                    // the series cover (see stillLoadFailed above);
                    // the reset mirrors HeroPosterCard's — a new
                    // still string gets its own first attempt.
                    onLoadFailed: {
                        if thumbURL == stillURL { stillLoadFailed = true }
                    }
                )
                .onChange(of: episode.cover) { _, _ in stillLoadFailed = false }

                // Build 96 (Detail #16): a fallback cover is
                // DIMMED and carries the episode's number, so a
                // season of missing stills no longer reads as a
                // wall of identical real stills. Real stills
                // render untouched above.
                if isCoverFallback {
                    RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                    if let episodeBadgeText {
                        VStack {
                            Spacer()
                            Text(episodeBadgeText)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.bottom, 5)
                        }
                    }
                }

                ZStack {
                    Circle().fill(Color.black.opacity(0.35))
                    Circle().strokeBorder(AppTheme.accent, lineWidth: 1.5)
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: 1)
                }
                .frame(width: 34, height: 34)
            } else {
                RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                    .fill(AppTheme.elevated)
                VStack(spacing: 4) {
                    if let episodeBadgeText {
                        Text(episodeBadgeText)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    Text(rawEpisodeTitle)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(width: EpisodeCardMetrics.thumbWidth, height: EpisodeCardMetrics.thumbHeight)
        // Round 14 (B1): the thumbnail is a tap target, like the
        // text block — the download button stays separate.
        .contentShape(Rectangle())
        .onTapGesture {
            selectEpisode()
        }
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            // The mockup's meta line: "EP 1 • 42m" — the episode
            // code in the accent, the record's own duration after
            // it, and the episode's real rating when it has one
            // (the old FlowMetaRow's contents, in card order).
            HStack(spacing: 4) {
                if let episodeBadgeText {
                    Text(episodeBadgeText)
                        .foregroundStyle(AppTheme.accent)
                }
                if let durationText {
                    Text("•")
                        .foregroundStyle(.secondary)
                    Text(durationText)
                        .foregroundStyle(.secondary)
                }
                // Build 93 (C3): the file size, when the HEAD
                // probe learned it (fail-closed — see fileSizeText).
                if let fileSizeText {
                    Text("•")
                        .foregroundStyle(.secondary)
                    Text(fileSizeText)
                        .foregroundStyle(.secondary)
                }
                if ContentRating.displayText(episode.rating) != nil {
                    RatingLabel(rating: episode.rating, style: .compact)
                }
            }
            .font(AppTheme.fontMetadata.weight(.semibold))

            // Build 95 (dedup): the title WITHOUT a number
            // prefix — build 88's numbered title ("1. Pilot")
            // repeated the episode number the meta line above
            // already shows as the EP badge, so the same number
            // rendered twice in every card. The EP badge is the
            // single survivor (it sits with the episode's other
            // meta — duration, size, rating — and matches the
            // no-art fallback card's badge); the title now shows
            // the episode's name only (displayEpisodeTitle also
            // strips a number the panel baked into the title).
            Text(displayEpisodeTitle)
                .font(AppTheme.fontCardTitle)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            // In-progress: the mockup's progress bar under the
            // title (it rode the thumbnail's bottom edge before).
            if let watchProgress {
                ProgressView(value: watchProgress)
                    .tint(AppTheme.accent)
            }

            // Build 61 (B8, C5): the WATCHED mark uses the
            // C5 rule — history at ≥90% or a manual toggle in
            // EpisodeWatchStore (context menu above). This is
            // deliberately separate from the ≥98% resume/
            // finished threshold used by the player shells.
            if isWatched {
                Label(L("detail.watched"), systemImage: "checkmark.circle.fill")
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.green)
                    .labelStyle(.titleAndIcon)
            } else if let history = watchHistory, history.durationMs > 0 {
                let progress = Double(history.lastTimeMs) / Double(history.durationMs)
                if progress > 0.02 {
                    let remainingMs = history.durationMs - history.lastTimeMs
                    Label(L("detail.remaining_format", formatWatchMs(remainingMs)), systemImage: "play.circle")
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(AppTheme.accent)
                        .labelStyle(.titleAndIcon)
                }
            }

            if let plot = episode.info?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty {
                Text(plot)
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(plotExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                // Build 96 (Detail #7): expand in place — a real
                // Button, so it takes its own hits inside the
                // card's tap-to-play region (the DownloadButton
                // precedent on this same card). Offered only
                // when the plot is long enough to be clipped.
                if plot.count > 160 {
                    Button(plotExpanded ? L("detail.show_less") : L("detail.show_more")) {
                        plotExpanded.toggle()
                    }
                    .font(AppTheme.fontMetadata.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            selectEpisode()
        }
    }

    private func formatWatchMs(_ ms: Int) -> String {
        // Build 95 (TYPO): the same h:mm:ss as the duration —
        // the old m:ss-under-an-hour form was a second format.
        Self.formatHMS(max(ms, 0) / 1000)
    }
}


// MARK: - Series genre grid (round 14, B1)

/// Landing surface for a series detail page's genre chip: the whole
/// visible series catalog in the standard category grid, with the
/// tapped genre pre-applied to its existing genre filter.
struct SeriesGenreGridView: View {
    let playlist: Playlist
    let genre: String

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @State private var displayItems: [SeriesWithCategory] = []

    var body: some View {
        SeriesCategoryContent(playlist: playlist, items: displayItems, initialGenre: genre)
            .equatable()
            .navigationTitle(genre)
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .task(id: contentStore.streamsLoaded) { await recompute() }
            .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")) { await recompute() }
            .cinematicBackground()
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
        displayItems = contentStore.seriesItems.filter { !hidden.contains($0.series.categoryId ?? "") }
    }
}

// MARK: - Build 61 (B8, C2): Series Watch Later shelf + surface

/// The Series tab's Watch Later shelf — the mirror of the Movies
/// tab's `WatchlistShelf`, fed by the SAME `WatchlistStore`.
// Build 88 (Part 2-B): WatchlistSeriesShelf was replaced by the shared
// CatalogShelfRow in SeriesView — see Views/CatalogComponents.swift.

/// Every watch-later series for this playlist, resolved against the
/// loaded catalog — plus the R6 unavailable entries (vanished from
/// the catalog, kept from their snapshots, marked, removable).
struct WatchlistSeriesView: View {
    let playlist: Playlist

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var watchlistStore = WatchlistStore.shared
    @Environment(\.posterMetrics) private var posterMetrics

    private var seriesList: [DBSeries] {
        let ids = watchlistStore.seriesIds(playlistId: playlist.id)
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        var found: [Int: DBSeries] = [:]
        for item in contentStore.seriesItems where wanted.contains(item.series.seriesId) {
            found[item.series.seriesId] = item.series
        }
        return ids.compactMap { found[$0] }
    }

    private var unavailableEntries: [(id: Int, title: String, imageURL: String?)] {
        let ids = watchlistStore.seriesIds(playlistId: playlist.id)
        let available = Set(seriesList.map(\.seriesId))
        let snapshots = watchlistStore.snapshots(playlistId: playlist.id)
        return ids.filter { !available.contains($0) }.map { id in
            let snap = snapshots["series:\(id)"]
            return (id, snap?.first ?? L("groups.unavailable"), snap?.last.flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    var body: some View {
        Group {
            if seriesList.isEmpty && unavailableEntries.isEmpty {
                EmptyStateView(iconName: "bookmark", message: L("watchlist.empty"))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        ForEach(seriesList) { series in
                            NavigationLink {
                                SeriesDetailView(playlist: playlist, series: series)
                            } label: {
                                // Build 92 (a04 F3): shared PosterCardView.
                                // Build 96 (Series #5/#7): the ONE
                                // FirstSeenStore badge + counts.
                                seriesPosterCard(
                                    series,
                                    posterWidth: posterMetrics.categoryGridPosterWidth,
                                    posterHeight: posterMetrics.categoryGridPosterHeight,
                                    imageLoadProfile: .grid,
                                    isNew: FirstSeenStore.shared.isNewSeries(playlistId: playlist.id, seriesId: series.seriesId),
                                    seasonEpisodeCounts: contentStore.seriesSeasonEpisodeCounts[series.seriesId]
                                )
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            // Build 96 (Series #14): the card menu
                            // pair — on the Watchlist page itself a
                            // card can now be removed in place.
                            .contextMenu {
                                SeriesCardMenuItems(playlist: playlist, series: series)
                            }
                            .seriesCardAccessibilityActions(playlist: playlist, series: series)
                        }
                    }
                    .padding()

                    if !unavailableEntries.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L("groups.unavailable"))
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.secondary)
                            ForEach(unavailableEntries, id: \.id) { entry in
                                HStack(spacing: 12) {
                                    CachedImage(
                                        url: entry.imageURL.flatMap { ArtworkURL.url(from: $0) },
                                        width: 44, height: 44,
                                        cornerRadius: AppTheme.smallCornerRadius,
                                        iconName: "play.tv"
                                    )
                                    Text(entry.title)
                                        .font(AppTheme.fontCardTitle)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.8)
                                    Spacer(minLength: 8)
                                    Button(role: .destructive) {
                                        watchlistStore.toggleSeries(playlistId: playlist.id, seriesId: entry.id)
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 24)
                    }
                }
            }
        }
        .navigationTitle(L("watchlist.title"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
    }
}
