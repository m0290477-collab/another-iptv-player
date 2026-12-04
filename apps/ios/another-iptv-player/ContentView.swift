import SwiftUI
import GRDBQuery
import GRDB

struct ContentView: View {
    @Query<PlaylistRequest> private var playlists: [Playlist]?
    
    init() {
        _playlists = Query(PlaylistRequest(), in: \.appDatabase)
    }
    @State private var selectedPlaylist: Playlist?
    @State private var hasAttemptedAutoLoad = false
    /// Round 11: an explicit sign-out (the dashboards' onDismiss)
    /// suppresses auto-load for the rest of the session, so the user
    /// actually lands on the gate; a fresh launch always auto-enters
    /// when a saved playlist exists.
    @State private var suppressAutoLoad = false
    @State private var showStorageWarning = false
    /// Build 66 (W4, item 15a): storage could not be opened at all
    /// at launch — the whole UI is replaced by the recovery screen
    /// until a retry succeeds.
    @State private var storageUnavailable = AppDatabase.isStorageUnavailable
    /// Build 61 (B10, L4): the full-screen expired state for the
    /// playlist auto-load would have entered, plus its Renew
    /// (edit-form) sheet.
    @State private var expiredCandidate: Playlist?
    @State private var playlistToRenew: Playlist?
    /// Build 61 (D2, B6): the branded splash covers the cold start
    /// until the playlists query has answered — the moment the gate
    /// or the auto-loaded dashboard underneath is ready.
    /// Build 88 (A4): dismissal still waits for that answer, but
    /// never lands before the owner's 2.5 s minimum dwell.
    @State private var showSplash = true
    /// Build 88 (A4): the minimum-dwell clock. A static so a
    /// hierarchy rebuild (e.g. a language change re-creating
    /// this view) does not restart it — it measures from the
    /// process's first ContentView, i.e. from launch, once.
    private static let splashLaunchDate = Date()
    /// Build 88 (A4): the pending minimum-dwell dismissal, so
    /// repeated readiness callbacks schedule it at most once.
    @State private var splashDismissTask: Task<Void, Never>?
    /// Build 61 (F4, B13): first-run onboarding completion flag.
    /// First launch only; the T6 erase wipes the whole
    /// UserDefaults domain, which resets it (verified in B13's
    /// report — the erase uses `removePersistentDomain`, not a
    /// key list).
    @AppStorage("onboarding.completed.v1") private var onboardingCompleted = false
    /// Build 61 (N2, B13): observes the reinstall-restore pass so
    /// its ONE small notice can be shown (and acknowledged) here.
    @ObservedObject private var restoreService = PlaylistRestoreService.shared
    /// Build 61 (B15, W1): the app-open lock. While locked, the
    /// body renders ONLY the lock screen — the gate, onboarding
    /// and dashboards below are not in the hierarchy at all.
    @ObservedObject private var appLock = AppLockService.shared

    /// Build 95 (security): drives the app-switcher privacy cover
    /// at the end of `body` below.
    @Environment(\.scenePhase) private var scenePhase

    private let lastPlaylistKey = "lastPlaylistId"

    // MARK: - Build 95 (gate W4): entry transitions
    //
    // Presentation ONLY: the splash → gate → main-app handoffs
    // share ONE crossfade curve and one subtle settle, so the
    // entry reads as a single continuous motion instead of a
    // stack of unrelated cuts. Every animation below routes
    // through `Motion.animate` — the app's single motion gate —
    // so under Reduce Motion / motion-off the curve collapses
    // to nil and every handoff is an instant swap with no
    // spatial movement at all (the B12 law). No state, timing
    // or routing condition changes: the transitions animate
    // DURING the existing state changes and add no delay.

    /// The root branch identity, used ONLY to key the root
    /// crossfade. Derived from the exact conditions the body
    /// branches on below; it decides nothing itself.
    private var rootBranch: Int {
        if storageUnavailable { return 2 }
        if appLock.isLocked { return 1 }
        return 0
    }

    /// The ONE entry curve (0.35 s ease-in-out — the duration
    /// the gate ↔ dashboard swaps already used).
    private var entryAnimation: Animation? {
        Motion.animate(.easeInOut(duration: 0.35))
    }

    /// Dashboard entry: fade in with a single 8 pt rise — the
    /// gate "hands over" the screen and Home settles into
    /// place ONCE (the dashboards' own shelf/section entrances
    /// already ran underneath the splash / during the fade;
    /// this container move is the only visible one). Removal
    /// is a plain fade back to the gate.
    private var dashboardEntryTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 8)),
            removal: .opacity
        )
    }

    /// Gate entry: plain fade in (it is usually revealed by
    /// the splash fade, not by its own insertion). Removal
    /// recedes — fade + a 0.98 settle-back — as the dashboard
    /// rises over it, so the two halves read as one handoff.
    private var gateEntryTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity,
            removal: .opacity.combined(with: .scale(scale: 0.98))
        )
    }

    /// Splash exit: fade out while gently expanding (1.05) —
    /// the brand surface dissolves outward as the content
    /// underneath settles up into place. Insertion stays a
    /// plain fade: at cold start the splash must cover
    /// instantly, and its own internal entrance (SplashView)
    /// owns the arrival — no second animation on this level.
    private var splashExitTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity,
            removal: .opacity.combined(with: .scale(scale: 1.05))
        )
    }

    var body: some View {
        // === B15 (build 61) W1: app-open lock gate ===
        Group {
            if storageUnavailable {
                // Build 66 (W4, item 15a): no usable store exists —
                // nothing below may render (every screen queries the
                // placeholder DB). Only the recovery screen shows.
                StorageUnavailableView(
                    onRetry: { AppDatabase.retryStorageOpen() },
                    onRecovered: { storageUnavailable = false }
                )
                // Build 95 (gate W4): root branches crossfade
                // instead of hard-cutting (see rootBranch above).
                .transition(.opacity)
            } else if appLock.isLocked {
                AppLockView()
                    .transition(.opacity)
            } else {
                mainBody
                    .transition(.opacity)
            }
        }
        .animation(entryAnimation, value: rootBranch)
        // === End B15 W1 ===
        // Build 95 (PRO): the three app-level states (storage
        // recovery / lock / main) cross-fade on the shared sheet-swap
        // ease instead of hard-cutting; Motion collapses it to
        // instant under Reduce Motion / intensity .off.
        .animation(Motion.animate(Motion.sheetSwap), value: storageUnavailable)
        .animation(Motion.animate(Motion.sheetSwap), value: appLock.isLocked)
        // Build 61 fixer (ST5 application): IBM Plex Sans Arabic as
        // the ENVIRONMENT DEFAULT font for the whole app — Arabic UI
        // text that does not hard-specify its own font renders in the
        // bundled face. `environmentDefault` is nil for every other
        // language, so Latin is byte-for-byte unaffected. (AppRootView
        // rebuilds this hierarchy on a language change, so the value
        // is re-read then.) Hard-specified system fonts on individual
        // views keep their own font — the documented ST5 limit.
        .font(AppFont.environmentDefault)
        // Build 95 (security): privacy cover — whenever the app is
        // not active (app switcher / snapshot capture), hide the
        // underlying screen (playlist and account details, content)
        // behind the app mark. Independent of the opt-in app lock.
        .overlay {
            if scenePhase != .active {
                ZStack {
                    Color.black
                    Image("LaunchMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 96, height: 96)
                }
                .ignoresSafeArea()
            }
        }
    }

    private var mainBody: some View {
        storageAwareBody
            // Build 95 (gate W4): the ONE settle underneath the
            // splash. While the splash covers, the content sits
            // a breath low/small (0.98, +6 pt — invisible under
            // the opaque splash); when `showSplash` flips, it
            // eases up into place over 0.45 s, slightly
            // outlasting the splash's own 0.3 s fade, so the
            // reveal reads as the splash handing the screen
            // over rather than a cover being lifted off a
            // static frame. Keyed to `showSplash` ONLY — later
            // branch swaps inside never re-trigger it, and
            // under Reduce Motion the animation is nil and the
            // content is simply at rest when the splash goes.
            .scaleEffect(showSplash ? 0.98 : 1)
            .offset(y: showSplash ? 6 : 0)
            .animation(Motion.animate(.easeOut(duration: 0.45)), value: showSplash)
            .overlay {
                if showSplash {
                    SplashView()
                        .transition(splashExitTransition)
                        .zIndex(100)
                }
            }
            // F4: onboarding sits UNDER the splash and ABOVE the
            // gate/dashboard — on a first launch it is revealed as
            // the splash fades and must be finished or skipped
            // before the gate is reachable. On later launches the
            // flag is already set and this never renders.
            .overlay {
                if !showSplash && !onboardingCompleted {
                    OnboardingView {
                        withAnimation(Motion.animate(.easeInOut(duration: 0.3))) {
                            onboardingCompleted = true
                        }
                    }
                    .transition(.opacity)
                    .zIndex(90)
                }
            }
            // N2: the ONE restored-playlists notice for this launch.
            .alert(L("restored.title"), isPresented: Binding(
                get: { restoreService.restoredCount > 0 },
                set: { if !$0 { restoreService.acknowledgeNotice() } }
            )) {
                Button(L("common.ok"), role: .cancel) {
                    restoreService.acknowledgeNotice()
                }
            } message: {
                Text(restoreService.restoredCount == 1
                     ? L("restored.notice_one")
                     : L("restored.notice_many_format", restoreService.restoredCount))
            }
            .onChange(of: playlists != nil) { _, ready in
                if ready { dismissSplash() }
            }
            .onAppear {
                if playlists != nil { dismissSplash() }
                if AppDatabase.isEphemeral || AppDatabase.didResetCorruptStore
                    || AppDatabase.didRestorePreMigrationBackup {
                    showStorageWarning = true
                }
            }
            .alert(
                storageWarningTitle,
                isPresented: $showStorageWarning
            ) {
                Button(L("common.ok"), role: .cancel) {}
            } message: {
                Text(storageWarningMessage)
            }
    }

    // Build 61 (B9, G1): the restored-backup state gets its own
    // honest wording (data intact, old schema) next to the two
    // pre-existing storage warnings.
    private var storageWarningTitle: String {
        if AppDatabase.didRestorePreMigrationBackup { return L("repair.restored_title") }
        return AppDatabase.isEphemeral ? L("db.error.ephemeral_title") : L("db.error.reset_title")
    }

    private var storageWarningMessage: String {
        if AppDatabase.didRestorePreMigrationBackup { return L("repair.restored_message") }
        return AppDatabase.isEphemeral ? L("db.error.ephemeral_message") : L("db.error.reset_message")
    }

    private var storageAwareBody: some View {
        ZStack {
            if let playlist = selectedPlaylist {
                Group {
                    if playlist.kind == .m3u {
                        M3UDashboardView(playlist: playlist, onDismiss: {
                            // Round 15 (C13): remember the name
                            // for the gate's "Continue with" row.
                            // Build 93 (C5#6): the IDENTITY
                            // (kind + server + username — never
                            // the password) rides along, so the
                            // gate matches THIS playlist, not any
                            // same-named one.
                            UserDefaults.standard.set(playlist.name, forKey: "gate.lastPlaylistName")
                            UserDefaults.standard.set(playlist.kind.rawValue, forKey: "gate.lastPlaylistKind")
                            UserDefaults.standard.set(playlist.serverURL, forKey: "gate.lastPlaylistServer")
                            UserDefaults.standard.set(playlist.username, forKey: "gate.lastPlaylistUsername")
                            UserDefaults.standard.removeObject(forKey: lastPlaylistKey)
                            suppressAutoLoad = true
                            withAnimation(Motion.animate(.easeInOut(duration: 0.35))) {
                                selectedPlaylist = nil
                            }
                            // Drop the large catalog copies when returning to the picker.
                            M3UContentStore.shared.unload()
                        }, onSwitchPlaylist: { newPlaylist in
                            switchPlaylist(to: newPlaylist)
                        })
                    } else {
                        DashboardView(playlist: playlist, onDismiss: {
                            // Round 15 (C13): name, as above.
                            // Build 93 (C5#6): plus the identity
                            // (kind + server + username), as above.
                            UserDefaults.standard.set(playlist.name, forKey: "gate.lastPlaylistName")
                            UserDefaults.standard.set(playlist.kind.rawValue, forKey: "gate.lastPlaylistKind")
                            UserDefaults.standard.set(playlist.serverURL, forKey: "gate.lastPlaylistServer")
                            UserDefaults.standard.set(playlist.username, forKey: "gate.lastPlaylistUsername")
                            UserDefaults.standard.removeObject(forKey: lastPlaylistKey)
                            suppressAutoLoad = true
                            withAnimation(Motion.animate(.easeInOut(duration: 0.35))) {
                                selectedPlaylist = nil
                            }
                            PlaylistContentStore.shared.unload()
                        }, onSwitchPlaylist: { newPlaylist in
                            switchPlaylist(to: newPlaylist)
                        })
                    }
                }
                // Round 15 (C12): a successful gate entry
                // CROSS-DISSOLVES into the dashboard (opacity both
                // ways; duration 0 when Motion is reduced/off).
                // Build 95 (gate W4): the insertion now also
                // rises 8 pt once (see dashboardEntryTransition).
                .transition(dashboardEntryTransition)
                .onAppear {
                    // Build 66 (W4): the widget-snapshot writer
                    // call that stood here is removed — the widget
                    // snapshot store itself is deleted in this build
                    // (another builder's scope).
                    // Reaching a playlist dashboard = a successful session.
                    RatingManager.shared.registerSuccessfulSession()
                    Task {
                        // A short delay so the user is not interrupted at the greeting moment.
                        try? await Task.sleep(for: .seconds(8))
                        RatingManager.shared.requestReviewIfAppropriate()
                    }
                }
            } else if let expired = expiredCandidate, let expiredDate = ExpiredPlaylistGuard.blockedState(playlist: expired), let playlists = playlists {
                // Build 61 (B10, L4): the active playlist is
                // expired — the app opens to the full-screen
                // expired state instead of blind-entering it or
                // sitting on the gate. Renew opens the K2 edit
                // form for the SAME record; Switch exists only
                // when another playlist does; Remove runs the
                // shared deletion path.
                ExpiredPlaylistView(
                    playlist: expired,
                    expiryDate: expiredDate,
                    canSwitch: playlists.contains { $0.id != expired.id },
                    onRenew: { playlistToRenew = expired },
                    onSwitch: {
                        if let other = playlists.first(where: {
                            $0.id != expired.id
                                && ExpiredPlaylistGuard.blockedState(playlist: $0) == nil
                        }) ?? playlists.first(where: { $0.id != expired.id }) {
                            expiredCandidate = nil
                            selectPlaylist(other)
                        }
                    },
                    onRemove: {
                        Task {
                            _ = await AccountDataDeletion.deletePlaylistData(expired)
                            expiredCandidate = nil
                        }
                    }
                )
                .sheet(item: $playlistToRenew) { playlist in
                    if playlist.kind == .m3u {
                        AddM3UPlaylistView(editingPlaylist: playlist)
                    } else {
                        AddPlaylistView(editingPlaylist: playlist)
                    }
                }
                // Build 95 (gate W4): the expired state joins the
                // same crossfade family instead of popping in/out
                // (its Switch/Remove paths clear `expiredCandidate`
                // without their own withAnimation — the ZStack
                // animation drivers below carry those swaps).
                .transition(.opacity)
            } else if let playlists = playlists {
                // Round 4: the branded gate takes over the playlist
                // picker's role at this exact decision point.
                // Round 11: the gate is a clean sign-in form only —
                // its old saved-playlist list (and the edit/delete
                // flow that hung off it) is gone; selection happens
                // through auto-load below or the gate's own sign-in,
                // and management lives in Settings ▸ My Playlists.
                PlaylistGateView(
                    playlists: playlists,
                    onSelect: selectPlaylist
                )
                .cinematicBackground()
                // Build 95 (gate W4): removal now recedes
                // (fade + 0.98) under the rising dashboard —
                // see gateEntryTransition.
                .transition(gateEntryTransition)
            } else {
                // Initial check in progress, show app background to prevent flicker
                AppTheme.background
                    .ignoresSafeArea()
                    // Build 95 (gate W4): fade out as the first
                    // real branch fades in — no background flash.
                    .transition(.opacity)
            }
        }
        // Build 95 (gate W4): implicit animation drivers for the
        // branch swaps whose call sites do NOT wrap their state
        // change in withAnimation (auto-load's direct assignment,
        // the expired state's Switch/Remove, the playlists query
        // answering). Keyed ONLY on branch identity, so unrelated
        // updates inside a branch never animate from here; call
        // sites that DO animate (selectPlaylist, the dashboards'
        // onDismiss) already use this same 0.35 curve, so the
        // explicit and implicit paths can never fight.
        .animation(entryAnimation, value: selectedPlaylist?.id)
        .animation(entryAnimation, value: expiredCandidate?.id)
        .animation(entryAnimation, value: playlists != nil)
        .onAppear {
            if let playlists = playlists {
                attemptAutoLoad(playlists)
            }
        }
        .onChange(of: playlists) { _, newList in
            if let newList = newList {
                attemptAutoLoad(newList)
            }
        }
    }
    
    private func attemptAutoLoad(_ list: [Playlist]) {
        // Build 105 (owner defect): a session already established
        // (dashboard up, or the expired state owning the screen) is
        // never re-decided by later query emissions — an
        // in-dashboard playlist switch must not be yanked back to
        // the ranked pick below.
        guard selectedPlaylist == nil, expiredCandidate == nil else { return }
        guard !hasAttemptedAutoLoad else { return }

        // Build 105 (owner defect): an EMPTY list is not a verdict,
        // and it must not finalize the attempt. The playlist query
        // can emit [] before the real rows are visible — its error
        // path maps any observation failure to a one-shot []
        // (PlaylistRequest's catch), and the reinstall-restore
        // pass inserts into an initially empty table only after
        // this view already stands. The previous code latched
        // `hasAttemptedAutoLoad` on that first transient empty and
        // ignored every later, real emission, so a configured
        // user who left the app and came back (background
        // termination → relaunch) landed on the gate and stayed
        // there for the whole session. Only a NON-EMPTY list
        // finalizes the one auto-load attempt.
        guard !list.isEmpty else { return }

        // If the query has returned a real list, we finalize the check
        hasAttemptedAutoLoad = true

        // Round 11 (owner): a returning user with a saved playlist
        // is NEVER blocked by the gate. Only an explicit in-session
        // sign-out (suppressAutoLoad) or an empty library leaves the
        // gate on screen.
        // Round 15 (C13): the pick order is — non-expired first
        // (the shared expiry verdict on the recorded exp_date),
        // then the marked default, then the last-used playlist,
        // then the user's saved order / newest. When EVERY saved
        // subscription is expired the gate stays up with its
        // explicit "All subscriptions expired" state instead of
        // blind-entering a dead playlist.
        guard !suppressAutoLoad, !list.isEmpty else { return }

        let lastId = UserDefaults.standard.string(forKey: lastPlaylistKey)
            .flatMap(UUID.init(uuidString:))
        let ordered = PlaylistLibraryStore.sorted(list)
        let ranked = ordered.sorted { a, b in
            let aExpired = ProviderExpiryStore.isExpired(expiryDate: ProviderExpiryStore.expiryDate(playlistId: a.id))
            let bExpired = ProviderExpiryStore.isExpired(expiryDate: ProviderExpiryStore.expiryDate(playlistId: b.id))
            if aExpired != bExpired { return !aExpired }
            let aDefault = PlaylistLibraryStore.defaultId == a.id
            let bDefault = PlaylistLibraryStore.defaultId == b.id
            if aDefault != bDefault { return aDefault }
            let aLast = lastId == a.id
            let bLast = lastId == b.id
            if aLast != bLast { return aLast }
            return false // stable: keep the saved library order
        }
        guard let pick = ranked.first else { return }
        if let blockedDate = ExpiredPlaylistGuard.blockedState(playlist: pick) {
            // Build 61 (B10, L4): the would-be active playlist is
            // expired → open to the full-screen expired state
            // (Renew / Switch / Remove), not the gate's passive
            // all-expired card and never the dead dashboard.
            expiredCandidate = pick
            return
        }
        selectedPlaylist = pick
    }

    /// Build 61 (D2): cross-fade the splash out as soon as content
    /// is ready (Motion-safe: duration collapses when reduced/off).
    /// Build 88 (A4, owner): the cinematic entry stays a MINIMUM
    /// of 2.5 s — a warm store answers in well under a second,
    /// which flashed the gate past before it could be seen.
    /// Content readiness still drives dismissal; it simply
    /// cannot land before the minimum dwell has elapsed. (The
    /// dwell is a duration, not a motion effect, so it holds
    /// under Reduce Motion too — only the fade collapses there.)
    private func dismissSplash() {
        guard showSplash, splashDismissTask == nil else { return }
        let remaining = 2.5 - Date().timeIntervalSince(Self.splashLaunchDate)
        guard remaining > 0 else {
            withAnimation(Motion.animate(.easeInOut(duration: 0.3))) {
                showSplash = false
            }
            return
        }
        splashDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.animate(.easeInOut(duration: 0.3))) {
                showSplash = false
            }
        }
    }

    private func selectPlaylist(_ playlist: Playlist) {
        suppressAutoLoad = false
        // Round 15 (C12): cross-dissolve into the dashboard,
        // Motion-safe (duration collapses to 0 when reduced/off).
        withAnimation(Motion.animate(.easeInOut(duration: 0.35))) {
            selectedPlaylist = playlist
            UserDefaults.standard.set(playlist.id.uuidString, forKey: lastPlaylistKey)
        }
    }

    /// Round 10: switch the active playlist from inside a dashboard
    /// (Settings ▸ My Playlists ▸ Activate / Add & Activate). The
    /// outgoing playlist's in-memory catalog is released exactly like
    /// the back-to-gate path; the incoming dashboard's `.task(id:)`
    /// loads the new playlist and rebinds the EPG store.
    private func switchPlaylist(to newPlaylist: Playlist) {
        if let current = selectedPlaylist, current.id != newPlaylist.id {
            if current.kind == .m3u {
                M3UContentStore.shared.unload()
            } else {
                PlaylistContentStore.shared.unload()
            }
        }
        selectPlaylist(newPlaylist)
    }
}

#Preview {
    ContentView()
        .environment(\.appDatabase, .empty())
}
