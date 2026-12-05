import SwiftUI

/// Build 61 fix round 3: DownloadsView's row builders as
/// standalone structs (part of the DownloadsView decomposition —
/// see DownloadsSections.swift). Bodies are the former
/// @ViewBuilder helper functions' contents, unchanged; the row's
/// primary action arrives as an explicit closure property.

/// Tek tap = birincil aksiyon (tekrar dene/oynat),
/// trailing swipe = delete/cancel. This pattern is applied to all download statuses.
struct DownloadActionableRow: View {
    let item: DBDownloadedItem
    @ObservedObject var manager: DownloadManager
    let justCompletedIDs: Set<String>
    let onPrimaryAction: (DBDownloadedItem) -> Void

    // Build 96 (VAULT): rows no longer persist the remote URL,
    // so the completed row's external-player menu resolves it
    // from the row's identity when the row appears. Until (and
    // unless) it resolves, the menu item is simply absent —
    // the same presentation as an unparseable stored URL before.
    @State private var resolvedURL: URL?

    var body: some View {
        Button {
            onPrimaryAction(item)
        } label: {
            DownloadRowContent(item: item, manager: manager, justCompletedIDs: justCompletedIDs)
        }
        .buttonStyle(.plain)
        // Build 95 (W3): the row is a designed card surface
        // (see DownloadRowContent) floating on the list
        // background — no default row fill, separator or inset.
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .swipeActions(edge: .trailing) {
            switch item.downloadStatus {
            case .downloading, .queued:
                Button(role: .destructive) {
                    manager.cancel(id: item.id)
                } label: {
                    Label(L("download.cancel"), systemImage: "xmark")
                }
            case .completed, .failed:
                Button(role: .destructive) {
                    Task { await manager.delete(id: item.id) }
                } label: {
                    Label(L("download.delete"), systemImage: "trash")
                }
            }
        }
        // B2 (build 61, item 10): open the stream in an external
        // player from a completed row (the remote URL — external
        // players cannot read the app sandbox).
        .contextMenu {
            if item.downloadStatus == .completed, let url = resolvedURL {
                ExternalPlayerMenuItems(streamURL: url)
            }
        }
        .task(id: item.id) {
            guard item.downloadStatus == .completed else { return }
            resolvedURL = await manager.resolvedRemoteURL(for: item)
        }
    }
}

/// B2 (build 61, item 2): an in-progress recording row — elapsed
/// time + size so far (driven by `LiveRecordingService.now`,
/// which ticks once a second while recording) and the two real
/// controls: Stop (keep the file) and Cancel (discard it). Not
/// wrapped in the row Button — the controls are the actions.
struct DownloadRecordingRow: View {
    let item: DBDownloadedItem
    @ObservedObject var recorder: LiveRecordingService

    var body: some View {
        HStack(spacing: 12) {
            CachedImage(
                url: item.imageURL.flatMap { ArtworkURL.url(from: $0) },
                width: 56, height: 56,
                iconName: "record.circle",
                loadProfile: .grid,
                // Build 95 (img integration): placeholder identity
                // per the C9 call-site rule (title text renders on
                // >=80x100 slots; supplied either way).
                title: item.title
            )
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                    .stroke(AppTheme.cardBorderColor, lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(AppTheme.fontCardTitle)
                    .lineLimit(2)
                if let active = recorder.active[item.id] {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(AppTheme.live)
                            .frame(width: 8, height: 8)
                        Text(L("record.status_format",
                               Self.elapsedText(since: active.startedAt, now: recorder.now),
                               ByteCountFormatter.string(fromByteCount: active.bytesWritten, countStyle: .file)))
                            .font(AppTheme.fontMetadata)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else {
                    Text(L("record.recording"))
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            // Build 95 (cross-note, buttons worker): both
            // recording controls are secondary actions — the
            // shared glass style replaces the stock `.bordered`
            // chrome (same labels, same actions; the style owns
            // font/padding, so the old caption font and
            // `.controlSize(.small)` are gone with it).
            Button {
                recorder.stop(id: item.id)
            } label: {
                Label(L("record.stop"), systemImage: "stop.circle.fill")
            }
            .buttonStyle(GlassSecondaryButtonStyle())
            Button(role: .destructive) {
                recorder.cancel(id: item.id)
            } label: {
                Label(L("common.cancel"), systemImage: "xmark.circle")
            }
            .buttonStyle(GlassSecondaryButtonStyle())
        }
        // Build 95 (W3): designed card surface, same treatment
        // as DownloadRowContent; the list row itself is clear.
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .fill(AppTheme.surface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .stroke(AppTheme.cardBorderColor, lineWidth: 1)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    /// mm:ss (or h:mm:ss) elapsed formatting for a recording.
    private static func elapsedText(since start: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

struct DownloadRowContent: View {
    let item: DBDownloadedItem
    @ObservedObject var manager: DownloadManager
    let justCompletedIDs: Set<String>

    var body: some View {
        HStack(spacing: 12) {
            CachedImage(
                url: item.imageURL.flatMap { ArtworkURL.url(from: $0) },
                width: 56, height: 56,
                iconName: item.type == "episode" ? "play.tv" : (item.type == "recording" ? "record.circle" : "film"),
                loadProfile: .grid,
                // Build 95 (img integration): placeholder identity
                // per the C9 call-site rule.
                title: item.title
            )
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                    .stroke(AppTheme.cardBorderColor, lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(AppTheme.fontCardTitle)
                    .lineLimit(2)
                if let sub = item.secondaryTitle, !sub.isEmpty {
                    Text(sub)
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                footer(for: item)
            }
            Spacer()
            primaryActionIcon(for: item)
        }
        // Build 95 (W3): the row renders as a designed card —
        // token surface + hairline border at the card radius —
        // instead of a bare row on the default list fill.
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .fill(AppTheme.surface)
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .stroke(AppTheme.cardBorderColor, lineWidth: 1)
        }
    }

    /// Visually signals the row's primary action (not tappable — the whole row is the button).
    @ViewBuilder
    private func primaryActionIcon(for item: DBDownloadedItem) -> some View {
        switch item.downloadStatus {
        case .downloading:
            // Build 95 (cross-note, loading worker): the shared
            // branded loader replaces the stock spinner.
            BrandedLoader(size: 20)
        case .queued:
            Image(systemName: "clock")
                .font(.title2)
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title2)
                .foregroundStyle(AppTheme.statusWarning)
        case .completed:
            // X7 (fixer): a download that just transitioned to
            // completed shows the shared drawn check (the same
            // component as the playlist-add success) for a beat,
            // then settles back to the play affordance.
            if justCompletedIDs.contains(item.id) {
                AnimatedCheckView(size: 26)
            } else {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(AppTheme.accent)
            }
        }
    }

    @ViewBuilder
    private func footer(for item: DBDownloadedItem) -> some View {
        switch item.downloadStatus {
        case .downloading:
            let p = manager.progress[item.id]
            let fraction = p?.fraction ?? 0
            VStack(alignment: .leading, spacing: 4) {
                // Build 95 (W3 + cross-note, loading worker):
                // the determinate stock ProgressView(value:) is
                // replaced by a designed track — the SAME
                // fraction value, filled with the brand
                // gradient over the token track.
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppTheme.overlayFill(0.12))
                        Capsule().fill(AppTheme.brandGradient)
                            .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                    }
                }
                .frame(height: 4)
                HStack {
                    // Build 95 (TYPO, kept at merge): rounded,
                    // not truncated — the dashboard's percent
                    // already rounds; the row showed 99% for a
                    // 99.9% download.
                    Text(L("download.downloading_format", Int((fraction * 100).rounded())))
                        .font(AppTheme.fontBadge)
                        .foregroundStyle(AppTheme.accent)
                        .monospacedDigit()
                    if let p, p.totalBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: p.totalBytes, countStyle: .file))
                            .font(AppTheme.fontMetadata)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case .queued:
            Text(L("download.status.queued"))
                .font(AppTheme.fontMetadata)
                .foregroundStyle(.secondary)
        case .completed:
            // Build 96 (Settings #10): size AND the download
            // date — `createdAt` was on the record all along but
            // only ever used to order the queue.
            Text(ByteCountFormatter.string(fromByteCount: Int64(item.totalBytes), countStyle: .file)
                 + " · " + item.createdAt.formatted(date: .abbreviated, time: .omitted))
                .font(AppTheme.fontMetadata)
                .foregroundStyle(.secondary)
        case .failed:
            Text(item.errorMessage ?? L("common.unknown_error"))
                .font(AppTheme.fontMetadata)
                .foregroundStyle(AppTheme.statusError)
                .lineLimit(2)
        }
    }
}
