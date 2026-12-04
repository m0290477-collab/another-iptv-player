import SwiftUI

// MARK: - Ondo design system (build 102)
//
// Clean minimal language adopted from the Ondo reference (owner pick):
// pure black background, dark neutral surfaces, big rounded cards and pills,
// white primary text, muted gray secondary, restrained use of the Super X
// red-orange accent — Play / active states only. No ghost numerals, no mono
// micro-labels, no glass dock. This file is the shared spec for the restyle;
// screens use ONLY these tokens/components for the new look.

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
    static let surface = Color(ondoHex: 0x232327)
    static let surfaceRaised = Color(ondoHex: 0x34343A)
    static let surfaceSoft = Color.white.opacity(0.07)
    static let hairline = Color.white.opacity(0.10)
    static let textPrimary = Color.white
    static let textSecondary = Color(ondoHex: 0xA9A9B1)
    static let textTertiary = Color(ondoHex: 0x6E6E77)
    static let accentStart = Color(ondoHex: 0xFF6A2B)
    static let accentEnd = Color(ondoHex: 0xFF3D2E)
    static let liveRed = Color(ondoHex: 0xFF5040)
    static let gold = Color(ondoHex: 0xFFC24B)

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd], startPoint: .leading, endPoint: .trailing)
    }

    static let heroRadius: CGFloat = 26
    static let cardRadius: CGFloat = 16
    static let posterRadius: CGFloat = 12
    static let tileRadius: CGFloat = 14

    /// Bottom clearance so scroll content clears the bottom tab bar.
    static let tabClearance: CGFloat = 86
}

extension View {
    /// Pure black page background used by every Ondo screen.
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
    /// Home · Movies · Series · Live TV · My List tab set).
    static let superXOpenSearch = Notification.Name("superXOpenSearch")
}

// MARK: - Section header (bold white, sentence case)

struct OndoSectionHeader: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(Ondo.textPrimary)
                .lineLimit(1)
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(actionTitle)
                            .font(.system(size: 14, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Ondo.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Page title (tab roots: "Live TV" style)

struct OndoPageTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 32, weight: .bold, design: .rounded))
            .foregroundStyle(Ondo.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

// MARK: - Pill chip rail (categories / filters)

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
                            .foregroundStyle(isSelected ? Color.black : Ondo.textPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(isSelected ? Color.white : Ondo.surface, in: Capsule())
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
                        .foregroundStyle(isSelected ? Color.black : Ondo.textPrimary)
                        .lineLimit(1)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(isSelected ? Color.white : Ondo.surface, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Progress bar (white, Ondo style)

struct OndoProgressBar: View {
    let fraction: Double
    var height: CGFloat = 3.5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.28))
                Capsule()
                    .fill(Color.white)
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}

// MARK: - Rating chip (on-image, dark pill)

struct OndoRatingChip: View {
    let text: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "star.fill")
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 11.5, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(Color.black.opacity(0.55), in: Capsule())
    }
}

// MARK: - Poster cell (rounded poster, title + meta BELOW)

struct OndoPosterCell: View {
    let imageURL: URL?
    let title: String
    var subtitle: String? = nil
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

// MARK: - Play / Resume primary button (Super X red-orange)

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
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Ondo.accentGradient, in: Capsule())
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
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .frame(height: 46)
        .background(Ondo.accentGradient, in: Capsule())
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
                    .foregroundStyle(isActive ? Ondo.accentStart : .white)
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

// MARK: - Live badge

struct OndoLiveBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Ondo.liveRed)
                .frame(width: 7, height: 7)
            Text(L("epg.detail.live_badge"))
                .font(.system(size: 10.5, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(Ondo.liveRed)
        }
    }
}

// MARK: - Header icon button (plain, Ondo style — no glass)

struct OndoHeaderIconButton: View {
    let icon: String
    var badge: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Ondo.textPrimary)
                .frame(width: 40, height: 40)
                .overlay(alignment: .topTrailing) {
                    if badge {
                        Circle()
                            .fill(Ondo.liveRed)
                            .frame(width: 8, height: 8)
                            .offset(x: -3, y: 3)
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Avatar (account initial)

struct OndoAvatar: View {
    let name: String
    var size: CGFloat = 30

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Ondo.accentGradient, in: Circle())
    }
}

// MARK: - Wordmark (flame + SUPER X, restrained)

struct OndoWordmark: View {
    var fontSize: CGFloat = 17

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "flame.fill")
                .font(.system(size: fontSize + 3, weight: .bold))
                .foregroundStyle(Ondo.accentGradient)
            Text("SUPER X")
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .foregroundStyle(Ondo.textPrimary)
        }
    }
}

// MARK: - Bottom tab bar (full-width, Ondo style — NOT a floating dock)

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
        HStack(spacing: 0) {
            ForEach(items) { item in
                let isActive = selection == item.value
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selection = item.value
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.icon)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(isActive ? Ondo.textPrimary : Ondo.textTertiary)
                            .frame(width: 54, height: 30)
                            .background(isActive ? Ondo.surfaceRaised : Color.clear, in: Capsule())
                        Text(item.title)
                            .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? Ondo.textPrimary : Ondo.textTertiary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(
            Ondo.bg
                .overlay(alignment: .top) {
                    Rectangle().fill(Ondo.hairline).frame(height: 0.7)
                }
                .ignoresSafeArea(edges: .bottom)
        )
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
