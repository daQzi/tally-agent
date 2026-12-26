@preconcurrency import AVFoundation
import Foundation
import Observation
@preconcurrency import Speech

/// Shared iOS Speech-to-Text engine used by both Agent voice-to-draft replies and Remote Keyboard voice input.
/// Fixes:
///  1. Requests both Microphone and Speech Recognition permissions before touching AVAudioEngine.
///  2. Validates inputNode hardware format (sampleRate > 0, channelCount > 0) and isolates audio tap off @MainActor.
///  3. Surfaces all Speech errors visibly instead of silently stopping.
///  4. Ends audio gracefully and waits up to 450ms for final transcript instead of immediately calling cancel().
///  5. Deactivates AVAudioSession on stop so remote playback (IOSAudioStreamPlayer) stays unaffected.
@MainActor
@Observable
public final class MobileVoiceInputEngine {
    public var isRecording: Bool = false
    public var audioLevel: Float = 0
    public var errorText: String?
    public var permissionDenied: Bool = false
    public var latestTranscript: String = ""

    private var audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var stopFinalizeTask: Task<Void, Never>?
    private var tapInstalled: Bool = false
    private var activeCallback: ((String, Bool) -> Void)?

    public init() {}

    public func start(onUpdate: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void) {
        stopImmediately(restoreSession: false)
        errorText = nil
        permissionDenied = false
        latestTranscript = ""
        activeCallback = onUpdate

        Task { @MainActor [weak self] in
            guard let self else { return }

            // 1. Microphone permission FIRST (prevents 0Hz format NSException crash on installTap).
            let micGranted = await Self.requestMicrophonePermission()
            guard micGranted else {
                self.permissionDenied = true
                self.errorText = L10nStore.shared.t("mobile.agent.voice_perm_denied")
                return
            }

            // 2. Speech recognition permission.
            let speechStatus = await Self.requestSpeechPermission()
            guard speechStatus == .authorized else {
                self.permissionDenied = true
                self.errorText = L10nStore.shared.t("mobile.agent.voice_perm_denied")
                return
            }

            self.beginAudioSession()
        }
    }

    public func stopGracefully() {
        guard isRecording else { return }
        stopFinalizeTask?.cancel()
        teardownAudioInput()
        recognitionRequest?.endAudio()

        // Allow up to 450ms for the recognizer to emit the final punctuated phrase before finishing.
        stopFinalizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            let finalText = self.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !finalText.isEmpty {
                self.activeCallback?(finalText, true)
            }
            self.finishCleanup(restoreSession: true)
        }
    }

    public func cancel() {
        stopImmediately(restoreSession: true)
    }

    private func stopImmediately(restoreSession: Bool) {
        stopFinalizeTask?.cancel()
        stopFinalizeTask = nil
        teardownAudioInput()
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        finishCleanup(restoreSession: restoreSession)
    }

    private func teardownAudioInput() {
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.reset()
        audioLevel = 0
    }

    private func finishCleanup(restoreSession: Bool) {
        stopFinalizeTask?.cancel()
        stopFinalizeTask = nil
        recognitionRequest = nil
        recognitionTask = nil
        activeCallback = nil
        isRecording = false
        audioLevel = 0
        if restoreSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func resolveRecognizer() -> SFSpeechRecognizer? {
        let candidates: [Locale] = [
            L10nStore.shared.effectiveLocale,
            Locale.current,
            Locale(identifier: "zh-CN"),
            Locale(identifier: "en-US"),
        ]
        var fallback: SFSpeechRecognizer?
        for loc in candidates {
            if let r = SFSpeechRecognizer(locale: loc) {
                if r.isAvailable { return r }
                if fallback == nil { fallback = r }
            }
        }
        return fallback
    }

    private func beginAudioSession() {
        guard let recognizer = resolveRecognizer() else {
            errorText = "当前系统不支持语音转写。"
            return
        }
        guard recognizer.isAvailable else {
            errorText = "语音识别暂不可用，请检查系统听写设置或网络。"
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorText = "麦克风会话初始化失败：\(error.localizedDescription)"
            return
        }

        audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorText = "麦克风输入格式无效，请检查设备音频路由。"
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = false
        }
        recognitionRequest = req

        Self.installAudioTap(on: inputNode, format: format, request: req) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.audioLevel = level
            }
        }
        tapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isRecording = true
        } catch {
            teardownAudioInput()
            errorText = "录音引擎启动失败：\(error.localizedDescription)"
            finishCleanup(restoreSession: true)
            return
        }

        recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errMessage = err?.localizedDescription
            let nsCode = (err as NSError?)?.code
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let text, !text.isEmpty {
                    self.latestTranscript = text
                    self.activeCallback?(text, isFinal)
                }
                if isFinal {
                    self.teardownAudioInput()
                    self.finishCleanup(restoreSession: true)
                } else if let errMessage {
                    // Ignore benign cancellation codes triggered during intentional stop.
                    if self.isRecording && nsCode != 216 && nsCode != 203 {
                        self.errorText = errMessage
                    }
                    self.teardownAudioInput()
                    self.finishCleanup(restoreSession: true)
                }
            }
        }
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            guard let channelData = buffer.floatChannelData?[0] else { return }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }
            var sum: Float = 0
            let step = max(1, frameLength / 64)
            var count = 0
            var i = 0
            while i < frameLength {
                let s = channelData[i]
                sum += s * s
                count += 1
                i += step
            }
            let rms = sqrt(sum / Float(max(1, count)))
            let normalized = min(1.0, max(0.0, rms * 9.0))
            onLevel(normalized)
        }
    }

    private nonisolated static func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                return true
            case .denied:
                return false
            case .undetermined:
                return await withCheckedContinuation { cont in
                    AVAudioApplication.requestRecordPermission { granted in
                        cont.resume(returning: granted)
                    }
                }
            @unknown default:
                return false
            }
        } else {
            return await withCheckedContinuation { cont in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    cont.resume(returning: granted)
                }
            }
        }
    }

    private nonisolated static func requestSpeechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined { return current }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }
}
