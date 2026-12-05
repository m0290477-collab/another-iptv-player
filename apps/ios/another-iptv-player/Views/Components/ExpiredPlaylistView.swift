import SwiftUI

/// Build 61 (B10, L4): the expired-account full-screen state and
/// the playback-attempt notice.
///
/// Data source is REAL provider data only: `ProviderExpiryStore`
/// (the exp_date recorded from the provider's own auth responses)
/// or the panel's expired status recorded the same way. M3U
/// playlists NEVER enter this state — they have no expiry record,
/// so `blockedExpiry` is nil for them. (Build 92, B4: the
/// M3UExpiryRejectionStore that was meant to record M3U server
/// rejections was never wired to any fetch path and is deleted.)
///
/// Free-forever wording (§3.5): the subscription that ended is
/// with the user's PROVIDER — the copy says exactly that.
///
/// Build 95 (gate W6): presentation only — this view, the catalog
/// load error and the storage-unavailable screen now share ONE
/// calm error language: a soft elevated badge holding the symbol
/// (never a red alarm screen), a what-happened → what-to-do text
/// hierarchy, the primary action as a solid accent button with
/// the signature glow, secondary actions on a quiet surface, and
/// the tertiary action as plain secondary text. The column is
/// width-capped and scrolls when large Dynamic Type sizes need
/// the room, so no text or button can clip. The one-shot
/// settle-in is the shared `sectionAppear()` entrance, which the
/// EffectsGate stills completely under Reduce Motion. Every
/// action below is wired to exactly the closure it always was.
struct ExpiredPlaylistView: View {
    let playlist: Playlist
    let expiryDate: Date
    /// Other saved playlists exist → the Switch action is offered.
    let canSwitch: Bool
    let onRenew: () -> Void
    let onSwitch: () -> Void
    let onRemove: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    ZStack {
                        Circle()
                            .fill(AppTheme.elevated)
                        Circle()
                            .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                        Image(systemName: "flame.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(AppTheme.brandGradient)
                    }
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)

                    VStack(spacing: 10) {
                        Text(L("expired.title"))
                            .font(.title3.weight(.bold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        // "Your subscription ended on <date>" — provider copy.
                        Text(L("expired.message", expiryDate.formatted(date: .abbreviated, time: .omitted)))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(L("expired.provider_note"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 12) {
                        Button {
                            onRenew()
                        } label: {
                            Text(L("expired.renew"))
                                .font(.headline.weight(.bold))
                                .foregroundColor(AppTheme.onAccent)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(AppTheme.accent)
                                .cornerRadius(AppTheme.cornerRadius)
                        }
                        .buttonStyle(PressScaleButtonStyle())
                        .signatureGlow()
                        .accessibilityHint(L("expired.renew.hint"))

                        if canSwitch {
                            Button {
                                onSwitch()
                            } label: {
                                Text(L("expired.switch"))
                                    .font(.headline.weight(.semibold))
                                    .foregroundColor(AppTheme.accent)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(AppTheme.surface)
                                    .cornerRadius(AppTheme.cornerRadius)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous)
                                            .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(PressScaleButtonStyle())
                        }

                        Button(role: .destructive) {
                            onRemove()
                        } label: {
                            Text(L("expired.remove"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                }
                .padding(28)
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .sectionAppear()
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
    }
}

/// The plain message shown INSTEAD of the player when a playback
/// attempt targets an expired playlist (L4): presented through
/// the same overlay slot the player would have used, so the user
/// sees the message — never a spinner over a dead stream.
///
/// Build 95 (gate W6): same shared error language as the
/// full-screen expired state above (badge, hierarchy, solid
/// accent primary) so the two expired faces read as one system.
struct ExpiredPlaybackNoticeView: View {
    let expiryDate: Date
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(AppTheme.elevated)
                Circle()
                    .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text(L("expired.message", expiryDate.formatted(date: .abbreviated, time: .omitted)))
                    .font(.title3.weight(.bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("expired.provider_note"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                onClose()
            } label: {
                Text(L("common.ok"))
                    .font(SXTextStyle.primaryButtonLabel)
                    .foregroundColor(AppTheme.onAccent)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.accent)
                    .cornerRadius(AppTheme.cornerRadius)
            }
            .buttonStyle(PressScaleButtonStyle())
            .signatureGlow()
        }
        .frame(maxWidth: 460)
        .padding(28)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
        .sectionAppear()
    }
}

/// The L4 verdict used at playlist activation and at the
/// present-player call site: non-nil (with the real end date)
/// when the playlist is in the expired state.
enum ExpiredPlaylistGuard {
    static func blockedState(playlist: Playlist) -> Date? {
        // Build 92 (B4, a11 F10): M3U playlists have no truthful
        // expired state. The deleted M3UExpiryRejectionStore was
        // never wired to any fetch path (its recordRejection had
        // zero callers), so the old M3U branch could never fire —
        // behavior is unchanged: M3U returns nil, Xtream returns
        // the recorded exp_date verdict.
        if playlist.kind == .m3u { return nil }
        return ProviderExpiryStore.blockedExpiry(playlistId: playlist.id)
    }

    /// Id-only form for the present-player call site, which knows
    /// the playlist id but not its kind: the verdict is the
    /// recorded exp_date (only Xtream verifies record one, so an
    /// M3U id resolves to nil here too, as before).
    static func blockedState(playlistId: UUID) -> Date? {
        ProviderExpiryStore.blockedExpiry(playlistId: playlistId)
    }
}
