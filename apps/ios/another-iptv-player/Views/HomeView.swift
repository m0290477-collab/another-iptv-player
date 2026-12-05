import SwiftUI
import GRDB
import GRDBQuery

// MARK: - Home tab (round 5)

/// The Home tab — the app's front door, built entirely from the loaded
/// catalog (PlaylistContentStore) and the existing watch-history source.
/// Nothing here is hard-coded: the featured carousel ranks movies/series
/// that carry artwork by the round-3 normalized rating rule, and the
/// Top Rated rails reuse that same ranking (the catalog carries no
/// popularity metric — the normalized rating is the closest real
/// ordering the data offers, and since build 96 the rails are
/// LABELED for what they are: Top Rated, not "Most Popular").
/// Build 77 (owner-picked Design A): Home
/// is exactly four sections in order — the hero, Top Rated
/// Movies, Top Rated Series, and ONE merged Continue
/// Watching rail of wide cards. Build 95 (ORG, W1): the on-screen
/// order is reorganized — hero first, the merged Continue Watching
/// rail directly under it (resume is the primary action), then the
/// discovery rails (the
/// live-led category rails on a live-led playlist, Top Rated
/// Movies, Top Rated Series), with the personal Favorite
/// Channels rail after the discovery rails and Support last.
/// Content, destinations and the dedupe priority below are
/// unchanged — order only. A cross-section dedupe (hero first,
/// then the rails, then Continue) guarantees no movie/series/episode
/// appears twice on this screen. Every tap routes into an existing
/// detail view, player shell, or tab — no new navigation machinery.
struct HomeView: View {
    let playlist: Playlist
    let onOpenLive: () -> Void
    let onOpenMovies: () -> Void
    let onOpenSeries: () -> Void

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    /// B3 (Round 14): quick playlist switcher — wired by the dashboard
    /// to ContentView's existing switch mechanism. Optional so this
    /// view's existing call site compiles unchanged; when nil the
    /// playlist name is shown but is not a switcher (no fake UI).
    var onSwitchPlaylist: ((Playlist) -> Void)? = nil
    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @Query<RecentWatchHistoryRequest> private var recentHistory: [DBWatchHistory]
    @Query<FavoriteVODRequest> private var favoriteVODs: [VODWithCategory]
    @Query<FavoriteSeriesRequest> private var favoriteSeries: [SeriesWithCategory]
    /// Build 93 (C5#1): the live-led Home composition's
    /// favorites rail reads the same favorite-live request
    /// the Favorites page renders.
    @Query<FavoriteLiveRequest> private var favoriteLive: [LiveStreamWithCategory]
    @State private var showPlaylistSwitcher = false
    @State private var showUpdatedToast = false
    /// C12: in-app banner when a download finishes while the user is
    /// in another section (posted by DownloadManager.markCompleted).
    @State private var showDownloadToast = false
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Environment(\.posterMetrics) private var posterMetrics
    @Environment(\.scenePhase) private var scenePhase

    // Computed home data — rebuilt off-main whenever the catalog lands or
    // a hidden-category set changes (same recompute pattern as the tabs).
    init(playlist: Playlist,
         onOpenLive: @escaping () -> Void,
         onOpenMovies: @escaping () -> Void,
         onOpenSeries: @escaping () -> Void,
         onSwitchPlaylist: ((Playlist) -> Void)? = nil) {
        self.playlist = playlist
        self.onOpenLive = onOpenLive
        self.onOpenMovies = onOpenMovies
        self.onOpenSeries = onOpenSeries
        self.onSwitchPlaylist = onSwitchPlaylist
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
        _recentHistory = Query(RecentWatchHistoryRequest(playlistId: playlist.id, limit: 50), in: \.appDatabase)
        _favoriteVODs = Query(FavoriteVODRequest(playlistId: playlist.id), in: \.appDatabase)
        _favoriteSeries = Query(FavoriteSeriesRequest(playlistId: playlist.id), in: \.appDatabase)
        _favoriteLive = Query(FavoriteLiveRequest(playlistId: playlist.id), in: \.appDatabase)
        // Build 96 (GAPS Home #13): restore the persisted
        // last-refresh stamp for this playlist, if one exists.
        let refreshStamp = UserDefaults.standard.double(forKey: "home.lastUpdated.\(playlist.id.uuidString)")
        _homeLastUpdatedAt = State(initialValue: refreshStamp > 0 ? Date(timeIntervalSince1970: refreshStamp) : nil)
    }

    @State private var featured: [FeaturedEntry] = []
    @State private var topRatedMovies: [DBVODStream] = []
    @State private var topRatedSeries: [DBSeries] = []
    @State private var newMovies: [DBVODStream] = []
    @State private var newSeries: [DBSeries] = []
    // Round 14/15 (B6/C6) extra shelves, all from real store/EPG/history data.
    // Build 66 (W3): the "Because you watched" rail and the Home
    // "New episodes" shelf are REMOVED (Critic kills — the rail was
    // the cut "For You" recommendation engine; the shelf was
    // cut-adjacent to the removed new-episode alerts). No state,
    // no shelf, no recompute for either remains.
    // Build 92 (a01 F2): the "New since your last visit" shelf
    // state is DELETED — the shelf itself was removed in an
    // earlier design round and the computed array had no reader
    // left; its computation, parental filter and visit-stamp
    // writer are gone with it.
    // Round 10: the category tiles are icon cards now — the tile-art
    // state rounds 5–9 maintained for them is gone with the photos.
    // Build 77: the Tonight shelf is gone with the rest of the
    // pre-Design-A rows — Home renders five sections only.

    // Carousel state.
    @State private var featuredIndex = 0
    @State private var carouselPauseUntil = Date.distantPast
    @State private var suppressCarouselPause = false
    @State private var isVisible = false

    // Build 91 (O5, owner — "المفروض عشوائي كل ما تدخل"):
    // the featured pool is a deterministic ranked list, so
    // without this the hero showed the SAME pictures on
    // every entry. On each ENTRY to Home the finalized
    // featured order is shuffled once and pinned by entry
    // id for the whole visit (see applyHeroOrderPin):
    // recompute passes — catalog landings, the mid-session
    // "Updated" refresh — re-apply the pin instead of
    // re-dealing, so the carousel never jumps while he
    // browses. Most Popular keeps its ranked order;
    // Continue Watching never shuffles.
    @State private var heroOrderPin: [String] = []
    @State private var heroEntryShufflePending = true

    // Detail navigation (matches the tabs' navigationDestination pattern).
    @State private var pendingMovieDetail: DBVODStream?
    @State private var pendingSeriesDetail: DBSeries?

    // Search entry (round 7): the owner's order puts the search bar at
    // the TOP of every content tab — Home included. It opens the same
    // global SearchView sheet as the other tabs; it is the tab's ONE
    // search entry (the Search tab was removed from the tab bar).
    // Round 10: on Home the bar itself is replaced by the STRONG-style
    // top bar (wordmark + square icon buttons); its Search button
    // opens this same sheet — still the ONE search system.
    @State private var showSearchSheet = false
    @State private var homeSearchText = ""

    // Round 10 top-bar sheets / actions.
    // Build 92 (a17 F5): Downloads is NOT state here any more —
    // its ONE sheet host is the dashboard's; Home requests it
    // through this environment action (injected by
    // DashboardView, mirrored by M3UDashboardView).
    @Environment(\.openDownloadsSheet) private var openDownloadsSheet
    @State private var showNotificationsSheet = false
    @State private var showRefreshConfirm = false
    @State private var isRefreshingHome = false

    // Build 61 (S4): expiry-banner dismissal for THIS appearance of
    // Home; the durable per-expiry-date record is in UserDefaults
    // (see expiryBannerModel).
    @State private var expiryBannerDismissed = false

    // Build 61 (B13): F6 section visibility (shelves + tiles read
    // the ONE store), F7 new-version notice, G5 offline alert for
    // this screen's refresh actions.
    @ObservedObject private var sectionVisibility = SectionVisibilityStore.shared
    @ObservedObject private var updateService = AppUpdateService.shared
    @State private var showOfflineAlert = false
    /// Build 80 (item 13, F2): Continue Watching failure alert.
    @State private var showHistoryPlayFailure = false

    // Build 77 (Design A): the J3 row-order / Edit-mode machinery is
    // gone — the five sections have a fixed order the owner picked,
    // and the floating "Customize Home" toggle went with it.


    /// Build 96 (GAPS Home #13): the last SUCCESSFUL Home refresh
    /// completion for this playlist (persisted per playlist id —
    /// see noteHomeRefreshCompleted), shown as the "Updated HH:mm"
    /// caption in the header's playlist row.
    @State private var homeLastUpdatedAt: Date? = nil

    /// Build 96 (GAPS Home #10): the history row a Continue
    /// removal actually deleted, kept for the Undo toast (the row
    /// is fully in memory at delete time; Undo re-inserts it).
    @State private var lastRemovedHistoryRow: DBWatchHistory?
    @State private var showContinueUndoToast = false

    /// Build 96 (GAPS Home #16): a failed Home refresh used to
    /// stop the spinner and say nothing — it now surfaces the
    /// store's load error in the same top-toast slot as the
    /// success toast.
    @State private var showRefreshFailedToast = false

    /// Build 96 (GAPS Home #16): the Downloads top-bar button
    /// badges the manager's published in-flight count (entries
    /// leave `progress` on completion/failure — see
    /// DownloadManager), the same observed state DownloadsView
    /// and DownloadButton already render.
    @ObservedObject private var downloadManager = DownloadManager.shared

    /// Build 77: seriesId → next-episode label ("S02 E05") for the
    /// merged Continue rail's finished-series cards, resolved off
    /// the history change exactly as ContinueSeriesRow resolved
    /// them — never per body pass.
    @State private var continueNextLabels: [String: String] = [:]

    /// Build 95 (errors): seriesId → synthesized NEXT-episode
    /// card for the merged Continue rail — the card the rail
    /// actually renders and plays for a finished series (see
    /// resolveContinueNext). Before build 95 the rail kept the
    /// FINISHED episode's record and only relabeled it, so the
    /// tap resumed the finished episode at ≥98%.
    @State private var continueNextCards: [String: DBWatchHistory] = [:]

    private var liveHiddenIds: Set<String> { hiddenStore.hiddenIds(playlistId: playlist.id, type: "live") }
    private var vodHiddenIds: Set<String> { hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod") }
    private var seriesHiddenIds: Set<String> { hiddenStore.hiddenIds(playlistId: playlist.id, type: "series") }


    // MARK: - Build 77 (Design A): cross-section dedupe
    //
    // The owner's standing rule for Home: the same movie, series or
    // episode NEVER appears in two sections of this screen (his
    // build-75 recording audit found one episode in three rails and
    // the hero films repeated in the Top 10 rail). Priority follows
    // the Design A section order — first section wins:
    //   1. Hero (featured) seeds the seen sets.
    //   2. Most Popular Movies drops hero movies.
    //   3. Most Popular Series drops hero series.
    //   5. The merged Continue rail drops anything sections 1/3/4
    //      already showed (see `mergedContinueItems`).
    // The recompute-time half runs in `applyCrossRowDedupe`, LAST in
    // the assembly, over the final hero/rail arrays; the Continue
    // half is a render-time filter over the same shown sets, because
    // the rail's data is the live history query.

    /// Movie IDs shown by the sections ABOVE the Continue rail:
    /// the hero's movies plus the (already deduped) Most Popular
    /// Movies rail.
    private var homeShownMovieIDs: Set<Int> {
        var ids = Set(topRatedMovies.map(\.streamId))
        for entry in featured {
            if case .movie(let movie) = entry { ids.insert(movie.streamId) }
        }
        return ids
    }

    /// Series IDs shown by the sections above the Continue rail.
    private var homeShownSeriesIDs: Set<Int> {
        var ids = Set(topRatedSeries.map(\.seriesId))
        for entry in featured {
            if case .series(let series) = entry { ids.insert(series.seriesId) }
        }
        return ids
    }

    /// Build 95 (dedup): the live hero's channel ID, when the
    /// live hero is actually on screen (the live-led
    /// composition). The VOD-led hero already dedupes its items
    /// out of every rail below it; the live hero did not — the
    /// same channel could appear as the hero AND as a Continue
    /// card AND in the favorites / category rails. The hero
    /// wins: the rails and the Continue rail drop its channel
    /// (its tap plays the same channel, so nothing is lost).
    private var homeShownLiveHeroID: Int? {
        isLiveLedHome ? homeHeroStream?.streamId : nil
    }

    /// The recompute-time dedupe: the hero wins, then Most Popular
    /// Movies, then Most Popular Series — each rail drops the IDs
    /// the earlier sections already show, then contributes its own.
    /// Build 99 (speed): takes the pass's local arrays (see
    /// applySharedShelvesAndHistoryRules).
    private func applyCrossRowDedupe(
        featured: [FeaturedEntry],
        topRatedMovies: inout [DBVODStream],
        topRatedSeries: inout [DBSeries]
    ) {
        var seenMovies = Set<Int>()
        var seenSeries = Set<Int>()
        for entry in featured {
            switch entry {
            case .movie(let movie): seenMovies.insert(movie.streamId)
            case .series(let series): seenSeries.insert(series.seriesId)
            }
        }
        topRatedMovies = topRatedMovies.filter { seenMovies.insert($0.streamId).inserted }
        topRatedSeries = topRatedSeries.filter { seenSeries.insert($0.seriesId).inserted }
    }

    /// The merged Continue rail's items: the UNION of the two rows
    /// Design A replaced, over this view's own history request.
    /// - Continue Watching's rule (one card per series from its
    ///   latest episode record; finished series dropped; movies
    ///   and live channels pass through), PLUS
    /// - Continue Series' rule (a series whose latest episode is
    ///   finished stays when a next episode exists — as the
    ///   synthesized NEXT-episode card, carrying the
    ///   next-episode label; build 95, see resolveContinueNext),
    /// then the cross-section dedupe (hero / popular rails win),
    /// capped at 10 cards like both source rows.
    /// Build 99 (speed): returns the items AND the catalog
    /// lookups this pass built for its visibility filtering —
    /// the rail used to build both full-catalog dictionaries
    /// TWICE per body pass (once here, once again in
    /// mergedContinueRail for the rail's inputs).
    private func mergedContinueItemsAndLookups() -> (items: [DBWatchHistory], vodByStreamID: [String: DBVODStream], seriesByID: [String: DBSeries]) {
        var seenSeries = Set<String>()
        var candidates: [DBWatchHistory] = []
        for item in recentHistory {
            if item.type == "series", let seriesId = item.seriesId, !seriesId.isEmpty {
                guard seenSeries.insert(seriesId).inserted else { continue }
                let finished = item.durationMs > 0
                    && Double(item.lastTimeMs) / Double(item.durationMs) >= 0.98
                if finished {
                    // Build 95 (errors): the series' slot is taken
                    // by the synthesized NEXT-episode card
                    // (resolveContinueNext) — the finished record
                    // itself never renders, so the card's tap,
                    // title and (absent) progress bar all belong
                    // to the episode that actually plays. No
                    // unwatched successor → the series leaves the
                    // rail, as before.
                    if let next = continueNextCards[seriesId] {
                        candidates.append(next)
                    }
                    continue
                }
            }
            candidates.append(item)
        }
        // Build 95 (lead, GAPS P0): the Continue rail applies the
        // SAME visibility verdicts as every other Home pool — it
        // previously bypassed them all, so titles from PIN-locked
        // or hidden categories (and hidden live channels) rendered
        // here while every other surface hid them. Per item, from
        // its catalog record: hidden category (HiddenCategoryStore),
        // PIN-locked category (ParentalControlStore.isBlocked — the
        // build-66 verdict; session-unlocked categories pass),
        // hidden live channel (HiddenChannelStore), and adult
        // category while this playlist's adult filter is on (the
        // import filter's own predicate on the category name). An
        // item whose catalog record no longer exists keeps the
        // previous behavior — no category can be proven for it.
        let vodLookup = continueVODLookup
        let seriesLookup = continueSeriesLookup
        let liveCategoryByStreamId: [String: String] = {
            guard candidates.contains(where: { $0.type == "live" }) else { return [:] }
            var map: [String: String] = [:]
            for entry in contentStore.liveStreams {
                if let cid = entry.stream.categoryId, map["\(entry.stream.streamId)"] == nil {
                    map["\(entry.stream.streamId)"] = cid
                }
            }
            return map
        }()
        let categoryNames: [String: String] = {
            var map: [String: String] = [:]
            for cat in contentStore.liveCategories + contentStore.vodCategories + contentStore.seriesCategories {
                if map[cat.id] == nil { map[cat.id] = cat.name }
            }
            return map
        }()
        let hiddenLiveChannels = HiddenChannelStore.shared.hiddenIds(playlistId: playlist.id)
        let parental = ParentalControlStore.shared
        func categoryVisible(_ categoryId: String?, type: String, hiddenIds: Set<String>) -> Bool {
            guard let categoryId else { return true }
            if hiddenIds.contains(categoryId) { return false }
            if parental.isBlocked(playlistId: playlist.id, type: type, categoryId: categoryId) { return false }
            if playlist.filterAdultContent,
               let name = categoryNames[categoryId],
               AdultContentFilter.isAdultCategoryName(name) { return false }
            return true
        }
        candidates = candidates.filter { item in
            switch item.type {
            case "vod":
                return categoryVisible(vodLookup[item.streamId]?.categoryId, type: "vod", hiddenIds: vodHiddenIds)
            case "series":
                let key = item.seriesId ?? item.streamId
                return categoryVisible(seriesLookup[key]?.categoryId, type: "series", hiddenIds: seriesHiddenIds)
            case "live":
                if let sid = Int(item.streamId), hiddenLiveChannels.contains(sid) { return false }
                return categoryVisible(liveCategoryByStreamId[item.streamId], type: "live", hiddenIds: liveHiddenIds)
            default:
                return true
            }
        }
        let shownMovies = homeShownMovieIDs
        let shownSeries = homeShownSeriesIDs
        let filtered = Array(candidates.filter { item in
            switch item.type {
            case "vod":
                guard let id = Int(item.streamId) else { return true }
                return !shownMovies.contains(id)
            case "series":
                guard let id = item.seriesId.flatMap(Int.init) ?? Int(item.streamId) else { return true }
                return !shownSeries.contains(id)
            case "live":
                // Build 95 (dedup): the live hero's channel is
                // already on screen as the hero — its Continue
                // card would show the same channel twice.
                guard let heroLiveID = homeShownLiveHeroID else { return true }
                return Int(item.streamId) != heroLiveID
            default:
                return true
            }
        }.prefix(10))
        return (items: filtered, vodByStreamID: vodLookup, seriesByID: seriesLookup)
    }

    /// Build 95 (errors): the recompute trigger for the Continue
    /// rail's next-episode resolution — the history set's identity
    /// AND positions (ContinueWatchingRow's historySignature rule:
    /// crossing the ≥98% line changes no record id, and the
    /// resolution must still re-run when it happens).
    private var continueHistorySignature: String {
        recentHistory.map { "\($0.id)|\($0.lastTimeMs)|\($0.durationMs)" }.joined(separator: ";")
    }

    /// For each series whose latest episode is finished, resolve
    /// the next-episode card and label once (never per body pass).
    /// Build 95 (errors): the card is ContinueWatchingRow's build-93
    /// synthesized NEXT-episode record (the ONE shared
    /// implementation), so the rail's tap starts the next episode
    /// from 0 — before this, Home kept the finished record and
    /// only relabeled it "Next • …", and the tap resumed the
    /// finished episode at ≥98%. The "S02 E05" label is derived
    /// for the card only when the card IS the finished episode's
    /// immediate successor (navigationContext's next): a chain
    /// walk that skipped watched episodes keeps its card but
    /// drops the label rather than printing a wrong number.
    private func resolveContinueNext() async {
        var seen = Set<String>()
        var targets: [(seriesId: String, item: DBWatchHistory)] = []
        for item in recentHistory {
            guard item.type == "series", let seriesId = item.seriesId, !seriesId.isEmpty,
                  seen.insert(seriesId).inserted else { continue }
            let finished = item.durationMs > 0
                && Double(item.lastTimeMs) / Double(item.durationMs) >= 0.98
            if finished { targets.append((seriesId, item)) }
        }
        guard !targets.isEmpty else {
            continueNextLabels = [:]
            continueNextCards = [:]
            return
        }
        let pid = playlist.id
        var labels: [String: String] = [:]
        var cards: [String: DBWatchHistory] = [:]
        for target in targets {
            guard let seriesInt = Int(target.seriesId),
                  let card = await ContinueWatchingRow<EmptyView>.nextEpisodeCard(
                      playlistId: pid, seriesId: seriesInt, seriesKey: target.seriesId, after: target.item
                  )
            else { continue }
            cards[target.seriesId] = card
            let ctx = try? await AppDatabase.shared.read { db in
                try SeriesPlaybackOrdering.navigationContext(
                    playlistId: pid,
                    playbackStreamId: target.item.streamId,
                    seriesIdHint: target.seriesId,
                    db: db
                )
            }
            if let ctx, let next = ctx.next, (next.episodeId ?? next.id) == card.streamId {
                let season = ctx.nextSeasonNumber ?? next.seasonId.split(separator: "_").last.flatMap { Int($0) }
                let episode = ctx.nextEpisodeNumber ?? next.episodeNum
                if let season, let episode {
                    labels[target.seriesId] = String(format: "S%02d E%02d", season, episode)
                } else if let episode {
                    labels[target.seriesId] = String(format: "E%02d", episode)
                }
            }
        }
        guard !Task.isCancelled else { return }
        continueNextLabels = labels
        continueNextCards = cards
    }

    var body: some View {
        Group {
            if catalogIsEmpty {
                // Build 96 (GAPS Home #1 / P0-1): the top bar
                // stays mounted above the empty state — the
                // switcher, Search, Refresh, Downloads and
                // Notifications remain reachable, so an
                // empty/loading/failed catalog is never a
                // chrome-less dead end.
                VStack(spacing: 0) {
                    homeHeaderBar
                    emptyState
                }
            } else {
                // Build 92 (a17 F3): the top bar joins the
                // scroll-and-hide pattern — it is the first row
                // INSIDE the scroll view again, the one top-bar
                // pattern every tab now shares. The build-88
                // fixed band (F2, the owner's recording
                // complaint) solved the status-bar overlap by
                // taking the bar out of the scroll view
                // entirely; that overlap cannot return here
                // because the scroll view's own safe area keeps
                // its content below the status bar at rest —
                // the bar only moves once the user actually
                // scrolls. The bar keeps its opaque background
                // so content sliding under it on the way out
                // never shows through.
                // shahid-style: the scroll offset at which the
                // floating top bar turns solid (a plain value, so the
                // scroll-geometry transform captures no view state).
                let solidThreshold = max(24, heroCardHeight * 0.55)
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        // shahid-style: the top bar floats OVER the
                        // scroll (transparent on the hero, solid
                        // once scrolled). Without a full-bleed hero
                        // the content starts below the bar.
                        if !showsFullBleedHero {
                            Color.clear.frame(height: homeTopBarHeight)
                        }

                    // Build 65: the row spacing is the Display
                    // screen's Home-density preference (default
                    // comfortable = the long-standing 26).
                    // Build 75 (performance): LAZY stack — the old
                    // eager VStack instantiated every Home row (and
                    // each row's @Query stores) on every Home
                    // appearance, however far below the fold the row
                    // sat; rows now instantiate as they approach
                    // the viewport. Same order, spacing and content.
                    LazyVStack(alignment: .leading, spacing: HomeDensityPreference.current.shelfSpacing) {

                        // Build 61 (S4): subscription-expiry banner —
                        // real ProviderExpiryStore data for the ACTIVE
                        // playlist only.
                        if let expiryBanner = expiryBannerModel {
                            expiryBannerView(expiryBanner)
                                .padding(.horizontal, AppTheme.spacingScreenMargin)
                                // Build 95 (FX-APP W3): the same
                                // one-shot section entrance every
                                // Home section below already uses.
                                .sectionAppear()
                        }

                        // Build 61 (F7, B13): new-version banner —
                        // only when the iTunes lookup found a newer
                        // store version that was not dismissed.
                        if let update = updateService.availableUpdate {
                            updateBannerView(update)
                                .padding(.horizontal, AppTheme.spacingScreenMargin)
                                // Build 95 (FX-APP W3): section
                                // entrance, as above.
                                .sectionAppear()
                        }

                        // Round 18 (R18-4): the "Back to the last
                        // thing" pill is REMOVED. It duplicated the
                        // same most-recent title two more times on
                        // this one screen (Featured hero + first
                        // Continue Watching card) — the no-duplication
                        // defect the owner circled. Resume itself is
                        // unchanged: Continue Watching below resumes
                        // the same item through the same handler.

                        // Build 77 (Design A): the "What's New"
                        // banner is REMOVED (owner order — it was
                        // already cut once and kept surviving). Home
                        // below the top bar is the five picked
                        // sections and nothing else.

                        // Build 65 (Home v2 style 1 'Cinematic
                        // Hero'): the hero leads the screen.
                        // Build 77 (Design A): it is section 1 of
                        // four — hero cover only at the top.

                        // Build 66 (W3, Home-2): the owner-picked
                        // Cinematic Hero is the DEFAULT and PRIMARY
                        // hero — the tall featured carousel leads
                        // whenever it has entries (on any real
                        // playlist it does). Build 61's live-first
                        // priority (live channel → carousel) stays
                        // inverted: live content
                        // never outranks the picked hero.
                        if !featured.isEmpty {
                            featuredCarousel
                            // shahid-style: the playlist switcher /
                            // "Updated" caption row sits under the
                            // hero (it used to live in the bar).
                            playlistMetaRow
                                .padding(.horizontal, AppTheme.spacingScreenMargin)
                        } else if !contentStore.streamsLoaded {
                            // B6: skeleton placeholders instead of the
                            // bare spinner while the catalog lands.
                            // Build 92 (a01 F7): the skeleton is the
                            // HERO's own shape (same container-based
                            // width/height the carousel lands at), so
                            // the page does not jump when the real
                            // hero replaces it.
                            heroSkeleton
                        } else if isLiveLedHome, let heroStream = homeHeroStream {
                            // Build 93 (C5#1): a playlist with no
                            // rated VOD/series content (a live-only
                            // package, or a provider returning no
                            // rating fields) leads with the LIVE
                            // hero instead of an empty slot — the
                            // user's own channels open their home
                            // screen. The VOD-led composition above
                            // is untouched for playlists that have
                            // rated content.
                            liveHomeHero(heroStream)
                        }

                        // Build 77 (Design A) — the remaining
                        // sections, in the owner's picked order.
                        // Everything that used to sit here is gone:
                        // the "Live now" rail, the landscape
                        // Trending strip, the category
                        // tiles, the New / Favorites / Tonight /
                        // Recently Added rows and the floating
                        // "Customize Home" toggle.

                        // Build 95 (ORG, W1): Continue Watching
                        // sits DIRECTLY under the hero — resume
                        // is Home's primary personal action, so
                        // it outranks every discovery shelf. Same
                        // rail, same content and destinations,
                        // re-ordered only.
                        mergedContinueRail

                        // shahid-style: Live Now — the user's own
                        // live channels (favourites first, else the
                        // first visible live category) with the red
                        // LIVE badge. Only in the VOD-led
                        // composition; the live-led one already
                        // leads with its channel rails.
                        if !isLiveLedHome, !liveNowStreams.isEmpty {
                            liveNowRail
                        }


                        // Build 93 (C5#1): the live-led
                        // composition's channel rails (favorites +
                        // categories) sit where the popular rails
                        // sit in the VOD-led composition — same
                        // slot, content-driven. In the VOD-led
                        // composition this renders nothing.
                        if isLiveLedHome {
                            liveHomeRails
                        }

                        // Section 3: Most Popular Movies — the
                        // catalog's normalized-rating ranking (see
                        // the header note), hero-deduped, F6-gated
                        // like the shelf it replaces.
                        if sectionVisibility.isVisible(.movies), topRatedMovies.count >= 3 {
                            popularMoviesRail
                        } else if !contentStore.streamsLoaded, contentStore.vodStreams.isEmpty {
                            // Build 92 (a01 F7): the per-type
                            // skeleton renders IN the rail's own
                            // position (and at the rail's card
                            // size), not appended at the bottom of
                            // the stack.
                            SkeletonShelf(
                                cardWidth: posterMetrics.shelfPosterWidth,
                                cardHeight: posterMetrics.shelfPosterHeight
                            )
                        }

                        // Section 4: Most Popular Series — same
                        // ranking, same gates.
                        if sectionVisibility.isVisible(.series), topRatedSeries.count >= 3 {
                            popularSeriesRail
                        } else if !contentStore.streamsLoaded, contentStore.seriesItems.isEmpty {
                            SkeletonShelf(
                                cardWidth: posterMetrics.shelfPosterWidth,
                                cardHeight: posterMetrics.shelfPosterHeight
                            )
                        }

                        // Build 80 (item 11): the Support entry
                        // ordered in the build-74 round and never
                        // implemented — a slim row at the very end
                        // of the Home scroll.
                        homeSupportEntry
                    }
                    .padding(.top, showsFullBleedHero ? 0 : 8)
                    // Build 88 (F3): the bottom inset clears the
                    // floating tab bar (the iOS 26 glass pill
                    // overlays scroll content instead of reserving
                    // its area) with margin to spare, so the last
                    // rows — the Support entry included — are
                    // never covered by the bar again.
                    .padding(.bottom, 96)
                    } // The in-scroll VStack: header + rails.
                    }
                    // shahid-style: the hero runs under the status
                    // bar; the top bar turns solid once the hero
                    // has mostly scrolled away.
                    .ignoresSafeArea(edges: showsFullBleedHero ? .top : [])
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        geo.contentOffset.y > solidThreshold
                    } action: { _, solid in
                        if topBarScrolledSolid != solid {
                            withAnimation(Motion.animate(Motion.shahidSpring)) { topBarScrolledSolid = solid }
                        }
                    }
                    .overlay(alignment: .top) { shahidTopBar(solid: topBarScrolledSolid || !showsFullBleedHero) }
                    .refreshable {
                    // G5 (B13): playlist refresh is network-only —
                    // offline it answers with the plain offline
                    // message instead of a spinner.
                    if OfflineState.shared.isOffline {
                        showOfflineAlert = true
                        return
                    }
                    // Same cancellation-proof pattern as the Live tab: an
                    // independent Task so a ScrollView redraw can't cancel
                    // the network work mid-flight.
                    let work = Task { await contentStore.refreshFromNetwork(playlist: playlist) }
                    await work.value
                    // C12: refresh-completion feedback (haptic + sound +
                    // brief toast) only after the REAL refresh finished.
                    if contentStore.loadError == nil {
                        Haptics.success()
                        AppSound.play(.refreshSuccess)
                        // Build 96 (GAPS Home #13): stamp the
                        // real completion for the header's
                        // "Updated HH:mm" caption.
                        noteHomeRefreshCompleted()
                        withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showUpdatedToast = true }
                        Task {
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showUpdatedToast = false }
                        }
                    } else {
                        // Build 96 (GAPS Home #16): a failed
                        // pull-to-refresh answers on Home itself
                        // (the offline case is handled above).
                        flashRefreshFailedToast()
                    }
                }
            }
        }
        .cinematicBackground()
        // Build 92 (a01 F1): feed the container width the hero
        // sizing derives from (see heroCardWidth).
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newSize in
            homeContainerWidth = newSize.width
            homeContainerHeight = newSize.height
        }
        .sheet(isPresented: $showSearchSheet) {
            NavigationStack {
                // Build 64 (B2): Home opens the unified search on
                // the All tab.
                SearchView(playlist: playlist, searchText: $homeSearchText, initialFilter: .all)
            }
            .presentationDragIndicator(.visible)
        }
        // Build 92 (a17 F5): Home's own Downloads sheet is
        // DELETED — the dashboard hosts the ONE Downloads sheet
        // for the whole tab (see DashboardView); Home's top-bar
        // button reaches it via `openDownloadsSheet`.
        .sheet(isPresented: $showPlaylistSwitcher) {
            NavigationStack {
                List {
                    ForEach(allPlaylists ?? []) { candidate in
                        Button {
                            showPlaylistSwitcher = false
                            if candidate.id != playlist.id {
                                onSwitchPlaylist?(candidate)
                            }
                        } label: {
                            HStack {
                                Text(candidate.name).foregroundStyle(.primary)
                                Spacer()
                                if candidate.id == playlist.id {
                                    Image(systemName: "checkmark").foregroundStyle(AppTheme.accent)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .cinematicScrollBackground()
                .navigationTitle(L("home.switch_playlist"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L("common.close")) { showPlaylistSwitcher = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showNotificationsSheet) {
            NavigationStack {
                NotificationsView(playlist: playlist)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("common.close")) { showNotificationsSheet = false }
                        }
                    }
            }
            .presentationDragIndicator(.visible)
        }
        // A3 (Round 14): centered .alert — the old
        // .confirmationDialog anchored at the bottom of the screen,
        // which the owner filmed and rejected.
        .alert(L("home.refresh.title"), isPresented: $showRefreshConfirm) {
            Button(L("home.refresh.action")) { runHomeRefresh() }
            Button(L("common.cancel"), role: .cancel) { }
        } message: {
            Text(L("home.refresh.message"))
        }
        // G5 (B13): the offline answer for this screen's refresh
        // actions, with Retry.
        .alert(L("playback.error.failed_to_start"), isPresented: $showHistoryPlayFailure) {
            Button(L("common.ok")) { showHistoryPlayFailure = false }
        }
        .alert(L("offline.title"), isPresented: $showOfflineAlert) {
            Button(L("common.try_again")) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { runHomeRefresh() }
            }
            Button(L("common.cancel"), role: .cancel) { }
        } message: {
            Text(L("offline.message"))
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("superx.downloadCompleted"))) { _ in
            AppSound.play(.downloadComplete)
            withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showDownloadToast = true }
            Task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showDownloadToast = false }
            }
        }
        .overlay(alignment: .bottom) {
            if showDownloadToast {
                Label(L("download.completed"), systemImage: "checkmark.circle.fill")
                    .font(AppTheme.fontBadge)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(AppTheme.accent))
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        // C12: brief "Updated ✓" after a real refresh completes.
        .overlay(alignment: .top) {
            if showUpdatedToast {
                Label(L("home.refresh.updated"), systemImage: "checkmark.circle.fill")
                    .font(AppTheme.fontBadge)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(AppTheme.accent))
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // Build 96 (GAPS Home #16): the failure twin of the
        // Updated toast — the store's own load-error text in the
        // same slot, so a failed refresh is never silent.
        .overlay(alignment: .top) {
            if showRefreshFailedToast, let message = contentStore.loadError {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .font(AppTheme.fontBadge)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Capsule().fill(AppTheme.statusWarning))
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // Build 96 (GAPS Home #10): Undo for a Continue Watching
        // removal — the deleted row is held in memory
        // (lastRemovedHistoryRow) and re-inserted verbatim.
        .overlay(alignment: .bottom) {
            if showContinueUndoToast {
                HStack(spacing: 12) {
                    Text(L("home.continue.removed"))
                        .font(AppTheme.fontBadge)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Button {
                        undoRemoveContinueHistoryItem()
                    } label: {
                        Text(L("common.undo"))
                            .font(AppTheme.fontBadge.weight(.bold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Capsule().fill(AppTheme.elevated))
                .overlay(Capsule().stroke(AppTheme.cardBorderColor, lineWidth: 1))
                .shadow(color: AppTheme.cardShadowColor, radius: AppTheme.cardShadowRadius, y: AppTheme.cardShadowY)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .navigationDestination(item: $pendingMovieDetail) { movie in
            MovieDetailView(playlist: playlist, movie: movie, queue: topRatedMovies)
        }
        .navigationDestination(item: $pendingSeriesDetail) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        // Round 7 (performance): ONE recompute trigger. Round 5 had four
        // separate `.task(id:)` modifiers (streamsLoaded + one per
        // hidden set); at catalog load they fired back-to-back — up to
        // four full recomputes in a row, each re-scanning the whole
        // catalog. The combined token runs the pass exactly once per
        // actual change set.
        // B6 per-type loading: the token carries each type's count
        // separately, so the pass re-runs as EACH content type lands
        // instead of waiting on the one streamsLoaded flag.
        .task(id: HomeRecomputeToken(
            loaded: contentStore.streamsLoaded,
            liveCount: contentStore.liveStreams.count,
            vodCount: contentStore.vodStreams.count,
            seriesCount: contentStore.seriesItems.count,
            historyCount: recentHistory.count,
            live: liveHiddenIds,
            vod: vodHiddenIds,
            series: seriesHiddenIds
        )) { await recompute() }
        // Build 92 (a01 F2): the visit-stamp writer that lived
        // here is DELETED with the unread new-since-visit shelf
        // it fed — nothing reads the stamp any more.
        .onAppear {
            isVisible = true
            // Build 91 (O5): appearing after a disappearance
            // is a new ENTRY — the next featured finalization
            // re-shuffles the hero order (applyHeroOrderPin).
            heroEntryShufflePending = true
        }
        .onDisappear { isVisible = false }
        .onChange(of: featured) { _, newValue in
            // Build 91 (O4): a data refresh that shrinks the
            // pool CLAMPS the selection to the last card
            // instead of snapping back to the first — and the
            // move is programmatic, so it must not arm the
            // 12 s user-swipe pause. That pause plus the old
            // reset is part of why the recorded auto-advance
            // dwell ran irregular (~10 s / ~5 s / ~7 s).
            if featuredIndex >= newValue.count {
                suppressCarouselPause = true
                featuredIndex = max(0, newValue.count - 1)
            }
        }
    }

    private var catalogIsEmpty: Bool {
        contentStore.liveStreams.isEmpty && contentStore.vodStreams.isEmpty && contentStore.seriesItems.isEmpty
    }

    @ViewBuilder
    private var emptyState: some View {
        // Round 12 (point 3): phase 2 (streams) sets isLoading back
        // to false while the catalog is still empty — the old
        // condition fell through to the "no category" placeholder
        // for the whole phase-2 duration. Until streamsLoaded (and
        // no error to show instead), an empty catalog means
        // LOADING, not empty.
        if contentStore.isLoading
            || playlist.id != contentStore.activePlaylistId
            || (!contentStore.streamsLoaded && contentStore.loadError == nil) {
            VStack(spacing: 16) {
                // X6 (B7): branded loader view swap only.
                BrandedLoader(size: 52)
                Text(contentStore.loadingMessage ?? L("live.empty.preparing"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError = contentStore.loadError {
            CatalogLoadErrorView(message: loadError) {
                Task { await contentStore.loadPlaylist(playlist) }
            }
        } else {
            // Build 95 (HEADERS, empty-states cross-note): the
            // hand-rolled surface-card empty state (accent glyph
            // in an elevated circle + gray text) is replaced by
            // the shared EmptyStateView (DesignSystemB7), which
            // carries the upgraded medallion treatment. Same
            // icon, same message — presentation only.
            // Build 96 (GAPS Home #1 / P0-1): the branch gains
            // the recovery action it never had — Refresh through
            // the same loadPlaylist call the error branch's
            // retry uses (the component's ONE action slot);
            // Switch Playlist rides the top bar, which now stays
            // mounted above this state (see body).
            EmptyStateView(
                iconName: "house.slash",
                message: L("live.empty.no_category"),
                actionTitle: L("home.refresh.action"),
                action: { Task { await contentStore.loadPlaylist(playlist) } }
            )
        }
    }

    // MARK: - Top bar (round 10)

    /// STRONG-style top bar: the Super X wordmark on one side, five
    /// tidy square icon buttons on the other — Favorites (the tab's
    /// ONE favorites entry; the nav-bar star was removed for this
    /// tab), Refresh (confirm first, spins while refreshing), Search
    /// (the ONE unified search sheet), Downloads (the existing
    /// Downloads screen) and Notifications (real account-derived
    /// items only — see NotificationsView).
    ///
    /// Build 88 (F2) introduced the SOLID `AppTheme.background`
    /// band + hairline under the round-10 top bar. Build 92
    /// (a17 F3): the bar is the first row of the scroll view
    /// again (see `body`) — the band no longer reaches into the
    /// status-bar region (the scroll view's safe area owns that
    /// boundary now); the opaque fill stays so content sliding
    /// under the bar on its way out never shows through, and
    /// the hairline still separates it from what follows.
    private var homeHeaderBar: some View {
        // shahid-style: the empty / loading state keeps the bar
        // mounted (solid, no hero) with the playlist row under it.
        VStack(alignment: .leading, spacing: 6) {
            shahidTopBar(solid: true)
            playlistMetaRow
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.bottom, 8)
        }
    }

    /// Build 96 (GAPS Home #5/#13): the header's second row —
    /// the playlist switcher (B3/B6's name + chevrons, moved
    /// here from under the wordmark; same sheet, same
    /// `onSwitchPlaylist` mechanism) and, at the trailing edge,
    /// the "Updated HH:mm" caption from the last successful
    /// refresh for this playlist (nothing before the first one).
    private var playlistMetaRow: some View {
        HStack(spacing: 8) {
            if onSwitchPlaylist != nil {
                Button { showPlaylistSwitcher = true } label: {
                    HStack(spacing: 3) {
                        Text(playlist.name)
                            .font(AppTheme.fontMetadata)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("home.switch_playlist"))
            } else {
                Text(playlist.name)
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let homeLastUpdatedText {
                Text(homeLastUpdatedText)
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// The rendered "Updated HH:mm" caption (locale refreshed
    /// per access, the expiry formatter's pattern).
    private var homeLastUpdatedText: String? {
        guard let homeLastUpdatedAt else { return nil }
        Self.homeUpdatedTimeFormatter.locale = AppTheme.appLocale
        return L("home.last_updated_format", Self.homeUpdatedTimeFormatter.string(from: homeLastUpdatedAt))
    }

    /// Build 96 (GAPS Home #13): record a successful refresh's
    /// real completion moment — in state for this visit and
    /// persisted per playlist id for the next one.
    private func noteHomeRefreshCompleted() {
        let now = Date()
        homeLastUpdatedAt = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "home.lastUpdated.\(playlist.id.uuidString)")
    }

    /// Build 96 (GAPS Home #16): show the refresh-failure toast
    /// for the same beat as the success toast.
    private func flashRefreshFailedToast() {
        withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showRefreshFailedToast = true }
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showRefreshFailedToast = false }
        }
    }

    /// Build 96 (GAPS Home #13): the "Updated HH:mm" formatter —
    /// one shared instance (the expiry formatter's discipline);
    /// only its locale is refreshed per access.
    private static let homeUpdatedTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    /// shahid-style: the bar row — the bold gradient X wordmark,
    /// then the existing actions (Refresh, Search, Downloads,
    /// Notifications) as plain glyphs. Favorites moved to the
    /// My List tab, so its star is no longer duplicated here.
    private func homeTopBar(onArt: Bool) -> some View {
        let tint: Color = onArt ? .white : .primary
        return HStack(spacing: 2) {
            XWordmark(size: 30)

            Spacer(minLength: 4)

            Button {
                showRefreshConfirm = true
            } label: {
                topBarSquare(systemName: "arrow.clockwise", tint: tint)
                    .rotationEffect(.degrees(isRefreshingHome ? 360 : 0))
                    .animation(
                        isRefreshingHome
                            ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                            : .default,
                        value: isRefreshingHome
                    )
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(isRefreshingHome)
            .accessibilityLabel(L("home.refresh.action"))

            Button {
                showSearchSheet = true
            } label: {
                topBarSquare(systemName: "magnifyingglass", tint: tint)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("dashboard.search"))

            Button {
                openDownloadsSheet()
            } label: {
                topBarSquare(systemName: "arrow.down.to.line", tint: tint)
                    .overlay(alignment: .topTrailing) {
                        if !downloadManager.progress.isEmpty {
                            Text(CatalogCountFormatter.string(downloadManager.progress.count))
                                .font(AppTheme.fontBadge)
                                .foregroundStyle(AppTheme.onAccent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(AppTheme.accent))
                                .offset(x: -2, y: 4)
                        }
                    }
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("download.title"))

            Button {
                showNotificationsSheet = true
            } label: {
                topBarSquare(systemName: "bell", tint: tint)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("notifications.title"))
        }
    }

    /// shahid-style: the category pills under the bar — Home /
    /// Series / Movies / Live. Home is this screen; the others open
    /// the existing pages (Series / Movies push onto Home's stack,
    /// Live switches to the Live tab). Hidden sections drop their
    /// pill. No Sports or Kids pill exists.
    private var homeCategoryPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                // crimson-bold: All · Live · Movies · Series.
                ShahidCategoryPill(title: L("search.all"), isSelected: true) {}
                ShahidCategoryPill(title: L("dashboard.live"), isSelected: false) { onOpenLive() }
                if sectionVisibility.isVisible(.movies) {
                    ShahidCategoryPill(title: L("dashboard.movies"), isSelected: false) { onOpenMovies() }
                }
                if sectionVisibility.isVisible(.series) {
                    ShahidCategoryPill(title: L("dashboard.series"), isSelected: false) { onOpenSeries() }
                }
            }
            .padding(.horizontal, 10)
        }
        .scrollClipDisabled()
    }

    /// shahid-style: the floating top bar. Over the hero it is a
    /// black-to-clear fade with white glyphs; once the hero has
    /// scrolled away (or when there is no hero) it is solid black
    /// with a hairline bottom edge. The change rides
    /// Motion.shahidSpring (instant under Reduce Motion).
    private func shahidTopBar(solid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            homeTopBar(onArt: !solid)
                .padding(.leading, AppTheme.spacingScreenMargin)
                .padding(.trailing, 6)
            homeCategoryPills
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
        .background(alignment: .top) {
            ZStack {
                LinearGradient(
                    colors: [Color.black.opacity(0.7), Color.clear],
                    startPoint: .top, endPoint: .bottom
                )
                .opacity(solid ? 0 : 1)
                AppTheme.background
                    .opacity(solid ? 1 : 0)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.hairline)
                .frame(height: 0.5)
                .opacity(solid ? 1 : 0)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, newHeight in
            if abs(homeTopBarHeight - newHeight) > 0.5 { homeTopBarHeight = newHeight }
        }
    }

    private func topBarSquare(systemName: String, tint: Color = .primary) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    // MARK: - S4 expiry banner (build 61)

    // MARK: - F7 new-version banner (build 61, B13)

    /// Shown only while `AppUpdateService` holds a newer,
    /// undismissed store version. Tapping opens the App Store
    /// page; the X dismisses for THIS store version only (the
    /// service remembers it per version).
    private func updateBannerView(_ update: (version: String, storeURL: URL)) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            Link(destination: update.storeURL) {
                Text(L("update.banner_format", update.version))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button {
                updateService.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("update.dismiss"))
        }
        .padding(12)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(AppTheme.accent.opacity(0.45), lineWidth: 1)
        )
    }

    /// The banner's data: the ACTIVE playlist's recorded provider
    /// expiry (ProviderExpiryStore — Xtream playlists only; M3U
    /// records none, so no banner). Shown when the subscription is
    /// already expired, or expires within 7 days. Dismissal is
    /// remembered PER EXPIRY DATE: the stored stamp is the expiry
    /// timestamp itself, so a renewal (a new recorded date) makes
    /// the banner eligible again.
    private struct ExpiryBannerModel {
        let expiry: Date
        let text: String
    }

    /// Build 95 (speed): ONE shared expiry date formatter.
    /// `expiryBannerModel` is a computed property read on every
    /// Home body pass, and the old code allocated a fresh
    /// `DateFormatter` there each time — DateFormatter creation
    /// is one of the most expensive Foundation allocations and
    /// this screen re-evaluates its body on every state change
    /// (carousel ticks, toasts, query updates), including
    /// during scrolls. The formatter's configuration is fixed;
    /// only its locale is refreshed per access (the same value
    /// the fresh formatter was given), so the rendered date
    /// text is identical.
    private static let expiryDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private var expiryBannerModel: ExpiryBannerModel? {
        guard !expiryBannerDismissed,
              let expiry = ProviderExpiryStore.expiryDate(playlistId: playlist.id)
        else { return nil }
        let dismissalKey = "home.expiryBanner.dismissed.\(playlist.id.uuidString)"
        guard UserDefaults.standard.double(forKey: dismissalKey) != expiry.timeIntervalSince1970
        else { return nil }

        Self.expiryDateFormatter.locale = AppTheme.appLocale
        let dateText = Self.expiryDateFormatter.string(from: expiry)

        if ProviderExpiryStore.isExpired(expiryDate: expiry) {
            return ExpiryBannerModel(expiry: expiry, text: L("home.expiry.expired", dateText))
        }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: expiry)
        ).day ?? 0
        guard days <= 7 else { return nil }
        return ExpiryBannerModel(expiry: expiry, text: L("home.expiry.expiring", max(days, 0), dateText))
    }

    private func expiryBannerView(_ model: ExpiryBannerModel) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.body.weight(.medium))
                .foregroundStyle(AppTheme.statusWarning)
            Text(model.text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                UserDefaults.standard.set(
                    model.expiry.timeIntervalSince1970,
                    forKey: "home.expiryBanner.dismissed.\(playlist.id.uuidString)"
                )
                expiryBannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("home.expiry.dismiss"))
        }
        .padding(12)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(AppTheme.statusWarning.opacity(0.45), lineWidth: 1)
        )
    }

    /// The confirmed top-bar refresh: the same network refresh the
    /// pull-to-refresh gesture runs, with the button spinning for
    /// exactly its duration.
    private func runHomeRefresh() {
        guard !isRefreshingHome else { return }
        // G5 (B13): offline → the plain message, no spinner.
        if OfflineState.shared.isOffline {
            showOfflineAlert = true
            return
        }
        isRefreshingHome = true
        Task {
            await contentStore.refreshFromNetwork(playlist: playlist)
            isRefreshingHome = false
            if contentStore.loadError == nil {
                Haptics.success()
                AppSound.play(.refreshSuccess)
                // Build 96 (GAPS Home #13): stamp the real
                // completion for the "Updated HH:mm" caption.
                noteHomeRefreshCompleted()
                withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showUpdatedToast = true }
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showUpdatedToast = false }
            } else {
                // Build 96 (GAPS Home #16): the top-bar
                // refresh's failure is no longer silent.
                flashRefreshFailedToast()
            }
        }
    }

    // MARK: - Featured carousel

    /// Build 87 (item 16, owner-picked design 4 — supersedes
    /// build 80's wide Option 3): the hero is an immersive
    /// POSTER carousel. One large center card (78% of the
    /// screen width, 3:4) with the previous/next cards peeking
    /// at the edges, scaled down and darkened by the scroll
    /// transition; page dots CENTERED below. Portrait posters
    /// are the design's native art; an item with no poster
    /// fills the card with its wide backdrop instead (build
    /// 90, F1 — HeroPosterCard owns the art chain and the
    /// fit/fill treatment). The
    /// pager stays a horizontal ScrollView (the build-80
    /// gesture negotiation with the page scroll is unchanged),
    /// snapping view-aligned; the auto-advance timer, the
    /// swipe-pause and the play/details actions are the
    /// existing ones.
    /// Build 92 (a01 F1): the hero sizes from Home's OWN
    /// container width, tracked at runtime by the
    /// `.onGeometryChange` on the body — never from the
    /// device screen (the old `UIScreen.main.bounds` read
    /// hard-fit the hero to one device and never adapted to
    /// Split View / Stage Manager / rotation). The 560 pt cap
    /// is the same one the Live tab applies to its hero, so
    /// wide windows stop growing the card at the same size.
    @State private var homeContainerWidth: CGFloat = 0
    /// shahid-style: the hero is ~65% of Home's height.
    @State private var homeContainerHeight: CGFloat = 0
    /// shahid-style: the floating top bar's own height (measured),
    /// used to inset content when no full-bleed hero is shown.
    @State private var homeTopBarHeight: CGFloat = 104
    /// shahid-style: true once the hero has scrolled away.
    @State private var topBarScrolledSolid = false
    /// shahid-style: poster → detail zoom transitions.
    @Namespace private var homeZoomNamespace

    /// shahid-style: FULL-BLEED hero — the slide is the whole
    /// container width and ~65% of its height (with sane floors
    /// for the first layout pass and short windows).
    private var heroCardWidth: CGFloat {
        homeContainerWidth
    }

    private var heroCardHeight: CGFloat {
        guard homeContainerHeight > 0 else { return max(heroCardWidth * 1.3, 1) }
        return max(homeContainerHeight * 0.65, 360)
    }

    /// The full-bleed hero is on screen (the featured carousel).
    private var showsFullBleedHero: Bool {
        !featured.isEmpty
    }

    /// Build 92 (a01 F7): the loading placeholder for the hero
    /// slot, in the hero's OWN shape — one block at the
    /// carousel's container-based card size, carrying
    /// SkeletonShelf's shared pulse + shimmer treatment — so
    /// the real hero lands without a layout jump (the old
    /// 110×165 shelf skeleton sat in a ~390 pt hero slot).
    @State private var heroSkeletonDimmed = false
    @Environment(\.accessibilityReduceMotion) private var homeReduceMotion

    private var heroSkeleton: some View {
        Rectangle()
            .fill(AppTheme.elevated)
            .frame(width: heroCardWidth, height: heroCardHeight * 0.85)
            .frame(maxWidth: .infinity)
            .opacity(heroSkeletonDimmed ? 0.45 : 0.85)
            .shimmerSweep(active: true)
            .onAppear {
                guard !homeReduceMotion, Motion.animate(.easeInOut(duration: 1.1)) != nil else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    heroSkeletonDimmed = true
                }
            }
    }

    private var featuredCarousel: some View {
        // shahid-style: ONE full-bleed slide per page — edge-to-edge
        // art (~65% of Home's height) with the bottom fade, title,
        // tags, the red Watch Now and the gray + My List actions.
        // Paging, auto-advance (runCarouselTimer, 6 s, paused 12 s
        // after a manual swipe), the hero order pin and the play /
        // details routing are the existing ones, unchanged.
        let favoriteMovieIDs = Set(favoriteVODs.map(\.stream.streamId))
        let favoriteSeriesIDs = Set(favoriteSeries.map(\.series.seriesId))
        return ZStack(alignment: .bottom) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(featured.indices, id: \.self) { index in
                        let entry = featured[index]
                        let inList: Bool = {
                            switch entry {
                            case .movie(let movie): return favoriteMovieIDs.contains(movie.streamId)
                            case .series(let series): return favoriteSeriesIDs.contains(series.seriesId)
                            }
                        }()
                        ShahidHeroSlide(
                            title: entry.title,
                            tags: entry.metaLine,
                            ratingText: entry.ratingText,
                            posterURL: entry.posterURL,
                            backdropURL: entry.hasBackdropArt ? entry.artURL : nil,
                            iconName: entry.iconName,
                            width: heroCardWidth,
                            height: heroCardHeight,
                            isInMyList: inList,
                            onPlay: { playFeatured(entry) },
                            onDetails: { showFeaturedDetails(entry) },
                            onToggleMyList: { toggleFeaturedMyList(entry, currentlyInList: inList) }
                        )
                        .id(index)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: featuredPosition)
            .onChange(of: featuredIndex) { _, _ in
                // Build 91 (O4): only a USER swipe pauses the
                // auto-advance; programmatic moves skip it.
                if suppressCarouselPause {
                    suppressCarouselPause = false
                } else {
                    carouselPauseUntil = Date().addingTimeInterval(12)
                }
            }
            .frame(height: heroCardHeight)

            if featured.count >= 2 {
                HStack(spacing: 6) {
                    ForEach(featured.indices, id: \.self) { index in
                        Button {
                            withAnimation(Motion.animate(Motion.heroSwap)) {
                                featuredIndex = index
                            }
                        } label: {
                            Capsule()
                                .fill(index == featuredIndex
                                      ? AnyShapeStyle(AppTheme.brandGradient)
                                      : AnyShapeStyle(Color.white.opacity(0.25)))
                                .frame(width: index == featuredIndex ? 18 : 6, height: 6)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .animation(Motion.animate(Motion.heroSwap), value: featuredIndex)
                    }
                }
                .frame(maxWidth: .infinity)
                .offset(y: 16)
            }
        }
        .padding(.bottom, featured.count >= 2 ? 16 : 0)
        .sectionAppear()
        // One timer task per Home visit (see runCarouselTimer).
        .task(id: playlist.id) { await runCarouselTimer() }
        .task(id: featured.map(\.id)) { warmHeroArt() }
    }

    /// shahid-style: the hero's "+ My List" — the SAME favourites
    /// write the rails' context menus use (DBFavorite), so the
    /// title appears in the My List tab.
    private func toggleFeaturedMyList(_ entry: FeaturedEntry, currentlyInList: Bool) {
        switch entry {
        case .movie(let movie):
            toggleFavorite(streamId: movie.streamId, type: "vod", currentlyFavorite: currentlyInList)
        case .series(let series):
            toggleFavorite(streamId: series.seriesId, type: "series", currentlyFavorite: currentlyInList)
        }
    }

    /// Build 90 (F6): warm the exact request each hero card
    /// renders FIRST, so the centered card and its peeks open
    /// decoded instead of loading on arrival. The chain is
    /// the card's own (HeroPosterCard, build 90 F1): the
    /// PORTRAIT poster at the card's size, fitted, high
    /// profile; an item with no poster warms its wide
    /// backdrop filled — the same URL, size, content mode
    /// and profile the render path requests, so the memory
    /// cache hits (ListImagePrefetch builds via
    /// CachedImage.request). One pass per featured set, no
    /// loop; the batch cap inside ListImagePrefetch bounds it.
    private func warmHeroArt() {
        // Build 92 (a01 F1): before the first container-width
        // pass lands there is no real card size to warm at —
        // the carousel's own task re-runs when the featured
        // set (and with it the measured size) settles.
        guard heroCardWidth > 0 else { return }
        var posterURLs: [URL] = []
        var backdropURLs: [URL] = []
        for entry in featured {
            if let poster = entry.posterURL {
                posterURLs.append(poster)
            } else if let backdrop = entry.artURL {
                // No poster: artURL IS the backdrop here —
                // the card fills the card with it.
                backdropURLs.append(backdrop)
            }
        }
        if !posterURLs.isEmpty {
            ListImagePrefetch.start(
                urls: posterURLs,
                width: heroCardWidth,
                height: heroCardHeight,
                contentMode: .fill,
                loadProfile: .high
            )
        }
        if !backdropURLs.isEmpty {
            ListImagePrefetch.start(
                urls: backdropURLs,
                width: heroCardWidth,
                height: heroCardHeight,
                contentMode: .fill,
                loadProfile: .high
            )
        }
    }

    /// scrollPosition's optional-id binding over the carousel's
    /// Int selection (auto-advance and dot taps write the Int; the
    /// pager writes back through here on user swipes).
    private var featuredPosition: Binding<Int?> {
        Binding(
            get: { featuredIndex },
            set: { if let value = $0 { featuredIndex = value } }
        )
    }

    /// The round's ONLY repeating timer. Advances the carousel
    /// on a FIXED ~6 s beat, and only while Home is actually on
    /// screen, the app is active, no player is presented, and
    /// the user hasn't recently swiped. Build 91 (O4): the
    /// loop never returns early — a tick that finds the pool
    /// not ready (catalog still landing, a refresh shrank it)
    /// simply skips its advance, so the beat survives data
    /// refreshes instead of dying or restarting with them.
    private func runCarouselTimer() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            guard isVisible,
                  scenePhase == .active,
                  playerOverlay.presentation == nil,
                  Date() >= carouselPauseUntil,
                  featured.count > 1 else { continue }
            suppressCarouselPause = true
            // Build 95 (FX-APP W3): auto-advance rides the
            // shared hero-swap token through the motion gate
            // (instant under Reduce Motion / motion-off),
            // matching the dot-tap advance below.
            withAnimation(Motion.animate(Motion.heroSwap)) {
                featuredIndex = (featuredIndex + 1) % featured.count
            }
        }
    }

    // Build 77 (Design A): the build-66 "Live now" rail is removed —
    // live channels live on the Live TV tab, not on Home.

    private func playFeatured(_ entry: FeaturedEntry) {
        switch entry {
        case .movie(let movie):
            let queue = topRatedMovies.isEmpty ? [movie] : topRatedMovies
            playerOverlay.present(playlistId: playlist.id) {
                VODPlayerShell(playlist: playlist, queue: queue, initialMovie: movie, initialResumeMs: nil)
            }
        case .series(let series):
            // Round 8 (F-2): Play now PLAYS. It used to route to Series
            // Detail — the exact same destination as the Details button
            // beside it. SeriesPlayShell runs the real episode pipeline
            // (load episodes if the catalog hasn't yet, resume the
            // in-progress episode, else the next unwatched, else S1E1)
            // and presents the player with working prev/next.
            playerOverlay.present(playlistId: playlist.id) {
                SeriesPlayShell(
                    playlist: playlist,
                    series: series,
                    onNavigateToDetail: { target in
                        playerOverlay.dismiss()
                        pendingSeriesDetail = target
                    }
                )
            }
        }
    }

    private func showFeaturedDetails(_ entry: FeaturedEntry) {
        switch entry {
        case .movie(let movie): pendingMovieDetail = movie
        case .series(let series): pendingSeriesDetail = series
        }
    }

    /// Build 87 (owner decision, design 15): the hairline that
    /// separates Home's sections in the Apple-clean system.
    private var homeHairline: some View {
        // shahid-style: rows are separated by space only — the
        // hairline between shelves is retired (zero-height spacer
        // so every rail's layout stays as it was).
        Color.clear
            .frame(height: 0)
            .accessibilityHidden(true)
    }


    // MARK: Support entry (build 80, item 11)

    /// A slim Design A row opening the SAME Support destination
    /// the Settings hub opens — the exact `SupportSettingsSection`
    /// content (diagnostics, connection & speed test; NO contact
    /// row — the owner never named a support contact, and none is
    /// invented). The section resolves the speed-test target from
    /// the active playlist, which is the playlist Home already
    /// holds, so it is passed directly.
    private var homeSupportEntry: some View {
        NavigationLink {
            List {
                SupportSettingsSection(playlists: [playlist])
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .cinematicScrollBackground()
            .navigationTitle(L("support.title"))
            .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.accent)
                Text(L("support.title"))
                    .font(AppTheme.fontCardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                    .fill(AppTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                            .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        }
        // Build 81 (item 8): press feedback + section entrance.
        .buttonStyle(PressScaleButtonStyle())
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .sectionAppear()
    }

    // MARK: Top Rated Movies

    /// The Top Rated Movies rail: the `topRatedMovies` list
    /// (the catalog's normalized-rating ranking — see the header
    /// note) after the hero dedupe, as plain poster cards. The
    /// header's See-all opens the full Movies list; a card opens
    /// the movie's detail page with the rail as its queue.
    /// Build 96 (GAPS Home #7): the header says Top Rated — the
    /// rail was labeled "Most Popular" while ranking purely by
    /// rating, a claim the data does not carry.
    private var popularMoviesRail: some View {
        // Build 95 (speed): the favorite-ID set is built ONCE
        // per rail evaluation. The old per-cell
        // `isFavoriteMovie(...)` ran a linear `contains` scan
        // over the whole favorites array for every card —
        // twice per card (the toggle argument and the label) —
        // on every Home body pass. Same verdicts, O(1) per cell.
        let favoriteMovieIDs = Set(favoriteVODs.map(\.stream.streamId))
        return VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            homeHairline
            // shahid-style: Top 10 — the first ten of the SAME
            // normalized-rating ranking this rail always showed,
            // each beside its big outlined rank numeral. "See all"
            // still opens the full movie list.
            HomeSectionHeader(title: L("shahid.top10_movies")) {
                AllVODView(playlist: playlist)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 18) {
                    ForEach(Array(topRatedMovies.prefix(10).indices), id: \.self) { index in
                        let movie = topRatedMovies[index]
                        NavigationLink {
                            MovieDetailView(playlist: playlist, movie: movie, queue: topRatedMovies)
                                .shahidZoomDestination(id: "top10-\(movie.streamId)", in: homeZoomNamespace, reduceMotion: homeReduceMotion)
                        } label: {
                            ShahidTop10Item(rank: index + 1, posterHeight: posterMetrics.shelfPosterHeight) {
                                VODStreamCard(
                                    playlistId: playlist.id,
                                    stream: movie,
                                    posterWidth: posterMetrics.shelfPosterWidth,
                                    posterHeight: posterMetrics.shelfPosterHeight,
                                    imageLoadProfile: .shelf
                                )
                                .shahidZoomSource(id: "top10-\(movie.streamId)", in: homeZoomNamespace, reduceMotion: homeReduceMotion)
                            }
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .shelfEntrance(index: index)
                        .contextMenu {
                            Button {
                                toggleFavorite(streamId: movie.streamId, type: "vod",
                                               currentlyFavorite: favoriteMovieIDs.contains(movie.streamId))
                            } label: {
                                Label(favoriteMovieIDs.contains(movie.streamId) ? L("favorites.remove") : L("favorites.add"), systemImage: "star")
                            }
                            if let categoryId = movie.categoryId {
                                Button {
                                    hiddenStore.setHidden(true, playlistId: playlist.id, type: "vod", categoryId: categoryId)
                                } label: {
                                    Label(L("category_picker.hide"), systemImage: "eye.slash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
        }
    }

    // MARK: Top Rated Series

    /// The Top Rated Series rail: the same ranking over series,
    /// hero-deduped, as plain poster cards. The header's See-all
    /// opens the full Series list; a card opens the series' detail.
    /// Build 96 (GAPS Home #7): labeled Top Rated, as above.
    private var popularSeriesRail: some View {
        // Build 95 (speed): same hoist as the movies rail —
        // one favorite-ID set per rail evaluation instead of
        // a linear favorites scan per card per body pass.
        let favoriteSeriesIDs = Set(favoriteSeries.map(\.series.seriesId))
        return VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            homeHairline
            HomeSectionHeader(title: L("home.top_rated_series"), count: topRatedSeries.count) {
                AllSeriesView(playlist: playlist)
            }
            // shahid-style: the "Originals-style" tall row — larger
            // posters (1.25×, still 2:3 so the art is never cropped).
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(topRatedSeries.indices, id: \.self) { index in
                        let series = topRatedSeries[index]
                        NavigationLink {
                            SeriesDetailView(playlist: playlist, series: series)
                                .shahidZoomDestination(id: "series-\(series.seriesId)", in: homeZoomNamespace, reduceMotion: homeReduceMotion)
                        } label: {
                            SeriesCard(
                                playlistId: playlist.id,
                                stream: series,
                                posterWidth: (posterMetrics.shelfPosterWidth * 1.25).rounded(),
                                posterHeight: (posterMetrics.shelfPosterHeight * 1.25).rounded(),
                                imageLoadProfile: .shelf
                            )
                            .shahidZoomSource(id: "series-\(series.seriesId)", in: homeZoomNamespace, reduceMotion: homeReduceMotion)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .shelfEntrance(index: index)
                        .contextMenu {
                            Button {
                                toggleFavorite(streamId: series.seriesId, type: "series",
                                               currentlyFavorite: favoriteSeriesIDs.contains(series.seriesId))
                            } label: {
                                Label(favoriteSeriesIDs.contains(series.seriesId) ? L("favorites.remove") : L("favorites.add"), systemImage: "star")
                            }
                            if let categoryId = series.categoryId {
                                Button {
                                    hiddenStore.setHidden(true, playlistId: playlist.id, type: "series", categoryId: categoryId)
                                } label: {
                                    Label(L("category_picker.hide"), systemImage: "eye.slash")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
        }
    }

    // MARK: Merged Continue Watching (directly under the hero since build 95 ORG)

    /// ONE Continue Watching rail of wide cards — the merged
    /// successor of the separate Continue Watching and Continue
    /// Series rows, fed by `mergedContinueItems` (each item once).
    /// The header's See-all opens the full watch-history list (the
    /// destination both source rows used); a card resumes through
    /// Home's existing history path; long-press removes the
    /// history entry, exactly as Continue Watching's cards did.
    ///
    /// Build 95 (speed): the rail is its own view struct
    /// (`HomeContinueRail`, below) instead of a computed property
    /// of this 2,800-line body, for two measured reasons:
    /// 1. Re-render scope — as a property, every Home body pass
    ///    (carousel tick, toast flip, any @Query landing)
    ///    re-ran the rail's card construction; as a struct with
    ///    value inputs, SwiftUI can skip its body when the
    ///    inputs are unchanged.
    /// 2. Per-card catalog scans — each card's backdrop/meta
    ///    lookup used to run `first(where:)` over the ENTIRE
    ///    VOD/series catalog (22k+ records on the owner's
    ///    playlist), interpolating a String per record per
    ///    comparison: up to 10 cards × 2 lookups × a full scan
    ///    per body pass, on the main thread, mid-scroll. The
    ///    lookups below are built ONCE per pass into
    ///    dictionaries keyed by the same string form the old
    ///    comparisons used (first record wins, exactly like
    ///    `first(where:)`), and each card lookup is O(1).
    private var mergedContinueRail: some View {
        // Build 99 (speed): ONE lookup build per pass — the
        // items computation returns the dictionaries it built
        // (see mergedContinueItemsAndLookups).
        let merged = mergedContinueItemsAndLookups()
        let items = merged.items
        return HomeContinueRail(
            playlist: playlist,
            items: items,
            historyIDs: recentHistory.map(\.id),
            // No cards → no lookups are ever read (the
            // placeholder branch uses neither dictionary),
            // so the one catalog pass to build them is only
            // paid when the rail actually renders cards.
            vodByStreamID: items.isEmpty ? [:] : merged.vodByStreamID,
            seriesByID: items.isEmpty ? [:] : merged.seriesByID,
            nextLabels: continueNextLabels,
            isFirstSession: isFirstSessionHome,
            onPresent: { presentHistoryItem($0) },
            onRemove: { removeContinueHistoryItem($0) },
            onResolveNextLabels: { await resolveContinueNext() }
        )
        // Build 95 (FX-APP W3, kept at merge): the populated
        // rail carries the same one-shot section entrance as
        // Home's other rails (its first-session placeholder
        // already did).
        .sectionAppear()
    }

    /// Build 95 (speed): catalog record lookups for the
    /// Continue rail, keyed by the string form of the id —
    /// the exact comparison the old per-card `first(where:)`
    /// scans performed, first match wins.
    private var continueVODLookup: [String: DBVODStream] {
        var lookup: [String: DBVODStream] = [:]
        lookup.reserveCapacity(contentStore.vodStreams.count)
        for item in contentStore.vodStreams {
            let key = "\(item.stream.streamId)"
            if lookup[key] == nil { lookup[key] = item.stream }
        }
        return lookup
    }

    private var continueSeriesLookup: [String: DBSeries] {
        var lookup: [String: DBSeries] = [:]
        lookup.reserveCapacity(contentStore.seriesItems.count)
        for item in contentStore.seriesItems {
            let key = "\(item.series.seriesId)"
            if lookup[key] == nil { lookup[key] = item.series }
        }
        return lookup
    }

    /// Deletes the history row backing a Continue card (the same
    /// real deletion ContinueWatchingRow's long-press performed).
    /// Build 95 (errors): a synthesized next-episode card has no
    /// history row of its own — removing it deletes the FINISHED
    /// episode's row that produced it (the series' latest record),
    /// exactly as ContinueWatchingRow's Remove does, so the series
    /// actually leaves the rail instead of the delete missing.
    /// Build 96 (GAPS Home #10): the deletion is now UNDOABLE —
    /// the resolved row (the finished episode's record for a
    /// synthesized card, the item itself otherwise) is held in
    /// `lastRemovedHistoryRow` and the Undo toast re-inserts it
    /// verbatim; a second removal replaces the held row, and the
    /// auto-dismiss only fires for the removal it belongs to.
    private func removeContinueHistoryItem(_ item: DBWatchHistory) {
        let row: DBWatchHistory
        if continueNextCards.values.contains(where: { $0.id == item.id }),
           let seriesId = item.seriesId,
           let finished = recentHistory.first(where: { $0.type == "series" && $0.seriesId == seriesId }) {
            row = finished
        } else {
            row = item
        }
        lastRemovedHistoryRow = row
        Task {
            try? await AppDatabase.shared.write { db in
                try DBWatchHistory.filter(Column("id") == row.id).deleteAll(db)
            }
        }
        withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showContinueUndoToast = true }
        let removedId = row.id
        Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if lastRemovedHistoryRow?.id == removedId {
                withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showContinueUndoToast = false }
            }
        }
    }

    /// Build 96 (GAPS Home #10): Undo — re-insert the held row
    /// exactly as it was (same id, position and timestamps; the
    /// rail's query restores the card from it).
    private func undoRemoveContinueHistoryItem() {
        guard let row = lastRemovedHistoryRow else { return }
        lastRemovedHistoryRow = nil
        withAnimation(Motion.animate(.easeOut(duration: 0.25))) { showContinueUndoToast = false }
        Task {
            try? await AppDatabase.shared.write { db in
                try row.insert(db)
            }
        }
    }

    // Build 95 (speed): the former continueVODRecord /
    // continueSeriesRecord / continueBackdropURL /
    // continueMetaText helpers moved into `HomeContinueRail`
    // (below), where they read the prebuilt lookup
    // dictionaries instead of scanning the catalog per card.
    // Their field rules are carried over verbatim there.

    // MARK: - B3 favorite toggle (context menus / cards)

    // Build 95 (speed): the former isFavoriteMovie /
    // isFavoriteSeries linear scans are DELETED — the two
    // popular rails now build favorite-ID sets once per
    // evaluation and test membership in O(1) (see
    // popularMoviesRail / popularSeriesRail).

    /// B3/B12: favorite toggle with the spec feedback (success haptic +
    /// UI sound). Writes the SAME DBFavorite rows the detail screens use.
    private func toggleFavorite(streamId: Int, type: String, currentlyFavorite: Bool) {
        Task {
            try? await AppDatabase.shared.write { db in
                if currentlyFavorite {
                    try DBFavorite
                        .filter(Column("streamId") == streamId && Column("playlistId") == playlist.id && Column("type") == type)
                        .deleteAll(db)
                } else {
                    try DBFavorite(streamId: streamId, playlistId: playlist.id, type: type).insert(db)
                }
            }
            if !currentlyFavorite {
                Haptics.success()
                AppSound.play(.favorite)
            }
        }
    }

    // Build 92 (a01 F2): the unused moviePosterURL /
    // seriesPosterURL helpers are DELETED — every artwork URL
    // on this screen resolves through FeaturedEntry /
    // PosterCardView paths, never through them.

    // MARK: - Continue Watching playback (same routing as the Live tab)

    private var homeLiveSections: [LiveChannelCategorySection] {
        contentStore.liveCategories
            .filter { !liveHiddenIds.contains($0.id) }
            .compactMap { category in
                let streams = (contentStore.liveStreamsByCategoryId[category.id] ?? []).map(\.stream)
                return streams.isEmpty ? nil : LiveChannelCategorySection(id: category.id, title: category.name, streams: streams)
            }
    }

    private var homeLiveQueue: [DBLiveStream] { homeLiveSections.flatMap(\.streams) }

    private func presentHistoryItem(_ item: DBWatchHistory) {
        // Build 80 (item 13, F2): a nil resume URL used to return
        // SILENTLY — the tap did nothing. Surface the standard
        // playback-failure alert instead.
        guard let url = historyURL(for: item) else { showHistoryPlayFailure = true; return }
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
                    queue: homeLiveQueue,
                    sections: homeLiveSections,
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
                    artworkURL: item.imageURL.flatMap { ArtworkURL.url(from: $0) },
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

    private func liveStream(for item: DBWatchHistory) -> DBLiveStream? {
        let streamId = Int(item.streamId) ?? 0
        if let match = homeLiveQueue.first(where: { $0.streamId == streamId }) {
            return match
        }
        return contentStore.liveStreamsByCategoryId.values
            .lazy
            .joined()
            .first(where: { $0.stream.streamId == streamId })?
            .stream
    }

    // MARK: - Build 93 (C5#1/#4): live-led composition + first session

    /// First-ever session signal for this playlist: no watch
    /// history at all yet. (A user who cleared their history
    /// sees the same honest placeholders — they are accurate
    /// for an empty history either way.)
    private var isFirstSessionHome: Bool { recentHistory.isEmpty }

    /// The live-led composition's trigger: the catalog has
    /// landed, the VOD-led composition has NOTHING to lead
    /// with (no hero pool, neither popular rail reaches its
    /// 3-item gate), and the playlist DOES carry live
    /// channels. Playlists with rated VOD/series content keep
    /// the Design A composition exactly as before.
    private var isLiveLedHome: Bool {
        contentStore.streamsLoaded
            && featured.isEmpty
            && topRatedMovies.count < 3
            && topRatedSeries.count < 3
            && !homeLiveSections.isEmpty
    }

    /// The live hero's channel — the Live tab's own rule
    /// (LiveStreamsView.heroStream): the most recently
    /// watched live channel that still exists in the visible
    /// catalog; otherwise the first channel of the first
    /// visible category.
    private var homeHeroStream: DBLiveStream? {
        // Build 95 (speed): the sections are computed ONCE.
        // The old code read `homeLiveQueue` (which rebuilds
        // `homeLiveSections` — a filter + compactMap + map
        // over the whole live catalog) and then looped
        // `homeLiveSections` again for the fallback, paying
        // the full catalog pass twice per call, on a property
        // the body reads whenever the live-led hero is in play.
        let sections = homeLiveSections
        if let item = recentHistory.first(where: { $0.type == "live" }),
           let match = sections.flatMap(\.streams).first(where: { $0.streamId == Int(item.streamId) ?? -1 }) {
            return match
        }
        for section in sections {
            if let first = section.streams.first { return first }
        }
        return nil
    }

    private func homeHeroHistory(for stream: DBLiveStream) -> DBWatchHistory? {
        guard let item = recentHistory.first(where: { $0.type == "live" }),
              Int(item.streamId) == stream.streamId else { return nil }
        return item
    }

    /// Plays a live channel through the SAME shell the
    /// history path uses (queue + sections from the visible
    /// catalog), so prev/next and the side panel behave
    /// identically however the channel was opened.
    private func presentLiveStream(_ stream: DBLiveStream, history: DBWatchHistory?) {
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: homeLiveQueue,
                sections: homeLiveSections,
                initialStream: stream,
                initialHistory: history,
                subtitle: nil
            )
        }
    }

    /// The live hero: the Live tab's existing `LiveHeroCard`
    /// (logo treatment + muted preview), framed as that tab
    /// frames it (560 pt cap, centered).
    private func liveHomeHero(_ stream: DBLiveStream) -> some View {
        LiveHeroCard(
            stream: stream,
            nowProgramTitle: nil,
            previewURL: PlaybackURLBuilder(playlist: playlist).liveURL(streamId: stream.streamId),
            previewActive: isVisible
                && scenePhase == .active
                && playerOverlay.presentation == nil
                && playerOverlay.pendingPresentation == nil,
            userAgent: playlist.trimmedUserAgent,
            customHeaders: playlist.customHeaders
        ) {
            presentLiveStream(stream, history: homeHeroHistory(for: stream))
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    /// The live-led rails: one rail per visible live
    /// category first (discovery; capped — the full catalog
    /// lives one tap away in each rail's See-all and on the
    /// Live tab), then the favorite channels rail (the
    /// user's own picks — a personal shelf, so it sits
    /// AFTER the discovery rails; build 95 ORG, W1 — it
    /// rendered first before). Same rails, same content;
    /// order only.
    @ViewBuilder
    private var liveHomeRails: some View {
        ForEach(Array(homeLiveRailCategories.prefix(8).enumerated()), id: \.element.category.id) { _, entry in
            liveCategoryRail(category: entry.category, streams: entry.streams)
        }
        if !displayedFavoriteLive.isEmpty {
            liveFavoritesRail
        }
    }

    /// Visible live categories paired with their streams —
    /// `homeLiveSections`' mapping, keeping the DBCategory
    /// the rail header's destination needs.
    private var homeLiveRailCategories: [(category: DBCategory, streams: [DBLiveStream])] {
        // Build 95 (dedup): the live-led rails follow the same
        // first-section-wins rule as the VOD-led rails — the
        // hero's channel and every channel the favorites rail
        // above already shows are dropped here, so no channel
        // tile appears twice on this screen. (This mapping
        // feeds ONLY these rails; the hero / playback queue
        // keep the full `homeLiveSections`.)
        let favoriteIDs = Set(displayedFavoriteLive.map(\.stream.streamId))
        let heroID = homeShownLiveHeroID
        return contentStore.liveCategories
            .filter { !liveHiddenIds.contains($0.id) }
            .compactMap { category in
                // Build 96 (GAPS Home #6): backup variants drop
                // out of the rail BEFORE the hero/favorites
                // filter — the Live tab's own browse rule
                // (ChannelBackupClassifier.browseDisplayList,
                // LiveStreamsView's shelves): a "_Back_1" copy
                // whose primary is in the same category list
                // never renders as a second tile next to it.
                // Orphan backups (no primary in the list) keep
                // their tile, and playback queues / See-All
                // grids keep the full raw list, exactly as the
                // classifier's contract specifies.
                let displayStreams = ChannelBackupClassifier.browseDisplayList(
                    (contentStore.liveStreamsByCategoryId[category.id] ?? []).map(\.stream)
                ) { $0.name }
                let streams = displayStreams
                    .filter { $0.streamId != heroID && !favoriteIDs.contains($0.streamId) }
                return streams.isEmpty ? nil : (category: category, streams: streams)
            }
    }

    /// Build 98 (A4): the favourite-id set Home's live tiles read
    /// their badges from (see LiveChannelTile in LiveStreamsView).
    private var favoriteLiveIdSet: Set<Int> {
        Set(favoriteLive.map(\.stream.streamId))
    }

    /// Favorite live channels under Home's own rules:
    /// hidden categories and parental-blocked categories
    /// never render (the same verdicts the recompute pass
    /// applies to every other Home pool).
    private var displayedFavoriteLive: [LiveStreamWithCategory] {
        // Build 95 (dedup): the live hero wins over this rail —
        // its channel is already on screen as the hero.
        let heroID = homeShownLiveHeroID
        return favoriteLive.filter { item in
            if let heroID, item.stream.streamId == heroID { return false }
            guard let categoryId = item.stream.categoryId else { return true }
            if liveHiddenIds.contains(categoryId) { return false }
            return !ParentalControlStore.shared.isBlocked(
                playlistId: playlist.id, type: "live", categoryId: categoryId
            )
        }
    }

    /// shahid-style: the Live Now rail's channels — the user's
    /// visible favourite channels when there are any, otherwise the
    /// first visible live category (stops at the first match; same
    /// hidden / parental / backup filters as the live-led rails).
    private var liveNowStreams: [DBLiveStream] {
        let favorites = displayedFavoriteLive.map(\.stream)
        if !favorites.isEmpty { return Array(favorites.prefix(20)) }
        for category in contentStore.liveCategories where !liveHiddenIds.contains(category.id) {
            if ParentalControlStore.shared.isBlocked(playlistId: playlist.id, type: "live", categoryId: category.id) { continue }
            if playlist.filterAdultContent, AdultContentFilter.isAdultCategoryName(category.name) { continue }
            let streams = ChannelBackupClassifier.browseDisplayList(
                (contentStore.liveStreamsByCategoryId[category.id] ?? []).map(\.stream)
            ) { $0.name }
            if !streams.isEmpty { return Array(streams.prefix(20)) }
        }
        return []
    }

    private var liveNowRail: some View {
        let streams = liveNowStreams
        return VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            homeHairline
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(L("shahid.live_now").crimsonUpper)
                    .crimsonHeading(size: 22, text: L("shahid.live_now"))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button { onOpenLive() } label: {
                    HStack(spacing: 4) {
                        Text(L("category.see_all"))
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                    }
                    .font(AppFont.font(.subheadline, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressScaleButtonStyle())
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(streams) { stream in
                        LiveChannelTile(playlistId: playlist.id, stream: stream, isFavorite: favoriteLiveIdSet.contains(stream.streamId)) { selected, _ in
                            presentLiveStream(selected, history: nil)
                        }
                        .overlay(alignment: .top) {
                            ShahidLiveBadge()
                                .padding(.top, 8)
                                .allowsHitTesting(false)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
        }
        .sectionAppear()
    }

    private var liveFavoritesRail: some View {
        VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            homeHairline
            // Build 95 (dedup): NO "See All" here — it opened
            // FavoritesView(initialType: "live"), the exact
            // destination Home's top-bar star already opens on
            // this same screen (the top bar is Home's ONE
            // Favorites entry — see DashboardView). The star
            // survives; the rail keeps its channels.
            HomePlainSectionHeader(title: L("favorites.shelf.channels"), count: displayedFavoriteLive.count)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(displayedFavoriteLive) { item in
                        // Build 98 (A4): this rail IS the favourites
                        // rail — every tile's badge is on by
                        // construction.
                        LiveChannelTile(playlistId: playlist.id, stream: item.stream, isFavorite: true) { selected, _ in
                            presentLiveStream(selected, history: nil)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
        }
        .sectionAppear()
    }

    private func liveCategoryRail(category: DBCategory, streams: [DBLiveStream]) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
            homeHairline
            // Build 96 (GAPS Home #17): the header shows the
            // CLEANED category name (the finding-6 display
            // formatting — the raw provider string, underscores
            // and backup suffixes included, printed verbatim
            // before) and the rail's real count, like every
            // other Home header now does. The destination still
            // takes the untouched category.
            HomeSectionHeader(title: HomeChannelName.cleaned(category.name), count: streams.count) {
                LiveCategoryDetailView(playlist: playlist, category: category)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(streams.prefix(20))) { stream in
                        LiveChannelTile(playlistId: playlist.id, stream: stream, isFavorite: favoriteLiveIdSet.contains(stream.streamId)) { selected, _ in
                            presentLiveStream(selected, history: nil)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
        }
        .sectionAppear()
    }

    // MARK: - Recompute (off-main, mirrors the tabs' pattern)

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else {
            featured = []
            topRatedMovies = []
            topRatedSeries = []
            newMovies = []
            newSeries = []
            return
        }

        let vodCats = contentStore.vodCategories.filter { !vodHiddenIds.contains($0.id) }
        let seriesCats = contentStore.seriesCategories.filter { !seriesHiddenIds.contains($0.id) }
        let vodItems = contentStore.vodStreams
        let seriesList = contentStore.seriesItems

        let result = await Task.detached(priority: .userInitiated) { () -> HomeComputed in
            let visibleVODCatIds = Set(vodCats.map(\.id))
            let visibleSeriesCatIds = Set(seriesCats.map(\.id))

            // Round 7 (performance): ONE pass per content type. Round 5
            // ran four separate passes over each array (featured /
            // top-rated / newest / collage), and every pass re-parsed
            // every item's rating string and added timestamp — on the
            // owner's 22,318-movie catalog that is ~90k string parses
            // per recompute, multiplied again by the four duplicate
            // triggers. Now each item's score and timestamp are parsed
            // exactly once into prebuilt tuples; the sorts below only
            // compare the parsed values.
            //
            // Featured rule (unchanged): rated items WITH artwork, true
            // backdrops first, then by the round-3 normalized rating.
            // Note the catalog sync does not store backdrop paths (they
            // arrive with detail loads), so on a fresh catalog the pool
            // is poster-art items — always real catalog art, never
            // stock imagery.
            var featuredPool: [(entry: FeaturedEntry, hasBackdrop: Bool, score: Double)] = []
            var movieScores: [(DBVODStream, Double)] = []
            var movieNewest: [(DBVODStream, Int)] = []
            for item in vodItems where visibleVODCatIds.contains(item.stream.categoryId ?? "") {
                let movie = item.stream
                if let score = ContentRating.normalizedRating10(rating: movie.rating, rating5Based: movie.rating5Based) {
                    movieScores.append((movie, score))
                    let backdrop = movie.backdropPath?.trimmingCharacters(in: .whitespaces)
                    let poster = movie.streamIcon?.trimmingCharacters(in: .whitespaces)
                    let hasBackdrop = !(backdrop?.isEmpty ?? true)
                    if hasBackdrop || !(poster?.isEmpty ?? true) {
                        featuredPool.append((.movie(movie), hasBackdrop, score))
                    }
                }
                if let ts = movie.added.flatMap(Int.init) {
                    movieNewest.append((movie, ts))
                }
            }

            var seriesScores: [(DBSeries, Double)] = []
            var seriesNewest: [(DBSeries, Int)] = []
            for item in seriesList where visibleSeriesCatIds.contains(item.series.categoryId ?? "") {
                let series = item.series
                if let score = ContentRating.normalizedRating10(rating: series.rating, rating5Based: series.rating5Based) {
                    seriesScores.append((series, score))
                    let backdrop = series.backdropPath?.trimmingCharacters(in: .whitespaces)
                    let poster = series.cover?.trimmingCharacters(in: .whitespaces)
                    let hasBackdrop = !(backdrop?.isEmpty ?? true)
                    if hasBackdrop || !(poster?.isEmpty ?? true) {
                        featuredPool.append((.series(series), hasBackdrop, score))
                    }
                }
                if let ts = series.lastModified.flatMap(Int.init) {
                    seriesNewest.append((series, ts))
                }
            }

            // Sorts run over the prebuilt tuples only (no re-parsing in
            // comparators). Top Rated = the tabs' exact ranking,
            // rating-bearing items only, capped at 10 for the numerals.
            // New = the tabs' exact rule: only records whose added /
            // lastModified timestamp actually parses take part.
            // Build 98 (C): rating order is (tier, score desc) —
            // the exact-10.0 placeholder block no longer outranks
            // real sub-10 scores (see ContentRating.rankingTier).
            // Build 98 (D): the featured pool then dedupes by
            // title — the provider's per-edition rows ([FHD]/[MOD]/
            // [GR]/[IT]…) are separate records of ONE film, and the
            // build-97 hero carousel showed the same title five
            // times. The first (best-artwork, highest-ranked)
            // edition per title key survives; the per-entry
            // shuffle downstream is unchanged.
            var seenFeaturedTitles = Set<String>()
            let featured = featuredPool
                .sorted { a, b in
                    if a.hasBackdrop != b.hasBackdrop { return a.hasBackdrop }
                    let ta = ContentRating.rankingTier(normalizedValue: a.score)
                    let tb = ContentRating.rankingTier(normalizedValue: b.score)
                    if ta != tb { return ta < tb }
                    return a.score > b.score
                }
                .filter { seenFeaturedTitles.insert($0.entry.dedupeKey).inserted }
                .prefix(8)
                .map(\.entry)
            let topMovies = movieScores
                .sorted { a, b in
                    let ta = ContentRating.rankingTier(normalizedValue: a.1)
                    let tb = ContentRating.rankingTier(normalizedValue: b.1)
                    if ta != tb { return ta < tb }
                    return a.1 > b.1
                }
                .prefix(10)
                .map(\.0)
            let topSeries = seriesScores
                .sorted { a, b in
                    let ta = ContentRating.rankingTier(normalizedValue: a.1)
                    let tb = ContentRating.rankingTier(normalizedValue: b.1)
                    if ta != tb { return ta < tb }
                    return a.1 > b.1
                }
                .prefix(10)
                .map(\.0)
            let newestMovies = movieNewest
                .sorted { $0.1 > $1.1 }
                .prefix(15)
                .map(\.0)
            let newestSeries = seriesNewest
                .sorted { $0.1 > $1.1 }
                .prefix(15)
                .map(\.0)

            return HomeComputed(
                featured: featured,
                topRatedMovies: topMovies,
                topRatedSeries: topSeries,
                newMovies: newestMovies,
                newSeries: newestSeries
            )
        }.value

        guard !Task.isCancelled else { return }
        // Build 99 (speed): the post-pass mutates LOCALS and the
        // five @States are written exactly once, at the end, and
        // only when their content actually changed. This pass
        // used to write them ~20 times per run (initial publish,
        // shared-store overwrites, finished/parental filters,
        // dedupe, hero pin), each write re-diffing the whole
        // ~40-section Home tree.
        var featuredLocal = result.featured
        var topRatedMoviesLocal = result.topRatedMovies
        var topRatedSeriesLocal = result.topRatedSeries
        var newMoviesLocal = result.newMovies
        var newSeriesLocal = result.newSeries
        let resetHeroIndex = applySharedShelvesAndHistoryRules(
            featured: &featuredLocal,
            topRatedMovies: &topRatedMoviesLocal,
            topRatedSeries: &topRatedSeriesLocal,
            newMovies: &newMoviesLocal,
            newSeries: &newSeriesLocal
        )
        if featured != featuredLocal { featured = featuredLocal }
        if topRatedMovies != topRatedMoviesLocal { topRatedMovies = topRatedMoviesLocal }
        if topRatedSeries != topRatedSeriesLocal { topRatedSeries = topRatedSeriesLocal }
        if newMovies != newMoviesLocal { newMovies = newMoviesLocal }
        if newSeries != newSeriesLocal { newSeries = newSeriesLocal }
        if resetHeroIndex { featuredIndex = 0 }
    }

    /// B6/B10/C6 post-pass (main actor, cheap set/array work only):
    /// shared store rankings preferred over this view's own pass;
    /// hero fallback to newest-with-artwork; hero rotation
    /// (finished titles excluded, daily exposure cap 3, not-yet-shown
    /// preferred). Build 66 (W3): ranked pools are rating-only
    /// (no unrated top-up), and every pool is parental-filtered
    /// before the cross-row dedupe runs.
    /// Build 99 (speed): operates on the caller's LOCAL copies
    /// (inout) instead of the @States; returns the hero pin's
    /// index-reset request so the caller can publish first and
    /// reset the carousel index second, in the original order.
    private func applySharedShelvesAndHistoryRules(
        featured: inout [FeaturedEntry],
        topRatedMovies: inout [DBVODStream],
        topRatedSeries: inout [DBSeries],
        newMovies: inout [DBVODStream],
        newSeries: inout [DBSeries]
    ) -> Bool {
        let visibleVOD = Set(contentStore.vodCategories.filter { !vodHiddenIds.contains($0.id) }.map(\.id))
        let visibleSeries = Set(contentStore.seriesCategories.filter { !seriesHiddenIds.contains($0.id) }.map(\.id))

        let sharedMovies = contentStore.sharedTopRatedMovies.filter { visibleVOD.contains($0.categoryId ?? "") }
        if !sharedMovies.isEmpty { topRatedMovies = Array(sharedMovies.prefix(10)) }
        let sharedSeries = contentStore.sharedTopRatedSeries.filter { visibleSeries.contains($0.categoryId ?? "") }
        if !sharedSeries.isEmpty { topRatedSeries = Array(sharedSeries.prefix(10)) }
        let sharedNewMovies = contentStore.sharedNewestMovies.filter { visibleVOD.contains($0.categoryId ?? "") }
        if !sharedNewMovies.isEmpty { newMovies = Array(sharedNewMovies.prefix(15)) }
        let sharedNewSeries = contentStore.sharedNewestSeries.filter { visibleSeries.contains($0.categoryId ?? "") }
        if !sharedNewSeries.isEmpty { newSeries = Array(sharedNewSeries.prefix(15)) }

        // Build 66 (W3, Home-6): the unrated top-up merge is
        // REMOVED. Both ranked pools (this view's pass and the
        // shared store's) only ever contain items with a real
        // normalized rating; nothing unrated is merged in to fill
        // the rail. When fewer than 3 rated items remain, the
        // popular rails' body gates (count >= 3) hide the rail —
        // an honest short rail is never padded with unrated picks.

        let finishedMovieIds = Set(recentHistory.filter {
            $0.type == "vod" && $0.durationMs > 0 && Double($0.lastTimeMs) / Double($0.durationMs) >= 0.98
        }.compactMap { Int($0.streamId) })
        let finishedSeriesIds = Set(recentHistory.filter {
            $0.type == "series" && $0.durationMs > 0 && Double($0.lastTimeMs) / Double($0.durationMs) >= 0.98
        }.compactMap { $0.seriesId.flatMap(Int.init) ?? Int($0.streamId) })
        featured = featured.filter { entry in
            switch entry {
            case .movie(let m): return !finishedMovieIds.contains(m.streamId)
            case .series(let s): return !finishedSeriesIds.contains(s.seriesId)
            }
        }
        if featured.count < 3 {
            let have = Set(featured.map(\.id))
            for movie in newMovies where !have.contains("movie_\(movie.playlistId)_\(movie.streamId)") {
                if movie.streamIcon?.isEmpty == false || movie.backdropPath?.isEmpty == false {
                    featured.append(.movie(movie))
                }
                if featured.count >= 5 { break }
            }
            if featured.count < 3 {
                for series in newSeries where !have.contains("series_\(series.playlistId)_\(series.seriesId)") {
                    if series.cover?.isEmpty == false || series.backdropPath?.isEmpty == false {
                        featured.append(.series(series))
                    }
                    if featured.count >= 5 { break }
                }
            }
        }
        let dayKey = "home.heroExposure." + String(Int(Date().timeIntervalSince1970) / 86_400)
        var exposure = UserDefaults.standard.dictionary(forKey: dayKey) as? [String: Int] ?? [:]
        let capped = featured.filter { (exposure[$0.id] ?? 0) < 3 }
        if !capped.isEmpty { featured = capped }
        featured.sort { (exposure[$0.id] ?? 0) < (exposure[$1.id] ?? 0) }
        for entry in featured { exposure[entry.id, default: 0] += 1 }
        UserDefaults.standard.set(exposure, forKey: dayKey)

        // Build 66 (W3): the Because-you-watched picks block and
        // the New-episodes derivation that used to run here are
        // deleted with their shelves (Critic kills) — no genre
        // inference over watch history remains on Home.

        // Build 92 (a01 F2): the "New since your last visit"
        // derivation is DELETED — its shelf was removed in an
        // earlier design round and the array had no reader;
        // the visit stamp it compared against is gone too.

        // Build 66 (W3, item 17 — Home half of the parental-lock
        // leak fix): every Home pool drops items whose category is
        // blocked by ParentalControlStore — the SAME verdict the
        // detail pages enforce (MovieDetailView's guard) — so a
        // locked category's titles/posters never render on Home at
        // all. One filter per pool, here in the recompute pass,
        // never per-cell. Session-unlocked categories pass (the
        // store's verdict already accounts for the unlock).
        let parental = ParentalControlStore.shared
        featured = featured.filter { entry in
            switch entry {
            case .movie(let movie):
                return !parental.isBlocked(playlistId: playlist.id, type: "vod", categoryId: movie.categoryId)
            case .series(let series):
                return !parental.isBlocked(playlistId: playlist.id, type: "series", categoryId: series.categoryId)
            }
        }
        topRatedMovies = topRatedMovies.filter {
            !parental.isBlocked(playlistId: playlist.id, type: "vod", categoryId: $0.categoryId)
        }
        topRatedSeries = topRatedSeries.filter {
            !parental.isBlocked(playlistId: playlist.id, type: "series", categoryId: $0.categoryId)
        }
        newMovies = newMovies.filter {
            !parental.isBlocked(playlistId: playlist.id, type: "vod", categoryId: $0.categoryId)
        }
        newSeries = newSeries.filter {
            !parental.isBlocked(playlistId: playlist.id, type: "series", categoryId: $0.categoryId)
        }

        // Build 61 fixer (F-3): the O1 cross-row dedupe runs LAST in
        // the assembly, over the final shelf arrays.
        applyCrossRowDedupe(featured: featured, topRatedMovies: &topRatedMovies, topRatedSeries: &topRatedSeries)

        // Build 91 (O5): the hero order pin runs after the
        // dedupe — the FINAL word on the featured array.
        return applyHeroOrderPin(featured: &featured)
    }

    /// Build 91 (O5, owner — the same pictures every entry;
    /// "المفروض عشوائي كل ما تدخل"): on a fresh entry the
    /// finalized featured order is shuffled ONCE and pinned
    /// by entry id; every later recompute in the same visit
    /// re-applies the pin (survivors keep their pinned
    /// order; newcomers append in pipeline order and join
    /// the pin), so a mid-visit data refresh can neither
    /// re-deal the hero nor change which card he is looking
    /// at. Only the hero order is pinned — the Most Popular
    /// rails keep their ranked order and Continue Watching
    /// is untouched.
    /// Build 99 (speed): sorts the caller's LOCAL featured
    /// array; returns true when the caller must reset the
    /// carousel index to 0 after publishing it.
    private func applyHeroOrderPin(featured: inout [FeaturedEntry]) -> Bool {
        guard featured.count > 1 else {
            // A one-card (or empty) hero has no order to
            // pin; an entry shuffle stays pending until a
            // real pool lands.
            if featured.count == 1 {
                heroOrderPin = featured.map(\.id)
            }
            return false
        }
        if heroEntryShufflePending {
            heroOrderPin = featured.map(\.id).shuffled()
            heroEntryShufflePending = false
            let rank = Dictionary(
                uniqueKeysWithValues: heroOrderPin.enumerated().map { ($0.element, $0.offset) }
            )
            featured.sort { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
            // Start the visit on the new first card; the
            // suppression flag keeps this programmatic move
            // from reading as a user swipe (no 12 s pause).
            if featuredIndex != 0 {
                suppressCarouselPause = true
                return true
            }
            return false
        }
        // Same visit: re-apply the pin over the rebuilt pool.
        let pinnedIds = Set(heroOrderPin)
        var nextPin = heroOrderPin
        for entry in featured where !pinnedIds.contains(entry.id) {
            nextPin.append(entry.id)
        }
        heroOrderPin = nextPin
        let rank = Dictionary(
            uniqueKeysWithValues: heroOrderPin.enumerated().map { ($0.element, $0.offset) }
        )
        featured.sort { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
        return false
    }
}

// MARK: - Continue Watching rail (extracted, build 95 speed)

/// Build 95 (speed): Home's merged Continue Watching rail as
/// its OWN view struct (see `mergedContinueRail` in HomeView
/// for the measured reasons). Layout, content, destinations
/// and gestures are the pre-extraction rail's, verbatim —
/// with ONE structural change: the card stack is a
/// `LazyHStack`, like every other horizontal rail on this
/// screen (the popular and live rails already were). The old
/// eager `HStack` instantiated all ten wide cards — each with
/// up to two CachedImage layers — the moment the section
/// scrolled into the vertical LazyVStack, however far off the
/// horizontal edge they sat; spacing (16) and alignment are
/// the HStack's own defaults carried over, so the rendered
/// row is unchanged.
private struct HomeContinueRail: View {
    let playlist: Playlist
    let items: [DBWatchHistory]
    /// The `.task` trigger for next-episode label resolution:
    /// the history ids in order — the same change set the old
    /// joined-string id fired on, without building the joined
    /// string on every body pass.
    let historyIDs: [String]
    let vodByStreamID: [String: DBVODStream]
    let seriesByID: [String: DBSeries]
    let nextLabels: [String: String]
    let isFirstSession: Bool
    let onPresent: (DBWatchHistory) -> Void
    let onRemove: (DBWatchHistory) -> Void
    let onResolveNextLabels: () async -> Void

    @ViewBuilder
    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                hairline
                HomeSectionHeader(title: L("continue_watching.title"), count: items.count) {
                    WatchHistoryListView(playlist: playlist, typeFilter: nil) { item in
                        onPresent(item)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(items) { item in
                            HistoryCard(
                                // shahid-style: wider 16:9 cards.
                                cardWidth: 232,
                                item: item,
                                backdropURL: backdropURL(for: item),
                                metaText: metaText(for: item),
                                // Build 96 (GAPS Home #10): the
                                // visible ✕ on the card — removal
                                // is no longer long-press-only.
                                onRemove: { onRemove(item) }
                            )
                            .onTapGesture {
                                onPresent(item)
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    onRemove(item)
                                } label: {
                                    Label(L("continue_watching.remove"), systemImage: "xmark.circle")
                                }
                            }
                            // Build 96 (GAPS Home #11): the
                            // VoiceOver support the shared
                            // ContinueWatchingRow cards have had
                            // since build 92 — one combined
                            // button element, the default action
                            // resumes, Remove is a named action.
                            // Home's re-implemented rail had
                            // neither, so VoiceOver users could
                            // not use it at all. The label mirrors
                            // the shared row's (including its
                            // build-95 title/subtitle dedupe).
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(
                                [item.title, item.secondaryTitle == item.title ? nil : item.secondaryTitle, metaText(for: item)]
                                    .compactMap { $0 }
                                    .filter { !$0.isEmpty }
                                    .joined(separator: ", ")
                            )
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { onPresent(item) }
                            .accessibilityAction(named: Text(verbatim: L("continue_watching.remove"))) {
                                onRemove(item)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }
            .padding(.vertical, 12)
            .task(id: historyIDs) { await onResolveNextLabels() }
        } else if isFirstSession {
            // Build 93 (C5#4): first-ever session — the rail
            // explains where it will live instead of leaving
            // the middle of Home silently empty.
            placeholder
        }
    }

    /// Build 93 (C5#4): the first-session placeholder — the
    /// rail's own header (See-all into the history list, as
    /// the real rail) over one honest line.
    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            hairline
            HomeSectionHeader(title: L("continue_watching.title")) {
                WatchHistoryListView(playlist: playlist, typeFilter: nil) { item in
                    onPresent(item)
                }
            }
            Text(L("home.continue.placeholder"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
        .padding(.vertical, 12)
        .sectionAppear()
    }

    /// HomeView.homeHairline's exact rule, carried here
    /// because the original is a HomeView member.
    private var hairline: some View {
        // shahid-style: no hairline between rows (see homeHairline).
        Color.clear
            .frame(height: 0)
            .accessibilityHidden(true)
    }

    private func vodRecord(for item: DBWatchHistory) -> DBVODStream? {
        vodByStreamID[item.streamId]
    }

    private func seriesRecord(for item: DBWatchHistory) -> DBSeries? {
        guard let seriesId = item.seriesId else { return nil }
        return seriesByID[seriesId]
    }

    /// The item's real 16:9 backdrop when its catalog record
    /// carries one (ContinueWatchingRow's exact rule — backdrops
    /// arrive with detail loads, so this is nil for a fresh
    /// catalog and the card uses its poster treatment instead).
    private func backdropURL(for item: DBWatchHistory) -> URL? {
        let backdrop: String?
        switch item.type {
        case "vod": backdrop = vodRecord(for: item)?.backdropPath
        case "series": backdrop = seriesRecord(for: item)?.backdropPath
        default: backdrop = nil
        }
        guard let raw = backdrop?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return ArtworkURL.url(from: raw)
    }

    /// Card meta line: a series with a resolved successor shows
    /// its "Next • S02 E05" label (ContinueSeriesRow's rule);
    /// otherwise "2026 • Drama" from the record's own fields
    /// (ContinueWatchingRow's rule). Nothing is derived or invented.
    private func metaText(for item: DBWatchHistory) -> String? {
        if item.type == "series", let seriesId = item.seriesId,
           let label = nextLabels[seriesId] {
            return L("series.continue.next_format", label)
        }
        let releaseDate: String?
        let genre: String?
        switch item.type {
        case "vod":
            releaseDate = vodRecord(for: item)?.releaseDate
            genre = vodRecord(for: item)?.genre
        case "series":
            releaseDate = seriesRecord(for: item)?.releaseDate
            genre = seriesRecord(for: item)?.genre
        default:
            return nil
        }
        var parts: [String] = []
        if let year = DetailFormatting.year(from: releaseDate) { parts.append(year) }
        if let first = DetailFormatting.genreList(genre).first { parts.append(first) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
}

private struct HomeComputed: Equatable {
    let featured: [FeaturedEntry]
    let topRatedMovies: [DBVODStream]
    let topRatedSeries: [DBSeries]
    let newMovies: [DBVODStream]
    let newSeries: [DBSeries]
}

/// The single recompute trigger token (round 7): one Equatable value
/// combining every input the Home pass depends on, so one change set
/// runs the pass exactly once.
private struct HomeRecomputeToken: Equatable {
    let loaded: Bool
    let liveCount: Int
    let vodCount: Int
    let seriesCount: Int
    let historyCount: Int
    let live: Set<String>
    let vod: Set<String>
    let series: Set<String>
}

// MARK: - Featured entries

enum FeaturedEntry: Identifiable, Equatable {
    case movie(DBVODStream)
    case series(DBSeries)

    var id: String {
        switch self {
        case .movie(let movie): return "movie_\(movie.playlistId)_\(movie.streamId)"
        case .series(let series): return "series_\(series.playlistId)_\(series.seriesId)"
        }
    }

    var title: String {
        // Build 98 (D): the hero shows the CLEANED title like
        // every catalog surface — build 97's hero printed the raw
        // provider name ("Enola Holmes 3 (2026) [FHD]").
        switch self {
        case .movie(let movie): return CatalogDisplayTitle.cleaned(movie.name)
        case .series(let series): return CatalogDisplayTitle.cleaned(series.name)
        }
    }

    /// Build 98 (D): the edition-dedupe key for the featured
    /// pool (see MovieCatalogNaming.editionKey).
    var dedupeKey: String {
        switch self {
        case .movie(let movie):
            return MovieCatalogNaming.editionKey(name: movie.name, releaseDate: movie.releaseDate)
        case .series(let series):
            return MovieCatalogNaming.editionKey(name: series.name, releaseDate: series.releaseDate)
        }
    }

    /// Backdrop art when the record carries it (detail-loaded items),
    /// otherwise the poster/cover — always the item's own catalog art.
    /// Build 81 (item 5b): built through the lenient ArtworkURL
    /// parser — the strict URL(string:) dropped artwork whose path
    /// carries spaces or other unencoded characters.
    var artURL: URL? {
        switch self {
        case .movie(let movie):
            if let backdrop = movie.backdropPath?.trimmingCharacters(in: .whitespaces), !backdrop.isEmpty {
                return ArtworkURL.backdropURL(from: backdrop)
            }
            if let icon = movie.streamIcon?.trimmingCharacters(in: .whitespaces), !icon.isEmpty {
                return ArtworkURL.posterURL(from: icon)
            }
            return nil
        case .series(let series):
            if let backdrop = series.backdropPath?.trimmingCharacters(in: .whitespaces), !backdrop.isEmpty {
                return ArtworkURL.backdropURL(from: backdrop)
            }
            if let cover = series.cover?.trimmingCharacters(in: .whitespaces), !cover.isEmpty {
                return ArtworkURL.posterURL(from: cover)
            }
            return nil
        }
    }

    /// The item's POSTER art (2:3). Build 80 (item 6) built
    /// this as the wide hero's small thumbnail; since build 90
    /// (F1) it is the hero carousel's PRIMARY art — HeroPosterCard
    /// renders the poster first, fitted whole, and only falls
    /// back to the backdrop. Distinct from `artURL`, which
    /// prefers the backdrop.
    /// Build 95 (IMAGES, hero audit): this property still went
    /// through `ArtworkURL.url(from:)`, which serves a TMDB
    /// image at w500 — so the Home hero's main art was a
    /// 500×750 source decoded/displayed at ~816–915×1224–1374 px
    /// on a 3x phone (and more on larger surfaces), upscaled
    /// ~1.7x and soft, while the Movies/Series heroes requested
    /// the same art at w780 through `posterURL(from:)` and this
    /// type's own `artURL` poster fallback already used w780
    /// too. Now `posterURL(from:)` (TMDB w780; non-TMDB values
    /// pass through untouched, exactly as before). The hero
    /// prefetch in `warmHeroArt` reads this same property, so
    /// the warmed request stays identical to the render request.
    var posterURL: URL? {
        switch self {
        case .movie(let movie):
            if let icon = movie.streamIcon?.trimmingCharacters(in: .whitespaces), !icon.isEmpty {
                return ArtworkURL.posterURL(from: icon)
            }
            return nil
        case .series(let series):
            if let cover = series.cover?.trimmingCharacters(in: .whitespaces), !cover.isEmpty {
                return ArtworkURL.posterURL(from: cover)
            }
            return nil
        }
    }

    /// True when the record carries real backdrop art (16:9-shaped).
    /// Poster-only entries render CONTAINED in the carousel card
    /// (round 7 landscape rule: never fill-crop a 2:3 poster into a
    /// wide frame — it blows faces up to full-screen size).
    var hasBackdropArt: Bool {
        switch self {
        case .movie(let movie):
            if let backdrop = movie.backdropPath?.trimmingCharacters(in: .whitespaces), !backdrop.isEmpty {
                return true
            }
            return false
        case .series(let series):
            if let backdrop = series.backdropPath?.trimmingCharacters(in: .whitespaces), !backdrop.isEmpty {
                return true
            }
            return false
        }
    }

    var iconName: String {
        switch self {
        case .movie: return "film"
        case .series: return "play.tv"
        }
    }

    /// B6: the slide shows the item's REAL rating (normalized, the
    /// same rule as the ranked shelves); nil when the record has none.
    var ratingText: String? {
        switch self {
        case .movie(let movie):
            return ContentRating.normalizedDisplayText(rating: movie.rating, rating5Based: movie.rating5Based)
        case .series(let series):
            return ContentRating.normalizedDisplayText(rating: series.rating, rating5Based: series.rating5Based)
        }
    }

    /// "2024 • Action • 2h 5m" — only the parts the record actually
    /// carries; an item with no meta shows no line at all.
    var metaLine: String? {
        var parts: [String] = []
        switch self {
        case .movie(let movie):
            if let year = DetailFormatting.year(from: movie.releaseDate) { parts.append(year) }
            if let genre = DetailFormatting.genreList(movie.genre).first { parts.append(genre) }
            if let duration = DetailFormatting.seriesRuntime(movie.duration) {
                parts.append(duration)
            }
        case .series(let series):
            if let year = DetailFormatting.year(from: series.releaseDate) { parts.append(year) }
            if let genre = DetailFormatting.genreList(series.genre).first { parts.append(genre) }
            // Build 96 (X-5): series only — `episodeRunTime` is
            // per-episode, so qualify it; the movie case above
            // (a total duration) stays bare.
            if let runtime = DetailFormatting.seriesRuntime(series.episodeRunTime) { parts.append("\(runtime) · \(L("detail.runtime_per_episode"))") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
}


// MARK: - Home section header (build 87, owner decision — design 15)

/// The Apple-clean section header for HOME only: a small
/// semibold title in the primary color on the left, the
/// accent "See All ›" on the right, over the section's
/// hairline. The app's shared CinematicSectionHeader keeps
/// serving every other screen — this is Home's picked system,
/// applied to Home's sections only (design 15's discipline:
/// small gray headers, consistent margins, restrained accent).
/// Build 95 (dedup): HomeSectionHeader's title-only sibling —
/// the same title style and margins, with NO "See All" link.
/// Used by the sections whose See All duplicated another
/// entry on this same screen (the live favorites rail — the
/// top-bar star opens the same FavoritesView). The surviving
/// single entry is named at each call site.
private struct HomePlainSectionHeader: View {
    let title: String
    /// Build 96 (GAPS Home #17): optional real item count,
    /// rendered as HomeSectionHeader's badge.
    var count: Int? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let count, count > 0 {
                HomeCountBadge(count: count)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
    }
}

/// Build 96 (GAPS Home #17): the section-header count badge —
/// CinematicSectionHeader's badge treatment (accent capsule,
/// CatalogCountFormatter), shared by Home's two header styles
/// so a count reads identically on either.
private struct HomeCountBadge: View {
    let count: Int

    var body: some View {
        Text(CatalogCountFormatter.string(count))
            .font(AppTheme.fontBadge)
            // shahid-style: white text on red.
            .foregroundStyle(AppTheme.onAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(AppTheme.accent))
    }
}

private struct HomeSectionHeader<Destination: View>: View {
    let title: String
    /// Build 96 (GAPS Home #17): optional real item count —
    /// Home's headers carried none while the Live tab's shared
    /// header showed a count badge for the same kind of rail.
    /// Callers pass the rail array's own count; nil hides it.
    var count: Int? = nil
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title.crimsonUpper)
                // crimson-bold: heavy condensed uppercase row titles.
                .crimsonHeading(size: 22, text: title)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .layoutPriority(1)
            if let count, count > 0 {
                HomeCountBadge(count: count)
            }
            Spacer(minLength: 8)
            NavigationLink(destination: destination) {
                HStack(spacing: 4) {
                    Text(L("category.see_all"))
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                }
                .font(AppFont.font(.subheadline, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.vertical, 8)
                .padding(.leading, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }
}

