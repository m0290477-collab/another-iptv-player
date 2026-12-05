import SwiftUI

/// Build 61 (B10, L1/L2/L3): the add-playlist staged progress
/// checklist, used by the My Playlists add sheet. (Build 87
/// moved the GATE to its own in-place timeline in
/// PlaylistGateView; the L2 summary view that used to sit
/// below was left with zero call sites and was removed in
/// build 90.)
///
/// L1: every row's state is bound to a REAL importer stage via
/// `PlaylistValidationService`'s stage callbacks — there is no
/// timer and no scripted animation anywhere in this file.
/// L2: the summary shows the playlist name, the REAL expiry
/// (Xtream auth date; for M3U a date row exists ONLY when the
/// summary carries one, which M3U sources never produce here),
/// the REAL imported counts read back from the database, and a
/// "Start Watching" button that lands on Home with the new
/// playlist active (the caller performs the activation).
/// L3: when a non-critical stage failed, the summary says which
/// part failed and offers Retry for that stage only.
/// Free-forever wording (§3.5): the subscription named here is
/// the user's own PROVIDER subscription — the copy says so.
///
/// Build 95 (gate-w3): presentation polish of this card to the
/// gate timeline's standard (build 87/88). The rows now sit on
/// a real timeline rail — a completed stage SETTLES (green
/// check node, dimmed label, "Done"), the current stage is
/// ALIVE (accent-tinted card, "Current" chip, the branded
/// loader, a subtle pulse), upcoming stages stay QUIET (hollow
/// node, secondary label). The header percentage and the foot
/// bar follow the gate's HONESTY rule exactly: a stage counts
/// ONLY when it has actually completed — the importer
/// publishes no intra-stage fraction, so the old bar's
/// "+half a share for the active stage" is GONE. While a stage
/// is active, aliveness is carried by the loader, the pulse
/// and an indeterminate activity bar that signals activity
/// ONLY, never a percentage — a slow load therefore never
/// looks frozen and never claims progress it has not made.
/// Numbers use tabular figures with a numeric-text transition
/// so they tick without width jitter. When every stage is
/// done the card plays ONE brief settle (drawn check, success
/// haptic, soft accent glow) for however long the caller keeps
/// it on screen — the caller's entry behaviour is unchanged.
struct AddPlaylistProgressView: View {
    let stages: [PlaylistValidationService.Stage: PlaylistValidationService.StageState]
    /// Build 65 (style 3 'Card Summary'): the playlist's name
    /// heads the card, as the mockup shows. Optional — the card
    /// renders without it when a caller has no name yet.
    var playlistName: String? = nil
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The active card's subtle pulse driver (the gate's
    /// `importPulse` pattern): started on appear ONLY when the
    /// effects gate allows it, stilled otherwise.
    @State private var pulse = false
    /// The completion settle: flips once when the last stage
    /// lands, driving the card's one-shot scale/glow settle.
    @State private var completionSettled = false

    // Build 63 (owner pick, Style 2 "Bar") → Build 65 (style 3
    // 'Card Summary'): ONE card — playlist name on top, one row
    // per content type (Channels / Movies / Series / Guide)
    // whose state glyph is bound to the REAL importer stage for
    // that type, the current-step label, and the slim
    // red-orange progress bar UNDER the rows, with Cancel.
    // Numbers: the importer publishes real counts ONLY at
    // completion, so mid-load rows carry state, never invented
    // numbers — the real big counts land on the SUMMARY card
    // (below) the moment they exist, exactly as build 63
    // established. Build 95 keeps that law: the only number on
    // this card is the completed-stage percentage, which is
    // derived from stage states alone (see `percentComplete`).

    private var orderedStages: [PlaylistValidationService.Stage] {
        PlaylistValidationService.Stage.allCases.sorted { $0.rawValue < $1.rawValue }
    }

    private func state(of stage: PlaylistValidationService.Stage) -> PlaylistValidationService.StageState {
        stages[stage] ?? .pending
    }

    /// HONEST progress (the gate's rule): a stage contributes
    /// ONLY once it is `.done`. An active stage contributes
    /// NOTHING — the importer publishes no intra-stage
    /// fraction, so any partial credit would be fabricated.
    /// A failed stage is not complete and contributes nothing
    /// either, so the value never jumps backward when a stage
    /// flips active → failed.
    private var completedFraction: Double {
        let total = Double(max(orderedStages.count, 1))
        let done = orderedStages.filter { state(of: $0) == .done }.count
        return min(Double(done) / total, 1)
    }

    /// The header counter: the same honest fraction as an
    /// integer percentage, advancing by stage completion alone.
    private var percentComplete: Int {
        Int((completedFraction * 100).rounded())
    }

    private var allDone: Bool {
        !orderedStages.isEmpty && orderedStages.allSatisfy { state(of: $0) == .done }
    }

    private var hasActiveStage: Bool {
        orderedStages.contains { state(of: $0) == .active }
    }

    /// The stage the label names: the active one, else the
    /// failed one, else the next pending, else the last.
    private var currentStage: PlaylistValidationService.Stage {
        orderedStages.first { state(of: $0) == .active }
            ?? orderedStages.first { state(of: $0) == .failed }
            ?? orderedStages.first { state(of: $0) == .pending }
            ?? orderedStages.last!
    }

    /// One content row of the timeline (build 95): the Movies
    /// and Series rows keep sharing the one real
    /// `.loadingMoviesSeries` stage, exactly as the pipelines
    /// publish it — the timeline invents no separate stage.
    private struct RowSpec {
        let icon: String
        let label: String
        let stage: PlaylistValidationService.Stage
    }

    private var rows: [RowSpec] {
        [
            RowSpec(icon: "tv", label: L("dashboard.live"), stage: .loadingChannels),
            RowSpec(icon: "film", label: L("dashboard.movies"), stage: .loadingMoviesSeries),
            RowSpec(icon: "rectangle.stack", label: L("dashboard.series"), stage: .loadingMoviesSeries),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Card head: the playlist name (the mockup's top
            // line) + the progress title under it, and the
            // honest completed-stage percentage at the edge —
            // tabular figures + numeric-text transition, so a
            // tick never shifts the layout.
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if let playlistName, !playlistName.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(playlistName)
                            .font(.title3.weight(.bold))
                            .lineLimit(1)
                            // Build 95 (TYPO, kept at merge):
                            // scale-to-fit before the name may
                            // ellipsis.
                            .minimumScaleFactor(0.8)
                            .allowsTightening(true)
                    }
                    Text(L("addplaylist.progress.title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text("\(percentComplete)%")
                    .font(.system(size: 26, weight: .black))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(allDone ? AppTheme.statusSuccess : .primary)
                    .animation(Motion.animate(.easeInOut(duration: 0.4)), value: percentComplete)
            }

            // The staged timeline: one row per content type on
            // a connecting rail, bound to its real stage.
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    timelineRow(index: index, row: row)
                }
            }

            // Current step label (connecting / verifying have no
            // content row — they speak here). Once every stage
            // is done the line settles on the drawn check +
            // "Done" instead of naming a stage as if it were
            // still loading.
            HStack(spacing: 8) {
                if allDone {
                    AnimatedCheckView(size: 20)
                } else if state(of: currentStage) == .active {
                    BrandedLoader(size: 20)
                }
                Text(allDone ? L("addplaylist.stage.state.done") : L(currentStage.titleKey))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(state(of: currentStage) == .failed && !allDone ? AppTheme.statusWarning : .primary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(allDone ? L("addplaylist.stage.state.done") : L(currentStage.titleKey))
            .accessibilityValue(accessibilityValue(for: allDone ? .done : state(of: currentStage)))

            // While any stage is active, the indeterminate
            // activity bar keeps the card visibly alive even at
            // 0% — it signals activity ONLY (no fraction is
            // implied), exactly like the gate's active step.
            if hasActiveStage && !allDone {
                StageActivityBar()
            }

            // Slim progress bar UNDER the rows (Style 2's bar,
            // kept — the Card Summary places it at the card's
            // foot). Its width is the completed-stage fraction
            // and nothing else: it moves only when a real stage
            // completes.
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        // Build 95 (W8): the track was AppTheme.surface
                        // on an elevated card — near-invisible. The
                        // overlay-fill token reads as a real track in
                        // both schemes; the fill carries the brand
                        // gradient instead of a flat accent block.
                        .fill(AppTheme.overlayFill(0.14))
                        .frame(height: 5)
                    Capsule()
                        .fill(AppTheme.brandGradient)
                        .frame(width: proxy.size.width * completedFraction, height: 5)
                }
            }
            .frame(height: 5)
            .animation(Motion.animate(.easeInOut(duration: 0.4)), value: completedFraction)

            Button(L("common.cancel")) { onCancel() }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(AppTheme.accent)
                .frame(maxWidth: .infinity)
        }
        .padding(24)
        // shahid-style: the #1C1C1C card with a hairline edge and a
        // neutral shadow (the accent glow is retired).
        .background(AppTheme.elevated.opacity(0.97))
        .cornerRadius(AppTheme.cornerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 20)
        .scaleEffect(completionSettled ? 1 : (allDone ? 0.985 : 1))
        .onAppear {
            // The active card's very subtle pulse — gated like
            // every heavy effect (stilled by Reduce Motion /
            // the Q21 reduce-effects flag / motion off).
            if EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) {
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
            if allDone { settleCompletion() }
        }
        .onChange(of: allDone) { _, done in
            if done { settleCompletion() }
        }
    }

    /// The completion settle: one success haptic + the card's
    /// scale/glow easing into place. Presentation only — the
    /// caller still owns when this card leaves the screen and
    /// the app enters Home.
    private func settleCompletion() {
        guard !completionSettled else { return }
        Haptics.success()
        withAnimation(Motion.animate(.spring(response: 0.45, dampingFraction: 0.8)) ?? .linear(duration: 0)) {
            completionSettled = true
        }
    }

    /// One timeline row: rail node + connector segments on the
    /// leading edge, then the content row. Completed rows
    /// settle (dimmed, "Done"), the active row is tinted and
    /// pulses softly, pending rows stay quiet, a failed row
    /// names its failure.
    private func timelineRow(index: Int, row: RowSpec) -> some View {
        let rowState = state(of: row.stage)
        let isActive = rowState == .active
        // Node centre measured from the row's top edge: the
        // row's vertical padding (7) + half the 24 pt node.
        let nodeCenter: CGFloat = 19
        return HStack(alignment: .top, spacing: 11) {
            // Rail column: the connector runs the row's full
            // height; its colour boundary sits exactly at the
            // node's centre. Accent up to and through the
            // current row, quiet after it.
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(index == 0 ? Color.clear
                              : (state(of: rows[index - 1].stage) == .done || state(of: rows[index - 1].stage) == .active
                                 ? AppTheme.accent : AppTheme.overlayFill(0.12)))
                        .frame(width: 2.5, height: nodeCenter)
                    Rectangle()
                        .fill(index == rows.count - 1 ? Color.clear
                              : (rowState == .done || rowState == .active
                                 ? AppTheme.accent : AppTheme.overlayFill(0.12)))
                        .frame(width: 2.5)
                }
                .frame(minWidth: 2.5, maxWidth: 2.5, maxHeight: .infinity)

                timelineNode(for: rowState)
            }
            .frame(minWidth: 24, maxWidth: 24, maxHeight: .infinity)

            HStack(spacing: 11) {
                Image(systemName: row.icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(rowState == .pending ? .secondary.opacity(0.6) : AppTheme.accent)
                    .frame(width: 22)
                Text(row.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(rowState == .done || rowState == .pending ? .secondary : .primary)
                Spacer(minLength: 8)
                if isActive {
                    Text(L("gate.import.current"))
                        .font(.caption2.weight(.black))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.accent.opacity(0.22), in: Capsule())
                } else if rowState == .done {
                    Text(L("addplaylist.stage.state.done"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.statusSuccess)
                } else if rowState == .failed {
                    Text(L("addplaylist.stage.state.failed"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.statusWarning)
                }
            }
            .padding(.top, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                    .fill(AppTheme.accent.opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                            .strokeBorder(AppTheme.accent.opacity(0.45), lineWidth: 1)
                    )
                    .shadow(color: AppTheme.accent.opacity(pulse ? 0.28 : 0.14), radius: 14)
            }
        }
        .animation(Motion.animate(.easeInOut(duration: 2.4)), value: pulse)
        .animation(Motion.animate(.easeInOut(duration: 0.35)), value: rowState)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.label)
        .accessibilityValue(accessibilityValue(for: rowState))
    }

    /// The rail node for one stage state: a settled green
    /// check when done, the branded loader while active, a
    /// warning mark on failure, a hollow circle while queued.
    /// Keyed by state so a change lands with a small
    /// scale/opacity settle instead of a hard swap (instant
    /// under Reduce Motion, via `Motion.animate`).
    private func timelineNode(for rowState: PlaylistValidationService.StageState) -> some View {
        Group {
            switch rowState {
            case .done:
                ZStack {
                    Circle().fill(AppTheme.statusSuccess)
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(.white)
                }
            case .active:
                BrandedLoader(size: 24)
            case .failed:
                ZStack {
                    Circle().fill(AppTheme.statusWarning.opacity(0.2))
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(AppTheme.statusWarning)
                }
            case .pending:
                Circle()
                    .strokeBorder(AppTheme.overlayFill(0.25), lineWidth: 1.5)
            }
        }
        .frame(width: 24, height: 24)
        .id(rowState)
        .transition(.scale.combined(with: .opacity))
    }

    private func accessibilityValue(for state: PlaylistValidationService.StageState) -> String {
        switch state {
        case .pending: return L("addplaylist.stage.state.pending")
        case .active: return L("addplaylist.stage.state.active")
        case .done: return L("addplaylist.stage.state.done")
        case .failed: return L("addplaylist.stage.state.failed")
        }
    }
}

/// An indeterminate activity bar for the card's active stage:
/// a short accent segment sliding across a quiet track. It
/// signals activity ONLY — the importer publishes no
/// intra-stage fraction, so no percentage is implied. Stilled
/// to a static segment by the effects gate (the gate's
/// `IndeterminateBar` pattern, local to this card).
private struct StageActivityBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var slide = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(AppTheme.overlayFill(0.08))
                    .frame(height: 5)
                Capsule()
                    .fill(AppTheme.accent)
                    .frame(width: proxy.size.width * 0.35, height: 5)
                    .offset(x: slide ? proxy.size.width * 0.65 : 0)
            }
        }
        .frame(height: 5)
        .clipped()
        .accessibilityHidden(true)
        .onAppear {
            if EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion) {
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                    slide = true
                }
            }
        }
    }
}
