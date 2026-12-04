import SwiftUI

/// When the catalog load fails, the shared error state the three tabs (Live/Movies/Series) show instead of a blank screen:
/// message + inline "Try Again". Previously the error only appeared
/// in a one-time alert on the Dashboard, and a user who tapped OK was left with blank tabs
/// and no way out (the only escape was Settings → Refresh All).
///
/// Build 95 (gate W6): presentation only — this view now speaks
/// the gate's shared error language, identical to the expired and
/// storage-unavailable screens: a soft elevated badge holding the
/// symbol in the brand accent (calm, never a red alarm), a
/// what-happened → what-to-do hierarchy, and the retry as the one
/// obvious next step — a solid accent button with the signature
/// glow. The column is width-capped so the state reads the same
/// on phone and iPad, every label wraps instead of truncating at
/// large Dynamic Type sizes, and the one-shot settle-in is the
/// shared `sectionAppear()` entrance (stilled by the EffectsGate
/// under Reduce Motion). The retry closure is unchanged.
struct CatalogLoadErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(AppTheme.elevated)
                Circle()
                    .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(L("catalog.load_failed.title"))
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                Haptics.impact()
                onRetry()
            } label: {
                Label(L("common.try_again"), systemImage: "arrow.clockwise")
                    .font(.headline.weight(.bold))
                    .foregroundColor(AppTheme.onAccent)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.accent)
                    .cornerRadius(AppTheme.cornerRadius)
            }
            .buttonStyle(PressScaleButtonStyle())
            .signatureGlow()
            .padding(.top, 4)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .sectionAppear()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Build 95 (W9): entrance aligned with the shared system —
        // the SectionAppear discipline (Motion.contentIn through
        // Motion.animate, stilled when the gate is closed), the
        // same entrance EmptyStateView uses. Presentation only;
        // this view hand-rolls no spinner/loader, so there is no
        // BrandedLoader swap to make here.
        .sectionAppear()
    }
}
