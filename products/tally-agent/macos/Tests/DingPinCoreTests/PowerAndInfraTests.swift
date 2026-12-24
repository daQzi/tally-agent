import DingPinCore
import Foundation
import Testing

@Suite("Dynamic FPS, Carbon Hotkey Conflict & Coalesced Persistence")
struct PowerAndInfraTests {
    @Test("DynamicFPSGovernor steps down 30fps -> 5fps after 3s static MAD and recovers immediately")
    func dynamicFPSThrottling() {
        var governor = DynamicFPSGovernor(activeFPS: 30, idleFPS: 5, idleDelaySeconds: 3.0, madThreshold: 0.005)

        let d0 = governor.evaluateFrame(mad: 0.02, timestamp: 100.0)
        #expect(d0.targetFPS == 30)

        let d1 = governor.evaluateFrame(mad: 0.001, timestamp: 102.0)
        #expect(d1.targetFPS == 30)

        let d2 = governor.evaluateFrame(mad: 0.001, timestamp: 103.1)
        #expect(d2.targetFPS == 5)
        #expect(d2.changed)

        // Motion resumes -> immediate jump back to 30fps
        let d3 = governor.evaluateFrame(mad: 0.03, timestamp: 103.2)
        #expect(d3.targetFPS == 30)
        #expect(d3.changed)
    }

    @Test("Sampled MAD detects identical vs modified grayscale luma buffers")
    func frameMADComputation() {
        let a = [UInt8](repeating: 100, count: 64)
        let b = [UInt8](repeating: 100, count: 64)
        let c = [UInt8](repeating: 200, count: 64)

        #expect(FrameChangeDetector.computeSampledMAD(previous: a, current: b) == 0.0)
        let diff = FrameChangeDetector.computeSampledMAD(previous: a, current: c)
        #expect(diff > 0.35 && diff < 0.45)
    }

    @Test("HotkeySpec defaults use safe Control+Option and catch single-Option or duplicate collisions")
    func hotkeyValidation() {
        let defaultStatus = HotkeySpec.validate(bindings: HotkeySpec.defaultBindings)
        for action in HotkeyAction.allCases {
            #expect(defaultStatus[action] == .ok)
            #expect(HotkeySpec.defaultBindings[action]?.isSingleOptionOnly == false)
        }

        var modified = HotkeySpec.defaultBindings
        modified[.pinPicker] = HotkeyBinding(keyCode: 35, carbonModifiers: HotkeyBinding.CarbonModifier.option) // bare Option+P -> π
        modified[.gridAlign] = modified[.toggleVisibility]! // internal duplicate with toggleVisibility

        let validation = HotkeySpec.validate(bindings: modified, systemOccupiedActions: [.toggleStealth])
        #expect(validation[.pinPicker] == .singleOptionUnsafe)
        #expect(validation[.gridAlign] == .duplicateInternal(.toggleVisibility))
        #expect(validation[.toggleStealth] == .systemOccupied)
    }

    @Test("Agent exposes only its own three shortcuts without changing Meeting's legacy set")
    func agentAndMeetingShortcutSets() {
        #expect(HotkeyAction.agentShortcutCases == [.pinPicker, .toggleVisibility, .toggleStealth])
        #expect(HotkeyAction.meetingShortcutCases == [.toggleListenHUD, .toggleClothesline, .toggleStealth])
        #expect(HotkeyAction.activeShortcutCases == HotkeyAction.meetingShortcutCases)
        #expect(HotkeySpec.defaultBindings[.toggleVisibility]?.displayString == "⌃⌥H")
    }

    @Test("CoalescedStore defers writes while idle and flushes atomically on demand")
    func coalescedAtomicPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dingpin-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stateURL = tempDir.appendingPathComponent("state.json")
        let store = CoalescedStore<PersistedAppState>(fileURL: stateURL, coalesceInterval: 300.0)

        var state = PersistedAppState()
        state.customAliases["com.tencent.xinWeChat"] = "WeChat Work"
        state.hasCompletedTour = true

        store.scheduleSave(state)
        #expect(store.hasPendingWrite)
        #expect(store.flushCount == 0)
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))

        let wrote = try store.flushNow()
        #expect(wrote)
        #expect(!store.hasPendingWrite)
        #expect(store.flushCount == 1)
        #expect(FileManager.default.fileExists(atPath: stateURL.path))

        let reloaded = store.load()
        #expect(reloaded == state)
    }

    @Test("LegacyDataMigrator copies missing FloatLens files to Tally without overwriting existing data")
    func legacyDataMigratorCopiesMissingWithoutOverwrite() throws {
        let fm = FileManager.default
        let baseTemp = fm.temporaryDirectory
            .appendingPathComponent("tally-migration-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: baseTemp) }

        let legacyDir = baseTemp.appendingPathComponent("FloatLens", isDirectory: true)
        let currentDir = baseTemp.appendingPathComponent("Tally", isDirectory: true)
        let legacyONNX = legacyDir.appendingPathComponent("LocalONNX", isDirectory: true)
        try fm.createDirectory(at: legacyONNX, withIntermediateDirectories: true)
        try fm.createDirectory(at: currentDir, withIntermediateDirectories: true)

        try Data("{\"fromLegacy\":true}".utf8).write(to: legacyDir.appendingPathComponent("state.json"))
        try Data("legacy-kb".utf8).write(to: legacyDir.appendingPathComponent("knowledge.sqlite"))
        try Data("model-stub".utf8).write(to: legacyONNX.appendingPathComponent("marker.bin"))
        try Data("{\"existingTally\":true}".utf8).write(to: currentDir.appendingPathComponent("state.json"))

        let migrated = LegacyDataMigrator.migrateApplicationSupportIfNeeded(appSupportBaseURL: baseTemp)
        #expect(migrated.contains("knowledge.sqlite"))
        #expect(migrated.contains("LocalONNX"))
        #expect(!migrated.contains("state.json"))

        let preservedState = try String(contentsOf: currentDir.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(preservedState == "{\"existingTally\":true}")
        let copiedKB = try String(contentsOf: currentDir.appendingPathComponent("knowledge.sqlite"), encoding: .utf8)
        #expect(copiedKB == "legacy-kb")
        #expect(fm.fileExists(atPath: currentDir.appendingPathComponent("LocalONNX/marker.bin").path))
    }

    @Test("TCCResetPlan builds deduplicated bundle-scoped arguments and fails closed on invalid bundle IDs")
    func tccResetPlanValidation() {
        let valid = TCCResetPlan.arguments(
            for: [.screenCapture, .accessibility, .screenCapture],
            bundleIdentifier: "app.tally.desktop"
        )
        #expect(valid == [
            ["reset", "ScreenCapture", "app.tally.desktop"],
            ["reset", "Accessibility", "app.tally.desktop"],
        ])

        #expect(TCCResetPlan.arguments(for: [.screenCapture], bundleIdentifier: "").isEmpty)
        #expect(TCCResetPlan.arguments(for: [.screenCapture], bundleIdentifier: "   ").isEmpty)
        #expect(TCCResetPlan.arguments(for: [.screenCapture], bundleIdentifier: "invalid").isEmpty)
        #expect(TCCResetPlan.arguments(for: [.screenCapture], bundleIdentifier: "app.tally.desktop; rm -rf /").isEmpty)
        #expect(TCCResetPlan.arguments(for: [.screenCapture], bundleIdentifier: "app tally.desktop").isEmpty)
    }
}
