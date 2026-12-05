import SwiftUI

/// Build 94 (B4): the menu contents hosted by `PlayerGlassPanel` —
/// playback speed, audio tracks, subtitle tracks and the sleep
/// timer. Every row drives the EXACT action the old system `Menu`s
/// and the track-settings sheet drove (`player.setRate`,
/// `player.selectAudioTrack(id:)`, `player.selectSubtitleTrack(id:)`,
/// `PlaybackSleepTimer` arm/cancel); only the presentation changed.
/// Selecting a value closes the panel, like a menu.
struct PlayerGlassMenuContent: View {
    let kind: PlayerGlassPanelKind
    @ObservedObject var player: VideoPlayerController
    @ObservedObject var sleepTimer: PlaybackSleepTimer
    let isLiveStream: Bool
    let speedOptions: [Float]
    let sleepOptions: [Int]
    var onDismiss: () -> Void
    var onOpenSubtitleAppearance: () -> Void
    /// Build 96 (W6, GAPS Player #5): routes to the ONE glass
    /// panel that hosts video tracks / audio delay / subtitle
    /// import (`PlaybackTrackSettingsSheet` in `.trackSettings`).
    var onOpenTrackSettings: () -> Void

    var body: some View {
        Group {
            switch kind {
            case .speed:
                speedList
            case .audio:
                audioList
            case .subtitles:
                subtitleList
            case .sleep:
                sleepList
            case .subtitleAppearance, .trackSettings:
                // Hosted directly by PlayerView's glass-panel
                // overlay (dedicated content views), not here.
                EmptyView()
            }
        }
    }

    // MARK: - Speed

    private var speedList: some View {
        menuScroll {
            ForEach(speedOptions, id: \.self) { rate in
                PlayerGlassMenuRow(
                    title: Self.speedRateLabel(rate),
                    isSelected: abs(player.rate - rate) < 0.01
                ) {
                    player.setRate(rate)
                    onDismiss()
                }
            }
        }
    }

    static func speedRateLabel(_ rate: Float) -> String {
        let trimmed = rate == rate.rounded()
            ? String(format: "%.1f", rate)
            : String(rate)
        return "\(trimmed)×"
    }

    // MARK: - Tracks (audio / subtitle)

    private func trackList(
        items: [TrackMenuOption],
        currentId: Int,
        emptyLabel: String,
        select: @escaping (Int) -> Void
    ) -> some View {
        menuScroll {
            if items.isEmpty {
                Text(emptyLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.04))
                    )
            } else {
                ForEach(items) { item in
                    PlayerGlassMenuRow(
                        title: item.title,
                        detail: item.detail,
                        isSelected: item.id == currentId
                    ) {
                        select(item.id)
                        onDismiss()
                    }
                }
            }
        }
    }

    // MARK: - Audio (tracks + routed rows)

    /// Build 96 (W6, GAPS Player #5): the Audio panel was ONLY a
    /// track list, orphaning two real features that live in the
    /// track-settings panel — video-track / quality selection and
    /// the audio-delay slider. The rows below do not duplicate
    /// those controls (the no-duplication law): they are signposts
    /// that swap this panel for the ONE panel hosting the actual
    /// controls, with the current value as the row detail.
    private var audioList: some View {
        VStack(spacing: 8) {
            trackList(
                items: player.audioTracks,
                currentId: player.currentAudioTrackId,
                emptyLabel: L("player.tracks.empty.audio"),
                select: { player.selectAudioTrack(id: $0) }
            )
            Divider()
                .overlay(Color.white.opacity(0.08))
                .padding(.horizontal, 4)
            PlayerGlassMenuRow(
                title: L("player.tracks.quality"),
                detail: player.videoTracks
                    .first(where: { $0.id == player.currentVideoTrackId })?.title,
                isSelected: false
            ) {
                onOpenTrackSettings()
            }
            PlayerGlassMenuRow(
                title: L("player.audio_delay.label"),
                detail: audioDelayDetail,
                isSelected: false
            ) {
                onOpenTrackSettings()
            }
        }
    }

    /// The audio-delay row's detail: the persisted value the
    /// track-settings slider edits, formatted exactly as that
    /// slider's own readout formats it.
    private var audioDelayDetail: String {
        let ms = Int((AudioDelayPersistence.load() * 1000).rounded())
        if ms == 0 { return L("subtitle.no_delay") }
        return ms > 0 ? "+\(ms) ms" : "\(ms) ms"
    }

    private var subtitleList: some View {
        VStack(spacing: 8) {
            trackList(
                items: player.subtitleTracks,
                currentId: player.currentSubtitleTrackId,
                emptyLabel: L("player.tracks.empty.subtitle"),
                select: { player.selectSubtitleTrack(id: $0) }
            )
            Divider()
                .overlay(Color.white.opacity(0.08))
                .padding(.horizontal, 4)
            // The appearance editor is the second half of the
            // subtitle menu: it swaps this panel's content for the
            // editor panel (still over the video, still glass).
            PlayerGlassMenuRow(
                title: L("player.a11y.subtitle_appearance"),
                detail: L("player.glass.appearance_hint"),
                isSelected: false
            ) {
                onOpenSubtitleAppearance()
            }
            // Build 96 (W6, GAPS Player #5): subtitle-file import
            // was likewise orphaned in the track-settings panel.
            // This row is a signpost to that ONE import control
            // (not a second importer), gated exactly like the
            // panel's own section (`!isLiveStream`).
            if !isLiveStream {
                PlayerGlassMenuRow(
                    title: L("player.subtitle_import.button"),
                    isSelected: false
                ) {
                    onOpenTrackSettings()
                }
            }
        }
    }

    // MARK: - Sleep timer

    private var sleepList: some View {
        menuScroll {
            // Build 96 (W6, GAPS Player #15): while a minutes timer
            // is armed, the panel header shows its live remaining
            // time and offers a one-tap +10 minutes extend (the
            // timer's own `extend(byMinutes:)` — the panel stays
            // open so the new remaining time is visible). Quick
            // cancel already exists as the Off row below.
            if case .minutes = sleepTimer.mode,
               let remaining = sleepTimer.remainingSeconds {
                Text(sleepRemainingText(remaining))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                PlayerGlassMenuRow(
                    title: L("player.sleep.add_10_minutes"),
                    detail: sleepRemainingText(remaining + 600),
                    isSelected: false
                ) {
                    sleepTimer.extend(byMinutes: 10)
                }
            }
            PlayerGlassMenuRow(
                title: L("player.sleep.off"),
                isSelected: sleepTimer.mode == .off
            ) {
                sleepTimer.cancel()
                onDismiss()
            }
            ForEach(sleepOptions, id: \.self) { minutes in
                PlayerGlassMenuRow(
                    title: L("player.sleep.minutes", minutes),
                    isSelected: sleepTimer.mode == .minutes(minutes)
                ) {
                    sleepTimer.arm(minutes: minutes, player: player)
                    onDismiss()
                }
            }
            if !isLiveStream {
                PlayerGlassMenuRow(
                    title: L("player.sleep.end_of_episode"),
                    isSelected: sleepTimer.mode == .endOfEpisode
                ) {
                    sleepTimer.armEndOfEpisode(player: player)
                    onDismiss()
                }
            }
        }
    }

    // MARK: - Helpers

    /// m:ss readout matching the bottom row's sleep caption format.
    private func sleepRemainingText(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func menuScroll<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                rows()
            }
            .padding(.vertical, 2)
        }
        .frame(maxHeight: 320)
        .scrollIndicators(.hidden)
    }
}
