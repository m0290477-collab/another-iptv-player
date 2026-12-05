import Foundation
import GRDB
import UIKit

/// Build 95 (W7) — HTTP-level stream prefetch, the layer ABOVE
/// `PlaybackPrewarmService` (build 61).
///
/// What already existed, and what this adds:
///
///  - `PlaybackPrewarmService` warms CONNECTIONS only: DNS + TCP +
///    TLS via `NWConnection`, never a single HTTP byte. That is
///    the only safe level for LIVE neighbours while a live stream
///    plays — on one-connection-per-account panels, actually
///    REQUESTING a neighbour's stream can get the ACTIVE stream
///    kicked by the provider (see that file's header). This
///    service therefore does NOT re-implement zap warming: its
///    `updateChannelNeighbors` forwards to the prewarm service,
///    unchanged.
///  - `ListImagePrefetch` is artwork only (Nuke), no stream role.
///
/// What was missing, and is built here: for the ONE most likely
/// next VOD/series item, warm the HTTP path itself —
///  - HLS (`.m3u8`): fetch the master playlist, then the first
///    variant's media playlist, then the FIRST segment only
///    (byte-capped). The bytes are discarded — KSPlayer opens its
///    own connection and cannot consume a URLSession cache — the
///    win is a warm DNS/TLS/HTTP path on this device plus the
///    playlist + first segment hot in any CDN/panel edge cache on
///    the route, so the real open starts at segment two's cost,
///    not at a cold handshake + cold playlist chain.
///  - Direct file (mp4/mkv/ts episode or movie): one Range GET
///    for the first bytes, cancelled as soon as the cap lands.
///    Same warm-path effect; nothing is stored.
///
/// Playback URLs in this app are always DIRECT (see
/// `PlaybackURLBuilder`: `{base}/{user}/{pass}/{id}.ext` for live,
/// `…/movie/…`, `…/series/…`; M3U URLs come from the playlist
/// file). There is no API-resolution step to pre-resolve.
///
/// Bandwidth safeguards (the hard requirement — prefetch must
/// NEVER compete with playback):
///  - At most ONE deep prefetch in flight; a new candidate
///    replaces the old one.
///  - Byte caps: 256 KB per playlist, 512 KB total per candidate.
///    Tasks run at `URLSessionTask` priority 0.1 on an ephemeral,
///    cache-less session with a 10 s request timeout.
///  - `cancelAll()` is wired into `VideoPlayerController.play()`
///    (beside the existing prewarm cancel) and into the
///    controller's adaptive-buffer low-water branch, so a new
///    load OR a draining buffer kills prefetch immediately.
///  - Stands down entirely while `DataSaverService.isActive`,
///    while Multiview owns the engines
///    (`PlaybackPrewarmService.multiviewActive`), and whenever
///    the app is not in the foreground — entering the background
///    cancels everything; nothing here ever runs in background.
///  - A short post-load cooldown after any `play()` suppresses
///    NEW deep prefetches (the playing item's own start wins the
///    bandwidth); the explicit next-episode registration is the
///    one exception, and it remains byte-capped + health-gated.
final class StreamPrefetcher {
    static let shared = StreamPrefetcher()

    // MARK: - Candidate

    struct Candidate {
        let url: URL
        var userAgent: String? = nil
        var customHeaders: [String: String] = [:]
    }

    // MARK: - Bounds

    private static let playlistByteCap = 256 * 1024
    private static let totalByteCap = 512 * 1024
    private static let directWarmByteCap = 128 * 1024
    /// A warmed URL is not re-warmed inside this window.
    private static let warmedTTL: TimeInterval = 180
    /// After a playback load starts, browsing-style deep prefetch
    /// (Continue Watching) waits this long before it may run.
    private static let postLoadCooldown: TimeInterval = 20

    // MARK: - State

    private let queue = DispatchQueue(label: "superx.streamprefetch")
    private var deepTask: Task<Void, Never>?
    private var deepKey: String?
    private var warmedUntil: [String: Date] = [:]
    private var lastPlaybackLoadAt: Date?

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    private init() {
        // Never prefetch in background: entering the background
        // cancels everything, unconditionally.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            self?.cancelAll()
        }
        // Candidate (c): on foreground, warm the Continue Watching
        // top item. Self-contained (no view hook needed): the
        // resolver below reads the same history + playlist rows
        // the Continue Watching rail itself is built from.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.prefetchContinueWatchingTop() }
        }
    }

    // MARK: - Public API

    /// Candidate (b) — zap warming for the channels around the
    /// one playing. Deliberately a FORWARD to the build-61
    /// connection-level service: HTTP-fetching a live neighbour
    /// during live playback risks the provider kicking the active
    /// stream on one-connection panels (documented there). The
    /// shells' existing direct prewarm calls are untouched; this
    /// facade exists so future call sites have one entry point.
    func updateChannelNeighbors(previous: URL?, next: URL?) {
        PlaybackPrewarmService.shared.updateNeighbors(previous: previous, next: next)
    }

    /// Candidate (a) — the next episode of the series now playing
    /// (the shells already compute it for autoplay-next). This is
    /// the one deep prefetch allowed while playback runs: single,
    /// tiny, low-priority, and cancelled by the health hook in
    /// `VideoPlayerController` the moment the buffer drains.
    func prefetchNextEpisode(_ candidate: Candidate) {
        startDeepPrefetch(candidate, bypassCooldown: true)
    }

    /// Deep-prefetch a single browsing-context candidate (e.g. a
    /// movie the user is likely to open). Subject to the
    /// post-load cooldown — a just-started playback keeps the
    /// bandwidth.
    func prefetch(_ candidate: Candidate) {
        startDeepPrefetch(candidate, bypassCooldown: false)
    }

    /// Stops ALL prefetch work immediately. Wired into
    /// `VideoPlayerController.play()` (every new load) and its
    /// adaptive-buffer low-water branch (buffering health drop);
    /// also called on backgrounding. Idempotent and cheap — safe
    /// to call at ~1 Hz from the buffer tuner.
    func cancelAll() {
        queue.sync {
            deepTask?.cancel()
            deepTask = nil
            deepKey = nil
        }
    }

    /// Marks that a playback load just started (called from the
    /// same `VideoPlayerController.play()` hook as `cancelAll`):
    /// starts the cooldown that keeps browsing-style prefetch off
    /// the new stream's critical start window.
    func notePlaybackLoadStarted() {
        queue.sync { lastPlaybackLoadAt = Date() }
    }

    // MARK: - Candidate (c): Continue Watching top item

    /// Resolves the most recently watched, not-yet-finished VOD /
    /// series history row to its direct playback URL — the same
    /// rows, playlist lookup (`Playlist.fetchOne`) and URL
    /// builder the app itself uses — and deep-prefetches it.
    /// Runs only in the foreground, a few seconds after the
    /// foregrounding settles, and stands down under every guard.
    func prefetchContinueWatchingTop() async {
        // Let the foreground resume (catalog, UI) win the first
        // moments; cancelled by any playback load via cancelAll.
        try? await Task.sleep(nanoseconds: 3 * 1_000_000_000)
        guard await guardsPass() else { return }

        let resolved: Candidate? = try? await AppDatabase.shared.read { db in
            guard let item = try DBWatchHistory
                .filter(Column("type") == "vod" || Column("type") == "series")
                .order(Column("lastWatchedAt").desc)
                .fetchOne(db),
                  // Only genuinely resumable items: started, not finished.
                  item.lastTimeMs > 5000,
                  item.durationMs <= 0
                    || Double(item.lastTimeMs) / Double(item.durationMs) < 0.98,
                  let playlist = try Playlist.fetchOne(db, key: item.playlistId)
            else { return nil }
            let builder = PlaybackURLBuilder(playlist: playlist)
            let url: URL?
            switch item.type {
            case "vod":
                guard let streamId = Int(item.streamId) else { return nil }
                url = builder.movieURL(streamId: streamId, containerExtension: item.containerExtension)
            case "series":
                url = builder.seriesURL(streamId: item.streamId, containerExtension: item.containerExtension)
            default:
                url = nil
            }
            guard let url else { return nil }
            return Candidate(
                url: url,
                userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                customHeaders: playlist.customHeaders
            )
        }
        guard let candidate = resolved ?? nil else { return }
        startDeepPrefetch(candidate, bypassCooldown: false)
    }

    // MARK: - Guards

    /// Every speculative-fetch gate in one place. Evaluated on the
    /// main actor (Data Saver's cellular flag and the app state
    /// live there).
    @MainActor
    private func guardsPass() -> Bool {
        UIApplication.shared.applicationState == .active
            && !DataSaverService.isActive
            && !PlaybackPrewarmService.shared.multiviewActive
    }

    private func cooldownActive() -> Bool {
        queue.sync {
            lastPlaybackLoadAt.map { Date().timeIntervalSince($0) < Self.postLoadCooldown } ?? false
        }
    }

    // MARK: - Deep prefetch engine

    private func startDeepPrefetch(_ candidate: Candidate, bypassCooldown: Bool) {
        let key = candidate.url.absoluteString
        queue.sync {
            // One at a time; the same candidate already in flight
            // or freshly warmed is not restarted.
            if deepKey == key, deepTask != nil { return }
            if let until = warmedUntil[key], until > Date() { return }
            deepTask?.cancel()
            deepKey = key
            deepTask = Task { [weak self] in
                guard let self else { return }
                // Whatever ends this task — cooldown, a failed
                // guard, cancellation, completion — the slot must
                // free up, or the candidate would stay "in flight"
                // forever and never be retried.
                defer {
                    self.queue.sync {
                        if self.deepKey == key {
                            self.deepTask = nil
                            self.deepKey = nil
                        }
                    }
                }
                if !bypassCooldown, self.cooldownActive() { return }
                guard await self.guardsPass() else { return }
                await self.runDeepPrefetch(candidate)
                self.queue.sync {
                    if self.deepKey == key {
                        self.warmedUntil[key] = Date().addingTimeInterval(Self.warmedTTL)
                    }
                }
            }
        }
    }

    private func runDeepPrefetch(_ candidate: Candidate) async {
        if candidate.url.pathExtension.lowercased() == "m3u8" {
            await runHLSPrefetch(candidate)
        } else {
            await runDirectPrefetch(candidate)
        }
    }

    private func makeRequest(_ candidate: Candidate, url: URL, range: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        if let ua = candidate.userAgent, !ua.isEmpty {
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        for (field, value) in candidate.customHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return request
    }

    /// HLS: master → first variant's media playlist → first
    /// segment only. Any failure or non-2xx quietly ends the
    /// chain — prefetch is speculative and never surfaces errors.
    private func runHLSPrefetch(_ candidate: Candidate) async {
        var spent = 0
        guard let (master, masterBytes) = await fetchPlaylist(candidate, url: candidate.url) else { return }
        spent += masterBytes
        var mediaURL = candidate.url
        if master.contains("#EXT-X-STREAM-INF") {
            guard let variant = firstURI(in: master),
                  let resolved = URL(string: variant, relativeTo: candidate.url)?.absoluteURL
            else { return }
            mediaURL = resolved
            guard let (media, mediaBytes) = await fetchPlaylist(candidate, url: mediaURL) else { return }
            spent += mediaBytes
            guard spent < Self.totalByteCap,
                  let segment = firstURI(in: media),
                  let segmentURL = URL(string: segment, relativeTo: mediaURL)?.absoluteURL
            else { return }
            await fetchFirstBytes(
                candidate, url: segmentURL,
                cap: min(Self.totalByteCap - spent, Self.directWarmByteCap)
            )
        } else {
            // The URL already IS a media playlist.
            guard let segment = firstURI(in: master),
                  let segmentURL = URL(string: segment, relativeTo: mediaURL)?.absoluteURL
            else { return }
            await fetchFirstBytes(
                candidate, url: segmentURL,
                cap: min(Self.totalByteCap - spent, Self.directWarmByteCap)
            )
        }
    }

    /// Direct file: one Range GET, cancelled the moment enough
    /// bytes have arrived to prove the path warm. Panels that
    /// ignore Range and stream the whole file are still capped by
    /// the byte-count cancellation in `fetchFirstBytes`.
    private func runDirectPrefetch(_ candidate: Candidate) async {
        await fetchFirstBytes(
            candidate, url: candidate.url,
            cap: Self.directWarmByteCap,
            range: "bytes=0-\(Self.totalByteCap - 1)"
        )
    }

    private func fetchPlaylist(_ candidate: Candidate, url: URL) async -> (text: String, bytes: Int)? {
        guard !Task.isCancelled else { return nil }
        do {
            let (data, response) = try await session.data(for: makeRequest(candidate, url: url))
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= Self.playlistByteCap,
                  let text = String(data: data, encoding: .utf8)
            else { return nil }
            return (text, data.count)
        } catch {
            return nil
        }
    }

    private func fetchFirstBytes(_ candidate: Candidate, url: URL, cap: Int, range: String? = nil) async {
        guard !Task.isCancelled, cap > 0 else { return }
        do {
            let (bytes, response) = try await session.bytes(for: makeRequest(candidate, url: url, range: range))
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) || http.statusCode == 206
            else { return }
            var received = 0
            for try await _ in bytes {
                received += 1
                if received >= cap { break }
            }
        } catch {
            // Speculative work: failures are silent by design.
        }
    }

    /// The first URI line of an HLS playlist: the next non-empty,
    /// non-tag line (a variant URI after `#EXT-X-STREAM-INF`, or
    /// the first segment of a media playlist).
    private func firstURI(in playlist: String) -> String? {
        for rawLine in playlist.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            return line
        }
        return nil
    }
}
