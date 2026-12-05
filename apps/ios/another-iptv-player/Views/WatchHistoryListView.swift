import SwiftUI
import GRDBQuery
import GRDB

/// The full watch history grid screen.
/// - Parameters:
///   - `playlist`: whose history it is
///   - `typeFilter`: `"live"` / `"vod"` / `"series"` / nil (M3U: tümü)
///   - `onPlay`: called when an item is tapped; every screen applies its own playback logic.
struct WatchHistoryListView: View {
    let playlist: Playlist
    let typeFilter: String?
    let onPlay: (DBWatchHistory) -> Void

    @Query<RecentWatchHistoryRequest> private var items: [DBWatchHistory]
    /// Build 95 (img-cw): the grid cards get the SAME backdrop
    /// lookup the Continue Watching row performs (the catalog
    /// record's real 16:9 `backdropPath`), so a history item
    /// renders its wide art here too instead of fill-cropping
    /// its portrait poster. See `HistoryCardArt`.
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var debounceTask: Task<Void, Never>?
    @State private var showClearConfirm = false
    @Environment(\.appDatabase) private var appDatabase

    init(playlist: Playlist, typeFilter: String?, onPlay: @escaping (DBWatchHistory) -> Void) {
        self.playlist = playlist
        self.typeFilter = typeFilter
        self.onPlay = onPlay
        _items = Query(
            RecentWatchHistoryRequest(playlistId: playlist.id, limit: 500, type: typeFilter),
            in: \.appDatabase
        )
    }

    private var filtered: [DBWatchHistory] {
        let q = debouncedQuery.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { CatalogTextSearch.matches(search: q, text: $0.title) }
    }

    private var navTitle: String {
        switch typeFilter {
        case "live":   return L("history.title.live")
        case "vod":    return L("history.title.vod")
        case "series": return L("history.title.series")
        default:       return L("history.title")
        }
    }

    var body: some View {
        // Single pass: reading the `filtered` computed property separately for both isEmpty and ForEach
        // was normalizing and scanning 500 rows twice on every render.
        let results = filtered
        Group {
            if items.isEmpty {
                // Build 95 (W3): shared designed empty state
                // (title + message, both existing keys).
                EmptyStateView(
                    iconName: "clock.arrow.circlepath",
                    message: L("history.empty.title") + "\n" + L("history.empty.message")
                )
            } else if results.isEmpty {
                EmptyStateView(
                    iconName: "magnifyingglass",
                    message: L("favorites.empty.no_result.title") + "\n" + L("category_picker.not_found.message")
                )
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 160), spacing: AppTheme.spacingCardGap)],
                        spacing: AppTheme.spacingShelfGap
                    ) {
                        ForEach(results) { item in
                            HistoryCardGridItem(item: item, backdropURL: backdropURL(for: item)) {
                                onPlay(item)
                            }
                            // B3: remove this single history entry.
                            .contextMenu {
                                Button(role: .destructive) {
                                    Task { await removeItem(item) }
                                } label: {
                                    Label(L("continue_watching.remove"), systemImage: "xmark.circle")
                                }
                            }
                        }
                    }
                    .padding(AppTheme.spacingScreenMargin)
                }
            }
        }
        .navigationTitle(navTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .searchable(text: $searchText, prompt: L("history.search_placeholder"))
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
        .onDisappear { debounceTask?.cancel(); debounceTask = nil }
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(L("history.clear.label"))
                }
            }
        }
        .alert(L("history.clear.title"), isPresented: $showClearConfirm) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("common.confirm_delete_yes"), role: .destructive) {
                Task { await clearHistory() }
            }
        } message: {
            Text(clearAlertMessage)
        }
        .cinematicBackground()
    }

    private var clearAlertMessage: String {
        switch typeFilter {
        case "live":   return L("history.clear.message.live")
        case "vod":    return L("history.clear.message.vod")
        case "series": return L("history.clear.message.series")
        default:       return L("history.clear.message.all")
        }
    }

    /// Build 95 (img-cw): ContinueWatchingRow's exact backdrop
    /// rule — the catalog record's `backdropPath` (VOD by
    /// streamId, series by seriesId), resolved through
    /// `ArtworkURL.backdropURL` (TMDB original; provider URLs
    /// as supplied). Nil when the catalog has no record or the
    /// record carries no backdrop — the card then uses its
    /// full-bleed poster treatment. Nothing is derived.
    private func backdropURL(for item: DBWatchHistory) -> URL? {
        let backdrop: String?
        switch item.type {
        case "vod":
            backdrop = contentStore.vodStreams
                .first(where: { "\($0.stream.streamId)" == item.streamId })?.stream.backdropPath
        case "series":
            guard let seriesId = item.seriesId else { return nil }
            backdrop = contentStore.seriesItems
                .first(where: { "\($0.series.seriesId)" == seriesId })?.series.backdropPath
        default:
            return nil
        }
        return ArtworkURL.backdropURL(from: backdrop)
    }

    private func removeItem(_ item: DBWatchHistory) async {
        let id = item.id
        try? await appDatabase.write { db in
            try DBWatchHistory.filter(Column("id") == id).deleteAll(db)
        }
    }

    private func clearHistory() async {
        let pid = playlist.id
        let type = typeFilter
        do {
            try await appDatabase.write { db in
                if let type {
                    try db.execute(
                        sql: "DELETE FROM watchHistory WHERE playlistId = ? AND type = ?",
                        arguments: [pid, type]
                    )
                } else {
                    try db.execute(
                        sql: "DELETE FROM watchHistory WHERE playlistId = ?",
                        arguments: [pid]
                    )
                }
            }
        } catch {
            Log.error("WatchHistory", "clear error: \(error.localizedDescription)")
        }
    }
}

/// The grid equivalent of the `HistoryCard` in ContinueWatchingRow — the
/// same 160×90 art card (one shared decode variant across both history
/// surfaces), progress at the bottom left; title + subtitle below.
private struct HistoryCardGridItem: View {
    let item: DBWatchHistory
    /// Build 95 (img-cw): the catalog backdrop the list resolved
    /// for this item (see WatchHistoryListView.backdropURL).
    var backdropURL: URL? = nil
    let onTap: () -> Void
    @State private var fillFraction: CGFloat = 0

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottom) {
                    // Build 95 (img-cw): the art is the shared
                    // `HistoryCardArt` — live logos keep their
                    // fitted-logo treatment (round 11), a real
                    // catalog backdrop fills the card edge-to-edge,
                    // and a poster-only item gets the full-bleed
                    // poster treatment. This grid previously used
                    // one bare `.fill` CachedImage for every
                    // non-live type: no backdrop lookup at all, so
                    // a portrait poster was center-cropped through
                    // its middle band — the same "مقصوصه" defect
                    // the owner circled on the Series tab's row.
                    HistoryCardArt(
                        item: item,
                        backdropURL: backdropURL,
                        width: 160,
                        height: 90,
                        cornerRadius: AppTheme.smallCornerRadius
                    )

                    if item.type != "live" && item.durationMs > 0 {
                        let progress = Double(item.lastTimeMs) / Double(item.durationMs)
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(.black.opacity(0.55))
                                .frame(height: 3)
                            Rectangle()
                                .fill(AppTheme.accent)
                                .frame(width: 160 * min(max(progress, 0), 1) * fillFraction, height: 3)
                        }
                        .onAppear {
                            withAnimation(Motion.animate(.easeOut(duration: 0.7))) { fillFraction = 1 }
                        }
                    }
                }
                .frame(width: 160, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius))
                // Build 95 (W3): hairline card border so the art
                // reads as a designed surface on the background.
                .overlay {
                    RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                        .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                }

                Text(item.title)
                    // Build 95 (TYPO): card titles use the app's
                    // ONE poster-card title token — this grid was
                    // a lone caption-size title among the cards.
                    .font(AppTheme.fontPosterTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                // Build 95 (dedup): a secondary title identical to
                // the title is dropped — the same guard the shared
                // HistoryCard render carries (a record whose
                // secondary line repeats its title printed it
                // twice, on adjacent lines).
                if let subtitle = item.secondaryTitle, !subtitle.isEmpty, subtitle != item.title {
                    Text(subtitle)
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 160, alignment: .leading)
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}
