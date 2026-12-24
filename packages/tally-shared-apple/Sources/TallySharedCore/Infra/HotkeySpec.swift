import Foundation

public enum HotkeyAction: String, CaseIterable, Codable, Sendable, Identifiable {
    case pinPicker
    case gridAlign
    case toggleVisibility
    case toggleStealth
    case toggleEdgeDock
    case toggleListenHUD
    case toggleClothesline

    public var id: String { rawValue }

    public var carbonSignature: UInt32 {
        0x464C4E53 // 'FLNS'
    }

    public var carbonHotKeyID: UInt32 {
        switch self {
        case .pinPicker: return 1
        case .gridAlign: return 2
        case .toggleVisibility: return 3
        case .toggleStealth: return 4
        case .toggleEdgeDock: return 5
        case .toggleListenHUD: return 6
        case .toggleClothesline: return 7
        }
    }

    /// Tally Agent's user-facing global shortcuts.
    public static var agentShortcutCases: [HotkeyAction] {
        [.pinPicker, .toggleVisibility, .toggleStealth]
    }

    /// Tally Meeting's streamlined user-facing global shortcuts.
    public static var meetingShortcutCases: [HotkeyAction] {
        [.toggleListenHUD, .toggleClothesline, .toggleStealth]
    }

    /// Kept for source compatibility with older call sites; Meeting keeps the legacy set.
    public static var activeShortcutCases: [HotkeyAction] {
        meetingShortcutCases
    }

    public var displayTitle: String {
        switch self {
        case .pinPicker:
            return "打开 Tally 伴侣"
        case .gridAlign:
            return "保留项"
        case .toggleVisibility:
            return "显示 / 隐藏悬浮胶囊"
        case .toggleStealth:
            return "切换共享屏幕隐身"
        case .toggleEdgeDock:
            return "保留项"
        case .toggleListenHUD:
            return "一键开启 / 展开会议总结"
        case .toggleClothesline:
            return "一键开启实时解答（隐身提词）"
        }
    }
}

public struct HotkeyBinding: Codable, Sendable, Equatable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    public var isEnabled: Bool

    public init(keyCode: UInt32, carbonModifiers: UInt32, isEnabled: Bool = true) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.isEnabled = isEnabled
    }

    /// Carbon HIToolbox modifier bitmasks matching `<HIToolbox/Events.h>`.
    public enum CarbonModifier {
        public static let command: UInt32 = 0x0100
        public static let shift: UInt32 = 0x0200
        public static let option: UInt32 = 0x0800
        public static let control: UInt32 = 0x1000
        public static let controlOption: UInt32 = control | option
    }

    /// True if Option is the ONLY modifier (produces `π / © / ˙ / ß / å` dead/special chars on macOS).
    public var isSingleOptionOnly: Bool {
        let mask = carbonModifiers & (
            CarbonModifier.command |
            CarbonModifier.shift |
            CarbonModifier.option |
            CarbonModifier.control
        )
        return mask == CarbonModifier.option
    }

    public var displayString: String {
        guard isEnabled else { return "Disabled" }
        var prefix = ""
        if (carbonModifiers & CarbonModifier.control) != 0 { prefix += "⌃" }
        if (carbonModifiers & CarbonModifier.option) != 0 { prefix += "⌥" }
        if (carbonModifiers & CarbonModifier.shift) != 0 { prefix += "⇧" }
        if (carbonModifiers & CarbonModifier.command) != 0 { prefix += "⌘" }
        return prefix + HotkeySpec.keyLabel(for: keyCode)
    }
}

public enum HotkeyConflictStatus: Sendable, Equatable {
    case ok
    case disabled
    case duplicateInternal(HotkeyAction)
    case systemOccupied
    case singleOptionUnsafe

    public var isHealthy: Bool {
        self == .ok || self == .disabled
    }
}

public enum HotkeySpec {
    public static let defaultBindings: [HotkeyAction: HotkeyBinding] = [
        .pinPicker: HotkeyBinding(keyCode: 35, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption),       // ⌃⌥P
        .gridAlign: HotkeyBinding(keyCode: 5, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption),        // ⌃⌥G
        .toggleVisibility: HotkeyBinding(keyCode: 4, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption), // ⌃⌥H
        .toggleStealth: HotkeyBinding(keyCode: 1, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption),    // ⌃⌥S
        .toggleEdgeDock: HotkeyBinding(keyCode: 2, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption),   // ⌃⌥D
        .toggleListenHUD: HotkeyBinding(keyCode: 37, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption), // ⌃⌥L
        .toggleClothesline: HotkeyBinding(keyCode: 15, carbonModifiers: HotkeyBinding.CarbonModifier.controlOption) // ⌃⌥R
    ]

    public static func defaultSerializedBindings() -> [String: HotkeyBinding] {
        Dictionary(uniqueKeysWithValues: defaultBindings.map { ($0.key.rawValue, $0.value) })
    }

    public static func deserializeBindings(_ dict: [String: HotkeyBinding]) -> [HotkeyAction: HotkeyBinding] {
        var resolved = defaultBindings
        for (rawKey, binding) in dict {
            if let action = HotkeyAction(rawValue: rawKey) {
                resolved[action] = binding
            }
        }
        return resolved
    }

    public static func serializeBindings(_ dict: [HotkeyAction: HotkeyBinding]) -> [String: HotkeyBinding] {
        Dictionary(uniqueKeysWithValues: dict.map { ($0.key.rawValue, $0.value) })
    }

    /// Validates internal duplicates, single-Option hazards, and external Carbon registration failures.
    public static func validate(
        bindings: [HotkeyAction: HotkeyBinding],
        systemOccupiedActions: Set<HotkeyAction> = []
    ) -> [HotkeyAction: HotkeyConflictStatus] {
        var result: [HotkeyAction: HotkeyConflictStatus] = [:]
        for action in HotkeyAction.allCases {
            guard let binding = bindings[action], binding.isEnabled else {
                result[action] = .disabled
                continue
            }
            if binding.isSingleOptionOnly {
                result[action] = .singleOptionUnsafe
                continue
            }
            if let duplicate = HotkeyAction.allCases.first(where: { other in
                other != action &&
                bindings[other]?.isEnabled == true &&
                bindings[other]?.keyCode == binding.keyCode &&
                bindings[other]?.carbonModifiers == binding.carbonModifiers
            }) {
                result[action] = .duplicateInternal(duplicate)
                continue
            }
            if systemOccupiedActions.contains(action) {
                result[action] = .systemOccupied
                continue
            }
            result[action] = .ok
        }
        return result
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        keyLabels[keyCode] ?? "#\(keyCode)"
    }

    private static let keyLabels: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩",
        37: "L", 38: "J", 40: "K", 45: "N", 46: "M", 49: "Space", 53: "Esc"
    ]
}
