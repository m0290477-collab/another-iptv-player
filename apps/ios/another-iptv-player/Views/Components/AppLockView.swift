import LocalAuthentication
import SwiftUI

/// Build 61 (B15, W1): the app-open lock screen.
///
/// Rendered by `ContentView` INSTEAD of the whole app (gate,
/// onboarding and dashboards are not in the hierarchy at all while
/// locked — nothing renders behind this screen). Unlock paths, both
/// always offered when available:
///   - the system device-owner prompt (Face ID / Touch ID with the
///     device passcode fallback built into the same prompt), and
///   - the app PIN, when the user set one — the ONE PIN, stored
///     by `PINStore` as only a salted hash in the Keychain.
///     `AppLockService.verifyPIN` verifies that PIN and also
///     accepts a pre-build-95 legacy app-lock PIN once,
///     migrating it into `PINStore` on that successful entry.
/// The device-passcode path stays visible even in PIN mode, so a
/// forgotten app PIN can never lock the user out.
struct AppLockView: View {
    @ObservedObject private var lock = AppLockService.shared

    @State private var pin = ""
    @State private var showError = false
    @State private var didAutoPrompt = false
    @State private var isAuthenticating = false

    private var hasPIN: Bool { AppLockService.hasPIN }
    private var canUseDeviceAuth: Bool { lock.canUseDeviceOwnerAuthentication() }

    private var deviceAuthTitle: String {
        switch lock.biometryType {
        case .faceID: return L("applock.unlock_faceid")
        case .touchID: return L("applock.unlock_touchid")
        default: return L("applock.unlock_passcode")
        }
    }

    var body: some View {
        ZStack {
            AppTheme.background.ignoresSafeArea()
            // Build 95 (gate W9): the content sits in a scroll view
            // whose minimum height is the screen's, so it stays
            // centred at ordinary Dynamic Type sizes and SCROLLS
            // instead of clipping / overlapping at accessibility
            // sizes. VoiceOver focus order is the visual order:
            // title, description, device-auth button, PIN field,
            // error, Unlock, note (the flame is decorative — hidden).
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 20) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 44))
                            .foregroundColor(AppTheme.accent)
                            .gateDecorativeFlameMark()
                        Text(L("applock.locked_title"))
                            .font(.title3.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(L("applock.locked_desc"))
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        if canUseDeviceAuth {
                            Button {
                                Task { await runDeviceAuth() }
                            } label: {
                                Text(deviceAuthTitle)
                                    .font(.headline)
                                    .foregroundColor(AppTheme.onAccent)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 320, minHeight: 24)
                                    .padding(.vertical, 12)
                                    .padding(.horizontal, 16)
                                    .background(AppTheme.accent)
                                    .cornerRadius(AppTheme.cornerRadius)
                            }
                            .buttonStyle(.plain)
                            .disabled(isAuthenticating)
                        }

                        if hasPIN {
                            if canUseDeviceAuth {
                                Text(L("applock.pin_or"))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            SecureField(L("applock.pin_enter"), text: $pin)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .multilineTextAlignment(.center)
                                .font(.title3.monospacedDigit())
                                .padding(12)
                                .background(AppTheme.elevated)
                                .cornerRadius(AppTheme.cornerRadius)
                                .frame(maxWidth: 320, minHeight: 48)
                                .accessibilityLabel(L("applock.pin_enter"))
                                .accessibilityValue(GateAccessibility.pinDigitsValue(count: pin.count))
                            if showError {
                                Text(L("applock.pin_wrong"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(AppTheme.statusError)
                            }
                            Button {
                                if AppLockService.verifyPIN(pin) {
                                    pin = ""
                                    showError = false
                                    lock.unlock()
                                } else {
                                    showError = true
                                    pin = ""
                                }
                            } label: {
                                Text(L("applock.unlock"))
                                    .font(.headline)
                                    .foregroundColor(AppTheme.onAccent)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 320, minHeight: 24)
                                    .padding(.vertical, 12)
                                    .padding(.horizontal, 16)
                                    .background(AppTheme.accent)
                                    .cornerRadius(AppTheme.cornerRadius)
                            }
                            .buttonStyle(.plain)
                            .disabled(pin.count < 4)
                            .opacity(pin.count < 4 ? 0.55 : 1)
                        }

                        Text(L("applock.passcode_note"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
        }
        // The error's appearance is the only animation on this
        // screen; Motion.animate collapses it to instant under
        // Reduce Motion / motion-off, and a wrong PIN is also
        // ANNOUNCED (below) — there is no shake, by design.
        .animation(Motion.animate(.easeInOut(duration: 0.2)), value: showError)
        .onChange(of: showError) { _, isShowing in
            if isShowing { GateAccessibility.announce(L("applock.pin_wrong")) }
        }
        .onAppear {
            // One automatic system prompt per lock engagement; if
            // the user cancels it, the buttons above stay available
            // and nothing re-prompts behind their back.
            guard !didAutoPrompt else { return }
            didAutoPrompt = true
            if canUseDeviceAuth {
                Task { await runDeviceAuth() }
            }
        }
    }

    private func runDeviceAuth() async {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        let success = await lock.authenticateWithDeviceOwner(reason: L("applock.locked_desc"))
        isAuthenticating = false
        if success { lock.unlock() }
    }
}

/// Verify-the-LEGACY-app-PIN sheet, backing the Settings
/// "Remove legacy PIN" row (the app-lock counterpart of the
/// parental `PINEntrySheet`). It verifies through
/// `AppLockService.verifyLegacyPIN` ONLY: removal must verify
/// only the legacy PIN and must never migrate it into `PINStore`
/// instead of removing it (which the runtime `verifyPIN` would
/// do on a correct entry).
struct AppPINEntrySheet: View {
    let onSuccess: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var showError = false

    var body: some View {
        // Build 95 (gate W9): same accessibility pass as the lock
        // screen — scrolls at accessibility Dynamic Type sizes
        // instead of clipping, the lock glyph is decorative, the
        // PIN field reports only its digit COUNT to VoiceOver, and
        // a wrong PIN is announced (no shake; the error's fade is
        // Motion-gated, so Reduce Motion makes it instant).
        ScrollView {
            VStack {
                HStack {
                    Button(L("common.cancel")) { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                VStack(spacing: 16) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 30))
                        .foregroundColor(AppTheme.accent)
                        .gateDecorativeFlameMark()
                    Text(L("applock.pin_enter"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    SecureField(L("applock.pin_enter"), text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .multilineTextAlignment(.center)
                        .font(.title3.monospacedDigit())
                        .padding(12)
                        .background(AppTheme.elevated)
                        .cornerRadius(AppTheme.cornerRadius)
                        .frame(maxWidth: 320, minHeight: 48)
                        .accessibilityLabel(L("applock.pin_enter"))
                        .accessibilityValue(GateAccessibility.pinDigitsValue(count: code.count))
                    if showError {
                        Text(L("applock.pin_wrong"))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(AppTheme.statusError)
                    }
                    Button {
                        // Legacy-only verification: see the
                        // type comment — this sheet removes the
                        // legacy PIN, it must not migrate it.
                        if AppLockService.verifyLegacyPIN(code) {
                            dismiss()
                            onSuccess()
                        } else {
                            showError = true
                            code = ""
                        }
                    } label: {
                        Text(L("applock.unlock"))
                            .font(.headline)
                            .foregroundColor(AppTheme.onAccent)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320, minHeight: 24)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 16)
                            .background(AppTheme.accent)
                            .cornerRadius(AppTheme.cornerRadius)
                    }
                    .buttonStyle(.plain)
                    .disabled(code.count < 4)
                    .opacity(code.count < 4 ? 0.55 : 1)
                }
                .padding(24)
            }
            .padding(.top, 16)
            .frame(maxWidth: .infinity)
        }
        .background(AppTheme.background.ignoresSafeArea())
        .animation(Motion.animate(.easeInOut(duration: 0.2)), value: showError)
        .onChange(of: showError) { _, isShowing in
            if isShowing { GateAccessibility.announce(L("applock.pin_wrong")) }
        }
    }
}
