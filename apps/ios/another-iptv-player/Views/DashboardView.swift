import GRDB
import SwiftUI

struct DashboardView: View {
    let playlist: Playlist
    let onDismiss: () -> Void
    /// Round 10: playlist switching from Settings ▸ My Playlists.
    let onSwitchPlaylist: (Playlist) -> Void
    @ObservedObject private var contentStore = PlaylistContentStore.shared
    /// F6 (B13): section visibility — hidden Movies/Series leave
    /// the tab bar (Home and Live are never hidable).
    @ObservedObject private var sectionVisibility = SectionVisibilityStore.shared
    /// Build 61 (B8): foreground returns consume pending playback
    /// requests (launch-resume).
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var playerOverlay = PlayerOverlayController()

    /// Last content tab is restored on launch; Settings stays ephemeral.
    @AppStorage(DashboardTab.storageKey) private var savedTab: Int = DashboardTab.live.rawValue
    @State private var selectedTab: DashboardTab

    init(playlist: Playlist, onDismiss: @escaping () -> Void, onSwitchPlaylist: @escaping (Playlist) -> Void) {
        self.playlist = playlist
        self.onDismiss = onDismiss
        self.onSwitchPlaylist = onSwitchPlaylist
        // Restore synchronously so the first frame already renders the correct tab.
        // An async restore in .task set selectedTab after the first render, causing a
        // Live→saved-tab flash and a title/tab desync ("title tam oturmuyor").
        _selectedTab = State(initialValue: DashboardTab.restoreInitialTab())
    }

    /// Settings selections are not persisted, so we never restore into it.
    /// Round 16 (P3): the round-14 tab-change slide state is GONE.
    /// The fade + 6 pt offset were applied to the whole TabView —
    /// system tab bar included — which made the bar double/shift
    /// during transitions on the owner's phone and fought the
    /// system's own bar morph. Tab changes are plain selection
    /// changes now (the system animates its bar itself); the B12
    /// light haptic stays.
    private var tabBinding: Binding<DashboardTab> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                guard newTab != selectedTab else { return }
                // B12 haptics map: light selection on tab change.
                Haptics.selection()
                // Build 95 (PRO): the selection change itself rides
                // the shared tab fade (Motion.tabFade collapses to
                // zero duration under Reduce Motion / intensity
                // .off), so the bar's pill + glow settle smoothly
                // instead of snapping. No container transform — the
                // round-16 P3 rule stands (the system animates its
                // own bar; nothing here offsets the TabView).
                // Build 97 (owner's build-96 recording): the fade
                // crossfades the ENTIRE tab contents — two full
                // catalog screens render on top of each other for
                // the fade's duration (double titles, ghosted
                // posters, torn frames on every switch) and the
                // doubled render is itself the hang he recorded.
                // The selection is a PLAIN change again (the
                // round-16 P3 discipline); the system animates
                // its own bar, and the tapped tab's content is
                // simply there.
                selectedTab = newTab
                if newTab.isPersisted { savedTab = newTab.rawValue }
            }
        )
    }

    /// Round 14/15 (B9 + C12): one tab label for every tab — a single
    /// icon weight family (semibold, filled symbols) and the selected
    /// tab's icon carries the accent under-glow.
    @ViewBuilder
    private func tabLabel(_ title: String, glyph: String, tab: DashboardTab) -> some View {
        let isSelected = selectedTab == tab
        Label {
            // ST5 (fixer): tab labels render in IBM Plex Sans Arabic
            // when the app language is Arabic; in every other
            // language the label keeps the tab bar's own system font
            // untouched (no explicit font applied at all).
            if AppFont.isArabic {
                Text(title)
                    .font(AppFont.uiFont(size: 10, semibold: isSelected))
            } else {
                Text(title)
            }
        } icon: {
            // ST4 (B7): custom flame-X-family line glyphs from the
            // asset catalog (template-rendered vector PDFs), NOT
            // stock system symbols. The ST2 signature glow under
            // the selected tab is the existing accent under-glow.
            // Build 95 (FX-APP W8): the glyph lives in its own
            // label-local view so it can carry the one-shot
            // selection pop — the animation stays INSIDE this
            // label's icon and never touches the TabView or its
            // containers (Round 16 P3 discipline above).
            // shahid-style: the glyph image carries the active-tab
            // dot (see ShahidTabIcon); the bar tints it green.
            Image(uiImage: ShahidTabIcon.image(
                asset: glyph.hasPrefix("sf:") ? nil : glyph,
                systemName: glyph.hasPrefix("sf:") ? String(glyph.dropFirst(3)) : nil,
                selected: isSelected
            ))
        }
    }

    // Build 92 (a16 F2): poster metrics derive from the
    // dashboard's OWN current size, tracked at runtime by the
    // `.onGeometryChange` on the root below — the old one-time
    // `UIScreen.main.bounds` snapshot never re-scaled when the
    // window changed (iPad Split View / Stage Manager), so
    // posters kept phone metrics in a resized window. The root
    // fills the window, so its geometry IS the window size;
    // the transient-shrink concern behind the old snapshot
    // does not apply at this level — the keyboard and the
    // player overlay this dashboard instead of resizing it.
    @State private var windowSize: CGSize = .zero
    private var posterMetrics: PosterMetrics {
        PosterMetrics(windowSize: windowSize)
    }
    @State private var showDownloadsSheet = false
    /// Build 92 (X3 F3): the ⌘F search sheet's state — the
    /// dashboard hosts the sheet so the shortcut works from
    /// every tab (see `keyboardShortcutButtons`).
    @State private var showShortcutSearch = false
    @State private var shortcutSearchText = ""
    /// shahid-style: the Search TAB's own query text.
    @State private var tabSearchText = ""
    /// shahid-style: Movies and Series moved from the tab bar to
    /// Home's category pills; they push onto Home's stack.
    @State private var homePath = NavigationPath()

    var body: some View {
        ZStack {
            TabView(selection: tabBinding) {
                Tab(value: DashboardTab.home) {
                    NavigationStack(path: $homePath) {
                        HomeView(
                            playlist: playlist,
                            onOpenLive: { tabBinding.wrappedValue = .live },
                            // shahid-style: the Movies / Series pills
                            // push the existing VODView / SeriesView
                            // onto Home's stack (same views, same
                            // data, same navigation modifier the
                            // retired tabs used).
                            onOpenMovies: {
                                guard sectionVisibility.isVisible(.movies) else { return }
                                homePath.append(HomeSectionRoute.movies)
                            },
                            onOpenSeries: {
                                guard sectionVisibility.isVisible(.series) else { return }
                                homePath.append(HomeSectionRoute.series)
                            },
                            // Finisher (C4 follow-up): Dashboard's existing
                            // playlist-switch mechanism, passed through so
                            // Home's quick-switcher actually switches.
                            onSwitchPlaylist: onSwitchPlaylist
                        )
                        // Round 8 (R-1): Home gets the Favorites star
                        // like every other content tab — it was the one
                        // tab Favorites could not be reached from.
                        // Round 10: the star moved INTO Home's own top
                        // bar (the STRONG-style bar carries it as its
                        // own button), so the nav-bar star is NOT added
                        // here — the Favorites entry exists exactly
                        // once on this tab, in the top bar.
                        // Round 11: the large "Home" title goes too —
                        // Home's own top bar is the top of the screen.
                        .dashboardNavigation(playlist: playlist, tabTitle: L("dashboard.home"), hidesNavigationBar: true)
                        .navigationDestination(for: HomeSectionRoute.self) { route in
                            switch route {
                            case .movies:
                                VODView(playlist: playlist)
                                    .dashboardNavigation(playlist: playlist, tabTitle: L("dashboard.movies"), type: "vod")
                            case .series:
                                SeriesView(playlist: playlist)
                                    .dashboardNavigation(playlist: playlist, tabTitle: L("dashboard.series"), type: "series")
                            }
                        }
                    }
                } label: { tabLabel(L("dashboard.home"), glyph: "TabGlyphHome", tab: DashboardTab.home) }

                Tab(value: DashboardTab.live) {
                    NavigationStack {
                        LiveStreamsView(playlist: playlist, onSwitchPlaylist: onSwitchPlaylist)
                            // Build 90 (F2): the bar is hidden on this
                            // tab too — build 89 moved the title and
                            // actions into the in-scroll header pill,
                            // but this modifier still rendered its own
                            // large "Live TV" title and Favorites star
                            // above the pill (title twice, star twice
                            // in the owner's recording). Home's
                            // pattern: hide the bar here; pushed
                            // screens declare their own titles and
                            // get it back.
                            .dashboardNavigation(playlist: playlist, tabTitle: L("dashboard.live"), type: "live", hidesNavigationBar: true)
                    }
                } label: { tabLabel(L("dashboard.live"), glyph: "TabGlyphLive", tab: DashboardTab.live) }

                // shahid-style: the bar is Home / Live / Search /
                // My List / Account. Search is the same SearchView
                // the Home sheet presents; My List is the existing
                // FavoritesView (favorites + Watch Later), shown
                // while the Library section is visible.
                Tab(value: DashboardTab.search) {
                    NavigationStack {
                        SearchView(playlist: playlist, searchText: $tabSearchText, initialFilter: .all, isTabRoot: true)
                            .toolbar(.hidden, for: .navigationBar)
                    }
                } label: { tabLabel(L("dashboard.search"), glyph: "sf:magnifyingglass", tab: DashboardTab.search) }

                if sectionVisibility.isVisible(.library) {
                    Tab(value: DashboardTab.myList) {
                        NavigationStack {
                            FavoritesView(playlist: playlist, isTabRoot: true)
                        }
                    } label: { tabLabel(L("dashboard.my_list"), glyph: "sf:plus.rectangle.on.rectangle", tab: DashboardTab.myList) }
                }

                Tab(value: DashboardTab.settings) {
                    NavigationStack {
                        // Build 65 (Settings style 2): the tab
                        // opens on the Visual Cards hub; the full
                        // form lives one tap inside it.
                        SettingsHubView(playlist: playlist, onDismiss: onDismiss, onSwitchPlaylist: onSwitchPlaylist)
                            .dashboardNavigation(playlist: playlist, tabTitle: L("dashboard.account"))
                    }
                } label: { tabLabel(L("dashboard.account"), glyph: "sf:person.crop.circle", tab: DashboardTab.settings) }

                // Round 7: NO Search tab. Round 5's six tabs made iOS
                // collapse everything past the fifth into an automatic
                // "More" tab that buried Settings + Search together —
                // the owner ordered "More" gone: the bar is exactly
                // Home / Live TV / Movies / Series / Settings. Search
                // itself is untouched: it lives at the top of every
                // content tab (HomeSearchBar → SearchView sheet), which
                // is also the app's ONE search entry (no duplication).
                // The bar is the standard system tab bar with five
                // labeled tabs. Five tabs fit the system bar, so the
                // "More" collapse cannot occur. Search stays
                // exactly where it was.
            }
            // Round 16 (P3): NO container animation/offset and no
            // .sidebarAdaptable. The adaptable style presents the
            // bar as a floating overlay on iPhone — content scrolls
            // underneath it and bottom rows rest hidden behind it,
            // and the round-14 fade+offset on the container made
            // the bar double/shift mid-transition. The standard
            // tab bar reserves the bottom safe area again (on
            // iOS 26 it is still the floating glass pill; on
            // iOS 18 the AppChrome opaque dark bar), there is
            // exactly one bar instance at all times, and its
            // targets are the platform-standard size.
            .environment(\.posterMetrics, posterMetrics)
            // Build 92 (a17 F5): the ONE Downloads sheet host is
            // this dashboard's (below); tab content such as
            // Home's top bar requests it through this action.
            .environment(\.openDownloadsSheet) { showDownloadsSheet = true }
            // W2b (B7): regular-width iPad gets the sidebar form of
            // the SAME tab bar; compact width is unchanged.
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
            // Animate only insertion/removal. A source switch changes presentation.id while
            // preserving PlayerView identity and must not animate the entire player subtree.
            .animation(.easeOut(duration: 0.14), value: playerOverlay.presentation != nil)
            .zIndex(10_000)
        }
        .environmentObject(playerOverlay)
        // Build 92 (X3 F3): hardware-keyboard shortcuts ride in
        // the background — hidden buttons are the standard
        // SwiftUI carrier for commands without chrome.
        .background { keyboardShortcutButtons }
        // Build 92 (a16 F2): keep the tracked window size (and
        // with it the poster metrics) current across rotation,
        // Split View and Stage Manager resizes.
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newSize in
            windowSize = newSize
        }
        // G5 (B13): the shared offline indicator — local content
        // (cached catalog, downloads) stays usable beneath it.
        // Build 66 (item 10): gated on no player presentation —
        // while anything plays, nothing appears over playback.
        .overlay(alignment: .top) {
            if playerOverlay.presentation == nil {
                OfflineBannerView()
            }
        }
        // F6 (B13): if the section the user is standing in gets
        // hidden from Settings, land on Home instead of a vanished
        // tab.
        .onChange(of: sectionVisibility.hiddenSections) { _, hidden in
            // shahid-style: Movies / Series live on Home's stack now —
            // a hidden one pops Home back to its root; a hidden
            // Library takes the My List tab with it.
            if hidden.contains(.movies) || hidden.contains(.series) {
                if !homePath.isEmpty { homePath = NavigationPath() }
            }
            if selectedTab == .myList && hidden.contains(.library) {
                selectedTab = .home
            }
        }
        .task(id: playlist.id) {
            await contentStore.loadPlaylist(playlist)
            // Round 12 (point 9): keep the provider-expiry record
            // fresh for the playback gate (no-op when verified within
            // the last 6 hours; Xtream playlists only).
            await ProviderExpiryStore.refreshIfStale(playlist: playlist)
            // Round 15 (C11): after the catalog load — schedule
            // expiry alerts from the recorded exp_dates and consume
            // any pending playback request. The scheduler step is
            // gated by its own settings toggle inside the
            // scheduler; authorization is only requested when there
            // is something real to schedule.
            await NotificationScheduler.scheduleExpiryAlerts(for: [playlist])
            consumePendingPlayback()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            consumePendingPlayback()
        }
        .alert(L("loading.error.title"), isPresented: Binding(
            get: {
                contentStore.loadError != nil
                    && contentStore.activePlaylistId == playlist.id
                    && !contentStore.isLoading
                    // Build 95 (dedup): with an empty catalog every
                    // tab already renders this same error in place
                    // (CatalogLoadErrorView in Home/Live/VOD/Series)
                    // — the alert over it was the identical message
                    // twice. The alert survives as the ONE error
                    // surface when the catalog has content (e.g. a
                    // failed refresh), where no tab shows it in
                    // place. Mirrors the M3UDashboardView gate.
                    && !(contentStore.liveStreams.isEmpty
                        && contentStore.vodStreams.isEmpty
                        && contentStore.seriesItems.isEmpty)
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
        // Build 64 (A3-i): the parked-presentation warning is NO
        // LONGER a SwiftUI alert on this view — a sheet (Search,
        // detail) covers the dashboard and hid it, which is
        // exactly how episode taps died silently in build 63. The
        // UIKit presenter shows it on the topmost controller.
        .onChange(of: playerOverlay.pendingPresentation != nil) { _, isParked in
            if isParked {
                DownloadWarningPresenter.presentIfNeeded(controller: playerOverlay) {
                    showDownloadsSheet = true
                }
            }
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
            // Build 95 (PRO): the canonical sheet treatment.
            .appSheet()
        }
        // Build 92 (X3 F3): the ⌘F search sheet — the same
        // SearchView Home presents from its top bar, hosted by
        // the dashboard so the shortcut works from every tab.
        .sheet(isPresented: $showShortcutSearch) {
            NavigationStack {
                SearchView(playlist: playlist, searchText: $shortcutSearchText, initialFilter: .all)
            }
            .environmentObject(playerOverlay)
            // Build 95 (PRO): the canonical sheet treatment.
            .appSheet()
        }
    }

    // MARK: - Keyboard shortcuts (build 92, X3 F3)

    /// Hardware-keyboard shortcuts (iPad / Mac): ⌘1–⌘5 switch
    /// tabs by their FIXED identities — Home / Live / Movies /
    /// Series / Settings, the tab raw values — ⌘, also opens
    /// Settings, ⌘F presents the dashboard's search sheet, and
    /// ⌘R refreshes the catalog from the network. Every action
    /// is inert while a player presentation is up: the
    /// silence-during-playback law, and the player's own keys
    /// belong to the player (untouched by design).
    @ViewBuilder
    private var keyboardShortcutButtons: some View {
        Group {
            shortcutButton("1", label: L("dashboard.home")) { selectTab(.home) }
            shortcutButton("2", label: L("dashboard.live")) { selectTab(.live) }
            shortcutButton("3", label: L("dashboard.search")) { selectTab(.search) }
            shortcutButton("4", label: L("dashboard.my_list")) { selectTab(.myList) }
            shortcutButton("5", label: L("dashboard.account")) { selectTab(.settings) }
            shortcutButton(",", label: L("dashboard.account")) { selectTab(.settings) }
            shortcutButton("f", label: L("dashboard.search")) {
                guard playerOverlay.presentation == nil else { return }
                showShortcutSearch = true
            }
            shortcutButton("r", label: L("home.refresh.action")) {
                guard playerOverlay.presentation == nil else { return }
                Task { await contentStore.refreshFromNetwork(playlist: playlist) }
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

    private func selectTab(_ tab: DashboardTab) {
        guard playerOverlay.presentation == nil else { return }
        // A hidden section has no tab to land on — its shortcut
        // stays inert rather than selecting a void (the tab
        // returns with its section, shortcut included).
        if tab == .myList && !sectionVisibility.isVisible(.library) { return }
        // Movies / Series are not tabs any more (shahid-style).
        if tab == .movies || tab == .series || tab == .sports { return }
        tabBinding.wrappedValue = tab
    }

    // MARK: - Pending playback (launch-resume)

    /// Consumes a pending request stored in `PendingPlayback`
    /// (`Models/PendingPlayback.swift`, queued by
    /// `LaunchResumeService`) and
    /// presents playback through the SAME overlay path the Home
    /// history rows use. Requests for another playlist, or while a
    /// player is already up, are dropped (consume-once).
    private func consumePendingPlayback() {
        guard playerOverlay.presentation == nil,
              let pending = PendingPlayback.consume(),
              pending["playlistId"] == nil || pending["playlistId"] == playlist.id.uuidString
        else { return }

        switch pending["kind"] {
        case "live":
            guard let streamId = pending["streamId"].flatMap(Int.init),
                  let stream = contentStore.liveStreams.first(where: { $0.stream.streamId == streamId })?.stream
            else { return }
            let live = LiveChannelCategorySection.xtreamLiveQueue()
            playerOverlay.present(playlistId: playlist.id) {
                LivePlayerShell(playlist: playlist, queue: live.queue, sections: live.sections,
                                initialStream: stream, initialHistory: nil, subtitle: nil)
            }
        case "resume":
            Task {
                let history = (try? await AppDatabase.shared.read { db in
                    try DBWatchHistory
                        .filter(Column("playlistId") == playlist.id)
                        .order(Column("lastWatchedAt").desc)
                        .fetchOne(db)
                }) ?? nil
                guard let history, playerOverlay.presentation == nil else { return }
                presentPendingHistory(history)
            }
        default:
            return
        }
    }

    /// Mirrors HomeView's history routing: series episodes go
    /// through `HistorySeriesPlayerShell`, live through
    /// `LivePlayerShell`, everything else through `PlayerView`
    /// with its saved resume position.
    private func presentPendingHistory(_ item: DBWatchHistory) {
        let builder = PlaybackURLBuilder(playlist: playlist)
        switch item.type {
        case "series":
            guard let url = builder.seriesURL(streamId: item.streamId, containerExtension: item.containerExtension) else { return }
            playerOverlay.present(playlistId: playlist.id) {
                HistorySeriesPlayerShell(playlist: playlist, history: item, url: url)
            }
        case "live":
            guard let streamId = Int(item.streamId) else { return }
            let stream = contentStore.liveStreams.first(where: { $0.stream.streamId == streamId })?.stream
                ?? DBLiveStream(streamId: streamId, name: item.title, streamIcon: item.imageURL,
                                categoryId: nil, sortIndex: 0, playlistId: playlist.id)
            let live = LiveChannelCategorySection.xtreamLiveQueue()
            playerOverlay.present(playlistId: playlist.id) {
                LivePlayerShell(playlist: playlist, queue: live.queue, sections: live.sections,
                                initialStream: stream, initialHistory: item, subtitle: nil)
            }
        default:
            guard let url = builder.movieURL(streamId: Int(item.streamId) ?? 0,
                                             containerExtension: item.containerExtension) else { return }
            playerOverlay.present(playlistId: playlist.id) {
                PlayerView(
                    url: url,
                    title: item.title,
                    subtitle: item.secondaryTitle,
                    artworkURL: item.imageURL.flatMap { ArtworkURL.url(from: $0) },
                    isLiveStream: false,
                    playlistId: playlist.id,
                    streamId: item.streamId,
                    type: item.type,
                    seriesId: item.seriesId,
                    resumeTimeMs: item.lastTimeMs
                )
            }
        }
    }

}

// MARK: - Dashboard Tab
private enum DashboardTab: Int, CaseIterable {
    case home = 0
    case live = 1
    case movies = 2
    case series = 3
    case settings = 4
    // A retired tab once held rawValue 5. The case STAYS: a
    // selection stored by those older builds still decodes to a
    // known case, and `restoreInitialTab` maps it to Home. No
    // tab is ever created for it, and the other five raw values
    // keep their exact meanings — nothing is renumbered.
    case sports = 5
    // shahid-style tabs. Movies (2) and Series (3) are retired as
    // tabs — like the raw-5 case, they stay decodable and restore
    // maps them to Home; nothing is renumbered.
    case search = 6
    case myList = 7

    static let storageKey = "dashboard_selected_tab"

    /// Only content tabs are persisted; Settings is ephemeral by design.
    /// (Expressed as `!= .settings` — identical results for the
    /// five live cases. The retired raw-5 case never reaches
    /// this check: restore maps it to Home first.)
    var isPersisted: Bool { self != .settings }

    /// Round 15 (C11): the two locked tab-migration flags and their
    /// index shifting are REMOVED — the fossils dated from the era when
    /// Home was removed (v1) and re-added (v2), and both migrations have
    /// long since latched on every installed device. The stored index
    /// is now simply clamped to the valid range; a missing value is a
    /// first launch and lands on Home, and an ephemeral Settings value
    /// keeps its historical fallback to Live.
    static func restoreInitialTab() -> DashboardTab {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: storageKey) != nil else { return .home }
        // The clamp's upper bound is the largest case raw value
        // (the retired tab = 5), so a stored selection for it
        // decodes as the retired case and hits the mapping below
        // instead of being clamped onto another tab. For every
        // value stored by earlier builds (0–4) the clamp behaves
        // exactly as before.
        let maxRawValue = DashboardTab.allCases.map(\.rawValue).max() ?? DashboardTab.settings.rawValue
        let clamped = min(max(defaults.integer(forKey: storageKey), 0), maxRawValue)
        let tab = DashboardTab(rawValue: clamped) ?? .home
        // The retired tab no longer exists — a stored selection
        // for it lands on Home.
        if tab == .sports { return .home }
        // shahid-style: Movies / Series are no longer tabs.
        if tab == .movies || tab == .series { return .home }
        // A My List selection whose Library section has since been
        // hidden has no tab to land on.
        if tab == .myList && !SectionVisibilityStore.shared.isVisible(.library) { return .home }
        return tab.isPersisted ? tab : .live
    }

}

/// shahid-style: Home's pushed category pages (the Movies / Series
/// pills).
private enum HomeSectionRoute: Hashable {
    case movies
    case series
}

// MARK: - Dashboard Navigation Modifier
private struct DashboardNavigationModifier: ViewModifier {
    let playlist: Playlist
    let tabTitle: String
    let type: String?
    /// Round 11 (owner, build 47): Home carries its own STRONG-style
    /// top bar (Super X wordmark + action buttons) as the top of the
    /// screen — the large "Home" navigation title above it was
    /// duplicated chrome. Home therefore hides the navigation bar
    /// entirely; pushed screens (Notifications, Downloads, detail
    /// pages) declare their own titles and get the bar back.
    var hidesNavigationBar: Bool = false
    @Environment(\.posterMetrics) private var posterMetrics

    func body(content: Content) -> some View {
        content
            .navigationTitle(hidesNavigationBar ? "" : tabTitle)
            .navigationBarTitleDisplayMode(hidesNavigationBar ? .inline : .large)
            .toolbar {
                if let type = type {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        NavigationLink(destination: FavoritesView(playlist: playlist, initialType: type)) {
                            Image(systemName: "star.fill")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                }
            }
            .toolbar(hidesNavigationBar ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

extension View {
    // Round 8 (F-8): the modifier's old `onDismiss` parameter was dead —
    // accepted at every call site but never used (the modifier renders
    // no dismiss control; the real back-to-gate path is the Settings
    // "Back to Playlists" row, which calls DashboardView's own
    // `onDismiss`). Parameter removed from the modifier, this helper,
    // and all five call sites.
    func dashboardNavigation(playlist: Playlist, tabTitle: String, type: String? = nil, hidesNavigationBar: Bool = false) -> some View {
        modifier(DashboardNavigationModifier(playlist: playlist, tabTitle: tabTitle, type: type, hidesNavigationBar: hidesNavigationBar))
    }
}

// MARK: - Open Downloads environment action

/// Build 92 (a17 F5): Downloads has exactly ONE sheet host per
/// dashboard — DashboardView's here, M3UDashboardView's there.
/// Screens inside the tabs (Home's top bar) request it through
/// this environment action instead of presenting a second
/// sheet of their own. The default is a no-op (a tab shown
/// outside a dashboard host simply does nothing).
private struct OpenDownloadsSheetKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var openDownloadsSheet: () -> Void {
        get { self[OpenDownloadsSheetKey.self] }
        set { self[OpenDownloadsSheetKey.self] = newValue }
    }
}
