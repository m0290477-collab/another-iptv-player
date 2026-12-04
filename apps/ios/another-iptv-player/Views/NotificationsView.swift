import SwiftUI
import UIKit
import UserNotifications

// MARK: - Notifications (round 10)
//
// The Home top bar's bell opens this page. Its content is computed
// ONLY from real account data: for an Xtream playlist the page runs
// the same `verify()` the Settings account card uses and derives a
// warning from the account's actual expiry timestamp — an
// "expiring soon" item inside the user's warning window (build
// 96, Settings #4: `notifications.expiryWarningDays`, the same
// window the push scheduler uses; it replaced the hard-coded
// 30 days), an "expired" item
// once the date has passed. An account with no expiry (unlimited)
// or more than the warning window left produces NO item, and M3U playlists
// have no account data at all — both land on the honest empty
// state. Nothing here is sample or placeholder content.
//
// Round 11 (owner, build 47): the alert is the PROVIDER (panel)
// subscription's expiry — titled exactly "Your provider
// subscription", never presented as the app's own subscription
// ending (the app has no subscription; the owner called the old
// "Subscription Expiring — 0 days" item wrong). Round 14 (A1):
// the expired verdict is the shared exp_date TIMESTAMP verdict
// (`ProviderExpiryStore.isExpired`) — the same one the playback
// gate and the account card use. The Settings ▸ App ▸
// Notifications toggle (`notifications.expiryAlertsEnabled`)
// gates these alerts for real.
//
// Round 12 (owner, point 5): the item renders its TITLE ONLY — the
// description line under it is deleted. Round 12 (point 9): the
// page's verify also records the expiry into ProviderExpiryStore
// for the playback gate.
//
// Build 95 (Settings team, W7): BOUNDARY — this is the
// notifications HISTORY / entry page (third on Settings ▸
// Notifications, after the permission section and the expiry
// toggle, and also the Home / M3U bell sheet). The permission
// warning below is the SAME status and the SAME way out as
// `NotificationPermissionSection` (Views/Settings/
// NotificationsSettings.swift) — one status, one action, two
// surfaces — not a second switch or store. Build 95 fix: the
// warning now also renders on the EMPTY state (see body); before,
// it only rode the List branch, so with permission denied and
// nothing to show the page said "all caught up" and hid both the
// reason alerts could never arrive and the way out.
struct NotificationsView: View {
    let playlist: Playlist

    @AppStorage("notifications.expiryAlertsEnabled") private var expiryAlertsEnabled = true

    private struct Item: Identifiable {
        let id = UUID()
        let icon: String
        let tint: Color
        let title: String
        // Round 12 (point 5): title ONLY — the owner ordered the
        // description line under "Your provider subscription"
        // deleted. The item still appears only inside the same real
        // windows as before (expired, or expiring within the user's
        // warning window — build 96, Settings #4).
    }

    @State private var items: [Item] = []
    @State private var isLoading = true
    /// Build 93 (C6#3): the system authorization status — when
    /// it isn't authorized, the alerts this page covers can
    /// never arrive (the expiry pushes and local alerts alike
    /// need the permission), and this page now says so at the
    /// top instead of letting them sit there looking set.
    @State private var notificationStatus: UNAuthorizationStatus?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if isLoading {
                // Build 95 (W7 cross-note): the shared branded
                // loader replaces the bare system spinner.
                BrandedLoader(size: 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                VStack(spacing: 12) {
                    // Build 95 (W7): the permission warning belongs
                    // on the empty state too — it previously only
                    // rode the List branch below, so a denied /
                    // undecided permission with nothing armed was
                    // presented as "all caught up" with no way out.
                    // Same `permissionWarning` view, same keys and
                    // actions as the List branch — no new copy.
                    if let notificationStatus,
                       notificationStatus == .denied || notificationStatus == .notDetermined {
                        permissionWarning(status: notificationStatus)
                            .padding(12)
                            .background(
                                AppTheme.surface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .padding(.bottom, 4)
                    }
                    // Merge graft: REPLACE's shared medallion
                    // empty state carries the icon + copy (title
                    // and detail are both existing keys, joined
                    // per the Downloads/History pattern); the
                    // permission warning above stays SETTINGS'.
                    EmptyStateView(
                        iconName: "bell.slash.fill",
                        message: L("notifications.empty") + "\n" + L("notifications.empty.detail")
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 32)
            } else {
                List {
                    // Build 93 (C6#3): the permission warning
                    // rides above the items it affects.
                    if let notificationStatus,
                       notificationStatus == .denied || notificationStatus == .notDetermined {
                        Section {
                            permissionWarning(status: notificationStatus)
                        }
                    }
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            SettingsIconTile(systemImage: item.icon, tint: item.tint)
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .padding(.vertical, 4)
                        .listRowBackground(AppTheme.surface)
                    }
                }
                .listStyle(.insetGrouped)
                .cinematicScrollBackground()
            }
        }
        .navigationTitle(L("notifications.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .cinematicBackground()
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in
            // Returning from iOS Settings (the denied path's way
            // out) refreshes the status without a reload.
            if phase == .active {
                Task { notificationStatus = await NotificationScheduler.authorizationStatus() }
            }
        }
    }

    /// Build 93 (C6#3): the "these can't arrive" row — the same
    /// status and the same way out Settings ▸ Notifications
    /// shows (system prompt while iOS still allows asking, iOS
    /// Settings after a denial).
    private func permissionWarning(status: UNAuthorizationStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "bell.slash.fill", tint: AppTheme.statusError)
                Text(status == .denied
                     ? L("notifications.permission.off")
                     : L("notifications.permission.undecided"))
                    .font(.subheadline.weight(.semibold))
            }
            Text(status == .denied
                 ? L("notifications.permission.off_desc")
                 : L("notifications.permission.undecided_desc"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if status == .denied {
                Button(L("notifications.permission.open_settings")) {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(AppTheme.accent)
                .buttonStyle(.plain)
            } else {
                Button(L("notifications.permission.allow")) {
                    Task {
                        _ = await NotificationScheduler.requestAuthorization()
                        notificationStatus = await NotificationScheduler.authorizationStatus()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(AppTheme.accent)
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(AppTheme.surface)
    }

    private func load() async {
        // Build 93 (C6#3): the permission status loads with the
        // page — it decides whether the warning row renders.
        notificationStatus = await NotificationScheduler.authorizationStatus()
        // The Settings Notifications toggle gates these alerts.
        guard expiryAlertsEnabled else {
            isLoading = false
            return
        }
        // M3U playlists carry no account/expiry data — nothing real
        // can be computed, so the page is honestly empty.
        guard playlist.kind == .xtream else {
            isLoading = false
            return
        }
        let client = XtreamAPIClient(playlist: playlist)
        if let response = try? await client.verify() {
            // Round 12 (point 9): this verify also feeds the
            // playback gate's expiry record.
            ProviderExpiryStore.record(playlistId: playlist.id, expDate: response.userInfo?.expDate)
            // Round 14 (A1): the expired verdict is the SHARED
            // timestamp verdict — `ProviderExpiryStore.isExpired`,
            // the same one the playback gate uses. No day-math
            // anywhere: the provider cuts at the exact exp_date
            // timestamp, so this page, the gate and the account
            // card can never disagree again (round 13, fault 1).
            if ProviderExpiryStore.isExpired(expDateString: response.userInfo?.expDate) {
                items = [Item(
                    icon: "exclamationmark.triangle.fill",
                    tint: AppTheme.statusError,
                    title: L("notifications.expired.title")
                )]
            } else if let expiry = ProviderExpiryStore.parseExpiryDate(response.userInfo?.expDate) {
                // Not expired: the "expiring soon" item appears
                // inside the user's warning window before the
                // timestamp — build 96 (Settings #4): the SAME
                // `notifications.expiryWarningDays` the push
                // scheduler reads (default 3), replacing the old
                // hard-coded 30 days that visibly disagreed with
                // the 3-day push. The interval only decides
                // WHETHER the item appears — no description line
                // is rendered (round 12, point 5).
                let remainingDays = expiry.timeIntervalSinceNow / 86_400
                if remainingDays <= Double(NotificationScheduler.expiryWarningDays) {
                    items = [Item(
                        icon: "clock.badge.exclamationmark",
                        tint: AppTheme.statusWarning,
                        title: L("notifications.expiry.title")
                    )]
                }
            }
        }
        isLoading = false
    }
}
