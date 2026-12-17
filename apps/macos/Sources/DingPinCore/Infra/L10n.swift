import Foundation

/// Thread-safe localization helper supporting System default + manual 5-language override,
/// with explicit English fallback so headless unit tests never surface raw localization keys.
public enum L10n {
    private final class LanguageState: @unchecked Sendable {
        private let lock = NSLock()
        private var language: AppLanguage = .system

        func set(_ newValue: AppLanguage) {
            lock.lock()
            language = newValue
            lock.unlock()
        }

        func get() -> AppLanguage {
            lock.lock()
            let val = language
            lock.unlock()
            return val
        }
    }

    private static let state = LanguageState()

    public static func setOverrideLanguage(_ language: AppLanguage) {
        state.set(language)
    }

    public static func currentLanguage() -> AppLanguage {
        state.get()
    }

    private static func activeBundle() -> Bundle {
        let lang = currentLanguage()
        guard let code = lang.lprojCode else {
            return Bundle.main
        }
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let sub = Bundle(path: path) {
            return sub
        }
        return Bundle.main
    }

    public static func tr(_ key: String, default fallback: String) -> String {
        let bundle = activeBundle()
        let localized = bundle.localizedString(forKey: key, value: "__MISSING__", table: nil)
        if localized == "__MISSING__" || localized == key {
            return fallback
        }
        return localized
    }

    public static func format(_ key: String, default fallback: String, _ args: CVarArg...) -> String {
        let template = tr(key, default: fallback)
        return String(format: template, arguments: args)
    }
}
