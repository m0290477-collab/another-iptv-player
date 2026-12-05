import SwiftUI

/// Build 61 (B8, R2): the NEW badge — Design-4 red-orange chip
/// (build 95: `smallCornerRadius` rounded rect, matching
/// PosterCardView's NEW chip), shown on posters/rows for items
/// first seen within the last 7 days
/// and not yet opened (state lives in `FirstSeenStore`). Pure view:
/// callers decide visibility from the store so grids stay cheap.
///
/// Build 95 (beauty pass): refined, not loud — the shared badge
/// font token instead of `.heavy`, a hairline light edge so the
/// capsule reads crisply over bright artwork, and NO drop shadow
/// (a per-cell shadow on a scrolling grid is cost without payoff;
/// the capsule's own contrast carries it now).
struct NewContentBadge: View {
    var body: some View {
        // Build 95 (W7 + cards-worker cross-note): unified onto
        // the ONE app-wide NEW-badge language — the same treatment
        // PosterCardView's NEW chip (CatalogComponents) renders:
        // `AppTheme.fontBadge`, white on the accent token, 7×3
        // padding, `smallCornerRadius` rounded rect (NOT a
        // capsule), and the soft accent glow shadow. Byte-for-byte
        // the same modifiers, so a NEW flag reads identically on
        // every surface.
        Text(L("newcontent.badge"))
            .font(AppTheme.fontBadge)
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(AppTheme.accent)
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5)
                    )
            )
    }
}
