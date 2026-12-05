import SwiftUI

// Build 61 fix round: the List content is split into
// @ViewBuilder groups — the single ~130-line List builder timed
// out the compiler's type checker. Build 95 (W9): the groups
// are assembled in DownloadsView in the order Dashboard →
// Header (management) → Active (Downloading) → Completed →
// Pending (Failed, Queued).
/// Build 61 fix round 3: those three groups are now standalone
/// structs in this file — DownloadsView's own file kept stalling
/// the type checker even after the in-file splits (247 → 370/699
/// → 806). Every input arrives as an explicit stored property;
/// the section bodies are the former @ViewBuilder properties'
/// contents, unchanged.

/// Build 65 (Downloads style 1 'Storage Dashboard'): the ring
/// header — downloads-on-disk against the REAL enforced
/// storage cap (the same cap the picker below sets and
/// `DownloadManager` enforces), plus the device's real free
/// space. Every number comes from the stores/services the
/// rows below already use; nothing is estimated.
/// Build 95 (overlap audit): this dashboard is the Downloads
/// library's ONE download-size display — the two repeated
/// size rows that used to sit in `DownloadsHeaderSections`
/// below it are removed.
struct DownloadsDashboardSection: View {
    let usedBytes: Int64
    let capGB: Int
    let freeBytes: Int64?
    let itemCount: Int

    private var capBytes: Int64 { Int64(capGB) * 1_000_000_000 }

    private var fraction: Double {
        guard capBytes > 0 else { return 0 }
        return min(max(Double(usedBytes) / Double(capBytes), 0), 1)
    }

    var body: some View {
        Section {
            HStack(spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: CGFloat(fraction))
                        .stroke(AppTheme.accent, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text(DetailFormatting.fileSizeText(usedBytes))
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                        Text(L("downloadcap.used"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(13)
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 9) {
                    // Build 95 (TYPO): the limit renders through
                    // the ONE file-size format — was a hardcoded
                    // Latin "GB" literal in every language.
                    dashboardRow(label: L("download.dashboard.limit"), value: DetailFormatting.fileSizeText(capBytes))
                    dashboardRow(label: L("download.dashboard.items"), value: DetailFormatting.countText(itemCount))
                    if let freeBytes {
                        dashboardRow(
                            label: L("download.dashboard.free"),
                            value: DetailFormatting.fileSizeText(freeBytes)
                        )
                    }
                    Text(L("download.dashboard.percent", Int((fraction * 100).rounded())))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(AppTheme.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 6)
            // Build 95 (W3): the dashboard sits on the token
            // surface with no default row separator/inset.
            .listRowBackground(AppTheme.surface)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private func dashboardRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
    }
}

struct DownloadsHeaderSections: View {
    @ObservedObject var manager: DownloadManager
    @Binding var storageCapGB: Int
    let watchedDownloads: [DBDownloadedItem]
    @Binding var showDeleteWatchedAlert: Bool
    let inProgress: [DBDownloadedItem]
    let queued: [DBDownloadedItem]

    @ViewBuilder
    var body: some View {
        // B2 (build 61, T4): Wi-Fi-only pause state +
        // storage cap. The Wi-Fi-only TOGGLE itself
        // stays in Settings (O6 single-instance) — this
        // is the visible STATE of the pause, plus the
        // cap picker whose only home is here.
        if manager.isWaitingForWifi {
            Section {
                Label(L("download.wifi_waiting"), systemImage: "wifi.slash")
                    .font(AppTheme.fontCardTitle)
                    .foregroundStyle(AppTheme.statusWarning)
            }
            .listRowBackground(AppTheme.surface)
            .listRowSeparatorTint(AppTheme.cardBorderColor)
        }
        // Build 95 (W9 organization): the cap picker is a
        // control, so it stays here — but its old "used" row
        // and the Round 14 "storage used" row both repeated
        // the storage total the dashboard ring at the top
        // already shows. The dashboard is now the ONE storage
        // summary; neither duplicate row renders anymore.
        Section {
            Picker(L("downloadcap.title"), selection: $storageCapGB) {
                // Build 96 (Settings #11): a 50 GB preset joins
                // the list — the picker itself stays the cap's
                // ONE writer (Settings ▸ Downloads only displays
                // the current value).
                ForEach([2, 5, 10, 20, 50], id: \.self) { gb in
                    // Build 95 (TYPO): one file-size format,
                    // localized unit (was a hardcoded "GB").
                    Text(DetailFormatting.fileSizeText(Int64(gb) * 1_000_000_000)).tag(gb)
                }
            }
            // Build 95 (overlap audit): the "used" row that sat
            // under this picker is REMOVED — it repeated, on the
            // same screen, the exact figure the Storage Dashboard
            // header above already shows
            // (`StorageService.downloadsSizeBytes()`). The
            // dashboard is this screen's ONE download-size
            // display; the cap picker stays here, its only home.
        }
        .listRowBackground(AppTheme.surface)
        .listRowSeparatorTint(AppTheme.cardBorderColor)

        // Round 14 (B3): delete-watched.
        // Build 95 (overlap audit): the per-playlist total-size
        // row that headed this section is REMOVED for the same
        // reason — a second, differently-measured "storage
        // used" figure on the same screen as the dashboard.
        // `totalDownloadsBytes` stays a stored property (the
        // DownloadsView call site passes it; signature
        // unchanged) but is no longer displayed here.
        Section {
            if !watchedDownloads.isEmpty {
                Button(role: .destructive) {
                    showDeleteWatchedAlert = true
                } label: {
                    Text(L("download.delete_watched"))
                        .font(AppTheme.fontCardTitle)
                }
            }
        }
        .listRowBackground(AppTheme.surface)
        .listRowSeparatorTint(AppTheme.cardBorderColor)

        // B2 (build 61, Z9): queue controls — Pause All
        // suspends the active transfers in place and
        // blocks the queue; Resume All restarts them in
        // queue order. Shown only when there is something
        // to pause or resume.
        if !inProgress.isEmpty || !queued.isEmpty {
            Section(L("queue.title")) {
                if manager.queuePaused {
                    Label(L("queue.paused"), systemImage: "pause.circle")
                        .font(AppTheme.fontCardTitle)
                        .foregroundStyle(AppTheme.statusWarning)
                    Button {
                        manager.resumeAll()
                    } label: {
                        Label(L("queue.resume_all"), systemImage: "play.fill")
                            .font(AppTheme.fontCardTitle)
                    }
                } else {
                    Button {
                        manager.pauseAll()
                    } label: {
                        Label(L("queue.pause_all"), systemImage: "pause.fill")
                            .font(AppTheme.fontCardTitle)
                    }
                }
            }
            .listRowBackground(AppTheme.surface)
            .listRowSeparatorTint(AppTheme.cardBorderColor)
        }
    }
}

/// Build 95 (W9 organization): the former combined transfer
/// group is split in two so the List can order content
/// Downloading → Completed → Failed → Queued. This half is
/// the active transfers — the first content section, since
/// it is the one that needs attention.
struct DownloadsActiveSections: View {
    let inProgress: [DBDownloadedItem]
    @ObservedObject var manager: DownloadManager
    @ObservedObject var recorder: LiveRecordingService
    let justCompletedIDs: Set<String>
    let onPrimaryAction: (DBDownloadedItem) -> Void

    @ViewBuilder
    var body: some View {
        if !inProgress.isEmpty {
            Section(L("download.status.downloading")) {
                ForEach(inProgress) { item in
                    if item.type == "recording" {
                        DownloadRecordingRow(item: item, recorder: recorder)
                    } else {
                        DownloadActionableRow(item: item, manager: manager, justCompletedIDs: justCompletedIDs, onPrimaryAction: onPrimaryAction)
                    }
                }
            }
        }
    }
}

/// Build 95 (W9 organization): the not-yet-finished tail of
/// the list, rendered AFTER the completed sections — Failed
/// first (a tap retries it), then Queued. Same row component
/// as every other section; an item's status filter gives it
/// exactly one home across Active / Completed / Pending.
struct DownloadsPendingSections: View {
    let failed: [DBDownloadedItem]
    let queued: [DBDownloadedItem]
    @ObservedObject var manager: DownloadManager
    let justCompletedIDs: Set<String>
    let onPrimaryAction: (DBDownloadedItem) -> Void

    @ViewBuilder
    var body: some View {
        if !failed.isEmpty {
            Section(L("download.status.failed")) {
                ForEach(failed) { item in
                    DownloadActionableRow(item: item, manager: manager, justCompletedIDs: justCompletedIDs, onPrimaryAction: onPrimaryAction)
                }
            }
        }
        if !queued.isEmpty {
            Section(L("download.status.queued")) {
                ForEach(queued) { item in
                    DownloadActionableRow(item: item, manager: manager, justCompletedIDs: justCompletedIDs, onPrimaryAction: onPrimaryAction)
                }
                // Z9: drag-to-reprioritize (in Edit
                // mode). The new order is written back
                // as the rows' queue order — the exact
                // order DownloadManager's pump consumes.
                .onMove { offsets, destination in
                    var reordered = queued
                    reordered.move(fromOffsets: offsets, toOffset: destination)
                    let ids = reordered.map(\.id)
                    Task { await manager.reprioritize(orderedIds: ids) }
                }
            }
        }
    }
}

struct DownloadsCompletedSections: View {
    let completedMovies: [DBDownloadedItem]
    let completedRecordings: [DBDownloadedItem]
    let completedEpisodeGroups: [(title: String, episodes: [DBDownloadedItem])]
    @ObservedObject var manager: DownloadManager
    let justCompletedIDs: Set<String>
    let onPrimaryAction: (DBDownloadedItem) -> Void

    @ViewBuilder
    var body: some View {
        if !completedMovies.isEmpty {
            Section(L("dashboard.movies")) {
                ForEach(completedMovies) { item in
                    DownloadActionableRow(item: item, manager: manager, justCompletedIDs: justCompletedIDs, onPrimaryAction: onPrimaryAction)
                }
            }
        }
        if !completedRecordings.isEmpty {
            Section(L("record.title")) {
                ForEach(completedRecordings) { item in
                    DownloadActionableRow(item: item, manager: manager, justCompletedIDs: justCompletedIDs, onPrimaryAction: onPrimaryAction)
                }
            }
        }

        ForEach(completedEpisodeGroups, id: \.title) { group in
            Section(group.title) {
                ForEach(group.episodes) { item in
                    DownloadActionableRow(item: item, manager: manager, justCompletedIDs: justCompletedIDs, onPrimaryAction: onPrimaryAction)
                }
            }
        }
    }
}
