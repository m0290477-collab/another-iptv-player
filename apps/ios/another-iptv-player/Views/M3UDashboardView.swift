import GRDB
import SwiftUI

/// TabView for M3U playlists. No Live/Movies/Series split — a single "Channels" list.
struct M3UDashboardView: View {
    let playlist: Playlist
    let onDismiss: () -> Void
    /// Round 10: playlist switching from Settings ▸ My Playlists.
    let onSwitchPlaylist: (Playlist) -> Void

    @ObservedObject private var store = M3UContentStore.shared
    @ObservedObject private var favorites = M3UFavoriteStore.shared
    @StateObject private var playerOverlay = PlayerOverlayController()
    @Environment(\.scenePhase) private var scenePhase

    /// The last selected tab is not persisted — the dashboard always opens on "Channels".
    @State private var selectedTab: Int = 0

    /// Round 16 (P3): same removal as DashboardView — no tab-change
    /// slide state; selection changes are plain (the system animates
    /// its own bar). The B12 light haptic stays.
    private var tabBinding: Binding<Int> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                guard newTab != selectedTab else { return }
                Haptics.selection()
                selectedTab = newTab
            }
        )
    }

    /// Round 14/15 (B9 + C12): same tab-label system as DashboardView —
    /// one semibold filled icon family, selected icon under-glow.
    @ViewBuilder
    private func tabLabel(_ title: String, symbol: String, tab: Int) -> some View {
        let isSelected = selectedTab == tab
        Label {
            // ST5 (fixer): same tab-label treatment as DashboardView —
            // IBM Plex Sans Arabic only when the language is Arabic.
            if AppFont.isArabic {
                Text(title)
                    .font(AppFont.uiFont(size: 10, semibold: isSelected))
            } else {
                Text(title)
            }
        } icon: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .shadow(color: isSelected ? AppTheme.tabGlow : .clear,
                        radius: isSelected ? 7 : 0, y: isSelected ? 3 : 0)
        }
    }
    // Build 92 (a16 F2): same runtime sizing as DashboardView —
    // poster metrics derive from this dashboard's OWN current
    // size (tracked by the `.onGeometryChange` on the root),
    // never from a one-time `UIScreen.main.bounds` snapshot, so
    // Split View / Stage Manager resizes re-scale the posters.
    @State private var windowSize: CGSize = .zero
    private var posterMetrics: PosterMetrics {
        PosterMetrics(windowSize: windowSize)
    }
    /// Build 92 (a17 F6): this dashboard hosts the ONE
    /// Downloads sheet (the download warning's "Go to
    /// Downloads" action used to be dead on this dashboard).
    @State private var showDownloadsSheet = false

    var body: some View {
        ZStack {
            TabView(selection: tabBinding) {
                Tab(value: 0) {
                    NavigationStack {
                        // Build 90: the channels tab owns its
                        // header now (in-view search field +
                        // in-scroll title/actions pill, with the
                        // navigation bar hidden on the tab root —
                        // see M3UChannelsView), so the dashboard
                        // no longer forces a bar or a title here.
                        M3UChannelsView(playlist: playlist)
                    }
                } label: { tabLabel(L("dashboard.channels"), symbol: "tv.fill", tab: 0) }

                Tab(value: 1) {
                    NavigationStack {
                        // Build 65 (Settings style 2): same
                        // Visual Cards hub as the Xtream dashboard.
                        SettingsHubView(playlist: playlist, onDismiss: onDismiss, onSwitchPlaylist: onSwitchPlaylist)
                            .navigationTitle(L("dashboard.settings"))
                            .navigationBarTitleDisplayMode(.large)
                    }
                } label: { tabLabel(L("dashboard.settings"), symbol: "gearshape.fill", tab: 1) }
            }
            // Round 16 (P3): no .sidebarAdaptable and no container
            // animation/offset — same fix as DashboardView: the
            // standard tab bar reserves the bottom safe area, is a
            // single instance during transitions, and keeps
            // platform-standard tap targets.
            .environment(\.posterMetrics, posterMetrics)
            // Build 92 (a17 F5): the ONE Downloads sheet host
            // for this dashboard is below; tab content requests
            // it through this action (parity with DashboardView).
            .environment(\.openDownloadsSheet) { showDownloadsSheet = true }
            // W2b (B7): regular-width iPad sidebar, same as the
            // Xtream dashboard; compact width unchanged.
            .iPadSidebarAdaptable()

            ZStack {
                if let item = playerOverlay.presentation {
                    item.root
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environment(\.playerOverlayDismiss) {
                            playerOverlay.dismiss(animated: true)
                        }
                        .environment(\.playerOverlayMode, playerOverlay.mode)
                        .environment(\.playerOverlayPresentationID, item.id)
                        .environment(\.playerOverlayMinimize) { playerOverlay.minimize() }
                        .environment(\.playerOverlayExpand) { playerOverlay.expand() }
                        // Keep UIKit-backed video surfaces at a fixed geometry while they attach.
                        // Moving the whole AVPlayer/KSPlayer subtree produced a launch flash.
                        .transition(.opacity)
                }
            }
            // Animate only insertion/removal, never in-place source revisions.
            .animation(.easeOut(duration: 0.14), value: playerOverlay.presentation != nil)
            .zIndex(10_000)
        }
        .environmentObject(playerOverlay)
        // Build 92 (X3 F3): hardware-keyboard shortcuts,
        // parity with DashboardView (see below).
        .background { keyboardShortcutButtons }
        // Build 92 (a16 F2): keep the tracked window size (and
        // with it the poster metrics) current across rotation,
        // Split View and Stage Manager resizes.
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newSize in
            windowSize = newSize
        }
        // G5 (B13): the shared offline indicator, same as the
        // Xtream dashboard. Build 66 (item 10): gated on no player
        // presentation — while anything plays, nothing appears
        // over playback.
        .overlay(alignment: .top) {
            if playerOverlay.presentation == nil {
                OfflineBannerView()
            }
        }
        .task(id: playlist.id) {
            favorites.track(playlistId: playlist.id)
            await store.loadPlaylist(playlist)
            // Build 61 (B8, B3 flag c): consume pending playback
            // (T2 play-last-channel launch-resume) —
            // mirrors DashboardView so M3U playlists honor it too.
            consumePendingPlayback()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { consumePendingPlayback() }
        }
        // Build 95 (dedup): the alert no longer fires when the
        // catalog is EMPTY — in that state the Channels tab
        // itself presents the same error in place
        // (`CatalogLoadErrorView` with its own Retry in
        // M3UChannelsView), so a failed first load used to show
        // the identical message twice at once: this modal over
        // the tab's full-screen error view. The in-place view is
        // the surviving instance there (persistent, retry in
        // place). This alert remains the ONE error surface for
        // the case the tab cannot show: a failed refresh while
        // channels are on screen (and while Settings is front).
        .alert(L("loading.error.title"), isPresented: Binding(
            get: {
                store.loadError != nil
                    && store.activePlaylistId == playlist.id
                    && !store.isLoading
                    && !store.channels.isEmpty
            },
            set: { if !$0 { store.loadError = nil } }
        )) {
            Button(L("common.ok")) {
                store.loadError = nil
            }
            Button(L("common.try_again")) {
                store.loadError = nil
                Task { await store.loadPlaylist(playlist) }
            }
        } message: {
            Text(store.loadError ?? "")
        }
        // Build 63 (item 6) added the pending-download confirmation
        // here; build 64 (A3-i) moves it to the UIKit topmost
        // presenter (same as DashboardView) so a covering sheet can
        // never hide it again.
        .onChange(of: playerOverlay.pendingPresentation != nil) { _, isParked in
            if isParked {
                // Build 92 (a17 F6): the warning's "Go to
                // Downloads" action is LIVE now — this dashboard
                // hosts the Downloads sheet below, exactly like
                // DashboardView (it used to be passed no action
                // at all, so the button did nothing).
                DownloadWarningPresenter.presentIfNeeded(controller: playerOverlay) {
                    showDownloadsSheet = true
                }
            }
        }
        .sheet(isPresented: $showDownloadsSheet) {
            NavigationStack {
                DownloadsView(playlist: playlist)
                    .presentationDragIndicator(.visible)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("common.close")) { showDownloadsSheet = false }
                        }
                    }
            }
            .environmentObject(playerOverlay)
        }
        // Round 16 (R8): the round-12 expired-state sheet host that
        // sat here is removed — it could never fire on this
        // dashboard (expiry records exist only for Xtream playlists;
        // ProviderExpiryStore refuses non-Xtream kinds). The live
        // host on DashboardView is unchanged.
    }

    // MARK: - Keyboard shortcuts (build 92, X3 F3)

    /// Hardware-keyboard shortcuts (iPad / Mac), parity with
    /// the Xtream dashboard: ⌘1 Channels, ⌘2 / ⌘, Settings,
    /// ⌘R reloads the playlist, and ⌘F lands on the Channels
    /// tab — its search field is the in-view field at the top
    /// of that tab (the field itself is M3UChannelsView's;
    /// this dashboard can only bring its tab forward). Every
    /// action is inert while a player presentation is up
    /// (silence-during-playback law; the player's own keys
    /// are the player's, untouched).
    @ViewBuilder
    private var keyboardShortcutButtons: some View {
        Group {
            shortcutButton("1", label: L("dashboard.channels")) { selectTab(0) }
            shortcutButton("2", label: L("dashboard.settings")) { selectTab(1) }
            shortcutButton(",", label: L("dashboard.settings")) { selectTab(1) }
            shortcutButton("f", label: L("dashboard.search")) { selectTab(0) }
            shortcutButton("r", label: L("home.refresh.action")) {
                guard playerOverlay.presentation == nil else { return }
                Task { await store.loadPlaylist(playlist) }
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func shortcutButton(_ key: String, label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .keyboardShortcut(KeyEquivalent(key.first ?? " "), modifiers: .command)
    }

    private func selectTab(_ tab: Int) {
        guard playerOverlay.presentation == nil else { return }
        tabBinding.wrappedValue = tab
    }

    // MARK: - Build 61 (B8, B3 flag c): pending playback (T2)

    /// Consumes a `PendingPlayback` queued by the T2 launch-resume
    /// service and presents it through
    /// the SAME `M3UPlayerShell` path channel taps use. Mirrors
    /// `DashboardView.consumePendingPlayback` (same dictionary
    /// payload, same consume-once semantics).
    private func consumePendingPlayback() {
        guard playerOverlay.presentation == nil,
              store.activePlaylistId == playlist.id,
              !store.channels.isEmpty,
              let pending = PendingPlayback.consume(),
              pending["playlistId"] == nil || pending["playlistId"] == playlist.id.uuidString
        else { return }

        switch pending["kind"] {
        case "live":
            guard let streamId = pending["streamId"],
                  let channel = store.channels.first(where: { $0.id == streamId })
            else { return }
            presentM3UChannel(channel, resumeTimeMs: nil)
        case "resume":
            Task {
                let history = (try? await AppDatabase.shared.read { db in
                    try DBWatchHistory
                        .filter(Column("playlistId") == playlist.id)
                        .order(Column("lastWatchedAt").desc)
                        .fetchOne(db)
                }) ?? nil
                guard let history, playerOverlay.presentation == nil,
                      let channel = store.channels.first(where: { $0.id == history.streamId })
                else { return }
                presentM3UChannel(channel, resumeTimeMs: history.type == "live" ? nil : history.lastTimeMs)
            }
        default:
            return
        }
    }

    private func presentM3UChannel(_ channel: DBM3UChannel, resumeTimeMs: Int?) {
        guard M3UParser.sanitizedURL(from: channel.url) != nil else { return }
        // Build 95 (ERRORS): the queue comes from the SAME
        // processed per-group list the channels tab plays from
        // (hidden channels removed, sort + pinned-first applied,
        // canonical ungrouped key) — the raw store filter this
        // replaced kept hidden channels in the prev/next queue
        // and never matched the store's ungrouped key for
        // group-less channels (their queue silently fell back to
        // the single tapped channel, killing prev/next).
        let trimmedGroup = channel.groupTitle?.trimmingCharacters(in: .whitespaces) ?? ""
        let groupKey = trimmedGroup.isEmpty ? M3UContentStore.ungroupedLabel : trimmedGroup
        let queue = M3UChannelsView.processedByGroup(
            store.channelsByGroup, playlistId: playlist.id
        )[groupKey] ?? []
        playerOverlay.present {
            M3UPlayerShell(
                playlist: playlist,
                channel: channel,
                queue: queue.isEmpty ? [channel] : queue,
                resumeTimeMs: resumeTimeMs
            )
        }
    }
}
