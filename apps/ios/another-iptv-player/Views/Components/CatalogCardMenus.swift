import SwiftUI

/// Build 61 (B8, C2/J1): the long-press menu items shared by movie
/// and series cards — Watch Later toggle + favorite-group
/// assignment, both backed by the SAME stores the detail pages use
/// (O6: same actions, no duplicate stores). Attached at the card
/// call sites of the Movies/Series browsing surfaces; the detail
/// pages carry the same actions as rows.
/// Build 95 (dedup): the ONE Watch Later toggle for a movie card —
/// the context menu (`VODCardMenuItems`) and the VoiceOver action
/// (`VODCardAccessibilityActions`) each used to repeat the same
/// store call with the same arguments.
private enum MovieWatchlistToggle {
    static func contains(_ store: WatchlistStore, playlist: Playlist, movie: DBVODStream) -> Bool {
        store.contains(playlistId: playlist.id, streamId: movie.streamId)
    }

    static func toggle(_ store: WatchlistStore, playlist: Playlist, movie: DBVODStream) {
        store.toggleMovie(
            playlistId: playlist.id, streamId: movie.streamId,
            title: movie.name, imageURL: movie.streamIcon
        )
    }

    static func title(listed: Bool) -> String {
        listed ? L("watchlater.remove") : L("watchlater.add")
    }
}

/// Build 95 (dedup): series twin of `MovieWatchlistToggle` — the
/// ONE Watch Later toggle for a series card, shared by the context
/// menu and the VoiceOver action.
private enum SeriesWatchlistToggle {
    static func contains(_ store: WatchlistStore, playlist: Playlist, series: DBSeries) -> Bool {
        store.containsSeries(playlistId: playlist.id, seriesId: series.seriesId)
    }

    static func toggle(_ store: WatchlistStore, playlist: Playlist, series: DBSeries) {
        store.toggleSeries(
            playlistId: playlist.id, seriesId: series.seriesId,
            title: series.name, imageURL: series.cover
        )
    }

    static func title(listed: Bool) -> String {
        listed ? L("watchlater.remove") : L("watchlater.add")
    }
}

struct VODCardMenuItems: View {
    let playlist: Playlist
    let movie: DBVODStream

    @ObservedObject private var watchlistStore = WatchlistStore.shared

    var body: some View {
        let inWatchlist = MovieWatchlistToggle.contains(watchlistStore, playlist: playlist, movie: movie)
        Button {
            MovieWatchlistToggle.toggle(watchlistStore, playlist: playlist, movie: movie)
        } label: {
            Label(
                MovieWatchlistToggle.title(listed: inWatchlist),
                systemImage: inWatchlist ? "bookmark.slash" : "bookmark"
            )
        }
        FavoriteGroupMenuItems(
            playlist: playlist,
            item: FavoriteGroupStore.Item(type: "vod", itemId: String(movie.streamId), title: movie.name, imageURL: movie.streamIcon),
            allowCreateLink: false
        )
    }
}

/// Series twin of `VODCardMenuItems`.
struct SeriesCardMenuItems: View {
    let playlist: Playlist
    let series: DBSeries

    @ObservedObject private var watchlistStore = WatchlistStore.shared

    var body: some View {
        let inWatchlist = SeriesWatchlistToggle.contains(watchlistStore, playlist: playlist, series: series)
        Button {
            SeriesWatchlistToggle.toggle(watchlistStore, playlist: playlist, series: series)
        } label: {
            Label(
                SeriesWatchlistToggle.title(listed: inWatchlist),
                systemImage: inWatchlist ? "bookmark.slash" : "bookmark"
            )
        }
        FavoriteGroupMenuItems(
            playlist: playlist,
            item: FavoriteGroupStore.Item(type: "series", itemId: String(series.seriesId), title: series.name, imageURL: series.cover),
            allowCreateLink: false
        )
    }
}

// MARK: - Build 92 (X3 F4): VoiceOver actions for VOD / series cards

/// The context menus above are invisible to VoiceOver. These
/// modifiers expose the SAME flat handler — the Watch Later toggle,
/// on the same store with the same arguments — as a named
/// accessibility action. (Favorite-group assignment is a nested
/// menu and has no flat action form; it stays menu-only, the same
/// limit as the live card's sub-menus.)
///
/// ATTACH SITES (one line each, next to the existing `.contextMenu`
/// that hosts the menu items): the Movies grid/list cards in
/// VODView.swift, the Series cards in SeriesView.swift, and the
/// poster cards in FavoritesView.swift —
/// `.vodCardAccessibilityActions(playlist: playlist, movie: movie)` /
/// `.seriesCardAccessibilityActions(playlist: playlist, series: series)`.
struct VODCardAccessibilityActions: ViewModifier {
    let playlist: Playlist
    let movie: DBVODStream

    @ObservedObject private var watchlistStore = WatchlistStore.shared

    func body(content: Content) -> some View {
        content.accessibilityActions {
            Button(MovieWatchlistToggle.title(
                listed: MovieWatchlistToggle.contains(watchlistStore, playlist: playlist, movie: movie)
            )) {
                MovieWatchlistToggle.toggle(watchlistStore, playlist: playlist, movie: movie)
            }
        }
    }
}

/// Series twin of `VODCardAccessibilityActions`.
struct SeriesCardAccessibilityActions: ViewModifier {
    let playlist: Playlist
    let series: DBSeries

    @ObservedObject private var watchlistStore = WatchlistStore.shared

    func body(content: Content) -> some View {
        content.accessibilityActions {
            Button(SeriesWatchlistToggle.title(
                listed: SeriesWatchlistToggle.contains(watchlistStore, playlist: playlist, series: series)
            )) {
                SeriesWatchlistToggle.toggle(watchlistStore, playlist: playlist, series: series)
            }
        }
    }
}

extension View {
    /// Build 92 (X3 F4): Watch Later as a VoiceOver action on a
    /// movie card — see `VODCardAccessibilityActions`.
    func vodCardAccessibilityActions(playlist: Playlist, movie: DBVODStream) -> some View {
        modifier(VODCardAccessibilityActions(playlist: playlist, movie: movie))
    }

    /// Build 92 (X3 F4): Watch Later as a VoiceOver action on a
    /// series card — see `SeriesCardAccessibilityActions`.
    func seriesCardAccessibilityActions(playlist: Playlist, series: DBSeries) -> some View {
        modifier(SeriesCardAccessibilityActions(playlist: playlist, series: series))
    }
}
