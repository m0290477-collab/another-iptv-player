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
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("continue_watching.title"))
                            .font(.system(size: 23, weight: .black))
                            .tracking(-0.4)
                            .textCase(.uppercase)
                            .foregroundStyle(Noir.textPrimary)
                        Spacer()
                        Text(L("noir.see_all"))
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.6)
                            .textCase(.uppercase)
                            .foregroundStyle(Noir.accentStart)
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
                    cornerRadius: 8,
                    contentMode: .fill,
                    iconName: item.type == "live" ? "tv" : "film"
                )

                if item.type != "live" && item.durationMs > 0 {
                    let progress = Double(item.lastTimeMs) / Double(item.durationMs)
                    NoirGradientProgress(fraction: progress, height: 3)
                        .frame(width: 168)
                }
            }
            .frame(width: 168, height: 96)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Noir.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if item.type != "live", item.durationMs > item.lastTimeMs, item.durationMs > 0 {
                        let remainingMin = max(1, Int(((Double(item.durationMs - item.lastTimeMs) / 1000) / 60).rounded()))
                        Text(L("detail.remaining_format", "\(remainingMin) MIN"))
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(Noir.accentStart)
                    }
                    if let subtitle = item.secondaryTitle {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Noir.microGray)
                            .lineLimit(1)
                    }
                }
            }
            .frame(width: 168, alignment: .leading)
        }
    }
}
