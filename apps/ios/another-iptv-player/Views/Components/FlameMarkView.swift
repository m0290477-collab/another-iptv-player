import SwiftUI

// MARK: - Flame mark (build 95, gate W2)
//
// The reusable in-app animated flame mark — the in-app sibling of
// the owner's glossy flame app icon (flame.fill-style glyph,
// teardrop hole, no ring, full-bleed black). The ICON ASSETS are
// byte-locked and untouched; this view only renders the same
// glyph's spirit inside the app, in the fixed Design-4 brand
// gradient (#FF4A1F → #FF7A18, `AppTheme.brandGradient`) over
// whatever near-black surface the caller places it on.
//
// It consolidates the breathing the splash used to hand-roll
// (build 94: one glowPulse driver carrying flame + ring scale,
// shadow-radius and glow-opacity breathing) into ONE component
// with ONE phase driver, so every surface that shows the mark
// breathes identically and cheaply:
//
// Layers (back → front), all phase-driven by the single
// `breathing` Bool — transform / opacity / shadow only, no
// `.blur` anywhere, no TimelineView, no per-frame state, so the
// compositor carries the whole loop:
//   1. Halo — a radial-gradient disc (accent → clear) behind the
//      glyph; its opacity and scale breathe.
//   2. Glow silhouette — the flame glyph once more, slightly
//      larger, in flat accentStart at low opacity: an edge glow
//      without a blur pass.
//   3. Ring (OPTIONAL, `showRing`) — the splash/gate lockup's
//      thin brand-gradient circle; off by default so the bare
//      mark matches the icon (no ring).
//   4. Main flame — `flame.fill` in the brand gradient, with a
//      single shadow whose opacity AND radius breathe.
//   5. Core highlight — a smaller flame in a white → accentEnd
//      gradient, low opacity, sitting low in the glyph: the
//      glossy inner core / teardrop read of the icon.
//
// Timing: ONE ambient cycle — `Motion.flameBreath`
// (easeInOut 3 s, repeatForever autoreverses = a 6 s full
// breath, first peak at 3 s), driving a 1.00 → 1.04 scale pulse
// (× intensity), halo opacity ~0.32 → 0.50 (× intensity) and the
// flame shadow radius ~0.10 → 0.16 × size. No spring and no
// overshoot on the ambient cycle; ignition (where a caller has
// one, e.g. the splash) stays the CALLER's one-shot spring on a
// separate outer modifier, so the two never fight over one
// property. `isIgnited == false` renders the pre-ignition flash
// state (brighter, wider glow) so a caller's ignition reads as
// the glow settling into the breath.
//
// Motion discipline: the loop starts ONLY when
// `EffectsGate.allowsHeavyEffects` passes (system Reduce Motion,
// the Q21 reduce-effects flag, motion intensity off). Otherwise
// — and the moment Reduce Motion turns on — the mark SETTLES:
// static scale, mid-level steady halo, one steady soft shadow.
// No timers are ever involved, so there is nothing to pause
// beyond not starting (or stopping) the one animation.

struct FlameMarkView: View {
    /// Overall size of the mark's frame: the ring (when shown)
    /// and the halo are sized from it; the glyph itself renders
    /// at half of it (128 → the splash's 64 pt flame).
    var size: CGFloat = 64
    /// 0…1 — scales the glow strength and the pulse amplitude.
    /// 1 is the full splash-strength breath; lower values give a
    /// quieter mark for smaller / secondary placements.
    var intensity: Double = 1
    /// The lockup ring (splash / gate header treatment). Off by
    /// default: the bare mark matches the app icon, which has
    /// no ring.
    var showRing: Bool = false
    /// Ignition flash state for callers with a one-shot ignition
    /// (the splash): while false the glow renders at flash
    /// strength; once true it settles into the breathing range.
    var isIgnited: Bool = true

    /// The ONE ambient phase driver (see the header).
    @State private var breathing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var clampedIntensity: Double {
        min(max(intensity, 0), 1)
    }

    /// The ambient loop may run only while the effects gate is
    /// open — Reduce Motion (system or toggled mid-display),
    /// Q21 and motion-off all settle the mark instead.
    private var animates: Bool {
        EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    /// Halo opacity: breathes low → high while animating, holds
    /// the steady mid value when settled, and sits at flash
    /// strength before ignition.
    private var haloOpacity: Double {
        guard isIgnited else { return 0.65 * clampedIntensity }
        guard animates else { return 0.40 * clampedIntensity }
        return (breathing ? 0.50 : 0.32) * clampedIntensity
    }

    /// Main-flame shadow: opacity and radius breathe together
    /// (the build-94 splash behaviour, now owned here).
    private var flameShadowOpacity: Double {
        guard isIgnited else { return 0.95 }
        guard animates else { return 0.52 * clampedIntensity }
        return (breathing ? 0.62 : 0.45) * clampedIntensity
    }

    private var flameShadowRadius: CGFloat {
        guard isIgnited else { return size * 0.23 }
        guard animates else { return size * 0.13 }
        return size * (breathing ? 0.16 : 0.10)
    }

    private var ringShadowOpacity: Double {
        guard isIgnited else { return 0.8 }
        guard animates else { return 0.45 * clampedIntensity }
        return (breathing ? 0.55 : 0.35) * clampedIntensity
    }

    private var ringShadowRadius: CGFloat {
        guard isIgnited else { return size * 0.19 }
        guard animates else { return size * 0.11 }
        return size * (breathing ? 0.13 : 0.09)
    }

    var body: some View {
        ZStack {
            // 1. Halo — radial gradient disc, no blur.
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            AppTheme.accentStart.opacity(0.55),
                            AppTheme.accentEnd.opacity(0.18),
                            .clear
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: size * 0.8
                    )
                )
                .frame(width: size * 1.6, height: size * 1.6)
                .opacity(haloOpacity)
                .scaleEffect(breathing && animates ? 1.06 : 0.97)

            // 2. Glow silhouette — a flat, slightly larger flame
            // behind the main glyph (edge glow without blur).
            Image(systemName: "flame.fill")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(AppTheme.accentStart.opacity(0.30 * clampedIntensity))
                .scaleEffect(1.08)

            // 3. Optional lockup ring (splash treatment).
            if showRing {
                Circle()
                    .stroke(AppTheme.brandGradient, lineWidth: max(1.5, size * 0.02))
                    .frame(width: size, height: size)
                    .shadow(
                        color: AppTheme.accentStart.opacity(ringShadowOpacity),
                        radius: ringShadowRadius
                    )
            }

            // 4. Main flame — brand gradient, one breathing shadow.
            Image(systemName: "flame.fill")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(AppTheme.brandGradient)
                .shadow(
                    color: AppTheme.accentStart.opacity(flameShadowOpacity),
                    radius: flameShadowRadius, x: 0, y: size * 0.06
                )

            // 5. Core highlight — the glossy inner core, low in
            // the glyph; its opacity breathes a step behind the
            // halo (same driver, inverted read) for depth.
            Image(systemName: "flame.fill")
                .font(.system(size: size * 0.30, weight: .bold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.white.opacity(0.9), AppTheme.accentEnd],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .offset(y: size * 0.085)
                .opacity((breathing && animates ? 0.34 : 0.50) * clampedIntensity)
        }
        .frame(width: size, height: size)
        // The whole mark breathes as one: 1.00 → 1.04 × intensity.
        .scaleEffect(breathing && animates ? 1 + 0.04 * clampedIntensity : 1)
        // Purely decorative — callers own the accessibility label
        // of the lockup they place the mark in (as the splash does).
        .accessibilityHidden(true)
        .onAppear {
            startBreathingIfAllowed()
        }
        .onChange(of: reduceMotion) { _, _ in
            // Reduce Motion turned on mid-display: settle at
            // once (no animation) instead of finishing the cycle.
            // Turned off again: resume the breath.
            if animates {
                startBreathingIfAllowed()
            } else {
                breathing = false
            }
        }
    }

    /// Starts the single ambient loop, or leaves the mark settled
    /// when the effects gate is closed.
    private func startBreathingIfAllowed() {
        guard animates, !breathing else { return }
        withAnimation(Motion.flameBreath.repeatForever(autoreverses: true)) {
            breathing = true
        }
    }
}

#Preview {
    ZStack {
        AppTheme.background.ignoresSafeArea()
        VStack(spacing: 32) {
            FlameMarkView(size: 128, showRing: true)
            FlameMarkView(size: 64)
            FlameMarkView(size: 40, intensity: 0.5)
        }
    }
    .preferredColorScheme(.dark)
}
