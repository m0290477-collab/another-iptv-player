import SwiftUI

/// M3U favorileri grid görünümü. `M3UFavoriteStore` üstünden reaktif günceller.
///
/// To avoid scanning the full list per body in catalogs of 310K+ channels, the favorite and
/// search results are kept in @State and recomputed with `.task(id:)` (debounced).
struct M3UFavoritesView: View {
    let playlist: Playlist

    @ObservedObject private var store = M3UContentStore.shared
    @ObservedObject private var favorites = M3UFavoriteStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var favoriteChannels: [DBM3UChannel] = []
    @State private var filtered: [DBM3UChannel] = []
    /// Build 96 (F11): the first recompute has landed — before
    /// it, the empty state must not flash (the ReorderChannelsView
    /// `loaded` pattern).
    @State private var loaded = false
    /// Build 96 (Settings #9): the Remove All confirmation.
    @State private var showRemoveAllConfirm = false
    /// Build 90: unsanitizable-URL tap alert (build 80, F3) —
    /// the channels surfaces show it; this view used to fail
    /// silently on the same tap.
    @State private var showPlayFailure = false

    /// The recomputation trigger when the favorite set or the catalog changes.
    /// Build 95 (ERRORS): the catalog part carries the boundary
    /// channel ids as well as the count — a playlist refresh that
    /// replaced channels while keeping the same total left this
    /// key unchanged, so the favorites list (and the playback
    /// queue built from it) kept serving the pre-refresh channels.
    private var recomputeKey: String {
        "\(favorites.favoriteIds.count)-\(favorites.favoriteIds.hashValue)-\(store.channels.count)-\(store.channels.first?.id ?? "")-\(store.channels.last?.id ?? "")-\(debouncedQuery)"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Round 10: the shared in-view search field replaces
            // `.searchable` here too — the same double-mount glitch
            // family as Search/Favorites (point 5/8).
            CatalogSearchField(text: $searchText, placeholder: L("favorites.search_placeholder"))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)

            Group {
                // Build 96 (F11): the store-error and loading
                // branches this view never had — a failed catalog
                // load read as "no favorites", and the empty state
                // flashed before the first recompute landed. The
                // error branch mirrors M3UChannelsView's handling
                // of the same store.
                if let loadError = store.loadError,
                   store.activePlaylistId == playlist.id {
                    CatalogLoadErrorView(message: loadError) {
                        Task { await store.loadPlaylist(playlist) }
                    }
                } else if !loaded {
                    BrandedLoader()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if favoriteChannels.isEmpty {
                    // Build 95 (W8): the ONE favorites empty-state
                    // treatment — the same circle-icon + message
                    // FavoritesView uses, for both the no-favorites
                    // and the no-search-result case (this view's
                    // old surface card and ContentUnavailableView
                    // were two other treatments).
                    emptyState(icon: "star.slash", message: L("favorites.empty.message"))
                } else if filtered.isEmpty {
                    // Build 95 (W7 cross-note): the shared designed
                    // empty state replaces the stock unavailable
                    // view — title and message are both existing
                    // keys, joined per the Downloads/History
                    // build-95 pattern.
                    EmptyStateView(
                        iconName: "magnifyingglass",
                        message: L("favorites.empty.no_result.title") + "\n" + L("category_picker.not_found.message")
                    )
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        // Build 95 (W8): M3U favorites are all
                        // Live channels — the single type group
                        // carries the same shelf header (accent
                        // bar, section title, count) as the
                        // Xtream Favorite Channels shelf, over
                        // the M3U Channels tab's own grid cards,
                        // so the two modes read as one app.
                        shelfHeader(L("favorites.shelf.channels"), count: filtered.count)
                        M3UGroupGridContent(items: filtered, onChannelSelected: { channel in
                            present(channel)
                        }, onRemoveFavorite: { channel in
                            // C1: unfavorite directly from the favorites
                            // grid (existing M3UFavoriteStore toggle).
                            Task { await favorites.toggle(channel: channel) }
                        })
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: searchText) { _, new in
            debounceTask?.cancel()
            let trimmed = new.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                debouncedQuery = ""
                return
            }
            debounceTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run { debouncedQuery = new }
            }
        }
        .task(id: recomputeKey) { await recompute() }
        .onDisappear { debounceTask?.cancel(); debounceTask = nil }
        .navigationTitle(L("favorites.title"))
        // Build 95 (W8): large title, matching FavoritesView.
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        // Build 96 (Settings #9): bulk management — Remove All,
        // through the store's own per-channel toggle, behind a
        // confirmation that states the total count.
        .toolbar {
            if !favoriteChannels.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            showRemoveAllConfirm = true
                        } label: {
                            Label(L("favorites.remove_all"), systemImage: "star.slash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .alert(L("favorites.remove_all"), isPresented: $showRemoveAllConfirm) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("favorites.remove_all"), role: .destructive) {
                removeAllFavorites()
            }
        } message: {
            Text(L("favorites.remove_all.message_format", favoriteChannels.count))
        }
        .cinematicBackground()
        .alert(L("playback.error.failed_to_start"), isPresented: $showPlayFailure) {
            Button(L("common.ok")) { showPlayFailure = false }
        }
    }

    // MARK: - Build 95 (W8): shared favorites chrome

    /// FavoritesView's shelf header, verbatim — accent bar,
    /// section title, count.
    private func shelfHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(AppTheme.accent)
                .frame(width: 3, height: 18)
            Text(title)
                .font(AppTheme.fontSectionTitle)
            Text("\(count)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    /// FavoritesView's empty state, verbatim — the glyph in an
    /// elevated circle over the message; used for both the
    /// no-favorites and the no-search-result case.
    private func emptyState(icon: String, message: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 76, height: 76)
                .background(Circle().fill(AppTheme.elevated))
            Text(message)
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recompute() async {
        // Build 95 (ERRORS): never resolve this playlist's
        // favorites against ANOTHER playlist's catalog — while a
        // playlist switch is still loading, the store can briefly
        // hold the previous playlist's channels, and M3U channel
        // ids are URL-derived (not playlist-scoped), so the same
        // id can exist in both catalogs with different rows.
        let channels = store.activePlaylistId == playlist.id ? store.channels : []
        let ids = favorites.favoriteIds
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        let result = await Task.detached(priority: .userInitiated) { () -> ([DBM3UChannel], [DBM3UChannel]) in
            // Ordering: the original order in the DB channel list (sortIndex) is preserved.
            let favs = channels.filter { ids.contains($0.id) }
            let filteredList = q.isEmpty
                ? favs
                : favs.filter { CatalogTextSearch.matches(search: q, text: $0.name) }
            return (favs, filteredList)
        }.value
        guard !Task.isCancelled else { return }
        favoriteChannels = result.0
        filtered = result.1
        loaded = true
    }

    /// Build 96 (Settings #9): Remove All — every resolved
    /// favorite channel toggled off through the same store call
    /// the grid's per-item unfavorite uses.
    private func removeAllFavorites() {
        let all = favoriteChannels
        Task {
            for channel in all {
                await favorites.toggle(channel: channel)
            }
        }
    }

    private func present(_ channel: DBM3UChannel) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { showPlayFailure = true; return }
        // When playing from favorites, the queue = the favorites list (prev/next moves between favorites).
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: filtered
            )
        }
    }
}
