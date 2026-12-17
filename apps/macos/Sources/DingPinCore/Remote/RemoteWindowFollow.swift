import Foundation

/// A click can explain one new foreground window. Never follow a general change in Mac focus.
public struct RemoteWindowFollow: Sendable, Equatable {
    public let sourceID: UInt32
    public let bundleID: String
    private let knownIDs: Set<UInt32>
    private let clickedAt: TimeInterval

    public init(sourceID: UInt32, bundleID: String, knownIDs: Set<UInt32>, clickedAt: TimeInterval) {
        self.sourceID = sourceID
        self.bundleID = bundleID
        self.knownIDs = knownIDs
        self.clickedAt = clickedAt
    }

    public func isCurrent(activeID: UInt32?, now: TimeInterval) -> Bool {
        activeID == sourceID && now >= clickedAt && now - clickedAt <= 1.5
    }

    public func isCandidate(windowID: UInt32, bundleID: String, visible: Bool, closable: Bool) -> Bool {
        visible && closable && windowID != 0 && windowID != sourceID && !knownIDs.contains(windowID) &&
            !bundleID.isEmpty && bundleID == self.bundleID
    }
}
