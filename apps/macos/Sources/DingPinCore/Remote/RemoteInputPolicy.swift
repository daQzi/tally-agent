import Foundation

/// Pure Foundation helper that sanitizes `CGEventFlags` raw bits for synthesized keyboard events
/// so residual `.maskSecondaryFn` / `.maskNumericPad` / `.maskHelp` state never turns ordinary
/// letters (e.g. `d`/`e`/`f` in Chrome or Electron) into Globe/Fn shortcuts.
public struct RemoteInputModifierPolicy: Sendable {
    public static let maskShift: UInt64 = 0x0002_0000
    public static let maskControl: UInt64 = 0x0004_0000
    public static let maskAlternate: UInt64 = 0x0008_0000
    public static let maskCommand: UInt64 = 0x0010_0000
    public static let maskNumericPad: UInt64 = 0x0020_0000
    public static let maskHelp: UInt64 = 0x0040_0000
    public static let maskSecondaryFn: UInt64 = 0x0080_0000

    private static let arrowKeyCodes: Set<UInt16> = [123, 124, 125, 126]
    private static let navigationAndFunctionKeyCodes: Set<UInt16> = [
        // Home, PageUp, ForwardDelete, End, PageDown
        115, 116, 117, 119, 121,
        // F1–F20
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
        103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    private static let keypadKeyCodes: Set<UInt16> = [
        65, 67, 69, 71, 75, 76, 78, 81, 82, 83,
        84, 85, 86, 87, 88, 89, 91, 92,
    ]

    public static func sanitizedEventFlagsRaw(keyCode: UInt16, modifierMask: UInt32) -> UInt64 {
        var flags: UInt64 = 0
        if (modifierMask & 1) != 0 { flags |= maskShift }
        if (modifierMask & 2) != 0 { flags |= maskControl }
        if (modifierMask & 4) != 0 { flags |= maskAlternate }
        if (modifierMask & 8) != 0 { flags |= maskCommand }

        if arrowKeyCodes.contains(keyCode) {
            flags |= maskSecondaryFn | maskNumericPad
        } else if navigationAndFunctionKeyCodes.contains(keyCode) {
            flags |= maskSecondaryFn
        } else if keypadKeyCodes.contains(keyCode) {
            flags |= maskNumericPad
        }
        return flags
    }
}

/// Deterministic barrier ensuring an in-flight `clipboard_sync` write commits to `NSPasteboard`
/// before a subsequent synthesized `⌘V` executes, with zero delay when no sync is pending.
public final class ClipboardSyncBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var activeTokens: Set<UInt64> = []
    private var nextToken: UInt64 = 1

    public init() {}

    public func beginSync() -> UInt64 {
        condition.lock()
        let token = nextToken
        nextToken &+= 1
        activeTokens.insert(token)
        condition.unlock()
        return token
    }

    public func endSync(_ token: UInt64) {
        condition.lock()
        activeTokens.remove(token)
        if activeTokens.isEmpty {
            condition.broadcast()
        }
        condition.unlock()
    }

    @discardableResult
    public func waitForPending(timeoutMs: Int = 500) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        if activeTokens.isEmpty {
            return true
        }
        let deadline = Date().addingTimeInterval(Double(max(0, timeoutMs)) / 1000.0)
        while !activeTokens.isEmpty {
            if !condition.wait(until: deadline) {
                return activeTokens.isEmpty
            }
        }
        return true
    }
}
