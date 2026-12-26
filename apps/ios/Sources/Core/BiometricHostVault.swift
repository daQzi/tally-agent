import Foundation
import LocalAuthentication
import Security

/// Local-only Keychain + Face ID / Touch ID credential vault for UU-style biometric host unlock on iOS.
/// Passwords never leave the phone except over the encrypted P2P channel when the user confirms unlock.
public enum BiometricHostVault {
    private static let service = "app.tally.remote.biometric-host-unlock"

    public static func isBiometricAvailable() -> Bool {
        let context = LAContext()
        var err: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    public static func biometricLabel() -> String {
        let context = LAContext()
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            return "面容 / 触控 ID"
        }
        switch context.biometryType {
        case .faceID: return "面容 ID"
        case .touchID: return "触控 ID"
        default: return "生物识别"
        }
    }

    public static func hasSavedPassword(for hostKey: String) -> Bool {
        let account = normalizedKey(hostKey)
        guard !account.isEmpty else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess
    }

    @discardableResult
    public static func savePassword(_ password: String, for hostKey: String) -> Bool {
        let account = normalizedKey(hostKey)
        guard !account.isEmpty, !password.isEmpty, let data = password.data(using: .utf8) else { return false }
        clearPassword(for: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    public static func clearPassword(for hostKey: String) {
        let account = normalizedKey(hostKey)
        guard !account.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    public static func authenticateAndLoadPassword(
        for hostKey: String,
        hostLabel: String
    ) async -> Result<String, BiometricVaultError> {
        let account = normalizedKey(hostKey)
        guard !account.isEmpty, hasSavedPassword(for: account) else {
            return .failure(.notFound)
        }
        let context = LAContext()
        context.localizedFallbackTitle = "改用密码"
        var canErr: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &canErr) else {
            return .failure(.unavailable("请先在系统设置中开启面容 ID 或触控 ID"))
        }
        let reason = "验证身份以一键解锁「\(hostLabel.isEmpty ? "已配对电脑" : hostLabel)」"
        do {
            let passed = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            guard passed else { return .failure(.canceled) }
        } catch let laErr as LAError {
            if laErr.code == .userCancel || laErr.code == .userFallback || laErr.code == .appCancel {
                return .failure(.canceled)
            }
            return .failure(.unavailable(laErr.localizedDescription))
        } catch {
            return .failure(.unavailable(error.localizedDescription))
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let pwd = String(data: data, encoding: .utf8), !pwd.isEmpty else {
            clearPassword(for: account)
            return .failure(.notFound)
        }
        return .success(pwd)
    }

    private static func normalizedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

public enum BiometricVaultError: Error {
    case canceled
    case notFound
    case unavailable(String)
}
