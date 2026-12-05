import SwiftUI
import GRDB

/// F-32/F-76: long-press context menu for Xtream Live channel cards
/// (`LiveStreamCard`), attached at the card call sites. Mirrors the
/// M3U card menu's shape (`M3UChannelCard`): Favorite toggle, Hide
/// category, and Remove from Continue Watching — each shown only when
/// it applies to this card.
///
/// There is deliberately NO Download item: a live Xtream stream is a
/// broadcast, not a single file — the same gate the M3U side applies
/// (`M3UDownloadClassifier` marks live `.notDownloadable`, and every
/// `DownloadManager.enqueue` call site is movie/episode only). Adding
/// the row would be a fake action.
///
/// State (favorite / watch-history presence) is resolved when the
/// card appears (`.task` + `.onAppear`, so returning from the player
/// refreshes the facts) — one small DB read per visible card, the same
/// cost class as the existing per-card favorite lookups — never inside
/// `body` or the menu builder, which only read the resolved values.
/// The actions themselves re-resolve their fact fresh at tap time, so
/// a stale cached value can never make a tap throw or silently no-op.
struct LiveCardContextMenu: ViewModifier {
    let playlist: Playlist
    let stream: DBLiveStream
    let categoryId: String?
    let categoryName: String?

    @State private var isFavorite = false
    @State private var historyRowId: String?
    // === B8 (build 61) state: preview sheet + pin/hide stores ===
    @State private var showPreview = false
    // Build 93 (E1, C1#1): the catch-up picker sheet — shown
    // only for archive-flagged channels (fail-closed).
    @State private var showCatchUp = false
    @ObservedObject private var pinnedStore = PinnedChannelStore.shared
    @ObservedObject private var hiddenChannelStore = HiddenChannelStore.shared
    // Build 61 (FA, H1): audio-only store — B8 shipped the state
    // layer unwired; the toggle below is its menu consumer.
    @ObservedObject private var audioOnlyStore = AudioOnlyStore.shared
    // === End B8 state ===

    // MARK: - B2 (build 61) state: recording service + reorder sheet
    @ObservedObject private var recorder = LiveRecordingService.shared
    @State private var showReorderChannels = false

    func body(content: Content) -> some View {
        content
            .task(id: "\(playlist.id.uuidString)-\(stream.streamId)") {
                await resolveState()
            }
            .onAppear {
                // Re-resolve on every appearance: the card may have
                // stayed mounted while the favorite/history facts
                // changed elsewhere (e.g. inside the player).
                Task { await resolveState() }
            }
            // B2 (build 61, item 12): the channel reorder sheet for
            // this card's category.
            .sheet(isPresented: $showReorderChannels) {
                if let categoryId {
                    ReorderChannelsView(
                        playlist: playlist,
                        categoryId: categoryId,
                        categoryName: categoryName
                    )
                    .presentationDragIndicator(.visible)
                }
            }
            .contextMenu {
                Button {
                    toggleFavorite()
                } label: {
                    Label(isFavorite ? L("favorites.remove") : L("favorites.add"),
                          systemImage: isFavorite ? "star.slash" : "star")
                }

                // === B8 (build 61): C8 preview, C10 pin, H2 hide, J1 groups ===
                Button {
                    showPreview = true
                } label: {
                    Label(L("channels.preview.title"), systemImage: "eye")
                }

                // Build 93 (E1, C1#1): catch-up — the entry point
                // the whole timeshift stack was missing. Only
                // archive-flagged channels offer it.
                if CatchUpSupport.isAvailable(for: stream) {
                    Button {
                        showCatchUp = true
                    } label: {
                        Label(L("catchup.title"), systemImage: "clock.arrow.circlepath")
                    }
                }

                Button {
                    Haptics.selection()
                    pinnedStore.toggle(playlistId: playlist.id, streamId: stream.streamId)
                } label: {
                    Label(
                        pinnedStore.isPinned(playlistId: playlist.id, streamId: stream.streamId)
                            ? L("channels.unpin") : L("channels.pin"),
                        systemImage: pinnedStore.isPinned(playlistId: playlist.id, streamId: stream.streamId)
                            ? "pin.slash" : "pin"
                    )
                }

                FavoriteGroupMenuItems(
                    playlist: playlist,
                    item: FavoriteGroupStore.Item(
                        type: "live",
                        itemId: String(stream.streamId),
                        title: stream.name,
                        imageURL: stream.streamIcon
                    ),
                    allowCreateLink: false
                )

                // Build 95 (W5): playback/tools group — separated
                // from the channel actions above and from the
                // destructive hide/remove group at the bottom, so
                // every item sits in its proper place (ترتيب).
                // Items and handlers are unchanged; grouping only.
                Divider()

                // Build 61 (FA, H1): audio-only toggle — writes the
                // SAME AudioOnlyStore the player present site reads;
                // while on, the channel plays with video decoding
                // suspended (audio keeps playing).
                Button {
                    audioOnlyStore.toggle(playlistId: playlist.id, streamId: stream.streamId)
                } label: {
                    Label(
                        audioOnlyStore.isEnabled(playlistId: playlist.id, streamId: stream.streamId)
                            ? L("audioonly.off") : L("audioonly.on"),
                        // Build 95 (W5): the ON state takes the
                        // slash variant, matching this menu's
                        // star.slash / pin.slash / bookmark.slash
                        // tap-to-turn-off pattern.
                        systemImage: audioOnlyStore.isEnabled(playlistId: playlist.id, streamId: stream.streamId)
                            ? "speaker.slash" : "speaker.wave.2"
                    )
                }
                // === End B8 menu items ===

                // ────────────────────────────────────────────────
                // B2 (build 61) — recording / external player /
                // channel reorder. Build 95 (W5): these sit in the
                // playback/tools group with audio-only above; the
                // destructive hide/remove items moved below them.
                //
                // NOTE on the header comment: the "no Download
                // item" rule stands for file downloads — what
                // follows is RECORDING (item 2's DVR), a real-time
                // capture into Downloads, not a file download.

                if let activeId = recorder.activeRecordingId(playlistId: playlist.id, streamId: stream.streamId) {
                    Button {
                        recorder.stop(id: activeId)
                    } label: {
                        Label(L("record.stop"), systemImage: "stop.circle.fill")
                    }
                } else {
                    Button {
                        Task { await recorder.start(playlist: playlist, stream: stream) }
                    } label: {
                        Label(L("record.start"), systemImage: "record.circle")
                    }
                }

                if let liveURL = PlaybackURLBuilder(playlist: playlist).liveURL(streamId: stream.streamId) {
                    ExternalPlayerMenuItems(streamURL: liveURL)
                }

                if let categoryId, categoryId != "all", !categoryId.isEmpty {
                    Button {
                        showReorderChannels = true
                    } label: {
                        Label(L("reorder.title"), systemImage: "arrow.up.arrow.down")
                    }
                }
                // ────────────────────────────────────────────────

                // Build 95 (W5): the destructive group sits LAST,
                // separated — and Hide channel / Hide category now
                // carry the destructive role, matching the M3U
                // card menu's treatment of the same two actions
                // (M3UChannelCard: role .destructive + eye.slash).
                Divider()

                Button(role: .destructive) {
                    hiddenChannelStore.setHidden(true, playlistId: playlist.id, streamId: stream.streamId)
                } label: {
                    Label(L("channels.hide"), systemImage: "eye.slash")
                }

                if let categoryId, let categoryName, categoryId != "all", !categoryId.isEmpty {
                    Button(role: .destructive) {
                        HiddenCategoryStore.shared.setHidden(
                            true, playlistId: playlist.id, type: "live", categoryId: categoryId
                        )
                    } label: {
                        Label(L("live.card.hide_category", categoryName), systemImage: "eye.slash")
                    }
                }

                if historyRowId != nil {
                    Button(role: .destructive) {
                        removeFromContinueWatching()
                    } label: {
                        Label(L("continue_watching.remove"), systemImage: "xmark.circle")
                    }
                }
            }
            // Build 92 (X3 F4): the context menu above is invisible
            // to VoiceOver — the SAME handlers are exposed as named
            // accessibility actions here, so every live card carrying
            // this modifier gains them at once. Names, state and
            // visibility mirror the menu items exactly. (The two
            // nested sub-menus — favorite groups and external
            // players — have no flat action form and stay menu-only.)
            .accessibilityActions {
                Button(isFavorite ? L("favorites.remove") : L("favorites.add")) {
                    toggleFavorite()
                }
                Button(L("channels.preview.title")) {
                    showPreview = true
                }
                if CatchUpSupport.isAvailable(for: stream) {
                    Button(L("catchup.title")) {
                        showCatchUp = true
                    }
                }
                Button(pinnedStore.isPinned(playlistId: playlist.id, streamId: stream.streamId)
                    ? L("channels.unpin") : L("channels.pin")) {
                    Haptics.selection()
                    pinnedStore.toggle(playlistId: playlist.id, streamId: stream.streamId)
                }
                Button(audioOnlyStore.isEnabled(playlistId: playlist.id, streamId: stream.streamId)
                    ? L("audioonly.off") : L("audioonly.on")) {
                    audioOnlyStore.toggle(playlistId: playlist.id, streamId: stream.streamId)
                }
                // Build 95 (W5): record / reorder sit with the
                // menu's playback/tools group; the destructive
                // hide/remove actions mirror the menu's final
                // group, in the same order.
                if let activeId = recorder.activeRecordingId(playlistId: playlist.id, streamId: stream.streamId) {
                    Button(L("record.stop")) {
                        recorder.stop(id: activeId)
                    }
                } else {
                    Button(L("record.start")) {
                        Task { await recorder.start(playlist: playlist, stream: stream) }
                    }
                }
                if let categoryId, categoryId != "all", !categoryId.isEmpty {
                    Button(L("reorder.title")) {
                        showReorderChannels = true
                    }
                }
                Button(L("channels.hide")) {
                    hiddenChannelStore.setHidden(true, playlistId: playlist.id, streamId: stream.streamId)
                }
                if let categoryId, let categoryName, categoryId != "all", !categoryId.isEmpty {
                    Button(L("live.card.hide_category", categoryName)) {
                        HiddenCategoryStore.shared.setHidden(
                            true, playlistId: playlist.id, type: "live", categoryId: categoryId
                        )
                    }
                }
                if historyRowId != nil {
                    Button(L("continue_watching.remove"), role: .destructive) {
                        removeFromContinueWatching()
                    }
                }
            }
            // === B8 (build 61): C8 quick preview sheet ===
            .sheet(isPresented: $showPreview) {
                ChannelQuickPreviewSheet(playlist: playlist, stream: stream)
            }
            // === End B8 preview sheet ===
            // Build 93 (E1, C1#1): catch-up picker (see above).
            .sheet(isPresented: $showCatchUp) {
                CatchUpPickerSheet(playlist: playlist, stream: stream)
            }
    }

    /// One read for both menu facts: the DBFavorite row and the live
    /// watch-history row backing Continue Watching for this channel.
    private func resolveState() async {
        let streamId = stream.streamId
        let playlistId = playlist.id
        let result = try? await AppDatabase.shared.read { db -> (favorite: Bool, historyId: String?) in
            let favorite = try DBFavorite
                .filter(Column("streamId") == streamId
                    && Column("playlistId") == playlistId
                    && Column("type") == "live")
                .fetchCount(db) > 0
            let historyId = try DBWatchHistory
                .filter(Column("streamId") == String(streamId)
                    && Column("playlistId") == playlistId
                    && Column("type") == "live")
                .fetchOne(db)?.id
            return (favorite, historyId)
        }
        guard !Task.isCancelled else { return }
        isFavorite = result?.favorite ?? false
        historyRowId = result?.historyId
    }

    /// The same DBFavorite write `LivePlayerShell.toggleFavorite`
    /// performs for the in-player star. The CURRENT favorite state is
    /// read fresh at tap time and the insert/delete follows THAT
    /// value: inserting when the row already exists would throw
    /// against the (streamId, playlistId, type) composite primary key
    /// and make the tap visibly do nothing, and deleting when it is
    /// already gone must stay a harmless no-op.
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
            // If the fresh read itself failed, fall back to the cached
            // value rather than guessing the opposite.
            let currentValue = fresh ?? isFavorite
            let nextValue = !currentValue
            isFavorite = nextValue
            // Build 61 (B8, R6): snapshot for the unavailable state.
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

    /// The same deletion `ContinueWatchingRow` performs for its
    /// long-press Remove: delete the backing watch-history row. The
    /// row is resolved at tap time by stream identity — not by the
    /// cached row id — so a row created or removed since the card
    /// appeared is handled correctly, and an already-gone row is a
    /// harmless no-op.
    private func removeFromContinueWatching() {
        historyRowId = nil
        let streamId = stream.streamId
        let playlistId = playlist.id
        Task {
            try? await AppDatabase.shared.write { db in
                try DBWatchHistory
                    .filter(Column("streamId") == String(streamId)
                        && Column("playlistId") == playlistId
                        && Column("type") == "live")
                    .deleteAll(db)
            }
        }
    }
}

extension View {
    /// Attaches the F-32 Live channel card context menu. `categoryId` /
    /// `categoryName` drive the Hide-category item; pass nil where the
    /// card's category is unknown.
    func liveCardContextMenu(
        playlist: Playlist,
        stream: DBLiveStream,
        categoryId: String?,
        categoryName: String?
    ) -> some View {
        modifier(LiveCardContextMenu(
            playlist: playlist,
            stream: stream,
            categoryId: categoryId,
            categoryName: categoryName
        ))
    }
}
