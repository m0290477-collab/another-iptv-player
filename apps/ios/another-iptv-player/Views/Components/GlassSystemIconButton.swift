import SwiftUI

struct GlassSystemIconButton: View {
    var systemName: String
    var pointSize: CGFloat
    var weight: Font.Weight = .regular
    var buttonSize: CGFloat
    /// Round 15 (C1): VoiceOver label, supplied by the caller with
    /// a translated key. Optional so existing icon-only call sites
    /// keep compiling; player call sites all pass one.
    var accessibilityLabel: String? = nil
    var action: () -> Void

    /// Build 95 (replace team, buttons): the hit area never drops
    /// below the 44 pt accessibility minimum, even when a call site
    /// asks for a smaller VISUAL size (the player's slim bar passes
    /// 40) — the glyph keeps the caller's exact frame and point size,
    /// only the tappable frame grows, centered on the glyph.
    private var hitSize: CGFloat { max(buttonSize, 44) }

    var body: some View {
        // Build 80 (item 7, player-style-flat): the glass circle is
        // gone — a bare thin-line icon on the same hit frame. (This
        // component is used only by the player's chrome.) Build 95
        // keeps that owner-picked flat look; the polish is the
        // standardized 44 pt hit area above and the shared press
        // scale below, replacing the dead `.plain` press.
        let button = Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: pointSize, weight: weight))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.22), radius: 2.5, y: 0.5)
                .frame(width: buttonSize, height: buttonSize)
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        // Only override the label when the caller supplied one —
        // other call sites keep their existing VoiceOver behavior.
        if let accessibilityLabel {
            button.accessibilityLabel(accessibilityLabel)
        } else {
            button
        }
    }
}
