import GRDB
import SwiftUI

/// Round 8 (F-2): direct-play shell behind the Home featured carousel's
/// series Play button. The button used to open Series Detail — the same
/// destination as the Details button next to it. This shell runs the
/// REAL episode pipeline instead, with the same rules the detail
/// screen applies:
///
/// 1. Episodes are loaded first when the catalog hasn't fetched them
///    yet (same Xtream series-info fetch + DB save the detail screen
///    and HistorySeriesPlayerShell perform).
/// 2. The target episode is the viewer's actual next step: resume the
///    in-progress episode when the latest series history is mid-watch
///    (>5 s in, <98% through — the detail screen's own resume rule);
///    the NEXT episode after it only when it is actually finished
///    (≥98%); a barely-started episode (≤5 s) replays ITSELF from the
///    start; otherwise the first episode of the first season.
/// 3. Playback itself is the stock PlayerView with working episode
///    prev/next (SeriesPlaybackOrdering), local-download playback when
///    the episode is on disk, and per-episode resume — no parallel
///    player machinery.
struct SeriesPlayShell: View {
    let playlist: Playlist
    let series: DBSeries
    /// Player title-tap target: the caller (Home) dismisses the overlay
    /// and pushes this series' detail screen.
    var onNavigateToDetail: ((DBSeries) -> Void)? = nil

    @State private var session: EpisodePlaySession?
    @State private var neighborPrev: DBEpisode?
    @State private var neighborNext: DBEpisode?
    /// Build 96 (Series #10): a FINISHED series with no next
    /// episode used to fall through to S1 E1 silently — the
    /// viewer was dropped into episode 1 with no framing. The
    /// shell now stops on an explicit Watch Again state holding
    /// the first episode; playback starts only on the tap.
    @State private var watchAgainEpisode: DBEpisode?
    @State private var loadFailed = false
    /// Build 66 (W4, item 5b): a series-info fetch failure is no
    /// longer swallowed — it surfaces here with a Retry action (the
    /// same errorMessage pattern Series Detail uses).
    @State private var loadErrorMessage: String?
    @Environment(\.playerOverlayDismiss) private var overlayDismiss
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let session {
                PlayerView(
                    url: session.url,
                    title: session.title,
                    subtitle: session.subtitle,
                    artworkURL: session.artworkURL,
                    isLiveStream: false,
                    playlistId: playlist.id,
                    streamId: session.streamId,
                    type: "series",
                    seriesId: String(series.seriesId),
                    resumeTimeMs: session.resumeTimeMs,
                    containerExtension: session.containerExtension,
                    // Build 61 (B10, G2): playlist User-Agent to the engine load path.
                    userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                    // Build 61 (FA, F-2/G2): custom headers alongside the UA.
                    customHeaders: playlist.customHeaders,
                    canGoToPreviousEpisode: neighborPrev != nil,
                    canGoToNextEpisode: neighborNext != nil,
                    onPreviousEpisode: { jumpTo(neighborPrev) },
                    onNextEpisode: { jumpTo(neighborNext) },
                    onNavigateToDetail: onNavigateToDetail == nil ? nil : { _, _ in onNavigateToDetail?(series) }
                )
            } else if let watchAgainEpisode {
                // Build 96 (Series #10): the explicit Watch Again
                // state (see the state declaration above) — same
                // designed treatment as this shell's other states.
                VStack(spacing: 16) {
                    Image(systemName: "arrow.counterclockwise.circle")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(AppTheme.elevated))
                    Text(L("series.watch_again_title"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("series.watch_again_action")) {
                        self.watchAgainEpisode = nil
                        Task { await startPlayback(episode: watchAgainEpisode, resume: nil) }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    Button(L("common.close")) {
                        if let overlayDismiss { overlayDismiss() } else { dismiss() }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
                .padding(24)
            } else if let loadErrorMessage {
                VStack(spacing: 16) {
                    // Build 95 (images, placeholders): the designed
                    // empty/error-state treatment (accent symbol in
                    // an elevated circle — the FavoriteGroups /
                    // M3UFavorites empty-state pattern) instead of a
                    // bare generic glyph on black.
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(AppTheme.elevated))
                    Text(loadErrorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("common.try_again")) {
                        Task { await prepare() }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    Button(L("common.close")) {
                        if let overlayDismiss { overlayDismiss() } else { dismiss() }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
                .padding(24)
            } else if loadFailed {
                VStack(spacing: 16) {
                    // Build 95 (images, placeholders): same designed
                    // treatment as the error state above.
                    Image(systemName: "play.slash")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .frame(width: 76, height: 76)
                        .background(Circle().fill(AppTheme.elevated))
                    Text(L("series.no_seasons_info"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("common.close")) {
                        if let overlayDismiss { overlayDismiss() } else { dismiss() }
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
                .padding(24)
            } else {
                // Build 95 (images, placeholders): the app's ONE
                // loading indicator — BrandedLoader, the same
                // loader MyPlaylistsView and the playlist gate use —
                // instead of a bare system spinner (loading-state
                // consistency; the shell's black backdrop is
                // unchanged).
                BrandedLoader()
            }
        }
        .task(id: series.seriesId) { await prepare() }
        .task(id: session?.streamId) { await refreshNeighbors() }
    }

    // MARK: - Target selection

    private func prepare() async {
        session = nil
        neighborPrev = nil
        neighborNext = nil
        watchAgainEpisode = nil
        loadFailed = false
        loadErrorMessage = nil

        // 1. Episodes must exist locally; fetch them exactly like the
        // detail screen does when `seasonsLoaded` is false.
        let seasonsLoaded = (try? await AppDatabase.shared.read { db in
            try DBSeries
                .filter(Column("seriesId") == series.seriesId && Column("playlistId") == playlist.id)
                .fetchOne(db)
                .map { $0.seasonsLoaded } ?? false
        }) ?? false
        if !seasonsLoaded {
            await loadEpisodesFromAPI()
        }

        // 2. Latest series history decides resume vs next unwatched.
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

        var target: (episode: DBEpisode, resume: DBWatchHistory?)?
        if let history {
            let watched = try? await AppDatabase.shared.read { db in
                try DBEpisode
                    .filter(Column("episodeId") == history.streamId || Column("id") == history.streamId)
                    .fetchOne(db)
            }
            if let watched {
                // B95-errors: finished and barely-started are
                // DIFFERENT states and were conflated here — a
                // history row at ≤5 s (an accidental tap, a preview)
                // advanced Play to the NEXT episode, skipping the
                // episode the viewer had only just opened.
                let isFinished = history.durationMs > 0
                    && Double(history.lastTimeMs) / Double(history.durationMs) >= 0.98
                let midWatch = !isFinished && history.lastTimeMs > 5000
                if midWatch {
                    target = (watched, history)
                } else if isFinished {
                    // Finished: the next unwatched episode, when
                    // the ordering knows one.
                    let next = try? await AppDatabase.shared.read { db in
                        try SeriesPlaybackOrdering.navigationContext(
                            playlistId: playlist.id,
                            playbackStreamId: history.streamId,
                            seriesIdHint: String(series.seriesId),
                            db: db
                        ).next
                    }
                    if let next {
                        target = (next, nil)
                    } else {
                        // Build 96 (Series #10): finished with NO
                        // next episode — the series is complete.
                        // Stop on the explicit Watch Again state
                        // instead of silently restarting at S1 E1
                        // through the first-episode fallback below.
                        let first = try? await AppDatabase.shared.read { db in
                            try SeriesPlaybackOrdering.firstEpisode(
                                seriesId: series.seriesId,
                                playlistId: playlist.id,
                                db: db
                            )
                        }
                        if let first {
                            watchAgainEpisode = first
                            return
                        }
                    }
                } else {
                    // Barely started (≤5 s, not finished): the
                    // SAME episode, from the beginning — it was
                    // never watched, so there is nothing to skip.
                    target = (watched, nil)
                }
            }
        }

        // 3. First episode in chain order (round 14, B8: season 0
        // is skipped whenever a season ≥ 1 exists — the same rule
        // the detail screen's playFirstEpisode applies, via the one
        // ordering implementation).
        if target == nil {
            target = try? await AppDatabase.shared.read { db in
                guard let first = try SeriesPlaybackOrdering.firstEpisode(
                    seriesId: series.seriesId,
                    playlistId: playlist.id,
                    db: db
                ) else { return nil }
                return (episode: first, resume: nil)
            }
        }

        guard let target else {
            loadFailed = true
            return
        }
        await startPlayback(episode: target.episode, resume: target.resume)
    }

    private func startPlayback(episode: DBEpisode, resume: DBWatchHistory?) async {
        let sid = episode.episodeId ?? episode.id
        // Build 63 (item 16 hardening, same fix as item 6a): the
        // BOUNDED variant — an unbounded local-file lookup must
        // never be able to stall episode playback before it starts.
        let localURL = await DownloadManager.shared.localURL(
            forId: DownloadManager.idFor(episode: playlist.id, episodeId: sid),
            timeout: 1.5
        )
        let url: URL
        if let localURL {
            url = localURL
        } else {
            let builder = PlaybackURLBuilder(playlist: playlist)
            guard let remoteURL = builder.seriesURL(streamId: sid, containerExtension: episode.containerExtension) else {
                loadFailed = true
                return
            }
            url = remoteURL
        }
        session = EpisodePlaySession(
            episode: episode,
            url: url,
            seriesName: series.name,
            seriesCover: series.cover,
            resumeTimeMs: resume?.lastTimeMs
        )
    }

    // MARK: - Prev / next (same pattern as HistorySeriesPlayerShell)

    private func refreshNeighbors() async {
        guard let session else {
            neighborPrev = nil
            neighborNext = nil
            return
        }
        let ctx = try? await AppDatabase.shared.read { db in
            try SeriesPlaybackOrdering.navigationContext(
                playlistId: playlist.id,
                playbackStreamId: session.streamId,
                seriesIdHint: String(series.seriesId),
                db: db
            )
        }
        neighborPrev = ctx?.previous
        neighborNext = ctx?.next
        // Build 95 (W7): warm the autoplay-next episode's HTTP
        // path while this episode plays (single, byte-capped,
        // health-gated — see StreamPrefetcher).
        if let next = neighborNext {
            let nextId = next.episodeId ?? next.id
            if let url = PlaybackURLBuilder(playlist: playlist)
                .seriesURL(streamId: nextId, containerExtension: next.containerExtension) {
                StreamPrefetcher.shared.prefetchNextEpisode(
                    .init(url: url,
                          userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                          customHeaders: playlist.customHeaders)
                )
            }
        }
    }

    private func jumpTo(_ episode: DBEpisode?) {
        guard let episode else { return }
        let targetSid = episode.episodeId ?? episode.id
        guard targetSid != session?.streamId else { return }
        neighborPrev = nil
        neighborNext = nil
        Task {
            let hist: DBWatchHistory? = try? await AppDatabase.shared.read { db in
                try DBWatchHistory
                    .filter(
                        Column("streamId") == targetSid && Column("playlistId") == playlist.id && Column("type") == "series"
                    )
                    .fetchOne(db)
            }
            await startPlayback(episode: episode, resume: hist)
        }
    }

    // MARK: - Episode loading

    private func loadEpisodesFromAPI() async {
        // Build 92 (a04 F2): the fetch/save/ghost-cleanup pipeline
        // is the ONE shared SeriesInfoLoader — this shell used to
        // carry its own near-verbatim copy of it. The failure
        // handling is unchanged (build 66, W4 item 5b): logged +
        // surfaced with Retry (see the loadErrorMessage branch in
        // `body`). One honest delta: a database WRITE failure now
        // surfaces the same way instead of being swallowed by the
        // old copy's `try?` — the shell then shows the real error
        // rather than "no seasons info" for a full catalog.
        do {
            _ = try await SeriesInfoLoader.fetchAndSave(playlist: playlist, seriesId: series.seriesId)
        } catch {
            Log.error("SeriesPlayShell", "Series info fetch failed: \(error.localizedDescription)")
            loadErrorMessage = error.localizedDescription
        }
    }
}

private struct EpisodePlaySession: Equatable {
    var url: URL
    var streamId: String
    var title: String
    var subtitle: String?
    var artworkURL: URL?
    var resumeTimeMs: Int?
    var containerExtension: String?

    init(episode: DBEpisode, url: URL, seriesName: String, seriesCover: String?, resumeTimeMs: Int?) {
        self.url = url
        streamId = episode.episodeId ?? episode.id
        title = {
            // B95-errors: same guard EpisodeDetailRow applies —
            // some panels bake the number into the title itself
            // ("1. Pilot"), and prefixing unconditionally rendered
            // the player title as "1. 1. Pilot".
            let raw = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let t = raw.isEmpty ? L("detail.episode_fallback") : raw
            guard let n = episode.episodeNum, !t.hasPrefix("\(n).") else { return t }
            return "\(n). " + t
        }()
        subtitle = seriesName
        artworkURL = (episode.cover ?? seriesCover).flatMap { ArtworkURL.url(from: $0) }
        self.resumeTimeMs = resumeTimeMs
        containerExtension = episode.containerExtension
    }
}
