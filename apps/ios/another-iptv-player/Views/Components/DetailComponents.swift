import SafariServices
import SwiftUI

// MARK: - Detail navigation routes (round 15, C7)

/// The detail pages' secondary navigation: genre grids and people
/// browsing. One enum so each detail view registers exactly ONE
/// `navigationDestination(item:)` for it (SwiftUI forbids two
/// destinations for the same type in one hierarchy).
enum MovieDetailRoute: Hashable {
    case genre(String)
    case person(String)
}

// MARK: - Hero Config

struct DetailHeroConfig {
    var title: String
    var backdropURL: URL?
    var posterURL: URL?
    var year: String?
    /// Round 10: the record's full real release-date string when it
    /// carries one ("2026-05-12"); the meta row shows it as a chip
    /// instead of the bare year. Nil/short values fall back to
    /// `year`. (No country field exists in any model — see the
    /// round-10 report.)
    var releaseDate: String? = nil
    var runtime: String?
    /// Build 96 (X-5): optional qualifier rendered after `runtime`
    /// in the hero meta chip (e.g. "per episode" for a series'
    /// nominal per-episode runtime). Nil — the movie default —
    /// renders the runtime bare, exactly as before.
    var runtimeQualifier: String? = nil
    var rating10: Double?
    var ratingText: String?
    /// Build 96 (TMDB-ready): the TMDB-sourced rating for this
    /// record (value + `.tmdb` provenance + vote count), resolved
    /// by the detail page when a TMDB API key exists; nil while
    /// no key is configured — i.e. always, until the owner
    /// supplies one. CARRIED, NOT YET RENDERED: the hero keeps
    /// showing the provider `rating10` exactly as before, and
    /// `DetailHeroMetaRow` adopts this value (with its source
    /// label) in the same future change that adds the localized
    /// provenance strings and the TMDB attribution notice — the
    /// value and its source travel together so one can never be
    /// displayed under the other's name.
    var ratingAttribution: SourcedRating? = nil
    /// Build 96 (Detail #11): the provider's age classification
    /// (mpaa/age), rendered as a bordered chip IN the hero meta
    /// row — the decision-moment surface — instead of the movie
    /// page's old stray row under the genre chips. Nil (no stored
    /// classification) renders nothing, fail-closed as before.
    var ageRating: String? = nil

    var posterIconName: String
    var backdropIconName: String
}

// MARK: - Cinematic Hero

struct DetailHero: View {
    let config: DetailHeroConfig
    var heroHeight: CGFloat = 380
    var onPosterTap: ((URL) -> Void)? = nil

    @Environment(\.posterMetrics) private var metrics

    /// Round 19 (R19-2): load-failure state for the hero art. A
    /// backdrop URL that exists but FAILS to load (empty/relative/
    /// dead panel values) used to stay on screen as CachedImage's
    /// warning-triangle placeholder. Now the failure swaps the
    /// backdrop for the poster (blurred, the existing fallback
    /// treatment), and if the poster fails too, for the plain
    /// gradient — never a warning glyph.
    @State private var backdropLoadFailed = false
    @State private var posterBackdropLoadFailed = false
    /// Build 95 (FX-APP W7): hero art settle — the backdrop
    /// container starts slightly scaled / transparent and
    /// settles in via `Motion.heroSwap`, keyed on the resolved
    /// art identity below, so a late-loading image (or a
    /// fallback swap) crossfades over its placeholder instead
    /// of popping in. Transform/opacity only; stilled by the
    /// EffectsGate.
    @State private var artShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var artAnimates: Bool {
        EffectsGate.allowsHeavyEffects(reduceMotion: reduceMotion)
    }

    private func revealArt() {
        guard artAnimates else { artShown = true; return }
        withAnimation(Motion.animate(Motion.heroSwap) ?? .linear(duration: 0)) {
            artShown = true
        }
    }

    private var resolvedBackdropURL: URL? {
        if let backdrop = config.backdropURL, !backdropLoadFailed {
            return backdrop
        }
        if let poster = config.posterURL, !posterBackdropLoadFailed {
            return poster
        }
        return nil
    }

    private var backdropIsFallback: Bool {
        config.backdropURL == nil || backdropLoadFailed
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdropLayer
                .opacity(artShown ? 1 : 0)
                .scaleEffect(artShown ? 1 : 1.03)
            gradientLayer
            overlayLayer
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity)
        .frame(height: heroHeight)
        .onAppear { revealArt() }
        .onChange(of: resolvedBackdropURL) { _, _ in
            // Art identity changed (new title, backdrop landed
            // in the config, or the fallback swap above): replay
            // the one-shot crossfade/settle for the new art.
            artShown = false
            revealArt()
        }
        .onChange(of: config.backdropURL) { _, _ in backdropLoadFailed = false }
        .onChange(of: config.posterURL) { _, _ in posterBackdropLoadFailed = false }
    }

    @ViewBuilder
    private var backdropLayer: some View {
        if let url = resolvedBackdropURL {
            let h = heroHeight
            GeometryReader { proxy in
                CachedImage(
                    url: url,
                    width: proxy.size.width,
                    height: h,
                    cornerRadius: 0,
                    contentMode: .fill,
                    iconName: config.backdropIconName,
                    loadProfile: .high,
                    onLoadFailed: {
                        if url == config.backdropURL {
                            backdropLoadFailed = true
                        } else {
                            posterBackdropLoadFailed = true
                        }
                    }
                )
                .frame(width: proxy.size.width, height: h)
                // Build 95 (beauty): fallback poster-as-backdrop
                // softened a touch less (24, was 28) and held a
                // little dimmer (0.52) so the scrims, not the
                // blur, carry the composition.
                .blur(radius: backdropIsFallback ? 24 : 0)
                .opacity(backdropIsFallback ? 0.52 : 1)
                .visualEffect { content, proxy in
                    let minY = proxy.frame(in: .scrollView(axis: .vertical)).minY
                    let overscroll = max(0, minY)
                    let parallax = min(0, minY * 0.18)
                    return content
                        .scaleEffect(1 + overscroll / h, anchor: .bottom)
                        .offset(y: parallax)
                }
            }
            .frame(height: heroHeight)
        } else {
            // Build 95 (beauty): no-artwork hero — a restrained
            // three-stop wash (accent warmth at the top easing
            // through the raised surface into the page) instead
            // of the old flat two-stop fade, so an empty hero
            // still feels composed rather than blank.
            LinearGradient(
                stops: [
                    .init(color: AppTheme.accent.opacity(0.24), location: 0),
                    .init(color: AppTheme.surface, location: 0.55),
                    .init(color: AppTheme.background, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: heroHeight)
        }
    }

    private var gradientLayer: some View {
        // Build 95 (beauty): layered static scrims — cheap
        // gradients only, no blur — so the title/meta read
        // beautifully over ANY artwork, bright or dark:
        // (1) a top scrim keeping the status/nav area legible,
        // (2) a deeper, smoother bottom scrim under the title
        // block, (3) ONE disciplined warm glow, accent-derived
        // and confined to the hero's bottom-leading corner —
        // the only glow on the page.
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.38), location: 0),
                    .init(color: Color.black.opacity(0.12), location: 0.16),
                    .init(color: .clear, location: 0.32)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.38),
                    .init(color: AppTheme.background.opacity(0.55), location: 0.68),
                    .init(color: AppTheme.background.opacity(0.90), location: 0.88),
                    .init(color: AppTheme.background, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            RadialGradient(
                colors: [
                    AppTheme.accent.opacity(0.15),
                    AppTheme.accent.opacity(0)
                ],
                center: .bottomLeading,
                startRadius: 0,
                endRadius: 360
            )
        }
        .frame(height: heroHeight)
        .allowsHitTesting(false)
    }

    private var overlayLayer: some View {
        // Build 65 (Detail style 1 'Cinematic'): the poster
        // thumbnail leaves the hero — the composition is the
        // mockup's: full-width backdrop, a BIG white title across
        // the bottom, and the meta as a row of dark badge chips.
        // The poster itself is still one tap away: tapping the
        // hero art opens it full-screen (the existing
        // `onPosterTap` path, moved from the thumbnail to the
        // backdrop).
        VStack(alignment: .leading, spacing: 12) {
            // Build 95 (beauty): title weight eased from .black
            // to .bold and a softer, smaller shadow — the
            // layered scrims now do the legibility work, so the
            // type itself can look calm and premium instead of
            // shouted. (BEAUTY's tight tracking was REMOVED at
            // merge: this title renders provider/localized text
            // including Arabic, and tracking breaks Arabic
            // letter joins — the C9 law.)
            // Build 96 (Detail #3): an RTL-script title aligns to
            // its own script (trailing) even on an LTR page — the
            // direction is scoped to this text only.
            Text(config.title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(DetailFormatting.isRightToLeft(config.title) ? .trailing : .leading)
                .environment(\.layoutDirection, DetailFormatting.isRightToLeft(config.title) ? .rightToLeft : .leftToRight)
                .shadow(color: .black.opacity(0.35), radius: 6, y: 1)

            DetailHeroMetaRow(
                year: config.year,
                releaseDate: config.releaseDate,
                runtime: config.runtime,
                runtimeQualifier: config.runtimeQualifier,
                rating10: config.rating10,
                ratingText: config.ratingText,
                ageRating: config.ageRating
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            // Build 96 (Detail #17): the tap opens the art that
            // is actually ON SCREEN (the resolved backdrop, with
            // its poster fallback) — the old code always opened
            // the poster, even when the backdrop was showing.
            if let url = resolvedBackdropURL ?? config.posterURL {
                onPosterTap?(url)
            }
        }
    }
}

private struct DetailHeroMetaRow: View {
    let year: String?
    var releaseDate: String? = nil
    let runtime: String?
    /// Build 96 (X-5): see `DetailHeroConfig.runtimeQualifier`.
    /// Default nil keeps movie heroes rendering the bare runtime.
    var runtimeQualifier: String? = nil
    let rating10: Double?
    let ratingText: String?
    /// Build 96 (Detail #11): the age classification chip.
    var ageRating: String? = nil

    /// The runtime chip's text: the bare runtime, or the runtime
    /// plus its qualifier ("2h 20m · per episode") when one is set.
    private var runtimeText: String? {
        guard let runtime, !runtime.isEmpty else { return nil }
        guard let runtimeQualifier, !runtimeQualifier.isEmpty else { return runtime }
        return "\(runtime) · \(runtimeQualifier)"
    }

    /// A full date string (longer than a bare 4-digit year) is shown
    /// as the release-date chip; anything else falls back to `year`.
    /// Build 95 (TYPO): the chip renders the ONE human date format
    /// (`DetailFormatting.formattedReleaseDate` — "Oct 23, 2026"),
    /// never the raw ISO string the panel stored ("2026-10-23").
    /// An unparseable value falls back to the raw string, honest
    /// rather than dropped.
    private var fullReleaseDate: String? {
        guard let raw = releaseDate?.trimmingCharacters(in: .whitespaces),
              raw.count > 4 else { return nil }
        return DetailFormatting.formattedReleaseDate(from: raw) ?? raw
    }

    /// Build 95 (dedup): the meta row's ONE chip styling — every
    /// element below used to repeat the same white-on-dark-capsule
    /// recipe inline.
    private func metaChip<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.black.opacity(0.45)))
    }

    var body: some View {
        // Build 65 (Cinematic detail): every meta element is a
        // dark badge chip over the art (the mockup's 2024 • PG-13
        // • ★8.3 row) — same real values, chip form.
        // Build 95 (dedup): the date renders EXACTLY ONCE here —
        // the full release date when the record carries one, the
        // bare year otherwise (mutually exclusive branches).
        HStack(spacing: 8) {
            if let rating10, rating10 > 0, rating10 <= 10 {
                metaChip {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(AppTheme.ratingGold)
                        Text(String(format: "%.1f", locale: DetailFormatting.appLocale, rating10))
                            .font(.caption.weight(.bold))
                    }
                }
            }
            // Build 95 (dedup): the old `else if` fallback rendered
            // `RatingLabel(ratingText)` here. It was dead code: both
            // detail pages pass rating10 =
            // ContentRating.normalizedRating10(rating: ratingText),
            // which is nil only when parseRating10(ratingText) is
            // also nil — exactly when RatingLabel renders nothing.
            // Removed; the rating still shows whenever it is real.

            if let fullReleaseDate {
                metaChip {
                    HStack(spacing: 3) {
                        Image(systemName: "calendar")
                            .font(.caption2)
                        Text(fullReleaseDate)
                            .font(.caption.weight(.semibold))
                    }
                }
            } else if let year, !year.isEmpty {
                metaChip {
                    Text(year)
                        .font(.caption.weight(.semibold))
                }
            }

            if let runtimeText {
                metaChip {
                    HStack(spacing: 3) {
                        Image(systemName: "clock")
                            .font(.caption2)
                        Text(runtimeText)
                            .font(.caption.weight(.semibold))
                    }
                }
            }

            // Build 96 (Detail #11): the age classification as a
            // BORDERED chip in the same row (the badge form every
            // top app uses in the hero), after the runtime. Only
            // when the record actually carries one.
            if let ageRating, !ageRating.isEmpty {
                Text(ageRating)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .overlay(
                        Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 1)
                    )
                    .accessibilityLabel(L("meta.age_rating"))
            }
        }
    }
}

// MARK: - Action Bar

struct DetailActionBar: View {
    let primaryTitle: String
    var primarySubtitle: String? = nil
    var primaryIcon: String = "play.fill"
    var progress: Double? = nil
    let onPrimary: () -> Void

    var restartTitle: String? = nil
    var onRestart: (() -> Void)? = nil

    var trailerURL: URL? = nil

    /// Build 96 (Detail #8): the trailer now opens IN-APP (a
    /// Safari sheet over the page) instead of handing the user
    /// out to the browser with no return path.
    @State private var trailerPresented = false

    var body: some View {
        VStack(spacing: 8) {
            primaryCTA
            secondaryRow
        }
        .padding(.horizontal, AppTheme.spacingScreenMargin)
        .sheet(isPresented: $trailerPresented) {
            if let trailerURL {
                SafariView(url: trailerURL)
                    .ignoresSafeArea()
            }
        }
    }

    private var primaryCTA: some View {
        Button {
            Haptics.selection()
            onPrimary()
        } label: {
            VStack(spacing: 0) {
                // Build 65 (Cinematic detail): the mockup's big
                // centered Play — icon + title centered, the
                // resume position rides inline after the title.
                HStack(spacing: 8) {
                    Image(systemName: primaryIcon)
                        .font(.title3.weight(.bold))
                    Text(primaryTitle)
                        .font(.headline.weight(.bold))
                    if let sub = primarySubtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.subheadline.weight(.semibold))
                            .opacity(0.85)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 16)

                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(.white)
                        .padding(.horizontal, AppTheme.spacingScreenMargin)
                        .padding(.bottom, 8)
                }
            }
            // Build 95 (beauty): the CTA gradient eases to a
            // nearer stop (0.85, was 0.78) for a calmer, more
            // solid premium fill, finished with a hairline
            // top-light rim; the accent shadow softens so the
            // glow stays disciplined.
            .background(
                LinearGradient(
                    colors: [AppTheme.accent, AppTheme.accent.opacity(0.85)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
            )
            .shadow(color: AppTheme.accent.opacity(0.28), radius: 14, y: 6)
        }
        .buttonStyle(PressScaleButtonStyle())
    }

    @ViewBuilder
    private var secondaryRow: some View {
        let hasRestart = onRestart != nil && restartTitle != nil
        let hasTrailer = trailerURL != nil
        if hasRestart || hasTrailer {
            HStack(spacing: 8) {
                if let onRestart, let restartTitle {
                    DetailSecondaryButton(icon: "arrow.counterclockwise", title: restartTitle, action: onRestart)
                }
                if trailerURL != nil {
                    // Build 96 (Detail #8): a button presenting the
                    // in-app Safari sheet (see `trailerPresented`),
                    // replacing the external-browser Link.
                    // Round 8 (L-2): the label stays the localized
                    // "Trailer" (was the hardcoded Turkish word
                    // "Fragman" in EVERY language).
                    Button {
                        trailerPresented = true
                    } label: {
                        DetailSecondaryLabel(icon: "play.rectangle.on.rectangle", title: L("detail.trailer"))
                    }
                    .buttonStyle(PressOpacityButtonStyle())
                }
            }
        }
    }
}

private struct DetailSecondaryButton: View {
    let icon: String
    let title: String
    var tinted: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DetailSecondaryLabel(icon: icon, title: title, tinted: tinted)
        }
        .buttonStyle(PressOpacityButtonStyle())
    }
}

private struct DetailSecondaryLabel: View {
    let icon: String
    let title: String
    var tinted: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tinted ? AppTheme.ratingGold : Color.primary)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppTheme.spacingCardGap)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
        )
    }
}

// MARK: - Genre chips

struct GenreChipRow: View {
    let genres: [String]
    /// Round 14 (B1/B7): when set, chips are buttons that navigate to
    /// the tab's genre-filtered grid. Nil keeps the passive label row.
    var onSelect: ((String) -> Void)? = nil

    var body: some View {
        if !genres.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(genres, id: \.self) { g in
                        if let onSelect {
                            Button { onSelect(g) } label: { chipLabel(g) }
                                .buttonStyle(PressScaleButtonStyle())
                        } else {
                            chipLabel(g)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
        }
    }

    private func chipLabel(_ g: String) -> some View {
        // Build 95 (beauty): a touch more air and presence —
        // padding up a point each way, label at 0.9, rim a
        // shade firmer so chips sit crisply on the page.
        Text(g)
            .font(AppTheme.fontBadge)
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(Capsule().fill(.ultraThinMaterial))
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
    }
}

// MARK: - Section header (round 10)

/// The detail pages' ONE section-header style (point 20): a short
/// accent bar + headline — used by Story, Cast, Director, More Like
/// This and the series Episodes/About blocks.
struct DetailSectionHeader: View {
    let title: String

    var body: some View {
        // Build 95 (beauty): the accent bar becomes a slim
        // vertical gradient (full accent easing down to 0.55)
        // at 20 pt tall with a wider gap — a quieter, more
        // designed section marker.
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [AppTheme.accent, AppTheme.accent.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 3, height: 20)
            Text(title)
                .font(AppTheme.fontSectionTitle)
                .foregroundStyle(.primary)
        }
    }
}

// MARK: - Glass action row (build 78, Style 1)

/// Build 78 (owner-picked Style 1 'wide cards'): the detail pages'
/// action trio — favorite, download, watchlist — as round GLASS
/// buttons under the big Play, matching the picked mockups. Every
/// button performs the SAME action it had in the forms this row
/// replaces (the square favorite + download row and the full-width
/// watchlist row): the favorite toggle keeps its haptic + sound +
/// pulse feedback package, the download slot is the caller's
/// existing `DownloadButton` in its glass-circle presentation
/// (same state machine, same actions), and the watchlist button
/// makes the same WatchlistStore toggle the full-width row made.
/// Nothing here is decorative.
struct DetailGlassActionsRow<Download: View>: View {
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    let isWatchlisted: Bool
    let onToggleWatchlist: () -> Void
    @ViewBuilder let download: () -> Download

    /// The favorite toggle's scale pulse (carried over from the
    /// round-10 row this replaces).
    @State private var favoritePulse = false

    var body: some View {
        HStack(spacing: AppTheme.spacingShelfGap) {
            Button {
                // The favorite toggle's full feedback package —
                // success haptic + the fenced UI sound — alongside
                // the visual bounce/pulse (unchanged from the old
                // square row).
                Haptics.success()
                AppSound.play(.favorite)
                withAnimation(Motion.pressSpring) { favoritePulse = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    withAnimation(Motion.pressSpring) { favoritePulse = false }
                }
                onToggleFavorite()
            } label: {
                glassLabel(systemImage: isFavorite ? "star.fill" : "star",
                           tint: isFavorite ? AppTheme.ratingGold : .primary)
                    .symbolEffect(.bounce, value: isFavorite)
                    .scaleEffect(favoritePulse ? 1.18 : 1.0)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("favorites.title"))

            download()

            Button {
                Haptics.selection()
                onToggleWatchlist()
            } label: {
                glassLabel(systemImage: isWatchlisted ? "bookmark.fill" : "bookmark",
                           tint: isWatchlisted ? AppTheme.accent : .primary)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel(L("watchlist.title"))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }

    /// One round glass button face: ultra-thin material + hairline
    /// stroke — the same glass recipe as GenreChipRow and the
    /// action bar's secondary buttons, in the mockup's round form.
    private func glassLabel(systemImage: String, tint: Color) -> some View {
        // Build 95 (beauty): a firmer hairline rim plus the
        // shared card shadow token at token radius — the trio
        // lifts gently off the page instead of floating flat.
        Image(systemName: systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 56, height: 56)
            .background(Circle().fill(.ultraThinMaterial))
            .overlay(
                Circle()
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: AppTheme.cardShadowColor, radius: 8, y: 2)
    }
}

// MARK: - Cast row (build 78: shared by both detail pages)

/// The detail pages' cast row: round avatars from the REAL cast
/// names. Provider data carries cast names only — no headshot
/// URLs exist — so each avatar starts as a monogram of the real
/// name; build 80 (item 10) swaps in a VERIFIED real photo from
/// Wikidata/Wikipedia when one exists for that exact person
/// (see CastPhotoResolver — never an invented or unguarded
/// photo). Tapping a person browses their titles (the C7 person
/// route). Shared since build 78 so the series page renders cast
/// in the same family as the movie page (it previously showed
/// name chips).
struct DetailCastRow: View {
    let names: [String]
    var onPersonTap: ((String) -> Void)? = nil

    var body: some View {
        // Build 95 (beauty): cast row breathing room — wider
        // gaps between people, header-to-row spacing kept in
        // the page rhythm (see avatar polish below).
        VStack(alignment: .leading, spacing: 14) {
            DetailSectionHeader(title: L("movie.cast"))
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(names, id: \.self) { name in
                        // Build 95 (FX-APP W7): cast cards enter
                        // with the app-wide card entrance (index
                        // capped inside the modifier), matching
                        // the poster shelves on the detail pages.
                        let castIndex = names.firstIndex(of: name) ?? 0
                        Group {
                            if let onPersonTap {
                                Button { onPersonTap(name) } label: { avatar(name) }
                                    .buttonStyle(.plain)
                            } else {
                                avatar(name)
                            }
                        }
                        .cardEntrance(index: castIndex)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
            }
            .scrollClipDisabled()
        }
    }

    private func avatar(_ name: String) -> some View {
        VStack(spacing: 7) {
            CastAvatarView(name: name)
            Text(name)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary.opacity(0.75))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 68)
        }
    }

    static func initials(of name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first }.map(String.init).joined().uppercased()
    }
}

/// Build 80 (item 10): one cast avatar — the monogram renders
/// IMMEDIATELY; when `CastPhotoResolver` verifies a real photo
/// for the name (Wikidata/Wikipedia, wrong-person-guarded), the
/// photo swaps in over the monogram through the app's existing
/// Nuke-backed CachedImage. Unresolved names keep the monogram
/// exactly as before.
private struct CastAvatarView: View {
    let name: String
    @State private var photoURL: URL?
    /// Build 95 (fix round 1): set when a verified photo URL
    /// fails to load — the designed monogram underneath shows
    /// instead of the generic placeholder glyph. (A separate
    /// flag: inside `if let photoURL` the name is the unwrapped
    /// constant, so the failure closure cannot clear the state.)
    @State private var photoLoadFailed = false

    var body: some View {
        // Build 95 (beauty): the monogram disc becomes a soft
        // accent gradient (0.30 → 0.12, top-leading) with a
        // delicate accent rim — photos and monograms now share
        // the same finished ring, so the row looks uniform
        // whether or not a verified photo exists.
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [AppTheme.accent.opacity(0.30), AppTheme.accent.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text(DetailCastRow.initials(of: name))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(AppTheme.accent)
            if let photoURL, !photoLoadFailed {
                CachedImage(
                    url: photoURL,
                    width: 56,
                    height: 56,
                    cornerRadius: 28,
                    contentMode: .fill,
                    iconName: "person.fill",
                    // Build 95 (img integration): a verified URL
                    // that then fails to load must fall back to
                    // the designed monogram underneath, not sit
                    // covered by the generic placeholder glyph.
                    onLoadFailed: { photoLoadFailed = true }
                )
                // Build 95 (FX-APP W7): a verified photo crossfades
                // over the monogram instead of popping in, keyed
                // on the photo identity.
                .transition(.opacity)
                .animation(Motion.animate(Motion.contentIn), value: photoURL)
            }
        }
        .frame(width: 56, height: 56)
        .overlay(
            Circle()
                .strokeBorder(AppTheme.accent.opacity(0.25), lineWidth: 1)
        )
        .task(id: name) {
            photoURL = await CastPhotoResolver.shared.photo(for: name)
        }
    }
}

// MARK: - Expandable text (build 95 dedup)

/// Build 95 (dedup): the ONE expandable-text implementation — a
/// subheadline text clipped to `collapsedLineLimit`, with the
/// hidden-measurement truncation check and the Show more/less
/// button. `DetailPlotBlock` (5 lines, secondary) and
/// `DetailInfoTextBlock`'s expandable mode (3 lines, primary 0.9)
/// each used to carry a full copy of this machinery; they now
/// differ only by the parameters passed here.
private struct DetailExpandableText: View {
    let text: String
    let collapsedLineLimit: Int
    let textColor: Color

    @State private var expanded = false
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var isTruncated: Bool {
        fullHeight > limitedHeight + 1
    }

    /// Build 96 (Detail #3): the text's OWN script direction —
    /// an Arabic plot on an English page aligns right, scoped to
    /// this block only (the Show more button flips with it, as
    /// part of the same text block).
    private var isRTL: Bool { DetailFormatting.isRightToLeft(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(textColor)
                .multilineTextAlignment(isRTL ? .trailing : .leading)
                .lineLimit(expanded ? nil : collapsedLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .animation(.easeInOut(duration: 0.2), value: expanded)
                .background(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        Text(text)
                            .font(.subheadline)
                            .lineLimit(collapsedLineLimit)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { newValue in
                                limitedHeight = newValue
                            }
                        Text(text)
                            .font(.subheadline)
                            .lineSpacing(4)
                            .multilineTextAlignment(.leading)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { newValue in
                                fullHeight = newValue
                            }
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }

            if isTruncated {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    Text(expanded ? L("detail.show_less") : L("detail.show_more"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                }
                .buttonStyle(PressOpacityButtonStyle())
            }
        }
        // Build 96 (Detail #3): scoped direction for this block.
        .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
    }
}

// MARK: - Plot block

struct DetailPlotBlock: View {
    let plot: String
    private static let collapsedLineLimit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Round 10: "Story" is the plot block under the shared
            // accent-bar header (the string stays `movie.plot`).
            DetailSectionHeader(title: L("movie.plot"))

            DetailExpandableText(
                text: plot,
                collapsedLineLimit: Self.collapsedLineLimit,
                textColor: .secondary
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }
}

// MARK: - Info text block (director, cast, etc.)

struct DetailInfoTextBlock: View {
    let label: String
    let value: String
    var lineLimit: Int? = nil
    /// Round 14 (B7): cast text gets the same Show more expander the
    /// summary has, instead of a hard 3-line clip.
    var expandable: Bool = false
    /// Round 15 (C7): when set, the value is a comma-separated people
    /// list rendered as tappable chips (one per real name) that browse
    /// that person's titles. Takes precedence over text rendering.
    var onPersonTap: ((String) -> Void)? = nil

    private var collapsedLimit: Int { lineLimit ?? 3 }

    private var people: [String] {
        DetailFormatting.peopleList(value)
    }

    var body: some View {
        // Build 95 (beauty): same 8 → 10 header rhythm as the
        // plot block, so every info section breathes alike.
        VStack(alignment: .leading, spacing: 10) {
            // Round 10: Director/Cast use the same accent-bar
            // section header as Story (was a small uppercased label).
            DetailSectionHeader(title: label)
            if let onPersonTap, !people.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(people, id: \.self) { person in
                            Button { onPersonTap(person) } label: {
                                // Build 95 (beauty): people chips
                                // gain a point of air each way to
                                // match the genre-chip rhythm.
                                Text(person)
                                    .font(AppTheme.fontBadge)
                                    .foregroundStyle(.primary.opacity(0.9))
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(AppTheme.elevated))
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(PressScaleButtonStyle())
                        }
                    }
                }
            } else if expandable {
                // Build 95 (dedup): the shared expandable text —
                // this block used to carry its own copy of the
                // plot block's truncation machinery.
                DetailExpandableText(
                    text: value,
                    collapsedLineLimit: collapsedLimit,
                    textColor: Color.primary.opacity(0.9)
                )
            } else {
                // Build 96 (Detail #3): same per-string direction
                // as the plot block — an Arabic director/country/
                // original-title value aligns to its own script.
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineSpacing(3)
                    .multilineTextAlignment(DetailFormatting.isRightToLeft(value) ? .trailing : .leading)
                    .environment(\.layoutDirection, DetailFormatting.isRightToLeft(value) ? .rightToLeft : .leftToRight)
                    .lineLimit(lineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppTheme.spacingScreenMargin)
    }

}

// MARK: - Season tab bar

struct DetailSeasonTabBar: View {
    let seasons: [DBSeason]
    @Binding var selectedId: String?

    /// Round 15 (C8): season 0's tab sits LAST (after every regular
    /// season) and is labeled "Specials" — the raw season order from
    /// the query puts it first, ahead of Season 1.
    private var orderedSeasons: [DBSeason] {
        SeriesPlaybackOrdering.orderedSeasons(seasons)
    }

    private func tabTitle(_ season: DBSeason) -> String {
        if season.seasonNumber == 0 { return L("series.specials") }
        // Build 92 (a04 F8): a season whose stored name is blank
        // or whitespace rendered an EMPTY chip; fall back to the
        // numbered label exactly as a nil name already did.
        let trimmed = season.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? L("series.season_format", season.seasonNumber) : trimmed
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(orderedSeasons) { season in
                        let isSelected = selectedId == season.id
                        Button {
                            // Build 82 (item 5): the selection
                            // applies INSTANTLY. It used to be
                            // wrapped in a spring while the
                            // onChange below ran a SECOND
                            // animation (the centering scroll) —
                            // two animations on one state change,
                            // each restarted from mid-flight
                            // interpolated states on every rapid
                            // re-tap, compositing chips at
                            // overlapping positions with
                            // half-blended labels (the owner's
                            // video: "Season 21", "Seas3n 3").
                            // Instant selection + an instant
                            // centering jump cannot stack.
                            selectedId = season.id
                        } label: {
                            Text(tabTitle(season))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.85))
                                .padding(.horizontal, AppTheme.spacingScreenMargin)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        // Build 78 (Style 1): the
                                        // unselected season pill
                                        // carries the card surface,
                                        // as in the picked mockup —
                                        // not a bare outline.
                                        .fill(isSelected ? AppTheme.accent : AppTheme.elevated)
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? Color.clear : Color.primary.opacity(0.14),
                                            lineWidth: 1
                                        )
                                )
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .id(season.id)
                    }
                }
                .padding(.horizontal, AppTheme.spacingScreenMargin)
                .padding(.vertical, 4)
            }
            .onChange(of: selectedId) { _, new in
                guard let new else { return }
                // Build 82 (item 5): no animation — see the chip
                // tap above. The centering jump is instant, so a
                // fast sequence of taps lands each chip exactly
                // once, fully rendered.
                proxy.scrollTo(new, anchor: .center)
            }
        }
    }
}


// MARK: - Movie title normalization (round 15, C7)

/// Title keys for franchise grouping and duplicate-edition detection.
/// Everything derives from the record's own name — no external data.
enum MovieCatalogNaming {
    /// Case/diacritic-folded title with punctuation collapsed —
    /// "Amélie!!" and "amelie" share a key.
    static func normalizedTitle(_ name: String) -> String {
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let kept = folded.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
        return kept
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static let romanNumerals: Set<String> = [
        "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi", "xii"
    ]

    private static let embeddedYearRegex = try! NSRegularExpression(
        pattern: "\\((?:19|20)\\d{2}\\)|\\[(?:19|20)\\d{2}\\]|\\b(?:19|20)\\d{2}\\b"
    )

    /// Build 98 (B/D): the year embedded in a provider TITLE —
    /// "(2026)", "[2026]", or a bare 19xx/20xx token, in that
    /// priority order. Used where a record's release-date field
    /// is empty but its title carries the year (the genre page's
    /// decade facet, the hero edition dedupe). A title token is
    /// the record's own data, never a guess from outside.
    static func titleEmbeddedYear(_ name: String) -> Int? {
        let ns = name as NSString
        let matches = embeddedYearRegex.matches(in: name, range: NSRange(location: 0, length: ns.length))
        // Priority: a parenthesized year beats a bracketed one,
        // which beats a bare token — scan by kind, not position.
        for opener in ["(", "[", ""] {
            for match in matches {
                let text = ns.substring(with: match.range)
                guard opener.isEmpty || text.hasPrefix(opener) else { continue }
                let digits = text.filter(\.isNumber)
                if let year = Int(digits) { return year }
            }
        }
        return nil
    }

    /// Build 98 (D): the edition-dedupe key for hero/featured
    /// pools. Provider editions of one film ([FHD]/[MOD]/[GR]/[IT]
    /// rows) are separate records that share a cleaned, normalized
    /// title, so the first (best-artwork, highest-ranked) edition
    /// represents the title and the rest leave the pool. The year
    /// (title-embedded when present, else the record's release
    /// year) is part of the key so genuine same-title remakes of
    /// different years never merge.
    static func editionKey(name: String, releaseDate: String?) -> String {
        let year = titleEmbeddedYear(name) ?? DetailFormatting.releaseYear(from: releaseDate)
        return normalizedTitle(CatalogDisplayTitle.cleaned(name)) + "|" + (year.map(String.init) ?? "")
    }

    /// The franchise base of a title: the normalized title with a
    /// colon subtitle and trailing part markers (numbers, roman
    /// numerals, "part N") stripped, repeatedly — "Dune Part Two",
    /// "Dune: Part Two" and "Dune 2" all reduce to "dune".
    static func franchiseBase(_ name: String) -> String {
        // Colon subtitle comes off the RAW title first (normalization
        // strips the colon itself): "Dune: Part Two" → "Dune".
        let head = name.split(separator: ":", maxSplits: 1).first.map(String.init) ?? name
        let base = normalizedTitle(head)
        var tokens = base.split(separator: " ").map(String.init)
        while let last = tokens.last {
            if Int(last) != nil || romanNumerals.contains(last) {
                tokens.removeLast()
            } else if last == "part" {
                tokens.removeLast()
            } else if tokens.count >= 2, tokens[tokens.count - 2] == "part",
                      Int(last) != nil || romanNumerals.contains(last) {
                tokens.removeLast(2)
            } else {
                break
            }
        }
        return tokens.joined(separator: " ")
    }

    /// The real category name a movie belongs to, from the loaded
    /// catalog (nil when the category isn't loaded).
    @MainActor
    static func categoryName(for movie: DBVODStream, in store: PlaylistContentStore) -> String? {
        guard let categoryId = movie.categoryId else { return nil }
        return store.vodCategories.first { $0.id == categoryId }?.name
    }
}

// MARK: - Formatting helpers

enum DetailFormatting {
    /// Round 15 (C9): formatters bind to the APP's chosen language,
    /// not the device locale — the canonical `AppTheme.appLocale`
    /// (the one-locale law's single home).
    static var appLocale: Locale { AppTheme.appLocale }

    /// Build 96 (Detail #3): first-strong-character direction —
    /// the first scalar that is unambiguously an RTL-script
    /// character (Hebrew / Arabic and its supplements and
    /// presentation forms) decides RTL; the first other LETTER
    /// decides LTR; digits/punctuation/spaces are skipped.
    /// Foundation-only, no external data. Used to align a text
    /// block to its own script on a page whose UI direction
    /// differs (an Arabic plot under an English UI).
    static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x05FF, 0x0750...0x077F, 0x08A0...0x08FF,
                 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
                return true
            case 0x0600...0x06FF:
                // The Arabic block also carries digits and
                // punctuation — only its letters are strong.
                if CharacterSet.letters.contains(scalar) { return true }
            default:
                if CharacterSet.letters.contains(scalar) { return false }
            }
        }
        return false
    }

    static func year(from releaseDate: String?) -> String? {
        guard let raw = releaseDate?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let prefix = raw.prefix(4)
        return prefix.count == 4 && prefix.allSatisfy({ $0.isNumber }) ? String(prefix) : raw
    }

    /// Build 95 (TYPO): the ONE human release-date format for the
    /// detail pages. Panels store ISO strings ("2026-10-23",
    /// sometimes with a time suffix); every rendered full date —
    /// the hero chip and the "Release Date" info block, on both
    /// detail pages — goes through here and renders in the app
    /// locale's medium style ("Oct 23, 2026"). Nil for a bare
    /// year or an unparseable value — callers fall back to the
    /// year chip or the raw string, never to a guessed date.
    static func formattedReleaseDate(from releaseDate: String?) -> String? {
        guard let raw = releaseDate?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count > 4 else { return nil }
        let posix = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd", "yyyy-MM-dd HH:mm:ss", "yyyy/MM/dd"] {
            let parser = DateFormatter()
            parser.locale = posix
            parser.timeZone = TimeZone(secondsFromGMT: 0)
            parser.dateFormat = format
            if let date = parser.date(from: raw) {
                let out = DateFormatter()
                out.locale = appLocale
                out.timeZone = TimeZone(secondsFromGMT: 0)
                out.dateStyle = .medium
                out.timeStyle = .none
                return out.string(from: date)
            }
        }
        return nil
    }

    /// Build 95 (TYPO): the ONE count format — a locale-grouped
    /// decimal with no fraction digits, so a count renders the
    /// same (and never truncated) on every surface that shows
    /// one (shelf headers, the downloads dashboard).
    static func countText(_ value: Int) -> String {
        let f = NumberFormatter()
        f.locale = appLocale
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Build 95 (TYPO): the ONE file-size format for the detail
    /// and downloads surfaces — `ByteCountFormatter` in `.file`
    /// style (decimal MB/GB), replacing the ad-hoc formatter
    /// instances that rendered sizes in this area.
    static func fileSizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// The release year as a number, for decade browsing and
    /// year-proximity scoring. Nil when the record carries no
    /// parseable year — never guessed.
    static func releaseYear(from releaseDate: String?) -> Int? {
        guard let raw = releaseDate?.trimmingCharacters(in: .whitespaces), raw.count >= 4 else { return nil }
        let prefix = raw.prefix(4)
        guard prefix.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(prefix)
    }

    static func formatMs(_ ms: Int) -> String {
        let totalSeconds = max(ms, 0) / 1000
        let h = totalSeconds / 3600
        let m = (totalSeconds % 3600) / 60
        let s = totalSeconds % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", locale: appLocale, h, m, s)
            : String(format: "%d:%02d", locale: appLocale, m, s)
    }

    /// Build 95 (dedup): the ONE localized h/m runtime rendering —
    /// `runtimeFromSeconds` and `seriesRuntime` used to each carry
    /// a copy of this h/m tail.
    private static func runtimeText(totalMinutes: Int) -> String {
        if totalMinutes >= 60 {
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            return m > 0 ? L("detail.runtime_hm", h, m) : L("detail.runtime_h", h)
        }
        return L("detail.runtime_m", totalMinutes)
    }

    /// Round 14 (B7): a runtime rendered from the panel's real
    /// `duration_secs` value, through the same localized h/m formats
    /// series runtimes use. Nil for a missing/zero value.
    static func runtimeFromSeconds(_ secs: Int?) -> String? {
        guard let secs, secs > 0 else { return nil }
        return runtimeText(totalMinutes: max(secs / 60, 1))
    }

    /// Build 95 (errors): a movie runtime from the panel's raw
    /// `duration` string (the fallback when `duration_secs` is
    /// absent). The string's usual shape is a clock value —
    /// "01:42:00" or "42:00" — which is converted to seconds
    /// and rendered through the same localized h/m format as
    /// `duration_secs`; every other shape defers to
    /// `seriesRuntime`'s rules (a bare integer is a minute
    /// count, a string already carrying an h/m unit passes
    /// through). The VALUE is always the panel's own — only
    /// its rendering is normalized.
    static func movieRuntime(fromRawDuration raw: String?) -> String? {
        guard let r = raw?.trimmingCharacters(in: .whitespaces), !r.isEmpty, r != "0" else { return nil }
        if r.contains(":") {
            let parts = r.split(separator: ":").map { Int($0) }
            if parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] {
                return runtimeFromSeconds(h * 3600 + m * 60 + s)
            }
            if parts.count == 2, let m = parts[0], let s = parts[1] {
                return runtimeFromSeconds(m * 60 + s)
            }
            return r
        }
        return seriesRuntime(r)
    }

    /// A panel people field ("A, B, C") as individual names — the
    /// unit people browsing (C7) navigates by. Empty fields yield [].
    static func peopleList(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return [] }
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Panel `episode_run_time` is a minute count ("120"). Round 5 fix: the
    /// old implementation rendered it with HARDCODED Turkish abbreviations
    /// ("\(h)s \(m)dk" — saat/dakika), so every non-Turkish UI showed a
    /// stray "2s" next to the rating/year for a 120-minute runtime. The
    /// value is a real runtime; it now renders through localized formats
    /// ("2h", "2h 5m", "45m" in English). Pre-formatted panel strings
    /// (already carrying an h/m unit) still pass through untouched.
    static func seriesRuntime(_ raw: String?) -> String? {
        guard let r = raw?.trimmingCharacters(in: .whitespaces), !r.isEmpty, r != "0" else { return nil }
        if r.contains("m") || r.contains("h") { return r }
        if let minutes = Int(r) {
            return runtimeText(totalMinutes: minutes)
        }
        return r
    }

    static func genreList(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return [] }
        return raw
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Safari sheet

/// In-app Safari presenter for trailer links (moved here from
/// the retired Matches surfaces, which originally housed it).
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
