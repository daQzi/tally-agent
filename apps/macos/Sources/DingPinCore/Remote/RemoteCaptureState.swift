import CoreGraphics
import Dispatch
import Foundation

/// Only raw frames are interchangeable. Once encoded, every reference frame must stay in order.
public final class RemoteCaptureInbox<Frame: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Frame?
    private var closed = false

    public init() {}

    /// Returns true only when the caller needs to schedule an encoder callback.
    public func offer(_ frame: Frame, isIdle: @autoclosure () -> Bool) -> Bool {
        lock.withLock {
            guard !closed else { return false }
            let schedule = pending == nil
            // The last changed frame may be followed by idle callbacks and then silence.
            if schedule || !isIdle() { pending = frame }
            return schedule
        }
    }

    public func take() -> Frame? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }

    public func close() {
        lock.withLock {
            closed = true
            pending = nil
        }
    }
}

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

    /// A retired engine cannot publish or be reused. Keep cleanup behind any in-flight
    /// VideoToolbox work without making the layout switch wait for that work to return.
    public func finishEncoding(on queue: DispatchQueue, cleanup: @escaping @Sendable () -> Void) {
        if retired {
            queue.async(execute: cleanup)
        } else {
            queue.sync(execute: cleanup)
        }
    }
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
