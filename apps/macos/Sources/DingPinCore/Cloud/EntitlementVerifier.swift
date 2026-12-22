import CryptoKit
import Foundation

public enum EntitlementEvaluation: Sendable, Equatable {
    case active(EntitlementPayload)
    case offlineGrace(EntitlementPayload)
    case expiredDegraded(EntitlementPayload)
    case invalidSignature
    case malformedPayload

    public var effectivePlan: MembershipPlan {
        switch self {
        case let .active(p), let .offlineGrace(p):
            return p.plan
        case .expiredDegraded, .invalidSignature, .malformedPayload:
            return .free
        }
    }

    public var payload: EntitlementPayload? {
        switch self {
        case let .active(p), let .offlineGrace(p), let .expiredDegraded(p):
            return p
        case .invalidSignature, .malformedPayload:
            return nil
        }
    }

    public var isOfflineGrace: Bool {
        if case .offlineGrace = self { return true }
        return false
    }
}

public enum EntitlementVerifier {
    public static func decodeBase64Flexible(_ raw: String) -> Data? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        var standard = cleaned
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = standard.count % 4
        if rem != 0 {
            standard += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: standard)
    }

    public static func verify(
        envelope: SignedEntitlementEnvelope,
        pubkeyB64: String,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> EntitlementEvaluation {
        let trimmedPubkey = pubkeyB64.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPubkey.isEmpty {
            guard let pkData = decodeBase64Flexible(trimmedPubkey),
                  let sigData = decodeBase64Flexible(envelope.signatureB64),
                  let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pkData)
            else {
                return .invalidSignature
            }
            let msgData = Data(envelope.payloadB64.utf8)
            guard publicKey.isValidSignature(sigData, for: msgData) else {
                return .invalidSignature
            }
        }

        guard let payloadData = decodeBase64Flexible(envelope.payloadB64),
              let payload = try? JSONDecoder().decode(EntitlementPayload.self, from: payloadData)
        else {
            return .malformedPayload
        }

        // Reject active pro if period_end_ms is set and already elapsed
        if payload.plan == .pro && payload.periodEndMs > 0 && nowMs > payload.periodEndMs {
            return .expiredDegraded(EntitlementPayload.freeFallback(userID: payload.userID, nowMs: nowMs))
        }

        if nowMs <= payload.expiresAtMs {
            return .active(payload)
        }
        if nowMs <= payload.graceUntilMs {
            return .offlineGrace(payload)
        }
        return .expiredDegraded(EntitlementPayload.freeFallback(userID: payload.userID, nowMs: nowMs))
    }
}
