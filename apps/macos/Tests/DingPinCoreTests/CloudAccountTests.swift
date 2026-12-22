import CryptoKit
import Foundation
import Testing
@testable import DingPinCore

@Suite("Cloud Account, Ed25519 Entitlements & Relay Caps")
struct CloudAccountTests {
    private func makeSignedEnvelope(
        privateKey: Curve25519.Signing.PrivateKey,
        payload: EntitlementPayload
    ) throws -> SignedEntitlementEnvelope {
        let data = try JSONEncoder().encode(payload)
        let payloadB64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let sig = try privateKey.signature(for: Data(payloadB64.utf8))
        let sigB64 = sig.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return SignedEntitlementEnvelope(payloadB64: payloadB64, signatureB64: sigB64, keyID: "test-k1")
    }

    @Test("Verifies Ed25519 signed Pro entitlement, rejects tampering, and enforces 72h offline grace")
    func testEd25519EntitlementVerificationAndGrace() throws {
        let priv = Curve25519.Signing.PrivateKey()
        let pubB64 = priv.publicKey.rawRepresentation.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let nowMs: Int64 = 1_800_000_000_000
        let proPayload = EntitlementPayload(
            userID: "usr_42",
            plan: .pro,
            planStatus: "active",
            periodEndMs: nowMs + 30 * 86_400_000,
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 86_400_000,
            graceUntilMs: nowMs + 3 * 86_400_000,
            features: EntitlementFeatures(proRelay: true),
            limits: EntitlementLimits(maxSyncedHosts: 10, maxSyncedMobiles: 10, relayProfile: .pro, relayMaxBitrateBps: 6_000_000, relayMaxFPS: 60, relayMaxLongEdge: 2560)
        )
        let env = try makeSignedEnvelope(privateKey: priv, payload: proPayload)

        // Active window
        let activeEval = EntitlementVerifier.verify(envelope: env, pubkeyB64: pubB64, nowMs: nowMs + 3_600_000)
        #expect(activeEval.effectivePlan == .pro)
        #expect(!activeEval.isOfflineGrace)
        #expect(activeEval.payload?.limits.relayProfile == .pro)

        // Offline grace window (past expiresAtMs, within graceUntilMs)
        let graceEval = EntitlementVerifier.verify(envelope: env, pubkeyB64: pubB64, nowMs: nowMs + 2 * 86_400_000)
        #expect(graceEval.effectivePlan == .pro)
        #expect(graceEval.isOfflineGrace)

        // Beyond 72h offline grace -> cleanly degrades to free
        let expiredEval = EntitlementVerifier.verify(envelope: env, pubkeyB64: pubB64, nowMs: nowMs + 4 * 86_400_000)
        #expect(expiredEval.effectivePlan == .free)
        #expect(!expiredEval.isOfflineGrace)

        // Tampered payload rejected
        let tampered = SignedEntitlementEnvelope(
            payloadB64: env.payloadB64 + "A",
            signatureB64: env.signatureB64,
            keyID: env.keyID
        )
        #expect(EntitlementVerifier.verify(envelope: tampered, pubkeyB64: pubB64, nowMs: nowMs) == .invalidSignature)

        // Wrong public key rejected
        let otherPub = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(EntitlementVerifier.verify(envelope: env, pubkeyB64: otherPub, nowMs: nowMs) == .invalidSignature)
    }

    @Test("Clamps WAN Relay profile for Free economy vs Pro without altering higher Pro bounds")
    func testRelayCapPolicy() {
        let healthy = RelayRTTProfile.resolve(40)
        let economyClamped = healthy.applying(cap: .economy)
        #expect(economyClamped.maxAutoBitrate == 1_500_000)
        #expect(economyClamped.maxFPS == 20)
        #expect(economyClamped.maxLongEdge == 1600)

        let proClamped = healthy.applying(cap: .pro)
        #expect(proClamped.maxAutoBitrate == healthy.maxAutoBitrate)
        #expect(proClamped.maxFPS == healthy.maxFPS)
        #expect(proClamped.maxLongEdge == healthy.maxLongEdge)
    }

    @Test("Persists cloud session secrets encrypted in LocalEncryptedSecretStore")
    func testCloudSecretVaultKeys() {
        let store = LocalEncryptedSecretStore(inMemorySeed: Data(repeating: 0x2A, count: 32))
        #expect(store.saveSecret("at_test_123", account: LocalEncryptedSecretStore.cloudAccessTokenAccount))
        #expect(store.saveSecret("rt_test_456", account: LocalEncryptedSecretStore.cloudRefreshTokenAccount))
        #expect(store.readSecret(account: LocalEncryptedSecretStore.cloudAccessTokenAccount) == "at_test_123")
        #expect(store.readSecret(account: LocalEncryptedSecretStore.cloudRefreshTokenAccount) == "rt_test_456")
        #expect(store.deleteSecret(account: LocalEncryptedSecretStore.cloudRefreshTokenAccount))
        #expect(store.readSecret(account: LocalEncryptedSecretStore.cloudRefreshTokenAccount) == "")
    }

    @Test("Resolves summary and live_qa mode aliases cleanly and normalizes redeem codes")
    func testListenModeAliasesAndRedeemCodeNormalizer() {
        let cfg = ListenSettingsConfig()
        #expect(cfg.resolvedMode(id: "summary").id == "meeting")
        #expect(cfg.resolvedMode(id: "summary").name == "会议总结")
        #expect(cfg.resolvedMode(id: "live_qa").id == "interview")
        #expect(cfg.resolvedMode(id: "live_qa").name == "实时解答")
        #expect(RedeemCodeNormalizer.normalize("  tally-pro3-0day-demo ") == "TALLY-PRO3-0DAY-DEMO")
    }

    @Test("Decodes bound host quota_state and 409 host_quota_exceeded active host payload")
    func testHostQuotaModelsAndConflictDecoding() throws {
        let active = CloudDeviceItem(
            deviceID: "dev-1",
            hostID: "hst_1",
            endpointID: String(repeating: "a", count: 64),
            deviceName: "Studio Mac",
            platform: "macos",
            deviceRole: "host",
            quotaState: "active"
        )
        let frozen = CloudDeviceItem(
            deviceID: "dev-2",
            hostID: "hst_2",
            endpointID: String(repeating: "b", count: 64),
            deviceName: "Office Mac",
            platform: "macos",
            deviceRole: "host",
            quotaState: "frozen_over_quota"
        )
        #expect(!active.isFrozenOverQuota)
        #expect(frozen.isFrozenOverQuota)

        let raw = Data("""
        {"host_id":"hst_9","host_device_id":"dev_9","display_name":"Old Mac","platform":"macos","online":false,"quota_state":"active"}
        """.utf8)
        let decoded = try JSONDecoder().decode(BoundHostQuotaConflictItem.self, from: raw)
        #expect(decoded.hostID == "hst_9")
        #expect(decoded.displayName == "Old Mac")
        #expect(!decoded.online)
    }
}
