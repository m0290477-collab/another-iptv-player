import Foundation
import Combine
import SwiftUI

/// Localization manager with runtime language switching.
/// Default = device language (when no setting exists). The user's choice is stored in UserDefaults.
@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    /// Supported languages — exactly the app's on-disk
    /// `Localization/*.lproj` bundles (build 96, cross-cutting
    /// F22: the stale predecessor-app provenance that stood here
    /// is gone; the debug assertion in `init` ties this list to
    /// the bundles actually shipped).
    nonisolated static let supportedLanguages: [AppLanguage] = [
        .init(code: "system", nativeName: "System", englishName: "System"),
        .init(code: "en", nativeName: "English", englishName: "English"),
        .init(code: "tr", nativeName: "Türkçe", englishName: "Turkish"),
        .init(code: "ar", nativeName: "العربية", englishName: "Arabic"),
        .init(code: "de", nativeName: "Deutsch", englishName: "German"),
        .init(code: "es", nativeName: "Español", englishName: "Spanish"),
        .init(code: "fr", nativeName: "Français", englishName: "French"),
        .init(code: "hi", nativeName: "हिन्दी", englishName: "Hindi"),
        .init(code: "pt", nativeName: "Português", englishName: "Portuguese"),
        .init(code: "ru", nativeName: "Русский", englishName: "Russian"),
        .init(code: "zh", nativeName: "中文", englishName: "Chinese"),
    ]

    /// UserDefaults key — the value is "system" or a two-letter
    /// ISO 639-1 code from `supportedLanguages`.
    private let storageKey = "app.selected_language"

    /// The user's choice. @Published so all views re-render when it changes.
    @Published var selectedLanguage: String {
        didSet {
            UserDefaults.standard.set(selectedLanguage, forKey: storageKey)
        }
    }

    private init() {
        self.selectedLanguage = UserDefaults.standard.string(forKey: storageKey) ?? "system"
        #if DEBUG
        // Build 96 (cross-cutting F22): the language list and the
        // on-disk .lproj bundles must stay in sync — a bundle
        // added without a list entry (or vice versa) otherwise
        // fails SILENTLY to English through the bundle fallback
        // above. "Base" is the one legitimate on-disk extra.
        let diskCodes = Set(Bundle.main.paths(forResourcesOfType: "lproj").map {
            (($0 as NSString).lastPathComponent as NSString).deletingPathExtension
        })
        let listedCodes = Set(Self.supportedLanguages.map(\.code)).subtracting(["system"])
        assert(listedCodes.isSubset(of: diskCodes),
               "LocalizationManager: listed languages missing on-disk .lproj bundles: \(listedCodes.subtracting(diskCodes))")
        assert(diskCodes.subtracting(listedCodes).isSubset(of: ["Base"]),
               "LocalizationManager: on-disk .lproj bundles missing from supportedLanguages: \(diskCodes.subtracting(listedCodes))")
        #endif
    }

    /// The actively used language code — "system" resolves to the device language.
    var effectiveLanguageCode: String {
        if selectedLanguage == "system" {
            return Self.systemLanguageCode()
        }
        return selectedLanguage
    }

    /// The .lproj bundle for the selected language; falls back to English, then main.
    var bundle: Bundle {
        if let b = Self.cachedBundle(for: effectiveLanguageCode) {
            return b
        }
        if let fallback = Self.cachedBundle(for: "en") {
            return fallback
        }
        return .main
    }

    // MARK: - Build 95 (speed-launch): .lproj bundle cache
    //
    // Every L() call (1,800+ call sites; dozens fire while the root
    // hierarchy builds at launch) used to pay a
    // `Bundle.main.path(forResource:)` filesystem lookup PLUS a
    // fresh `Bundle(path:)` allocation — once for the selected
    // language and again for the English fallback on a miss. The
    // .lproj bundles on disk never change during a process run, so
    // each code's result (hit AND miss) is now resolved once and
    // cached. The lock guards the cache: L() is `nonisolated` and
    // is called from arbitrary threads.
    // `nonisolated(unsafe)`: the cache is reached from the
    // nonisolated L() path; all access is serialized by the lock.
    nonisolated private static let bundleCacheLock = NSLock()
    nonisolated(unsafe) private static var bundleCacheHits: [String: Bundle] = [:]
    nonisolated(unsafe) private static var bundleCacheMisses: Set<String> = []

    nonisolated static func cachedBundle(for code: String) -> Bundle? {
        bundleCacheLock.lock()
        if let hit = bundleCacheHits[code] {
            bundleCacheLock.unlock()
            return hit
        }
        if bundleCacheMisses.contains(code) {
            bundleCacheLock.unlock()
            return nil
        }
        bundleCacheLock.unlock()

        let resolved: Bundle?
        if let path = Bundle.main.path(forResource: code, ofType: "lproj") {
            resolved = Bundle(path: path)
        } else {
            resolved = nil
        }

        bundleCacheLock.lock()
        if let resolved {
            bundleCacheHits[code] = resolved
        } else {
            bundleCacheMisses.insert(code)
        }
        bundleCacheLock.unlock()
        return resolved
    }

    /// Returns the string for the given key in the current language. If it is missing in the selected language, falls back to English, and if that is missing too,
    /// to the main bundle, and as a last resort to the key itself (for debugging).
    func string(for key: String) -> String {
        Self.resolveLocalizedString(for: key)
    }

    /// Actor-independent lookup — safe to call from nonisolated contexts such as LocalizedError.
    /// The selected language is read from UserDefaults (the `selectedLanguage` @Published value is already written to UserDefaults).
    nonisolated static func resolveLocalizedString(for key: String) -> String {
        let sentinel = "\u{1e}__missing__\u{1e}"
        let stored = UserDefaults.standard.string(forKey: "app.selected_language") ?? "system"
        let effective = stored == "system" ? systemLanguageCode() : stored

        if let bundle = cachedBundle(for: effective) {
            let primary = bundle.localizedString(forKey: key, value: sentinel, table: nil)
            if primary != sentinel { return primary }
        }

        // If the key is missing in the selected language, fall back to English.
        if effective != "en", let en = cachedBundle(for: "en") {
            let enValue = en.localizedString(forKey: key, value: sentinel, table: nil)
            if enValue != sentinel { return enValue }
        }

        return key
    }

    // MARK: - System detection

    /// Build 95 (speed-launch): the resolved system language is
    /// computed ONCE per process (a static let: lazy + thread-safe).
    /// Previously every L() call with the "system" setting rebuilt
    /// the supported-code Set and re-walked `Locale.preferredLanguages`
    /// with a `Locale(identifier:)` construction per entry. The
    /// preferred-language list cannot change under a running app
    /// (iOS relaunches apps on a system-language change), so the
    /// cached value is the value every call used to recompute.
    nonisolated private static let cachedSystemLanguageCode: String = computeSystemLanguageCode()

    nonisolated private static func systemLanguageCode() -> String {
        cachedSystemLanguageCode
    }

    nonisolated private static func computeSystemLanguageCode() -> String {
        // Preferred languages in order; find the first supported match.
        let supportedCodes = Set(supportedLanguages.map { $0.code }).subtracting(["system"])
        for lang in Locale.preferredLanguages {
            let base = Locale(identifier: lang).language.languageCode?.identifier ?? lang
            if supportedCodes.contains(base) {
                return base
            }
        }
        return "en"
    }
}

struct AppLanguage: Identifiable, Equatable {
    var id: String { code }
    let code: String
    let nativeName: String
    let englishName: String
}

/// Global helper — used in all views: e.g. `L("settings.title")`.
/// When the language changes, LocalizationManager publishes, the view re-renders, and L() picks up the new value.
/// `nonisolated` — can also be called from actor-independent contexts such as LocalizedError.
nonisolated func L(_ key: String) -> String {
    LocalizationManager.resolveLocalizedString(for: key)
}

/// Parametreli format helper: `L("episode_count", 10)` → `"10 episodes"`.
/// Uses `String.localizedStringWithFormat` so the plural rules in Localizable.stringsdict
/// (one/few/many/other) are applied — plain `String(format:)` ignores them
/// and produces wrong text such as "1 Days".
nonisolated func L(_ key: String, _ args: CVarArg...) -> String {
    let format = LocalizationManager.resolveLocalizedString(for: key)
    return withVaList(args) { NSString(format: format, locale: AppTheme.appLocale, arguments: $0) as String }
}
