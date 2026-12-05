import AVFoundation
import Combine
import Foundation
import KSPlayer
import MediaPlayer
import SwiftUI
import UIKit
import os

struct TrackMenuOption: Identifiable, Hashable {
  let id: Int
  let title: String
  let detail: String?
  let langCode: String?
  /// mpv `track-list/N/external`: external file track added via `sub-add`.
  let isExternal: Bool
  /// The title is not real metadata; it is derived from the index (like "Part 2"). It should NOT be SAVED
  /// as a preference — it would select an unrelated segment at the same position in the next video.
  let isSyntheticTitle: Bool

  init(id: Int, title: String, detail: String? = nil, langCode: String? = nil, isExternal: Bool = false, isSyntheticTitle: Bool = false) {
    self.id = id
    self.title = title
    self.detail = detail
    self.langCode = langCode
    self.isExternal = isExternal
    self.isSyntheticTitle = isSyntheticTitle
  }
}

enum VideoPlayerState: Int {
  case idle = 0
  case loading = 1
  case buffering = 2
  case playing = 3
  case paused = 4
  case stopped = 5
  case ended = 6
  case error = 7
}

/// The three aspect presentations the player cycles through. Named fixed ratios
/// (16:9/4:3/16:10) were removed: they only ever pillar/letter-boxed the source at
/// its natural ratio inside a forced frame — indistinguishable from Fit for most
/// content and misleading. Fit / Fill / Center covers the real intents (respect the
/// source, crop-to-fill the screen, or map 1:1) — same set AVPlayer/Infuse expose.
enum VideoAspectMode: String, CaseIterable {
  /// Aspect-fit: source shown at its natural ratio, letter/pillar-boxed to fit the screen.
  case fit
  /// Zoom-to-fill: source scaled to cover the whole screen at its natural ratio; overflow cropped.
  case fill
  /// 1:1 pixel mapping (downscaled only if it doesn't fit).
  case center

  var iconName: String {
    switch self {
    case .fit: return "rectangle.arrowtriangle.2.inward"
    case .fill: return "rectangle.arrowtriangle.2.outward"
    case .center: return "square.dashed"
    }
  }

  /// Build 96 (l10n): the mode titles go through the same
  /// localization keys the Settings picker already used
  /// (`player.aspect_fit` / `player.aspect_fill`, plus the new
  /// `player.aspect_center`) — the hardcoded "Fit"/"Fill"/"1:1"
  /// literals rendered English in every app language.
  var titleKey: String {
    switch self {
    case .fit: return "player.aspect_fit"
    case .fill: return "player.aspect_fill"
    case .center: return "player.aspect_center"
    }
  }

  var title: String { L(titleKey) }

  var accessibilityLabel: String {
    L("player.aspect_ratio_format", title)
  }
}

/// `PlayerView` köprüsü: `KSPlayerEngine` + Now Playing / uzaktan kumanda.
final class VideoPlayerController: ObservableObject {
  /// SwiftUI may construct the incoming player before the outgoing player's
  /// `onDisappear` runs. Weak process-level registration lets the new controller
  /// see and claim an active AirPlay owner during that overlap window.
  private final class WeakControllerReference {
    weak var value: VideoPlayerController?
    init(_ value: VideoPlayerController) { self.value = value }
  }

  private static var activeControllerReferences: [WeakControllerReference] = []

  private static func register(_ controller: VideoPlayerController) {
    activeControllerReferences.removeAll { $0.value == nil }
    activeControllerReferences.append(WeakControllerReference(controller))
  }

  private static func unregister(_ controller: VideoPlayerController) {
    activeControllerReferences.removeAll { $0.value == nil || $0.value === controller }
  }

  private static func engagedCastController() -> CastController? {
    activeControllerReferences.removeAll { $0.value == nil }
    return activeControllerReferences.lazy
      .compactMap(\.value)
      .filter { !$0.isTornDown }
      .compactMap(\.castController)
      .first { $0.isEngaged }
  }

  private static func hasNativeExternalPlayback(excluding controller: VideoPlayerController) -> Bool {
    activeControllerReferences.removeAll { $0.value == nil }
    return activeControllerReferences.lazy
      .compactMap(\.value)
      .contains { other in
        other !== controller && !other.isTornDown
          && (other.engine.isExternalPlaybackActive
              || other.isAirPlayPlaybackActive)
      }
  }

  /// AVAudioSession is process-wide while VideoPlayerController is screen-scoped.
  /// A newly opened player claims a newer lease so an older controller's delayed
  /// teardown cannot deactivate the session underneath current playback.
  nonisolated private static let audioSessionLeaseLock = NSLock()
  nonisolated(unsafe) private static var audioSessionLeaseSerial: UInt64 = 0
  nonisolated(unsafe) private static var currentAudioSessionLease: UInt64?

  nonisolated private static func claimAudioSessionLease() -> (token: UInt64, previous: UInt64?) {
    audioSessionLeaseLock.lock()
    defer { audioSessionLeaseLock.unlock() }
    let previous = currentAudioSessionLease
    audioSessionLeaseSerial &+= 1
    currentAudioSessionLease = audioSessionLeaseSerial
    return (audioSessionLeaseSerial, previous)
  }

  nonisolated private static func rollBackAudioSessionLease(
    _ token: UInt64, previous: UInt64?
  ) {
    audioSessionLeaseLock.lock()
    defer { audioSessionLeaseLock.unlock() }
    if currentAudioSessionLease == token {
      currentAudioSessionLease = previous
    }
  }

  nonisolated private static func deactivateAudioSessionIfCurrent(_ token: UInt64) {
    audioSessionLeaseLock.lock()
    defer { audioSessionLeaseLock.unlock() }
    guard currentAudioSessionLease == token else { return }
    currentAudioSessionLease = nil
    try? AVAudioSession.sharedInstance().setActive(
      false, options: .notifyOthersOnDeactivation
    )
  }

  private let log = Logger(
    // Round 16 (R9): fallback names this app's own bundle id
    // (was the upstream project's name; never executes in the
    // shipped app, where the bundle identifier is always present).
    subsystem: Bundle.main.bundleIdentifier ?? "com.irqus.superx",
    category: "VideoPlayer"
  )

  let engine: KSPlayerEngine
  /// AirPlay cast orchestrator. While a cast session is active the engine is fully stopped;
  /// presentation and transport flow through this object.
  let castController: CastController?
  private let castOwnerToken = UUID()

  @Published var state: VideoPlayerState = .idle
  @Published var isPlaying: Bool = false
  @Published var isSeekable: Bool = false
  @Published var position: Float = 0
  @Published var durationMs: Int64 = 0
  @Published var timeMs: Int64 = 0
  @Published var bufferingProgress: Float = 0
  @Published var rate: Float = 1.0
  @Published var videoWidth: Int = 0
  @Published var videoHeight: Int = 0
  @Published var streamFPS: Double = 0
  @Published var renderFPS: Double = 0
  @Published var videoBitrate: Double = 0
  @Published var droppedFrameCount: Int64 = 0
  @Published var delayedFrameCount: Int64 = 0
  @Published var cacheBufferingState: Double = 0
  @Published var cacheDurationSeconds: Double = 0
  @Published var cacheAheadSeconds: Double = 0
  @Published var avSyncSeconds: Double = 0
  @Published var networkSpeedBps: Double = 0
  @Published var hwdecCurrent: String = ""
  @Published var videoCodecName: String = ""
  @Published var seekLatencyMs: Int = -1
  /// Network / loading error (a reflection of `KSPlayerEngine.playbackFailureMessage`).
  @Published var playbackFailureMessage: String?

  /// Build 64 (A3-iii): true while a FRESH presentation's load is
  /// spending the reconnect ladder. PlayerView shows a visible
  /// "Reconnecting…" state for it instead of a silent spinner.
  /// Only fresh presentations raise it — same-item reconnects of
  /// an established session keep the build 61/63 invisible
  /// behavior, and it is never raised during established playback
  /// (the owner's silence-during-playback rule).
  @Published private(set) var isRetryingConnection = false

  @Published var videoTracks: [TrackMenuOption] = []
  @Published var audioTracks: [TrackMenuOption] = []
  @Published var subtitleTracks: [TrackMenuOption] = [TrackMenuOption(id: -1, title: L("player.subtitle_off"))]
  @Published var currentVideoTrackId: Int = -1
  @Published var currentAudioTrackId: Int = -1
  @Published var currentSubtitleTrackId: Int = -1

  @Published var isPiPActive: Bool = false
  /// True only on the KSPlayer/AVPlayer path: real AirPlay external playback is possible.
  @Published private(set) var isAirPlayVideoCapable: Bool = false
  /// For the debug overlay: the active audio codec (AirPlay candidacy diagnosis).
  @Published private(set) var audioCodecName: String = ""
  /// On the FFmpeg path: the AirPlay button first prepares the remux, then opens the system picker.
  @Published private(set) var needsAirPlayPreparation: Bool = false
  /// Cast oturumu sunumda: transport/scrubber cast'e akar, track menüsü pasif.
  @Published private(set) var isCastPresenting: Bool = false
  /// The video is currently playing on the AirPlay target (native external or remux cast);
  /// the "Playing on AirPlay" placeholder is shown on the local surface.
  @Published private(set) var isAirPlayPlaybackActive: Bool = false
  @Published var aspectMode: VideoAspectMode = .fit
  /// Live broadcast flag: updated via `setPlaybackPresentation`. The PiP sample buffer
  /// delegate reads this value to hide the skip controls (mpv duration may return 0 for live).
  @Published var isLiveStream: Bool = false

  /// System screen brightness (0…1). External changes such as Control Center are updated via `brightnessDidChange`.
  @Published private(set) var screenBrightness: CGFloat

  var hdrAvailable: Bool = false

  private struct PendingLoadRequest {
    let url: URL
    let startSeconds: TimeInterval?
    let isLiveStream: Bool
    let userAgent: String?
    /// Build 94 (compat, gap 1): the channel's referrer, carried
    /// with the UA along the same path so reconnect/stall retries
    /// keep it. Applied as the `Referer` header in
    /// `tryFlushPendingLoad` via the custom-headers channel.
    let referrer: String?
    /// Build 61 (FA, F-2/G2): the active playlist's custom headers,
    /// carried with the UA so reconnect/stall retries keep them.
    let customHeaders: [String: String]
  }

  private var pendingLoadRequest: PendingLoadRequest?
  /// The last `play(url:)` request — AirPlay preparation and cast handover build content from here.
  private var currentLoadRequest: PendingLoadRequest?
  private var isTornDown = false
  private var audioSessionActivated = false
  private var audioSessionLease: UInt64?
  /// System brightness before the app's first in-player adjustment; restored on teardown
  /// so leaving the player never strands the whole device at the in-video level.
  private var brightnessToRestore: CGFloat?
  private var playbackPresentation: PlaybackPresentation?
  private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []
  private var seriesEpisodeOnPrevious: (() -> Void)?
  private var seriesEpisodeOnNext: (() -> Void)?
  /// To re-apply the enabled state when the remote commands are rebuilt.
  private var episodeNavCanPrevious = false
  private var episodeNavCanNext = false
  private var episodeNavSwapSkip = true
  private var cancellables = Set<AnyCancellable>()

  private var nowPlayingArtwork: UIImage?
  /// Round 15 (C11): the artwork fetch is an async task, not a
  /// completion-handler data task.
  private var artworkFetchTask: Task<Void, Never>?
  private var artworkFetchURL: URL?
  private var seekRequestStartedAt: Date?
  private var seekSourceTimeMs: Int64?
  /// When the first `isPlaybackEstablished` event arrives after `play`, the saved track preferences are applied.
  private var pendingPreferredTrackSelection = false
  // === Build 61 (B9, P2): auto-reconnect. ===
  // Round 20 restored build 33's exactly-one silent retry for a
  // recoverable failure; the build-61 SPEC's P2 explicitly
  // supersedes that for this update: a recoverable failure — or a
  // mid-stream stall (see the stall watchdog below) — is retried
  // with backoff, up to 3 attempts, before the failure is allowed
  // to reach the existing failure banner. NO new UI is involved:
  // while a retry is pending or in flight, the failure message is
  // simply not published yet. Reset on every explicit `play(url:)`
  // and on every successful establishment.
  // === Build 95 (W6): the 3-attempt / ~12 s ladder above is
  // superseded — flaky IPTV panels routinely hiccup for 10–30 s,
  // so giving up at ~12 s surfaced an error for streams that were
  // about to come back. The ladder is now kind-aware (see
  // `reconnectAttemptLimit` / `reconnectDelay` below): LIVE gets
  // many more attempts over minutes (a live channel coming back
  // matters; there is no position to lose), VOD gets a long
  // ladder too and resumes at the last known position. The
  // budget is NO longer reset on establishment / first frame —
  // a stream that flaps (plays 2 s, drops, plays 2 s, drops)
  // would otherwise earn a fresh budget on every flap and never
  // reach the honest final failure. The budget resets only on an
  // explicit `play(url:)` or after SUSTAINED healthy playback
  // (`healthyPlaybackRequired` seconds established, unbuffered,
  // unpaused, with real playhead progress — see
  // `resetReconnectBudgetIfPlaybackIsHealthy`). ===
  private var autoReconnectAttempts = 0
  /// Build 95 (W6): bumped by every explicit `play(url:)` and by
  /// `teardown()`. A scheduled reconnect captures the generation
  /// (and URL) it was scheduled for and no-ops if either moved
  /// on, so a pending retry can never resurrect a stream the
  /// user already switched away from or stopped — even in the
  /// race where the work item had already started when the
  /// cancel landed.
  private var loadGeneration = 0
  /// Build 95 (W6): when the current establishment began and the
  /// playhead position at that moment; the sustained-health
  /// check compares against both. Nil while not established.
  private var healthyPlaybackSince: Date?
  private var healthyPlaybackBaselinePosition: TimeInterval = 0
  /// Build 95 (W6): seconds of sustained healthy playback after
  /// which the reconnect budget is earned back.
  private static let healthyPlaybackRequired: TimeInterval = 30
  /// Build 95 (W6): the freshest VOD resume position for the
  /// current load, refreshed on every engine change while
  /// playback is established. The failure path used to read
  /// `engine.position` at scheduling time and fall back to the
  /// ORIGINAL `startSeconds` — but a retry load that fails
  /// before establishing has already reset `engine.position`
  /// to 0, so attempt 2+ silently rewound to wherever the user
  /// first started the load from. This stored position survives
  /// those failed retry loads (they never go through `play()`).
  private var lastKnownPlaybackPosition: TimeInterval?
  /// Build 63 (item 16): true when the CURRENT load directly
  /// replaced a just-stopped stream — either it superseded a
  /// previous load on this controller (zap / next episode) or this
  /// controller was created within seconds of another player's
  /// teardown (close one title, open another). On a
  /// connection-limited panel the previous slot frees a beat AFTER
  /// the old stream stops, so the replacement open can be refused
  /// (HTTP 403/451) or reset (open-stage failure) inside that
  /// window. Both classes are TERMINAL for a cold open (round 14:
  /// retrying a genuinely dead stream only delays the real
  /// message), but a replacement load gets the same bounded
  /// reconnect ladder as a transient failure.
  private var currentLoadMayRetryRefusal = false
  /// Build 64 (A3-iii): whether the CURRENT load is the first load
  /// of a fresh presentation (marked by PlayerView via
  /// `markNextLoadAsFreshPresentation`). On the preserved
  /// controller, `currentLoadMayRetryRefusal` arms from a mere
  /// prior request or a teardown < 20 s ago — in build 63 that
  /// made a FIRST user-initiated load of a new item silently
  /// absorb a refusal for ~12 s of ladder before the honest
  /// banner. The ladder still runs for fresh loads (the
  /// slot-release race is real there too), but the fresh flag
  /// drives the visible `isRetryingConnection` state while it
  /// does, so the wait is never silent.
  private var currentLoadIsFreshPresentation = false
  private var nextLoadIsFreshPresentation = false

  /// Marks the next `play()` call as the first load of a fresh
  /// presentation. One-shot: consumed by that load.
  func markNextLoadAsFreshPresentation() {
    nextLoadIsFreshPresentation = true
  }

  /// When any controller last tore down (stamped in `teardown()`).
  private static var lastTeardownAt: Date?
  private var pendingReconnectWorkItem: DispatchWorkItem?
  /// Build 95 (W6): base backoff ladder (seconds), capped
  /// exponential with jitter applied in `reconnectDelay`. The
  /// last entry repeats for any further attempts, so LIVE's
  /// longer ladder keeps a steady 30 s cadence instead of
  /// backing off into minutes-long silence.
  private static let reconnectBackoffs: [TimeInterval] = [1, 2, 4, 8, 15, 25, 30]
  /// Build 95 (W6): attempt ceilings per content kind. LIVE:
  /// delays sum to ~4 min of retrying (plus each attempt's own
  /// load time) before the existing final-failure banner is
  /// allowed through. VOD: ~2 min; the resume position makes a
  /// long ladder safe, but a dead title should still surface.
  /// NOTE for the stall-watchdog owner (W8): the watchdog's
  /// guard references this symbol as the shared ceiling — it is
  /// now the LIVE ceiling; per-kind limits live in
  /// `reconnectAttemptLimit(isLive:)`.
  private static let maxReconnectAttempts = 12
  private static let maxVODReconnectAttempts = 8
  /// Build 95 (W6): a provider REFUSAL (HTTP 4xx) is a hard
  /// error — failing fast is correct. The one exception is the
  /// build-63 replacement slot-release race, and even that gets
  /// only this short sub-ladder, not the full transient ladder:
  /// a genuinely dead/expired account must not burn minutes of
  /// retries on every zap.
  private static let maxRefusalReconnectAttempts = 3

  /// Build 95 (W6): how many reconnect attempts the current
  /// failure class may spend. `refusalOnly` = the failure is not
  /// engine-recoverable and is being retried solely under the
  /// replacement-load refusal exception.
  private static func reconnectAttemptLimit(isLive: Bool, refusalOnly: Bool) -> Int {
    if refusalOnly { return maxRefusalReconnectAttempts }
    return isLive ? maxReconnectAttempts : maxVODReconnectAttempts
  }

  /// Build 95 (W6): capped exponential backoff with jitter
  /// (±20 %, floored at 0.5 s). Jitter matters when a panel
  /// drops many clients at once — without it every client
  /// retries in lockstep and re-hammers the recovering server.
  private static func reconnectDelay(forAttempt attempt: Int) -> TimeInterval {
    let base = reconnectBackoffs[min(attempt, reconnectBackoffs.count - 1)]
    return max(0.5, base * Double.random(in: 0.8...1.2))
  }

  /// Build 95 (W6): the position a reconnect of the current
  /// load must resume from. LIVE always rejoins at the live
  /// edge (nil) — the old code passed the playhead position as
  /// `startSeconds` for live too, which could park the reload
  /// in a DVR window or fail outright on panels without one.
  /// VOD prefers the live engine position, then the stored
  /// last-known position, then the load's original start.
  private func reconnectResumePosition(for request: PendingLoadRequest) -> TimeInterval? {
    if request.isLiveStream { return nil }
    if engine.isPlaybackEstablished, engine.position > 0.5 {
      return engine.position
    }
    if let stored = lastKnownPlaybackPosition, stored > 0.5 {
      return stored
    }
    return request.startSeconds
  }
  /// Stall watchdog (Build 95, W8): a self-rescheduling sampler,
  /// not a single 20 s fuse. While an established, unpaused stream
  /// is eligible it ticks every `stallSampleInterval` seconds and
  /// tracks the last moment the playhead meaningfully advanced.
  /// A stall is declared only when the playhead is frozen AND the
  /// cushion ahead of it is empty (or the engine itself reports
  /// buffering): tier 1 at `stallNudgeDelay` seconds frozen is a
  /// silent engine nudge (live: seek to the live edge when the
  /// player has fallen behind it; otherwise a `play()` re-kick);
  /// tier 2 at `stallReconnectDelay` seconds frozen spends one
  /// reconnect attempt through W6's ladder (reload via
  /// `reconnectResumePosition(for:)`, which rejoins live at the
  /// live edge). No UI is involved at either tier — the existing
  /// buffering indicator is the only visual, per the owner's
  /// silence-during-playback rule.
  private var stallWatchdogWorkItem: DispatchWorkItem?
  private static let stallSampleInterval: TimeInterval = 2
  private static let stallNudgeDelay: TimeInterval = 5
  private static let stallReconnectDelay: TimeInterval = 10
  /// Playhead movement (seconds) that counts as "advancing".
  private static let stallAdvanceEpsilon: TimeInterval = 0.5
  /// Buffered-ahead below this (seconds) counts as empty.
  private static let stallBufferEmptyThreshold: TimeInterval = 1
  /// Playhead position at the last observed advance.
  private var stallReferencePosition: TimeInterval = 0
  /// Wall-clock time of the last observed playhead advance.
  private var stallLastAdvanceAt: Date?
  /// True once tier 1 has fired for the current freeze episode;
  /// reset when the playhead advances again.
  private var stallNudgeSpentForEpisode = false
  /// PiP state at the last sample; a toggle resets the freeze
  /// clock so the transition itself can never look like a stall.
  private var stallWasPiPActive = false
  /// Build 61 (B9, Q10): the current load's final failure has
  /// been recorded into `ChannelHealthStore` (once per load).
  private var healthFailureRecordedForCurrentLoad = false
  /// Build 61 (B9, E6): wall-clock stamp of the current `play`
  /// request; the first-frame edge turns it into a TTFF sample.
  private var loadRequestedAt: Date?
  private var ttffRecordedForCurrentLoad = false
  private var lastEngineFirstFrame = false
  /// Build 61 (B9, P3 + E2): adaptive buffer state. The base
  /// values are the ones `KSPlayerEngine.makeOptions` applied
  /// from the user's item-7 buffer setting for THIS load — the
  /// tuner only ever moves `preferredForwardBufferDuration`
  /// between the fast-start floor and that base, never above it.
  private var bufferBaseForward: TimeInterval?
  private var bufferRampFloor: TimeInterval = 1
  private var lastBufferHealthCheckAt: Date?
  private var lastBufferAheadSeconds: Double = 0
  /// Build 95 (W3): tuner hysteresis / recovery state. Reset in
  /// the tuner's first-sight branch (per load), not in `play()`,
  /// so the per-load reset stays inside the tuner region.
  /// `bufferLowStreak` counts consecutive 1 s checks with the
  /// cushion nearly empty — a gradual down-step needs 2, so a
  /// single noisy dip changes nothing. `bufferHealthyStreak`
  /// counts consecutive healthy checks — a non-recovery up-step
  /// needs 2, so the ramp cannot ping-pong around one sample.
  private var bufferLowStreak = 0
  private var bufferHealthyStreak = 0
  /// Latched by any stall / low-cushion event; while latched the
  /// up-ramp jumps straight to the cushion the stream has
  /// already proven it can deliver (fast rebuild to base), and
  /// it clears only when the value is back at the base.
  private var bufferRecovering = false

  /// Imported external subtitles (`ImportedSubtitleStore`): the content key comes from
  /// PlayerView; once playback is established the stored files are re-added to mpv.
  @Published private(set) var importedSubtitleFiles: [URL] = []
  private var importedSubtitleContentKey: String?

  init() {
    engine = KSPlayerEngine()
    castController = CastController.takeCrossScreenHandoff()
      ?? Self.engagedCastController()
      ?? CastController()
    screenBrightness = UIScreen.main.brightness
    wireEngine()
    wireCastController()
    Self.register(self)
  }

  deinit {
    teardown()
  }

  /// The last seen engine states for edge detection (`changePublisher` publishes in batches).
  private var lastEngineIsReady = false
  private var lastEngineEstablished = false

  private func wireEngine() {
    // The DispatchQueue scheduler always schedules async; even if objectWillChange fires BEFORE
    // the change, the values are already updated by the time the sink runs.
    engine.changePublisher
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in
        self?.handleEngineChange()
      }
      .store(in: &cancellables)

    NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        // The file-mandated `if current != new` guard: @Published fires objectWillChange even for the same
        // value, needlessly invalidating PlayerView throughout a drag.
        // invalidate ediyordu.
        let b = UIScreen.main.brightness
        if self.screenBrightness != b { self.screenBrightness = b }
      }
      .store(in: &cancellables)

    // Phone call / Siri / alarm: iOS deactivates our session and mpv's audio output
    // stops. Without this observer the player stays silent until fully reopened.
    NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] note in
        self?.handleAudioSessionInterruption(note)
      }
      .store(in: &cancellables)

    // Headphone removal / Bluetooth disconnect: platform convention (AVPlayer behavior)
    // is to pause playback — otherwise the audio suddenly continues from the speaker.
    // This rule does NOT apply while cast is active: playback is on the TV, AirPlay route decisions belong
    // to CastController (two observers contradicting each other was a field finding).
    NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] note in
        guard let self,
              let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: reasonRaw) == .oldDeviceUnavailable,
              self.isPlaying,
              self.castController?.isEngaged != true
        else { return }
        self.engine.pause()
      }
      .store(in: &cancellables)
  }

  private func wireCastController() {
    guard let cast = castController else { return }
    cast.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in
        self?.handleEngineChange()
      }
      .store(in: &cancellables)
    cast.attachOwner(
      token: castOwnerToken,
      stopDirectPlayback: { [weak self] in
      guard let self else { return }
      self.engine.stopPlayback()
      // KSPlayerLayer.deinit deletes ALL remote-command targets with removeTarget(nil);
      // deletes; the lock screen controls are rebuilt after every layer teardown.
      self.reinstallRemoteCommands()
      },
      resumeDirectPlayback: { [weak self] content, at in
      guard let self, !self.isTornDown else { return }
      self.play(
        url: content.url,
        startSeconds: content.isLive || at < 2 ? nil : at,
        isLiveStream: content.isLive,
        userAgent: content.userAgent,
        referrer: content.referrer,
        // Build 96 (headers, F3): the cast engagement's content
        // now carries the playlist's custom headers (F2) — hand
        // them back to direct playback, or the resumed session
        // (and its reconnect retries, which rebuild from this
        // load request) ran header-less on gated panels.
        customHeaders: content.customHeaders
      )
      },
      onTimeTick: { [weak self] seconds in
        self?.engine.updateSubtitleCue(at: seconds)
      }
    )
    // A controller taken from the cross-screen handoff is already presenting;
    // publish that state immediately instead of waiting for its next time tick.
    handleEngineChange()
  }

  private func handleEngineChange() {
    let established = engine.isPlaybackEstablished
    if established != lastEngineEstablished {
      lastEngineEstablished = established
      // Round 20 (R20-4): build 33 does nothing extra on
      // establishment here — the round-14 startup-cap disarm and
      // the round-18 retry re-arm are removed with their machinery.
      if established, pendingPreferredTrackSelection {
        pendingPreferredTrackSelection = false
        // If an imported subtitle is selected, the global subtitle preference must not override it.
        let importedSelected = restoreImportedSubtitles()
        updateTracks(applyPreferences: true, skipSubtitleSelection: importedSelected)
      }
      if established {
        // === Build 61 (B9): a successful start records the Q10
        // success (which clears the channel's consecutive-failure
        // streak). ===
        // === Build 95 (W6): the reconnect budget is NOT reset
        // here any more — establishment / first frame is exactly
        // when a flapping stream looks healthiest. The health
        // clock starts here instead; the budget is earned back
        // only by `resetReconnectBudgetIfPlaybackIsHealthy`
        // after sustained progress. The refusal exception is
        // still cleared: it exists for the slot-release window
        // of THIS open, which establishment proves is over. ===
        healthyPlaybackSince = Date()
        healthyPlaybackBaselinePosition = engine.position
        currentLoadMayRetryRefusal = false
        if isRetryingConnection { isRetryingConnection = false }
        cancelPendingReconnect()
        cancelStallWatchdog()
        if let key = importedSubtitleContentKey {
          ChannelHealthStore.shared.recordSuccess(for: key)
        }
      } else {
        healthyPlaybackSince = nil
      }
    }
    // === Build 95 (W6): keep the VOD resume position fresh and
    // check whether the reconnect budget has been earned back.
    // Runs on every engine change while established, so the
    // stored position tracks the playhead even between the
    // failure-path reads. ===
    if established, !engine.isPaused {
      if currentLoadRequest?.isLiveStream != true, engine.position > 0.5 {
        lastKnownPlaybackPosition = engine.position
      }
      resetReconnectBudgetIfPlaybackIsHealthy()
    }
    // === Build 61 (B9, E6): time-to-first-frame sample ===
    let firstFrame = engine.hasRenderedFirstFrame
    if firstFrame != lastEngineFirstFrame {
      lastEngineFirstFrame = firstFrame
      if firstFrame, !ttffRecordedForCurrentLoad, let started = loadRequestedAt {
        ttffRecordedForCurrentLoad = true
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        TTFFLog.record(milliseconds: ms, isLive: currentLoadRequest?.isLiveStream ?? false)
      }
    }
    let ready = engine.isReady
    if ready != lastEngineIsReady {
      lastEngineIsReady = ready
      if ready { tryFlushPendingLoad() }
    }
    let castPresenting = castController?.isPresenting ?? false
    // === Build 61 (B9, P2): auto-reconnect with backoff. ===
    // A recoverable failure (timeout / host unreachable / HTTP
    // 5xx) spends one reconnect attempt after a backoff delay —
    // up to `maxReconnectAttempts` — before the failure is
    // published to the existing banner. While a reconnect is
    // pending, the failure stays unpublished (the return below),
    // so the user sees the loading state, never a flashing error.
    // A fresh KSPlayerLayer is built by tryFlushPendingLoad, which
    // also reinstalls the remote commands the previous layer's
    // deinit wiped.
    // === Build 95 (W6): the attempt ceiling and delay now come
    // from `reconnectAttemptLimit` / `reconnectDelay` (LIVE vs
    // VOD vs refusal-only), and the resume position from
    // `reconnectResumePosition` (stored last-known position —
    // a retry that fails before establishing no longer rewinds
    // the NEXT retry to the original start). The engine already
    // classifies failures app-side (KSPlayerEngine.playbackFailure):
    // `playbackFailureIsRecoverable` is true only for timeout /
    // host-unreachable / HTTP 5xx, and HTTP 4xx arrives as
    // `playbackFailureIsProviderRefusal` with recoverable=false —
    // so hard errors fail fast below, exactly as before, except
    // for the bounded replacement-load refusal exception. ===
    if !castPresenting,
       engine.playbackFailureMessage != nil,
       let request = currentLoadRequest {
      // Build 63 (item 16): a replacement load may also spend the
      // ladder on a provider refusal / open failure (see
      // currentLoadMayRetryRefusal) — the panel-slot-release race.
      let refusalRetry = currentLoadMayRetryRefusal
        && (engine.playbackFailureIsProviderRefusal || engine.playbackFailureIsOpenFailure)
      // Build 95 (W6): refusal-only retries (not independently
      // recoverable) get the short sub-ladder, not the full one.
      let refusalOnly = refusalRetry && !engine.playbackFailureIsRecoverable
      let attemptLimit = Self.reconnectAttemptLimit(
        isLive: request.isLiveStream, refusalOnly: refusalOnly
      )
      if engine.playbackFailureIsRecoverable || refusalRetry,
         autoReconnectAttempts < attemptLimit,
         pendingReconnectWorkItem == nil {
        let delay = Self.reconnectDelay(forAttempt: autoReconnectAttempts)
        autoReconnectAttempts += 1
        log.info("Auto-reconnect attempt \(self.autoReconnectAttempts)/\(attemptLimit) in \(delay)s after recoverable failure")
        // Resume from the last known position, not the original
        // startSeconds — otherwise a mid-stream retry silently
        // rewinds to wherever the user started this load from.
        let resumeAt = reconnectResumePosition(for: request)
        if let resumeAt { lastKnownPlaybackPosition = resumeAt }
        // Build 95 (W6): capture the load generation + URL so
        // the fired item can prove it still belongs to the load
        // the user is watching (see `loadGeneration`).
        let scheduledGeneration = loadGeneration
        let item = DispatchWorkItem { [weak self] in
          guard let self, !self.isTornDown else { return }
          self.pendingReconnectWorkItem = nil
          guard self.loadGeneration == scheduledGeneration,
                self.currentLoadRequest?.url == request.url,
                self.castController?.isPresenting != true,
                self.castController?.isEngaged != true
          else { return }
          self.pendingLoadRequest = PendingLoadRequest(
            url: request.url,
            startSeconds: resumeAt,
            isLiveStream: request.isLiveStream,
            userAgent: request.userAgent,
            referrer: request.referrer,
            customHeaders: request.customHeaders
          )
          self.tryFlushPendingLoad()
        }
        pendingReconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        // Build 64 (A3-iii): on a fresh presentation the ladder
        // wait is VISIBLE, not a silent spinner.
        if currentLoadIsFreshPresentation, !isRetryingConnection {
          isRetryingConnection = true
        }
        return
      }
      if pendingReconnectWorkItem != nil {
        // A reconnect is already scheduled: keep the failure
        // unpublished until it has had its chance.
        if currentLoadIsFreshPresentation, !isRetryingConnection {
          isRetryingConnection = true
        }
        return
      }
      // The failure is final for this load (never recoverable, or
      // the reconnect budget is exhausted): record it once for
      // Q10 dead-channel marking, then let the message flow to
      // the pristine banner below — unchanged.
      if isRetryingConnection { isRetryingConnection = false }
      recordHealthFailureIfNeeded()
    }
    // === Build 61 (B9, P2) / Build 95 (W8): stall watchdog
    // arming. Eligibility no longer requires `isBuffering`:
    // a frozen playhead with an empty cushion is a stall even
    // when the engine never raises its buffering flag, and the
    // sampler (not this publisher) decides. Paused (user or
    // system), completed, cast-presenting and not-yet-established
    // states are never eligible — see the guard list in
    // `stallWatchdogTick()`. ===
    if !castPresenting, engine.isPlaybackEstablished, !engine.isPaused, !engine.isCompleted {
      armStallWatchdogIfNeeded()
    } else {
      cancelStallWatchdog()
    }
    let failure = castPresenting ? nil : engine.playbackFailureMessage
    if failure == nil, isRetryingConnection { isRetryingConnection = false }
    if playbackFailureMessage != failure { playbackFailureMessage = failure }
    let ks = engine
    if isPiPActive != ks.isPiPActive { isPiPActive = ks.isPiPActive }
    if audioCodecName != ks.audioCodecName { audioCodecName = ks.audioCodecName }
    // Remux candidacy: the FFmpeg path + compatible codecs.
    let remuxCandidate = ks.isFFmpegBackendActive
      && !ks.videoCodecName.isEmpty
      && RemuxHLSWriter.isCompatible(
        videoFourCC: ks.videoCodecName,
        audioFourCC: ks.audioCodecName.isEmpty ? nil : ks.audioCodecName
      )
    let capable = castPresenting || ks.isAirPlayVideoCapable || remuxCandidate
    if isAirPlayVideoCapable != capable { isAirPlayVideoCapable = capable }
    let needsPrep = !castPresenting && !ks.isAirPlayVideoCapable && remuxCandidate
    if needsAirPlayPreparation != needsPrep { needsAirPlayPreparation = needsPrep }
    let airPlayActive = castPresenting
      ? (castController?.isExternalPlaybackActive ?? false)
      : ks.isExternalPlaybackActive
    if isAirPlayPlaybackActive != airPlayActive { isAirPlayPlaybackActive = airPlayActive }
    if isCastPresenting != castPresenting { isCastPresenting = castPresenting }
    syncFromEngine()
    updateAdaptiveBuffer()
  }

  // MARK: - Build 61 (B9): reconnect, health, adaptive buffer

  private func cancelPendingReconnect() {
    pendingReconnectWorkItem?.cancel()
    pendingReconnectWorkItem = nil
  }

  /// Build 95 (W6): earn the reconnect budget back only after
  /// SUSTAINED healthy playback: established for at least
  /// `healthyPlaybackRequired` seconds, not buffering, not
  /// paused, and the playhead has genuinely advanced (≥ 10 s of
  /// progress — a stream looping the same buffered seconds does
  /// not count). Called on engine changes while established;
  /// cheap early-outs keep it near-free on the tick path.
  private func resetReconnectBudgetIfPlaybackIsHealthy() {
    guard autoReconnectAttempts > 0,
          let since = healthyPlaybackSince,
          Date().timeIntervalSince(since) >= Self.healthyPlaybackRequired,
          engine.isPlaybackEstablished,
          !engine.isBuffering,
          !engine.isPaused,
          engine.position >= healthyPlaybackBaselinePosition + 10
    else { return }
    autoReconnectAttempts = 0
    healthyPlaybackSince = Date()
    healthyPlaybackBaselinePosition = engine.position
  }

  private func cancelStallWatchdog() {
    stallWatchdogWorkItem?.cancel()
    stallWatchdogWorkItem = nil
    stallLastAdvanceAt = nil
    stallNudgeSpentForEpisode = false
  }

  /// Build 95 (W8): start the stall sampler for the current load
  /// if it is not already running. The sampler owns its own
  /// rescheduling; `handleEngineChange` only starts/stops it as
  /// eligibility flips, so engine-publish flicker (the old code
  /// cancelled and re-armed a fresh 20 s fuse on every buffering
  /// edge) can no longer postpone detection indefinitely.
  private func armStallWatchdogIfNeeded() {
    guard stallWatchdogWorkItem == nil,
          currentLoadRequest != nil,
          pendingReconnectWorkItem == nil,
          engine.playbackFailureMessage == nil
    else { return }
    stallReferencePosition = engine.position
    stallLastAdvanceAt = Date()
    stallNudgeSpentForEpisode = false
    stallWasPiPActive = engine.isPiPActive
    scheduleStallSample()
  }

  private func scheduleStallSample() {
    let item = DispatchWorkItem { [weak self] in
      guard let self, !self.isTornDown else { return }
      self.stallWatchdogWorkItem = nil
      self.stallWatchdogTick()
    }
    stallWatchdogWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.stallSampleInterval, execute: item)
  }

  /// One sampler tick. False-positive discipline — a tick NEVER
  /// counts time toward a stall while any of these hold, and the
  /// freeze clock is reset (not just paused) across them:
  /// (1) user/system pause (`engine.isPaused` — route-change and
  ///     interruption pauses land here too): episode ends, the
  ///     arming block in `handleEngineChange` restarts sampling
  ///     on resume;
  /// (2) playback completed (`engine.isCompleted`): episode ends;
  /// (3) cast presenting: episode ends (arming already excludes);
  /// (4) a reconnect is already pending or a failure is already
  ///     published: W6's ladder owns recovery — episode ends;
  /// (5) app backgrounded/inactive WITHOUT PiP: video decode may
  ///     be legitimately suspended — clock reset, keep sampling;
  /// (6) PiP state toggled since the last sample: the transition
  ///     can freeze the playhead briefly — clock reset;
  /// (7) a seek was requested within the last 5 s
  ///     (`seekRequestStartedAt`, the same window
  ///     `updateSeekLatencyIfNeeded` uses): clock reset.
  /// Stable PiP playback IS sampled: PiP is real playback and a
  /// frozen PiP window is a real stall.
  private func stallWatchdogTick() {
    guard currentLoadRequest != nil,
          engine.isPlaybackEstablished,
          !engine.isPaused,
          !engine.isCompleted,
          castController?.isPresenting != true,
          pendingReconnectWorkItem == nil,
          engine.playbackFailureMessage == nil
    else { return }
    let now = Date()
    if engine.isPiPActive != stallWasPiPActive {
      stallWasPiPActive = engine.isPiPActive
      resetStallFreezeClock(at: now)
      scheduleStallSample()
      return
    }
    if UIApplication.shared.applicationState != .active, !engine.isPiPActive {
      resetStallFreezeClock(at: now)
      scheduleStallSample()
      return
    }
    if let seekStart = seekRequestStartedAt, now.timeIntervalSince(seekStart) < 5 {
      resetStallFreezeClock(at: now)
      scheduleStallSample()
      return
    }
    let position = engine.position
    if position - stallReferencePosition >= Self.stallAdvanceEpsilon {
      stallReferencePosition = position
      stallLastAdvanceAt = now
      stallNudgeSpentForEpisode = false
    }
    guard let lastAdvance = stallLastAdvanceAt else {
      resetStallFreezeClock(at: now)
      scheduleStallSample()
      return
    }
    let frozenFor = now.timeIntervalSince(lastAdvance)
    // The stall definition: frozen playhead AND nothing left to
    // play — the engine's own buffering flag, or a buffered-ahead
    // cushion (timeline end minus playhead, the same span
    // `cacheAheadSeconds` publishes) under the empty threshold.
    let ahead = max(engine.bufferTimelineEnd - position, 0)
    guard engine.isBuffering || ahead < Self.stallBufferEmptyThreshold else {
      scheduleStallSample()
      return
    }
    if frozenFor >= Self.stallReconnectDelay, stallNudgeSpentForEpisode {
      spendStallReconnect()
      return
    }
    if frozenFor >= Self.stallNudgeDelay, !stallNudgeSpentForEpisode {
      stallNudgeSpentForEpisode = true
      performStallNudge()
    }
    scheduleStallSample()
  }

  private func resetStallFreezeClock(at now: Date) {
    stallReferencePosition = engine.position
    stallLastAdvanceAt = now
    stallNudgeSpentForEpisode = false
  }

  /// Tier 1 (silent): re-kick the engine with levers that already
  /// exist. Live streams are usually stalled because they fell
  /// too far behind the edge, so a seekable live player first
  /// jumps to near the live edge (the buffered timeline end,
  /// keeping a 2 s cushion); everything else gets a `play()`
  /// re-call, which restarts a starved KSPlayer layer without a
  /// reload. The seek goes through `markSeekRequestStart()` so
  /// the sampler's own seek guard covers the jump. Buffer-floor
  /// changes are W3's tuner domain and are deliberately NOT
  /// touched here — `updateAdaptiveBuffer` already lowers
  /// `preferredForwardBufferDuration` toward its floor while the
  /// cushion is empty.
  private func performStallNudge() {
    guard let request = currentLoadRequest else { return }
    log.info("Stall watchdog: tier-1 nudge after \(Self.stallNudgeDelay)s without progress")
    if request.isLiveStream, engine.isSeekable {
      let edge = engine.bufferTimelineEnd
      if edge > engine.position + 10 {
        markSeekRequestStart()
        engine.seek(to: max(edge - 2, 0))
        return
      }
    }
    engine.play()
  }

  /// Tier 2 (silent): the nudge did not revive the stream within
  /// `stallReconnectDelay - stallNudgeDelay` seconds, so spend
  /// one attempt from the shared reconnect budget and reload
  /// through the same pending-load path W6's ladder uses; the
  /// resume position comes from W6's `reconnectResumePosition`
  /// (live rejoins at the live edge, VOD resumes in place). When
  /// the budget is already exhausted the stall is final for this
  /// load: record it into `ChannelHealthStore` once per load
  /// (the same flag the hard-failure path uses, so a load can
  /// never be double-counted) and stop sampling.
  private func spendStallReconnect() {
    guard let request = currentLoadRequest else { return }
    // Build 95 (coordinator): the stall path spends from the SAME
    // per-content budget as the failure ladder (live 12 / VOD 8
    // via `reconnectAttemptLimit`), not the live ceiling for both.
    guard autoReconnectAttempts < Self.reconnectAttemptLimit(isLive: request.isLiveStream, refusalOnly: false) else {
      log.info("Stall watchdog: reconnect budget exhausted — recording stall as health failure")
      recordHealthFailureIfNeeded()
      cancelStallWatchdog()
      return
    }
    autoReconnectAttempts += 1
    log.info("Stall watchdog: tier-2 reconnect attempt \(self.autoReconnectAttempts) after \(Self.stallReconnectDelay)s without progress")
    cancelStallWatchdog()
    pendingLoadRequest = PendingLoadRequest(
      url: request.url,
      startSeconds: reconnectResumePosition(for: request),
      isLiveStream: request.isLiveStream,
      userAgent: request.userAgent,
      referrer: request.referrer,
      customHeaders: request.customHeaders
    )
    tryFlushPendingLoad()
  }

  /// Q10: record the current load's final failure, once, for
  /// live content only (dead-CHANNEL marking — VOD/series
  /// failures are not channel health).
  private func recordHealthFailureIfNeeded() {
    guard !healthFailureRecordedForCurrentLoad,
          currentLoadRequest?.isLiveStream == true,
          let key = importedSubtitleContentKey
    else { return }
    healthFailureRecordedForCurrentLoad = true
    ChannelHealthStore.shared.recordFailure(for: key)
  }

  /// P3 + E2: adaptive buffer over the retained `KSOptions`.
  ///
  /// KSPlayerLayer keeps the very `KSOptions` instance the load
  /// was built with, and both engines read
  /// `preferredForwardBufferDuration` LIVE: KSAVPlayer sinks it
  /// onto `AVPlayerItem.preferredForwardBufferDuration`
  /// (KSAVPlayer.swift), and KSMEPlayer's `playable()` gate
  /// compares buffered time against it on every capacity check
  /// (KSOptions.swift). Mutating it here is therefore a real,
  /// mid-playback adjustment on both paths — no engine fork.
  ///
  /// E2 fast start: on first sight of a load's options, the
  /// forward buffer drops to the fast-start floor (1 s, or the
  /// base itself when the user's base is lower), so the playable
  /// gate opens as early as the stream allows.
  /// P3 ramp/adaptation: about once a second, the tuner reads
  /// the buffer-ahead trend — the cushion ahead of the playhead
  /// only grows when delivered throughput outpaces playback, so
  /// its trend IS the throughput signal available at this level.
  /// The value NEVER exceeds the base `KSPlayerEngine` applied
  /// from the user's item-7 setting — the manual choice is the
  /// ceiling, always.
  ///
  /// Build 95 (W3) retune — the build-61 ramp stepped ±1 s per
  /// 1 s check and the up-step was gated on `ahead >= current
  /// + 2`, so after a dip the cushion took at least (base −
  /// floor) healthy seconds to rebuild — and never rebuilt at
  /// all when throughput was only marginal, because `ahead`
  /// hovered at the gate. The down-step was just as slow: from
  /// a VOD "high" base of 6 s it took 5 s of empty cushion to
  /// reach the floor, delaying every rebuffer recovery. Now:
  /// • Emergency drop: an actual stall (engine buffering with
  ///   ≤ 0.5 s ahead) drops straight to the effective floor in
  ///   ONE step, bypassing the 1 s cadence — the playable gate
  ///   reopens as soon as the stream can deliver the floor, so
  ///   playback resumes BEFORE the 20 s controller stall
  ///   watchdog (W8) spends a reconnect and well inside the
  ///   engine's 12 s load-timeout watchdog, which only fires
  ///   for streams that never establish and is untouched here.
  ///   The tuner never raises the value while buffering, so it
  ///   cannot fight either watchdog.
  /// • Fast rebuild: any stall / low-cushion check latches
  ///   `bufferRecovering`; while latched, a healthy check jumps
  ///   straight to the cushion already proven (`ahead − 1`),
  ///   capped at the base — a VOD stream whose ahead snaps back
  ///   to 10 s+ is back at base in ONE check, not five.
  /// • Gradual otherwise: a non-recovery up-step needs 2
  ///   consecutive healthy checks and steps +1 s (live) /
  ///   +2 s (VOD); a down-step needs 2 consecutive low checks
  ///   and steps −1 s. The deadband (up needs `ahead >=
  ///   current + 2`, down needs `ahead < 1`) plus the streaks
  ///   stop single-sample noise from oscillating the value.
  /// • Live vs VOD: live steps up more cautiously (+1) —
  ///   live ahead arrives in whole segments, is noisier, and
  ///   cushion past the base is pure latency; VOD steps +2 and
  ///   its recovery jump is the main win, since the file ahead
  ///   is fully fetchable.
  /// • While paused the ahead trend is not a throughput signal
  ///   (the engine pre-buffers toward maxBufferDuration), so
  ///   the tuner samples but never steps.
  private func updateAdaptiveBuffer() {
    guard let options = engine.layer?.options else { return }
    if bufferBaseForward == nil {
      let base = options.preferredForwardBufferDuration
      bufferBaseForward = base
      bufferRampFloor = min(1, base)
      if options.preferredForwardBufferDuration > bufferRampFloor {
        options.preferredForwardBufferDuration = bufferRampFloor
      }
      lastBufferAheadSeconds = 0
      lastBufferHealthCheckAt = Date()
      bufferLowStreak = 0
      bufferHealthyStreak = 0
      bufferRecovering = false
      return
    }
    guard let base = bufferBaseForward else { return }
    let ahead = cacheAheadSeconds
    let current = options.preferredForwardBufferDuration
    let effectiveFloor = bufferEffectiveFloor(base: base)
    // Emergency stall drop (see header): one step to the floor,
    // no cadence wait. Idempotent — once at the floor the
    // condition no longer holds.
    if engine.isBuffering, ahead <= 0.5, current > effectiveFloor {
      options.preferredForwardBufferDuration = effectiveFloor
      bufferRecovering = true
      bufferLowStreak = 0
      bufferHealthyStreak = 0
      lastBufferAheadSeconds = ahead
      return
    }
    let now = Date()
    if let last = lastBufferHealthCheckAt, now.timeIntervalSince(last) < 1 { return }
    lastBufferHealthCheckAt = now
    let draining = ahead < lastBufferAheadSeconds - 0.25
    lastBufferAheadSeconds = ahead
    if engine.isBuffering || ahead < 1 { bufferRecovering = true }
    // Build 95 (W7): buffering, or a nearly empty cushion, means
    // playback health has dropped — speculative stream prefetch
    // stands down until a future candidate is registered
    // (idempotent, ~1 Hz at most; see StreamPrefetcher).
    if engine.isBuffering || ahead < 1 { StreamPrefetcher.shared.cancelAll() }
    if engine.isPaused { return }
    let healthy = ahead >= current + 2 && !draining && !engine.isBuffering
    if ahead < 1 {
      bufferLowStreak += 1
      bufferHealthyStreak = 0
    } else if healthy {
      bufferHealthyStreak += 1
      bufferLowStreak = 0
    } else {
      bufferLowStreak = 0
      bufferHealthyStreak = 0
    }
    // Bitrate-floor catch-up: raise a below-floor value to the
    // effective floor only once the cushion already proves it,
    // so the higher gate can never stall playback by itself.
    if current < effectiveFloor, ahead >= effectiveFloor, !engine.isBuffering {
      options.preferredForwardBufferDuration = effectiveFloor
      bufferHealthyStreak = 0
      return
    }
    if healthy, current < base {
      let isLive = currentLoadRequest?.isLiveStream ?? isLiveStream
      var stepped = false
      if bufferRecovering {
        // `healthy` guarantees ahead >= current + 2, so the
        // proven cushion (ahead − 1) is always above current.
        options.preferredForwardBufferDuration = min(base, ahead - 1)
        stepped = true
      } else if bufferHealthyStreak >= 2 {
        let step: TimeInterval = isLive ? 1 : 2
        options.preferredForwardBufferDuration = min(base, current + step)
        stepped = true
      }
      if stepped {
        bufferHealthyStreak = 0
        if options.preferredForwardBufferDuration >= base {
          bufferRecovering = false
        }
      }
      return
    }
    // Gradual down-step: 2 consecutive low checks, −1 s, never
    // below the effective floor.
    if ahead < 1, current > effectiveFloor, bufferLowStreak >= 2 {
      options.preferredForwardBufferDuration = max(effectiveFloor, current - 1)
      bufferLowStreak = 0
    }
  }

  /// Build 95 (W3): the 1 s fast-start floor is not a safe
  /// floor for every stream — at high bitrates a 1 s cushion
  /// is megabytes that must arrive before the playable gate
  /// opens, and any jitter empties it. When the engine reports
  /// a high video bitrate (`videoBitrate` is in bps — the unit
  /// PlayerView's formatBitrate divides by 1e6), the floor
  /// rises: ≥ 15 Mbps → 3 s, ≥ 6 Mbps → 2 s. It is clamped to
  /// the base, so the user's base stays the hard ceiling: a
  /// "low" preference on a 4K stream disables the ramp rather
  /// than overriding the user. While the bitrate is unknown
  /// (0 at load start) the floor stays at the fast-start 1 s.
  private func bufferEffectiveFloor(base: TimeInterval) -> TimeInterval {
    var floor = bufferRampFloor
    if videoBitrate >= 15_000_000 {
      floor = max(floor, 3)
    } else if videoBitrate >= 6_000_000 {
      floor = max(floor, 2)
    }
    return min(floor, base)
  }

  private func handleAudioSessionInterruption(_ note: Notification) {
    guard let info = note.userInfo,
          let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: typeValue)
    else { return }
    switch type {
    case .began:
      // The session is already deactivated by the system; clear the flag so the
      // next setupAudioSession() call is not short-circuited.
      audioSessionActivated = false
      if isPlaying { routedPause() }
    case .ended:
      let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
      setupAudioSession()
      if options.contains(.shouldResume), !isTornDown {
        routedPlay()
      }
    @unknown default:
      break
    }
  }

  // MARK: - Transport routing (engine ↔ cast)

  /// Cast oturumu sunumdayken transport cast player'a, aksi halde motora gider.
  private var castPresentingNow: Bool { castController?.isPresenting ?? false }

  private func routedPlay() {
    if let cast = castController, cast.isPresenting {
      cast.play()
    } else {
      engine.play()
    }
  }

  private func routedPause() {
    if let cast = castController, cast.isPresenting {
      cast.pause()
    } else {
      engine.pause()
    }
  }

  /// Absolute (source-time) seek; the remote control and the scrubber pass through here.
  func seekAbsolute(to seconds: TimeInterval) {
    markSeekRequestStart()
    if let cast = castController, cast.isPresenting {
      cast.seek(toSource: seconds)
    } else {
      engine.seek(to: seconds)
    }
  }

  /// Presentation source: cast while a cast session is active, otherwise the engine. The single key point —
  /// all @Published mappings below are fed from this snapshot.
  private struct PresentationSnapshot {
    var position: TimeInterval
    var duration: TimeInterval
    var isPaused: Bool
    var isBuffering: Bool
    var isCompleted: Bool
    var isSeekable: Bool
    var isEstablished: Bool
    var isReady: Bool
    var failureMessage: String?
    var rate: Double
  }

  private func presentationSnapshot() -> PresentationSnapshot {
    if let cast = castController, cast.isPresenting {
      return PresentationSnapshot(
        position: cast.position,
        duration: cast.duration,
        isPaused: cast.isPaused,
        isBuffering: cast.isBuffering,
        isCompleted: cast.isCompleted,
        isSeekable: cast.isSeekable,
        isEstablished: cast.isPlaybackEstablished,
        isReady: true,
        failureMessage: nil,
        rate: Double(rate)
      )
    }
    return PresentationSnapshot(
      position: engine.position,
      duration: engine.duration,
      isPaused: engine.isPaused,
      isBuffering: engine.isBuffering,
      isCompleted: engine.isCompleted,
      isSeekable: engine.isSeekable,
      isEstablished: engine.isPlaybackEstablished,
      isReady: engine.isReady,
      failureMessage: engine.playbackFailureMessage,
      rate: engine.playbackRate
    )
  }

  /// Every @Published assignment fires `objectWillChange` — Swift's @Published does no equality check.
  /// Guard all assignments with `if current != new`; otherwise there are 8×22 = ~176 needless SwiftUI invalidations per second.
  private func syncFromEngine() {
    let snapshot = presentationSnapshot()
    let pos = snapshot.position
    let dur = snapshot.duration
    let posMs = Int64((pos.isFinite ? pos : 0) * 1000)
    let durMs = Int64((dur.isFinite ? dur : 0) * 1000)
    if timeMs != posMs { timeMs = posMs }
    if durationMs != durMs { durationMs = durMs }

    let newPosition: Float
    if dur > 0, pos.isFinite {
      newPosition = Float(min(max(pos / dur, 0), 1))
    } else {
      newPosition = 0
    }
    if position != newPosition { position = newPosition }

    let failed = !(snapshot.failureMessage ?? "").isEmpty
    let newIsPlaying =
      !failed && snapshot.isEstablished && snapshot.isReady
      && !snapshot.isPaused && !snapshot.isCompleted
    if isPlaying != newIsPlaying { isPlaying = newIsPlaying }

    let newRate = Float(snapshot.rate)
    if rate != newRate { rate = newRate }

    if isSeekable != snapshot.isSeekable { isSeekable = snapshot.isSeekable }

    let newBuf: Float = snapshot.isBuffering ? 0.35 : 0
    if bufferingProgress != newBuf { bufferingProgress = newBuf }

    if videoWidth != engine.videoDisplayWidth { videoWidth = engine.videoDisplayWidth }
    if videoHeight != engine.videoDisplayHeight { videoHeight = engine.videoDisplayHeight }
    if streamFPS != engine.streamFPS { streamFPS = engine.streamFPS }
    if renderFPS != engine.renderFPS { renderFPS = engine.renderFPS }
    if videoBitrate != engine.videoBitrate { videoBitrate = engine.videoBitrate }
    if droppedFrameCount != engine.droppedFrameCount {
      droppedFrameCount = engine.droppedFrameCount
    }
    if delayedFrameCount != engine.delayedFrameCount {
      delayedFrameCount = engine.delayedFrameCount
    }
    if cacheBufferingState != engine.cacheBufferingState {
      cacheBufferingState = engine.cacheBufferingState
    }
    if cacheDurationSeconds != engine.cacheDurationSeconds {
      cacheDurationSeconds = engine.cacheDurationSeconds
    }
    let newAhead = max(engine.bufferTimelineEnd - (Double(timeMs) / 1000.0), 0)
    if cacheAheadSeconds != newAhead { cacheAheadSeconds = newAhead }
    if avSyncSeconds != engine.avSyncSeconds { avSyncSeconds = engine.avSyncSeconds }
    if networkSpeedBps != engine.networkSpeedBps { networkSpeedBps = engine.networkSpeedBps }
    let newHwdec = castPresentingNow ? "airplay-cast" : engine.hwdecCurrent
    if hwdecCurrent != newHwdec { hwdecCurrent = newHwdec }
    if videoCodecName != engine.videoCodecName { videoCodecName = engine.videoCodecName }

    updateSeekLatencyIfNeeded(currentTimeMs: timeMs)

    let newState: VideoPlayerState
    if failed {
      newState = .error
    } else if !snapshot.isReady {
      newState = .idle
    } else if snapshot.isCompleted {
      newState = .ended
    } else if snapshot.isBuffering {
      newState = .buffering
    } else if snapshot.isPaused {
      newState = .paused
    } else {
      newState = .playing
    }
    if state != newState { state = newState }

    applyIdleTimerPolicy()
    updateNowPlayingInfo()
  }

  /// Prevents the screen from auto-locking during playback; returns to normal when paused or when leaving the screen.
  private func applyIdleTimerPolicy() {
    let disableIdleTimer = isPlaying
    if Thread.isMainThread {
      UIApplication.shared.isIdleTimerDisabled = disableIdleTimer
    } else {
      DispatchQueue.main.async {
        UIApplication.shared.isIdleTimerDisabled = disableIdleTimer
      }
    }
  }

  private func tryFlushPendingLoad() {
    guard let request = pendingLoadRequest else { return }
    pendingLoadRequest = nil
    // Build 95 (security): never log the full stream URL — for
    // Xtream it embeds the provider username/password. Scheme +
    // host keep the diagnostic value without the credentials.
    log.info("Loading URL into engine: \(request.url.scheme ?? "-", privacy: .public)://\(request.url.host ?? "-", privacy: .public)")
    // Build 94 (compat, gap 1): the channel's referrer rides the
    // custom-headers channel into `KSPlayerEngine.makeOptions`,
    // which applies it to BOTH the FFmpeg `headers` option and the
    // AVURLAsset HTTP header fields — the same dual coverage the
    // User-Agent gets. A `Referer` the playlist itself configured
    // in its custom headers wins over the per-channel one.
    var effectiveHeaders = request.customHeaders
    if let referrer = request.referrer?.trimmingCharacters(in: .whitespacesAndNewlines),
       !referrer.isEmpty,
       !effectiveHeaders.keys.contains(where: { $0.lowercased() == "referer" }) {
      effectiveHeaders["Referer"] = referrer
    }
    engine.load(
      request.url,
      play: true,
      startSeconds: request.startSeconds,
      liveLowLatency: request.isLiveStream,
      userAgent: request.userAgent,
      customHeaders: effectiveHeaders
    )
    // While a new KSPlayerLayer is being set up, the old one's deinit
    // deleted their targets; rebuild the lock screen controls.
    reinstallRemoteCommands()
    let saved = SubtitleAppearancePersistence.load()
    engine.applySubtitleAppearanceFromSettings(saved)
    engine.setSubDelay(seconds: saved.delaySeconds)
    engine.setAudioDelay(seconds: AudioDelayPersistence.load())
    // === Build 61 (B9, Q3): a delay stored FOR THIS CONTENT wins
    // over the global one. The content context is set by
    // PlayerView before every `play`, so it is already known here.
    if let key = importedSubtitleContentKey {
      if let subDelay = PerContentTrackPreferences.subtitleDelay(for: key) {
        engine.setSubDelay(seconds: subDelay)
      }
      if let audioDelay = PerContentTrackPreferences.audioDelay(for: key) {
        engine.setAudioDelay(seconds: audioDelay)
      }
    }
  }

  func setupAudioSession() {
    if audioSessionActivated { return }
    let lease = Self.claimAudioSessionLease()
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
      try session.setActive(true, options: [])
      audioSessionActivated = true
      audioSessionLease = lease.token
    } catch {
      Self.rollBackAudioSessionLease(lease.token, previous: lease.previous)
      log.error("AVAudioSession: \(error.localizedDescription)")
    }
  }

  func play(
    url: URL,
    startSeconds: TimeInterval? = nil,
    isLiveStream: Bool = false,
    userAgent: String? = nil,
    // Build 94 (compat, gap 1): per-channel referrer, alongside the UA.
    // Defaulted so existing callers keep their previous behaviour.
    referrer: String? = nil,
    // Build 61 (FA, F-2/G2): playlist custom headers, alongside the UA.
    customHeaders: [String: String] = [:]
  ) {
    guard !isTornDown else { return }
    // === Build 61 (B9): fresh per-load state for P2/Q10/E6/P3 ===
    // === Build 95 (W6): a user-initiated load supersedes any
    // pending reconnect twice over — the work item is cancelled
    // AND the generation bump makes an already-fired item no-op
    // (see `loadGeneration`). The health clock and the stored
    // resume position belong to the old load; reset both. ===
    loadGeneration += 1
    autoReconnectAttempts = 0
    healthyPlaybackSince = nil
    healthyPlaybackBaselinePosition = 0
    lastKnownPlaybackPosition = startSeconds
    cancelPendingReconnect()
    cancelStallWatchdog()
    // Build 64 (A3-iii): consume the fresh-presentation mark.
    currentLoadIsFreshPresentation = nextLoadIsFreshPresentation
    nextLoadIsFreshPresentation = false
    if isRetryingConnection { isRetryingConnection = false }
    healthFailureRecordedForCurrentLoad = false
    loadRequestedAt = Date()
    ttffRecordedForCurrentLoad = false
    bufferBaseForward = nil
    lastBufferHealthCheckAt = nil
    lastBufferAheadSeconds = 0
    // Build 63 (item 16): arm the refusal-retry BEFORE the new
    // request replaces the old one.
    currentLoadMayRetryRefusal = currentLoadRequest != nil
      || (Self.lastTeardownAt.map { Date().timeIntervalSince($0) < 20 } ?? false)
    PlaybackPrewarmService.shared.cancelNeighbors()
    // Build 95 (W7): a new load owns the bandwidth outright —
    // kill any speculative stream prefetch and start its
    // post-load cooldown (see StreamPrefetcher).
    StreamPrefetcher.shared.cancelAll()
    StreamPrefetcher.shared.notePlaybackLoadStarted()
    currentLoadRequest = PendingLoadRequest(
      url: url,
      startSeconds: startSeconds,
      isLiveStream: isLiveStream,
      userAgent: userAgent,
      referrer: referrer,
      customHeaders: customHeaders
    )
    // While a cast session is active (zap / auto-next), content flows through the cast pipeline; the engine
    // does NOT OPEN — opening a second connection to the panel was the root cause of handover errors on
    // connection-limited panels. During native-external playback, a zap to FFmpeg content also
    // proceeds directly via the remux handover. Third path: if the previous player screen closed mid-cast
    // (close movie → open live), CastController itself is handed over
    // to the new screen; `cast.isEngaged` selects this path directly.
    if let cast = castController {
      let nativeNext = !KSPlayerEngine.prefersFFmpegFirst(for: url)
      let overlapsNativeExternalPlayback =
        !cast.isEngaged && Self.hasNativeExternalPlayback(excluding: self)
      if overlapsNativeExternalPlayback {
        CastController.claimNativeExternalPlaybackFromActiveController()
      }
      let hasNativeExternalContinuation = overlapsNativeExternalPlayback
        || (!cast.isEngaged && CastController.takeNativeExternalPlaybackContinuation())
      let continueNativeExternalPlayback = hasNativeExternalContinuation
      let crossoverToRemux =
        engine.isExternalPlaybackActive
        && !nativeNext
      if cast.isEngaged || crossoverToRemux || continueNativeExternalPlayback {
        pendingPreferredTrackSelection = false
        setupAudioSession()
        // The engine is stopped; the subtitle model carries the previous content's selection.
        // Because cast ticks kept doing cue searches, the selection is cleared so the wrong content's subtitles are not printed.
        // the selection is cleared so it is not printed.
        engine.selectSubtitleTrack(id: -1)
        let content = CastController.Content(
          url: url,
          isLive: isLiveStream,
          userAgent: userAgent,
          referrer: referrer,
          // Build 96 (headers, F2): forward this load's custom
          // headers into the cast content — the cast paths
          // (remux input, native asset) present them exactly as
          // direct playback does.
          customHeaders: customHeaders,
          startAt: isLiveStream ? 0 : (startSeconds ?? 0),
          knownDuration: 0,
          nativelyPlayable: nativeNext
        )
        if cast.isEngaged {
          cast.playContent(content)
        } else if continueNativeExternalPlayback {
          cast.continueNativeExternalPlayback(with: content)
        } else {
          cast.startRemuxCast(content: content) { _ in }
        }
        return
      }
    }
    pendingPreferredTrackSelection = true
    setupAudioSession()
    pendingLoadRequest = currentLoadRequest
    tryFlushPendingLoad()
  }

  func setupAudioHandler() {
    setupAudioSession()
    setupRemoteCommands()
  }

  func setPlaybackPresentation(_ presentation: PlaybackPresentation) {
    playbackPresentation = presentation
    if isLiveStream != presentation.isLive {
      isLiveStream = presentation.isLive
    }
    scheduleNowPlayingArtworkFetch(for: presentation)
    updateNowPlayingInfo(force: true)
  }

  func togglePlayPause() {
    if isPlaying {
      routedPause()
    } else {
      routedPlay()
    }
  }

  func jump(seconds: Int) {
    if castPresentingNow {
      seekAbsolute(to: Double(timeMs) / 1000.0 + Double(seconds))
      return
    }
    markSeekRequestStart()
    engine.jumpRelative(seconds: seconds)
  }

  func seek(to pos: Float) {
    // Round 14 (B2): resume/seek math is undefined when the
    // duration is unknown — guard BOTH paths (the cast path
    // already did; the engine path relied on the engine's own
    // guard, which a cast-shaped duration of 0 could bypass).
    guard durationMs > 0 else { return }
    if castPresentingNow {
      let dur = Double(durationMs) / 1000.0
      seekAbsolute(to: dur * Double(min(max(pos, 0), 1)))
      return
    }
    markSeekRequestStart()
    engine.seekToFraction(pos)
  }

  func setRate(_ newRate: Float) {
    if let cast = castController, cast.isPresenting {
      cast.setRate(newRate)
    } else {
      engine.setPlaybackRate(Double(newRate))
    }
    rate = newRate
  }

  func setVolume(_ value: Double) {
    let clamped = min(max(value, 0), 125)
    if let cast = castController, cast.isPresenting {
      cast.setVolume(clamped)
    } else {
      engine.setVolume(clamped)
    }
  }

  /// `UIScreen` brightness; applied on the main thread.
  func setScreenBrightness(_ value: CGFloat) {
    let clamped = min(max(value, 0), 1)
    let apply = { [weak self] in
      guard let self else { return }
      if self.brightnessToRestore == nil {
        self.brightnessToRestore = UIScreen.main.brightness
      }
      UIScreen.main.brightness = clamped
      if self.screenBrightness != clamped { self.screenBrightness = clamped }
    }
    if Thread.isMainThread {
      apply()
    } else {
      DispatchQueue.main.async(execute: apply)
    }
  }

  func setAspectMode(_ mode: VideoAspectMode, force: Bool = false) {
    if !force, aspectMode == mode { return }
    aspectMode = mode
  }

  func updateTracks(applyPreferences: Bool = false, skipSubtitleSelection: Bool = false) {
    engine.reloadTrackList { [weak self] video, audio, subs, vid, aid, sid in
      guard let self else { return }
      // Guarded like the rest of the class: @Published fires objectWillChange even on
      // an unchanged assignment, and this runs on every track-menu open / establish.
      if self.videoTracks != video { self.videoTracks = video }
      if self.audioTracks != audio { self.audioTracks = audio }
      if self.subtitleTracks != subs { self.subtitleTracks = subs }
      if self.currentVideoTrackId != vid { self.currentVideoTrackId = vid }
      if self.currentAudioTrackId != aid { self.currentAudioTrackId = aid }
      if self.currentSubtitleTrackId != sid { self.currentSubtitleTrackId = sid }
      guard applyPreferences else { return }
      let prefs = PlaybackTrackPreferences.load()
      // Round 20 (R20-4): build-33 preference application restored
      // — the remembered video pick applies to live exactly as to
      // VOD (the round-12 live ABR carve-out is removed), and the
      // GLOBAL preferences are applied.
      // === Build 61 (B9, Q2): the per-content memory
      // (PerContentTrackPreferences) is consulted FIRST for this
      // content's identity; the global preference remains the
      // fallback when the content has no remembered choice. (The
      // round-15 per-series layer was removed in round 20; this
      // is its build-61 successor, keyed by the same content
      // identity imported subtitles use, series included.) ===
      let contentKey = self.importedSubtitleContentKey
      let videoPick = contentKey.flatMap { PerContentTrackPreferences.pickVideo(from: video, for: $0) }
        ?? PlaybackTrackPreferences.pickVideo(from: video, prefs: prefs)
      if let pick = videoPick {
        self.engine.selectVideoTrack(id: pick)
        if self.currentVideoTrackId != pick { self.currentVideoTrackId = pick }
      }
      let audioPick = contentKey.flatMap { PerContentTrackPreferences.pickAudio(from: audio, for: $0) }
        ?? PlaybackTrackPreferences.pickAudio(from: audio, prefs: prefs)
      if let pick = audioPick {
        self.engine.selectAudioTrack(id: pick)
        if self.currentAudioTrackId != pick { self.currentAudioTrackId = pick }
      }
      if !skipSubtitleSelection {
        let subtitlePick = contentKey.flatMap { PerContentTrackPreferences.pickSubtitle(from: subs, for: $0) }
          ?? PlaybackTrackPreferences.pickSubtitle(from: subs, prefs: prefs)
        if let pick = subtitlePick {
          self.engine.selectSubtitleTrack(id: pick)
          if self.currentSubtitleTrackId != pick { self.currentSubtitleTrackId = pick }
        }
      }
    }
  }

  func selectVideoTrack(id: Int) {
    engine.selectVideoTrack(id: id)
    currentVideoTrackId = id
    if let opt = videoTracks.first(where: { $0.id == id }) {
      PlaybackTrackPreferences.saveVideo(from: opt)
      // Build 61 (B9, Q2): also remember the pick for THIS content.
      if let key = importedSubtitleContentKey {
        PerContentTrackPreferences.saveVideo(from: opt, for: key)
      }
    }
  }

  func selectAudioTrack(id: Int) {
    engine.selectAudioTrack(id: id)
    currentAudioTrackId = id
    if let opt = audioTracks.first(where: { $0.id == id }) {
      PlaybackTrackPreferences.saveAudio(from: opt)
      // Build 61 (B9, Q2): also remember the pick for THIS content.
      if let key = importedSubtitleContentKey {
        PerContentTrackPreferences.saveAudio(from: opt, for: key)
      }
    }
  }

  func selectSubtitleTrack(id: Int) {
    engine.selectSubtitleTrack(id: id)
    currentSubtitleTrackId = id
    if let opt = subtitleTracks.first(where: { $0.id == id }) {
      PlaybackTrackPreferences.saveSubtitle(from: opt)
      // Build 61 (B9, Q2): also remember the pick for THIS content.
      if let key = importedSubtitleContentKey {
        PerContentTrackPreferences.saveSubtitle(from: opt, for: key)
      }
      if let key = importedSubtitleContentKey {
        // Remember external track selection per content; picking embedded / off resets it.
        let importedName = opt.isExternal && importedFileNames.contains(opt.title) ? opt.title : nil
        ImportedSubtitleStore.setSelectedFileName(importedName, for: key)
      }
    }
  }

  // Round 20 (R20-4): the round-15 per-series track-preference
  // layer (MARK block that stood here) is REMOVED — build 33
  // applies only the global `PlaybackTrackPreferences`.

  // MARK: - Imported subtitles (issue #98)

  private var importedFileNames: Set<String> {
    Set(importedSubtitleFiles.map(\.lastPathComponent))
  }

  /// Identity of the playing content; set by PlayerView before every `play` call.
  func setImportedSubtitleContext(contentKey: String) {
    importedSubtitleContentKey = contentKey
    importedSubtitleFiles = ImportedSubtitleStore.subtitleFiles(for: contentKey)
  }

  /// Adds the stored files to mpv; returns whether the saved selection was applied.
  private func restoreImportedSubtitles() -> Bool {
    guard let key = importedSubtitleContentKey else { return false }
    let files = ImportedSubtitleStore.subtitleFiles(for: key)
    importedSubtitleFiles = files
    guard !files.isEmpty else { return false }
    let selectedName = ImportedSubtitleStore.selectedFileName(for: key)
    var didSelect = false
    for file in files {
      let name = file.lastPathComponent
      let select = name == selectedName
      didSelect = didSelect || select
      engine.addExternalSubtitle(filePath: file.path, title: name, select: select)
    }
    return didSelect
  }

  func importSubtitleFile(at pickedURL: URL) throws {
    guard let key = importedSubtitleContentKey else { return }
    let saved = try ImportedSubtitleStore.importFile(at: pickedURL, for: key)
    let name = saved.lastPathComponent
    // If a track with the same name was added before, drop the old one (file was overwritten).
    if let existing = subtitleTracks.first(where: { $0.isExternal && $0.title == name }) {
      engine.removeExternalSubtitle(id: existing.id)
    }
    ImportedSubtitleStore.setSelectedFileName(name, for: key)
    importedSubtitleFiles = ImportedSubtitleStore.subtitleFiles(for: key)
    engine.addExternalSubtitle(filePath: saved.path, title: name, select: true)
    updateTracks()
  }

  func deleteImportedSubtitle(_ url: URL) {
    guard let key = importedSubtitleContentKey else { return }
    let name = url.lastPathComponent
    ImportedSubtitleStore.removeFile(url, for: key)
    importedSubtitleFiles = ImportedSubtitleStore.subtitleFiles(for: key)
    if let existing = subtitleTracks.first(where: { $0.isExternal && $0.title == name }) {
      engine.removeExternalSubtitle(id: existing.id)
      updateTracks()
    }
  }

  func applySubtitleAppearanceSettings(_ settings: SubtitleAppearanceSettings) {
    SubtitleAppearancePersistence.save(settings)
    engine.applySubtitleAppearanceFromSettings(settings)
    engine.setSubDelay(seconds: settings.delaySeconds)
    // Build 61 (B9, Q3): the delay half of the appearance is
    // also remembered for this content.
    if let key = importedSubtitleContentKey {
      PerContentTrackPreferences.saveSubtitleDelay(settings.delaySeconds, for: key)
    }
  }

  func applySubtitleDelaySeconds(_ seconds: Double) {
    engine.setSubDelay(seconds: seconds)
    // Build 61 (B9, Q3): remember the delay for this content.
    if let key = importedSubtitleContentKey {
      PerContentTrackPreferences.saveSubtitleDelay(seconds, for: key)
    }
  }

  /// UHF flow: set up the remux, when ready completion(true) — the UI opens the system picker at that moment.
  func prepareAirPlay(completion: @escaping (Bool) -> Void) {
    guard let cast = castController else {
      completion(false)
      return
    }
    let ks = engine
    guard needsAirPlayPreparation else {
      completion(true)  // the native path or cast is already presenting — the picker can open directly
      return
    }
    guard let request = currentLoadRequest else {
      completion(false)
      return
    }
    // If the first time tick has not yet arrived for resumed content, the engine reports 0;
    // fall back to the requested start second (so cast doesn't start from 0:00).
    let at: TimeInterval
    if ks.isPlaybackEstablished, ks.position > 0.5 {
      at = ks.position
    } else {
      at = request.startSeconds ?? 0
    }
    let subtitle = selectedExternalSubtitle()
    let content = CastController.Content(
      url: request.url,
      isLive: request.isLiveStream,
      userAgent: request.userAgent,
      referrer: request.referrer,
      // Build 96 (headers, F2): as at the play() cast branch —
      // the stored load request's custom headers ride into the
      // cast content.
      customHeaders: request.customHeaders,
      startAt: request.isLiveStream ? 0 : at,
      knownDuration: ks.duration,
      nativelyPlayable: false,
      startPaused: ks.isPlaybackEstablished && ks.isPaused,
      subtitleFileURL: subtitle?.url,
      subtitleName: subtitle?.name,
      subtitleLanguage: subtitle?.language
    )
    cast.startRemuxCast(content: content, completion: completion)
  }

  /// The currently-selected EXTERNAL subtitle (imported SRT), mapped to its file — used to
  /// expose it on the AirPlay target as an HLS WebVTT rendition. Returns nil when the
  /// selection is "off" or an embedded track (Phase 1 covers external SRT only).
  private func selectedExternalSubtitle() -> (url: URL, name: String, language: String?)? {
    guard currentSubtitleTrackId >= 0,
          let opt = subtitleTracks.first(where: { $0.id == currentSubtitleTrackId }),
          opt.isExternal,
          let url = importedSubtitleFiles.first(where: { $0.lastPathComponent == opt.title })
    else { return nil }
    return (url, url.deletingPathExtension().lastPathComponent, opt.langCode)
  }

  func applyAudioDelaySeconds(_ seconds: Double) {
    AudioDelayPersistence.save(seconds)
    engine.setAudioDelay(seconds: seconds)
    // Build 61 (B9, Q3): remember the delay for this content.
    if let key = importedSubtitleContentKey {
      PerContentTrackPreferences.saveAudioDelay(seconds, for: key)
    }
  }

  // MARK: - Build 96 (X-3): effective delays for the delay menus
  //
  // `tryFlushPendingLoad` resolves the delays the ENGINE actually
  // runs with: the global value first, then the per-content
  // override for `importedSubtitleContentKey` when one is stored.
  // The delay menus used to initialise straight from the global
  // stores, so for content with a stored per-content delay they
  // displayed a value the engine was not using — and the first
  // slider move overwrote both stores from that wrong start.
  // These accessors mirror the load-time resolution EXACTLY (same
  // stores, same order, no extra clamping) so a menu can start
  // from the effective value. Read-only: nothing here writes a
  // store or touches the engine.

  /// The audio delay currently in effect for the loaded content:
  /// the per-content override when one is stored for it, the
  /// global `AudioDelayPersistence` value otherwise.
  var effectiveAudioDelaySeconds: Double {
    if let key = importedSubtitleContentKey,
       let perContent = PerContentTrackPreferences.audioDelay(for: key) {
      return perContent
    }
    return AudioDelayPersistence.load()
  }

  /// The subtitle appearance currently in effect for the loaded
  /// content: the global `SubtitleAppearancePersistence` settings,
  /// with `delaySeconds` replaced by the per-content subtitle
  /// delay when one is stored for this content (the delay is the
  /// only appearance field the per-content store overrides — see
  /// the resolution in `tryFlushPendingLoad`).
  var effectiveSubtitleAppearanceSettings: SubtitleAppearanceSettings {
    var settings = SubtitleAppearancePersistence.load()
    if let key = importedSubtitleContentKey,
       let perContent = PerContentTrackPreferences.subtitleDelay(for: key) {
      settings.delaySeconds = perContent
    }
    return settings
  }

  func teardown() {
    if isTornDown { return }
    isTornDown = true
    // Build 61 (B9, P2): no reconnect or stall work may fire
    // into a torn-down controller.
    // Build 95 (W6): generation bump as the second line of
    // defence for an already-fired reconnect item.
    loadGeneration += 1
    cancelPendingReconnect()
    cancelStallWatchdog()
    Self.unregister(self)
    Self.lastTeardownAt = Date()
    seriesEpisodeOnPrevious = nil
    seriesEpisodeOnNext = nil
    MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = false
    MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = false
    let restoreBrightness = brightnessToRestore
    brightnessToRestore = nil
    let restoreSystemState = {
      UIApplication.shared.isIdleTimerDisabled = false
      if let restoreBrightness {
        UIScreen.main.brightness = restoreBrightness
      }
    }
    if Thread.isMainThread {
      restoreSystemState()
    } else {
      DispatchQueue.main.async(execute: restoreSystemState)
    }
    cancellables.removeAll()
    removeRemoteCommands()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    playbackPresentation = nil
    cancelNowPlayingArtworkFetch(clearImage: true)
    pendingLoadRequest = nil
    let wasActivated = audioSessionActivated
    let leaseToRelease = audioSessionLease
    audioSessionActivated = false
    audioSessionLease = nil
    if wasActivated, let leaseToRelease {
      // If a non-mixable .playback session is left open, the app we interrupted (Music/Spotify) never
      // receives a resume signal after the player closes.
      // Because mpv's audio unit is disposed async, close it with a short delay.
      // A newer controller may claim the process-wide session during this delay;
      // the lease guard then turns this teardown into a no-op.
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
        Self.deactivateAudioSessionIfCurrent(leaseToRelease)
      }
    }
    seekRequestStartedAt = nil
    seekSourceTimeMs = nil
    seekLatencyMs = -1
    playbackFailureMessage = nil
    // Native AirPlay belongs to KSPlayer's screen-scoped AVPlayer. Capture the
    // selected route before disposing that engine so the next screen can promote
    // its item to the long-lived cast player instead of continuing audio-only.
    if castController?.isEngaged != true,
       engine.isExternalPlaybackActive || isAirPlayPlaybackActive {
      CastController.markNativeExternalPlaybackForNextLoad()
    }
    // Keep one external-playback AVPlayer alive while the user leaves a series
    // and opens a live channel. Recreating it here flaps the route and strands
    // the next FFmpeg stream as audio-only AirPlay.
    if castController?.parkForCrossScreenHandoff(owner: castOwnerToken) != true {
      castController?.dispose()
    }
    engine.dispose()
  }

  private func markSeekRequestStart() {
    seekRequestStartedAt = Date()
    seekSourceTimeMs = timeMs
    seekLatencyMs = -1
  }

  private func updateSeekLatencyIfNeeded(currentTimeMs: Int64) {
    guard seekLatencyMs < 0 else { return }
    guard let startedAt = seekRequestStartedAt, let sourceTimeMs = seekSourceTimeMs else { return }
    let shifted = abs(currentTimeMs - sourceTimeMs) >= 900
    let stalledTooLong = Date().timeIntervalSince(startedAt) >= 5.0
    guard shifted || stalledTooLong else { return }
    seekLatencyMs = max(Int(Date().timeIntervalSince(startedAt) * 1000), 0)
    seekRequestStartedAt = nil
    seekSourceTimeMs = nil
  }

  // MARK: - Now Playing

  private var lastNowPlayingUpdate: TimeInterval = 0

  private func updateNowPlayingInfo(force: Bool = false) {
    guard let p = playbackPresentation else { return }
    let now = CFAbsoluteTimeGetCurrent()
    if !force, now - lastNowPlayingUpdate < 0.8 { return }
    lastNowPlayingUpdate = now

    let durationSec = max(Double(durationMs) / 1000.0, 0)
    let elapsedSec = max(Double(timeMs) / 1000.0, 0)

    // On live channels with EPG, show the programme as the title and the channel
    // as the artist; otherwise the channel/content title.
    let displayTitle: String
    let displayArtist: String
    if p.isLive, let programme = p.programmeTitle, !programme.isEmpty {
      displayTitle = programme
      displayArtist = p.title
    } else {
      displayTitle = p.title
      displayArtist = p.subtitle ?? "Super X"
    }

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: displayTitle,
      MPMediaItemPropertyArtist: displayArtist,
      MPMediaItemPropertyPlaybackDuration: durationSec,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedSec,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
    ]
    if p.isLive {
      // Keep the system LIVE badge and no scrubber — do not synthesize a duration
      // from the programme interval (it would misrepresent the transport).
      info[MPNowPlayingInfoPropertyIsLiveStream] = true
      info[MPMediaItemPropertyPlaybackDuration] = 0
    }
    if let img = nowPlayingArtwork {
      // The system calls again at the requested size; a single `UIImage` is enough.
      let b = img.size
      let bounds = CGSize(width: max(b.width, 1), height: max(b.height, 1))
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: bounds) { _ in img }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }

  private func cancelNowPlayingArtworkFetch(clearImage: Bool) {
    artworkFetchTask?.cancel()
    artworkFetchTask = nil
    artworkFetchURL = nil
    if clearImage { nowPlayingArtwork = nil }
  }

  /// Now Playing only accepts a bitmap (`MPMediaItemArtwork`); we download the URL ourselves.
  /// Round 15 (C11): async/await fetch (was a completion-handler
  /// data task); cancellation and the stale-URL guard are unchanged.
  private func scheduleNowPlayingArtworkFetch(for presentation: PlaybackPresentation) {
    guard let url = presentation.artworkURL else {
      cancelNowPlayingArtworkFetch(clearImage: true)
      return
    }
    if artworkFetchURL == url, nowPlayingArtwork != nil { return }
    if artworkFetchURL == url, artworkFetchTask != nil { return }

    cancelNowPlayingArtworkFetch(clearImage: true)
    artworkFetchURL = url

    let capturedURL = url
    artworkFetchTask = Task { [weak self] in
      let image: UIImage?
      do {
        let (data, _) = try await URLSession.shared.data(from: capturedURL)
        image = UIImage(data: data)
      } catch {
        image = nil
      }
      guard !Task.isCancelled else { return }
      await MainActor.run { [weak self] in
        guard let self, self.artworkFetchURL == capturedURL else { return }
        self.nowPlayingArtwork = image
        self.artworkFetchTask = nil
        if image == nil { self.artworkFetchURL = nil }
        self.updateNowPlayingInfo(force: true)
      }
    }
  }

  private func setupRemoteCommands() {
    guard remoteCommandTargets.isEmpty else { return }
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    let t1 = center.playCommand.addTarget { [weak self] _ in
      self?.routedPlay()
      return .success
    }
    remoteCommandTargets.append((center.playCommand, t1))

    center.pauseCommand.isEnabled = true
    let t2 = center.pauseCommand.addTarget { [weak self] _ in
      self?.routedPause()
      return .success
    }
    remoteCommandTargets.append((center.pauseCommand, t2))

    center.togglePlayPauseCommand.isEnabled = true
    let t3 = center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.togglePlayPause()
      return .success
    }
    remoteCommandTargets.append((center.togglePlayPauseCommand, t3))

    center.changePlaybackPositionCommand.isEnabled = true
    let tSeek = center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let self,
            let e = event as? MPChangePlaybackPositionCommandEvent,
            self.durationMs > 0
      else { return .commandFailed }
      self.seekAbsolute(to: e.positionTime)
      return .success
    }
    remoteCommandTargets.append((center.changePlaybackPositionCommand, tSeek))

    center.skipForwardCommand.isEnabled = true
    center.skipForwardCommand.preferredIntervals = [15]
    let t4 = center.skipForwardCommand.addTarget { [weak self] _ in
      self?.jump(seconds: 15)
      return .success
    }
    remoteCommandTargets.append((center.skipForwardCommand, t4))

    center.skipBackwardCommand.isEnabled = true
    center.skipBackwardCommand.preferredIntervals = [15]
    let t5 = center.skipBackwardCommand.addTarget { [weak self] _ in
      self?.jump(seconds: -15)
      return .success
    }
    remoteCommandTargets.append((center.skipBackwardCommand, t5))

    center.previousTrackCommand.isEnabled = false
    let t6 = center.previousTrackCommand.addTarget { [weak self] _ in
      guard let cb = self?.seriesEpisodeOnPrevious else { return .commandFailed }
      cb()
      return .success
    }
    remoteCommandTargets.append((center.previousTrackCommand, t6))

    center.nextTrackCommand.isEnabled = false
    let t7 = center.nextTrackCommand.addTarget { [weak self] _ in
      guard let cb = self?.seriesEpisodeOnNext else { return .commandFailed }
      cb()
      return .success
    }
    remoteCommandTargets.append((center.nextTrackCommand, t7))
  }

  /// Previous–next episode from Control Center / lock screen (only while playing a series).
  /// - swapSkipForNav: true → skip commands are turned off, prev/next are shown (series & live TV).
  /// false → skip stays active; always false for movies.
  func configureSeriesEpisodeSkipping(
    canPrevious: Bool,
    canNext: Bool,
    onPrevious: (() -> Void)?,
    onNext: (() -> Void)?,
    swapSkipForNav: Bool = true
  ) {
    seriesEpisodeOnPrevious = canPrevious ? onPrevious : nil
    seriesEpisodeOnNext = canNext ? onNext : nil
    episodeNavCanPrevious = canPrevious && onPrevious != nil
    episodeNavCanNext = canNext && onNext != nil
    episodeNavSwapSkip = swapSkipForNav
    applyEpisodeNavCommandEnablement()
  }

  private func applyEpisodeNavCommandEnablement() {
    let center = MPRemoteCommandCenter.shared()
    let hasEpisodeNav = episodeNavCanPrevious || episodeNavCanNext
    // iOS hides previousTrack/nextTrack buttons when skipForward/skipBackward are enabled.
    // For series & live TV: swap skip → prev/next. For movies: keep skip enabled.
    let disableSkip = episodeNavSwapSkip && hasEpisodeNav
    center.skipForwardCommand.isEnabled = !disableSkip
    center.skipBackwardCommand.isEnabled = !disableSkip
    center.previousTrackCommand.isEnabled = episodeNavSwapSkip && episodeNavCanPrevious
    center.nextTrackCommand.isEnabled = episodeNavSwapSkip && episodeNavCanNext
  }

  /// `KSPlayerLayer.deinit` unconditionally calls `removeTarget(nil)` and deletes Now Playing
  /// — after every layer teardown (new load, cast handover) our own commands
  /// and Now Playing must be rebuilt; otherwise the lock screen dies after the first zap.
  private func reinstallRemoteCommands() {
    guard !remoteCommandTargets.isEmpty else { return }
    removeRemoteCommands()
    setupRemoteCommands()
    applyEpisodeNavCommandEnablement()
    updateNowPlayingInfo(force: true)
  }

  private func removeRemoteCommands() {
    for (cmd, token) in remoteCommandTargets {
      cmd.removeTarget(token)
    }
    remoteCommandTargets.removeAll()
  }
}
