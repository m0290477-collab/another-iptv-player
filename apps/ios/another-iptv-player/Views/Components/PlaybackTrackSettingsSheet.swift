import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Build 95 (dedup): this is no longer a sheet. The content below
/// is hosted INSIDE the player's one frosted-glass panel
/// (`PlayerGlassPanel`, kind `.trackSettings`) over the playing
/// video — same component, same tap-outside / close dismissal as
/// the speed / audio / subtitles / sleep panels. Every control
/// drives the exact action it drove as a full-screen page (track
/// selection, audio delay, subtitle import, night mode); only
/// the presentation changed. The type name is kept so call sites
/// and history stay greppable.
///
/// Build 95 (lead, GAPS P0): the Developer section (debug-overlay
/// toggle) and the Stream URL section (the full stream URL —
/// which for Xtream IS the credential — rendered in monospace
/// with text selection and a copy button) are REMOVED from this
/// user-facing panel. Nothing here renders or copies a stream
/// URL anymore.
struct PlaybackTrackSettingsSheet: View {
    @ObservedObject var player: VideoPlayerController
    @State private var showSubtitleImporter = false
    @State private var showSubtitleImportError = false
    @State private var audioDelaySeconds: Double

    /// Build 96 (X-3): the Audio Sync slider starts from the
    /// player's EFFECTIVE audio delay (the per-content override
    /// for the loaded content when one is stored, the global value
    /// otherwise) — the value the engine is actually running with.
    /// It used to start from `AudioDelayPersistence.load()` (global
    /// only), so for per-content content the slider displayed a
    /// delay the engine was not using and the first move overwrote
    /// both stores from that wrong start. Seeding via the `@State`
    /// initial value (not an `onAppear` assignment) means opening
    /// the panel fires no `onChange` and writes nothing; a slider
    /// move still drives `player.applyAudioDelaySeconds` exactly
    /// as before (global save + per-content memory).
    init(player: VideoPlayerController) {
        _player = ObservedObject(wrappedValue: player)
        _audioDelaySeconds = State(initialValue: player.effectiveAudioDelaySeconds)
    }

    private static let subtitleContentTypes: [UTType] =
        ["srt", "ass", "ssa", "vtt", "sub", "smi"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Build 95 (dedup, coordinator point 2): ONLY the
                // video-track list stays here — it is the one track
                // type with no glass menu of its own. Audio and
                // subtitle track selection live EXACTLY ONCE, in
                // the glass audio / subtitles menus
                // (`PlayerGlassMenuContent`); the duplicate audio /
                // subtitle sections this page used to carry are
                // removed, so each track type is selectable in
                // exactly one surface (video → this panel, audio →
                // glass audio menu, subtitles → glass subtitles
                // menu).
                trackSection(
                    title: L("player.tracks.video"),
                    items: player.videoTracks,
                    currentId: player.currentVideoTrackId,
                    emptyLabel: L("player.tracks.empty.video"),
                    select: { player.selectVideoTrack(id: $0) }
                )
                audioDelaySection
                if !player.isLiveStream {
                    importedSubtitlesSection
                }
                // Build 61 (B14, V1): B4's speed + sleep sections were REMOVED
                // from this sheet — both controls now live ONLY in the player's
                // bottom control row (single instance). The PlaybackSleepTimer
                // engine below is unchanged and is driven from the player row.
                nightAudioSection
            }
        }
        .frame(maxHeight: 360)
        .onAppear { player.updateTracks() }
        .onChange(of: audioDelaySeconds) { _, new in
            player.applyAudioDelaySeconds(new)
        }
        .fileImporter(
            isPresented: $showSubtitleImporter,
            allowedContentTypes: Self.subtitleContentTypes,
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let picked = urls.first else { return }
            do {
                try player.importSubtitleFile(at: picked)
            } catch {
                showSubtitleImportError = true
            }
        }
        .alert(L("player.subtitle_import.failed"), isPresented: $showSubtitleImportError) {
            Button(L("common.close"), role: .cancel) {}
        }
    }

    /// Imported files are stored for this content and loaded automatically on future playbacks.
    /// Build 95: swipe-to-delete (a `List` affordance) becomes an
    /// explicit per-row delete button inside the glass panel; the
    /// delete action (`player.deleteImportedSubtitle`) is unchanged.
    private var importedSubtitlesSection: some View {
        glassSection(
            title: L("player.subtitle_import.section"),
            footer: L("player.subtitle_import.footer")
        ) {
            ForEach(player.importedSubtitleFiles, id: \.self) { file in
                HStack(spacing: 10) {
                    Label(file.lastPathComponent, systemImage: "doc.text")
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button {
                        player.deleteImportedSubtitle(file)
                    } label: {
                        Image(systemName: "trash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("common.delete"))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            PlayerGlassMenuRow(
                title: L("player.subtitle_import.button"),
                isSelected: false
            ) {
                showSubtitleImporter = true
            }
        }
    }

    // MARK: - Build 61 (B10, Q5): dialogue / night audio mode
    //
    // ONE additive section beside B4's speed/sleep sections. The
    // toggle writes the persisted preference the engine reads in
    // `KSPlayerEngine.makeOptions` (NightAudioMode): dynamic-range
    // compression via KSOptions' FFmpeg audio filters, so quiet
    // dialogue stays clear at low volume. It takes effect from
    // the next stream start (KSOptions are consumed at load) and
    // only on the FFmpeg decode path — the footer says both.

    @State private var nightAudioEnabled = NightAudioMode.isEnabled

    // Build 95: presentation restyled to the glass section; the
    // store is UNCHANGED — this toggle still writes NightAudioMode
    // (key "player.nightAudioMode"), a separate feature/store from
    // Settings' loudness normalization. Do not merge or rename.
    private var nightAudioSection: some View {
        glassSection(
            title: L("nightmode.section"),
            footer: L("nightmode.footer")
        ) {
            Toggle(isOn: $nightAudioEnabled) {
                Text(L("nightmode.title"))
                    .font(.subheadline.weight(.medium))
            }
            .onChange(of: nightAudioEnabled) { _, newValue in
                NightAudioMode.setEnabled(newValue)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    // Build 95: presentation restyled only — the slider still
    // drives `player.applyAudioDelaySeconds` via the existing
    // `onChange` in `body` (global save + per-content memory),
    // exactly as before; no second audio-delay control is added.
    private var audioDelaySection: some View {
        glassSection(
            title: L("player.audio_delay.section"),
            footer: L("player.audio_delay.footer")
        ) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("player.audio_delay.label"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(audioDelayDisplay)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: $audioDelaySeconds,
                    in: AudioDelayPersistence.range,
                    step: AudioDelayPersistence.step
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private var audioDelayDisplay: String {
        let ms = Int((audioDelaySeconds * 1000).rounded())
        if ms == 0 { return L("subtitle.no_delay") }
        return ms > 0 ? "+\(ms) ms" : "\(ms) ms"
    }

    /// One titled group inside the glass panel: small-caps header,
    /// the rows, and an optional footnote — the glass-panel
    /// equivalent of the old `List` `Section`, reusing the panel's
    /// own typography (no new panel style).
    @ViewBuilder
    private func glassSection<Rows: View>(
        title: String,
        footer: String? = nil,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            rows()
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
            }
        }
    }

    /// Track rows reuse the glass menus' own row component
    /// (`PlayerGlassMenuRow`) so this panel's selectable rows look
    /// and behave exactly like the audio/subtitle glass menus.
    @ViewBuilder
    private func trackSection(
        title: String,
        items: [TrackMenuOption],
        currentId: Int,
        emptyLabel: String,
        select: @escaping (Int) -> Void
    ) -> some View {
        glassSection(title: title) {
            if items.isEmpty {
                Text(emptyLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                ForEach(items) { item in
                    PlayerGlassMenuRow(
                        title: item.title,
                        detail: item.detail,
                        isSelected: item.id == currentId
                    ) {
                        select(item.id)
                    }
                }
            }
        }
    }
}

/// Sleep timer behind the sheet's Sleep Timer section. Shared instance, so an
/// armed timer keeps running after the sheet is dismissed; when it fires it
/// pauses the player it was armed from (the controller is held weakly — if
/// that player goes away first, the timer simply cancels itself).
@MainActor
final class PlaybackSleepTimer: ObservableObject {
    static let shared = PlaybackSleepTimer()

    enum Mode: Equatable {
        case off
        case minutes(Int)
        case endOfEpisode
    }

    @Published private(set) var mode: Mode = .off
    /// Countdown for `.minutes` mode, shown in the sheet footer; nil otherwise.
    @Published private(set) var remainingSeconds: Int?

    private weak var player: VideoPlayerController?
    private var tickTask: Task<Void, Never>?
    /// Set once the armed item reaches `.ended`: the player's auto-advance
    /// starts the next episode a few seconds later, and that start is what
    /// this timer exists to stop.
    private var endedWatchDeadline: Date?

    private init() {}

    func arm(minutes: Int, player: VideoPlayerController) {
        self.player = player
        mode = .minutes(minutes)
        remainingSeconds = minutes * 60
        endedWatchDeadline = nil
        startTicking()
    }

    func armEndOfEpisode(player: VideoPlayerController) {
        self.player = player
        mode = .endOfEpisode
        remainingSeconds = nil
        endedWatchDeadline = nil
        startTicking()
    }

    /// Build 96 (W6, GAPS Player #15): extend an armed `.minutes`
    /// timer in place — the tick loop already counts
    /// `remainingSeconds` down, so adding to it is the whole
    /// change; mode (the chosen preset) is untouched. No-op in
    /// every other mode.
    func extend(byMinutes minutes: Int) {
        guard case .minutes = mode, let remaining = remainingSeconds else { return }
        remainingSeconds = remaining + minutes * 60
    }

    func cancel() {
        mode = .off
        remainingSeconds = nil
        endedWatchDeadline = nil
        tickTask?.cancel()
        tickTask = nil
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard let player else { cancel(); return }
        switch mode {
        case .off:
            cancel()
        case .minutes:
            guard let remaining = remainingSeconds else { cancel(); return }
            if remaining <= 1 {
                pausePlayback()
                cancel()
            } else {
                remainingSeconds = remaining - 1
            }
        case .endOfEpisode:
            tickEndOfEpisode(player)
        }
    }

    private func tickEndOfEpisode(_ player: VideoPlayerController) {
        if player.state == .ended, endedWatchDeadline == nil {
            endedWatchDeadline = Date().addingTimeInterval(10)
        }
        if let deadline = endedWatchDeadline {
            if player.isPlaying {
                // Auto-advance started the next episode inside the watch window.
                pausePlayback()
                cancel()
            } else if Date() > deadline {
                cancel()
            }
            return
        }
        // Pause just before the item's end, so the player's post-end
        // auto-advance countdown never starts.
        guard player.isPlaying, player.durationMs > 0 else { return }
        let remaining = Double(player.durationMs - player.timeMs) / 1000
        if remaining <= 1.5 {
            pausePlayback()
            cancel()
        }
    }

    private func pausePlayback() {
        guard let player, player.isPlaying else { return }
        player.togglePlayPause()
    }
}
