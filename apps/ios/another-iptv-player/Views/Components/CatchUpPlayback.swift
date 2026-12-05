import SwiftUI
import GRDB

/// Build 93 (E1, C1#1/C8#1): catch-up (timeshift) playback entry
/// points. The whole stack below this layer already existed —
/// `DBLiveStream.tvArchive` / `tvArchiveDuration`, the panel
/// timezone + style captured on `Playlist`, and both timeshift URL
/// builders in `PlaybackURLBuilder` — with ZERO call sites: the
/// filter sheet could find archive channels, but nothing could
/// play one. This file is the missing front door: a pure
/// time-based picker (NO EPG — the archive window is the only
/// input) that builds the timeshift URL and presents it through
/// the EXISTING player path (`PlayerView` via the overlay, the
/// same presentation history items use), with
/// `suppressWatchHistory` set at the call site — the flag exists
/// for exactly this, so a catch-up session never overwrites the
/// channel's live Continue Watching row. PlayerView itself is
/// untouched.
enum CatchUpSupport {
    /// Fail-closed: only channels the provider flagged as
    /// archive-capable (`tv_archive == 1` at import) offer
    /// catch-up at all.
    static func isAvailable(for stream: DBLiveStream) -> Bool {
        stream.tvArchive > 0
    }

    /// The archive window in days. Panels sometimes report the
    /// flag with a 0/empty duration while still archiving; one
    /// day is the conservative floor rather than hiding a
    /// working feature.
    static func windowDays(for stream: DBLiveStream) -> Int {
        max(stream.tvArchiveDuration, 1)
    }

    /// Timeshift `start` values are panel-LOCAL wall clock; the
    /// panel timezone was captured from `server_info` at save
    /// time. Falls back to the device timezone when the panel
    /// never reported one.
    static func panelTimeZone(for playlist: Playlist) -> TimeZone {
        if let name = playlist.serverTimezone,
           let tz = TimeZone(identifier: name) {
            return tz
        }
        return TimeZone.current
    }

    /// The window's bounds for a picker: from `windowDays` ago
    /// up to a couple of minutes before now (a start at the live
    /// edge is just live TV).
    static func window(for stream: DBLiveStream, now: Date = Date()) -> (start: Date, end: Date) {
        let end = now.addingTimeInterval(-120)
        let start = now.addingTimeInterval(-Double(windowDays(for: stream)) * 86_400)
        return (start, end)
    }

    /// Builds the timeshift URL for a chosen start. The cached
    /// probe style picks the shape ("php" → legacy PHP endpoint);
    /// anything else — including never-probed — uses the modern
    /// path style (XUI.one), the dominant panel shape. Duration
    /// runs from the chosen start toward the live edge, clamped
    /// to [5, 360] minutes: long enough to watch a full event,
    /// short enough that panels with duration caps accept it.
    static func url(playlist: Playlist, stream: DBLiveStream, start: Date, now: Date = Date()) -> URL? {
        let rawMinutes = Int(now.timeIntervalSince(start) / 60)
        let duration = min(max(rawMinutes, 5), 360)
        let builder = PlaybackURLBuilder(playlist: playlist)
        let tz = panelTimeZone(for: playlist)
        if playlist.timeshiftStyle == "php" {
            return builder.timeshiftPHPURL(
                streamId: stream.streamId, startUTC: start,
                durationMinutes: duration, panelTimeZone: tz
            )
        }
        return builder.timeshiftPathURL(
            streamId: stream.streamId, startUTC: start,
            durationMinutes: duration, panelTimeZone: tz
        )
    }

    /// Quick-jump offsets (minutes back from now) offered by the
    /// picker, filtered to the channel's archive window.
    static func quickOffsets(for stream: DBLiveStream) -> [Int] {
        let windowMinutes = windowDays(for: stream) * 1_440
        return [30, 60, 120, 240, 480, 720, 1_440, 2_880]
            .filter { $0 <= windowMinutes - 5 }
    }

    static func quickLabel(minutes: Int) -> String {
        if minutes < 60 { return L("catchup.ago_minutes_format", minutes) }
        if minutes < 1_440 { return L("catchup.ago_hours_format", minutes / 60) }
        return L("catchup.ago_days_format", minutes / 1_440)
    }
}

/// The catch-up picker: quick "jump back" rows plus a custom
/// start-time picker, both bounded by the channel's archive
/// window. Playing is PIN-gated exactly like Live tab playback
/// (build 93, C1#2 parity): a channel in a locked category
/// demands the parental PIN here too.
struct CatchUpPickerSheet: View {
    let playlist: Playlist
    let stream: DBLiveStream

    @EnvironmentObject private var playerOverlay: PlayerOverlayController
    @Environment(\.dismiss) private var dismiss

    @State private var customStart: Date
    @State private var showParentalPIN = false
    @State private var pendingStart: Date?

    init(playlist: Playlist, stream: DBLiveStream) {
        self.playlist = playlist
        self.stream = stream
        // Default the custom picker to one hour back — inside
        // every archive window (the floor is one day).
        _customStart = State(initialValue: Date().addingTimeInterval(-3_600))
    }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                quickSection
                customSection
            }
            .navigationTitle(L("catchup.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.close")) { dismiss() }
                }
            }
            .sheet(isPresented: $showParentalPIN) {
                PINEntrySheet(message: L("parental.locked.enter_pin")) {
                    if let categoryId = stream.categoryId {
                        ParentalControlStore.shared.unlockForSession(
                            playlistId: playlist.id, type: "live", categoryId: categoryId
                        )
                    }
                    if let start = pendingStart {
                        pendingStart = nil
                        play(start: start)
                    }
                }
            }
        }
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 12) {
                CachedImage(
                    // Build 95 (icons): route the header logo through
                    // the build-94 library matcher like the Live tiles —
                    // a matched high-res logo wins over the panel's
                    // small stream_icon at this 56 pt slot.
                    url: ChannelLogoResolver.url(
                        tvgId: stream.epgChannelId,
                        name: stream.name,
                        panelLogo: stream.streamIcon
                    ),
                    width: 56, height: 56,
                    cornerRadius: AppTheme.smallCornerRadius,
                    iconName: "tv"
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(stream.name)
                        .font(SXTextStyle.screenTitle)
                        .lineLimit(2)
                    Text(L("catchup.window_days_format", CatchUpSupport.windowDays(for: stream)))
                        .font(AppTheme.fontMetadata)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var quickSection: some View {
        Section(L("catchup.quick_title")) {
            ForEach(CatchUpSupport.quickOffsets(for: stream), id: \.self) { minutes in
                Button {
                    requestPlay(start: Date().addingTimeInterval(-Double(minutes) * 60))
                } label: {
                    HStack {
                        Label(CatchUpSupport.quickLabel(minutes: minutes),
                              systemImage: "clock.arrow.circlepath")
                        Spacer()
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var customSection: some View {
        Section(L("catchup.custom_start")) {
            DatePicker(
                L("catchup.custom_start"),
                selection: $customStart,
                in: CatchUpSupport.window(for: stream).start...CatchUpSupport.window(for: stream).end,
                displayedComponents: [.date, .hourAndMinute]
            )
            .labelsHidden()
            Button {
                requestPlay(start: customStart)
            } label: {
                Label(L("channels.preview.play"), systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.accent)
        }
    }

    /// PIN gate first (C1#2): a locked category's catch-up is
    /// locked too. Unblocked selections play immediately.
    private func requestPlay(start: Date) {
        if ParentalControlStore.shared.isBlocked(
            playlistId: playlist.id, type: "live", categoryId: stream.categoryId
        ) {
            pendingStart = start
            showParentalPIN = true
            return
        }
        play(start: start)
    }

    private func play(start: Date) {
        guard let url = CatchUpSupport.url(playlist: playlist, stream: stream, start: start) else { return }
        dismiss()
        playerOverlay.present(playlistId: playlist.id) {
            PlayerView(
                url: url,
                title: stream.name,
                subtitle: start.formatted(date: .abbreviated, time: .shortened),
                artworkURL: ChannelLogoResolver.url(
                    tvgId: stream.epgChannelId,
                    name: stream.name,
                    panelLogo: stream.streamIcon
                ),
                isLiveStream: false,
                playlistId: playlist.id,
                streamId: String(stream.streamId),
                type: "live",
                userAgent: playlist.playbackUserAgent(channelUserAgent: nil),
                customHeaders: playlist.customHeaders,
                suppressWatchHistory: true
            )
        }
    }
}
