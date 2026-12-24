import Foundation
import Observation

public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"
    case zhHant = "zh-Hant"
    case ja = "ja"
    case ko = "ko"
    case de = "de"
    case es = "es"
    case fr = "fr"
    case ptBR = "pt-BR"
    case ru = "ru"

    public var id: String { rawValue }

    public var bundleFolderCode: String? {
        switch self {
        case .system: return nil
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        case .zhHant: return "zh-Hant"
        case .ja: return "ja"
        case .ko: return "ko"
        case .de: return "de"
        case .es: return "es"
        case .fr: return "fr"
        case .ptBR: return "pt-BR"
        case .ru: return "ru"
        }
    }

    @MainActor
    public var fixedDisplayName: String {
        switch self {
        case .system: return L10nStore.shared.t("lang.system")
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .fr: return "Français"
        case .ptBR: return "Português (Brasil)"
        case .ru: return "Русский"
        }
    }
}

/// Live 10-language localization engine backed by `.lproj/Localizable.strings`
/// generated from `shared/i18n`, defaulting to System Language.
@MainActor
@Observable
public final class L10nStore {
    public static let shared = L10nStore()

    private static let prefKey = "dingpin.app_language"

    public private(set) var language: AppLanguage
    public private(set) var revision: Int = 0
    private var activeBundle: Bundle

    private init() {
        let savedRaw = UserDefaults.standard.string(forKey: Self.prefKey)
        let initial = AppLanguage(rawValue: savedRaw ?? "") ?? .system
        self.language = initial
        self.activeBundle = Self.resolveBundle(for: initial)
    }

    public func setLanguage(_ newLanguage: AppLanguage) {
        guard language != newLanguage else { return }
        language = newLanguage
        UserDefaults.standard.set(newLanguage.rawValue, forKey: Self.prefKey)
        activeBundle = Self.resolveBundle(for: newLanguage)
        revision &+= 1
    }

    public func t(_ key: String, default fallback: String? = nil) -> String {
        _ = revision
        let resolved = activeBundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
        if resolved != "__MISSING__" && !resolved.isEmpty {
            return resolved
        }
        if activeBundle != Bundle.main,
           let mainPath = Bundle.main.path(forResource: "en", ofType: "lproj"),
           let enBundle = Bundle(path: mainPath) {
            let enVal = enBundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
            if enVal != "__MISSING__" && !enVal.isEmpty {
                return enVal
            }
        }
        return fallback ?? Self.minimalFallback[key] ?? key
    }

    public func f(_ key: String, default fallback: String? = nil, _ args: CVarArg...) -> String {
        let template = t(key, default: fallback)
        return String(format: template, locale: effectiveLocale, arguments: args)
    }

    public var effectiveLocaleCode: String {
        switch language {
        case .system:
            return Self.resolveSystemLocaleCode()
        default:
            return language.rawValue
        }
    }

    public var effectiveLocale: Locale {
        Locale(identifier: effectiveLocaleCode)
    }

    private static func resolveSystemLocaleCode() -> String {
        let preferred = Locale.preferredLanguages.first ?? Locale.current.identifier
        let lower = preferred.lowercased()
        if lower.hasPrefix("zh") {
            if lower.contains("hant") || lower.contains("tw") || lower.contains("hk") || lower.contains("mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        if lower.hasPrefix("ja") { return "ja" }
        if lower.hasPrefix("ko") { return "ko" }
        if lower.hasPrefix("de") { return "de" }
        if lower.hasPrefix("es") { return "es" }
        if lower.hasPrefix("fr") { return "fr" }
        if lower.hasPrefix("pt") { return "pt-BR" }
        if lower.hasPrefix("ru") { return "ru" }
        return "en"
    }

    private static func resolveBundle(for language: AppLanguage) -> Bundle {
        let targetCode = language.bundleFolderCode ?? resolveSystemLocaleCode()
        if let path = Bundle.main.path(forResource: targetCode, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        if let enPath = Bundle.main.path(forResource: "en", ofType: "lproj"),
           let enBundle = Bundle(path: enPath) {
            return enBundle
        }
        return .main
    }

    private static let minimalFallback: [String: String] = [
        "app.name": "Tally",
        "lang.system": "Follow System",
        "mode.direct_touch": "Direct Touch",
        "mode.trackpad": "Trackpad",
        "fit.short": "Fit",
        "fill.short": "Fill",
        "quality.auto": "Auto",
        "vm.connecting_generic": "Connecting..."
    ]
}
