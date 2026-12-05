import SwiftUI

/// Build 61 (B8, R3/R4): Recently Added surfaces.
///
/// - `RecentlyAddedView`: the full screen, grouped by type
///   (Channels / Movies / Series; new episodes roll up to their
///   series, R5), resolved by `RecentlyAddedResolver` from the
///   badged set `FirstSeenStore.newItemKeys` reports.
///
/// Build 96 (ERRORS-X, X-16): the R3 Home row component and
/// the R4 one-shot Home banner were REMOVED — a call-site grep over the
/// whole app found ZERO call sites for either: the Home assembly
/// this header used to credit with wiring them in never did, so
/// both were dead code behind a false claim. What remains here
/// (entry, resolver, full screen) is the reusable core a future
/// Home wiring would call; it currently has no call site either
/// and is kept only as that core — do not describe it as wired
/// into Home until a call site exists.
///
/// M3U dependency (X-16): `FirstSeenStore` RECORDING is shared
/// infrastructure and is untouched — `M3UContentStore.apply`
/// records "m3u:<channelId>" keys and the store accumulates them
/// in its pending counts, but `RecentlyAddedResolver` has no
/// "m3u" case and the removed banner's summary had no "m3u" part,
/// so M3U new-item counts cannot surface anywhere today. That
/// surfacing belongs to whichever future Home wiring consumes
/// this file (it needs an M3U resolution/playback path through
/// `M3UContentStore` / `M3UPlayerShell`, which this Xtream-only
/// resolver does not have); it is not fixed by re-adding a
/// component here.
///
/// Resolution rule: a badged key whose catalog record no longer
/// exists is skipped here (this is a discovery surface, not a user
/// list — R6's keep-and-mark rule governs favorites/watch-later/
/// groups, whose stores carry snapshots).
struct RecentlyAddedEntry: Identifiable {
    enum Kind { case live, vod, series }
    let kind: Kind
    let key: String
    let title: String
    let imageURL: URL?
    let firstSeen: Date
    var id: String { key }
}

@MainActor
enum RecentlyAddedResolver {
    /// Resolves the playlist's currently-badged items against the
    /// loaded catalog, grouped-ready (newest first overall; the
    /// screen re-groups by kind). A series with new episodes appears
    /// once, keyed by the series.
    ///
    /// Build 64 (A1): resolution is O(badged) — every key resolves
    /// through the content store's per-type id INDEXES (built once
    /// per catalog publish, off the main actor). Build 63 resolved
    /// each key with a linear `first(where:)` scan over the full
    /// catalog ON the main actor, re-run on every store publish:
    /// with the owner's whole ~37k catalog badged that was ~10⁸
    /// comparisons per pass in a Home row body — the pull-to-
    /// refresh freeze / watchdog kill. The row body now does no
    /// catalog-proportional work.
    static func entries(playlist: Playlist, contentStore: PlaylistContentStore) -> [RecentlyAddedEntry] {
        let badged = FirstSeenStore.shared.newItemKeys(playlistId: playlist.id)
        var result: [RecentlyAddedEntry] = []
        var seenSeries = Set<Int>()
        for (key, date) in badged {
            let parts = key.split(separator: ":").map(String.init)
            guard let type = parts.first else { continue }
            switch type {
            case "live":
                guard parts.count > 1, let streamId = Int(parts[1]),
                      let stream = contentStore.liveStreamById[streamId]
                else { continue }
                result.append(RecentlyAddedEntry(
                    kind: .live, key: key, title: stream.name,
                    imageURL: ArtworkURL.url(from: stream.streamIcon), firstSeen: date))
            case "vod":
                guard parts.count > 1, let streamId = Int(parts[1]),
                      let movie = contentStore.vodStreamById[streamId]
                else { continue }
                result.append(RecentlyAddedEntry(
                    kind: .vod, key: key, title: movie.name,
                    imageURL: ArtworkURL.url(from: movie.streamIcon), firstSeen: date))
            case "series", "episode":
                // "episode:<seriesId>:<episodeId>" rolls up to the series (R5).
                guard parts.count > 1, let seriesId = Int(parts[1]),
                      seenSeries.insert(seriesId).inserted,
                      let series = contentStore.seriesById[seriesId]
                else { continue }
                result.append(RecentlyAddedEntry(
                    kind: .series, key: "series:\(seriesId)", title: series.name,
                    imageURL: ArtworkURL.url(from: series.cover), firstSeen: date))
            default:
                continue
            }
        }
        return result
    }
}

// MARK: - R3 full screen

struct RecentlyAddedView: View {
    let playlist: Playlist

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var firstSeenStore = FirstSeenStore.shared
    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @State private var pendingMovie: DBVODStream?
    @State private var pendingSeries: DBSeries?

    private var entries: [RecentlyAddedEntry] {
        RecentlyAddedResolver.entries(playlist: playlist, contentStore: contentStore)
    }

    var body: some View {
        Group {
            if entries.isEmpty {
                // O10 (B7): shared empty-state component, same
                // icon + localized text as before.
                EmptyStateView(iconName: "sparkles", message: L("newcontent.empty"))
            } else {
                List {
                    section(kind: .live, title: L("newcontent.group.channels"))
                    section(kind: .vod, title: L("newcontent.group.movies"))
                    section(kind: .series, title: L("newcontent.group.series"))
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(L("newcontent.recently_added"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(item: $pendingMovie) { movie in
            MovieDetailView(playlist: playlist, movie: movie)
        }
        .navigationDestination(item: $pendingSeries) { series in
            SeriesDetailView(playlist: playlist, series: series)
        }
        .cinematicBackground()
    }

    @ViewBuilder
    private func section(kind: RecentlyAddedEntry.Kind, title: String) -> some View {
        let items = entries.filter { $0.kind == kind }
        if !items.isEmpty {
            Section(header: Text(title)) {
                ForEach(items) { entry in
                    Button {
                        select(entry)
                    } label: {
                        HStack(spacing: 12) {
                            CachedImage(
                                url: entry.imageURL, width: 44, height: 44,
                                cornerRadius: AppTheme.smallCornerRadius,
                                iconName: kind == .live ? "tv" : (kind == .vod ? "film" : "play.tv")
                            )
                            // Build 95 (CARDS): hairline on the loaded
                            // thumb too (the placeholder already
                            // carries one inside CachedImage).
                            .overlay {
                                RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                                    .stroke(AppTheme.cardBorderColor, lineWidth: 1)
                            }
                            Text(entry.title)
                                .font(AppTheme.fontCardTitle)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 8)
                            NewContentBadge()
                        }
                    }
                    .buttonStyle(PressOpacityButtonStyle())
                }
            }
        }
    }

    private func select(_ entry: RecentlyAddedEntry) {
        FirstSeenStore.shared.markOpened(playlistId: playlist.id, itemKey: entry.key)
        switch entry.kind {
        case .live:
            guard let streamId = Int(entry.key.split(separator: ":").last ?? ""),
                  let stream = contentStore.liveStreamById[streamId]
            else { return }
            let live = LiveChannelCategorySection.xtreamLiveQueue()
            playerOverlay.present(playlistId: playlist.id) {
                LivePlayerShell(playlist: playlist, queue: live.queue, sections: live.sections,
                                initialStream: stream, initialHistory: nil, subtitle: nil)
            }
        case .vod:
            guard let streamId = Int(entry.key.split(separator: ":").last ?? "") else { return }
            pendingMovie = contentStore.vodStreamById[streamId]
        case .series:
            guard let seriesId = Int(entry.key.split(separator: ":").last ?? "") else { return }
            pendingSeries = contentStore.seriesById[seriesId]
        }
    }
}

