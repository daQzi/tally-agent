import DingPinCore
import Foundation
import Testing

@Test func windowLayoutContractAndSessionOrdering() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../shared/protocol/window-layout-cases.json")
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    for item in json["requests"] as! [[String: Any]] {
        var sequence = WindowLayoutSequence()
        sequence.focus(123)
        var raw = item["request"] as! [String: Any]
        if raw["layoutSessionId"] as? String == "test" { raw["layoutSessionId"] = sequence.session }
        func decode() throws -> WindowLayoutRequest {
            try JSONDecoder().decode(WindowLayoutRequest.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        let request = try decode()
        let expected = item["mac"] as! String
        let decision = sequence.accept(request, allowed: true)
        #expect(decision == (expected == "apply" ? .apply : expected == "replay" ? .replay : .reject(expected)))
        guard expected == "apply" else { continue }
        let replay = sequence.accept(request, allowed: true)
        #expect(replay == .replay)
        let denied = sequence.accept(request, allowed: false)
        #expect(denied == .reject("permission_denied"))
        raw["requestId"] = "another"
        let older = sequence.accept(try decode(), allowed: true)
        #expect(older == .reject("superseded"))
        sequence.focus(123)
        let stale = sequence.accept(request, allowed: true)
        #expect(stale == .reject("stale_target"))
    }
}

@Test func phoneLayoutCanBeReappliedAfterDesktopAndReconnect() throws {
    var sequence = WindowLayoutSequence()
    sequence.focus(123)
    func request(_ revision: Int, mode: String) throws -> WindowLayoutRequest {
        var raw: [String: Any] = [
            "protocolVersion": 1, "windowId": 123, "action": "set", "requestId": "switch-\(revision)",
            "layoutSessionId": sequence.session, "targetEpoch": sequence.epoch,
            "clientRevision": revision, "mode": mode, "maximize": false
        ]
        if mode == "dedicated" {
            raw["viewport"] = ["canvasWidthPt": 390, "canvasHeightPt": 780, "devicePixelRatio": 3, "deviceKind": "phone"]
        }
        return try JSONDecoder().decode(WindowLayoutRequest.self, from: JSONSerialization.data(withJSONObject: raw))
    }
    func accept(_ request: WindowLayoutRequest) -> WindowLayoutSequence.Decision {
        sequence.accept(request, allowed: true)
    }
    let desktop = try request(2, mode: "original")
    let retry = try request(3, mode: "dedicated")
    #expect(try accept(request(1, mode: "dedicated")) == .apply)
    #expect(accept(desktop) == .apply)
    #expect(accept(retry) == .apply)
    #expect(accept(desktop) == .reject("superseded"))
    #expect(accept(retry) == .replay)

    sequence = WindowLayoutSequence()
    sequence.focus(123)
    #expect(accept(retry) == .reject("stale_target"))
    #expect(try accept(request(1, mode: "dedicated")) == .apply)
}

@Test @MainActor func desktopReturnRetriesOnlyUntilVerified() async {
    let desktop = CGSize(width: 1470, height: 859)
    let mobile = CGSize(width: 720, height: 1280)
    let transit = PhysicalDisplayRestoreGeometry.preMoveSize(current: mobile, target: desktop)
    #expect(transit == CGSize(width: 720, height: 859))

    var attempts = 0
    var waits = 0
    let restored = await PhysicalDisplayRestoreGeometry.restoreWithRetry(
        deadline: .now + .seconds(3), isCurrent: { true }, wait: { _ in waits += 1 }
    ) { _ in
        attempts += 1
        return attempts == 2
    }
    #expect(restored && attempts == 2 && waits == 1)
}

@Test @MainActor func desktopReturnStopsOnOwnershipChangeOrCancellation() async {
    for cancel in [false, true] {
        var current = true
        var attempts = 0
        let restored = await PhysicalDisplayRestoreGeometry.restoreWithRetry(
            deadline: .now + .seconds(3), isCurrent: { current }, wait: { _ in
                if cancel { throw CancellationError() }
                current = false
            }
        ) { _ in
            attempts += 1
            return false
        }
        #expect(!restored && attempts == 1)
    }
}

@Test @MainActor func desktopReturnKeepsUnverifiedWindowPending() async {
    for expired in [false, true] {
        var attempts = 0
        let restored = await PhysicalDisplayRestoreGeometry.restoreWithRetry(
            deadline: expired ? .now : .now + .seconds(3), isCurrent: { true }, wait: { _ in }
        ) { _ in
            attempts += 1
            return false
        }
        #expect(!restored && attempts == (expired ? 1 : 4))
    }
}
