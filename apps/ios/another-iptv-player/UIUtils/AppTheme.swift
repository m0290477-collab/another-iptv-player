import Combine
import SwiftUI
import UIKit

/// Design-4 design tokens (owner-picked 2026-11-18, build 61 — panel 4
/// of the gate/home mockup grids: "Dark Charcoal • Red-Orange").
///
/// Central palette for the whole app: near-black charcoal backgrounds,
/// charcoal card surfaces with a subtle top-light gradient, white
/// primary text (via `.primary` under the dark scheme), the red-orange
/// accent #FF4A1F (gradient to #FF7A18 for brand/hero fills), and red
/// reserved for LIVE indicators only. Screens should use these tokens
/// instead of ad-hoc colors so the design stays consistent.
///
/// Build 76 (owner order, follow-the-device theming): every surface
/// token below is a DYNAMIC color — the dark value is the exact
/// Design-4 value the app has always shipped; the light value is the
/// paired light-theme value (light-gray page, white cards, near-black
/// text via `.primary`). A surface and the text on it now always come
/// from the same scheme, so no surface can mix light chrome with
/// dark paint again. The accent and brand gradient are identical in
/// both schemes.
enum AppTheme {
    // MARK: Crimson Bold palette (crimson-bold branch, 2026-12-05)
    //
    // The ONE home for the restyle's raw values (owner-picked design
    // option 4, "Crimson Bold"). Every token below that the restyle
    // changed reads from here, so the palette is edited in one place:
    //   base #121212 · surface #1C1C1E · surface-2 #242426
    //   accent red #D7263D (buttons, selected pill, progress)
    //   active tab #FF4D5E · deep red #8E1426 (gradients)
    //   white text on red · secondary text #A1A1A6
    // Light-scheme values are unchanged (the app still follows the
    // device / the Appearance setting).
    nonisolated enum Palette {
        static let base = UIColor(red: 0.071, green: 0.071, blue: 0.071, alpha: 1)           // #121212
        static let surface = UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1)        // #1C1C1E
        static let surface2 = UIColor(red: 0.141, green: 0.141, blue: 0.149, alpha: 1)       // #242426
        static let inset = UIColor(red: 0.047, green: 0.047, blue: 0.047, alpha: 1)          // #0C0C0C
        static let grayButton = UIColor(red: 0.188, green: 0.188, blue: 0.196, alpha: 1)     // #303032
        static let accentA = UIColor(red: 0.843, green: 0.149, blue: 0.239, alpha: 1)        // #D7263D
        static let accentB = UIColor(red: 0.557, green: 0.078, blue: 0.149, alpha: 1)        // #8E1426
        static let activeTab = UIColor(red: 1.000, green: 0.302, blue: 0.369, alpha: 1)      // #FF4D5E
        static let inkSecondary = UIColor(red: 0.631, green: 0.631, blue: 0.651, alpha: 1)   // #A1A1A6
        static let hairline = UIColor.white.withAlphaComponent(0.10)
    }

    /// Build 76: one dynamic color from its dark and light values.
    /// The dark value is resolved under the dark scheme, the light
    /// value under the light scheme — resolved by the system at
    /// render time from the view's effective color scheme.
    static func dynamicColor(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor(dynamicProvider: { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        }))
    }

    /// App-wide background: near-black charcoal #0B0B0E in dark,
    /// light gray #F2F2F7 in light.
    static let background = dynamicColor(
        dark: Palette.base,
        light: UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1)
    )
    /// Raised surface: #141419 in dark, white in light.
    static let surface = dynamicColor(
        dark: Palette.surface,
        light: UIColor(red: 1, green: 1, blue: 1, alpha: 1)
    )
    /// Card surface (#1A1A21) — sheets-on-sheets, chips, placeholders
    /// and the Design-4 card fill. Light: a near-white #F6F6FA, so an
    /// elevated chip/card still reads against a white surface while
    /// staying lighter than the light-gray page background.
    static let elevated = dynamicColor(
        dark: Palette.surface2,
        light: UIColor(red: 0.965, green: 0.965, blue: 0.980, alpha: 1)
    )
    /// The app accent — user-selectable since round 7 (Settings → App →
    /// Accent Color); since build 61 the DEFAULT preset is the Design-4
    /// red-orange #FF4A1F (users who already picked another accent keep
    /// theirs — the store only defaults when nothing is stored). Views
    /// read the accent through this token; the root view observes
    /// `AccentThemeStore`, so a picker change re-renders the hierarchy
    /// and every read here picks up the new color (UIKit chrome is
    /// re-applied separately via `AppChrome.apply()`).
    static var accent: Color { AccentThemeStore.shared.color }

    // MARK: Design-4 tokens (build 61, B6)

    /// The Design-4 accent stops: #FF4A1F → #FF7A18. Fixed brand
    /// colors (the flame mark, the splash/gate brand lockup) — NOT the
    /// user accent; interactive chrome reads `accent` above.
    /// crimson-bold: the stops are the red #D7263D → deep red
    /// #8E1426 (see `Palette`).
    static let accentStart = Color(uiColor: Palette.accentA) // #D7263D
    static let accentEnd = Color(uiColor: Palette.accentB)   // #8E1426
    /// crimson-bold: the bright active-tab red #FF4D5E.
    static let activeTab = Color(uiColor: Palette.activeTab)
    /// crimson-bold: secondary text #A1A1A6 (dark) / system gray (light).
    static let textSecondary = dynamicColor(
        dark: Palette.inkSecondary,
        light: UIColor(red: 0.430, green: 0.430, blue: 0.450, alpha: 1)
    )
    /// crimson-bold: the solid red used by primary buttons, the
    /// selected pill and progress fills.
    static let accentRed = Color(uiColor: Palette.accentA)
    /// The Design-4 brand gradient (hero fills, flame mark, wordmark
    /// X). Fixed to the design stops above so the brand treatment is
    /// identical for every user.
    /// crimson-bold: bright red → red for wordmarks and progress
    /// fills (the deep red lives in `crimsonDeepGradient`).
    static let brandGradient = LinearGradient(
        colors: [activeTab, accentStart],
        startPoint: .leading, endPoint: .trailing
    )
    /// crimson-bold: red → deep red #8E1426, top to bottom — the
    /// primary-button fill and hero wash.
    static let crimsonDeepGradient = LinearGradient(
        colors: [accentStart, accentEnd],
        startPoint: .top, endPoint: .bottom
    )
    /// shahid-style: the gray secondary button fill (#2A2A2A in dark;
    /// the light value is a mid-light gray so it still reads on white).
    static let secondaryButtonFill = dynamicColor(
        dark: Palette.grayButton,
        light: UIColor(red: 0.898, green: 0.898, blue: 0.918, alpha: 1)
    )
    /// shahid-style: the hairline used by the tab bar's top edge and
    /// the solid top bar's bottom edge (white 12% in dark).
    static let hairline = dynamicColor(
        dark: Palette.hairline,
        light: UIColor.black.withAlphaComponent(0.12)
    )
    /// Card fill with the subtle top-light gradient of the design:
    /// #1A1A21 easing down into the raised surface #141419.
    static let cardGradient = LinearGradient(
        colors: [elevated, surface],
        startPoint: .top, endPoint: .bottom
    )
    /// Text on a solid accent fill: Design-4 primary buttons carry
    /// crimson-bold: WHITE bold text on the red fills.
    static let onAccent: Color = .white
    /// Gate text-field fill: dark translucent over the charcoal
    /// background; the field outline is `accent` at reduced opacity
    /// (applied at the call site so focus/validation can vary it).
    /// Build 76: scheme-paired — white at 4.5% in dark (unchanged),
    /// black at 4.5% in light, so fields stay visible on white cards.
    static let fieldBackground = dynamicColor(
        dark: UIColor.white.withAlphaComponent(0.045),
        light: UIColor.black.withAlphaComponent(0.045)
    )

    /// Build 76: the scheme-paired replacement for a raw
    /// `Color.white.opacity(x)` fill/stroke/divider sitting on a
    /// THEMED surface (chip capsules, progress tracks, hairline
    /// dividers, ghost buttons on cards). The dark value is the
    /// exact white opacity the call site always shipped; the light
    /// value is black at 55% of that opacity, which reads with the
    /// same visual weight on white. NOT for overlays on artwork or
    /// video — those keep white/black scrims in both schemes.
    static func overlayFill(_ darkOpacity: Double) -> Color {
        dynamicColor(
            dark: UIColor.white.withAlphaComponent(CGFloat(darkOpacity)),
            light: UIColor.black.withAlphaComponent(CGFloat(darkOpacity * 0.55))
        )
    }
    /// LIVE badge / live-now indicator red (#E82A2E). Nothing else uses red
    /// except destructive actions, which keep the system red.
    static let live = Color(red: 0.910, green: 0.165, blue: 0.180)

    /// Rating gold (round 8): the ONE source for the rating star and the
    /// favorite star. Before round 8 the value was a hardcoded `.yellow`
    /// literal in seven places; the token wraps the exact same system
    /// yellow, so nothing renders differently — it just has one home now.
    /// Semantic like `live`: the accent picker never recolors it.
    static let ratingGold: Color = .yellow

    /// Build 92 (a19 F3): the status trio — success / warning / error —
    /// for STATUS chrome only: connection verdicts, stage states,
    /// validation and sync errors, expiry warnings, destructive labels.
    /// Before build 92 every status surface hand-rolled the system
    /// hues (~54 chromatic literals); the tokens wrap the exact same
    /// system colors, which are already scheme-paired by the system
    /// itself (brighter on dark, deeper on light — the weight parity
    /// `overlayFill` hand-builds for fills), so nothing renders
    /// differently — the hues just have one home now. NOT for
    /// data-semantic colors: match yellow/red cards, league zone
    /// colors and section icon-tile tints are data/identity, not
    /// status, and keep their own sources.
    static let statusSuccess: Color = Color(uiColor: .systemGreen)
    static let statusWarning: Color = Color(uiColor: .systemOrange)
    static let statusError: Color = Color(uiColor: .systemRed)

    /// Generous corner radius used by cards and tiles in the design.
    static let cornerRadius: CGFloat = 8
    /// Hero / featured-art radius (round 8): the large 16:9 surfaces
    /// (Home featured slide, Live hero card). Named token for the value
    /// those surfaces already used, so the radius scale has one home.
    /// Build 92 (A19 scale decision): the radius scale is 8 / 14 / 20
    /// (`smallCornerRadius` / `cornerRadius` / this token) and 20 is
    /// THE hero outer radius — the token's live call sites (Live hero,
    /// M3U hero, Home rail clip) already render at 20. HeroPosterCard's
    /// 24-pt outer-clip literals are off-scale and align to this token,
    /// not the other way round (changing the token would re-render
    /// every conforming hero).
    static let heroCornerRadius: CGFloat = 8
    /// Small-element radius (round 8): thumbnails, count chips, badges
    /// and compact buttons — the value those elements already used (8),
    /// tokenized; off-scale literals (4/6/10/12/16 on small elements)
    /// were mapped to the nearest token in the round-8 sweep.
    static let smallCornerRadius: CGFloat = 4

    // MARK: Round 14/15 tokens (B9 / C9 / C12)

    /// Font tokens (B9) — main surfaces use these instead of ad-hoc
    /// `.system(size: 10)` literals.
    static let fontSectionTitle: Font = .title2.weight(.black).width(.condensed)
    static let fontCardTitle: Font = .subheadline.weight(.semibold)
    static let fontMetadata: Font = .caption
    static let fontBadge: Font = .caption2.weight(.bold)
    /// Build 79: team names in match rows/cards — one step smaller
    /// than fontCardTitle (owner order: full names, no truncation)
    /// so long names ("Wolverhampton Wanderers", "Golden State
    /// Warriors") fit on one line in the match layouts.
    static let fontTeamName: Font = .caption.weight(.semibold)
    /// Build 80 (item 2): poster-card title — one step smaller than
    /// fontCardTitle so FULL movie/series titles fit the two-line
    /// wrap at phone poster widths instead of truncating.
    static let fontPosterTitle: Font = .footnote.weight(.semibold)

    // MARK: Gate / entry type ramp (build 95, gate-w7)

    /// Gate/entry ramp — ADDITIVE tokens for the first-run and
    /// entry surfaces (onboarding, splash/gate family). Every step
    /// is built on a semantic system text style, never a fixed
    /// point size, so the whole ramp scales with Dynamic Type
    /// (including the accessibility sizes) and inherits the system
    /// font's per-script shaping — Arabic/RTL titles and bodies
    /// render in the system Arabic face and wrap instead of
    /// clipping; no call site in this ramp pairs a token with a
    /// fixed height. Existing tokens above are untouched: main
    /// surfaces keep reading them exactly as before.
    /// The brand moment: the "Super X" wordmark. `.largeTitle`
    /// is 34 pt at the default size — the exact size the wordmark
    /// shipped at as `.system(size: 34, weight: .black)` — in the
    /// heaviest weight, now Dynamic-Type-scaled.
    static let fontGateDisplay: Font = .largeTitle.weight(.black)
    /// Gate headline: a page's one supporting headline under the
    /// brand moment (onboarding page titles).
    static let fontGateHeadline: Font = .title2.weight(.bold)
    /// Gate body: the quiet supporting copy under the headline
    /// (onboarding page bodies, gate action labels at call-site
    /// weights via `.weight(...)` on this token).
    static let fontGateBody: Font = .body
    /// Gate caption: the smallest quiet label on an entry surface
    /// (hints / footnotes under a form or pager).
    static let fontGateCaption: Font = .caption.weight(.medium)
    /// Gate counter: caption-grade figures with TABULAR digits
    /// (`.monospacedDigit()`), so a page/step counter such as
    /// "2 / 4" never jitters in width as its digits change.
    static let fontGateCounter: Font = .caption.weight(.semibold).monospacedDigit()
    /// Line spacing paired with `fontGateHeadline` (points added
    /// between wrapped lines; vertical only — safe for connected
    /// scripts, unlike tracking, which stays Latin-brand-only
    /// per the C9 law in Motion.swift).
    static let gateHeadlineLineSpacing: CGFloat = 2
    /// Line spacing paired with `fontGateBody`: opens the quiet
    /// body copy up to a top-tier reading rhythm without
    /// changing its size or weight.
    static let gateBodyLineSpacing: CGFloat = 4

    /// Spacing tokens (B9).
    static let spacingScreenMargin: CGFloat = 16
    static let spacingShelfGap: CGFloat = 24
    static let spacingCardGap: CGFloat = 12

    // MARK: Build 95 (PRO, app-wide systems): full spacing scale

    /// The complete PRO spacing scale — 4 / 8 / 12 / 16 / 20 / 24 / 32.
    /// Additive only: the B9 tokens above keep their exact names and
    /// values (spacingCardGap == spacing12, spacingScreenMargin ==
    /// spacing16, spacingShelfGap == spacing24); these step constants
    /// give every surface one named home for each step of the scale
    /// instead of ad-hoc literals.
    static let spacing4: CGFloat = 4
    static let spacing8: CGFloat = 8
    static let spacing12: CGFloat = 12
    static let spacing16: CGFloat = 16
    static let spacing20: CGFloat = 20
    static let spacing24: CGFloat = 24
    static let spacing32: CGFloat = 32

    // MARK: Build 95 (PRO): radius scale completion

    /// Radius scale aliases — the scale itself is unchanged
    /// (8 / 14 / 20: `smallCornerRadius` / `cornerRadius` /
    /// `heroCornerRadius`); these names complete the scale for
    /// call sites that read by role, plus the capsule step.
    static let radiusSmall: CGFloat = 4
    static let radiusMedium: CGFloat = 8
    static let radiusLarge: CGFloat = 8
    /// Capsule corner radius (pills, chips, the tab selection pill):
    /// any value >= half the height renders a full capsule; 999 is
    /// the conventional token value.
    static let radiusCapsule: CGFloat = 999

    /// The ONE card border token (B9): a hairline white at ~6% so
    /// posters separate from the near-black background. Build 76:
    /// scheme-paired — white 6% in dark (unchanged), black 8% in
    /// light, where the hairline carries the card separation.
    static let cardBorderColor = dynamicColor(
        dark: UIColor.white.withAlphaComponent(0.06),
        light: UIColor.black.withAlphaComponent(0.08)
    )
    /// Card surface shadow token (B9). Build 76: black 35% in dark
    /// (unchanged); a softer black 10% in light, where elevation is
    /// carried more by the border than by the shadow.
    static let cardShadowColor = dynamicColor(
        dark: UIColor.black.withAlphaComponent(0.35),
        light: UIColor.black.withAlphaComponent(0.10)
    )
    static let cardShadowRadius: CGFloat = 12
    static let cardShadowY: CGFloat = 4

    /// C12 seasonal glow (cosmetic, subtle): a soft accent-derived tint
    /// for selected-tab under-glow and similar accents. Derived from the
    /// user's current accent — never a fixed seasonal color.
    static var seasonalGlow: Color { accent.opacity(0.18) }
    /// Stronger cut of the same derived glow for the selected tab icon.
    static var tabGlow: Color { accent.opacity(0.55) }

    // MARK: Build 95 — Harmony: surface family, scrims, card chrome, glow discipline
    //
    // Rules codified here (all surfaces inherit by using these tokens):
    // H1 Glow discipline: warm/brand glow is allowed ONLY on heroes,
    //    LIVE, the flame/brand mark, primary CTAs and the selected tab.
    //    Ordinary rows, list cells and catalog cards get NO glow/shadow
    //    tint — only `cardShadowColor` (neutral black) at card tokens.
    // H2 Scrims: text over artwork uses ONLY the scrims below. Never
    //    invent a per-screen black-opacity gradient.
    // H3 Card chrome: one recipe — `cardBorderColor` hairline (1 pt)
    //    + `cardHighlightColor` top-light + neutral card shadow.
    // H4 Surfaces: background < surface < elevated < fieldBackground
    //    is ONE cool-charcoal family in dark (warmth comes only from
    //    accent/brand, never from tinting surfaces warm).

    /// Inset surface one step BELOW `surface` (search fields sunk into
    /// a card, poster placeholders). Dark: #101014; light: #ECECF0.
    static let surfaceInset = dynamicColor(
        dark: Palette.inset,
        light: UIColor(red: 0.925, green: 0.925, blue: 0.941, alpha: 1)
    )
    /// Top-light hairline on a card's upper edge — the highlight half
    /// of the H3 recipe. Scheme-paired like `cardBorderColor`.
    static let cardHighlightColor = dynamicColor(
        dark: UIColor.white.withAlphaComponent(0.08),
        light: UIColor.white.withAlphaComponent(0.55)
    )
    /// The H3 hairline width (single value everywhere).
    static let cardBorderWidth: CGFloat = 1
    /// Subtle top-light gradient for filled cards/sheets (not artwork):
    /// highlight at the top easing to clear by 55% — cheap, no blur.
    static let cardHighlightGradient = LinearGradient(
        colors: [cardHighlightColor, Color.clear],
        startPoint: .top, endPoint: .bottom
    )
    /// Warm wash allowed ONLY behind hero/brand moments (H1). Derived
    /// from the fixed brand stops, never the user accent, so a user's
    /// blue/green accent never turns a hero teal/orange by accident.
    static let heroWarmWash = LinearGradient(
        colors: [accentEnd.opacity(0.40), Color.clear],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    /// LIVE glow tint (H1 exception): the reserved red at glow strength.
    static var liveGlow: Color { live.opacity(0.45) }

    /// H2 — Hero scrim (bottom-anchored text over 16:9 hero art).
    /// Values are the shipped HeroPosterCard stops, tokenized:
    /// clear to 30%, 55% black at 62%, 97% black at the base.
    static let heroScrim = LinearGradient(
        stops: [
            .init(color: .clear, location: 0.30),
            .init(color: Color.black.opacity(0.55), location: 0.62),
            .init(color: Color.black.opacity(0.97), location: 1)
        ],
        startPoint: .top, endPoint: .bottom
    )
    /// H2 — Detail-hero scrim: fades artwork into `background` so the
    /// page reads as one surface (shipped DetailComponents stops).
    static let detailScrim = LinearGradient(
        stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.5),
            .init(color: background.opacity(0.78), location: 0.85),
            .init(color: background, location: 1)
        ],
        startPoint: .top, endPoint: .bottom
    )
    /// H2 — Card scrim: the lightest legibility floor for a short
    /// label/chip row over a poster bottom. Use sparingly; titles
    /// normally sit UNDER the card on the surface, not over art.
    static let cardScrim = LinearGradient(
        colors: [Color.clear, Color.black.opacity(0.62)],
        startPoint: .top, endPoint: .bottom
    )
    /// H2 — Top scrim for chrome over artwork (back/close buttons):
    /// mirror of `cardScrim`, anchored to the top edge.
    static let topScrim = LinearGradient(
        colors: [Color.black.opacity(0.55), Color.clear],
        startPoint: .top, endPoint: .bottom
    )
    /// H2 — Solid chip scrim: the one capsule fill for chips/badges
    /// sitting on artwork (rating, duration, quality). Both schemes
    /// keep black — it sits on art, not on a themed surface.
    static let chipScrim: Color = .black.opacity(0.55)
    /// H2 — Strong chip scrim for small text at small sizes.
    static let chipScrimStrong: Color = .black.opacity(0.72)
    /// H2 — Progress-track scrim over artwork (under an accent fill).
    static let progressTrackScrim: Color = .black.opacity(0.30)
    /// Text-shadow token for the rare title that must sit on art
    /// without a scrim (detail hero title). Neutral black only.
    static let textOnArtShadow: Color = .black.opacity(0.55)
    static let textOnArtShadowRadius: CGFloat = 10

    // MARK: Build 95 — Typography harmony tokens (additive aliases)
    //
    // H5 Rhythm: LargeTitle(black, heroes only) > Title2 bold
    // (screen/section heroes) > Subheadline semibold (card titles)
    // > Footnote semibold (poster titles) > Caption (metadata)
    // > Caption2 bold (badges, ALL-CAPS only via section header).
    // One weight per role; never mix bold+black outside heroes.
    static let fontHeroTitle: Font = .largeTitle.weight(.black).width(.condensed)
    static let fontScreenTitle: Font = .title2.weight(.black).width(.condensed)
    static let fontBody: Font = .body
    static let fontBodyEmphasis: Font = .body.weight(.semibold)
    static let fontCaptionStrong: Font = .caption.weight(.semibold)
    /// Section-header treatment is owned by CinematicSectionHeader
    /// (accent, subheadline bold, dotted caps). This token mirrors
    /// its font so non-header section labels can match it exactly.
    static let fontSectionHeader: Font = .subheadline.weight(.heavy).width(.condensed)

    /// The app's chosen language as a Locale (C9 one-locale law):
    /// formatters bind to THIS, never to the device locale. Reads the
    /// same UserDefaults key LocalizationManager persists; "system"
    /// resolves through the preferred languages like the manager does.
    static var appLocale: Locale {
        let stored = UserDefaults.standard.string(forKey: "app.selected_language") ?? "system"
        if stored != "system" { return Locale(identifier: stored) }
        let supported: Set<String> = ["en", "tr", "ar", "de", "es", "fr", "hi", "pt", "ru", "zh"]
        for lang in Locale.preferredLanguages {
            let base = Locale(identifier: lang).language.languageCode?.identifier ?? lang
            if supported.contains(base) { return Locale(identifier: base) }
        }
        return Locale(identifier: "en")
    }
}

/// ST2 (build 61, B7): the ONE signature glow token — a soft
/// red-orange (accent) shadow used ONLY under primary buttons and
/// the selected tab / hero actions. Do not apply it anywhere else;
/// the critic greps for stray uses of this token.
enum SignatureGlow {
    /// shahid-style: flat green buttons — the glow is retired
    /// (clear, zero radius) so every existing call site renders flat
    /// without being edited.
    static var color: Color { .clear }
    static let radius: CGFloat = 0
    static let y: CGFloat = 0
}

extension View {
    /// ST2: applies the signature glow (see `SignatureGlow` — primary
    /// buttons and selected tab / hero actions ONLY).
    func signatureGlow() -> some View {
        shadow(color: SignatureGlow.color, radius: SignatureGlow.radius, y: SignatureGlow.y)
    }

    /// Build 95 (H3): the ONE card chrome recipe — neutral card shadow
    /// + `cardBorderColor` hairline. Cheap (one shadow, one stroke);
    /// safe on scrolling cards. Apply inside the card's clip shape
    /// radius; do NOT add a second shadow/glow at the call site.
    func cardChrome(cornerRadius: CGFloat = AppTheme.cornerRadius) -> some View {
        self
            .shadow(color: AppTheme.cardShadowColor, radius: AppTheme.cardShadowRadius, x: 0, y: AppTheme.cardShadowY)
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(AppTheme.cardBorderColor, lineWidth: AppTheme.cardBorderWidth)
            }
    }

    /// Build 95 (H2): paints the standard hero scrim over artwork.
    /// `allowsHitTesting(false)` is baked in — scrims never eat taps.
    func heroScrimOverlay(cornerRadius: CGFloat = AppTheme.heroCornerRadius) -> some View {
        overlay {
            AppTheme.heroScrim
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .allowsHitTesting(false)
        }
    }

    // Build 95 (PRO, kept at merge alongside BEAUTY's helpers — additive, distinct names):
    /// Build 95 (PRO): the ONE card elevation treatment — the
    /// AppTheme card shadow (radius 12, y 4) over the 1 pt
    /// `cardBorderColor` hairline. Additive helper; existing call
    /// sites keep their own treatments until they opt in.
    func cardElevation(cornerRadius: CGFloat = AppTheme.cornerRadius) -> some View {
        self
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
            )
            .shadow(color: AppTheme.cardShadowColor, radius: AppTheme.cardShadowRadius, y: AppTheme.cardShadowY)
    }

    /// Build 95 (PRO): the ONE sheet treatment — themed background,
    /// large detent, visible drag indicator and the hero radius on
    /// the sheet's top corners, so every sheet presented with this
    /// modifier shares one professional standard. Apply to the
    /// sheet's root content view.
    func appSheet() -> some View {
        modifier(AppSheetModifier())
    }
}

/// Build 95 (PRO): backing modifier for `appSheet()` (see above).
struct AppSheetModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .presentationBackground(AppTheme.background)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(AppTheme.heroCornerRadius)
    }
}

/// Per-section identity colors (B9 / owner point 7). LIVE keeps the
/// reserved red; Movies follows the user's accent; Series is a
/// hue-shifted derivative of the CURRENT accent preset — computed from
/// `AccentThemeStore`, never a hard-coded violet (the old hard-coded
/// violet Series tile is exactly what this replaces).
enum SectionTheme {
    static var live: Color { AppTheme.live }
    static var movies: Color { AppTheme.accent }
    static var series: Color {
        let ui = AccentThemeStore.shared.uiColor
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else {
            return AppTheme.accent
        }
        // +40° hue rotation: clearly a sibling of the accent, clearly
        // not the accent itself, for every preset.
        let shifted = UIColor(hue: (h + 40.0 / 360.0).truncatingRemainder(dividingBy: 1),
                              saturation: s, brightness: b, alpha: a)
        return Color(uiColor: shifted)
    }
}

// Round 16 (R5): the orphaned StyledEmptyState component is
// removed — zero call sites; screens keep their own inline
// empty states, as they already did.


// MARK: - Accent color (round 7)

/// Owner-facing accent presets (Settings → App → Accent Color). The
/// default is the Design-4 flame (build 61); users who already stored
/// a different preset keep it. Semantic colors never follow this
/// picker: the LIVE badge keeps `AppTheme.live` red and the rating
/// star keeps its gold.
enum AccentPreset: String, CaseIterable {
    case crimson, flame, blue, violet, pink, red, orange, green, teal

    private var components: (r: Double, g: Double, b: Double) {
        switch self {
        case .crimson: return (0.843, 0.149, 0.239) // #D7263D — crimson-bold default
        case .flame: return (1.000, 0.290, 0.122)  // #FF4A1F — Design-4 red-orange (build 61 default)
        case .blue: return (0.039, 0.518, 1.000)   // #0A84FF
        case .violet: return (0.486, 0.361, 1.000) // #7C5CFF
        case .pink: return (1.000, 0.216, 0.373)   // #FF375F
        // Round 15 (C9): shifted from #FF453A to a coral/scarlet
        // #FF5A2E — still clearly a red-family accent, but its hue
        // (~16°) is visibly distinct from the reserved LIVE red
        // #E82A2E (~357°), so a red-accent user can still tell a LIVE
        // badge apart from accent chrome at a glance.
        case .red: return (1.000, 0.353, 0.180)    // #FF5A2E
        case .orange: return (1.000, 0.624, 0.039) // #FF9F0A
        case .green: return (0.188, 0.820, 0.345)  // #30D158
        case .teal: return (0.251, 0.784, 0.878)   // #40C8E0
        }
    }

    var color: Color {
        Color(red: components.r, green: components.g, blue: components.b)
    }

    var uiColor: UIColor {
        UIColor(red: CGFloat(components.r), green: CGFloat(components.g), blue: CGFloat(components.b), alpha: 1)
    }

    /// Localizable.strings key for the preset's name.
    var nameKey: String { "settings.accent.\(rawValue)" }
}

/// The single source of truth for the app accent. Persisted in
/// UserDefaults; the root view observes the shared instance, so setting
/// `preset` repaints every SwiftUI surface that reads `AppTheme.accent`
/// or the environment accent, and re-applies the UIKit chrome (tab bar
/// / nav bar tints). It touches no catalog state — a color change never
/// triggers a recompute.
final class AccentThemeStore: ObservableObject {
    static let shared = AccentThemeStore()
    private static let storageKey = "app.accent_preset"

    @Published var preset: AccentPreset {
        didSet {
            UserDefaults.standard.set(preset.rawValue, forKey: Self.storageKey)
            AppChrome.apply()
        }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey)
        // Build 61 (Design-4): the default for users who never picked
        // an accent is now the flame red-orange; a stored choice is
        // always honored unchanged.
        // crimson-bold: the factory default is the red #D7263D. A
        // stored "emerald" (the retired shahid-style green default)
        // no longer parses, so it falls back to crimson as well.
        preset = AccentPreset(rawValue: raw ?? "") ?? .crimson
    }

    var color: Color { preset.color }
    var uiColor: UIColor { preset.uiColor }
}

// MARK: - Motion (round 3)
//
// Professional polish with a hard performance budget: one-shot, view-local
// animations only. No repeating animations, no timers, no blur stacks —
// the catalog is huge and shelf scrolling must stay smooth.

/// Subtle scale-down press feedback for plain-style buttons (hero card,
/// "See all" links). Replaces `.plain` where tactile feedback is wanted;
/// the wrapped action/navigation is unchanged.
struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        // Round 14 (B12): card press = scale 0.94 on the shared press
        // spring, routed through the one Motion helper (instant under
        // Reduce Motion / motion .off).
        configuration.label
            // shahid-style: the press settle is 0.97 (was 0.94).
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(Motion.animate(Motion.pressSpring), value: configuration.isPressed)
    }
}

/// Build 81 (item 8): press feedback for FULL-WIDTH rows (the
/// Settings hub rows and similar) — a pressed row dims instead of
/// scaling; a 0.94 scale on a full-width row reads as a glitch.
/// Same press spring, same Motion routing as the card style.
struct PressOpacityButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1.0)
            .animation(Motion.animate(Motion.pressSpring), value: configuration.isPressed)
    }
}

/// Build 95 (replace team, buttons): the ONE primary-action style —
/// brand-gradient fill, black bold label (Design-4 `onAccent`), the
/// signature glow, a 44 pt minimum hit height and the shared press
/// spring (0.97 settle + slight dim). Replaces the stock
/// `.borderedProminent` treatment wherever a primary action lives
/// in content (never in a toolbar — toolbars keep the system text
/// button tinted by `AppChrome`). The label's own text, icon and
/// action are the caller's, unchanged; a disabled button loses the
/// glow and dims instead of rendering the full brand fill.
struct BrandPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.heavy).width(.condensed))
            .foregroundStyle(AppTheme.onAccent)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 46)
            // crimson-bold: red → deep-red fill, 8 pt radius, white
            // label, uppercase condensed.
            .textCase(.uppercase)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.crimsonDeepGradient)
            )
            .shadow(
                color: isEnabled ? SignatureGlow.color : .clear,
                radius: SignatureGlow.radius,
                y: SignatureGlow.y
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1.0) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(Motion.animate(Motion.pressSpring), value: configuration.isPressed)
    }
}

/// Build 95 (replace team, buttons): the ONE secondary-action style —
/// card-gradient surface, hairline card border, primary label, a
/// 44 pt minimum hit height and the shared press spring. Replaces
/// the stock `.bordered` treatment for in-content secondary actions
/// (file pickers, utility actions) so they read as part of the
/// Design-4 surface system instead of legacy system chrome. The
/// label's own text, icon and action are the caller's, unchanged.
struct GlassSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppTheme.fontCardTitle)
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 46)
            // shahid-style: the gray "+ My List" button — solid
            // #2A2A2A, 8 pt radius, no border.
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.secondaryButtonFill)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1.0) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(Motion.animate(Motion.pressSpring), value: configuration.isPressed)
    }
}

/// One-shot shelf-card entrance: fade in with a rise the first time a
/// card's view appears, with a per-index stagger. Round 5 strengthens
/// round 3's version — the owner rated the subtle 10 pt / 0.35 s package
/// as "zero effects": the rise is now 20 pt, the duration 0.5 s, and the
/// stagger 0.05 s. Still one-shot and view-local: cards at index ≥ 12
/// render already-shown (no animation), so recycled cells deep in a long
/// shelf never replay a wave during scrolling. No repeating work, no
/// timers, no blur.
struct ShelfCardAppearModifier: ViewModifier {
    let index: Int
    @State private var shown = false
    /// Round 12 (point 7): honor Reduce Motion — with it on, cards
    /// render already-shown (no fade, no rise, no stagger).
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Build 61 fixer (X3→Q21): routed through EffectsGate like the
    // other effects — Q21 (`appearance.reduceEffects`) and the
    // motion-intensity setting now also still this entrance
    // (critic F-5); Reduce Motion behaviour is unchanged.
    private var animates: Bool {
        index < 12 && EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown || !animates ? 1 : 0)
            .offset(y: shown || !animates ? 0 : 20)
            .onAppear {
                guard animates, !shown else { return }
                // Build 95 (H6): shared premium curve + ladder delay,
                // routed through Motion.animate like every entrance.
                withAnimation(Motion.animate(Motion.premiumEaseOut.delay(Double(min(index, 8)) * 0.05)) ?? .linear(duration: 0)) {
                    shown = true
                }
            }
    }
}



extension View {
    /// One-shot fade-and-rise entrance for a shelf card at `index`.
    func shelfCardAppear(index: Int) -> some View {
        modifier(ShelfCardAppearModifier(index: index))
    }

    /// Paints the cinematic near-black background behind a screen.
    func cinematicBackground() -> some View {
        background(AppTheme.background.ignoresSafeArea())
    }

    /// For `List` / `Form` screens: hides the system scroll background and
    /// paints the cinematic near-black background instead, so rows/cards sit
    /// on the design surface.
    func cinematicScrollBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(AppTheme.background.ignoresSafeArea())
    }
}

/// UIKit chrome (tab bar / navigation bar) matching the cinematic design.
/// Applied once at app launch from the app delegate; SwiftUI screens keep
/// using semantic colors under the device's color scheme (build 76).
enum AppChrome {
    static func apply() {
        // shahid-style: SOLID black tab bar with a hairline top border,
        // no blur and no selection pill. The selected item is the
        // accent green (its glyph carries the active dot — see
        // `ShahidTabIcon`); unselected items are #A8A8A8. Light values
        // stay scheme-paired (white bar, mid-gray items).
        let background = UIColor(dynamicProvider: { traits in
            traits.userInterfaceStyle == .dark
                ? AppTheme.Palette.base
                : UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        })
        // Round 7: the chrome accent follows the user's picker choice.
        // crimson-bold: with the default crimson preset the active
        // tab / nav tint is the brighter #FF4D5E.
        let accent = AccentThemeStore.shared.preset == .crimson
            ? AppTheme.Palette.activeTab
            : AccentThemeStore.shared.uiColor
        let muted = UIColor(dynamicProvider: { traits in
            traits.userInterfaceStyle == .dark
                ? AppTheme.Palette.inkSecondary
                : UIColor(red: 0.430, green: 0.430, blue: 0.450, alpha: 1)
        })
        let titleColor = UIColor(dynamicProvider: { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white
                : UIColor.black
        })
        let hairline = UIColor(dynamicProvider: { traits in
            traits.userInterfaceStyle == .dark
                ? AppTheme.Palette.hairline
                : UIColor.black.withAlphaComponent(0.12)
        })

        let tabBar = UITabBarAppearance()
        tabBar.configureWithOpaqueBackground()
        tabBar.backgroundColor = background
        tabBar.backgroundEffect = nil
        tabBar.shadowColor = hairline
        for itemAppearance in [tabBar.stackedLayoutAppearance,
                               tabBar.inlineLayoutAppearance,
                               tabBar.compactInlineLayoutAppearance] {
            itemAppearance.normal.iconColor = muted
            itemAppearance.normal.titleTextAttributes = [.foregroundColor: muted]
            itemAppearance.selected.iconColor = accent
            itemAppearance.selected.titleTextAttributes = [.foregroundColor: accent]
        }
        UITabBar.appearance().standardAppearance = tabBar
        UITabBar.appearance().scrollEdgeAppearance = tabBar
        // No selection pill (an empty image clears the build-61 pill).
        UITabBar.appearance().selectionIndicatorImage = UIImage()
        UITabBar.appearance().tintColor = accent
        UITabBar.appearance().unselectedItemTintColor = muted

        let navBar = UINavigationBarAppearance()
        // shahid-style: opaque black navigation bar with the same
        // hairline as the tab bar (light: the system default).
        navBar.configureWithOpaqueBackground()
        navBar.backgroundColor = background
        navBar.shadowColor = hairline
        navBar.titleTextAttributes = [
            .foregroundColor: titleColor,
            .font: crimsonFont(textStyle: .headline, weight: .heavy)
        ]
        navBar.largeTitleTextAttributes = [
            .foregroundColor: titleColor,
            .font: crimsonFont(textStyle: .largeTitle, weight: .black)
        ]
        UINavigationBar.appearance().standardAppearance = navBar
        UINavigationBar.appearance().scrollEdgeAppearance = navBar
        UINavigationBar.appearance().compactAppearance = navBar
        UINavigationBar.appearance().tintColor = accent
    }

    /// crimson-bold: condensed heavy system font for the UIKit nav
    /// bar titles (Dynamic-Type scaled).
    static func crimsonFont(textStyle: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let size = UIFont.preferredFont(forTextStyle: textStyle).pointSize
        let font = UIFont.systemFont(ofSize: size, weight: weight, width: .condensed)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font)
    }
}
