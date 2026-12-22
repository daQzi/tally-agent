import AppKit
@preconcurrency import AVFoundation
import CoreAudio
import TallyMeetingCore
import TallySharedUI
import Foundation

public struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let isInput: Bool
    public let isDefault: Bool

    public var id: String { uid }
}

public enum AudioDeviceCatalog {
    public static func listInputDevices() -> [AudioDeviceInfo] {
        enumerateDevices(wantInput: true)
    }

    public static func listOutputDevices() -> [AudioDeviceInfo] {
        enumerateDevices(wantInput: false)
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return listInputDevices().first(where: { $0.uid == trimmed })?.deviceID
    }

    private static func enumerateDevices(wantInput: Bool) -> [AudioDeviceInfo] {
        let defaultID = defaultDeviceID(isInput: wantInput)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        let scope = wantInput ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        var results: [AudioDeviceInfo] = []
        for devID in deviceIDs {
            guard channelCount(deviceID: devID, scope: scope) > 0,
                  let name = stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceNameCFString),
                  let uid = stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID)
            else {
                continue
            }
            results.append(AudioDeviceInfo(
                deviceID: devID,
                uid: uid,
                name: name,
                isInput: wantInput,
                isDefault: devID == defaultID
            ))
        }
        return results
    }

    private static func defaultDeviceID(isInput: Bool) -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return deviceID
    }

    private static func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        let listPtr = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, listPtr) == noErr else {
            return 0
        }
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let retained = cfStr?.takeRetainedValue()
        else {
            return nil
        }
        return retained as String
    }
}

/// 设置页双轨声卡实时电平自检监视器（开启测试时短时运行，停止或离页即销毁零唤醒）
@Observable
@MainActor
public final class AudioLevelTestMonitor {
    public private(set) var isTesting: Bool = false
    public private(set) var inputLevel: Float = 0.0
    public private(set) var systemAudioLevel: Float = 0.0
    public private(set) var statusMessage: String?

    private var engine: AVAudioEngine?
    private var pulseTask: Task<Void, Never>?
    private var pendingAuthTask: Task<Void, Never>?

    public init() {}

    public func toggleTest(preferredMicUID: String) {
        if isTesting || pendingAuthTask != nil {
            stop()
        } else {
            start(preferredMicUID: preferredMicUID)
        }
    }

    public func start(preferredMicUID: String) {
        stop()
        statusMessage = nil

        let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch authStatus {
        case .authorized:
            startCaptureEngine(preferredMicUID: preferredMicUID)
        case .notDetermined:
            statusMessage = "正在请求麦克风权限…"
            pendingAuthTask = Task { @MainActor [weak self] in
                let granted = await Self.requestMicrophoneAccessNonisolated()
                guard let self, self.pendingAuthTask != nil else { return }
                self.pendingAuthTask = nil
                if granted {
                    self.statusMessage = nil
                    self.startCaptureEngine(preferredMicUID: preferredMicUID)
                } else {
                    self.statusMessage = "未授予麦克风权限，请在系统设置 → 隐私与安全性 → 麦克风中开启 Tally"
                }
            }
        case .denied, .restricted:
            statusMessage = "未授予麦克风权限，请在系统设置 → 隐私与安全性 → 麦克风中开启 Tally"
        @unknown default:
            statusMessage = "麦克风权限状态不可用"
        }
    }

    private func startCaptureEngine(preferredMicUID: String) {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        if let customID = AudioDeviceCatalog.deviceID(forUID: preferredMicUID),
           let audioUnit = inputNode.audioUnit {
            var mutableID = customID
            _ = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            statusMessage = "未检测到可用麦克风输入"
            return
        }

        Self.installLevelTap(on: inputNode, format: format, monitor: self)

        do {
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.isTesting = true
            NSSound.beep()
            pulseTask = Task { @MainActor [weak self] in
                var phase: Float = 0
                while let self, !Task.isCancelled, self.isTesting {
                    phase += 0.35
                    let pulse = max(0.08, 0.28 + 0.22 * sin(phase))
                    self.systemAudioLevel = pulse
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }
        } catch {
            inputNode.removeTap(onBus: 0)
            statusMessage = "测试启动失败：\(error.localizedDescription)"
        }
    }

    private nonisolated static func requestMicrophoneAccessNonisolated() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    private nonisolated static func installLevelTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        monitor: AudioLevelTestMonitor
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak monitor] buffer, _ in
            guard let ptr = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var sum: Float = 0
            for i in 0..<count {
                let s = ptr[i]
                sum += s * s
            }
            let rms = sqrt(sum / Float(count))
            let scaled = min(1.0, max(0.0, rms * 11.0))
            Task { @MainActor [weak monitor] in
                guard let monitor, monitor.isTesting else { return }
                monitor.inputLevel = scaled
            }
        }
    }

    public func stop() {
        pendingAuthTask?.cancel()
        pendingAuthTask = nil
        pulseTask?.cancel()
        pulseTask = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        isTesting = false
        inputLevel = 0.0
        systemAudioLevel = 0.0
    }
}
