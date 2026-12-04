import Foundation
import Combine

/// Stores the hidden category IDs per playlist + content type in UserDefaults.
/// On write the `@Published` version increments; views using `@ObservedObject` refresh automatically.
@MainActor
final class HiddenCategoryStore: ObservableObject {
    static let shared = HiddenCategoryStore()

    @Published private(set) var version: Int = 0

    /// Build 95 (speed): read-through cache for `hiddenIds` —
    /// the Live tab's recompute token, its shelf snapshot and
    /// the M3U shelf list each rebuilt this Set from UserDefaults
    /// on every body pass. See DefaultsReadCache for the
    /// invalidation contract.
    private let readCache = DefaultsReadCache<Set<String>>()

    private init() {}

    private static func storageKey(playlistId: UUID, type: String) -> String {
        "hidden_categories.\(playlistId.uuidString).\(type)"
    }

    func hiddenIds(playlistId: UUID, type: String) -> Set<String> {
        let key = Self.storageKey(playlistId: playlistId, type: type)
        if let cached = readCache.value(forKey: key) { return cached }
        let arr = UserDefaults.standard.stringArray(forKey: key) ?? []
        let result = Set(arr)
        readCache.set(result, forKey: key)
        return result
    }

    func isHidden(playlistId: UUID, type: String, categoryId: String) -> Bool {
        hiddenIds(playlistId: playlistId, type: type).contains(categoryId)
    }

    func setHidden(_ hide: Bool, playlistId: UUID, type: String, categoryId: String) {
        var current = hiddenIds(playlistId: playlistId, type: type)
        let changed: Bool
        if hide {
            changed = current.insert(categoryId).inserted
        } else {
            changed = current.remove(categoryId) != nil
        }
        guard changed else { return }
        let key = Self.storageKey(playlistId: playlistId, type: type)
        UserDefaults.standard.set(Array(current), forKey: key)
        readCache.set(current, forKey: key)
        version &+= 1
    }

    func toggle(playlistId: UUID, type: String, categoryId: String) {
        let isCurrentlyHidden = isHidden(playlistId: playlistId, type: type, categoryId: categoryId)
        setHidden(!isCurrentlyHidden, playlistId: playlistId, type: type, categoryId: categoryId)
    }

    /// Called when a playlist is deleted — removes all hidden-category records for this playlist.
    func removeAll(playlistId: UUID) {
        var changed = false
        for type in ["live", "vod", "series", "m3u"] {
            let key = Self.storageKey(playlistId: playlistId, type: type)
            readCache.removeValue(forKey: key)
            if UserDefaults.standard.object(forKey: key) != nil {
                UserDefaults.standard.removeObject(forKey: key)
                changed = true
            }
        }
        if changed { version &+= 1 }
    }
}
