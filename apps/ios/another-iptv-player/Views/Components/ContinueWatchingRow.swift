import SwiftUI
import GRDBQuery

struct ContinueWatchingRow<Destination: View>: View {
    let playlist: Playlist
    let typeFilter: String?
    @Query<RecentWatchHistoryRequest> private var historyItems: [DBWatchHistory]
    @ViewBuilder let destination: () -> Destination
    var onPlay: (DBWatchHistory) -> Void

    init(
        playlist: Playlist,
        typeFilter: String? = nil,
        @ViewBuilder destination: @escaping () -> Destination,
        onPlay: @escaping (DBWatchHistory) -> Void
    ) {
        self.playlist = playlist
        self.typeFilter = typeFilter
        self.destination = destination
        self.onPlay = onPlay
        _historyItems = Query(
            RecentWatchHistoryRequest(playlistId: playlist.id, limit: 10, type: typeFilter),
            in: \.appDatabase
        )
    }

    var body: some View {
        if !historyItems.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                NavigationLink {
                    destination()
                } label: {
                    HStack(alignment: .center, spacing: 9) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Ondo.accentGradient)
                            .frame(width: 4, height: 21)
                        Text(L("continue_watching.title"))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundStyle(Ondo.textPrimary)
                            .lineLimit(1)
                        Text("\(historyItems.count)")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(Ondo.gold)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Ondo.surfaceRaised, in: Capsule())
                        Spacer()
                        HStack(spacing: 3) {
                            Text(L("noir.see_all"))
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Ondo.gold)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(historyItems) { item in
                            HistoryCard(item: item)
                                .onTapGesture {
                                    onPlay(item)
                                }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
            .padding(.vertical, 12)
        }
    }
}

struct HistoryCard: View {
    let item: DBWatchHistory

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottom) {
                CachedImage(
                    url: item.imageURL.flatMap { URL(string: $0) },
                    width: 168,
                    height: 96,
                    cornerRadius: Ondo.posterRadius,
                    contentMode: .fill,
                    iconName: item.type == "live" ? "tv" : "film"
                )

                if item.type != "live" && item.durationMs > 0 {
                    let progress = Double(item.lastTimeMs) / Double(item.durationMs)
                    OndoProgressBar(fraction: progress, height: 3)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                        .frame(width: 168)
                }
            }
            .frame(width: 168, height: 96)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Ondo.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if item.type != "live", item.durationMs > item.lastTimeMs, item.durationMs > 0 {
                        let remainingMin = max(1, Int(((Double(item.durationMs - item.lastTimeMs) / 1000) / 60).rounded()))
                        Text(L("detail.remaining_format", "\(remainingMin) MIN"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Ondo.textSecondary)
                    }
                    if let subtitle = item.secondaryTitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Ondo.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 168, alignment: .leading)
        }
    }
}
