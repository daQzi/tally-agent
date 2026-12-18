import Foundation
import QuartzCore

/// 60/120Hz exponential inertial scroll physics engine & velocity tracker using CADisplayLink.
@MainActor
public final class InertialScrollEngine {
    public enum ScrollPhase: UInt32 {
        case none = 0
        case began = 1
        case changed = 2
        case ended = 4
    }

    public enum MomentumPhase: UInt32 {
        case none = 0
        case begin = 1
        case continueCoast = 2
        case end = 3
    }

    private final class DisplayLinkProxy: NSObject {
        weak var owner: InertialScrollEngine?

        init(owner: InertialScrollEngine) {
            self.owner = owner
        }

        @objc func onTick(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                owner?.handleDisplayTick(link)
            }
        }
    }

    public static let decayRate: Double = 3.6
    public static let minStartSpeed: Double = 55.0
    public static let stopSpeedThreshold: Double = 18.0
    public static let velocitySmoothAlpha: Double = 0.42

    private let onEmit: (_ nx: Float, _ ny: Float, _ dx: Float, _ dy: Float, _ scrollPhase: UInt32, _ momentumPhase: UInt32) -> Void
    private var displayLink: CADisplayLink?
    private var proxy: DisplayLinkProxy?
    private var lastAnchor = CGPoint(x: 0.5, y: 0.5)
    private var velX: Double = 0
    private var velY: Double = 0
    private var lastSampleTime: CFTimeInterval = 0
    private var prevTickTime: CFTimeInterval = 0
    private var activeStarted = false
    private var firstMomentumFrame = true

    public init(onEmit: @escaping (_ nx: Float, _ ny: Float, _ dx: Float, _ dy: Float, _ scrollPhase: UInt32, _ momentumPhase: UInt32) -> Void) {
        self.onEmit = onEmit
    }

    public var isCoasting: Bool {
        displayLink != nil
    }

    @discardableResult
    public func cancelMomentumAndBrake() -> Bool {
        let wasActive = (displayLink != nil)
        displayLink?.invalidate()
        displayLink = nil
        proxy = nil
        velX = 0
        velY = 0
        if wasActive {
            onEmit(Float(lastAnchor.x), Float(lastAnchor.y), 0, 0, ScrollPhase.none.rawValue, MomentumPhase.end.rawValue)
        }
        return wasActive
    }

    public func onScrollBegan(nx: Float, ny: Float, now: CFTimeInterval = CACurrentMediaTime()) {
        _ = cancelMomentumAndBrake()
        lastAnchor = CGPoint(x: max(0, min(1, CGFloat(nx))), y: max(0, min(1, CGFloat(ny))))
        velX = 0
        velY = 0
        lastSampleTime = now
        activeStarted = true
        onEmit(Float(lastAnchor.x), Float(lastAnchor.y), 0, 0, ScrollPhase.began.rawValue, MomentumPhase.none.rawValue)
    }

    public func onScrollDelta(nx: Float, ny: Float, dx: Float, dy: Float, now: CFTimeInterval = CACurrentMediaTime()) {
        if !activeStarted {
            onScrollBegan(nx: nx, ny: ny, now: now)
        }
        lastAnchor = CGPoint(x: max(0, min(1, CGFloat(nx))), y: max(0, min(1, CGFloat(ny))))
        let elapsed = now - lastSampleTime
        if elapsed >= 0.1 { velX = 0; velY = 0 }
        let dt = elapsed > 0 ? max(0.004, elapsed) : (1.0 / 60.0)
        lastSampleTime = now
        let instVx = Double(dx) / dt
        let instVy = Double(dy) / dt
        velX = velX * (1.0 - Self.velocitySmoothAlpha) + instVx * Self.velocitySmoothAlpha
        velY = velY * (1.0 - Self.velocitySmoothAlpha) + instVy * Self.velocitySmoothAlpha
        onEmit(Float(lastAnchor.x), Float(lastAnchor.y), dx, dy, ScrollPhase.changed.rawValue, MomentumPhase.none.rawValue)
    }

    public func onScrollEnded(now: CFTimeInterval = CACurrentMediaTime(), cancelled: Bool = false) {
        guard activeStarted else { return }
        activeStarted = false
        onEmit(Float(lastAnchor.x), Float(lastAnchor.y), 0, 0, ScrollPhase.ended.rawValue, MomentumPhase.none.rawValue)

        let speed = hypot(velX, velY)
        guard !cancelled, now - lastSampleTime < 0.1, speed >= Self.minStartSpeed else {
            velX = 0
            velY = 0
            return
        }

        velX = max(-4500, min(4500, velX))
        velY = max(-4500, min(4500, velY))
        prevTickTime = 0
        firstMomentumFrame = true

        let targetProxy = DisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: targetProxy, selector: #selector(DisplayLinkProxy.onTick(_:)))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        proxy = targetProxy
        displayLink = link
    }

    private func handleDisplayTick(_ link: CADisplayLink) {
        if prevTickTime == 0 {
            prevTickTime = link.timestamp
            return
        }
        let dt = max(0.001, min(0.05, link.timestamp - prevTickTime))
        prevTickTime = link.timestamp

        let factor = exp(-Self.decayRate * dt)
        velX *= factor
        velY *= factor
        let dx = velX * dt
        let dy = velY * dt
        let speed = hypot(velX, velY)

        if speed < Self.stopSpeedThreshold || (abs(dx) < 0.08 && abs(dy) < 0.08) {
            _ = cancelMomentumAndBrake()
            return
        }

        let mPhase = firstMomentumFrame ? MomentumPhase.begin.rawValue : MomentumPhase.continueCoast.rawValue
        firstMomentumFrame = false
        onEmit(Float(lastAnchor.x), Float(lastAnchor.y), Float(dx), Float(dy), ScrollPhase.none.rawValue, mPhase)
    }
}
