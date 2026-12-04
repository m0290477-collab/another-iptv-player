import SwiftUI
import UIKit
import Nuke
import GRDB
import GRDBQuery
import UniformTypeIdentifiers
import UserNotifications

/// Small rounded icon tile at the leading edge of a settings row — the
/// iOS-settings / elite treatment: a tinted rounded square with a white
/// glyph. Shared by both playlist settings screens (round 6) so their
/// rows read as one designed system instead of plain text rows.
struct SettingsIconTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 28
    /// Build 76: the glyph color — white on the colored tints every
    /// existing call site passes (the default, unchanged). A caller
    /// passing a scheme-paired NEUTRAL tint (the Settings hub rows)
    /// passes `.primary` so the glyph pairs with the tint in both
    /// schemes instead of white-on-white in light mode.
    var glyphColor: Color = .white
    /// Build 88: an optional soft halo under the tile — the hub's
    /// glowing accent squares from the approved mockup. Nil (every
    /// pre-88 call site) renders exactly as before.
    var glowColor: Color? = nil

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundColor(glyphColor)
            .frame(width: size, height: size)
            .background(tint, in: RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous))
            .shadow(color: glowColor ?? .clear, radius: glowColor == nil ? 0 : 7)
    }
}

/// Build 88: press feedback for the Settings hub rows — instead of
/// the plain dim, a soft accent sheen sweeps in behind the row
/// content while pressed (the section card's clip bounds it).
/// Routed through `Motion.animate`, so Reduce Motion and the
/// motion-intensity setting still it like every other effect.
struct SettingsSweepPressStyle: ButtonStyle {
    // Fix round 1 (build 88): the configuration type is spelled
    // out — this file imports GRDB, whose own top-level
    // `Configuration` type shadows the style's in the bare name,
    // which broke the conformance (and made `configuration.label`
    // resolve to GRDB's String label).
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .background {
                LinearGradient(
                    colors: [
                        AppTheme.accent.opacity(0),
                        AppTheme.accent.opacity(0.13),
                        AppTheme.accent.opacity(0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .opacity(configuration.isPressed ? 1 : 0)
            }
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.animate(Motion.pressSpring), value: configuration.isPressed)
    }
}

/// Build 88: the Settings switch — a plump capsule in the user's
/// accent with a soft glow while on, a neutral track while off,
/// replacing the stock iOS switch on every toggle the hub reaches.
/// Applied ONCE at the hub root (`.toggleStyle` on the hub's
/// ScrollView); the environment carries it into every pushed
/// destination, so each real toggle renders this way exactly once
/// and no call site changes. The whole row is the tap target, like
/// the native switch row; the flip routes through `Motion.animate`
/// (Reduce Motion / intensity still it). Labels are untouched —
/// every settings toggle's label is a passive icon + text stack.
struct GlowingToggleStyle: ToggleStyle {
    // Fix round 1 (build 88): qualified configuration type — see
    // SettingsSweepPressStyle above (GRDB.Configuration shadowing).
    func makeBody(configuration: ToggleStyle.Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
            Capsule()
                .fill(configuration.isOn ? AppTheme.accent : AppTheme.overlayFill(0.16))
                .frame(width: 50, height: 30)
                .overlay {
                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .padding(3)
                        .frame(maxWidth: .infinity, alignment: configuration.isOn ? .trailing : .leading)
                }
                .shadow(
                    color: configuration.isOn ? AppTheme.accent.opacity(0.45) : .clear,
                    radius: configuration.isOn ? 8 : 0
                )
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.selection()
            withAnimation(Motion.animate(Motion.chipSwap)) {
                configuration.isOn.toggle()
            }
        }
    }
}

/// Build 88: the Settings glass card — the card-gradient fill, the
/// warm brand glow low in the card, a faint top sheen (the glass
/// edge of the approved mockup), and the hairline border. Shared
/// by the hub's header and playlist cards so they read as one
/// glass system.
struct SettingsGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = AppTheme.heroCornerRadius

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(AppTheme.cardGradient)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.clear, AppTheme.accent.opacity(0.16)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [AppTheme.overlayFill(0.10), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(AppTheme.cardBorderColor, lineWidth: 1)
            }
    }
}

/// Round 11: a settings row with a trailing menu picker — STRONG's
/// value rows ("Skip-intro length  85 s", "Default sleep timer
/// 30 min"). The label carries the
/// shared icon tile + title; the menu shows the current value at the
/// trailing edge. Used by both playlist settings screens for the
/// round-11 Player/App value settings.
struct SettingsPickerRow<Value: Hashable, Options: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    @Binding var selection: Value
    @ViewBuilder let options: () -> Options

    var body: some View {
        Picker(selection: $selection) {
            options()
        } label: {
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: systemImage, tint: tint)
                Text(title)
            }
        }
        .pickerStyle(.menu)
        .onChange(of: selection) { _, _ in Haptics.selection() }
    }
}

/// Round 14 (B4): Default video fit — bound to the SAME AppStorage
/// key the player reads (`player.videoAspectMode`, values are the
/// `VideoAspectMode` raw values), so the Settings choice and the
/// in-player cycle can never disagree. Fit / Fill are the two
/// user-facing presentations (the enum's third case, Center/1:1,
/// stays reachable from the player's own cycle).
struct VideoFitSettingsRow: View {
    @AppStorage("player.videoAspectMode") private var videoAspectModeRaw = VideoAspectMode.fit.rawValue

    var body: some View {
        SettingsPickerRow(
            systemImage: "rectangle.arrowtriangle.2.inward",
            tint: .gray,
            title: L("settings.player.video_fit.title"),
            selection: $videoAspectModeRaw
        ) {
            Text(L("player.aspect_fit")).tag(VideoAspectMode.fit.rawValue)
            Text(L("player.aspect_fill")).tag(VideoAspectMode.fill.rawValue)
        }
    }
}

/// Round 14 (B4): Subtitle Appearance row — presents the EXISTING
/// `SubtitleAppearanceSheet` (previously orphaned: presented from no
/// screen). Presented with no live player, so the sheet persists via
/// `SubtitleAppearancePersistence` and the next playback picks the
/// appearance up.
struct SubtitleAppearanceSettingsRow: View {
    @State private var showSheet = false

    var body: some View {
        Button {
            showSheet = true
        } label: {
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "captions.bubble.fill", tint: .gray)
                Text(L("settings.player.subtitle_appearance"))
                    .foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
        }
        .buttonStyle(PressOpacityButtonStyle())
        .sheet(isPresented: $showSheet) {
            SubtitleAppearanceSheet(player: nil)
                .presentationDragIndicator(.visible)
        }
    }
}

/// Round 14 (B4): Audio Delay row — the SAME storage the tracks
/// panel uses (`AudioDelayPersistence`: load on appear, save on
/// change, same range/step and the same millisecond display the
/// PlaybackTrackSettingsSheet shows).
struct AudioDelaySettingsRow: View {
    @State private var audioDelaySeconds = AudioDelayPersistence.load()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "waveform.path.ecg", tint: .gray)
                Text(L("player.audio_delay.label"))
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
            .padding(.leading, 40)
        }
        .padding(.vertical, 2)
        .onChange(of: audioDelaySeconds) { _, new in
            AudioDelayPersistence.save(new)
        }
    }

    private var audioDelayDisplay: String {
        let ms = Int((audioDelaySeconds * 1000).rounded())
        if ms == 0 { return L("subtitle.no_delay") }
        return ms > 0 ? "+\(ms) ms" : "\(ms) ms"
    }
}

/// Round 14 (B11): ELITE form building blocks for the Add Playlist
/// screens — a cinematic surface card, a group header and the
/// field label / field chrome the playlist gate uses, so the Add /
/// Edit screens share the gate's designed look instead of the
/// classic Form rows.
struct SettingsFormCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
        )
    }
}

/// Round 14 (B11): group header for the ELITE Add/Edit forms.
struct SettingsGroupHeader: View {
    let title: String

    var body: some View {
        Text(title)
            // ST5 (fixer): chrome font via AppFont — IBM Plex Sans
            // Arabic (SemiBold) when Arabic, identical system
            // headline otherwise.
            .font(AppFont.font(.headline, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Round 14 (B11): small label above a form field.
struct SettingsFieldLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Round 14 (B11): the gate's field chrome — padded, elevated
/// surface, design corner radius.
struct SettingsFieldChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(12)
            .background(AppTheme.elevated)
            .cornerRadius(AppTheme.cornerRadius)
    }
}

extension View {
    func settingsFieldChrome() -> some View {
        modifier(SettingsFieldChrome())
    }
}

/// Build 66 (W1): the round-7 accent picker row is DELETED —
/// DisplaySettingsView's accent swatches are now the ONLY accent
/// UI in Settings (one appearance writer, one accent writer).

// MARK: - Round 15 (Part C) shared settings infrastructure

/// C5: a section header carrying the explicit scope division —
/// the group title plus a small "This playlist" / "Whole app"
/// caption, so every group on both settings dashboards states
/// which scope its rows belong to.
struct ScopedSectionHeader: View {
    let title: String
    /// True → "This playlist"; false → "Whole app".
    let thisPlaylist: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Build 66 (W10, modern-look pass): the title carries
            // the shared group-header treatment (small-caps, bold,
            // secondary) instead of the stock List header rendering.
            // Build 76: `.secondary` replaces the fixed white-70 so
            // the header pairs with the page background in both
            // schemes (white-60 in dark, mid-gray in light).
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(L(thisPlaylist ? "settings.scope.this_playlist" : "settings.scope.whole_app"))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }
}

/// Build 95 (TYPO): THE Settings type system — this file is
/// the source of truth; every Settings surface (hub, hub
/// destinations, Add/Edit forms, gate) conforms to it:
/// - Section header (List pages): `SettingsSectionHeader` /
///   `ScopedSectionHeader` title — caption, bold, secondary,
///   UPPERCASE (`.textCase(.uppercase)`); the scope caption
///   under it is caption2 medium, sentence case.
/// - Group header (Add/Edit forms + gate-style cards):
///   `SettingsGroupHeader` — headline semibold via AppFont.
/// - Field label (forms): `SettingsFieldLabel` — caption
///   semibold secondary; form notes under fields are caption
///   secondary.
/// - Row title: NO explicit font (the List body default —
///   an explicit `.font(.body)` would also opt the row out
///   of the Arabic environment font, see AppFont); row
///   subtitle/detail under it: caption secondary. Trailing
///   row values: no explicit font, secondary.
/// - Hub navigation rows: subheadline semibold (the hub's
///   own row style, SettingsHubView.hubRow).
/// - Stat cells (counts): value + caption2 label; counts
///   ALWAYS locale-grouped in full (`Int.formatted()` /
///   `CatalogCountFormatter`) and scale-to-fit
///   (lineLimit(1) + minimumScaleFactor) — never truncated.
/// - Account info rows: label caption secondary in the fixed
///   108-wide leading column; value subheadline primary,
///   lineLimit(1) + minimumScaleFactor — never
///   middle-truncated (a date must not render "Nov 22…026").
/// - Primary action buttons: ONE style per surface family —
///   gate pill: headline bold on accent; card capsule actions
///   (Edit / Sign Out): subheadline semibold; toolbar
///   Cancel/Save: system default. Button labels scale-to-fit
///   before they may ellipsis.
/// - Brand lockup (splash / gate / onboarding): flame +
///   "Super X Pro Max", weight .black, tracking -0.5; size
///   steps by context (34 hero, 21/20 gate-compact).
///
/// Build 66 (W10, modern-look pass): the ONE shared header for
/// settings sections that have no scope caption — the plain
/// `Text(...)` section headers rendered as stock gray caps.
/// Small-caps bold secondary, matching `ScopedSectionHeader`'s
/// title treatment so every group on the hub pages reads as one
/// designed system. (The pre-existing `SettingsGroupHeader`
/// above belongs to the Add/Edit playlist forms and keeps its
/// own headline treatment.)
struct SettingsSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

extension View {
    /// Build 66 (W10, modern-look pass): the ONE row treatment
    /// for every section on the Settings hub pages — rows sit on
    /// the Design-4 card surface (`AppTheme.elevated`, #1A1A21)
    /// with no stock separators, so an `.insetGrouped` list reads
    /// as designed card groups. Applied to each `Section` value
    /// at its construction site (inside the section structs and
    /// at the hub's inline sections): applying it to a section
    /// STRUCT instance from outside would rely on the modifier
    /// propagating through an opaque custom view, which SwiftUI
    /// does not guarantee; on the `Section` itself it applies to
    /// every row in that section.
    func settingsCardRows() -> some View {
        listRowBackground(AppTheme.elevated)
            .listRowSeparator(.hidden)
    }

    /// Build 88: the glass-card treatment (see
    /// `SettingsGlassCardModifier`).
    func settingsGlassCard(cornerRadius: CGFloat = AppTheme.heroCornerRadius) -> some View {
        modifier(SettingsGlassCardModifier(cornerRadius: cornerRadius))
    }
}

/// C5: settings search matching — a section stays visible while
/// searching when the (already lowercased) query appears in its
/// keyword string (localized titles + feature names). An empty
/// query shows everything.
func settingsSearchMatches(_ query: String, _ keywords: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return true }
    return keywords.lowercased().contains(q)
}

/// C13: the last known reachability of a playlist, persisted per
/// playlist from REAL verify/sync outcomes only (Settings account
/// fetch, Test Connection, My Playlists refresh, gate verify).
/// `unknown` = never checked — shown honestly as "Not checked yet".
enum PlaylistHealth: String {
    case responds, refused, expired, unknown
}

enum PlaylistHealthStore {
    private static let key = "playlist.health.v1"
    /// Build 92 (B4): when each verdict was recorded — the "last
    /// refreshed" line on the My Playlists cards reads it. Kept
    /// in lockstep with the verdicts (same record/remove/clear
    /// points); dates exist only from build 92 onward, since no
    /// historical timestamps were ever kept.
    private static let timestampKey = "playlist.healthAt.v1"

    static func health(for playlistId: UUID) -> PlaylistHealth {
        let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        return PlaylistHealth(rawValue: dict[playlistId.uuidString] ?? "") ?? .unknown
    }

    static func lastRecordedDate(for playlistId: UUID) -> Date? {
        let dict = UserDefaults.standard.dictionary(forKey: timestampKey) as? [String: Double] ?? [:]
        guard let interval = dict[playlistId.uuidString] else { return nil }
        return Date(timeIntervalSince1970: interval)
    }

    static func record(_ health: PlaylistHealth, for playlistId: UUID) {
        var dict = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        dict[playlistId.uuidString] = health.rawValue
        UserDefaults.standard.set(dict, forKey: key)
        var stamps = UserDefaults.standard.dictionary(forKey: timestampKey) as? [String: Double] ?? [:]
        stamps[playlistId.uuidString] = Date().timeIntervalSince1970
        UserDefaults.standard.set(stamps, forKey: timestampKey)
    }

    /// Round 17 (R17-2/R17-5): removal for the shared account-data
    /// deletion path — one playlist's verdict, or every verdict.
    static func remove(for playlistId: UUID) {
        var dict = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        if dict.removeValue(forKey: playlistId.uuidString) != nil {
            UserDefaults.standard.set(dict, forKey: key)
        }
        var stamps = UserDefaults.standard.dictionary(forKey: timestampKey) as? [String: Double] ?? [:]
        if stamps.removeValue(forKey: playlistId.uuidString) != nil {
            UserDefaults.standard.set(stamps, forKey: timestampKey)
        }
    }

    static func clearAll() {
        UserDefaults.standard.removeObject(forKey: key)
        UserDefaults.standard.removeObject(forKey: timestampKey)
    }

    /// The health verdict after a successful verify: expired when
    /// the shared expiry store says so, otherwise responding.
    static func recordVerified(playlistId: UUID, expDate: String?) {
        ProviderExpiryStore.record(playlistId: playlistId, expDate: expDate)
        record(ProviderExpiryStore.isExpired(expDateString: expDate) ? .expired : .responds,
               for: playlistId)
    }
}

/// C13: the user's playlist library arrangement — the marked
/// default and the drag-reorder order — persisted in UserDefaults
/// (names/ids only; no credentials, so both backup flows may carry
/// the default's id harmlessly, though neither does today).
enum PlaylistLibraryStore {
    private static let defaultKey = "playlist.defaultId"
    private static let orderKey = "playlist.order"

    static var defaultId: UUID? {
        get { UserDefaults.standard.string(forKey: defaultKey).flatMap(UUID.init(uuidString:)) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.uuidString, forKey: defaultKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultKey)
            }
        }
    }

    static var order: [UUID] {
        (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).compactMap(UUID.init(uuidString:))
    }

    static func saveOrder(_ playlists: [Playlist]) {
        UserDefaults.standard.set(playlists.map { $0.id.uuidString }, forKey: orderKey)
    }

    /// Round 17 (R17-2/R17-5): drop one playlist from the default /
    /// order records (shared account-data deletion path).
    static func remove(playlistId: UUID) {
        if defaultId == playlistId { defaultId = nil }
        let current = order
        let filtered = current.filter { $0 != playlistId }
        if filtered != current {
            UserDefaults.standard.set(filtered.map(\.uuidString), forKey: orderKey)
        }
    }

    /// Playlists in the user's saved order; ones missing from the
    /// saved order (newly added) follow in creation order.
    static func sorted(_ playlists: [Playlist]) -> [Playlist] {
        let order = Self.order
        return playlists.sorted { a, b in
            let ia = order.firstIndex(of: a.id) ?? Int.max
            let ib = order.firstIndex(of: b.id) ?? Int.max
            if ia != ib { return ia < ib }
            return a.createdAt < b.createdAt
        }
    }
}

// MARK: - Preference keys, Reset, Backup (C5 + C3)

/// The app's REAL preference keys, enumerated from the tree's
/// @AppStorage / UserDefaults usage. Reset to Defaults and the
/// settings export/import operate on exactly this list — playlists,
/// history, progress, downloads, the expiry records, the PIN and
/// the gate's last-playlist name are NEVER in it.
enum AppPreferenceKeys {
    static let all: [String] = [
        // Player
        "player.pipEnabled", "player.continuePlayingInBackground",
        "player.speedUpOnLongPress", "player.autoPlayNextEpisode",
        "player.defaultSleepTimerMinutes",
        // Build 105: "player.skipIntroLengthSeconds" is BACK in
        // the list — build 66 removed the name as a fossil (its
        // control had no reader); build 105's Skip Intro button
        // in PlayerView is a real reader, so reset/export carry
        // the key again.
        "player.skipIntroLengthSeconds",
        // Build 61 (FA, H1): audio-only default (a live preference
        // with a real reader — AudioOnlyStore — not a fossil key).
        "player.audioOnlyDefault",
        "player.videoAspectMode",
        // Build 66 (W1): "player.showSkipIntro",
        // "player.skipIntroLengthSeconds", "player.zappingEnabled",
        // "player.zappingDirection" and "player.nextEpisodeCardMode"
        // leave the list by the same rule — their Settings controls
        // are deleted and nothing in the player ever read them.
        // Round 16 (R6): "player.nextEpisodeTimerSeconds" leaves
        // the list — its feature is deleted (the post-end timer
        // in round 14), so reset/export no longer carries its
        // fossil key.
        // Build 96 (X-2): "player.debugOverlayEnabled" is BACK
        // in the list. The R6 note above previously claimed the
        // debug overlay was deleted — it was not: PlayerView
        // still declares @AppStorage("player.debugOverlayEnabled")
        // (default false) and renders the overlay when it is
        // true; only its toggle UI was removed (build 95, from
        // the player tracks panel). Without the key here, Reset
        // to Defaults never cleared it and backup export/import
        // never carried it, so the overlay could persist
        // invisibly with no way to turn it off.
        "player.debugOverlayEnabled",
        // Round 20 (R20-2 cleanup): "player.enginePreference"
        // leaves the list by the same rule — its picker is deleted
        // and the R20-4 playback restoration removed its only
        // reader, so reset/export no longer carries the fossil
        // key. A stale value already stored on a device is inert
        // (nothing reads it) and is simply never carried again.
        // Downloads
        "download.wifi_only", "downloads.autoDownloadNextEpisode",
        // Notifications & reminders
        // Build 96 (Settings #1): "reminders.enabled" and
        // "reminders.leadTimeMinutes" leave the list by the
        // fossil rule used above — a whole-tree grep finds no
        // view that writes them and no code that reads them
        // (the programme-reminder feature they gated was
        // removed with the TV Guide in build 80). A stale value
        // already stored on a device is inert and is simply
        // never carried again.
        // Build 96 (Settings #4): the user-chosen expiry
        // warning window, read by NotificationScheduler and
        // the in-app Notifications page alike.
        "notifications.expiryAlertsEnabled",
        "notifications.expiryWarningDays",
        // Appearance / motion / sound
        "app.accent_preset", "app.selected_language",
        "motion.intensity", "settings.uiSounds",
        "dashboard_selected_tab",
        // Build 61 (B3): appearance choice, buffer size and the
        // play-last-channel-on-launch toggle.
        "app.appearance", "player.bufferSize",
        "app.playLastChannelOnLaunch",
        // Build 61 (B9): loudness toggle, data-saver toggle,
        // hide-dead toggle + channel-health records, per-content
        // track/delay memory, TTFF samples.
        "player.loudnessNormalization", "perf.datasaver_on_cellular",
        "deadchannels.hide_dead", "deadchannels.health.v1",
        "playback.perContentTrackPreferences.v1", "perf.ttff.samples.v1",
        // Playback detail stores (audio delay, subtitle look,
        // per-kind track choices — all plain preferences)
        "playback.audioDelaySeconds", "playback.subtitleAppearance.v2",
        "playback.trackPreferences.v1",
        // PIN behaviour (the PIN itself lives in the Keychain and
        // is never reset from here)
        "pin.lockSettings",
        // Gate form drafts (non-sensitive fields only)
        "gate.draft.xtream.name", "gate.draft.xtream.url", "gate.draft.xtream.username",
        // Build 95 (security): "gate.draft.m3u.url" is deliberately
        // NOT in this list. No current code writes it (the M3U URL
        // draft is @State-only since build 66), but installs upgraded
        // from older builds can still hold a value — and an M3U URL
        // commonly embeds credentials, so it must never ride the
        // "no passwords" settings export. AccountDataDeletion still
        // removes the key itself on a full erase.
        "gate.draft.m3u.name",
        // Build 66 (W1): live keys previously omitted — Reset and
        // backup export/import silently stranded them (team review
        // Settings-S3). Display poster/density (DisplayPreferences),
        // appearance extras, the downloads storage cap
        // (DownloadsView), the
        // app-open lock (AppLockService) and every concrete
        // section-visibility key (SectionVisibilityStore).
        "display.posterSize", "display.homeDensity",
        "appearance.reduceEffects", "appearance.showEmptyCategories",
        // Build 96 (Settings #2): "epg.timeOffsetHours" leaves
        // the list by the same fossil rule — no code reads it
        // since the Guide page was removed; the playlist
        // record's EPG URL fields stay as record plumbing (the
        // M3U EPG URL resolution reads them), they are not a
        // settings surface and no UI promises them.
        // Build 96: the downloads sort choice (#8), the
        // auto-delete-watched window (#10), the last-backup
        // stamp (#16) and the app-lock relock delay (#17).
        "download.storage_cap_gb",
        "downloads.sortOption", "downloads.autoDeleteWatchedDays",
        "backup.lastExportAt",
        "applock.enabled", "applock.relockDelaySeconds",
        // Build 95 (errors team): the Storage page's image-cache
        // limit (ImageCacheLimit, build 93) was missing from this
        // list, so Reset to Defaults left a picked 75/150 MB cap
        // in place while claiming defaults, and backup export /
        // import silently stranded it — the exact Settings-S3
        // omission class build 66 fixed for the keys above.
        "storage.imageCacheLimitMB",
        "sections.hidden.movies", "sections.hidden.series",
        "sections.hidden.matches", "sections.hidden.library"
    ]

    /// C5 Reset to Defaults: removes every preference above. The
    /// accent store is also pushed back to its factory default
    /// (build 92, B4: `.flame`, the Design-4 default the store
    /// itself falls back to — previously this wrongly restored
    /// `.blue`) so the UI repaints immediately instead of at
    /// next launch.
    static func resetToDefaults() {
        for key in all { UserDefaults.standard.removeObject(forKey: key) }
        AccentThemeStore.shared.preset = .flame
        // Build 95 (errors team): the in-memory mirrors of the
        // removed keys must follow the defaults down — the same
        // repaint rule the accent line above (and the erase-all
        // path) already honour. Before this, Reset left the app
        // running in the pre-reset language (LocalizationManager
        // only re-reads defaults at init), kept the pre-reset
        // hidden sections hidden in the tab bar / Home
        // (SectionVisibilityStore's published set), and kept the
        // pre-reset image-cache cap bound on the live pipeline,
        // all until the next relaunch.
        LocalizationManager.shared.selectedLanguage = "system"
        SectionVisibilityStore.shared.reloadFromDefaults()
        ImageCacheLimit.applyPersisted()
    }
}

/// A JSON-friendly UserDefaults value for the backup file.
enum BackupValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        self = .string(try container.decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        }
    }

    static func read(_ key: String) -> BackupValue? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.object(forKey: key) else { return nil }
        switch raw {
        case let v as Bool: return .bool(v)
        case let v as Int: return .int(v)
        case let v as Double: return .double(v)
        case let v as String: return .string(v)
        default: return nil
        }
    }

    func write(to key: String) {
        switch self {
        case .bool(let v): UserDefaults.standard.set(v, forKey: key)
        case .int(let v): UserDefaults.standard.set(v, forKey: key)
        case .double(let v): UserDefaults.standard.set(v, forKey: key)
        case .string(let v): UserDefaults.standard.set(v, forKey: key)
        }
    }
}

/// One playlist inside a backup file. `password` is present ONLY in
/// the C3 full backup (includesCredentials == true); the C5
/// settings export always writes nil and import re-prompts.
struct BackupPlaylistDTO: Codable, Equatable {
    /// Build 61 (B3, S5): the source playlist's id — never a
    /// credential; it exists so the backup's library entries
    /// (favorites / watch-later, keyed by playlist id) can be
    /// mapped onto the target playlist on import. Optional so
    /// backup files written before build 61 still decode.
    var id: String?
    var name: String
    var serverURL: String
    var username: String
    var password: String?
    var kind: String
    var filterAdultContent: Bool
    var m3uEpgURL: String?
    var epgURLOverride: String?
    var epgEnabled: Bool

    init(playlist: Playlist, includePassword: Bool) {
        id = playlist.id.uuidString
        name = playlist.name
        serverURL = playlist.serverURL
        username = playlist.username
        // Build 66 (W2, item 6): a credential-bearing export reads
        // the working password from the Keychain resolver, never
        // the legacy (blank) database column.
        password = includePassword ? CredentialStore.password(for: playlist) : nil
        kind = playlist.type
        filterAdultContent = playlist.filterAdultContent
        m3uEpgURL = playlist.m3uEpgURL
        epgURLOverride = playlist.epgURLOverride
        epgEnabled = playlist.epgEnabled
    }

    func makePlaylist(password: String) -> Playlist {
        Playlist(
            name: name, serverURL: serverURL, username: username,
            password: password,
            filterAdultContent: filterAdultContent,
            type: PlaylistKind(rawValue: kind) ?? .xtream,
            m3uEpgURL: m3uEpgURL, epgURLOverride: epgURLOverride,
            epgEnabled: epgEnabled
        )
    }
}

/// The ONE backup file format behind both flows (C5 + C3): the C5
/// settings JSON (includesCredentials == false, passwords absent,
/// re-entered on import) and the C3 full backup (== true, warned in
/// plain text in the export UI). Import accepts either.
struct SuperXBackupFile: Codable {
    var format = "superx-backup"
    var version = 1
    var includesCredentials: Bool
    var settings: [String: BackupValue]
    var playlists: [BackupPlaylistDTO]
    /// Build 61 (B3, S5): favorites + watch-later library
    /// (`BackupService`). Optional: files written before build 61
    /// have no library and import exactly as before.
    var library: BackupService.LibraryDTO?
    /// Build 92 (X3 F1): per-playlist customization (hidden /
    /// order / pins / locks / marks / audio-only defaults values)
    /// + followed teams (`BackupService`). Optional: files
    /// written before build 92 have none and import exactly as
    /// before.
    var customization: BackupService.CustomizationDTO?

    static func make(playlists: [Playlist], includeCredentials: Bool) -> SuperXBackupFile {
        var settings: [String: BackupValue] = [:]
        for key in AppPreferenceKeys.all {
            if let value = BackupValue.read(key) { settings[key] = value }
        }
        return SuperXBackupFile(
            includesCredentials: includeCredentials,
            settings: settings,
            playlists: playlists.map { BackupPlaylistDTO(playlist: $0, includePassword: includeCredentials) }
        )
    }

    func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Applies the file's preference values (whitelisted keys only —
    /// a file can never write an arbitrary UserDefaults key).
    func applySettings() {
        for (key, value) in settings where AppPreferenceKeys.all.contains(key) {
            value.write(to: key)
        }
        if let raw = settings["app.accent_preset"], case .string(let name) = raw,
           let preset = AccentPreset(rawValue: name) {
            AccentThemeStore.shared.preset = preset
        }
        // Build 95 (errors team): the accent sync above is not
        // the only in-memory mirror a defaults-only write leaves
        // stale. An imported language never reached the UI until
        // relaunch (LocalizationManager caches the choice in its
        // @Published property, which only its own didSet writes),
        // imported section visibility never reached the tab bar
        // / Home (SectionVisibilityStore's published set), and an
        // imported image-cache cap never re-bound the live
        // pipeline. Sync all three, validating the language
        // against the supported list the picker itself offers.
        if let raw = settings["app.selected_language"], case .string(let code) = raw,
           LocalizationManager.supportedLanguages.contains(where: { $0.code == code }) {
            LocalizationManager.shared.selectedLanguage = code
        }
        SectionVisibilityStore.shared.reloadFromDefaults()
        if settings["storage.imageCacheLimitMB"] != nil {
            ImageCacheLimit.applyPersisted()
        }
    }
}

// MARK: - Parental PIN UI (C3 + C5 guards)

/// PIN entry form: a numeric secure field + submit. Used inline by
/// the settings lock screen and inside `PINEntrySheet` for the
/// one-off guards (adult filter OFF, Delete Account).
struct PINEntryForm: View {
    var message: String?
    let onSuccess: () -> Void

    @State private var code = ""
    @State private var showError = false
    /// Build 92 (X3 F6): the forgotten-PIN recovery's in-flight
    /// flag (the device-owner prompt is async).
    @State private var isRecovering = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 30))
                .foregroundColor(AppTheme.accent)
            Text(L("pin.enter"))
                .font(.headline)
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            SecureField(L("pin.enter"), text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .multilineTextAlignment(.center)
                .font(.title3.monospacedDigit())
                .padding(12)
                .background(AppTheme.elevated)
                .cornerRadius(AppTheme.cornerRadius)
                .frame(maxWidth: 220)
            if showError {
                Text(L("pin.wrong"))
                    .font(.caption)
                    .foregroundColor(AppTheme.statusError)
            }
            Button {
                if PINStore.verify(code) {
                    Haptics.success()
                    onSuccess()
                } else {
                    Haptics.error()
                    showError = true
                    code = ""
                }
            } label: {
                Text(L("pin.unlock_settings"))
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(maxWidth: 220)
                    .padding(.vertical, 12)
                    .background(AppTheme.accent)
                    .cornerRadius(AppTheme.cornerRadius)
            }
            .buttonStyle(PressOpacityButtonStyle())
            .disabled(code.count < 4)
            .opacity(code.count < 4 ? 0.45 : 1)
            // Build 92 (X3 F6): forgotten-PIN recovery. Before
            // build 92 a forgotten PIN permanently locked every
            // guarded path (filter off, Delete Account, locked
            // Settings) short of erasing the app. The recovery
            // proves the DEVICE OWNER instead — the exact
            // `.deviceOwnerAuthentication` pattern AppLockService
            // ships for the app lock (Face ID / Touch ID with the
            // device passcode always reachable) — and on success
            // CLEARS the PIN: the guarded action proceeds (the
            // owner is proven, which is all the PIN ever proved)
            // and a new PIN can be set from Settings ▸ Parental
            // PIN. The PIN itself is never revealed, displayed or
            // exported — it is deleted from the Keychain, nothing
            // more.
            if PINStore.hasPIN {
                Button {
                    guard !isRecovering else { return }
                    isRecovering = true
                    Task {
                        let verified = await AppLockService.shared
                            .authenticateWithDeviceOwner(reason: L("pin.forgot.auth_reason"))
                        isRecovering = false
                        if verified {
                            PINStore.clearPIN()
                            onSuccess()
                        }
                    }
                } label: {
                    Text(L("pin.forgot"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.accent)
                }
                .buttonStyle(PressOpacityButtonStyle())
                .disabled(isRecovering)
            }
        }
        .padding(24)
    }
}

/// Sheet wrapper for the one-off PIN guards.
struct PINEntrySheet: View {
    var message: String?
    let onSuccess: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            HStack {
                Button(L("common.cancel")) { dismiss() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            PINEntryForm(message: message) {
                dismiss()
                onSuccess()
            }
            Spacer()
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background.ignoresSafeArea())
        .presentationDragIndicator(.visible)
    }
}

/// The full-screen lock shown instead of a Settings form when
/// "Lock settings with PIN" is on and a PIN exists (C3). No cancel:
/// opening Settings requires the PIN, exactly as ordered.
struct PINLockScreen: View {
    let onUnlock: () -> Void

    var body: some View {
        PINEntryForm(message: L("pin.lock_settings.desc"), onSuccess: onUnlock)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background.ignoresSafeArea())
    }
}

/// Set / change PIN sheet: current PIN first (when one exists),
/// then the new PIN twice. PINs are 4–6 digits.
struct PINSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onDone: () -> Void

    @State private var current = ""
    @State private var newPIN = ""
    @State private var confirmPIN = ""
    @State private var errorText: String?

    private var hasExistingPIN: Bool { PINStore.hasPIN }

    var body: some View {
        NavigationStack {
            // Build 66 (W10): List, not Form — same sections,
            // bindings and save path, on the hub pages' card
            // treatment (insetGrouped + card rows).
            List {
                if hasExistingPIN {
                    Section {
                        SecureField(L("pin.enter_current"), text: $current)
                            .keyboardType(.numberPad)
                    }
                    .settingsCardRows()
                }
                Section {
                    SecureField(L("pin.enter_new"), text: $newPIN)
                        .keyboardType(.numberPad)
                    SecureField(L("pin.confirm_new"), text: $confirmPIN)
                        .keyboardType(.numberPad)
                }
                .settingsCardRows()
                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundColor(AppTheme.statusError)
                    }
                    .settingsCardRows()
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(16)
            .cinematicScrollBackground()
            .navigationTitle(L("pin.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) { save() }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func save() {
        if hasExistingPIN, !PINStore.verify(current) {
            errorText = L("pin.wrong")
            return
        }
        let digits = newPIN.trimmingCharacters(in: .whitespaces)
        guard (4...6).contains(digits.count), digits.allSatisfy(\.isNumber) else {
            errorText = L("pin.wrong")
            return
        }
        guard digits == confirmPIN.trimmingCharacters(in: .whitespaces) else {
            errorText = L("pin.mismatch")
            return
        }
        if PINStore.setPIN(digits) {
            Haptics.success()
            onDone()
            dismiss()
        } else {
            errorText = L("common.unknown_error")
        }
    }
}

/// C3/C5: the Parental PIN group shared by both settings screens —
/// set/change/remove the Keychain PIN and the "Lock settings with
/// PIN" toggle. The guards themselves live where the guarded
/// actions live (the screens' filter toggle, PrivacyLegalSection).
// MARK: - Image cache row (C5) — REMOVED in build 61 (B3, O6)
//
// The round-15 image-cache size/clear row that lived here (and
// was shown inside the former Advanced section) is gone: build
// 61's Storage group (StorageSettingsSection, below) is the ONE
// cache size/clear control in Settings, per the owner's
// single-instance rule. Its pipeline facts still hold — the
// shared ImagePipeline ("com.superx.images" DataCache) is what
// B2's StorageService measures and clears.

// MARK: - New feature settings (C5)






// MARK: - Build 61 (B3): Playback & Appearance, locks, storage,
// subscriptions, support, danger zone

/// Build 61 (B3) — owner rule O5 fixes the settings group order:
/// Playback / Appearance / Downloads / Parental / Storage /
/// Support & About. Each B3 section below belongs to exactly one
/// group, and the two settings screens place them in that order.


/// Item 5: lock / unlock this playlist's categories behind the
/// parental PIN. The locked set lives in `ParentalControlStore`;
/// opening a locked category (category picker, live playback) is
/// blocked until the PIN is entered. Without a PIN there is
/// nothing to unlock with, so the section points at the PIN
/// section instead of offering locks that could not be enforced.
/// STORAGE group (T1): the cache size with a cache-only Clear,
/// on B2's `StorageService` contract (§5). (B2 builds
/// StorageService in wave 2; this UI calls exactly the
/// contracted statics.)
///
/// O5/O6 placement notes: the downloads size + Downloads link
/// half of T1 already lives in the screens' Downloads group
/// (the DownloadsView link and the storage-used row) — it is
/// NOT duplicated here. And this section's cache row is now the
/// ONE cache size/clear control in Settings: the round-15
/// image-cache row that sat in the Advanced group was removed
/// when this section landed (see the report).
/// Build 93 (C6#4): the image-cache cap behind Settings ▸
/// Storage's limit control. The pipeline installs with a
/// 300 MB disk bound (CachedImage.swift) and a 150 MB memory
/// cost limit; this control re-bounds BOTH on the live pipeline
/// — the disk DataCache's `sizeLimit`, and the memory cache's
/// `costLimit` at half the disk figure (the same 2:1 the
/// install uses) — except under Reduce Effects, whose tighter
/// 40 MB memory bound the install owns and this control never
/// raises. The choice persists in UserDefaults and is
/// re-applied at launch from `ICloudSyncService.startIfNeeded`
/// (the app root's deferred launch hook), because the pipeline
/// installs before any settings surface exists. Presets stay at
/// or under the install's 300 MB: the app-level Caches trimmer
/// enforces that same ceiling for the whole Caches tree, so a
/// larger preset would promise room the trimmer takes away.
enum ImageCacheLimit {
    static let defaultsKey = "storage.imageCacheLimitMB"
    static let presetsMB = [75, 150, 300]
    static let defaultMB = 300

    static var currentMB: Int {
        let stored = UserDefaults.standard.integer(forKey: defaultsKey)
        return presetsMB.contains(stored) ? stored : defaultMB
    }

    static func applyPersisted() {
        apply(limitMB: currentMB)
    }

    static func apply(limitMB: Int) {
        let bytes = limitMB * 1024 * 1024
        (ImagePipeline.shared.configuration.dataCache as? DataCache)?.sizeLimit = bytes
        if !UserDefaults.standard.bool(forKey: "appearance.reduceEffects") {
            (ImagePipeline.shared.configuration.imageCache as? ImageCache)?.costLimit = bytes / 2
        }
    }
}


/// T5: the subscription overview — EVERY saved playlist with its
/// provider label, recorded expiry, days remaining and a plainly
/// shown expired state. All values come from
/// `ProviderExpiryStore` (recorded from real provider verifies);
/// a playlist with no recorded expiry says so, and M3U playlists
/// carry no provider account at all.
/// Build 89 (item 6): the SubscriptionSettingsSection and
/// SubscriptionOverviewView that used to sit here are REMOVED.
/// They repeated, per playlist, the same subscription facts
/// (expiry, time remaining, status, connections) that the
/// Account page's playlist-information card already shows for
/// the active playlist — the owner ordered the duplication
/// gone ("everything in one section, one box"). The facts live
/// in that one card now; the Xtream card also carries the
/// account status row the overview used to show.



// MARK: - Build 66 (W1) hub sections moved from the legacy forms
//
// The structs below are the legacy settings forms' row groups,
// MOVED (not re-implemented)
// into shared sections when build 66 retired the two legacy
// forms: the hub's Playback page uses PlayerSettingsSection, the
// Downloads page DownloadsSettingsSection, the Parental & Locks
// page AdultFilterSettingsSection, the Account page the two
// account sections, and the Playlists page the two content
// sections. The Skip Intro toggle + length rows that used to sit
// in the Player group are NOT here — build 66 deleted them (the
// keys were read by nothing).



/// The adult-content filter toggle with its PIN guard (turning
/// the filter OFF requires the parental PIN when one is set),
/// moved from both legacy forms into the hub's Parental & Locks
/// page. Saving follows the legacy behaviour per kind: Xtream
/// re-downloads the catalog, M3U reloads its content store.
/// The Xtream account card, moved from the legacy form:
/// identity, live connection status, provider subscription
/// expiry/connections (all from the live auth fetch), password
/// reveal, Edit / Sign Out and Test Connection. No server URL
/// row (round 11).
/// Build 80 (item 14b): last-known Xtream account info per
/// playlist, kept for the session. The Account section's own
/// @State starts empty on EVERY appearance, so re-entering the
/// page blanked the subscription rows back to "Loading
/// subscription info…" although they were shown seconds before
/// (build-75 audit, item 19). The section now seeds from this
/// cache and refreshes behind the real values.
@MainActor
final class AccountAuthInfoCache {
    static let shared = AccountAuthInfoCache()
    private var responses: [UUID: XtreamAuthResponse] = [:]
    func response(for playlistId: UUID) -> XtreamAuthResponse? { responses[playlistId] }
    func store(_ response: XtreamAuthResponse, for playlistId: UUID) { responses[playlistId] = response }
}

/// Build 92 (B4, a10 F2): the ONE remaining-validity maths,
/// shared by the Settings hub header bar and the Account card
/// below so the two surfaces can never disagree about the same
/// subscription: full (1) when no expiry is known or a year or
/// more remains, draining linearly across the final year, zero
/// once expired.
enum SubscriptionValidity {
    static func remainingFraction(expiry: Date?, now: Date = Date()) -> Double {
        guard let expiry else { return 1 }
        if expiry <= now { return 0 }
        let daysRemaining = expiry.timeIntervalSince(now) / 86_400
        return min(max(daysRemaining / 365, 0), 1)
    }
}

/// Build 93 (C6#5): the account cards' real Sign Out. Before
/// build 93 the cards' "Sign Out" button only navigated back to
/// the gate — the password stayed mirrored in the Keychain and
/// the gate's one-tap "Continue with" row walked straight back
/// in, so the label promised an account action and delivered
/// mere navigation. Sign Out now removes EVERY saved playlist
/// credential from the Keychain (the cards sit on one device
/// account surface, so the scope is all playlists — the
/// confirmation copy says exactly that) and blanks any legacy
/// database password column, so the resolver's fallback cannot
/// resurrect a credential the Keychain no longer holds.
/// Playlists, favorites, history and every other datum stay on
/// the device; re-entry means typing the password again (Edit
/// on the playlist's Account page). The Danger Zone's "sign out
/// of all playlists" is a different, heavier action (it deletes
/// the playlists and their data) and is untouched.
func performAccountSignOut() async {
    CredentialStore.deleteAll()
    let all = (try? await AppDatabase.shared.read { db in
        try Playlist.fetchAll(db)
    }) ?? []
    guard all.contains(where: { !$0.password.isEmpty }) else { return }
    try? await AppDatabase.shared.write { db in
        for playlist in all where !playlist.password.isEmpty {
            var blanked = playlist
            blanked.password = ""
            try blanked.save(db)
        }
    }
}




