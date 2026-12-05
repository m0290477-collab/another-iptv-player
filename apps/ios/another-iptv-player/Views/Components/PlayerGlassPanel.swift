import SwiftUI

/// Build 94 (B4): the ONE frosted-glass floating panel that hosts
/// every player menu — playback speed, audio track, subtitles,
/// sleep timer and the subtitle-appearance editor. Build 95
/// (dedup): the playback-track / player-settings page (video /
/// audio / subtitle tracks, audio delay, imported subtitles,
/// night mode, debug overlay, stream URL) joins the same panel as
/// `.trackSettings` — it was the last player surface still opening
/// as an old full-screen sheet. The panel replaces the system
/// `Menu` popovers and the separate settings-page sheets the
/// player used before, so all of them open the same way: a centered
/// `.ultraThinMaterial` panel floating over the (still playing)
/// video, on a dim backdrop that dismisses on tap. Nothing here
/// touches playback — the panel is pure chrome, presented only
/// after a user tap (silence-during-playback rule).
enum PlayerGlassPanelKind: Equatable {
    case speed
    case audio
    case subtitles
    case sleep
    case subtitleAppearance
    case trackSettings
}

struct PlayerGlassPanel<Content: View>: View {
    let title: String
    let systemImage: String
    var onDismiss: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }

                VStack(spacing: 16) {
                    header
                    content()
                }
                .padding(20)
                .frame(maxWidth: 440)
                .frame(maxHeight: max(220, geo.size.height - 24))
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(.ultraThinMaterial)
                        // Deepen the frost toward the app's near-black
                        // base so white text and the accent read as
                        // premium over bright video — a flat tint,
                        // no extra blur or material layer.
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(Color.black.opacity(0.10))
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.5)
                )
                .overlay(
                    // Inner top highlight: a hairline gradient stroke
                    // clipped to the top edge gives the glass a lit
                    // rim without a second shadow or blur pass.
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.22), Color.white.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 1
                        )
                        .mask(
                            VStack(spacing: 0) {
                                Rectangle().frame(height: 24)
                                Spacer(minLength: 0)
                            }
                        )
                        .allowsHitTesting(false)
                )
                .shadow(color: .black.opacity(0.28), radius: 20, y: 8)
                .padding(.horizontal, 20)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 28, height: 28)
                .background(Circle().fill(AppTheme.accent.opacity(0.13)))
                .overlay(Circle().stroke(Color.white.opacity(0.08), lineWidth: 0.5))
                .accessibilityHidden(true)
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .overlay(Circle().stroke(Color.white.opacity(0.10), lineWidth: 0.5))
                    .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("common.close"))
        }
    }
}

/// One selectable row inside a glass panel menu: title (+ optional
/// detail line), and the app accent checkmark on the current value.
struct PlayerGlassMenuRow: View {
    let title: String
    var detail: String? = nil
    let isSelected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(AppTheme.accent))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? AppTheme.accent.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? AppTheme.accent.opacity(0.18) : Color.clear, lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressOpacityButtonStyle())
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// Build 94 (B4): the live subtitle sample line rendered OVER the
/// video while the subtitle-appearance glass panel is open. It uses
/// the exact styling the player overlay uses (same font scale,
/// colors, outline and background fill from
/// `SubtitleAppearanceSettings`), fed with the live cue text when
/// one is showing, otherwise the localized sample string — so the
/// in-progress style is judged against real playback, not a mock.
struct PlayerSubtitleSampleLine: View {
    let settings: SubtitleAppearanceSettings
    let text: String

    var body: some View {
        VStack {
            Spacer()
            Text(settings.applyingWordSpacing(to: text))
                .font(styledFont)
                .italic(settings.italic)
                .kerning(CGFloat(settings.letterSpacing))
                .lineSpacing(max(0, CGFloat(settings.lineHeight - 1.0) * CGFloat(settings.renderedFontPointSize)))
                .multilineTextAlignment(textAlignment)
                .foregroundStyle(Color(playerHex6: settings.textColorHex6))
                .shadow(
                    color: Color(playerHex6: settings.outlineColorHex6),
                    radius: max(CGFloat(settings.outlineSize), 0.5)
                )
                .padding(.horizontal, CGFloat(settings.padding) + 8)
                .padding(.vertical, 4)
                .background(backgroundFill)
                .padding(.bottom, max(CGFloat(settings.verticalOffset) + 12, 0))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var styledFont: Font {
        Font.custom(
            settings.fontWeight.iosPostscriptName,
            size: CGFloat(settings.renderedFontPointSize)
        )
    }

    private var textAlignment: TextAlignment {
        switch settings.textAlignment {
        case .left: return .leading
        case .right: return .trailing
        case .center, .justify: return .center
        }
    }

    @ViewBuilder
    private var backgroundFill: some View {
        if settings.backgroundEnabled {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color(playerHex6: settings.backgroundColorHex6).opacity(settings.backgroundOpacity))
        }
    }
}

private extension Color {
    init(playerHex6 value: UInt32) {
        self.init(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}
