import Foundation

public struct WindowLayoutRequest: Decodable, Equatable, Sendable {
    public struct Viewport: Decodable, Equatable, Sendable {
        public let canvasWidthPt, canvasHeightPt, devicePixelRatio: Float
        public let deviceKind: String
        public let preferredBaseWidth: UInt32?
        public let fontZoomSteps: Int32?

        var valid: Bool {
            (180...8192).contains(canvasWidthPt) && (180...8192).contains(canvasHeightPt) &&
                (0.5...8).contains(devicePixelRatio) && ["phone", "tablet"].contains(deviceKind) &&
                (preferredBaseWidth ?? 0) <= 4096 && (-4...8).contains(fontZoomSteps ?? 0)
        }
    }

    public let protocolVersion: Int?
    public let action, requestId: String
    public let windowId: UInt32
    public let layoutSessionId, mode, scope: String?
    public let targetEpoch, clientRevision: Int?
    public let maximize: Bool?
    public let viewport: Viewport?

    public var validationError: String? {
        guard protocolVersion == 1 else { return "protocol_mismatch" }
        guard !requestId.isEmpty, requestId.utf8.count <= 80, windowId != 0 else { return "invalid_request" }
        if action == "query" { return mode == nil && maximize == nil && viewport == nil && scope == nil ? nil : "invalid_request" }
        guard let clientRevision, clientRevision > 0 else { return "invalid_request" }
        if action == "restore" {
            return scope == "session" && mode == nil && maximize == nil && viewport == nil ? nil : "invalid_request"
        }
        guard action == "set", scope == nil, let maximize else { return "invalid_request" }
        if mode == "original" { return viewport == nil ? nil : "invalid_request" }
        return mode == "dedicated" && !maximize && viewport?.valid == true ? nil : "unsupported_mode"
    }
}

/// One active layout per connection. Changing focus invalidates even a reused window ID.
public struct WindowLayoutSequence: Sendable {
    public private(set) var session = UUID().uuidString
    public private(set) var epoch = 0
    public private(set) var window: UInt32 = 0
    public private(set) var latest: WindowLayoutRequest?
    private var revision = 0
    private var recent = [WindowLayoutRequest]()

    public init() {}

    public mutating func focus(_ id: UInt32) {
        window = id
        epoch += 1
        latest = nil
    }

    public enum Decision: Equatable { case apply, replay, reject(String) }

    public mutating func accept(_ request: WindowLayoutRequest, allowed: Bool) -> Decision {
        if let error = request.validationError { return .reject(error) }
        guard window == request.windowId else { return .reject("stale_target") }
        if request.action == "query" { return .replay }
        guard allowed else { return .reject("permission_denied") }
        guard request.layoutSessionId == session, request.targetEpoch == epoch else { return .reject("stale_target") }
        if request == latest { return .replay }
        guard let next = request.clientRevision, next > revision else { return .reject("superseded") }
        guard !recent.contains(where: { $0.requestId == request.requestId }) else { return .reject("invalid_request") }
        revision = next
        latest = request
        recent.append(request)
        if recent.count > 32 { recent.removeFirst() }
        return .apply
    }
}
