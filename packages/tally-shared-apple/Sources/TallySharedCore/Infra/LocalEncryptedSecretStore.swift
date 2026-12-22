import CryptoKit
import Darwin
import Foundation
import IOKit
import SQLite3

private let secretSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// App 自管本地加密 SQLite 凭据库（`secrets.sqlite` + `AES-256-GCM` + 硬件 UUID HKDF）。
/// 完全独立于 macOS 登录钥匙串 ACL，重编或升级永不触发系统输入密码授权框。
public final class LocalEncryptedSecretStore: @unchecked Sendable {
    public static let defaultOpenAIAccount = "openai_compatible_api_key"
    public static let defaultSTTAccount = "openai_compatible_stt_api_key"
    public static let cloudAccessTokenAccount = "tally_cloud_access_token"
    public static let cloudRefreshTokenAccount = "tally_cloud_refresh_token"
    public static let cloudEntitlementEnvelopeAccount = "tally_cloud_entitlement_envelope"
    public static let cloudUserProfileAccount = "tally_cloud_user_profile"
    private static let defaultHkdfSalt = "app.tally.vault.v1"

    private let lock = NSLock()
    private var db: OpaquePointer?
    private let symmetricKey: SymmetricKey
    public let databasePath: String
    public let seedFilePath: String

    public static func defaultDirectoryURL(appFolderName: String = "Tally") -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(appFolderName, isDirectory: true)
    }

    public static func providerAccount(for presetID: String) -> String {
        let clean = presetID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return clean.isEmpty ? defaultOpenAIAccount : "provider:\(clean)"
    }

    public init(
        directoryURL: URL = LocalEncryptedSecretStore.defaultDirectoryURL(),
        hkdfSalt: String = "app.tally.vault.v1",
        hardwareUUIDOverride: String? = nil
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        _ = chmod(directoryURL.path, 0o700)

        let seedURL = directoryURL.appendingPathComponent(".vault.key", isDirectory: false)
        let dbURL = directoryURL.appendingPathComponent("secrets.sqlite", isDirectory: false)
        self.seedFilePath = seedURL.path
        self.databasePath = dbURL.path

        let seed = Self.loadOrCreateSeed(at: seedURL)
        let uuid = (hardwareUUIDOverride?.isEmpty == false ? hardwareUUIDOverride! : Self.readHardwareUUID())
        self.symmetricKey = Self.deriveKey(seed: seed, machineUUID: uuid, salt: Data(hkdfSalt.utf8))

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbURL.path, &handle, flags, nil) == SQLITE_OK {
            self.db = handle
            _ = chmod(dbURL.path, 0o600)
            Self.initializeSchema(on: handle)
        } else {
            sqlite3_close(handle)
            self.db = nil
        }
    }

    /// 便于单元测试构造隔离的内存加密凭据库
    public init(
        inMemorySeed: Data,
        hkdfSalt: String = "app.tally.vault.v1",
        hardwareUUIDOverride: String = "unit-test-uuid"
    ) {
        self.databasePath = ":memory:"
        self.seedFilePath = ""

        self.symmetricKey = Self.deriveKey(seed: inMemorySeed, machineUUID: hardwareUUIDOverride, salt: Data(hkdfSalt.utf8))

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(":memory:", &handle, flags, nil) == SQLITE_OK {
            self.db = handle
            Self.initializeSchema(on: handle)
        } else {
            sqlite3_close(handle)
            self.db = nil
        }
    }

    deinit {
        lock.withLock {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }

    public func readSecret(account: String = LocalEncryptedSecretStore.defaultOpenAIAccount) -> String {
        let keyAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyAccount.isEmpty else { return "" }

        return lock.withLock {
            guard let db else { return "" }
            let sql = "SELECT sealed_blob FROM app_secrets WHERE account = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return ""
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, keyAccount, -1, secretSQLiteTransient)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else {
                return ""
            }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            guard count > 0 else { return "" }

            let blob = Data(bytes: bytes, count: count)
            guard let box = try? AES.GCM.SealedBox(combined: blob),
                  let plaintext = try? AES.GCM.open(box, using: symmetricKey),
                  let string = String(data: plaintext, encoding: .utf8) else {
                return ""
            }
            return string
        }
    }

    @discardableResult
    public func saveSecret(_ value: String, account: String = LocalEncryptedSecretStore.defaultOpenAIAccount) -> Bool {
        let keyAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyAccount.isEmpty else { return false }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return deleteSecret(account: keyAccount)
        }

        guard let sealed = try? AES.GCM.seal(Data(trimmed.utf8), using: symmetricKey).combined else {
            return false
        }

        return lock.withLock {
            guard let db else { return false }
            let sql = """
            INSERT INTO app_secrets (account, sealed_blob, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(account) DO UPDATE SET
                sealed_blob = excluded.sealed_blob,
                updated_at = excluded.updated_at;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return false
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, keyAccount, -1, secretSQLiteTransient)
            sealed.withUnsafeBytes { rawBuf in
                _ = sqlite3_bind_blob(stmt, 2, rawBuf.baseAddress, Int32(sealed.count), secretSQLiteTransient)
            }
            sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
            let ok = sqlite3_step(stmt) == SQLITE_DONE
            if ok && !databasePath.isEmpty && databasePath != ":memory:" {
                _ = chmod(databasePath, 0o600)
            }
            return ok
        }
    }

    @discardableResult
    public func deleteSecret(account: String = LocalEncryptedSecretStore.defaultOpenAIAccount) -> Bool {
        let keyAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyAccount.isEmpty else { return false }

        return lock.withLock {
            guard let db else { return false }
            let sql = "DELETE FROM app_secrets WHERE account = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return false
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, keyAccount, -1, secretSQLiteTransient)
            return sqlite3_step(stmt) == SQLITE_DONE
        }
    }

    public func hasSecret(account: String) -> Bool {
        !readSecret(account: account).isEmpty
    }

    public func listAccounts() -> [String] {
        lock.withLock {
            guard let db else { return [] }
            let sql = "SELECT account FROM app_secrets ORDER BY account ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return []
            }
            defer { sqlite3_finalize(stmt) }

            var accounts: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) {
                    accounts.append(String(cString: cStr))
                }
            }
            return accounts
        }
    }

    // MARK: - Private Helpers

    private static func initializeSchema(on db: OpaquePointer?) {
        guard let db else { return }
        sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        let createSQL = """
        CREATE TABLE IF NOT EXISTS app_secrets (
            account TEXT PRIMARY KEY,
            sealed_blob BLOB NOT NULL,
            updated_at REAL NOT NULL
        );
        """
        sqlite3_exec(db, createSQL, nil, nil, nil)
    }

    private static func loadOrCreateSeed(at url: URL) -> Data {
        if let existing = try? Data(contentsOf: url), existing.count >= 32 {
            _ = chmod(url.path, 0o600)
            return existing
        }
        let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try? fresh.write(to: url, options: [.atomic])
        _ = chmod(url.path, 0o600)
        return fresh
    }

    private static func deriveKey(seed: Data, machineUUID: String, salt: Data = Data(defaultHkdfSalt.utf8)) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: seed),
            salt: salt,
            info: Data(machineUUID.utf8),
            outputByteCount: 32
        )
    }

    private static func readHardwareUUID() -> String {
        let matching = IOServiceMatching("IOPlatformExpertDevice")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let prop = IORegistryEntryCreateCFProperty(
                service,
                "IOPlatformUUID" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String, !prop.isEmpty {
                return prop
            }
        }
        return ProcessInfo.processInfo.hostName
    }
}
