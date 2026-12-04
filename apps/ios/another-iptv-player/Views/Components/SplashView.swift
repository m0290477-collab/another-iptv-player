import SwiftUI

// MARK: - Branded splash (build 61, D2)
//
// The in-app splash shown at cold start: the Design-4 brand lockup
// (flame mark + Super X wordmark) on the charcoal background, with a
// subtle one-shot fade-in. It is NOT a timed splash — ContentView
// keeps it up only until the first content decision is ready (the
// playlists query has answered), then it cross-fades out and the
// gate or the auto-loaded dashboard takes over. No artificial delay
// anywhere: a fast cold start may show it for a single frame.
//
// The system UILaunchScreen configuration is untouched — this view
// covers the gap between the system launch screen and the first
// real content, in the app's own design language.

struct SplashView: View {
    /// Build 90: the entrance plays ONCE per process. AppRootView
    /// rebuilds the whole hierarchy on a language change (see
    /// ContentView), which hands this view fresh @State while
    /// ContentView's static launch clock has long elapsed — the
    /// rebuilt splash dismisses within a beat, but without this
    /// guard it REPLAYED the ignition from a 0.55-scale spark and
    /// snapped the collage back to scale 1.0 for that beat. When
    /// the entrance already played, every animated state starts
    /// at its settled value and onAppear starts nothing.
    private static var entrancePlayed = false

    @State private var shown = SplashView.entrancePlayed
    /// X1 (B7): the one-shot ignition — the flame scales up from a
    /// spark with a bright flash, ~0.8 s total, once per cold start.
    @State private var ignited = SplashView.entrancePlayed
    /// Build 87 (per-surface motion): the collage's very slow
    /// Ken Burns push-in (one settle, never a loop) —
    /// effects-gated.
    /// Build 95 (gate W2): the flame's breathing glow moved
    /// INTO `FlameMarkView` (build 94's single glowPulse driver
    /// — flame + ring scale pulse, shadow-radius breathing and
    /// glow opacity on one slow ease-in-out cycle — is now that
    /// component's own phase driver, `Motion.flameBreath`).
    /// This view keeps only the collage settle and the one-shot
    /// ignition below.
    @State private var kenBurns = SplashView.entrancePlayed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// X1 guards: ignition is a heavy effect — skipped entirely
    /// (flame renders at rest) under Reduce Motion / Q21 / motion-off.
    private var ignitionAllowed: Bool {
        EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    var body: some View {
        ZStack {
            // Build 87 (owner-picked gate design 2, 'cinematic'):
            // the bundled poster/stadium collage under a smooth
            // black gradient — ONE local asset, no network, so
            // the splash renders instantly on cold launch. The
            // lockup, ignition and hand-off behavior are
            // unchanged; only the presentation was replaced.
            Image("GateCollage")
                .resizable()
                .scaledToFill()
                .scaleEffect(kenBurns ? 1.07 : 1.0)
                .offset(y: kenBurns ? -8 : 0)
                .ignoresSafeArea()
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.62), location: 0),
                    .init(color: .black.opacity(0.30), location: 0.45),
                    .init(color: .black.opacity(0.78), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            // Build 95 (beauty): one static warm glow pooled
            // behind the lockup — the collage stays the picture,
            // the brand mark gets its halo. Static gradient only;
            // the ignition/breathing animation is untouched.
            RadialGradient(
                colors: [AppTheme.accentStart.opacity(0.16), Color.clear],
                center: .center, startRadius: 12, endRadius: 280
            )
            .ignoresSafeArea()

            // Build 88 (gate max): very subtle floating embers
            // over the collage — a dozen tiny dots drifting
            // slowly upward, as in the approved mockup. Pure
            // decoration: rendered ONLY while the effects gate
            // allows heavy effects (stilled entirely by Reduce
            // Motion / Q21), and never hit-tested, so the
            // tap-to-skip gesture below is untouched.
            if EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) {
                GateEmberParticles()
                    .ignoresSafeArea()
            }

            VStack(spacing: AppTheme.spacing12) {
                // The Design-4 flame mark in the fixed brand
                // gradient (same treatment as the gate header).
                // X1: ignition — spark → full flame with a glow
                // flash; tap anywhere skips to the rest state.
                // Build 88 (gate max): the mockup's glowing ring
                // encircles the flame — a thin brand-gradient
                // circle whose glow breathes on the SAME pulse
                // driver as the flame's shadow, so the lockup
                // breathes as one (build 95: that driver lives
                // inside FlameMarkView and never starts when the
                // effects gate is closed). Ignition scale/opacity
                // sit on the outer modifier so ring and flame
                // ignite together.
                // Build 95 (gate W2): the mark IS FlameMarkView
                // now — same lockup as build 94 (ring shown, 128
                // frame / 64 flame, build-94 breathing ranges:
                // ring shadow 12→17, flame shadow 13→20 around
                // the old fixed 14/16, 1.00→1.04 scale pulse),
                // with the breathing owned by the component's
                // own single phase driver. `isIgnited` carries
                // the flash state in, so pre-ignition the glow
                // renders at flash strength exactly as before.
                // The ignition scale stays on the OUTER modifier
                // here, so the one-shot spring and the ambient
                // ease-in-out loop never fight over one property;
                // the loop reaches its first peak at 3 s, well
                // after the ~0.8 s ignition settles.
                // Transform + shadow only — no layout cost.
                FlameMarkView(size: 128, showRing: true, isIgnited: ignited)
                    .scaleEffect(ignitionAllowed && !ignited ? 0.55 : 1)
                    .opacity(ignitionAllowed && !ignited ? 0.6 : 1)

                // Wordmark: "Super" white, the X in the brand
                // gradient — the mockup's flame-treated X.
                // Build 61 fixer (Z11): this release presents as
                // "Super X Pro Max" — DISPLAY string only (bundle
                // ID / CFBundleDisplayName / product name untouched);
                // the size steps down so the longer lockup fits.
                HStack(spacing: 4) {
                    Text("Super")
                        .foregroundStyle(.white)
                    Text("X")
                        .foregroundStyle(AppTheme.brandGradient)
                    Text("Pro Max")
                        .foregroundStyle(.white)
                }
                .font(.system(size: 34, weight: .black))
                .tracking(-0.5)
                // Build 95 (TYPO): the wordmark scales to fit
                // before it may ellipsis, on every screen size.
                .lineLimit(1)
                .minimumScaleFactor(0.8)

                // Build 87 (design 2): the cinematic tagline
                // replaces the functional subtitle on the splash.
                Text(L("gate.tagline"))
                    .font(.subheadline.weight(.semibold))
                    .tracking(0.3)
                    .foregroundColor(.white.opacity(0.88))
            }
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.96)
        }
        // Build 96 (cross-cutting F21): the brand name alone told
        // VoiceOver users nothing about the state — append the
        // existing localized loading string (composition of two
        // existing keys, no new translation needed).
        .accessibilityLabel(L("splash.accessibility_label") + ", " + L("common.loading"))
        // X1: tap to skip the ignition (the splash itself still
        // hands off the moment content is ready — ContentView owns
        // dismissal; this only settles the flame to its rest state).
        .onTapGesture {
            withAnimation(Motion.animate(.easeOut(duration: 0.2))) {
                ignited = true
                shown = true
            }
        }
        .onAppear {
            // Build 90: a rebuilt splash (language change) starts
            // settled — no entrance replays, nothing restarts.
            guard !Self.entrancePlayed else { return }
            Self.entrancePlayed = true
            // Subtle fade-in, one shot; instant under Reduce Motion
            // (Motion.animate collapses to nil there). Build 95
            // (PRO): the ease rides the shared contentIn token
            // (0.28 s ease-out) so the splash entrance matches the
            // app's other content entrances instead of its own
            // one-off duration.
            withAnimation(Motion.animate(Motion.contentIn)) {
                shown = true
            }
            // X1 ignition: one spring to full flame over ~0.8 s
            // (build 95: the named `Motion.flameIgnition` token,
            // same response / damping as the inline spring).
            if ignitionAllowed {
                withAnimation(Motion.flameIgnition) {
                    ignited = true
                }
            } else {
                ignited = true
            }
            // Build 87: the Ken Burns settle (one slow push-in
            // over the splash's whole stay — the view itself is
            // animated, the bundled asset is untouched), still
            // entirely under the effects gate / Reduce Motion.
            // Build 95 (gate W2): the flame's breathing glow is
            // no longer driven from here — FlameMarkView starts
            // its own `Motion.flameBreath` loop on appear under
            // the same gate (same 3 s ease-in-out leg, 6 s full
            // breath, no spring, no overshoot).
            if EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) {
                withAnimation(.easeOut(duration: 18)) {
                    kenBurns = true
                }
            }
        }
    }
}

#Preview {
    SplashView()
        .preferredColorScheme(.dark)
}

// MARK: - Build 88 gate embers

/// One ember: a tiny dot that drifts slowly upward and
/// fades, on its own duration/delay, looping forever.
/// Transform + opacity only, animated by the compositor —
/// no timers, no per-frame state.
private struct GateEmberDot: View {
    let xFraction: CGFloat
    let yFraction: CGFloat
    let size: CGFloat
    let drift: CGFloat
    let duration: Double
    let delay: Double

    @State private var floated = false

    var body: some View {
        GeometryReader { proxy in
            Circle()
                .fill(AppTheme.accentStart.opacity(floated ? 0.08 : 0.5))
                .frame(width: size, height: size)
                .position(
                    x: xFraction * proxy.size.width,
                    y: yFraction * proxy.size.height - (floated ? drift : 0)
                )
        }
        .onAppear {
            withAnimation(.easeInOut(duration: duration).delay(delay).repeatForever(autoreverses: true)) {
                floated = true
            }
        }
    }
}

/// The ember field: a fixed, seeded scatter of dots over
/// the gate collage (deterministic layout — the same sky
/// on every launch, no random churn). Rendered only while
/// the effects gate allows heavy effects (see SplashView).
private struct GateEmberParticles: View {
    private struct EmberSpec {
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let drift: CGFloat
        let duration: Double
        let delay: Double
    }

    private static let embers: [EmberSpec] = [
        EmberSpec(x: 0.08, y: 0.78, size: 3.0, drift: 80, duration: 7.5, delay: 0.0),
        EmberSpec(x: 0.16, y: 0.62, size: 2.2, drift: 60, duration: 6.0, delay: 1.2),
        EmberSpec(x: 0.24, y: 0.85, size: 4.0, drift: 90, duration: 8.5, delay: 0.6),
        EmberSpec(x: 0.33, y: 0.70, size: 2.6, drift: 65, duration: 6.8, delay: 2.0),
        EmberSpec(x: 0.42, y: 0.90, size: 3.4, drift: 75, duration: 7.8, delay: 0.3),
        EmberSpec(x: 0.50, y: 0.66, size: 2.0, drift: 55, duration: 5.6, delay: 1.6),
        EmberSpec(x: 0.58, y: 0.82, size: 3.8, drift: 85, duration: 8.2, delay: 0.9),
        EmberSpec(x: 0.66, y: 0.74, size: 2.4, drift: 60, duration: 6.4, delay: 2.4),
        EmberSpec(x: 0.74, y: 0.88, size: 3.2, drift: 70, duration: 7.2, delay: 0.5),
        EmberSpec(x: 0.82, y: 0.64, size: 2.2, drift: 58, duration: 6.1, delay: 1.9),
        EmberSpec(x: 0.90, y: 0.80, size: 3.6, drift: 88, duration: 8.8, delay: 1.1),
        EmberSpec(x: 0.95, y: 0.70, size: 2.6, drift: 66, duration: 6.9, delay: 2.8),
    ]

    var body: some View {
        ZStack {
            ForEach(Array(Self.embers.enumerated()), id: \.offset) { _, ember in
                GateEmberDot(
                    xFraction: ember.x, yFraction: ember.y, size: ember.size,
                    drift: ember.drift, duration: ember.duration, delay: ember.delay
                )
            }
        }
        .allowsHitTesting(false)
    }
}
