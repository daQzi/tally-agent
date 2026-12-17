import CryptoKit
import Foundation
import Security

final class StudioSigner {
    private lazy var key = try? loadKey()
    var fingerprint: String? {
        guard let key else { return nil }
        return SHA256.hash(data: key.publicKey.x963Representation).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
    func sign(_ nonce: String, _ body: String) throws -> [String: String] {
        guard let key else { throw CocoaError(.fileReadNoPermission) }
        let signature = try key.signature(for: StudioEnvelope.message(nonce, body))
        return ["key": key.publicKey.x963Representation.base64EncodedString(), "body": body,
                "signature": signature.derRepresentation.base64EncodedString()]
    }
    private func loadKey() throws -> P256.Signing.PrivateKey {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "tally.studio.v1", kSecAttrAccount as String: "signing", kSecReturnData as String: true]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data { return try P256.Signing.PrivateKey(rawRepresentation: data) }
        guard status == errSecItemNotFound else { throw CocoaError(.fileReadNoPermission) }
        let key = P256.Signing.PrivateKey()
        query[kSecReturnData as String] = nil
        query[kSecValueData as String] = key.rawRepresentation
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
        return key
    }
}
