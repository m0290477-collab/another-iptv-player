import SwiftUI

/// Build 88 (Part 2-A — the owner's Playra pick): the in-player
/// channel list. The CURRENT GROUP's channels as one sequential
/// list under the video: every row carries the channel's
/// POSITIONAL number in the group (the provider supplies no
/// channel numbers — Playra's numbers are positional too), its
/// logo and FULL name; the playing row is highlighted; the header's
/// up/down arrows jump to the previous/next channel in the list;
/// tapping a row selects that channel.
///
/// Standalone component: it owns no playback state. The host
/// passes the group's channels in display order, the playing
/// channel's `streamId`, and a selection callback.
///
/// INTEGRATION POINT (for the main agent): `LivePlayerShell.body`
/// in Views/LiveStreamsView.swift — the ZStack over `PlayerView`
/// where `LiveChannelSidePanel` is presented today
/// (`if showChannelSidePanel, !sections.isEmpty`). Feed it:
///   channels: the section of `sections` containing
///     `session.stream` (fallback: `queue`),
///   currentChannelId: `session.stream.streamId`,
///   onSelect: `{ stream in switchTo(stream: stream, resumeTimeMs: nil) }`
/// — `switchTo` is `LivePlayerShell`'s own private method, and the
/// toggle plumbing (`isLiveChannelSidePanelVisible` /
/// `onToggleLiveChannelSidePanel` into PlayerView) is already
/// wired, so no PlayerView.swift change is needed.
struct PlayerChannelList: View {
    let channels: [DBLiveStream]
    let currentChannelId: Int
    var onSelect: (DBLiveStream) -> Void

    private var currentIndex: Int? {
        channels.firstIndex(where: { $0.streamId == currentChannelId })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(channels.enumerated()), id: \.element.streamId) { index, channel in
                            row(channel: channel, position: index + 1)
                                .id(channel.streamId)
                            if index < channels.count - 1 {
                                Rectangle()
                                    .fill(Color.white.opacity(0.08))
                                    .frame(height: 0.5)
                                    .padding(.leading, 92)
                            }
                        }
                    }
                }
                .frame(maxHeight: 288)
                .onAppear {
                    if let currentIndex {
                        proxy.scrollTo(channels[currentIndex].streamId, anchor: .center)
                    }
                }
                .onChange(of: currentChannelId) { _, _ in
                    if let currentIndex {
                        withAnimation(Motion.animate(Motion.liveSwap)) {
                            proxy.scrollTo(channels[currentIndex].streamId, anchor: .center)
                        }
                    }
                }
            }
        }
        // The player chrome treatment the existing side panel uses:
        // material + black scrim + hairline — the player is dark in
        // every scheme, so this panel is too.
        .background(.ultraThinMaterial)
        .background(Color.black.opacity(0.55))
        .overlay(alignment: .top) {
            Rectangle()
                .frame(height: 0.5)
                .foregroundStyle(Color.white.opacity(0.18))
        }
        .contentShape(Rectangle())
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(L("player.channel_list.title"))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
            Text(L("home.count_channels", CatalogCountFormatter.string(channels.count)))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
            Spacer(minLength: 0)
            Button {
                if let currentIndex, currentIndex > 0 {
                    onSelect(channels[currentIndex - 1])
                }
            } label: {
                Image(systemName: "chevron.up")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled((currentIndex ?? 0) == 0)
            .opacity((currentIndex ?? 0) == 0 ? 0.35 : 1)
            .accessibilityLabel(L("player.a11y.previous_channel"))
            Button {
                if let currentIndex, currentIndex < channels.count - 1 {
                    onSelect(channels[currentIndex + 1])
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(currentIndex == nil || (currentIndex ?? 0) >= channels.count - 1)
            .opacity(currentIndex == nil || (currentIndex ?? 0) >= channels.count - 1 ? 0.35 : 1)
            .accessibilityLabel(L("player.a11y.next_channel"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func row(channel: DBLiveStream, position: Int) -> some View {
        let isCurrent = channel.streamId == currentChannelId
        return Button {
            onSelect(channel)
        } label: {
            HStack(spacing: 12) {
                Text(String(position))
                    .font(.callout.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? AppTheme.accent : .white.opacity(0.55))
                    .frame(width: 30, alignment: .trailing)
                CachedImage(
                    // Build 95 (IMG-logos): route through the
                    // library-first resolver like every other
                    // channel surface (this row previously
                    // rendered the raw panel icon only), and use
                    // the LIST profile — this is a vertical
                    // scrolling list, not a shelf: .grid cancels
                    // on disappear and skips the crossfade on
                    // recycled rows. Decode is unchanged
                    // (62×38 pt → 186×114 px at 3x, far under
                    // every profile cap).
                    url: ChannelLogoResolver.url(tvgId: channel.epgChannelId, name: channel.name, panelLogo: channel.streamIcon),
                    width: 62,
                    height: 38,
                    cornerRadius: AppTheme.smallCornerRadius,
                    iconName: "tv",
                    loadProfile: .grid
                )
                Text(ChannelDisplayName.string(for: channel.name))
                    .font(.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isCurrent {
                    HStack(spacing: 4) {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption2.weight(.bold))
                        Text(L("channels.preview.now"))
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .allowsTightening(true)
                    }
                    .foregroundStyle(AppTheme.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(isCurrent ? AppTheme.accent.opacity(0.16) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressOpacityButtonStyle())
    }
}
