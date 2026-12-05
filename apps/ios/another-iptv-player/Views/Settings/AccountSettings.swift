import SwiftUI
import UIKit
import GRDB
import GRDBQuery
import UniformTypeIdentifiers

// MARK: - Build 95 (Settings team, Worker 2): Playlist & Account sections
//
// Extracted from Views/Components/SettingsComponents.swift
// (build 95 extraction pass; the coordinator deletes the old
// copies from the monolith). Same struct names, same init
// signatures, same UserDefaults keys / stores / bindings -
// UI reorganized only, no control dropped:
//   XtreamAccountSettingsSection  (monolith struct 3173-3584)
//   M3UAccountSettingsSection     (monolith struct 3588-3696)
//   XtreamContentSettingsSection  (monolith struct 3703-3922)
//   M3UContentSettingsSection     (monolith struct 3928-4177)
// Shared helpers stay in the monolith and are used, never
// redefined: SettingsIconTile, ScopedSectionHeader,
// settingsCardRows(), L(), AppTheme, AccountAuthInfoCache,
// SubscriptionValidity, performAccountSignOut,
// PlaylistHealthStore, ProviderExpiryStore,
// CatalogCountFormatter.
//
// Build 95 de-duplication (owner law: every playlist / account /
// subscription fact in ONE place; full numbers never truncated):
//   * Catalog counts (live / movies / series, and the M3U
//     channel count) are shown ONLY in the hub's playlist box
//     (build 89, settled) - the counts strips in the two
//     content sections below no longer repeat them. The
//     content sections keep the facts the box does not carry:
//     watch-history count (both kinds) and the M3U group count.
//   * The Xtream account card no longer draws its own
//     remaining-validity bar: the hub box draws the identical
//     SubscriptionValidity fraction for the same expiry. The
//     card keeps the textual provider-subscription facts
//     (status, expiry date, time remaining, connections) -
//     the Account page is their one home.
//   * Account page order: identity / connection first
//     (card header, username, password), provider subscription
//     facts second, Test Connection next, and the actions
//     (Edit / Sign Out) LAST.

struct XtreamAccountSettingsSection: View {
    let playlist: Playlist
    let onDismiss: () -> Void

    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @State private var authResponse: XtreamAuthResponse?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isPasswordRevealed = false
    @State private var showEditSheet = false
    @State private var showSignOutConfirm = false
    @State private var isTestingConnection = false
    @State private var connectionTestResult: String?

    init(playlist: Playlist, onDismiss: @escaping () -> Void) {
        self.playlist = playlist
        self.onDismiss = onDismiss
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
    }

    private var currentPlaylist: Playlist {
        allPlaylists?.first(where: { $0.id == playlist.id }) ?? playlist
    }

    /// Build 66: the working password lives in the Keychain (CredentialStore is
    /// primary; the DB column is blanked after migration) — never read the
    /// record's password column for display.
    private var resolvedPassword: String {
        CredentialStore.password(for: currentPlaylist) ?? ""
    }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.playlist.info.title"), thisPlaylist: true)) {
            accountCard
        }
        .settingsCardRows()
        .sheet(isPresented: $showEditSheet) {
            AddPlaylistView(editingPlaylist: currentPlaylist)
        }
        // Build 93 (C6#5): Sign Out's honest confirmation — it
        // states the real scope (all saved passwords removed,
        // playlists and data stay) before anything happens.
        .alert(L("settings.sign_out"), isPresented: $showSignOutConfirm) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("settings.sign_out"), role: .destructive) {
                Task {
                    await performAccountSignOut()
                    onDismiss()
                }
            }
        } message: {
            Text(L("settings.sign_out.message"))
        }
        .task {
            // Build 80 (item 14b): seed last-known values first —
            // the page never blanks data it has already shown.
            if authResponse == nil,
               let cached = AccountAuthInfoCache.shared.response(for: playlist.id) {
                authResponse = cached
            }
            await fetchAuthInfo()
        }
    }

    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SettingsIconTile(systemImage: "tv", tint: AppTheme.accent, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(currentPlaylist.name)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if authResponse?.userInfo != nil {
                            Circle().fill(AppTheme.statusSuccess).frame(width: 7, height: 7)
                            Text(L("settings.playlist.connected"))
                                .font(.caption)
                                .foregroundColor(AppTheme.statusSuccess)
                        } else if isLoading {
                            Circle().fill(Color.secondary).frame(width: 7, height: 7)
                            Text(L("settings.playlist.checking"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Circle().fill(AppTheme.live).frame(width: 7, height: 7)
                            Text(L("settings.playlist.connection_failed"))
                                .font(.caption)
                                .foregroundColor(AppTheme.live)
                        }
                        Text("Xtream")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(AppTheme.overlayFill(0.16), in: Capsule())
                    }
                }
                Spacer()
            }

            // Build 95: NO remaining-validity bar in this card —
            // the hub's playlist box already draws the identical
            // SubscriptionValidity fraction for the same expiry
            // (build 89/92). The bar's one home is the hub box;
            // this card carries the textual subscription facts
            // below (status, expiry date, time remaining,
            // connections), which the box does not render.

            VStack(alignment: .leading, spacing: 7) {
                accountInfoRow(label: L("settings.playlist.username"), value: currentPlaylist.username)

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(L("settings.playlist.password"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 108, alignment: .leading)
                    Text(isPasswordRevealed
                         ? resolvedPassword
                         : String(repeating: "•", count: resolvedPassword.count))
                        .font(.subheadline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        isPasswordRevealed.toggle()
                    } label: {
                        Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                            .font(.caption)
                            .foregroundColor(AppTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPasswordRevealed ? L("settings.hide_password") : L("settings.show_password"))
                }

                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L("settings.playlist.fetching_info"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } else if let error = errorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("settings.playlist.info_error", error))
                            .font(.caption)
                            .foregroundColor(AppTheme.statusError)
                        Button(L("common.try_again")) {
                            Task { await fetchAuthInfo() }
                        }
                        .font(.caption.weight(.semibold))
                    }
                } else if let userInfo = authResponse?.userInfo {
                    // Build 89 (item 6): the account status the
                    // removed Provider Subscriptions overview
                    // showed now lives HERE, in the one card —
                    // every subscription fact (status, expiry,
                    // time remaining, connections) in one place.
                    if let status = userInfo.status, !status.isEmpty {
                        accountInfoRow(
                            label: L("subscription.status"),
                            value: status
                        )
                    }
                    if let expiry = providerExpiryDate(userInfo.expDate) {
                        accountInfoRow(
                            label: L("settings.account.provider_subscription"),
                            value: L("settings.account.until_format", formattedExpiry(expiry))
                        )
                        accountInfoRow(
                            label: L("settings.playlist.subscription"),
                            value: ProviderExpiryStore.isExpired(expDateString: userInfo.expDate)
                                ? L("settings.playlist.expired")
                                : providerRemainingText(expiry: expiry)
                        )
                    } else {
                        accountInfoRow(
                            label: L("settings.account.provider_subscription"),
                            value: L("settings.account.no_expiry")
                        )
                    }
                    accountInfoRow(
                        label: L("settings.playlist.active_connection"),
                        value: userInfo.activeCons ?? L("settings.playlist.unknown")
                    )
                    accountInfoRow(
                        label: L("settings.playlist.max_connection"),
                        value: userInfo.maxConnections ?? L("settings.playlist.unlimited")
                    )
                    // Build 96 (Settings #13): the verify response
                    // also decodes the trial flag, the account
                    // creation date and the provider's own message
                    // — all three were decoded and never shown.
                    // Each renders ONLY when the provider actually
                    // sent it (trial only when the flag is set);
                    // nothing is inferred.
                    if userInfo.isTrial == "1" {
                        accountInfoRow(
                            label: L("settings.account.trial"),
                            value: L("common.yes")
                        )
                    }
                    if let created = providerCreatedDate(userInfo.createdAt) {
                        accountInfoRow(
                            label: L("settings.account.created"),
                            value: formattedExpiry(created)
                        )
                    }
                    if let message = userInfo.message,
                       !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Divider().overlay(AppTheme.overlayFill(0.10))

            // Build 95 (Account page order): the connection
            // diagnostic sits with the identity / connection
            // group, ABOVE the actions — Edit / Sign Out are
            // the card's LAST block (see below).
            Button {
                Task { await testConnection() }
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "antenna.radiowaves.left.and.right", tint: AppTheme.accent)
                    Text(L("settings.test_connection.title"))
                        .foregroundColor(.primary)
                    Spacer()
                    if isTestingConnection {
                        ProgressView().tint(.primary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isTestingConnection)

            if isTestingConnection {
                Text(L("settings.test_connection.testing"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if let connectionTestResult {
                Text(connectionTestResult)
                    .font(.caption)
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(AppTheme.overlayFill(0.10))

            // Actions LAST (build 95): Edit, then Sign Out.
            HStack(spacing: 10) {
                Button {
                    showEditSheet = true
                } label: {
                    Label(L("common.edit"), systemImage: "pencil")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(AppTheme.overlayFill(0.14), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showSignOutConfirm = true
                } label: {
                    Label(L("settings.sign_out"), systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(AppTheme.statusError)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(AppTheme.statusError.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                    .fill(AppTheme.background)
                RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                    .fill(LinearGradient(colors: [AppTheme.accent.opacity(0.38), AppTheme.surface],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                .stroke(AppTheme.overlayFill(0.08), lineWidth: 1)
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func accountInfoRow(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: 108, alignment: .leading)
            // Build 95: values (expiry date, connection counts)
            // scale down rather than ever truncating — the
            // build-90 full-number rule (was .truncationMode
            // (.middle), which could clip a date or count).
            Text(value)
                .font(.subheadline)
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
    }

    private func providerExpiryDate(_ expDate: String?) -> Date? {
        guard let expDate, let timestamp = TimeInterval(expDate), timestamp > 0 else { return nil }
        return Date(timeIntervalSince1970: timestamp)
    }

    /// Build 96 (Settings #13): the account creation date from
    /// the same verify response. Panels send `created_at` as a
    /// unix timestamp string (parsed exactly like `exp_date`)
    /// or as a "yyyy-MM-dd HH:mm:ss" string; anything else is
    /// unparseable and the row simply doesn't render — the raw
    /// string is never shown as a "date".
    private func providerCreatedDate(_ raw: String?) -> Date? {
        if let date = providerExpiryDate(raw) { return date }
        guard let raw, !raw.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: raw)
    }

    private func formattedExpiry(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private func providerRemainingText(expiry: Date) -> String {
        let now = Date()
        if expiry <= now { return L("settings.playlist.expired") }
        let calendar = Calendar.current
        if calendar.isDateInToday(expiry) { return L("settings.account.expires_today") }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: now),
            to: calendar.startOfDay(for: expiry)
        ).day ?? 0
        if days <= 1 { return L("settings.account.day_left") }
        return L("settings.account.days_left", days)
    }

    private func fetchAuthInfo() async {
        // Build 80 (item 14b): the loading state (and its
        // "Loading subscription info…" row) shows ONLY when no
        // value has ever loaded; with last-known values on screen
        // the refresh runs behind them.
        isLoading = authResponse == nil
        errorMessage = nil
        let client = XtreamAPIClient(playlist: currentPlaylist)
        do {
            let response = try await client.verify()
            PlaylistHealthStore.recordVerified(playlistId: currentPlaylist.id, expDate: response.userInfo?.expDate)
            AccountAuthInfoCache.shared.store(response, for: currentPlaylist.id)
            await MainActor.run {
                self.authResponse = response
                self.isLoading = false
            }
            if let tz = response.serverInfo?.timezone?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tz.isEmpty, tz != currentPlaylist.serverTimezone {
                var updated = currentPlaylist
                updated.serverTimezone = tz
                // Build 96 (VAULT): whole-row save — blank the
                // legacy password column explicitly, like every
                // funnel save since build 66. The struct can
                // carry a Keychain-restored in-memory password;
                // it must never reach the disk column.
                updated.password = ""
                try? await AppDatabase.shared.write { db in try updated.save(db) }
            }
        } catch {
            PlaylistHealthStore.record(.refused, for: currentPlaylist.id)
            await MainActor.run {
                // Build 80 (item 14b): a failed refresh never
                // blanks values already on screen — the error
                // branch only replaces the loading state.
                if self.authResponse == nil {
                    self.errorMessage = error.localizedDescription
                }
                self.isLoading = false
            }
        }
    }

    /// Test connection: verify + a bounded stream probe, reported
    /// in plain language (moved verbatim from the legacy form).
    private func testConnection() async {
        isTestingConnection = true
        connectionTestResult = nil
        defer { isTestingConnection = false }

        let client = XtreamAPIClient(playlist: currentPlaylist)
        let response: XtreamAuthResponse
        do {
            response = try await client.verify()
        } catch {
            PlaylistHealthStore.record(.refused, for: currentPlaylist.id)
            connectionTestResult = L("settings.test_connection.unreachable")
            return
        }
        PlaylistHealthStore.recordVerified(playlistId: currentPlaylist.id, expDate: response.userInfo?.expDate)

        var parts: [String] = [L("settings.test_connection.server_ok")]
        let expired = ProviderExpiryStore.isExpired(expDateString: response.userInfo?.expDate)
            || (response.userInfo?.status?.caseInsensitiveCompare("Expired") == .orderedSame)
        parts.append(expired
            ? L("settings.test_connection.account_expired")
            : L("settings.test_connection.account_active"))

        let pid = currentPlaylist.id
        let firstLiveId: Int? = try? await AppDatabase.shared.read { db in
            try Int.fetchOne(db, sql: "SELECT streamId FROM liveStream WHERE playlistId = ? ORDER BY streamId LIMIT 1", arguments: [pid])
        }
        guard let firstLiveId,
              let probeURL = PlaybackURLBuilder(playlist: currentPlaylist).liveURL(streamId: firstLiveId) else {
            parts.append(L("settings.test_connection.no_channel"))
            connectionTestResult = parts.joined(separator: " · ")
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            // Build 96 (headers, F5): probe with the playlist's
            // custom headers + UA, like playback — the bare
            // request was refused by header-gated panels and a
            // healthy playlist reported "stream refused".
            var probeRequest = URLRequest(url: probeURL)
            currentPlaylist.applyCustomHeaders(to: &probeRequest)
            let (bytes, httpResponse) = try await session.bytes(for: probeRequest)
            if let http = httpResponse as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                parts.append(L("settings.test_connection.stream_refused"))
            } else {
                var iterator = bytes.makeAsyncIterator()
                let firstByte = try await iterator.next()
                parts.append(firstByte != nil
                    ? L("settings.test_connection.stream_ok")
                    : L("settings.test_connection.stream_refused"))
            }
        } catch {
            parts.append(L("settings.test_connection.stream_refused"))
        }
        connectionTestResult = parts.joined(separator: " · ")
    }
}


/// The M3U identity card, moved from the legacy form:
/// kind badge + source KIND (never the raw URL), Edit / Sign Out.
struct M3UAccountSettingsSection: View {
    let playlist: Playlist
    let onDismiss: () -> Void

    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @State private var showEditSheet = false
    @State private var showSignOutConfirm = false

    init(playlist: Playlist, onDismiss: @escaping () -> Void) {
        self.playlist = playlist
        self.onDismiss = onDismiss
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
    }

    private var currentPlaylist: Playlist {
        allPlaylists?.first(where: { $0.id == playlist.id }) ?? playlist
    }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.playlist.info.title"), thisPlaylist: true)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "list.bullet", tint: AppTheme.accent, size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(currentPlaylist.name)
                            .font(.headline)
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text("M3U")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.overlayFill(0.16), in: Capsule())
                            Text(currentPlaylist.serverURL.isEmpty ? L("playlists.local_file") : L("playlists.remote_playlist"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }

                Divider().overlay(AppTheme.overlayFill(0.10))

                HStack(spacing: 10) {
                    Button {
                        showEditSheet = true
                    } label: {
                        Label(L("common.edit"), systemImage: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(AppTheme.overlayFill(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showSignOutConfirm = true
                    } label: {
                        Label(L("settings.sign_out"), systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(AppTheme.statusError)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(AppTheme.statusError.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .fill(AppTheme.background)
                    RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                        .fill(LinearGradient(colors: [AppTheme.accent.opacity(0.38), AppTheme.surface],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                    .stroke(AppTheme.overlayFill(0.08), lineWidth: 1)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        .settingsCardRows()
        .sheet(isPresented: $showEditSheet) {
            AddM3UPlaylistView(editingPlaylist: currentPlaylist)
        }
        // Build 93 (C6#5): the same real Sign Out as the Xtream
        // card — same scope, same honest confirmation.
        .alert(L("settings.sign_out"), isPresented: $showSignOutConfirm) {
            Button(L("common.cancel"), role: .cancel) {}
            Button(L("settings.sign_out"), role: .destructive) {
                Task {
                    await performAccountSignOut()
                    onDismiss()
                }
            }
        } message: {
            Text(L("settings.sign_out.message"))
        }
    }
}


/// The Xtream Content & Data rows, moved from
/// legacy form minus the EPG rows (build 96, Settings #2: the
/// Guide page they once pointed at was removed in build 80 —
/// there is no EPG settings surface, by the owner's standing
/// strike): Re-download All Content,

/// server time zone + message, Clear Watch History for this
/// playlist. Build 95: the old counts strip (live / movies /
/// series) is GONE from here — those catalog counts live only
/// in the hub's playlist box (build 89, settled). This section
/// keeps the one count the box does not carry: this playlist's
/// watch-history count, as a plain row above Clear History.
struct XtreamContentSettingsSection: View {
    let playlist: Playlist

    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @State private var authResponse: XtreamAuthResponse?
    @State private var isSyncing = false
    @State private var progressMessage: String?
    @State private var syncError: String?
    @State private var historyCount: Int = 0
    /// Build 92 (B4): the history row renders only after the
    /// first real read lands — never a flash of placeholder 0s.
    @State private var statsLoaded = false
    @State private var showClearHistoryAlert = false

    init(playlist: Playlist) {
        self.playlist = playlist
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
    }

    private var currentPlaylist: Playlist {
        allPlaylists?.first(where: { $0.id == playlist.id }) ?? playlist
    }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.group.content_data"), thisPlaylist: true)) {
            Button(action: {
                Task { await syncContents() }
            }) {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "arrow.clockwise", tint: AppTheme.accent)
                    Text(L("settings.refresh_all"))
                        .foregroundColor(.primary)
                    Spacer()
                    if isSyncing { ProgressView() }
                }
            }
            .buttonStyle(.plain)
            .disabled(isSyncing)

            if isSyncing, let msg = progressMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let syncError {
                VStack(alignment: .leading, spacing: 6) {
                    Text(syncError)
                        .font(.caption)
                        .foregroundColor(AppTheme.statusError)
                    Button(L("common.try_again")) {
                        Task { await syncContents() }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                }
            }

            if statsLoaded {
                // Build 95: watch history ONLY — the catalog
                // counts (live / movies / series) are the hub
                // playlist box's, shown there in full, once.
                // The value is the plural-aware stringsdict
                // phrase ("1 item" / "5 items", build 92 B4),
                // rendered in full, never truncated.
                HStack(spacing: 12) {
                    Text(L("settings.stats.history_count"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(L("settings.stats.history_items_format", historyCount))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }

            if let timeZone = authResponse?.serverInfo?.timezone {
                HStack(spacing: 12) {
                    Text(L("settings.server.timezone"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(timeZone)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let message = authResponse?.userInfo?.message, !message.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("settings.server.message"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(message)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(role: .destructive) {
                showClearHistoryAlert = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "trash", tint: AppTheme.live)
                    Text(L("history.clear.button_entry"))
                        .foregroundColor(AppTheme.statusError)
                }
            }
            .buttonStyle(.plain)
            .disabled(historyCount == 0)
        }
        .settingsCardRows()
        .alert(L("history.clear.title"), isPresented: $showClearHistoryAlert) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("common.confirm_delete_yes"), role: .destructive) {
                Task { await clearHistory() }
            }
        } message: {
            Text(L("history.clear.message.all"))
        }
        .task {
            await fetchLocalStats()
            await fetchServerInfo()
        }
    }

    private func fetchServerInfo() async {
        let client = XtreamAPIClient(playlist: currentPlaylist)
        if let response = try? await client.verify() {
            await MainActor.run { self.authResponse = response }
        }
    }

    /// Build 95: reads ONLY the watch-history count now — the
    /// catalog counts this used to also read are displayed by
    /// the hub's playlist box from its own read, and nothing
    /// here renders them anymore.
    private func fetchLocalStats() async {
        do {
            let pid = playlist.id
            let history = try await AppDatabase.shared.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watchHistory WHERE playlistId = ?", arguments: [pid]) ?? 0
            }
            await MainActor.run {
                self.historyCount = history
                self.statsLoaded = true
            }
        } catch {
            Log.error("Settings", "Stats fetch error: \(error.localizedDescription)")
        }
    }

    private func clearHistory() async {
        do {
            let pid = playlist.id
            try await AppDatabase.shared.write { db in
                try db.execute(sql: "DELETE FROM watchHistory WHERE playlistId = ?", arguments: [pid])
            }
            await fetchLocalStats()
        } catch {
            Log.error("Settings", "History clear error: \(error.localizedDescription)")
        }
    }

    private func syncContents() async {
        isSyncing = true
        syncError = nil
        do {
            try await PlaylistContentStore.shared.syncFromNetworkReplacingLocal(playlist: currentPlaylist) { msg in
                progressMessage = msg
            }
            await fetchLocalStats()
            await PlaylistContentStore.shared.reloadFromDatabaseIfActive(playlistId: playlist.id)
            await MainActor.run {
                self.isSyncing = false
                self.progressMessage = nil
            }
        } catch {
            await MainActor.run {
                self.syncError = L("misc.refresh_error", error.localizedDescription)
                self.isSyncing = false
                self.progressMessage = nil
            }
        }
    }
}


/// The M3U Content & Data rows, moved from
/// legacy form minus the EPG rows (removed with the Guide
/// page in build 80 — build 96, Settings #2):

/// refresh from URL / from file, the counts strip, Clear Watch
/// History for this playlist. Build 95: the strip's CHANNEL
/// cell is gone — the channel count is the hub playlist box's
/// live count, shown there in full, once. The strip keeps the
/// two counts the box does not carry: groups and watch history.
struct M3UContentSettingsSection: View {
    let playlist: Playlist

    @Query<PlaylistRequest> private var allPlaylists: [Playlist]?
    @State private var groupCount: Int = 0
    @State private var historyCount: Int = 0
    /// Build 92 (B4): the counts strip renders only after the
    /// first real read lands — never a flash of placeholder 0s.
    @State private var statsLoaded = false
    @State private var isSyncing = false
    @State private var syncMessage: String?
    @State private var errorMessage: String?
    @State private var showError = false
    @State private var showFileImporter = false
    @State private var showClearHistoryAlert = false

    init(playlist: Playlist) {
        self.playlist = playlist
        _allPlaylists = Query(PlaylistRequest(), in: \.appDatabase)
    }

    private var currentPlaylist: Playlist {
        allPlaylists?.first(where: { $0.id == playlist.id }) ?? playlist
    }

    var body: some View {
        Section(header: ScopedSectionHeader(title: L("settings.group.content_data"), thisPlaylist: true)) {
            if !currentPlaylist.serverURL.isEmpty {
                Button {
                    Task { await refreshFromURL() }
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconTile(systemImage: "arrow.clockwise", tint: AppTheme.accent)
                        Text(L("settings.m3u.refresh_url"))
                            .foregroundColor(.primary)
                        Spacer()
                        if isSyncing { ProgressView() }
                    }
                }
                .buttonStyle(.plain)
                .disabled(isSyncing)
            }

            Button {
                showFileImporter = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "doc.badge.arrow.up", tint: AppTheme.accent)
                    Text(L("settings.m3u.refresh_file"))
                        .foregroundColor(.primary)
                }
            }
            .buttonStyle(.plain)
            .disabled(isSyncing)

            if isSyncing, let msg = syncMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if statsLoaded {
                HStack(spacing: 0) {
                    statCell(value: groupCount, label: L("settings.stats.group_count"))
                    historyStatCell(value: historyCount)
                }
                .padding(.vertical, 2)
            }

            Button(role: .destructive) {
                showClearHistoryAlert = true
            } label: {
                HStack(spacing: 12) {
                    SettingsIconTile(systemImage: "trash", tint: AppTheme.live)
                    Text(L("history.clear.button_entry"))
                        .foregroundColor(AppTheme.statusError)
                }
            }
            .buttonStyle(.plain)
            .disabled(historyCount == 0)
        }
        .settingsCardRows()
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: Self.allowedFileTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert(L("common.error"), isPresented: $showError, actions: {
            Button(L("common.ok"), role: .cancel) { }
        }, message: {
            Text(errorMessage ?? L("common.unknown_error"))
        })
        .alert(L("history.clear.title"), isPresented: $showClearHistoryAlert) {
            Button(L("common.cancel"), role: .cancel) { }
            Button(L("common.confirm_delete_yes"), role: .destructive) {
                Task { await clearHistory() }
            }
        } message: {
            Text(L("history.clear.message.all"))
        }
        .task { await fetchStats() }
    }

    private func statCell(value: Int, label: String) -> some View {
        VStack(spacing: 2) {
            // Build 92 (B4): the build-90 full-count rule — the
            // number scales down rather than ever clipping to
            // "22,3…".
            Text(CatalogCountFormatter.string(value))
                .font(.subheadline.weight(.bold))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    /// Build 92 (B4, a15 F2): the history cell's value is the
    /// plural-aware stringsdict phrase ("1 item" / "5 items" —
    /// complete plural tables in all 10 locales) under the
    /// plain "Watch History" caption.
    private func historyStatCell(value: Int) -> some View {
        VStack(spacing: 2) {
            Text(L("settings.stats.history_items_format", value))
                .font(.subheadline.weight(.bold))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(L("settings.stats.history_count"))
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private static var allowedFileTypes: [UTType] {
        var types: [UTType] = [.plainText, .data]
        if let m3u = UTType(filenameExtension: "m3u") { types.insert(m3u, at: 0) }
        if let m3u8 = UTType(filenameExtension: "m3u8") { types.insert(m3u8, at: 0) }
        return types
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            errorMessage = err.localizedDescription
            showError = true
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await refreshFromLocalFile(url: url) }
        }
    }

    private func refreshFromURL() async {
        isSyncing = true
        syncMessage = L("settings.m3u.downloading")
        defer {
            isSyncing = false
            syncMessage = nil
        }
        do {
            let content = try await M3UService().fetchRemote(urlString: currentPlaylist.serverURL, playlist: currentPlaylist)
            syncMessage = L("settings.m3u.parsing")
            let parsed = try await M3UParser.parseAsync(content)
            syncMessage = L("settings.m3u.saving")
            try await M3UImporter.replace(
                playlist: currentPlaylist,
                channels: parsed.channels,
                epgURL: parsed.epgURL
            )
            PlaylistHealthStore.record(.responds, for: currentPlaylist.id)
            await fetchStats()
            await M3UContentStore.shared.reloadIfActive(playlist: currentPlaylist)
        } catch {
            PlaylistHealthStore.record(.refused, for: currentPlaylist.id)
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    private func refreshFromLocalFile(url: URL) async {
        isSyncing = true
        syncMessage = L("settings.m3u.reading_file")
        defer {
            isSyncing = false
            syncMessage = nil
        }
        do {
            let content = try await M3UService().readLocalAsync(url: url)
            syncMessage = L("settings.m3u.parsing")
            let parsed = try await M3UParser.parseAsync(content)
            syncMessage = L("settings.m3u.saving")
            try await M3UImporter.replace(
                playlist: currentPlaylist,
                channels: parsed.channels,
                epgURL: parsed.epgURL,
                clearServerURL: true
            )
            PlaylistHealthStore.record(.responds, for: currentPlaylist.id)
            await fetchStats()
            await M3UContentStore.shared.reloadIfActive(playlist: currentPlaylist)
        } catch {
            PlaylistHealthStore.record(.refused, for: currentPlaylist.id)
            errorMessage = error.localizedDescription
            showError = true
        }
    }

    /// Build 95: reads groups + watch history only — the
    /// channel count is displayed by the hub's playlist box
    /// from its own read, and nothing here renders it anymore.
    private func fetchStats() async {
        do {
            let pid = playlist.id
            let stats = try await AppDatabase.shared.read { db -> (Int, Int) in
                let groups = try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT groupTitle) FROM m3uChannel WHERE playlistId = ?", arguments: [pid]) ?? 0
                let history = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM watchHistory WHERE playlistId = ?", arguments: [pid]) ?? 0
                return (groups, history)
            }
            await MainActor.run {
                self.groupCount = stats.0
                self.historyCount = stats.1
                self.statsLoaded = true
            }
        } catch {
            Log.error("M3USettings", "stats fetch error: \(error.localizedDescription)")
        }
    }

    private func clearHistory() async {
        do {
            let pid = playlist.id
            try await AppDatabase.shared.write { db in
                try db.execute(sql: "DELETE FROM watchHistory WHERE playlistId = ?", arguments: [pid])
            }
            await fetchStats()
        } catch {
            errorMessage = L("misc.history_delete_error", error.localizedDescription)
            showError = true
        }
    }
}
