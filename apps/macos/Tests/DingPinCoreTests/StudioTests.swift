import CryptoKit
import Foundation
import Testing
@testable import DingPinCore

struct StudioTests {
    @Test func signedCommandsBindToDeviceAndConnection() throws {
        var session = StudioSession()
        let phone = P256.Signing.PrivateKey()
        func request(_ key: P256.Signing.PrivateKey, serial: Int, edit: Bool = false) throws -> Data {
            let body = "{\"op\":\"saveNote\",\"serial\":\(serial),\"text\":\"构建通过\"}"
            let signature = try key.signature(for: StudioEnvelope.message(session.nonce, body))
            return try JSONEncoder().encode(StudioEnvelope(key: key.publicKey.x963Representation.base64EncodedString(),
                body: edit ? body.replacingOccurrences(of: "saveNote", with: "approve") : body,
                signature: signature.derRepresentation.base64EncodedString()))
        }
        let first = try request(phone, serial: 1)
        let accepted = session.verify(first)?.text == "构建通过"
        #expect(accepted)
        let replayDenied = session.verify(first) == nil
        #expect(replayDenied)
        let tampered = try request(phone, serial: 2, edit: true)
        let substitute = try request(P256.Signing.PrivateKey(), serial: 2)
        let tamperingDenied = session.verify(tampered) == nil
        #expect(tamperingDenied)
        let substitutionDenied = session.verify(substitute) == nil
        #expect(substitutionDenied)
        #expect(session.serial == 1)
        var reconnected = StudioSession()
        let previousSessionDenied = reconnected.verify(first) == nil
        #expect(previousSessionDenied)
    }

    @Test func approvalRequiresFreshMatchingAlertAndUnchangedWindows() throws {
        let start = Date()
        func make(_ action: String) -> StudioWorkflow? {
            StudioWorkflow(source: "coding", target: "browser", text: "Tests passed", action: action, sourceKey: "task:1", targetKey: "browser:2", now: start)
        }
        #expect(make("submit") == nil)
        var flow = try #require(make("refresh"))
        let now = start.addingTimeInterval(1)
        flow.observe(.init(source: "Codex", text: "Tests passed", at: start, handled: false), now: now)
        flow.observe(.init(source: "Codex", text: "Tests passed", at: now, handled: true), now: now)
        flow.observe(.init(source: "Codex", text: "会话有新动态", at: now, handled: false), now: now)
        #expect(flow.plan.approval.isEmpty)
        flow.observe(.init(source: "Codex", text: "Tests passed: 7", at: now, handled: false), now: now)
        let token = flow.plan.approval
        #expect(!token.isEmpty)
        let targetChanged = !flow.consume(token, source: "task:1", target: "browser:3", now: now)
        #expect(targetChanged)
        let sourceGone = !flow.consume(token, source: nil, target: "browser:2", now: now)
        #expect(sourceGone)
        let wrongToken = !flow.consume("wrong", source: "task:1", target: "browser:2", now: now)
        #expect(wrongToken)
        let expired = !flow.consume(token, source: "task:1", target: "browser:2", now: now.addingTimeInterval(90))
        #expect(expired)
        let approved = flow.consume(token, source: "task:1", target: "browser:2", now: now)
        #expect(approved)
        let consumed = !flow.consume(token, source: "task:1", target: "browser:2", now: now)
        #expect(consumed)
    }
}
