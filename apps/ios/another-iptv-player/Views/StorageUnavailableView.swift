import SwiftUI

/// Build 66 (W4, item 15a): shown when the app's storage could not
/// be opened at all — disk open, backup restore and the in-memory
/// fallback all failed (see Persistence). Replaces the pre-66
/// behaviour, which was a fatalError crash loop on every launch.
///
/// Honest copy rules: the user's data has NOT been deleted (the
/// on-disk file is untouched by this path), and the one action
/// offered — Try again — re-attempts the open exactly once per tap.
///
/// Build 95 (gate W6): presentation only — this screen now speaks
/// the gate's shared error language, identical to the expired and
/// catalog-error screens: a soft elevated badge holding the
/// symbol in the brand accent (calm, never a red alarm), a
/// what-happened → what-to-do hierarchy (the retry-failed note
/// stays a quiet footnote under the message), and the retry as
/// the one obvious next step — a solid accent button with the
/// signature glow. The column is width-capped and scrolls when
/// large Dynamic Type sizes need the room, and the one-shot
/// settle-in is the shared `sectionAppear()` entrance (stilled
/// by the EffectsGate under Reduce Motion). The retry/recovery
/// closures and the retry-failed state are unchanged.
struct StorageUnavailableView: View {
    /// Re-attempts the storage open once; returns whether storage
    /// is usable now (the caller then dismisses this screen).
    let onRetry: () -> Bool
    /// Called after a successful retry so the parent can swap the
    /// normal UI back in.
    let onRecovered: () -> Void

    @State private var retryFailed = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 20) {
                    ZStack {
                        Circle()
                            .fill(AppTheme.elevated)
                        Circle()
                            .strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)

                    VStack(spacing: 10) {
                        Text(L("storage.unavailable.title"))
                            .font(.title3.weight(.bold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(L("storage.unavailable.message"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)

                        if retryFailed {
                            Text(L("storage.unavailable.retry_failed"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Button {
                        if onRetry() {
                            onRecovered()
                        } else {
                            retryFailed = true
                        }
                    } label: {
                        Label(L("common.try_again"), systemImage: "arrow.clockwise")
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
                    .padding(.top, 4)
                }
                .padding(32)
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .sectionAppear()
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
    }
}
