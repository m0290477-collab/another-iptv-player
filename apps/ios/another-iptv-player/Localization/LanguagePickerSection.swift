import SwiftUI

// Round 16 (R1): the orphaned LanguagePickerSection wrapper is
// removed (zero call sites — both settings screens embed
// LanguagePickerRow directly inside their own groups).

/// The language row itself (without a section header) — a separate struct so the settings screens can
/// embed the row inside their own groups (round 6).
///
/// Build 95 (Worker 4): `showsTitle` (default true, the round-6
/// behaviour) lets a host that already carries the
/// "App Language" section header — the Display page — render
/// the title exactly once: with `showsTitle: false` the row
/// shows only the current language, under that header.
struct LanguagePickerRow: View {
    var showsTitle = true

    @ObservedObject private var manager = LocalizationManager.shared

    var body: some View {
        NavigationLink {
            LanguagePickerListView()
        } label: {
            HStack {
                if showsTitle {
                    Text(L("settings.language.title"))
                }
                Spacer()
                Text(currentLanguageDisplayName)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private var currentLanguageDisplayName: String {
        let code = manager.selectedLanguage
        if code == "system" { return L("settings.language.system") }
        return LocalizationManager.supportedLanguages.first { $0.code == code }?.nativeName ?? code
    }
}

/// Language list on the detail screen + a tick on the selected language.
struct LanguagePickerListView: View {
    @ObservedObject private var manager = LocalizationManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(LocalizationManager.supportedLanguages) { lang in
                Button {
                    Haptics.selection()
                    manager.selectedLanguage = lang.code
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lang.code == "system" ? L("settings.language.system") : lang.nativeName)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            if lang.code != "system" {
                                Text(lang.englishName)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if manager.selectedLanguage == lang.code {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundColor(AppTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressOpacityButtonStyle())
                .listRowBackground(AppTheme.elevated)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .cinematicScrollBackground()
        .navigationTitle(L("settings.language.title"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
