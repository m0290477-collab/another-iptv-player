import SwiftUI
import UIKit

// MARK: - Shahid-style building blocks (shahid-style branch)
//
// Presentation-only pieces of the streaming restyle. Every color
// reads from `AppTheme` (whose raw values live in
// `AppTheme.Palette`), every animation routes through
// `Motion.animate` so Reduce Motion / motion-off collapse it.
// Nothing here loads, stores or invents content: each view renders
// exactly the values its caller passes in from the user's own
// Xtream / M3U catalog.

// MARK: X wordmark

/// crimson-bold: the heavy condensed uppercase "SUPER X" wordmark —
/// "SUPER" in the primary text color, the "X" in the active red
/// #FF4D5E.
struct XWordmark: View {
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: size * 0.18) {
            Text(verbatim: "SUPER").foregroundStyle(.primary)
            Text(verbatim: "X").foregroundStyle(AppTheme.activeTab)
        }
            .font(.system(size: size, weight: .black).width(.condensed))
            .latinBrandTracking(0.02 * size)
            .lineLimit(1)
            .fixedSize()
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel("Super X")
    }
}

// MARK: Crimson Bold heading

extension View {
    /// crimson-bold: the HEAVY condensed heading treatment (section
    /// titles, hero titles) with slight tracking. Uppercasing is done
    /// on the string by the caller (`crimsonUpper`).
    /// Tracking is applied only when `text` has no connected-script
    /// (Arabic/Hebrew…) characters — tracking breaks Arabic joins
    /// (the C9 law).
    func crimsonHeading(size: CGFloat, weight: Font.Weight = .black, text: String? = nil) -> some View {
        let tracked = text.map { $0.crimsonIsTrackable } ?? true
        return self
            .font(.system(size: size, weight: weight).width(.condensed))
            .latinBrandTracking(tracked ? 0.04 * size : 0)
    }
}

extension String {
    /// crimson-bold: uppercase in the app's chosen locale.
    var crimsonUpper: String { uppercased(with: AppTheme.appLocale) }

    /// crimson-bold: true when the string has no right-to-left /
    /// connected-script characters, so letter tracking is safe.
    var crimsonIsTrackable: Bool {
        !unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: return true
            default: return false
            }
        }
    }
}

// MARK: Tab bar icon with the active dot

/// Builds the tab-bar glyph images. UIKit tab items only accept an
/// image + title, so the active-tab dot is drawn INTO the selected
/// glyph image (template-rendered, so the bar's selected tint — the
/// accent red — colors glyph and dot together). Selected and
/// unselected images share one canvas size, so selecting a tab never
/// shifts its layout.
enum ShahidTabIcon {
    private static var cache: [String: UIImage] = [:]

    private static let glyphSide: CGFloat = 24
    private static let dotSide: CGFloat = 5
    private static let dotGap: CGFloat = 3

    /// `asset` names a template glyph in the asset catalog;
    /// `systemName` an SF Symbol (used when `asset` is nil).
    static func image(asset: String? = nil, systemName: String? = nil, selected: Bool) -> UIImage {
        let key = "\(asset ?? "-")|\(systemName ?? "-")|\(selected ? 1 : 0)"
        if let hit = cache[key] { return hit }

        var base: UIImage?
        if let asset {
            base = UIImage(named: asset)
        } else if let systemName {
            base = UIImage(
                systemName: systemName,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
            )
        }

        let canvas = CGSize(width: glyphSide, height: glyphSide + dotGap + dotSide)
        let renderer = UIGraphicsImageRenderer(size: canvas)
        let drawn = renderer.image { _ in
            if let base {
                let inked = base.withTintColor(.black, renderingMode: .alwaysOriginal)
                let source = base.size
                if source.width > 0, source.height > 0 {
                    let scale = min(glyphSide / source.width, glyphSide / source.height)
                    let w = source.width * scale
                    let h = source.height * scale
                    inked.draw(in: CGRect(x: (glyphSide - w) / 2, y: (glyphSide - h) / 2, width: w, height: h))
                }
            }
            if selected {
                UIColor.black.setFill()
                UIBezierPath(ovalIn: CGRect(
                    x: (glyphSide - dotSide) / 2,
                    y: glyphSide + dotGap,
                    width: dotSide,
                    height: dotSide
                )).fill()
            }
        }
        let result = drawn.withRenderingMode(.alwaysTemplate)
        cache[key] = result
        return result
    }
}

// MARK: Category pills (Home top bar)

/// One pill of the Home top bar's category row
/// (Home / Series / Movies / Live).
struct ShahidCategoryPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: {
            Haptics.selection()
            action()
        }) {
            Text(title.crimsonUpper)
                .crimsonHeading(size: 14, weight: .heavy, text: title)
                .foregroundStyle(isSelected ? Color.white : AppTheme.textSecondary)
                .padding(.horizontal, 16)
                .frame(minHeight: 34)
                .background(
                    Capsule().fill(isSelected ? AppTheme.accentRed : AppTheme.elevated)
                )
                .contentShape(Capsule())
                .frame(minHeight: 44)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: LIVE badge

/// The red LIVE badge for live-channel cards (the reserved
/// `AppTheme.live` red — the one place red appears).
struct ShahidLiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(Color.white)
                .frame(width: 5, height: 5)
            Text(L("player.live_badge"))
                .font(.caption2.weight(.heavy))
                .latinBrandTracking(0.6)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(AppTheme.live))
        .accessibilityLabel(L("dashboard.live"))
    }
}

// MARK: Top 10 numeral

/// A ranked card: the big outlined numeral sits behind the poster's
/// leading edge (the poster is the caller's existing card).
struct ShahidTop10Item<Card: View>: View {
    let rank: Int
    let posterHeight: CGFloat
    @ViewBuilder let card: () -> Card

    var body: some View {
        HStack(alignment: .bottom, spacing: rank >= 10 ? -30 : -22) {
            ShahidOutlinedNumeral(text: "\(rank)", height: posterHeight * 0.78)
                .zIndex(0)
            card()
                .zIndex(1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(rank)")
    }
}

/// The outlined numeral: black fill with a gray stroke, drawn by
/// layering the glyph offset in eight directions under a black copy
/// (SwiftUI `Text` has no native stroke on iOS 18).
struct ShahidOutlinedNumeral: View {
    let text: String
    let height: CGFloat

    private var fontSize: CGFloat { height * 1.15 }
    private let stroke: CGFloat = 2
    private let strokeColor = AppTheme.accentRed

    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let angle = Double(i) * .pi / 4
                glyph
                    .foregroundStyle(strokeColor)
                    .offset(x: CGFloat(cos(angle)) * stroke, y: CGFloat(sin(angle)) * stroke)
            }
            glyph.foregroundStyle(AppTheme.background)
        }
        .frame(height: height, alignment: .bottom)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityHidden(true)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var glyph: some View {
        Text(text)
            .font(.system(size: fontSize, weight: .heavy))
            .latinBrandTracking(-0.08 * fontSize)
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: Section title

/// Row title in the streaming style: white, body-semibold, with an
/// optional red "See all" link supplied by the caller.
struct ShahidRowTitle: View {
    let title: String

    var body: some View {
        Text(title.crimsonUpper)
            .crimsonHeading(size: 22, text: title)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Full-bleed hero slide

/// One slide of Home's full-bleed hero: edge-to-edge art with a
/// bottom fade into the black base, the centered title, a tags line,
/// the red "Watch Now" button and the gray "+ My List" button.
/// The art chain is poster first (aspect-fill — a 2:3 poster on a
/// ~0.7 hero crops only a sliver at the sides), backdrop second, the
/// CachedImage placeholder last. All values come from the caller.
struct ShahidHeroSlide: View {
    let title: String
    let tags: String?
    let ratingText: String?
    let posterURL: URL?
    let backdropURL: URL?
    let iconName: String
    let width: CGFloat
    let height: CGFloat
    let isInMyList: Bool
    let onPlay: () -> Void
    let onDetails: () -> Void
    let onToggleMyList: () -> Void

    @State private var posterFailed = false
    @State private var backdropFailed = false

    private var artURL: URL? {
        if let posterURL, !posterFailed { return posterURL }
        if let backdropURL, !backdropFailed { return backdropURL }
        return nil
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Button(action: onDetails) {
                CachedImage(
                    url: artURL,
                    width: width,
                    height: height,
                    cornerRadius: 0,
                    contentMode: .fill,
                    iconName: iconName,
                    loadProfile: .high,
                    title: title,
                    onLoadFailed: {
                        if artURL == posterURL, posterURL != nil {
                            posterFailed = true
                        } else {
                            backdropFailed = true
                        }
                    }
                )
                .frame(width: width, height: height)
                .clipped()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)

            // Bottom fade into the black base (prototype:
            // transparent 30% → 60% black at 62% → solid at 96%).
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.30),
                    .init(color: AppTheme.background.opacity(0.6), location: 0.62),
                    .init(color: AppTheme.background, location: 0.96)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(width: width, height: height)
            .allowsHitTesting(false)

            VStack(spacing: 10) {
                Text(title.crimsonUpper)
                    .crimsonHeading(size: 40, text: title)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .shadow(color: AppTheme.textOnArtShadow, radius: 16, y: 4)

                if tags != nil || ratingText != nil {
                    HStack(spacing: 6) {
                        if let ratingText {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.ratingGold)
                            Text(ratingText)
                        }
                        if ratingText != nil, tags != nil {
                            Text("•").foregroundStyle(.white.opacity(0.6))
                        }
                        if let tags {
                            Text(tags)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                }

                HStack(spacing: 10) {
                    Button(action: onPlay) {
                        Label(L("shahid.watch_now"), systemImage: "play.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(BrandPrimaryButtonStyle())

                    Button(action: onToggleMyList) {
                        Label(L("shahid.my_list_button"), systemImage: isInMyList ? "checkmark" : "plus")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(GlassSecondaryButtonStyle())
                    .accessibilityValue(isInMyList ? L("favorites.remove") : L("favorites.add"))
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 22)
        }
        .frame(width: width, height: height)
        .clipped()
    }
}

// MARK: Poster → detail zoom (iOS 18 navigation zoom transition)

extension View {
    /// Marks a poster as the source of the poster → detail zoom.
    /// Off under Reduce Motion / motion-off (plain push instead).
    @ViewBuilder
    func shahidZoomSource(id: some Hashable, in namespace: Namespace.ID, reduceMotion: Bool) -> some View {
        if reduceMotion || Motion.animate(.default) == nil {
            self
        } else {
            self.matchedTransitionSource(id: id, in: namespace)
        }
    }

    /// Applies the matching zoom on the pushed detail screen.
    @ViewBuilder
    func shahidZoomDestination(id: some Hashable, in namespace: Namespace.ID, reduceMotion: Bool) -> some View {
        if reduceMotion || Motion.animate(.default) == nil {
            self
        } else {
            self.navigationTransition(.zoom(sourceID: id, in: namespace))
        }
    }
}
