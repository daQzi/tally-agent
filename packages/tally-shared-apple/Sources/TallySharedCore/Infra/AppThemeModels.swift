import Foundation

public enum AppAppearanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("theme.system", default: "跟随系统")
        case .light: return L10n.tr("theme.light", default: "浅色")
        case .dark: return L10n.tr("theme.dark", default: "深色")
        }
    }
}

public enum AppLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en
    case zhHant = "zh-Hant"
    case ja
    case ko
    case de
    case es
    case fr
    case ptBR = "pt-BR"
    case ru

    public var id: String { rawValue }

    public var lprojCode: String? {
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

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("lang.system", default: "跟随系统")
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

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "system"
        self = AppLanguage(rawValue: raw) ?? .system
    }
}

public enum LaunchIntroStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case optical
    case matrix

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .optical: return "点亮 Tally"
        case .matrix: return "点亮 Tally · 点阵背景"
        }
    }
}

public enum DockPresenceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case alwaysInDock
    case dockWhenWindowOpen
    case menuBarOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .alwaysInDock:
            return L10n.tr("dock.mode.always", default: "常驻程序坞（Dock）+ 菜单栏托管")
        case .dockWhenWindowOpen:
            return L10n.tr("dock.mode.window_open", default: "打开窗口时显示程序坞，关闭后仅菜单栏托管")
        case .menuBarOnly:
            return L10n.tr("dock.mode.menubar_only", default: "仅顶部菜单栏常驻（隐藏程序坞图标）")
        }
    }

    public var summary: String {
        switch self {
        case .alwaysInDock:
            return "程序坞和顶部菜单栏同时常驻；关闭所有窗口后不退出，持续在顶部菜单栏托管运行。"
        case .dockWhenWindowOpen:
            return "打开设置或主控台窗口时显示在程序坞（支持 ⌘Tab），关闭全部窗口后自动退回顶部菜单栏托管。"
        case .menuBarOnly:
            return "纯顶部菜单栏托管模式，不在程序坞占位。"
        }
    }
}

public enum VisualThemePreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case cloudAzure
    case graphiteIvory
    case warmPaper
    case emeraldSlate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cloudAzure:
            return L10n.tr("theme.preset.cloud_azure", default: "Brushed Reel")
        case .graphiteIvory:
            return L10n.tr("theme.preset.graphite_ivory", default: "曜石钛金")
        case .warmPaper:
            return L10n.tr("theme.preset.warm_paper", default: "暖陶纸感")
        case .emeraldSlate:
            return L10n.tr("theme.preset.emerald_slate", default: "松石暗翠")
        }
    }

    public var subtitle: String {
        switch self {
        case .cloudAzure:
            return L10n.tr("theme.preset.cloud_azure.sub", default: "拉丝铝面板、黑色读数区和一盏红色哨灯")
        case .graphiteIvory:
            return L10n.tr("theme.preset.graphite_ivory.sub", default: "陶瓷白主页与曜石黑磨砂，克制精密")
        case .warmPaper:
            return L10n.tr("theme.preset.warm_paper.sub", default: "温润米纸与陶土赤褐，久看不累")
        case .emeraldSlate:
            return L10n.tr("theme.preset.emerald_slate.sub", default: "矿物冷灰与深松翠绿，专注秩序")
        }
    }

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        let raw = (try? single.decode(String.self)) ?? ""
        switch raw {
        case "cloudAzure", "cupertinoMist":
            self = .cloudAzure
        case "graphiteIvory", "appleGraphite", "nebulaPrism":
            self = .graphiteIvory
        case "warmPaper", "editorialPaper", "sunsetAmber", "sakuraMist":
            self = .warmPaper
        case "emeraldSlate", "alpineJade", "auroraMint":
            self = .emeraldSlate
        default:
            self = .cloudAzure
        }
    }
}
