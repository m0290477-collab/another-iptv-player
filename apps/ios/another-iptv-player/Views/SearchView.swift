import SwiftUI

/// The app's ONE search system (opened from every tab's search
/// entry and from Home's top bar).
///
/// Round 10 redesign (owner, build 46 — the STRONG model): a big
/// Search title, ONE in-view search field, section pills
/// (Movie / Series / Live) and results in the app's card
/// language — poster cards for movies/series, logo rows for
/// channels. The old build used `.searchable`, whose field mounted
/// TWICE on focus (the doubled-field glitch in the owner's
/// recording); the field is now the shared `CatalogSearchField`.
/// Tapping a movie/series result opens its DETAIL page; tapping a
/// channel plays it and dismisses the search sheet cleanly.
///
/// Build 64 (B2, Search style 2 'Instant Overlay' — the owner's
/// pick): compact brand header instead of the big title, an All
/// tab covering the three types as rich rows (thumbnail /
/// year • genre / real rating) on every tab, and an empty-query
/// discovery state (recent searches + a Trending Now strip from
/// the shared top-rated lists).
///
/// Build 95 (W7, organization): the All tab renders its rows
/// GROUPED by content type in the app's one content order —
/// Live TV → Movies → Series, the dashboard tab order — under
/// headers carrying the tab names, each group preview-capped
/// with the same See All expansion. The filter pills follow
/// the same order. Nothing was added or removed: the All list
/// still renders exactly the merged results, only grouped.
struct SearchView: View {
    let playlist: Playlist
    @Binding var searchText: String
    /// Build 63 (item 15): the section the user opened search FROM.
    /// The pill row used to ALWAYS start on Movies, so searching
    /// from the Series tab hunted through the movies and "found
    /// nothing" for series titles until the user noticed and tapped
    /// the Series pill by hand — the owner's "I type a series name
    /// and it barely shows up". Each section's search entry passes
    /// its own filter (build 64, A4 completes the wiring: Movies
    /// passes .movies too); Home passes .all (build 64, B2).
    var initialFilter: SearchFilter = .all
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var selectedFilter: SearchFilter

    // Build 92 (a09 F12): the DEFAULT is .all — every call site
    // passes its own filter explicitly, and a future caller that
    // forgets lands on the unified search instead of silently
    // searching movies only.
    init(playlist: Playlist, searchText: Binding<String>, initialFilter: SearchFilter = .all) {
        self.playlist = playlist
        self.initialFilter = initialFilter
        self._searchText = searchText
        self._selectedFilter = State(initialValue: initialFilter)
    }
    /// Build 61 (B10, Q14): persisted recent queries (the ONE
    /// SearchHistoryStore — the same store Settings ▸ Storage
    /// clears), shown while the field is empty/short.
    @State private var historyQueries: [String] = SearchHistoryStore.queries
    @State private var historyRecordTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    /// The section pills: All / Live / Movies / Series — the
    /// dashboard's tab order (build 95, W7: the case order IS
    /// the pill order, and it now matches the one content order
    /// used for the All tab's groups). Build 64 (B2) adds the
    /// All tab — the unified instant search the owner picked
    /// (Search style 2). (Build 80, item 9: the Programmes pill
    /// went with the TV Guide/EPG removal.)
    enum SearchFilter: String, CaseIterable {
        case all, live, movies, series

        var displayName: String {
            switch self {
            case .all:    return L("search.all")
            case .movies: return L("dashboard.movies")
            case .series: return L("dashboard.series")
            case .live:   return L("dashboard.live")
            }
        }
    }

    /// Build 64 (B2): the trending strip's source — the store's
    /// shared top-rated lists (existing data only, nothing
    /// invented), merged by their real normalized scores.
    @ObservedObject private var contentStore = PlaylistContentStore.shared

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: AppTheme.spacing12) {
                // Build 64 (B2, Search style 2 'Instant Overlay'):
                // compact brand header — the same flame + wordmark
                // treatment as Home's top bar — instead of the old
                // big page title; the field + pills sit directly
                // under it and results update as the user types.
                HStack(spacing: 5) {
                    HStack(spacing: 5) {
                        // Build 95 (merge): static brand-gradient
                        // flame, matching Home's wordmark — the
                        // ONE breathing mark is GATE's
                        // FlameMarkView; FX-APP's AnimatedLogoMark
                        // was retired at merge.
                        Image(systemName: "flame.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(AppTheme.brandGradient)
                        Text("Super")
                        Text("X")
                            .foregroundColor(AppTheme.accent)
                    }
                    .font(.system(size: 20, weight: .black))
                    .latinBrandTracking(-0.5)
                    .foregroundStyle(.primary)
                    Spacer()
                    // Build 92 (a09): the Close button the sibling
                    // sheets carry — this sheet previously had no
                    // way out but a swipe.
                    Button(L("common.close")) { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .buttonStyle(PressOpacityButtonStyle())
                }

                CatalogSearchField(text: $searchText, placeholder: L("search.placeholder"), autofocus: true)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppTheme.spacing8) {
                        ForEach(SearchFilter.allCases, id: \.self) { filter in
                            PillChipButton(
                                title: filter.displayName,
                                isSelected: selectedFilter == filter
                            ) {
                                // Build 95 (PRO): pill taps carry
                                // the canonical selection haptic.
                                if selectedFilter != filter { Haptics.selection() }
                                selectedFilter = filter
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.top, AppTheme.spacing12)
            .padding(.bottom, AppTheme.spacing12)

            Divider()

            if debouncedQuery.count < 2 {
                if historyQueries.isEmpty && trendingItems.isEmpty {
                    // Build 95 (W6): the bare hint state takes the
                    // shared medallion treatment instead of a plain
                    // faded glyph + gray text. Same copy, same slot.
                    Spacer()
                    StateMedallionView(iconName: "magnifyingglass")
                        .padding(.bottom, 14)
                    Text(L("search.min_chars"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                } else {
                    // Build 64 (B2): the empty-query state is a
                    // scrollable discovery surface — recent
                    // searches (Q14, unchanged store/semantics) and
                    // the Trending Now poster strip from the
                    // catalog's real top-rated lists.
                    // Build 90 (B-SEARCH): the sections take the
                    // shared one-shot entrance (Motion tokens,
                    // Reduce Motion stilled).
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            // Build 95 (W7): ONE pre-search order —
                            // history first (the primary section),
                            // then the browse content (Trending).
                            if !historyQueries.isEmpty {
                                recentsSection
                                    .sectionAppear()
                            }
                            if !trendingItems.isEmpty {
                                trendingSection
                                    .sectionAppear()
                            }
                        }
                        .padding(.top, 10)
                        .padding(.bottom, 16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            } else {
                SearchResultsView(
                    playlist: playlist,
                    query: debouncedQuery,
                    filter: selectedFilter,
                    onPlayLive: { item, queue, sections in
                        playLive(item, queue: queue, sections: sections)
                    }
                )
            }
        }
        .onChange(of: searchText) { _, raw in
            debounceTask?.cancel()
            let q = raw.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { debouncedQuery = ""; return }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = q }
            }
        }
        .onChange(of: debouncedQuery) { _, q in
            // Q14: a query is recorded only after it SETTLES
            // (unchanged for 1.5 s) — intermediate keystroke
            // prefixes never land in the history.
            historyRecordTask?.cancel()
            guard q.count >= 2 else { return }
            historyRecordTask = Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    SearchHistoryStore.record(q)
                    historyQueries = SearchHistoryStore.queries
                }
            }
        }
        .onAppear { historyQueries = SearchHistoryStore.queries }
        .onDisappear {
            debounceTask?.cancel()
            historyRecordTask?.cancel()
        }
        .cinematicBackground()
    }

    // MARK: - Empty-query discovery (B2)

    /// Q14: recent searches, tap to re-run, one clear for the whole
    /// list (same store the Settings row clears).
    private var recentsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("searchhistory.title"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    SearchHistoryStore.clear()
                    historyQueries = []
                } label: {
                    Text(L("searchhistory.clear"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.accent)
                }
                .buttonStyle(PressScaleButtonStyle())
            }
            .padding(.horizontal, 16)
            ForEach(historyQueries, id: \.self) { item in
                Button {
                    searchText = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundStyle(.secondary)
                        Text(item)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityHint(L("searchhistory.rerun.hint"))
            }
        }
    }

    /// One trending entry: a top-rated movie or series from the
    /// store's shared rankings (real records, real scores only).
    private enum TrendingItem: Identifiable {
        case movie(DBVODStream)
        case series(DBSeries)

        var id: String {
            switch self {
            case .movie(let movie): return "vod:\(movie.streamId)"
            case .series(let series): return "series:\(series.seriesId)"
            }
        }

        var score: Double {
            switch self {
            case .movie(let movie):
                return ContentRating.normalizedRating10(rating: movie.rating, rating5Based: movie.rating5Based) ?? 0
            case .series(let series):
                return ContentRating.normalizedRating10(rating: series.rating, rating5Based: series.rating5Based) ?? 0
            }
        }
    }

    private var trendingItems: [TrendingItem] {
        let movies = contentStore.sharedTopRatedMovies.prefix(10).map(TrendingItem.movie)
        let series = contentStore.sharedTopRatedSeries.prefix(10).map(TrendingItem.series)
        return Array((movies + series).sorted { $0.score > $1.score }.prefix(12))
    }

    private var trendingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("search.trending"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(trendingItems.enumerated()), id: \.element.id) { index, item in
                        trendingCard(item, rank: index + 1)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollClipDisabled()
        }
        // Build 90 (B-SEARCH): warm the strip's posters with the
        // cards' EXACT render request (110×165, .fill, .shelf —
        // ListImagePrefetch's cache-key rule), so swiping the
        // strip never meets a placeholder storm. The cards render
        // poster/cover only (no backdrop chain) — the warm uses
        // the same single URL each card renders.
        .onAppear {
            let urls = trendingItems.compactMap { item -> URL? in
                switch item {
                case .movie(let movie): return ArtworkURL.posterURL(from: movie.streamIcon, displayWidth: 110)
                case .series(let series): return ArtworkURL.posterURL(from: series.cover, displayWidth: 110)
                }
            }
            ListImagePrefetch.start(
                urls: urls, width: 110, height: 165,
                contentMode: .fill, loadProfile: .shelf
            )
        }
    }

    @ViewBuilder
    private func trendingCard(_ item: TrendingItem, rank: Int) -> some View {
        switch item {
        case .movie(let movie):
            NavigationLink {
                MovieDetailView(playlist: playlist, movie: movie, queue: contentStore.sharedTopRatedMovies)
            } label: {
                RankedPosterCard(
                    rank: rank,
                    imageURL: ArtworkURL.posterURL(from: movie.streamIcon, displayWidth: 110),
                    title: movie.name,
                    ratingText: ContentRating.normalizedDisplayText(rating: movie.rating, rating5Based: movie.rating5Based),
                    metaText: searchMetaLine(year: DetailFormatting.year(from: movie.releaseDate), genre: movie.genre),
                    posterWidth: 110,
                    posterHeight: 165,
                    iconName: "film"
                )
            }
            .buttonStyle(PressScaleButtonStyle())
        case .series(let series):
            NavigationLink {
                SeriesDetailView(playlist: playlist, series: series)
            } label: {
                RankedPosterCard(
                    rank: rank,
                    imageURL: ArtworkURL.posterURL(from: series.cover, displayWidth: 110),
                    title: series.name,
                    ratingText: ContentRating.normalizedDisplayText(rating: series.rating, rating5Based: series.rating5Based),
                    metaText: searchMetaLine(year: DetailFormatting.year(from: series.releaseDate), genre: series.genre),
                    posterWidth: 110,
                    posterHeight: 165,
                    iconName: "play.tv"
                )
            }
            .buttonStyle(PressScaleButtonStyle())
        }
    }

    /// "2026 • Drama" from the record's own fields (same rule as
    /// Home's card meta line); nil when the record carries neither.
    private func searchMetaLine(year: String?, genre: String?) -> String? {
        var parts: [String] = []
        if let year { parts.append(year) }
        if let first = DetailFormatting.genreList(genre).first { parts.append(first) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    /// Play a channel result: present the player on the dashboard
    /// overlay, then dismiss the search sheet — the player is never
    /// left hidden behind the sheet (the old build presented without
    /// dismissing).
    private func playLive(
        _ item: LiveStreamWithCategory,
        queue: [DBLiveStream],
        sections: [LiveChannelCategorySection]
    ) {
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: queue,
                sections: sections,
                initialStream: item.stream,
                initialHistory: nil,
                subtitle: nil
            )
        }
        dismiss()
    }
}

// MARK: - Results

/// Build 64 (B2): one result on the All tab — a movie, series or
/// channel, rendered as a rich row with a type badge.
private enum UnifiedSearchResult: Identifiable {
    case movie(VODWithCategory)
    case series(SeriesWithCategory)
    case live(LiveStreamWithCategory)

    var id: String {
        switch self {
        case .movie(let item): return "vod:\(item.stream.streamId)"
        case .series(let item): return "series:\(item.series.seriesId)"
        case .live(let item): return "live:\(item.stream.streamId)"
        }
    }

    var title: String {
        switch self {
        case .movie(let item): return item.stream.name
        case .series(let item): return item.series.name
        case .live(let item): return item.stream.name
        }
    }
}

/// Build 92 (X2 #3): one PERSON result in global search — a name
/// matched over the catalog's stored cast/director fields, with
/// the number of visible titles (movies + series) carrying that
/// person. Coverage is exactly the records that carry people
/// data: series catalog-wide (the importer maps cast/director
/// at import, X2 #1) and movies after their detail enrichment
/// (the VOD list payload carries no cast). Nothing is invented —
/// no person appears who isn't in a stored record.
private struct PersonSearchHit: Identifiable, Equatable {
    let name: String
    let titleCount: Int
    var id: String { name.lowercased() }
}

private struct SearchResultsView: View {
    let playlist: Playlist
    let query: String
    let filter: SearchView.SearchFilter
    let onPlayLive: (LiveStreamWithCategory, [DBLiveStream], [LiveChannelCategorySection]) -> Void

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @ObservedObject private var parentalStore = ParentalControlStore.shared

    @State private var liveResults: [LiveStreamWithCategory] = []
    @State private var movieResults: [VODWithCategory] = []
    @State private var seriesResults: [SeriesWithCategory] = []
    /// Build 92 (X2 #3): the People slice of the current pass —
    /// published alongside the per-type slices, cleared with them
    /// when the query changes.
    @State private var peopleResults: [PersonSearchHit] = []
    /// Build 64 (B2): the All tab's merged results (one rich-row
    /// list across movies/series/live, relevance-merged).
    /// Build 95 (W7): rendered grouped by type (Live → Movies →
    /// Series); the merge itself is unchanged.
    @State private var allResults: [UnifiedSearchResult] = []
    /// Build 95 (W7): the All-tab content groups the user has
    /// expanded past the shared preview cap (See All). Reset
    /// whenever a new query invalidates the slices, alongside
    /// them in `runSearch`.
    @State private var expandedAllGroups: Set<SearchView.SearchFilter> = []
    /// Build 90 (B-SEARCH): a search pass is in flight. Starts
    /// true — this view exists only to search, so its honest
    /// first state is "searching", never "no results" — and the
    /// body shows the searching state instead of a false empty
    /// state while a pass runs (the old body flashed
    /// `ContentUnavailableView.search` on the first keystroke of
    /// every session, before the detached pass had landed).
    @State private var isSearching = true
    /// Build 90 (B-SEARCH): the query the per-type slices belong
    /// to. A new query invalidates every slice up front, so the
    /// All tab's progressive publishes can never mix two
    /// queries' rows in one merged list.
    @State private var slicesQuery = ""
    /// Build 90 (B-SEARCH): monotonic pass stamp. Overlapping
    /// passes (the five `.task` triggers below can coincide) may
    /// only publish while their stamp is still the latest.
    @State private var searchRunID = 0

    /// The play queue handed to the player shell: every live result.
    private var liveQueue: [DBLiveStream] { liveResults.map(\.stream) }

    /// Category sections for the player's channel browser, grouped
    /// in result order (single O(N) pass at tap time).
    private var liveSections: [LiveChannelCategorySection] {
        Self.liveSections(for: liveResults)
    }

    /// Build 64 (B2): parameterized so the All tab builds its
    /// queue/sections from ITS live subset, not `liveResults`.
    private static func liveSections(for items: [LiveStreamWithCategory]) -> [LiveChannelCategorySection] {
        var seen = Set<String>()
        var ids: [String] = []
        for item in items {
            let cid = item.stream.categoryId ?? "other"
            if seen.insert(cid).inserted { ids.append(cid) }
        }
        let grouped = Dictionary(grouping: items) { $0.stream.categoryId ?? "other" }
        return ids.compactMap { cid -> LiveChannelCategorySection? in
            guard let items = grouped[cid], let first = items.first else { return nil }
            return LiveChannelCategorySection(id: cid, title: first.categoryName, streams: items.map(\.stream))
        }
    }

    /// Whether the SELECTED section has no matches (the empty
    /// state is per-section, matching the pill model).
    /// Build 92 (X2 #3): on the All/Movies/Series pills a People
    /// hit also keeps the surface alive — the section renders
    /// above the title rows (and alone when the person's titles
    /// all sit under another pill; PersonTitlesView shows both
    /// types). The Live pill is channels only, as before.
    private var selectedIsEmpty: Bool {
        switch filter {
        case .all:    return allResults.isEmpty && peopleResults.isEmpty
        case .movies: return movieResults.isEmpty && peopleResults.isEmpty
        case .series: return seriesResults.isEmpty && peopleResults.isEmpty
        case .live:   return liveResults.isEmpty
        }
    }

    var body: some View {
        Group {
            if selectedIsEmpty {
                if isSearching || !contentStore.streamsLoaded {
                    // Searching (build 90, B-SEARCH): the same
                    // branded loading state the catalog-loading
                    // case always showed — showing a false "no
                    // results" while a pass is in flight (or the
                    // catalog is still loading) makes it look to
                    // the user as if the content has disappeared.
                    // When the pass lands (or streamsLoaded flips
                    // and the .task below re-runs), the real state
                    // takes over.
                    VStack(spacing: 12) {
                        BrandedLoader()
                        Text(L("common.loading"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    noResultsState
                }
            } else {
                switch filter {
                case .all:    allList
                case .movies: movieList
                case .series: seriesList
                case .live:   liveList
                }
            }
        }
        .sectionAppear()
        .task(id: query) { await runSearch() }
        .task(id: filter) { await runSearch() }
        .task(id: hiddenStore.version) { await runSearch() }
        .task(id: parentalStore.version) { await runSearch() }
        .task(id: contentStore.streamsLoaded) { await runSearch() }
    }

    /// Build 90 (B-SEARCH): the no-results state in the app's own
    /// design language — the same icon + type treatment as this
    /// page's min-chars hint (the system `ContentUnavailableView`
    /// was the last default-looking surface in search). The query
    /// is echoed under the message.
    private var noResultsState: some View {
        // Build 95 (PRO): the no-results state now follows the
        // ONE EmptyStateView discipline — glyph in an elevated
        // circle, .medium symbol, spacing-scale rhythm — while
        // keeping this page's query echo.
        VStack(spacing: 0) {
            Spacer()
            // Build 95 (W6): shared medallion treatment, matching
            // the min-chars hint above — same copy and query echo.
            StateMedallionView(iconName: "magnifyingglass")
                .padding(.bottom, 14)
            Text(L("list.no_result"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(query)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppTheme.spacing32)
                .padding(.top, 2)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: People section (build 92, X2 #3)

    /// The People section, rendered above the title rows on the
    /// All/Movies/Series lists: names matched over the catalog's
    /// stored cast/director fields, each with its visible title
    /// count. A tap opens the person's filmography
    /// (PersonTitlesView — the same surface the detail pages
    /// route to), making people browsing reachable from the
    /// front door instead of only from inside a detail page.
    @ViewBuilder
    private var peopleSection: some View {
        if !peopleResults.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("search.people"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                ForEach(peopleResults) { person in
                    personRow(person)
                }
            }
        }
    }

    private func personRow(_ person: PersonSearchHit) -> some View {
        NavigationLink {
            PersonTitlesView(playlist: playlist, person: person.name)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(AppTheme.accent.opacity(0.85))
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(person.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(L("search.people_count_format", person.titleCount))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
    }

    // MARK: Result lists (build 64, B2 — rich rows)

    /// Build 64 (B2): Search style 2 replaces the poster grids
    /// with rich rows everywhere — thumbnail, title, year • genre
    /// meta, real rating badge, and (on the All tab) a type badge.
    /// Build 95 (W7): the All tab, GROUPED by content type in
    /// the one content order — Live TV → Movies → Series (the
    /// dashboard tab order, the pill order). Before, the merged
    /// list interleaved the three types by relevance, so a type
    /// was scattered through the whole scroll with no header and
    /// no way to expand just it. Each group now renders under
    /// its tab-name header (empty groups render NO header),
    /// preview-capped at the SAME limit with the SAME See All
    /// expansion, and its rows are the single-type lists' rows
    /// verbatim (no per-row type badge — the header names the
    /// type now). Within a group the merged relevance order is
    /// preserved, and every merged result still renders exactly
    /// once, in exactly one group. The people section above the
    /// groups is untouched.
    private var allList: some View {
        let liveItems = allResults.compactMap { result -> LiveStreamWithCategory? in
            if case .live(let item) = result { return item } else { return nil }
        }
        let movieQueue = allResults.compactMap { result -> DBVODStream? in
            if case .movie(let item) = result { return item.stream } else { return nil }
        }
        // Build 90 (B-SEARCH): the live queue + category sections
        // are built ONCE per list render — the old body rebuilt
        // them inside every live row's closure (an O(N) grouping
        // pass per row, O(N²) per render).
        let liveQueue = liveItems.map(\.stream)
        let sections = Self.liveSections(for: liveItems)
        // Build 95 (W7): the merged results split into their
        // three type groups ONCE per render, keeping each row's
        // merged-list offset for the prefetch window calls.
        let indexed = Array(allResults.enumerated())
        let liveGroup = indexed.filter { pair in
            if case .live(_) = pair.element { return true } else { return false }
        }
        let movieGroup = indexed.filter { pair in
            if case .movie(_) = pair.element { return true } else { return false }
        }
        let seriesGroup = indexed.filter { pair in
            if case .series(_) = pair.element { return true } else { return false }
        }
        return ScrollView {
            LazyVStack(spacing: 2) {
                peopleSection
                allContentGroup(.live, items: liveGroup, movieQueue: movieQueue, liveQueue: liveQueue, sections: sections)
                allContentGroup(.movies, items: movieGroup, movieQueue: movieQueue, liveQueue: liveQueue, sections: sections)
                allContentGroup(.series, items: seriesGroup, movieQueue: movieQueue, liveQueue: liveQueue, sections: sections)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    /// Build 95 (W7): ONE content group on the All tab — the
    /// shared header / cap / expand treatment every content
    /// group gets. The header (the group's tab name, in the
    /// same type style as the People header) renders
    /// only when the group is non-empty. An unexpanded group
    /// shows the shared preview cap and, when it holds more, a
    /// See All button that expands it inline to the full group;
    /// the single-type pills remain the full filtered views.
    @ViewBuilder
    private func allContentGroup(
        _ groupFilter: SearchView.SearchFilter,
        items: [(offset: Int, element: UnifiedSearchResult)],
        movieQueue: [DBVODStream],
        liveQueue: [DBLiveStream],
        sections: [LiveChannelCategorySection]
    ) -> some View {
        if !items.isEmpty {
            let expanded = expandedAllGroups.contains(groupFilter)
            let visible = expanded ? items : Array(items.prefix(Self.allGroupPreviewLimit))
            HStack {
                Text(groupFilter.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !expanded && items.count > Self.allGroupPreviewLimit {
                    Button {
                        expandedAllGroups.insert(groupFilter)
                    } label: {
                        Text(L("category.see_all"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 2)
            ForEach(visible, id: \.element.id) { pair in
                Group {
                    switch pair.element {
                    case .movie(let item):
                        movieRow(item, queue: movieQueue, typeBadge: nil)
                    case .series(let item):
                        seriesRow(item, typeBadge: nil)
                    case .live(let item):
                        liveRow(item, queue: liveQueue, sections: sections, typeBadge: nil)
                    }
                }
                .onAppear { prefetchAllWindow(from: pair.offset) }
                .onDisappear { stopAllWindow(id: pair.element.id) }
            }
        }
    }

    private var movieList: some View {
        // Build 90 (B-SEARCH): the play queue is mapped ONCE per
        // render (the old body re-mapped the whole result array
        // inside every row's closure).
        let queue = movieResults.map(\.stream)
        return ScrollView {
            LazyVStack(spacing: 2) {
                peopleSection
                ForEach(Array(movieResults.enumerated()), id: \.element.id) { index, item in
                    movieRow(item, queue: queue, typeBadge: nil)
                        .onAppear { prefetchMovieWindow(from: index) }
                        .onDisappear { stopMovieWindow(streamId: item.stream.streamId) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var seriesList: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                peopleSection
                ForEach(Array(seriesResults.enumerated()), id: \.element.id) { index, item in
                    seriesRow(item, typeBadge: nil)
                        .onAppear { prefetchSeriesWindow(from: index) }
                        .onDisappear { stopSeriesWindow(seriesId: item.series.seriesId) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var liveList: some View {
        // Build 90 (B-SEARCH): queue + sections bound ONCE per
        // render — the computed properties re-ran their O(N)
        // passes on every row's closure before.
        let queue = liveQueue
        let sections = liveSections
        return ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(Array(liveResults.enumerated()), id: \.element.id) { index, item in
                    liveRow(item, queue: queue, sections: sections, typeBadge: nil)
                        .onAppear { prefetchLiveWindow(from: index) }
                        .onDisappear { stopLiveWindow(streamId: item.stream.streamId) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: Rows

    /// The landscape thumbnail URL for a rich row: the record's
    /// backdrop when it carries one, else its poster/cover.
    /// Build 90 (F7): parsed through the lenient ArtworkURL front
    /// door like every other artwork site — the strict parser
    /// dropped space-carrying provider paths to nil (a permanent
    /// placeholder, not a slow load).
    private func backdropURL(backdrop: String?, poster: String?) -> URL? {
        if let url = ArtworkURL.url(from: backdrop) { return url }
        return ArtworkURL.url(from: poster)
    }

    /// The ★ rating capsule (real normalized score only — rows
    /// without a valid score show nothing, never an invented one).
    @ViewBuilder
    private func ratingBadge(rating: String?, rating5Based: Double?) -> some View {
        if let text = ContentRating.normalizedDisplayText(rating: rating, rating5Based: rating5Based) {
            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(AppTheme.ratingGold)
                Text(text)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(AppTheme.surface, in: Capsule())
        }
    }

    /// The All tab's type capsule (Movie / Series / Live).
    private func typeBadge(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.bold))
            .foregroundStyle(AppTheme.accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(AppTheme.accent.opacity(0.15), in: Capsule())
    }

    /// "2026 • Drama" from the record's own fields; nil when it
    /// carries neither.
    private func rowMetaLine(year: String?, genre: String?) -> String? {
        var parts: [String] = []
        if let year { parts.append(year) }
        if let first = DetailFormatting.genreList(genre).first { parts.append(first) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    /// A movie rich row; tap opens the detail page with the
    /// result list as its player queue (round 14, B1 — unchanged).
    private func movieRow(_ item: VODWithCategory, queue: [DBVODStream], typeBadge badge: String?) -> some View {
        NavigationLink {
            MovieDetailView(playlist: playlist, movie: item.stream, queue: queue)
        } label: {
            HStack(spacing: 12) {
                CachedImage(
                    url: backdropURL(backdrop: item.stream.backdropPath, poster: item.stream.streamIcon),
                    width: 84,
                    height: 62,
                    cornerRadius: AppTheme.smallCornerRadius,
                    contentMode: .fill,
                    iconName: "film",
                    loadProfile: .grid
                )
                .background {
                    RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                        .fill(AppTheme.surface)
                }
                VStack(alignment: .leading, spacing: 3) {
                    // Build 90 (B-SEARCH): result titles wrap to
                    // two lines instead of truncating at one — the
                    // build-80 full-title rule the grids and rails
                    // already follow (meta/category stay one line).
                    Text(item.stream.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let meta = rowMetaLine(year: DetailFormatting.year(from: item.stream.releaseDate), genre: item.stream.genre) {
                        Text(meta)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(item.categoryName)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 5) {
                    ratingBadge(rating: item.stream.rating, rating5Based: item.stream.rating5Based)
                    if let badge { typeBadge(badge) }
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
    }

    /// A series rich row; tap opens the series detail page.
    private func seriesRow(_ item: SeriesWithCategory, typeBadge badge: String?) -> some View {
        NavigationLink {
            SeriesDetailView(playlist: playlist, series: item.series)
        } label: {
            HStack(spacing: 12) {
                CachedImage(
                    url: backdropURL(backdrop: item.series.backdropPath, poster: item.series.cover),
                    width: 84,
                    height: 62,
                    cornerRadius: AppTheme.smallCornerRadius,
                    contentMode: .fill,
                    iconName: "play.tv",
                    loadProfile: .grid
                )
                .background {
                    RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                        .fill(AppTheme.surface)
                }
                VStack(alignment: .leading, spacing: 3) {
                    // Build 90 (B-SEARCH): two-line title wrap
                    // (see movieRow).
                    Text(item.series.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let meta = rowMetaLine(year: DetailFormatting.year(from: item.series.releaseDate), genre: item.series.genre) {
                        Text(meta)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(item.categoryName)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 5) {
                    ratingBadge(rating: item.series.rating, rating5Based: item.series.rating5Based)
                    if let badge { typeBadge(badge) }
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
    }

    /// A channel row: the logo WHOLE (aspect-fit — the same clarity
    /// rule as Continue Watching), name + category, tap to play.
    /// Build 64 (B2): the LIVE capsule marks the Live TV type; on
    /// the All tab a type badge replaces it (same slot).
    private func liveRow(_ item: LiveStreamWithCategory, queue: [DBLiveStream], sections: [LiveChannelCategorySection], typeBadge badge: String?) -> some View {
        Button {
            onPlayLive(item, queue, sections)
        } label: {
            HStack(spacing: 12) {
                CachedImage(
                    // Build 95 (img integration): resolver URL, the
                    // same library-first logo the Live tiles render
                    // (was the raw panel icon, upscaled at 64x44).
                    url: ChannelLogoResolver.url(tvgId: item.stream.epgChannelId, name: item.stream.name, panelLogo: item.stream.streamIcon),
                    width: 64,
                    height: 44,
                    cornerRadius: AppTheme.smallCornerRadius,
                    contentMode: .fit,
                    iconName: "tv",
                    loadProfile: .grid
                )
                .background {
                    RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                        .fill(AppTheme.surface)
                }
                VStack(alignment: .leading, spacing: 2) {
                    // Build 90 (B-SEARCH): two-line title wrap
                    // (see movieRow).
                    Text(item.stream.name)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(item.categoryName)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    // Build 92 (feature): the provider channel
                    // number under the name — the same line the
                    // Live tiles render.
                    if let number = item.stream.channelNumber {
                        Text(L("channels.number_format", String(number)))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let badge {
                    typeBadge(badge)
                } else {
                    Text("LIVE")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(AppTheme.accent, in: Capsule())
                }
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.accent)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
    }

    // MARK: Artwork window prefetch (build 90, B-SEARCH)

    /// Search rows never prefetched before build 90: a fast
    /// scroll through a long result list met the placeholder on
    /// every row and waited on the render path — the shelf
    /// placeholder-storm defect (D1) on the one surface that had
    /// no window warming at all. Each visible row now warms the
    /// next `ListImagePrefetch.scrollWindow` items with the rows'
    /// EXACT render requests (movie/series: the backdrop-chain
    /// URL at 84×62, .fill, .grid; live: the logo at 64×44, .fit,
    /// .grid — ListImagePrefetch's cache-key rule) and retracts
    /// its batch under a per-row key on disappear (the keyed API
    /// B-IMG added for the shelves, F5a).
    private func prefetchMovieWindow(from index: Int) {
        guard movieResults.indices.contains(index) else { return }
        let urls = movieResults[index...].dropFirst()
            .prefix(ListImagePrefetch.scrollWindow)
            .compactMap { backdropURL(backdrop: $0.stream.backdropPath, poster: $0.stream.streamIcon) }
        ListImagePrefetch.start(
            keyed: "search-movies-\(movieResults[index].stream.streamId)",
            urls: urls, width: 84, height: 62, contentMode: .fill, loadProfile: .grid
        )
    }

    /// Build 90 (fixer, opponent m4): every stop below takes
    /// the row's OWN identity, captured by its ForEach
    /// closure — never an index back into the results array.
    /// A new search can replace the results between a row's
    /// appear and its disappear; the old index-based key
    /// derivation then named a different row's batch, or fell
    /// out of bounds and skipped the stop entirely, leaving
    /// the batch orphaned in ListImagePrefetch's keyed
    /// dictionary. The stops are now unconditional: stopping
    /// a key that was never started is a no-op there.
    private func stopMovieWindow(streamId: Int) {
        ListImagePrefetch.stop(keyed: "search-movies-\(streamId)")
    }

    private func prefetchSeriesWindow(from index: Int) {
        guard seriesResults.indices.contains(index) else { return }
        let urls = seriesResults[index...].dropFirst()
            .prefix(ListImagePrefetch.scrollWindow)
            .compactMap { backdropURL(backdrop: $0.series.backdropPath, poster: $0.series.cover) }
        ListImagePrefetch.start(
            keyed: "search-series-\(seriesResults[index].series.seriesId)",
            urls: urls, width: 84, height: 62, contentMode: .fill, loadProfile: .grid
        )
    }

    private func stopSeriesWindow(seriesId: Int) {
        ListImagePrefetch.stop(keyed: "search-series-\(seriesId)")
    }

    private func prefetchLiveWindow(from index: Int) {
        guard liveResults.indices.contains(index) else { return }
        let urls = liveResults[index...].dropFirst()
            .prefix(ListImagePrefetch.scrollWindow)
            // Build 95 (img integration): warm the resolver URL —
            // the exact key liveRow renders (see above).
            .compactMap { ChannelLogoResolver.url(tvgId: $0.stream.epgChannelId, name: $0.stream.name, panelLogo: $0.stream.streamIcon) }
        ListImagePrefetch.start(
            keyed: "search-live-\(liveResults[index].stream.streamId)",
            urls: urls, width: 64, height: 44, contentMode: .fit, loadProfile: .grid
        )
    }

    private func stopLiveWindow(streamId: Int) {
        ListImagePrefetch.stop(keyed: "search-live-\(streamId)")
    }

    /// The All tab's window mixes both thumbnail kinds, so one
    /// row starts two batches — one per render size — under
    /// suffixed keys.
    private func prefetchAllWindow(from index: Int) {
        guard allResults.indices.contains(index) else { return }
        var vodURLs: [URL] = []
        var liveURLs: [URL] = []
        for result in allResults[index...].dropFirst().prefix(ListImagePrefetch.scrollWindow) {
            switch result {
            case .movie(let item):
                if let url = backdropURL(backdrop: item.stream.backdropPath, poster: item.stream.streamIcon) {
                    vodURLs.append(url)
                }
            case .series(let item):
                if let url = backdropURL(backdrop: item.series.backdropPath, poster: item.series.cover) {
                    vodURLs.append(url)
                }
            case .live(let item):
                // Build 95 (img integration): resolver URL, same
                // key as the All-tab live rows render.
                if let url = ChannelLogoResolver.url(tvgId: item.stream.epgChannelId, name: item.stream.name, panelLogo: item.stream.streamIcon) {
                    liveURLs.append(url)
                }
            }
        }
        let base = "search-all-\(allResults[index].id)"
        if !vodURLs.isEmpty {
            ListImagePrefetch.start(
                keyed: base + "-vod",
                urls: vodURLs, width: 84, height: 62, contentMode: .fill, loadProfile: .grid
            )
        }
        if !liveURLs.isEmpty {
            ListImagePrefetch.start(
                keyed: base + "-live",
                urls: liveURLs, width: 64, height: 44, contentMode: .fit, loadProfile: .grid
            )
        }
    }

    private func stopAllWindow(id: String) {
        let base = "search-all-\(id)"
        ListImagePrefetch.stop(keyed: base + "-vod")
        ListImagePrefetch.stop(keyed: base + "-live")
    }

    // MARK: Search engine

    /// Round 14 (B10): result cap for the selected section. The grids
    /// render lazily, but an uncapped match list on a ~100k-row
    /// catalog still costs a full sort + array per keystroke.
    private static var resultCap: Int { 300 }

    /// Build 95 (W7): the ONE preview cap for the All tab's
    /// content groups — every group (Live / Movies / Series)
    /// previews the same number of rows and expands the same
    /// way (See All, inline, to the full group).
    private static var allGroupPreviewLimit: Int { 5 }

    /// Round 14 (B10): only the SELECTED content type is searched
    /// (the old engine filtered and alphabetically sorted all three
    /// types on every keystroke, then showed one). Matching and
    /// ordering now use the catalog's existing relevance machinery
    /// (`CatalogTextSearch` — exact/prefix matches first), the same
    /// sort the store's per-category search applies, and results are
    /// capped at `resultCap`. Hidden categories stay excluded,
    /// and (build 66, item 17) so do parental-blocked categories —
    /// the filter lives inside the three per-type builders below,
    /// so the All tab's merged results (which are built FROM those
    /// builders) are covered by the same single place per type.
    /// Round 15 (C7) + build 61 (Q13): the per-type searches,
    /// extracted verbatim (build 64) so the single-type tabs and
    /// the All tab share ONE implementation. Title matching is
    /// typo-tolerant (fuzzy tier per Z8); people names match too —
    /// a movie/series whose cast/director list contains the query
    /// joins after the title matches.
    /// Build 66 (item 17): the category ids parental-lock blocks
    /// RIGHT NOW for one type — the exact `isBlocked` verdict the
    /// detail pages use (locked + PIN set + not session-unlocked),
    /// resolved to a set on the main actor (this view's context),
    /// mirroring how the hidden set is precomputed: the per-type
    /// searches run detached and `ParentalControlStore` is
    /// MainActor-isolated, so they receive the finished set.
    private func parentalBlockedIds(type: String) -> Set<String> {
        Set(parentalStore.lockedIds(playlistId: playlist.id, type: type).filter {
            parentalStore.isBlocked(playlistId: playlist.id, type: type, categoryId: $0)
        })
    }

    private static func searchMovies(source: [VODWithCategory], hidden: Set<String>, blocked: Set<String>, q: String) -> [VODWithCategory] {
        let titleMatches = source.filter {
            !hidden.contains($0.stream.categoryId ?? "")
                && !blocked.contains($0.stream.categoryId ?? "")
                && CatalogTextSearch.matchesFuzzy(search: q, text: $0.stream.name)
        }
        let titleIds = Set(titleMatches.map(\.stream.streamId))
        let peopleMatches = source.filter { item in
            !hidden.contains(item.stream.categoryId ?? "")
                && !blocked.contains(item.stream.categoryId ?? "")
                && !titleIds.contains(item.stream.streamId)
                && (DetailFormatting.peopleList(item.stream.cast) + DetailFormatting.peopleList(item.stream.director))
                    .contains { CatalogTextSearch.matches(search: q, text: $0) }
        }
        let ordered = CatalogTextSearch.sortVODByRelevance(titleMatches, search: q) + peopleMatches
        return Array(ordered.prefix(Self.resultCap))
    }

    private static func searchSeries(source: [SeriesWithCategory], hidden: Set<String>, blocked: Set<String>, q: String) -> [SeriesWithCategory] {
        let titleMatches = source.filter {
            !hidden.contains($0.series.categoryId ?? "")
                && !blocked.contains($0.series.categoryId ?? "")
                && CatalogTextSearch.matchesFuzzy(search: q, text: $0.series.name)
        }
        let titleIds = Set(titleMatches.map(\.series.seriesId))
        let peopleMatches = source.filter { item in
            !hidden.contains(item.series.categoryId ?? "")
                && !blocked.contains(item.series.categoryId ?? "")
                && !titleIds.contains(item.series.seriesId)
                && (DetailFormatting.peopleList(item.series.cast) + DetailFormatting.peopleList(item.series.director))
                    .contains { CatalogTextSearch.matches(search: q, text: $0) }
        }
        let ordered = CatalogTextSearch.sortSeriesByRelevance(titleMatches, search: q) + peopleMatches
        return Array(ordered.prefix(Self.resultCap))
    }

    private static func searchLive(source: [LiveStreamWithCategory], hidden: Set<String>, blocked: Set<String>, q: String) -> [LiveStreamWithCategory] {
        // Build 92 (a09 F1): the provider channel number matches
        // too — `channelNumber` has been on the stream model and
        // populated at import (from the provider `num`) all along;
        // the old H5 note claiming the models carried no number
        // field was stale. The multi-field fuzzy matcher covers
        // name + number together. Exact-number hits partition
        // FIRST (each group relevance-ranked) so a typed number
        // leads with its channel instead of competing with fuzzy
        // name matches for the cap.
        let visible = source.filter {
            !hidden.contains($0.stream.categoryId ?? "")
                && !blocked.contains($0.stream.categoryId ?? "")
        }
        let matched = visible.filter {
            CatalogTextSearch.matchesFuzzyAny(
                search: q,
                fields: [$0.stream.name, $0.stream.channelNumber.map(String.init)]
            )
        }
        let exactNumber = matched.filter {
            $0.stream.channelNumber.map { String($0) == q } ?? false
        }
        let rest = matched.filter {
            !($0.stream.channelNumber.map { String($0) == q } ?? false)
        }
        let ordered = CatalogTextSearch.sortLiveByRelevance(exactNumber, search: q)
            + CatalogTextSearch.sortLiveByRelevance(rest, search: q)
        return Array(ordered.prefix(Self.resultCap))
    }

    /// Build 92 (X2 #3): the People slice — every distinct person
    /// in the visible catalog whose name matches the query, with
    /// the count of visible titles carrying them. The scan runs
    /// over the same snapshots and the same hidden/blocked
    /// category exclusions as the per-type searches (a person in
    /// a hidden or parental-locked category never surfaces), and
    /// a person counts ONCE per title even when a record lists
    /// them as both cast and director. Name matching is the same
    /// `CatalogTextSearch.matches` the title people-match uses,
    /// so the section can never disagree with the title rows
    /// below it. Capped — a common surname on a huge catalog
    /// stays a section, not a directory.
    private static func searchPeople(
        movies: [VODWithCategory],
        series: [SeriesWithCategory],
        movieHidden: Set<String>, movieBlocked: Set<String>,
        seriesHidden: Set<String>, seriesBlocked: Set<String>,
        q: String
    ) -> [PersonSearchHit] {
        var displayNames: [String: String] = [:]
        var counts: [String: Int] = [:]
        func absorb(_ rawPeople: [String]) {
            var seenInTitle = Set<String>()
            for person in rawPeople {
                let key = person.lowercased()
                if displayNames[key] == nil { displayNames[key] = person }
                if seenInTitle.insert(key).inserted {
                    counts[key, default: 0] += 1
                }
            }
        }
        for item in movies
        where !movieHidden.contains(item.stream.categoryId ?? "")
            && !movieBlocked.contains(item.stream.categoryId ?? "") {
            absorb(
                DetailFormatting.peopleList(item.stream.cast)
                    + DetailFormatting.peopleList(item.stream.director)
            )
        }
        for item in series
        where !seriesHidden.contains(item.series.categoryId ?? "")
            && !seriesBlocked.contains(item.series.categoryId ?? "") {
            absorb(
                DetailFormatting.peopleList(item.series.cast)
                    + DetailFormatting.peopleList(item.series.director)
            )
        }
        let hits = counts.compactMap { (key, count) -> PersonSearchHit? in
            guard let name = displayNames[key],
                  CatalogTextSearch.matches(search: q, text: name) else { return nil }
            return PersonSearchHit(name: name, titleCount: count)
        }
        return Array(hits.sorted { a, b in
            if a.titleCount != b.titleCount { return a.titleCount > b.titleCount }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }.prefix(10))
    }

    /// Build 90 (B-SEARCH): one per-type landing of an All-tab
    /// pass — the three searches run concurrently and each
    /// publishes the moment IT lands, instead of the old single
    /// detached pass that held every type hostage to the slowest.
    /// Build 92 (X2 #3): the People slice rides the same group.
    private enum SearchPartial {
        case movies([VODWithCategory])
        case series([SeriesWithCategory])
        case live([LiveStreamWithCategory])
        case people([PersonSearchHit])
    }

    /// Build 64 (B2) merge, extracted verbatim (build 90) so an
    /// All pass can re-merge after EACH per-type landing: the
    /// three per-type lists merged by the catalog's own relevance
    /// tiering — exact → prefix → fuzzy — with each type's
    /// internal order as the final tiebreak, so the unified list
    /// is deterministic at every partial step and final.
    private static func mergeAll(
        movies: [VODWithCategory],
        series: [SeriesWithCategory],
        live: [LiveStreamWithCategory],
        q: String
    ) -> [UnifiedSearchResult] {
        var combined: [(result: UnifiedSearchResult, seq: Int)] = []
        var seq = 0
        // Build 95 (W7): the sequence tiebreak follows the one
        // content order — Live → Movies → Series — so equal-
        // relevance rows order the same way the All tab's
        // groups (and the pills, and the dashboard tabs) do,
        // instead of movies first as before.
        for item in live { combined.append((.live(item), seq)); seq += 1 }
        for item in movies { combined.append((.movie(item), seq)); seq += 1 }
        for item in series { combined.append((.series(item), seq)); seq += 1 }
        let merged = combined.sorted { a, b in
            let tierA = CatalogTextSearch.rankingTier(search: q, text: a.result.title)
            let tierB = CatalogTextSearch.rankingTier(search: q, text: b.result.title)
            if tierA != tierB { return tierA < tierB }
            let scoreA = CatalogTextSearch.fuzzyScore(search: q, text: a.result.title) ?? .max
            let scoreB = CatalogTextSearch.fuzzyScore(search: q, text: b.result.title) ?? .max
            if scoreA != scoreB { return scoreA < scoreB }
            return a.seq < b.seq
        }
        return Array(merged.prefix(Self.resultCap).map(\.result))
    }

    private func runSearch() async {
        let q = query
        // Build 90 (B-SEARCH): stamp this pass; only the latest
        // pass publishes (the five .task triggers can overlap).
        searchRunID += 1
        let runID = searchRunID
        if slicesQuery != q {
            // A new query invalidates every slice up front, so a
            // partial publish can never mix two queries' rows.
            slicesQuery = q
            liveResults = []
            movieResults = []
            seriesResults = []
            allResults = []
            peopleResults = []
            // Build 95 (W7): a new query also collapses the All
            // tab's groups back to the shared preview cap.
            expandedAllGroups = []
        }
        isSearching = true
        defer {
            // A superseded or cancelled pass leaves the flag to
            // the pass that replaced it.
            if runID == searchRunID && !Task.isCancelled { isSearching = false }
        }
        switch filter {
        case .all:
            // Build 90 (B-SEARCH): the three per-type searches
            // (the same helpers the tabs use) run CONCURRENTLY in
            // a task group; each landing publishes its slice and
            // re-merges the All list immediately — the unified
            // list grows type by type instead of arriving in one
            // late render gated on the slowest type. Per-type
            // slices are kept (not cleared), so switching to a
            // single-type pill mid-pass shows that type's rows
            // instantly while its own pass re-runs.
            let vodSource = contentStore.vodStreams
            let seriesSource = contentStore.seriesItems
            let liveSource = contentStore.liveStreams
            let vodHidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
            let seriesHidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
            let liveHidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
            let vodBlocked = parentalBlockedIds(type: "vod")
            let seriesBlocked = parentalBlockedIds(type: "series")
            let liveBlocked = parentalBlockedIds(type: "live")
            await withTaskGroup(of: SearchPartial.self) { group in
                group.addTask(priority: .userInitiated) {
                    .movies(Self.searchMovies(source: vodSource, hidden: vodHidden, blocked: vodBlocked, q: q))
                }
                group.addTask(priority: .userInitiated) {
                    .series(Self.searchSeries(source: seriesSource, hidden: seriesHidden, blocked: seriesBlocked, q: q))
                }
                group.addTask(priority: .userInitiated) {
                    .live(Self.searchLive(source: liveSource, hidden: liveHidden, blocked: liveBlocked, q: q))
                }
                group.addTask(priority: .userInitiated) {
                    .people(Self.searchPeople(
                        movies: vodSource, series: seriesSource,
                        movieHidden: vodHidden, movieBlocked: vodBlocked,
                        seriesHidden: seriesHidden, seriesBlocked: seriesBlocked,
                        q: q
                    ))
                }
                for await partial in group {
                    guard runID == searchRunID, !Task.isCancelled else { return }
                    switch partial {
                    case .movies(let result): movieResults = result
                    case .series(let result): seriesResults = result
                    case .live(let result): liveResults = result
                    case .people(let result): peopleResults = result
                    }
                    allResults = Self.mergeAll(
                        movies: movieResults, series: seriesResults, live: liveResults, q: q
                    )
                }
            }
        case .movies:
            let source = contentStore.vodStreams
            let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
            let blocked = parentalBlockedIds(type: "vod")
            let result = await Task.detached(priority: .userInitiated) {
                Self.searchMovies(source: source, hidden: hidden, blocked: blocked, q: q)
            }.value
            guard runID == searchRunID, !Task.isCancelled else { return }
            movieResults = result
            liveResults = []
            seriesResults = []
            allResults = []
            // Build 92 (X2 #3): the People slice spans both
            // catalog types even on a single-type pill — the
            // filmography it opens shows both too.
            let seriesSource = contentStore.seriesItems
            let seriesHidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
            let seriesBlocked = parentalBlockedIds(type: "series")
            let people = await Task.detached(priority: .userInitiated) {
                Self.searchPeople(
                    movies: source, series: seriesSource,
                    movieHidden: hidden, movieBlocked: blocked,
                    seriesHidden: seriesHidden, seriesBlocked: seriesBlocked,
                    q: q
                )
            }.value
            guard runID == searchRunID, !Task.isCancelled else { return }
            peopleResults = people
        case .series:
            let source = contentStore.seriesItems
            let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "series")
            let blocked = parentalBlockedIds(type: "series")
            let result = await Task.detached(priority: .userInitiated) {
                Self.searchSeries(source: source, hidden: hidden, blocked: blocked, q: q)
            }.value
            guard runID == searchRunID, !Task.isCancelled else { return }
            seriesResults = result
            liveResults = []
            movieResults = []
            allResults = []
            // Build 92 (X2 #3): People slice (see the .movies case).
            let vodSource = contentStore.vodStreams
            let vodHidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "vod")
            let vodBlocked = parentalBlockedIds(type: "vod")
            let people = await Task.detached(priority: .userInitiated) {
                Self.searchPeople(
                    movies: vodSource, series: source,
                    movieHidden: vodHidden, movieBlocked: vodBlocked,
                    seriesHidden: hidden, seriesBlocked: blocked,
                    q: q
                )
            }.value
            guard runID == searchRunID, !Task.isCancelled else { return }
            peopleResults = people
        case .live:
            let source = contentStore.liveStreams
            let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
            let blocked = parentalBlockedIds(type: "live")
            let result = await Task.detached(priority: .userInitiated) {
                Self.searchLive(source: source, hidden: hidden, blocked: blocked, q: q)
            }.value
            guard runID == searchRunID, !Task.isCancelled else { return }
            liveResults = result
            movieResults = []
            seriesResults = []
            allResults = []
            peopleResults = []
        }
    }
}
