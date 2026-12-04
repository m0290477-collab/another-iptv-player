import SwiftUI

// MARK: - Hero poster card (build 87, item 16 — owner-picked design 4)
//
// The immersive carousel card from the owner's picked mockup
// (hero option 4, "carousel peek"): ONE large portrait poster
// card with big rounded corners; the previous/next cards peek
// at the edges scaled down and darker (the carousel applies
// that treatment — this card renders itself at full strength);
// the title sits CENTERED in a glass info panel over the
// poster's lower third, with the rating (one star + number,
// build 88 F7) and meta line under it, and the Play (solid
// accent) + Details (glass) actions as rounded rectangles
// beneath. The centered card carries the accent border +
// glow (build 88, owner-approved "max" mockup); peeks stay
// quiet. Portrait posters are this design's native art.
//
// Build 89 (item 2, owner — "مش صورة كامله، يقص الصور"):
// the art is aspect-FITTED and shown WHOLE. Builds 87/88
// aspect-FILLED it into this 3:4 card, which crops roughly
// a tenth of a 2:3 poster's height (the cut heads and
// titles in the owner's recording) and over half of a wide
// backdrop's width. The fitted picture rests on the card's
// near-black ground — no blurred pillars (the owner
// rejected those in build 81) — and the scrim, glass panel,
// failure-swap chain and title-card fallback are unchanged.
// The same round fixes the recording's mid-swipe ghosting:
// the glass info panel now fades with the card's distance
// from the centre (see panelVisibility), so two panels can
// never overlap mid-transition — only the art travels.
//
// Build 90 (F1, owner recording of build 89): the chain
// picked the BACKDROP first, so an item whose only wide
// art is a 16:9 backdrop fitted it whole into this tall
// card — the picture floated in a middle band over a huge
// pure-black void filling the top third of the card (H1).
// The chain is now POSTER FIRST: the portrait poster (this
// design's native art) renders fitted and whole, exactly
// as build 89 left it. Only when an item has NO poster
// does the wide backdrop render — and then it aspect-
// FILLS the card full-bleed, so no void can appear. A
// load failure swaps to the other art (poster → backdrop,
// backdrop → poster); an item with no working art renders
// CachedImage's designed placeholder (gradient + icon —
// the overlay title is the ONE title in that state,
// build 88 F8) — never a blank slab.
//
// Build 91 (O4, owner's build-90 recordings): the panel
// travel fade's SENSOR changes. Builds 89/90 measured the
// card's centre distance with a background GeometryReader
// feeding @State — that sensor lags on the AUTO-advance
// path (the programmatic scrollPosition animation) and
// resets to "centred" whenever a data refresh re-creates
// a card, so both panels still rendered alive
// mid-transition with titles colliding, and one auto
// change cut with no animation at all. The panel now
// fades on the scroll transition's OWN phase — the same
// signal that scales/darkens the art in HomeView — which
// is derived from the scroll offset on every frame:
// manual swipes and auto-advances move the same offset,
// so ONE mechanism serves both paths, and a re-created
// card gets its true phase immediately (no state to
// reset). The art chain above is untouched.

struct HeroPosterCard: View, Equatable {
    /// Build 95 (speed): equality over the card's VALUE inputs
    /// only (the two action closures are identity-stable
    /// captures of the same entry at the one call site and are
    /// excluded — the standard SwiftUI pattern for views with
    /// callbacks). Home's carousel applies `.equatable()`, so
    /// a Home body re-evaluation that changes nothing about a
    /// given card (a toast flipping, a timer tick moving the
    /// selection between two OTHER cards, a query landing)
    /// skips that card's body — including its CachedImage
    /// subtree — instead of re-running it. The card's own
    /// @State (art-failure flags) still drives its body
    /// normally: state changes are an internal invalidation
    /// source and are not gated by `==`.
    static func == (lhs: HeroPosterCard, rhs: HeroPosterCard) -> Bool {
        lhs.title == rhs.title
            && lhs.backdropURL == rhs.backdropURL
            && lhs.posterURL == rhs.posterURL
            && lhs.ratingText == rhs.ratingText
            && lhs.metaLine == rhs.metaLine
            && lhs.iconName == rhs.iconName
            && lhs.width == rhs.width
            && lhs.showsControls == rhs.showsControls
    }

    let title: String
    let backdropURL: URL?
    let posterURL: URL?
    /// The item's REAL rating, exactly as displayed elsewhere
    /// (normalized 10-scale text); nil when the record has none.
    let ratingText: String?
    /// "Sci-Fi • 2024 • 2h 14m" — only parts the record carries.
    let metaLine: String?
    let iconName: String
    let width: CGFloat
    /// Peek neighbours render art + title only; the actions
    /// belong to the centered card (one control set on screen,
    /// the no-duplication rule the old hero also kept).
    var showsControls: Bool = true
    let onPlay: () -> Void
    let onDetails: () -> Void

    /// Build 82 (item 1) / build 90 (F1): a piece of art that
    /// exists but fails to load swaps to the other one instead
    /// of stranding the card — each URL carries its own flag.
    @State private var posterLoadFailed = false
    @State private var backdropLoadFailed = false
    /// Build 91 (O4): the panel fade curve over the signed
    /// centre distance, in scroll-transition phase units
    /// (0 = centred, ±1 = fully travelled): fully visible
    /// while the card sits (nearly) centered, fading as it
    /// travels, gone well before it rests as a peek
    /// neighbour. During a transition BOTH passing cards
    /// are off-centre, so both panels are faded at the
    /// crossing — two readable panels can never
    /// double-render mid-transition (the owner's recordings
    /// showed the outgoing and incoming titles/buttons
    /// overlapping while the cards crossed). Only the art
    /// travels; the panel belongs to the centered card
    /// alone, which is design 4's own rule (the overlay
    /// lives on the center card; peeks are scaled, darkened
    /// art). The constants approximate build 89's tuned
    /// 15%/65%-of-card-width curve under the phase's own
    /// normalization. Positional, not animated, so Reduce
    /// Motion needs no exception.
    private static func panelVisibility(forPhaseValue value: CGFloat) -> CGFloat {
        let travel = abs(value)
        let fadeStart: CGFloat = 0.15
        let fadeEnd: CGFloat = 0.55
        if travel <= fadeStart { return 1 }
        if travel >= fadeEnd { return 0 }
        return 1 - (travel - fadeStart) / (fadeEnd - fadeStart)
    }

    private var height: CGFloat { width * 4 / 3 }

    /// Build 90 (F1): which piece of art the card renders,
    /// and how. The PORTRAIT poster wins whenever it exists
    /// and has not failed — it is the design's native art and
    /// renders FITTED, whole (build 89). The wide backdrop is
    /// the fallback: with no working poster it renders FILLED
    /// full-bleed, never fitted into a black void (H1). Nil
    /// when neither piece of art is usable — CachedImage then
    /// renders the designed placeholder.
    private enum ArtKind {
        case poster
        case backdrop
    }

    private var activeArt: (url: URL, kind: ArtKind)? {
        if let posterURL, !posterLoadFailed {
            return (posterURL, .poster)
        }
        if let backdropURL, !backdropLoadFailed {
            return (backdropURL, .backdrop)
        }
        return nil
    }

    private var activeArtURL: URL? { activeArt?.url }

    /// Poster art fits whole; backdrop-only art fills the
    /// card edge to edge. (A nil active art renders the
    /// placeholder, where the mode is irrelevant.)
    private var activeContentMode: ContentMode {
        activeArt?.kind == .backdrop ? .fill : .fit
    }

    /// Build 88 (F7): the rating renders ONCE — one gold star
    /// + the number — leading the meta line (the approved
    /// mockup's "4.8 • 2025 • Action/Sci-Fi • 2h 14m"). Build
    /// 87 printed BOTH a five-star row derived from the value
    /// AND the raw number inside the meta line; the owner's
    /// recording showed the duplication on every slide. The
    /// value is the item's real displayed rating text —
    /// nothing is derived or invented: no rating text, no
    /// star, no number.
    @ViewBuilder
    private var ratingMetaRow: some View {
        if ratingText != nil || metaLine != nil {
            HStack(spacing: 4) {
                if let ratingText {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(AppTheme.ratingGold)
                        Text(ratingText)
                            .font(AppTheme.fontMetadata.weight(.bold))
                            .foregroundStyle(.white)
                    }
                }
                if ratingText != nil && metaLine != nil {
                    Text("•")
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.white.opacity(0.6))
                }
                if let metaLine {
                    Text(metaLine)
                        .font(AppTheme.fontMetadata.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .shadow(color: .black.opacity(0.7), radius: 5, y: 1)
        }
    }

    // Build 91 fix round: the Play/Details buttons live in their
    // own properties — inline inside the glass panel's ViewBuilder
    // the combined expression exceeded the type-checker's limit
    // (Codemagic build 91, first attempt).
    var playButton: some View {
        Button {
            Haptics.selection()
            onPlay()
        } label: {
            Label(L("home.play"), systemImage: "play.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(AppTheme.onAccent)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .fill(AppTheme.accent)
                )
                .signatureGlow()
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    var detailsButton: some View {
        Button(action: onDetails) {
            Label(L("home.details"), systemImage: "info.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .fill(Color.white.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                )
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    // Build 91 fix round 2: the whole glass info panel is its own
    // property — inside body the combined expression still
    // exceeded the type-checker's limit (Codemagic build 92).
    var infoPanel: some View {
        // Build 88 (owner-approved Home mockup): the title,
        // rating/meta and actions sit in a GLASS info panel
        // floating over the poster's lower third — a dark
        // material slab with a hairline glass stroke. The
        // panel doubles as the F9 scrim: overlay text over
        // it stays readable even when the poster's own
        // baked-in title sits behind it. The panel carries
        // the same details tap the art carries (it covers
        // the art's tap area now); the buttons above it
        // keep their own actions.
        VStack(spacing: 8) {
            Text(title)
                .font(.title3.weight(.black))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.85), radius: 8, y: 2)
            ratingMetaRow
            if showsControls {
                HStack(spacing: AppTheme.spacingCardGap) {
                    playButton
                    detailsButton
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.45))
            }
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.22), lineWidth: 1)
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .onTapGesture { if showsControls { onDetails() } }
        // Build 91 (O4): the travel fade, driven by the
        // scroll transition's own phase — see the header
        // note. Touch blocking follows the SELECTION
        // instead (the modifier below): the scroll
        // transition's content is a pure visual effect
        // and has no hit-testing member (Codemagic
        // build 93) — only the centered card's panel
        // takes touches, which is the state that
        // matters once a swipe settles.
        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
            content.opacity(Self.panelVisibility(forPhaseValue: phase.value))
        }
        .allowsHitTesting(showsControls)
    }
    var body: some View {
        ZStack(alignment: .bottom) {
            // Art + gradient carry the details tap (the
            // FeaturedSlide pattern — the buttons above keep
            // their own actions, never both).
            ZStack {
                // The near-black ground: visible while art
                // loads, when the title card renders, and —
                // build 89 (item 2) — as the thin side bands
                // around the aspect-fitted portrait poster.
                // Build 90 (F1): a backdrop-only card fills
                // edge to edge, so no ground band shows there.
                RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                    .fill(Color.black)
                CachedImage(
                    url: activeArtURL,
                    width: width,
                    height: height,
                    cornerRadius: AppTheme.heroCornerRadius,
                    // Build 89 (item 2) / build 90 (F1): the
                    // portrait poster FITS — the whole picture
                    // shows, nothing is cut; a backdrop-only
                    // card FILLS full-bleed instead of floating
                    // in a black void (see activeContentMode).
                    contentMode: activeContentMode,
                    iconName: iconName,
                    loadProfile: .high,
                    // Build 88 (F8): NO title is passed. The
                    // placeholder's own title text under this
                    // card's overlay title printed the title
                    // TWICE in the no-art state (small gray +
                    // big white — the owner's recording, frame
                    // f030). The overlay below is now the ONE
                    // title in every state (loading, failed, no
                    // art); the placeholder keeps its gradient
                    // + section icon.
                    title: nil,
                    onLoadFailed: {
                        // Build 90 (F1): the ACTIVE art failed
                        // — mark ITS flag so the chain swaps to
                        // the other piece (or the placeholder
                        // when neither is left).
                        guard let active = activeArt else { return }
                        switch active.kind {
                        case .poster: posterLoadFailed = true
                        case .backdrop: backdropLoadFailed = true
                        }
                    }
                )
                // Build 95 (FX-APP W3): the art layer is keyed
                // on the ACTIVE art's identity, so when the
                // swap layer changes the picture — a refreshed
                // featured item landing in this slot, or the
                // build-90 failure chain swapping poster →
                // backdrop — the old art fades out as the new
                // art fades in (crossfade on Motion.heroSwap,
                // driven by the animation on the art ZStack
                // below) instead of hard-cutting. Opacity only:
                // no scale, no offset, no crop change — the
                // fitted whole picture (build 89) is untouched.
                .id(activeArtURL)
                .transition(.opacity)
                // Build 89 (item 2): NO scale and NO offset on
                // the fitted art (builds 87/88 scaled it 1.06
                // for parallax) — either would push part of
                // the whole picture past the card's clip and
                // cut it again.
                .onChange(of: backdropURL) { _, _ in backdropLoadFailed = false }
                .onChange(of: posterURL) { _, _ in posterLoadFailed = false }

                // Build 88 (F9): a stronger scrim — the fade
                // starts higher and lands near-opaque, so the
                // overlay text survives posters whose own
                // baked-in title art sits at the bottom (the
                // owner's "Tiny Fugitives" frame: the poster's
                // printed FUGITIVES collided with the overlay).
                // Build 95 (lead, BEAUTY Home pass): the inline
                // stops now come from the H2 token — AppTheme
                // .heroScrim IS these exact stops, tokenized, so
                // the hero scrims share one definition.
                AppTheme.heroScrim
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous))
                .allowsHitTesting(false)
            }
            // Build 95 (CARDS): the X4 poster shine on the art
            // layer, matching PosterCardView / RankedPosterCard —
            // it was defined in DesignSystemB7 but applied nowhere.
            // Simultaneous gesture: the details tap below and the
            // panel's buttons are untouched; the panel is a sibling
            // above this layer, so the sweep passes under it.
            .posterShine()
            // Build 95 (FX-APP W3): drives the art crossfade
            // above — when the active art's identity changes,
            // the outgoing CachedImage (keyed by the old URL)
            // and the incoming one (keyed by the new URL)
            // fade through each other on the hero-swap token,
            // gated by Motion.animate (nil = instant swap
            // under Reduce Motion / motion-off). The ground
            // and scrim are not keyed, so they never move.
            .animation(Motion.animate(Motion.heroSwap), value: activeArtURL)
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous))
            .onTapGesture { if showsControls { onDetails() } }
            // Build 92 (a16 F1): the art tap was `onTapGesture`
            // only — the card's main surface did not exist for
            // VoiceOver. The art is now one element named by the
            // title; on the centered card (showsControls) it is a
            // button whose action is the tap's own destination
            // (Details — the panel's real Details button remains
            // separately reachable). Peek cards keep the title as
            // a plain element: their tap is disabled too.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(showsControls ? .isButton : [])
            .accessibilityAction { if showsControls { onDetails() } }

            infoPanel
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.heroCornerRadius, style: .continuous)
                .strokeBorder(
                    // Build 91 (O4): the centered card's
                    // accent border follows the SELECTION and
                    // crossfades on its change (the animation
                    // below), instead of the deleted
                    // geometry-measured fade.
                    showsControls ? AppTheme.accent.opacity(0.55) : Color.white.opacity(0.14),
                    lineWidth: showsControls ? 1.2 : 1
                )
        )
        // Build 88 (owner-approved Home mockup): the CENTERED
        // card glows in the accent — the tab-glow token, the
        // same restrained glow family as the selected tab's
        // icon. Peek neighbours stay quiet (plain hairline,
        // no glow), so exactly one card on screen glows.
        // Build 91: the glow follows the selection too.
        .shadow(color: showsControls ? AppTheme.tabGlow : .clear,
                radius: showsControls ? 18 : 0, y: showsControls ? 8 : 0)
        // Build 91 (O4): selection changes crossfade the
        // border + glow on the hero-swap token — the
        // auto-advance already animates its selection
        // change; this animates manual settles the same
        // way. (The build-89 geometry reader that fed the
        // old fade is deleted with it — the panel's phase
        // needs no state at all.)
        .animation(Motion.animate(Motion.heroSwap), value: showsControls)
    }
}
