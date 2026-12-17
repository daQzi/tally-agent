import Foundation

/// Manages pins collapsed to the screen's Edge Dock and serializes alert pop-outs
/// so only one docked pin expands for triage at a time, relaying cleanly to the next queued alert.
public struct EdgeDockTriageQueue: Sendable, Equatable {
    public private(set) var dockedPinIDs: [UUID] = []
    public private(set) var pendingAlertPinIDs: [UUID] = []
    public private(set) var activePoppedAlertPinID: UUID?

    public init() {}

    public func isDocked(_ pinID: UUID) -> Bool {
        dockedPinIDs.contains(pinID)
    }

    public mutating func dock(_ pinID: UUID) {
        pendingAlertPinIDs.removeAll { $0 == pinID }
        if activePoppedAlertPinID == pinID {
            activePoppedAlertPinID = nil
        }
        if !dockedPinIDs.contains(pinID) {
            dockedPinIDs.append(pinID)
        }
    }

    public mutating func undock(_ pinID: UUID) {
        dockedPinIDs.removeAll { $0 == pinID }
        pendingAlertPinIDs.removeAll { $0 == pinID }
        if activePoppedAlertPinID == pinID {
            activePoppedAlertPinID = nil
        }
    }

    public mutating func remove(_ pinID: UUID) {
        undock(pinID)
    }

    /// Registers an alert for `pinID`. When `pinID` is docked and `autoPop` is enabled,
    /// returns `pinID` immediately if no other pin is popped, or queues it behind the active pop.
    public mutating func enqueueAlert(for pinID: UUID, autoPop: Bool) -> UUID? {
        guard autoPop else { return nil }
        guard dockedPinIDs.contains(pinID) || activePoppedAlertPinID == pinID else {
            return nil
        }
        if activePoppedAlertPinID == nil {
            dockedPinIDs.removeAll { $0 == pinID }
            pendingAlertPinIDs.removeAll { $0 == pinID }
            activePoppedAlertPinID = pinID
            return pinID
        }
        if activePoppedAlertPinID == pinID {
            return nil
        }
        if !pendingAlertPinIDs.contains(pinID) {
            pendingAlertPinIDs.append(pinID)
        }
        return nil
    }

    /// Completes triage on the active popped pin (optionally returning it to the dock)
    /// and immediately pops the next waiting alert pin in FIFO order.
    public mutating func acknowledgeActiveAlert(reDockCurrent: Bool) -> (reDocked: UUID?, nextPopped: UUID?) {
        guard let current = activePoppedAlertPinID else {
            if let next = popNextLocked() {
                return (nil, next)
            }
            return (nil, nil)
        }

        activePoppedAlertPinID = nil
        var reDocked: UUID?
        if reDockCurrent {
            if !dockedPinIDs.contains(current) {
                dockedPinIDs.append(current)
            }
            reDocked = current
        }
        let next = popNextLocked()
        return (reDocked, next)
    }

    private mutating func popNextLocked() -> UUID? {
        while !pendingAlertPinIDs.isEmpty {
            let candidate = pendingAlertPinIDs.removeFirst()
            if dockedPinIDs.contains(candidate) {
                dockedPinIDs.removeAll { $0 == candidate }
                activePoppedAlertPinID = candidate
                return candidate
            }
        }
        return nil
    }
}
