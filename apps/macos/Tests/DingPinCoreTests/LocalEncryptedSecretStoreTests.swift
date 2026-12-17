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

    @Test("WatchPacePreset maps thresholds accurately and PersistedAppState defaults to balanced")
    func testWatchPacePresetAndPersistence() throws {
        #expect(WatchPacePreset.eco.minIntervalSeconds == 45)
        #expect(WatchPacePreset.eco.maxCallsPerHour == 30)
        #expect(WatchPacePreset.balanced.minIntervalSeconds == 20)
        #expect(WatchPacePreset.balanced.maxCallsPerHour == 60)
        #expect(WatchPacePreset.realtime.minIntervalSeconds == 10)
        #expect(WatchPacePreset.realtime.maxCallsPerHour == 120)

        let realtimeConfig = AIVisionWatchConfig(
            minIntervalSeconds: WatchPacePreset.realtime.minIntervalSeconds,
            maxCallsPerHour: WatchPacePreset.realtime.maxCallsPerHour
        )
        #expect(realtimeConfig.minIntervalSeconds == 10)

        #expect(WatchPacePreset.matching(minIntervalSeconds: 45, maxCallsPerHour: 30) == .eco)
        #expect(WatchPacePreset.matching(minIntervalSeconds: 20, maxCallsPerHour: 60) == .balanced)
        #expect(WatchPacePreset.matching(minIntervalSeconds: 10, maxCallsPerHour: 120) == .realtime)

        // Legacy JSON without watchPacePreset decodes cleanly as balanced
        let decoded = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(decoded.watchPacePreset == .balanced)
    }
}
