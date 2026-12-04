import SwiftUI
import UIKit

/// Settings-side subtitle appearance editor (build 101). The player's own
/// sheet needs a live `VideoPlayerController`; this page edits the same
/// persisted settings (`SubtitleAppearancePersistence`) the player loads,
/// so changes apply to the next playback.
struct SubtitleAppearanceSettingsPage: View {
    @State private var draft: SubtitleAppearanceSettings

    init() {
        _draft = State(initialValue: SubtitleAppearancePersistence.load())
    }

    var body: some View {
        Form {
            Section {
                previewCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                NoirMicroLabel(text: L("subtitle.preview"))
            }

            Section {
                Stepper(value: $draft.fontSize, in: SubtitleAppearanceSettings.fontSizeRange) {
                    HStack {
                        Text(L("subtitle.font_size"))
                        Spacer()
                        Text("\(draft.fontSize)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Picker(L("subtitle.font_weight"), selection: $draft.fontWeight) {
                    ForEach(SubtitleFontWeight.allCases) { w in
                        Text(w.shortLabel).tag(w)
                    }
                }
                Toggle(L("subtitle.italic"), isOn: $draft.italic)
            } header: {
                NoirMicroLabel(text: L("subtitle.font_settings"))
            }
            .listRowBackground(Noir.panel)

            Section {
                ColorPicker(
                    L("subtitle.text_color"),
                    selection: colorBinding(\.textColorHex6),
                    supportsOpacity: false
                )
                Toggle(L("subtitle.background_enabled"), isOn: $draft.backgroundEnabled)
                if draft.backgroundEnabled {
                    ColorPicker(
                        L("subtitle.background_color"),
                        selection: colorBinding(\.backgroundColorHex6),
                        supportsOpacity: false
                    )
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("subtitle.background_opacity"))
                        Slider(value: $draft.backgroundOpacity, in: SubtitleAppearanceSettings.backgroundOpacityRange)
                            .tint(Noir.accentEnd)
                        Text("\(Int((draft.backgroundOpacity * 100).rounded()))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                NoirMicroLabel(text: L("subtitle.colors"))
            }
            .listRowBackground(Noir.panel)

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("subtitle.outline_size"))
                    Slider(value: $draft.outlineSize, in: SubtitleAppearanceSettings.outlineSizeRange)
                        .tint(Noir.accentEnd)
                }
                .padding(.vertical, 4)
                if draft.outlineSize > 0 {
                    ColorPicker(
                        L("subtitle.outline_color"),
                        selection: colorBinding(\.outlineColorHex6),
                        supportsOpacity: false
                    )
                }
            } header: {
                NoirMicroLabel(text: L("subtitle.style"))
            }
            .listRowBackground(Noir.panel)

            Section {
                Button(L("subtitle.reset"), role: .destructive) {
                    draft = .default
                }
            }
            .listRowBackground(Noir.panel)
        }
        .scrollContentBackground(.hidden)
        .background(Noir.bg.ignoresSafeArea())
        .tint(Noir.accentEnd)
        .toggleStyle(SwitchToggleStyle(tint: Noir.accentEnd))
        .navigationTitle(L("noir.settings.subtitle_appearance"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: draft) { _, newValue in
            SubtitleAppearancePersistence.save(newValue)
        }
    }

    private var previewWeight: Font.Weight {
        switch draft.fontWeight {
        case .thin: return .thin
        case .normal: return .regular
        case .medium: return .medium
        case .bold: return .bold
        case .extraBold: return .heavy
        }
    }

    private var previewCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Noir.panel)
            Text(L("subtitle.sample_text"))
                .font(.system(size: CGFloat(draft.renderedFontPointSize), weight: previewWeight))
                .italic(draft.italic)
                .multilineTextAlignment(.center)
                .foregroundStyle(color(fromHex6: draft.textColorHex6))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    if draft.backgroundEnabled {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(color(fromHex6: draft.backgroundColorHex6).opacity(draft.backgroundOpacity))
                    }
                }
                .padding(18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 110)
    }

    // MARK: - Color <-> hex6 conversion (mirrors the player sheet's approach)

    private func colorBinding(_ keyPath: WritableKeyPath<SubtitleAppearanceSettings, UInt32>) -> Binding<Color> {
        Binding(
            get: { color(fromHex6: draft[keyPath: keyPath]) },
            set: { draft[keyPath: keyPath] = hex6(from: $0) }
        )
    }

    private func color(fromHex6 hex: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    private func hex6(from color: Color) -> UInt32 {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = UInt32((r * 255).rounded())
        let gi = UInt32((g * 255).rounded())
        let bi = UInt32((b * 255).rounded())
        return (ri << 16) | (gi << 8) | bi
    }
}
