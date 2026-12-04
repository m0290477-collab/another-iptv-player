import SwiftUI

// MARK: - Strong design system (build 103)
//
// Black-and-gold language adopted from the owner-approved Strong-style
// mockups (~/workspace/superx-103-mockups): flat pure-black background,
// charcoal surfaces, one gold gradient accent — active tab / chips / Play /
// focus states carry black text on gold. Very large white bold headings with
// gray count subtitles, gold section ticks with dark count badges, poster
// year badges in gold, settings in grouped charcoal cards with gold toggles.
// This file keeps the build-102 component API (type/member names unchanged)
// so every screen restyles through these tokens/components alone.

extension Color {
    init(ondoHex hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

enum Ondo {
    static let bg = Color.black
    static let surface = Color(ondoHex: 0x1E1E22)
    static let surfaceRaised = Color(ondoHex: 0x2C2C31)
    static let surfaceSoft = Color.white.opacity(0.07)
    static let hairline = Color.white.opacity(0.10)
    static let textPrimary = Color.white
    static let textSecondary = Color(ondoHex: 0xA9A9B1)
    static let textTertiary = Color(ondoHex: 0x6E6E77)
    static let accentStart = Color(ondoHex: 0xFFD34D)
    static let accentEnd = Color(ondoHex: 0xF08C0A)
    static let liveRed = Color(ondoHex: 0xFF5040)
    static let gold = Color(ondoHex: 0xFFC24B)

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd], startPoint: .leading, endPoint: .trailing)
    }

    static let heroRadius: CGFloat = 26
    static let cardRadius: CGFloat = 16
    static let posterRadius: CGFloat = 12
    static let tileRadius: CGFloat = 14

    /// Bottom clearance so scroll content clears the floating tab bar.
    static let tabClearance: CGFloat = 104
}

extension View {
    /// Pure black page background used by every screen.
    func ondoBackground() -> some View {
        background(Ondo.bg.ignoresSafeArea())
    }

    /// Reserves space at the bottom of a scrollable root for the tab bar.
    func ondoTabClearance() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: Ondo.tabClearance)
        }
    }
}

extension Notification.Name {
    /// Posted by header search buttons; DashboardView observes it and
    /// switches to the Search tab (keeps Search reachable with the
    /// Home · Live · Movies · Series · Settings tab set).
    static let superXOpenSearch = Notification.Name("superXOpenSearch")
}

// MARK: - Section header (gold tick + bold white title + count badge)

struct OndoSectionHeader: View {
    let title: String
    var count: Int? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Ondo.accentGradient)
                .frame(width: 4, height: 21)
            Text(title)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(Ondo.textPrimary)
                .lineLimit(1)
            if let count {
                Text("\(count)")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Ondo.gold)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Ondo.surfaceRaised, in: Capsule())
            }
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ondo.gold)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Page title (tab roots: very large bold white)

struct OndoPageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 34, weight: .bold, design: .rounded))
            .foregroundStyle(Ondo.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

// MARK: - Pill chip rail (categories / filters; active = gold)

struct OndoChipRail: View {
    let items: [(id: String, title: String)]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(items, id: \.id) { item in
                    let isSelected = selection == item.id
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { selection = item.id }
                    } label: {
                        Text(item.title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.black : Ondo.textSecondary)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background {
                                if isSelected {
                                    Capsule().fill(Ondo.accentGradient)
                                } else {
                                    Capsule().fill(Ondo.surface)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

// MARK: - Segmented pills (seasons / favorite types / download filters)

struct OndoSegmentedPills: View {
    let items: [(id: String, title: String)]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 9) {
            ForEach(items, id: \.id) { item in
                let isSelected = selection == item.id
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { selection = item.id }
                } label: {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.black : Ondo.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background {
                            if isSelected {
                                Capsule().fill(Ondo.accentGradient)
                            } else {
                                Capsule().fill(Ondo.surface)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Progress bar (gold)

struct OndoProgressBar: View {
    let fraction: Double
    var height: CGFloat = 3.5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule()
                    .fill(Ondo.accentGradient)
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}

// MARK: - Rating chip (on-image, dark pill, gold star)

struct OndoRatingChip: View {
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Ondo.gold)
            Text(text)
                .font(.system(size: 11.5, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.black.opacity(0.55), in: Capsule())
    }
}

// MARK: - Poster cell (rounded poster, gold year badge, title + meta BELOW)

struct OndoPosterCell: View {
    let imageURL: URL?
    let title: String
    var subtitle: String? = nil
    var yearBadge: String? = nil
    var progress: Double? = nil
    var showFavoriteBadge: Bool = false
    var iconName: String = "film"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geo in
                let w = geo.size.width
                let h = w * 1.5
                ZStack(alignment: .bottom) {
                    CachedImage(
                        url: imageURL,
                        width: w,
                        height: h,
                        cornerRadius: Ondo.posterRadius,
                        contentMode: .fill,
                        iconName: iconName,
                        loadProfile: .grid
                    )
                    if showFavoriteBadge {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .background(Color.black.opacity(0.55), in: Circle())
                                    .padding(7)
                            }
                            Spacer()
                        }
                        .frame(width: w, height: h)
                    }
                    if let yearBadge, !yearBadge.isEmpty, progress == nil {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                Text(yearBadge)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Ondo.accentGradient, in: Capsule())
                                    .padding(6)
                            }
                        }
                        .frame(width: w, height: h)
                    }
                    if let progress, progress > 0 {
                        OndoProgressBar(fraction: progress)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)
                    }
                }
                .frame(width: w, height: h)
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)

            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Ondo.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 7)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Ondo.textSecondary)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
        }
    }
}

// MARK: - Play / Resume primary button (gold, black text)

struct OndoPlayButton: View {
    let title: String
    var icon: String = "play.fill"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .bold))
                Text(title)
                    .font(.system(size: 16.5, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Ondo.accentGradient, in: Capsule())
            .shadow(color: Ondo.accentEnd.opacity(0.45), radius: 14, y: 5)
        }
        .buttonStyle(.plain)
    }
}

/// Compact Play pill for hero cards (sits next to a secondary pill).
struct OndoHeroPlayLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "play.fill")
                .font(.system(size: 13, weight: .bold))
            Text(title)
                .font(.system(size: 15.5, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 24)
        .frame(height: 46)
        .background(Ondo.accentGradient, in: Capsule())
        .shadow(color: Ondo.accentEnd.opacity(0.45), radius: 12, y: 4)
    }
}

struct OndoHeroSecondaryLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .frame(height: 46)
        .background(Color.white.opacity(0.22), in: Capsule())
    }
}

// MARK: - Circular action (detail screens)

struct OndoCircleAction: View {
    let icon: String
    let label: String
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(isActive ? Ondo.accentEnd : .white)
                    .frame(width: 54, height: 54)
                    .background(Ondo.surface, in: Circle())
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Ondo.textSecondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Meta chip (quality / format — only where real data exists)

struct OndoMetaChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Ondo.textPrimary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.white.opacity(0.38), lineWidth: 1)
            )
    }
}

// MARK: - Live badge (red pill)

struct OndoLiveBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color.white)
                .frame(width: 6, height: 6)
            Text(L("epg.detail.live_badge"))
                .font(.system(size: 10.5, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Ondo.liveRed, in: Capsule())
    }
}

// MARK: - Header icon button (charcoal rounded square)

struct OndoHeaderIconButton: View {
    let icon: String
    var badge: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Ondo.textPrimary)
                .frame(width: 42, height: 42)
                .background(Ondo.surfaceRaised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if badge {
                        Circle()
                            .fill(Ondo.liveRed)
                            .frame(width: 8, height: 8)
                            .offset(x: -4, y: 4)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Avatar (account initial, gold)

struct OndoAvatar: View {
    let name: String
    var size: CGFloat = 30

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
            .foregroundStyle(.black)
            .frame(width: size, height: size)
            .background(Ondo.accentGradient, in: Circle())
    }
}

// MARK: - Wordmark (gold flame + SUPER white / X gold)

struct OndoWordmark: View {
    var fontSize: CGFloat = 17

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "flame.fill")
                .font(.system(size: fontSize + 3, weight: .bold))
                .foregroundStyle(Ondo.accentGradient)
                .shadow(color: Ondo.accentEnd.opacity(0.5), radius: 8, y: 2)
            HStack(spacing: 0) {
                Text("SUPER ")
                    .foregroundStyle(Ondo.textPrimary)
                Text("X")
                    .foregroundStyle(Ondo.accentGradient)
            }
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
        }
    }
}

// MARK: - Bottom tab bar (floating charcoal bar, gold pill active tab)

struct OndoTabItem: Identifiable {
    let value: Int
    let icon: String
    let title: String
    var id: Int { value }
}

struct OndoTabBar: View {
    let items: [OndoTabItem]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isActive = selection == item.value
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selection = item.value
                    }
                } label: {
                    Group {
                        if isActive {
                            HStack(spacing: 6) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 17, weight: .bold))
                                Text(item.title)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Ondo.accentGradient, in: Capsule())
                            .shadow(color: Ondo.accentEnd.opacity(0.5), radius: 12, y: 4)
                        } else {
                            VStack(spacing: 3) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 19, weight: .medium))
                                Text(item.title)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Ondo.textTertiary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color(ondoHex: 0x26262B))
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.6), radius: 18, y: 8)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }
}

// MARK: - Metadata rows (detail screens: gray label / white value)

struct OndoMetaRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Text(label)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Ondo.textSecondary)
                .frame(width: 92, alignment: .leading)
            Text(value)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Ondo.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
