import AVKit
import Combine
import SwiftUI
import GRDB
import UIKit
import os

struct LiveChannelCategorySection: Identifiable, Equatable {
    let id: String
    let title: String
    let streams: [DBLiveStream]
}

extension LiveChannelCategorySection {
    /// Full live queue + per-category sections for the current Xtream playlist.
    /// Players opened outside the main channel list (search, favorites)
    /// use this so prev/next channel and the channel side panel keep working instead
    /// of being disabled by a single-item queue.
    @MainActor
    static func xtreamLiveQueue() -> (queue: [DBLiveStream], sections: [LiveChannelCategorySection]) {
        let store = PlaylistContentStore.shared
        // Build 96 (ERRORS-X, X-1): apply the SAME visibility
        // verdicts the browse surfaces apply before this queue /
        // side-panel is built — the raw catalog buckets used to
        // pass straight through, so channels in hidden categories,
        // per-channel-hidden channels and (with "hide dead" on)
        // dead channels re-entered prev/next and the panel here
        // even though no browse surface shows them. The verdicts
        // mirror `LiveStreamsView.recomputeFilter` / the Build 95
        // AllLiveView queue fix (finding L6): hidden categories
        // (`HiddenCategoryStore`, type "live"), hidden channels
        // (`HiddenChannelStore.hiddenIds`) and dead channels
        // (`ChannelHealthStore` + `ImportedSubtitleStore.contentKey`,
        // only when `hideDeadEnabled`). No active playlist means
        // no catalog is loaded (the store clears both together),
        // so there is no queue to build.
        guard let playlistId = store.activePlaylistId else { return (queue: [], sections: []) }
        let hiddenCategories = HiddenCategoryStore.shared.hiddenIds(playlistId: playlistId, type: "live")
        let hiddenChannels = HiddenChannelStore.shared.hiddenIds(playlistId: playlistId)
        let deadKeys: Set<String> = ChannelHealthStore.hideDeadEnabled
            ? ChannelHealthStore.shared.deadKeys() : []
        let sections = store.liveCategories.compactMap { cat -> LiveChannelCategorySection? in
            guard !hiddenCategories.contains(cat.id) else { return nil }
            var streams = store.liveStreamsByCategoryId[cat.id]?.map(\.stream) ?? []
            if !hiddenChannels.isEmpty {
                streams = streams.filter { !hiddenChannels.contains($0.streamId) }
            }
            if !deadKeys.isEmpty {
                streams = streams.filter {
                    !deadKeys.contains(ImportedSubtitleStore.contentKey(
                        playlistId: playlistId, type: "live", streamId: String($0.streamId)
                    ))
                }
            }
            guard !streams.isEmpty else { return nil }
            return LiveChannelCategorySection(id: cat.id, title: cat.name, streams: streams)
        }
        return (sections.flatMap(\.streams), sections)
    }
}

/// Kanal panelinin Xtream `DBLiveStream` veya M3U `DBM3UChannel` gibi farklı kaynaklarla çalışabilmesi için
/// hafif bir görüntüleme modelidir. Tıklamalar item `id`'sini callback'e verir; aranması/akışın seçilmesi
/// çağıranın sorumluluğundadır.
struct ChannelPanelItem: Identifiable, Equatable {
    let id: String
    let name: String
    let iconURL: URL?
}

struct ChannelPanelSection: Identifiable, Equatable {
    let id: String
    let title: String
    let items: [ChannelPanelItem]
}

/// Kanal tarayıcısı kapandıktan sonra ana mpv/UIKit köprüsünü tazelemek için iç gövdeyi `.id` ile yeniden oluşturur.
struct PlayerView: View {
    let url: URL
    let title: String
    var subtitle: String? = nil
    var artworkURL: URL? = nil
    var isLiveStream: Bool = false

    let playlistId: UUID
    let streamId: String
    let type: String
    var seriesId: String? = nil
    var resumeTimeMs: Int? = nil
    var containerExtension: String? = nil
    /// M3U kanal bazlı User-Agent (#EXTVLCOPT / #KODIPROP); motora load'da geçirilir.
    var userAgent: String? = nil
    /// Build 94 (compat): per-channel referrer (#EXTVLCOPT:http-referrer /
    /// EXTINF attribute / Kodi pipe), sent as the Referer header on load.
    var referrer: String? = nil
    /// Build 61 (FA, F-2/G2): the active playlist's parsed custom
    /// headers; reaches the engine's KSOptions alongside the UA.
    var customHeaders: [String: String] = [:]
    /// Catch-up playback must not write watch history (would overwrite the live row).
    var suppressWatchHistory: Bool = false

    var canGoToPreviousEpisode: Bool = false
    var canGoToNextEpisode: Bool = false
    var onPreviousEpisode: (() -> Void)? = nil
    var onNextEpisode: (() -> Void)? = nil
    var canGoToPreviousChannel: Bool = false
    var canGoToNextChannel: Bool = false
    var onPreviousChannel: (() -> Void)? = nil
    var onNextChannel: (() -> Void)? = nil
    var channelPanelSections: [ChannelPanelSection] = []
    var currentChannelPanelItemId: String? = nil
    var onSelectChannelPanelItem: ((String) -> Void)? = nil
    var isLiveChannelSidePanelVisible: Bool = false
    var onToggleLiveChannelSidePanel: (() -> Void)? = nil
    var onVideoSurfaceTap: (() -> Void)? = nil
    var onNavigateToDetail: ((String, String) -> Void)? = nil

    /// Favori UI — nil ise buton gizli (Xtream şu an kullanmıyor).
    var isFavorite: Bool? = nil
    var onToggleFavorite: (() -> Void)? = nil

    @State private var channelBrowserVolumeBackup: Double?

    var body: some View {
        PlayerViewImpl(
            url: url,
            title: title,
            subtitle: subtitle,
            artworkURL: artworkURL,
            isLiveStream: isLiveStream,
            playlistId: playlistId,
            streamId: streamId,
            type: type,
            seriesId: seriesId,
            resumeTimeMs: resumeTimeMs,
            containerExtension: containerExtension,
            userAgent: userAgent,
            referrer: referrer,
            customHeaders: customHeaders,
            suppressWatchHistory: suppressWatchHistory,
            isFavorite: isFavorite,
            onToggleFavorite: onToggleFavorite,
            canGoToPreviousEpisode: canGoToPreviousEpisode,
            canGoToNextEpisode: canGoToNextEpisode,
            onPreviousEpisode: onPreviousEpisode,
            onNextEpisode: onNextEpisode,
            canGoToPreviousChannel: canGoToPreviousChannel,
            canGoToNextChannel: canGoToNextChannel,
            onPreviousChannel: onPreviousChannel,
            onNextChannel: onNextChannel,
            channelPanelSections: channelPanelSections,
            currentChannelPanelItemId: currentChannelPanelItemId,
            onSelectChannelPanelItem: onSelectChannelPanelItem,
            isLiveChannelSidePanelVisible: isLiveChannelSidePanelVisible,
            onToggleLiveChannelSidePanel: onToggleLiveChannelSidePanel,
            onVideoSurfaceTap: onVideoSurfaceTap,
            onNavigateToDetail: onNavigateToDetail,
            volumeBackupDuringChannelBrowser: $channelBrowserVolumeBackup,
            onLiveChannelBrowserClosed: {}
        )
    }
}

private struct PlayerViewImpl: View {
    let url: URL
    let title: String
    var subtitle: String? = nil
    var artworkURL: URL? = nil
    var isLiveStream: Bool = false

    let playlistId: UUID
    let streamId: String
    let type: String
    var seriesId: String? = nil
    var resumeTimeMs: Int? = nil
    var containerExtension: String? = nil
    var userAgent: String? = nil
    /// Build 94 (compat): per-channel referrer (see PlayerView).
    var referrer: String? = nil
    /// Build 61 (FA, F-2/G2): playlist custom headers (see PlayerView).
    var customHeaders: [String: String] = [:]
    var suppressWatchHistory: Bool = false

    /// Opsiyonel favori butonu — yalnız ikisi de set ise topChrome'da gösterilir.
    var isFavorite: Bool? = nil
    var onToggleFavorite: (() -> Void)? = nil

    /// Dizi oynatırken playlist sırasına göre önceki / sonraki bölüm (UI + Kontrol Merkezi).
    var canGoToPreviousEpisode: Bool = false
    var canGoToNextEpisode: Bool = false
    var onPreviousEpisode: (() -> Void)? = nil
    var onNextEpisode: (() -> Void)? = nil
    var canGoToPreviousChannel: Bool = false
    var canGoToNextChannel: Bool = false
    var onPreviousChannel: (() -> Void)? = nil
    var onNextChannel: (() -> Void)? = nil
    var channelPanelSections: [ChannelPanelSection] = []
    var currentChannelPanelItemId: String? = nil
    var onSelectChannelPanelItem: ((String) -> Void)? = nil
    var isLiveChannelSidePanelVisible: Bool = false
    var onToggleLiveChannelSidePanel: (() -> Void)? = nil
    var onVideoSurfaceTap: (() -> Void)? = nil
    var onNavigateToDetail: ((String, String) -> Void)? = nil

    @Binding var volumeBackupDuringChannelBrowser: Double?
    var onLiveChannelBrowserClosed: () -> Void

    @StateObject private var player = VideoPlayerController()
    @StateObject private var systemVolumeBridge = SystemVolumeBridge()

    @Environment(\.dismiss) private var dismiss
    @Environment(\.playerOverlayDismiss) private var playerOverlayDismiss
    @Environment(\.playerOverlayMode) private var overlayMode
    @Environment(\.playerOverlayPresentationID) private var overlayPresentationID
    @Environment(\.playerOverlayMinimize) private var playerOverlayMinimize
    @Environment(\.playerOverlayExpand) private var playerOverlayExpand
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var showControls = true
    @State private var timer: Timer?
    @State private var saveHistoryTimer: Timer?
    @State private var hasInitialSeeked = false
    // Build 96 (W6, GAPS P0-9): the `player.debugOverlayEnabled`
    // AppStorage is GONE — build 95 removed the only toggle that
    // could set it (the track-settings Developer section), leaving
    // a persisted `true` from an older build rendering raw engine
    // telemetry over video with no way to turn it off. The render
    // block below is removed with it; the user-facing stream-info
    // overlay (V4) keeps the same engine values in readable form.
    @AppStorage("player.videoAspectMode") private var videoAspectModeRaw = VideoAspectMode.fit.rawValue
    @AppStorage("player.pipEnabled") private var pipEnabled = true
    @AppStorage("player.continuePlayingInBackground") private var continuePlayingInBackground = true
    @AppStorage("player.speedUpOnLongPress") private var speedUpOnLongPress = true
    /// Build 96 (W6, GAPS Player #10): one-time gesture hint card —
    /// set forever once the user dismisses it.
    @AppStorage("player.gestureHintsSeen") private var gestureHintsSeen = false
    @AppStorage("player.autoPlayNextEpisode") private var autoPlayNextEpisode = true

    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var lockedSliderValue: Double?
    @State private var sliderUnlockGeneration = 0
    /// Build 94 (B4): the ONE glass panel hosting every player menu
    /// (speed / audio / subtitles / sleep / subtitle appearance).
    /// Build 95 (dedup): the track-settings / gear page joins it as
    /// `.trackSettings` — the old `showTrackSettings` sheet state is
    /// gone; there is no player sheet left.
    @State private var activeGlassPanel: PlayerGlassPanelKind?
    /// Build 94 (B4): subtitle-appearance draft edited inside the
    /// glass panel; every change is live-applied to the player.
    @State private var subtitlePanelDraft = SubtitleAppearancePersistence.load()
    /// Build 94 (B4): standalone edge-slider visibility — revealed
    /// by edge-area drags and slider interaction, auto-hides ~2 s
    /// after the last interaction.
    @State private var edgeSlidersVisible = false
    @State private var edgeSlidersToken: UInt64 = 0
    @State private var isFastForwarding = false
    @State private var pipManualSignal = 0
    @State private var isPreparingAirPlay = false
    @State private var airPlayPickerSignal = 0
    @State private var bitrateSamples: [(time: Date, bps: Double)] = []
    @State private var aspectToastText: String?
    @State private var aspectToastIconName: String?
    @State private var aspectToastToken: UInt64 = 0

    // MARK: - Build 61 (B14, V-pack) control-layer state
    /// V2 screen lock: while true the chrome renders only the unlock capsule.
    @State private var controlsLocked = false
    /// V4 stream-info overlay visibility (top-bar info affordance).
    @State private var showStreamInfo = false
    /// V1 sleep row drives B4's PlaybackSleepTimer engine (shared singleton,
    /// formerly driven from the track-settings sheet).
    @ObservedObject private var sleepTimer = PlaybackSleepTimer.shared
    /// Build 61 (FA, X5): zap-sweep trigger — bumped when the live
    /// zap event arrives (posted by the center-cluster prev/next
    /// buttons); the chrome-edge sweep view observes this value.
    @State private var zapSweepTrigger = 0
    /// V3 additive swipe state: direction locks on first significant movement.
    private enum SwipeGestureKind {
        case seek
        case brightness
        case volume
    }
    @State private var swipeKind: SwipeGestureKind?
    @State private var swipeStartTimeMs: Int64 = 0
    @State private var swipeStartLevel: Double = 0
    @State private var swipeSeekTargetMs: Int64?
    @State private var swipeLevelValue: Double?

    /// Dizi bölümü bitince sonraki bölüme otomatik geçiş geri sayımı. Token, iptal sonrası
    /// gecikmiş tick'lerin sayacı yeniden canlandırmasını engeller; `handled` bayrağı kullanıcı
    /// iptal ettiğinde aynı `.ended` durumu için sayacın tekrar başlamasını önler.
    @State private var autoAdvanceSecondsRemaining: Int?
    @State private var autoAdvanceToken: UInt64 = 0
    @State private var autoAdvanceHandledForCurrentEnd = false

    /// Tam ekran kapak: kenardan geri (pop) ve aşağı çekerek kapatma.
    private enum InteractiveDismissAxis {
        case edgeBack
        case pullDown
    }

    @State private var interactiveDismissAxis: InteractiveDismissAxis?
    @State private var interactiveDismissOffset: CGSize = .zero

    /// Mini player morph state. `miniProgress` drives the whole full↔mini transform
    /// (0 = fullscreen, 1 = docked mini card). `miniCorner` is the docked corner; the live
    /// drag translation lives in `cardDrag` (isolated so it doesn't re-render the body).
    @State private var miniProgress: CGFloat = 0
    @State private var miniCorner: MiniPlayerCorner = .bottomTrailing
    /// Live docked-card drag translation. Held via `@State` so the body does NOT observe it —
    /// only `MiniCardDragLayer` does — keeping the drag from re-rendering the video subtree.
    @State private var cardDrag = MiniCardDragModel()
    /// Invalidates a pending "reveal chrome after expand" if the mode changes again first.
    @State private var expandControlsGeneration = 0

    private var isMiniCommitted: Bool { overlayMode == .mini }

    /// İki parmak pinch: 1x–4x; yakınlaştırınca tek parmakla sürükleyerek kadraj kaydırılabilir.
    /// Pinch & pan UIKit tarafında (`PlayerMediaKitTouchContainerView`); koordinat sistemi
    /// scaled view'a bağlı olmadığı için drag güvenilir. Pinch midpoint anchor için aşağıdaki
    /// `pinchAnchorState` kullanılır.
    @State private var videoPinchBase: CGFloat = 1
    /// Live-only pinch/pan values, isolated in an ObservableObject like `cardDrag` so
    /// per-frame gesture updates re-render only `VideoZoomPanLayer`, not this whole body.
    @State private var videoZoomPan = VideoZoomPanModel()
    @State private var videoPanCommitted: CGSize = .zero
    /// The fitted (aspect-ratio) layout size of the surface — its rendered size is this
    /// times `effectiveVideoScale`.
    @State private var videoViewportSize: CGSize = .zero
    /// The full container (screen) size the surface is centered in. Pan bounds are the
    /// overflow of the rendered surface past this, so panning never exposes the background.
    @State private var videoContainerSize: CGSize = .zero
    /// Extra scale applied in `.fill` mode to cover the screen (crop). 1 in fit/center.
    /// Kept in sync with the container size so the pan-clamp math uses the true render scale.
    @State private var videoAspectFillScale: CGFloat = 1
    @State private var pinchAnchorState: PinchAnchorState?

    /// Per-window pixel density; used for the 1:1 (`.center`) mapping. `UIScreen.main.scale`
    /// is wrong on external displays / multi-window and can collapse the surface to 1×1.
    @Environment(\.displayScale) private var displayScale

    /// Pinch başlarken çekilen snapshot: zoomu pinch midpoint'ten yapmak için offset
    /// hesaplamasına ihtiyaç duyulan tüm sabit değerler.
    private struct PinchAnchorState: Equatable {
        let screenMidpoint: CGPoint  // UIKit container (= playerChrome) koordinatları
        let containerCenter: CGPoint
        let startScale: CGFloat
        let startPanCommitted: CGSize
    }

    /// Live pinch/pan values only; mutating `@Published` here does not re-render
    /// `PlayerViewImpl.body` (held via plain `@State`, not `@StateObject`) — only
    /// `VideoZoomPanLayer` below, which observes it via `@ObservedObject`, does. Mirrors
    /// `MiniCardDragModel` in MiniPlayerSupport.swift for the same reason.
    private final class VideoZoomPanModel: ObservableObject {
        @Published var pinchLive: CGFloat = 1
        @Published var panLive: CGSize = .zero
    }

    /// Applies the live pinch/pan transform to the video surface. Observing `model`
    /// directly keeps per-frame gesture updates from re-rendering the whole chrome —
    /// only this layer re-evaluates while zooming/panning.
    private struct VideoZoomPanLayer<Content: View>: View {
        @ObservedObject var model: VideoZoomPanModel
        let pinchBase: CGFloat
        let zoomMax: CGFloat
        let panCommitted: CGSize
        let aspectFillScale: CGFloat
        let viewportSize: CGSize
        let containerSize: CGSize
        let pinchAnchor: PinchAnchorState?
        @ViewBuilder var content: Content

        private var zoomScale: CGFloat {
            min(max(pinchBase * model.pinchLive, 1), zoomMax)
        }

        private var effectiveScale: CGFloat {
            aspectFillScale * zoomScale
        }

        private var panBounds: CGSize {
            CGSize(
                width: max(0, (viewportSize.width * effectiveScale - containerSize.width) / 2),
                height: max(0, (viewportSize.height * effectiveScale - containerSize.height) / 2)
            )
        }

        private var pinchZoomOffset: CGSize {
            guard let s = pinchAnchor else { return .zero }
            let M = s.screenMidpoint
            let C = s.containerCenter
            let S0 = s.startScale
            let O0 = s.startPanCommitted
            let Px = (M.x - C.x - O0.width) / S0
            let Py = (M.y - C.y - O0.height) / S0
            let S = effectiveScale
            let Ox = M.x - C.x - S * Px
            let Oy = M.y - C.y - S * Py
            return CGSize(width: Ox - O0.width, height: Oy - O0.height)
        }

        private var effectiveOffset: CGSize {
            let rawX = panCommitted.width + model.panLive.width + pinchZoomOffset.width
            let rawY = panCommitted.height + model.panLive.height + pinchZoomOffset.height
            let maxX = panBounds.width
            let maxY = panBounds.height
            return CGSize(
                width: min(max(rawX, -maxX), maxX),
                height: min(max(rawY, -maxY), maxY)
            )
        }

        var body: some View {
            content
                .scaleEffect(effectiveScale, anchor: .center)
                .offset(effectiveOffset)
        }
    }

    /// Son yüklenen içerik; `streamId`/URL değişince önce bununla geçmiş kaydedilir (yeni struct alanları henüz güncellenmiş olabilir).
    @State private var historySaveTags: WatchHistoryTags?
    @State private var appliedPlaybackIdentity: String?
    /// Altyazı `update()` binary search + eşitlik kontrolü yapıyor, ama yine de her 120ms
    /// tetiklemek onChange closure kadar küçük bir yük. 200ms pencere imperceptible.

    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "another-iptv-player", category: "Playback")

    private let videoZoomMax: CGFloat = 4

    private var videoZoomScale: CGFloat {
        min(max(videoPinchBase * videoZoomPan.pinchLive, 1), videoZoomMax)
    }

    /// The true on-screen render scale of the video: the user pinch-zoom multiplied by the
    /// `.fill` cover scale. All pan-clamp / pinch-anchor math uses this so bounds are correct
    /// whether the extra scale came from a pinch or from fill-mode cropping.
    private var effectiveVideoScale: CGFloat {
        videoAspectFillScale * videoZoomScale
    }

    /// Max pan offset on each axis: half the amount the rendered surface (fitted × effective
    /// scale) overflows the container. Zero when the content fits, so panning never reveals
    /// the black background — correct for both pinch-zoom and `.fill` cropping. Using the
    /// container (not the fitted size) as the reference is what keeps Fill from over-panning.
    private var videoPanBounds: CGSize {
        CGSize(
            width: max(0, (videoViewportSize.width * effectiveVideoScale - videoContainerSize.width) / 2),
            height: max(0, (videoViewportSize.height * effectiveVideoScale - videoContainerSize.height) / 2)
        )
    }

    /// Yalnızca committed + live pan'ı valid range'e clamp eder. `VideoZoomPanLayer.effectiveOffset` tüm
    /// bileşenleri birleşik şekilde clamp ettiği için gesture sırasında kullanılmaz; pinch end'de
    /// committed pan'ı tekrar clamp etmek için `commitVideoPanClamp` kullanır.
    private var videoPanClamped: CGSize {
        let maxX = videoPanBounds.width
        let maxY = videoPanBounds.height
        let raw = CGSize(
            width: videoPanCommitted.width + videoZoomPan.panLive.width,
            height: videoPanCommitted.height + videoZoomPan.panLive.height
        )
        return CGSize(
            width: min(max(raw.width, -maxX), maxX),
            height: min(max(raw.height, -maxY), maxY)
        )
    }

    /// Pinch anchor (pinch midpoint'ten zoomlamak için) compensating offset.
    /// Scale center'dan olduğu için, parmak altında kalması istenen noktayı sabitlemek üzere
    /// delta döner. Pinch end'de değer `videoPanCommitted`'a bake edilir ve bu fonksiyon sıfır döner.
    private var videoPinchZoomOffset: CGSize {
        guard let s = pinchAnchorState else { return .zero }
        let M = s.screenMidpoint
        let C = s.containerCenter
        let S0 = s.startScale
        let O0 = s.startPanCommitted
        // Pinch başındaki content noktası (center'a göreli, unscaled):
        let Px = (M.x - C.x - O0.width) / S0
        let Py = (M.y - C.y - O0.height) / S0
        // Yeni ölçekte noktayı aynı ekran konumunda tutmak için gereken mutlak offset:
        let S = effectiveVideoScale
        let Ox = M.x - C.x - S * Px
        let Oy = M.y - C.y - S * Py
        // `videoPanCommitted` start değerine göre delta:
        return CGSize(width: Ox - O0.width, height: Oy - O0.height)
    }

    private var playbackPresentationKey: String {
        [title, subtitle ?? "", artworkURL?.absoluteString ?? "", isLiveStream ? "1" : "0"]
            .joined(separator: "\u{1e}")
    }

    private var showSeriesEpisodeSkip: Bool {
        type == "series" && (onPreviousEpisode != nil || onNextEpisode != nil)
    }

    private var showLiveChannelSkip: Bool {
        isLiveStream && (onPreviousChannel != nil || onNextChannel != nil)
    }

    private var showLiveChannelListButton: Bool {
        isLiveStream && !channelPanelSections.isEmpty && onToggleLiveChannelSidePanel != nil
    }

    private var showVODQueueSkip: Bool {
        !isLiveStream && type == "vod" && (onPreviousChannel != nil || onNextChannel != nil)
    }

    private var hasPlaybackFailure: Bool {
        !(player.playbackFailureMessage ?? "").isEmpty
    }

    /// Build 96 (W6, GAPS Player #3): the pre-establishment loader
    /// caption. The percent is the engine's own buffer-fill value
    /// (`cacheBufferingState`, clamped 0–100 — the value the debug
    /// formatter already printed as `%.0f%%`); while the engine
    /// reports 0 the honest fallback is the plain Loading label,
    /// never an invented number.
    private var loadingCaptionText: String {
        let pct = Int(max(0, min(100, player.cacheBufferingState)).rounded())
        if pct > 0 { return L("player.loading.percent", pct) }
        return L("common.loading")
    }

    /// Orta tuşta bekleme göstergesi: mpv `pause=no` olsa bile gerçek pipeline (`FILE_LOADED` / `PLAYBACK_RESTART`) gelene kadar.
    /// Bitişte `END_FILE` kurulum bayrağını sıfırlar; bu durumda yükleniyor değil yeniden oynat gösterilir.
    private var isCenterTransportLoading: Bool {
        if hasPlaybackFailure { return false }
        if player.state == .ended { return false }
        if player.isCastPresenting {
            // The phone engine is intentionally stopped throughout a remux cast;
            // consulting it would leave the spinner visible forever even while
            // the TV is playing. CastController is the active presentation source.
            if player.state == .buffering { return true }
            return player.castController?.isPlaybackEstablished != true
        }
        // Native AVPlayer external playback can report its phone-side layer as
        // buffering/not-established even though the Apple TV is already playing.
        // Once video external playback is active, that local layer must not drive
        // an endless spinner on the handset.
        if player.isAirPlayPlaybackActive { return false }
        if !player.engine.isReady { return true }
        if player.state == .buffering { return true }
        if !player.engine.isPlaybackEstablished { return true }
        return false
    }

    private var seriesRemoteCommandsKey: String {
        "\(streamId)|\(type)|\(canGoToPreviousEpisode ? "1" : "0")|\(canGoToNextEpisode ? "1" : "0")|\(onPreviousEpisode != nil)|\(onNextEpisode != nil)|\(canGoToPreviousChannel ? "1" : "0")|\(canGoToNextChannel ? "1" : "0")"
    }

    private var selectedAspectMode: VideoAspectMode {
        VideoAspectMode(rawValue: videoAspectModeRaw) ?? .fit
    }

    private var nextAspectMode: VideoAspectMode {
        let all = VideoAspectMode.allCases
        guard let idx = all.firstIndex(of: selectedAspectMode) else { return .fit }
        return all[(idx + 1) % all.count]
    }

    private var sourceVideoAspectRatio: CGFloat {
        let w = CGFloat(player.videoWidth)
        let h = CGFloat(player.videoHeight)
        guard w > 0, h > 0 else { return 16.0 / 9.0 }
        return w / h
    }

    /// The layout frame the video surface is given, at the source's natural aspect ratio.
    /// `.fit` and `.fill` both use this; `.fill` additionally applies `aspectFillScale` to
    /// the surface transform to cover the screen and crops the overflow.
    private func fittedVideoSize(in viewport: CGSize) -> CGSize {
        let vw = max(viewport.width, 0)
        let vh = max(viewport.height, 0)
        guard vw > 0, vh > 0 else { return .zero }
        if selectedAspectMode == .center, player.videoWidth > 0, player.videoHeight > 0 {
            // 1:1 pixel mapping; downscale only if the native size doesn't fit.
            let scale = max(displayScale, 1)
            let sourceWPoints = max(CGFloat(player.videoWidth) / scale, 1)
            let sourceHPoints = max(CGFloat(player.videoHeight) / scale, 1)
            let fit = min(vw / sourceWPoints, vh / sourceHPoints, 1)
            return CGSize(width: sourceWPoints * fit, height: sourceHPoints * fit)
        }
        // fit / fill (and center before real dimensions arrive): aspect-fit the source ratio.
        return aspectFittedSize(ratio: sourceVideoAspectRatio, in: CGSize(width: vw, height: vh))
    }

    /// Largest box of `ratio` that fits inside `viewport` (letterbox/pillarbox).
    private func aspectFittedSize(ratio: CGFloat, in viewport: CGSize) -> CGSize {
        let r = max(ratio, 0.01)
        if viewport.width / viewport.height > r {
            return CGSize(width: viewport.height * r, height: viewport.height)
        }
        return CGSize(width: viewport.width, height: viewport.width / r)
    }

    /// Cover scale for `.fill`: multiplies the fitted frame up until it covers the whole
    /// viewport (one axis matches, the other overflows and is clipped). 1 in fit/center.
    private func aspectFillScale(viewport: CGSize, fitted: CGSize) -> CGFloat {
        guard selectedAspectMode == .fill, fitted.width > 0, fitted.height > 0 else { return 1 }
        return max(viewport.width / fitted.width, viewport.height / fitted.height)
    }

    /// Aynı `PlayerView` örneğinde başka videoya geçişi tanır (`onAppear` yalnızca ilk açılışta çalışır).
    private var playbackIdentity: String {
        "\(streamId)\u{1e}\(url.absoluteString)"
    }

    private var displayedSliderPosition: Double {
        if isScrubbing { return scrubValue }
        if let locked = lockedSliderValue { return locked }
        let p = player.position
        guard p.isFinite else { return 0 }
        return Double(min(max(p, 0), 1))
    }

    private var effectiveSeekable: Bool {
        !isLiveStream && player.isSeekable
    }

    private var playbackDebugResolutionText: String {
        guard player.videoWidth > 0, player.videoHeight > 0 else { return "--" }
        return "\(player.videoWidth)x\(player.videoHeight)"
    }

    private var playbackDebugFpsText: String {
        let render = player.renderFPS
        let stream = player.streamFPS
        if render > 0, stream > 0 {
            return String(format: "%.2f/%.2f", render, stream)
        }
        if render > 0 { return String(format: "%.2f", render) }
        if stream > 0 { return String(format: "%.2f", stream) }
        return "--"
    }

    private var playbackDebugBitrateText: String {
        let values = bitrateSamples.map(\.bps).filter { $0 > 0 }
        guard !values.isEmpty else { return "--" }
        let avg = values.reduce(0, +) / Double(values.count)
        let minV = values.min() ?? avg
        let maxV = values.max() ?? avg
        return "\(formatBitrate(avg)) (\(formatBitrate(minV))-\(formatBitrate(maxV)))"
    }

    private var playbackDebugFramesText: String {
        "D:\(player.droppedFrameCount) R:\(player.delayedFrameCount)"
    }

    private var playbackDebugCacheText: String {
        let pct = max(0, min(100, player.cacheBufferingState))
        let sec = max(player.cacheDurationSeconds, 0)
        let ahead = max(player.cacheAheadSeconds, 0)
        let state: String
        switch player.state {
        case .buffering: state = "REFILL"
        case .playing: state = "OK"
        default: state = "IDLE"
        }
        return String(format: "BUF %@ A:%.1fs C:%.1fs %.0f%%", state, ahead, sec, pct)
    }

    private var playbackDebugAvSyncText: String {
        String(format: "AV %+0.3fs", player.avSyncSeconds)
    }

    private var playbackDebugNetText: String {
        let bps = max(player.networkSpeedBps, 0)
        return "NET \(formatBitrate(bps))/s"
    }

    private var playbackDebugCodecText: String {
        let hw = player.hwdecCurrent.isEmpty ? "sw" : player.hwdecCurrent
        let codec = player.videoCodecName.isEmpty ? "--" : player.videoCodecName
        let audio = player.audioCodecName.isEmpty ? "--" : player.audioCodecName
        let airPlay = player.isAirPlayVideoCapable ? "AP✓" : "AP✗"
        return "DEC \(hw) \(codec)/\(audio) \(airPlay)"
    }

    private var playbackDebugSeekText: String {
        let ms = player.seekLatencyMs
        return ms >= 0 ? "SEEK \(ms)ms" : "SEEK --"
    }

    // MARK: - Build 96 (W6, GAPS Player #16): stream-info values for users
    //
    // The user-invoked Stream Info panel used to print the debug
    // formatters verbatim ("BUF OK A:177.5s C:184.5s 0%",
    // "NET 5.23M/s", "DEC hw h264/aac AP✓") with two hard-coded
    // English labels. These formatters render the SAME published
    // engine numbers with localized labels and human units; the
    // raw shorthand formatters above now serve no user surface.

    /// Network throughput as a plain rate ("5.23M/s"), no prefix.
    private var streamInfoNetworkText: String {
        "\(formatBitrate(max(player.networkSpeedBps, 0)))/s"
    }

    /// Buffered-ahead as a duration ("3:04") from the published
    /// `cacheAheadSeconds` — the readable form of the debug
    /// formatter's `A:` field.
    private var streamInfoBufferText: String {
        formatMs(Int(max(player.cacheAheadSeconds, 0) * 1000))
    }

    /// One frame-rate number (the stream's own rate, falling back
    /// to the render rate), not the debug "render/stream" pair.
    private var streamInfoFpsText: String {
        let fps = player.streamFPS > 0 ? player.streamFPS : player.renderFPS
        return fps > 0 ? String(format: "%.0f", fps) : "--"
    }

    /// Codec names only ("h264 / aac") — no decoder-mode or
    /// AirPlay-capability shorthand.
    private var streamInfoCodecText: String {
        let video = player.videoCodecName.isEmpty ? "--" : player.videoCodecName
        let audio = player.audioCodecName.isEmpty ? "--" : player.audioCodecName
        return "\(video) / \(audio)"
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { displayedSliderPosition },
            set: { newVal in if isScrubbing { scrubValue = newVal } }
        )
    }

    private func performPlayerDismiss() {
        if let overlayDismiss = playerOverlayDismiss {
            overlayDismiss()
        } else {
            dismiss()
        }
    }

    /// Build 95 (lead, GAPS P0): the failure banner's Retry —
    /// re-runs this view's own load transition for the SAME
    /// identity (clearing the applied marker makes
    /// `applyPlaybackTransitionIfNeeded` perform the full load
    /// again, exactly as a re-zap to the same channel would).
    private func retryPlayback() {
        appliedPlaybackIdentity = nil
        applyPlaybackTransitionIfNeeded()
    }

    var body: some View {
        GeometryReader { geo in
            let containerSize = geo.size
            let outerSafeAreaInsets = geo.safeAreaInsets
            let clampedProgress = min(max(miniProgress, 0), 1)
            let card = miniCardRect(container: containerSize, safeArea: outerSafeAreaInsets)
            let t = miniTransform(progress: clampedProgress, card: card, container: containerSize)
            // Build 80 (fix round 1): the body chain is staged into
            // sub-expressions — the single-expression chain exceeded
            // the type-checker's budget (it gave up inside the
            // teardown onDisappear). Staging changes nothing that
            // renders: same views, same modifiers, same order.
            let playerStage1 = ZStack {
                // The whole mini-card group is repositioned by the live drag inside
                // `MiniCardDragLayer`, which is the ONLY view that re-renders while dragging —
                // the masked/scaled video below is evaluated once and merely re-offset, so the
                // picture is never re-processed (which used to glitch the video mid-drag).
                MiniCardDragLayer(model: cardDrag) {
                    ZStack {
                        // Card shadow, a cheap standalone rounded rect tracking the visible video
                        // card through the whole morph. The masked video layer never carries a
                        // shadow itself — re-shadowing that full-screen layer each frame as the
                        // mask animates caused judder/tremble. The opaque video lands on top of
                        // this fill; only the shadow spills out.
                        if clampedProgress > 0.01 {
                            let visibleCard = CGSize(width: t.maskSize.width * t.scale, height: t.maskSize.height * t.scale)
                            RoundedRectangle(
                                cornerRadius: MiniPlayerMetrics.cornerRadius * min(clampedProgress * 2.5, 1),
                                style: .continuous
                            )
                            .fill(Color.black)
                            .frame(width: visibleCard.width, height: visibleCard.height)
                            .shadow(color: .black.opacity(0.38 * Double(clampedProgress)),
                                    radius: 22 * clampedProgress, x: 0, y: 8 * clampedProgress)
                            .position(
                                x: containerSize.width / 2 + t.offset.width + interactiveDismissOffset.width,
                                y: containerSize.height / 2 + t.offset.height + interactiveDismissOffset.height
                            )
                            .allowsHitTesting(false)
                        }

                        // Player content, transformed toward the floating mini card as
                        // `miniProgress` grows. The mask crops the letterbox down to the card;
                        // scale/offset land the video on the card center. View identity is stable
                        // so playback never restarts.
                        ZStack {
                            Color.black
                                .ignoresSafeArea()

                            playerChromeAndVideo(outerSafeAreaInsets: outerSafeAreaInsets)
                        }
                        .background(Color.black)
                        .frame(width: containerSize.width, height: containerSize.height)
                        .mask(
                            RoundedRectangle(cornerRadius: t.cornerRadius, style: .continuous)
                                .frame(width: t.maskSize.width, height: t.maskSize.height)
                        )
                        .scaleEffect(t.scale)
                        .offset(
                            x: t.offset.width + interactiveDismissOffset.width,
                            y: t.offset.height + interactiveDismissOffset.height
                        )
                        .opacity(edgeBackOpacity(containerSize: containerSize))
                        .simultaneousGesture(
                            interactiveDismissDragGesture(
                                containerSize: containerSize,
                                safeAreaTop: geo.safeAreaInsets.top,
                                safeAreaBottom: geo.safeAreaInsets.bottom
                            )
                        )
                        // Once docked, stop the (visually card-sized but layout-full-screen)
                        // content from swallowing touches: SwiftUI `.mask` crops rendering only,
                        // not the hit region. `isMiniCommitted` only flips at commit, so the
                        // interactive pull-down morph is unaffected; card taps go to the chrome.
                        .allowsHitTesting(!isMiniCommitted)

                        // Floating mini card chrome (unscaled), tappable only once docked.
                        if clampedProgress > 0.01 {
                            MiniPlayerChrome(
                                player: player,
                                cornerRadius: MiniPlayerMetrics.cornerRadius,
                                isLoading: isCenterTransportLoading,
                                title: title,
                                isLiveStream: isLiveStream,
                                onExpand: { playerOverlayExpand?() },
                                onClose: { performPlayerDismiss() },
                                onDragChanged: { translation in
                                    handleMiniCardDragChanged(
                                        translation: translation,
                                        card: card, container: containerSize
                                    )
                                },
                                onDragEnded: { translation, velocity in
                                    handleMiniCardDragEnded(
                                        translation: translation, velocity: velocity,
                                        container: containerSize, safeArea: outerSafeAreaInsets
                                    )
                                }
                            )
                            .frame(width: card.width, height: card.height)
                            .position(x: card.midX, y: card.midY)
                            .opacity(miniChromeOpacity)
                            .allowsHitTesting(isMiniCommitted)
                        }
                    }
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
            // iPad / geniş yatay düzende durum çubuğunu kontrollerle aç-kapa yapmak üst güvenli alanı
            // değiştirir; GeometryReader yüksekliği sıçrar. Telefonda (compact) eski davranış korunur.
            // Mini kartta durum çubuğu her zaman görünür.
            .statusBarHidden(statusBarHiddenInCurrentMode)
        .onAppear {
            // Build 63 (owner, item 3): the player owns the
            // orientation lock while it is on screen (see
            // `applyPlayerOrientation`). Nothing else in the app
            // ever raised the browse portrait lock for the player,
            // so rotating the phone during playback did nothing.
            applyPlayerOrientation()
        }
        .onChange(of: overlayMode) { _, _ in
            applyPlayerOrientation()
        }
        .onChange(of: controlsLocked) { _, _ in
            // V2 screen lock freezes orientation too (item 3's
            // lock rule); unlocking hands rotation back to the
            // device.
            applyPlayerOrientation()
        }
        .onAppear {
            log.info("Opening player: \(title, privacy: .private)")
            resetTimer()
            player.setupAudioHandler()
            // Defer to the next run loop: the KSPlayer surface's view setup and
            // `play` can race within the same tick. First layout also relieves the main queue.
            DispatchQueue.main.async {
                applyPlaybackTransitionIfNeeded()
                armDefaultSleepTimerIfNeeded()
                applySelectedAspectMode(force: true)
                applySeriesEpisodeRemoteCommands()
                if let v = volumeBackupDuringChannelBrowser {
                    player.setVolume(v)
                    volumeBackupDuringChannelBrowser = nil
                }
            }
        }
        .onChange(of: playbackIdentity) { _, _ in
            cancelAutoAdvanceCountdown(resetEndHandling: true)
            applyPlaybackTransitionIfNeeded()
        }
        .onChange(of: overlayPresentationID) { _, _ in
            // The overlay deliberately preserves PlayerView identity so an active
            // AirPlay AVPlayer survives a source switch. Observe the host's explicit
            // presentation revision as a reliable handoff trigger; the identity guard
            // inside applyPlaybackTransitionIfNeeded prevents duplicate loads.
            cancelAutoAdvanceCountdown(resetEndHandling: true)
            applyPlaybackTransitionIfNeeded()
        }
        .onChange(of: videoAspectModeRaw) { _, _ in
            applySelectedAspectMode()
            showAspectToast()
        }
        .onReceive(player.$position.removeDuplicates()) { newPos in
            guard newPos.isFinite else { return }
            if isScrubbing { return }
            if let locked = lockedSliderValue {
                if abs(Double(newPos) - locked) < 0.035 {
                    DispatchQueue.main.async {
                        lockedSliderValue = nil
                    }
                }
                return
            }
        }
            let playerStage2 = playerStage1
        .onChange(of: playbackPresentationKey) { _, _ in
            player.setPlaybackPresentation(makePresentation())
        }
        // Build 61 (FA, X5): the zap event bumps the sweep trigger;
        // the sweep itself lives in the chrome layer (see
        // playerChromeAndVideo) and never touches the load path.
        .onReceive(NotificationCenter.default.publisher(for: .superXLiveZap)) { _ in
            zapSweepTrigger += 1
        }
        .onDisappear {
            // Build 63 (item 3): hand the browse portrait lock back.
            restoreBrowseOrientation()
        }
        .onDisappear {
            timer?.invalidate()
            saveHistoryTimer?.invalidate()
            // Save under the applied playback identity, not the (possibly newer)
            // incoming props — mirrors the timer path above.
            saveWatchHistory(tags: historySaveTags)
            player.teardown()
        }
            return playerStage2
        .onChange(of: activeGlassPanel) { _, panel in
            // Same guard the old track-settings sheet's onChange
            // carried: an open panel cancels any in-flight
            // interactive-dismiss tracking.
            if panel != nil { resetInteractiveDismissTracking() }
        }
        .onChange(of: subtitlePanelDraft) { _, newDraft in
            // Build 94 (B4): LIVE subtitle preview — while the
            // appearance glass panel is open, every draft change is
            // applied to the playing video immediately (this also
            // persists the settings and applies the delay, exactly
            // what the sheet's Apply button used to do).
            player.applySubtitleAppearanceSettings(newDraft)
        }
        .onChange(of: player.isSeekable) { _, _ in checkAndPerformResume() }
        .onChange(of: player.durationMs) { _, _ in checkAndPerformResume() }
        .onAppear { startSaveHistoryTimer() }
        .onChange(of: seriesRemoteCommandsKey) { _, _ in
            applySeriesEpisodeRemoteCommands()
        }
        .onChange(of: player.videoBitrate) { _, newValue in
            appendBitrateSample(newValue)
        }
        .onChange(of: player.state) { _, newState in
            if newState == .ended {
                startAutoAdvanceCountdownIfEligible()
            } else {
                cancelAutoAdvanceCountdown(resetEndHandling: true)
            }
        }
        .onChange(of: overlayMode) { _, newMode in
            expandControlsGeneration &+= 1
            let gen = expandControlsGeneration
            switch newMode {
            case .mini:
                // The gesture path already animated `miniProgress`; here only settle chrome.
                // Covers any external minimize too.
                timer?.invalidate()
                if showControls { showControls = false }
                if miniProgress < 0.999 {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) { miniProgress = 1 }
                }
            case .fullscreen:
                cardDrag.offset = .zero
                cardDrag.dismissOpacity = 1
                // Keep the (heavy) fullscreen chrome hidden during the grow so its layout doesn't
                // run every animation frame and make the expand judder. Near-critical damping
                // (0.96) also avoids a scale overshoot at the end. Reveal chrome once settled.
                timer?.invalidate()
                showControls = false
                withAnimation(.spring(response: 0.42, dampingFraction: 0.96)) { miniProgress = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.44) {
                    guard gen == expandControlsGeneration else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
                    resetTimer()
                }
            }
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Otomatik geçiş yalnız dizilerde ve gerçekten gidilecek bir sonraki bölüm varken.
    private var isAutoAdvanceEligible: Bool {
        autoPlayNextEpisode && type == "series" && !isLiveStream
            && canGoToNextEpisode && onNextEpisode != nil
    }

    /// Build 96 (W6, GAPS Player #4): the post-end surface renders
    /// only when playback is genuinely over — non-live, state
    /// `.ended`, no failure banner owning the screen, no
    /// auto-advance countdown running, no glass panel or lock over
    /// it. Chrome state only; nothing here touches the load path.
    private var shouldShowStreamEndedSurface: Bool {
        player.state == .ended && !isLiveStream && !hasPlaybackFailure
            && autoAdvanceSecondsRemaining == nil
            && activeGlassPanel == nil && !controlsLocked
    }

    /// Replay from the post-end surface: the exact seek-to-0 the
    /// seek pill performs (`player.seek(to:)` fraction path),
    /// followed by play through the centre button's own action.
    private func replayFromEndedSurface() {
        player.seek(to: 0)
        if !player.isPlaying {
            player.togglePlayPause()
        }
    }

    private func startAutoAdvanceCountdownIfEligible() {
        guard isAutoAdvanceEligible, !autoAdvanceHandledForCurrentEnd,
              autoAdvanceSecondsRemaining == nil else { return }
        autoAdvanceHandledForCurrentEnd = true
        autoAdvanceToken &+= 1
        let token = autoAdvanceToken
        withAnimation(.easeOut(duration: 0.25)) {
            // Build 96 (W6, GAPS Player #14): 5 s was too short to
            // read and cancel; 8 s sits in the top-tier 8–15 s
            // range while staying inside the sleep timer's 10 s
            // end-of-episode watch window (PlaybackSleepTimer), so
            // an armed end-of-episode timer still catches the
            // auto-advance start it exists to stop.
            autoAdvanceSecondsRemaining = 8
        }
        scheduleAutoAdvanceTick(token: token)
    }

    private func scheduleAutoAdvanceTick(token: UInt64) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard token == autoAdvanceToken,
                  let remaining = autoAdvanceSecondsRemaining else { return }
            if remaining <= 1 {
                triggerAutoAdvance()
            } else {
                autoAdvanceSecondsRemaining = remaining - 1
                scheduleAutoAdvanceTick(token: token)
            }
        }
    }

    private func triggerAutoAdvance() {
        autoAdvanceToken &+= 1
        withAnimation(.easeOut(duration: 0.2)) {
            autoAdvanceSecondsRemaining = nil
        }
        onNextEpisode?()
    }

    private func cancelAutoAdvanceCountdown(resetEndHandling: Bool = false) {
        autoAdvanceToken &+= 1
        if autoAdvanceSecondsRemaining != nil {
            withAnimation(.easeOut(duration: 0.2)) {
                autoAdvanceSecondsRemaining = nil
            }
        }
        if resetEndHandling { autoAdvanceHandledForCurrentEnd = false }
    }

    private func applySeriesEpisodeRemoteCommands() {
        switch type {
        case "series":
            player.configureSeriesEpisodeSkipping(
                canPrevious: canGoToPreviousEpisode,
                canNext: canGoToNextEpisode,
                onPrevious: onPreviousEpisode,
                onNext: onNextEpisode
            )
        default:
            // Canlı TV: kanal atlama için skip'i kapat, prev/next göster.
            // Filmler (vod): skip her zaman açık; prev/next film kuyruğu Control Center'a yansımaz.
            player.configureSeriesEpisodeSkipping(
                canPrevious: canGoToPreviousChannel,
                canNext: canGoToNextChannel,
                onPrevious: onPreviousChannel,
                onNext: onNextChannel,
                swapSkipForNav: isLiveStream
            )
        }
    }

    // MARK: - Build 63 (item 3): device-rotation following

    /// The orientation rule the owner asked for: while the player
    /// is FULLSCREEN and the V2 screen lock is OFF, the interface
    /// follows the device (rotate to landscape → fullscreen
    /// landscape; rotate back → portrait). Screen lock ON freezes
    /// the CURRENT orientation, exactly the pre-63 behaviour of a
    /// locked player. The mini player and every non-player surface
    /// stay under the browse lock (portrait on iPhone). iPad is
    /// untouched (its browse lock already allows rotation).
    /// Playback semantics and the V1–V6 control layout are not
    /// touched — this only drives `AppDelegate.orientationLock`,
    /// the app's existing orientation plumbing.
    private func applyPlayerOrientation() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        if overlayMode == .mini {
            AppDelegate.setOrientationLock(
                AppDelegate.browseOrientationLock,
                forceOrientation: .portrait
            )
            return
        }
        if controlsLocked {
            let scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }.first
            switch scene?.interfaceOrientation {
            case .landscapeLeft:
                AppDelegate.setOrientationLock(.landscapeLeft)
            case .landscapeRight:
                AppDelegate.setOrientationLock(.landscapeRight)
            default:
                AppDelegate.setOrientationLock(.portrait)
            }
        } else {
            AppDelegate.setOrientationLock(.allButUpsideDown)
        }
    }

    private func restoreBrowseOrientation() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        AppDelegate.setOrientationLock(
            AppDelegate.browseOrientationLock,
            forceOrientation: .portrait
        )
    }

    private func applyPlaybackTransitionIfNeeded() {
        guard appliedPlaybackIdentity != playbackIdentity else { return }
        if let tags = historySaveTags {
            saveWatchHistory(tags: tags)
        }
        // Build 64 (A3-iii): the FIRST load of this presentation
        // (no identity applied yet) is a fresh user-initiated load
        // — mark it so a ladder wait shows the visible reconnecting
        // state instead of a silent spinner. Later transitions on
        // the preserved controller (zaps, episode switches) are
        // the replacement loads the ladder was built for.
        if appliedPlaybackIdentity == nil {
            player.markNextLoadAsFreshPresentation()
        }
        appliedPlaybackIdentity = playbackIdentity
        historySaveTags = WatchHistoryTags(
            playlistId: playlistId,
            streamId: streamId,
            type: type,
            seriesId: seriesId,
            title: title,
            secondaryTitle: subtitle,
            imageURL: artworkURL?.absoluteString,
            containerExtension: containerExtension
        )

        // KSOptions.startPlayTime (the `startSeconds` we pass) is honored ONLY by the
        // FFmpeg engine — the AVPlayer path (mp4/m4v/mov/HLS) ignores it, which used to
        // restart VOD resume at 0:00. For AVPlayer-native containers, leave
        // hasInitialSeeked false so checkAndPerformResume() seeks once the item is seekable.
        let usesFFmpegStartTime = KSPlayerEngine.prefersFFmpegFirst(for: url)
        let shouldStartFromResume = !isLiveStream && (resumeTimeMs ?? 0) > 5000
        hasInitialSeeked = shouldStartFromResume && usesFFmpegStartTime
        bitrateSamples.removeAll()
        isScrubbing = false
        scrubValue = 0
        lockedSliderValue = nil
        sliderUnlockGeneration += 1
        isFastForwarding = false
        player.setRate(1.0)
        videoPinchBase = 1
        videoZoomPan.pinchLive = 1
        videoPanCommitted = .zero

        // Build 95 (security): log the stream id only — the full
        // playback identity embeds the stream URL, which carries
        // the provider credentials for Xtream sources.
        log.info("Load playback: \(self.streamId, privacy: .public)")
        player.setImportedSubtitleContext(
            contentKey: ImportedSubtitleStore.contentKey(
                playlistId: playlistId, type: type, streamId: streamId
            )
        )
        let initialStartSeconds: TimeInterval? =
            (shouldStartFromResume && usesFFmpegStartTime) ? Double(resumeTimeMs ?? 0) / 1000.0 : nil
        if let initialStartSeconds {
            log.info("Starting playback with mpv start option: \(initialStartSeconds, privacy: .public)s")
        }
        player.play(
            url: url, startSeconds: initialStartSeconds, isLiveStream: isLiveStream,
            userAgent: userAgent, referrer: referrer, customHeaders: customHeaders
        )
        // === Build 61 (FA, H1): audio-only for live channels. ===
        // This present site is the one place that knows BOTH the
        // channel identity (playlistId + streamId) and the active
        // engine — `KSPlayerEngine.load` receives neither. On every
        // presentation / zap the store's effective state for THIS
        // channel is applied: on suspends video decoding on the
        // engine just loaded; off restores it (channel change /
        // unset). Live Xtream channels only — the store is keyed
        // by the provider's Int stream id; M3U string ids and all
        // non-live content are untouched.
        if isLiveStream, type == "live", let liveStreamId = Int(streamId) {
            player.engine.setVideoDecodingSuspended(
                AudioOnlyStore.shared.isEnabled(playlistId: playlistId, streamId: liveStreamId)
            )
        }
        // === End FA H1 ===
        // Coordinator wiring (build 61, Item 9): keep a connected Cast
        // receiver in sync with the stream this player just loaded.
        GoogleCastService.shared.updateNowPlaying(url: url, title: title, isLive: isLiveStream)
        applySelectedAspectMode(force: true)
        player.setPlaybackPresentation(makePresentation())
        applySeriesEpisodeRemoteCommands()
    }

    /// Build 61 (FA, F-1/Z5): the settings pickers' "Default sleep
    /// timer" (`player.defaultSleepTimerMinutes`) is the V1 sleep
    /// row's SESSION default. It is applied once, when the player
    /// presents: a stored default > 0 arms B4's PlaybackSleepTimer
    /// with that many minutes — but only when no timer is already
    /// active, so a timer the user armed (here or in a previous
    /// presentation that is still counting down) is never reset,
    /// and a default of 0 (Off) changes nothing.
    private func armDefaultSleepTimerIfNeeded() {
        let minutes = UserDefaults.standard.integer(forKey: "player.defaultSleepTimerMinutes")
        guard minutes > 0, sleepTimer.mode == .off else { return }
        sleepTimer.arm(minutes: minutes, player: player)
    }

    private func checkAndPerformResume() {
        guard !isLiveStream else { return }
        guard !hasInitialSeeked, player.isSeekable, player.durationMs > 0,
              let resumeTime = resumeTimeMs, resumeTime > 5000 else { return }
        let pos = Float(Double(resumeTime) / Double(player.durationMs))
        log.info("Seeking to resumeTimeMs: \(resumeTime) (pos: \(pos))")
        player.seek(to: min(max(pos, 0), 1))
        hasInitialSeeked = true
    }

    private func startSaveHistoryTimer() {
        saveHistoryTimer?.invalidate()
        saveHistoryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            // The closure captures the view struct from onAppear, freezing plain props
            // (streamId, title, …) at first render. historySaveTags is @State, so it
            // stays live across in-place episode switches — without it, episode 2's
            // position would be written into episode 1's history row.
            if player.isPlaying, let tags = historySaveTags {
                saveWatchHistory(tags: tags)
            }
        }
    }

    private func applySpeedHoldBegan() {
        guard speedUpOnLongPress else { return }
        guard player.isPlaying, videoZoomScale <= 1.02, !isScrubbing,
              interactiveDismissAxis == nil else { return }
        resetTimer()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            isFastForwarding = true
        }
        player.setRate(2.0)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private func applySpeedHoldEnded() {
        guard isFastForwarding else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            isFastForwarding = false
        }
        player.setRate(1.0)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func cancelSpeedHoldBecauseDismissDragRecognized() {
        if isFastForwarding {
            applySpeedHoldEnded()
        }
    }

    private func resetInteractiveDismissTracking() {
        interactiveDismissAxis = nil
        interactiveDismissOffset = .zero
    }

    private func resetInteractiveDismissTrackingWithAnimation() {
        interactiveDismissAxis = nil
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            interactiveDismissOffset = .zero
        }
    }

    private func startsInteractiveEdgeBack(start: CGPoint, containerWidth: CGFloat) -> Bool {
        let margin: CGFloat = 36
        switch layoutDirection {
        case .rightToLeft:
            return start.x > containerWidth - margin
        default:
            return start.x < margin
        }
    }

    /// Aşağı çekerek kapatmayı yalnızca jestin başladığı nokta “krom” bölgelerindeyse bastır (yan parlaklık/ses,
    /// üst/alt düğme ve zaman çubuğu). Ortadan aşağı kaydırma kontroller açıkken de çalışır.
    private func interactiveDismissShouldSuppressPullDown(
        start: CGPoint,
        containerWidth: CGFloat,
        containerHeight: CGFloat,
        safeAreaBottom: CGFloat
    ) -> Bool {
        // Only the on-screen controls (edge sliders / top & bottom chrome) need protecting
        // from an accidental pull-down. With the chrome hidden — the normal viewing state —
        // pull-down works from anywhere, so it never feels like a restricted zone.
        guard showControls else { return false }
        let w = max(containerWidth, 1)
        let h = max(containerHeight, 1)

        let sideMargin: CGFloat = 110
        if start.x <= sideMargin || start.x >= w - sideMargin {
            return true
        }

        let topChrome: CGFloat = 96
        if start.y <= topChrome {
            return true
        }

        let bottomChrome = safeAreaBottom + 168
        if start.y >= h - bottomChrome {
            return true
        }

        return false
    }

    /// Üst kenar: Kontrol Merkezi / Bildirimler / durum alanı jestleri; oynatıcı kapatmayı tetiklemesin.
    private func interactiveDismissTopSystemGestureBandHeight(
        safeAreaTop: CGFloat,
        containerHeight: CGFloat
    ) -> CGFloat {
        let h = max(containerHeight, 1)
        let minBand: CGFloat = 72
        let fromSafe = safeAreaTop + 40
        return min(max(fromSafe, minBand), h * 0.28)
    }

    private func interactiveDismissStartedInTopSystemGestureBand(
        start: CGPoint,
        containerHeight: CGFloat,
        safeAreaTop: CGFloat
    ) -> Bool {
        start.y <= interactiveDismissTopSystemGestureBandHeight(
            safeAreaTop: safeAreaTop,
            containerHeight: containerHeight
        )
    }

    /// Fade only for the horizontal edge-back swipe. The pull-down axis no longer fades;
    /// it morphs into the mini card instead.
    private func edgeBackOpacity(containerSize: CGSize) -> Double {
        let w = max(containerSize.width, 1)
        let vx = Double(abs(interactiveDismissOffset.width)) / Double(w)
        let combined = min(0.55, vx * 0.32)
        return max(0.38, 1.0 - combined)
    }

    // MARK: - Mini player geometry & morph

    /// Fullscreen chrome fades out over the first quarter of the minimize morph so the
    /// controls don't ride the shrinking card.
    private var fullChromeOpacity: Double {
        Double(1 - min(max(miniProgress, 0) / 0.25, 1))
    }

    /// Mini card chrome fades in over the last third of the morph.
    private var miniChromeOpacity: Double {
        Double(max(0, min(1, (miniProgress - 0.65) / 0.35)))
    }

    private var statusBarHiddenInCurrentMode: Bool {
        if isMiniCommitted { return false }
        return horizontalSizeClass == .compact ? !showControls : true
    }

    /// Vertical finger travel that maps to a full minimize (before velocity projection).
    private func pullDownDragDistance(container: CGSize) -> CGFloat {
        max(container.height * 0.32, 180)
    }

    /// Rest frame of the mini card in the GeometryReader's coordinate space, for the
    /// currently docked corner.
    private func miniCardRect(container: CGSize, safeArea: EdgeInsets) -> CGRect {
        let fitted = fittedVideoSize(in: container)
        let aspect = fitted.height > 0 ? fitted.width / fitted.height : 16.0 / 9.0
        // Reserve only the tab-bar height on compact widths. The home-indicator safe area is
        // already contained within the tab bar's region here, so adding `safeArea.bottom` on top
        // lifted the card well above the bar instead of resting it directly on top.
        let bottomInset = isCompactWidth ? MiniPlayerMetrics.tabBarAllowance : 0
        // Bound the card height to the free vertical space so it always floats fully on-screen
        // above the tab bar (matters for portrait video in a short/landscape container).
        let maxHeight = max(
            80,
            min(container.height * 0.42,
                container.height - safeArea.top - bottomInset - MiniPlayerMetrics.margin * 2)
        )
        let size = MiniPlayerMetrics.cardSize(container: container, videoAspect: aspect, maxHeight: maxHeight)
        let origin = MiniPlayerMetrics.cardOrigin(
            corner: miniCorner, size: size, container: container,
            safeArea: safeArea, bottomInset: bottomInset
        )
        return CGRect(origin: origin, size: size)
    }

    /// Scale / offset / mask / corner radius for the player content at morph progress `p`.
    /// The transform lands the *video* (not the letterboxed screen) onto the card. The mask
    /// starts generously oversized so the fullscreen state never clips the safe-area bleed.
    private func miniTransform(
        progress p: CGFloat, card: CGRect, container: CGSize
    ) -> (scale: CGFloat, offset: CGSize, maskSize: CGSize, cornerRadius: CGFloat) {
        let fitted = fittedVideoSize(in: container)
        let fh = max(fitted.height, 1)
        // Minimize must never scale content UP. Clamping guards the degenerate window where
        // .center aspect mode reports a 1×1 fitted size before the stream dimensions arrive.
        let targetScale = min(card.height / fh, 1)
        let scale = miniLerp(1, targetScale, p)

        // Oversized at p=0 (no clip); shrinks to the card slot (in pre-scale points) at p=1.
        let bleed: CGFloat = 160
        let maskSize = CGSize(
            width: miniLerp(container.width + bleed * 2, card.width / max(targetScale, 0.01), p),
            height: miniLerp(container.height + bleed * 2, card.height / max(targetScale, 0.01), p)
        )

        let containerCenter = CGPoint(x: container.width / 2, y: container.height / 2)
        let offset = CGSize(
            width: miniLerp(0, card.midX - containerCenter.x, p),
            height: miniLerp(0, card.midY - containerCenter.y, p)
        )
        // Corner radius is applied pre-scale, so divide by scale to keep it visually constant.
        let cornerRadius = MiniPlayerMetrics.cornerRadius * min(p * 2.5, 1) / max(scale, 0.01)
        return (scale, offset, maskSize, cornerRadius)
    }

    private func nearestCorner(toCenter c: CGPoint, container: CGSize) -> MiniPlayerCorner {
        let left = c.x < container.width / 2
        let top = c.y < container.height / 2
        switch (top, left) {
        case (true, true): return .topLeading
        case (true, false): return .topTrailing
        case (false, true): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }

    /// Commit the pull-down gesture into the mini card, seeding the spring with the
    /// gesture's exit velocity so a flick feels continuous. Falls back to the old
    /// slide-off dismiss when there is no overlay host to minimize into.
    private func commitMinimize(velocity: CGFloat, distance: CGFloat, containerHeight: CGFloat) {
        guard let minimize = playerOverlayMinimize else {
            withAnimation(.easeIn(duration: 0.18)) {
                interactiveDismissOffset = CGSize(width: 0, height: containerHeight + 60)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                performPlayerDismiss()
            }
            return
        }
        timer?.invalidate()
        showControls = false
        let remaining = max(1, (1 - miniProgress) * distance)
        // Seed the spring with the gesture's normalized velocity (clamped so a release near
        // the end doesn't produce an absurd initial velocity).
        let springV = min(max(Double(velocity) / Double(remaining), -25), 25)
        withAnimation(.interpolatingSpring(stiffness: 320, damping: 30, initialVelocity: springV)) {
            miniProgress = 1
        }
        minimize()
    }

    private func handleMiniCardDragChanged(
        translation: CGSize, card: CGRect, container: CGSize
    ) {
        // Mutate the isolated model directly — the body does not observe it, so only
        // `MiniCardDragLayer` re-renders and the video is left untouched. Offset and fade are set
        // together so the whole card group moves and dims in the same tick (no lockstep drift).
        cardDrag.offset = translation
        let center = CGPoint(x: card.midX + translation.width, y: card.midY + translation.height)
        let frac = MiniPlayerDismissPolicy.offscreenFraction(
            center: center, card: card.size, container: container
        )
        cardDrag.dismissOpacity = MiniPlayerDismissPolicy.liveOpacity(offscreenFraction: frac)
    }

    private func handleMiniCardDragEnded(
        translation: CGSize, velocity: CGSize, container: CGSize, safeArea: EdgeInsets
    ) {
        let card = miniCardRect(container: container, safeArea: safeArea)
        let draggedCenter = CGPoint(
            x: card.midX + translation.width,
            y: card.midY + translation.height
        )

        // Dismiss ONLY when the card has actually been dragged out of the app — half of it past a
        // left, right, or bottom edge at the moment of release. This is position-only on purpose:
        // a quick flick that doesn't physically leave the screen must re-dock, not close (a fast
        // horizontal swipe from a top corner used to close via velocity projection). The top edge
        // is excluded by `offscreenFraction`, so an upward drag always re-docks.
        let liveFrac = MiniPlayerDismissPolicy.offscreenFraction(
            center: draggedCenter, card: card.size, container: container
        )
        if liveFrac >= MiniPlayerDismissPolicy.releaseFraction {
            dismissMiniCardOffscreen(
                draggedCenter: draggedCenter, card: card, container: container
            )
            return
        }

        // Not dismissed → settle to the nearest corner. Velocity still projects the *corner*
        // choice so a flick toward a corner snaps there, but it can no longer trigger a close.
        let projected = CGPoint(
            x: draggedCenter.x + velocity.width * 0.12,
            y: draggedCenter.y + velocity.height * 0.12
        )
        let target = nearestCorner(toCenter: projected, container: container)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            miniCorner = target
            cardDrag.offset = .zero
            cardDrag.dismissOpacity = 1
        }
    }

    /// Slide the card the rest of the way off whichever edge it has cleared most, fade it out,
    /// then tear the player down. The exit direction continues the user's own drag rather than
    /// snapping to a fixed side.
    private func dismissMiniCardOffscreen(
        draggedCenter: CGPoint, card: CGRect, container: CGSize
    ) {
        let halfW = card.width / 2
        let offLeft = halfW - draggedCenter.x
        let offRight = draggedCenter.x + halfW - container.width
        let offBottom = draggedCenter.y + card.height / 2 - container.height

        var exit = cardDrag.offset
        // Continue off whichever edge the card has already left the most.
        if offBottom >= max(offLeft, offRight) {
            exit.height += container.height - draggedCenter.y + card.height
        } else if offLeft >= offRight {
            exit.width -= draggedCenter.x + card.width
        } else {
            exit.width += container.width - draggedCenter.x + card.width
        }

        withAnimation(.easeIn(duration: 0.2)) {
            cardDrag.offset = exit
            cardDrag.dismissOpacity = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            performPlayerDismiss()
        }
    }

    private func interactiveDismissDragGesture(
        containerSize: CGSize,
        safeAreaTop: CGFloat,
        safeAreaBottom: CGFloat
    ) -> some Gesture {
        DragGesture(minimumDistance: 22, coordinateSpace: .local)
            .onChanged { value in
                if isMiniCommitted { return }  // mini card handles its own gestures
                if activeGlassPanel != nil { return }
                if videoZoomScale > 1.02 || isScrubbing { return }
                // While a 2x speed-hold is active it owns the touch until finger-up; the
                // dismiss drag must not fight it (was the "drag-down vs long-press" conflict).
                if isFastForwarding { return }

                let start = value.startLocation
                let t = value.translation
                let w = max(containerSize.width, 1)
                let h = max(containerSize.height, 1)
                let startedInTopSystemBand = interactiveDismissStartedInTopSystemGestureBand(
                    start: start,
                    containerHeight: h,
                    safeAreaTop: safeAreaTop
                )

                if interactiveDismissAxis == nil {
                    if startsInteractiveEdgeBack(start: start, containerWidth: w) {
                        if !startedInTopSystemBand {
                            let correctDirection =
                                (layoutDirection == .leftToRight && t.width > 12)
                                || (layoutDirection == .rightToLeft && t.width < -12)
                            if correctDirection, abs(t.width) + 8 >= abs(t.height) {
                                interactiveDismissAxis = .edgeBack
                            }
                        }
                    }
                    if interactiveDismissAxis == nil,
                       FullscreenPlayerPullDownPolicy.shouldActivate(translation: t),
                       !interactiveDismissShouldSuppressPullDown(
                        start: start,
                        containerWidth: w,
                        containerHeight: h,
                        safeAreaBottom: safeAreaBottom
                       ),
                       !startedInTopSystemBand
                    {
                        interactiveDismissAxis = .pullDown
                    }
                }

                switch interactiveDismissAxis {
                case .edgeBack:
                    if layoutDirection == .leftToRight {
                        interactiveDismissOffset = CGSize(width: max(0, t.width), height: 0)
                    } else {
                        interactiveDismissOffset = CGSize(width: min(0, t.width), height: 0)
                    }
                case .pullDown:
                    // Drive the mini-player morph directly with the finger.
                    let dist = pullDownDragDistance(container: containerSize)
                    miniProgress = FullscreenPlayerPullDownPolicy.progress(
                        translationHeight: t.height,
                        fullDistance: dist
                    )
                case .none:
                    break
                }

                if interactiveDismissAxis != nil {
                    cancelSpeedHoldBecauseDismissDragRecognized()
                }
            }
            .onEnded { value in
                if isMiniCommitted { return }
                if activeGlassPanel != nil {
                    resetInteractiveDismissTracking()
                    return
                }

                let axis = interactiveDismissAxis
                guard videoZoomScale <= 1.02, !isScrubbing else {
                    resetInteractiveDismissTrackingWithAnimation()
                    if miniProgress > 0 {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { miniProgress = 0 }
                    }
                    return
                }

                guard let axis else {
                    if interactiveDismissOffset != .zero {
                        resetInteractiveDismissTrackingWithAnimation()
                    }
                    return
                }

                let t = value.translation
                let pred = value.predictedEndTranslation
                let cw = max(containerSize.width, 1)
                let ch = max(containerSize.height, 1)

                interactiveDismissAxis = nil
                switch axis {
                case .edgeBack:
                    let progressed = layoutDirection == .leftToRight ? t.width : -t.width
                    let predProg = layoutDirection == .leftToRight ? pred.width : -pred.width
                    if progressed > min(cw * 0.28, 130) || predProg > 200 {
                        let targetX: CGFloat = layoutDirection == .leftToRight ? cw + 60 : -(cw + 60)
                        withAnimation(.easeIn(duration: 0.18)) {
                            interactiveDismissOffset = CGSize(width: targetX, height: 0)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            performPlayerDismiss()
                        }
                    } else {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                            interactiveDismissOffset = .zero
                        }
                    }
                case .pullDown:
                    // A flick can commit only after meaningful travel; tiny fast touch
                    // drift must never throw the player into the mini card.
                    let dist = pullDownDragDistance(container: containerSize)
                    let vy = value.velocity.height
                    let projected = FullscreenPlayerPullDownPolicy.progress(
                        translationHeight: value.predictedEndTranslation.height,
                        fullDistance: dist
                    )
                    let commitMini = FullscreenPlayerPullDownPolicy.shouldCommit(
                        progress: miniProgress,
                        projectedProgress: projected,
                        velocityY: vy
                    )
                    if commitMini {
                        commitMinimize(
                            velocity: vy,
                            distance: FullscreenPlayerPullDownPolicy.activeDistance(
                                fullDistance: dist
                            ),
                            containerHeight: ch
                        )
                    } else {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                            miniProgress = 0
                        }
                    }
                }
            }
    }

    // MARK: - Player surface

    private func playerChromeAndVideo(outerSafeAreaInsets: EdgeInsets) -> some View {
        GeometryReader { geo in
            let fittedSize = fittedVideoSize(in: geo.size)
            ZStack {
                MPVolumeViewHost(bridge: systemVolumeBridge)
                    .frame(width: 120, height: 48)
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(-10)

                HiddenAirPlayRoutePicker(trigger: airPlayPickerSignal)
                    .frame(width: 44, height: 44)
                    .opacity(0.001)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .zIndex(-10)

                ZStack {
                    VideoZoomPanLayer(
                        model: videoZoomPan,
                        pinchBase: videoPinchBase,
                        zoomMax: videoZoomMax,
                        panCommitted: videoPanCommitted,
                        aspectFillScale: videoAspectFillScale,
                        viewportSize: videoViewportSize,
                        containerSize: videoContainerSize,
                        pinchAnchor: pinchAnchorState
                    ) {
                        ZStack {
                            if let cast = player.castController {
                                KSPlayerVideoSurface(
                                    engine: player.engine,
                                    cast: cast,
                                    manualPiPTrigger: pipManualSignal,
                                    pipEnabled: pipEnabled,
                                    continuePlayingInBackground: continuePlayingInBackground
                                )
                                .id("KSPlaybackSurface")
                            }
                        }
                        .frame(width: fittedSize.width, height: fittedSize.height)
                    }
                }
                // Clip to the screen so the `.fill` crop never bleeds past the viewport into
                // the chrome. Only Fill overflows, so the clip (an offscreen compositing pass
                // that was adding jank on open / pull-down) is skipped in fit/center.
                .frame(width: geo.size.width, height: geo.size.height)
                .modifier(ConditionalClip(active: selectedAspectMode == .fill))
                .allowsHitTesting(false)  // tüm touch UIKit overlay'de; video katmanı hit-test almaz
                .zIndex(0)

                // Tap/pinch/pan UIKit overlay'inde. Pinch midpoint callback ile zoom anchor
                // offset hesaplanır; pan yalnızca zoomluyken enabled.
                PlayerMediaKitStyleTouchOverlay(
                    showControls: $showControls,
                    isSeekDisabled: isCenterTransportLoading,
                    videoZoomScale: videoZoomScale,
                    isSpeedHoldActive: isFastForwarding,
                    isSpeedHoldEnabled: speedUpOnLongPress
                        && player.isPlaying
                        && !controlsLocked
                        && interactiveDismissAxis == nil,
                    edgeSliderTrackSize: CGSize(
                        width: isCompactWidth ? 52 : 64,
                        height: isCompactWidth ? 160 : 180
                    ),
                    edgeSliderLeadingInset: 16 + outerSafeAreaInsets.leading,
                    edgeSliderTrailingInset: 16 + outerSafeAreaInsets.trailing,
                    interactionEnabled: miniProgress < 0.02,
                    onResetTimer: { resetTimer() },
                    onInvalidateTimer: { timer?.invalidate() },
                    onSpeedHoldBegan: { applySpeedHoldBegan() },
                    onSpeedHoldEnded: { applySpeedHoldEnded() },
                    onVideoPinchBegan: { location, containerBounds in
                        handleVideoPinchBegan(at: location, containerSize: containerBounds)
                    },
                    onVideoPinchChanged: { videoZoomPan.pinchLive = $0 },
                    onVideoPinchEnded: { handleVideoPinchGestureEnded() },
                    onVideoPanChanged: { translation in
                        videoZoomPan.panLive = translation
                    },
                    onVideoPanEnded: { translation in
                        handleVideoPanEnded(translation: translation)
                    },
                    onVideoSurfaceTap: { onVideoSurfaceTap?() },
                    // Build 61 (B14, V3): additive swipes — disabled while
                    // locked, zoomed, or mid-dismiss so pristine gestures win.
                    swipeGesturesEnabled: !controlsLocked
                        && videoZoomScale <= 1.02
                        && interactiveDismissAxis == nil,
                    onSurfacePanBegan: { location, container in
                        handleSurfacePanBegan(location: location, container: container)
                    },
                    onSurfacePanChanged: { translation, location, container in
                        handleSurfacePanChanged(
                            translation: translation, location: location, container: container
                        )
                    },
                    onSurfacePanEnded: { translation in
                        handleSurfacePanEnded(translation: translation)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .zIndex(1)

                if showControls {
                    // iOS native player gibi okunabilirlik için üst/alt koyu gradient.
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.55),
                                Color.black.opacity(0.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 160)
                        Spacer(minLength: 0)
                        LinearGradient(
                            colors: [
                                Color.black.opacity(0.0),
                                Color.black.opacity(0.65)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 220)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .opacity(fullChromeOpacity)
                    .zIndex(29)

                    // Build 61 (B14, V2): while locked, the ONLY chrome is the
                    // unlock capsule — every other control is unrendered (inert).
                    if controlsLocked {
                        lockedControlsChrome
                            .opacity(fullChromeOpacity)
                            .allowsHitTesting(miniProgress < 0.02)
                            .zIndex(30)
                    } else {
                    VStack(spacing: 0) {
                        topChrome
                        Spacer()
                        centerTransport
                        Spacer()
                        bottomTransportChrome
                    }
                    .padding(.leading, 12 + outerSafeAreaInsets.leading)
                    .padding(.trailing, 12 + outerSafeAreaInsets.trailing)
                    .padding(.top, outerSafeAreaInsets.top)
                    // Build 83 (item 1, owner): in LANDSCAPE the
                    // bottom chrome floated — the 12 pt extra plus
                    // the full 21 pt home-indicator inset stacked
                    // into a ~33 pt dead band below the bar (his
                    // red underlines), with the video squeezed
                    // above it. Landscape now rests the chrome
                    // group 8 pt off the bottom edge so the video
                    // takes the reclaimed space; portrait keeps the
                    // build-70 formula exactly (12 + the inset), so
                    // the portrait fit guarantees do not regress.
                    .padding(.bottom, geo.size.width > geo.size.height ? 8 : 12 + outerSafeAreaInsets.bottom)
                    // Build 70: pin the chrome stack to the actual container width.
                    // Unpinned, a too-wide child (the slim bar on portrait phones)
                    // widens the whole stack past the screen and the enclosing
                    // ZStack centers the overflow, pushing the top bar, the edge
                    // sliders and the bar itself off both screen edges.
                    .frame(width: geo.size.width)
                    // Kontroller güvenli alanın dışına çıkmasın — home indicator / app switcher
                    // jest bölgesinde scrub bar yanlışlıkla seek tetiklemesin diye alt safe area korunur.
                    .opacity(fullChromeOpacity)
                    // Invisible (opacity ~0) but still-hittable fullscreen chrome must not
                    // intercept taps during the minimize/expand morph — otherwise a stray tap
                    // on the scaled-down invisible close/play button could tear down or pause.
                    // Only interactive when essentially fullscreen.
                    .allowsHitTesting(miniProgress < 0.02)
                    .zIndex(30)

                    // Build 65 (Player style 2 'Rich Bar'): the
                    // standalone bottom-left programme strip is
                    // GONE — its content (programme title, time
                    // range, progress) now lives inside the frosted
                    // rich bar's identity row in
                    // `bottomTransportChrome`, exactly once.

                    PlayerControlCenterStyleEdgeSliders(
                        player: player,
                        systemVolume: systemVolumeBridge,
                        safeAreaInsets: outerSafeAreaInsets,
                        isCompactWidth: isCompactWidth
                    ) {
                        revealEdgeSliders()
                        resetTimer()
                    }
                    .opacity(fullChromeOpacity)
                    .allowsHitTesting(miniProgress < 0.02)
                    .zIndex(32)
                    } // end B14 V2 unlocked chrome
                }

                // Build 94 (B4): standalone edge sliders — revealed
                // by an edge-area drag (or a brightness/volume swipe)
                // even while the chrome is hidden; they auto-hide
                // ~2 s after the last interaction (revealEdgeSliders).
                if edgeSlidersVisible && !showControls && !controlsLocked {
                    PlayerControlCenterStyleEdgeSliders(
                        player: player,
                        systemVolume: systemVolumeBridge,
                        safeAreaInsets: outerSafeAreaInsets,
                        isCompactWidth: isCompactWidth
                    ) {
                        revealEdgeSliders()
                    }
                    .opacity(fullChromeOpacity)
                    .allowsHitTesting(miniProgress < 0.02)
                    .transition(.opacity)
                    .zIndex(32)
                }

                // Build 61 (B14, V4): stream-info overlay — REAL engine-reported
                // values only, reusing the debug panel's existing formatters
                // (resolution / bitrate / network / buffer / fps / codec).
                if showControls && !controlsLocked && showStreamInfo {
                    VStack {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                streamInfoRow(label: L("player.info.resolution"), value: playbackDebugResolutionText)
                                streamInfoRow(label: L("player.info.bitrate"), value: playbackDebugBitrateText)
                                streamInfoRow(label: L("player.info.network"), value: streamInfoNetworkText)
                                streamInfoRow(label: L("player.info.buffer"), value: streamInfoBufferText)
                                streamInfoRow(label: L("player.info.fps"), value: streamInfoFpsText)
                                streamInfoRow(label: L("player.info.codec"), value: streamInfoCodecText)
                            }
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Spacer()
                        }
                        .padding(.top, 78 + outerSafeAreaInsets.top)
                        .padding(.leading, 16 + outerSafeAreaInsets.leading)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .opacity(fullChromeOpacity)
                    .zIndex(34)
                }

                // Build 61 (B14, V3): minimal swipe indicator (seek preview /
                // brightness / volume), visible only mid-gesture.
                if let target = swipeSeekTargetMs {
                    swipeIndicatorCapsule {
                        HStack(spacing: 6) {
                            Image(systemName: target >= swipeStartTimeMs ? "goforward.10" : "gobackward.10")
                                .accessibilityHidden(true)
                            Text(formatMs(Int(target)))
                                .monospacedDigit()
                        }
                    }
                    .zIndex(35)
                } else if let level = swipeLevelValue, let kind = swipeKind {
                    swipeIndicatorCapsule {
                        HStack(spacing: 6) {
                            Image(systemName: kind == .brightness ? "sun.max.fill" : "speaker.wave.2.fill")
                                .accessibilityHidden(true)
                            Text("\(Int((level * 100).rounded()))%")
                                .monospacedDigit()
                        }
                    }
                    .zIndex(35)
                }

                // Kontroller gizliyken de yükleme/buffering geri bildirimi: yavaş panel
                // açılışında 5 sn sonra kontroller kaybolunca kullanıcı simsiyah ekranla
                // baş başa kalıyordu. Kontroller açıkken ortadaki buton zaten spinner
                // gösterdiği için burada yalnızca !showControls durumunda çizilir.
                if isCenterTransportLoading && !showControls {
                    // X6 (B7): branded loader VIEW swap only — the
                    // buffering/loading logic and this condition are
                    // untouched; only the spinner's appearance changed.
                    // Build 96 (W6, GAPS Player #3): one caption line
                    // under the spinner — the engine-reported buffer
                    // fill % (`cacheBufferingState`, the same value
                    // the stream-info panel prints as a %), falling
                    // back to the plain Loading label while the
                    // engine reports 0. `bufferingProgress` is NOT
                    // used: it is a 0.35 stub, not a measurement.
                    // This block exists only pre-establishment
                    // (`isCenterTransportLoading`), so the caption
                    // never appears over established playback.
                    VStack(spacing: 10) {
                        BrandedLoader(size: 38)
                            .padding(18)
                            .background(.black.opacity(0.35), in: Circle())
                        Text(loadingCaptionText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                            .monospacedDigit()
                    }
                    .allowsHitTesting(false)
                    .opacity(fullChromeOpacity)
                    .zIndex(25)
                }

                // Build 64 (A3-iii): a fresh load spending the
                // reconnect ladder shows WHAT it is doing — the
                // build-63 silent ~12 s absorption read as a dead
                // tap. Status only (no controls, no hit testing);
                // raised solely before establishment, so nothing
                // ever appears over established playback (item 12d).
                if player.isRetryingConnection {
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .accessibilityHidden(true)
                            Text(L("player.reconnecting"))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                        Spacer()
                    }
                    .padding(.top, 60)
                    .allowsHitTesting(false)
                    .zIndex(26)
                }

                // Build 96 (W6, GAPS P0-9): the raw debug panel that
                // used to render here (RES/FPS/BR/BUF/NET/DEC/SEEK
                // shorthand over the video, gated by the persisted
                // `player.debugOverlayEnabled` flag) is REMOVED. Its
                // only enable toggle was deleted in build 95, so a
                // stale `true` could pin engineer telemetry over
                // playback forever. The user-invoked stream-info
                // overlay above remains the one stats surface.

                // Build 61 (FA, X5): zap sweep — a thin red-orange
                // sweep along the TOP chrome edge on live channel
                // change. Presentation only: 3pt tall, hit-testing
                // off, under 200ms, gated by EffectsGate inside the
                // view; it is NOT a full-screen overlay and cannot
                // delay or cover the video's first frame.
                VStack(spacing: 0) {
                    ZapSweepView(trigger: zapSweepTrigger)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .zIndex(36)

                if let aspectToastText {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: aspectToastIconName ?? selectedAspectMode.iconName)
                                .font(.footnote.weight(.semibold))
                            Text(aspectToastText)
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                        .padding(.top, 64)
                        Spacer()
                    }
                    .transition(
                        .opacity
                            .combined(with: .scale(scale: 0.92, anchor: .top))
                            .combined(with: .move(edge: .top))
                    )
                    .opacity(fullChromeOpacity)
                    .zIndex(40)
                    .allowsHitTesting(false)
                }

                // Build 96 (W6, GAPS Player #10): one-time gesture
                // hint card. The player's gesture layer (tap,
                // sideways seek swipe, side brightness/volume
                // swipes, long-press 2×) was completely
                // undiscoverable. The card rides the chrome's own
                // visibility — it renders only while the controls
                // are already on screen (the opening chrome counts:
                // the user just tapped Play), never pops over
                // hidden-chrome playback, and dismissing it sets a
                // persisted flag so it never returns.
                if showControls && !controlsLocked && !gestureHintsSeen && activeGlassPanel == nil {
                    gestureHintCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .padding(.horizontal, 24)
                        .opacity(fullChromeOpacity)
                        .zIndex(42)
                }

                if let seconds = autoAdvanceSecondsRemaining {
                    HStack(spacing: 10) {
                        Button {
                            cancelAutoAdvanceCountdown()
                        } label: {
                            Text(L("common.cancel"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                        }

                        Button {
                            triggerAutoAdvance()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                    .font(.footnote.weight(.bold))
                                Text(L("player.autonext.countdown", seconds))
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.onAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            // shahid-style: the Next Episode countdown
                            // is the green pill with a draining bar
                            // (the existing 8 s countdown drives it).
                            .background(AppTheme.brandGradient, in: Capsule())
                            .overlay(alignment: .bottom) {
                                GeometryReader { bar in
                                    Capsule()
                                        .fill(Color.black.opacity(0.35))
                                        .frame(width: bar.size.width * CGFloat(max(0, min(8, 8 - seconds))) / 8, height: 3)
                                        .animation(Motion.animate(.linear(duration: 1)), value: seconds)
                                }
                                .frame(height: 3)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 3)
                            }
                        }
                    }
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 16 + outerSafeAreaInsets.trailing)
                    .padding(.bottom, (showControls ? 92 : 16) + outerSafeAreaInsets.bottom)
                    // Krom görünürlüğü animasyonsuz (Transaction.disablesAnimations)
                    // değişebildiği için padding'i kendi animasyonuyla sür — kullanıcı
                    // "İptal"e uzanırken butonlar 76pt ışınlanıyordu.
                    .animation(.easeInOut(duration: 0.2), value: showControls)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .opacity(fullChromeOpacity)
                    .zIndex(41)
                }

                // Build 96 (W6, GAPS Player #4): STREAM-ENDED
                // surface. `.ended` used to be handled only by the
                // series auto-advance countdown; everything else
                // (movies, VOD, series with autoplay off or no next
                // episode, a cancelled countdown) stopped on a plain
                // play button, indistinguishable from paused at the
                // last frame. This row renders ONLY once playback
                // is over and no countdown owns the screen, so it
                // interrupts nothing: Replay (the seek pill's own
                // seek-to-0 + play), Next Episode when the existing
                // callback exists, and Close.
                if shouldShowStreamEndedSurface {
                    HStack(spacing: 10) {
                        Button {
                            replayFromEndedSurface()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.footnote.weight(.bold))
                                    .accessibilityHidden(true)
                                Text(L("player.replay"))
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.white, in: Capsule())
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .accessibilityLabel(L("player.replay"))

                        if canGoToNextEpisode, let onNextEpisode {
                            Button {
                                onNextEpisode()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "forward.end.fill")
                                        .font(.footnote.weight(.bold))
                                        .accessibilityHidden(true)
                                    Text(L("player.next_episode.button"))
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                            }
                            .buttonStyle(PressScaleButtonStyle())
                            .accessibilityLabel(L("player.a11y.next_episode"))
                        }

                        Button {
                            performPlayerDismiss()
                        } label: {
                            Text(L("common.close"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .accessibilityLabel(L("common.close"))
                    }
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .opacity(fullChromeOpacity)
                    .zIndex(41)
                }

                // Build 94 (B4): NEXT-EPISODE button — the single
                // sanctioned exception to silence-during-playback.
                // Series only, only while the current episode is in
                // its last 30 seconds, only when a next episode
                // actually exists; never for live or movies, and
                // never while locked or while a glass panel is open.
                // It plays the next episode through the existing
                // `onNextEpisode` advance path.
                if shouldShowNextEpisodeButton {
                    Button {
                        onNextEpisode?()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "forward.end.fill")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(AppTheme.onAccent)
                                .accessibilityHidden(true)
                            Text(L("player.next_episode.button"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.onAccent)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        // shahid-style: green Next Episode pill.
                        .background(AppTheme.brandGradient, in: Capsule())
                        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel(L("player.a11y.next_episode"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 16 + outerSafeAreaInsets.trailing)
                    .padding(.bottom, (showControls ? 92 : 16) + outerSafeAreaInsets.bottom)
                    .animation(.easeInOut(duration: 0.2), value: showControls)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .opacity(fullChromeOpacity)
                    .zIndex(41)
                }

                // Build 94 (B4): LIVE subtitle preview sample — while
                // the appearance glass panel is open, a sample line
                // (or the live cue, when one is showing) renders over
                // the video in the in-progress draft style.
                if activeGlassPanel == .subtitleAppearance {
                    PlayerSubtitleSampleLine(
                        settings: subtitlePanelDraft,
                        text: liveSubtitleSampleText
                    )
                    .padding(.bottom, 8)
                    .transition(.opacity)
                    .zIndex(44)
                }

                // Build 94 (B4): the ONE frosted-glass panel for all
                // player menus (speed / audio / subtitles / sleep /
                // subtitle appearance), floating over the video.
                if let panelKind = activeGlassPanel {
                    glassPanelOverlay(panelKind)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(45)
                }

                // Not: PiP placeholder UI kaldırıldı — sistem `AVPictureInPictureController`
                // kendi "playing in picture in picture" mesajını otomatik gösteriyor.

                if isFastForwarding {
                    VStack {
                        HStack(spacing: 6) {
                            Text("2x")
                            Image(systemName: "forward.fill")
                        }
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial.opacity(0.8), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.15), radius: 10, y: 5)
                        .padding(.top, 64)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .opacity(fullChromeOpacity)
                    .zIndex(10)
                }

                // Hata banner'ı krom görünürlüğünden bağımsız: 5 sn auto-hide sonrası
                // patlayan yayında kullanıcı sessiz siyah ekranla kalmasın.
                if hasPlaybackFailure, let msg = player.playbackFailureMessage {
                    // Build 95 (lead, GAPS P0): the banner is now
                    // INTERACTIVE — Retry re-runs the load for this
                    // identity, Close leaves the player. It was
                    // hit-test-disabled, leaving a dead stream on a
                    // silent black screen with no way out. (This
                    // surface only exists when playback has already
                    // failed, so buttons here never interrupt
                    // playing video.)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.caption.weight(.bold))
                                .accessibilityHidden(true)
                            Text(msg)
                                .font(.caption2.weight(.semibold))
                                .multilineTextAlignment(.leading)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 10) {
                            Button {
                                retryPlayback()
                            } label: {
                                Text(L("common.retry"))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color(red: 0.72, green: 0.12, blue: 0.14))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(Color.white, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            Button {
                                performPlayerDismiss()
                            } label: {
                                Text(L("common.close"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: max(0, min(geo.size.width - 24, 280)), alignment: .leading)
                    .background(
                        Color(red: 0.72, green: 0.12, blue: 0.14).opacity(0.94),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 12)
                    .padding(.bottom, (showControls ? 92 : 12) + outerSafeAreaInsets.bottom)
                    .opacity(fullChromeOpacity)
                    .zIndex(25)
                }

            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { syncVideoLayout(container: geo.size) }
            .onChange(of: geo.size) { _, new in syncVideoLayout(container: new) }
            .onChange(of: sourceVideoAspectRatio) { _, _ in syncVideoLayout(container: geo.size) }
            .onChange(of: videoAspectModeRaw) { _, _ in syncVideoLayout(container: geo.size) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Video yüzeyi ekranın kenarlarına kadar uzansın. Kontroller ayrıca `outerSafeAreaInsets`
        // kullanarak güvenli alana saygı gösterir (aşağıda controls VStack padding'i).
        .ignoresSafeArea()
    }

    private func handleVideoPinchBegan(at location: CGPoint, containerSize: CGSize) {
        pinchAnchorState = PinchAnchorState(
            screenMidpoint: location,
            containerCenter: CGPoint(x: containerSize.width / 2, y: containerSize.height / 2),
            startScale: effectiveVideoScale,
            startPanCommitted: videoPanCommitted
        )
    }

    private func handleVideoPinchGestureEnded() {
        // Pinch end: önce compensating zoom offset'i committed pan'a bake et, sonra state'i temizle.
        let zoomDelta = videoPinchZoomOffset
        pinchAnchorState = nil
        videoPanCommitted = CGSize(
            width: videoPanCommitted.width + zoomDelta.width,
            height: videoPanCommitted.height + zoomDelta.height
        )
        // Scale'i komite et.
        videoPinchBase = min(max(videoPinchBase * videoZoomPan.pinchLive, 1), videoZoomMax)
        videoZoomPan.pinchLive = 1
        if videoPinchBase < 1.02 {
            videoPinchBase = 1
            videoPanCommitted = .zero
        } else {
            commitVideoPanClamp()
        }
    }

    private func handleVideoPanEnded(translation: CGSize) {
        let maxX = videoPanBounds.width
        let maxY = videoPanBounds.height
        let combined = CGSize(
            width: videoPanCommitted.width + translation.width,
            height: videoPanCommitted.height + translation.height
        )
        videoPanCommitted = CGSize(
            width: min(max(combined.width, -maxX), maxX),
            height: min(max(combined.height, -maxY), maxY)
        )
        videoZoomPan.panLive = .zero
    }

    private func commitVideoPanClamp() {
        let maxX = videoPanBounds.width
        let maxY = videoPanBounds.height
        videoPanCommitted = CGSize(
            width: min(max(videoPanCommitted.width, -maxX), maxX),
            height: min(max(videoPanCommitted.height, -maxY), maxY)
        )
    }

    /// Recomputes the fitted frame + `.fill` cover scale for a container size and re-clamps
    /// the pan. Called on appear, container resize, source-ratio change, and mode change.
    private func syncVideoLayout(container: CGSize) {
        let fitted = fittedVideoSize(in: container)
        videoViewportSize = fitted
        videoContainerSize = container
        videoAspectFillScale = aspectFillScale(viewport: container, fitted: fitted)
        commitVideoPanClamp()
    }

    /// Builds the Now Playing presentation. (Build 80, item 9:
    /// the EPG programme fold-in is gone with the TV Guide — the
    /// presentation is the channel/movie/series title only.)
    private func makePresentation() -> PlaybackPresentation {
        PlaybackPresentation(
            title: title,
            subtitle: subtitle,
            artworkURL: artworkURL,
            isLive: isLiveStream,
            programmeTitle: nil,
            programmeInterval: nil
        )
    }

    private func saveWatchHistory(tags: WatchHistoryTags? = nil) {
        // Catch-up (timeshift) sessions must not persist history: the key would
        // collide with the channel's live row and its resume time is meaningless
        // once the archive window rolls past.
        if suppressWatchHistory { return }
        let resolvedTags = tags ?? WatchHistoryTags(
            playlistId: playlistId,
            streamId: streamId,
            type: type,
            seriesId: seriesId,
            title: title,
            secondaryTitle: subtitle,
            imageURL: artworkURL?.absoluteString,
            containerExtension: containerExtension
        )
        let currentTime = Int(player.timeMs)
        let duration = Int(player.durationMs)
        // Canlı yayında mpv duration çoğunlukla 0 kalır; guard'ı canlıda atlamazsak
        // "son izlenen kanallar" hiç dolmaz. VOD/dizide geçerli süre şartı sürer.
        guard duration > 0 || resolvedTags.type == "live" else { return }

        let history = DBWatchHistory(
            id: "\(resolvedTags.playlistId)_\(resolvedTags.type)_\(resolvedTags.streamId)",
            playlistId: resolvedTags.playlistId,
            streamId: resolvedTags.streamId,
            type: resolvedTags.type,
            lastTimeMs: currentTime,
            durationMs: duration,
            lastWatchedAt: Date(),
            seriesId: resolvedTags.seriesId,
            title: resolvedTags.title,
            secondaryTitle: resolvedTags.secondaryTitle,
            imageURL: resolvedTags.imageURL,
            containerExtension: resolvedTags.containerExtension
        )

        Task {
            do {
                try await AppDatabase.shared.write { db in
                    try history.save(db)
                }
            } catch {
                log.error("Failed to save watch history: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Chrome

    private var topChrome: some View {
        HStack(alignment: .center, spacing: 12) {
            glassIconButton(systemName: "xmark", size: 44) { performPlayerDismiss() }
                .accessibilityLabel(L("common.close"))

            // Build 96 (W6, GAPS Player #9): while playback is on a
            // TV (AirPlay external playback or a Cast presentation),
            // the gear / Subtitles / Audio controls are hidden
            // because the local engine is stopped — the row used to
            // collapse silently, leaving the change unexplained.
            // This status line sits in the top chrome (which only
            // renders when the user summons it) and says why.
            // Generic label only: neither the AirPlay route nor the
            // Cast session exposes a device name to this layer, and
            // no name is invented.
            if player.isAirPlayPlaybackActive || player.isCastPresenting {
                HStack(spacing: 6) {
                    Image(systemName: player.isCastPresenting ? "tv" : "airplay.video")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(L("player.cast.playing_on_tv"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .allowsTightening(true)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L("player.cast.playing_on_tv"))
            }

            // Build 95 (dedup, FIX A — owner-verified title twice):
            // the playing title + subtitle NO LONGER render here.
            // They rendered in this top bar AND again in the slim
            // bar's identity segment below (top + bottom in
            // portrait; both screen edges in landscape). The ONE
            // surviving instance is `slimBarIdentitySegment` — the
            // placement that carries the artwork thumbnail — and
            // its tap-to-detail gesture moved there with it, so no
            // information or action is lost. This bar keeps only
            // the close button and the top actions.
            Spacer(minLength: 0)

            // Build 80 (item 7, player-style-flat): the glass
            // capsule behind the top actions is gone — the thin
            // icons sit directly on the video/gradient.
            HStack(spacing: 2) {
                topChromeActions
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 4)
        }
        // The containing chrome already has 12pt + safe-area padding. A second
        // 20pt inset made the live-TV toolbar overflow on compact phones.
        .padding(.horizontal, isCompactWidth ? 0 : 20)
        .padding(.top, 16)
    }

    @ViewBuilder
    private var topChromeActions: some View {
        if isCompactWidth {
            favoriteTopChromeAction
            airPlayTopChromeAction
            castTopChromeAction
            // Build 61 (B14, V2): screen-lock stays a direct top-bar button on
            // compact too; V4 stream info lives in the overflow menu there.
            groupedCapsuleButton(systemName: "lock.open") {
                lockControls()
            }
            .accessibilityLabel(L("player.controls.lock"))
            compactTopChromeMoreMenu
        } else {
            favoriteTopChromeAction

            // Build 95 (dedup): NO aspect button here — aspect/Fit
            // already lives in the bottom control row (single
            // instance, same `cycleVideoAspectMode` action).

            if canShowPiPTopChromeAction {
                groupedCapsuleButton(systemName: "pip") {
                    requestPictureInPicture()
                }
                .accessibilityLabel(L("player.a11y.pip"))
            }

            airPlayTopChromeAction

            castTopChromeAction

            // Build 95 (dedup): NO subtitle-appearance button here —
            // the appearance editor already lives inside the bottom
            // row's subtitles glass panel (single entry point).

            // Hide track settings only once playback is actually on the AirPlay
            // target (local engine stopped -> empty track list). Stays visible
            // through the remux prepare/picker window so the toolbar does not
            // collapse the instant the AirPlay button is tapped.
            if !player.isAirPlayPlaybackActive {
                groupedCapsuleButton(systemName: "gearshape") {
                    openTrackSettings()
                }
                .accessibilityLabel(L("player.a11y.track_settings"))
                // Build 61 (B10, Q24): accessibility MODIFIER ONLY — no layout/behaviour change.
                .accessibilityHint(L("player.a11y.track_settings.hint"))
            }

            // Build 61 (B14, V4): stream-info affordance (top bar, trailing).
            groupedCapsuleButton(systemName: "info.circle") {
                showStreamInfo.toggle()
            }
            .accessibilityLabel(L("player.info.title"))

            // Build 61 (B14, V2): screen-lock button (top bar, trailing-most).
            groupedCapsuleButton(systemName: "lock.open") {
                lockControls()
            }
            .accessibilityLabel(L("player.controls.lock"))
        }
    }

    @ViewBuilder
    private var favoriteTopChromeAction: some View {
        if let isFav = isFavorite, let toggle = onToggleFavorite {
            groupedCapsuleButton(systemName: isFav ? "star.fill" : "star") {
                toggle()
            }
            .accessibilityLabel(isFav ? L("favorites.remove") : L("favorites.add"))
            // Build 61 (B10, Q24): accessibility MODIFIER ONLY — no layout/behaviour change.
            .accessibilityHint(L("player.a11y.favorite.hint"))
        }
    }

    @ViewBuilder
    private var airPlayTopChromeAction: some View {
        if player.isAirPlayVideoCapable {
            if player.needsAirPlayPreparation {
                // UHF akışı: önce remux hazırlanır (loading), sonra seçici açılır.
                if isPreparingAirPlay {
                    // Build 66 (W6, item 13): branded loader VIEW swap
                    // only — same condition, same 40x34 slot in the
                    // top-chrome capsule; the AirPlay prepare/picker
                    // flow (`prepareAndPresentAirPlay`) is untouched.
                    BrandedLoader(size: 24)
                        .frame(width: 40, height: 34)
                } else {
                    groupedCapsuleButton(systemName: "airplay.video") {
                        prepareAndPresentAirPlay()
                    }
                    .accessibilityLabel("AirPlay")
                }
            } else {
                AirPlayRoutePickerButton()
                    .frame(width: 40, height: 34)
                    .accessibilityLabel("AirPlay")
            }
        }
    }

    // === Coordinator wiring (build 61, Item 9): Google Cast button beside
    // the AirPlay action above; the button view itself lives in
    // KSPlayerSurfaceView.swift (B5's hunk). ===
    @ViewBuilder
    private var castTopChromeAction: some View {
        GoogleCastButton()
            .frame(width: 40, height: 34)
            .accessibilityLabel("Google Cast")
    }
    // === End coordinator wiring (Item 9) ===

    private var compactTopChromeMoreMenu: some View {
        Menu {
            // Build 95 (dedup): the aspect and subtitle-appearance
            // entries are REMOVED from this overflow menu — both
            // already live in the bottom control row (aspect cycles
            // there; appearance opens from the subtitles glass
            // panel). This menu keeps only what exists nowhere
            // else on compact: PiP, track settings, stream info.
            if canShowPiPTopChromeAction {
                Button {
                    resetTimer()
                    requestPictureInPicture()
                } label: {
                    Label(L("player.a11y.pip"), systemImage: "pip")
                }
            }

            if !player.isAirPlayPlaybackActive {
                Button {
                    resetTimer()
                    openTrackSettings()
                } label: {
                    Label(L("player.a11y.track_settings"), systemImage: "gearshape")
                }
            }

            // Build 61 (B14, V4): stream info (compact overflow placement).
            Button {
                resetTimer()
                showStreamInfo.toggle()
            } label: {
                Label(L("player.info.title"), systemImage: "info.circle")
            }

        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(0.96))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 0.5)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(L("detail.show_more"))
    }

    private var canShowPiPTopChromeAction: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
            && pipEnabled
            // Hide PiP only once the video is actually on the AirPlay target
            // (local surface shows the placeholder). Keep it available while the
            // remux cast is still preparing / awaiting device selection.
            && !player.isAirPlayPlaybackActive
    }

    private func cycleVideoAspectMode() {
        resetVideoTransformForAspectSwitch()
        videoAspectModeRaw = nextAspectMode.rawValue
    }

    private func requestPictureInPicture() {
        // Build 96 (W6, GAPS Player #12): a PiP tap that cannot be
        // honoured (loading / buffering / paused) used to be a
        // silent dead tap. It now answers with the transient toast
        // and the reason; the honoured path is unchanged.
        guard canEnterPiPNow else {
            showTransientToast(L("player.pip.unavailable"), iconName: "pip")
            return
        }
        pipManualSignal += 1
    }

    private func prepareAndPresentAirPlay() {
        isPreparingAirPlay = true
        player.prepareAirPlay { success in
            isPreparingAirPlay = false
            if success { airPlayPickerSignal += 1 }
        }
    }

    private func openTrackSettings() {
        // Build 95 (dedup): the gear now opens the SAME glass panel
        // as every other player menu (kind `.trackSettings`),
        // floating over the playing video — no full-screen sheet.
        openGlassPanel(.trackSettings)
    }

    /// Top chrome sağ tarafında gruplu material capsule içinde kullanılan inline buton.
    /// Kendi arka planı yoktur; parent capsule blur'u tüm grubun altındadır.
    private func groupedCapsuleButton(
        systemName: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            resetTimer()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.white.opacity(0.96))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 0.5)
                .frame(width: 44, height: 44)  // HIG minimum dokunma hedefi
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    /// Compact horizontal size class'ta (iPhone) daha sıkı yerleşim — edge slider'lar için
    /// yatayda boşluk bırakır. Regular'da (iPad) geniş orijinal düzen.
    private var isCompactWidth: Bool { horizontalSizeClass == .compact }
    private var transportSpacing: CGFloat { isCompactWidth ? 22 : 56 }
    private var transportSkipHit: CGFloat { isCompactWidth ? 52 : 64 }
    private var transportSkipSymbol: CGFloat { isCompactWidth ? 30 : 36 }
    private var transportPlayHit: CGFloat { isCompactWidth ? 84 : 96 }
    private var transportPlaySymbol: CGFloat { isCompactWidth ? 46 : 52 }

    /// iOS native player stili: pill arka plan yok, sadece SF Symbols + shadow.
    /// Alt gradient arkaplanı karartıyor, butonlar direkt üstünde durur.
    private var centerTransport: some View {
        HStack(spacing: transportSpacing) {
            // Build 61 (B14, V1): VOD/catch-up center cluster is −10s / play /
            // +10s (owner V1 text; was ±15s in pristine).
            if effectiveSeekable && !isCenterTransportLoading {
                transparentTransportButton(
                    systemName: "gobackward.10",
                    symbolSize: transportSkipSymbol,
                    hitFrame: transportSkipHit
                ) {
                    player.jump(seconds: -10)
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                }
                .accessibilityLabel(L("player.a11y.skip_back_10"))
                .disabled(hasPlaybackFailure)
                .opacity(hasPlaybackFailure ? 0.4 : 1)
            }

            // Build 61 (B14, V1): live center cluster is prev / next channel
            // (moved here from the bottom row, which keeps only the list button).
            if isLiveStream && showLiveChannelSkip && !isCenterTransportLoading {
                transparentTransportButton(
                    systemName: "backward.end.fill",
                    symbolSize: transportSkipSymbol,
                    hitFrame: transportSkipHit
                ) {
                    // Build 61 (FA, X5): zap event for the chrome sweep.
                    NotificationCenter.default.post(name: .superXLiveZap, object: nil)
                    onPreviousChannel?()
                }
                .accessibilityLabel(L("player.a11y.previous_channel"))
                .disabled(!canGoToPreviousChannel || hasPlaybackFailure)
                .opacity(!canGoToPreviousChannel || hasPlaybackFailure ? 0.4 : 1)
            }

            centerPlayPauseOrLoadingButton

            if isLiveStream && showLiveChannelSkip && !isCenterTransportLoading {
                transparentTransportButton(
                    systemName: "forward.end.fill",
                    symbolSize: transportSkipSymbol,
                    hitFrame: transportSkipHit
                ) {
                    // Build 61 (FA, X5): zap event for the chrome sweep.
                    NotificationCenter.default.post(name: .superXLiveZap, object: nil)
                    onNextChannel?()
                }
                .accessibilityLabel(L("player.a11y.next_channel"))
                .disabled(!canGoToNextChannel || hasPlaybackFailure)
                .opacity(!canGoToNextChannel || hasPlaybackFailure ? 0.4 : 1)
            }

            if effectiveSeekable && !isCenterTransportLoading {
                transparentTransportButton(
                    systemName: "goforward.10",
                    symbolSize: transportSkipSymbol,
                    hitFrame: transportSkipHit
                ) {
                    player.jump(seconds: 10)
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                }
                .accessibilityLabel(L("player.a11y.skip_forward_10"))
                .disabled(hasPlaybackFailure)
                .opacity(hasPlaybackFailure ? 0.4 : 1)
            }
        }
        .padding(.vertical, 8)
    }

    /// Orta: yüklenirken `ProgressView`, hazır olunca oynat / duraklat.
    private var centerPlayPauseOrLoadingButton: some View {
        Group {
            if isCenterTransportLoading {
                // X6 (B7): branded loader VIEW swap only — same
                // condition, same frame, zero logic change.
                BrandedLoader(size: 42)
                    .frame(width: transportPlayHit, height: transportPlayHit)
                    .allowsHitTesting(false)
            } else {
                transparentTransportButton(
                    systemName: player.isPlaying ? "pause.fill" : "play.fill",
                    symbolSize: transportPlaySymbol,
                    hitFrame: transportPlayHit
                ) {
                    player.togglePlayPause()
                }
                .accessibilityLabel(player.isPlaying ? L("player.a11y.pause") : L("player.a11y.play"))
                // Build 61 (B10, Q24): accessibility MODIFIER ONLY — no layout/behaviour change.
                .accessibilityHint(L("player.a11y.play_pause.hint"))
                .disabled(hasPlaybackFailure)
                .opacity(hasPlaybackFailure ? 0.4 : 1)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isCenterTransportLoading)
    }

    /// Glass arkaplansız iOS native stili transport butonu: SF Symbol + subtle shadow.
    private func transparentTransportButton(
        systemName: String,
        symbolSize: CGFloat,
        hitFrame: CGFloat = 64,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            resetTimer()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: symbolSize, weight: .regular))
                .foregroundStyle(.white.opacity(0.96))
                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                .frame(width: hitFrame, height: hitFrame)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    /// Bölüm atlama ayrı; zaman çubuğu yalnızca alt çubuk içinde.
    /// Build 66 (W6, item 11): the channel-list (guide) button that
    /// used to sit in its own row above the bar now lives INSIDE
    /// `slimPlayerBar` — same `glassIconButton`, same toggle
    /// closure, same accessibility label; only its visual position
    /// within the chrome changed.
    private var bottomTransportChrome: some View {
        // Build 83 (item 1): spacing 10 → 6 — with the seek pill
        // bottom-aligned in its row (see `vodSeekPill`), the
        // pill-to-bar gap is now exactly this spacing instead of
        // spacing + the pill row's dead half.
        VStack(alignment: .trailing, spacing: 6) {

            if showSeriesEpisodeSkip {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    glassIconButton(systemName: "backward.end.fill", size: 44, symbolSize: 17) {
                        onPreviousEpisode?()
                    }
                    .accessibilityLabel(L("player.a11y.previous_episode"))
                    .disabled(!canGoToPreviousEpisode)
                    .opacity(canGoToPreviousEpisode ? 1 : 0.38)

                    glassIconButton(systemName: "forward.end.fill", size: 44, symbolSize: 17) {
                        onNextEpisode?()
                    }
                    .accessibilityLabel(L("player.a11y.next_episode"))
                    .disabled(!canGoToNextEpisode)
                    .opacity(canGoToNextEpisode ? 1 : 0.38)
                }
                .padding(.horizontal, 12)
            }

            if showVODQueueSkip {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    glassIconButton(systemName: "backward.end.fill", size: 44, symbolSize: 17) {
                        onPreviousChannel?()
                    }
                    .accessibilityLabel(L("player.a11y.previous_item"))
                    .disabled(!canGoToPreviousChannel)
                    .opacity(canGoToPreviousChannel ? 1 : 0.38)

                    glassIconButton(systemName: "forward.end.fill", size: 44, symbolSize: 17) {
                        onNextChannel?()
                    }
                    .accessibilityLabel(L("player.a11y.next_item"))
                    .disabled(!canGoToNextChannel)
                    .opacity(canGoToNextChannel ? 1 : 0.38)
                }
                .padding(.horizontal, 12)
            }

            // Build 81 (item 6, owner): the VOD seek control is
            // its OWN row directly above the bar — a thick pill
            // that covers nothing (the build-80 line sat ON the
            // bar's top edge, overlapping the slab). Live renders
            // no seek row (a live stream has no position).
            if !isLiveStream {
                vodSeekPill
            }

            // Build 66 (W6, item 11): the Build 65 Rich Bar's
            // stacked rows (identity row + control row + VOD seek
            // card) are restyled into ONE slim bar (build 80,
            // item 7: restyled again into the ultra-flat slab —
            // flat translucent fill, no stroke/shadow). The bar's
            // identity segment shows the title only (build 80,
            // item 9 removed the EPG programme fold-in); every
            // control keeps its exact action, menu and gesture
            // behavior, and the bar rides the same show/hide
            // chrome as before.
            slimPlayerBar
        }
    }

    // MARK: - Build 66 (W6, item 11) slim blurred player bar

    /// The slim bar: ONE row, ~12% of screen height in landscape —
    /// identity segment on the leading side, the existing controls
    /// on the trailing side — over the same heavily blurred
    /// flat translucent black slab (build 80, item 7; formerly
    /// the material + black wash), so the
    /// video stays clearly visible through it. (Build 81, item 6:
    /// the seek control moved OFF this bar into its own pill row
    /// above it — see `vodSeekPill`.)
    /// Build 70: on a portrait phone the bar's single row (identity
    /// segment + play/pause + the five fixed 48pt control columns)
    /// is wider than the screen and cannot compress — the identity
    /// texts are the only compressible part and they are already at
    /// their minimum. In that layout the SAME bar stacks: identity
    /// row on top, the unchanged control row centered below it.
    /// Landscape and iPad keep the single row exactly as before.
    private var useStackedPlayerBar: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .regular
    }

    /// The bar's identity row: identity segment and the live
    /// channel-list button — the leading portion of the single
    /// row, and the top row of the stacked portrait layout.
    /// Build 95 (dedup): no play/pause here — the center transport
    /// cluster carries the ONE play/pause (and its loading state);
    /// the bar used to render a second copy of both.
    private var slimBarIdentityRow: some View {
        HStack(spacing: 10) {
            slimBarIdentitySegment
            Spacer(minLength: 8)
            if showLiveChannelListButton, let toggle = onToggleLiveChannelSidePanel {
                glassIconButton(
                    systemName: isLiveChannelSidePanelVisible ? "rectangle.bottomthird.inset.filled" : "rectangle.grid.1x2",
                    size: 40,
                    symbolSize: 16
                ) {
                    toggle()
                }
                .accessibilityLabel(L("list.channel_list"))
            }
        }
    }

    private var slimPlayerBar: some View {
        Group {
            if useStackedPlayerBar {
                VStack(spacing: 6) {
                    slimBarIdentityRow
                    HStack(spacing: 10) {
                        Spacer(minLength: 0)
                        // Build 61 (B14, V1): the ONE bottom control row —
                        // Speed · Subtitles · Audio · Sleep · Aspect — kept
                        // whole; only its labels render compact (see
                        // `bottomRowLabel`).
                        bottomControlRow
                        Spacer(minLength: 0)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    slimBarIdentitySegment
                    Spacer(minLength: 8)
                    if showLiveChannelListButton, let toggle = onToggleLiveChannelSidePanel {
                        glassIconButton(
                            systemName: isLiveChannelSidePanelVisible ? "rectangle.bottomthird.inset.filled" : "rectangle.grid.1x2",
                            size: 40,
                            symbolSize: 16
                        ) {
                            toggle()
                        }
                        .accessibilityLabel(L("list.channel_list"))
                    }
                    // Build 61 (B14, V1): the ONE bottom control row —
                    // Speed · Subtitles · Audio · Sleep · Aspect — kept
                    // whole; only its labels render compact (see
                    // `bottomRowLabel`).
                    bottomControlRow
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: useStackedPlayerBar ? 102 : 52)
        .background(
            // Build 80 (item 7, player-style-flat): flat
            // translucent slab — no material, no stroke.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.48))
        )
        // Build 81 (item 6): no top-edge overlay line anymore —
        // the seek control is the `vodSeekPill` row above the bar.
        .padding(.horizontal, 4)
    }

    /// Build 81 (item 6, owner — from his reference video of
    /// another app's player): the VOD seek control as a THICK
    /// PILL in its own row above the bar. ~30pt of visible pill
    /// inside a 44pt touch row; the played portion fills with the
    /// app's current accent; the current / total time sits
    /// CENTERED INSIDE the pill and follows the finger live while
    /// scrubbing; the whole pill is draggable. It replaces the
    /// build-80 3pt line that rode the bar's top edge (the owner:
    /// "مكانه لازم مايغطي شي" — its place must not cover
    /// anything — "ويصير ثخين شوية" — and a bit thicker). The drag
    /// drives the EXACT state and calls the old line drove through
    /// `PlayerTimeline`: the drag updates `scrubValue` live (so
    /// `displayedSliderPosition` follows the finger), and on
    /// release it locks the slider value, calls
    /// `player.seek(to:)`, clears `isScrubbing`, re-arms the
    /// auto-hide timer and schedules the same 2.8 s lock release
    /// guarded by `sliderUnlockGeneration`. The VoiceOver
    /// adjustable action (±10 s jumps) and its label/value are the
    /// old timeline's, unchanged. Flat styling, matching build
    /// 80's player elements.
    private var vodSeekPill: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            // Same binding the old timeline read: `sliderBinding`
            // (get = `displayedSliderPosition`).
            let fraction = CGFloat(min(max(sliderBinding.wrappedValue, 0), 1))
            let displayedMs = Int(sliderBinding.wrappedValue * Double(max(player.durationMs, 0)))
            ZStack {
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 30)
                    // Build 96 (W6, GAPS Player #11): buffered-ahead
                    // segment behind the played fill — the engine's
                    // published `cacheAheadSeconds` past the current
                    // position, as a fraction of the published
                    // duration; clamped, and drawn only when it
                    // actually extends past the played fraction.
                    if player.durationMs > 0 {
                        let bufferedFraction = CGFloat(min(max(
                            (Double(player.timeMs) + player.cacheAheadSeconds * 1000)
                                / Double(player.durationMs), 0), 1))
                        if bufferedFraction > fraction {
                            Capsule()
                                .fill(Color.white.opacity(0.38))
                                .frame(width: width * bufferedFraction, height: 30)
                        }
                    }
                    Capsule()
                        .fill(AppTheme.accent)
                        .frame(width: width * fraction, height: 30)
                }
                // Build 96 (W6, GAPS Player #11): remaining time
                // appended to the centred readout, computed from
                // the same displayed position / duration the pill
                // already formats; shown only with a real duration.
                Text(seekPillTimeLabel(displayedMs: displayedMs))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                    .allowsHitTesting(false)
            }
            // Build 83 (item 1): the 30 pt pill BOTTOM-aligns in
            // its 44 pt touch row — centered, it left ~7 pt of
            // dead space under the pill that read as part of the
            // pill-to-bar gap in the owner's screenshot. The
            // touch row itself is unchanged (still 44 pt, same
            // gesture, same seek behaviour); the slack now sits
            // ABOVE the pill, merged into the open video area.
            .frame(height: 44, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard effectiveSeekable else { return }
                        if !isScrubbing {
                            if isFastForwarding { applySpeedHoldEnded() }
                            resetTimer()
                            isScrubbing = true
                            scrubValue = displayedSliderPosition
                        }
                        scrubValue = Double(min(max(gesture.location.x, 0), width) / width)
                        // Each drag tick postpones auto-hide, as the
                        // old timeline's onDragValue did.
                        resetTimer()
                    }
                    .onEnded { gesture in
                        guard effectiveSeekable else { return }
                        let target = Double(min(max(gesture.location.x, 0), width) / width)
                        scrubValue = target
                        lockedSliderValue = target
                        player.seek(to: Float(target))
                        isScrubbing = false
                        resetTimer()
                        sliderUnlockGeneration += 1
                        let gen = sliderUnlockGeneration
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 2_800_000_000)
                            guard gen == sliderUnlockGeneration else { return }
                            lockedSliderValue = nil
                        }
                    }
            )
        }
        .frame(height: 44)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("player.a11y.playback_position"))
        .accessibilityValue("\(formatMs(Int(player.timeMs))) / \(totalDurationLabel)")
        .accessibilityAdjustableAction { direction in
            guard effectiveSeekable else { return }
            resetTimer()
            switch direction {
            // Build 61 (B14, V1): step matches the center cluster's ±10s.
            case .increment: player.jump(seconds: 10)
            case .decrement: player.jump(seconds: -10)
            @unknown default: break
            }
        }
    }

    /// Build 66 (W6, item 11): the slim bar's identity segment —
    /// artwork thumbnail + channel/content name on the first
    /// line, plus the small LIVE badge (the existing live logic:
    /// `isLiveStream` + `L(\"player.live_badge\")`, with the red
    /// dot the identity row already used). VOD and live show the
    /// real subtitle line when present. Build 95 (dedup): this is
    /// now the ONLY place the title/subtitle render (the top
    /// chrome's copy is removed — FIX A), and the ONLY VOD time
    /// readout is the seek pill above the bar, so the duplicated
    /// current / total time text that used to sit on this segment's
    /// second line is gone (the pill's readout is scrub-aware and
    /// stays). The tap-to-detail gesture that lived on the top
    /// chrome's title lives here now.
    /// (Build 80, item 9: the live programme title / time range /
    /// Up Next fold-in is removed with the TV Guide.)
    private var slimBarIdentitySegment: some View {
        HStack(spacing: 10) {
            if let artworkURL {
                CachedImage(
                    url: artworkURL,
                    width: 34,
                    height: 34,
                    cornerRadius: 9,
                    contentMode: .fit,
                    iconName: "tv"
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .allowsTightening(true)
                    if isLiveStream {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                            Text(L("player.live_badge"))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.28), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                if let subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .allowsTightening(true)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let onNavigate = onNavigateToDetail {
                let targetId = (type == "series" ? seriesId : streamId) ?? streamId
                onNavigate(type, targetId)
                performPlayerDismiss()
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Build 61 (B14, V-pack) control row / strips / lock / info

    private var bottomControlRow: some View {
        HStack(spacing: 0) {
            // Build 94 (B4): Speed / Subtitles / Audio / Sleep no
            // longer open system Menus or the track-settings sheet —
            // each opens the ONE frosted-glass panel
            // (`PlayerGlassPanel`), and the panel's rows drive the
            // exact same actions (setRate / track selection /
            // PlaybackSleepTimer) the menus drove.
            Button {
                resetTimer()
                openGlassPanel(.speed)
            } label: {
                bottomRowLabel(
                    systemName: "gauge.with.dots.needle.33percent",
                    caption: player.rate == 1.0
                        ? L("player.controls.speed")
                        : Self.speedRateLabel(player.rate)
                )
            }
            .buttonStyle(PressOpacityButtonStyle())
            .accessibilityLabel(L("player.speed.title"))

            // Subtitles — glass panel (track list + appearance).
            // Build 96 (W6, GAPS Player #6): the caption is a STATE
            // caption (Speed's dynamic rate caption is the
            // precedent) — the selected track's published title, or
            // the Off label when subtitles are off — instead of the
            // permanent static "Subtitles" text.
            if !player.isAirPlayPlaybackActive {
                Button {
                    resetTimer()
                    openGlassPanel(.subtitles)
                } label: {
                    bottomRowLabel(systemName: "captions.bubble", caption: subtitleCaption)
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("player.tracks.subtitle"))
            }

            // Audio — glass panel (audio track list).
            // Build 96 (W6): state caption, same rule as Subtitles —
            // the selected audio track's published title.
            if !player.isAirPlayPlaybackActive {
                Button {
                    resetTimer()
                    openGlassPanel(.audio)
                } label: {
                    bottomRowLabel(systemName: "speaker.wave.2", caption: audioCaption)
                }
                .buttonStyle(PressOpacityButtonStyle())
                .accessibilityLabel(L("player.tracks.audio"))
            }

            // Sleep — glass panel driving B4's PlaybackSleepTimer engine.
            Button {
                resetTimer()
                openGlassPanel(.sleep)
            } label: {
                bottomRowLabel(
                    systemName: "moon",
                    caption: sleepCaption
                )
            }
            .buttonStyle(PressOpacityButtonStyle())
            .accessibilityLabel(L("player.sleep.title"))

            // Aspect (V6) — cycles the existing VideoAspectMode set in place:
            // fit (Original) → fill (Fill) → center (Crop/1:1). Build 95
            // (dedup): this bottom-row button is the ONLY aspect control —
            // the top-chrome button and the compact overflow-menu entry
            // that drove the same AppStorage value are removed.
            Button {
                resetTimer()
                cycleVideoAspectMode()
            } label: {
                bottomRowLabel(systemName: selectedAspectMode.iconName, caption: selectedAspectMode.title)
            }
            .buttonStyle(PressOpacityButtonStyle())
            .accessibilityLabel(selectedAspectMode.accessibilityLabel)
        }
        // Build 66 (W6, item 11): no horizontal padding — the row
        // now sits inside the slim bar next to the identity
        // segment and the play/pause + guide controls.
    }

    private static let speedRateOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    private static let sleepMinuteOptions: [Int] = [15, 30, 45, 60]

    private static func speedRateLabel(_ rate: Float) -> String {
        let trimmed = rate == rate.rounded()
            ? String(format: "%.1f", rate)
            : String(rate)
        return "\(trimmed)×"
    }

    /// Build 96 (W6, GAPS Player #6): bottom-row STATE caption for
    /// Subtitles — the selected track's title exactly as the engine
    /// published it in `subtitleTracks` (already language-name
    /// resolved; never re-derived), or the existing Off string when
    /// `currentSubtitleTrackId == -1`.
    private var subtitleCaption: String {
        if player.currentSubtitleTrackId == -1 {
            return L("player.subtitle_off")
        }
        return player.subtitleTracks
            .first(where: { $0.id == player.currentSubtitleTrackId })?.title
            ?? L("player.tracks.subtitle")
    }

    /// Build 96 (W6, GAPS Player #6): bottom-row STATE caption for
    /// Audio — the selected audio track's published title, falling
    /// back to the generic label before any track list arrives.
    private var audioCaption: String {
        player.audioTracks
            .first(where: { $0.id == player.currentAudioTrackId })?.title
            ?? L("player.tracks.audio")
    }

    private var sleepCaption: String {
        if let remaining = sleepTimer.remainingSeconds, sleepTimer.mode != .off {
            return String(format: "%d:%02d", remaining / 60, remaining % 60)
        }
        // Build 96 (W6, GAPS Player #6): an armed end-of-episode
        // timer publishes no `remainingSeconds` (PlaybackSleepTimer
        // leaves it nil in that mode), so it used to be invisible
        // in the row. It now gets its own short state caption from
        // the published timer mode.
        if sleepTimer.mode == .endOfEpisode {
            return L("player.sleep.end_of_episode_short")
        }
        return L("player.sleep_timer.short")
    }

    /// One bottom-row control: SF Symbol over a small caption.
    /// Build 66 (W6, item 11): compact fixed width (was
    /// `maxWidth: .infinity`, sharing a full-width row) so the five
    /// controls fit the slim bar's single row beside the identity
    /// segment; same icon, same caption text, same 44pt minimum
    /// hit height.
    private func bottomRowLabel(systemName: String, caption: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
            Text(caption)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
                .monospacedDigit()
        }
        .foregroundStyle(.white.opacity(0.96))
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
        .frame(width: 48, height: 44)
        .contentShape(Rectangle())
    }

    private func streamInfoRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.white.opacity(0.6))
            Text(value)
        }
    }

    /// Build 96 (W6, GAPS Player #10): the one-time gesture hint
    /// card — four lines naming the real gestures the touch overlay
    /// implements (single tap, horizontal seek swipe, side
    /// brightness/volume swipes in their post-#7 assignment, and
    /// the long-press 2× hold), plus the dismiss button that sets
    /// the persisted seen flag.
    private var gestureHintCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("player.hints.title"))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
            gestureHintRow(systemName: "hand.tap", text: L("player.hints.tap"))
            gestureHintRow(systemName: "arrow.left.and.right", text: L("player.hints.seek"))
            gestureHintRow(systemName: "sun.max", text: L("player.hints.sides"))
            gestureHintRow(systemName: "forward.fill", text: L("player.hints.hold"))
            Button {
                gestureHintsSeen = true
            } label: {
                Text(L("common.ok"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(.white, in: Capsule())
            }
            .buttonStyle(PressScaleButtonStyle())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel(L("common.ok"))
        }
        .padding(16)
        .frame(maxWidth: 340, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
    }

    private func gestureHintRow(systemName: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemName)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Centered minimal capsule used by the V3 swipe indicators.
    private func swipeIndicatorCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                content()
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                Spacer()
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .opacity(fullChromeOpacity)
    }

    // MARK: - Build 94 (B4) glass panel / next episode / edge sliders

    private func openGlassPanel(_ kind: PlayerGlassPanelKind) {
        if kind == .audio || kind == .subtitles || kind == .trackSettings {
            player.updateTracks()
        }
        if kind == .subtitleAppearance {
            // Start the editor from the saved appearance — the same
            // values the engine is currently rendering with.
            subtitlePanelDraft = SubtitleAppearancePersistence.load()
        }
        // The panel has its own dismiss paths (backdrop tap, close
        // button, row selection); the chrome auto-hide timer must
        // not fire underneath it.
        timer?.invalidate()
        withAnimation(.easeInOut(duration: 0.22)) {
            activeGlassPanel = kind
        }
    }

    private func closeGlassPanel() {
        withAnimation(.easeInOut(duration: 0.2)) {
            activeGlassPanel = nil
        }
        resetTimer()
    }

    @ViewBuilder
    private func glassPanelOverlay(_ kind: PlayerGlassPanelKind) -> some View {
        PlayerGlassPanel(
            title: glassPanelTitle(kind),
            systemImage: glassPanelIcon(kind),
            onDismiss: { closeGlassPanel() }
        ) {
            if kind == .subtitleAppearance {
                SubtitleAppearancePanelView(draft: $subtitlePanelDraft)
            } else if kind == .trackSettings {
                // Build 95 (dedup): the former gear sheet, hosted
                // in the glass panel. Build 95 (lead, GAPS P0):
                // the panel no longer receives the debug-overlay
                // binding or the stream URL — the Developer
                // section and the raw credential URL row were
                // removed from this user-facing surface. Build 96
                // (W6): the debug overlay's render block and its
                // AppStorage are removed too — nothing can enable
                // it anymore.
                PlaybackTrackSettingsSheet(
                    player: player
                )
            } else {
                PlayerGlassMenuContent(
                    kind: kind,
                    player: player,
                    sleepTimer: sleepTimer,
                    isLiveStream: isLiveStream,
                    speedOptions: Self.speedRateOptions,
                    sleepOptions: Self.sleepMinuteOptions,
                    onDismiss: { closeGlassPanel() },
                    onOpenSubtitleAppearance: { openGlassPanel(.subtitleAppearance) },
                    onOpenTrackSettings: { openGlassPanel(.trackSettings) }
                )
            }
        }
    }

    private func glassPanelTitle(_ kind: PlayerGlassPanelKind) -> String {
        switch kind {
        case .speed: return L("player.speed.title")
        case .audio: return L("player.tracks.audio")
        case .subtitles: return L("player.tracks.subtitle")
        case .sleep: return L("player.sleep.title")
        case .subtitleAppearance: return L("subtitle.settings_title")
        case .trackSettings: return L("player.tracks.title")
        }
    }

    private func glassPanelIcon(_ kind: PlayerGlassPanelKind) -> String {
        switch kind {
        case .speed: return "gauge.with.dots.needle.33percent"
        case .audio: return "speaker.wave.2"
        case .subtitles: return "captions.bubble"
        case .sleep: return "moon"
        case .subtitleAppearance: return "textformat.size"
        case .trackSettings: return "gearshape"
        }
    }

    /// The live cue text when a subtitle is currently showing, so
    /// the appearance panel previews against the real line; falls
    /// back to the localized sample string.
    private var liveSubtitleSampleText: String {
        if let live = player.engine.subtitleText?.string,
           !live.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return live
        }
        return L("subtitle.sample_preview")
    }

    /// Next-episode button eligibility (build 94, B4): series
    /// playback with a real next episode, inside the last
    /// 30 seconds — and at no other time. The post-end
    /// auto-advance countdown owns the screen once it starts, and
    /// the button yields to it, to the lock and to any open panel.
    private var shouldShowNextEpisodeButton: Bool {
        guard type == "series", !isLiveStream,
              canGoToNextEpisode, onNextEpisode != nil,
              autoAdvanceSecondsRemaining == nil,
              activeGlassPanel == nil, !controlsLocked,
              player.durationMs > 0, player.timeMs > 0
        else { return false }
        let remainingSeconds = Double(player.durationMs - player.timeMs) / 1000
        return remainingSeconds > 0 && remainingSeconds <= 30
    }

    /// Reveal the edge sliders standalone and schedule their
    /// auto-hide ~2 s after the LAST interaction (token-guarded,
    /// the same pattern as the seek pill's lock release).
    private func revealEdgeSliders() {
        edgeSlidersToken &+= 1
        let token = edgeSlidersToken
        if !edgeSlidersVisible {
            withAnimation(.easeInOut(duration: 0.2)) { edgeSlidersVisible = true }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard token == edgeSlidersToken else { return }
            withAnimation(.easeInOut(duration: 0.25)) { edgeSlidersVisible = false }
        }
    }

    // MARK: - Build 61 (B14, V2) screen lock

    private func lockControls() {
        showStreamInfo = false
        controlsLocked = true
        resetTimer()
    }

    /// The only chrome rendered while locked: a small lock indicator capsule;
    /// a long press (0.8s) on it is the unlock affordance. It hides/shows with
    /// the normal controls auto-hide logic (resetTimer / surface tap).
    private var lockedControlsChrome: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .font(.footnote.weight(.bold))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("player.controls.locked"))
                            .font(.footnote.weight(.semibold))
                        Text(L("player.controls.unlock_hold"))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                .contentShape(Capsule())
                .onLongPressGesture(minimumDuration: 0.8) {
                    controlsLocked = false
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    resetTimer()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L("player.controls.locked"))
                .accessibilityHint(L("player.controls.unlock_hold"))
                Spacer()
            }
            Spacer()
        }
    }

    // MARK: - Build 61 (B14, V3) additive swipe gestures

    private func handleSurfacePanBegan(location: CGPoint, container: CGSize) {
        swipeKind = nil
        swipeSeekTargetMs = nil
        swipeLevelValue = nil
        swipeStartTimeMs = player.timeMs
        // Build 94 (B4): a drag that starts in either edge strip
        // reveals the edge sliders (brightness left, volume right).
        if location.x <= 44 || location.x >= container.width - 44 {
            revealEdgeSliders()
        }
    }

    private func handleSurfacePanChanged(translation: CGSize, location: CGPoint, container: CGSize) {
        if swipeKind == nil {
            guard max(abs(translation.width), abs(translation.height)) > 12 else { return }
            if abs(translation.width) > abs(translation.height) {
                // Horizontal = seek; VOD/catch-up only (live is not seekable).
                guard effectiveSeekable, player.durationMs > 0 else { return }
                swipeKind = .seek
            } else if location.x > container.width / 2 {
                // Build 96 (W6, GAPS Player #7): SWAPPED — the
                // surface swipe now matches the edge sliders and
                // every top-tier player: right half vertical =
                // volume (the right edge slider is volume). The
                // old assignment (right = brightness) contradicted
                // the visible sliders on the same screen.
                swipeKind = .volume
                swipeStartLevel = Double(systemVolumeBridge.outputVolume)
            } else {
                // Left half vertical = brightness (matches the
                // left edge slider).
                swipeKind = .brightness
                swipeStartLevel = Double(player.screenBrightness)
            }
            // Keep the chrome (and this gesture's indicators) alive mid-swipe.
            timer?.invalidate()
        }

        guard let kind = swipeKind else { return }
        switch kind {
        case .seek:
            // Full-width swipe scrubs a quarter of the timeline; the preview
            // updates live and the seek itself commits on release.
            let deltaMs = Double(translation.width) / max(container.width, 1)
                * 0.25 * Double(player.durationMs)
            let target = Double(swipeStartTimeMs) + deltaMs
            swipeSeekTargetMs = Int64(min(max(target, 0), Double(player.durationMs)))
        case .brightness:
            let value = min(max(swipeStartLevel - Double(translation.height) / 360.0, 0), 1)
            swipeLevelValue = value
            player.setScreenBrightness(CGFloat(value))
            revealEdgeSliders()
        case .volume:
            let value = min(max(swipeStartLevel - Double(translation.height) / 360.0, 0), 1)
            swipeLevelValue = value
            systemVolumeBridge.setOutputVolume(Float(value))
            revealEdgeSliders()
        }
    }

    private func handleSurfacePanEnded(translation: CGSize) {
        if swipeKind == .seek, let target = swipeSeekTargetMs {
            player.seekAbsolute(to: Double(target) / 1000.0)
        }
        swipeKind = nil
        swipeSeekTargetMs = nil
        swipeLevelValue = nil
        resetTimer()
    }

    private var totalDurationLabel: String {
        if isLiveStream { return L("player.live_badge") }
        if player.durationMs > 500 { return formatMs(Int(player.durationMs)) }
        return "--:--"
    }

    /// Build 96 (W6, GAPS Player #11): the seek pill's centred
    /// readout — elapsed / total, plus the remaining time derived
    /// from the same two published values (nothing new measured).
    private func seekPillTimeLabel(displayedMs: Int) -> String {
        let base = "\(formatMs(displayedMs)) / \(totalDurationLabel)"
        guard player.durationMs > 500 else { return base }
        let remainingMs = max(Int(player.durationMs) - displayedMs, 0)
        return "\(base) · -\(formatMs(remainingMs))"
    }

    private func formatMs(_ ms: Int) -> String {
        let totalSeconds = max(ms, 0) / 1000
        let h = totalSeconds / 3600
        let m = (totalSeconds % 3600) / 60
        let s = totalSeconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private func appendBitrateSample(_ bps: Double) {
        let now = Date()
        if bps > 0 {
            bitrateSamples.append((time: now, bps: bps))
        }
        let cutoff = now.addingTimeInterval(-5)
        bitrateSamples.removeAll { $0.time < cutoff }
    }

    private func formatBitrate(_ bps: Double) -> String {
        let mbps = bps / 1_000_000
        if mbps >= 1 { return String(format: "%.2fM", mbps) }
        let kbps = bps / 1_000
        return String(format: "%.0fK", kbps)
    }

    private var canEnterPiPNow: Bool {
        player.state == .playing
            && player.isPlaying
            && player.engine.isPlaybackEstablished
            && !player.engine.isPaused
            && !player.engine.isBuffering
    }

    private func glassIconButton(
        systemName: String, size: CGFloat,
        symbolSize: CGFloat? = nil,
        action: @escaping () -> Void
    ) -> some View {
        GlassSystemIconButton(
            systemName: systemName,
            pointSize: symbolSize ?? size * 0.34,
            buttonSize: size,
            action: {
                resetTimer()
                action()
            }
        )
    }

    private func resetTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { _ in
            // Never hide the chrome mid-scrub: removing the timeline cancels the drag
            // without onEditingChanged(false), leaking isScrubbing=true and dropping
            // the seek. A held-still thumb schedules no drag ticks, so guard here too.
            guard !isScrubbing else {
                resetTimer()
                return
            }
            // Cross-fade out like the native player instead of a hard cut.
            withAnimation(Motion.tabFade) { showControls = false }
        }
    }

    private func resetVideoTransformForAspectSwitch() {
        withAnimation(.easeInOut(duration: 0.2)) {
            videoPinchBase = 1
            videoZoomPan.pinchLive = 1
            videoPanCommitted = .zero
        }
    }

    private func applySelectedAspectMode(force: Bool = false) {
        player.setAspectMode(selectedAspectMode, force: force)
    }

    private func showAspectToast() {
        showTransientToast(selectedAspectMode.title, iconName: selectedAspectMode.iconName)
    }

    /// Build 96 (W6): the aspect toast generalized — same capsule,
    /// same token-guarded 1.3 s lifetime, caller-supplied text and
    /// icon. Used by the aspect cycle and by the PiP unavailable
    /// feedback (GAPS Player #12).
    private func showTransientToast(_ text: String, iconName: String) {
        aspectToastToken &+= 1
        let token = aspectToastToken
        withAnimation(.easeInOut(duration: 0.18)) {
            aspectToastText = text
            aspectToastIconName = iconName
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard token == aspectToastToken else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                aspectToastText = nil
                aspectToastIconName = nil
            }
        }
    }
}

/// Applies `.clipped()` only when needed, so fit/center playback avoids the extra
/// offscreen compositing pass (cheaper on open and during the pull-down morph).
private struct ConditionalClip: ViewModifier {
    let active: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if active { content.clipped() } else { content }
    }
}

/// Canlı oynatıcıda oynatmayı kesmeden kanal listesi göstermek için kullanılan alt yatay panel.
/// Üstte yatay kategori çipleri, altta yatay kaydırılan kanal kartları bulunur.
struct LiveChannelSidePanel: View {
    let sections: [ChannelPanelSection]
    let currentItemId: String?
    let onSelectChannel: (String) -> Void

    @State private var selectedCategoryId: String

    init(
        sections: [ChannelPanelSection],
        currentItemId: String?,
        onSelectChannel: @escaping (String) -> Void
    ) {
        self.sections = sections
        self.currentItemId = currentItemId
        self.onSelectChannel = onSelectChannel
        let initialId: String = {
            if let cid = currentItemId,
               let match = sections.first(where: { section in
                   section.items.contains(where: { $0.id == cid })
               }) {
                return match.id
            }
            return sections.first?.id ?? ""
        }()
        _selectedCategoryId = State(initialValue: initialId)
    }

    private var activeItems: [ChannelPanelItem] {
        sections.first(where: { $0.id == selectedCategoryId })?.items ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            categoryPicker
            channelStrip
        }
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.55))
        .overlay(alignment: .top) {
            Rectangle()
                .frame(height: 0.5)
                .foregroundStyle(Color.white.opacity(0.18))
        }
        .contentShape(Rectangle())
    }

    private var categoryPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(sections) { section in
                        Button {
                            selectedCategoryId = section.id
                        } label: {
                            Text(section.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .allowsTightening(true)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selectedCategoryId == section.id ? Color.accentColor : Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(PressOpacityButtonStyle())
                        .id(section.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onAppear { scrollToSelectedCategory(proxy: proxy) }
            .onChange(of: selectedCategoryId) { _, _ in
                scrollToSelectedCategory(proxy: proxy)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func scrollToSelectedCategory(proxy: ScrollViewProxy) {
        guard sections.contains(where: { $0.id == selectedCategoryId }) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(selectedCategoryId, anchor: .center)
            }
        }
    }

    private var channelStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(activeItems) { item in
                        channelCard(item: item)
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .frame(height: 104)
            .onAppear { scrollToCurrent(proxy: proxy) }
            .onChange(of: selectedCategoryId) { _, _ in
                scrollToCurrent(proxy: proxy)
            }
            .onChange(of: currentItemId) { _, _ in
                syncCategoryToCurrentIfNeeded()
                scrollToCurrent(proxy: proxy)
            }
        }
    }

    private func scrollToCurrent(proxy: ScrollViewProxy) {
        guard let cid = currentItemId,
              activeItems.contains(where: { $0.id == cid }) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(cid, anchor: .center)
            }
        }
    }

    private func syncCategoryToCurrentIfNeeded() {
        guard let cid = currentItemId else { return }
        guard let section = sections.first(where: { $0.items.contains(where: { $0.id == cid }) }) else { return }
        if selectedCategoryId != section.id {
            selectedCategoryId = section.id
        }
    }

    private func channelCard(item: ChannelPanelItem) -> some View {
        let isCurrent = item.id == currentItemId
        return Button {
            onSelectChannel(item.id)
        } label: {
            VStack(alignment: .center, spacing: 6) {
                CachedImage(
                    url: item.iconURL,
                    width: 56,
                    height: 56,
                    cornerRadius: 8,
                    iconName: "tv",
                    loadProfile: .standard
                )
                Text(item.name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .multilineTextAlignment(.center)
                    .frame(width: 72)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCurrent ? Color.white.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

private struct WatchHistoryTags: Equatable {
    let playlistId: UUID
    let streamId: String
    let type: String
    let seriesId: String?
    let title: String
    let secondaryTitle: String?
    let imageURL: String?
    let containerExtension: String?
}
