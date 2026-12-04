import Foundation

/// Build 95 (speed — Live TV): a tiny thread-safe read-through
/// cache for the small UserDefaults-backed preference lists the
/// channel stores serve (hidden category/channel ids, saved
/// category/channel orders, pins, audio-only choices).
///
/// Why: those lists used to be re-read from UserDefaults and
/// re-materialized (array copy + Set build) on EVERY call, and
/// the callers sit on the hottest Live TV paths — the Live tab's
/// recompute token is rebuilt on every body pass, the recompute
/// snapshot reads the saved channel order once per category
/// bucket (~100 buckets), and every channel tile asks the pin
/// and audio-only stores for its badge state on every body
/// evaluation. The values are tiny and change rarely; the reads
/// were not.
///
/// Correctness contract — a cached value can never go stale:
/// - The owning store updates/removes the entry inside the same
///   mutation that writes UserDefaults, so its own writes are
///   visible to the very next read, exactly as before.
/// - ANY other defaults write drops the whole cache: a backup
///   restore (`BackupService.applyCustomization` writes defaults
///   directly, with no store call), an iCloud KVS apply
///   (`ICloudSyncService` writes defaults directly), or an
///   `@AppStorage` write in Settings. The next read then
///   re-reads UserDefaults, exactly as the uncached code did.
/// The cache therefore only ever serves values the store itself
/// read or wrote since the last external defaults change.
final class DefaultsReadCache<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Value] = [:]
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            // Posted on the writing thread; the lock makes the
            // clear safe from any of them.
            self?.removeAll()
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func value(forKey key: String) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    func set(_ value: Value, forKey key: String) {
        lock.lock()
        values[key] = value
        lock.unlock()
    }

    func removeValue(forKey key: String) {
        lock.lock()
        values[key] = nil
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        values.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}
