import Combine
import SwiftUI
import GRDB
import GRDBQuery

/// Round 20 (R20-5): combined trigger for the Live tab's catalog
/// recompute — the live row count rides along so the pass re-runs
/// the moment the live fetch publishes (the store publishes live →
/// vod → series progressively) instead of waiting for
/// `streamsLoaded`, which only flips after the LAST type lands.
/// Build 75 (performance): EVERY recompute input now rides in
/// this one token (health revision, hidden categories/channels,
/// empty-category toggle, category + channel order, favorites
/// toggle, grid search + chip) — the tab used to carry eight
/// separate `.task(id:)` modifiers plus the grid's own, so one
/// appearance could fire the full catalog pass up to nine times.
private struct LiveRecomputeToken: Equatable {
    let loaded: Bool
    let liveCount: Int
    let healthRevision: Int
    let hiddenCategories: Set<String>
    let hiddenChannelsVersion: Int
    let showEmptyCategories: Bool
    let categoryOrder: [String]
    let channelOrderVersion: Int
    let favoritesOnly: Bool
    let gridQuery: String
    let gridCategory: String?
    /// Build 95 (W2): the pinned-channel store's version — a pin
    /// change re-runs the pass so the shelves' new pinned-first
    /// tier (see `recomputeFilter`) lands immediately, the same
    /// reason the grid's token carries `pinnedVersion`.
    let pinnedVersion: Int
}

/// Build 99 (speed): ONE token for the pushed category page's
/// recompute — it carried five separate `.task(id:)` triggers,
/// each firing on appearance (see the tab root's note above).
private struct LiveDetailRecomputeToken: Equatable {
    let query: String
    let loaded: Bool
    let hiddenChannelsVersion: Int
    let channelOrderVersion: Int
    let healthRevision: Int
}

/// Build 99 (speed): ONE token for the All-channels page's
/// recompute — it carried three separate `.task(id:)` triggers.
private struct AllLiveRecomputeToken: Equatable {
    let query: String
    let loaded: Bool
    let hidden: Set<String>
}

/// Build 80: one category group for a channel grid's "All" browse —
/// the category's REAL name from the playlist data plus its channels
/// in display order. Built inside the same detached recompute pass
/// that produces the flat grid list (never in a view body), so the
/// grouped presentation costs no extra catalog walk.
struct LiveChannelGridSection: Identifiable {
    let id: String
    let title: String
    let items: [LiveStreamWithCategory]
}

struct LiveStreamsView: View {
    let playlist: Playlist
    /// Build 96 (coordinator, GAPS LT-8): quick playlist switcher,
    /// wired by the dashboard exactly like Home's — optional so
    /// this view compiles unchanged without it; when nil the
    /// loaded-but-empty state offers no switch action (no fake UI).
    var onSwitchPlaylist: ((Playlist) -> Void)? = nil
    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @State private var showPlaylistSwitcher = false
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @ObservedObject private var orderStore = CategoryOrderStore.shared
    // B2 (build 61, item 12): per-category channel order store.
    @ObservedObject private var channelOrderStore = ChannelOrderStore.shared
    // Build 61 (B9, Q10): dead-channel markings (hide-dead filter).
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    // Build 95 (W2): pinned channels — observed so a pin change
    // re-renders the tab and the recompute token's pinnedVersion
    // re-runs the pass (the shelves now tier pinned first, like
    // the grid always has).
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.posterMetrics) private var posterMetrics
    @State private var heroScrollVisible = false
    @Query<RecentWatchHistoryRequest> private var recentLiveHistory: [DBWatchHistory]

    @State private var showSearchSheet = false
    @State private var homeSearchText = ""
    // Build 61 (B8, Z13): the Live tab's browsing mode — "grid"
    // (large logo grid) is the DEFAULT; "list" is the shelf layout.
    // The choice persists in AppStorage.
    @AppStorage("live.viewMode") private var liveViewMode = "grid"
    @State private var gridSearchText = ""
    @State private var gridDebouncedQuery = ""
    @State private var gridDebounceTask: Task<Void, Never>?
    /// Build 89 (item 3): the grid's sort/filter toggle state,
    /// owned here because the sort/filter entry now lives in the
    /// in-scroll header pill (the navigation bar is hidden on
    /// this tab); it is passed into `LiveCategoryContent` as a
    /// binding, which keeps the grid's processing unchanged.
    @State private var gridFilter: LiveStreamFilter = []
    @State private var gridItems: [LiveStreamWithCategory] = []
    /// Build 80: the grid's "All" browse grouped by category —
    /// the SAME display set as `gridItems` before search/chip
    /// filtering, split per category in catalog category order,
    /// computed inside `recomputeFilter`'s detached pass and
    /// published once with the other display values.
    @State private var gridSections: [LiveChannelGridSection] = []
    /// Build 65 (inside-sections): the grid mode's category chip
    /// selection — nil = every visible channel; a category id
    /// filters the SAME grid (cards already carry their real EPG
    /// programme lines — build 80 removed them with the TV Guide).
    @State private var selectedCategoryId: String? = nil

    // Build 75 (performance): the grid's category-chip filter used
    // to run here as a computed property — a full walk over the
    // grid list on EVERY body pass. It is folded into
    // `recomputeFilter`'s detached pass now (the chip rides in the
    // recompute token), and the grid reads `gridItems` directly.
    // Build 61 (B8, Z6): recompute when the empty-category toggle flips.
    @AppStorage(EmptyCategoryVisibility.defaultsKey) private var showEmptyCategories = false
    // === B5 (build 61) Item 11: Multiview entry state — wave-2 (B8) preserve ===
    @State private var showMultiview = false
    // === End B5 Item 11 state ===
    // B3 (Round 14): Live tab Favorites filter chip — when on, the
    // shelves/queue below contain favorite channels only (real
    // DBFavorite rows via FavoriteLiveRequest).
    @State private var favoritesOnly = false
    @Query<FavoriteLiveRequest> private var favoriteLiveChannels: [LiveStreamWithCategory]

    /// Build 98 (A4): the favourite-id set the shelves/tiles read
    /// their badges from (see LiveChannelTile) — one query for the
    /// whole tab instead of one GRDB read per tile.
    private var favoriteLiveIds: Set<Int> {
        Set(favoriteLiveChannels.map(\.stream.streamId))
    }

    // Round 8 (D-4/D-5): Live's round-5 filter chips are GONE. The
    // Favorites chip duplicated the nav-bar star's FavoritesView and
    // the History chip duplicated the Continue Watching row — the
    // no-duplication rule keeps ONE entry each (star + row), and Live
    // never had a Newest data path (DBLiveStream carries no added
    // date), so no chips remain on this tab. The favorites/history chip
    // grids and their queries went with the chips.
    init(playlist: Playlist, onSwitchPlaylist: ((Playlist) -> Void)? = nil) {
        self.playlist = playlist
        self.onSwitchPlaylist = onSwitchPlaylist
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
        _recentLiveHistory = Query(
            RecentWatchHistoryRequest(playlistId: playlist.id, limit: 1, type: "live"),
            in: \.appDatabase
        )
        _favoriteLiveChannels = Query(
            FavoriteLiveRequest(playlistId: playlist.id),
            in: \.appDatabase
        )
    }

    @State private var displayCategories: [DBCategory] = []
    @State private var displayItemsByCategory: [String: [LiveStreamWithCategory]] = [:]
    /// Round 8 (audit A3): the derived channel sections, cached by
    /// `recomputeFilter()` — the only place their two inputs change.
    /// They used to be a computed property that re-mapped every channel
    /// wrapper on each body pass (count line, hero, trending and the
    /// playback queue each re-ran the mapping).
    @State private var liveChannelSections: [LiveChannelCategorySection] = []
    // Build 91 (O5, owner — "المفروض عشوائي كل ما تدخل"): the
    // shelves rendered in canonical category order on every
    // entry, so the same shelf always led. The LEAD shelf now
    // rotates per entry: on each entry one category is picked
    // and pinned by id for the whole visit, and the shelves
    // render in canonical order rotated to start at the pin
    // (applyShelfLeadPin at the end of recomputeFilter — the
    // B-HOME pin discipline from HomeView). ONLY the shelves'
    // render order rotates: the category system itself, the
    // grid's grouped order, the playback queue and the hero
    // (most-recently-watched — a history surface) are
    // untouched, and Continue Watching never shuffles.
    @State private var shelfLeadPin: String? = nil
    @State private var shelfEntryRotationPending = true

    /// The shelves' render order: `displayCategories` rotated
    /// so the visit's pinned lead category comes first, the
    /// rest following in canonical order (wrapping). With no
    /// pin — or a pin whose category left the display set —
    /// this is the canonical order unchanged.
    private var shelfCategories: [DBCategory] {
        guard let lead = shelfLeadPin,
              let index = displayCategories.firstIndex(where: { $0.id == lead }),
              index > 0
        else { return displayCategories }
        return Array(displayCategories[index...]) + Array(displayCategories[..<index])
    }

    /// Build 91 (O5): the shelf lead pin — run at the END of
    /// recomputeFilter over the finalized display categories.
    /// On a fresh entry a lead is picked ONCE (a uniform pick
    /// from the real categories — the rotation the owner
    /// asked for) and pinned by category id; later recomputes
    /// in the same visit keep the pin, so a mid-visit catalog
    /// refresh never re-deals the shelves' order. A one-
    /// category list has no lead to rotate — the entry
    /// rotation stays pending until a real list lands
    /// (Home's rule).
    private func applyShelfLeadPin() {
        let ids = displayCategories.map(\.id)
        guard ids.count > 1 else {
            if ids.count == 1 {
                shelfLeadPin = ids.first
            }
            return
        }
        if shelfEntryRotationPending {
            shelfLeadPin = ids.randomElement()
            shelfEntryRotationPending = false
            return
        }
        if let lead = shelfLeadPin, !ids.contains(lead) {
            // The pinned lead left the display set mid-visit
            // (its category was hidden or emptied): fall back
            // to the canonical head for the rest of the visit
            // rather than re-dealing.
            shelfLeadPin = ids.first
        }
    }

    private var liveHiddenIds: Set<String> { hiddenStore.hiddenIds(playlistId: playlist.id, type: "live") }
    @State private var showingCategoryPicker = false
    @State private var pendingScrollTarget: String? = nil
    // Build 61 fixer (O9): scroll restoration for the shelves list —
    // the category shelf at the top anchor, persisted per playlist
    // via ScrollAnchorStore. Shelves ("list") mode only; the Z13
    // grid mode keeps its own behaviour.
    @State private var scrollAnchorID: String? = nil
    // Build 61 (B3, item 5): parental lock guard for direct channel
    // playback — a selection whose category is PIN-locked waits
    // here until the PIN sheet verifies. (B8: preserve this guard
    // when editing this file; the store/API is ParentalControlStore.)
    @State private var parentalPendingSelection: LivePlayerSelection?
    @State private var showParentalPIN = false

    private var livePlaybackQueue: [DBLiveStream] {
        // Round 8 (audit A3): flattened from the cached sections. The
        // sections are the non-empty visible categories in shelf order,
        // so this is content- and order-identical to the old per-category
        // flatMap (empty categories contributed nothing).
        liveChannelSections.flatMap(\.streams)
    }

    private var pickerEntries: [CategoryPickerSheet.Entry] {
        // B1 (Round 14): hidden categories are NOT jump targets —
        // the picker only lists visible categories (the picker sheet
        // itself stays the place where hiding is managed).
        // Build 61 (B8, Z6): empty categories are not jump targets
        // either, unless the user shows empty categories.
        let visible = EmptyCategoryVisibility.visible(
            contentStore.liveCategories.filter { !liveHiddenIds.contains($0.id) }
        ) { contentStore.liveStreamsByCategoryId[$0.id]?.count ?? 0 }
        let ordered = orderStore.applyOrder(
            visible,
            playlistId: playlist.id, type: "live"
        ) { $0.id }
        // Build 98 (E): ONE entry per CLEANED name — build 97's
        // Live picker had no name dedupe at all and rendered the
        // raw name, so provider rows that clean to the same
        // string listed twice. The merged entry keeps the FIRST
        // category's id (its shelf is the scroll target — the
        // same-named shelves sit adjacent in the stack) and the
        // SUM of the merged categories' processed counts.
        // Per-category counts keep the build-96 X-13 source: the
        // PROCESSED shelf buckets (`displayItemsByCategory`,
        // published by `recomputeFilter` after the per-channel
        // hides, favorites-only and hide-dead filters and the
        // backup-variant suppression) — never the raw store
        // buckets, which count channels the shelves never show.
        var seenKeys = Set<String>()
        var entries: [CategoryPickerSheet.Entry] = []
        for cat in ordered {
            let key = CatalogDisplayTitle.cleaned(cat.name).lowercased()
            guard seenKeys.insert(key).inserted else { continue }
            let mergedCount = ordered
                .filter { CatalogDisplayTitle.cleaned($0.name).lowercased() == key }
                .reduce(0) { $0 + (displayItemsByCategory[$1.id]?.count ?? 0) }
            entries.append(CategoryPickerSheet.Entry(
                id: cat.id,
                name: CatalogDisplayTitle.cleaned(cat.name),
                count: mergedCount
            ))
        }
        return entries
    }

    /// Build 98 (E): the category chips' categories — the display
    /// categories deduped on the CLEANED name (see pickerEntries),
    /// handed over as display copies carrying the cleaned name
    /// (the shared chips component renders `category.name`
    /// verbatim). Selecting the surviving chip filters the grid
    /// by the whole merged id set (see recomputeFilter).
    private var liveChipCategories: [DBCategory] {
        var seenKeys = Set<String>()
        return displayCategories.filter {
            seenKeys.insert(CatalogDisplayTitle.cleaned($0.name).lowercased()).inserted
        }.map { category in
            var copy = category
            copy.name = CatalogDisplayTitle.cleaned(category.name)
            return copy
        }
    }

    private func liveQueueIndex(for stream: DBLiveStream) -> Int? {
        livePlaybackQueue.firstIndex(where: { $0.streamId == stream.streamId })
    }

    /// Hero channel rule (deterministic): the most recently watched live
    /// channel when watch history holds one that still exists in the
    /// catalog; otherwise the first channel of the first category (the
    /// head of the playback queue).
    private var heroStream: DBLiveStream? {
        if let item = recentLiveHistory.first, let match = liveStream(for: item) {
            return match
        }
        // Build 75 (performance): the head of the playback queue
        // without building the flattened queue array — the first
        // stream of the first non-empty section (sections are
        // non-empty by construction) is the same value.
        for section in liveChannelSections {
            if let first = section.streams.first { return first }
        }
        return nil
    }

    private func heroHistory(for stream: DBLiveStream) -> DBWatchHistory? {
        guard let item = recentLiveHistory.first, Int(item.streamId) == stream.streamId else { return nil }
        return item
    }

    /// The hero's live preview may run only while the hero is actually on
    /// screen and nothing covers the tab: hero inside the scroll viewport,
    /// app in the foreground (also pre-empts any automatic PiP hand-off of
    /// the preview surface), no player overlay (fullscreen or mini), and no
    /// sheet up (global search, category picker).
    private var heroPreviewActive: Bool {
        heroScrollVisible
            && scenePhase == .active
            && playerOverlay.presentation == nil
            && playerOverlay.pendingPresentation == nil
            && !showSearchSheet
            && !showingCategoryPicker
    }

    /// Trending rule (round 3): the FIRST channel of each visible category,
    /// in category order, capped at 15. Round 2 took the first 15 queue
    /// entries, which on real playlists is one category's near-identical
    /// logos repeated; one-per-category keeps the row diverse. Sections are
    /// the visible (non-hidden, non-empty) categories in shelf order.
    private var trendingStreams: [DBLiveStream] {
        var result: [DBLiveStream] = []
        for section in liveChannelSections {
            guard let first = section.streams.first else { continue }
            result.append(first)
            if result.count == 15 { break }
        }
        return result
    }

    /// Build 75 (performance): the ONE recompute trigger — every
    /// input that used to carry its own `.task(id:)` modifier
    /// (catalog load state, health revision, hidden categories,
    /// channel hides (B8, H2), the empty-category toggle (B8, Z6),
    /// category order, channel-order version (B2), the favorites
    /// toggle, the grid's debounced search and its category chip)
    /// is a field of this token, so the pass runs once per actual
    /// change set instead of once per modifier.
    private var liveRecomputeToken: LiveRecomputeToken {
        LiveRecomputeToken(
            loaded: contentStore.streamsLoaded,
            liveCount: contentStore.liveStreams.count,
            healthRevision: channelHealth.revision,
            hiddenCategories: hiddenStore.hiddenIds(playlistId: playlist.id, type: "live"),
            hiddenChannelsVersion: HiddenChannelStore.shared.version,
            showEmptyCategories: showEmptyCategories,
            categoryOrder: orderStore.orderedIds(playlistId: playlist.id, type: "live"),
            channelOrderVersion: channelOrderStore.version,
            favoritesOnly: favoritesOnly,
            gridQuery: gridDebouncedQuery,
            gridCategory: selectedCategoryId,
            pinnedVersion: pinnedStore.version
        )
    }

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
                    // Build 95 (W3): the shared designed empty
                    // state replaces the bare icon + gray text.
                    // Build 96 (coordinator, GAPS LT-8): when the
                    // dashboard wired the switcher, the empty state
                    // offers the same switch route Home has —
                    // an empty catalog is no longer a dead end.
                    EmptyStateView(
                        iconName: "tv.slash",
                        message: L("live.empty.no_category"),
                        actionTitle: onSwitchPlaylist != nil ? L("home.switch_playlist") : nil,
                        action: onSwitchPlaylist != nil ? { showPlaylistSwitcher = true } : nil
                    )
                }
            } else {
                contentList
            }
        }
        // Round 3: the tab's native `.searchable` bar is GONE — the Live tab
        // has exactly ONE search entry, the HomeSearchBar in the home header
        // (mockup position), which presents the global SearchView. In-tab
        // shelf filtering went with it; AllLiveView and the category
        // detail screens keep their own search fields.
        // Build 75 (performance): ONE `.task(id:)` for the whole
        // recompute — the eight modifiers that used to sit here
        // (one per input) each re-fired the full pass on a tab
        // switch; their inputs all ride in `liveRecomputeToken`.
        .task(id: liveRecomputeToken) { await recomputeFilter() }
        // Build 91 (O5): appearing after a disappearance is a
        // new ENTRY — the next recompute finalization picks a
        // new shelf lead (applyShelfLeadPin).
        .onAppear { shelfEntryRotationPending = true }
        // Build 89 (item 3): the navigation bar is HIDDEN on this
        // tab — the owner's order is that the whole top block
        // (title, toolbar pill, search, chips) scrolls WITH the
        // content instead of staying pinned. The bar's actions
        // (Favorites star, Multiview, grid/list toggle, category
        // jump, and the grid's sort/filter) live in the in-scroll
        // header pill now (`liveTabHeaderRow`), rendered as the
        // first element of each mode's scroll flow; the scroll
        // views keep the top safe area, so at rest the header
        // sits below the status bar / Dynamic Island and slides
        // away only when the user scrolls. Pushed screens (group
        // pages, All Channels, Favorites) declare their own
        // titles and get the bar back.
        // Build 90 (F2): the hiding is owned by the dashboard
        // chrome now (`hidesNavigationBar: true` at the
        // DashboardView call site). Build 89's inner
        // `.toolbar(.hidden)` here was DEAD — the outer modifier
        // forced the bar `.visible` and rendered its own large
        // title + Favorites star above the pill, which is the
        // duplicated "Live TV" title/star in the owner's build-89
        // recording (detection D2, P2). The inner modifier is
        // removed; with the bar genuinely hidden, the grid
        // content's toolbar sort/filter also has no bar to render
        // in on this tab (the pill's instance is the single
        // entry), while on All Channels the same toolbar item
        // still renders in that page's own bar, as before.
        // === B5 (build 61) Item 11: Multiview entry — wave-2 (B8):
        // the entry moved into the header pill (same action, same
        // disabled state, same accessibility label) — see
        // `liveTabHeaderRow`. ===
        // Round 8 (D-2): still NO second AllLiveView entry — the
        // Trending shelf's "See all" stays the ONE path.
        .sheet(isPresented: $showingCategoryPicker) {
            CategoryPickerSheet(
                title: L("category_picker.title"),
                entries: pickerEntries,
                playlistId: playlist.id,
                type: "live"
            ) { id in
                showingCategoryPicker = false
                pendingScrollTarget = id
            }
        }
        // Build 61 (B3, item 5): PIN sheet for the playback guard
        // in presentLiveSelection — success session-unlocks the
        // category and plays the pending selection.
        .sheet(isPresented: $showParentalPIN) {
            PINEntrySheet(message: L("parental.locked.enter_pin")) {
                if let pending = parentalPendingSelection {
                    if let categoryId = pending.stream.categoryId {
                        ParentalControlStore.shared.unlockForSession(
                            playlistId: playlist.id, type: "live", categoryId: categoryId
                        )
                    }
                    parentalPendingSelection = nil
                    presentLiveSelection(pending)
                }
            }
        }
        .sheet(isPresented: $showSearchSheet) {
            NavigationStack {
                // Round 10: SearchView owns its big title — the
                // wrapper's inline title was removed.
                SearchView(playlist: playlist, searchText: $homeSearchText, initialFilter: .live)
            }
        }
        // Build 96 (coordinator, GAPS LT-8): the playlist
        // switcher sheet, Home's exact pattern (same list, same
        // checkmark, same detents) — presented from the empty
        // state's action above.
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
        // === B5 (build 61) Item 11: Multiview sheet — wave-2 (B8) preserve ===
        .fullScreenCover(isPresented: $showMultiview) {
            MultiviewView(playlist: playlist)
        }
        // === End B5 Item 11 sheet ===
        .cinematicBackground()
    }

    private func presentLiveSelection(_ selection: LivePlayerSelection) {
        // Build 61 (B3, item 5): a channel in a PIN-locked category
        // does not start playing until the PIN is entered (the PIN
        // sheet's success re-enters this function with the category
        // session-unlocked).
        if ParentalControlStore.shared.isBlocked(
            playlistId: playlist.id, type: "live", categoryId: selection.stream.categoryId
        ) {
            parentalPendingSelection = selection
            showParentalPIN = true
            return
        }
        // Build 61 (B8, R2): opening the channel clears its NEW badge.
        FirstSeenStore.shared.markOpened(playlistId: playlist.id, itemKey: "live:\(selection.stream.streamId)")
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

    /// Build 89 (item 3): the tab's title + toolbar pill, built
    /// to sit INSIDE the scroll flow (the navigation bar is
    /// hidden on this tab — see the body note). The pill carries
    /// the exact actions the nav toolbar carried: the Favorites
    /// star (the same `FavoritesView` destination the dashboard
    /// chrome linked to), Multiview, the grid/list view toggle
    /// and the category jump; the grid header additionally
    /// carries the grid's sort/filter entry. One pill, one place
    /// — no action exists twice on this tab.
    /// Build 95 (dedup): the GRID header omits the category jump
    /// (`includeCategoryJump: false`) — the grid already carries
    /// the category chips (`SectionCategoryChips` in
    /// `gridScrollHeader`), so the pill's jump picker was a
    /// second category selector on the same screen; its scroll
    /// target also has no consumer in grid mode (only
    /// `shelvesContent` observes `pendingScrollTarget`), so the
    /// jump was dead there. The shelves header has no chips and
    /// keeps the jump as its one category selector.
    @ViewBuilder
    private func liveTabHeaderRow(includeSortFilter: Bool, includeCategoryJump: Bool = true) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(L("dashboard.live"))
                .font(.largeTitle.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                NavigationLink {
                    FavoritesView(playlist: playlist, initialType: "live")
                } label: {
                    Image(systemName: "star.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("favorites.title"))

                // === B5 (build 61) Item 11: Multiview entry ===
                Button {
                    showMultiview = true
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .disabled(contentStore.liveCategories.isEmpty)
                .accessibilityLabel(L("multiview.title"))

                // Build 61 (B8, Z13): grid/list view toggle — one
                // tap switches the main browsing surface; the
                // choice persists in AppStorage.
                Button {
                    Haptics.selection()
                    liveViewMode = liveViewMode == "grid" ? "list" : "grid"
                } label: {
                    Image(systemName: liveViewMode == "grid" ? "list.bullet" : "square.grid.2x2")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L(liveViewMode == "grid" ? "channels.view.list" : "channels.view.grid"))

                if includeCategoryJump {
                    Button {
                        showingCategoryPicker = true
                    } label: {
                        Image(systemName: "list.bullet.indent")
                            .font(.body.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(contentStore.liveCategories.isEmpty)
                    .accessibilityLabel(L("list.jump_to_category"))
                }

                if includeSortFilter {
                    LiveSortFilterButton(filter: $gridFilter)
                }
            }
            .padding(.horizontal, 4)
            .background(Capsule().fill(AppTheme.elevated))
            .overlay(Capsule().stroke(AppTheme.cardBorderColor, lineWidth: 1))
            // Build 95 (beauty): ONE soft elevation shadow for the
            // tab's single header pill (not per-cell — the pill
            // exists once per screen), so it lifts gently off the
            // near-black background instead of sitting flat.
            .shadow(color: AppTheme.cardShadowColor, radius: 6, y: 2)
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }

    /// Build 89 (item 3): the grid mode's scroll header — title
    /// row, the in-grid search field and the category chips, in
    /// the order the pinned block had them, passed into
    /// `LiveCategoryContent` to render as the first element of
    /// its scroll flow. The search field keeps its build-63
    /// wiring verbatim (same binding, same debounce below) — it
    /// only changed position, from a pinned VStack above the
    /// grid into the grid's own scroll content.
    private var gridScrollHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            liveTabHeaderRow(includeSortFilter: true, includeCategoryJump: false)
                .padding(.top, 8)
            CatalogSearchField(text: $gridSearchText, placeholder: L("live.search_placeholder"))
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.top, 12)
                .padding(.bottom, 4)
            // Build 65 (inside-sections design): category chips
            // above the channel grid — the REAL provider
            // categories, filtering the grid in place (the
            // in-grid search above keeps its build-63 behavior
            // across the full catalog).
            if liveChipCategories.count > 1 {
                SectionCategoryChips(
                    categories: liveChipCategories,
                    selectedCategoryId: $selectedCategoryId
                )
                .padding(.vertical, 8)
            }
            // Build 93 (E1, C1#6): grid mode gains the two
            // "get me back to my channels fast" affordances the
            // shelves header always had — the Favorites filter
            // chip (the SAME `favoritesOnly` state the shared
            // recompute pass already honors for the grid items)
            // and the Continue Watching rail. The rail renders
            // only in the plain browse state (no chip selected,
            // no active search) — over a filtered grid it would
            // be noise, exactly the condition the grouped
            // presentation itself uses.
            HStack(spacing: 8) {
                PillChipButton(title: L("favorites.title"), isSelected: favoritesOnly) {
                    Haptics.selection()
                    favoritesOnly.toggle()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.top, 6)

            if selectedCategoryId == nil
                && gridDebouncedQuery.trimmingCharacters(in: .whitespaces).isEmpty {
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
            }
        }
    }

    /// Home header, top block. Round 5 order was count → search →
    /// chips → hero. Round 7 (owner's direct order: "search must
    /// be at the top"): the search bar is the FIRST element under
    /// the title, above the count line and the hero. The tab still
    /// has exactly ONE search entry. Round 8 removed the chips row
    /// (see the init note).
    /// Build 89 (item 3): the title + toolbar pill row leads the
    /// header (it scrolls with the shelves — it is inside the same
    /// ScrollView).
    /// Build 95 (W2): the header is SPLIT in two so the shelves
    /// scroll can put the primary surface FIRST: this top block
    /// (title row, search, the Favorites filter chip, count line),
    /// then the Continue Watching row, then
    /// `shelvesFeaturedBlock` (hero + Browse Categories), then the
    /// category shelves. Before the split, Continue Watching
    /// rendered BELOW the hero and the Browse Categories shelf —
    /// a primary "resume" surface buried under two browse blocks.
    @ViewBuilder
    private var shelvesTopBlock: some View {
        liveTabHeaderRow(includeSortFilter: false)
            .padding(.top, 8)

        HomeSearchBar(placeholder: L("home.search_placeholder")) {
            showSearchSheet = true
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .padding(.top, 12)

        // B3: Favorites filter chip (the tab's one filter chip).
        HStack(spacing: 8) {
            PillChipButton(title: L("favorites.title"), isSelected: favoritesOnly) {
                Haptics.selection()
                favoritesOnly.toggle()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .padding(.top, 12)

        Text(L("home.count_channels", CatalogCountFormatter.string(liveChannelSections.reduce(0) { $0 + $1.streams.count })))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 10)
    }

    /// Build 95 (W2): the shelves' featured block — the hero and
    /// the Browse Categories shelf, unchanged in content and
    /// internal order; it now renders AFTER the Continue Watching
    /// row (see `shelvesTopBlock`).
    @ViewBuilder
    private var shelvesFeaturedBlock: some View {
        Group {
            if let hero = heroStream {
                LiveHeroCard(
                    stream: hero,
                    nowProgramTitle: nil,
                    previewURL: PlaybackURLBuilder(playlist: playlist).liveURL(streamId: hero.streamId),
                    previewActive: heroPreviewActive,
                    userAgent: playlist.trimmedUserAgent,
                    customHeaders: playlist.customHeaders
                ) {
                    presentLiveSelection(LivePlayerSelection(stream: hero, history: heroHistory(for: hero)))
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.top, 16)
                // Round 7 (landscape): the hero is 16:9 over the full
                // content width — in landscape that is ~820 pt wide ×
                // ~461 pt tall, taller than the whole viewport. Cap the
                // card at 560 pt wide (≈315 pt tall) and center it;
                // portrait widths (~361 pt) never reach the cap.
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .onScrollVisibilityChange(threshold: 0.25) { visible in
                    heroScrollVisible = visible
                }
            }

            if trendingStreams.count >= 4 {
                TrendingChannelsShelf(
                    playlist: playlist,
                    items: trendingStreams,
                    onStreamSelected: { stream, history in
                        presentLiveSelection(LivePlayerSelection(stream: stream, history: history))
                    },
                    favoriteIds: favoriteLiveIds
                )
                .padding(.top, 20)
            }
        }
    }

    // @ViewBuilder: the two modes return different opaque view types;
    // a plain `some View` body cannot branch between them.
    @ViewBuilder
    private var contentList: some View {
        // Build 61 (B8, Z13): grid is the default browsing surface;
        // the shelf ("list") layout is one toolbar tap away.
        // Build 95 (FX-APP W4): the grid/list mode swap fades
        // through the shared contentIn token instead of hard-
        // cutting (opacity only, stilled by Motion.animate
        // under Reduce Motion / motion-off).
        Group {
            if liveViewMode == "grid" {
                gridContent
            } else {
                shelvesContent
            }
        }
        .animation(Motion.animate(Motion.contentIn), value: liveViewMode)
    }

    /// Z13 grid mode: in-list search field (C11 — name + provider
    /// number, as-you-type) atop the large logo grid. The grid itself
    /// is the SAME `LiveCategoryContent` the category screens use
    /// (one card system, O3), fed every visible channel.
    /// Build 89 (item 3): the search field + chips are no longer
    /// pinned in a VStack above the grid — the whole top block
    /// (title row, search, chips) is passed in as the grid's
    /// `scrollHeader` and renders as the first element of the
    /// grid's own scroll flow.
    private var gridContent: some View {
        // Build 80: browsing "All" (no category chip, no
        // active search) renders the grid GROUPED by category
        // with a section header per group; a chip selection or
        // an active search keeps the flat presentation exactly
        // as before (nil sections).
        LiveCategoryContent(
            playlist: playlist,
            items: gridItems,
            groupedSections: (selectedCategoryId == nil
                && gridDebouncedQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                ? gridSections : nil,
            filter: $gridFilter,
            scrollHeader: AnyView(gridScrollHeader),
            onStreamSelected: { stream, history in
                presentLiveSelection(LivePlayerSelection(stream: stream, history: history))
            }
        )
        .equatable()
        // Build 88 (F3): the floating tab bar pill overlays
        // this tab's content — reserve its height at the
        // bottom of the scroll surface so the last shelf/row
        // never rests under it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: LiveTabBarClearance.height)
        }
        .onChange(of: gridSearchText) { _, new in
            gridDebounceTask?.cancel()
            gridDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { gridDebouncedQuery = new }
            }
        }
        .onDisappear { gridDebounceTask?.cancel(); gridDebounceTask = nil }
        // Build 75: no `.task` here — the debounced query rides in
        // the root's single `liveRecomputeToken`.
    }

    private var shelvesContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                shelvesTopBlock

                // Round 8: no chip switch anymore (see the init note) —
                // the shelves are the tab's only content arrangement,
                // with the Continue Watching row as its one History
                // surface.
                // Build 95 (W2): the row is the FIRST content
                // section of the scroll (directly under the top
                // block) — the primary resume surface leads,
                // ahead of the hero / Browse Categories featured
                // block and the category shelves. The row still
                // self-hides when there is no live history, so a
                // fresh install loses nothing to the move. Grid
                // mode already had this order (its header carries
                // the same row above the grouped sections).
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

                shelvesFeaturedBlock

                LazyVStack(spacing: 0) {
                    // Build 91 (O5): the shelves render in the
                    // visit's rotated order (shelfCategories) —
                    // displayCategories itself stays canonical
                    // for every other consumer.
                    ForEach(shelfCategories) { category in
                        LiveCategoryShelfRow(
                            playlist: playlist,
                            category: category,
                            items: displayItemsByCategory[category.id] ?? [],
                            onStreamSelected: { stream, history in
                                presentLiveSelection(LivePlayerSelection(stream: stream, history: history))
                            },
                            isStreamsLoading: !contentStore.streamsLoaded,
                            favoriteIds: favoriteLiveIds
                        )
                        .equatable()
                        // Build 95 (FX-APP W4): the category
                        // sections take the shared one-shot
                        // section entrance, matching the M3U
                        // group rows and the Home / Favorites
                        // section treatment — one fade + small
                        // rise per appearance, fully stilled by
                        // the EffectsGate. The tiles inside keep
                        // their own capped card entrance.
                        .sectionAppear()
                        .id(category.id)
                    }
                }
                // Build 95 (FX-APP W4): the Favorites filter
                // swap fades quietly through the shared
                // contentIn token instead of hard-cutting the
                // shelf stack (opacity only; Motion.animate
                // stills it under Reduce Motion / motion-off).
                // The grid mode's equivalent swap is covered by
                // LiveCategoryContent's display-swap fade.
                .animation(Motion.animate(Motion.contentIn), value: favoritesOnly)
            }
            // Build 88 (F3): same floating-bar clearance as the
            // grid surface — the last category shelf must clear
            // the tab bar pill.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: LiveTabBarClearance.height)
            }
            .refreshable {
                // SwiftUI can cancel the refreshable task when the ScrollView redraws;
                // the cancellation propagated to the child URLSession requests and produced a "cancelled"
                // error. An independent Task is not affected by cancellation; await task.value
                // keeps the spinner until the work finishes.
                let work = Task { await contentStore.refreshFromNetwork(playlist: playlist, only: .live) }
                await work.value
                // C12: success haptic + UI sound on real completion.
                if contentStore.loadError == nil {
                    Haptics.success()
                    AppSound.play(.refreshSuccess)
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
            // Build 61 fixer (O9): bind the shelves list to the
            // persisted anchor — the system tracks the first-visible
            // category shelf; the store write keeps it for the next
            // appearance, and the restore below re-applies it (a
            // jump — setting the binding never animates).
            .scrollPosition(id: $scrollAnchorID, anchor: .top)
            .onChange(of: scrollAnchorID) { _, newValue in
                if let newValue {
                    ScrollAnchorStore.save(newValue, surface: "live", playlistId: playlist.id)
                }
            }
            .onAppear { restoreScrollAnchor() }
            .onChange(of: displayCategories.map(\.id)) { _, _ in restoreScrollAnchor() }
        }
    }

    /// O9 restore: once the shelves exist, jump back to the
    /// persisted first-visible shelf (only when it is still in the
    /// list and the position is not already there).
    private func restoreScrollAnchor() {
        guard !displayCategories.isEmpty,
              let saved = ScrollAnchorStore.anchor(surface: "live", playlistId: playlist.id),
              saved != scrollAnchorID,
              displayCategories.contains(where: { $0.id == saved })
        else { return }
        scrollAnchorID = saved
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

    /// Round 3: with the native search bar removed there is no in-tab
    /// query anymore — the display set is simply every visible category
    /// with its streams, exactly what the old empty-query path produced.
    ///
    /// Build 75 (performance): the heavy middle of this pass — the
    /// per-category channel order over every bucket, the
    /// hidden-channel / favorites / dead filters, the grid flatten
    /// + search + chip filter and the sections build — used to run
    /// entirely on the main actor, and eight separate `.task(id:)`
    /// modifiers could each re-fire it, so a single tab switch
    /// queued several full walks over the whole live catalog
    /// (~6.8k channels) ahead of the first frame. Now the main
    /// actor only snapshots the inputs (store reads + the saved
    /// channel orders), ONE combined token triggers the pass (see
    /// `liveRecomputeToken`), the value work runs in a detached
    /// task, and the four display values publish once at the end.
    /// Filter order and published results are unchanged.
    private func recomputeFilter() async {
        guard playlist.id == contentStore.activePlaylistId else {
            displayCategories = []; displayItemsByCategory = [:]; liveChannelSections = []; gridSections = []; return
        }
        let pid = playlist.id
        // Main-actor snapshots (cheap reads only).
        let hidden = hiddenStore.hiddenIds(playlistId: pid, type: "live")
        // Build 95 (W2): one rail per category — the ordered list
        // is de-duplicated by category id (first occurrence wins,
        // order unchanged), so a provider/order-store duplicate
        // can never render the same category shelf twice on this
        // tab (the grouped grid sections are built from the same
        // list and inherit the guard).
        var seenCategoryIds = Set<String>()
        let orderedCategories = orderStore.applyOrder(
            contentStore.liveCategories.filter { !hidden.contains($0.id) },
            playlistId: pid, type: "live"
        ) { $0.id }
            .filter { seenCategoryIds.insert($0.id).inserted }
        // Build 95 (W2): the pinned/favorites tier inputs for the
        // shelves (see the detached pass) — the FULL favorite set,
        // not the favoritesOnly-filtered one, plus the playlist's
        // pinned stream ids.
        let pinnedIds = pinnedStore.pinnedIds(playlistId: pid)
        let allFavoriteIds = Set(favoriteLiveChannels.map(\.stream.streamId))
        let byCategory = contentStore.liveStreamsByCategoryId
        // B2 (build 61, item 12): the saved per-category channel
        // orders, snapshotted per bucket (the detached pass applies
        // them via `ChannelOrderStore.applySavedOrder`). Buckets
        // with no saved order are absent here and pass through as
        // the identity in the detached pass, exactly as
        // `applyOrder` treats them.
        var savedOrders: [String: [String]] = [:]
        for bucketId in byCategory.keys {
            let saved = channelOrderStore.orderedIds(playlistId: pid, categoryId: bucketId)
            if !saved.isEmpty { savedOrders[bucketId] = saved }
        }
        let hiddenChannels = HiddenChannelStore.shared.hiddenIds(playlistId: pid)
        let favoriteIds: Set<Int>? = favoritesOnly ? Set(favoriteLiveChannels.map(\.stream.streamId)) : nil
        let hideDead = ChannelHealthStore.hideDeadEnabled
        let deadKeys: Set<String> = hideDead ? channelHealth.deadKeys() : []
        let streamsLoaded = contentStore.streamsLoaded
        let query = gridDebouncedQuery
        let chipCategory = selectedCategoryId

        let result = await Task.detached(priority: .userInitiated) { () -> (
            categories: [DBCategory],
            itemsByCategory: [String: [LiveStreamWithCategory]],
            grid: [LiveStreamWithCategory],
            gridSections: [LiveChannelGridSection],
            sections: [LiveChannelCategorySection]
        ) in
            // B2 (build 61, item 12): apply the user's persisted
            // per-category channel order (tier 3 of the O7
            // in-category order). With no saved order this is the
            // identity, so the provider order stands; explicit
            // name sorts in the category screens still override it
            // there, as they do the provider order today.
            var itemsByCategory: [String: [LiveStreamWithCategory]] = [:]
            itemsByCategory.reserveCapacity(byCategory.count)
            for (bucketId, items) in byCategory {
                if let saved = savedOrders[bucketId] {
                    itemsByCategory[bucketId] = ChannelOrderStore.applySavedOrder(items, saved: saved) {
                        String($0.stream.streamId)
                    }
                } else {
                    itemsByCategory[bucketId] = items
                }
            }
            // Build 61 (B8, H2): per-channel hides apply to the
            // shelves as well as the category grids (same
            // HiddenChannelStore).
            if !hiddenChannels.isEmpty {
                itemsByCategory = itemsByCategory.mapValues { items in
                    items.filter { !hiddenChannels.contains($0.stream.streamId) }
                }
            }
            var categories = orderedCategories
            if let favoriteIds {
                // B3: keep only favorite channels (and categories
                // that still hold one) — hero, trending and the
                // play queue all derive from these same display
                // values.
                itemsByCategory = itemsByCategory.mapValues { items in
                    items.filter { favoriteIds.contains($0.stream.streamId) }
                }
                categories = categories.filter { !(itemsByCategory[$0.id]?.isEmpty ?? true) }
            }
            if hideDead {
                // Build 61 (B9, Q10): hide channels marked dead
                // (≥3 consecutive playback failures) from the
                // shelves, the hero/trending derivation and the
                // play queue.
                if !deadKeys.isEmpty {
                    itemsByCategory = itemsByCategory.mapValues { items in
                        items.filter {
                            !deadKeys.contains(ImportedSubtitleStore.contentKey(
                                playlistId: pid, type: "live", streamId: String($0.stream.streamId)
                            ))
                        }
                    }
                    categories = categories.filter { !(itemsByCategory[$0.id]?.isEmpty ?? true) }
                }
            }
            // Build 95 (W2): pinned → favorites tier at the head
            // of every category bucket — the O7 tier the grid has
            // always applied (`LiveCategoryContent.process`) but
            // the shelves never did, so a pinned channel led its
            // grid section yet sat mid-shelf here. Applied over
            // the final filtered buckets (saved custom order is
            // tier 3 and stays the within-tier order, per
            // `ChannelOrdering`'s contract); the sections, grid
            // and shelves all derive from these buckets below, so
            // the tier holds on every Live TV surface of this tab.
            if !pinnedIds.isEmpty || !allFavoriteIds.isEmpty {
                itemsByCategory = itemsByCategory.mapValues { items in
                    ChannelOrdering.pinnedFavoritesFirst(
                        items, pinned: pinnedIds, favorites: allFavoriteIds
                    ) { $0.stream.streamId }
                }
            }
            // Build 61 (B8, Z6): once the catalog is actually
            // loaded, empty categories leave the shelf list by
            // default (the Appearance toggle brings them back).
            // Applied AFTER the hidden-category and favorites
            // filters, so an empty locked/hidden category stays
            // hidden regardless.
            if streamsLoaded {
                categories = EmptyCategoryVisibility.visible(categories) {
                    itemsByCategory[$0.id]?.count ?? 0
                }
            }
            // Build 95 (W2): the BROWSE-display buckets — W3's
            // `ChannelBackupClassifier` (Models/CatalogFilter.swift)
            // drops a backup variant ("…_Back_1") from a bucket
            // when its primary is in the SAME bucket, so the
            // variant no longer renders as a duplicate tile next
            // to its primary on the shelves or the tab's grid.
            // Per the classifier's contract this applies ONLY to
            // browse tiles: the published sections (hero,
            // trending, the playback queue and the header count)
            // keep the RAW buckets below, an active search keeps
            // the raw flat list, and the See-All grids
            // (LiveCategoryDetailView / AllLiveView, which read
            // the content store directly) stay unfiltered — every
            // backup channel remains reachable and playable.
            // Orphan backups (primary absent) are never
            // suppressed by the classifier.
            let browseItemsByCategory = itemsByCategory.mapValues { items in
                ChannelBackupClassifier.browseDisplayList(items) { $0.stream.name }
            }
            // Build 61 (B8, Z13): the grid surface's flat item
            // list — the same display set as the shelves, flattened
            // in category order, with the grid's in-list search
            // applied (name + provider number, C11/H5). Build 75:
            // the build-65 category chip's filter applies at the
            // end of the same pass — it used to re-run as a
            // computed property on every body pass.
            // Build 95 (W2): the flat browse list flattens the
            // BROWSE buckets (backup variants suppressed — see
            // `browseItemsByCategory` above).
            let flat = categories.flatMap { browseItemsByCategory[$0.id] ?? [] }
            // Build 80: the "All" browse groups — the SAME display
            // set as `flat`, split per category BEFORE the search
            // and chip filters narrow the flat list. Group order is
            // `categories` order (the catalog's category order, the
            // same order the filter chips use); channel order
            // inside a group is the bucket order verbatim (saved
            // custom channel order already applied above), so
            // flattening the groups reproduces `flat` exactly.
            let gridSections = categories.compactMap { cat -> LiveChannelGridSection? in
                let items = browseItemsByCategory[cat.id] ?? []
                guard !items.isEmpty else { return nil }
                // Build 98 (E): section headers show the cleaned
                // name, like the picker and chips.
                return LiveChannelGridSection(id: cat.id, title: CatalogDisplayTitle.cleaned(cat.name), items: items)
            }
            let q = query.trimmingCharacters(in: .whitespaces)
            // Build 95 (W2): an active search reads the RAW
            // buckets — per the backup classifier's contract a
            // backup variant stays findable by its own name; only
            // the un-searched browse lists above suppress it.
            var grid = q.isEmpty ? flat : categories.flatMap { itemsByCategory[$0.id] ?? [] }.filter {
                CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0.stream.name)
                    || ($0.stream.channelNumber.map { String($0) == q } ?? false)
            }
            // Build 92 (a09 F2): a typed query ranks its matches
            // (exact → prefix → fuzzy, the All-browse precedent) —
            // the flat grid used to keep raw catalog order while
            // every sibling surface ranked. The chip filter below
            // applies after and preserves this order; the grouped
            // sections are only handed to the content view when
            // the query is empty, so they are untouched.
            if !q.isEmpty {
                grid = CatalogTextSearch.sortLiveByRelevance(grid, search: q)
            }
            if let chipCategory {
                // Build 98 (E): the chip stands for every category
                // sharing its CLEANED name (the chips list dedupes
                // on it) — filter by the merged id SET, so the
                // absorbed categories' channels stay reachable
                // under the one chip that names them.
                let chipKey = categories.first(where: { $0.id == chipCategory })
                    .map { CatalogDisplayTitle.cleaned($0.name).lowercased() }
                let chipIds = Set(categories.filter {
                    CatalogDisplayTitle.cleaned($0.name).lowercased() == chipKey
                }.map(\.id))
                grid = grid.filter { chipIds.contains($0.stream.categoryId ?? "") }
            }
            // Round 8 (audit A3): cache the sections here — the
            // old computed property's mapping, verbatim — so body,
            // hero, trending and the count line read this instead
            // of re-mapping per render.
            let sections = categories.compactMap { cat -> LiveChannelCategorySection? in
                let streams = itemsByCategory[cat.id]?.map(\.stream) ?? []
                guard !streams.isEmpty else { return nil }
                // Build 98 (E): cleaned section title (see above).
                return LiveChannelCategorySection(id: cat.id, title: CatalogDisplayTitle.cleaned(cat.name), streams: streams)
            }
            // Build 95 (W2): the published per-category items are
            // the BROWSE buckets (the shelves' tiles); `sections`
            // above deliberately kept the raw buckets.
            return (categories, browseItemsByCategory, grid, gridSections, sections)
        }.value
        guard !Task.isCancelled else { return }
        // Build 99 (speed): no-change guard at the ROOT publish —
        // the same cheap signature the grid child has used since
        // build 89 (counts + boundary ids + section totals,
        // staged in separate statements per the build-89
        // type-checker lesson). A channelHealth revision re-runs
        // this pass even when its output is identical (hide-dead
        // off); republishing the full ~6.8k dictionary and
        // section arrays re-diffed the whole tab for nothing.
        // The lead pin and warm-up below still run either way.
        let sameCats = displayCategories.count == result.categories.count
            && displayCategories.first?.id == result.categories.first?.id
            && displayCategories.last?.id == result.categories.last?.id
        let oldItemsTotal = displayItemsByCategory.values.reduce(0) { $0 + $1.count }
        let newItemsTotal = result.itemsByCategory.values.reduce(0) { $0 + $1.count }
        let sameGrid = gridItems.count == result.grid.count
            && gridItems.first?.stream.streamId == result.grid.first?.stream.streamId
            && gridItems.last?.stream.streamId == result.grid.last?.stream.streamId
        let sameGridSections = gridSections.count == result.gridSections.count
            && gridSections.first?.id == result.gridSections.first?.id
            && gridSections.last?.id == result.gridSections.last?.id
        let sameSections = liveChannelSections.count == result.sections.count
            && liveChannelSections.first?.id == result.sections.first?.id
            && liveChannelSections.last?.id == result.sections.last?.id
        let unchanged = sameCats && oldItemsTotal == newItemsTotal
            && sameGrid && sameGridSections && sameSections
        if !unchanged {
            displayCategories = result.categories
            displayItemsByCategory = result.itemsByCategory
            gridItems = result.grid
            gridSections = result.gridSections
            liveChannelSections = result.sections
        }
        // Build 91 (O5): the shelf lead pin runs over the
        // finalized display categories, BEFORE the warm-up
        // below so the shelves that actually lead this visit
        // are the ones warmed.
        applyShelfLeadPin()
        // Build 90 (F5b): shelves mode gets its up-front warm-up
        // HERE, at model publish. The grid has always warmed its
        // first logos when its model is built (`LiveCategoryContent
        // .recompute` ends in a prefetch), but the shelves issued
        // NO prefetch from this pass at all — a shelf started
        // warming only when its own row appeared on screen, so a
        // cold open painted whole shelves as placeholder tiles
        // and a fast fling outran the per-row warm-ups (detection
        // D2, P1 mechanism 1). Warm the first two shelves' head
        // batches with the tiles' exact render requests; the
        // rows' own on-appear prefetch stays as the deeper-scroll
        // mechanism. Grid mode skips this — its model-build
        // prefetch already covers the same moment.
        if liveViewMode == "list" {
            // Build 91 (O5): warm the shelves that LEAD this
            // visit (the rotated order), not the canonical
            // head — after a rotation the canonical first two
            // may sit far down the scroll.
            for category in shelfCategories.prefix(2) {
                let head = (result.itemsByCategory[category.id] ?? [])
                    .prefix(CategoryShelf.prefetchHeadCount)
                // Build 95 (IMG-logos): prefetch must warm the
                // RESOLVED logo URL the tile renders (build 94's
                // iptv-org library match when one exists), not the
                // raw panel icon — ListImagePrefetch keys on the
                // exact request, so warming the panel URL left the
                // library-logo render cold (and vice versa).
                let urls = head
                    .compactMap { liveLogoURL(for: $0.stream) }
                ListImagePrefetch.start(
                    urls: urls,
                    width: LiveChannelTileMetrics.logoWidth,
                    height: LiveChannelTileMetrics.logoHeight,
                    loadProfile: .shelf
                )
            }
        }
    }

    private func liveStream(for item: DBWatchHistory) -> DBLiveStream? {
        let streamId = Int(item.streamId) ?? 0
        // Build 75 (performance): scan the cached sections lazily
        // in queue order — the same first match the flattened
        // `livePlaybackQueue` scan produced, without building the
        // whole queue array per call.
        if let match = liveChannelSections.lazy.flatMap(\.streams).first(where: { $0.streamId == streamId }) {
            return match
        }
        // Lazy search: the eager flatMap+map was copying the whole catalog twice and adding
        // tens of ms to the tap latency; .lazy.joined() builds no intermediate array and stops at the .first match.
        return contentStore.liveStreamsByCategoryId.values
            .lazy
            .joined()
            .first(where: { $0.stream.streamId == streamId })?
            .stream
    }
}

// MARK: - Category shelf (horizontal preview)
private enum CategoryShelf {
    static let prefetchHeadCount = 16 // Round 7: 32 → 16 (see ListImagePrefetch — bounds speculative decode work per shelf)
}

struct LiveCategoryShelfRow: View, Equatable {
    let playlist: Playlist
    let category: DBCategory
    let items: [LiveStreamWithCategory]
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil
    var isStreamsLoading: Bool = false
    /// Build 98 (A4): the tab's favourite-id set, handed down so
    /// tiles read their badge as a value (see LiveChannelTile).
    var favoriteIds: Set<Int> = []

    static func == (lhs: LiveCategoryShelfRow, rhs: LiveCategoryShelfRow) -> Bool {
        // Build 90 (F8): the cheap boundary signature, staged
        // into separate statements (the build-89 fix-round-1
        // lesson — one chained expression in this file timed out
        // the type-checker). The full-array equality this
        // replaces walked EVERY item of EVERY shelf row on every
        // parent re-render (~6.8k items across ~100 rows —
        // detection D2, S5), where the grid's content view has
        // used count + boundary ids since build 89. A mid-list
        // change with identical boundaries is invisible until
        // another input moves — the same accepted trade-off as
        // `LiveCategoryContent.==`.
        let samePlaylist = lhs.playlist.id == rhs.playlist.id
        let sameCategory = lhs.category == rhs.category
        let sameCount = lhs.items.count == rhs.items.count
        let sameFirst = lhs.items.first?.stream.streamId == rhs.items.first?.stream.streamId
        let sameLast = lhs.items.last?.stream.streamId == rhs.items.last?.stream.streamId
        let sameLoading = lhs.isStreamsLoading == rhs.isStreamsLoading
        // Build 98 (A4): a favourite toggle must re-render the
        // row (its tiles' badges read the set) — the set is
        // small (the user's favourites), so equality stays cheap.
        let sameFavorites = lhs.favoriteIds == rhs.favoriteIds
        return samePlaylist && sameCategory && sameCount && sameFirst && sameLast && sameLoading && sameFavorites
    }

    var body: some View {
        // Build 95 (W2): a LOADED category with no channels
        // renders nothing at all — no orphan section header and
        // no empty rail under it. The loading case keeps its
        // placeholder in `shelfContent`: while streams are still
        // landing, a bucket can be legitimately momentarily
        // empty and the shelf holds its place. This is the
        // render-layer half of the empty-category rule — the
        // recompute pass already drops empty categories from the
        // shelf list once loaded unless the Appearance toggle
        // shows them, and with the toggle ON this guard is what
        // keeps those categories from painting empty headers on
        // the Live tab (the category itself stays reachable in
        // the category picker and the All Channels browse).
        if items.isEmpty && !isStreamsLoading {
            EmptyView()
        } else {
            shelfContent
        }
    }

    private var shelfContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Round 8: the ONE shelf-header style — was a headline +
            // chevron NavigationLink with a trailing count badge; now
            // CinematicSectionHeader carries the same destination and
            // the same real per-category count badge (elite pattern).
            // Build 98 (E): the header shows the cleaned name
            // (the destination still takes the untouched
            // category record).
            CinematicSectionHeader(title: CatalogDisplayTitle.cleaned(category.name), count: items.isEmpty ? nil : items.count) {
                LiveCategoryDetailView(playlist: playlist, category: category)
            }

            if items.isEmpty {
                if isStreamsLoading {
                    // Build 95 (FX-APP W4): the loading shelf
                    // placeholder joins the shared skeleton
                    // treatment — tile-shaped blocks under ONE
                    // shimmer sweep on the container (the D4
                    // rule: never per-cell shimmer), at the
                    // exact height the loaded shelf occupies so
                    // the real tiles land without a layout jump.
                    // The sweep renders nothing when the
                    // EffectsGate is closed, leaving the blocks
                    // static. Replaces the bare clear spacer
                    // this state used to show.
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(0..<3, id: \.self) { _ in
                            VStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                                    .fill(AppTheme.elevated)
                                    .frame(width: LiveChannelTileMetrics.width, height: LiveChannelTileMetrics.height)
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(AppTheme.elevated)
                                    .frame(width: 96, height: 12)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: LiveChannelTileMetrics.height + 52, alignment: .top)
                    .clipped()
                    .shimmerSweep(active: true)
                } else {
                    Text(L("live.empty.no_channel_in_category"))
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, AppTheme.spacingScreenMargin)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            // Build 88 (Part 2-A): the wide glass
                            // logo tile replaces the small square
                            // card on the category shelves.
                            LiveChannelTile(
                                playlistId: playlist.id,
                                stream: item.stream,
                                imageLoadProfile: .shelf,
                                isFavorite: favoriteIds.contains(item.stream.streamId)
                            ) { stream, history in
                                onStreamSelected?(stream, history)
                            }
                            .liveCardContextMenu(
                                playlist: playlist,
                                stream: item.stream,
                                categoryId: category.id,
                                categoryName: category.name
                            )
                            // Build 83 (item 5): the category
                            // shelves get the same one-shot card
                            // entrance the trending shelf already
                            // had (`shelfCardAppear` — gated by
                            // the EffectsGate, indices ≥ 12
                            // pre-shown, transform/opacity only).
                            .shelfCardAppear(index: index)
                            // Round 20 (R20-5): as each cell appears,
                            // warm the logos just ahead of it — the
                            // old head-only prefetch left every logo
                            // past the first 16 a cold request during
                            // fast horizontal scrolls.
                            .onAppear {
                                prefetchWindow(from: items, after: index)
                            }
                        }
                    }
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                }
                .onAppear {
                    prefetchIcons(from: items)
                }
                .onDisappear {
                    // Round 20 (R20-5): retract this shelf's
                    // not-yet-started head batch so a fast vertical
                    // fling doesn't leave the shared prefetch queue
                    // full of shelves the user already passed.
                    stopPrefetchIcons(from: items)
                    // Build 90 (F5a): retract the per-cell WINDOW
                    // batches too — the head retraction alone left
                    // every window batch (8 logos per appeared
                    // cell) queued forever, draining through the
                    // shared 6-wide prefetcher long after the
                    // shelf was gone (detection D2, P1 mechanism 3).
                    stopPrefetchWindows(from: items)
                }
            }
        }
        // Build 95 (beauty): vertical padding 6 → 10 — shelf rows
        // breathe against each other instead of stacking tight.
        .padding(.vertical, 10)
    }

    private func prefetchIcons(from list: [LiveStreamWithCategory]) {
        // Build 95 (IMG-logos): resolved library-first URL, the
        // exact request the tile renders (see the model-publish
        // warmup note).
        let urls = list.prefix(CategoryShelf.prefetchHeadCount)
            .compactMap { liveLogoURL(for: $0.stream) }
        ListImagePrefetch.start(
            urls: urls,
            width: LiveChannelTileMetrics.logoWidth,
            height: LiveChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }

    /// Round 20 (R20-5): the scroll window ahead of the cell at
    /// `index` (see ListImagePrefetch.scrollWindow).
    /// Build 90 (F5a): the batch starts under this row's keyed
    /// prefetch key for the cell, so the row's `onDisappear`
    /// can retract it by key (see `stopPrefetchWindows`) — the
    /// plain start/stop pair would force the row to rebuild
    /// the exact URL list at disappear time, which live
    /// catalog state no longer guarantees.
    private func prefetchWindow(from list: [LiveStreamWithCategory], after index: Int) {
        let start = index + 1
        guard start < list.count else { return }
        let urls = list[start..<min(start + ListImagePrefetch.scrollWindow, list.count)]
            .compactMap { liveLogoURL(for: $0.stream) }
        ListImagePrefetch.start(
            keyed: windowPrefetchKey(after: index),
            urls: urls,
            width: LiveChannelTileMetrics.logoWidth,
            height: LiveChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }

    /// Build 90 (F5a): the keyed-prefetch key for the window
    /// batch started by the cell at `index` — stable per row
    /// (playlist + category) and per cell position.
    private func windowPrefetchKey(after index: Int) -> String {
        "live-shelf-window|\(playlist.id.uuidString)|\(category.id)|\(index)"
    }

    private func stopPrefetchIcons(from list: [LiveStreamWithCategory]) {
        let urls = list.prefix(CategoryShelf.prefetchHeadCount)
            .compactMap { liveLogoURL(for: $0.stream) }
        ListImagePrefetch.stop(
            urls: urls,
            width: LiveChannelTileMetrics.logoWidth,
            height: LiveChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }

    /// Build 90 (F5a): retract every window batch this row
    /// started, by key — the keyed API remembers the exact
    /// batch, so no URL list is rebuilt here. Unknown keys
    /// are a no-op in that API, so positions whose cells
    /// never appeared cost one dictionary lookup each;
    /// batches already in flight finish into the memory
    /// cache, exactly as with the head retraction.
    private func stopPrefetchWindows(from list: [LiveStreamWithCategory]) {
        for index in list.indices {
            ListImagePrefetch.stop(keyed: windowPrefetchKey(after: index))
        }
    }
}

/// Build 88 (F3): bottom clearance for the Live tab's scroll
/// surfaces. On iOS 26 the system tab bar renders as a floating
/// glass pill OVER the content, and the last shelf/row rested
/// half-hidden under it (owner's build-87 recording). The inset
/// reserves the pill's height plus its breathing margin.
enum LiveTabBarClearance {
    static let height: CGFloat = 84
}

/// Shared geometry for the wide Live TV tile (build 88) — the
/// shelf rows, the grouped browse and the prefetch requests all
/// size from here, so a logo is decoded once at the size every
/// surface renders. Build 89 (item 4): the owner liked the wide
/// tiles but found them a bit too big — the fixed shelf size
/// shrinks modestly (216×122 → 192×108, the same 16:9 family);
/// the grid surfaces use the tile's flexible-width form, whose
/// card follows its grid cell at the same 16:9 ratio.
/// Build 90 (F3): the logo box grows 132×74 → 168×92 (12 pt
/// side / 8 pt vertical margins inside the 192×108 card).
/// Aspect-fit in the old box shrank wide wordmark logos
/// (~3.5–4:1, e.g. beIN SPORTS) to ≈132×33–38 pt strips —
/// a third of the card's height, faint on the dark card
/// gradient (detection D2, P3). A 3.5:1 wordmark now renders
/// 168×48 and squarer logos gain the full 92 pt. The request
/// (504×276 px at 3x) stays under both CachedImage profile
/// caps (shelf 640 / grid 768), so the decode is still exact
/// device pixels and every surface + prefetch follows from
/// this one enum, unchanged.
enum LiveChannelTileMetrics {
    static let width: CGFloat = 192
    static let height: CGFloat = 108
    static let logoWidth: CGFloat = 168
    static let logoHeight: CGFloat = 92
}

/// Build 95 (speed): the ONE logo-URL resolution for a live
/// channel — the exact call the tile renders with (build 94's
/// iptv-org matcher over the panel icon). Every prefetch call
/// site in this file resolves through here too: the prefetcher
/// warms Nuke requests keyed by URL + size, and the pre-build-95
/// sites warmed the RAW panel icon, so whenever the resolver
/// matched a library logo the warmed request was one the tile
/// never made — the prefetch was wasted work AND the rendered
/// logo still loaded cold.
private func liveLogoURL(for stream: DBLiveStream) -> URL? {
    ChannelLogoResolver.url(tvgId: stream.epgChannelId, name: stream.name, panelLogo: stream.streamIcon)
}

/// Build 96 (LT-1): the DISPLAY form of a provider channel name —
/// the treatment the raw catalog name never got. "Bein_Sport HD
/// 1_Back_1" reads "Bein Sport HD 1": the backup suffix is
/// stripped by `ChannelBackupClassifier.primaryName` (the same
/// pass that groups the variants for LT-2), underscores become
/// spaces and whitespace runs collapse. DISPLAY ONLY — search,
/// matching, grouping keys and every stored value keep the raw
/// name, and the letter case is the provider's own (no case
/// folding: acronyms like HD / 4K and non-Latin names must not
/// be mangled). A name that cleans to nothing falls back to the
/// raw name rather than rendering blank.
nonisolated enum ChannelDisplayName {
    static func string(for name: String) -> String {
        let base = ChannelBackupClassifier.primaryName(forName: name)
        let spaced = base.replacingOccurrences(of: "_", with: " ")
        let collapsed = spaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return collapsed.isEmpty ? name : collapsed
    }
}

/// Build 88: the approved mockup's press treatment for the wide
/// channel tile — the card lifts (scale), an accent border lights
/// around the tile, and a soft accent glow with an expanding ring
/// reads as the ripple. The border/ring overlays are anchored to
/// the tile's exact size at the label's top, so the name under the
/// tile stays outside the lit frame. Transform and opacity only,
/// routed through `Motion.animate`, so Reduce Motion / motion-off
/// still the whole state change.
private struct LiveTileButtonStyle: ButtonStyle {
    // Fix round 1 (build 88): the configuration type is spelled
    // out — this file imports GRDB, whose own top-level
    // `Configuration` type shadows the style's in the bare name,
    // which broke the conformance (and made `configuration.label`
    // resolve to GRDB's String label).
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                    .stroke(AppTheme.accent, lineWidth: 1.6)
                    .frame(width: LiveChannelTileMetrics.width, height: LiveChannelTileMetrics.height)
                    .opacity(configuration.isPressed ? 1 : 0)
            }
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                    .stroke(AppTheme.accent.opacity(0.45), lineWidth: 1)
                    .frame(width: LiveChannelTileMetrics.width, height: LiveChannelTileMetrics.height)
                    .scaleEffect(configuration.isPressed ? 1.045 : 1.0)
                    .opacity(configuration.isPressed ? 1 : 0)
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .shadow(
                color: AppTheme.accent.opacity(configuration.isPressed ? 0.40 : 0),
                radius: configuration.isPressed ? 16 : 0,
                y: 6
            )
            .animation(Motion.animate(Motion.pressSpring), value: configuration.isPressed)
    }
}

/// Build 88 (Part 2-A — the owner's Playra pick, built exactly
/// from the approved livetv-max mockup): the wide glass channel
/// tile. The channel logo sits LARGE and centered on the shared
/// card gradient, aspect-fit — never stretched, never cropped —
/// and the FULL channel name stands under the tile. One tile
/// system for the Live TV category shelves and the grouped "All"
/// browse — and, since build 89, the flat grids and the
/// trending strip too. Build 90 (F9): the small square
/// `LiveStreamCard` is DELETED together with its only caller
/// (the unreferenced `RecentChannelsRow`); this tile is the
/// one channel card on every Live TV surface.
struct LiveChannelTile: View {
    let playlistId: UUID
    let stream: DBLiveStream
    var imageLoadProfile: ImageLoadProfile = .shelf
    /// Build 89 (item 4): the grid form of the same tile — the
    /// card fills its grid cell's width at the family's 16:9
    /// ratio instead of the fixed shelf size, so every channel
    /// surface (shelves, grouped browse, flat grids) renders ONE
    /// tile system at any screen width. The logo request size is
    /// the shared metrics size in both forms, so a channel's logo
    /// is decoded once and reused across surfaces.
    var flexibleWidth: Bool = false
    /// Build 98 (A4): favourite state arrives as a VALUE from the
    /// section-level data (the parent's FavoriteLiveRequest set),
    /// replacing the build-96 per-tile GRDB read (see below).
    var isFavorite: Bool = false
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil

    // The same badge stores the square card reads (NEW / pin /
    // audio-only) — one badge system for every channel tile.
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @ObservedObject private var audioOnlyStore = AudioOnlyStore.shared
    // Build 93 (E1, C1#4): the device-learned health store —
    // a channel marked DEAD (3+ consecutive playback failures
    // on this device) finally LOOKS dead on the tile instead of
    // sitting pixel-identical to a healthy one.
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    // Build 96 (LT-3): the recording service — a channel being
    // recorded finally shows that state on its own tile instead
    // of only inside the Downloads list.
    @ObservedObject private var recorder = LiveRecordingService.shared
    private var isDead: Bool {
        channelHealth.isDead(ImportedSubtitleStore.contentKey(
            playlistId: playlistId, type: "live", streamId: String(stream.streamId)
        ))
    }

    private var isRecording: Bool {
        recorder.activeRecordingId(playlistId: playlistId, streamId: stream.streamId) != nil
    }

    var body: some View {
        // Build 98 (A4): no per-tile work on appear. Build 96
        // (LT-6) resolved the favourite badge with one GRDB read
        // PER TILE on every appearance (+ a .task re-read) — on
        // the grouped grid that is one DB round-trip per visible
        // tile per scroll pass, republication churn the build-97
        // recordings show as tile flicker. The badge now reads
        // the `isFavorite` value the section's FavoriteLiveRequest
        // set supplies; a toggle republishes that query and the
        // badge follows, with zero per-tile I/O.
        tileButton
    }

    @ViewBuilder
    private var tileButton: some View {
        if flexibleWidth {
            Button {
                onStreamSelected?(stream, nil)
            } label: {
                tileLabel
            }
            .buttonStyle(PressScaleButtonStyle())
        } else {
            Button {
                onStreamSelected?(stream, nil)
            } label: {
                tileLabel
            }
            .buttonStyle(LiveTileButtonStyle())
        }
    }

    private var tileLabel: some View {
            VStack(alignment: .center, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                        .fill(AppTheme.cardGradient)
                    RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                        .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                    // Build 95 (beauty): the logo stage — a flat,
                    // scheme-paired inset tint with its own hairline
                    // so every channel logo, transparent or not,
                    // sits on the SAME quiet, elegant surface instead
                    // of floating on the card gradient. Two flat
                    // shapes, no blur/shadow — scroll cost unchanged.
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .fill(AppTheme.overlayFill(0.04))
                        .padding(10)
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .strokeBorder(AppTheme.overlayFill(0.05), lineWidth: 1)
                        .padding(10)
                    CachedImage(
                        // Build 94 (B6): logo resolution routes
                        // through the iptv-org library matcher —
                        // a matched high-res logo wins over the
                        // panel's small stream_icon; panel logo is
                        // the fallback on any miss. Build 95: the
                        // call lives in `liveLogoURL(for:)` so the
                        // prefetch sites resolve identically.
                        url: liveLogoURL(for: stream),
                        width: LiveChannelTileMetrics.logoWidth,
                        height: LiveChannelTileMetrics.logoHeight,
                        cornerRadius: AppTheme.smallCornerRadius,
                        iconName: "tv",
                        loadProfile: imageLoadProfile
                    )
                }
                .frame(width: flexibleWidth ? nil : LiveChannelTileMetrics.width,
                       height: flexibleWidth ? nil : LiveChannelTileMetrics.height)
                .frame(maxWidth: flexibleWidth ? .infinity : nil)
                .aspectRatio(flexibleWidth ? 16.0 / 9.0 : nil, contentMode: .fit)
                // Build 95 (beauty): a 1 pt top-light hairline —
                // the card's top edge catches a faint light so the
                // tile reads as a finished glass surface, not a
                // flat fill. It sits BELOW the dead-state opacity
                // below, so a dead tile subdues it with the rest
                // of the card; the badges chained after stay crisp.
                // One static gradient capsule per tile, no shadow.
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [.clear, Color.white.opacity(0.16), .clear],
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .frame(height: 1)
                        .padding(.horizontal, 26)
                        .padding(.top, 1)
                }
                // Build 93 (E1, C1#4): a dead channel's card is
                // visibly subdued — the overlays chained below
                // (badges) render above this and stay crisp.
                .opacity(isDead ? 0.45 : 1)
                .saturation(isDead ? 0.3 : 1)
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 6) {
                        if firstSeenStore.isNewLive(playlistId: playlistId, streamId: stream.streamId) {
                            NewContentBadge()
                        }
                        // Build 96 (LT-3): an ACTIVE recording of
                        // this channel — the universal red-dot
                        // mark, named for VoiceOver with the
                        // service's own status string.
                        if isRecording {
                            Circle()
                                .fill(AppTheme.statusError)
                                .frame(width: 9, height: 9)
                                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                                .accessibilityLabel(L("record.recording"))
                        }
                    }
                    .padding(8)
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 6) {
                        // Build 96 (LT-6): favourite state joins
                        // the badge set — a favourited channel no
                        // longer looks identical to every other
                        // tile in the grid.
                        if isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AppTheme.accent)
                                .accessibilityLabel(L("favorites.title"))
                        }
                        if pinnedStore.isPinned(playlistId: playlistId, streamId: stream.streamId) {
                            Image(systemName: "pin.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    .padding(8)
                }
                .overlay(alignment: .bottomTrailing) {
                    if audioOnlyStore.isEnabled(playlistId: playlistId, streamId: stream.streamId) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(AppTheme.accent, in: Circle())
                            .padding(8)
                            .accessibilityLabel(L("audioonly.badge"))
                    }
                }
                // Build 93 (E1, C1#4): the dead-channel badge —
                // bottom-leading, clear of the pin (top-trailing),
                // NEW (top-leading) and audio-only (bottom-
                // trailing) marks.
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 6) {
                        if isDead {
                            Text(L("channels.unavailable"))
                                .font(AppTheme.fontBadge)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(AppTheme.statusError, in: Capsule())
                                .accessibilityLabel(L("channels.unavailable"))
                        }
                        // Build 96 (LT-3): catch-up availability
                        // joins the badge set — the provider's own
                        // archive flag (`CatchUpSupport`, fail-
                        // closed), in the audio-only badge's
                        // treatment so the corner reads as one
                        // system.
                        if CatchUpSupport.isAvailable(for: stream) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(AppTheme.accent, in: Circle())
                                .accessibilityLabel(L("filter.catchup"))
                        }
                    }
                    .padding(8)
                }

                Text(ChannelDisplayName.string(for: stream.name))
                    .font(AppTheme.fontCardTitle)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
                    .frame(width: flexibleWidth ? nil : LiveChannelTileMetrics.width)
                    .frame(maxWidth: flexibleWidth ? .infinity : nil)
                    .foregroundStyle(isDead ? .secondary : .primary)

                // The provider's own channel number, only when the
                // provider supplied one (same rule as the square
                // card — nothing is faked).
                if let number = stream.channelNumber {
                    Text(L("channels.number_format", String(number)))
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
    }
}

// MARK: - Trending Channels shelf (home header)

/// "Trending Channels" row on the Live home header. There is no popularity
/// signal in the catalog, so the row is deterministic: the FIRST channel of
/// each visible category, in category order (round 3 — one per category
/// keeps the tiles diverse instead of repeating one category's logos).
/// Tiles are the shared wide `LiveChannelTile` (real logo, name) — the
/// same tile every other Live TV shelf uses (build 89 unification; this
/// shelf previously rendered the small square `LiveStreamCard`). "See
/// all" opens the existing All Channels grid — the tab's ONE all-grid
/// entry (round 8 dedupe removed the toolbar grid button that
/// duplicated it).
struct TrendingChannelsShelf: View {
    let playlist: Playlist
    let items: [DBLiveStream]
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil
    /// Build 98 (A4): favourite-id set for the tiles' badges.
    var favoriteIds: Set<Int> = []

    var body: some View {
        // Build 95 (beauty): spacing 10 → 12, matching the
        // category shelves' header-to-tiles air.
        VStack(alignment: .leading, spacing: 12) {
            // B1 (Round 14): renamed — the row is the first channel
            // of each category, i.e. a categories browse, not trending.
            CinematicSectionHeader(title: L("home.browse_categories")) {
                AllLiveView(playlist: playlist)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items.indices, id: \.self) { index in
                        // Build 89 (item 4 unification): the wide
                        // glass logo tile replaces the small square
                        // card here too — same tile as the category
                        // shelves (see LiveCategoryShelfRow).
                        LiveChannelTile(
                            playlistId: playlist.id,
                            stream: items[index],
                            imageLoadProfile: .shelf,
                            isFavorite: favoriteIds.contains(items[index].streamId)
                        ) { stream, history in
                            onStreamSelected?(stream, history)
                        }
                        .liveCardContextMenu(
                            playlist: playlist,
                            stream: items[index],
                            categoryId: items[index].categoryId,
                            categoryName: PlaylistContentStore.shared.liveCategories
                                .first(where: { $0.id == items[index].categoryId })?.name
                        )
                        .shelfCardAppear(index: index)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .onAppear {
                prefetchIcons(from: items)
            }
            .onDisappear {
                // Build 90 (F5a): the same head-batch retraction
                // the category rows run — this shelf never had
                // one, so its batch stayed queued after the home
                // header scrolled away.
                stopPrefetchIcons(from: items)
            }
        }
        .padding(.bottom, 8)
    }

    /// Round 9 (owner recording, build 45): the trending tiles and the
    /// category-shelf tiles are the SAME tile with the same
    /// URL field (`streamIcon`), size and profile — but the category
    /// shelves prefetch their head icons with the exact render request
    /// (see `LiveCategoryShelfRow.prefetchIcons`) while this shelf never
    /// did. Its 15 tiles therefore fired cold in the open-time request
    /// storm (hero logo + live preview + EPG over 4 connections/host),
    /// and a first attempt that timed out left the placeholder up for
    /// the whole session while the same channel's prefetched logo
    /// rendered fine in its category row. Same fix as the rows: warm
    /// the identical requests on appear.
    private func prefetchIcons(from list: [DBLiveStream]) {
        // Build 95 (IMG-logos): resolved library-first URL, as
        // in the category rows above.
        let urls = list.prefix(CategoryShelf.prefetchHeadCount)
            .compactMap { liveLogoURL(for: $0) }
        ListImagePrefetch.start(
            urls: urls,
            width: LiveChannelTileMetrics.logoWidth,
            height: LiveChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }

    /// Build 90 (F5a): the head batch's retraction counterpart
    /// (same slice, same request parameters as `prefetchIcons`).
    private func stopPrefetchIcons(from list: [DBLiveStream]) {
        let urls = list.prefix(CategoryShelf.prefetchHeadCount)
            .compactMap { liveLogoURL(for: $0) }
        ListImagePrefetch.stop(
            urls: urls,
            width: LiveChannelTileMetrics.logoWidth,
            height: LiveChannelTileMetrics.logoHeight,
            loadProfile: .shelf
        )
    }
}

// MARK: - Category Detail View

/// Build 88 (Part 2-A — the owner's Playra pick): the group page
/// was a SEQUENTIAL LIST — logo thumb, FULL channel name, favorite
/// star — with a search field scoped to THIS group and an
/// "N of N" count header.
/// Build 92 (a02 F1): the page renders on the SAME big-tile system
/// as every other Live surface (the M3U group page's grid and the
/// "All" browse) — the legacy rows are gone. The page keeps its
/// own in-group search field + count header and hands the
/// narrowed list to `LiveCategoryContent` in flat form; the tile
/// carries the channel number under the name and the favorite
/// toggle lives in the tile's context menu (the same menu every
/// other tile surface uses). The page's own processing (saved
/// order, hides, dead filter, in-group search) stays the items
/// input; the content view applies the shared sort/filter on top,
/// exactly as the "All" browse does.
struct LiveCategoryDetailView: View {
    let playlist: Playlist
    let category: DBCategory

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    /// The group's full display list: the saved per-category
    /// channel order, per-channel hides and dead-channel hiding
    /// applied — the same processing the tab's shelves publish, so
    /// this page matches the shelf it was opened from.
    @State private var groupItems: [LiveStreamWithCategory] = []
    /// `groupItems` narrowed by the in-group search.
    @State private var displayItems: [LiveStreamWithCategory] = []
    /// Build 99 (speed): the single recompute token (see
    /// LiveDetailRecomputeToken at the top of this file).
    private var detailRecomputeToken: LiveDetailRecomputeToken {
        LiveDetailRecomputeToken(
            query: debouncedQuery,
            loaded: contentStore.streamsLoaded,
            hiddenChannelsVersion: hiddenChannelStore.version,
            channelOrderVersion: channelOrderStore.version,
            healthRevision: channelHealth.revision
        )
    }
    /// Build 92: the content view's own sort/filter binding (the
    /// page previously had no filter state of its own — the rows
    /// predated the shared sheet).
    @State private var filter: LiveStreamFilter = []

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var channelOrderStore = ChannelOrderStore.shared
    @ObservedObject private var hiddenChannelStore = HiddenChannelStore.shared
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    var body: some View {
        VStack(spacing: 0) {
            CatalogSearchField(text: $searchText, placeholder: L("live.search_placeholder"))
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.top, 8)
                .padding(.bottom, 4)

            // The "N of N" header: visible rows over the group's
            // full count (identical while no search is active).
            HStack {
                Spacer()
                Text(L("live.group.count_format", CatalogCountFormatter.string(displayItems.count), CatalogCountFormatter.string(groupItems.count)))
                    .font(AppTheme.fontMetadata)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.vertical, 8)

            if groupItems.isEmpty {
                // Build 95 (W3): shared designed empty state.
                EmptyStateView(iconName: "tv.slash", message: L("live.empty.no_channel_in_category"))
            } else {
                // Build 92 (a02 F1): the shared tile grid. When the
                // in-group search narrows to zero, the content view
                // renders its own no-results state (the page's old
                // separate branch is superseded).
                LiveCategoryContent(
                    playlist: playlist,
                    items: displayItems,
                    filter: $filter,
                    onStreamSelected: { stream, _ in
                        play(stream)
                    }
                )
                .equatable()
            }
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
        .onChange(of: searchText) { _, new in
            debounceTask?.cancel()
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 280_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = new }
            }
        }
        .onDisappear { debounceTask?.cancel(); debounceTask = nil }
        // Build 99 (speed): one token task (see
        // LiveDetailRecomputeToken) instead of five triggers.
        .task(id: detailRecomputeToken) { await recomputeItems() }
    }

    // Build 92 (a02 F1): the legacy channelRow (76×46 thumb +
    // favorite star + hairlines) and its toggleFavorite write are
    // deleted — the tile grid above replaces them; the favorite
    // toggle lives in the tile's context menu, the same write the
    // menu performs everywhere else.

    /// Playback keeps the pre-build-88 semantics: the shell's
    /// queue is the whole group in display order, opened at the
    /// tapped channel.
    /// Build 95 (ERRORS): the queue is built from `displayItems`
    /// — the list the user actually tapped in — not `groupItems`.
    /// With an in-group search active the old queue silently
    /// contained every unfiltered channel of the group, so
    /// prev/next zapped to channels that were not in the results
    /// the user was looking at.
    private func play(_ stream: DBLiveStream) {
        let queue = displayItems.map(\.stream)
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: queue,
                sections: [LiveChannelCategorySection(id: category.id, title: category.name, streams: queue)],
                initialStream: stream,
                initialHistory: nil,
                subtitle: category.name
            )
        }
    }

    private func recomputeItems() async {
        guard playlist.id == contentStore.activePlaylistId else {
            groupItems = []; displayItems = []; return
        }
        let pid = playlist.id
        let rawBase = contentStore.liveStreamsByCategoryId[category.id] ?? []
        let savedOrder = channelOrderStore.orderedIds(playlistId: pid, categoryId: category.id)
        let hiddenChannels = hiddenChannelStore.hiddenIds(playlistId: pid)
        let deadKeys: Set<String> = ChannelHealthStore.hideDeadEnabled
            ? channelHealth.deadKeys() : []
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        let result = await Task.detached(priority: .userInitiated) { () -> (
            group: [LiveStreamWithCategory],
            display: [LiveStreamWithCategory]
        ) in
            var base = rawBase
            if !savedOrder.isEmpty {
                base = ChannelOrderStore.applySavedOrder(base, saved: savedOrder) {
                    String($0.stream.streamId)
                }
            }
            if !hiddenChannels.isEmpty {
                base = base.filter { !hiddenChannels.contains($0.stream.streamId) }
            }
            if !deadKeys.isEmpty {
                base = base.filter {
                    !deadKeys.contains(ImportedSubtitleStore.contentKey(
                        playlistId: pid, type: "live", streamId: String($0.stream.streamId)
                    ))
                }
            }
            if q.isEmpty { return (base, base) }
            // In-group search (build 88 plan): name OR the
            // provider channel number (C11/H5), relevance-sorted.
            let filtered = base.filter {
                CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0.stream.name)
                    || ($0.stream.channelNumber.map { String($0) == q } ?? false)
            }
            return (base, CatalogTextSearch.sortLiveByRelevance(filtered, search: q))
        }.value
        guard !Task.isCancelled else { return }
        groupItems = result.group
        displayItems = result.display
    }
}

/// Build 89 (item 5): ONE recompute trigger for `LiveCategoryContent`
/// — the same build-75 pattern the tab root uses. The grid used to
/// carry six separate `.task(id:)` modifiers (items signature, sort,
/// health revision, filter, pinned version, hidden version), so one
/// appearance or one store bump could queue several full-catalog
/// passes, each republishing the display model and resetting the
/// pagination budget — a core part of why the "All" browse staggered
/// in shelf by shelf. Every input rides in this token; the pass runs
/// once per actual change set.
private struct LiveGridRecomputeToken: Equatable {
    let items: Int
    let sort: String
    let filterRaw: Int
    let healthRevision: Int
    let pinnedVersion: Int
    let hiddenVersion: Int
}

struct LiveCategoryContent: View, Equatable {
    let playlist: Playlist
    let items: [LiveStreamWithCategory]
    /// Build 80: optional category groups for the "All" browse.
    /// When non-nil (and no sort/filter is active — see
    /// `recompute()`), the grid renders one headed section per
    /// group instead of one flat grid. Callers that pass nil (the
    /// category detail screen, a chip-filtered or searched grid)
    /// keep the flat presentation unchanged.
    let groupedSections: [LiveChannelGridSection]?
    /// Build 89 (item 3): the toggle filters are owned by the
    /// caller now — the tab's sort/filter entry lives in its
    /// in-scroll header pill, which writes the same binding this
    /// view's processing reads. All Channels passes its own
    /// state binding; the processing itself is unchanged.
    @Binding var filter: LiveStreamFilter
    /// Build 89 (item 3): an optional header rendered as the
    /// FIRST element of this view's scroll flow (the tab passes
    /// its title row + search field + category chips; pushed
    /// surfaces like All Channels pass nil and keep their
    /// navigation-bar chrome). Ignored by the `==` signature,
    /// like the selection closure.
    let scrollHeader: AnyView?
    var onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil

    /// Cheap signature compare (ignores the selection closure) so a parent @Published
    /// re-render doesn't force SwiftUI to re-process a huge channel list. Internal
    /// @State updates still invalidate normally.
    static func == (lhs: LiveCategoryContent, rhs: LiveCategoryContent) -> Bool {
        lhs.playlist.id == rhs.playlist.id
            // Build 89 (item 3): the filter binding is compared by
            // value — the view's output depends on it, and the tab
            // wraps this view in `.equatable()`, so a filter change
            // must read as a change here (its own recompute token
            // carries it too; this is the guaranteed parent path).
            && lhs.filter.rawValue == rhs.filter.rawValue
            && lhs.items.count == rhs.items.count
            && lhs.items.first?.stream.streamId == rhs.items.first?.stream.streamId
            && lhs.items.last?.stream.streamId == rhs.items.last?.stream.streamId
            && lhs.groupedSections?.count == rhs.groupedSections?.count
            && lhs.groupedSections?.first?.id == rhs.groupedSections?.first?.id
            && lhs.groupedSections?.last?.id == rhs.groupedSections?.last?.id
    }

    @AppStorage(LiveSortOption.storageKey) private var sortOption: LiveSortOption = .defaultOrder
    // Build 61 (B9, Q10): dead-channel markings (hide-dead filter).
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    /// Sort/filter output, recomputed off the main thread on input changes.
    @State private var displayItems: [LiveStreamWithCategory] = []
    /// Build 80: grouped render output — the per-category sections
    /// after this view's own processing, plus the flag that the
    /// grouped presentation is in force for the current inputs.
    @State private var displaySections: [LiveChannelGridSection] = []
    @State private var displayGrouped = false
    // Build 92 (a02 F3): the flat grid renders its FULL result set —
    // the ×90 pagination budget is gone (see flatCells below).
    // Build 61 (B8): C10 pins / H2 hidden channels / O7 favorite tier.
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @ObservedObject private var hiddenChannelStore = HiddenChannelStore.shared
    @Query<FavoriteLiveRequest> private var favoriteLiveChannels: [LiveStreamWithCategory]

    init(playlist: Playlist, items: [LiveStreamWithCategory], groupedSections: [LiveChannelGridSection]? = nil, filter: Binding<LiveStreamFilter>, scrollHeader: AnyView? = nil, onStreamSelected: ((DBLiveStream, DBWatchHistory?) -> Void)? = nil) {
        self.playlist = playlist
        self.items = items
        self.groupedSections = groupedSections
        self._filter = filter
        self.scrollHeader = scrollHeader
        self.onStreamSelected = onStreamSelected
        _favoriteLiveChannels = Query(FavoriteLiveRequest(playlistId: playlist.id), in: \.appDatabase)
    }

    /// Build 98 (A4): the favourite-id set for the grid tiles'
    /// badges (see LiveChannelTile).
    private var favoriteLiveIds: Set<Int> {
        Set(favoriteLiveChannels.map(\.stream.streamId))
    }

    /// Cheap O(1) change signal for `items`; avoids O(n) array equality in `.task(id:)`
    /// on every update pass, which froze navigation on huge lists ("All Channels").
    private var itemsToken: Int {
        var hasher = Hasher()
        hasher.combine(items.count)
        hasher.combine(items.first?.stream.streamId)
        hasher.combine(items.last?.stream.streamId)
        // Build 80: the grouping signature rides along so a
        // sections change re-runs the same recompute.
        hasher.combine(groupedSections?.count ?? -1)
        hasher.combine(groupedSections?.first?.id)
        hasher.combine(groupedSections?.last?.id)
        return hasher.finalize()
    }

    /// Build 89 (item 5): the single recompute trigger (see
    /// `LiveGridRecomputeToken`).
    private var gridRecomputeToken: LiveGridRecomputeToken {
        LiveGridRecomputeToken(
            items: itemsToken,
            sort: sortOption.rawValue,
            filterRaw: filter.rawValue,
            healthRevision: channelHealth.revision,
            pinnedVersion: pinnedStore.version,
            hiddenVersion: hiddenChannelStore.version
        )
    }

    private func recompute() async {
        let source = items
        let sort = sortOption
        let activeFilter = filter
        // Build 80: grouping is the DEFAULT presentation of the
        // "All" browse. An explicit sort or toggle filter is a
        // global re-ordering/filtering of the whole catalog, so
        // while one is active the grid falls back to the flat
        // presentation (the pre-build-80 behavior); clearing back
        // to the default order with no filters restores grouping.
        let sectionsInput = groupedSections
        let grouping = sectionsInput != nil && sort == .defaultOrder && activeFilter.isEmpty
        // Build 61 (B9, Q10): the dead set is computed once here
        // (not per row) and applied inside the same detached pass.
        let dead: Set<String> = ChannelHealthStore.hideDeadEnabled
            ? ChannelHealthStore.shared.deadKeys() : []
        let playlistId = playlist.id
        // Build 61 (B8): hidden channels drop out; O7 tiers
        // (pinned → favorites) hold in front of the chosen sort,
        // which supplies tier 3 (custom order / alphabetical).
        let hidden = hiddenChannelStore.hiddenIds(playlistId: playlist.id)
        let pinned = pinnedStore.pinnedIds(playlistId: playlist.id)
        let favorites = Set(favoriteLiveChannels.map(\.stream.streamId))
        // Build 89 (item 5): the common case — default order, no
        // toggle filter, nothing hidden/dead/pinned and no
        // favorites — makes every processing step the identity
        // (the filter and the default sort return their input;
        // the tier sort with two empty sets preserves order), so
        // the pass can return each list untouched instead of
        // running five filter/sort/partition walks per section
        // over the whole catalog.
        let isIdentity = sort == .defaultOrder && activeFilter.isEmpty
            && hidden.isEmpty && dead.isEmpty && pinned.isEmpty && favorites.isEmpty
        let result = await Task.detached(priority: .userInitiated) { () -> (
            flat: [LiveStreamWithCategory],
            sections: [LiveChannelGridSection]
        ) in
            // The per-list processing, shared verbatim by both
            // presentations: toggle filter → hidden channels →
            // dead channels → sort → pinned/favorites tier.
            func process(_ list: [LiveStreamWithCategory]) -> [LiveStreamWithCategory] {
                if isIdentity { return list }
                var base = LiveStreamFilter.apply(list, activeFilter)
                base = base.filter { !hidden.contains($0.stream.streamId) }
                if !dead.isEmpty {
                    base = base.filter {
                        !dead.contains(ImportedSubtitleStore.contentKey(
                            playlistId: playlistId, type: "live", streamId: String($0.stream.streamId)
                        ))
                    }
                }
                let sorted = sort.apply(to: base)
                return ChannelOrdering.pinnedFavoritesFirst(sorted, pinned: pinned, favorites: favorites) { $0.stream.streamId }
            }
            if grouping, let sectionsInput {
                // Grouped: the same processing per section (the
                // pinned/favorites tier then holds at the front of
                // the channel's OWN category instead of jumping
                // across categories); sections that process to
                // empty drop out. The flat publish value is the
                // groups flattened in order — identical membership
                // and order to the sections.
                var sections: [LiveChannelGridSection] = []
                sections.reserveCapacity(sectionsInput.count)
                for section in sectionsInput {
                    let processed = process(section.items)
                    if !processed.isEmpty {
                        sections.append(LiveChannelGridSection(id: section.id, title: section.title, items: processed))
                    }
                }
                return (sections.flatMap(\.items), sections)
            }
            return (process(source), [])
        }.value
        guard !Task.isCancelled else { return }
        let newGrouped = grouping && !result.sections.isEmpty
        // Build 89 (item 5): publish only on a real change. The
        // parent republishes the grid model on catalog events
        // whose signature is unchanged for this surface (same
        // counts, same first/last channels, same sections) —
        // reassigning the @State values anyway invalidated the
        // body and re-diffed the whole shelf stack for nothing.
        // The signature follows this file's existing cheap
        // compare convention (counts + boundary ids).
        // Build 89 fix round 1: the signature staged into separate
        // statements — the single chained expression timed out the
        // Swift type-checker on Codemagic #86 (LiveStreamsView.swift
        // "unable to type-check this expression in reasonable time").
        // Same comparisons, same result.
        let sameMode = displayGrouped == newGrouped
        let sameCount = displayItems.count == result.flat.count
        let sameFirst = displayItems.first?.stream.streamId == result.flat.first?.stream.streamId
        let sameLast = displayItems.last?.stream.streamId == result.flat.last?.stream.streamId
        let sameSectionCount = displaySections.count == result.sections.count
        let sameSectionEdges = displaySections.first?.id == result.sections.first?.id
            && displaySections.last?.id == result.sections.last?.id
        let oldSectionTotal = displaySections.reduce(0) { $0 + $1.items.count }
        let newSectionTotal = result.sections.reduce(0) { $0 + $1.items.count }
        let unchanged = sameMode && sameCount && sameFirst && sameLast
            && sameSectionCount && sameSectionEdges && oldSectionTotal == newSectionTotal
        if unchanged { return }
        displayItems = result.flat
        displaySections = result.sections
        displayGrouped = newGrouped
        prefetch(result.flat)
    }

    /// The flat grid's channel cell. Build 89 (item 4): the
    /// wide-tile system now covers the flat browse too — the
    /// old small square `LiveStreamCard` grid is gone from every
    /// Live TV surface. The tile renders in its flexible-width
    /// form (the card follows the grid cell at 16:9); the
    /// context menu is the same one the shelves use.
    @ViewBuilder
    private func channelCell(_ item: LiveStreamWithCategory, favoriteIds: Set<Int>) -> some View {
        LiveChannelTile(
            playlistId: playlist.id,
            stream: item.stream,
            imageLoadProfile: .grid,
            flexibleWidth: true,
            isFavorite: favoriteIds.contains(item.stream.streamId),
            onStreamSelected: onStreamSelected
        )
        .liveCardContextMenu(
            playlist: playlist,
            stream: item.stream,
            categoryId: item.stream.categoryId,
            categoryName: item.categoryName
        )
    }

    /// The flat grid's cells. Build 92 (a02 F3): the FULL result
    /// set renders at once on the chip / search / sort paths too —
    /// the ×90 pagination budget that build 89 removed from the
    /// grouped "All" browse is gone here as well. Laziness is
    /// structural (the LazyVGrid builds only near-viewport cells),
    /// so nothing cascades; cells appearing on scroll warm the
    /// window ahead of them instead (the old load-more's
    /// page-ahead prefetch, kept).
    @ViewBuilder
    private var flatCells: some View {
        // Build 99 (speed): the favourite-id set is built ONCE
        // per evaluation and passed into the cells — as the
        // computed property it rebuilt from the @Query results
        // on every single cell's access.
        let favoriteIds = favoriteLiveIds
        ForEach(Array(displayItems.enumerated()), id: \.element.stream.streamId) { index, item in
            channelCell(item, favoriteIds: favoriteIds)
                // Build 98 (A1): the flat grid's card entrance
                // is REMOVED — in a scrolling grid every recycled
                // cell is a new view instance, so the "one-shot"
                // entrance re-fired on every fast scroll (the
                // build-97 recordings' placeholder/entrance
                // flood). Grid cells render already-shown;
                // entrances live on first-load shelves only.
                .onAppear {
                    if index % ListImagePrefetch.scrollWindow == 0 {
                        prefetch(displayItems, startingAt: index + 1)
                    }
                }
        }
    }

    /// Warm a grouped section's head logos as the section
    /// materializes — the same head-prefetch the category shelf
    /// rows run (bounded, exact tile request, so the logos are
    /// decoded before the shelf's tiles ask for them).
    private func prefetchSectionHead(_ items: [LiveStreamWithCategory]) {
        let urls = items.prefix(CategoryShelf.prefetchHeadCount)
            .compactMap { liveLogoURL(for: $0.stream) }
        ListImagePrefetch.start(
            urls: urls,
            width: LiveChannelTileMetrics.logoWidth,
            height: LiveChannelTileMetrics.logoHeight,
            loadProfile: .grid
        )
    }

    /// Build 95 (FX-APP W4): the display-swap signature the
    /// content fade keys on — the published presentation mode
    /// plus the flat model's cheap boundary signature (the
    /// same count + first/last convention as the recompute's
    /// publish gate). A category-chip, search or sort/filter
    /// change republishes a different signature; a no-change
    /// recompute keeps it, so the fade fires exactly on real
    /// content swaps and never on background refreshes.
    private var displaySwapToken: Int {
        var hasher = Hasher()
        hasher.combine(displayGrouped)
        hasher.combine(displayItems.count)
        hasher.combine(displayItems.first?.stream.streamId)
        hasher.combine(displayItems.last?.stream.streamId)
        hasher.combine(displaySections.count)
        return hasher.finalize()
    }

    var body: some View {
        Group {
            if displayItems.isEmpty {
                // Build 89 (item 3): with a scroll header in play
                // (the tab), the header stays reachable above the
                // empty state — a search with no results must keep
                // its field so the user can edit or clear it.
                VStack(spacing: 0) {
                    if let scrollHeader {
                        scrollHeader
                    }
                    // Build 95 (W3): shared designed empty state.
                    EmptyStateView(iconName: "magnifyingglass", message: L("list.no_channel"))
                }
            } else {
                ScrollView {
                    if displayGrouped {
                        // Build 80: one headed section per category
                        // group, sections stacked lazily so off-screen
                        // groups are never built. Build 88 (Part
                        // 2-A): each group renders as a SHELF of the
                        // wide glass logo tiles (the approved
                        // livetv-max mockup).
                        // Build 89 (item 5): the grouped browse no
                        // longer paginates. The 90-item budget was
                        // the stagger: the LazyVStack materialized
                        // newly-budgeted sections, their tiles'
                        // onAppear fired the next load-more, and
                        // the cascade chained ~76 rounds for a
                        // ~6.8k catalog — shelves popping in one by
                        // one for ~16 s with the pagination spinner
                        // up throughout. Laziness here is already
                        // structural (the LazyVStack builds only
                        // near-viewport sections; each shelf's
                        // LazyHStack builds only near-viewport
                        // tiles), so ALL sections render at once,
                        // settled — the same instant-complete
                        // behaviour the single-category page has.
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if let scrollHeader {
                                scrollHeader
                            }
                            ForEach(displaySections) { section in
                                // Build 99 (speed): favourite set
                                // built once per section, not per
                                // tile (see flatCells).
                                let favoriteIds = favoriteLiveIds
                                VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
                                    LiveGridSectionHeader(playlist: playlist, section: section)
                                        .padding(.top, section.id == displaySections.first?.id ? 6 : 26)
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        LazyHStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                                            ForEach(Array(section.items.enumerated()), id: \.element.stream.streamId) { index, item in
                                                LiveChannelTile(
                                                    playlistId: playlist.id,
                                                    stream: item.stream,
                                                    imageLoadProfile: .grid,
                                                    isFavorite: favoriteIds.contains(item.stream.streamId)
                                                ) { stream, history in
                                                    onStreamSelected?(stream, history)
                                                }
                                                .liveCardContextMenu(
                                                    playlist: playlist,
                                                    stream: item.stream,
                                                    categoryId: item.stream.categoryId,
                                                    categoryName: item.categoryName
                                                )
                                                .shelfCardAppear(index: index)
                                            }
                                        }
                                        .padding(.horizontal, AppTheme.spacingScreenMargin)
                                    }
                                }
                                .onAppear { prefetchSectionHead(section.items) }
                            }
                        }
                        .padding(.bottom)
                    } else {
                        // Build 89 (item 4): the flat browse uses
                        // the same wide tile, in flexible-width
                        // form, on adaptive columns (two across on
                        // a phone, more on wider screens — the
                        // layout follows the width automatically).
                        LazyVGrid(columns: [
                            GridItem(.adaptive(minimum: 168), spacing: AppTheme.spacingCardGap)
                        ], spacing: 20) {
                            if let scrollHeader {
                                Section {
                                    flatCells
                                } header: {
                                    // The grid's horizontal
                                    // padding wraps the header
                                    // too — cancel it so the
                                    // header's rows (which carry
                                    // the standard 16 pt inset
                                    // themselves) align with the
                                    // tiles below.
                                    scrollHeader
                                        .padding(.horizontal, -16)
                                }
                            } else {
                                flatCells
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom)
                        .padding(.top, scrollHeader == nil ? 16 : 0)
                    }

                    // Build 92 (a02 F3): no pagination spinner —
                    // both presentations render their full model at
                    // once now.
                }
            }
        }
        // Build 95 (FX-APP W4): a category / search / sort-
        // filter swap crossfades quietly instead of hard-
        // cutting — the shared contentIn token through
        // Motion.animate (nil under Reduce Motion / motion-
        // off, so the swap stays instant there). Opacity
        // only; no slide is introduced anywhere.
        .animation(Motion.animate(Motion.contentIn), value: displaySwapToken)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                LiveSortFilterButton(filter: $filter)
            }
        }
        // Build 89 (item 5): ONE recompute task for the whole
        // input set (see `LiveGridRecomputeToken`) — replaces the
        // six per-input `.task(id:)` modifiers.
        .task(id: gridRecomputeToken) { await recompute() }
    }

    private func prefetch(_ list: [LiveStreamWithCategory], startingAt: Int = 0) {
        let urls = list.dropFirst(startingAt).prefix(ListImagePrefetch.maxBatch)
            .compactMap { liveLogoURL(for: $0.stream) }
        // Build 89 (item 4): the flat grid renders the wide tile
        // now — warm its exact logo request (metrics size, grid
        // profile), not the retired square card's.
        ListImagePrefetch.start(urls: urls, width: LiveChannelTileMetrics.logoWidth, height: LiveChannelTileMetrics.logoHeight, loadProfile: .grid)
    }
}

/// Build 89 (item 3): the Live grid's sort/filter entry — ONE
/// component carrying the button + its `SortFilterSheet` (round
/// 10: the styled bottom sheet that replaced the raw popover
/// menu — same options, same toggle/clear behavior). It is used
/// by the tab's in-scroll header pill (the navigation bar is
/// hidden there) and by All Channels' navigation toolbar alike;
/// both instances drive the same AppStorage sort key and the
/// caller's filter binding, so the two surfaces can never
/// disagree about the grid's state.
private struct LiveSortFilterButton: View {
    @AppStorage(LiveSortOption.storageKey) private var sortOption: LiveSortOption = .defaultOrder
    @Binding var filter: LiveStreamFilter
    @State private var showSortSheet = false

    private var isFilterActive: Bool {
        sortOption != .defaultOrder || !filter.isEmpty
    }

    var body: some View {
        Button {
            showSortSheet = true
        } label: {
            Image(systemName: isFilterActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.body.weight(.semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
        .accessibilityLabel(L("sort.title"))
        .sheet(isPresented: $showSortSheet) {
            SortFilterSheet(
                sortRows: LiveSortOption.allCases.map { option in
                    SortFilterSheet.Row(
                        id: option.rawValue,
                        title: L(option.titleKey),
                        systemImage: option.systemImage,
                        isSelected: sortOption == option
                    ) { sortOption = option }
                },
                filterTitle: L("filter.title"),
                filterRows: [
                    SortFilterSheet.Row(
                        id: "catchup",
                        title: L("filter.catchup"),
                        isSelected: filter.contains(.catchup)
                    ) { filter.formSymmetricDifference(.catchup) }
                    // Build 92 (a02 F2): the "Has EPG" filter row is
                    // gone with the whole EPG layer — never re-add it.
                ],
                // B1 (Round 14): Clear resets the FILTERS and the
                // SORT together — the old clear left a non-default
                // sort silently in force.
                onClearFilters: { filter = []; sortOption = .defaultOrder }
            )
            .presentationDragIndicator(.visible)
        }
    }
}

/// Build 80: the in-grid category header for the grouped "All"
/// browse. It reuses the app's ONE shelf-header treatment from
/// `CinematicSectionHeader` — the accent small-caps title and the
/// real-count accent badge. Build 88 (Part 2-A): the header now
/// also carries that component's "See all" link into the group's
/// sequential-list page, exactly as the category shelves do; when
/// the section's category cannot be resolved from the content
/// store (defensive — sections are built from those categories),
/// it falls back to the plain title + count treatment.
private struct LiveGridSectionHeader: View {
    let playlist: Playlist
    let section: LiveChannelGridSection

    var body: some View {
        if let category = PlaylistContentStore.shared.liveCategories.first(where: { $0.id == section.id }) {
            CinematicSectionHeader(title: section.title, count: section.items.count) {
                LiveCategoryDetailView(playlist: playlist, category: category)
            }
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text("• \(section.title.uppercased()) •")
                    .font(AppFont.font(.subheadline, weight: .bold))
                    .foregroundStyle(AppTheme.accent)
                    .lineLimit(1)
                Spacer()
                if section.items.count > 0 {
                    Text(CatalogCountFormatter.string(section.items.count))
                        .font(AppTheme.fontBadge)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(AppTheme.accent))
                }
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
        }
    }
}

// MARK: - All Live (flat, sortable/filterable browse)

/// Flat grid of every channel across categories. Reuses `LiveCategoryContent`, so
/// it inherits the sort menu and catch-up filter for free.
struct AllLiveView: View {
    let playlist: Playlist

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var hiddenStore = HiddenCategoryStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var displayItems: [LiveStreamWithCategory] = []
    /// Build 89 (item 3): this page's sort/filter toggle state,
    /// passed into `LiveCategoryContent` as a binding (the state
    /// used to live inside that view; its toolbar entry renders
    /// the shared `LiveSortFilterButton` against this binding).
    @State private var contentFilter: LiveStreamFilter = []
    /// Build 80: the browsed (unsearched) list grouped by
    /// category, built in this view's own detached recompute;
    /// empty while a search is active (search stays flat).
    @State private var allSections: [LiveChannelGridSection] = []

    private var currentStreams: [DBLiveStream] { displayItems.map(\.stream) }

    /// Build 99 (speed): the single recompute token (see
    /// AllLiveRecomputeToken at the top of this file).
    private var allLiveRecomputeToken: AllLiveRecomputeToken {
        AllLiveRecomputeToken(
            query: debouncedQuery,
            loaded: contentStore.streamsLoaded,
            hidden: hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
        )
    }

    var body: some View {
        LiveCategoryContent(
            playlist: playlist,
            items: displayItems,
            groupedSections: allSections.isEmpty ? nil : allSections,
            filter: $contentFilter,
            onStreamSelected: { stream, history in
                // Build 95 (ERRORS): the playback queue must honor
                // the same per-channel hides / dead-channel filter
                // the grid applies inside `LiveCategoryContent` —
                // `displayItems` here is this view's own recompute,
                // which never applied them, so prev/next could zap
                // onto a channel the user had hidden (or one marked
                // dead with "hide dead" on) even though it was
                // nowhere on screen.
                let hiddenChannels = HiddenChannelStore.shared.hiddenIds(playlistId: playlist.id)
                var all = currentStreams.filter { !hiddenChannels.contains($0.streamId) }
                if ChannelHealthStore.hideDeadEnabled {
                    let dead = ChannelHealthStore.shared.deadKeys()
                    if !dead.isEmpty {
                        all = all.filter {
                            !dead.contains(ImportedSubtitleStore.contentKey(
                                playlistId: playlist.id, type: "live", streamId: String($0.streamId)
                            ))
                        }
                    }
                }
                if all.isEmpty { all = [stream] }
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
        // Build 99 (speed): one token task (see
        // AllLiveRecomputeToken) instead of three triggers.
        .task(id: allLiveRecomputeToken) { await recompute() }
        .cinematicBackground()
    }

    private func recompute() async {
        guard playlist.id == contentStore.activePlaylistId else { displayItems = []; allSections = []; return }
        let hidden = hiddenStore.hiddenIds(playlistId: playlist.id, type: "live")
        let source = contentStore.liveStreams
        let categories = contentStore.liveCategories
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        // All work off the main thread; the catalog can be very large.
        let result = await Task.detached(priority: .userInitiated) { () -> (
            items: [LiveStreamWithCategory],
            sections: [LiveChannelGridSection]
        ) in
            let base = source.filter { !hidden.contains($0.stream.categoryId ?? "") }
            if q.isEmpty {
                // Build 80: group the browsed list by category in
                // catalog category order (bucket order inside a
                // group = the base order verbatim). Grouping is
                // only published when EVERY base item lands in a
                // group — a stream whose category is missing from
                // the category list keeps the flat presentation
                // rather than silently vanishing from the grid.
                let buckets = Dictionary(grouping: base) { $0.stream.categoryId ?? "" }
                var sections: [LiveChannelGridSection] = []
                for cat in categories where !hidden.contains(cat.id) {
                    let items = buckets[cat.id] ?? []
                    if !items.isEmpty {
                        sections.append(LiveChannelGridSection(id: cat.id, title: cat.name, items: items))
                    }
                }
                if sections.reduce(0, { $0 + $1.items.count }) != base.count {
                    sections = []
                }
                return (base, sections)
            }
            // Build 61 (B8, C11 + H5): name OR provider channel number.
            let filtered = base.filter {
                CatalogTextSearch.matchesSectionFuzzy(search: q, text: $0.stream.name)
                    || ($0.stream.channelNumber.map { String($0) == q } ?? false)
            }
            return (CatalogTextSearch.sortLiveByRelevance(filtered, search: q), [])
        }.value
        guard !Task.isCancelled else { return }
        displayItems = result.items
        allSections = result.sections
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
        // Build 95 (speed, player start): the panel sections are NOT
        // built here any more. This mapping walks EVERY channel of
        // EVERY category (a `String` conversion plus an
        // `ArtworkURL.url(from:)` parse per channel — tens of
        // thousands of items on a large playlist) and it used to run
        // synchronously in `init`, i.e. on the main thread between
        // the tap and the player's first body evaluation, delaying
        // the stream load by the whole mapping. The sections are
        // only consumed by the channel side panel, so they are now
        // built once, off the main thread, by `loadPanelSections()`
        // (the same pattern the M3U player shell uses) and published
        // into `@State` when ready — identical content, delivered
        // after playback has already started.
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

    /// Build 88 (Part 2-A): the current group for the in-player channel
    /// list — the section containing the playing channel, falling back
    /// to the playback queue when no section contains it.
    private var currentGroupChannels: [DBLiveStream] {
        if let section = sections.first(where: { section in
            section.streams.contains(where: { $0.streamId == session.stream.streamId })
        }) {
            return section.streams
        }
        return queue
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

    /// Build 95 (speed): populated asynchronously by
    /// `loadPanelSections()` — see the note in `init`.
    @State private var panelSections: [ChannelPanelSection] = []

    /// The one-time panel-section mapping, unchanged in content from
    /// the old synchronous `init` build: same sections, same order,
    /// same per-channel items.
    nonisolated private static func buildPanelSections(
        sections: [LiveChannelCategorySection]
    ) -> [ChannelPanelSection] {
        sections.map { section in
            ChannelPanelSection(
                id: section.id,
                title: section.title,
                items: section.streams.map { stream in
                    ChannelPanelItem(
                        id: String(stream.streamId),
                        name: stream.name,
                        iconURL: stream.streamIcon.flatMap { ArtworkURL.url(from: $0) }
                    )
                }
            )
        }
    }

    private func loadPanelSections() async {
        let source = sections
        let result = await Task.detached(priority: .userInitiated) {
            Self.buildPanelSections(sections: source)
        }.value
        guard !Task.isCancelled else { return }
        panelSections = result
    }

    var body: some View {
        if let url = session.url {
            ZStack(alignment: .bottom) {
                PlayerView(
                    url: url,
                    title: session.stream.name,
                    subtitle: liveSubtitle,
                    // Build 95 (IMG-logos): library-first logo
                    // for the player's identity art, same
                    // resolution as the tiles/panel.
                    artworkURL: ChannelLogoResolver.url(tvgId: session.stream.epgChannelId, name: session.stream.name, panelLogo: session.stream.streamIcon),
                    isLiveStream: true,
                    playlistId: playlist.id,
                    streamId: String(session.stream.streamId),
                    type: "live",
                    resumeTimeMs: session.resumeTimeMs,
                    // Build 61 (B10, G2): the playlist's custom
                    // User-Agent reaches the engine's existing
                    // load path through the shell.
                    userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                    // Build 61 (FA, F-2/G2): the playlist's custom
                    // headers reach playback alongside the UA.
                    customHeaders: playlist.customHeaders,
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

                if showChannelSidePanel, !currentGroupChannels.isEmpty {
                    // Build 88 (Part 2-A): the owner's Playra pick — the
                    // current group's channels as one sequential list
                    // under the video (positional numbers, up/down zap).
                    PlayerChannelList(
                        channels: currentGroupChannels,
                        currentChannelId: session.stream.streamId,
                        onSelect: { stream in switchTo(stream: stream, resumeTimeMs: nil) }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(1)
                }
            }
            .task(id: "\(playlist.id.uuidString)-\(session.stream.streamId)") {
                await refreshFavorite()
            }
            // Build 95 (speed): build the side-panel sections off the
            // main thread, once, without gating the stream load.
            .task {
                await loadPanelSections()
            }
            // Build 61 (B9, P1): warm the PREVIOUS + NEXT channel
            // connections on every zap (connection level only —
            // see PlaybackPrewarmService for the exact level and
            // its bounds).
            .task(id: session.stream.streamId) {
                let builder = PlaybackURLBuilder(playlist: playlist)
                PlaybackPrewarmService.shared.updateNeighbors(
                    previous: currentIndex.flatMap { $0 > 0 ? builder.liveURL(streamId: queue[$0 - 1].streamId) : nil },
                    next: currentIndex.flatMap { $0 < queue.count - 1 ? builder.liveURL(streamId: queue[$0 + 1].streamId) : nil }
                )
            }
            .onDisappear {
                PlaybackPrewarmService.shared.cancelNeighbors()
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
        Haptics.success()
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
