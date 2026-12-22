import Carbon
import Foundation
import TallySharedCore

/// Carbon `RegisterEventHotKey` global hotkey manager (`⌃⌥` double-modifier defaults).
/// Requires ZERO Accessibility permission on cold start and detects system/internal conflicts.
@MainActor
public final class HotkeyManager {
    nonisolated(unsafe) private var hotKeyRefs: [HotkeyAction: EventHotKeyRef] = [:]
    nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
    private(set) public var systemOccupiedActions: Set<HotkeyAction> = []

    public var onAction: ((HotkeyAction) -> Void)?

    public init() {
        installEventHandler()
    }

    deinit {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    @discardableResult
    public func applyBindings(_ bindings: [HotkeyAction: HotkeyBinding]) -> [HotkeyAction: HotkeyConflictStatus] {
        unregisterAll()
        systemOccupiedActions.removeAll()

        let precheck = HotkeySpec.validate(bindings: bindings, systemOccupiedActions: [])
        for action in HotkeyAction.allCases {
            guard let binding = bindings[action], binding.isEnabled else { continue }
            guard precheck[action] == .ok else { continue }

            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: action.carbonSignature, id: action.carbonHotKeyID)
            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            )
            if status == noErr, let ref = hotKeyRef {
                hotKeyRefs[action] = ref
            } else {
                systemOccupiedActions.insert(action)
                DiagnosticLogger.hotkey.warning("Failed to register hotkey \(action.rawValue): OSStatus=\(status)")
            }
        }

        return HotkeySpec.validate(bindings: bindings, systemOccupiedActions: systemOccupiedActions)
    }

    public func unregisterAll() {
        for ref in hotKeyRefs.values {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard paramStatus == noErr else { return paramStatus }
                guard hotKeyID.signature == HotkeyAction.pinPicker.carbonSignature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let rawID = hotKeyID.id
                Task { @MainActor in
                    manager.dispatchHotKey(id: rawID)
                }
                return noErr
            },
            1,
            &eventSpec,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            DiagnosticLogger.hotkey.error("InstallEventHandler failed with OSStatus=\(status)")
        }
    }

    private func dispatchHotKey(id: UInt32) {
        guard let action = HotkeyAction.allCases.first(where: { $0.carbonHotKeyID == id }) else { return }
        DiagnosticLogger.hotkey.debug("Carbon hotkey triggered: \(action.rawValue)")
        onAction?(action)
    }
}
