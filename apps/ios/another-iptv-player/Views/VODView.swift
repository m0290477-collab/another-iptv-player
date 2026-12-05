import Combine
import SwiftUI
import GRDBQuery
import GRDB

/// Combined recompute trigger for `VODView` (round 8, audit A2 — the
/// `HomeRecomputeToken` pattern): one Equatable token over both inputs
/// `recomputeFilter()` reads, so the two passes run once per real change
/// instead of once per `.task(id:)` modifier.
private struct VODRecomputeToken: Equatable {
    let loaded: Bool
    let hidden: Set<String>
    /// Round 20 (R20-5): the VOD row count, so the pass re-runs the
    /// moment the VOD fetch publishes (the store publishes live →
    /// vod → series progressively) instead of waiting for
    /// `streamsLoaded`, which only flips after the LAST type lands.
    var vodCount: Int = 0
    var rankingsStamp: String = ""
    /// Saved category drag order (CategoryOrderStore): a reorder in
    /// the picker must re-run the pass that sorts the shelves.
    var order: [String] = []
}

/// Build 99 (speed): ONE token for the genre grid's recompute.
/// The page previously carried five separate `.task(id:)`
/// modifiers (loaded / genre / decade / sort / hidden), and every
/// `.task` fires on appearance — so one page entry launched up to
/// five concurrent full `recompute()` passes over the catalog,
/// with no dedupe guard. This is the VODRecomputeToken pattern
/// above applied to MovieGenreGridView's inputs.
private struct GenreGridRecomputeToken: Equatable {
    let loaded: Bool
    let genre: String?
    let decade: Int?
    let sort: MovieGenreGridView.SortMode
    let hidden: Set<String>
}

/// Build 93 (C2#3): watched-movie tracking — the EpisodeWatchStore
/// semantics applied to movies, which had NO watched state at all
/// (no mark action, no indicator; only an in-progress bar).
///
/// The AUTO mark derives from the existing watch-history writes at
/// the same ≥90% threshold episodes use (`EpisodeWatchStore.
/// autoWatchedThreshold`). The MANUAL toggle writes an explicit
/// override per movie (keyed by playlist + streamId — the movie's
/// history identity): "watched" forces watched, "unwatched" forces
/// not-watched even when history says ≥90%. Toggling back to the
/// state history already implies clears the override. No history
/// rows are created or modified by this store.
@MainActor
final class MovieWatchStore: ObservableObject {
    static let shared = MovieWatchStore()

    @Published private(set) var version: Int = 0

    private init() {}

    nonisolated private static func watchedKey(playlistId: UUID) -> String {
        "movies.manually_watched.\(playlistId.uuidString)"
    }

    nonisolated private static func unwatchedKey(playlistId: UUID) -> String {
        "movies.manually_unwatched.\(playlistId.uuidString)"
    }

    private func stringSet(_ key: String) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    /// The manual verdict for one movie: true = forced watched,
    /// false = forced unwatched, nil = no override (history decides).
    func manualVerdict(playlistId: UUID, streamId: Int) -> Bool? {
        Self.manualVerdict(playlistId: playlistId, streamId: streamId)
    }

    /// Non-isolated read (UserDefaults only), mirroring the episode
    /// store so detached computations can consult overrides.
    nonisolated static func manualVerdict(playlistId: UUID, streamId: Int) -> Bool? {
        let key = String(streamId)
        let watched = Set(UserDefaults.standard.stringArray(forKey: watchedKey(playlistId: playlistId)) ?? [])
        if watched.contains(key) { return true }
        let unwatched = Set(UserDefaults.standard.stringArray(forKey: unwatchedKey(playlistId: playlistId)) ?? [])
        if unwatched.contains(key) { return false }
        return nil
    }

    /// Applies a manual toggle. `historyWatched` is the state the
    /// history row currently implies; when the requested state
    /// equals it, the override is cleared instead of stored.
    func setWatched(_ watched: Bool, playlistId: UUID, streamId: Int, historyWatched: Bool) {
        let key = String(streamId)
        var watchedSet = stringSet(Self.watchedKey(playlistId: playlistId))
        var unwatchedSet = stringSet(Self.unwatchedKey(playlistId: playlistId))
        watchedSet.remove(key)
        unwatchedSet.remove(key)
        if watched != historyWatched {
            if watched { watchedSet.insert(key) } else { unwatchedSet.insert(key) }
        }
        UserDefaults.standard.set(Array(watchedSet), forKey: Self.watchedKey(playlistId: playlistId))
        UserDefaults.standard.set(Array(unwatchedSet), forKey: Self.unwatchedKey(playlistId: playlistId))
        version &+= 1
    }

    func removeAll(playlistId: UUID) {
        UserDefaults.standard.removeObject(forKey: Self.watchedKey(playlistId: playlistId))
        UserDefaults.standard.removeObject(forKey: Self.unwatchedKey(playlistId: playlistId))
        version &+= 1
    }
}

/// Build 93 (C2#3): pure watched computation for movies — the
/// episode rules (`EpisodeWatched`), plus the fraction form the
/// poster grids already hold (WatchProgressMapRequest values are
/// clamped lastTime/duration fractions, so fraction ≥ threshold
/// is the same verdict as the ms form).
nonisolated enum MovieWatched {
    static func historyWatched(lastTimeMs: Int, durationMs: Int) -> Bool {
        EpisodeWatched.historyWatched(lastTimeMs: lastTimeMs, durationMs: durationMs)
    }

    static func isWatched(manual: Bool?, lastTimeMs: Int, durationMs: Int) -> Bool {
        if let manual { return manual }
        return historyWatched(lastTimeMs: lastTimeMs, durationMs: durationMs)
    }

    static func isWatched(manual: Bool?, historyFraction: Double?) -> Bool {
        if let manual { return manual }
        guard let historyFraction else { return false }
        return historyFraction >= EpisodeWatchStore.autoWatchedThreshold
    }
}

/// Build 93 (C2#4): the Movies surfaces' people match — the SAME
/// rule global search uses (SearchView): a stored cast/director
/// name matching the query. Movies whose metadata was never
/// enriched simply have no people data and match by title only —
/// honest scope, no fake coverage.
private enum VODPeopleMatch {
    static func matches(_ movie: DBVODStream, query: String) -> Bool {
        (DetailFormatting.peopleList(movie.cast) + DetailFormatting.peopleList(movie.director))
            .contains { CatalogTextSearch.matches(search: query, text: $0) }
    }
}

/// Build 93 (C2#3): the mark-watched/unwatched menu item for movie
/// cards — shared by the category grid's context menu. The label
/// flips with the effective state (manual verdict over the ≥90%
/// history rule, via the grid's progress fraction).
struct MovieWatchedMenuItems: View {
    let playlist: Playlist
    let movie: DBVODStream
    /// The grid's history fraction for this movie (nil = never played).
    var historyFraction: Double? = nil

    @ObservedObject private var store = MovieWatchStore.shared

    private var historyWatched: Bool {
        (historyFraction ?? 0) >= EpisodeWatchStore.autoWatchedThreshold
    }

    private var isWatched: Bool {
        MovieWatched.isWatched(
            manual: store.manualVerdict(playlistId: playlist.id, streamId: movie.streamId),
            historyFraction: historyFraction
        )
    }

    var body: some View {
        Button {
            store.setWatched(!isWatched, playlistId: playlist.id, streamId: movie.streamId, historyWatched: historyWatched)
        } label: {
            Label(
                isWatched ? L("series.mark_unwatched") : L("series.mark_watched"),
                systemImage: isWatched ? "eye.slash" : "checkmark.circle"
            )
        }
    }
}

/// Build 96 (Movies #15): the ONE NEW-badge membership for every
/// Movies surface — `FirstSeenStore` semantics (first seen within
/// the last 7 days, not yet opened), the documented meaning of
/// `NewContentBadge`. Build 95 and earlier, each Movies surface
/// derived its own slice (the tab's prefix-60 of the `added`
/// ordering, the store's newest-60, a detail page's own prefix-60),
/// so the same movie badged on one screen and not another, and a
/// badge on 100% of the Recently Added page carried no
/// information. The store already records every catalog refresh
/// and `MovieDetailView` already marks movies opened — this is
/// purely the badge source changing to the documented one.
func firstSeenNewMovieIds(playlistId: UUID) -> Set<Int> {
    var ids = Set<Int>()
    for entry in FirstSeenStore.shared.newItemKeys(playlistId: playlistId)
    where entry.key.hasPrefix("vod:") {
        if let id = Int(entry.key.dropFirst("vod:".count)) { ids.insert(id) }
    }
    return ids
}

/// Build 96 (Movies #13): is this provider category an
/// events/sports bucket, by the category's OWN name? Whole-token
/// match on the name's words (WWE / UFC / PPV / "Events" …), the
/// conservative form of the audit proposal: such categories are
/// excluded from the Movies IDENTITY shelves (Recently Added /
/// Top / hero / Collections) while remaining fully reachable in
/// their own category shelf and grid — a placement decision from
/// the provider's own grouping, never a deletion.
func isEventCategoryName(_ name: String) -> Bool {
    let tokens = Set(
        name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    )
    return !tokens.isDisjoint(with: ["wwe", "ufc", "mma", "ppv", "event", "events", "boxing", "wrestling", "aew"])
}

/// Build 96 (Movies #9): Download as a card-menu item — the same
/// enqueue the detail page's `DownloadButton` performs (same id
/// derivation, same record fields), so a download started from a
/// card and one started from the detail page are the same
/// download. Renders nothing when the playback URL cannot be
/// built (the detail page's fail-closed rule).
struct MovieDownloadMenuItem: View {
    let playlist: Playlist
    let movie: DBVODStream

    var body: some View {
        if let remoteURL = PlaybackURLBuilder(playlist: playlist).movieURL(
            streamId: movie.streamId,
            containerExtension: movie.containerExtension
        ) {
            Button {
                let playlist = self.playlist
                let movie = self.movie
                Task {
                    await DownloadManager.shared.enqueue(
                        id: DownloadManager.idFor(vod: playlist.id, streamId: movie.streamId),
                        playlistId: playlist.id,
                        streamId: String(movie.streamId),
                        type: "vod",
                        title: movie.name,
                        secondaryTitle: movie.genre,
                        imageURL: movie.streamIcon,
                        containerExtension: movie.containerExtension
                    )
                }
            } label: {
                Label(L("download.action"), systemImage: "arrow.down.circle")
            }
        }
    }
}

struct VODView: View {
    let playlist: Playlist
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @ObservedObject private var orderStore = CategoryOrderStore.shared
    @ObservedObject private var watchlistStore = WatchlistStore.shared
    /// Build 96 (Movies #15): observed so a FirstSeen version bump
    /// (a refresh recording new items, a detail open clearing a
    /// badge) re-derives the tab's NEW membership — see the
    /// `.task(id: firstSeenStore.version)` in the body.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var pendingMovieDetail: DBVODStream?
    /// Round 15 (C12): the shared ShelfEntranceModifier's replay
    /// token. Build 98 (A1): never bumped anymore — the tab-return
    /// entrance replay is removed; the token remains only so the
    /// existing call sites compile unchanged.
    @State private var shelfReplayToken = 0
    /// Round 15 (C7): franchise groups (≥2 members) computed in the
    /// recompute pass — base title, display title, members in
    /// release order.
    @State private var franchiseGroups: [FranchiseGroup] = []
    /// Full `added`-desc ordering (visible categories only) feeding
    /// the paginated Newest grid — round 14 (B7) lifts the old
    /// silent 60-item cap.
    @State private var newestAll: [DBVODStream] = []
    @State private var newestVisibleCount = 90
    private static let newestPageSize = 90

    private var pickerEntries: [CategoryPickerSheet.Entry] {
        // Build 61 (B8, Z6): empty categories are not jump targets
        // unless the user shows empty categories.
        let visible = EmptyCategoryVisibility.visible(contentStore.vodCategories) {
            contentStore.vodStreamsByCategoryId[$0.id]?.count ?? 0
        }
        let ordered = orderStore.applyOrder(visible, playlistId: playlist.id, type: "vod") { $0.id }
        // Build 95 (W4): the jump list mirrors the shelves — a
        // provider that lists the same category NAME twice (the
        // build-80 audit's duplicate rails) gets ONE entry, the
        // first category of that name (the shelf the shelves stack
        // renders and the scroll target that exists), carrying the
        // merged count of every category sharing the name.
        var seenNames = Set<String>()
        var entries: [CategoryPickerSheet.Entry] = []
        for cat in ordered {
            // Build 98 (E): the dedupe key is the CLEANED name —
            // the same string the row displays. Build 97 keyed on
            // the RAW name but displayed the cleaned one, so two
            // raw-distinct rows ("Arabic In", "Arabic In
            // [HDACM-2026]") both rendered as "Arabic In" with
            // separate counts. One shared rule now: key =
            // CatalogDisplayTitle.cleaned(name).lowercased() in
            // the picker, the chips, the merged grid and the
            // shelf dedupe below.
            let nameKey = CatalogDisplayTitle.cleaned(cat.name).lowercased()
            guard seenNames.insert(nameKey).inserted else { continue }
            // Build 96 (ERRORS-X, X-13): the PROCESSED shelf
            // count — the exact source the category shelves
            // render and badge (`shelfItemsByCategory`, the
            // build-80 deduped/merged shelf buckets published
            // by `recomputeFilter`, keyed by the first category
            // of each name, exactly like this entry). The raw
            // merged bucket sum this replaced also counted
            // movies an earlier rail already showed, so the
            // picker could claim more items than the shelf it
            // jumps to.
            let shelfCount = shelfItemsByCategory[cat.id]?.count ?? 0
            // Build 96 (Movies #4): the picker shows the
            // display-cleaned name; the id (the scroll target) is
            // the raw category's, unchanged.
            entries.append(CategoryPickerSheet.Entry(id: cat.id, name: CatalogDisplayTitle.cleaned(cat.name), count: shelfCount))
        }
        return entries
    }

    /// Build 95 (W4): the category chips row's categories — the
    /// display categories with duplicate NAMES collapsed to the
    /// first of each name, exactly the merge the shelves stack
    /// renders (build 80, item 12), so a category never appears
    /// twice on this screen (once as a chip, once merged away
    /// below). Hidden and (by default) empty categories are
    /// already excluded from `displayCategories`.
    private var chipCategories: [DBCategory] {
        var seenNames = Set<String>()
        return displayCategories.filter {
            // Build 98 (E): dedupe on the cleaned key (see
            // pickerEntries) and hand the chips a display copy
            // carrying the CLEANED name — the shared
            // SectionCategoryChips renders `category.name`
            // verbatim, so build 97's chips printed the raw
            // bracketed provider string.
            seenNames.insert(CatalogDisplayTitle.cleaned($0.name).lowercased()).inserted
        }.map { category in
            var copy = category
            copy.name = CatalogDisplayTitle.cleaned(category.name)
            return copy
        }
    }

    /// Build 95 (W4): a category's items for the chip grid — for a
    /// name the provider listed more than once, the merged items
    /// of every category sharing that name (deduplicated by
    /// stream id, first category first), matching the merged
    /// shelf below; a uniquely named category keeps its own
    /// bucket untouched.
    private func mergedCategoryItems(for category: DBCategory) -> [VODWithCategory] {
        // Build 98 (E): the merge key is the cleaned name (see
        // pickerEntries) — the destination grid must serve every
        // category the merged picker entry/chip represents.
        let nameKey = CatalogDisplayTitle.cleaned(category.name).lowercased()
        let sameName = displayCategories.filter {
            CatalogDisplayTitle.cleaned($0.name).lowercased() == nameKey
        }
        guard sameName.count > 1 else { return displayItemsByCategory[category.id] ?? [] }
        var seen = Set<Int>()
        var merged: [VODWithCategory] = []
        for cat in sameName {
            for item in displayItemsByCategory[cat.id] ?? [] where seen.insert(item.stream.streamId).inserted {
                merged.append(item)
            }
        }
        return merged
    }

    // Round 5: the native `.searchable` is GONE (same treatment Live got
    // in round 3) — the tab's ONE search entry is the HomeSearchBar in
    // the header, opening the global SearchView. In-tab shelf filtering
    // went with it; All Movies and the category screens keep their own
    // search fields.
    // Build 80 (item 4) SUPERSEDES the round-5 note: the header now
    // holds a REAL CatalogSearchField filtering this tab in place.

    // Round 5: unified content pattern — filter chips.
    // Round 8 (D-4/D-5): the Favorites and History chips were removed —
    // they duplicated the nav-bar star's FavoritesView and the Continue
    // Watching row, which are now the ONE entry for each. Remaining
    // chips are pure orderings: All (shelves) and Newest (the catalog's
    // `added` ordering, extended cut). Their grids/queries went too.
    @State private var selectedChip: ContentChip = .all
    /// Build 65 (inside-sections): the category chip selection —
    /// nil shows the shelf stack; a category id swaps it for that
    /// category's poster grid.
    @State private var selectedCategoryId: String? = nil
    @State private var categoryVisibleCount = 90

    // The filtering results are computed in the background; only the assignment is made on the main thread
    @State private var displayCategories: [DBCategory] = []
    @State private var displayItemsByCategory: [String: [VODWithCategory]] = [:]
    // Build 80 (item 12): the deduped SHELF presentation of the
    // category rails — chips and per-category grids keep the full
    // display data above; only the shelves render from these.
    @State private var shelfCategories: [DBCategory] = []
    @State private var shelfItemsByCategory: [String: [VODWithCategory]] = [:]
    @State private var recentlyAddedVODs: [DBVODStream] = []
    // Build 90: the old `newestVODs` state was removed — it was
    // computed every recompute pass and read NOWHERE (the Newest
    // grid paginates `newestAll`; the shelves use
    // recentlyAddedVODs). Dead state, dead per-pass work.
    @State private var topRatedVODs: [DBVODStream] = []
    /// Build 88: the NEW-chip membership. Build 96 (Movies #15):
    /// the membership SOURCE is now `FirstSeenStore` (7-day,
    /// clears on open — the badge's documented semantics), derived
    /// by `firstSeenNewMovieIds` in recomputeFilter and refreshed
    /// on FirstSeen version bumps; build 95's prefix-60 slice of
    /// the `added` ordering is gone.
    @State private var newMovieIds: Set<Int> = []
    /// Build 96 (Movies #12): the header count — DISTINCT stream
    /// ids across the visible categories, computed in
    /// recomputeFilter. Build 95 summed category memberships, so a
    /// movie listed in three provider categories counted three
    /// times and the header disagreed with the deduped shelves
    /// directly below it.
    @State private var distinctMovieCount = 0
    // Build 91 (O5, owner — "المفروض عشوائي كل ما تدخل"): the
    // hero pick was the deterministic head of the ranked pool,
    // so the Movies tab showed the SAME picture on every
    // entry. The eligible pool's order is now shuffled ONCE
    // per entry and pinned by stream id for the whole visit
    // (applyHeroOrderPin at the end of recomputeFilter — the
    // B-HOME pattern from HomeView): recompute passes re-apply
    // the pin instead of re-dealing, so the hero never jumps
    // while browsing. The shelves keep their ranked order;
    // Continue Watching never shuffles.
    @State private var heroOrderPin: [Int] = []
    @State private var heroEntryShufflePending = true

    init(playlist: Playlist) {
        self.playlist = playlist
    }

    @State private var showingCategoryPicker = false
    @State private var pendingScrollTarget: String? = nil
    // Build 61 fixer (O9): scroll restoration for the Movies shelf
    // list — the category shelf at the top anchor, persisted per
    // playlist via ScrollAnchorStore. Applies to the All (shelves)
    // chip only; the Newest grid keeps its own behaviour.
    @State private var scrollAnchorID: String? = nil
    // Build 80 (item 4): REAL in-tab search state. The tab's old
    // "search bar" was HomeSearchBar — a Button styled as a field
    // that only opened the global SearchView sheet; the tab itself
    // held no query and filtered nothing (owner: "البحث مو شغال").
    @State private var tabSearchText = ""
    @State private var tabDebouncedQuery = ""
    @State private var tabSearchResults: [VODWithCategory] = []
    @State private var tabSearchVisibleCount = 90
    /// Build 92 (a03): the tab's OWN container width, tracked at
    /// runtime by the `.onGeometryChange` on the body — the
    /// featured hero sizes from it, never from the device screen
    /// (the Home tab's build-92 pattern).
    @State private var tabContainerWidth: CGFloat = 0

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
                        Text(contentStore.loadingMessage ?? L("vod.empty.preparing"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError = contentStore.loadError {
                    CatalogLoadErrorView(message: loadError) {
                        Task { await contentStore.loadPlaylist(playlist) }
                    }
                } else {
                    EmptyStateView(iconName: "film", message: L("live.empty.no_category"))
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
                            // Round 14 (B7): the Movies identity —
                            // a featured movie hero at the very top
                            // of the tab.
                            if let featured = featuredMovie {
                                MovieFeaturedHero(playlist: playlist, movie: featured, containerWidth: tabContainerWidth) {
                                    pendingMovieDetail = featured
                                } onPlay: {
                                    presentFeaturedPlayer(featured)
                                }
                                // Build 98 (A3): hero re-picks HARD-
                                // CUT. The build-95 crossfade stack
                                // (.id + opacity transition + heroSwap
                                // animation) re-dealt the hero AFTER
                                // the tab was already visible, so a
                                // per-entry re-pick crossfaded over
                                // the live screen — the owner's
                                // build-97 recordings catch the
                                // Movies hero ghosting/black mid-
                                // switch. The per-entry shuffle
                                // itself (owner's hero rule) is
                                // unchanged; the new pick simply
                                // renders, and the hero's own
                                // CachedImage (keyed by URL since
                                // build 97) swaps its art without
                                // the wrong poster ever showing.
                            }

                            // Build 65 (inside-sections design):
                            // category chips under the hero — the
                            // REAL provider categories. A selection
                            // swaps the shelves for that category's
                            // poster grid (see below); All restores
                            // them.
                            if chipCategories.count > 1 {
                                SectionCategoryChips(
                                    categories: chipCategories,
                                    selectedCategoryId: $selectedCategoryId
                                )
                                .padding(.bottom, 4)
                            }

                            if let selectedCategoryId,
                               let category = displayCategories.first(where: { $0.id == selectedCategoryId }) {
                                categoryGrid(for: category)
                            } else {
                            ContinueWatchingRow(
                                playlist: playlist,
                                typeFilter: "vod",
                                destination: {
                                    WatchHistoryListView(playlist: playlist, typeFilter: "vod") { item in
                                        presentHistoryPlayer(item)
                                    }
                                },
                                onPlay: { item in
                                    presentHistoryPlayer(item)
                                }
                            )
                            // Build 95 (FX-APP W5): one-shot section
                            // entrance (container level, as on Home /
                            // Series) — fades/rises once per visit,
                            // never replays while scrolling.
                            .sectionAppear()

                            // Build 88 (plan Part 2-C) + build 95
                            // (W4, section order): the tab's order
                            // is hero → category chips → Continue
                            // Watching → Recently Added → Top
                            // Movies → Watchlist → per-category
                            // shelves → Collections. The personal
                            // rows keep the Home/Series placement:
                            // Continue Watching (resume) directly
                            // after the hero/chips, and the
                            // Watchlist directly after the two
                            // discovery shelves, before the
                            // category shelves — the Series tab's
                            // exact arrangement. Collections, a
                            // browse surface rather than a
                            // category, closes the tab after the
                            // category shelves.
                            if !recentlyAddedVODs.isEmpty {
                                RecentlyAddedVODShelf(playlist: playlist, items: recentlyAddedVODs)
                                    // Build 95 (FX-APP W5): one-shot
                                    // container entrance (see the
                                    // Continue Watching note above).
                                    .sectionAppear()
                            }

                            if topRatedVODs.count >= 3 {
                                TopMoviesShelf(playlist: playlist, items: topRatedVODs, replayToken: shelfReplayToken)
                                    // Build 95 (FX-APP W5): container
                                    // entrance ONLY — the per-cell
                                    // shelfEntrance stays REMOVED per
                                    // the build-89 fix inside
                                    // TopMoviesShelf (rising cells
                                    // overlapped the shelf below
                                    // during progressive load).
                                    .sectionAppear()
                            }

                            if !watchlistMovies.isEmpty {
                                WatchlistShelf(playlist: playlist, items: watchlistMovies, newMovieIds: newMovieIds)
                                    // Build 95 (FX-APP W5): one-shot
                                    // container entrance.
                                    .sectionAppear()
                            }

                            LazyVStack(spacing: 0) {
                                ForEach(Array(shelfCategories.enumerated()), id: \.element.id) { index, category in
                                    VODCategoryShelfRow(
                                        playlist: playlist,
                                        category: category,
                                        items: shelfItemsByCategory[category.id] ?? [],
                                        isStreamsLoading: !contentStore.streamsLoaded,
                                        newMovieIds: newMovieIds
                                    )
                                    .equatable()
                                    // Build 95 (FX-APP W5): the B12
                                    // shelf entrance, as the other
                                    // tabs' shelves carry — the
                                    // modifier's own index cap
                                    // (≥ 12 renders already-shown)
                                    // keeps recycled shelves deep
                                    // in the stack from replaying a
                                    // wave while scrolling. Build 98
                                    // (A1): first-appear only — the
                                    // replay token no longer replays
                                    // on tab return.
                                    .shelfEntrance(index: index, replayToken: shelfReplayToken)
                                    .id(category.id)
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
                            // save was — other branches never persist
                            // an anchor from this stack.
                            .onScrollTargetVisibilityChange(idType: String.self) { visibleIds in
                                if selectedChip == .all, let first = visibleIds.first {
                                    scrollAnchorID = first
                                    ScrollAnchorStore.save(first, surface: "movies", playlistId: playlist.id)
                                }
                            }

                            // Build 95 (W4): Collections AFTER the
                            // per-category shelves (previously it
                            // sat between the Watchlist and the
                            // categories, splitting the catalog
                            // shelves in two).
                            if !franchiseGroups.isEmpty {
                                MovieCollectionsShelf(playlist: playlist, groups: franchiseGroups)
                                    // Build 95 (FX-APP W5, re-applied
                                    // at merge on the shelf's
                                    // ORG-relocated position):
                                    // one-shot container entrance.
                                    .sectionAppear()
                            }
                            } // Build 65: end of the All (shelves) branch of the category-chip swap.
                        case .newest:
                            newestGrid
                        }
                        }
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
                        } // ScrollViewReader
                    }
                }
                .refreshable {
                    // Independent Task: so the refreshable cancellation doesn't propagate to the requests (see LiveStreamsView).
                    let work = Task { await contentStore.refreshFromNetwork(playlist: playlist, only: .vod) }
                    await work.value
                }
                // Build 88 (F3): bottom scroll clearance so the
                // floating tab bar never covers the last shelf /
                // grid row of this tab.
                .contentMargins(.bottom, 40, for: .scrollContent)
            }
        }
        .toolbar {
            // Round 8 (D-3): NO toolbar grid icon — AllVODView was
            // reachable twice from this tab (here + the Top Movies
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
                .disabled(contentStore.vodCategories.isEmpty)
                .accessibilityLabel(L("list.jump_to_category"))
            }
        }
        .sheet(isPresented: $showingCategoryPicker) {
            CategoryPickerSheet(
                title: L("category_picker.title"),
                entries: pickerEntries,
                playlistId: playlist.id,
                type: "vod"
            ) { id in
                showingCategoryPicker = false
                pendingScrollTarget = id
            }
        }
        // Round 8 (audit A2): ONE recompute trigger — the same combined
        // token round 7 gave Home. The two separate `.task(id:)` modifiers
        // that used to sit here (streamsLoaded + the hidden set) fired
        // back-to-back at catalog load, so the two full-catalog passes
        // inside recomputeFilter ran twice in a row. One token change =
        // one run; the outputs are rule-identical.
        .task(id: VODRecomputeToken(
            loaded: contentStore.streamsLoaded,
            hidden: hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod"),
            vodCount: contentStore.vodStreams.count,
            // Round 14 (B10): the shared rankings land asynchronously
            // after the catalog — their arrival must re-run the pass
            // that filters them by visible categories.
            rankingsStamp: "\(contentStore.sharedTopRatedMovies.count)-\(contentStore.sharedNewestMovies.count)-\(contentStore.sharedTopRatedMovies.first?.streamId ?? -1)-\(contentStore.sharedNewestMovies.first?.streamId ?? -1)",
            order: orderStore.orderedIds(playlistId: playlist.id, type: "vod")
        )) { await recomputeFilter() }
        .onAppear {
            // Build 98 (A1): the shelfReplayToken bump is gone —
            // the entrance replay it drove is removed in
            // ShelfEntranceModifier (Motion.swift); the token is
            // never bumped again, so shelves enter once per view
            // lifetime and tab returns paint settled.
            // Build 91 (O5): appearing after a disappearance
            // is a new ENTRY — the next recompute finalization
            // re-shuffles the hero pool (applyHeroOrderPin).
            heroEntryShufflePending = true
        }
        // Build 80 (item 4): 280 ms debounce (the app pattern), then
        // the detached filter pass over the tab's display set.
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
        .task(id: watchlistToken) { resolveWatchlistMovies() }
        // Build 96 (Movies #15): keep the tab's NEW membership on
        // FirstSeen semantics between recompute passes — a movie
        // opened in its detail page loses its badge on return, and
        // a refresh's genuinely-new items gain theirs.
        .task(id: firstSeenStore.version) {
            newMovieIds = firstSeenNewMovieIds(playlistId: playlist.id)
        }
        .onChange(of: selectedCategoryId) { _, _ in categoryVisibleCount = 90 }
        .transaction { $0.animation = nil }
        .navigationDestination(item: $pendingMovieDetail) { movie in
            MovieDetailView(playlist: playlist, movie: movie)
        }
        .cinematicBackground()
        // Build 92 (a03): feed the container width the featured
        // hero sizes from (see MovieFeaturedHero).
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { _, newWidth in
            tabContainerWidth = newWidth
        }
    }

    /// Build 80 (item 4): recompute triggers for the in-tab search —
    /// the query plus the display-set identity (catalog load / chip
    /// filters republishing display values re-run the filter).
    private var tabSearchToken: String {
        "\(tabDebouncedQuery)#\(displayCategories.count)#\(contentStore.vodStreams.count)#\(contentStore.streamsLoaded)"
    }

    /// Build 80 (item 4): filter the tab's OWN display set (the same
    /// items the shelves/grids show — hidden/parental rules already
    /// applied by recomputeFilter) by title, in ONE detached pass.
    /// Build 93 (C2#4): a second pass appends PEOPLE matches over
    /// the stored cast/director — the global search matcher and
    /// ordering (title matches first, people after, deduped).
    private func recomputeTabSearch() async {
        let q = tabDebouncedQuery
        guard !q.isEmpty else { tabSearchResults = []; return }
        let categories = displayCategories
        let byCategory = displayItemsByCategory
        let result = await Task.detached(priority: .userInitiated) { () -> [VODWithCategory] in
            // Build 96 (Movies #17): the tab search now meets the
            // app's own search standard (the All Movies pipeline):
            // title matches relevance-sorted FIRST, then
            // genre/category matches (the records' own fields via
            // the shared multi-field matcher), then people matches
            // — deduped by stream id throughout. Build 95 matched
            // title + people only, in catalog order.
            var seen = Set<Int>()
            var titleMatches: [VODWithCategory] = []
            var fieldMatches: [VODWithCategory] = []
            var peopleMatches: [VODWithCategory] = []
            for category in categories {
                for item in byCategory[category.id] ?? [] {
                    guard seen.insert(item.stream.streamId).inserted else { continue }
                    if CatalogTextSearch.matchesSectionFuzzy(search: q, text: item.stream.name) {
                        titleMatches.append(item)
                    } else if CatalogTextSearch.matchesFuzzyAny(search: q, fields: [item.stream.genre, item.categoryName]) {
                        fieldMatches.append(item)
                    } else if VODPeopleMatch.matches(item.stream, query: q) {
                        peopleMatches.append(item)
                    }
                }
            }
            return CatalogTextSearch.sortVODByRelevance(titleMatches, search: q) + fieldMatches + peopleMatches
        }.value
        guard !Task.isCancelled, tabDebouncedQuery == q else { return }
        tabSearchResults = result
    }

    /// Build 90: when one of the tab's own grids (Newest,
    /// category, in-tab search) pages in its next slice, warm
    /// that slice's posters with the grid's exact render request
    /// (moviePosterCard's chain at grid size, .fill, .grid) —
    /// VODCategoryContent's grids always did this via loadMore;
    /// the tab's own grids paged in cold.
    private func prefetchGridPosters(_ movies: [DBVODStream], startingAt start: Int) {
        guard start < movies.count else { return }
        let urls = movies.dropFirst(start).prefix(ListImagePrefetch.maxBatch)
            .compactMap { ArtworkURL.posterURL(from: $0.streamIcon, displayWidth: posterMetrics.categoryGridPosterWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.categoryGridPosterWidth) }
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

    /// Build 80 (item 4): the in-tab search results — the tab's own
    /// poster grid idiom (same cards, same detail destination,
    /// 90-per-page BrandedLoader pagination as the other grids).
    private var tabSearchResultsGrid: some View {
        Group {
            if tabSearchResults.isEmpty {
                // Build 95 (W9 cross-note): stock search
                // unavailable view → shared medallion empty state
                // (same no-result string the app's other search
                // surfaces use).
                // Build 96 (Movies #17): + a Clear-search action —
                // build 95's empty state was a dead end.
                EmptyStateView(
                    iconName: "magnifyingglass",
                    message: L("list.no_result"),
                    actionTitle: L("vod.search_clear"),
                    action: { tabSearchText = "" }
                )
                    .padding(.top, 40)
            } else {
                // Build 96 (Movies #14/#17): the result count the
                // shared grid shows ("N of N" idiom) — the tab's
                // own grids showed none.
                HStack {
                    Text(L("catalog.count_of_total", CatalogCountFormatter.string(min(tabSearchVisibleCount, tabSearchResults.count)), CatalogCountFormatter.string(tabSearchResults.count)))
                        .font(AppTheme.fontCardTitle)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                LazyVGrid(columns: posterGridColumns, spacing: posterMetrics.gridRowSpacing) {
                    // Build 95 (speed, grids): prefix slice (no
                    // Array/enumerated copies per body pass) +
                    // identity page-in trigger + prefetch mapping
                    // only the ≤24-item slice it actually warms
                    // (was: a full-results map per page-in).
                    ForEach(tabSearchResults.prefix(tabSearchVisibleCount).indices, id: \.self) { index in
                        let item = tabSearchResults[index]
                        NavigationLink {
                            MovieDetailView(playlist: playlist, movie: item.stream)
                        } label: {
                            moviePosterCard(
                                item.stream,
                                posterWidth: posterMetrics.categoryGridPosterWidth,
                                posterHeight: posterMetrics.categoryGridPosterHeight,
                                imageLoadProfile: .grid,
                                isNew: newMovieIds.contains(item.stream.streamId)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Movies #9): the card actions
                        // every Movies grid carries (see
                        // VODCategoryContent) — build 95 attached
                        // them at exactly one grid.
                        .contextMenu {
                            VODCardMenuItems(playlist: playlist, movie: item.stream)
                            Divider()
                            MovieWatchedMenuItems(playlist: playlist, movie: item.stream)
                            MovieDownloadMenuItem(playlist: playlist, movie: item.stream)
                        }
                        .vodCardAccessibilityActions(playlist: playlist, movie: item.stream)
                        // Build 98 (A1): no card entrance in
                        // scrolling grids — recycled cells render
                        // already-shown (entrances live on
                        // first-load shelves only).
                        .onAppear {
                            if item.id == tabSearchLoadMoreThresholdId {
                                let oldCount = tabSearchVisibleCount
                                tabSearchVisibleCount = min(tabSearchVisibleCount + 90, tabSearchResults.count)
                                if tabSearchVisibleCount > oldCount {
                                    prefetchGridPosters(
                                        Array(tabSearchResults.dropFirst(oldCount).prefix(ListImagePrefetch.maxBatch)).map(\.stream),
                                        startingAt: 0
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                // Build 95 (beauty): grids breathe a little more
                // under their header (8 → 12 top inset, all three
                // of this tab's grids alike).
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
              let saved = ScrollAnchorStore.anchor(surface: "movies", playlistId: playlist.id),
              displayCategories.contains(where: { $0.id == saved })
        else { return }
        scrollAnchorID = saved
        proxy.scrollTo(saved, anchor: .top)
    }

    /// Round 5 elite header, reordered in round 7 by the owner's direct
    /// order ("search must be at the top"): the tab's ONE search entry
    /// is the FIRST element under the title, then the REAL visible
    /// movie total, then the filter chips.
    private var tabHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Build 80 (item 4): a REAL text field (CatalogSearchField,
            // the same field global search uses) bound to the tab's own
            // query — typing filters this tab's catalog below.
            // Build 89 (item 3): the header scrolls with the content
            // (owner's order); the screen-margin insets are unchanged
            // (the chips row and the count line already carry their
            // own 16pt insets).
            CatalogSearchField(text: $tabSearchText, placeholder: L("home.search_placeholder"))
            .padding(.top, 4)
            .padding(.horizontal, 16)

            // Build 96 (Movies #12): DISTINCT movies (see
            // distinctMovieCount) — build 95's sum over category
            // memberships double-counted every movie the provider
            // lists in more than one category.
            Text(L("home.count_movies", CatalogCountFormatter.string(distinctMovieCount)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                // Round 15 (C12): animated numeric counter.
                .contentTransition(.numericText())
                .animation(Motion.tabFade, value: distinctMovieCount)
                .padding(.horizontal, 16)

            ContentChipsRow(chips: [.all, .newest], selection: $selectedChip)

            // Build 96 (Movies #16): genre browsing gets its own
            // honest entry on the tab — build 95's only path was
            // Top Movies' "See all", which landed on the genre
            // browser under a "Top Movies" title. Same destination
            // view, now reachable as what it is.
            NavigationLink {
                MovieGenreGridView(playlist: playlist)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                    Text(L("vod.browse_by_genre"))
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Capsule().fill(AppTheme.elevated))
            }
            .buttonStyle(PressScaleButtonStyle())
            .padding(.horizontal, 16)
        }
        // Build 95 (beauty): a little more air between the header
        // block and the hero/shelves below it.
        .padding(.bottom, 10)
    }

    private var posterGridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    @Environment(\.posterMetrics) private var posterMetrics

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
                // Build 96 (Movies #14): "N of N" count line, the
                // shared grid's idiom (see the search grid).
                // Build 98 (NEW-2): the count line renders only
                // once the catalog has SETTLED — build 97 derived
                // it from the still-landing paginated source, so
                // the same page read "20 of 20" on one visit and
                // "22,346 of 22,346" on another. While the catalog
                // lands, the grid below still pages in; the header
                // simply waits for the settled total.
                if contentStore.streamsLoaded {
                    HStack {
                        Text(L("catalog.count_of_total", CatalogCountFormatter.string(min(newestVisibleCount, newestAll.count)), CatalogCountFormatter.string(newestAll.count)))
                            .font(AppTheme.fontCardTitle)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                }

                LazyVGrid(columns: posterGridColumns, spacing: posterMetrics.gridRowSpacing) {
                    // Build 95 (speed, grids): prefix slice +
                    // identity page-in trigger (see
                    // tabSearchResultsGrid).
                    ForEach(newestAll.prefix(newestVisibleCount).indices, id: \.self) { index in
                        let movie = newestAll[index]
                        NavigationLink {
                            MovieDetailView(playlist: playlist, movie: movie, queue: newestAll)
                        } label: {
                            moviePosterCard(
                                movie,
                                posterWidth: posterMetrics.categoryGridPosterWidth,
                                posterHeight: posterMetrics.categoryGridPosterHeight,
                                imageLoadProfile: .grid,
                                isNew: newMovieIds.contains(movie.streamId)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Movies #9): card actions (see
                        // the search grid's note).
                        .contextMenu {
                            VODCardMenuItems(playlist: playlist, movie: movie)
                            Divider()
                            MovieWatchedMenuItems(playlist: playlist, movie: movie)
                            MovieDownloadMenuItem(playlist: playlist, movie: movie)
                        }
                        .vodCardAccessibilityActions(playlist: playlist, movie: movie)
                        // Build 98 (A1): no card entrance in
                        // scrolling grids (see the search grid's
                        // note).
                        // Round 14 (B7): paginate like
                        // VODCategoryContent — the next page loads
                        // as the end approaches, no silent cap.
                        .onAppear {
                            if movie.id == newestLoadMoreThresholdId {
                                let oldCount = newestVisibleCount
                                newestVisibleCount = min(newestVisibleCount + Self.newestPageSize, newestAll.count)
                                if newestVisibleCount > oldCount {
                                    prefetchGridPosters(newestAll, startingAt: oldCount)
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

    /// Build 65 (inside-sections): the poster grid shown when a
    /// category chip is selected — the category's OWN items (the
    /// same `displayItemsByCategory` bucket its shelf renders),
    /// in the tab's grid language, paginated like the Newest grid.
    /// In-section search behavior is untouched (the tab's search
    /// sheet still searches the full catalog, build 63/64).
    private func categoryGrid(for category: DBCategory) -> some View {
        // Build 95 (W4): a duplicate-named category's grid shows
        // the merged items its merged shelf shows (see
        // mergedCategoryItems); unique names use their own bucket.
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
                // Build 96 (Movies #3): the category's own empty
                // string — build 95 showed the SEARCH no-result
                // string for a genuinely empty category.
                EmptyStateView(iconName: "film.slash", message: L("vod.empty.no_in_category"))
                    .padding(.top, 40)
            } else {
                // Build 96 (Movies #14): "N of N" count line (see
                // the search grid's note).
                HStack {
                    Text(L("catalog.count_of_total", CatalogCountFormatter.string(min(categoryVisibleCount, items.count)), CatalogCountFormatter.string(items.count)))
                        .font(AppTheme.fontCardTitle)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                LazyVGrid(columns: posterGridColumns, spacing: posterMetrics.gridRowSpacing) {
                    // Build 95 (speed, grids): prefix slice +
                    // identity page-in trigger. The detail queue
                    // map moved INSIDE the destination builder —
                    // it used to map the WHOLE category (potentially
                    // thousands of records) on every body pass of
                    // the tab; the destination builder runs only
                    // when a cell is actually opened.
                    ForEach(items.prefix(categoryVisibleCount).indices, id: \.self) { index in
                        let item = items[index]
                        NavigationLink {
                            MovieDetailView(playlist: playlist, movie: item.stream, queue: items.map(\.stream))
                        } label: {
                            moviePosterCard(
                                item.stream,
                                posterWidth: posterMetrics.categoryGridPosterWidth,
                                posterHeight: posterMetrics.categoryGridPosterHeight,
                                imageLoadProfile: .grid,
                                isNew: newMovieIds.contains(item.stream.streamId)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Movies #9): card actions (see
                        // the search grid's note).
                        .contextMenu {
                            VODCardMenuItems(playlist: playlist, movie: item.stream)
                            Divider()
                            MovieWatchedMenuItems(playlist: playlist, movie: item.stream)
                            MovieDownloadMenuItem(playlist: playlist, movie: item.stream)
                        }
                        .vodCardAccessibilityActions(playlist: playlist, movie: item.stream)
                        // Build 98 (A1): no card entrance in
                        // scrolling grids (see the search grid's
                        // note).
                        .onAppear {
                            if item.id == thresholdId {
                                let oldCount = categoryVisibleCount
                                categoryVisibleCount = min(categoryVisibleCount + 90, items.count)
                                if categoryVisibleCount > oldCount {
                                    prefetchGridPosters(
                                        Array(items.dropFirst(oldCount).prefix(ListImagePrefetch.maxBatch)).map(\.stream),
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

    /// The hero's ELIGIBLE pool, in ranked order — the B7
    /// rule unchanged: the top-rated movies that have artwork,
    /// else the newest movies with artwork (the B6 fallback).
    /// Real records only. Build 91 (O5): this pool is what
    /// gets shuffled per entry — eligibility itself did not
    /// change, only which eligible movie leads.
    private var heroPool: [DBVODStream] {
        let top = topRatedVODs.filter { $0.backdropPath != nil || $0.streamIcon != nil }
        if !top.isEmpty { return dedupeHeroEditions(preferNonCAM(top)) }
        return dedupeHeroEditions(preferNonCAM(recentlyAddedVODs.filter { $0.backdropPath != nil || $0.streamIcon != nil }))
    }

    /// Build 98 (D): one edition per title in the hero pool —
    /// the provider's [FHD]/[MOD]/[GR] rows of one film are
    /// separate records; the pool is ranked, so the first
    /// (best) edition per title key represents it and a
    /// re-pick can never land on another encode of the film
    /// already shown (see MovieCatalogNaming.editionKey).
    private func dedupeHeroEditions(_ pool: [DBVODStream]) -> [DBVODStream] {
        var seen = Set<String>()
        return pool.filter {
            seen.insert(MovieCatalogNaming.editionKey(name: $0.name, releaseDate: $0.releaseDate)).inserted
        }
    }

    /// Build 96 (Movies #7): the hero never FEATURES a CAM rip
    /// when the pool holds anything else — CAM titles (their own
    /// provider token, via `CatalogDisplayTitle.qualityBadge`)
    /// drop out of hero eligibility; when the pool is ALL CAM,
    /// it is returned untouched (nothing is hidden, the tab is
    /// never left hero-less by a quality rule).
    private func preferNonCAM(_ pool: [DBVODStream]) -> [DBVODStream] {
        let nonCAM = pool.filter { CatalogDisplayTitle.qualityBadge($0.name) != "CAM" }
        return nonCAM.isEmpty ? pool : nonCAM
    }

    /// B7 featured hero pick, build 91 (O5): the head of the
    /// visit's pinned shuffle of the eligible pool — the
    /// first pinned id still in the pool, else the pool's
    /// ranked head (the pre-91 deterministic pick, kept as
    /// the no-pin fallback). Read-only: the pin itself is
    /// maintained by applyHeroOrderPin in the recompute pass.
    private var featuredMovie: DBVODStream? {
        let pool = heroPool
        guard !pool.isEmpty else { return nil }
        for id in heroOrderPin {
            if let match = pool.first(where: { $0.streamId == id }) {
                return match
            }
        }
        return pool.first
    }

    /// Build 91 (O5): the hero order pin — the B-HOME pattern
    /// from HomeView, run at the END of recomputeFilter over
    /// the finalized pool. On a fresh entry the pool order is
    /// shuffled ONCE and pinned by stream id; every later
    /// recompute in the same visit re-applies the pin
    /// (survivors keep their pinned order; newcomers append
    /// in ranked order and join the pin), so a mid-visit
    /// catalog refresh can neither re-deal the hero nor swap
    /// the picture under the user. A one-movie pool has no
    /// order to pin — the entry shuffle stays pending until
    /// a real pool lands (Home's rule).
    private func applyHeroOrderPin() {
        let pool = heroPool
        guard pool.count > 1 else {
            if pool.count == 1 {
                heroOrderPin = pool.map(\.streamId)
            }
            return
        }
        if heroEntryShufflePending {
            heroOrderPin = pool.map(\.streamId).shuffled()
            heroEntryShufflePending = false
            return
        }
        let poolIds = Set(pool.map(\.streamId))
        var nextPin = heroOrderPin.filter { poolIds.contains($0) }
        let pinnedIds = Set(nextPin)
        for movie in pool where !pinnedIds.contains(movie.streamId) {
            nextPin.append(movie.streamId)
        }
        heroOrderPin = nextPin
    }

    /// C7: the watchlist shelf's movies — the store's ids resolved
    /// against the loaded catalog, in watchlist order.
    /// Build 95 (speed, grids): the resolution is memoized in
    /// state and refreshed by the watchlistToken task below — as a
    /// computed property it re-ran this full-catalog scan (~22k
    /// records) on EVERY body evaluation, including the ones driven
    /// by scroll-anchor state writes during scrolling and by
    /// search-field keystrokes.
    @State private var watchlistMovies: [DBVODStream] = []

    /// O(1) change signal for the watchlist resolution: the
    /// store's mutation version plus the catalog's load state and
    /// size (the full recomputeFilter token separately covers
    /// catalog content swaps of equal size — and this shelf's
    /// inputs are ids + records, both stable under metadata-only
    /// republication).
    private var watchlistToken: String {
        "\(watchlistStore.version)#\(contentStore.streamsLoaded)#\(contentStore.vodStreams.count)"
    }

    private func resolveWatchlistMovies() {
        let ids = watchlistStore.movieIds(playlistId: playlist.id)
        guard !ids.isEmpty else { watchlistMovies = []; return }
        // One pass over the catalog collecting only the wanted ids
        // (the watchlist is small; the catalog may not be).
        let wanted = Set(ids)
        var found: [Int: DBVODStream] = [:]
        for item in contentStore.vodStreams where wanted.contains(item.stream.streamId) {
            found[item.stream.streamId] = item.stream
        }
        watchlistMovies = ids.compactMap { found[$0] }
    }

    private func presentFeaturedPlayer(_ movie: DBVODStream) {
        // Build 96 (Movies #11): Play queues the HERO POOL (in its
        // pinned per-entry order) — build 95 always queued the
        // Top-Rated list, so Next/Previous walked an unrelated
        // ranking whenever the hero had fallen back to a Recently
        // Added pick.
        let pool = heroPool
        let ordered = heroOrderPin.compactMap { id in pool.first(where: { $0.streamId == id }) }
        let queue = ordered.isEmpty ? pool : ordered
        playerOverlay.present(playlistId: playlist.id) {
            VODPlayerShell(
                playlist: playlist,
                queue: queue.isEmpty ? [movie] : queue,
                initialMovie: movie,
                initialResumeMs: nil
            )
        }
    }

    /// Round 5: with the native search bar removed there is no in-tab
    /// query anymore — the display set is simply every visible category
    /// with its streams, exactly what the old empty-query path produced
    /// (the same simplification Live got in round 3).
    private func recomputeFilter() async {
        guard playlist.id == contentStore.activePlaylistId else {
            displayCategories = []; displayItemsByCategory = [:]; recentlyAddedVODs = []; topRatedVODs = []; newestAll = []; newMovieIds = []; distinctMovieCount = 0; franchiseGroups = []; shelfCategories = []; shelfItemsByCategory = [:]; return
        }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        let allCats = orderStore.applyOrder(
            contentStore.vodCategories.filter { !hidden.contains($0.id) },
            playlistId: playlist.id, type: "vod"
        ) { $0.id }
        let allByCategory = contentStore.vodStreamsByCategoryId

        // Build 61 (B8, Z6): empty categories hidden by default once
        // the catalog is loaded (Appearance toggle restores them).
        displayCategories = contentStore.streamsLoaded
            ? EmptyCategoryVisibility.visible(allCats) { allByCategory[$0.id]?.count ?? 0 }
            : allCats
        // Build 99 (speed): skip the write when the store's
        // memoized grouping is unchanged — the bare assignment
        // re-diffs every shelf reading it, several times per
        // catalog load.
        if displayItemsByCategory != allByCategory { displayItemsByCategory = allByCategory }
        let visibleCatIds = Set(allCats.map(\.id))
        let allVODs = contentStore.vodStreams
        // Round 14 (B10): Top/Newest rankings are computed ONCE in
        // PlaylistContentStore; this view only filters the shared
        // arrays by visible categories. The Newest GRID keeps its own
        // full `added` ordering (below) because the shared array is
        // capped at 60 and the grid paginates past it (B7).
        let sharedTop = contentStore.sharedTopRatedMovies
        let sharedNewest = contentStore.sharedNewestMovies
        // Build 96 (Movies #13): the provider's own event/sports
        // buckets (WWE/UFC/PPV categories, by their own names) are
        // excluded from the IDENTITY shelves — Recently Added and
        // Top (and, through them, the hero pool). Their movies
        // stay in the catalog, their own category shelf/grid, the
        // Newest grid and search; they simply stop posing as the
        // tab's featured films.
        let eventCatIds = Set(allCats.filter { isEventCategoryName($0.name) }.map(\.id))
        // Build 99 (speed): these stay LOCALS until the dedupe
        // pass finalizes them — publishing them here and again
        // after dedupe painted a transient intermediate shelf
        // set and cost an extra full body re-diff per pass.
        let topRatedPreDedupe = Array(sharedTop.filter { visibleCatIds.contains($0.categoryId ?? "") && !eventCatIds.contains($0.categoryId ?? "") }.prefix(15))
        let recentPreDedupe = Array(sharedNewest.filter { visibleCatIds.contains($0.categoryId ?? "") && !eventCatIds.contains($0.categoryId ?? "") }.prefix(20))

        let byAddedDesc = await Task.detached(priority: .userInitiated) {
            let sorted = allVODs
                .lazy
                .filter { visibleCatIds.contains($0.stream.categoryId ?? "") }
                .compactMap { vod -> (DBVODStream, Int)? in
                    // B95-errors (cross-team finding, Series + Data
                    // Layer workers): tolerant `added` parsing, the
                    // same fix the store's shared Newest ranking got
                    // — strict Int() silently DROPPED every movie
                    // whose panel sends `added` as a date string
                    // from the Newest grid and the NEW-chip slice.
                    guard let ts = CatalogTimestampParsing.epochSeconds(from: vod.stream.added) else { return nil }
                    return (vod.stream, ts)
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
            // Build 98 (NEW-2): one edition per title in the
            // Newest grid — one film's [FHD]/[MOD] rows are
            // separate records and sat adjacent in this list
            // (the build-97 recordings' "Steps" ×3). Newest-first
            // order means the first edition per title key is the
            // freshest copy (see MovieCatalogNaming.editionKey).
            var seenTitles = Set<String>()
            let dedupedByTitle = sorted.filter {
                seenTitles.insert(MovieCatalogNaming.editionKey(name: $0.name, releaseDate: $0.releaseDate)).inserted
            }
            // Build 99 (speed): the header's distinct-movie count
            // (build 96, Movies #12) is computed HERE, inside the
            // detached pass — it used to run as a Set build over
            // the full sorted array on the main actor, once per
            // recompute pass.
            return (items: dedupedByTitle, distinctCount: Set(dedupedByTitle.map(\.streamId)).count)
        }.value
        guard !Task.isCancelled else { return }
        // Build 99 (speed): held as locals and published once in
        // the final block below (see the dedupe publish).
        let newestLocal = byAddedDesc.items
        let distinctLocal = byAddedDesc.distinctCount
        // Build 96 (Movies #15): the NEW membership is the
        // FirstSeenStore set (7-day, clears on open) — build 88's
        // prefix-60 slice of this ordering is retired (see
        // firstSeenNewMovieIds).
        let newIdsLocal = firstSeenNewMovieIds(playlistId: playlist.id)

        // Round 15 (C7): franchise groups. Two cheap passes — first
        // the bases that a marked title (number/roman/"part"/colon)
        // reduces to, then every title sharing one of those bases.
        let groups = await Task.detached(priority: .utility) { () -> [FranchiseGroup] in
            let visible = allVODs.lazy.filter { visibleCatIds.contains($0.stream.categoryId ?? "") }.map(\.stream)
            var markedBases = Set<String>()
            for movie in visible {
                let base = MovieCatalogNaming.franchiseBase(movie.name)
                if base != MovieCatalogNaming.normalizedTitle(movie.name), !base.isEmpty {
                    markedBases.insert(base)
                }
            }
            guard !markedBases.isEmpty else { return [] }
            var byBase: [String: [DBVODStream]] = [:]
            for movie in visible {
                let base = MovieCatalogNaming.franchiseBase(movie.name)
                if markedBases.contains(base) {
                    byBase[base, default: []].append(movie)
                }
            }
            // Build 96 (P0-5 / Movies #2): franchise-plausibility
            // gates, all from the records' own fields — build 95's
            // pure title arithmetic grouped dated event recordings
            // ("WWE RAW 16-11-2026", 56 items; "UFC 55", 279) as
            // "collections" and sorted them FIRST by raw count, so
            // the biggest junk buckets permanently crowded out
            // genuine 2–4-film franchises. Now: a group survives
            // only at a franchise-plausible size (2–25), with NO
            // member title carrying a full date pattern, and NOT
            // drawn entirely from the provider's event buckets.
            let dateRegex = try! NSRegularExpression(
                pattern: "\\d{1,2}[-./]\\d{1,2}[-./]\\d{2,4}|\\d{4}[-./]\\d{1,2}[-./]\\d{1,2}"
            )
            func hasDatePattern(_ name: String) -> Bool {
                dateRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
            }
            return byBase
                .filter { _, members in
                    guard members.count >= 2, members.count <= 25 else { return false }
                    if members.contains(where: { hasDatePattern($0.name) }) { return false }
                    if members.allSatisfy({ eventCatIds.contains($0.categoryId ?? "") }) { return false }
                    return true
                }
                .map { base, members in
                    let sorted = members.sorted { a, b in
                        let ya = DetailFormatting.releaseYear(from: a.releaseDate) ?? Int.max
                        let yb = DetailFormatting.releaseYear(from: b.releaseDate) ?? Int.max
                        if ya != yb { return ya < yb }
                        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                    }
                    // Display title: the shortest member name (the
                    // plain first entry, e.g. "Dune").
                    let title = members.map(\.name).min(by: { $0.count < $1.count }) ?? base
                    return FranchiseGroup(base: base, title: title, movies: sorted)
                }
                // Build 96 (P0-5): newest-member-first, not
                // biggest-first — a living franchise surfaces; a
                // static back-catalog bucket does not win by bulk.
                .sorted { a, b in
                    let ta = a.movies.compactMap { CatalogTimestampParsing.epochSeconds(from: $0.added) }.max() ?? Int.min
                    let tb = b.movies.compactMap { CatalogTimestampParsing.epochSeconds(from: $0.added) }.max() ?? Int.min
                    if ta != tb { return ta > tb }
                    return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                }
                .prefix(10)
                .map { $0 }
        }.value
        guard !Task.isCancelled else { return }
        // Build 99 (speed): `groups` stays a local until the
        // final publish block below.

        // Build 80 (item 12): dedupe the tab's catalog rails in
        // RENDER order, first rail wins (the build-77 Home rule):
        // Top → Recently Added → Collections → category shelves.
        // (a) duplicate category rails — same id, or the same NAME
        // listed twice by the provider (the audit's two "ANIME
        // SERIES - 2026" rails) — merge into the first rail of that
        // name; (b) an item shown in an earlier rail never repeats
        // in a later one; (c) exact repeats inside one rail (same
        // stream id) collapse. Different encodes ([FHD] vs [HD])
        // are different stream ids and stay. Personal lists (Watch-
        // list, Continue Watching) are not catalog rails and are
        // untouched. Detached, like the other heavy passes here.
        let catsSnapshot = displayCategories
        let itemsSnapshot = displayItemsByCategory
        let topSnapshot = topRatedPreDedupe
        let recentSnapshot = recentPreDedupe
        let groupsSnapshot = groups
        let deduped = await Task.detached(priority: .userInitiated) { () -> (top: [DBVODStream], recent: [DBVODStream], shelfCats: [DBCategory], shelfItems: [String: [VODWithCategory]]) in
            var seen = Set<Int>()
            func take(_ items: [DBVODStream]) -> [DBVODStream] {
                var out: [DBVODStream] = []
                for item in items where seen.insert(item.streamId).inserted { out.append(item) }
                return out
            }
            let top = take(topSnapshot)
            let recent = take(recentSnapshot)
            for group in groupsSnapshot { for movie in group.movies { seen.insert(movie.streamId) } }
            var shelfCats: [DBCategory] = []
            var shelfItems: [String: [VODWithCategory]] = [:]
            var firstIdByName: [String: String] = [:]
            for category in catsSnapshot {
                // Build 98 (E): the shelf merge key is the
                // cleaned name, matching the picker/chips/grid
                // (see pickerEntries) — the merged shelf bucket
                // lands under the first category of the CLEANED
                // name, which is the id the picker entry carries
                // and the count it reads.
                let nameKey = CatalogDisplayTitle.cleaned(category.name).lowercased()
                let targetId: String
                if let existing = firstIdByName[nameKey] {
                    targetId = existing
                } else {
                    firstIdByName[nameKey] = category.id
                    targetId = category.id
                    shelfCats.append(category)
                    shelfItems[category.id] = []
                }
                for item in itemsSnapshot[category.id] ?? [] where seen.insert(item.stream.streamId).inserted {
                    shelfItems[targetId, default: []].append(item)
                }
            }
            shelfCats = shelfCats.filter { !(shelfItems[$0.id]?.isEmpty ?? true) }
            return (top, recent, shelfCats, shelfItems)
        }.value
        guard !Task.isCancelled else { return }
        // Build 99 (speed): ONE publish block for everything the
        // detached segments produced. This pass used to publish
        // in five waves (~13 separate @State writes, each one
        // re-diffing the ~40-shelf tree); back-to-back writes in
        // one turn coalesce, and the two biggest outputs are
        // equality-guarded so a pass whose inputs didn't move
        // them publishes nothing.
        if newestAll != newestLocal { newestAll = newestLocal }
        newestVisibleCount = min(Self.newestPageSize, newestLocal.count)
        distinctMovieCount = distinctLocal
        newMovieIds = newIdsLocal
        franchiseGroups = groups
        topRatedVODs = deduped.top
        recentlyAddedVODs = deduped.recent
        shelfCategories = deduped.shelfCats
        if shelfItemsByCategory != deduped.shelfItems { shelfItemsByCategory = deduped.shelfItems }

        // Build 91 (O5): the hero order pin runs LAST, over
        // the finalized shelves data — the hero pool reads
        // the arrays assigned above.
        applyHeroOrderPin()
    }

    private func presentHistoryPlayer(_ item: DBWatchHistory) {
        let streamIdInt = Int(item.streamId) ?? 0
        Task {
            let localURL = await DownloadManager.shared.localURL(
                forId: DownloadManager.idFor(vod: playlist.id, streamId: streamIdInt)
            )
            await MainActor.run {
                presentHistoryPlayer(item, localOverrideURL: localURL)
            }
        }
    }

    private func presentHistoryPlayer(_ item: DBWatchHistory, localOverrideURL: URL?) {
        let streamIdInt = Int(item.streamId) ?? 0
        let navigateToDetail: (String, String) -> Void = { type, id in
            Task {
                if type == "vod", let vId = Int(id),
                   let movie = try? await AppDatabase.shared.read({ db in
                    try DBVODStream.filter(Column("streamId") == vId && Column("playlistId") == playlist.id).fetchOne(db)
                }) {
                    await MainActor.run {
                        playerOverlay.dismiss()
                        pendingMovieDetail = movie
                    }
                }
            }
        }

        // If there is a downloaded file, skip the queue and play from the local file.
        if localOverrideURL == nil {
            var queue: [DBVODStream] = []
            var initialMovie: DBVODStream? = nil
            for items in contentStore.vodStreamsByCategoryId.values {
                if let found = items.first(where: { $0.stream.streamId == streamIdInt }) {
                    initialMovie = found.stream
                    queue = items.map(\.stream)
                    break
                }
            }

            if let movie = initialMovie, !queue.isEmpty {
                playerOverlay.present(playlistId: playlist.id) {
                    VODPlayerShell(
                        playlist: playlist,
                        queue: queue,
                        initialMovie: movie,
                        initialResumeMs: item.lastTimeMs,
                        onNavigateToDetail: navigateToDetail
                    )
                }
                return
            }
        }

        let url: URL? = localOverrideURL ?? buildURL(for: item)
        guard let url else { return }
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
                // Build 61 (B10, G2): playlist User-Agent to the engine load path.
                userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                // Build 61 (FA, F-2/G2): custom headers alongside the UA.
                customHeaders: playlist.customHeaders,
                onNavigateToDetail: navigateToDetail
            )
        }
    }

    private func buildURL(for item: DBWatchHistory) -> URL? {
        let builder = PlaybackURLBuilder(playlist: playlist)
        // Because it is the VOD tab, the vod assumption (we already fetch with typeFilter: "vod")
        let streamIdInt = Int(item.streamId) ?? 0
        return builder.movieURL(streamId: streamIdInt, containerExtension: item.containerExtension)
    }
}

// MARK: - Top Movies shelf

/// "Top Movies" row: the catalog's highest-rated movies (real panel
/// ratings only, computed in `recomputeFilter`). Poster cards are the
/// existing `VODStreamCard`; "See all" opens the existing All Movies grid.
struct TopMoviesShelf: View, Equatable {
    let playlist: Playlist
    let items: [DBVODStream]
    var replayToken: Int = 0

    static func == (lhs: TopMoviesShelf, rhs: TopMoviesShelf) -> Bool {
        lhs.playlist.id == rhs.playlist.id && lhs.items == rhs.items
            && lhs.replayToken == rhs.replayToken
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        // Build 95 (beauty): shelf rhythm 10/6 → 12/10 — the
        // header sits a little prouder and shelves breathe
        // between each other (all four shelves in this file).
        VStack(alignment: .leading, spacing: 12) {
            // Round 14 (B7): "See all" opens the browse grid sorted
            // by normalized rating (its default sort), not the plain
            // All Movies order.
            // Build 96 (P0-4): the shelf is named TRUTHFULLY. The
            // ranking sorts purely on the provider panel's own
            // rating (normalized 5-based ×2), the record carries
            // no vote count, and there is no TMDB client to
            // corroborate it — build 95's "Top Movies" wall of
            // ★10s claimed a verdict the data cannot support.
            // "Highest Rated by Provider" says exactly what the
            // sort is. (A vote-evidence floor needs TMDB
            // enrichment via the stored tmdbId — an owner
            // API-key decision, deliberately NOT built here.)
            CinematicSectionHeader(title: L("vod.highest_rated_provider")) {
                MovieGenreGridView(playlist: playlist)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                    ForEach(items.indices, id: \.self) { index in
                        NavigationLink {
                            MovieDetailView(playlist: playlist, movie: items[index], queue: items)
                        } label: {
                            // Round 14 (B7): the Movies identity —
                            // RANKED cards: outlined numerals + the
                            // gold normalized rating as the shelf's
                            // signature (same card Home's Top Rated
                            // rows use).
                            RankedPosterCard(
                                rank: index + 1,
                                // Build 89 (item 7): the same
                                // artwork chain every other Movies
                                // card uses (moviePosterCard /
                                // VODStreamCard) — the record's
                                // stored backdrop is the fallback
                                // when the icon field is empty or
                                // unusable. This call site passed
                                // the icon ONLY, so a movie with a
                                // dead/empty icon but a real
                                // backdrop sat on the title card.
                                imageURL: ArtworkURL.posterURL(from: items[index].streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: items[index].backdropPath, displayWidth: posterMetrics.shelfPosterWidth),
                                // Build 96 (Movies #4): display-
                                // cleaned title (see moviePosterCard).
                                title: CatalogDisplayTitle.cleaned(items[index].name),
                                ratingText: ContentRating.normalizedDisplayText(
                                    rating: items[index].rating,
                                    rating5Based: items[index].rating5Based
                                ),
                                posterWidth: posterMetrics.shelfPosterWidth,
                                posterHeight: posterMetrics.shelfPosterHeight,
                                iconName: "film"
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Movies #9): card actions (see
                        // the tab search grid's note).
                        .contextMenu {
                            VODCardMenuItems(playlist: playlist, movie: items[index])
                            Divider()
                            MovieWatchedMenuItems(playlist: playlist, movie: items[index])
                            MovieDownloadMenuItem(playlist: playlist, movie: items[index])
                        }
                        .vodCardAccessibilityActions(playlist: playlist, movie: items[index])
                        // Build 89 (item 7): NO shelfEntrance here
                        // anymore. The B12 entrance rises each cell
                        // 28 pt with a per-index stagger — while the
                        // catalog is still publishing progressively,
                        // this shelf mounts mid-load and its rising
                        // cells render OVER the shelf below (the
                        // overlap/ghosting in the owner's Movies
                        // recording). The cells now render in place
                        // from the first frame; the only fade left
                        // is CachedImage's own in-place load
                        // transition. (The replayToken property is
                        // kept for the shelf's Equatable identity;
                        // it no longer drives an entrance.)
                    }
                }
                .padding(.horizontal, 16)
            }
            .shelfEdgeFade()
        }
        .padding(.vertical, 10)
        .onAppear { prefetchPosters() }
        .onDisappear { stopPrefetchPosters() }
    }

    /// Build 90: this shelf never prefetched — its ranked cards
    /// cold-loaded on every tab open while the category shelves
    /// below arrived warm. Warm exactly what the cards render:
    /// the same artwork chain the cells pass RankedPosterCard
    /// (icon, then the stored backdrop), at shelf size, .fill,
    /// .shelf — and retract the batch when the shelf leaves.
    private func prefetchPosters() {
        let urls = items.compactMap {
            ArtworkURL.posterURL(from: $0.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.shelfPosterWidth)
        }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func stopPrefetchPosters() {
        let urls = items.compactMap {
            ArtworkURL.posterURL(from: $0.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.shelfPosterWidth)
        }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }
}

// MARK: - Recently Added shelf

struct RecentlyAddedVODShelf: View, Equatable {
    let playlist: Playlist
    let items: [DBVODStream]

    static func == (lhs: RecentlyAddedVODShelf, rhs: RecentlyAddedVODShelf) -> Bool {
        lhs.playlist.id == rhs.playlist.id && lhs.items == rhs.items
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        // Build 88: the shared catalog shelf (CatalogComponents) —
        // same header style and destination as the hand-rolled
        // shelf it replaces; the cards are the shared PosterCard.
        // Build 95 (dedup): NO per-card NEW chip on this shelf.
        // Every item here is by construction in the newest-added
        // slice (the shelf IS the head of that ordering), so a NEW
        // chip on every card only repeated the shelf header's
        // "Recently Added" — the header is now the single place
        // that fact appears. (On the category / Watchlist shelves
        // and the grids the chip stays: there it discriminates.)
        CatalogShelfRow(
            title: L("recently_added.title"),
            items: items,
            rowHeight: posterMetrics.shelfRowTotalHeight
        ) {
            RecentlyAddedVODDetailView(playlist: playlist, items: items)
        } cell: { stream in
            NavigationLink {
                MovieDetailView(playlist: playlist, movie: stream, queue: items)
            } label: {
                moviePosterCard(
                    stream,
                    posterWidth: posterMetrics.shelfPosterWidth,
                    posterHeight: posterMetrics.shelfPosterHeight,
                    imageLoadProfile: .shelf,
                    isNew: false
                )
            }
            .buttonStyle(PressScaleButtonStyle())
            // Build 96 (Movies #9): card actions (see the tab
            // search grid's note).
            .contextMenu {
                VODCardMenuItems(playlist: playlist, movie: stream)
                Divider()
                MovieWatchedMenuItems(playlist: playlist, movie: stream)
                MovieDownloadMenuItem(playlist: playlist, movie: stream)
            }
            .vodCardAccessibilityActions(playlist: playlist, movie: stream)
        }
    }
}

// MARK: - Recently Added Detail View
struct RecentlyAddedVODDetailView: View {
    let playlist: Playlist
    /// The shelf's snapshot, used only until the store recompute
    /// lands (round 14, B7: "See all" recomputes from the store
    /// instead of freezing the shelf's 20 items).
    let items: [DBVODStream]

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    /// Build 96 (Movies #15): observed so badge membership tracks
    /// FirstSeen version bumps while this page is open.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @Environment(\.posterMetrics) private var posterMetrics
    @State private var recomputed: [VODWithCategory]?

    /// The full visible `added`-desc ordering as plain records
    /// (the recompute below fills it; the shelf's snapshot covers
    /// the window before it lands).
    private var fullStreams: [DBVODStream] {
        (recomputed ?? items.map { VODWithCategory(stream: $0, categoryName: "") }).map(\.stream)
    }

    /// Build 96 (Movies #15): the NEW chip's membership on this
    /// page is the FirstSeenStore set — build 88's prefix-60 of
    /// this page's own ordering (a THIRD definition of "new")
    /// is retired. `_ = firstSeenStore.version` ties the set to
    /// the store's version so it re-derives on badge changes.
    private var pageNewIds: Set<Int> {
        _ = firstSeenStore.version
        return firstSeenNewMovieIds(playlistId: playlist.id)
    }

    var body: some View {
        // Build 88: the shared see-all grid (CatalogComponents) —
        // in-section search field, "N of N" count, the shared
        // PosterCard. It replaces this page's old `.searchable`
        // drawer + VODCategoryContent pairing; the full-ordering
        // recompute below is unchanged.
        CatalogGridView(
            title: L("recently_added.title"),
            items: fullStreams,
            searchPlaceholder: L("vod.search_placeholder"),
            itemTitle: { $0.name },
            // Build 95 (speed-images): the moviePosterCard chain
            // below, verbatim, so prefetch keys match render keys.
            itemArtworkURL: { ArtworkURL.url(from: $0.streamIcon) ?? ArtworkURL.url(from: $0.backdropPath) },
            prefetchKeyPrefix: "catalog-recent-movies"
        ) { stream in
            NavigationLink {
                MovieDetailView(playlist: playlist, movie: stream, queue: fullStreams)
            } label: {
                moviePosterCard(
                    stream,
                    posterWidth: posterMetrics.categoryGridPosterWidth,
                    posterHeight: posterMetrics.categoryGridPosterHeight,
                    imageLoadProfile: .grid,
                    isNew: pageNewIds.contains(stream.streamId)
                )
            }
            .buttonStyle(PressScaleButtonStyle())
            // Build 96 (Movies #9): card actions (see the tab
            // search grid's note).
            .contextMenu {
                VODCardMenuItems(playlist: playlist, movie: stream)
                Divider()
                MovieWatchedMenuItems(playlist: playlist, movie: stream)
                MovieDownloadMenuItem(playlist: playlist, movie: stream)
            }
            .vodCardAccessibilityActions(playlist: playlist, movie: stream)
        }
        .task(id: contentStore.streamsLoaded) { await recompute() }
        .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")) { await recompute() }
    }

    /// The full visible `added`-desc ordering from the store (the
    /// shelf shows 20; this screen paginates the whole thing through
    /// VODCategoryContent).
    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        let source = contentStore.vodStreams
        let result = await Task.detached(priority: .userInitiated) {
            source
                .filter { !hidden.contains($0.stream.categoryId ?? "") }
                .compactMap { item -> (VODWithCategory, Int)? in
                    // B95-errors: tolerant `added` parsing — see
                    // the byAddedDesc pass in VODView.recomputeFilter.
                    guard let ts = CatalogTimestampParsing.epochSeconds(from: item.stream.added) else { return nil }
                    return (item, ts)
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
        }.value
        guard !Task.isCancelled else { return }
        recomputed = result
    }
}

// MARK: - Category shelf
private enum VODCategoryShelf {
    /// Nuke prefetch for the first visible posters (scrolling `LazyHStack` + load when seen).
    static let prefetchHeadCount = 16 // Round 7: 32 → 16 (see ListImagePrefetch — bounds speculative decode work per shelf)
}

struct VODCategoryShelfRow: View, Equatable {
    let playlist: Playlist
    let category: DBCategory
    let items: [VODWithCategory]
    var isStreamsLoading: Bool = false
    /// Build 88: NEW-chip membership (the tab's newest-added
    /// slice), passed down from VODView's recompute pass.
    var newMovieIds: Set<Int> = []
    /// Build 90 (RC2a): every window batch this shelf handed to
    /// the shared prefetcher, so `onDisappear` can retract them
    /// too — build 89 and earlier retracted only the head batch,
    /// leaving a fast fling's worth of stale window requests
    /// queued ahead of the shelves actually on screen.
    @State private var windowPrefetchURLs: [URL] = []

    static func == (lhs: VODCategoryShelfRow, rhs: VODCategoryShelfRow) -> Bool {
        lhs.playlist.id == rhs.playlist.id &&
        lhs.category == rhs.category &&
        lhs.items == rhs.items &&
        lhs.isStreamsLoading == rhs.isStreamsLoading &&
        lhs.newMovieIds == rhs.newMovieIds
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Round 8: the ONE shelf-header style — destination and the
            // real per-category count badge (round 5, elite pattern)
            // are unchanged; both now ride on CinematicSectionHeader.
            // Build 96 (Movies #4): the header shows the
            // display-cleaned category name (provider bracket
            // tags stripped); the raw name stays the merge /
            // grouping key in the passes above.
            CinematicSectionHeader(title: CatalogDisplayTitle.cleaned(category.name), count: items.isEmpty ? nil : items.count) {
                // Build 95 (W4): "See all" opens THIS shelf's set —
                // the deduped/merged items the row renders and the
                // header badge counts — not the category's raw
                // store bucket (which re-listed movies the earlier
                // rails already showed and, for a merged duplicate
                // name, dropped the merged-in category's movies).
                VODCategoryDetailView(playlist: playlist, category: category, shelfItems: items, shelfNewMovieIds: newMovieIds)
            }

            if items.isEmpty {
                if isStreamsLoading {
                    // Build 95 (FX-APP W5): the shared skeleton
                    // shelf (SkeletonShelf — one shared pulse +
                    // the shared .shimmerSweep(active:) overlay,
                    // stilled by the effects gate) at this shelf's
                    // own poster size, replacing the ad-hoc clear
                    // reserve — the Home tab's loading-shelf
                    // pattern. The reserved row height is
                    // unchanged, so the real row lands without a
                    // layout jump.
                    SkeletonShelf(
                        cardWidth: posterMetrics.shelfPosterWidth,
                        cardHeight: posterMetrics.shelfPosterHeight
                    )
                    .frame(height: posterMetrics.shelfRowTotalHeight, alignment: .top)
                } else {
                    Text(L("vod.empty.no_in_category"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
            } else {
                // Build the queue ONCE per shelf: the NavigationLink destination is evaluated at cell
                // render; leaving items.map inside was copying the whole category at every new
                // cell (an O(N²) scroll cost).
                let queue = items.map(\.stream)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            NavigationLink {
                                MovieDetailView(playlist: playlist, movie: item.stream, queue: queue)
                            } label: {
                                moviePosterCard(
                                    item.stream,
                                    posterWidth: posterMetrics.shelfPosterWidth,
                                    posterHeight: posterMetrics.shelfPosterHeight,
                                    imageLoadProfile: .shelf,
                                    isNew: newMovieIds.contains(item.stream.streamId)
                                )
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            // Build 96 (Movies #9): card actions
                            // (see the tab search grid's note).
                            .contextMenu {
                                VODCardMenuItems(playlist: playlist, movie: item.stream)
                                Divider()
                                MovieWatchedMenuItems(playlist: playlist, movie: item.stream)
                                MovieDownloadMenuItem(playlist: playlist, movie: item.stream)
                            }
                            .vodCardAccessibilityActions(playlist: playlist, movie: item.stream)
                            // Round 20 (R20-5): as each cell appears,
                            // warm the posters just ahead of it — the
                            // old head-only prefetch left every poster
                            // past the first 16 a cold request during
                            // fast horizontal scrolls.
                            .onAppear {
                                prefetchWindow(from: items, after: index)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: posterMetrics.shelfRowTotalHeight)
                .shelfEdgeFade()
                .onAppear {
                    prefetchIcons(from: items)
                }
                .onDisappear {
                    // Round 20 (R20-5): retract this shelf's
                    // not-yet-started head batch so a fast vertical
                    // fling doesn't leave the shared prefetch queue
                    // full of shelves the user already passed.
                    // Build 90 (RC2a): the per-cell window batches
                    // are retracted with it (see windowPrefetchURLs).
                    stopPrefetchIcons(from: items)
                }
            }
        }
        .padding(.vertical, 10)
    }

    /// Build 90 (RC5): the ONE artwork resolution the shelf's
    /// cards render — the record's icon, then its stored
    /// backdrop (CatalogComponents' `moviePosterCard` chain).
    /// The prefetchers below resolve through this same chain:
    /// they used to warm the icon field only, so a movie living
    /// on its backdrop was never warmed and cold-loaded on
    /// first appearance even inside a "prefetched" shelf.
    private func artworkURL(for stream: DBVODStream) -> URL? {
        ArtworkURL.posterURL(from: stream.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: stream.backdropPath, displayWidth: posterMetrics.shelfPosterWidth)
    }

    private func prefetchIcons(from list: [VODWithCategory]) {
        let urls = list.prefix(VODCategoryShelf.prefetchHeadCount)
            .compactMap { artworkURL(for: $0.stream) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    /// Round 20 (R20-5): the scroll window ahead of the cell at
    /// `index` (see ListImagePrefetch.scrollWindow).
    /// Build 90 (RC2a): the started URLs are remembered so the
    /// shelf's disappearance can retract them (see
    /// stopPrefetchIcons) instead of leaving them queued.
    private func prefetchWindow(from list: [VODWithCategory], after index: Int) {
        let start = index + 1
        guard start < list.count else { return }
        let urls = list[start..<min(start + ListImagePrefetch.scrollWindow, list.count)]
            .compactMap { artworkURL(for: $0.stream) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
        for url in urls where !windowPrefetchURLs.contains(url) {
            windowPrefetchURLs.append(url)
        }
    }

    private func stopPrefetchIcons(from list: [VODWithCategory]) {
        let urls = list.prefix(VODCategoryShelf.prefetchHeadCount)
            .compactMap { artworkURL(for: $0.stream) }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
        // Build 90 (RC2a): retract the window batches too,
        // chunked to the prefetcher's own batch cap (its stop
        // slices to maxBatch per call).
        let windows = windowPrefetchURLs
        windowPrefetchURLs = []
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
}

struct VODStreamCard: View {
    let playlistId: UUID
    let stream: DBVODStream
    var categoryName: String? = nil
    var posterWidth: CGFloat = 160
    var posterHeight: CGFloat = 240
    var imageLoadProfile: ImageLoadProfile = .standard
    /// Passed from the upper view instead of opening a @Query per card (nil = progress bar hidden)
    var watchProgress: Double? = nil

    /// Build 93 (C2#3): the movie watched store — observed so the
    /// card's check re-renders when a verdict changes anywhere.
    @ObservedObject private var movieWatchStore = MovieWatchStore.shared

    /// Build 93 (C2#3): effective watched state — manual verdict
    /// over the ≥90% history rule (the card's fraction form).
    private var isWatched: Bool {
        MovieWatched.isWatched(
            manual: movieWatchStore.manualVerdict(playlistId: playlistId, streamId: stream.streamId),
            historyFraction: watchProgress
        )
    }

    /// Build 93 (C2#2): the stored age classification, when a
    /// detail fetch supplied one (same precedence as the detail
    /// page: MPAA first, then the free-form age).
    private var ageText: String? {
        for raw in [stream.mpaaRating, stream.age] {
            if let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    /// "2024 • Thriller" — built only from fields the record actually
    /// carries (release year, first genre); nil when neither exists.
    /// Build 95 (typo): the year is omitted when the provider title
    /// already carries it in parentheses ("Movie (2024)"), so the
    /// same year never renders twice on one card.
    private var metaLine: String? {
        var parts: [String] = []
        if let year = DetailFormatting.year(from: stream.releaseDate),
           !stream.name.contains("(\(year))") {
            parts.append(year)
        }
        if let genre = stream.genre?.split(separator: ",").first {
            let g = genre.trimmingCharacters(in: .whitespaces)
            if !g.isEmpty { parts.append(g) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var body: some View {
        // Build 95 (beauty): explicit 6 pt rhythm between the
        // poster and its title/meta lines (was the implicit
        // default), matching the shared PosterCardView spacing.
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                CachedImage(
                    // Build 81 (items 5b/5c): lenient artwork URL
                    // (the strict URL(string:) dropped posters whose
                    // paths carry spaces) + the title, so a movie
                    // with no usable image renders the designed
                    // title card instead of an anonymous blank tile.
                    // Build 82 (item 6): when the icon field itself
                    // is empty/unusable, fall back to the record's
                    // stored backdrop (filled by the detail-info
                    // fetch) before giving up to the title card —
                    // the same second field the heroes use.
                    url: ArtworkURL.posterURL(from: stream.streamIcon, displayWidth: posterWidth) ?? ArtworkURL.posterURL(from: stream.backdropPath, displayWidth: posterWidth),
                    width: posterWidth,
                    height: posterHeight,
                    contentMode: SwiftUI.ContentMode.fill,
                    iconName: "film",
                    loadProfile: imageLoadProfile,
                    // Build 96 (Movies #4): the designed title card
                    // shows the same cleaned title as the caption.
                    title: CatalogDisplayTitle.cleaned(stream.name)
                )
                // Build 95 (beauty): this card was the one Movies
                // poster without the shared treatment — add the
                // hairline highlight and a soft bottom scrim so
                // the rating badge and progress bar always read
                // over bright artwork. Static overlays only:
                // no shadow, no blur, grid scroll stays cheap.
                .overlay {
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                }
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.30)],
                        startPoint: .center, endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                    .allowsHitTesting(false)
                }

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

                // Round 14 (B7): the badge shows the ONE normalized
                // value (rating5Based-aware), not the raw string.
                // B95-errors: passed via `normalizedText:` — feeding
                // the formatted string to `init(rating:)` re-parsed
                // it as a raw value and lost the badge entirely
                // under non-Latin-digit app locales (see
                // PosterRatingBadge).
                PosterRatingBadge(normalizedText: ContentRating.normalizedDisplayText(
                    rating: stream.rating,
                    rating5Based: stream.rating5Based
                ))
                    .padding(6)
            }
            // Build 93 (C2#2/#3): the watched check + the stored
            // age classification, top-LEADING (the rating badge
            // owns top-trailing). Each renders only when its data
            // is real: a manual/history watched verdict, a stored
            // age value.
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    if isWatched {
                        // Build 95 (beauty): a dark disc scrim
                        // replaces the drop shadow — the check
                        // reads over any artwork, at no shadow cost.
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white, AppTheme.accentRed)
                            .padding(2)
                            .background(Circle().fill(Color.black.opacity(0.42)))
                            .accessibilityLabel(L("detail.watched"))
                    }
                    if let ageText {
                        Text(ageText)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(
                                Color.black.opacity(0.68),
                                in: RoundedRectangle(cornerRadius: 3, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                            )
                            .accessibilityLabel(L("meta.age_rating"))
                    }
                }
                .padding(6)
            }

            // Round 15 (C9): card titles are LEFT-aligned everywhere
            // (matching RankedPosterCard), on the shared font tokens.
            // Build 96 (Movies #4): display-cleaned title (see
            // moviePosterCard) — this legacy card renders on Home /
            // Favorites surfaces with the same provider names.
            Text(CatalogDisplayTitle.cleaned(stream.name))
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
                    .frame(width: posterWidth, alignment: .leading)
            }

            if let catName = categoryName {
                Text(catName)
                    .font(AppTheme.fontMetadata)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(width: posterWidth, alignment: .leading)
            }
        }
    }
}

// MARK: - Category Detail View
struct VODCategoryDetailView: View {
    let playlist: Playlist
    let category: DBCategory
    /// Build 95 (W4): when the hosting shelf passes its rendered
    /// set, the unfiltered page shows exactly that set (and the
    /// shelf's NEW-chip membership) — see VODCategoryShelfRow.
    /// Nil (any other host) keeps the raw store bucket and the
    /// store's newest slice, as before.
    var shelfItems: [VODWithCategory]? = nil
    var shelfNewMovieIds: Set<Int>? = nil

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    /// Build 96 (Movies #15): observed so the fallback NEW set
    /// tracks FirstSeen version bumps.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [VODWithCategory] = []

    var body: some View {
        // Build 96 (Movies #15): the no-shelf fallback NEW set is
        // the FirstSeenStore set (build 95: the store's newest-60
        // slice — a second definition of "new").
        VODCategoryContent(playlist: playlist, items: displayItems, newMovieIds: shelfNewMovieIds ?? firstSeenNewMovieIds(playlistId: playlist.id))
            .equatable()
            // Build 96 (Movies #4): display-cleaned category title.
            .navigationTitle(CatalogDisplayTitle.cleaned(category.name))
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("vod.search_placeholder"))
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
        // Build 95 (W4): the shelf's set when hosted by a shelf;
        // a non-empty search still widens to the full catalog
        // below (the build-63 behaviour, unchanged).
        let base = shelfItems ?? (contentStore.vodStreamsByCategoryId[category.id] ?? [])
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { displayItems = base; return }
        // Build 63 (item 15): a non-empty query searches the FULL
        // movies catalog (hidden categories excluded); the empty
        // query above keeps the category bucket untouched.
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        let source = contentStore.vodStreams
        let result = await Task.detached(priority: .userInitiated) {
            let visible = source.filter { !hidden.contains($0.stream.categoryId ?? "") }
            let filtered = visible.filter { CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0.stream.name) }
            let titleMatches = CatalogTextSearch.sortVODByRelevance(filtered, search: q)
            // Build 93 (C2#4): people matches (stored cast/director)
            // appended after the title matches, deduped by streamId
            // — the global search rule.
            let titleIds = Set(titleMatches.map(\.stream.streamId))
            let peopleMatches = visible.filter {
                !titleIds.contains($0.stream.streamId) && VODPeopleMatch.matches($0.stream, query: q)
            }
            return titleMatches + peopleMatches
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

struct VODCategoryContent: View, Equatable {
    let playlist: Playlist
    let items: [VODWithCategory]
    /// Build 88: NEW-chip membership, passed by the hosting detail
    /// views; empty = no chips (the default for other hosts).
    /// Build 96 (Movies #15): hosts now pass the FirstSeenStore
    /// set (see firstSeenNewMovieIds).
    var newMovieIds: Set<Int> = []

    /// Cheap signature compare so a parent re-render (e.g. `applyVODMetadata`'s
    /// @Published storm) doesn't force SwiftUI to re-process a 10k-item view — that
    /// scaled with catalog size and froze "All Movies" for seconds on return.
    /// Internal @State/@Query updates still invalidate normally, independent of this.
    static func == (lhs: VODCategoryContent, rhs: VODCategoryContent) -> Bool {
        lhs.playlist.id == rhs.playlist.id
            && lhs.items.count == rhs.items.count
            && lhs.items.first?.stream.id == rhs.items.first?.stream.id
            && lhs.items.last?.stream.id == rhs.items.last?.stream.id
            && lhs.newMovieIds == rhs.newMovieIds
    }

    @Environment(\.posterMetrics) private var posterMetrics
    @Query<WatchProgressMapRequest> private var progressMap: [String: Double]
    /// Build 96 (Movies #10): the watched store — observed so a
    /// mark-watched verdict anywhere re-renders this grid's card
    /// checks (the VODStreamCard pattern).
    @ObservedObject private var movieWatchStore = MovieWatchStore.shared

    @AppStorage(VODSortOption.storageKey) private var sortOption: VODSortOption = .defaultOrder
    @State private var showSortSheet = false
    /// Screen-local: file types are specific to the currently shown list, so this
    /// intentionally does not persist across screens.
    @State private var fileTypeFilter: Set<String> = []
    // Build 61 (B8, C1): advanced facet selection + the facet values
    // actually present in this list (built in recompute, off-main).
    @State private var facetSelection = CatalogFacetSelection()
    @State private var facetGenres: [String] = []
    @State private var facetYears: [Int] = []
    @State private var facetCountries: [String] = []
    @State private var facetHasRatings = false
    /// Sort/filter output, recomputed off the main thread on input changes so large
    /// lists (e.g. "All Movies") don't re-sort on every body pass (watch-progress ticks).
    @State private var displayItems: [VODWithCategory] = []
    /// Prebuilt play queue matching `displayItems`, so body passes don't re-map a
    /// large array on every render (critical for "All Movies" with 10k+ items).
    @State private var streamQueue: [DBVODStream] = []
    /// File types present in the full list, precomputed to keep the menu O(1) to build.
    @State private var fileTypes: [String] = []
    /// Number of cells currently rendered. Paginated so a 10k-item catalog doesn't
    /// build one giant ForEach (froze on first load and when scrolling to the end).
    @State private var visibleCount = Self.pageSize

    private static let pageSize = 90
    private static let gridTopID = "vodGridTop"

    // Fix round 1 (build 88): this custom init suppresses the
    // memberwise initializer, so `newMovieIds` must be accepted
    // here explicitly — the property, its `==` handling and the
    // body's NEW-chip lookup already existed; only the init had
    // not been extended, so both hosts' calls failed to compile.
    init(playlist: Playlist, items: [VODWithCategory], newMovieIds: Set<Int> = []) {
        self.playlist = playlist
        self.items = items
        self.newMovieIds = newMovieIds
        _progressMap = Query(WatchProgressMapRequest(playlistId: playlist.id, type: "vod"), in: \.appDatabase)
    }

    private var categoryGridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Cheap O(1) change signal for `items`; avoids O(n) array equality in `.task(id:)`
    /// on every update pass, which froze navigation on huge lists.
    private var itemsToken: Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        hasher.combine(items.first?.stream.id)
        hasher.combine(items.last?.stream.id)
        return hasher.finalize()
    }

    private var isFilterActive: Bool {
        sortOption != .defaultOrder || !fileTypeFilter.isEmpty || !facetSelection.isEmpty
    }

    /// Build 96 (P0-6): the one-tap filter reset the empty state
    /// offers — the same three assignments the sort/filter
    /// sheet's Clear performs.
    private func clearFilters() {
        sortOption = .defaultOrder
        fileTypeFilter.removeAll()
        facetSelection.clear()
    }

    private func recompute() async {
        let source = items
        let sort = sortOption
        let filter = fileTypeFilter
        let facets = facetSelection
        let (result, queue, types, facetValues) = await Task.detached(priority: .userInitiated) { () -> ([VODWithCategory], [DBVODStream], [String], (genres: [String], years: [Int], countries: [String])) in
            let facetFiltered = facets.apply(to: VODFileType.filter(source, selection: filter))
            let sorted = sort.apply(to: facetFiltered)
            // Options come from the full list so toggling one doesn't hide the others.
            return (sorted, sorted.map(\.stream), VODFileType.available(in: source),
                    CatalogFacets.vodFacets(in: source.map(\.stream)))
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
        streamQueue = queue
        fileTypes = types
        facetGenres = facetValues.genres
        facetYears = facetValues.years
        facetCountries = facetValues.countries
        facetHasRatings = items.contains {
            ContentRating.normalizedRating10(rating: $0.stream.rating, rating5Based: $0.stream.rating5Based) != nil
        }
        visibleCount = min(Self.pageSize, result.count)
        prefetch(result)
    }

    /// Build 95 (speed, grids): identity of the item 15 before
    /// the render end — its appearance pages in the next slice
    /// (the old enumerated `index >= visibleCount - 15` trigger).
    private var loadMoreThresholdId: String? {
        let index = visibleCount - 15
        guard index >= 0, index < displayItems.count else { return nil }
        return displayItems[index].stream.id
    }

    private func loadMore() {
        guard visibleCount < displayItems.count else { return }
        let pageStart = visibleCount
        visibleCount = min(visibleCount + Self.pageSize, displayItems.count)
        // Round 20 (R20-5): warm the page that is about to be
        // revealed — the old flow only ever prefetched the grid's
        // first 24 posters (at recompute), so every paged-in page
        // painted cold during fast scrolling.
        prefetch(displayItems, startingAt: pageStart)
    }

    /// Build 93 (C2#1): the bounded-enrichment trigger — the
    /// visible page's identity (playlist + page depth + the
    /// display set's edges). It changes exactly when the visible
    /// slice does. Enrichment completing does NOT change it (the
    /// store republication is swallowed by the cheap `==` above),
    /// so a finished page never re-triggers itself.
    private var enrichmentKey: String {
        "\(playlist.id.uuidString)#\(visibleCount)#\(displayItems.count)#\(displayItems.first?.stream.streamId ?? -1)#\(displayItems.last?.stream.streamId ?? -1)"
    }

    /// Build 93 (C2#1): bounded page enrichment. The list payloads
    /// carry NO genre/year/cast/country, so facets, year sort and
    /// people search stayed hollow for every movie whose detail
    /// page was never opened. When a page of this grid is
    /// displayed, its ALREADY-LOADED movies are enriched in the
    /// background via get_vod_info — bounded to the visible page
    /// (never a catalog-wide sweep), sequential (provider-
    /// friendly), cancellable, and persisted through the ONE
    /// shared mapping (VODInfoApplier) + the store's metadata
    /// application — the exact path the detail page's fetch uses.
    /// A movie another surface already enriched is skipped
    /// without a request (its fresh record is republished to the
    /// store instead); a failed fetch is skipped WITHOUT marking
    /// the record loaded, so a later page display may retry it.
    private func enrichVisiblePage() async {
        let targets = Array(displayItems.prefix(visibleCount)).map(\.stream)
        guard !targets.isEmpty else { return }
        let playlist = self.playlist
        let client = XtreamAPIClient(playlist: playlist)
        for target in targets {
            if Task.isCancelled { return }
            let stored = try? await AppDatabase.shared.read { db in
                try DBVODStream
                    .filter(Column("streamId") == target.streamId && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }
            guard let stored else { continue }
            if stored.metadataLoaded {
                await MainActor.run { PlaylistContentStore.shared.applyVODMetadata(stored) }
                continue
            }
            guard let response = try? await client.getVODInfo(vodId: target.streamId) else { continue }
            let saved = try? await AppDatabase.shared.write { db -> DBVODStream in
                var updated = stored
                updated.metadataLoaded = true
                VODInfoApplier.apply(response.info, to: &updated)
                try updated.update(db)
                return updated
            }
            if let saved {
                await MainActor.run { PlaylistContentStore.shared.applyVODMetadata(saved) }
            }
        }
    }

    var body: some View {
        Group {
            if displayItems.isEmpty {
                // Build 95 (coordinator, empty-states cross-note):
                // the shared designed empty state replaces the
                // hand-rolled gray glyph + text (it self-expands and
                // centers, like the Spacer stack did).
                // Build 96 (P0-6): a FILTERED-to-zero grid is not
                // an empty catalog — it says so and offers the
                // one-tap Clear (build 95 rendered the identical
                // dead end for both, with the reset buried in the
                // filter sheet).
                if isFilterActive {
                    EmptyStateView(
                        iconName: "film",
                        message: L("vod.empty.no_match_filters"),
                        actionTitle: L("filter.clear"),
                        action: { clearFilters() }
                    )
                } else {
                    EmptyStateView(iconName: "film", message: L("vod.empty.no_movie"))
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: categoryGridColumns, spacing: posterMetrics.gridRowSpacing) {
                            // Build 95 (speed, grids): prefix slice
                            // + identity page-in trigger — the old
                            // Array(prefix)+enumerated rebuilt two
                            // O(visibleCount) arrays on every body
                            // pass, and this view's body re-runs on
                            // every watch-progress @Query tick.
                            ForEach(displayItems.prefix(visibleCount).indices, id: \.self) { index in
                                let item = displayItems[index]
                                NavigationLink {
                                    MovieDetailView(playlist: playlist, movie: item.stream, queue: streamQueue)
                                } label: {
                                    // Build 95 (fix round 1): the
                                    // card arguments are bound to
                                    // locals first — the fully
                                    // inline form exceeded the type
                                    // checker's budget in this
                                    // nesting.
                                    let stream = item.stream
                                    let isNew = newMovieIds.contains(stream.streamId)
                                    let progress = progressMap[String(stream.streamId)]
                                    // Build 96 (Movies #10): the
                                    // watched verdict this grid
                                    // already holds the inputs for
                                    // (manual store + history
                                    // fraction) — the shared card
                                    // finally renders it.
                                    let watched = MovieWatched.isWatched(
                                        manual: movieWatchStore.manualVerdict(playlistId: playlist.id, streamId: stream.streamId),
                                        historyFraction: progress
                                    )
                                    moviePosterCard(
                                        stream,
                                        posterWidth: posterMetrics.categoryGridPosterWidth,
                                        posterHeight: posterMetrics.categoryGridPosterHeight,
                                        imageLoadProfile: .grid,
                                        isNew: isNew,
                                        watchProgress: progress,
                                        isWatched: watched
                                    )
                                }
                                .buttonStyle(.plain)
                                // Build 98 (A1): no card entrance
                                // in scrolling grids (see the tab
                                // search grid's note).
                                // Build 61 (B8, C2/J1): long-press —
                                // Watch Later + favorite groups.
                                // Build 93 (C2#3): + mark watched /
                                // unwatched (episode semantics).
                                .contextMenu {
                                    VODCardMenuItems(playlist: playlist, movie: item.stream)
                                    Divider()
                                    MovieWatchedMenuItems(
                                        playlist: playlist,
                                        movie: item.stream,
                                        historyFraction: progressMap[String(item.stream.streamId)]
                                    )
                                    // Build 96 (Movies #9): Download
                                    // joins the card menu — build 95
                                    // offered it only on the detail
                                    // page.
                                    MovieDownloadMenuItem(playlist: playlist, movie: item.stream)
                                }
                                // Build 92 (X3 F4): the same menu's flat
                                // handler as a VoiceOver action.
                                .vodCardAccessibilityActions(playlist: playlist, movie: item.stream)
                                // Load the next page while cells near the end scroll into view.
                                // Triggered from inside the lazy grid so onAppear is reliable.
                                .onAppear { if item.stream.id == loadMoreThresholdId { loadMore() } }
                            }
                        }
                        .padding(.horizontal, AppTheme.spacingScreenMargin)
                        .padding(.top, 8)
                        .id(Self.gridTopID)

                        if visibleCount < displayItems.count {
                            BrandedLoader(size: 28)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                        }
                    }
                    .onChange(of: sortOption) { _, _ in
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(Self.gridTopID, anchor: .top)
                        }
                    }
                    .onChange(of: fileTypeFilter) { _, _ in
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(Self.gridTopID, anchor: .top)
                        }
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
        .task(id: fileTypeFilter) { await recompute() }
        .task(id: facetSelection) { await recompute() }
        // Build 93 (C2#1): enrich the visible page in the
        // background (bounded, cancellable — see enrichVisiblePage).
        .task(id: enrichmentKey) { await enrichVisiblePage() }
        .cinematicBackground()
    }

    /// Build 61 (B8, C1): facet rows for the sort/filter sheet —
    /// genres, years, countries and rating floors, built ONLY from
    /// values present in this list (empty facet = no rows).
    /// Build 92 (a03 F2): the silent `prefix(12)` caps are GONE —
    /// a genre/year/country past the twelfth was unselectable
    /// while titles carrying it sat in the list. The sheet scrolls;
    /// every value present in the list is now offered.
    private var facetRows: [SortFilterSheet.Row] {
        var rows: [SortFilterSheet.Row] = []
        for genre in facetGenres {
            rows.append(SortFilterSheet.Row(
                id: "genre-\(genre)", title: genre,
                isSelected: facetSelection.genres.contains(genre)
            ) { toggleFacetGenre(genre) })
        }
        for year in facetYears {
            rows.append(SortFilterSheet.Row(
                id: "year-\(year)", title: String(year),
                isSelected: facetSelection.years.contains(year)
            ) { toggleFacetYear(year) })
        }
        for country in facetCountries {
            rows.append(SortFilterSheet.Row(
                id: "country-\(country)", title: country,
                isSelected: facetSelection.countries.contains(country)
            ) { toggleFacetCountry(country) })
        }
        if facetHasRatings {
            // Build 96 (Movies #19): a 6.0 floor joins 7/8/9 —
            // most catalogs actually separate at 6.
            for floor in [6.0, 7.0, 8.0, 9.0] {
                rows.append(SortFilterSheet.Row(
                    id: "rating-\(floor)", title: L("filter.rating_min_format", Int(floor)),
                    isSelected: facetSelection.minRating == floor
                ) { facetSelection.minRating = facetSelection.minRating == floor ? nil : floor })
            }
        }
        return rows
    }

    private func toggleFacetGenre(_ genre: String) {
        if facetSelection.genres.contains(genre) { facetSelection.genres.remove(genre) } else { facetSelection.genres.insert(genre) }
    }

    private func toggleFacetYear(_ year: Int) {
        if facetSelection.years.contains(year) { facetSelection.years.remove(year) } else { facetSelection.years.insert(year) }
    }

    private func toggleFacetCountry(_ country: String) {
        if facetSelection.countries.contains(country) { facetSelection.countries.remove(country) } else { facetSelection.countries.insert(country) }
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
                sortRows: VODSortOption.allCases.map { option in
                    SortFilterSheet.Row(
                        id: option.rawValue,
                        title: L(option.titleKey),
                        systemImage: option.systemImage,
                        isSelected: sortOption == option
                    ) { sortOption = option }
                },
                filterTitle: L("filter.title"),
                filterRows: (fileTypes.count > 1 ? fileTypes.map { ext in
                    SortFilterSheet.Row(
                        id: "type-\(ext)",
                        title: ext.uppercased(),
                        isSelected: fileTypeFilter.contains(ext)
                    ) { toggleFileType(ext) }
                } : []) + facetRows,
                // Round 14 (B1): Clear resets the SORT as well as the
                // file-type filter. B8: facets clear with them.
                onClearFilters: (sortOption == .defaultOrder && fileTypeFilter.isEmpty && facetSelection.isEmpty) ? nil : {
                    // Build 96 (P0-6): the shared reset — the
                    // empty state's Clear calls the same function.
                    clearFilters()
                }
            )
        }
    }

    private func toggleFileType(_ ext: String) {
        if fileTypeFilter.contains(ext) {
            fileTypeFilter.remove(ext)
        } else {
            fileTypeFilter.insert(ext)
        }
    }

    private func prefetch(_ list: [VODWithCategory], startingAt: Int = 0) {
        // Only a bounded slice is ever prefetched (start() caps to maxBatch); building URLs
        // for the whole 10k list first would be wasted O(n) work on the main thread.
        // Build 90 (RC5): resolve the same chain the grid cards
        // render (icon, then the stored backdrop — moviePosterCard)
        // instead of the icon field alone, so backdrop-only movies
        // are warmed too.
        let urls = list.dropFirst(startingAt).prefix(ListImagePrefetch.maxBatch)
            .compactMap { ArtworkURL.posterURL(from: $0.stream.streamIcon, displayWidth: posterMetrics.categoryGridPosterWidth) ?? ArtworkURL.posterURL(from: $0.stream.backdropPath, displayWidth: posterMetrics.categoryGridPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.categoryGridPosterWidth,
            height: posterMetrics.categoryGridPosterHeight,
            contentMode: .fill,
            loadProfile: .grid
        )
    }
}

// MARK: - All Movies (flat, sortable/filterable browse)

/// Flat grid of every movie across categories. Reuses `VODCategoryContent`, so it
/// inherits the sort menu and file-type filter for free.
struct AllVODView: View {
    let playlist: Playlist

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    /// Build 96 (Movies #15): observed so the NEW set tracks
    /// FirstSeen version bumps.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [VODWithCategory] = []

    var body: some View {
        // Build 96 (Movies #15): FirstSeen NEW set (see
        // VODCategoryDetailView's note).
        VODCategoryContent(playlist: playlist, items: displayItems, newMovieIds: firstSeenNewMovieIds(playlistId: playlist.id))
            .equatable()
            .navigationTitle(L("browse.all_movies"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.hidden, for: .tabBar)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: L("vod.search_placeholder"))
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
            .task(id: hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")) { await recompute() }
            .cinematicBackground()
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        let source = contentStore.vodStreams
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        // Everything (hidden-filter, search, relevance sort) runs off the main thread —
        // the catalog can be hundreds of thousands of rows, so even the hidden-filter
        // is too heavy to run on-main (it froze the "All" screen on open).
        let result = await Task.detached(priority: .userInitiated) {
            let base = source.filter { !hidden.contains($0.stream.categoryId ?? "") }
            if q.isEmpty { return base }
            let filtered = base.filter { CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0.stream.name) }
            let titleMatches = CatalogTextSearch.sortVODByRelevance(filtered, search: q)
            // Build 93 (C2#4): people matches (stored cast/director)
            // appended after the title matches, deduped by streamId
            // — the global search rule.
            let titleIds = Set(titleMatches.map(\.stream.streamId))
            let peopleMatches = base.filter {
                !titleIds.contains($0.stream.streamId) && VODPeopleMatch.matches($0.stream, query: q)
            }
            return titleMatches + peopleMatches
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result
    }
}

// MARK: - VOD Player Shell

/// The player opened from the movie list; it provides prev/next movie support in the same queue as the source.
struct VODPlayerShell: View {
    let playlist: Playlist
    let queue: [DBVODStream]
    var onNavigateToDetail: ((String, String) -> Void)? = nil
    private let initialMovie: DBVODStream
    private let initialResumeMs: Int?

    @State private var currentMovie: DBVODStream
    @State private var resumeMs: Int?
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Environment(\.playerOverlayPresentationID) private var overlayPresentationID

    init(
        playlist: Playlist,
        queue: [DBVODStream],
        initialMovie: DBVODStream,
        initialResumeMs: Int?,
        onNavigateToDetail: ((String, String) -> Void)? = nil
    ) {
        self.playlist = playlist
        self.queue = queue
        self.onNavigateToDetail = onNavigateToDetail
        self.initialMovie = initialMovie
        self.initialResumeMs = initialResumeMs
        _currentMovie = State(initialValue: initialMovie)
        _resumeMs = State(initialValue: initialResumeMs)
    }

    private var currentIndex: Int? {
        queue.firstIndex(where: { $0.streamId == currentMovie.streamId })
    }

    /// Build 95 (typo): the ONE Movies metadata format —
    /// year (year-only, never the raw release-date string)
    /// • genre, the surface's " • " separator; the year is
    /// omitted when the title already carries it in
    /// parentheses, as on the poster cards.
    /// Build 95 (fix round 1): computed OUTSIDE the body —
    /// the in-body statement block pushed the body's type
    /// check over budget.
    private var playerSubtitle: String? {
        var subtitleParts: [String] = []
        if let year = DetailFormatting.year(from: currentMovie.releaseDate),
           !currentMovie.name.contains("(\(year))") {
            subtitleParts.append(year)
        }
        if let genre = currentMovie.genre?.split(separator: ",").first {
            let g = genre.trimmingCharacters(in: .whitespaces)
            if !g.isEmpty { subtitleParts.append(g) }
        }
        return subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " • ")
    }

    var body: some View {
        if let url = PlaybackURLBuilder(playlist: playlist).movieURL(
            streamId: currentMovie.streamId,
            containerExtension: currentMovie.containerExtension
        ) {
            PlayerView(
                url: url,
                title: currentMovie.name,
                subtitle: playerSubtitle,
                artworkURL: currentMovie.streamIcon.flatMap { ArtworkURL.url(from: $0) },
                isLiveStream: false,
                playlistId: playlist.id,
                streamId: String(currentMovie.streamId),
                type: "vod",
                resumeTimeMs: resumeMs,
                containerExtension: currentMovie.containerExtension,
                // Build 61 (B10, G2): playlist User-Agent to the engine load path.
                userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                // Build 61 (FA, F-2/G2): custom headers alongside the UA.
                customHeaders: playlist.customHeaders,
                canGoToPreviousChannel: (currentIndex ?? 0) > 0,
                canGoToNextChannel: {
                    guard let idx = currentIndex else { return false }
                    return idx < queue.count - 1
                }(),
                onPreviousChannel: { jump(by: -1) },
                onNextChannel: { jump(by: 1) },
                onNavigateToDetail: onNavigateToDetail
            )
            .onChange(of: overlayPresentationID) { _, _ in
                applyInitialSelectionIfNeeded()
            }
        } else {
            // Build 80 (item 13, F1 — build-68 faulthunt): when the
            // URL build fails, the pre-fix shell rendered NOTHING —
            // a silent empty overlay behind a dead "Watch Now" tap.
            // Now the shell shows the app's standard playback-failure
            // message with a dismiss that closes the overlay, the
            // same honesty the series path's alert provides.
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(AppTheme.accent)
                Text(L("playback.error.failed_to_start"))
                    .font(AppTheme.fontCardTitle)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Button(L("common.ok")) { playerOverlay.dismiss() }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.accent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
        }
    }

    private func applyInitialSelectionIfNeeded() {
        guard currentMovie.streamId != initialMovie.streamId
                || resumeMs != initialResumeMs else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            currentMovie = initialMovie
            resumeMs = initialResumeMs
        }
    }

    private func jump(by offset: Int) {
        guard let idx = currentIndex else { return }
        let newIdx = idx + offset
        guard newIdx >= 0, newIdx < queue.count else { return }
        let movie = queue[newIdx]
        Task {
            let history = try? await AppDatabase.shared.read { db in
                try DBWatchHistory
                    .filter(
                        Column("streamId") == String(movie.streamId)
                            && Column("playlistId") == playlist.id
                            && Column("type") == "vod"
                    )
                    .fetchOne(db)
            }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                currentMovie = movie
                resumeMs = history?.lastTimeMs
            }
        }
    }
}

// MARK: - Featured movie hero (round 14, B7)

/// The Movies tab's featured hero: the featured movie's real
/// backdrop (poster fallback), gradient, title, real year + gold
/// normalized rating, and Play / Details actions.
struct MovieFeaturedHero: View {
    let playlist: Playlist
    let movie: DBVODStream
    /// Build 92 (a03): the hosting tab's container width (tracked
    /// by VODView's `.onGeometryChange`) — the card sizes from the
    /// CONTAINER, capped at the same 560 pt the Live/Home heroes
    /// use, never from `UIScreen.main` (the old read hard-fit one
    /// phone and never adapted to Split View / Stage Manager /
    /// rotation).
    let containerWidth: CGFloat
    let onDetails: () -> Void
    let onPlay: () -> Void

    // Build 87 (item 16, owner-picked design 4): the Movies
    // tab hero is the design-4 poster card — the tab features
    // ONE item, so the card renders centered with no peek
    // neighbours (there is nothing to peek). HeroPosterCard
    // owns the art chain (backdrop → poster on failure → the
    // designed title card), the centered title/star/meta
    // block and the Play/Details actions; this composition
    // keeps the existing wiring (the same onPlay/onDetails
    // the wide hero ran) and the real rating/meta only.

    /// Build 95 (typo): the ONE Movies metadata order — year •
    /// genre • duration — matching the hero's approved line
    /// (rating, rendered separately by HeroPosterCard, leads it:
    /// "★ 4.8 • 2025 • Action/Sci-Fi • 2h 14m"). The year is
    /// omitted when the title already carries it in parentheses,
    /// and a bare minute-count duration renders in the localized
    /// "2h 20m" form (DetailFormatting.seriesRuntime) instead of
    /// the raw provider string.
    private var metaLine: String? {
        var parts: [String] = []
        if let year = DetailFormatting.year(from: movie.releaseDate),
           !movie.name.contains("(\(year))") {
            parts.append(year)
        }
        if let genre = movie.genre?.split(separator: ",").first {
            let g = genre.trimmingCharacters(in: .whitespaces)
            if !g.isEmpty { parts.append(g) }
        }
        if let duration = DetailFormatting.seriesRuntime(movie.duration) {
            parts.append(duration)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    var body: some View {
        HeroPosterCard(
            // Build 96 (Movies #4): display-cleaned hero title.
            title: CatalogDisplayTitle.cleaned(movie.name),
            backdropURL: movie.backdropPath.flatMap { ArtworkURL.backdropURL(from: $0) },
            posterURL: movie.streamIcon.flatMap { ArtworkURL.posterURL(from: $0) },
            ratingText: ContentRating.normalizedDisplayText(rating: movie.rating, rating5Based: movie.rating5Based),
            metaLine: metaLine,
            iconName: "film",
            width: min(max(containerWidth - 32, 0) * 0.78, 560),
            onPlay: onPlay,
            onDetails: onDetails
        )
        .frame(maxWidth: .infinity)
        // Build 95 (beauty): wrapper breathing room only — the
        // hero card itself is HeroPosterCard (another worker's
        // file) and is untouched here.
        .padding(.top, 8)
        .padding(.bottom, 12)
    }
}

// MARK: - Watchlist shelf + view (round 15, C7)

struct WatchlistShelf: View, Equatable {
    let playlist: Playlist
    let items: [DBVODStream]
    /// Build 88: NEW-chip membership (the tab's newest-added slice).
    var newMovieIds: Set<Int> = []
    /// Build 90 (RC2a): window batches started by this shelf,
    /// retracted on disappear (see VODCategoryShelfRow).
    @State private var windowPrefetchURLs: [URL] = []

    static func == (lhs: WatchlistShelf, rhs: WatchlistShelf) -> Bool {
        lhs.playlist.id == rhs.playlist.id && lhs.items == rhs.items
            && lhs.newMovieIds == rhs.newMovieIds
    }

    @Environment(\.posterMetrics) private var posterMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CinematicSectionHeader(title: L("watchlist.title")) {
                // Build 95 (W4): the destination gets the shelf's
                // NEW-chip membership, so a movie carries the same
                // badge on the shelf and on its "See all" page.
                WatchlistView(playlist: playlist, shelfNewMovieIds: newMovieIds)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, movie in
                        NavigationLink {
                            MovieDetailView(playlist: playlist, movie: movie, queue: items)
                        } label: {
                            moviePosterCard(
                                movie,
                                posterWidth: posterMetrics.shelfPosterWidth,
                                posterHeight: posterMetrics.shelfPosterHeight,
                                imageLoadProfile: .shelf,
                                isNew: newMovieIds.contains(movie.streamId)
                            )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        // Build 96 (Movies #9): card actions (see
                        // the tab search grid's note).
                        .contextMenu {
                            VODCardMenuItems(playlist: playlist, movie: movie)
                            Divider()
                            MovieWatchedMenuItems(playlist: playlist, movie: movie)
                            MovieDownloadMenuItem(playlist: playlist, movie: movie)
                        }
                        .vodCardAccessibilityActions(playlist: playlist, movie: movie)
                        // Build 90: warm the posters just ahead
                        // of the visible cell, as the category
                        // shelves do (this shelf never prefetched
                        // at all — every card cold-loaded).
                        .onAppear {
                            prefetchWindow(after: index)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: posterMetrics.shelfRowTotalHeight)
            .shelfEdgeFade()
            .onAppear {
                prefetchIcons()
            }
            .onDisappear {
                stopPrefetchIcons()
            }
        }
        .padding(.vertical, 10)
    }

    /// Build 90: head + window prefetch for this shelf, resolving
    /// the same artwork chain its cards render (moviePosterCard:
    /// icon, then the stored backdrop) at the shelf's own size.
    private func prefetchIcons() {
        let urls = items.prefix(VODCategoryShelf.prefetchHeadCount)
            .compactMap { ArtworkURL.posterURL(from: $0.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.shelfPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func prefetchWindow(after index: Int) {
        let start = index + 1
        guard start < items.count else { return }
        let urls = items[start..<min(start + ListImagePrefetch.scrollWindow, items.count)]
            .compactMap { ArtworkURL.posterURL(from: $0.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.shelfPosterWidth) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
        for url in urls where !windowPrefetchURLs.contains(url) {
            windowPrefetchURLs.append(url)
        }
    }

    private func stopPrefetchIcons() {
        let urls = items.prefix(VODCategoryShelf.prefetchHeadCount)
            .compactMap { ArtworkURL.posterURL(from: $0.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) ?? ArtworkURL.posterURL(from: $0.backdropPath, displayWidth: posterMetrics.shelfPosterWidth) }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
        let windows = windowPrefetchURLs
        windowPrefetchURLs = []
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
}

/// The Watchlist's own list surface: every bookmarked movie for this
/// playlist, resolved against the loaded catalog.
struct WatchlistView: View {
    let playlist: Playlist
    /// Build 95 (W4): the hosting shelf's NEW-chip membership
    /// when opened from the Watchlist shelf (nil = the store's
    /// newest slice, as before).
    var shelfNewMovieIds: Set<Int>? = nil

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var watchlistStore = WatchlistStore.shared
    /// Build 96 (Movies #15): observed so the NEW set tracks
    /// FirstSeen version bumps.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @Environment(\.posterMetrics) private var posterMetrics

    private var movies: [DBVODStream] {
        let ids = watchlistStore.movieIds(playlistId: playlist.id)
        guard !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        var found: [Int: DBVODStream] = [:]
        for item in contentStore.vodStreams where wanted.contains(item.stream.streamId) {
            found[item.stream.streamId] = item.stream
        }
        return ids.compactMap { found[$0] }
    }

    /// Build 61 (B8, R6): watch-later entries whose catalog record
    /// has vanished — kept, rendered from their add-time snapshot,
    /// marked unavailable, removable. Never silently dropped.
    private var unavailableEntries: [(id: Int, title: String, imageURL: String?)] {
        let ids = watchlistStore.movieIds(playlistId: playlist.id)
        let available = Set(movies.map(\.streamId))
        let snapshots = watchlistStore.snapshots(playlistId: playlist.id)
        return ids.filter { !available.contains($0) }.map { id in
            let snap = snapshots["vod:\(id)"]
            return (id, snap?.first ?? L("groups.unavailable"), snap?.last.flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Build 90 (RC6): the NEW-chip membership set, built ONCE
    /// per body pass — the grid cells used to rebuild this Set
    /// from the store's array inside every cell's label closure.
    /// Build 95 (W4): the hosting shelf's set when one was passed.
    /// Build 96 (Movies #15): the fallback is the FirstSeenStore
    /// set, not the store's newest-60 slice.
    private var newestMovieIdSet: Set<Int> {
        shelfNewMovieIds ?? firstSeenNewMovieIds(playlistId: playlist.id)
    }

    var body: some View {
        Group {
            if movies.isEmpty && unavailableEntries.isEmpty {
                EmptyStateView(iconName: "bookmark", message: L("watchlist.empty"))
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        ForEach(movies) { movie in
                            NavigationLink {
                                MovieDetailView(playlist: playlist, movie: movie, queue: movies)
                            } label: {
                                moviePosterCard(
                                    movie,
                                    posterWidth: posterMetrics.categoryGridPosterWidth,
                                    posterHeight: posterMetrics.categoryGridPosterHeight,
                                    imageLoadProfile: .grid,
                                    isNew: newestMovieIdSet.contains(movie.streamId)
                                )
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            // Build 96 (Movies #9): card actions
                            // (see the tab search grid's note).
                            .contextMenu {
                                VODCardMenuItems(playlist: playlist, movie: movie)
                                Divider()
                                MovieWatchedMenuItems(playlist: playlist, movie: movie)
                                MovieDownloadMenuItem(playlist: playlist, movie: movie)
                            }
                            .vodCardAccessibilityActions(playlist: playlist, movie: movie)
                        }
                    }
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, 8)

                    // Build 61 (B8, R6): unavailable entries stay.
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
                                        iconName: "film"
                                    )
                                    Text(entry.title)
                                        .font(AppTheme.fontCardTitle)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.8)
                                    Spacer(minLength: 8)
                                    Button(role: .destructive) {
                                        watchlistStore.toggle(playlistId: playlist.id, streamId: entry.id)
                                    } label: {
                                        Image(systemName: "minus.circle")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(PressOpacityButtonStyle())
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

// MARK: - Franchise collections (round 15, C7)

/// One franchise collection (round 15, C7): ≥2 catalog movies whose
/// titles share a normalized base.
struct FranchiseGroup: Identifiable, Equatable {
    let base: String
    let title: String
    let movies: [DBVODStream]
    var id: String { base }
}

struct MovieCollectionsShelf: View, Equatable {
    let playlist: Playlist
    let groups: [FranchiseGroup]

    static func == (lhs: MovieCollectionsShelf, rhs: MovieCollectionsShelf) -> Bool {
        lhs.playlist.id == rhs.playlist.id
            && lhs.groups.map(\.base) == rhs.groups.map(\.base)
            && lhs.groups.map(\.movies.count) == rhs.groups.map(\.movies.count)
    }

    @Environment(\.posterMetrics) private var posterMetrics

    /// Build 82 (item 6): the first group member whose stored
    /// poster URL is usable — the collection's best available
    /// artwork from its own items (the pattern the ranked rails
    /// already use for their representative pick).
    /// Build 89 (item 7): if NO member's icon parses, fall back
    /// to the first member backdrop that does — the same second
    /// field the poster cards use; the card only reaches its
    /// designed title card when the whole group carries no
    /// usable artwork in either field.
    private func collectionArtworkURL(_ group: FranchiseGroup) -> URL? {
        for movie in group.movies {
            if let url = ArtworkURL.posterURL(from: movie.streamIcon, displayWidth: posterMetrics.shelfPosterWidth) { return url }
        }
        for movie in group.movies {
            if let url = ArtworkURL.posterURL(from: movie.backdropPath, displayWidth: posterMetrics.shelfPosterWidth) { return url }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // No "see all" — the shelf IS the collections surface;
            // each card opens its collection grid.
            // Build 95 (W4): the header now speaks the ONE shelf
            // language every other Movies shelf uses — the
            // CinematicSectionHeader title treatment (small-caps
            // accent title, same font token) — instead of the
            // detail pages' accent-bar header it previously copied.
            // Still no "See all" link: there is no collections
            // list page to open.
            Text("• \(L("home.collections").uppercased()) •")
                .font(AppFont.font(.subheadline, weight: .bold))
                .foregroundStyle(AppTheme.accent)
                .lineLimit(1)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                    ForEach(groups) { group in
                        NavigationLink {
                            MovieCollectionView(playlist: playlist, title: group.title, movies: group.movies)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomTrailing) {
                                    CachedImage(
                                        // Build 82 (item 6): the
                                        // group's first USABLE
                                        // poster, not blindly its
                                        // first movie's — when the
                                        // first entry's icon is
                                        // empty/unusable the card
                                        // used to strand on the
                                        // film placeholder even
                                        // though sibling entries in
                                        // the same collection carry
                                        // real posters (the
                                        // owner's "WWE RAW"
                                        // collection card). And
                                        // the designed title card
                                        // (build 81 item 5c) is
                                        // passed the group title —
                                        // this call site never
                                        // passed `title:` at all.
                                        url: collectionArtworkURL(group),
                                        width: posterMetrics.shelfPosterWidth,
                                        height: posterMetrics.shelfPosterHeight,
                                        contentMode: .fill,
                                        iconName: "film",
                                        loadProfile: .shelf,
                                        // Build 96 (Movies #4):
                                        // cleaned display title.
                                        title: CatalogDisplayTitle.cleaned(group.title)
                                    )
                                    // Build 96 (P0-5): the badge
                                    // carries its unit — build 95's
                                    // bare number read as a rank or
                                    // a year, not a movie count.
                                    Text(L("vod.collection_movies_count", CatalogCountFormatter.string(group.movies.count)))
                                        .font(AppTheme.fontBadge)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(Color.black.opacity(0.68)))
                                        .padding(6)
                                }
                                Text(CatalogDisplayTitle.cleaned(group.title))
                                    .font(AppTheme.fontCardTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.8)
                                    .multilineTextAlignment(.leading)
                                    .frame(width: posterMetrics.shelfPosterWidth, alignment: .leading)
                            }
                        }
                        .buttonStyle(PressScaleButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            .shelfEdgeFade()
            .onAppear { prefetchArtwork() }
            .onDisappear { stopPrefetchArtwork() }
        }
        .padding(.vertical, 10)
    }

    /// Build 90: the collection cards render through
    /// `collectionArtworkURL` at shelf size — warm those exact
    /// requests (the shelf never prefetched; ≤10 groups, so one
    /// bounded batch covers the whole shelf).
    private func prefetchArtwork() {
        let urls = groups.compactMap { collectionArtworkURL($0) }
        ListImagePrefetch.start(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }

    private func stopPrefetchArtwork() {
        let urls = groups.compactMap { collectionArtworkURL($0) }
        ListImagePrefetch.stop(
            urls: urls,
            width: posterMetrics.shelfPosterWidth,
            height: posterMetrics.shelfPosterHeight,
            contentMode: .fill,
            loadProfile: .shelf
        )
    }
}

/// One franchise collection: its movies in release order.
struct MovieCollectionView: View {
    let playlist: Playlist
    let title: String
    let movies: [DBVODStream]

    /// Build 96 (Movies #15): observed only for the NEW-chip
    /// membership (the FirstSeenStore set) on the shared poster
    /// cards.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @Environment(\.posterMetrics) private var posterMetrics

    /// Build 90 (RC6): built once per body pass, not per cell.
    /// Build 96 (Movies #15): FirstSeen membership (see
    /// WatchlistView's note).
    private var newestMovieIdSet: Set<Int> {
        _ = firstSeenStore.version
        return firstSeenNewMovieIds(playlistId: playlist.id)
    }

    /// Build 96 (Movies #18): the header line — the group's own
    /// count plus its release-year span, both from the members'
    /// own records; the span is omitted when no member carries a
    /// parseable year.
    private var headerLine: String {
        var parts = [L("home.count_movies", CatalogCountFormatter.string(movies.count))]
        let years = movies.compactMap { DetailFormatting.releaseYear(from: $0.releaseDate) }
        if let lo = years.min(), let hi = years.max() {
            parts.append(lo == hi ? String(lo) : "\(lo)–\(hi)")
        }
        return parts.joined(separator: " • ")
    }

    var body: some View {
        // Build 96 (Movies #18): the page renders through the
        // shared CatalogGridView — build 95's bare grid had no
        // search and no count, unusable at the old groups' 279
        // items. The grid supplies in-page search + "N of N";
        // the header line above it carries the count + year span.
        VStack(spacing: 0) {
            HStack {
                Text(headerLine)
                    .font(AppTheme.fontCardTitle)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.top, 4)

            CatalogGridView(
                title: CatalogDisplayTitle.cleaned(title),
                items: movies,
                searchPlaceholder: L("vod.search_placeholder"),
                itemTitle: { $0.name },
                itemArtworkURL: { ArtworkURL.url(from: $0.streamIcon) ?? ArtworkURL.url(from: $0.backdropPath) },
                prefetchKeyPrefix: "catalog-collection-movies"
            ) { movie in
                NavigationLink {
                    MovieDetailView(playlist: playlist, movie: movie, queue: movies)
                } label: {
                    moviePosterCard(
                        movie,
                        posterWidth: posterMetrics.categoryGridPosterWidth,
                        posterHeight: posterMetrics.categoryGridPosterHeight,
                        imageLoadProfile: .grid,
                        isNew: newestMovieIdSet.contains(movie.streamId)
                    )
                }
                .buttonStyle(PressScaleButtonStyle())
                // Build 96 (Movies #9): card actions (see the tab
                // search grid's note).
                .contextMenu {
                    VODCardMenuItems(playlist: playlist, movie: movie)
                    Divider()
                    MovieWatchedMenuItems(playlist: playlist, movie: movie)
                    MovieDownloadMenuItem(playlist: playlist, movie: movie)
                }
                .vodCardAccessibilityActions(playlist: playlist, movie: movie)
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
    }
}

// MARK: - Genre / decade browse grid (round 14 B7 + round 15 C7)

/// The Movies browse grid behind Top Movies "See all" and the detail
/// pages' genre chips: chips of the catalog's REAL top genres, decade
/// chips with REAL counts, and a sort menu (rating / newest / release
/// year / name). Everything derives from the loaded catalog; the grid
/// paginates like VODCategoryContent.
// MARK: - Genre facet canonicalization (build 98, B)

/// Build 98 (B): the genre browser's facet keys. Provider genre
/// strings arrive verbatim ("Comedy", "كوميديا", " comedy ") and
/// were used as facet keys directly, so one genre appeared as
/// several chips — one per language/spelling. The table below is
/// the whole canonical vocabulary: the common genres in the two
/// languages this provider's catalogs actually use. A raw genre
/// maps to its canonical key; anything unmapped passes through
/// as its own facet (trimmed, case-folded) — nothing is ever
/// dropped. Display names render in the app's UI language
/// (Arabic names under an Arabic UI, English otherwise).
private enum GenreFacetCanon {
    private struct Entry {
        let key: String
        let en: String
        let ar: String
        let aliases: [String]
    }

    private static let entries: [Entry] = [
        Entry(key: "comedy", en: "Comedy", ar: "كوميديا", aliases: ["comedy", "كوميديا", "كوميدي", "كوميدية"]),
        Entry(key: "action", en: "Action", ar: "أكشن", aliases: ["action", "أكشن", "اكشن", "حركة"]),
        Entry(key: "drama", en: "Drama", ar: "دراما", aliases: ["drama", "دراما"]),
        Entry(key: "horror", en: "Horror", ar: "رعب", aliases: ["horror", "رعب"]),
        Entry(key: "romance", en: "Romance", ar: "رومانسي", aliases: ["romance", "رومانسي", "رومانسية", "رومانسى"]),
        Entry(key: "thriller", en: "Thriller", ar: "إثارة", aliases: ["thriller", "إثارة", "اثارة", "تشويق"]),
        Entry(key: "family", en: "Family", ar: "عائلي", aliases: ["family", "عائلي", "عائلية", "عائلى"]),
        Entry(key: "adventure", en: "Adventure", ar: "مغامرة", aliases: ["adventure", "مغامرة", "مغامرات"]),
        Entry(key: "crime", en: "Crime", ar: "جريمة", aliases: ["crime", "جريمة"]),
        Entry(key: "mystery", en: "Mystery", ar: "غموض", aliases: ["mystery", "غموض"]),
        Entry(key: "music", en: "Music", ar: "موسيقى", aliases: ["music", "موسيقى", "موسيقي", "موسيقية"]),
    ]

    private static let aliasToKey: [String: String] = {
        var map: [String: String] = [:]
        for entry in entries {
            for alias in entry.aliases { map[alias] = entry.key }
        }
        return map
    }()

    private static let byKey: [String: Entry] = {
        Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0) })
    }()

    /// The facet key for one raw provider genre string.
    static func key(for rawGenre: String) -> String {
        let folded = rawGenre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let canonical = aliasToKey[folded] { return "c:" + canonical }
        return "r:" + folded
    }

    /// The chip label for a facet key: the canonical name in the
    /// UI language for mapped genres; the first-seen raw string
    /// for unmapped ones.
    static func displayName(for key: String, rawFallback: String?) -> String {
        if key.hasPrefix("c:"), let entry = byKey[String(key.dropFirst(2))] {
            let isArabic = AppTheme.appLocale.language.languageCode?.identifier == "ar"
            return isArabic ? entry.ar : entry.en
        }
        return rawFallback ?? String(key.dropFirst(2))
    }
}

struct MovieGenreGridView: View {
    let playlist: Playlist
    var initialGenre: String? = nil

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    /// Build 96 (Movies #15): observed so the NEW set tracks
    /// FirstSeen version bumps.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @Environment(\.posterMetrics) private var posterMetrics

    /// Build 98 (B): the selected facet is a CANONICAL key
    /// (GenreFacetCanon), not a raw provider string.
    @State private var selectedGenre: String?
    @State private var selectedDecade: Int?
    @State private var sortMode: SortMode = .rating
    @State private var displayItems: [DBVODStream] = []
    @State private var genreCounts: [(key: String, name: String, count: Int)] = []
    @State private var decadeCounts: [(decade: Int, count: Int)] = []
    @State private var visibleCount = 90
    private static let pageSize = 90
    /// Build 98 (B): the first settled recompute has landed —
    /// before it, the page shows its loading state, never the
    /// empty state (build 97 flashed "No search results." on
    /// every entry, before the first pass could land).
    @State private var hasSettled = false
    /// Build 98 (B): the facet snapshot — the catalog slice this
    /// page visit browses. Captured from the store by the first
    /// recompute that runs over the fully-loaded catalog;
    /// enrichment republishing the store mid-browse can no
    /// longer move counts or membership under the user (the
    /// build-97 recordings show both changing between visits
    /// and within one visit). Filter/sort changes recompute
    /// FROM the snapshot; leaving the page releases it.
    @State private var facetSnapshot: [VODWithCategory]?

    enum SortMode: String, CaseIterable {
        case rating, newest, releaseYear, name

        var titleKey: String {
            switch self {
            case .rating: return "sort.rating_desc"
            case .newest: return "sort.recently_added"
            case .releaseYear: return "sort.release_year"
            case .name: return "sort.name_asc"
            }
        }
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Build 90 (RC6): built once per body pass, not per cell.
    /// Build 96 (Movies #15): FirstSeen membership (see
    /// WatchlistView's note).
    private var newestMovieIdSet: Set<Int> {
        _ = firstSeenStore.version
        return firstSeenNewMovieIds(playlistId: playlist.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            grid
        }
        // Build 96 (Movies #16): this page's own honest title —
        // build 95 borrowed "Top Movies" for a whole-catalog
        // genre browser. Build 98 (B): the title is the selected
        // facet's DISPLAY name (the selection itself is a
        // canonical key now).
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
        .onAppear {
            if selectedGenre == nil, let initialGenre {
                selectedGenre = GenreFacetCanon.key(for: initialGenre)
            }
        }
        // Build 99 (speed): one token task instead of five
        // separate `.task(id:)` recompute triggers (see
        // GenreGridRecomputeToken) — one pass per actual change.
        .task(id: genreGridToken) { await recompute() }
        // Build 96 (Movies #6): the same bounded visible-page
        // enrichment VODCategoryContent runs (see
        // enrichVisiblePage below).
        .task(id: enrichmentKey) { await enrichVisiblePage() }
    }

    /// Build 99 (speed): the single recompute token (see
    /// GenreGridRecomputeToken at the top of this file).
    private var genreGridToken: GenreGridRecomputeToken {
        GenreGridRecomputeToken(
            loaded: contentStore.streamsLoaded,
            genre: selectedGenre,
            decade: selectedDecade,
            sort: sortMode,
            hidden: hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        )
    }

    /// Build 96 (Movies #6): the enrichment trigger — the visible
    /// page's identity, exactly VODCategoryContent's rule.
    private var enrichmentKey: String {
        "\(playlist.id.uuidString)#\(visibleCount)#\(displayItems.count)#\(displayItems.first?.streamId ?? -1)#\(displayItems.last?.streamId ?? -1)"
    }

    /// Build 96 (Movies #6): bounded page enrichment, the
    /// VODCategoryContent path verbatim in behaviour — build 95
    /// wired `get_vod_info` enrichment into exactly ONE grid, so
    /// this dedicated genre browser's chips, decade counts and
    /// rating/year sorts were computed from whatever metadata
    /// earlier page visits happened to load; on a fresh install
    /// its genre row could sit near-empty over a catalog of
    /// thousands. Same bounds: visible page only, sequential,
    /// cancellable, persisted through the ONE shared mapping
    /// (VODInfoApplier) + the store's metadata application.
    private func enrichVisiblePage() async {
        let targets = Array(displayItems.prefix(visibleCount))
        guard !targets.isEmpty else { return }
        let playlist = self.playlist
        let client = XtreamAPIClient(playlist: playlist)
        for target in targets {
            if Task.isCancelled { return }
            let stored = try? await AppDatabase.shared.read { db in
                try DBVODStream
                    .filter(Column("streamId") == target.streamId && Column("playlistId") == playlist.id)
                    .fetchOne(db)
            }
            guard let stored else { continue }
            if stored.metadataLoaded {
                await MainActor.run { PlaylistContentStore.shared.applyVODMetadata(stored) }
                continue
            }
            guard let response = try? await client.getVODInfo(vodId: target.streamId) else { continue }
            let saved = try? await AppDatabase.shared.write { db -> DBVODStream in
                var updated = stored
                updated.metadataLoaded = true
                VODInfoApplier.apply(response.info, to: &updated)
                try updated.update(db)
                return updated
            }
            if let saved {
                await MainActor.run { PlaylistContentStore.shared.applyVODMetadata(saved) }
            }
        }
    }

    /// Build 98 (B): the navigation title — the selected facet's
    /// display name, or the page's own title with no selection.
    private var navigationTitleText: String {
        guard let selectedGenre else { return L("vod.browse_by_genre") }
        if let facet = genreCounts.first(where: { $0.key == selectedGenre }) {
            return facet.name
        }
        return GenreFacetCanon.displayName(for: selectedGenre, rawFallback: initialGenre)
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !genreCounts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        genreChip(nil, display: L("home.chip_all"), count: nil)
                        ForEach(genreCounts, id: \.key) { entry in
                            genreChip(entry.key, display: entry.name, count: entry.count)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            if !decadeCounts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(decadeCounts, id: \.decade) { entry in
                            Button {
                                selectedDecade = selectedDecade == entry.decade ? nil : entry.decade
                            } label: {
                                // Build 95 (W9): aligned to the ONE
                                // chip treatment (PillChipButton
                                // metrics) — subheadline, 14/7
                                // insets, press-scale + chipSwap.
                                // Same text, same toggle action.
                                // Build 97: the decade goes in as a
                                // STRING — as a number, NSString's
                                // locale formatting grouped it
                                // ("2,020s" on the owner's phone).
                                Text(L("browse.decade_format", String(entry.decade), CatalogCountFormatter.string(entry.count)))
                                    .font(.subheadline)
                                    .fontWeight(selectedDecade == entry.decade ? .semibold : .regular)
                                    .foregroundStyle(selectedDecade == entry.decade ? Color.white : Color.primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(selectedDecade == entry.decade ? AppTheme.accent : AppTheme.elevated))
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            // Build 95 (FX-APP W5): the decade chip's
                            // selection swap springs on the shared
                            // chipSwap token (the PillChipButton
                            // pattern) instead of snapping.
                            .animation(Motion.animate(Motion.chipSwap), value: selectedDecade == entry.decade)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            HStack {
                Spacer()
                Menu {
                    ForEach(SortMode.allCases, id: \.self) { mode in
                        Button {
                            sortMode = mode
                        } label: {
                            if sortMode == mode {
                                Label(L(mode.titleKey), systemImage: "checkmark")
                            } else {
                                Text(L(mode.titleKey))
                            }
                        }
                    }
                } label: {
                    // Build 95 (W9): the stock menu-picker label
                    // (bare accent text) becomes a glass chip in
                    // the app's chip language — elevated capsule,
                    // accent glyph, primary title. The Menu, its
                    // options, order and checkmark are unchanged.
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.arrow.down")
                            .foregroundStyle(AppTheme.accent)
                        Text(L(sortMode.titleKey))
                            .foregroundStyle(.primary)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(AppTheme.elevated))
                }
                .accessibilityLabel(L("sort.title"))
            }
            .padding(.horizontal, 16)
        }
        .padding(.vertical, 8)
    }

    private func genreChip(_ key: String?, display: String, count: Int?) -> some View {
        let isSelected = selectedGenre == key
        return Button {
            // Build 98 (B): picking a genre (or All) clears the
            // decade — build 97 left a persistent decade ANDed
            // invisibly under every genre, its chip lit alongside
            // each new selection.
            selectedGenre = key
            selectedDecade = nil
        } label: {
            // Build 95 (W9): aligned to the ONE chip treatment
            // (PillChipButton metrics) — subheadline, 14/7
            // insets, press-scale + chipSwap. Same text, same
            // selection action.
            Text(count.map { "\(display) (\(CatalogCountFormatter.string($0)))" } ?? display)
                .font(.subheadline)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(isSelected ? AppTheme.accent : AppTheme.elevated))
        }
        .buttonStyle(PressScaleButtonStyle())
        // Build 95 (FX-APP W5): the genre chip's selection swap
        // springs on the shared chipSwap token (the PillChipButton
        // pattern) instead of snapping.
        .animation(Motion.animate(Motion.chipSwap), value: isSelected)
    }

    /// Build 95 (speed, grids): identity of the item 15 before
    /// the render end — its appearance pages in the next slice
    /// (the old enumerated `index >= visibleCount - 15` trigger).
    private var genreGridLoadMoreThresholdId: String? {
        let index = visibleCount - 15
        guard index >= 0, index < displayItems.count else { return nil }
        return displayItems[index].id
    }

    private var grid: some View {
        Group {
            if !hasSettled {
                // Build 98 (B): the page's loading state — the
                // branded loader + label (the Matches pages'
                // pattern) until the first settled recompute
                // lands. The empty state below is reachable only
                // AFTER a settled pass returns zero.
                VStack(spacing: 12) {
                    BrandedLoader(size: 28)
                    Text(L("common.loading"))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayItems.isEmpty {
                // Build 95 (W9 cross-note): shared medallion
                // empty state, same icon + string.
                // Build 96 (P0-6): with a genre/decade selection
                // active, the empty state names the cause and
                // offers the one-tap reset (build 95: dead end).
                if selectedGenre != nil || selectedDecade != nil {
                    EmptyStateView(
                        iconName: "film",
                        message: L("vod.empty.no_match_filters"),
                        actionTitle: L("filter.clear"),
                        action: { selectedGenre = nil; selectedDecade = nil }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyStateView(iconName: "film", message: L("list.no_result"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        // Build 95 (speed, grids): prefix slice +
                        // identity page-in trigger (see
                        // VODCategoryContent).
                        ForEach(displayItems.prefix(visibleCount).indices, id: \.self) { index in
                            let movie = displayItems[index]
                            NavigationLink {
                                MovieDetailView(playlist: playlist, movie: movie, queue: displayItems)
                            } label: {
                                moviePosterCard(
                                    movie,
                                    posterWidth: posterMetrics.categoryGridPosterWidth,
                                    posterHeight: posterMetrics.categoryGridPosterHeight,
                                    imageLoadProfile: .grid,
                                    isNew: newestMovieIdSet.contains(movie.streamId)
                                )
                            }
                            .buttonStyle(.plain)
                            // Build 96 (Movies #9): card actions
                            // (see the tab search grid's note).
                            .contextMenu {
                                VODCardMenuItems(playlist: playlist, movie: movie)
                                Divider()
                                MovieWatchedMenuItems(playlist: playlist, movie: movie)
                                MovieDownloadMenuItem(playlist: playlist, movie: movie)
                            }
                            .vodCardAccessibilityActions(playlist: playlist, movie: movie)
                            // Build 98 (A1): no card entrance
                            // in scrolling grids (see the tab
                            // search grid's note).
                            .onAppear {
                                if movie.id == genreGridLoadMoreThresholdId {
                                    visibleCount = min(visibleCount + Self.pageSize, displayItems.count)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, 8)

                    if visibleCount < displayItems.count {
                        BrandedLoader(size: 28)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                }
            }
        }
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
        // Build 98 (B): browse the frozen snapshot once the
        // catalog has fully landed (see facetSnapshot); before
        // that, read the live store so the page fills as the
        // catalog lands, and freeze on the first pass that sees
        // the loaded catalog.
        let source: [VODWithCategory]
        let freezeAfterPass: Bool
        if let facetSnapshot {
            source = facetSnapshot
            freezeAfterPass = false
        } else {
            source = contentStore.vodStreams
            freezeAfterPass = contentStore.streamsLoaded
        }
        let genre = selectedGenre
        let decade = selectedDecade
        let sort = sortMode
        let result = await Task.detached(priority: .userInitiated) {
            () -> (items: [DBVODStream], genres: [(key: String, name: String, count: Int)], decades: [(decade: Int, count: Int)]) in
            let visible = source.lazy
                .filter { !hidden.contains($0.stream.categoryId ?? "") }
                .map(\.stream)

            // Facets count the WHOLE visible catalog (chips describe
            // the catalog, not the current filter result).
            // Build 98 (B): genres count by CANONICAL key — the
            // provider's EN and AR spellings of one genre are one
            // facet (a movie carrying both spellings counts once);
            // the decade facet and filter fall back to the
            // title-embedded year when the record's release date
            // is empty, so a record is never silently absent from
            // the decade rail over a missing field.
            var genreCount: [String: Int] = [:]
            var firstRawByKey: [String: String] = [:]
            var decadeCount: [Int: Int] = [:]
            for movie in visible {
                var movieKeys = Set<String>()
                for g in DetailFormatting.genreList(movie.genre) {
                    let key = GenreFacetCanon.key(for: g)
                    if movieKeys.insert(key).inserted {
                        genreCount[key, default: 0] += 1
                        if firstRawByKey[key] == nil {
                            firstRawByKey[key] = g.trimmingCharacters(in: .whitespaces)
                        }
                    }
                }
                if let year = DetailFormatting.releaseYear(from: movie.releaseDate)
                    ?? MovieCatalogNaming.titleEmbeddedYear(movie.name) {
                    decadeCount[(year / 10) * 10, default: 0] += 1
                }
            }
            // Build 96 (Movies #6): the silent top-12 cap is
            // GONE — build 92 removed exactly this cap from the
            // facet sheet ("a genre past the twelfth was
            // unselectable") but left it here; the chip row
            // scrolls horizontally, as the facet sheet does.
            let genres = genreCount
                .map { (key: $0.key, name: GenreFacetCanon.displayName(for: $0.key, rawFallback: firstRawByKey[$0.key]), count: $0.value) }
                .sorted { a, b in a.count != b.count ? a.count > b.count : a.name < b.name }
            let decades = decadeCount
                .sorted { $0.key > $1.key }
                .map { (decade: $0.key, count: $0.value) }

            var filtered = Array(visible.filter { movie in
                if let genre {
                    let mine = DetailFormatting.genreList(movie.genre)
                    if !mine.contains(where: { GenreFacetCanon.key(for: $0) == genre }) { return false }
                }
                if let decade {
                    guard let year = DetailFormatting.releaseYear(from: movie.releaseDate)
                        ?? MovieCatalogNaming.titleEmbeddedYear(movie.name) else { return false }
                    if (year / 10) * 10 != decade { return false }
                }
                return true
            })
            switch sort {
            case .rating:
                // Build 98 (C): (tier, value desc) — the genre
                // grid's wall of placeholder 10.0s was C seen
                // through this sort (see ContentRating.rankingTier).
                filtered.sort { a, b in
                    let r1 = ContentRating.normalizedRating10(rating: a.rating, rating5Based: a.rating5Based)
                    let r2 = ContentRating.normalizedRating10(rating: b.rating, rating5Based: b.rating5Based)
                    let t1 = ContentRating.rankingTier(normalizedValue: r1)
                    let t2 = ContentRating.rankingTier(normalizedValue: r2)
                    if t1 != t2 { return t1 < t2 }
                    let v1 = r1 ?? -1
                    let v2 = r2 ?? -1
                    if v1 != v2 { return v1 > v2 }
                    return a.sortIndex < b.sortIndex
                }
            case .newest:
                filtered.sort { a, b in
                    // B95-errors: tolerant `added` parsing — see
                    // VODSortOption.recentlyAdded.
                    let t1 = CatalogTimestampParsing.epochSeconds(from: a.added) ?? Int.min
                    let t2 = CatalogTimestampParsing.epochSeconds(from: b.added) ?? Int.min
                    if t1 != t2 { return t1 > t2 }
                    return a.sortIndex < b.sortIndex
                }
            case .releaseYear:
                filtered.sort { a, b in
                    let y1 = DetailFormatting.releaseYear(from: a.releaseDate) ?? Int.min
                    let y2 = DetailFormatting.releaseYear(from: b.releaseDate) ?? Int.min
                    if y1 != y2 { return y1 > y2 }
                    let r1 = ContentRating.normalizedRating10(rating: a.rating, rating5Based: a.rating5Based) ?? -1
                    let r2 = ContentRating.normalizedRating10(rating: b.rating, rating5Based: b.rating5Based) ?? -1
                    if r1 != r2 { return r1 > r2 }
                    return a.sortIndex < b.sortIndex
                }
            case .name:
                filtered.sort {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
            }
            return (Array(filtered), genres, decades)
        }.value
        guard !Task.isCancelled else { return }
        if freezeAfterPass { facetSnapshot = source }
        displayItems = result.items
        genreCounts = result.genres
        decadeCounts = result.decades
        visibleCount = min(Self.pageSize, result.items.count)
        hasSettled = true
    }
}

// MARK: - People browsing (round 15, C7)

/// Build 92 (feature): the filmography sheet's identity — a
/// person tapped on a detail page.
struct PersonFilmographyTarget: Identifiable {
    let name: String
    var id: String { name }
}

/// Build 92 (feature): cast & director filmography — tapping a
/// cast member or the director on a Movie/Series detail page
/// opens this sheet: every OTHER title in the user's OWN catalog
/// carrying that person in its stored cast/director metadata
/// (PersonTitlesView over the loaded records, the source title
/// excluded). A factual catalog lookup — no network, no new
/// data source, and NOT a recommendation surface.
struct PersonFilmographySheet: View {
    let playlist: Playlist
    let person: String
    var excludeVodStreamId: Int? = nil
    var excludeSeriesId: Int? = nil

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PersonTitlesView(
                playlist: playlist,
                person: person,
                excludeVodStreamId: excludeVodStreamId,
                excludeSeriesId: excludeSeriesId
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.done")) { dismiss() }
                }
            }
        }
    }
}

/// Every title in this catalog — movies and series — whose cast or
/// director list contains the tapped person. Matches run over the
/// loaded records' own people fields; titles whose metadata was never
/// fetched simply don't appear (nothing is invented).
struct PersonTitlesView: View {
    let playlist: Playlist
    let person: String
    /// Build 92 (feature): the title the user came FROM (a detail
    /// page opening this person's filmography) is excluded — the
    /// sheet lists every OTHER title with that person.
    var excludeVodStreamId: Int? = nil
    var excludeSeriesId: Int? = nil

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    /// Build 96 (Movies #15): observed so the NEW set tracks
    /// FirstSeen version bumps.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @Environment(\.posterMetrics) private var posterMetrics
    @State private var movies: [DBVODStream] = []
    @State private var seriesList: [DBSeries] = []

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Build 90 (RC6): built once per body pass, not per cell.
    /// Build 96 (Movies #15): FirstSeen membership (see
    /// WatchlistView's note).
    private var newestMovieIdSet: Set<Int> {
        _ = firstSeenStore.version
        return firstSeenNewMovieIds(playlistId: playlist.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !movies.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        DetailSectionHeader(title: L("dashboard.movies"))
                            .padding(.horizontal, 16)
                        LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                            ForEach(movies) { movie in
                                NavigationLink {
                                    MovieDetailView(playlist: playlist, movie: movie, queue: movies)
                                } label: {
                                    moviePosterCard(
                                        movie,
                                        posterWidth: posterMetrics.categoryGridPosterWidth,
                                        posterHeight: posterMetrics.categoryGridPosterHeight,
                                        imageLoadProfile: .grid,
                                        isNew: newestMovieIdSet.contains(movie.streamId)
                                    )
                                }
                                .buttonStyle(PressScaleButtonStyle())
                                // Build 96 (Movies #9): card actions
                                // (see the tab search grid's note).
                                .contextMenu {
                                    VODCardMenuItems(playlist: playlist, movie: movie)
                                    Divider()
                                    MovieWatchedMenuItems(playlist: playlist, movie: movie)
                                    MovieDownloadMenuItem(playlist: playlist, movie: movie)
                                }
                                .vodCardAccessibilityActions(playlist: playlist, movie: movie)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                if !seriesList.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        DetailSectionHeader(title: L("dashboard.series"))
                            .padding(.horizontal, 16)
                        LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                            ForEach(seriesList) { series in
                                NavigationLink {
                                    SeriesDetailView(playlist: playlist, series: series)
                                } label: {
                                    // Build 92 (a04 F3): the shared
                                    // PosterCardView, as every series
                                    // grid now renders — the legacy
                                    // SeriesCard path is gone here.
                                    seriesPosterCard(
                                        series,
                                        posterWidth: posterMetrics.categoryGridPosterWidth,
                                        posterHeight: posterMetrics.categoryGridPosterHeight,
                                        imageLoadProfile: .grid,
                                        isNew: false
                                    )
                                }
                                .buttonStyle(PressScaleButtonStyle())
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
                if movies.isEmpty && seriesList.isEmpty {
                    // Build 95 (W9 cross-note): shared medallion
                    // empty state, same icon + string.
                    EmptyStateView(iconName: "person.crop.rectangle", message: L("list.no_result"))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(person)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
        .task(id: contentStore.streamsLoaded) { await compute() }
    }

    private func compute() async {
        let target = person.lowercased()
        let vodSnapshot = contentStore.vodStreams.map(\.stream)
        let seriesSnapshot = contentStore.seriesItems.map(\.series)
        let excludedVodId = excludeVodStreamId
        let excludedSeriesId = excludeSeriesId
        let result = await Task.detached(priority: .utility) { () -> ([DBVODStream], [DBSeries]) in
            func matches(cast: String?, director: String?) -> Bool {
                (DetailFormatting.peopleList(cast) + DetailFormatting.peopleList(director))
                    .contains { $0.lowercased() == target }
            }
            return (
                vodSnapshot.filter {
                    $0.streamId != excludedVodId && matches(cast: $0.cast, director: $0.director)
                },
                seriesSnapshot.filter {
                    $0.seriesId != excludedSeriesId && matches(cast: $0.cast, director: $0.director)
                }
            )
        }.value
        guard !Task.isCancelled else { return }
        movies = result.0
        seriesList = result.1
    }
}
