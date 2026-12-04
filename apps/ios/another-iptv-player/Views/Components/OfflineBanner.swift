import SwiftUI

/// Build 61 (B13, G5): the shared offline indicator — one slim
/// banner shown at the top of both dashboards while
/// `OfflineState` reports no network path. Local content (cached
/// catalog, downloads) stays fully usable underneath it; the
/// banner only explains why network actions are paused.
struct OfflineBannerView: View {
    @ObservedObject private var offlineState = OfflineState.shared

    var body: some View {
        // Build 95 (W9): the banner already declared a slide+fade
        // transition, but nothing drove it, so insertion/removal
        // hard-cut. The persistent Group below carries the shared
        // tab-fade animation (Motion.tabFade — Motion.contentIn
        // discipline, instant when motion is off / Reduce Motion)
        // keyed on the offline flag, so appear/disappear now
        // actually slide+fade (transform/opacity only). Banner
        // logic and timing are untouched.
        // Build 95 (REPLACE W6, combined at merge): the capsule
        // itself is the token elevated surface with a card
        // border, token shadow and a warning-tinted glyph —
        // replacing the hard-coded black capsule.
        Group {
            if offlineState.isOffline {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.statusWarning)
                    Text(L("offline.banner"))
                        .font(AppTheme.fontTeamName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background {
                    Capsule()
                        .fill(AppTheme.elevated)
                        .overlay {
                            Capsule()
                                .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                        }
                        .shadow(
                            color: AppTheme.cardShadowColor,
                            radius: AppTheme.cardShadowRadius,
                            y: AppTheme.cardShadowY
                        )
                }
                .padding(.top, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .accessibilityElement(children: .combine)
            }
        }
        .animation(Motion.tabFade, value: offlineState.isOffline)
    }
}
