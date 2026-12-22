import Darwin
import Foundation
import Testing
@testable import DingPinCore

@Suite("Local Encrypted Secret Vault & Watch Pace Preset")
struct LocalEncryptedSecretStoreTests {
    @Test("Encrypts secrets in SQLite with no plaintext leak and isolates per provider & machine UUID")
    func testEncryptedSQLiteStorage() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dingpin_secret_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = LocalEncryptedSecretStore(directoryURL: tmpDir, hardwareUUIDOverride: "TEST-HW-UUID-1111")
        let deepseekAccount = LocalEncryptedSecretStore.providerAccount(for: "deepseek")
        let openAIAccount = LocalEncryptedSecretStore.providerAccount(for: "openai")

        let secretDS = "sk-deepseek-secret-987654"
        let secretOAI = "sk-openai-secret-123456"

        #expect(store.saveSecret(secretDS, account: deepseekAccount))
        #expect(store.saveSecret(secretOAI, account: openAIAccount))
        #expect(store.saveSecret("  stt-secret-abc  ", account: LocalEncryptedSecretStore.defaultSTTAccount))

        #expect(store.readSecret(account: deepseekAccount) == secretDS)
        #expect(store.readSecret(account: openAIAccount) == secretOAI)
        #expect(store.readSecret(account: LocalEncryptedSecretStore.defaultSTTAccount) == "stt-secret-abc")
        #expect(store.hasSecret(account: deepseekAccount))
        #expect(store.listAccounts().count == 3)

        // Ensure raw SQLite file never contains plaintext secret
        let dbBytes = try Data(contentsOf: tmpDir.appendingPathComponent("secrets.sqlite"))
        #expect(dbBytes.range(of: Data(secretDS.utf8)) == nil)
        #expect(dbBytes.range(of: Data(secretOAI.utf8)) == nil)

        // Opening with another hardware UUID must fail decryption cleanly without crashing
        let foreignStore = LocalEncryptedSecretStore(directoryURL: tmpDir, hardwareUUIDOverride: "OTHER-MAC-UUID-9999")
        #expect(foreignStore.readSecret(account: deepseekAccount) == "")

        // Saving whitespace deletes secret
        #expect(store.saveSecret("   ", account: openAIAccount))
        #expect(!store.hasSecret(account: openAIAccount))
        #expect(store.readSecret(account: openAIAccount) == "")

        // Verify restricted permissions on seed and database
        var st = stat()
        #expect(stat(tmpDir.appendingPathComponent(".vault.key").path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)
        #expect(stat(tmpDir.appendingPathComponent("secrets.sqlite").path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)
    }

    @Test("Isolates vault encryption between Tally Agent and Tally Meeting HKDF salts")
    func testDualProductVaultSaltIsolation() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tally_salt_isolation_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let agentStore = LocalEncryptedSecretStore(directoryURL: tmpDir, hardwareUUIDOverride: "HW-SAME")
        #expect(agentStore.saveSecret("agent-token-xyz", account: LocalEncryptedSecretStore.cloudAccessTokenAccount))
        #expect(agentStore.readSecret(account: LocalEncryptedSecretStore.cloudAccessTokenAccount) == "agent-token-xyz")

        let meetingStore = LocalEncryptedSecretStore(
            directoryURL: tmpDir,
            hkdfSalt: "app.tally.meeting.vault.v1",
            hardwareUUIDOverride: "HW-SAME"
        )
        #expect(meetingStore.readSecret(account: LocalEncryptedSecretStore.cloudAccessTokenAccount) == "")
    }
}
