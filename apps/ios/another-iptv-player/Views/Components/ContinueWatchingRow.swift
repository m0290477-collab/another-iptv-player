import SwiftUI
import GRDB
import GRDBQuery

struct ContinueWatchingRow<Destination: View>: View {
    let playlist: Playlist
    let typeFilter: String?
    @Query<RecentWatchHistoryRequest> private var historyItems: [DBWatchHistory]
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ViewBuilder let destination: () -> Destination
    var onPlay: (DBWatchHistory) -> Void

    /// Build 93 (C3): synthesized NEXT-episode cards, keyed by
    /// seriesId — one per series whose latest episode is finished
    /// (≥98%) while an unwatched next episode exists in the
    /// playback chain. Computed off the @Query (the chain lookup
    /// needs the DB) by computeNextEpisodeCards; displayItems
    /// stays a pure function of state.
    @State private var nextEpisodeCards: [String: DBWatchHistory] = [:]

    init(
        playlist: Playlist,
        typeFilter: String? = nil,
        @ViewBuilder destination: @escaping () -> Destination,
        onPlay: @escaping (DBWatchHistory) -> Void
    ) {
        self.playlist = playlist
        self.typeFilter = typeFilter
        self.destination = destination
        self.onPlay = onPlay
        _historyItems = Query(
            // Finisher (C8): fetch more than the row shows — the
            // series dedupe below collapses several episode records
            // into one card, so a limit of 10 could starve the row.
            RecentWatchHistoryRequest(playlistId: playlist.id, limit: 30, type: typeFilter),
            in: \.appDatabase
        )
    }

    /// C8 Continue Watching cleanup (finisher): ONE card per series.
    /// `historyItems` arrives ordered by `lastWatchedAt` descending,
    /// one record per EPISODE for series. For each series only its
    /// LATEST episode record is considered:
    /// - if that latest episode is finished (≥98% watched), the
    ///   series exits the row entirely — a finished episode also
    ///   drops off automatically whenever a newer episode has
    ///   started, because the newer record is then the latest one;
    /// - otherwise the latest (in-progress) episode is the series'
    ///   single card.
    /// Non-series items pass through unchanged. The row shows at
    /// most 10 cards, as before.
    /// Build 93 (C3): the finished case changed — when an
    /// unwatched NEXT episode exists in the chain, its
    /// synthesized card (nextEpisodeCards) takes the series' slot
    /// instead of the series vanishing mid-run. A series leaves
    /// only when nothing unwatched follows the finished episode.
    private var displayItems: [DBWatchHistory] {
        var seenSeries = Set<String>()
        var result: [DBWatchHistory] = []
        for item in historyItems {
            if item.type == "series", let seriesId = item.seriesId, !seriesId.isEmpty {
                guard seenSeries.insert(seriesId).inserted else { continue }
                if item.durationMs > 0,
                   Double(item.lastTimeMs) / Double(item.durationMs) >= 0.98 {
                    if let next = nextEpisodeCards[seriesId] {
                        result.append(next)
                        if result.count >= 10 { break }
                    }
                    continue
                }
            }
            result.append(item)
            if result.count >= 10 { break }
        }
        return result
    }

    /// Build 93 (C3): recompute trigger for the next-episode
    /// cards — the history set's identity + positions (a position
    /// change is what flips an episode across the ≥98% line).
    private var historySignature: String {
        historyItems.map { "\($0.id)|\($0.lastTimeMs)|\($0.durationMs)" }.joined(separator: ";")
    }

    /// Build 93 (C3): for every series whose LATEST history
    /// record is finished, resolve the next unwatched episode
    /// (see nextEpisodeCard). Series without one simply get no
    /// entry — displayItems then drops them, as before.
    private func computeNextEpisodeCards() async {
        var latestBySeries: [String: DBWatchHistory] = [:]
        for item in historyItems where item.type == "series" {
            guard let seriesId = item.seriesId, !seriesId.isEmpty else { continue }
            if latestBySeries[seriesId] == nil { latestBySeries[seriesId] = item }
        }
        var result: [String: DBWatchHistory] = [:]
        for (seriesKey, latest) in latestBySeries {
            guard latest.durationMs > 0,
                  Double(latest.lastTimeMs) / Double(latest.durationMs) >= 0.98,
                  let seriesId = Int(seriesKey) else { continue }
            if let card = await Self.nextEpisodeCard(
                playlistId: playlist.id, seriesId: seriesId, seriesKey: seriesKey, after: latest
            ) {
                result[seriesKey] = card
            }
        }
        guard !Task.isCancelled else { return }
        nextEpisodeCards = result
    }

    /// Build 93 (C3): the first episode AFTER `finished` in the
    /// playback chain that is not watched (history ≥90% or a
    /// manual EpisodeWatchStore verdict — the episode rules),
    /// as a synthesized history-shaped card: the next episode's
    /// own identity (streamId = its history key, so the hosts'
    /// play path resolves it exactly like a real record), zero
    /// position (no progress bar — it hasn't started), the
    /// finished record's recency (the card keeps the series'
    /// rail position) and series name. Nil when the chain has
    /// no unwatched successor — the series is fully watched
    /// and leaves the rail. When the series' episodes aren't
    /// in the DB at all, the lookup fails closed to nil (the
    /// old drop behavior).
    /// Build 95 (errors): internal, not private — Home's merged
    /// Continue rail resolves its next-episode cards through
    /// this ONE implementation (it kept the finished record
    /// and only relabeled it before build 95), so the two
    /// Continue surfaces can never drift apart again.
    static func nextEpisodeCard(
        playlistId: UUID, seriesId: Int, seriesKey: String, after finished: DBWatchHistory
    ) async -> DBWatchHistory? {
        let found = try? await AppDatabase.shared.read { db -> DBWatchHistory? in
            let chain = try SeriesPlaybackOrdering.orderedEpisodes(
                seriesId: seriesId, playlistId: playlistId, db: db
            )
            guard let fromIndex = SeriesPlaybackOrdering.index(
                playbackStreamId: finished.streamId, in: chain
            ) else { return nil }
            let history = try DBWatchHistory
                .filter(Column("playlistId") == playlistId && Column("type") == "series" && Column("seriesId") == seriesKey)
                .fetchAll(db)
            let byKey = Dictionary(history.map { ($0.streamId, $0) }, uniquingKeysWith: { first, _ in first })
            for episode in chain[(fromIndex + 1)...] {
                let key = episode.episodeId ?? episode.id
                let row = byKey[key]
                let manual = EpisodeWatchStore.manualVerdict(playlistId: playlistId, episodeKey: key)
                guard !EpisodeWatched.isWatched(
                    manual: manual,
                    lastTimeMs: row?.lastTimeMs ?? 0,
                    durationMs: row?.durationMs ?? 0
                ) else { continue }
                let episodeTitle = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                // Build 95 (dedup): when the next episode has no
                // title of its own, the card's title FALLS BACK
                // to the series name (the finished record's
                // secondaryTitle) — carrying that same string as
                // the card's secondaryTitle too printed the
                // series name twice on the card (title line +
                // subtitle line). The secondary survives only
                // when it differs from the title actually shown.
                let cardTitle = (episodeTitle?.isEmpty == false ? episodeTitle! : (finished.secondaryTitle ?? finished.title))
                let cardSecondaryTitle = cardTitle == finished.secondaryTitle ? nil : finished.secondaryTitle
                return DBWatchHistory(
                    id: "\(playlistId.uuidString)_series_\(key)",
                    playlistId: playlistId,
                    streamId: key,
                    type: "series",
                    lastTimeMs: 0,
                    durationMs: 0,
                    lastWatchedAt: finished.lastWatchedAt,
                    seriesId: seriesKey,
                    title: cardTitle,
                    secondaryTitle: cardSecondaryTitle,
                    imageURL: episode.cover ?? finished.imageURL,
                    containerExtension: episode.containerExtension
                )
            }
            return nil
        }
        return found ?? nil
    }

    var body: some View {
        Group {
            if !displayItems.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.spacingCardGap) {
                // Round 8: the ONE shelf-header style (CinematicSection
                // Header) — this row used its own title+chevron header
                // at 20 pt padding while every other shelf sits at 16.
                // The header's link still opens the same full history
                // list; the row is now also the tabs' ONE History
                // surface (the duplicate History chip grid was removed).
                CinematicSectionHeader(title: L("continue_watching.title"), destination: destination)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: AppTheme.spacingCardGap) {
                        ForEach(displayItems) { item in
                            HistoryCard(
                                item: item,
                                backdropURL: backdropURL(for: item),
                                metaText: metaText(for: item),
                                // Build 96 (GAPS Home #10): the
                                // visible ✕ — the same real
                                // deletion the long-press performs,
                                // no longer gesture-only.
                                onRemove: { removeHistoryItem(item) }
                            )
                            .onTapGesture {
                                onPlay(item)
                            }
                            // B3 (Round 14): long-press Remove from
                            // Continue Watching — a REAL deletion of
                            // that watch-history entry (the row's only
                            // data source), not a visual hide.
                            .contextMenu {
                                Button(role: .destructive) {
                                    removeHistoryItem(item)
                                } label: {
                                    Label(L("continue_watching.remove"), systemImage: "xmark.circle")
                                }
                            }
                            // Build 92 (a16 F2 + X3 F4): the card
                            // was an onTapGesture stack — VoiceOver
                            // could not resume playback at all. One
                            // combined button element: the default
                            // action is the card's own tap (play),
                            // and the context menu's Remove is a
                            // named action on the same handler.
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(
                                // Build 95 (dedup): the spoken
                                // label drops a secondaryTitle that
                                // merely repeats the title, matching
                                // the card's visible subtitle rule.
                                [item.title, item.secondaryTitle == item.title ? nil : item.secondaryTitle, metaText(for: item)]
                                    .compactMap { $0 }
                                    .filter { !$0.isEmpty }
                                    .joined(separator: ", ")
                            )
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { onPlay(item) }
                            .accessibilityAction(named: Text(verbatim: L("continue_watching.remove"))) {
                                removeHistoryItem(item)
                            }
                        }
                    }
                    .padding(.horizontal, AppTheme.spacingScreenMargin)
                    .padding(.bottom, 8)
                }
            }
            .padding(.vertical, 12)
            }
        }
        // Build 93 (C3): resolve next-episode cards whenever the
        // history set changes (runs even while the row is empty —
        // a finished series with a next episode is exactly the
        // case that makes it appear).
        .task(id: historySignature) { await computeNextEpisodeCards() }
    }

    /// B3: deletes the history row backing a Continue Watching card.
    /// Build 93 (C3): a synthesized next-episode card has no
    /// history row of its own — removing it deletes the FINISHED
    /// episode's row that produced it (the series' latest record),
    /// so the series actually leaves the rail as Remove promises.
    private func removeHistoryItem(_ item: DBWatchHistory) {
        let id: String
        if nextEpisodeCards.values.contains(where: { $0.id == item.id }),
           let seriesId = item.seriesId,
           let finished = historyItems.first(where: { $0.type == "series" && $0.seriesId == seriesId }) {
            id = finished.id
        } else {
            id = item.id
        }
        Task {
            try? await AppDatabase.shared.write { db in
                try DBWatchHistory.filter(Column("id") == id).deleteAll(db)
            }
        }
    }

    // MARK: - Real catalog lookups (round 10)
    //
    // The history row itself stores only one image URL (usually the
    // poster/cover or channel logo). The card's backdrop and year
    // come from the SAME catalog records the shelves use — looked up
    // in the loaded content store by id. A record the catalog doesn't
    // have (or whose metadata was never loaded) yields nil, and the
    // card falls back to the history image alone. Nothing is derived
    // or invented.

    private func vodRecord(for item: DBWatchHistory) -> DBVODStream? {
        contentStore.vodStreams.first(where: { "\($0.stream.streamId)" == item.streamId })?.stream
    }

    private func seriesRecord(for item: DBWatchHistory) -> DBSeries? {
        guard let seriesId = item.seriesId else { return nil }
        return contentStore.seriesItems.first(where: { "\($0.series.seriesId)" == seriesId })?.series
    }

    /// The item's real 16:9 backdrop when its catalog record carries
    /// one (backdrops arrive with detail loads, so this is nil for a
    /// fresh catalog — the card then uses the full-bleed poster
    /// treatment instead of a hard crop).
    /// Build 95 (img-cw): resolved through `ArtworkURL.backdropURL`
    /// — a TMDB backdrop is served at "original" instead of the
    /// w500 the plain parser downgraded it to (the card decodes at
    /// 480×270 @3x, so w500 left almost no sharpness headroom and
    /// any wider rendering upscaled soft); a provider backdrop URL
    /// passes through exactly as supplied.
    private func backdropURL(for item: DBWatchHistory) -> URL? {
        let backdrop: String?
        switch item.type {
        case "vod": backdrop = vodRecord(for: item)?.backdropPath
        case "series": backdrop = seriesRecord(for: item)?.backdropPath
        default: backdrop = nil
        }
        return ArtworkURL.backdropURL(from: backdrop)
    }

    /// "2026 • Drama" from the record's own fields (point 15).
    private func metaText(for item: DBWatchHistory) -> String? {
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

struct HistoryCard: View {
    @State private var fillFraction: CGFloat = 0
    /// Build 95 (HEADERS): the card's one width source — the
    /// art frame, the progress bar and the title block all
    /// derive from it (the raw 160 was repeated in five
    /// places). Height is the exact 16:9 of the width.
    var cardWidth: CGFloat = 160
    private var cardHeight: CGFloat { cardWidth * 9 / 16 }
    let item: DBWatchHistory
    /// Round 10: the catalog record's real backdrop, when known.
    var backdropURL: URL? = nil
    /// Round 10: "year • genre" from the record's own fields.
    var metaText: String? = nil
    /// Build 96 (GAPS Home #10): when the host supplies a remove
    /// action, the card renders a visible ✕ over the art's
    /// top-trailing corner — removal stops being a
    /// long-press-only, undiscoverable gesture. Hosts that pass
    /// nil (the history grid) keep the card exactly as before.
    var onRemove: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottom) {
                artLayer

                if item.type != "live" && item.durationMs > 0 {
                    let progress = Double(item.lastTimeMs) / Double(item.durationMs)
                    ZStack(alignment: .leading) {
                        // shahid-style: white 20% track, green
                        // gradient fill.
                        Rectangle()
                            .fill(Color.white.opacity(0.2))
                            .frame(height: 3)

                        // B12: the bar animates filling on appear
                        // (width from 0 to the real progress).
                        Rectangle()
                            .fill(AppTheme.brandGradient)
                            .frame(width: cardWidth * min(max(progress, 0), 1) * fillFraction, height: 3)
                    }
                    .cornerRadius(1.5)
                    .onAppear {
                        withAnimation(Motion.animate(.easeOut(duration: 0.7))) { fillFraction = 1 }
                    }
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            // Build 96 (GAPS Home #10): the visible remove
            // affordance — a palette ✕ disc that reads over any
            // artwork, wired to the host's own remove action.
            .overlay(alignment: .topTrailing) {
                if let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.45))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .padding(6)
                    .accessibilityLabel(L("continue_watching.remove"))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(AppTheme.fontPosterTitle)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)

                if let subtitle = subtitleText {
                    Text(subtitle)
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(width: cardWidth, alignment: .leading)
        }
    }

    /// The card's art is the shared `HistoryCardArt` (below) — the
    /// same treatment on this row, on Home's merged rail (which
    /// renders this very card) and in the history grid.
    private var artLayer: some View {
        HistoryCardArt(item: item, backdropURL: backdropURL)
    }

    /// Secondary line: the stored subtitle (episode/series name)
    /// plus the record's own year • genre when the catalog has them.
    /// Build 95 (dedup): a secondaryTitle identical to the card's
    /// title line is dropped — the same name must not print twice
    /// on one card (title + subtitle). The year • genre part is
    /// unaffected.
    /// Build 96 (GAPS Home #10): the line gains the time LEFT —
    /// the card's own real position fields, so a nearly-finished
    /// card is distinguishable from a just-started one without
    /// opening it (the 3 pt bar alone could not say that).
    private var subtitleText: String? {
        let titleText = item.title.trimmingCharacters(in: .whitespaces)
        var parts = [item.secondaryTitle, metaText]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != titleText }
        if let remainingText { parts.append(remainingText) }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    /// Build 96 (GAPS Home #10): "42:13 remaining" from the
    /// record's own `durationMs − lastTimeMs`, formatted by the
    /// shared DetailFormatting.formatMs (the h:mm:ss / m:ss the
    /// build-95 TYPO pass standardized on). Only for a genuinely
    /// in-progress item: live cards and synthesized next-episode
    /// cards carry no duration, a not-yet-started item has no
    /// position, and at ≥98% the rail's own rules treat the item
    /// as finished — all of those show nothing.
    private var remainingText: String? {
        guard item.type != "live", item.durationMs > 0, item.lastTimeMs > 0 else { return nil }
        let remainingMs = item.durationMs - item.lastTimeMs
        guard remainingMs > 0,
              Double(item.lastTimeMs) / Double(item.durationMs) < 0.98 else { return nil }
        return L("detail.remaining_format", DetailFormatting.formatMs(remainingMs))
    }
}

/// The ONE art treatment for every Continue Watching /
/// watch-history card surface (the tabs' row, Home's merged rail
/// via `HistoryCard`, and `WatchHistoryListView`'s grid).
///
/// Round 10 (owner, build 46): the old card fill-cropped every
/// image into 160×90 — channel logos came out stretched and
/// blurry, series posters were center-cropped through faces and
/// titles. Round 10's answer for poster-only items — the sharp
/// poster aspect-FITTED in front of a blurred enlargement of
/// itself — is what the owner circled in build 95 and called
/// "مقصوصه" (cropped): on the Series tab the HOB / Harbana cards
/// showed the portrait poster as a small strip in the middle of
/// the wide card, flanked by dead blurred bars, while the wide
/// backdrop art the items actually carry never reached the card
/// at full size. Build 95 (img-cw) — the confirmed fix, per type:
/// - live: the dedicated `LiveLogoArt` (round 11 — see below),
///   unchanged;
/// - movie/series with a real catalog backdrop: the backdrop
///   fills the card edge-to-edge (it is 16:9 art — filling is
///   its native shape, no bars, no crop loss). Callers resolve
///   it through `ArtworkURL.backdropURL` (TMDB original;
///   provider URLs as supplied);
/// - movie/series with ONLY a poster (or an episode still in
///   `imageURL`): the poster renders FULL-BLEED — aspect-FILL,
///   center-anchored, the same wide-card language Search's rich
///   rows use — over the round-10 blurred, darkened enlargement
///   of the SAME image filling the card behind it (visible
///   while the sharp layer loads or if it fails; both layers
///   issue the identical Nuke request, so the backdrop costs no
///   extra fetch or decode). No fitted strip, no dead bars.
///   A landscape episode still fills natively under the same
///   rule. The composition is clipped to the card's rounded
///   rect, so the scaled blur layer can never spill past the
///   card edge (the round-10 ZStack was unclipped).
/// The poster URL resolves through `ArtworkURL.posterURL`
/// (TMDB w780, up from the plain parser's w500) so the fill
/// crop — which consumes a 480-px-wide band of the poster at
/// this card's @3x decode — keeps real headroom; provider
/// posters pass through untouched. Decode stays `.shelf`:
/// 160×90 pt at the full device scale = 480×270 px, under the
/// profile's 640 px cap, exactly display pixels as before.
struct HistoryCardArt: View {
    let item: DBWatchHistory
    /// The catalog record's real backdrop, when the caller
    /// resolved one (see ContinueWatchingRow.backdropURL).
    var backdropURL: URL? = nil
    var width: CGFloat = 160
    var height: CGFloat = 90
    var cornerRadius: CGFloat = AppTheme.cornerRadius

    /// Live logos resolve through the plain parser, exactly as
    /// before — the poster/backdrop TMDB upgrades are for
    /// movie/series art only.
    private var logoURL: URL? {
        item.imageURL.flatMap { ArtworkURL.url(from: $0) }
    }

    private var posterURL: URL? {
        item.imageURL.flatMap { ArtworkURL.posterURL(from: $0) }
    }

    private var iconName: String {
        item.type == "series" ? "play.tv" : "film"
    }

    var body: some View {
        if item.type == "live" {
            LiveLogoArt(url: logoURL, width: width, height: height, cornerRadius: cornerRadius)
        } else if let backdropURL {
            CachedImage(
                url: backdropURL,
                width: width,
                height: height,
                cornerRadius: cornerRadius,
                contentMode: .fill,
                iconName: iconName,
                loadProfile: .shelf,
                title: item.title
            )
        } else {
            ZStack {
                CachedImage(
                    url: posterURL,
                    width: width,
                    height: height,
                    cornerRadius: cornerRadius,
                    contentMode: .fill,
                    iconName: iconName,
                    loadProfile: .shelf
                )
                .scaleEffect(1.15)
                .blur(radius: 18)
                .overlay(Color.black.opacity(0.45))

                CachedImage(
                    url: posterURL,
                    width: width,
                    height: height,
                    cornerRadius: cornerRadius,
                    contentMode: .fill,
                    iconName: iconName,
                    loadProfile: .shelf,
                    title: item.title
                )
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

/// Round 11 (owner, build 47): Continue Watching's live channel
/// logos got ONE dedicated treatment on every Continue Watching
/// surface (this row and `WatchHistoryListView`'s grid).
/// Build 95 (HEADERS, urgent cards-worker cross-note — the
/// owner's flagged defect): the round-11 treatment — a blurred,
/// darkened enlargement of the logo behind the same logo shown
/// aspect-FIT and inset — is REMOVED. It is the same
/// "cropped with empty blurred sides" treatment the owner
/// circled on the poster cards. The logo art now FILLS the
/// card frame edge-to-edge (`.fill`), exactly like every other
/// Continue Watching card: one art treatment for the whole row,
/// no blur, no inset, no bars. The composition is still clipped
/// to the card's rounded rect, so nothing can spill outside the
/// card bounds; with no logo URL, `CachedImage` renders its
/// standard placeholder at the same full frame.
struct LiveLogoArt: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = AppTheme.cornerRadius

    var body: some View {
        CachedImage(
            url: url,
            width: width,
            height: height,
            cornerRadius: cornerRadius,
            contentMode: .fill,
            iconName: "tv",
            loadProfile: .shelf
        )
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
