import SwiftUI
import UIKit

// MARK: - Motion (Rounds 14/15, B12 + C5 + C12)
//
// The ONE motion helper for the whole app. Transform/opacity only — no
// blur stacks, no repeating timers except where a spec item explicitly
// asks for a pulse. The user's intensity choice (Settings, C5) is read
// from UserDefaults key "motion.intensity" ("full" / "reduced" / "off",
// default "full"); the system Reduce Motion setting always wins and
// forces the effective intensity to at most .reduced, and per B12
// Reduce Motion collapses animations to instant (nil).

enum MotionIntensity {
    case full, reduced, off
}

enum Motion {
    /// UserDefaults key written by the Settings motion picker (C5).
    static let intensityKey = "motion.intensity"

    static var intensity: MotionIntensity {
        let stored: MotionIntensity
        switch UserDefaults.standard.string(forKey: intensityKey) {
        case "reduced": stored = .reduced
        case "off": stored = .off
        default: stored = .full
        }
        // System Reduce Motion forces at most .reduced.
        if UIAccessibility.isReduceMotionEnabled, stored == .full {
            return .reduced
        }
        return stored
    }

    /// Returns the animation to run, or nil when the change must be
    /// instant: intensity .off, or system Reduce Motion (B12: Reduce
    /// Motion collapses to instant — short fades included).
    static func animate(_ base: Animation) -> Animation? {
        if intensity == .off { return nil }
        if UIAccessibility.isReduceMotionEnabled { return nil }
        return base
    }

    /// Tab switch (B12): fade 0.28 s. The directional 6 pt slide is
    /// applied by the dashboards alongside this animation. Instant
    /// (zero-duration) when motion is off or Reduce Motion is on.
    static var tabFade: Animation {
        animate(.easeInOut(duration: 0.28)) ?? .linear(duration: 0)
    }

    /// Shelf entrance spring (B12): response 0.55, damping 0.85.
    static var shelfSpring: Animation {
        .spring(response: 0.55, dampingFraction: 0.85)
    }

    /// Card/hero press spring (B12: hero buttons scale 0.92, cards 0.94).
    static var pressSpring: Animation {
        // shahid-style: a calmer, less bouncy press (damping 0.85).
        .spring(response: 0.30, dampingFraction: 0.85)
    }

    /// shahid-style: THE transition spring of the restyle — response
    /// 0.45, damping 0.85 (hero swaps, top-bar solidify, pill
    /// selection, card entrances). Call sites route it through
    /// `animate(_:)` so Reduce Motion / motion-off collapse it.
    static var shahidSpring: Animation {
        .spring(response: 0.45, dampingFraction: 0.85)
    }

    // Build 81 (item 8): the app-wide motion pass — the owner:
    // "the app feels dead; anything dull, switch it on", section
    // by section, button by button. Two tokens join the set;
    // every application routes through `animate(_:)` / the
    // EffectsGate like the rest of this file, so Reduce Motion
    // and the intensity setting still them all.

    /// Chip selection swap (category chips, filter pills): the
    /// fill/foreground change springs instead of snapping.
    static var chipSwap: Animation {
        .spring(response: 0.32, dampingFraction: 0.85)
    }

    /// Content entrance / tab-content swap: a short ease-out —
    /// opacity and small layout changes only, never a slide show.
    static var contentIn: Animation {
        .easeOut(duration: 0.28)
    }

    // Build 87 (item 15, owner: "سوي تاثيرات هواي" — lots of
    // effects): three more tokens join the set. Same discipline
    // as every token above — transform/opacity only, routed
    // through `animate(_:)` at the call site or the EffectsGate
    // in the modifier, so Reduce Motion / intensity still them
    // all, and nothing here ever runs over playback (these are
    // browse-surface entrances and swaps only).

    /// Card entrance spring: a touch livelier than the shelf
    /// spring — cards settle with a small overshoot. Used by
    /// `CardEntranceModifier` (scale 0.96→1 + fade + 8 pt rise).
    static var cardPop: Animation {
        .spring(response: 0.45, dampingFraction: 0.85)
    }

    /// Hero swap: the picked design-4 hero crossfades + settles
    /// its card when the featured item changes (auto-advance or
    /// swipe landing) — a slow, calm ease, never a slide show.
    static var heroSwap: Animation {
        // shahid-style: the hero swap rides the restyle spring.
        .spring(response: 0.45, dampingFraction: 0.85)
    }

    /// Live-state swap (score/state changes on the live wall and
    /// calendar): a quick, quiet ease so refreshed rows update
    /// without a hard cut.
    static var liveSwap: Animation {
        .easeInOut(duration: 0.22)
    }

    // Build 95 (FX-Sports): one token joins the set for the
    // sports surfaces. Same discipline as every token above —
    // routed through `animate(_:)` at the call site, so Reduce
    // Motion / intensity still it.

    /// Tab indicator spring: an animated tab underline/pill
    /// glides between tabs instead of jumping — response 0.38,
    /// damping 0.82 (a calm settle, no bounce past the target).
    static var tabIndicator: Animation {
        .spring(response: 0.38, dampingFraction: 0.82)
    }

    // Build 95 (gate W2): the flame mark's curves — ADDITIVE
    // tokens for `FlameMarkView` (and the splash ignition it now
    // hosts). Same discipline as every token above: transform /
    // opacity / shadow only, and every application routes
    // through the EffectsGate, so Reduce Motion / Q21 / motion
    // intensity still the mark entirely (it renders settled).

    /// Flame breath: ONE leg of the ambient cycle — a slow
    /// 3 s ease-in-out; callers add
    /// `.repeatForever(autoreverses: true)` for the 6 s full
    /// breath (the build-94 splash pulse, now a named token).
    /// No spring, no overshoot on an ambient loop.
    static var flameBreath: Animation {
        .easeInOut(duration: 3)
    }

    /// Flame ignition: the one-shot spark → full-flame spring
    /// (~0.8 s, a single soft overshoot) a caller plays ONCE on
    /// its own outer modifier — never combined with the ambient
    /// breath on the same property.
    static var flameIgnition: Animation {
        .spring(response: 0.8, dampingFraction: 0.62)
    }

    /// Flame settle: the short ease-out a caller uses to bring
    /// the mark to its rest state instantly-ish (tap-to-skip an
    /// ignition, or a state change that ends a flash).
    static var flameSettle: Animation {
        .easeOut(duration: 0.45)
    }

    // Build 95 (FX-APP W1, kept at merge): the browse-row swap
    // token. (Its sibling `logoBreath` died with
    // `AnimatedLogoMark` — the merge keeps ONE breathing flame,
    // GATE's `FlameMarkView` on `flameBreath` above.)

    /// Row content swap (browse surfaces): row content replaces
    /// in place with a short, quiet ease instead of a hard cut.
    static var rowSwap: Animation { .easeInOut(duration: 0.25) }

    // MARK: Build 95 — Harmony motion feel (H6, BEAUTY — kept at merge)
    //
    // One premium curve family: a custom ease-out cubic (fast
    // start, long soft landing) for entrances and scrims,
    // ease-in-out for swaps, springs ONLY for presses and
    // chip/card settles. Durations form one ladder — 0.18 micro /
    // 0.22 swap / 0.28 content / 0.35 overlay / 0.45 hero. All
    // tokens still route through `animate(_:)` at the call site
    // (Reduce Motion / intensity still collapse them).
    /// The shared premium ease-out curve (entrances, fades).
    static var premiumEaseOut: Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.35)
    }
    /// Same curve at content duration — the default content fade.
    static var premiumContentIn: Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.28)
    }
    /// Scrim / overlay fade (hero text, top chrome over art).
    static var scrimFade: Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.35)
    }
    /// Sheet / overlay presentation settle.
    static var sheetIn: Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.38)
    }
    /// Micro feedback (badge appear, count change): shortest rung.
    static var microFade: Animation {
        .easeOut(duration: 0.18)
    }
    /// Sheet / app-state cross-fade (PRO, restored at merge — its
    /// ContentView call sites auto-merged): the calm ease used
    /// when one full-screen state replaces another (gate states,
    /// lock, storage recovery). Route through `animate(_:)`.
    static var sheetSwap: Animation {
        .easeInOut(duration: 0.3)
    }
    /// Duration ladder (seconds) — the only durations new code uses.
    enum Duration {
        static let micro: Double = 0.18
        static let swap: Double = 0.22
        static let content: Double = 0.28
        static let overlay: Double = 0.35
        static let hero: Double = 0.45
    }
}

// MARK: - Haptics (B12 map)

/// Light selection on tab change, success on favorite / refresh
/// completion, error on the failure surface. Suppressed entirely when
/// the user's motion intensity is .off.
enum Haptics {
    static func selection() {
        guard Motion.intensity != .off else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func success() {
        guard Motion.intensity != .off else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    static func error() {
        guard Motion.intensity != .off else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    /// Build 95 (PRO): warning counterpart of `success()`/`error()`
    /// for caution surfaces (expiry, failed retry). Same gate:
    /// suppressed entirely when motion intensity is .off.
    static func warning() {
        guard Motion.intensity != .off else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    /// Build 95 (PRO): light impact for primary-button confirms
    /// (Connect, Unlock, Try Again on app-state screens). Same
    /// intensity gate as the rest of the enum.
    static func impact() {
        guard Motion.intensity != .off else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

// MARK: - Shelf entrance (B12 amplitude, replayable)

/// Shelf entrance with the B12 amplitude: rise 28 pt, `Motion.shelfSpring`,
/// stagger 0.06 s per index. Build 98 (A1): the entrance runs ONCE per
/// view lifetime — the build-95 LIGHT replay on `replayToken` change is
/// removed (see the onChange below). Transform and opacity only.
/// Indices ≥ 12 render already-shown so recycled cells deep in a long
/// shelf never replay a wave while scrolling.
struct ShelfEntranceModifier: ViewModifier {
    let index: Int
    let replayToken: Int
    @State private var shown = false
    @State private var rise: CGFloat = 28
    @State private var lastToken: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Build 61 fixer (X3→Q21): the staggered entrance now reads the
    // SAME EffectsGate as every other B7 effect — Reduce Motion +
    // `appearance.reduceEffects` (Q21) + motion intensity. Before,
    // this modifier read Motion/Reduce-Motion only, so entrances
    // still animated under Q21 (critic F-5).
    private var animates: Bool {
        index < 12 && EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : rise)
            .onAppear {
                if lastToken == nil { lastToken = replayToken }
                guard animates, !shown else { shown = true; return }
                withAnimation(Motion.shelfSpring.delay(Double(min(index, 8)) * 0.06)) {
                    shown = true
                }
            }
            .onChange(of: replayToken) { _, newToken in
                // Build 98 (A1): the tab-return REPLAY is removed.
                // The build-95 light replay re-armed this entrance
                // on every tab appearance, so every tab switch
                // composited a transparent, offset copy of each
                // shelf over the arriving screen — the owner's
                // build-97 recordings read it as hanging/ghosting
                // on every switch. Entrances now run ONCE per view
                // lifetime (the onAppear above); a token change
                // only records the token. The token plumbing stays
                // in place (call sites unchanged) but is inert.
                lastToken = newToken
            }
    }
}

// MARK: - Card entrance (build 87, item 15)

/// One-shot card entrance: a card fades in with a small rise
/// and a 0.96→1 settle (`Motion.cardPop`), staggered by at most
/// 8 × 0.05 s. Same discipline as the section entrance:
/// transform/opacity only, no timers, no blur, fully stilled by
/// the EffectsGate — with Reduce Motion / reduced effects /
/// motion off, the card renders already-shown. Indices ≥ 10
/// render already-shown so recycled cells deep in a long list
/// never replay a wave while scrolling. Apply to CARDS and
/// section blocks, not to rows the system transitions itself.
struct CardEntranceModifier: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool {
        index < 10 && EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.96)
            .offset(y: shown ? 0 : 8)
            .onAppear {
                if shown { return }
                guard animates else { shown = true; return }
                withAnimation(Motion.cardPop.delay(Double(min(index, 8)) * 0.05)) {
                    shown = true
                }
            }
    }
}

// MARK: - Section entrance (build 81, item 8)

/// One-shot section entrance: a section fades in with a small
/// rise the FIRST time its view appears, then never again for
/// that view instance. Same discipline as the shelf entrances:
/// transform/opacity only, no timers, no blur, and fully stilled
/// by the EffectsGate (Reduce Motion, the Q21 reduce-effects
/// setting, motion intensity) — with any of those on, the section
/// renders already-shown. Apply to section containers and cards,
/// NOT to individual rows inside long Lists (the system owns
/// those transitions).
struct SectionAppearModifier: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 12)
            .onAppear {
                if shown { return }
                guard EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) else {
                    shown = true
                    return
                }
                withAnimation(Motion.animate(Motion.contentIn) ?? .linear(duration: 0)) {
                    shown = true
                }
            }
    }
}

// MARK: - Sports motion kit (Build 95, FX-Sports)
//
// One home per sports effect — no duplicates elsewhere:
// - `livePulse()` — LIVE badges: the halo ring around the live dot.
// - `scoreFlash(trigger:)` — score headers and match rows: one
//   accent flash per score/state change.
// - `chipSettle(index:)` — form chips (W/D/L) in team/match rows.
// - `headerParallax(strength:)` — league headers and page headers
//   at the top of a scroll view.
// - `rowHighlight(active:)` — standings rows and followed-team
//   rows: the accent wash for the followed/focus team.
// - `Motion.tabIndicator` — animated tab underlines/pills on the
//   sports tab bars.
// Same discipline as the rest of this file: transform/opacity
// only, no blur, no timers (the pulse is a view-lifetime
// repeatForever started/stopped with the view itself), and
// everything stilled by the EffectsGate / `Motion.animate` —
// with Reduce Motion / reduced effects / motion off, every
// effect below renders its static end state.

// MARK: - Live pulse (Build 95, FX-Sports)

/// Soft halo ring around a LIVE dot: a stroked circle scales
/// 1→1.9 while its opacity fades 0.55→0, repeating on a calm
/// ~1.6 s period ONLY while the view is on screen (started in
/// onAppear, stopped in onDisappear — no Timer). Transform and
/// opacity only. Fully stilled by the EffectsGate: gated off,
/// no ring renders at all and the dot is just a static dot.
/// Belongs on: LIVE badges — apply to the live dot itself.
struct LivePulseModifier: ViewModifier {
    @State private var pulsing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool {
        EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if animates {
                    Circle()
                        .stroke(AppTheme.accent, lineWidth: 1.5)
                        .scaleEffect(pulsing ? 1.9 : 1)
                        .opacity(pulsing ? 0 : 0.55)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                guard animates, !pulsing,
                      let pulse = Motion.animate(
                        .easeOut(duration: 1.6)
                            .repeatForever(autoreverses: false))
                else { return }
                withAnimation(pulse) { pulsing = true }
            }
            .onDisappear {
                // Stops the repeat with the view; a re-appearance
                // restarts it from onAppear.
                pulsing = false
            }
    }
}

// MARK: - Score flash (Build 95, FX-Sports)

/// One-shot accent flash behind the content when `trigger`
/// changes: the accent background spikes to 0.30 opacity, then
/// fades out over ~0.7 s — a quiet "something just changed"
/// signal for a new score/state. One flash per change, never
/// loops, and the first appearance does NOT flash (onChange
/// only). The flash rides `.background`, so it sits behind the
/// content's own drawing without replacing or breaking any
/// background the content itself applies further out. Gated
/// off (EffectsGate), a change renders with no flash at all.
/// Belongs on: score headers and match rows — bind `trigger`
/// to the score/state value whose change should flash.
struct ScoreFlashModifier<Trigger: Hashable>: ViewModifier {
    let trigger: Trigger
    @State private var flashOpacity: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                AppTheme.accent.opacity(flashOpacity)
            }
            .onChange(of: trigger) { _, _ in
                guard EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
                else { return }
                // Spike instantly (no animation on the way up),
                // then one animated fade back to clear.
                flashOpacity = 0.30
                withAnimation(Motion.animate(.easeOut(duration: 0.7))
                              ?? .linear(duration: 0)) {
                    flashOpacity = 0
                }
            }
    }
}

// MARK: - Chip settle (Build 95, FX-Sports)

/// One-shot settle for small chips: scale 0.5→1 + fade on the
/// `Motion.cardPop` spring, staggered 0.045 s per index (delay
/// capped at index 8, exactly like CardEntranceModifier).
/// Transform/opacity only, no timers, fully stilled by the
/// EffectsGate — gated off, chips render already-shown. Indices
/// ≥ 10 render already-shown so recycled cells deep in a list
/// never replay a wave while scrolling.
/// Belongs on: form chips (W/D/L) in team and match rows.
struct ChipSettleModifier: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animates: Bool {
        index < 10 && EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.5)
            .onAppear {
                if shown { return }
                guard animates else { shown = true; return }
                withAnimation(Motion.cardPop.delay(Double(min(index, 8)) * 0.045)) {
                    shown = true
                }
            }
    }
}

extension View {
    /// B12 shelf entrance (rise 28 pt, shelfSpring, stagger 0.06);
    /// bump `replayToken` to replay the light version (tab return).
    func shelfEntrance(index: Int, replayToken: Int = 0) -> some View {
        modifier(ShelfEntranceModifier(index: index, replayToken: replayToken))
    }

    /// Build 81 (item 8): the one-shot section entrance (see
    /// SectionAppearModifier).
    func sectionAppear() -> some View {
        modifier(SectionAppearModifier())
    }

    /// Build 87 (item 15): the one-shot card entrance (see
    /// CardEntranceModifier).
    func cardEntrance(index: Int = 0) -> some View {
        modifier(CardEntranceModifier(index: index))
    }

    /// Build 95 (FX-Sports): the LIVE dot halo pulse (see
    /// LivePulseModifier). Belongs on LIVE badges' dots.
    func livePulse() -> some View {
        modifier(LivePulseModifier())
    }

    /// Build 95 (FX-Sports): the one-shot score/state change
    /// flash (see ScoreFlashModifier). Belongs on score headers
    /// and match rows; `trigger` is the value whose change
    /// should flash.
    func scoreFlash<Trigger: Hashable>(trigger: Trigger) -> some View {
        modifier(ScoreFlashModifier(trigger: trigger))
    }

    /// Build 95 (FX-Sports): the staggered form-chip settle
    /// (see ChipSettleModifier). Belongs on W/D/L form chips.
    func chipSettle(index: Int = 0) -> some View {
        modifier(ChipSettleModifier(index: index))
    }

    /// C9 tracking law: letter tracking applies to Latin brand text
    /// ONLY (e.g. the "Super X" wordmark). NEVER apply tracking — this
    /// helper or `.tracking` directly — to a localized `L(...)` string:
    /// tracking Arabic (or any connected-script) text breaks its letter
    /// joins (the Arabic LIVE-badge defect). This helper exists so the
    /// one legitimate use has a named, auditable home.
    func latinBrandTracking(_ value: CGFloat = 0.6) -> some View {
        tracking(value)
    }
}
