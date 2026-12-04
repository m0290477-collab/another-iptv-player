import SwiftUI
import UIKit

// MARK: - Gate accessibility helpers (build 95, gate W9)
//
// Small shared accessibility helpers for the gate surfaces (splash,
// playlist gate, app lock). Deliberately tiny: the owners of the
// other gate files adopt these in their own rounds — nothing here
// reaches into another surface's view code.
//
// Two jobs:
//   - the brand flame mark: it is decorative on every gate surface
//     (the wordmark / screen title next to it already names the
//     app), so a lone flame is hidden from VoiceOver, while a whole
//     flame + wordmark lockup is exposed ONCE, labelled with the
//     app name, instead of as separate glyphs and letters.
//   - VoiceOver announcements: one-shot announcements for events
//     with no visible focus change (a wrong PIN), and milestone
//     announcements for REAL loading progress — callers pass the
//     same honest percent they render, and only the 25 / 50 / 75 /
//     100 milestones are spoken, so a fast import never chatters.

enum GateAccessibility {
    /// Post a one-shot VoiceOver announcement. A no-op when
    /// VoiceOver is not running or the message is empty — callers
    /// never need to gate the call themselves.
    static func announce(_ message: String) {
        guard UIAccessibility.isVoiceOverRunning, !message.isEmpty else { return }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    /// Announce a REAL progress value (0...100, clamped). The
    /// caller decides when a value is worth speaking; for
    /// continuous progress prefer `gateProgressAnnouncements(_:)`,
    /// which speaks milestones only.
    static func announceProgress(percent: Int) {
        announce(L("gate.a11y.progress_announcement", min(max(percent, 0), 100)))
    }

    /// The spoken milestone a progress value falls in: the largest
    /// quarter (0 / 25 / 50 / 75 / 100) at or below it.
    static func progressMilestone(for percent: Int) -> Int {
        (min(max(percent, 0), 100) / 25) * 25
    }

    /// Accessibility value for a PIN field: how many digits are in,
    /// NEVER the digits themselves.
    static func pinDigitsValue(count: Int) -> String {
        L("applock.pin_digits_entered", max(count, 0))
    }
}

/// Speaks progress milestones as `percent` changes: each quarter
/// milestone is announced once, in order, and a drop back (a retry
/// restarting the import) re-arms the lower milestones without
/// announcing the drop itself.
private struct GateProgressAnnouncementModifier: ViewModifier {
    let percent: Int
    @State private var lastAnnouncedMilestone = 0

    func body(content: Content) -> some View {
        content
            .onChange(of: percent) { _, newValue in
                let milestone = GateAccessibility.progressMilestone(for: newValue)
                if milestone < lastAnnouncedMilestone {
                    lastAnnouncedMilestone = milestone
                } else if milestone > lastAnnouncedMilestone {
                    lastAnnouncedMilestone = milestone
                    GateAccessibility.announceProgress(percent: milestone)
                }
            }
    }
}

extension View {
    /// The gate flame mark on its own is decoration: hide it from
    /// VoiceOver. Use on the flame glyph in SplashView,
    /// PlaylistGateView's header / import lockups and AppLockView,
    /// where a neighbouring title or wordmark already names the app.
    func gateDecorativeFlameMark() -> some View {
        accessibilityHidden(true)
    }

    /// A flame + wordmark lockup as ONE VoiceOver element labelled
    /// with the app name. Apply to the lockup group ONLY (flame +
    /// wordmark) — never to a container that also holds a tagline
    /// or other text VoiceOver should still reach separately.
    func gateBrandLockup() -> some View {
        accessibilityElement(children: .combine)
            .accessibilityLabel(L("splash.accessibility_label"))
    }

    /// Announce the 25 / 50 / 75 / 100 milestones of a real,
    /// already-rendered progress percent (see
    /// GateProgressAnnouncementModifier). Adopt on PlaylistGateView's
    /// import loading state (its `overallPercent`) and on
    /// AddPlaylistProgressView's overall progress.
    func gateProgressAnnouncements(percent: Int) -> some View {
        modifier(GateProgressAnnouncementModifier(percent: percent))
    }
}
