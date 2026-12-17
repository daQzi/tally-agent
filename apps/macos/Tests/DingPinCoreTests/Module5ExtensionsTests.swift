import DingPinCore
import Foundation
import Testing

@Suite("Module 5A Time-Shift Replay Buffer, Scene Presets & Co-Occurrence Discovery")
struct Module5ExtensionsTests {
    @Test("FrameReplayRingBuffer enforces 1fps sampling interval, maxFrames=60 eviction, byte cap, and clear")
    func replayRingBufferSamplingAndEviction() {
        let buffer = FrameReplayRingBuffer(maxFrames: 60, maxTotalBytes: 6 * 1024 * 1024, minSampleInterval: 1.0)
        let t0 = Date(timeIntervalSince1970: 1_700_050_000)

        #expect(buffer.shouldSample(at: t0))
        let stubJPEG = Data(repeating: 0xAA, count: 100)
        buffer.append(ReplayFrameEntry(capturedAt: t0, jpegData: stubJPEG, width: 1280, height: 720))
        #expect(!buffer.shouldSample(at: t0.addingTimeInterval(0.4)))
        #expect(buffer.shouldSample(at: t0.addingTimeInterval(1.0)))

        // 写入 65 帧，验证最多保留最新 60 帧
        for i in 1...65 {
            buffer.append(ReplayFrameEntry(
                capturedAt: t0.addingTimeInterval(Double(i)),
                jpegData: Data(repeating: UInt8(i % 250), count: 120),
                width: 1280,
                height: 720
            ))
        }
        #expect(buffer.frameCount() == 60)
        let snap = buffer.snapshotFrames()
        #expect(snap.count == 60)
        #expect(snap.first?.capturedAt == t0.addingTimeInterval(6))
        #expect(snap.last?.capturedAt == t0.addingTimeInterval(65))

        // 验证总字节数上限驱逐
        let cappedBuffer = FrameReplayRingBuffer(maxFrames: 10, maxTotalBytes: 500, minSampleInterval: 0.0)
        for i in 0..<4 {
            cappedBuffer.append(ReplayFrameEntry(
                capturedAt: t0.addingTimeInterval(Double(i)),
                jpegData: Data(repeating: UInt8(i), count: 200),
                width: 640,
                height: 360
            ))
        }
        #expect(cappedBuffer.frameCount() == 2)
        #expect(cappedBuffer.totalBytes() == 400)

        cappedBuffer.clear()
        #expect(cappedBuffer.frameCount() == 0)
        #expect(cappedBuffer.totalBytes() == 0)
        #expect(cappedBuffer.shouldSample(at: t0))
    }

    @Test("Sharing the replay budget evicts oldest frames immediately and rejects oversized frames")
    func replayBudgetChanges() {
        let buffer = FrameReplayRingBuffer(maxTotalBytes: 600)
        let frames = (1...3).map { value in
            ReplayFrameEntry(jpegData: Data(repeating: UInt8(value), count: 200), width: 16, height: 16)
        }
        for frame in frames { buffer.append(frame) }
        buffer.setByteLimit(250)
        #expect(buffer.snapshotFrames() == [frames[2]])
        #expect(!buffer.append(ReplayFrameEntry(jpegData: Data(count: 251), width: 16, height: 16)))
        #expect(buffer.snapshotFrames() == [frames[2]])
        buffer.setByteLimit(100)
        #expect(buffer.totalBytes() == 0)
        #expect(buffer.shouldSample())
        buffer.setByteLimit(600)
        #expect(buffer.append(frames[0]))
    }

    @Test("SceneCoOccurrenceTracker normalizes bundle combos, triggers suggestion at threshold=3, and respects dismiss/presets")
    func sceneCoOccurrenceSelfDiscoveryAndSuppression() {
        #expect(SceneCoOccurrenceTracker.canonicalKey(for: ["", "com.apple.windowserver.display"]) == nil)
        #expect(SceneCoOccurrenceTracker.canonicalKey(for: ["com.tencent.meeting"]) == nil)
        #expect(
            SceneCoOccurrenceTracker.canonicalKey(for: [
                "com.mitchellh.ghostty",
                "com.apple.dt.Xcode",
                "com.mitchellh.ghostty",
                "com.apple.spaces.region"
            ]) == "com.apple.dt.Xcode+com.mitchellh.ghostty"
        )

        var state = SceneCoOccurrenceState()
        let apps: [(bundleID: String, appName: String)] = [
            ("com.mitchellh.ghostty", "Ghostty"),
            ("com.apple.dt.Xcode", "Xcode")
        ]

        // 出现 2 次尚不提示
        SceneCoOccurrenceTracker.recordActiveCombo(apps: apps, state: &state)
        SceneCoOccurrenceTracker.recordActiveCombo(apps: apps, state: &state)
        #expect(SceneCoOccurrenceTracker.nextSuggestion(state: state, existingPresets: [], threshold: 3) == nil)

        // 第 3 次同框触发自发现建议
        SceneCoOccurrenceTracker.recordActiveCombo(apps: apps, state: &state)
        let suggestion = SceneCoOccurrenceTracker.nextSuggestion(state: state, existingPresets: [], threshold: 3)
        #expect(suggestion != nil)
        #expect(suggestion?.seenCount == 3)
        #expect(suggestion?.suggestedName == "Xcode + Ghostty")

        // 已有同组合 ScenePreset 覆盖时不再重复打扰
        let coveredPreset = ScenePreset(
            name: "研发编码套装",
            pins: [
                ScenePinTemplate(
                    source: PinSourceSpec(kind: .window, bundleID: "com.apple.dt.Xcode", appName: "Xcode", windowTitle: "DingPin"),
                    panelFrame: CGRect(x: 100, y: 100, width: 400, height: 300)
                ),
                ScenePinTemplate(
                    source: PinSourceSpec(kind: .window, bundleID: "com.mitchellh.ghostty", appName: "Ghostty", windowTitle: "zsh"),
                    panelFrame: CGRect(x: 520, y: 100, width: 340, height: 220)
                )
            ]
        )
        #expect(SceneCoOccurrenceTracker.nextSuggestion(state: state, existingPresets: [coveredPreset], threshold: 3) == nil)

        // 用户点击「忽略」后即使无 Preset 也不再提示
        if let key = suggestion?.id {
            state.dismissedKeys.insert(key)
        }
        #expect(SceneCoOccurrenceTracker.nextSuggestion(state: state, existingPresets: [], threshold: 3) == nil)
    }

    @Test("PersistedAppState preserves legacy decoding defaults and round-trips ScenePreset templates")
    func persistedStateReplayAndScenePresetRoundTrip() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(legacyDecoded.replayBufferEnabled == true)
        #expect(legacyDecoded.scenePresets.isEmpty)
        #expect(legacyDecoded.coOccurrenceState.pairCounts.isEmpty)

        var state = PersistedAppState()
        state.replayBufferEnabled = false
        let pinTemplate = ScenePinTemplate(
            source: PinSourceSpec(
                kind: .windowRegion,
                bundleID: "com.tencent.meeting",
                appName: "腾讯会议",
                windowTitle: "周会",
                normalizedCrop: NormalizedRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)
            ),
            panelFrame: CGRect(x: 40, y: 60, width: 360, height: 240),
            displayMode: .edgeDocked
        )
        let preset = ScenePreset(
            name: "周会隐身剧本",
            symbolName: "sparkles.rectangle.stack",
            pins: [pinTemplate],
            enableStealth: true,
            autoOpenStandaloneListen: true
        )
        state.scenePresets = [preset]
        SceneCoOccurrenceTracker.recordActiveCombo(
            apps: [("com.a", "AppA"), ("com.b", "AppB")],
            state: &state.coOccurrenceState
        )

        let encoded = try JSONEncoder().encode(state)
        let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
        #expect(roundTripped.replayBufferEnabled == false)
        #expect(roundTripped.scenePresets.count == 1)
        #expect(roundTripped.scenePresets[0].name == "周会隐身剧本")
        #expect(roundTripped.scenePresets[0].enableStealth == true)
        #expect(roundTripped.scenePresets[0].autoOpenStandaloneListen == true)
        #expect(roundTripped.scenePresets[0].pins[0].displayMode == .edgeDocked)
        #expect(roundTripped.coOccurrenceState.pairCounts["com.a+com.b"] == 1)
    }
}
