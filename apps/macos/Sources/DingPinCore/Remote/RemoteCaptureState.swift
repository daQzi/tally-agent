import CoreGraphics

/// One engine serves a single target. A replacement cannot publish until the
/// manager has checked that the session and target are still current.
public struct RemoteCaptureState: Sendable {
    public private(set) var interrupted = false
    public private(set) var retired = false
    public private(set) var sentFirstFrame = false
    private var active = false

    public init() {}

    public var canPublish: Bool { active && !interrupted && !retired }

    @discardableResult
    public mutating func activate() -> Bool {
        guard !retired, !interrupted else { return false }
        active = true
        return true
    }

    public mutating func markSent() -> Bool {
        guard canPublish, !sentFirstFrame else { return false }
        sentFirstFrame = true
        return true
    }

    public mutating func interrupt() -> Bool {
        guard !retired, !interrupted else { return false }
        interrupted = true
        return true
    }

    public mutating func retire() { retired = true }
}

public enum RemotePointerGeometry {
    /// The right and bottom edges of the target are exclusive. A logical point
    /// below 1 is still a point, not a fraction of the window.
    public static func relativePoint(x: Float, y: Float, normalized: Bool, size: CGSize) -> CGPoint {
        guard normalized else { return CGPoint(x: CGFloat(x), y: CGFloat(y)) }
        func coordinate(_ value: Float, _ length: CGFloat) -> CGFloat {
            min(max(0, CGFloat(value) * length), max(0, length - 1))
        }
        return CGPoint(x: coordinate(x, size.width), y: coordinate(y, size.height))
    }
}
