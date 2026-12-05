import SwiftUI

// MARK: - Build 88 shared catalog components (Movies + Series)
//
// The ONE poster-card / shelf / grid language for the Movies and
// Series tabs (build 88, plan Part 2-B/C — the owner's approved
// "max" mockups): posters fill their card frame completely and
// sharply, the FULL title wraps to two lines under the card, a
// gold ★ rating chip sits on the poster's bottom-left when the
// record carries a rating, and a NEW chip sits on the top-left
// for the newest-added slice of the catalog. Items with no usable
// artwork render the designed title card (CachedImage's `title:`
// placeholder) — never an anonymous blank tile.
//
// Both tabs build against these exact types; nothing here knows
// about movies or series specifically — callers pass resolved
// values (artwork URL, title, caption, normalized rating text).

// MARK: - Build 96: provider-title display cleaning

/// Display form of a provider-supplied title / category name.
/// Pure function of the record's own `name` — the honesty rule of
/// `MovieCatalogNaming`: nothing is added, only provider folder
/// grammar is removed (bracketed tag segments like `[HDCAM]` /
/// `[HDACM-2026]`, a parenthesized year, underscores, and trailing
/// standalone quality tokens). The raw name stays the grouping /
/// search key everywhere; this is presentation only. When cleaning
/// would empty the string, the trimmed original is returned — a
/// title is never blanked.
enum CatalogDisplayTitle {
    /// Standalone tokens that are encoding/quality labels, never
    /// part of a film's actual title when they trail it.
    private static let qualityTokens: Set<String> = [
        "hdcam", "hdacm", "cam", "hdts", "ts", "dvdscr", "scr",
        "fhd", "uhd", "4k", "hd", "sd", "webdl", "webrip",
        "bluray", "brrip", "hdrip", "dvdrip"
    ]

    /// Precompiled ONCE (build 96 opponents F1): `cleaned` and
    /// `qualityBadge` run per poster-card body render on the
    /// shelf/grid scroll path, so compiling these patterns per
    /// call wasted real time on every cell. The pattern strings
    /// are byte-identical to the per-call forms they replace —
    /// behavior is unchanged. Fixed literals, so `try!` cannot
    /// fail at runtime.
    private static let bracketSegmentRegex = try! NSRegularExpression(pattern: "\\[[^\\]]*\\]")
    private static let parenYearRegex = try! NSRegularExpression(pattern: "\\(\\s*(?:19|20)\\d{2}\\s*\\)")
    private static let bracketCaptureRegex = try! NSRegularExpression(pattern: "\\[([^\\]]*)\\]")

    static func cleaned(_ raw: String) -> String {
        var s = bracketSegmentRegex.stringByReplacingMatches(
            in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " "
        )
        s = parenYearRegex.stringByReplacingMatches(
            in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " "
        )
        s = s.replacingOccurrences(of: "_", with: " ")
        var tokens = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        while let last = tokens.last,
              qualityTokens.contains(last.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-–—•|:"))) {
            tokens.removeLast()
        }
        let joined = tokens.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \t:-–—•|"))
        return joined.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : joined
    }

    /// The quality badge a title's OWN provider tokens support:
    /// "4K" / "FHD" / "HD" / "CAM", parsed only from bracketed
    /// segments and trailing quality tokens of the raw name.
    /// Untagged titles return nil — no badge, never a guess.
    static func qualityBadge(_ raw: String) -> String? {
        var candidates = Set<String>()
        let ns = raw as NSString
        for match in bracketCaptureRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            if let range = Range(match.range(at: 1), in: raw) {
                for token in tokens(in: String(raw[range])) { candidates.insert(token) }
            }
        }
        let all = tokens(in: raw)
        if all.count > 1 {
            for token in all.reversed() {
                if qualityTokens.contains(token) { candidates.insert(token) } else { break }
            }
        }
        if candidates.contains("4k") || candidates.contains("uhd") { return "4K" }
        if candidates.contains("fhd") { return "FHD" }
        if candidates.contains("hdcam") || candidates.contains("hdacm")
            || candidates.contains("cam") || candidates.contains("hdts") { return "CAM" }
        if candidates.contains("hd") { return "HD" }
        return nil
    }

    private static func tokens(in text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}

/// One catalog poster card: artwork + optional NEW / ★ chips +
/// full title (2 lines) + caption line under the card.
struct PosterCardView: View {
    /// Primary artwork (the caller resolves its own fallback
    /// chain — e.g. poster, then stored backdrop — into this one
    /// URL, the same resolution `VODStreamCard` always used).
    let imageURL: URL?
    /// The item's full title — rendered under the card, wrapped
    /// to two lines, never truncated to one.
    let title: String
    /// Caption line under the title (the release year, or a
    /// "year • genre" line the caller builds from real fields);
    /// nil hides the line.
    var yearText: String? = nil
    /// Normalized rating text (ContentRating's one normalization
    /// point); nil or empty hides the ★ chip.
    var ratingText: String? = nil
    /// NEW chip (top-left) — the caller decides membership in the
    /// newest-added slice of its catalog.
    var isNew: Bool = false
    /// Section symbol for the designed title-card placeholder.
    var iconName: String = "film"
    let posterWidth: CGFloat
    let posterHeight: CGFloat
    var imageLoadProfile: ImageLoadProfile = .shelf
    /// Watch progress 0...1 (grid/detail callers pass it from the
    /// progress map); nil hides the bar.
    var watchProgress: Double? = nil
    /// Build 96 (Movies #7): quality badge parsed from the title's
    /// own provider tokens ("4K" / "FHD" / "HD" / "CAM"); nil
    /// hides it — untagged titles carry no badge.
    var qualityText: String? = nil
    /// Build 96 (Movies #10): watched check — the same treatment
    /// `VODStreamCard` renders (build 93), for callers that hold a
    /// real watched verdict (manual store / history fraction).
    var isWatched: Bool = false
    /// Build 96 (Movies #10): the record's stored age
    /// classification (`mpaaRating` / `age`); nil hides the chip —
    /// it renders only when a detail fetch actually stored one.
    var ageText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CachedImage(
                url: imageURL,
                width: posterWidth,
                height: posterHeight,
                contentMode: .fill,
                iconName: iconName,
                loadProfile: imageLoadProfile,
                // Build 95 (dedup): nil — the title printed under
                // the card is the ONE title in every state. Passing
                // it here also rendered it inside the no-artwork
                // placeholder frame, i.e. twice on one card (the
                // HeroPosterCard F8 / RankedPosterCard pattern:
                // the fallback keeps its gradient + section icon).
                title: nil
            )
            // Build 95 (CARDS): the X4 poster shine finally applied
            // to the poster cards it was built for — it existed in
            // DesignSystemB7 unused app-wide. Press-only overlay,
            // gate-closed renders nothing; the gradient's corners
            // are clear, so the rounded clip below is unaffected.
            .posterShine()
            .shadow(color: AppTheme.cardShadowColor, radius: AppTheme.cardShadowRadius, x: 0, y: AppTheme.cardShadowY)
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                    .stroke(AppTheme.cardBorderColor, lineWidth: 1)
            }
            .overlay(alignment: .topLeading) {
                if isNew {
                    // Build 95 (dedup): the shared NEW badge —
                    // this card used to hand-roll a second NEW
                    // chip (rounded-rect + accent glow) beside
                    // `NewContentBadge`'s capsule.
                    NewContentBadge()
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let ratingText, !ratingText.isEmpty {
                    // Build 95 (dedup): the shared rating capsule
                    // (RatingLabel.swift) — this card used to
                    // hand-roll a second copy of the badge.
                    RatingCapsule(text: ratingText)
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Build 96 (Movies #7): quality badge, bottom-right
                // (the rating capsule owns bottom-left) — the same
                // dark-capsule badge language, no star.
                if let qualityText, !qualityText.isEmpty {
                    Text(qualityText)
                        .font(AppTheme.fontBadge)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                // Build 96 (Movies #10): watched check + age chip,
                // top-TRAILING (the NEW chip owns top-left) — the
                // exact treatments `VODStreamCard` renders, so a
                // watched / age-classified movie reads the same on
                // every card in the app.
                VStack(alignment: .trailing, spacing: 4) {
                    if isWatched {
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
            .overlay(alignment: .bottom) {
                if let watchProgress, watchProgress > 0 {
                    progressBar(watchProgress)
                }
            }

            Text(title)
                .font(AppTheme.fontPosterTitle)
                .foregroundStyle(.primary)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.leading)
                .frame(width: posterWidth, alignment: .leading)

            if let yearText, !yearText.isEmpty {
                Text(yearText)
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: posterWidth, alignment: .leading)
            }
        }
    }

    /// The VODStreamCard progress treatment, unchanged: an accent
    /// fill over a dark track at the poster's bottom edge.
    private func progressBar(_ progress: Double) -> some View {
        // Build 95 (CARDS): capsule track + fill instead of the
        // rectangle clipped by an off-scale 2 pt corner radius —
        // same geometry, same accent fill over the same dark track.
        Capsule()
            .fill(AppTheme.accent)
            .frame(height: 4)
            .frame(width: posterWidth * progress)
            .frame(maxWidth: posterWidth, alignment: .leading)
            .background(AppTheme.progressTrackScrim)
            .cornerRadius(2)
            .padding(.bottom, 2)
            .padding(.horizontal, 4)
    }
}

/// Build 88: the Movies tab's poster card for one record — the
/// artwork chain (icon, then the stored backdrop, build 82 item
/// 6), the release-year caption and the normalized rating,
/// resolved in ONE place so every Movies surface (shelves, grids,
/// detail rails) renders the identical card.
func moviePosterCard(
    _ movie: DBVODStream,
    posterWidth: CGFloat,
    posterHeight: CGFloat,
    imageLoadProfile: ImageLoadProfile,
    isNew: Bool,
    watchProgress: Double? = nil,
    isWatched: Bool = false
) -> PosterCardView {
    // Build 95 (TYPO): suppress the year caption when the
    // provider title already carries it as "(year)" — the same
    // suppression the VODView cards apply — so the year never
    // renders twice. (Merge: the artwork chain stays IMAGES'
    // size-aware posterURL.)
    let year = DetailFormatting.year(from: movie.releaseDate)
    let yearText = year.flatMap { movie.name.contains("(\($0))") ? nil : $0 }
    // Build 96 (Movies #10): the stored age classification, with
    // VODStreamCard's precedence (MPAA first, then the free-form
    // age) — nil until a detail fetch actually stored one.
    let ageText = [movie.mpaaRating, movie.age]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
    return PosterCardView(
        imageURL: ArtworkURL.posterURL(from: movie.streamIcon, displayWidth: posterWidth) ?? ArtworkURL.posterURL(from: movie.backdropPath, displayWidth: posterWidth),
        // Build 96 (Movies #4): the display title — provider
        // bracket tags / quality tokens stripped; the raw name
        // remains the search/grouping key at every call site.
        title: CatalogDisplayTitle.cleaned(movie.name),
        yearText: yearText,
        ratingText: ContentRating.normalizedDisplayText(
            rating: movie.rating,
            rating5Based: movie.rating5Based
        ),
        isNew: isNew,
        iconName: "film",
        posterWidth: posterWidth,
        posterHeight: posterHeight,
        imageLoadProfile: imageLoadProfile,
        watchProgress: watchProgress,
        // Build 96 (Movies #7): badge from the title's own tokens.
        qualityText: CatalogDisplayTitle.qualityBadge(movie.name),
        isWatched: isWatched,
        ageText: ageText
    )
}

// MARK: - Shelf row

/// One catalog shelf: the app's ONE section header
/// (CinematicSectionHeader — title, optional count badge, See
/// all) over a lazy horizontal row of caller-built cells.
/// Callers wrap their cell in their own NavigationLink, exactly
/// as the hand-rolled shelves always did.
struct CatalogShelfRow<Item: Identifiable, Destination: View, Cell: View>: View {
    let title: String
    /// Optional real item count for the header badge.
    var count: Int? = nil
    let items: [Item]
    /// Fixed row height when the caller reserves one (the poster
    /// metrics' shelf total); nil sizes the row to its content.
    var rowHeight: CGFloat? = nil
    @ViewBuilder let destination: () -> Destination
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        // Build 95 (H5): header-to-row gap sits on the spacing
        // ladder (screen margin / card gap tokens, no ad-hoc values).
        VStack(alignment: .leading, spacing: 10) {
            CinematicSectionHeader(title: title, count: count, destination: destination)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                    ForEach(items) { item in
                        cell(item)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .frame(height: rowHeight)
            .shelfEdgeFade()
        }
        .padding(.vertical, 8)
    }
}

// MARK: - See-all grid page

/// The shared "See all" page: a fixed header with the tab's own
/// search field and an honest "N of N" count line, over the
/// catalog grid (adaptive columns — three across on phones, the
/// app's poster-metrics idiom), paginated as the grids always
/// were (90 per page, next page as the end approaches). The
/// search filters the page's OWN items by title with the app's
/// one fuzzy matcher — build 95: in ONE detached pass per
/// (query, items) change, held in state (see filteredItems).
struct CatalogGridView<Item: Identifiable, Cell: View>: View {
    let title: String
    let items: [Item]
    var searchPlaceholder: String
    /// Title accessor for the in-section search.
    let itemTitle: (Item) -> String
    /// SF Symbol for the no-results empty state — a film
    /// strip for Movies; Series pages pass "tv" so the empty
    /// state speaks the section's own language.
    var emptySystemImage: String = "film"
    /// Build 95 (speed-images): artwork accessor for Nuke
    /// prefetching. This grid was the one large scrolling surface
    /// with NO prefetch: every other grid/shelf (VOD/Series
    /// category content, Live, M3U, Search) warms a head batch +
    /// a scroll window through `ListImagePrefetch`, but the
    /// shared see-all grid loaded each poster only when its cell
    /// appeared — a cold download + decode per cell, on the
    /// deepest lists in the app (whole categories / Recently
    /// Added / All Series, paged 90 at a time). Callers pass the
    /// EXACT resolution their cell renders (the PosterCardView
    /// chain), so prefetch requests are built with the cells'
    /// real render parameters and land as memory-cache hits.
    /// Nil (the default) leaves prefetch off.
    var itemArtworkURL: ((Item) -> URL?)? = nil
    /// Stable per-page key prefix for the keyed prefetch batches
    /// (head + scroll windows); required alongside
    /// `itemArtworkURL` so two stacked grid pages never retract
    /// each other's batches.
    var prefetchKeyPrefix: String? = nil
    @ViewBuilder let cell: (Item) -> Cell

    @Environment(\.posterMetrics) private var posterMetrics
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var visibleCount = 90
    private let pageSize = 90

    // Build 95 (speed, grids): the filter output is STATE, recomputed
    // once per (query, items) change in a detached task — it used to
    // be a computed property, so EVERY body access re-ran the fuzzy
    // filter over the whole list on the main thread, and the body
    // reads it ~4× per pass (count line, empty check, grid, loader
    // check). On an All-Movies page (~22k titles, each title folded +
    // tokenized + scored by the fuzzy matcher) that was 4 full
    // catalog passes per render — re-triggered by every page-in
    // (visibleCount change) while scrolling. Seeded with `items` in
    // init: the initial query is empty, and the empty-query filter
    // result IS `items`, so the first frame is unchanged.
    @State private var filteredItems: [Item]

    init(
        title: String,
        items: [Item],
        searchPlaceholder: String,
        itemTitle: @escaping (Item) -> String,
        emptySystemImage: String = "film",
        itemArtworkURL: ((Item) -> URL?)? = nil,
        prefetchKeyPrefix: String? = nil,
        @ViewBuilder cell: @escaping (Item) -> Cell
    ) {
        self.title = title
        self.items = items
        self.searchPlaceholder = searchPlaceholder
        self.itemTitle = itemTitle
        self.emptySystemImage = emptySystemImage
        self.itemArtworkURL = itemArtworkURL
        self.prefetchKeyPrefix = prefetchKeyPrefix
        self.cell = cell
        _filteredItems = State(initialValue: items)
    }

    /// O(1) change signal for the filter inputs (the
    /// VODCategoryContent itemsToken pattern): the query plus the
    /// list's count/edge identity — never an O(n) equality pass.
    private var filterToken: Int {
        var hasher = Hasher()
        hasher.combine(debouncedQuery)
        hasher.combine(items.count)
        hasher.combine(items.first.map { "\($0.id)" })
        hasher.combine(items.last.map { "\($0.id)" })
        return hasher.finalize()
    }

    private func recomputeFiltered() async {
        let q = debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { filteredItems = items; return }
        let source = items
        let titleOf = itemTitle
        let result = await Task.detached(priority: .userInitiated) {
            source.filter { CatalogTextSearch.matchesSectionFuzzy(search: q, text: titleOf($0)) }
        }.value
        guard !Task.isCancelled, debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
        filteredItems = result
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: posterMetrics.categoryGridPosterWidth), spacing: posterMetrics.gridSpacing)]
    }

    /// Build 95 (speed, grids): the identity of the item 15 before
    /// the current render end — its appearance pages in the next
    /// slice (the old enumerated `index >= visibleCount - 15`
    /// trigger, without the enumerated array). Nil when the slice
    /// is shorter than the lookahead or fully rendered.
    private var loadMoreThresholdId: Item.ID? {
        let index = visibleCount - 15
        guard index >= 0, index < filteredItems.count else { return nil }
        return filteredItems[index].id
    }

    var body: some View {
        VStack(spacing: 0) {
            // Fixed header (build 81 item 7 placement law): the
            // field never sits inside the scroll view.
            VStack(alignment: .leading, spacing: 8) {
                CatalogSearchField(text: $searchText, placeholder: searchPlaceholder)

                Text(L("catalog.count_of_total", CatalogCountFormatter.string(filteredItems.count), CatalogCountFormatter.string(items.count)))
                    .font(AppTheme.fontCardTitle)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.top, 4)
            .padding(.bottom, 8)

            if filteredItems.isEmpty {
                if debouncedQuery.isEmpty {
                    // Build 95 (coordinator, empty-states cross-note):
                    // the shared designed empty state replaces the
                    // stock ContentUnavailableView in the shared grid
                    // every catalog screen routes through.
                    EmptyStateView(iconName: emptySystemImage, message: L("list.no_result"))
                } else {
                    EmptyStateView(iconName: "magnifyingglass", message: L("list.no_result"))
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: posterMetrics.gridRowSpacing) {
                        // Build 95 (speed, grids): iterate the
                        // prefix SLICE (shares storage — no
                        // O(visibleCount) Array + enumerated copy
                        // per body pass) and page in on the
                        // threshold item's identity instead of an
                        // enumerated index.
                        ForEach(filteredItems.prefix(visibleCount).indices, id: \.self) { index in
                            let item = filteredItems[index]
                            cell(item)
                                .onAppear {
                                    if item.id == loadMoreThresholdId {
                                        visibleCount = min(visibleCount + pageSize, filteredItems.count)
                                    }
                                    prefetchWindow(after: index)
                                }
                                .onDisappear {
                                    stopPrefetchWindow(after: index)
                                }
                        }
                    }
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.top, 8)

                    if visibleCount < filteredItems.count {
                        BrandedLoader(size: 28)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                }
                // Build 88 (F3): the floating tab bar never covers
                // the grid's last row.
                .contentMargins(.bottom, 40, for: .scrollContent)
                // Build 95 (speed-images): warm the head batch on
                // appear, retract it on disappear — the same
                // contract the tab shelves/grids use.
                .onAppear { prefetchHead() }
                .onDisappear { stopPrefetchHead() }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
        // The app pattern: 280 ms debounce, then the filter pass.
        .task(id: searchText) {
            let text = searchText
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, searchText == text else { return }
            debouncedQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .onChange(of: debouncedQuery) { _, _ in visibleCount = pageSize }
        // Build 95 (speed, grids): the one filter pass per
        // (query, items) change, off the main thread.
        .task(id: filterToken) { await recomputeFiltered() }
    }

    // MARK: - Build 95 (speed-images): prefetch wiring

    /// Whether the caller wired prefetching (both inputs set).
    private var prefetchEnabled: Bool {
        itemArtworkURL != nil && prefetchKeyPrefix != nil
    }

    /// The grid cells' exact render parameters — every current
    /// caller renders PosterCardView at the category-grid poster
    /// size with `.fill` / `.grid` (see the call sites), and the
    /// prefetch request must match that key for the warmed image
    /// to be a cache hit instead of a second decode.
    private func startPrefetch(keyed key: String, urls: [URL]) {
        ListImagePrefetch.start(
            keyed: key,
            urls: urls,
            width: posterMetrics.categoryGridPosterWidth,
            height: posterMetrics.categoryGridPosterHeight,
            contentMode: .fill,
            loadProfile: .grid
        )
    }

    private func prefetchHead() {
        guard prefetchEnabled, let itemArtworkURL, let prefetchKeyPrefix else { return }
        let urls = filteredItems.prefix(ListImagePrefetch.maxBatch).compactMap(itemArtworkURL)
        startPrefetch(keyed: "\(prefetchKeyPrefix)-head", urls: urls)
    }

    private func stopPrefetchHead() {
        guard let prefetchKeyPrefix else { return }
        ListImagePrefetch.stop(keyed: "\(prefetchKeyPrefix)-head")
    }

    /// Warms the `scrollWindow` items just past the cell at
    /// `index`, under a per-index key so the batch is retracted
    /// (and replaced, never leaked) as the window moves — the
    /// Search/Live/M3U window pattern.
    private func prefetchWindow(after index: Int) {
        guard prefetchEnabled, let itemArtworkURL, let prefetchKeyPrefix else { return }
        let list = filteredItems
        let start = index + 1
        guard start < list.count else { return }
        let end = min(list.count, start + ListImagePrefetch.scrollWindow)
        let urls = list[start..<end].compactMap(itemArtworkURL)
        startPrefetch(keyed: "\(prefetchKeyPrefix)-\(index)", urls: urls)
    }

    private func stopPrefetchWindow(after index: Int) {
        guard let prefetchKeyPrefix else { return }
        ListImagePrefetch.stop(keyed: "\(prefetchKeyPrefix)-\(index)")
    }
}
