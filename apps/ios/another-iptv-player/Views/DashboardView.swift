import SwiftUI

struct DashboardView: View {
    let playlist: Playlist
    let onDismiss: () -> Void
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    @ObservedObject private var epgStore = EPGStore.shared
    @StateObject private var playerOverlay = PlayerOverlayController()

    /// Last content tab is restored on launch; Settings/Search stay ephemeral.
    @AppStorage(DashboardTab.storageKey) private var savedTab: Int = DashboardTab.home.rawValue
    @State private var selectedTab: DashboardTab

    @State private var globalSearchText: String = ""

    init(playlist: Playlist, onDismiss: @escaping () -> Void) {
        self.playlist = playlist
        self.onDismiss = onDismiss
        // Restore synchronously so the first frame already renders the correct tab.
        // An async restore in .task set selectedTab after the first render, causing a
        // Live→saved-tab flash and a title/tab desync ("title tam oturmuyor").
        _selectedTab = State(initialValue: DashboardTab.restoreInitialTab())
    }

    /// Settings/Search selections are not persisted, so we never restore into them.
    private var tabBinding: Binding<DashboardTab> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                selectedTab = newTab
                if newTab.isPersisted { savedTab = newTab.rawValue }
            }
        )
    }

    // Keep poster sizing tied to the display, not to this view's transient layout.
    // Keyboard/status-bar/player transitions can temporarily shrink GeometryReader.
    private let posterMetrics = PosterMetrics(windowSize: UIScreen.main.bounds.size)
    @State private var showDownloadsSheet = false

    /// Tab bar selection works in raw tab values; unknown values are ignored.
    private var tabBarBinding: Binding<Int> {
        Binding(
            get: { selectedTab.rawValue },
            set: { raw in
                if let tab = DashboardTab(rawValue: raw) {
                    tabBinding.wrappedValue = tab
                }
            }
        )
    }

    private var tabBarItems: [OndoTabItem] {
        // Build 103 (Strong): Home · Live · Movies · Series · Settings.
        // My List stays a Tab above and remains reachable from the section
        // headers and detail screens; Settings joins the bar per the
        // approved mockups.
        [
            OndoTabItem(value: DashboardTab.home.rawValue, icon: "house", title: L("dashboard.home")),
            OndoTabItem(value: DashboardTab.live.rawValue, icon: "dot.radiowaves.left.and.right", title: L("dashboard.live")),
            OndoTabItem(value: DashboardTab.movies.rawValue, icon: "film", title: L("dashboard.movies")),
            OndoTabItem(value: DashboardTab.series.rawValue, icon: "play.tv", title: L("dashboard.series")),
            OndoTabItem(value: DashboardTab.settings.rawValue, icon: "gearshape", title: L("dashboard.settings"))
        ]
    }

    private func openSettings() {
        selectedTab = .settings
    }

    var body: some View {
        ZStack {
            TabView(selection: tabBinding) {
                Tab(L("dashboard.home"), systemImage: "house", value: DashboardTab.home) {
                    NavigationStack {
                        HomeView(
                            playlist: playlist,
                            onSwitchAccount: onDismiss,
                            onOpenSettings: openSettings
                        )
                        .toolbar(.hidden, for: .tabBar)
                        .toolbar(.hidden, for: .navigationBar)
                    }
                }

                Tab(L("dashboard.live"), systemImage: "tv", value: DashboardTab.live) {
                    NavigationStack {
                        LiveStreamsView(playlist: playlist, onOpenSettings: openSettings)
                            .toolbar(.hidden, for: .tabBar)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                }

                Tab(L("dashboard.movies"), systemImage: "film", value: DashboardTab.movies) {
                    NavigationStack {
                        VODView(playlist: playlist, onOpenSettings: openSettings)
                            .toolbar(.hidden, for: .tabBar)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                }

                Tab(L("dashboard.series"), systemImage: "play.tv", value: DashboardTab.series) {
                    NavigationStack {
                        SeriesView(playlist: playlist, onOpenSettings: openSettings)
                            .toolbar(.hidden, for: .tabBar)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                }

                Tab(L("noir.my_list"), systemImage: "bookmark", value: DashboardTab.myList) {
                    NavigationStack {
                        FavoritesView(playlist: playlist)
                            .toolbar(.hidden, for: .tabBar)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                }

                Tab(L("dashboard.settings"), systemImage: "gear", value: DashboardTab.settings) {
                    NavigationStack {
                        PlaylistSettingsView(playlist: playlist, onDismiss: onDismiss)
                            .toolbar(.hidden, for: .tabBar)
                            .toolbar(.hidden, for: .navigationBar)
                            .ondoTabClearance()
                    }
                }

                Tab(L("dashboard.search"), systemImage: "magnifyingglass", value: DashboardTab.search, role: .search) {
                    NavigationStack {
                        SearchView(playlist: playlist, searchText: $globalSearchText)
                            .navigationTitle(L("dashboard.search"))
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar(.hidden, for: .tabBar)
                            .ondoTabClearance()
                    }
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .environment(\.posterMetrics, posterMetrics)

            // Full-width bottom tab bar (Ondo) — replaces the system tab bar visually.
            // Hidden while the mini player is docked at the bottom.
            if playerOverlay.presentation == nil || playerOverlay.mode != .mini {
                VStack {
                    Spacer()
                    OndoTabBar(items: tabBarItems, selection: tabBarBinding)
                }
                .zIndex(5_000)
            }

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
            // Animate only insertion/removal. A source switch changes presentation.id while
            // preserving PlayerView identity and must not animate the entire player subtree.
            .animation(.easeOut(duration: 0.14), value: playerOverlay.presentation != nil)
            .zIndex(10_000)
        }
        .environmentObject(playerOverlay)
        .environment(\.epgSnapshot, epgStore.snapshot)
        // Search is not in the tab bar; header search buttons post this instead.
        .onReceive(NotificationCenter.default.publisher(for: .superXOpenSearch)) { _ in
            selectedTab = .search
        }
        .task(id: playlist.id) {
            await contentStore.loadPlaylist(playlist)
            // Bind the EPG store to this playlist and refresh the guide if stale.
            // Runs after the catalog load so the wanted-channel set is populated.
            epgStore.setActivePlaylist(playlist)
            await epgStore.refreshIfStale(playlist: playlist)
        }
        .alert(L("loading.error.title"), isPresented: Binding(
            get: {
                contentStore.loadError != nil
                    && contentStore.activePlaylistId == playlist.id
                    && !contentStore.isLoading
            },
            set: { if !$0 { contentStore.loadError = nil } }
        )) {
            Button(L("common.ok")) {
                contentStore.loadError = nil
            }
            Button(L("common.try_again")) {
                contentStore.loadError = nil
                Task { await contentStore.loadPlaylist(playlist) }
            }
        } message: {
            Text(contentStore.loadError ?? "")
        }
        .alert(L("download.player_warning.title"), isPresented: Binding(
            get: { playerOverlay.pendingPresentation != nil },
            set: { if !$0 { playerOverlay.cancelPending() } }
        )) {
            Button(L("common.cancel"), role: .cancel) {
                playerOverlay.cancelPending()
            }
            Button(L("download.player_warning.go_to_downloads")) {
                playerOverlay.cancelPending()
                showDownloadsSheet = true
            }
            Button(L("download.player_warning.continue")) {
                playerOverlay.confirmPending()
            }
        } message: {
            Text(L("download.player_warning.message"))
        }
        .sheet(isPresented: $showDownloadsSheet) {
            NavigationStack {
                DownloadsView(playlist: playlist)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("common.close")) { showDownloadsSheet = false }
                        }
                    }
            }
            .environmentObject(playerOverlay)
        }
    }


}

// MARK: - Dashboard Tab
private enum DashboardTab: Int, CaseIterable {
    case live = 0
    case movies = 1
    case series = 2
    case settings = 3
    case search = 4
    /// Added in build 101 (Noir redesign). Appended so persisted raw values
    /// 0–4 keep their meaning; Home is a persisted content tab like the others.
    case home = 5
    /// Added in build 102 (Ondo restyle). Appended only — raw values 0–5 keep
    /// their meaning; My List is a persisted content tab like the others.
    case myList = 6

    static let storageKey = "dashboard_selected_tab"
    private static let migrationKey = "dashboard_removed_home_tab_migration_v1"

    /// Only content tabs are persisted; Settings/Search are ephemeral by design.
    var isPersisted: Bool { self != .settings && self != .search }

    /// Reads the persisted tab, applies the one-time "Home tab removed" index shift,
    /// and clamps anything invalid or ephemeral back to a content tab so the restored
    /// selection is always a valid, persistable tab.
    static func restoreInitialTab() -> DashboardTab {
        let defaults = UserDefaults.standard
        // Fresh install (nothing ever persisted): start on Home (build 101).
        if defaults.object(forKey: storageKey) == nil {
            defaults.set(true, forKey: migrationKey)
            return .home
        }
        var raw = defaults.integer(forKey: storageKey)
        if !defaults.bool(forKey: migrationKey) {
            if raw != 0 { raw -= 1 }
            defaults.set(raw, forKey: storageKey)
            defaults.set(true, forKey: migrationKey)
        }
        let tab = DashboardTab(rawValue: raw) ?? .home
        return tab.isPersisted ? tab : .home
    }
}

// MARK: - Dashboard Navigation Modifier
private struct DashboardNavigationModifier: ViewModifier {
    let playlist: Playlist
    let tabTitle: String
    let type: String?
    let onDismiss: () -> Void
    @Environment(\.posterMetrics) private var posterMetrics

    func body(content: Content) -> some View {
        content
            .navigationTitle(tabTitle)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if let type = type {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        NavigationLink(destination: FavoritesView(playlist: playlist, initialType: type)) {
                            Image(systemName: "star.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

extension View {
    func dashboardNavigation(playlist: Playlist, tabTitle: String, type: String? = nil, onDismiss: @escaping () -> Void) -> some View {
        modifier(DashboardNavigationModifier(playlist: playlist, tabTitle: tabTitle, type: type, onDismiss: onDismiss))
    }
}
