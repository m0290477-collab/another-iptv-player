import SwiftUI

// MARK: - Build 95 (Settings team, Playback worker)
//
// The hub's Playback page, extracted from
// Views/Components/SettingsComponents.swift (PlaybackSettingsSection
// was lines 1889–2001, PlayerSettingsSection lines 2864–2941) and
// REORGANIZED — no key changed, no control dropped, no control
// duplicated. The hub renders PlayerSettingsSection first, then
// PlaybackSettingsSection, so the page now reads in this order:
//
//   1. Player (PlayerSettingsSection) — player behaviour:
//      buffer size, PiP, background play, long-press speed-up,
//      video fit.
//   2. Playback (PlaybackSettingsSection, first card) — play last
//      channel on launch (launch resume), auto-play next episode,
//      default sleep timer, data saver, dead-channel hiding.
//   3. Subtitles & Audio (PlaybackSettingsSection, second card) —
//      subtitle appearance, audio delay, night / dialogue mode,
//      loudness normalization, audio-only default. The hub's
//      separate "Subtitles & Audio" door is being removed (it only
//      ever pointed at this same page), so every subtitle/audio
//      control lives under this one clearly-titled card.
//
// SINGLE SOURCE OF TRUTH (audited against the in-player surfaces —
// PlaybackTrackSettingsSheet,
// SubtitleAppearanceSheet / SubtitleAppearancePanelView, PlayerView):
// every control that also exists in the player reads/writes the
// SAME store from both surfaces (see the cross-reference table in
// reports/b95-settings-playback.md). One gap was found and fixed
// here: Night / dialogue mode existed ONLY in the player's track
// sheet (NightAudioMode, key `player.nightAudioMode`) with no
// Settings control at all — the toggle below binds that exact key
// through `NightAudioMode.defaultsKey`, so Settings and the player
// can never disagree. The shared row helpers
// (VideoFitSettingsRow, SubtitleAppearanceSettingsRow,
// AudioDelaySettingsRow) stay in SettingsComponents.swift and are
// used, not redefined.

/// Player behaviour (build 95: the first card on the Playback
/// page) — the engine/behaviour toggles. Every row is bound to
/// the exact UserDefaults key its reader uses: the buffer picker
/// is read by KSPlayerEngine where its options are built, and
/// PiP / background / long-press / video fit share their keys
/// with PlayerView's own @AppStorage bindings.
struct PlayerSettingsSection: View {
    @AppStorage("player.bufferSize") private var bufferSize = "default"
    @AppStorage("player.pipEnabled") private var pipEnabled = true
    @AppStorage("player.continuePlayingInBackground") private var continuePlayingInBackground = true
    @AppStorage("player.speedUpOnLongPress") private var speedUpOnLongPress = true
    // Build 105: the Skip Intro length — the name revives the
    // key build 66 deleted as a fossil (its control then had no
    // reader); build 105's player overlay button is the real
    // reader, seeking by exactly this many seconds.
    @AppStorage("player.skipIntroLengthSeconds") private var skipIntroLengthSeconds = 85

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.group.player"), thisPlaylist: false)) {
            // Buffer size (Low / Default / High) — moved here
            // from the old Playback group in build 95: it is an
            // engine behaviour, read by KSPlayerEngine from this
            // exact key (`player.bufferSize`).
            SettingsPickerRow(
                systemImage: "waveform.path",
                tint: .teal,
                title: L("settings.buffer.title"),
                selection: $bufferSize
            ) {
                Text(L("settings.buffer.low")).tag("low")
                Text(L("settings.buffer.default")).tag("default")
                Text(L("settings.buffer.high")).tag("high")
            }

            Toggle(isOn: $pipEnabled) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "pip.enter", tint: AppTheme.elevated)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.pip.title"))
                        Text(L("settings.player.pip.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $continuePlayingInBackground) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "speaker.wave.2.fill", tint: SectionTheme.series)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.background.title"))
                        Text(L("settings.player.background.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $speedUpOnLongPress) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "timer", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.longpress.title"))
                        Text(L("settings.player.longpress.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Default video fit — the shared row binds the SAME
            // key the player cycles (`player.videoAspectMode`).
            VideoFitSettingsRow()

            // Build 105: Skip Intro length — how far the player
            // overlay's Skip Intro button (series episodes only)
            // seeks forward, through the same `jump(seconds:)`
            // path as the ±30 s buttons.
            SettingsPickerRow(
                systemImage: "forward.fill",
                tint: SectionTheme.series,
                title: L("settings.player.skip_intro.title"),
                selection: $skipIntroLengthSeconds
            ) {
                ForEach([30, 60, 85, 90, 120], id: \.self) { seconds in
                    Text(L("settings.player.skip_intro.seconds", seconds)).tag(seconds)
                }
            }
        }
        .settingsCardRows()
    }
}

/// Playback + Subtitles & Audio (build 95: the second and third
/// cards on the Playback page). Two sections in one struct: the
/// hub places this struct after PlayerSettingsSection, so the
/// Playback card lands second and the Subtitles & Audio card
/// third, completing the page order.
struct PlaybackSettingsSection: View {
    @AppStorage("app.playLastChannelOnLaunch") private var playLastChannel = false
    @AppStorage("player.autoPlayNextEpisode") private var autoPlayNextEpisode = true
    @AppStorage("player.defaultSleepTimerMinutes") private var defaultSleepTimerMinutes = 0
    // Build 61 (B9): P6 data saver, Q10 dead channels.
    @AppStorage(DataSaverService.toggleKey) private var dataSaverOnCellular = false
    /// Build 96 (Settings #12): the path monitor's live state —
    /// observed so the "active now" row under the toggle appears
    /// and disappears as the connection changes.
    @ObservedObject private var dataSaverService = DataSaverService.shared
    /// Build 96 (Settings #6): the player's remembered track
    /// choices (`PlaybackTrackPreferences`), loaded on appear
    /// for the Subtitles & Audio card's view/clear surface.
    @State private var trackPrefs = PlaybackTrackPreferences.load()
    @State private var hasPerContentTrackPrefs = false
    @AppStorage(ChannelHealthStore.hideDeadKey) private var hideDeadChannels = false
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    // Build 61 (B9): Q1 loudness.
    @AppStorage("player.loudnessNormalization") private var loudnessNormalization = false
    // Build 61 (FA, H1): audio-only Settings default — the exact
    // key AudioOnlyStore reads (`player.audioOnlyDefault`); a
    // per-channel choice in the long-press menu wins over it.
    @AppStorage(AudioOnlyStore.defaultKey) private var audioOnlyDefault = false
    // Build 95: night / dialogue mode — the SAME store the
    // player's track sheet toggles (`NightAudioMode`,
    // `player.nightAudioMode`). This control did not exist in
    // Settings before build 95; the key is the player's own, so
    // there is exactly one writer pair, never two stores.
    @AppStorage(NightAudioMode.defaultsKey) private var nightAudioEnabled = false

    var body: some View {
        Group {
            playbackCard
            subtitlesAudioCard
        }
        .onAppear { refreshTrackPrefs() }
    }

    // MARK: - Playback

    private var playbackCard: some View {
        Section(header: ScopedSectionHeader(title: L("settings.playback.title"), thisPlaylist: false)) {
            // "Play last channel on launch" — the launch-resume
            // toggle, consumed at launch by LaunchResumeService
            // through the pending-playback path (same key).
            Toggle(isOn: $playLastChannel) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "play.circle.fill", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.play_last.title"))
                        Text(L("settings.play_last.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $autoPlayNextEpisode) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "play.fill", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.player.autonext.title"))
                        Text(L("settings.player.autonext.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // The persisted sleep-timer DEFAULT. Build 105
            // gives this key its reader at last: PlayerView arms
            // a one-shot timer from it when the player presents
            // (and re-arms if the value changes), pauses
            // playback when it elapses, and cancels it when the
            // player closes — until build 105 nothing read the
            // key and the timer described here did not exist.
            // Build 105 also adds the 90 / 120 min steps.
            SettingsPickerRow(
                systemImage: "moon.fill",
                tint: AppTheme.elevated,
                title: L("settings.player.sleep_default.title"),
                selection: $defaultSleepTimerMinutes
            ) {
                Text(L("common.off")).tag(0)
                ForEach([15, 30, 45, 60, 90, 120], id: \.self) { minutes in
                    Text(L("player.sleep_timer.minutes", minutes)).tag(minutes)
                }
            }

            // Build 61 (B9, P6): data saver — on cellular, defers
            // background refresh and channel pre-warming.
            Toggle(isOn: $dataSaverOnCellular) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "antenna.radiowaves.left.and.right", tint: .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("datasaver.title"))
                        Text(L("datasaver.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Build 96 (Settings #12): "active now" visibility —
            // while the saver is actually in effect (toggle on AND
            // the live path is cellular), say so right under the
            // toggle, so deferred refreshes/pre-warming read as
            // the user's own setting, not as the app misbehaving.
            if dataSaverOnCellular && dataSaverService.isCellular {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "antenna.radiowaves.left.and.right", tint: .green)
                    Text(L("datasaver.active_now"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // Build 61 (B9, Q10): dead-channel marking — channels
            // that fail to play repeatedly can be hidden from the
            // channel lists; markings are cleared here.
            Toggle(isOn: $hideDeadChannels) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "tv.slash", tint: .red)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("deadchannels.hide.title"))
                        Text(L("deadchannels.hide.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if channelHealth.deadCount() > 0 {
                Button(role: .destructive) {
                    channelHealth.clearAll()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "arrow.counterclockwise", tint: .red)
                        Text(L("deadchannels.clear.title", channelHealth.deadCount()))
                    }
                }
            }
        }
        .settingsCardRows()
    }

    // MARK: - Subtitles & Audio

    /// The one Subtitles & Audio card: with the hub's separate
    /// "Subtitles & Audio" door removed, this titled card is
    /// where every subtitle and audio control is found — the
    /// subtitle appearance entry, the audio delay, night /
    /// dialogue mode, loudness normalization and the audio-only
    /// default, each exactly once.
    private var subtitlesAudioCard: some View {
        Section(header: ScopedSectionHeader(title: L("settings.hub.subtitles_audio"), thisPlaylist: false)) {
            // Subtitle appearance — the shared row presents the
            // same SubtitleAppearanceSheet the player's glass
            // panel edits, over the same
            // `playback.subtitleAppearance.v2` store.
            SubtitleAppearanceSettingsRow()

            // Audio delay — the shared row uses the same
            // AudioDelayPersistence store
            // (`playback.audioDelaySeconds`) as the player's
            // track sheet.
            AudioDelaySettingsRow()

            // Build 95: night / dialogue mode (dynamic-range
            // compression, applied by KSPlayerEngine as an
            // FFmpeg audio filter on the next load). Previously
            // reachable ONLY from the player's track sheet; this
            // toggle writes NightAudioMode's own key, the one
            // store both surfaces share. The description is the
            // player sheet's footer copy — it states the honest
            // limits (next stream, FFmpeg path).
            Toggle(isOn: $nightAudioEnabled) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "moon.stars.fill", tint: .indigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("nightmode.title"))
                        Text(L("nightmode.footer"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Build 61 (B9, Q1): loudness normalization — applied
            // by KSPlayerEngine as an FFmpeg audio filter on the
            // next load. A DIFFERENT filter from night mode
            // (dynaudnorm vs acompressor); the two compose in
            // the one audioFilters chain and stay separate
            // controls with separate keys, as before.
            Toggle(isOn: $loudnessNormalization) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "waveform.badge.magnifyingglass", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("loudness.title"))
                        Text(L("loudness.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Build 61 (FA, H1): audio-only default for live
            // channels — video decoding is suspended while the
            // channel plays (audio continues); per-channel menu
            // choices override this default.
            Toggle(isOn: $audioOnlyDefault) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "speaker.wave.2", tint: .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("audioonly.default.title"))
                        Text(L("audioonly.default.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // Build 96 (Settings #6): the player's remembered
            // track choices, viewable and clearable at last.
            // The player LEARNS a preferred audio/subtitle
            // language from the user's track picks
            // (`PlaybackTrackPreferences`) and per-title choices
            // and applies them to
            // later videos — until now no settings surface showed
            // or could clear either store. The summary below is
            // read from the stores themselves (language names
            // resolved through the app locale); Clear removes
            // both stores' records. The rows render only while
            // something is actually remembered.
            if hasTrackPrefs {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "captions.bubble", tint: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.playback.track_prefs.title"))
                        if !trackPrefsSummary.isEmpty {
                            Text(trackPrefsSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if hasPerContentTrackPrefs {
                            Text(L("settings.playback.track_prefs.per_content"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button(role: .destructive) {
                    clearTrackPrefs()
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "trash", tint: .red)
                        Text(L("settings.playback.track_prefs.clear"))
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .settingsCardRows()
    }

    // MARK: - Build 96 (Settings #6): remembered track choices

    private var hasTrackPrefs: Bool {
        trackPrefs.audioLang != nil || trackPrefs.audioTitleFallback != nil
            || trackPrefs.subtitleLang != nil || trackPrefs.subtitleTitleFallback != nil
            || trackPrefs.videoLang != nil || trackPrefs.videoTitleFallback != nil
            || hasPerContentTrackPrefs
    }

    /// "Audio: English · Subtitles: Arabic" — only the parts the
    /// store actually holds. A stored subtitle language that
    /// doesn't resolve to a language name is the store's
    /// subtitles-off choice, shown as Off.
    private var trackPrefsSummary: String {
        var parts: [String] = []
        if let code = trackPrefs.audioLang,
           let name = AppTheme.appLocale.localizedString(forLanguageCode: code) {
            parts.append(L("settings.playback.track_prefs.audio_format", name))
        }
        if let code = trackPrefs.subtitleLang {
            if let name = AppTheme.appLocale.localizedString(forLanguageCode: code) {
                parts.append(L("settings.playback.track_prefs.subtitle_format", name))
            } else {
                parts.append(L("settings.playback.track_prefs.subtitle_off"))
            }
        }
        return parts.joined(separator: " · ")
    }

    private func refreshTrackPrefs() {
        trackPrefs = PlaybackTrackPreferences.load()
        hasPerContentTrackPrefs = UserDefaults.standard.data(
            forKey: "playback.perContentTrackPreferences.v1") != nil
    }

    private func clearTrackPrefs() {
        UserDefaults.standard.removeObject(forKey: "playback.trackPreferences.v1")
        UserDefaults.standard.removeObject(forKey: "playback.perContentTrackPreferences.v1")
        refreshTrackPrefs()
    }
}
