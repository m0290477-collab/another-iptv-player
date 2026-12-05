import SwiftUI
import GRDB

/// Build 61 (B8, C8): channel quick preview — presented from the
/// channel card/row long-press menu. Shows the channel and a Play
/// button. (Build 80, item 9: the NOW/NEXT programme lines went
/// with the TV Guide/EPG removal — the preview is the channel's
/// identity plus Play, nothing guide-fed remains.)
///
/// Play uses the EXISTING player path only: the full Xtream live
/// queue via `LiveChannelCategorySection.xtreamLiveQueue()` into
/// `LivePlayerShell`. No player file is touched.
///
/// Build 93 (E1, C1#5 + C1#2): the sheet stops being a stub — it
/// now shows what the app already knows about the channel (its
/// category, catch-up availability, device-learned health) and
/// carries the card menu's favorite/pin actions plus the
/// catch-up entry. Play is PIN-gated exactly like the Live tab:
/// a channel in a locked category demands the parental PIN here
/// too (the Preview door used to bypass the lock entirely).
struct ChannelQuickPreviewSheet: View {
    let playlist: Playlist
    let stream: DBLiveStream

    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @ObservedObject private var channelHealth = ChannelHealthStore.shared
    // Build 96 (LT-9): the recording service — the preview gains
    // the card menu's record toggle (see `recordButton`).
    @ObservedObject private var recorder = LiveRecordingService.shared

    @State private var isFavorite = false
    @State private var showCatchUp = false
    @State private var showParentalPIN = false
    /// Build 96 (LT-2): the channel a PIN-gated play is waiting
    /// on — the tapped alternate source, or the previewed channel
    /// itself (see `requestPlay(_:)`).
    @State private var pendingPlayStream: DBLiveStream?

    private var categoryName: String? {
        guard let categoryId = stream.categoryId else { return nil }
        return contentStore.liveCategories.first(where: { $0.id == categoryId })?.name
    }

    private var isDead: Bool {
        channelHealth.isDead(ImportedSubtitleStore.contentKey(
            playlistId: playlist.id, type: "live", streamId: String(stream.streamId)
        ))
    }

    private var isPinned: Bool {
        pinnedStore.isPinned(playlistId: playlist.id, streamId: stream.streamId)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                // Build 95 (W5): identity + known facts sit in ONE
                // design-system card (the SettingsFormCard
                // treatment) instead of floating bare on the
                // default sheet background.
                VStack(alignment: .leading, spacing: 12) {
                    identityHeader
                    infoRows
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    AppTheme.surface,
                    in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                )
                actionRow
                playButton
                recordButton
                alternateSourcesSection
                Spacer(minLength: 0)
            }
            .padding(AppTheme.spacingScreenMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppTheme.background.ignoresSafeArea())
            .navigationTitle(L("channels.preview.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.close")) { dismiss() }
                }
            }
            .task { await resolveFavorite() }
            .sheet(isPresented: $showCatchUp) {
                CatchUpPickerSheet(playlist: playlist, stream: stream)
            }
            .sheet(isPresented: $showParentalPIN) {
                PINEntrySheet(message: L("parental.locked.enter_pin")) {
                    let target = pendingPlayStream ?? stream
                    pendingPlayStream = nil
                    if let categoryId = target.categoryId {
                        ParentalControlStore.shared.unlockForSession(
                            playlistId: playlist.id, type: "live", categoryId: categoryId
                        )
                    }
                    dismiss()
                    play(target)
                }
            }
        }
        // Build 95 (W5): the shared design-sheet presentation
        // (CategoryPickerSheet / SortFilterSheet pattern).
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var identityHeader: some View {
        HStack(spacing: 12) {
            CachedImage(
                // Build 95 (IMG-logos): library-first logo, the
                // same resolution the channel tiles use — this
                // sheet previously rendered the raw panel icon.
                // Profile stays the default .standard (a single
                // header image, 56×56 pt → 168×168 px at 3x).
                url: ChannelLogoResolver.url(tvgId: stream.epgChannelId, name: stream.name, panelLogo: stream.streamIcon),
                width: 56, height: 56,
                cornerRadius: AppTheme.smallCornerRadius,
                iconName: "tv"
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(ChannelDisplayName.string(for: stream.name))
                    .font(SXTextStyle.screenTitle)
                    .lineLimit(2)
                if let number = stream.channelNumber {
                    Text(L("channels.number_format", String(number)))
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// What the app already knows about this channel — category,
    /// catch-up availability, and the device-learned dead mark
    /// (build 93, C1#4/#5). Rows render only when the fact
    /// exists; nothing is faked.
    @ViewBuilder
    private var infoRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let categoryName {
                Label {
                    Text("\(L("channels.preview.category")): \(categoryName)")
                } icon: {
                    Image(systemName: "folder")
                }
                .font(SXTextStyle.body)
                .foregroundStyle(.secondary)
            }
            if CatchUpSupport.isAvailable(for: stream) {
                Label {
                    Text("\(L("filter.catchup")) · \(L("catchup.window_days_format", CatchUpSupport.windowDays(for: stream)))")
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .font(SXTextStyle.body)
                .foregroundStyle(.secondary)
            }
            if isDead {
                Label(L("channels.unavailable"), systemImage: "exclamationmark.triangle.fill")
                    .font(SXTextStyle.body)
                    .foregroundStyle(AppTheme.statusError)
            }
        }
    }

    /// The card menu's favorite/pin toggles and the catch-up
    /// entry, mirrored here (build 93, C1#5) so the preview is
    /// an action surface, not just a bigger logo.
    private var actionRow: some View {
        HStack(spacing: 10) {
            // Build 95 (W5 + buttons-worker cross-note): the
            // shared GlassSecondaryButtonStyle replaces the stock
            // `.bordered` treatment; the style owns the typography,
            // so the per-label fonts are gone. Glyphs now match
            // the card menus' standard for the same actions
            // (star/star.slash, pin/pin.slash — the .fill variants
            // were this sheet's own deviation).
            Button {
                toggleFavorite()
            } label: {
                Label(
                    isFavorite ? L("favorites.remove") : L("favorites.add"),
                    systemImage: isFavorite ? "star.slash" : "star"
                )
                .font(SXTextStyle.actionLabel)
            }
            .buttonStyle(GlassSecondaryButtonStyle())

            Button {
                Haptics.selection()
                pinnedStore.toggle(playlistId: playlist.id, streamId: stream.streamId)
            } label: {
                Label(
                    isPinned ? L("channels.unpin") : L("channels.pin"),
                    systemImage: isPinned ? "pin.slash" : "pin"
                )
                .font(SXTextStyle.actionLabel)
            }
            .buttonStyle(GlassSecondaryButtonStyle())

            if CatchUpSupport.isAvailable(for: stream) {
                Button {
                    showCatchUp = true
                } label: {
                    Label(L("catchup.title"), systemImage: "clock.arrow.circlepath")
                        .font(SXTextStyle.actionLabel)
                }
                .buttonStyle(GlassSecondaryButtonStyle())
            }
        }
    }

    private var playButton: some View {
        // Build 95 (W5 + buttons-worker cross-note): the shared
        // BrandPrimaryButtonStyle (brand gradient, onAccent label,
        // signature glow) replaces the stock `.borderedProminent`.
        // The action — requestPlay(_:), with its PIN gate — is
        // untouched; this is the sheet's visuals only.
        Button {
            requestPlay(stream)
        } label: {
            Label(L("channels.preview.play"), systemImage: "play.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(BrandPrimaryButtonStyle())
    }

    /// Build 96 (LT-9): the record toggle the card menu has
    /// always had (`LiveCardContextMenu`) — the preview was the
    /// one action surface missing it. Same service, same
    /// start/stop semantics; it sits under Play as its own
    /// full-width secondary row so the action row above keeps
    /// its three-toggle layout.
    private var recordButton: some View {
        Group {
            if let activeId = recorder.activeRecordingId(playlistId: playlist.id, streamId: stream.streamId) {
                Button {
                    recorder.stop(id: activeId)
                } label: {
                    Label(L("record.stop"), systemImage: "stop.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GlassSecondaryButtonStyle())
            } else {
                Button {
                    Task { await recorder.start(playlist: playlist, stream: stream) }
                } label: {
                    Label(L("record.start"), systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GlassSecondaryButtonStyle())
            }
        }
    }

    /// Build 96 (LT-2): the other copies of this channel in the
    /// same category — the backup variants the browse tiles
    /// suppress (`ChannelBackupClassifier`) stay reachable here
    /// as alternate sources, each playable through the same
    /// PIN-gated play path as the previewed channel. Grouping is
    /// by the classifier's primary key, so opening the preview
    /// from a backup (search / See-All grids, where variants stay
    /// listed) offers the primary and its siblings alike. Rows
    /// show the RAW provider name on purpose: the variant suffix
    /// is the only thing that distinguishes one source from
    /// another.
    private var alternateSources: [DBLiveStream] {
        let key = ChannelBackupClassifier.primaryKey(forName: stream.name)
        guard !key.isEmpty else { return [] }
        return contentStore.liveStreams
            .map(\.stream)
            .filter {
                $0.streamId != stream.streamId
                    && $0.categoryId == stream.categoryId
                    && ChannelBackupClassifier.primaryKey(forName: $0.name) == key
            }
            .sorted {
                (ChannelBackupClassifier.backupIndex(forName: $0.name) ?? -1)
                    < (ChannelBackupClassifier.backupIndex(forName: $1.name) ?? -1)
            }
    }

    @ViewBuilder
    private var alternateSourcesSection: some View {
        if !alternateSources.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("channels.preview.alternate_sources"))
                    .font(SXTextStyle.body.weight(.semibold))
                ForEach(alternateSources) { alternate in
                    HStack(spacing: 10) {
                        Text(alternate.name)
                            .font(SXTextStyle.body)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Button {
                            requestPlay(alternate)
                        } label: {
                            Label(L("channels.preview.play"), systemImage: "play.fill")
                                .font(SXTextStyle.actionLabel)
                        }
                        .buttonStyle(GlassSecondaryButtonStyle())
                    }
                    .padding(10)
                    .background(
                        AppTheme.surface,
                        in: RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.smallCornerRadius, style: .continuous)
                            .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                    )
                }
            }
        }
    }

    // MARK: - Actions

    /// PIN gate first (build 93, C1#2): the Live tab's rule —
    /// a channel in a PIN-locked category does not start
    /// playing until the PIN is entered — now holds on this
    /// door too. The PIN sheet's success unlocks the category
    /// for the session and falls through to `play(_:)`.
    private func requestPlay(_ target: DBLiveStream) {
        if ParentalControlStore.shared.isBlocked(
            playlistId: playlist.id, type: "live", categoryId: target.categoryId
        ) {
            pendingPlayStream = target
            showParentalPIN = true
            return
        }
        dismiss()
        play(target)
    }

    private func play(_ target: DBLiveStream) {
        FirstSeenStore.shared.markOpened(playlistId: playlist.id, itemKey: "live:\(target.streamId)")
        let live = LiveChannelCategorySection.xtreamLiveQueue()
        playerOverlay.present(playlistId: playlist.id) {
            LivePlayerShell(
                playlist: playlist,
                queue: live.queue,
                sections: live.sections,
                initialStream: target,
                initialHistory: nil,
                subtitle: nil
            )
        }
    }

    private func resolveFavorite() async {
        let streamId = stream.streamId
        let playlistId = playlist.id
        let value = (try? await AppDatabase.shared.read { db in
            try DBFavorite
                .filter(Column("streamId") == streamId
                    && Column("playlistId") == playlistId
                    && Column("type") == "live")
                .fetchCount(db) > 0
        }) ?? false
        guard !Task.isCancelled else { return }
        isFavorite = value
    }

    /// The same DBFavorite write the card menu performs
    /// (`LiveCardContextMenu.toggleFavorite`): fresh state is
    /// read at tap time, the snapshot store follows, and a
    /// failed write rolls the local state back.
    private func toggleFavorite() {
        Haptics.success()
        let streamId = stream.streamId
        let playlistId = playlist.id
        Task {
            let fresh = try? await AppDatabase.shared.read { db in
                try DBFavorite
                    .filter(Column("streamId") == streamId
                        && Column("playlistId") == playlistId
                        && Column("type") == "live")
                    .fetchCount(db) > 0
            }
            let currentValue = fresh ?? isFavorite
            let nextValue = !currentValue
            isFavorite = nextValue
            if nextValue {
                FavoriteSnapshotStore.shared.record(playlistId: playlistId, type: "live", streamId: streamId, title: stream.name, imageURL: stream.streamIcon)
            } else {
                FavoriteSnapshotStore.shared.remove(playlistId: playlistId, type: "live", streamId: streamId)
            }
            do {
                try await AppDatabase.shared.write { db in
                    if nextValue {
                        try DBFavorite(
                            streamId: streamId, playlistId: playlistId, type: "live"
                        ).insert(db)
                    } else {
                        try DBFavorite
                            .filter(Column("streamId") == streamId
                                && Column("playlistId") == playlistId
                                && Column("type") == "live")
                            .deleteAll(db)
                    }
                }
            } catch {
                isFavorite = currentValue
            }
        }
    }
}
