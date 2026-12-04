import SwiftUI
import Nuke
import UserNotifications

class AppDelegate: NSObject, UIApplicationDelegate {
    /// Round 9 (owner recording, build 45): the browse/tab interface is
    /// PORTRAIT-ONLY on iPhone — in landscape the Live tab's sections
    /// overlapped, the hero/logo cards stretched and a leftover player
    /// pane clung to the edge, because those screens were never laid
    /// out for landscape. Landscape now exists ONLY inside the video
    /// player: `PlayerView` raises the lock to `.allButUpsideDown`
    /// while fullscreen and restores this browse mask when it exits
    /// or docks to the mini player. (An earlier, since-removed live
    /// channel browser screen assigned this same lock directly to
    /// force `.landscape` while open and restore the player's mask
    /// on the way out.) iPad keeps free rotation
    /// everywhere (its layouts are width-driven).
    static var orientationLock: UIInterfaceOrientationMask = AppDelegate.browseOrientationLock

    /// The mask every non-player surface lives under.
    static var browseOrientationLock: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .allButUpsideDown : .portrait
    }

    /// Sets the lock and makes the system re-evaluate it NOW (a static
    /// change alone only applies at the next presentation). When
    /// `forceOrientation` is given (locking back to portrait), a
    /// geometry update is also requested so a phone still physically
    /// held in landscape rotates its UI back immediately.
    static func setOrientationLock(
        _ mask: UIInterfaceOrientationMask,
        forceOrientation: UIInterfaceOrientationMask? = nil
    ) {
        orientationLock = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        // Round 10: poke EVERY window's root controller, not just the
        // key window's — with the player overlay up, the key window is
        // not guaranteed to be the one hosting the interface, and a
        // missed poke leaves the system consulting the stale mask.
        for window in scene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        if let forceOrientation {
            let request = {
                scene.requestGeometryUpdate(
                    UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: forceOrientation)
                ) { _ in }
            }
            request()
            // Round 10 (owner video, build 46): exiting the player
            // while the phone is still physically sideways left the
            // browse UI stuck in landscape. A geometry request issued
            // mid-rotation (the exit swipe usually starts while the
            // interface is still turning) can be dropped by the
            // system with the error swallowed above. Re-issue ONCE,
            // shortly after, if the interface orientation still isn't
            // inside the forced mask.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let current = scene.interfaceOrientation
                guard current != .unknown else { return }
                let currentMask = UIInterfaceOrientationMask(rawValue: 1 << UInt(current.rawValue))
                if !forceOrientation.contains(currentMask) {
                    request()
                }
            }
        }
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return AppDelegate.orientationLock
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Cinematic Dark chrome for UIKit-backed bars (tab bar / nav bar).
        AppChrome.apply()
        // Build 61 (B1, S3): BGAppRefreshTask registration must
        // happen before launch finishes; the service schedules its
        // first run itself.
        BackgroundRefreshService.register()
        // Build 61 (B13, G6): MetricKit subscriber registration —
        // same launch-callback pattern; payloads (if any) land in
        // MetricKitService and surface only in Support diagnostics.
        MetricKitService.register()
        // C2 (Round 15): memory-warning response — trim the IMAGE
        // memory cache only; the catalog and all DB state stay. (The
        // pipeline itself lives in CachedImage.swift, which is not the
        // app file's to edit; the hookup lives here.)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { _ in
            ImagePipeline.shared.cache.removeAll()
        }
        return true
    }

    /// The system calls it for background URLSession events. We forward the completion handler to DownloadManager;
    /// when all delegate calls are delivered, it triggers `urlSessionDidFinishEvents`.
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == DownloadManager.sessionIdentifier else {
            completionHandler()
            return
        }
        Task { @MainActor in
            DownloadManager.shared.backgroundCompletionHandler = completionHandler
        }
    }
}

@main
struct another_iptv_playerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // Build 95 (speed-launch): the image pipeline install moved
        // OUT of App.init — `installAsShared()` builds the Nuke
        // pipeline synchronously, including creating/opening the
        // ~300 MB disk DataCache on the caller's thread, and App.init
        // runs on the main thread before the window exists. It now
        // runs in AppRootView's launch task (off the main thread,
        // during the splash dwell, before any poster can load; the
        // install is lock-guarded and idempotent). See AppRootView.
        // C10 (Round 15): cold start — DB touch and fixture seeding are
        // DEFERRED until after the first frame (see the `.task` on
        // AppRootView). The old init synchronously opened/migrated the
        // DB and seeded fixtures before the window existed, adding
        // that whole cost to time-to-first-frame.
        UserDefaults.standard.register(defaults: [
            "player.pipEnabled": true,
            "player.continuePlayingInBackground": true,
            "player.speedUpOnLongPress": true,
            "player.autoPlayNextEpisode": true
        ])
    }

    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
    }
}

/// The app root observes the language choice: on a change, `.id` rebuilds the whole hierarchy,
/// so every text resolved via L() immediately switches to the new language (trusting only 3-4 views' observing
/// the manager was leaving most screens in the old language). `.locale` and
/// `.layoutDirection` are also set according to the choice — in Arabic, number/date formats and
/// the RTL layout follow the chosen language, not the device language.
private struct AppRootView: View {
    @ObservedObject private var localization = LocalizationManager.shared
    // Build 61 (B3, item 7a): the user's appearance choice
    // (Settings ▸ Playback & Appearance; key "app.appearance",
    // values "system" / "light" / "dark"). Build 76 (owner order:
    // follow the device, like other apps): the DEFAULT is now
    // "system" — the app follows the phone's appearance unless
    // the user explicitly pins Dark or Light in Settings.
    @AppStorage("app.appearance") private var appearanceChoice = "system"

    /// The stored choice as a color scheme; nil = follow system.
    private var preferredScheme: ColorScheme? {
        switch appearanceChoice {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
    // Round 7: observing the accent store re-renders the hierarchy on a
    // picker change; the environment accent below routes every
    // `Color.accentColor` / control tint in the app to the chosen color
    // (the AccentColor asset remains only as the pre-root fallback).
    @ObservedObject private var accentTheme = AccentThemeStore.shared
    // Build 95 (speed-launch): observed here ONLY so the locked
    // cold-start path below can keep its exact pre-95 behaviour
    // (ContentView renders immediately and owns the lock screen).
    // Constructing the service is the same cost ContentView already
    // paid at the same moment before this change.
    @ObservedObject private var appLock = AppLockService.shared
    /// Build 95 (speed-launch): flips true once the launch warm-up
    /// task (image pipeline install + the ONE synchronous database
    /// open/migration) has completed OFF the main thread. Until
    /// then the root renders the standalone splash — the exact
    /// splash ContentView itself covers the cold start with — so
    /// the first frame no longer waits for the database.
    @State private var launchReady = false

    var body: some View {
        let code = localization.effectiveLanguageCode
        let isRTL = Locale.Language(identifier: code).characterDirection == .rightToLeft
        Group {
            if launchReady || appLock.isLocked {
                contentRoot
            } else {
                SplashView()
                    .background(AppTheme.background.ignoresSafeArea())
                    // Build 95 (speed-launch): the launch warm-up.
                    // Runs off the main actor in a detached task:
                    // installs the image pipeline, then performs the
                    // single AppDatabase.shared open (directory
                    // creation, the G1 pending-migration probe's
                    // extra read-only open, any pre-migration backup
                    // file copy, DatabasePool WAL recovery and the
                    // migrator) while the splash is on screen. Only
                    // when it has finished is ContentView built — its
                    // `.environment(\.appDatabase, .shared)` and its
                    // playlist @Query then read the already-open
                    // store instead of paying the whole open
                    // synchronously inside the first body pass, which
                    // is what happened before this change despite the
                    // C10 deferral below (the environment injection
                    // and the @Query both forced `shared` during root
                    // construction, before the first frame).
                    .task {
                        await Task.detached(priority: .userInitiated) {
                            IPTVRemoteImagePipeline.installAsShared()
                            _ = AppDatabase.shared
                        }.value
                        launchReady = true
                    }
            }
        }
            // Build 61 (B3, item 7a): the stored appearance choice
            // replaces the hard-forced dark scheme (default follows
            // the device since build 76). The player subtree keeps
            // its own nil reset in PlayerOverlayController, exactly
            // as before.
            .preferredColorScheme(preferredScheme)
            .accentColor(accentTheme.color)
            .tint(accentTheme.color)
            .environment(\.locale, Locale(identifier: code))
            .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
            .id(localization.selectedLanguage)
    }

    /// The pre-95 root: ContentView plus its deferred launch tasks
    /// and the database environment injection. Built only once the
    /// database is open (see `launchReady`), or immediately on the
    /// app-lock path, where ContentView must own the first frame
    /// exactly as before.
    private var contentRoot: some View {
        ContentView()
            // C10: runs after the first frame is committed — first DB
            // touch, fixture seed, and the ~500-per-playlist history
            // prune all happen here, off the launch path.
            .task {
                // Build 95 (speed-launch): pipeline install safety
                // net for the app-lock path above, where the splash
                // warm-up task never ran. Idempotent (lock-guarded);
                // a no-op when the warm-up already installed it.
                IPTVRemoteImagePipeline.installAsShared()
                // Build 66 (W4, item 15a): while storage is
                // unavailable, `shared` is a schema-less placeholder
                // — none of the deferred DB work below may run
                // against it. The recovery screen owns the UI.
                guard !AppDatabase.isStorageUnavailable else { return }
                _ = AppDatabase.shared
                MockFixture.seedIfNeeded()
                // Build 61 (B13, N2): after a reinstall, an EMPTY
                // playlist table + keychain mirror records =
                // restore the playlists automatically (the service
                // no-ops in every other state).
                await PlaylistRestoreService.shared.restoreIfNeeded()
                // Build 61 (B13, F7): one iTunes lookup per launch;
                // silence on any failure (see AppUpdateService).
                await AppUpdateService.shared.checkIfNeeded()
                await AppDatabase.shared.pruneWatchHistory()
                // === B5 (build 61) Item 3: iCloud sync start (one line;
                // the service degrades silently when iCloud is off) ===
                ICloudSyncService.shared.startIfNeeded()
                // === End B5 Item 3 ===
                // Build 61 (B3, T2): queue the last watched live
                // channel for launch resume when the user enabled
                // it (consumed by the dashboard's existing
                // pending-playback path; a no-op when off).
                await LaunchResumeService.scheduleIfEnabled()
            }
            // === Build 61 (B9): deferred launch work. P4 keeps
            // every item here OFF the cold-start critical path —
            // this task starts only after the first frame and
            // settles ~2.5 s before doing anything: the P6
            // data-saver path monitor, the Q22 launch cache trim
            // (+ its periodic trimmer), and the Q19 forced
            // provider-expiry refresh of the active playlist. ===
            .task {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                DataSaverService.shared.start()
                CacheTrimService.trimIfNeeded()
                CacheTrimService.startPeriodicTrimming()
                // Build 66 (W4, item 15a): the playlist refresh
                // queries the DB — skipped while storage is
                // unavailable (placeholder instance, see above).
                if !AppDatabase.isStorageUnavailable {
                    await AppOpenRefreshService.refreshActivePlaylistOnAppOpen()
                }
            }
            // Build 95 (speed-launch): the appearance / locale /
            // layout-direction / .id modifiers that stood here moved
            // to the outer Group in `body`, so the standalone splash
            // branch receives the identical environment. Only the
            // database injection stays here: reading `.shared` is
            // the (now already-completed) open, and ContentView is
            // the subtree that consumes it.
            .environment(\.appDatabase, .shared)
    }
}
