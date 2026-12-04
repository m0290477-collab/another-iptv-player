import SwiftUI

// MARK: - Build 95 (Settings team, Worker 4): Appearance — Display page sections
//
// Extracted from Views/Components/SettingsComponents.swift
// (build 95 extraction pass; the coordinator deletes the old
// copies from the monolith). Same struct names, signatures,
// keys and stores — reorganize only, nothing dropped:
//   MotionSoundSettingsSection  (monolith lines 1187-1222)
//   AppearanceSettingsSection   (monolith lines 2003-2079)
//
// These two sections are the Display page's (DisplaySettingsView)
// lower half. Build 95 audit of the two appearance surfaces
// (DisplaySettingsView's inline tile sections vs
// AppearanceSettingsSection) found NO control rendered twice:
// theme mode and the accent picker live ONLY in
// DisplaySettingsView, and every key below is written by exactly
// one control on the page (see
// reports/b95-settings-appearance.md for the full inventory).
//
// Page order settled by build 95 (DisplaySettingsView):
//   Preview -> Theme -> Accent -> Automatic (info) -> Language
//   -> AppearanceSettingsSection (section visibility, then
//      show-empty-categories, then reduce effects)
//   -> MotionSoundSettingsSection (motion intensity, UI sounds)
//   -> Poster size -> Home spacing.
// Inside AppearanceSettingsSection the rows were reordered to
// match: the Home/section-visibility toggles lead, the
// empty-category visibility toggle follows, and Reduce Effects
// sits last, directly above Motion & Sound — it is the
// effects half of that pair (it stills shimmer/parallax and
// trims the image memory cache), while Motion Intensity is a
// separate key with a separate consumer; neither replaces the
// other, so both stay.
//
// Helpers used here (SettingsIconTile, SettingsPickerRow,
// ScopedSectionHeader, settingsCardRows(), L(), AppTheme,
// SectionTheme) stay in the monolith / shared files — used,
// never redefined.

/// Build 66 (W1): the motion + UI-sounds half of the former
/// Advanced section, moved to the hub's Display page.
/// Keys: "motion.intensity" ("full"/"reduced"/"off") and
/// "settings.uiSounds" (default ON, C12's gate).
struct MotionSoundSettingsSection: View {
    @AppStorage("motion.intensity") private var motionIntensity = "full"
    @AppStorage("settings.uiSounds") private var uiSounds = true

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.group.motion_sound"), thisPlaylist: false)) {
            SettingsPickerRow(
                systemImage: "wand.and.stars",
                tint: SectionTheme.series,
                title: L("motion.intensity.title"),
                selection: $motionIntensity
            ) {
                Text(L("motion.intensity.full")).tag("full")
                Text(L("motion.intensity.reduced")).tag("reduced")
                Text(L("common.off")).tag("off")
            }

            Toggle(isOn: $uiSounds) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "speaker.wave.2.fill", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.ui_sounds.title"))
                        Text(L("settings.ui_sounds.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .settingsCardRows()
    }
}

/// APPEARANCE leftovers (item 7a), shown on the hub's Display
/// page in build 66: reduce effects, show-empty-categories and
/// the section-visibility toggles. The appearance CHOICE itself
/// (System / Light / Dark) and the accent picker live ONLY in
/// DisplaySettingsView — build 66 removed the duplicate picker
/// that used to sit at the top of this section, so there is
/// exactly one appearance writer and one accent writer.
///
/// Build 95 (Worker 4): row order inside the section is now
/// section visibility -> show empty categories -> reduce
/// effects, so the Display page reads in its settled order
/// (see the file header). Same keys, same stores, same
/// cache-trim side effect on Reduce Effects.
struct AppearanceSettingsSection: View {
    /// Build 61 (B10, Q21): the single reduce-effects flag. B7's
    /// D-pack effects and B13's onboarding/splash read this exact
    /// key (`appearance.reduceEffects`); the image pipeline reads
    /// it at install to trim its memory cache.
    @AppStorage("appearance.reduceEffects") private var reduceEffects = false
    /// F6 (B13): the ONE section-visibility store, consumed by
    /// the tab bar and Home. Home and Live have NO toggles here —
    /// they can never be hidden.
    @ObservedObject private var sectionVisibility = SectionVisibilityStore.shared
    // Build 61 (B8, Z6): empty provider categories are hidden by
    // default; this toggle (default OFF) shows them again.
    @AppStorage(EmptyCategoryVisibility.defaultsKey) private var showEmptyCategories = false

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.appearance.title"), thisPlaylist: false)) {
            // F6: show/hide sections. Each toggle writes the
            // shared `sections.hidden.<section>` key through the
            // store; hidden sections leave the tab bar AND Home.
            sectionToggle(.movies, titleKey: "sections.movies", systemImage: "film.fill", tint: AppTheme.accent)
            sectionToggle(.series, titleKey: "sections.series", systemImage: "play.tv.fill", tint: SectionTheme.series)
            sectionToggle(.matches, titleKey: "sections.matches", systemImage: "sportscourt.fill", tint: .green)
            sectionToggle(.library, titleKey: "sections.library", systemImage: "star.fill", tint: .yellow)

            Toggle(isOn: $showEmptyCategories) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "folder", tint: .gray)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.show_empty_categories.title"))
                        Text(L("settings.show_empty_categories.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Toggle(isOn: $reduceEffects) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "sparkles.slash", tint: .gray)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("reducefx.title"))
                        Text(L("reducefx.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: reduceEffects) { _, isOn in
                // Q21: turning it on trims the image memory cache
                // immediately, not just at the next launch.
                if isOn { IPTVRemoteImagePipeline.trimMemoryCache() }
            }
        }
        .settingsCardRows()
    }

    /// One "Show <section>" toggle — ON means visible (the store
    /// persists the inverse, the shared hidden key).
    private func sectionToggle(_ section: SectionVisibilityStore.Section, titleKey: String, systemImage: String, tint: Color) -> some View {
        Toggle(isOn: Binding(
            get: { sectionVisibility.isVisible(section) },
            set: { sectionVisibility.setHidden(!$0, section) }
        )) {
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: systemImage, tint: tint)
                Text(L(titleKey))
            }
        }
    }
}
