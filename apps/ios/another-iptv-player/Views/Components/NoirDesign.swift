import SwiftUI

// MARK: - Noir Editorial design system (build 101)
//
// Near-black editorial look from the approved v2 mockups: full-bleed imagery,
// oversized display type, mono micro-labels, hairline dividers, a floating
// glass dock and the #FF6A2B → #FF3D2E accent gradient with the flame mark.

extension Color {
    init(noirHex hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

enum Noir {
    // Build 102: pure black so the kept Settings hub sits on the same
    // background as the Ondo-styled screens.
    static let bg = Color.black
    static let panel = Color(noirHex: 0x141419)
    static let tile = Color(noirHex: 0x1E1E26)
    static let hairline = Color.white.opacity(0.09)
    static let glassFill = Color(noirHex: 0x121218, opacity: 0.55)
    static let glassBorder = Color.white.opacity(0.13)
    static let microGray = Color(noirHex: 0x9A9AA5)
    static let inactive = Color(noirHex: 0x8B8B96)
    static let accentStart = Color(noirHex: 0xFF6A2B)
    static let accentEnd = Color(noirHex: 0xFF3D2E)
    static let liveRed = Color(noirHex: 0xFF5040)
    static let gold = Color(noirHex: 0xFFC24B)
    static let textPrimary = Color(noirHex: 0xF5F5F7)

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd], startPoint: .leading, endPoint: .trailing)
    }

    /// Bottom clearance so scroll content is never hidden behind the dock.
    static let dockClearance: CGFloat = 92
}

extension View {
    /// Near-black page background used by every Noir screen.
    func noirBackground() -> some View {
        background(Noir.bg.ignoresSafeArea())
    }

    /// Reserves space at the bottom of a scrollable root for the floating dock.
    func noirDockClearance() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: Noir.dockClearance)
        }
    }
}

// MARK: - Micro label

struct NoirMicroLabel: View {
    let text: String
    var accent: Bool = false
    var size: CGFloat = 10

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .bold))
            .tracking(2.2)
            .textCase(.uppercase)
            .foregroundStyle(accent ? Noir.accentStart : Noir.microGray)
            .lineLimit(1)
    }
}

// MARK: - Flame mark + wordmark

struct NoirFlameMark: View {
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: "flame.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Noir.accentGradient)
            .shadow(color: Noir.accentStart.opacity(0.55), radius: 10, y: 3)
    }
}

struct NoirWordmark: View {
    var fontSize: CGFloat = 19

    var body: some View {
        HStack(spacing: 5) {
            NoirFlameMark(size: fontSize + 5)
            HStack(spacing: 0) {
                Text("SUPER ")
                    .foregroundStyle(Noir.textPrimary)
                Text("X")
                    .foregroundStyle(Noir.accentGradient)
            }
            .font(.system(size: fontSize, weight: .black))
            .tracking(-0.5)
        }
    }
}

// MARK: - Page header (micro line + oversized title)

struct NoirPageHeader<Trailing: View>: View {
    let micro: String?
    var microAccent: Bool = false
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                if let micro {
                    HStack(spacing: 6) {
                        if microAccent {
                            Circle()
                                .fill(Noir.liveRed)
                                .frame(width: 6, height: 6)
                        }
                        NoirMicroLabel(text: micro, accent: microAccent)
                    }
                }
                Text(title)
                    .font(.system(size: 46, weight: .black))
                    .tracking(-1.2)
                    .textCase(.uppercase)
                    .foregroundStyle(Noir.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 20)
    }
}

extension NoirPageHeader where Trailing == EmptyView {
    init(micro: String?, microAccent: Bool = false, title: String) {
        self.init(micro: micro, microAccent: microAccent, title: title, trailing: { EmptyView() })
    }
}

// MARK: - Section header ("CONTINUE" + orange SEE ALL)

struct NoirSectionHeader: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 23, weight: .black))
                .tracking(-0.4)
                .textCase(.uppercase)
                .foregroundStyle(Noir.textPrimary)
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.6)
                        .textCase(.uppercase)
                        .foregroundStyle(Noir.accentStart)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Category rail (editorial text tabs with gradient underline)

struct NoirCategoryRail: View {
    let items: [(id: String, title: String)]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(items, id: \.id) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { selection = item.id }
                    } label: {
                        VStack(spacing: 7) {
                            Text(item.title)
                                .font(.system(size: 13.5, weight: selection == item.id ? .heavy : .semibold))
                                .foregroundStyle(selection == item.id ? Noir.textPrimary : Noir.inactive)
                                .lineLimit(1)
                            Rectangle()
                                .fill(selection == item.id ? Noir.accentGradient : LinearGradient(colors: [.clear], startPoint: .leading, endPoint: .trailing))
                                .frame(height: 2.5)
                                .clipShape(Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

// MARK: - Glass icon button (header actions)

struct NoirGlassIconButton: View {
    let icon: String
    var iconColor: Color = Noir.textPrimary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
                .background(Color.black.opacity(0.25), in: Circle())
                .overlay(Circle().strokeBorder(Noir.glassBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Live badge

struct NoirLiveBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Noir.liveRed)
                .frame(width: 6, height: 6)
                .shadow(color: Noir.liveRed.opacity(0.8), radius: 4)
            Text(L("epg.detail.live_badge"))
                .font(.system(size: 10, weight: .bold))
                .tracking(1.8)
                .foregroundStyle(Noir.liveRed)
        }
    }
}

// MARK: - Gradient progress rule

struct NoirGradientProgress: View {
    let fraction: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.16))
                Rectangle()
                    .fill(Noir.accentGradient)
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}

// MARK: - Ghost numeral (Trending / episode rows)

struct NoirGhostNumber: View {
    let value: Int
    var size: CGFloat = 44
    var highlighted: Bool = false

    var body: some View {
        Text("\(value)")
            .font(.system(size: size, weight: .black))
            .foregroundStyle(highlighted ? Noir.accentStart.opacity(0.95) : Color.white.opacity(0.30))
            .lineLimit(1)
    }
}

// MARK: - Poster cell (edge-to-edge wall + shelves)

struct NoirPosterCell: View {
    let imageURL: URL?
    let title: String
    var year: String? = nil
    var ratingText: String? = nil
    var progress: Double? = nil
    var showFavoriteBadge: Bool = false
    var iconName: String = "film"
    var cornerRadius: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = w * 1.42
            ZStack(alignment: .bottomLeading) {
                CachedImage(
                    url: imageURL,
                    width: w,
                    height: h,
                    cornerRadius: cornerRadius,
                    contentMode: .fill,
                    iconName: iconName,
                    loadProfile: .grid
                )

                LinearGradient(
                    colors: [.clear, .black.opacity(0.55), .black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: h * 0.52)
                .frame(maxHeight: .infinity, alignment: .bottom)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        if showFavoriteBadge {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                        } else if let year, !year.isEmpty {
                            Text(year)
                                .font(.system(size: 9, weight: .heavy))
                                .tracking(1.2)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                        }
                        Spacer()
                        if let ratingText, !ratingText.isEmpty {
                            HStack(spacing: 2.5) {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 8, weight: .bold))
                                Text(ratingText)
                                    .font(.system(size: 9.5, weight: .heavy))
                            }
                            .foregroundStyle(Noir.gold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    Spacer()
                    Text(title)
                        .font(.system(size: 11.5, weight: .heavy))
                        .textCase(.uppercase)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.65), radius: 6, y: 2)
                        .padding(.horizontal, 9)
                        .padding(.bottom, progress != nil ? 10 : 9)
                }
                .frame(width: w, height: h)
                .padding(.top, 7)

                if let progress, progress > 0 {
                    NoirGradientProgress(fraction: progress)
                        .frame(width: w)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .aspectRatio(1 / 1.42, contentMode: .fit)
    }
}

// MARK: - Floating glass dock

struct NoirDockItem: Identifiable {
    let value: Int
    let icon: String
    let title: String
    var id: Int { value }
}

struct NoirDock: View {
    let items: [NoirDockItem]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                let isActive = selection == item.value
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                        selection = item.value
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: item.icon)
                            .font(.system(size: 20, weight: .semibold))
                        if isActive {
                            Text(item.title)
                                .font(.system(size: 11.5, weight: .heavy))
                                .tracking(0.4)
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isActive ? Color.white : Noir.inactive)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background {
                        if isActive {
                            Capsule()
                                .fill(Noir.accentGradient)
                                .shadow(color: Noir.accentEnd.opacity(0.4), radius: 9, y: 4)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .layoutPriority(isActive ? 1 : 0)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 62)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 31, style: .continuous))
        .background(Color(noirHex: 0x101016, opacity: 0.62), in: RoundedRectangle(cornerRadius: 31, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 31, style: .continuous)
                .strokeBorder(Noir.glassBorder, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.55), radius: 17, y: 7)
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }
}

// MARK: - Account pill (Home header / saved account card avatar)

struct NoirGradientAvatar: View {
    let name: String
    var size: CGFloat = 20

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.5, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Noir.accentGradient, in: Circle())
    }
}

struct NoirAccountPill: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                NoirGradientAvatar(name: name, size: 20)
                Text(name)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Noir.textPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Noir.microGray)
            }
            .padding(.leading, 7)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .background(Color.black.opacity(0.25), in: Capsule())
            .overlay(Capsule().strokeBorder(Noir.glassBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}
