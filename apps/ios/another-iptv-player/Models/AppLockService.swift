import Combine
import CryptoKit
import Foundation
import LocalAuthentication
import Security
import UIKit

/// Build 61 (B15, W1): the optional app-open lock.
///
/// When the user turns it on (Settings ▸ Parental ▸ App Lock), the
/// app renders NOTHING but the lock screen at cold start and on
/// every return from the background, until the user unlocks with
/// either:
///   1. LocalAuthentication's `.deviceOwnerAuthentication` policy —
///      biometrics when available, with the DEVICE PASSCODE always
///      offered as the fallback inside the same system prompt, or
///   2. an app PIN the user sets. Only a salted SHA-256 hash of the
///      PIN is stored, in a device-only Keychain item (never
///      plaintext, never UserDefaults, never synchronizable, never
///      part of iCloud sync or backups).
///
/// The user can NEVER be permanently locked out:
///   - the device-passcode path is always offered alongside the PIN;
///   - if at lock time NO unlock method exists at all (the device
///     has no passcode set and no app PIN is stored), the lock
///     disables itself instead of trapping the user (see
///     `engageLock()`).
///
/// There is ONE PIN in the app: the `PINStore` PIN (which also
/// locks categories and settings inside the app), and the lock
/// screen verifies against `PINStore`. A PIN stored by the
/// pre-build-95 separate app-lock store (this service's own
/// Keychain item) is a legacy PIN: `verifyPIN` still accepts it
/// once and, on that successful entry, migrates it into
/// `PINStore` and deletes the legacy item, so existing legacy-PIN
/// users keep unlocking with the same PIN and land on the
/// unified store.
///
/// Triggers: cold start (the initial `isLocked` value) and return
/// from the background. Locking is driven by the background
/// notifications, NOT by resign-active, so the LocalAuthentication
/// prompt itself (which resigns active) can never re-lock the app
/// mid-unlock. Build 96 (Settings #17): the relock delay is the
/// user's choice (Settings ▸ Parental & Locks — Immediately /
/// 1 minute / 5 minutes, `applock.relockDelaySeconds`, default
/// Immediately). With a delay, backgrounding only records the
/// time; the lock engages on return once the delay has elapsed,
/// so a quick app-switch to check a provider message no longer
/// punishes the user with a full unlock.
@MainActor
final class AppLockService: ObservableObject {
    static let shared = AppLockService()

    /// UserDefaults flag for the Settings toggle. Deliberately NOT
    /// in `ICloudSyncService`'s KVS whitelist and NOT in the backup
    /// preference keys: lock state never leaves this device.
    static let enabledKey = "applock.enabled"

    /// Build 96 (Settings #17): the relock delay in seconds
    /// (0 = immediately, the historical behaviour). Like the
    /// enabled flag it never syncs and is never backed up
    /// beyond the plain preference lists.
    static let relockDelayKey = "applock.relockDelaySeconds"

    static var relockDelay: TimeInterval {
        TimeInterval(UserDefaults.standard.integer(forKey: relockDelayKey))
    }

    @Published private(set) var isLocked: Bool = false

    /// When the app last entered the background with the lock
    /// enabled and a delay chosen — the grace window is measured
    /// from here on the next foreground.
    private var backgroundedAt: Date?

    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    private init() {
        // Cold start: locked from the very first frame when enabled
        // (ContentView renders only the lock screen while locked).
        engageLock()
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.noteBackgrounded() }
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            // Covers any path that missed the background
            // notification; a no-op when already locked/unlocked
            // in this foreground session.
            Task { @MainActor in self?.engageLockIfBackgrounded() }
        }
    }

    /// True between a backgrounding and the next successful unlock.
    private var needsUnlockOnForeground = false

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    // MARK: - Lock engagement

    /// Locks now if the lock is enabled and at least one unlock
    /// method exists. The no-method case fails OPEN (lock disabled)
    /// rather than trapping the user — see the type documentation.
    func engageLock() {
        guard Self.isEnabled else {
            isLocked = false
            needsUnlockOnForeground = false
            return
        }
        if Self.hasPIN || canUseDeviceOwnerAuthentication() {
            isLocked = true
            needsUnlockOnForeground = true
        } else {
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            isLocked = false
            needsUnlockOnForeground = false
            Log.error("AppLock", "No unlock method available (no device passcode, no app PIN) — app lock disabled itself rather than locking the user out")
        }
    }

    /// Build 96 (Settings #17): a backgrounding with no delay
    /// locks immediately (the historical behaviour); with a
    /// delay it only starts the grace window — the lock engages
    /// on return, in `engageLockIfBackgrounded`, once the delay
    /// has elapsed.
    private func noteBackgrounded() {
        guard Self.isEnabled, !isLocked else { return }
        backgroundedAt = Date()
        if Self.relockDelay <= 0 {
            engageLock()
        }
    }

    private func engageLockIfBackgrounded() {
        if needsUnlockOnForeground {
            engageLock()
            return
        }
        // Build 96 (Settings #17): the grace-window path — the
        // app backgrounded with a delay chosen and hasn't locked
        // yet. Lock now only if the window has elapsed; a return
        // inside the window resolves the backgrounding unlocked.
        guard let backgroundedAt else { return }
        self.backgroundedAt = nil
        if Date().timeIntervalSince(backgroundedAt) >= Self.relockDelay {
            engageLock()
        }
    }

    func unlock() {
        isLocked = false
        needsUnlockOnForeground = false
        backgroundedAt = nil
    }

    // MARK: - Device-owner authentication (biometrics + passcode)

    /// Whether the `.deviceOwnerAuthentication` policy can run at
    /// all on this device (biometrics enrolled OR a device passcode
    /// set). When this is false and no app PIN exists, the lock must
    /// not engage.
    func canUseDeviceOwnerAuthentication() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// The biometry this device would use, for the unlock button's
    /// label. `.none` means passcode-only.
    var biometryType: LABiometryType {
        let context = LAContext()
        var error: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        return context.biometryType
    }

    /// Runs the system prompt. The policy is
    /// `.deviceOwnerAuthentication` (never biometrics-only), so the
    /// device passcode fallback is always reachable from the same
    /// prompt — that is what makes permanent lockout impossible for
    /// a user with a device passcode.
    func authenticateWithDeviceOwner(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return false
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    // MARK: - App PIN (one PIN: PINStore, with legacy migration)
    //
    // The runtime PIN is the unified `PINStore` PIN. The Keychain
    // item below is the LEGACY pre-build-95 app-lock PIN store
    // (salted SHA-256 hash, Keychain only): it is no longer set
    // from Settings, `verifyPIN` migrates a correct legacy entry
    // into `PINStore` and deletes the legacy item, and
    // `verifyLegacyPIN` / `hasLegacyPIN` / `clearPIN` remain so
    // the Settings legacy-removal flow and account deletion can
    // still manage a legacy item that has not migrated yet.

    private static let keychainService = "com.irqus.superx.app-lock"
    private static let keychainAccount = "pin-hash"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
    }

    /// Existence only: a legacy (pre-build-95) app-lock PIN is
    /// still stored in this service's own Keychain item.
    static var hasLegacyPIN: Bool {
        var query = baseQuery
        query[kSecReturnData as String] = false
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// A PIN the lock screen can verify exists: the unified
    /// `PINStore` PIN, or a legacy PIN not yet migrated.
    static var hasPIN: Bool { PINStore.hasPIN || hasLegacyPIN }

    /// Stored payload: "v1$<base64 salt>$<base64 SHA-256(salt‖PIN)>".
    private static func storedPayload() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let payload = String(data: data, encoding: .utf8) else { return nil }
        return payload
    }

    private static func hash(pin: String, salt: Data) -> Data {
        var data = salt
        data.append(Data(pin.utf8))
        return Data(SHA256.hash(data: data))
    }

    /// Verifies against the LEGACY payload only, with NO
    /// migration. Used by the Settings "Remove legacy PIN" flow,
    /// which must check the legacy PIN without moving it into
    /// `PINStore` (see `AppPINEntrySheet`).
    static func verifyLegacyPIN(_ candidate: String) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let payload = storedPayload() else { return false }
        let parts = payload.split(separator: "$", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "v1",
              let salt = Data(base64Encoded: String(parts[1])),
              let expected = Data(base64Encoded: String(parts[2])) else { return false }
        return hash(pin: trimmed, salt: salt) == expected
    }

    /// The runtime verification path (the lock screen). Verifies
    /// the unified `PINStore` PIN first; a correct LEGACY PIN is
    /// also accepted, exactly once through the legacy path. What
    /// happens to the legacy item on acceptance depends on
    /// whether a unified PIN already exists:
    /// - No unified PIN: the legacy PIN is migrated — stored in
    ///   `PINStore` and, only if that store succeeds, the legacy
    ///   item is deleted — mirroring `PINStore.verify`'s own
    ///   legacy-payload handling.
    /// - Unified PIN exists: it is authoritative and is NEVER
    ///   overwritten by the legacy PIN; the legacy item is simply
    ///   retired (deleted) and the unified PIN stands.
    /// PIN values are never logged.
    static func verifyPIN(_ candidate: String) -> Bool {
        if PINStore.verify(candidate) { return true }
        guard verifyLegacyPIN(candidate) else { return false }
        if PINStore.hasPIN {
            clearPIN()
        } else {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if PINStore.setPIN(trimmed) {
                clearPIN()
            }
        }
        return true
    }

    /// Deletes the LEGACY item only (not the `PINStore` PIN).
    /// Used by account deletion, the Settings legacy-removal
    /// flow, and the `verifyPIN` migration above.
    static func clearPIN() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}
