import SwiftUI
import UIKit
import UserNotifications

// MARK: - Build 95 (Settings team, Worker 7): Notifications
//
// Extracted from Views/Components/SettingsComponents.swift
// (build 95 extraction pass; the coordinator deletes the old
// copies from the monolith). Same struct names, signatures,
// keys, stores and actions — reorganize only, nothing dropped:
//   NotificationPermissionSection, ExpiryAlertsSettingsSection.
// NotificationsView (the history/entry page) stays in
// Views/NotificationsView.swift and is NOT extracted here.
//
// Page order is settled in SettingsHubView (build 93, kept in
// build 95): (1) system permission status first, (2) provider
// expiry alerts, (3) the notifications history entry
// (NavigationLink to NotificationsView). This file lists its
// sections in that same page order.
//
// BOUNDARY (build 95): this page owns ONLY (a) the system
// notification-permission status + its way out (system prompt
// while iOS still allows asking, iOS Settings after a denial)
// and (b) provider expiry alerts. Match / kickoff alerts are
// NOT controlled here — they are armed per match / per team on
// the Matches surfaces and belong to the new Sports settings
// page. No match-alert toggle is added here.
//
// WORDING NOTE: the shared permission copy
// ("notifications.permission.on_desc" / ".off_desc" /
// ".undecided_desc") names match reminders alongside
// subscription alerts. That is truthful and is kept verbatim:
// the SYSTEM permission gates every notification the app can
// send, including match reminders armed elsewhere — the copy
// describes what the permission allows, it does not promise a
// match-alert control on this page. The expiry toggle's own
// copy ("settings.app.notifications.desc") promises provider
// subscription expiry alerts only, which is exactly what the
// toggle drives (see ExpiryAlertsSettingsSection below).

/// Build 93 (C6#3): the system notification-permission status,
/// shown on Settings ▸ Notifications. Before build 93 no view
/// read the authorization status at all: with permission denied,
/// armed match reminders and expiry alerts silently never fired
/// and nothing anywhere said why. This section reads the real
/// status when it appears (and again when the app returns to the
/// foreground, e.g. back from iOS Settings) and, when delivery
/// is impossible, says so plainly with the way out: the system
/// prompt when iOS still allows asking, iOS Settings once the
/// user has denied (iOS never re-prompts after a denial).
struct NotificationPermissionSection: View {
    @State private var status: UNAuthorizationStatus?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("notifications.title"), thisPlaylist: false)) {
            if let status {
                switch status {
                case .authorized, .provisional, .ephemeral:
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "bell.badge.fill", tint: AppTheme.statusSuccess)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("notifications.permission.on"))
                            Text(L("notifications.permission.on_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                case .denied:
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "bell.slash.fill", tint: AppTheme.statusError)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("notifications.permission.off"))
                            Text(L("notifications.permission.off_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        openSystemSettings()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconTile(systemImage: "gearshape.fill", tint: AppTheme.accent)
                            Text(L("notifications.permission.open_settings"))
                                .foregroundColor(.primary)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                case .notDetermined:
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "bell.slash.fill", tint: AppTheme.statusWarning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("notifications.permission.undecided"))
                            Text(L("notifications.permission.undecided_desc"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        Task {
                            _ = await NotificationScheduler.requestAuthorization()
                            await refresh()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconTile(systemImage: "bell.badge.fill", tint: AppTheme.accent)
                            Text(L("notifications.permission.allow"))
                                .foregroundColor(.primary)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                @unknown default:
                    EmptyView()
                }
            }
        }
        .settingsCardRows()
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await refresh() }
            }
        }
    }

    private func refresh() async {
        status = await NotificationScheduler.authorizationStatus()
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// Build 66 (W1): the provider-expiry alerts toggle — the sole
/// writer of "notifications.expiryAlertsEnabled", which
/// NotificationsView reads to gate its items. On the hub's
/// Notifications page for BOTH playlist kinds (the legacy M3U
/// form had no such toggle, so M3U users could never turn the
/// alerts off — team review Buttons-3).
///
/// Build 95 (W7) truth check against the models: this toggle
/// drives PROVIDER expiry only. `NotificationScheduler`
/// (Models/NotificationScheduler.swift) reads the same key and,
/// when it is off, removes every pending expiry request and
/// schedules nothing; when on, it schedules the 3-days-before
/// and at-expiry alerts from the exp_date timestamps recorded
/// in `ProviderExpiryStore` (Models/ProviderExpiryStore.swift).
/// It gates nothing about match / kickoff reminders — those are
/// armed per match / per team on the Matches surfaces and ride
/// `MatchKickoffPushStore` / `FollowedTeamsStore` instead.
struct ExpiryAlertsSettingsSection: View {
    @AppStorage("notifications.expiryAlertsEnabled") private var expiryAlertsEnabled = true
    /// Build 96 (Settings #4): the warning window — how many
    /// days before expiry the "shortly before" alert fires.
    /// Read by NotificationScheduler (in place of the old
    /// hard-coded 3 days) and by the in-app Notifications page
    /// for its "expiring soon" item, so the two never disagree.
    @AppStorage("notifications.expiryWarningDays") private var expiryWarningDays = 3

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("notifications.title"), thisPlaylist: false)) {
            Toggle(isOn: $expiryAlertsEnabled) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "bell.fill", tint: AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("settings.app.expiry_alerts.title"))
                        Text(L("settings.app.notifications.desc"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if expiryAlertsEnabled {
                SettingsPickerRow(
                    systemImage: "calendar.badge.exclamationmark",
                    tint: AppTheme.accent,
                    title: L("notifications.expiry_window.title"),
                    selection: $expiryWarningDays
                ) {
                    ForEach([1, 3, 7, 14], id: \.self) { days in
                        Text(L("notifications.expiry_window.days_format", days)).tag(days)
                    }
                }
            }
        }
        .settingsCardRows()
    }
}
