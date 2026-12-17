import Foundation

public enum SourceLossReason: String, Sendable, Equatable {
    case windowClosed
    case displayDisconnected
    case reconnectExhausted
    case permissionDenied
    case streamStopped
}

public enum CaptureState: Sendable, Equatable {
    case initializing
    case waitingForVisibility
    case streaming(fps: Int)
    case reconnecting(attempt: Int, maxAttempts: Int)
    case sourceLost(reason: SourceLossReason)

    /// Blank frames, reconfiguration and automatic reconnects do not revoke a
    /// window binding. Only resume processing after verifying a fresh frame.
    public var awaitingFrame: Bool {
        switch self {
        case .initializing, .waitingForVisibility, .reconnecting: true
        case .streaming, .sourceLost: false
        }
    }

    public var isHealthyStreaming: Bool {
        if case .streaming = self { return true }
        return false
    }
}

public enum CaptureEvent: Sendable, Equatable {
    case frameComplete(fps: Int)
    case frameIdle
    case frameBlankOrSuspended
    case frameStopped
    case streamError(String)
    case reconnectAttemptStarted
    case reconnectSucceeded(fps: Int)
    case sourceClosed
    case systemSleep
    case systemWake
}

public enum CaptureAction: Sendable, Equatable {
    case none
    case scheduleReconnect(attempt: Int, delaySeconds: Double)
    case teardownStream(reason: SourceLossReason)
    case pauseStream
    case resumeOrReconnect
}

/// Pure 5-state capture resilience state machine (`initializing -> waitingForVisibility -> streaming -> reconnecting(1...3) -> sourceLost`).
public struct CaptureLifecycleMachine: Sendable, Equatable {
    public private(set) var state: CaptureState = .initializing
    public private(set) var reconnectAttempts: Int = 0
    public let maxReconnectAttempts: Int

    public init(maxReconnectAttempts: Int = 3) {
        self.maxReconnectAttempts = max(1, maxReconnectAttempts)
    }

    public mutating func handle(_ event: CaptureEvent) -> CaptureAction {
        switch event {
        case .frameComplete(let fps):
            reconnectAttempts = 0
            state = .streaming(fps: max(1, fps))
            return .none

        case .frameIdle:
            switch state {
            case .initializing, .reconnecting:
                reconnectAttempts = 0
                state = .streaming(fps: 5)
            case .waitingForVisibility:
                state = .streaming(fps: 5)
            case .streaming, .sourceLost:
                break
            }
            return .none

        case .frameBlankOrSuspended:
            if case .sourceLost = state { return .none }
            state = .waitingForVisibility
            return .none

        case .frameStopped:
            state = .sourceLost(reason: .streamStopped)
            return .teardownStream(reason: .streamStopped)

        case .sourceClosed:
            state = .sourceLost(reason: .windowClosed)
            return .teardownStream(reason: .windowClosed)

        case .streamError:
            if case .sourceLost = state { return .none }
            reconnectAttempts += 1
            if reconnectAttempts <= maxReconnectAttempts {
                state = .reconnecting(attempt: reconnectAttempts, maxAttempts: maxReconnectAttempts)
                let delay = Self.backoffDelay(forAttempt: reconnectAttempts)
                return .scheduleReconnect(attempt: reconnectAttempts, delaySeconds: delay)
            } else {
                state = .sourceLost(reason: .reconnectExhausted)
                return .teardownStream(reason: .reconnectExhausted)
            }

        case .reconnectAttemptStarted:
            if reconnectAttempts == 0 {
                reconnectAttempts = 1
            }
            if reconnectAttempts <= maxReconnectAttempts {
                state = .reconnecting(attempt: reconnectAttempts, maxAttempts: maxReconnectAttempts)
            }
            return .none

        case .reconnectSucceeded(let fps):
            reconnectAttempts = 0
            state = .streaming(fps: max(1, fps))
            return .none

        case .systemSleep:
            if case .sourceLost = state { return .none }
            return .pauseStream

        case .systemWake:
            if case .sourceLost = state { return .none }
            reconnectAttempts = 1
            state = .reconnecting(attempt: 1, maxAttempts: maxReconnectAttempts)
            return .resumeOrReconnect
        }
    }

    public mutating func resetForManualReconnect() {
        reconnectAttempts = 0
        state = .initializing
    }

    public static func backoffDelay(forAttempt attempt: Int) -> Double {
        switch attempt {
        case ...1: return 0.6
        case 2: return 1.5
        default: return 3.0
        }
    }
}
