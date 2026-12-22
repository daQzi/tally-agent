import DingPinCore
import Foundation
import Security

/// 对外沿用原有 `KeychainSecretStore` 名称的统一凭据存储门面。
/// 日常启动、设置读取与 AI 调用全部走本地加密库 `LocalEncryptedSecretStore`（`secrets.sqlite` + AES-256-GCM），
/// 彻底摆脱登录钥匙串 ACL 限制，零系统密码弹窗。
public final class KeychainSecretStore: Sendable {
    public static let defaultOpenAIAccount = LocalEncryptedSecretStore.defaultOpenAIAccount
    public static let defaultSTTAccount = LocalEncryptedSecretStore.defaultSTTAccount
    public static let cloudAccessTokenAccount = LocalEncryptedSecretStore.cloudAccessTokenAccount
    public static let cloudRefreshTokenAccount = LocalEncryptedSecretStore.cloudRefreshTokenAccount
    public static let cloudEntitlementEnvelopeAccount = LocalEncryptedSecretStore.cloudEntitlementEnvelopeAccount
    public static let cloudUserProfileAccount = LocalEncryptedSecretStore.cloudUserProfileAccount

    private let service: String
    private let legacyService: String?
    private let localStore: LocalEncryptedSecretStore

    public init(
        service: String = "app.tally.secrets",
        localStore: LocalEncryptedSecretStore = LocalEncryptedSecretStore(
            directoryURL: LocalEncryptedSecretStore.defaultDirectoryURL()
        )
    ) {
        self.service = service
        self.legacyService = nil
        self.localStore = localStore
    }

    public var databasePath: String {
        localStore.databasePath
    }

    public static func accountForProviderPreset(_ presetID: String) -> String {
        LocalEncryptedSecretStore.providerAccount(for: presetID)
    }

    public func readSecret(account: String = KeychainSecretStore.defaultOpenAIAccount) -> String {
        localStore.readSecret(account: account)
    }

    /// 读取指定提供商预设的 API Key；若该预设尚未单独保存，则回退兼容通用默认 Key
    public func readActiveOpenAISecret(presetID: String) -> String {
        let scopedAccount = Self.accountForProviderPreset(presetID)
        let scoped = localStore.readSecret(account: scopedAccount)
        if !scoped.isEmpty || presetID == AIProviderPreset.code1024.id {
            return scoped
        }
        return localStore.readSecret(account: Self.defaultOpenAIAccount)
    }

    public func hasStoredKey(forPresetID presetID: String) -> Bool {
        let scopedAccount = Self.accountForProviderPreset(presetID)
        return localStore.hasSecret(account: scopedAccount)
    }

    @discardableResult
    public func saveSecret(_ value: String, account: String = KeychainSecretStore.defaultOpenAIAccount) -> Bool {
        localStore.saveSecret(value, account: account)
    }

    /// 保存至指定提供商预设键，同时更新通用活跃 Key，保证所有底层调用始终拿到当前选定厂商密钥
    @discardableResult
    public func saveOpenAISecret(_ value: String, presetID: String) -> Bool {
        let scopedAccount = Self.accountForProviderPreset(presetID)
        let okScoped = localStore.saveSecret(value, account: scopedAccount)
        if presetID == AIProviderPreset.code1024.id { return okScoped }
        let okDefault = localStore.saveSecret(value, account: Self.defaultOpenAIAccount)
        return okScoped && okDefault
    }

    /// 切换云端提供商预设时加载对应 Key 并同步为当前活跃 Key
    public func switchOpenAIPreset(to presetID: String) -> String {
        let scoped = localStore.readSecret(account: Self.accountForProviderPreset(presetID))
        if presetID == AIProviderPreset.code1024.id { return scoped }
        if !scoped.isEmpty {
            _ = localStore.saveSecret(scoped, account: Self.defaultOpenAIAccount)
            return scoped
        }
        return ""
    }

    @discardableResult
    public func deleteSecret(account: String = KeychainSecretStore.defaultOpenAIAccount) -> Bool {
        localStore.deleteSecret(account: account)
    }

    /// 仅当用户在设置中主动点击「从旧系统钥匙串导入一次」时调用，不会在冷启动或日常推理中触发任何系统密码框
    public func importLegacyKeychainSecretsOnce() -> (importedCount: Int, message: String) {
        let accounts = [
            Self.defaultOpenAIAccount,
            Self.defaultSTTAccount
        ]
        var imported = 0
        for account in accounts {
            let legacyValue = readLegacyKeychainItem(service: service, account: account)
                ?? legacyService.flatMap { readLegacyKeychainItem(service: $0, account: account) }
            if let legacyValue, !legacyValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if localStore.saveSecret(legacyValue, account: account) {
                    imported += 1
                }
            }
        }
        if imported == 0 {
            return (0, "未在旧系统钥匙串中找到需要迁移的非空密钥")
        }
        return (imported, "已成功导入 \(imported) 条旧密钥至本地加密数据库（secrets.sqlite）")
    }

    private func readLegacyKeychainItem(service targetService: String, account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: targetService,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
