@preconcurrency import AVFoundation
import CoreAudio
import CoreMedia
import TallyMeetingCore
import TallySharedUI
import Foundation
@preconcurrency import ScreenCaptureKit

/// 标准化音频块（16kHz 单声道 Float32 PCM + 准确 RMS，统一喂给 SpeechAnalyzer / SFSpeechRecognizer / Whisper）
public struct SendablePCMChunk: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer
    public let monoSamples: [Float]
    public let sampleRate: Double
    public let rms: Float

    public init(buffer: AVAudioPCMBuffer, monoSamples: [Float], sampleRate: Double, rms: Float) {
        self.buffer = buffer
        self.monoSamples = monoSamples
        self.sampleRate = sampleRate
        self.rms = rms
    }
}

/// 独立双轨音频采集服务：
/// - 对方音轨（`.window`）：通过轻量级专用 `SCStream` 按应用进程精准隔离采集（支持 Electron/VoIP 子进程音频），绝不干扰主视频预览流；
/// - 我方音轨（`.mic`）：通过原生 `AVAudioEngine` 采集，免疫蓝牙切换与 SCStream 麦克风断流问题。
public final class ListenAudioCaptureService: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let audioQueue = DispatchQueue(label: "app.tally.listen.audio", qos: .userInteractive)
    private let stateLock = NSLock()

    private struct TrackPreprocessState {
        var hpPrevX: Float = 0
        var hpPrevY: Float = 0
    }

    private let standardFormat: AVAudioFormat
    private var appAudioStream: SCStream?
    private var windowConverter: AVAudioConverter?
    private var windowConverterInputFormat: AVAudioFormat?
    private var windowPreprocess = TrackPreprocessState()

    private var micEngine: AVAudioEngine?
    private var micConverter: AVAudioConverter?
    private var micConverterInputFormat: AVAudioFormat?
    private var micPreprocess = TrackPreprocessState()

    private var targetBundleID: String = ""
    private var targetPID: Int32?
    private var preferredDisplayID: UInt32?
    private var isWindowCaptureRunning = false
    private var isMicCaptureRunning = false

    public var onWindowPCM: (@Sendable (SendablePCMChunk) -> Void)?
    public var onMicPCM: (@Sendable (SendablePCMChunk) -> Void)?
    public var onStatusError: (@Sendable (String) -> Void)?

    public override init() {
        self.standardFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )!
        super.init()
    }

    public func startWindowAudioCapture(bundleID: String, pid: Int32?, displayID: UInt32?, standalone: Bool = false) async throws {
        await stopWindowAudioCapture()

        stateLock.withLock {
            targetBundleID = bundleID
            targetPID = pid
            preferredDisplayID = displayID
            isWindowCaptureRunning = true
            windowConverter = nil
            windowConverterInputFormat = nil
            windowPreprocess = TrackPreprocessState()
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.first { $0.processID == ownPID }

        let targetDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
        guard let display = targetDisplay else {
            throw NSError(
                domain: "app.tally.audio",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "未找到可用的显示器用于单应用音频采集。"]
            )
        }

        // 按应用匹配音频进程。只有独立听会可以使用整机声音。
        let matchedApps = content.applications.filter { app in
            if app.processID == ownPID { return false }
            if !bundleID.isEmpty && app.bundleIdentifier == bundleID { return true }
            if let pid, app.processID == pid { return true }
            return false
        }

        let filter: SCContentFilter
        if !standalone && matchedApps.isEmpty {
            throw NSError(domain: "app.tally.audio", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法定位应用声音，请重新选择有声音的窗口。"])
        }
        if !matchedApps.isEmpty {
            filter = SCContentFilter(display: display, including: matchedApps, exceptingWindows: [])
        } else {
            let excluded = ownApp.map { [$0] } ?? []
            filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        }

        let config = SCStreamConfiguration()
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.capturesAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        config.excludesCurrentProcessAudio = true

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        try await stream.startCapture()

        let stillRunning = stateLock.withLock { () -> Bool in
            guard isWindowCaptureRunning else { return false }
            appAudioStream = stream
            return true
        }
        if !stillRunning {
            try? await stream.stopCapture()
        }
    }

    public func stopWindowAudioCapture() async {
        let existing = stateLock.withLock { () -> SCStream? in
            isWindowCaptureRunning = false
            windowConverter = nil
            windowConverterInputFormat = nil
            let s = appAudioStream
            appAudioStream = nil
            return s
        }
        if let existing {
            try? await existing.stopCapture()
        }
    }

    public func startMicrophoneCapture(preferredDeviceUID: String = "") throws {
        stopMicrophoneCapture()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        if let customDevID = AudioDeviceCatalog.deviceID(forUID: preferredDeviceUID),
           let audioUnit = inputNode.audioUnit {
            var devID = customDevID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                DiagnosticLogger.app.warning("Failed to bind custom mic UID=\(preferredDeviceUID), falling back to default device (status=\(status))")
            }
        }
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(
                domain: "app.tally.audio",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "当前未检测到可用麦克风输入设备，请检查系统声音输入设置。"]
            )
        }

        let converter = AVAudioConverter(from: inputFormat, to: standardFormat)
        stateLock.withLock {
            isMicCaptureRunning = true
            micEngine = engine
            micConverter = converter
            micConverterInputFormat = inputFormat
        }

        inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            self?.processIncomingMicBuffer(buffer)
        }

        engine.prepare()
        try engine.start()
    }

    public func stopMicrophoneCapture() {
        let engine = stateLock.withLock { () -> AVAudioEngine? in
            isMicCaptureRunning = false
            micConverter = nil
            micConverterInputFormat = nil
            let e = micEngine
            micEngine = nil
            return e
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    public func stopAll() async {
        stopMicrophoneCapture()
        await stopWindowAudioCapture()
    }

    /// 按需抓取目标窗口或当前显示器画面做 OCR（独立听会未创建视频浮窗、或钉窗流尚未出帧时，自动优先命中目标窗口并排除 DingPin 自身浮层）
    public func captureOnDemandDisplayScreenshot(
        preferredBundleID: String = "",
        preferredWindowTitle: String = ""
    ) async -> CGImage? {
        let savedDisplayID = stateLock.withLock { preferredDisplayID }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else {
            return nil
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let normalizedBundle = preferredBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTitle = preferredWindowTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        if !normalizedBundle.isEmpty,
           normalizedBundle != "com.dingpin.desktop.full" {
            let candidates = content.windows.filter { win in
                guard win.owningApplication?.processID != ownPID else { return false }
                guard win.frame.width >= 120, win.frame.height >= 120 else { return false }
                return win.owningApplication?.bundleIdentifier == normalizedBundle
            }
            let matchedWindow: SCWindow? = {
                if !normalizedTitle.isEmpty,
                   let exact = candidates.first(where: { ($0.title ?? "") == normalizedTitle }) {
                    return exact
                }
                if !normalizedTitle.isEmpty,
                   let partial = candidates.first(where: { ($0.title ?? "").localizedCaseInsensitiveContains(normalizedTitle) }) {
                    return partial
                }
                return candidates.max(by: { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) })
            }()

            if let targetWindow = matchedWindow {
                let winFilter = SCContentFilter(desktopIndependentWindow: targetWindow)
                let winCfg = SCStreamConfiguration()
                winCfg.width = max(1, min(Int(targetWindow.frame.width * 2), 1920))
                winCfg.height = max(1, min(Int(targetWindow.frame.height * 2), 1200))
                winCfg.showsCursor = false
                if let img = try? await SCScreenshotManager.captureImage(contentFilter: winFilter, configuration: winCfg) {
                    return img
                }
            }
        }

        let ownApp = content.applications.first { $0.processID == ownPID }
        let mainDisplayID = CGMainDisplayID()
        let display = content.displays.first(where: { $0.displayID == savedDisplayID })
            ?? content.displays.first(where: { $0.displayID == mainDisplayID })
            ?? content.displays.first
        guard let display else { return nil }

        let excluded = ownApp.map { [$0] } ?? []
        let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = min(display.width, 1600)
        cfg.height = min(display.height, 1000)
        cfg.showsCursor = false

        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    // MARK: - SCStreamOutput & Conversion

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        let enabled = stateLock.withLock { isWindowCaptureRunning }
        guard enabled else { return }

        guard let pcmBuffer = makePCMBuffer(from: sampleBuffer) else { return }
        guard let converted = convertToStandard16kMono(pcmBuffer, isWindowTrack: true) else { return }
        let chunk = makeChunk(from: converted, isWindowTrack: true)
        let cb = stateLock.withLock { onWindowPCM }
        cb?(chunk)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let shouldReport = stateLock.withLock { () -> Bool in
            let wasRunning = isWindowCaptureRunning
            isWindowCaptureRunning = false
            appAudioStream = nil
            return wasRunning
        }
        if shouldReport {
            let cb = stateLock.withLock { onStatusError }
            cb?("窗口音频采集流意外中断：\(error.localizedDescription)")
        }
    }

    private func processIncomingMicBuffer(_ buffer: AVAudioPCMBuffer) {
        let enabled = stateLock.withLock { isMicCaptureRunning }
        guard enabled else { return }
        guard let converted = convertToStandard16kMono(buffer, isWindowTrack: false) else { return }
        let chunk = makeChunk(from: converted, isWindowTrack: false)
        let cb = stateLock.withLock { onMicPCM }
        cb?(chunk)
    }

    private func convertToStandard16kMono(_ inputBuffer: AVAudioPCMBuffer, isWindowTrack: Bool) -> AVAudioPCMBuffer? {
        let srcFormat = inputBuffer.format
        if srcFormat.sampleRate == standardFormat.sampleRate,
           srcFormat.channelCount == 1,
           srcFormat.commonFormat == .pcmFormatFloat32 {
            return inputBuffer
        }

        let converter: AVAudioConverter? = stateLock.withLock {
            if isWindowTrack {
                if windowConverter == nil || windowConverterInputFormat != srcFormat {
                    windowConverterInputFormat = srcFormat
                    windowConverter = AVAudioConverter(from: srcFormat, to: standardFormat)
                }
                return windowConverter
            } else {
                if micConverter == nil || micConverterInputFormat != srcFormat {
                    micConverterInputFormat = srcFormat
                    micConverter = AVAudioConverter(from: srcFormat, to: standardFormat)
                }
                return micConverter
            }
        }
        guard let converter else { return nil }

        let ratio = standardFormat.sampleRate / max(1.0, srcFormat.sampleRate)
        let targetFrameCapacity = AVAudioFrameCount(max(64, ceil(Double(inputBuffer.frameLength) * ratio) + 32))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: standardFormat, frameCapacity: targetFrameCapacity) else {
            return nil
        }

        final class InputFeedBox: @unchecked Sendable {
            var consumed = false
            let buffer: AVAudioPCMBuffer
            init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        }
        let feedBox = InputFeedBox(inputBuffer)
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if feedBox.consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            feedBox.consumed = true
            outStatus.pointee = .haveData
            return feedBox.buffer
        }
        guard status != .error, error == nil, outputBuffer.frameLength > 0 else {
            return nil
        }
        return outputBuffer
    }

    private func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }
        guard let avFormat = AVAudioFormat(streamDescription: asbdPtr) else {
            return nil
        }
        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: avFormat, frameCapacity: AVAudioFrameCount(numSamples)) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(numSamples)

        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(numSamples),
            into: pcmBuffer.mutableAudioBufferList
        )
        guard status == noErr else { return nil }
        return pcmBuffer
    }

    private func makeChunk(from monoFloatBuffer: AVAudioPCMBuffer, isWindowTrack: Bool) -> SendablePCMChunk {
        let count = Int(monoFloatBuffer.frameLength)
        var samples: [Float] = []
        var rms: Float = 0

        let outBuffer = AVAudioPCMBuffer(
            pcmFormat: standardFormat,
            frameCapacity: AVAudioFrameCount(max(1, count))
        ) ?? monoFloatBuffer

        if let srcData = monoFloatBuffer.floatChannelData?[0], count > 0 {
            outBuffer.frameLength = AVAudioFrameCount(count)
            let dstData = outBuffer.floatChannelData?[0]
            samples = [Float](repeating: 0, count: count)

            var preprocess = stateLock.withLock {
                isWindowTrack ? windowPreprocess : micPreprocess
            }

            // 1. ~80Hz 一阶高通滤波（去除直流偏移与低频轰鸣），保持原始能量包络供 VAD 准确切句
            //    注：不在逐帧级别做 4x AGC（会造成字词间底噪抽吸并干扰 SenseVoice/Whisper），
            //    改由下游 STT 服务在整段切分后做温和的整段 RMS 归一化。
            let hpAlpha: Float = 0.969
            var outSumSq: Float = 0
            for i in 0..<count {
                let x = srcData[i]
                let y = hpAlpha * (preprocess.hpPrevY + x - preprocess.hpPrevX)
                preprocess.hpPrevX = x
                preprocess.hpPrevY = y
                let limited = LocalONNXModelCatalog.softLimit(y)
                samples[i] = limited
                dstData?[i] = limited
                outSumSq += limited * limited
            }
            rms = sqrt(outSumSq / Float(count))

            stateLock.withLock {
                if isWindowTrack {
                    windowPreprocess = preprocess
                } else {
                    micPreprocess = preprocess
                }
            }
        } else {
            outBuffer.frameLength = 0
        }

        return SendablePCMChunk(
            buffer: outBuffer,
            monoSamples: samples,
            sampleRate: outBuffer.format.sampleRate,
            rms: rms
        )
    }
}
