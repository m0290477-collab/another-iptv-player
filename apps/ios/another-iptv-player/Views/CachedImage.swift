import Foundation
import SwiftUI
import Nuke
import NukeUI
import UIKit

/// Remote channel-icon / poster URLs are often dead or TLS-broken; a
/// `URLSession.shared` storm floods the console via CFNetwork. It cannot
/// be silenced entirely, but per-host connection limits and timeouts cut
/// both the log volume and the latency.
enum IPTVRemoteImagePipeline {
    private static let installLock = NSLock()
    private static var didInstall = false

    /// Build 61 (B10, Q21): immediate memory trim when the user
    /// turns "Reduce effects" on mid-session (the install-time
    /// bounds in `installAsShared` cover the next launch).
    static func trimMemoryCache() {
        ImagePipeline.shared.cache.removeAll()
    }

    static func installAsShared() {
        installLock.lock()
        defer { installLock.unlock() }
        guard !didInstall else { return }
        didInstall = true

        let urlConf = DataLoader.defaultConfiguration
        // Round 15 (C10): per-host connections raised to 10 (spec range
        // 8-12) so poster grids fill in parallel instead of queueing.
        // Build 89 (item 7): raised to the top of that range (12) to
        // match the widened data-loading queue below — the queue, not
        // the session, was the narrower gate.
        urlConf.httpMaximumConnectionsPerHost = 12
        // Round 20 (R20-5): per-request timeout 10s → 5s. This loader
        // serves ONLY tile/poster art (small files); a poster that has
        // not started arriving within 5s is, for scrolling purposes,
        // dead — but at 10s each dead URL held one of the 10 per-host
        // connections hostage while visible cells queued behind it
        // (owner recording, build 54: placeholder fields lasting
        // seconds during fast scrolls). A failed load is not
        // negatively cached, so a slow-but-alive host still gets its
        // poster on the next appearance/retry. The 20s resource
        // timeout (whole-transfer bound) is unchanged.
        // Build 105 (owner's slow-connection report): the balance
        // shifts back to 10 s. Build 98's F2 note already documents
        // the 5 s timeout firing on HEALTHY URLs under queue
        // pressure, and on the owner's weak/LTE connection a slow
        // first byte past 5 s is routine — posters timed out,
        // entered the retry/memo path and read as "posters don't
        // open" even though the panel was alive. The hostage cost
        // round 20 feared is now bounded by mechanisms that did
        // not exist then: 12 connections/host, demote-on-disappear
        // for shelf/grid loads, keyed prefetch retraction, and the
        // failure memo keeping genuinely dead URLs off the wire.
        // The 20 s resource timeout still bounds the whole
        // transfer, so a dead host cannot hold a connection
        // indefinitely.
        urlConf.timeoutIntervalForRequest = 10
        urlConf.timeoutIntervalForResource = 20
        urlConf.waitsForConnectivity = false
        let loader = DataLoader(configuration: urlConf)

        // Cap the memory cache: left unbounded it can fill all of RAM.
        // Build 61 (B10, Q21): with "Reduce effects" on
        // (`appearance.reduceEffects`), the memory cache is
        // trimmed to a quarter of the normal bounds.
        //
        // Build 95 (img-cache audit): the bounds were re-checked
        // against build 94/95's larger requests (TMDB w780
        // posters, "original" backdrops, bigger iptv-org logos)
        // and are KEPT unchanged, on these numbers: the decode
        // caps in `downsamplePixelSize` — not the source file's
        // size — bound every cached bitmap (standard/shelf
        // 640 px, grid 768 px, high 2048 px). A worst-case .high
        // bitmap is 2048×2048×4 B ≈ 16 MB, a real hero (≤1680×2048
        // px after the cap) ≈ 14 MB, a grid poster ≤ 768×768×4 B
        // ≈ 2.4 MB and a typical phone grid poster (300×450 px)
        // ≈ 0.5 MB — so the 150 MB cost limit holds roughly ten
        // worst-case heroes or hundreds of scroll-cell posters,
        // and the decode queue (4-wide then; 6-wide since
        // build 105) bounds transient full-size
        // decodes of "original" sources to a handful at a time
        // (heroes are not scroll cells; they never decode in a
        // fast-scroll storm). `.storeAll` disk behaviour is
        // likewise unchanged: original + processed variants share
        // the one 300 MB DataCache cap below, so disk stays
        // bounded exactly as before — the processed variants just
        // make memory-evicted re-displays a small disk read
        // instead of a re-decode. Stability over cleverness: no
        // limit moved.
        let reduceEffects = UserDefaults.standard.bool(forKey: "appearance.reduceEffects")
        let memoryCache = ImageCache()
        memoryCache.costLimit = reduceEffects ? 40 * 1024 * 1024 : 150 * 1024 * 1024  // 150 MB
        // Build 99 (speed): the count ceiling binds long before
        // the byte ceiling on the Live tab, whose thousands of
        // channel logos decode to a few KB each — at 1,500 the
        // cache evicted logos the user was about to scroll back
        // to. 2,500 entries; the 150 MB cost limit above still
        // governs total memory exactly as before.
        memoryCache.countLimit = reduceEffects ? 400 : 2500

        // Round 15 (C10): explicit disk DataCache capped at ~300 MB
        // (previously Nuke's implicit default governed disk use).
        let dataCache = try? DataCache(name: "com.superx.images")
        dataCache?.sizeLimit = 300 * 1024 * 1024

        ImagePipeline.shared = ImagePipeline {
            $0.dataLoader = loader
            $0.imageCache = memoryCache
            $0.dataCache = dataCache
            // Round 15 (C11): the dead #available(iOS 15) guard is gone
            // — the deployment target is iOS 18.
            $0.isUsingPrepareForDisplay = true
            // Build 89 (items 7+8): Nuke 13's default task queues
            // serialize this pipeline — verified in the 13.0.1
            // sources (ImagePipeline+Configuration.swift): data
            // loading capped at 6 concurrent, image DECODING at 1,
            // processing at 2, decompressing at 2. On a cold Movies
            // open, hundreds of poster requests to the one panel
            // host funnelled through those queues: on-screen posters
            // waited behind speculative ones, every decode queued
            // single-file behind every other, and the wait blew the
            // loader's 5 s request timeout — the timeouts then fed
            // the failure memo and the tab showed title cards for
            // valid posters. The queues are priority-aware, so
            // widening them does not let the low-priority prefetcher
            // overtake render work; it only removes the artificial
            // serialization.
            $0.dataLoadingQueue.maxConcurrentOperationCount = 12
            // Build 105: decode width 4 → 6. The queues stay
            // priority-aware (render work preempts prefetch), and
            // every decode is of a size-capped bitmap (see
            // `downsamplePixelSize` — grid ≤ 768 px), so two extra
            // concurrent decodes cost a few MB of transient bitmap
            // memory while a Movies/Series grid burst fills
            // noticeably faster on the 6-core phones this app
            // targets. Processing/decompressing stay at 4 — the
            // resize stage was never the documented pinch.
            $0.imageDecodingQueue.maxConcurrentOperationCount = 6
            $0.imageProcessingQueue.maxConcurrentOperationCount = 4
            $0.imageDecompressingQueue.maxConcurrentOperationCount = 4
            // Build 89 (item 8): the default data-cache policy
            // (.storeOriginalData, same source) keeps only the
            // original bytes on disk, so after a memory-cache
            // eviction — or on the next launch — every poster paid
            // a full decode + resize of a multi-megapixel original
            // again. Storing the processed variants too (.storeAll)
            // makes re-display a disk read of the small resized
            // image; the 300 MB DataCache cap above still bounds
            // total disk use.
            $0.dataCachePolicy = .storeAll
        }
    }
}

/// Nuke `LazyImage` + pixel resize; use `grid` or `shelf` when scrolling lists/grids.
enum ImageLoadProfile: Equatable, Sendable {
    /// Single / header: light animation, request cancels on disappear.
    case standard
    /// Horizontal shelf: small decode, priority lowers — never
    /// cancels — on disappear (see body).
    case shelf
    /// Long grid / list: retina decode, cancels on disappear (C10).
    case grid
    /// Large images / backdrops: no (or very high) downsampling.
    case high
}

struct CachedImage: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    /// Round 14 (B9): the default is the shared card radius token so
    /// every poster matches without call sites passing a value.
    var cornerRadius: CGFloat = AppTheme.cornerRadius
    var contentMode: SwiftUI.ContentMode = .fit
    var iconName: String = "photo"
    var loadProfile: ImageLoadProfile = .standard
    /// Round 15 (C9): optional identity for the placeholder — when a
    /// title is supplied, the fallback is a surface gradient + the
    /// item's own title in the card font + the section symbol, instead
    /// of an anonymous icon. Call sites that pass nothing keep the
    /// icon-only placeholder.
    var title: String? = nil
    /// Round 19 (R19-2): optional failure hook — call sites that own
    /// a fallback image (e.g. the detail hero's poster) use it to
    /// swap invisibly when this load fails.
    var onLoadFailed: (() -> Void)? = nil

    /// Build 90 (F4, D1 RC1): visible-cell retry state. A failed
    /// load used to be terminal for as long as its cell stayed on
    /// screen: LazyImage sat in its error state, the failure memo
    /// blocked fresh appearances, and nothing ever re-issued the
    /// request — the poster came back only after an unrelated
    /// re-render or a scroll off-and-back, the exact "title cards
    /// first, real posters seconds later (or never)" signature in
    /// the owner's recordings. The state below drives a BOUNDED
    /// in-place retry while the cell remains visible: it is
    /// scheduled through the `.task(id:)` in `body`, which cancels
    /// the pending retry automatically when the cell disappears —
    /// a per-cell task tied to appear/disappear, no global
    /// polling, no timers.
    /// In-place retries already consumed this appearance (max 2).
    @State private var visibleRetriesUsed = 0
    /// Build 98 (F2): the one free timeout retry has been spent
    /// for this appearance (see the error branch below).
    @State private var timeoutRetryUsed = false
    /// Fire time of the pending retry; nil when none is armed.
    @State private var retryDeadline: Date? = nil
    /// Bumped when a retry fires; the LazyImage's `.id` rebuilds
    /// it so it issues a fresh load instead of sitting in error.
    @State private var loadGeneration = 0
    /// An in-place retry bypasses the failure memo: the memo
    /// governs fresh appearances (scroll re-appears must not
    /// hammer a dead host), while a cell the user is staring at
    /// retries on the short F4 schedule instead of waiting out
    /// the memo's 30/90/300 s ladder.
    @State private var bypassMemo = false

    var body: some View {
        Group {
            if let url, !bypassMemo, ArtworkFailureMemo.shared.isFailed(url) {
                // Build 81 (item 5b): this URL already failed in
                // this session — render the designed placeholder
                // immediately instead of re-issuing a doomed
                // request on every scroll reappearance (the
                // pipeline keeps no negative cache; see
                // ArtworkFailureMemo). After the memo's backoff
                // window (Build 89: 30 s for a first failure,
                // growing only on repeated failure) the URL is
                // retried normally.
                // Build 82 (items 1+4): the failure hook fires
                // here too — the load DID fail, and call sites
                // with a fallback image (the detail hero's
                // poster swap, the tab heroes) otherwise never
                // learn about a memo-hit failure and stay stuck
                // on the placeholder even though their fallback
                // art is sitting unused.
                placeholder(failed: true)
                    .onAppear {
                        onLoadFailed?()
                        // Build 90 (F4): a memo-blocked cell still
                        // recovers while it stays visible — arm one
                        // wake-up for the moment the memo's block
                        // lifts, then retry in place. The memo keeps
                        // governing scroll re-appears exactly as
                        // before; this only ends the "blocked for
                        // the whole viewing session" trap.
                        scheduleRetry(after: ArtworkFailureMemo.shared.remainingBlockDuration(for: url))
                    }
            } else if let url {
                // A custom `transaction` can trigger multiple LazyImageContext updates in the same frame; animation is handled by the parent `Group` instead.
                LazyImage(request: makeRequest(url: url)) { state in
                    if let image = state.image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                            .onAppear { ArtworkFailureMemo.shared.recordSuccess(url) }
                    } else if let loadError = state.error {
                        // Round 19 (R19-2): a failed image NEVER
                        // renders as a warning glyph — it falls back
                        // to the same invisible placeholder as the
                        // loading state (gradient + section symbol),
                        // and the call site is notified so it can
                        // swap in its own fallback art.
                        // Build 81 (item 5b): the failure is also
                        // memoized so the URL is not retried on
                        // every reappearance.
                        // Build 89 (item 7): a cancellation is NOT
                        // a failure — the .grid/.standard profiles
                        // cancel a load when its cell scrolls off,
                        // so fast scrolling must never poison the
                        // memo with URLs that were simply never
                        // given the chance to load. The failure
                        // hook still fires either way: from the
                        // call site's perspective this art did not
                        // arrive.
                        placeholder(failed: true)
                            .onAppear {
                                let cancelled = Self.isCancellation(loadError)
                                // Build 98 (F2): a FIRST timeout is
                                // not evidence the URL is dead —
                                // under fast-scroll queue pressure
                                // the pipeline's 5 s request timeout
                                // fires on healthy URLs, and build
                                // 97 wrote those into the failure
                                // memo's 30/90/300 s ladder, so
                                // settled cells kept showing the
                                // placeholder for half a minute.
                                // A first timeout now earns one
                                // immediate in-place retry (the
                                // memo-branch wake-up, which does
                                // not consume the visible-retry
                                // budget) BEFORE any memo write; a
                                // second failure of any kind records
                                // and retries on the normal ladder.
                                let timedOut = !cancelled && Self.isTimeout(loadError)
                                if timedOut && !timeoutRetryUsed {
                                    timeoutRetryUsed = true
                                    scheduleRetry(after: 1)
                                } else {
                                    if !cancelled {
                                        ArtworkFailureMemo.shared.recordFailure(url)
                                    }
                                    // Build 90 (F4): arm the bounded
                                    // visible retry (2 s, then 8 s —
                                    // see scheduleVisibleRetry). A
                                    // cancellation is never retried:
                                    // the cell is gone or going, and a
                                    // fresh appearance starts fresh.
                                    if !cancelled {
                                        scheduleVisibleRetry()
                                    }
                                }
                                onLoadFailed?()
                            }
                    } else {
                        placeholder(shimmering: true)
                    }
                }
                // Round 15 (C10): grid loads now cancel on disappear;
                // when the cell reappears LazyImage re-issues the same
                // request, which is the priority restore (Nuke resumes
                // from its caches, it does not restart cold). The SHELF
                // profile deliberately keeps the old no-cancel behavior:
                // the documented round-5-era bug was shelf cells whose
                // lowered-priority requests stuck and never loaded.
                //
                // Build 90 (F5c, D1 RC3): no-cancel had its own cost —
                // in a fast fling every shelf cell flashed past kept
                // its load running at full RENDER priority, filling
                // the pipeline's data/decode queues with off-screen
                // work while the settled cells queued behind it. The
                // shelf profile now DEMOTES on disappear instead:
                // `.lowerPriority` keeps the request alive (never a
                // cancel, so the round-5 stuck-request failure mode
                // is not reintroduced — that bug was requests ISSUED
                // at low priority, not requests demoted after running
                // at full priority while visible) but drops it out of
                // the render fast lane; NukeUI restores the priority
                // when the cell reappears. .standard/.grid keep
                // .cancel; .high (heroes/backdrops, not scroll cells)
                // keeps nil.
                // Build 99 (speed): .grid joins .shelf in demoting.
                // The see-all / genre grids are the owner's worst
                // placeholder flood (build-97/98 recordings): a
                // fling cancelled every grid load mid-flight, and
                // on scroll-back the cell re-issued into the 5 s
                // timeout/retry path instead of painting from a
                // finished demoted load. .standard keeps .cancel
                // (detail surfaces, not scroll cells).
                // The behaviour is spelled inline: naming the
                // nested type (`LazyImage.DisappearBehavior`)
                // in a property annotation fails — LazyImage is
                // generic and the reference needs its arguments
                // (Codemagic #89). In argument position the type
                // is inferred from the modifier itself.
                .onDisappear(loadProfile == .shelf || loadProfile == .grid ? .lowerPriority
                             : loadProfile == .high ? nil : .cancel)
                // Build 90 (F4): an in-place retry bumps
                // `loadGeneration`; the new identity rebuilds the
                // LazyImage so it issues a fresh load instead of
                // sitting in its error state.
                // Build 97 (owner's build-96 recording): the
                // identity also carries the URL. A grid cell
                // recycled onto a DIFFERENT item kept the old
                // item's rendered poster on screen while the new
                // one loaded — the recording shows one movie's
                // art sitting under another movie's title after
                // a genre switch. Keyed on the URL, a recycled
                // cell rebuilds its image view: the designed
                // placeholder shows until the RIGHT art lands —
                // never the wrong poster. Cached URLs reload
                // from Nuke's cache, so the rebuild is instant
                // for anything already fetched.
                .id("\(loadGeneration)|\(url.absoluteString)")
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                placeholder()
            }
        }
        .transaction { t in
            // Build 83 (item 5): the load crossfade now also
            // covers the `.high` profile — heroes and detail
            // backdrops fade in on load instead of snapping.
            // The list profiles (shelf/grid) stay instant on
            // purpose: implicit animations on recycled grid
            // cells read as flicker while scrolling, and the
            // speed law outranks the flourish there.
            if loadProfile == .standard || loadProfile == .high {
                t.animation = .easeIn(duration: 0.12)
            } else {
                t.animation = nil
            }
        }
        // Build 90 (F4): the visible-retry driver. `.task(id:)`
        // restarts when a retry is armed and is cancelled
        // automatically when the cell disappears, so a pending
        // retry can never fire into a recycled cell. When the
        // deadline passes, the retry bypasses the failure memo
        // and rebuilds the LazyImage (see `loadGeneration`).
        .task(id: retryDeadline) {
            guard let deadline = retryDeadline else { return }
            let wait = deadline.timeIntervalSinceNow
            if wait > 0 {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            retryDeadline = nil
            bypassMemo = true
            loadGeneration &+= 1
        }
        .onDisappear {
            // A fresh appearance starts a fresh bounded retry
            // budget; the memo alone governs what a re-appearing
            // cell may load, exactly as before build 90.
            retryDeadline = nil
            visibleRetriesUsed = 0
            timeoutRetryUsed = false
            bypassMemo = false
        }
        .onChange(of: url) { _, _ in
            // Cell reuse with a different item: the old item's
            // retry state must not leak into the new one.
            retryDeadline = nil
            visibleRetriesUsed = 0
            timeoutRetryUsed = false
            bypassMemo = false
        }
    }

    /// Build 90 (F4): arms the next in-place retry for a load
    /// that just failed while its cell is on screen. Bounded at
    /// two retries per appearance — after ~2 s, then ~8 s —
    /// deliberately SHORTER than the failure memo's 30/90/300 s
    /// ladder: the memo exists to stop scroll re-appears from
    /// hammering a dead host, while a cell the user is actively
    /// looking at should recover from a transient request storm
    /// within seconds (D1 RC1). The retry itself runs in the
    /// body's `.task(id:)`; this only records the deadline.
    private func scheduleVisibleRetry() {
        guard visibleRetriesUsed < 2 else { return }
        guard retryDeadline == nil else { return }
        let delay: TimeInterval = visibleRetriesUsed == 0 ? 2 : 8
        visibleRetriesUsed += 1
        retryDeadline = Date().addingTimeInterval(delay)
    }

    /// Build 90 (F4): arms the memo branch's one wake-up, fired
    /// when the failure memo's block for this URL lifts. Does not
    /// consume the visible-retry budget: if that load then fails,
    /// the error branch's own bounded retries apply.
    private func scheduleRetry(after delay: TimeInterval) {
        guard retryDeadline == nil else { return }
        retryDeadline = Date().addingTimeInterval(max(delay, 0))
    }

    private func makeRequest(url: URL) -> ImageRequest {
        Self.request(url: url, width: width, height: height, contentMode: contentMode, loadProfile: loadProfile)
    }

    /// Build 89 (item 7): true when a load error is really a
    /// cancellation — the pipeline's own `.cancelled` case, a
    /// Swift `CancellationError`, or a wrapped `URLError` with
    /// code `.cancelled` (the shape a DataLoader failure takes
    /// when its session task is cancelled). Cancellations are an
    /// artifact of scrolling, not of the URL, and are excluded
    /// from the failure memo.
    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let pipelineError = error as? ImagePipeline.Error {
            if case .cancelled = pipelineError { return true }
            if let underlying = pipelineError.dataLoadingError {
                return isCancellation(underlying)
            }
            return false
        }
        if let urlError = error as? URLError {
            return urlError.code == .cancelled
        }
        return false
    }

    /// Build 98 (F2): true when a load error is a request
    /// TIMEOUT — the same unwrapping as `isCancellation` (the
    /// pipeline wraps the session error in
    /// `ImagePipeline.Error.dataLoadingError`). A timeout under
    /// queue pressure says something about the queue, not the
    /// URL, so the error branch treats a first timeout
    /// differently from a real failure (404 / decode).
    private static func isTimeout(_ error: Error) -> Bool {
        if let pipelineError = error as? ImagePipeline.Error {
            if let underlying = pipelineError.dataLoadingError {
                return isTimeout(underlying)
            }
            return false
        }
        if let urlError = error as? URLError {
            return urlError.code == .timedOut
        }
        return false
    }

    /// The exact ImageRequest the render path uses. ListImagePrefetch
    /// uses it too — prefetch/render keys only match this way (see the
    /// Resize size+contentMode).
    static func request(
        url: URL,
        width: CGFloat,
        height: CGFloat,
        contentMode: SwiftUI.ContentMode,
        loadProfile: ImageLoadProfile
    ) -> ImageRequest {
        let target = downsamplePixelSize(width: width, height: height, loadProfile: loadProfile)
        let nukeMode: ImageProcessingOptions.ContentMode = (contentMode == .fill) ? .aspectFill : .aspectFit
        return ImageRequest(
            url: url,
            processors: [
                ImageProcessors.Resize(
                    size: target,
                    unit: .pixels,
                    contentMode: nukeMode,
                    crop: false,
                    upscale: false
                )
            ]
        )
    }

    private static func downsamplePixelSize(width: CGFloat, height: CGFloat, loadProfile: ImageLoadProfile) -> CGSize {
        // Round 5 (blur fix): the old code capped the decode at 2x for the
        // shelf/standard/grid profiles on the theory that "2x is visually
        // indistinguishable from 3x". On the owner's 3x phone it is NOT:
        // every tile/poster/logo was decoded at 2x its point size and then
        // upscaled 1.5x by the display — the blurry channel logos he
        // reported. Requests use the FULL device scale for every profile,
        // so a tile decodes at exactly its displayed pixel size.
        //
        // Round 7 (performance): the round-5 blanket caps (1024 for
        // everything, 2048 for .high) sat far above every real surface and
        // let oversized layouts (full-width iPad heroes, search cards)
        // decode far beyond display need. Caps are now per profile, tied
        // to the largest real surface each profile serves on a 3x phone:
        //   standard — rows/collage slots/small icons:      ≤ 512 px
        //   shelf    — shelf posters 100×150 pt → 300×450:  ≤ 640 px
        //   grid     — grid posters (iPad 200×300 pt @2x):  ≤ 768 px
        //   high     — hero/featured card ≤ 760 pt wide:    ≤ 1600 px
        // On the owner's phone every visible tile already requests below
        // its cap, so crispness is unchanged; the caps bind only where
        // the old blanket values allowed pure waste. The pipeline's
        // 150 MB / 1500-item memory cache remains the second bound.
        //
        // Build 89 (item 9): the .high cap rises 1600 → 2048. The
        // tallest phone hero (the poster-aspect carousel card,
        // ≈ 520 pt tall → 1560 px at 3x) sat within 3% of the old
        // cap, and any taller or wider variant — iPad heroes, a
        // full-width detail backdrop on a large phone in landscape
        // — crossed it and decoded BELOW display pixels, then
        // upscaled soft. 2048 px keeps every real hero surface at
        // full device pixels while staying a hard bound (a full
        // 2048×2048 decode is a 16 MB bitmap; the memory cache's
        // cost limit governs how many are alive at once). The
        // other profiles' caps were re-audited against their real
        // surfaces (shelf poster 450 px, grid poster 600 px,
        // channel logo 444 px, Continue Watching 480 px) and none
        // binds below display need, so they are unchanged.
        //
        // Build 94 (B6, sharpness lever 3): the caps were
        // re-verified once more against the CURRENT surfaces.
        // Shelf (640) clears the channel tile's 504 px logo width
        // and the 450 px shelf poster; grid (768) clears the
        // 600 px grid poster; high (2048) clears every hero. The
        // one near-bind was .standard: its 512 cap sits only 8 px
        // above the channel tile's 504 px-wide logo (168 pt × 3x)
        // on surfaces that render a logo through .standard — any
        // marginally wider standard surface would decode BELOW
        // display pixels and upscale soft. .standard therefore
        // rises 512 → 640, aligning with .shelf; every other cap
        // is unchanged, as are upscale:false and the full-device-
        // scale decode.
        let s = UIScreen.main.scale
        let cap: CGFloat
        switch loadProfile {
        case .standard: cap = 640
        case .shelf: cap = 640
        case .grid: cap = 768
        case .high: cap = 2048
        }
        return CGSize(
            width: min(ceil(width * s), cap),
            height: min(ceil(height * s), cap)
        )
    }

    /// Round 14 (B9) + Round 15 (C9): the dark elegant placeholder —
    /// a surface→elevated gradient on the video-surface token (never
    /// pure black, never the washed-out quaternary fill), the section
    /// symbol in a soft accent tint, and — when the call site supplied
    /// a title — the item's own title in the card font.
    /// Build 95 (W8): while a load is actually in flight
    /// (`shimmering`), the header profiles (.standard/.high) carry
    /// the ONE shared D4 shimmer sweep — the list profiles
    /// (.shelf/.grid) stay static on purpose, exactly like their
    /// crossfade exclusion above: a repeating sweep per recycled
    /// grid cell is scroll jank, and the speed law outranks the
    /// flourish there. Settled states never shimmer: a FAILED load
    /// renders the same designed placeholder with the symbol
    /// dimmed further (`failed`) — still no warning glyph, still
    /// invisible to the eye as an "error" (R19-2) — and the no-URL
    /// placeholder renders exactly as before.
    private func placeholder(shimmering: Bool = false, failed: Bool = false) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(
                    LinearGradient(
                        colors: [AppTheme.surface, AppTheme.elevated],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            VStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.system(size: min(width, height) * 0.24, weight: .light))
                    .foregroundStyle(AppTheme.accent.opacity(failed ? 0.26 : 0.45))
                if let title, !title.isEmpty, width >= 80, height >= 100 {
                    Text(title)
                        .font(AppTheme.fontCardTitle)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 8)
                }
            }
        }
        .frame(width: width, height: height)
        // Build 95 (W8): the in-flight shimmer sweep (see the type
        // note above) — clipped to the card shape so the sweep
        // never paints square corners past the radius.
        .shimmerSweep(active: shimmering && (loadProfile == .standard || loadProfile == .high))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(AppTheme.cardBorderColor, lineWidth: 1)
        )
    }

}

