import SwiftUI

enum ContentRating {
    /// C9 one-locale law (finisher wiring): bound to the APP's chosen
    /// language (`AppTheme.appLocale`), never the device locale.
    /// Computed per access so an in-app language change rebinds it —
    /// a once-created static formatter would keep the old locale.
    private static var roundedFormatter: NumberFormatter {
        let f = NumberFormatter()
        f.locale = AppTheme.appLocale
        f.numberStyle = .decimal
        f.maximumFractionDigits = 1
        // Build 95 (TYPO): exactly ONE decimal everywhere — was
        // minimum 0, so a whole-number score rendered "8" here
        // while the detail hero's "%.1f" chip rendered "8.0" for
        // the same movie. Minimum 1 makes this formatter (the
        // single source behind RatingLabel, PosterRatingBadge and
        // the ranking display text) match the hero.
        f.minimumFractionDigits = 1
        f.roundingMode = .halfUp
        return f
    }

    /// Parses the panel `rating` field as a 0–10 score. The field is, in the Xtream
    /// contract, a TMDB-style 0–10 average; but some panels fill the same
    /// field with a vote count ("602") or a percentage ("63.3"). These cannot be converted
    /// to a score — a value whose scale cannot be verified is NOT RESCALED; the score
    /// is treated as absent. Only numeric values in the (0, 10] range are valid.
    static func parseRating10(_ rating: String?) -> Double? {
        guard let r = rating?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty else { return nil }
        let forParse = r.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(forParse), value > 0, value <= 10 else { return nil }
        return value
    }

    /// The SINGLE normalization point: the display and the "Top/Popular" ranking use the same
    /// value. First the API's special 0–5 field (`rating_5based`) —
    /// it is verified and carried ×2 onto the 0–10 axis; if out of range, it falls back to the panel `rating`
    /// text; if that is also outside (0, 10], there is no score (nil).
    static func normalizedRating10(rating: String?, rating5Based: Double?) -> Double? {
        if let five = rating5Based, five > 0, five <= 5 {
            return five * 2
        }
        return parseRating10(rating)
    }

    /// Build 98 (C): the RANKING tier of a normalized score — the
    /// ordering half of the placeholder problem. Providers stamp
    /// `rating_5based = 5` (and/or `rating = "10"`) as a placeholder
    /// on a large share of the catalog; both normalize to exactly
    /// 10.0 here, so every rating-sorted surface (Top Rated, hero
    /// pools, the genre grid) filled with the placeholder block
    /// while real 8s and 9s ranked below it. Tier 0: a real sub-10
    /// score. Tier 1: the exact-10.0 block. Tier 2: no score.
    /// Ranking sorts by (tier, value desc); if a pool holds ONLY
    /// tier-1 items they still fill it, in value order — nothing
    /// is hidden. DISPLAY IS NEVER AFFECTED: badges and detail
    /// pages keep showing the provider's number verbatim, and this
    /// function is never called from a display path.
    static func rankingTier(normalizedValue: Double?) -> Int {
        guard let value = normalizedValue else { return 2 }
        return value == 10.0 ? 1 : 0
    }

    /// We do not show scores that are empty, non-numeric, or outside the (0, 10] range.
    /// Valid values are rounded to a single decimal place
    /// (ör. 6.665 → 6.7).
    static func displayText(_ rating: String?) -> String? {
        guard let value = parseRating10(rating) else { return nil }
        return roundedFormatter.string(from: NSNumber(value: value))
    }

    /// Round 5: display form of the NORMALIZED value (the same number the
    /// Top/Popular rankings sort by), so a ranked card can never show a
    /// different score than the one that earned its rank — including the
    /// `rating_5based`-only records `displayText` alone would miss.
    static func normalizedDisplayText(rating: String?, rating5Based: Double?) -> String? {
        guard let value = normalizedRating10(rating: rating, rating5Based: rating5Based) else { return nil }
        return roundedFormatter.string(from: NSNumber(value: value))
    }
}

// MARK: - Rating provenance (Build 96, TMDB-ready)

/// Where a score came from. Until Build 96 every displayed score
/// was silently the provider/panel's own number — the "Top Movies"
/// wall of ★10.0s (b95-gaps, Movies #1) is what unlabelled
/// provenance looks like. This is the attribution channel the
/// rating path never had.
enum RatingSource: String, Equatable {
    /// The Xtream panel's own `rating` / `rating_5based` fields.
    case provider
    /// TMDB's `vote_average` / `vote_count` for the record's
    /// stored `tmdbId`, via `TMDBClient`.
    case tmdb
}

/// A normalized 0–10 score WITH its provenance and its vote
/// evidence, so a surface can label where a number came from
/// instead of presenting every score as if it were the same kind
/// of fact. Carrying the source alongside the value — never
/// rendering one source's value under another's name — is the
/// honesty rule this type exists to enforce.
struct SourcedRating: Equatable {
    let value10: Double
    let source: RatingSource
    /// The vote count behind the score, when the source carries
    /// one. Provider records have no vote field in the Xtream
    /// contract, so provider ratings are always nil here — a
    /// count is never invented for them.
    let voteCount: Int?

    /// The score in the app's ONE display format (app-locale,
    /// exactly one decimal — the same formatter behind
    /// `RatingLabel` / `PosterRatingBadge`).
    var displayText: String? {
        ContentRating.displayText(value10: value10)
    }
}

extension ContentRating {
    /// Formats an already-normalized 0–10 value with the ONE
    /// formatter. Fail-closed like `parseRating10`: a value
    /// outside (0, 10] formats as absent.
    static func displayText(value10: Double) -> String? {
        guard value10 > 0, value10 <= 10 else { return nil }
        return roundedFormatter.string(from: NSNumber(value: value10))
    }

    /// The provider record's rating as a sourced rating — built
    /// ON `normalizedRating10`, so the value a surface labels
    /// "provider" is by construction the same value the display
    /// and the Top/Popular rankings already use.
    static func sourcedRating(rating: String?, rating5Based: Double?) -> SourcedRating? {
        guard let value = normalizedRating10(rating: rating, rating5Based: rating5Based) else { return nil }
        return SourcedRating(value10: value, source: .provider, voteCount: nil)
    }

    /// A TMDB vote average as a sourced rating. Fail-closed with
    /// the app's own rules (TMDB documents `vote_average` only as
    /// a number, so the app's (0, 10] validity rule governs): an
    /// out-of-range average, or a score with zero recorded votes,
    /// is treated as absent — never rescaled, never rounded into
    /// existence.
    static func tmdbSourcedRating(voteAverage: Double?, voteCount: Int?) -> SourcedRating? {
        guard let average = voteAverage, average > 0, average <= 10,
              let count = voteCount, count > 0 else { return nil }
        return SourcedRating(value10: average, source: .tmdb, voteCount: count)
    }
}

struct RatingLabel: View {
    let rating: String?
    /// Build 96 (Detail #18): the record's `rating_5based` when
    /// the caller has it, so this label renders the ONE normalized
    /// value (`normalizedDisplayText`) the hero and the rankings
    /// use — previously it read the raw `rating` string only, so
    /// a title whose score lives solely in `rating_5based` showed
    /// a star in its hero and NO rating in its Editions row, and
    /// an out-of-range raw value could show here while the hero
    /// correctly hid it. Callers without a 5-based field (episode
    /// rows) pass nothing and keep the raw-only behaviour, which
    /// is the only truth their record carries.
    var rating5Based: Double? = nil
    var style: Style = .compact

    enum Style {
        case compact
        case standard
    }

    var body: some View {
        if let text = ContentRating.normalizedDisplayText(rating: rating, rating5Based: rating5Based) {
            // Build 95 (beauty): tighter star-to-number pairing
            // (3 pt), the star at full gold instead of a washed
            // 0.95, the number in primary at 0.85 with tabular
            // digits and a semibold standard cut — the rating
            // reads as one crisp unit in rows and on the hero's
            // fallback path alike.
            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(iconFont)
                    .foregroundStyle(AppTheme.ratingGold)
                Text(text)
                    .font(textFont)
                    .foregroundStyle(.primary.opacity(0.85))
                    .monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
    }

    private var iconFont: Font {
        switch style {
        case .compact: return .caption2.weight(.semibold)
        case .standard: return .caption.weight(.semibold)
        }
    }

    private var textFont: Font {
        switch style {
        case .compact: return .caption2.weight(.semibold)
        case .standard: return .caption.weight(.semibold)
        }
    }
}

/// Build 95 (dedup): the ONE on-artwork rating capsule — gold star
/// (the app's one rating token) + the normalized value on the shared
/// dark capsule. Takes already-normalized display TEXT so callers
/// that resolved the value through `ContentRating.normalizedDisplayText`
/// render it directly. `PosterRatingBadge` (raw-string entry point)
/// and `PosterCardView`'s on-poster chip both render through this
/// single implementation — previously each hand-rolled the same
/// HStack/padding/capsule, and the badge's star was white while
/// every other rating surface in the app uses the gold token.
struct RatingCapsule: View {
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppTheme.ratingGold)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

/// A dark translucent badge for the top-right corner of the poster / cover image.
struct PosterRatingBadge: View {
    /// The resolved display text, computed ONCE by the initializer —
    /// the body never re-derives it.
    private let text: String?

    /// Raw panel-rating form: the string is validated and formatted
    /// through `ContentRating.displayText` (nil hides the badge).
    init(rating: String?) {
        text = ContentRating.displayText(rating)
    }

    /// Pre-normalized form (B95-errors, Movies): callers that already
    /// hold the ONE normalized display text
    /// (`ContentRating.normalizedDisplayText`) pass it here verbatim.
    /// The old call sites fed that FORMATTED string into
    /// `init(rating:)`, which re-parsed it as a raw value — a lossy
    /// round-trip: the formatter binds to the app locale, so under a
    /// locale whose digits are not Latin (Arabic: "٧٫٩") or whose
    /// decimal separator `parseRating10` cannot read back, the
    /// re-parse returned nil and the badge silently vanished on
    /// exactly the surfaces using this form (VODStreamCard on Home's
    /// Most Popular shelf and Favorites), while PosterCardView
    /// surfaces — which render the same text directly — kept theirs.
    init(normalizedText: String?) {
        if let normalizedText, !normalizedText.isEmpty {
            text = normalizedText
        } else {
            text = nil
        }
    }

    var body: some View {
        if let text {
            RatingCapsule(text: text)
        }
    }
}
