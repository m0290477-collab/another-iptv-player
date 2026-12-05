import Combine
import SwiftUI
import UIKit

// MARK: - Build 61 (B7) shared design system
//
// The wave-3 visual pass's shared pieces: the effects gate every
// D/X-pack effect reads, the ONE empty-state component (O10), the
// branded loader (X6), the animated success check (X7), the poster
// shine (X4), the shimmer overlay (D4) and the persisted Home row
// order (J3). Everything here is presentation only — no store, no
// playback, no navigation logic lives in this file.

// MARK: - Effects gate (X-pack mandatory guards + Q21)

/// The single gate for non-essential animation. An effect may run
/// its full form ONLY when `allowsHeavyEffects` is true:
/// - system Reduce Motion collapses every effect (fade/none), and
/// - B10's Q21 "Reduce effects" flag (`appearance.reduceEffects`,
///   the SAME AppStorage key Settings writes and CachedImage reads)
///   disables the heavy effects (X2/X3/X8 class).
enum EffectsGate {
    /// B10 Q21 single source: the AppStorage/UserDefaults key.
    static let reduceEffectsKey = "appearance.reduceEffects"

    static var reduceEffects: Bool {
        UserDefaults.standard.bool(forKey: reduceEffectsKey)
    }

    /// Heavy effects (shared-element transitions, staggered
    /// entrances, ambient glow, shine, shimmer sweeps) are OFF when
    /// Reduce Motion is on, when Q21 light mode is on, or when the
    /// user's motion intensity collapses animations to nil.
    static func allowsHeavyEffects(reduceMotion: Bool) -> Bool {
        guard !reduceMotion, !reduceEffects else { return false }
        return Motion.animate(.linear(duration: 0.1)) != nil
    }
}

// MARK: - O10 shared empty state

/// Build 95 (W6): the shared medallion behind every empty/error
/// state in this worker's family — the glyph sits in a token
/// surface disc ringed with the brand gradient, over a soft accent
/// glow, instead of floating as a plain gray SF Symbol (the
/// template look the MODERN-LOOK LAW bans). Presentation only:
/// `tint` defaults to the brand gradient; error states pass a
/// status color so the glyph itself carries the severity.
struct StateMedallionView: View {
    let iconName: String
    var tint: Color? = nil

    var body: some View {
        ZStack {
            Circle()
                .fill((tint ?? AppTheme.accent).opacity(0.14))
                .frame(width: 96, height: 96)
                .blur(radius: 18)
            Circle()
                .fill(AppTheme.elevated)
                .frame(width: 76, height: 76)
                .overlay {
                    if let tint {
                        Circle()
                            .strokeBorder(tint, lineWidth: 1.5)
                    } else {
                        Circle()
                            .strokeBorder(AppTheme.brandGradient, lineWidth: 1.5)
                    }
                }
                .shadow(
                    color: AppTheme.cardShadowColor,
                    radius: AppTheme.cardShadowRadius,
                    y: AppTheme.cardShadowY
                )
            Image(systemName: iconName)
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(tint ?? AppTheme.accent)
                .accessibilityHidden(true)
        }
        .frame(width: 96, height: 96)
    }
}

/// O10: the ONE designed empty state — icon + one-line message +
/// one optional action. No blank screens, no bare spinners as final
/// states. Callers pass their EXISTING localized text; the component
/// owns only the layout.
///
/// Build 95 (W6): the plain gray glyph + gray headline is replaced
/// with the shared medallion treatment (see `StateMedallionView`),
/// a primary token-weight message and a filled accent action pill.
/// Public API is UNCHANGED — every existing call site compiles and
/// behaves exactly as before; only the rendering moved.
struct EmptyStateView: View {
    let iconName: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 16) {
            StateMedallionView(iconName: iconName)
            Text(message)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(AppTheme.fontCardTitle)
                        .foregroundColor(AppTheme.onAccent)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 11)
                        .background(AppTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, AppTheme.spacing32)
    }
}

// MARK: - X6 branded loader

/// X6: the branded loader — a pulsing flame inside a red-orange
/// ring — replacing the stock spinner VIEWS app-wide. This is a
/// pure view swap: it owns no state beyond its pulse and never
/// touches buffering/loading logic at any call site. Static (no
/// pulse) under Reduce Motion / Q21 / motion-off.
///
/// Build 63 (item 13, owner): in the player the loader read as
/// DEAD — the flame's pulse is subtle and the ring arc never
/// moved, so a buffering channel looked frozen. The ring now
/// ROTATES (one light linear spin) for as long as the loader is
/// on screen; every call site shows this view only during its
/// loading state and removes it the moment content plays, so
/// the spin exists exactly while loading is alive and stops
/// with it. Same size/art; static under Reduce Motion / Q21 /
/// motion-off, as before.
struct BrandedLoader: View {
    var size: CGFloat = 44
    @State private var pulsing = false
    @State private var spinning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool { EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(AppTheme.accent.opacity(0.22), lineWidth: 3)
            Circle()
                .trim(from: 0, to: 0.72)
                .stroke(
                    AppTheme.brandGradient,
                    style: StrokeStyle(lineWidth: 3, lineCap: .round)
                )
                .rotationEffect(.degrees(-90 + (spinning ? 360 : 0)))
                .animation(
                    animates
                        ? .linear(duration: 1.1).repeatForever(autoreverses: false)
                        : nil,
                    value: spinning
                )
            Image(systemName: "flame.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(AppTheme.brandGradient)
                .scaleEffect(pulsing ? 1.12 : 0.94)
                .opacity(pulsing ? 1 : 0.75)
        }
        .frame(width: size, height: size)
        .accessibilityLabel(L("b7.loader.loading"))
        .onAppear {
            guard animates else { return }
            if !pulsing {
                withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            if !spinning { spinning = true }
        }
    }
}

// MARK: - X7 animated success check

/// X7: a drawn checkmark (stroke trim, one shot) for success
/// moments — playlist-add success (L2 summary) and download
/// completion. One-shot and view-local; renders the completed
/// check instantly under Reduce Motion / Q21 / motion-off.
struct AnimatedCheckView: View {
    var size: CGFloat = 28
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool { EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) }

    var body: some View {
        ZStack {
            Circle()
                .fill(AppTheme.accent.opacity(0.16))
            CheckmarkShape()
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                .padding(size * 0.26)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear {
            if animates {
                withAnimation(.easeOut(duration: 0.45)) { drawn = true }
            } else {
                drawn = true
            }
        }
    }
}

private struct CheckmarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

// MARK: - Build 95 — Harmony helpers (H2/H3)

extension View {
    /// H2: standard artwork scrim as an overlay. `style` picks the
    /// one token for the job — never a call-site gradient.
    /// Performance: a single LinearGradient layer, no blur/shadow.
    func artworkScrim(_ style: ArtworkScrimStyle) -> some View {
        overlay {
            style.gradient
                .allowsHitTesting(false)
        }
    }
}

/// The closed set of scrims (see AppTheme H2 tokens).
enum ArtworkScrimStyle {
    case hero, detail, card, top
    var gradient: LinearGradient {
        switch self {
        case .hero: return AppTheme.heroScrim
        case .detail: return AppTheme.detailScrim
        case .card: return AppTheme.cardScrim
        case .top: return AppTheme.topScrim
        }
    }
}

// MARK: - X4 poster shine

/// X4: was a subtle light sweep across a poster card while
/// pressed (builds 95–96). Removed in build 97 — see below.
///
/// Build 97 (owner's build-96 phone verdict): the press was
/// observed with a simultaneous DragGesture(minimumDistance: 0).
/// On device that gesture, despite being simultaneous, broke
/// every surface this modifier touches (hero cards on Home /
/// Movies / Series, LiveHeroCard, every PosterCardView shelf and
/// grid card): taps landing on the IMAGE did nothing (only the
/// card's text label navigated) and a vertical scroll starting
/// on an image would not scroll at all. There is NO safe
/// press-observation mechanism for a non-Button surface on iOS:
/// the gesture arena is the defect, and `onButtonGesture` —
/// tried first in this build — does not exist on iOS at all
/// (Codemagic #106: "value of type 'some View' has no member
/// 'onButtonGesture'"). The press sheen is therefore REMOVED:
/// this modifier is a pass-through that keeps the `.posterShine()`
/// call sites compiling while attaching nothing — no overlay, no
/// gesture, no state. Press feedback lives where it always
/// worked: the PressScaleButtonStyle on the cards' own
/// NavigationLink/Button wrappers.
struct PosterShineModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
    }
}

extension View {
    /// X4 poster shine while pressed (see `PosterShineModifier`).
    func posterShine() -> some View {
        modifier(PosterShineModifier())
    }

    /// D4: one shared shimmer sweep for skeleton placeholders —
    /// a single animated overlay on the placeholder container,
    /// never per-cell work. Renders nothing (static placeholder)
    /// when the effects gate is closed.
    func shimmerSweep(active: Bool) -> some View {
        modifier(ShimmerSweepModifier(active: active))
    }
}

// MARK: - D4 shimmer sweep
//
// Build 95 (W9) consistency note: the 1.4 s linear sweep below is
// the ONE canonical shimmer. Call sites apply `.shimmerSweep`
// once per placeholder CONTAINER (never per cell) and must not
// introduce their own duration/curve — audit of the W9-owned
// files found no per-cell call sites and no divergent durations.

struct ShimmerSweepModifier: ViewModifier {
    let active: Bool
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool {
        active && EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if animates {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.07), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: proxy.size.width * 0.6)
                        .offset(x: phase * proxy.size.width * 1.6)
                    }
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard animates else { return }
                phase = -1
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
    }
}

// MARK: - X5 zap sweep (FA fixer stage)

extension Notification.Name {
    /// Build 61 (FA, X5): posted by PlayerView's live center-cluster
    /// prev/next buttons on a channel zap; observed by the player
    /// chrome, which plays the sweep. Presentation only — nothing
    /// in the load path posts or observes this.
    static let superXLiveZap = Notification.Name("superx.liveZap")
}

/// X5: a quick (<200 ms) red-orange sweep along the player chrome's
/// top edge on a live channel change. A 3 pt gradient segment sweeps
/// leading → trailing across a hairline track; it is never a
/// full-screen overlay, never hit-testable, and renders NOTHING
/// when the effects gate is closed (Reduce Motion / Q21) or before
/// the first zap (`trigger == 0`).
struct ZapSweepView: View {
    let trigger: Int
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool { EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) }

    var body: some View {
        GeometryReader { proxy in
            if animates, trigger > 0 {
                LinearGradient(
                    colors: [.clear, AppTheme.accent, AppTheme.accentEnd, .clear],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: proxy.size.width * 0.45, height: 3)
                .offset(x: phase * proxy.size.width * 1.6)
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
        .onChange(of: trigger) { _, _ in
            guard animates else { return }
            phase = -1
            withAnimation(.linear(duration: 0.18)) { phase = 1 }
        }
    }
}

// MARK: - W2b iPad sidebar chrome

/// W2b: on regular-width (iPad) the tab bar becomes a sidebar via
/// the system's sidebar-adaptable style; on compact width the
/// standard tab bar is untouched (the round-16 note stands: the
/// adaptable style alone on iPhone floats the bar over content,
/// which is why it is applied ONLY at regular width). No feature
/// differences — chrome only.
struct IPadSidebarModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        // Build 98 (A2): no AnyView erasure. The build-95 form
        // wrapped the whole TabView in AnyView in BOTH branches,
        // erasing the tab subtree's structural identity — every
        // state republication inside any tab then re-rendered
        // through the erased boundary, widening the tab-switch
        // compositing the owner's build-97 recordings show. The
        // if/else returns the two concrete view types directly;
        // behavior (sidebar style on regular width only) is
        // unchanged.
        if horizontalSizeClass == .regular {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content
        }
    }
}

extension View {
    /// W2b: sidebar on regular-width iPad, standard tabs otherwise.
    func iPadSidebarAdaptable() -> some View {
        modifier(IPadSidebarModifier())
    }
}


// MARK: - Build 95 shared text styles & formatters (SXType)
//
// Inventory (audited build 95): the canonical font tokens live in
// `AppTheme` (UIUtils/AppTheme.swift) — `fontSectionTitle`
// (.title2.bold), `fontCardTitle` (.subheadline.semibold),
// `fontPosterTitle` (.footnote.semibold), `fontMetadata`
// (.caption), `fontBadge` (.caption2.bold) and `fontTeamName`
// (.caption.semibold). Grouped counts already have one home
// (`CatalogCountFormatter`, HomeComponents.swift, locale-bound to
// `AppTheme.appLocale`) and durations/dates already have one home
// (`DetailFormatting`, DetailComponents.swift). What was missing
// was a shared home for the styles the SHARED components kept
// hand-rolling (.headline titles, .subheadline body rows,
// .subheadline.medium action labels, .headline button labels) —
// `SXTextStyle` below names exactly those, at exactly the sizes
// the shared components already rendered, plus font-only view
// helpers and a formatter facade so new shared surfaces never
// hand-roll a size or a formatter again. Additive only: no
// existing token or call site changes meaning.

/// Build 95: named text styles for shared-component surfaces
/// that have no `AppTheme` token. Every value preserves the
/// exact size/weight its call sites already used.
enum SXTextStyle {
    /// Screen / sheet / error-state title (.headline).
    static let screenTitle: Font = .headline
    /// Body row / info-row text (.subheadline).
    static let body: Font = .subheadline
    /// Bordered action-row label (.subheadline, medium).
    static let actionLabel: Font = .subheadline.weight(.medium)
    /// Primary filled-button label (.headline, bold).
    static let primaryButtonLabel: Font = .headline.weight(.bold)
    /// Secondary / destructive button label (.headline, semibold).
    static let secondaryButtonLabel: Font = .headline.weight(.semibold)
    /// Category / filter chip label (.subheadline; weight varies
    /// with selection at the call site, as `PillChipButton` does).
    static let chipLabel: Font = .subheadline
}

extension View {
    /// Build 95: section-header treatment — the one `AppTheme`
    /// section-title token, font only (call sites keep their
    /// own foreground style).
    func sxSectionHeaderStyle() -> some View {
        font(AppTheme.fontSectionTitle)
    }

    /// Build 95: card-title treatment — the one `AppTheme`
    /// card-title token, font only.
    func sxCardTitleStyle() -> some View {
        font(AppTheme.fontCardTitle)
    }

    /// Build 95: metadata treatment — the one `AppTheme`
    /// metadata token, font only.
    func sxMetadataStyle() -> some View {
        font(AppTheme.fontMetadata)
    }

    /// Build 95: badge treatment — the one `AppTheme` badge
    /// token on a single line that scales to fit instead of
    /// truncating (badges/chips must never clip their label).
    func sxBadgeStyle() -> some View {
        font(AppTheme.fontBadge)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    /// Build 95: chip-label treatment — the shared chip font on
    /// a single line that scales to fit instead of truncating.
    func sxChipLabelStyle() -> some View {
        font(SXTextStyle.chipLabel)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

/// Build 95: the shared formatter facade. Delegates to the
/// existing single homes — `CatalogCountFormatter` for grouped
/// counts and `DetailFormatting` for durations — and binds
/// dates to `AppTheme.appLocale` (the C9 one-locale law), so
/// shared components never construct their own formatters.
enum SXFormatters {
    /// Grouped count, e.g. "6,801" in English — delegates to
    /// `CatalogCountFormatter.string`.
    static func groupedCount(_ value: Int) -> String {
        CatalogCountFormatter.string(value)
    }

    /// Duration from seconds via the localized h/m formats
    /// (`DetailFormatting.runtimeFromSeconds`); falls back to
    /// the m:ss / h:mm:ss clock form for sub-minute values
    /// the h/m formats do not cover. Nil only for nil input.
    static func duration(seconds: Int?) -> String? {
        guard let seconds else { return nil }
        if let runtime = DetailFormatting.runtimeFromSeconds(seconds) {
            return runtime
        }
        return DetailFormatting.formatMs(max(seconds, 0) * 1000)
    }

    /// Abbreviated date in the app locale, e.g. "Nov 22, 2026".
    static func abbreviatedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppTheme.appLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// Abbreviated date + shortened time in the app locale.
    static func abbreviatedDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppTheme.appLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
