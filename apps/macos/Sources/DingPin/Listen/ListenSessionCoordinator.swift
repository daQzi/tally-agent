import AppKit
import DingPinCore
import Foundation

@MainActor
@Observable
public final class ListenSessionCoordinator {
    public let pinID: UUID
    public let isStandalone: Bool
    public var windowTitle: String
    public var appName: String
    public var bundleID: String

    public var isListening: Bool = false
    public var isStarting: Bool = false
    public private(set) var isFinishing = false
    private var summarizeWhenFinished = false
    public var micEnabled: Bool
    public var autoAnswerEnabled: Bool
    public var activeEngineBadge: String = "Apple 端侧"
    public var activeMode: ListenModePreset
    public var statusBanner: String = "点击“开始”零打扰监听本窗口声音与画面上下文"
    public var errorBanner: String?
    public var windowLevel: Float = 0
    public var micLevel: Float = 0
    public var elapsedClockText: String = "00:00"

    public var entries: [TranscriptEntry] = []
    // 浮窗只渲染最近的 400 条，较早的对话仍供整场总结和导出使用。
    private var earlierEntries: [TranscriptEntry] = []
    public var activeWindowPartial: TranscriptEntry?
    public var activeMicPartial: TranscriptEntry?
    // 本地预览只用于浮窗显示，不进入自动接话、总结或历史记录。
    private var localPreviews: [TranscriptSpeaker: TranscriptEntry] = [:]
    public var displayedWindowPartial: TranscriptEntry? { activeWindowPartial ?? localPreviews[.window] }
    public var displayedMicPartial: TranscriptEntry? { activeMicPartial ?? localPreviews[.mic] }
    public var cards: [CopilotAnswerCard] = []
    public var isStreamingAnswer: Bool = false
    public var latestScreenOCR: String = ""
    public var capturedScreenSnippets: [String] = []
    public var capturedScreenImages: [Data] = []
    public var isCapturingScreenContext: Bool = false
    public var customQuestionText: String = ""
    public var knowledgeSources: [KnowledgeSourceRecord] = []
    public var exportFeedback: String?
    public var onAICallCompleted: (@MainActor () -> Void)?
    public var onListeningStateChanged: (@MainActor (Bool) -> Void)?
    public var cloudManagedAIConfigProvider: (@MainActor () -> (baseURL: String, apiKey: String)?)?
    public var onTeleprompterEvent: (@MainActor (LiveQATeleprompterEvent) -> Void)?
    var canBeginListening: (@MainActor () -> Bool)?
    var onFinalBotUtterance: (@MainActor (TranscriptEntry) -> Void)?
    var onBotAudioDrained: (@MainActor () -> Void)?
    var onUtterance: (@MainActor (TranscriptEntry) -> Void)?
    var onSummary: (@MainActor (String) -> Void)?
    var summarizeWorkspace = false
    private var nextSessionIsNew = false
    private var cancelledStart = false
    private var liveStart = Date.distantFuture
    var liveEntries: [TranscriptEntry] { isListening ? entries.filter { $0.timestamp >= liveStart } : [] }
    var screenEnabled = false {
        didSet {
            guard !screenEnabled, oldValue else { return }
            resetScreenRead()
            latestVisualSpeakerName = nil
            clearCapturedScreenSnippets()
            answerTask?.cancel()
            isStreamingAnswer = false
        }
    }
    public var onStealthChanged: (@MainActor () -> Void)?
    public var onSilenceAutoStopped: (@MainActor () -> Void)?

    // 资料、背景与历史管理状态（主要在独立 ListenHubWindow 中管理）
    public var answerLength: ListenAnswerLength
    public var seminarStrictMode: Bool
    public var preBriefNotes: String
    public var userNotepadText: String = ""
    public var customDictionaryTerms: [String]
    public var customActionButtons: [CustomListenActionButton]
    public var pastSessions: [MeetingSessionRecord] = []
    public var pastSearchQuery: String = ""
    public var pastSearchHits: [PastMeetingHit] = []
    public var selectedPastSessionID: String?
    public var selectedPastSessionTranscripts: [TranscriptEntry] = []
    public var isPushingWebhook: Bool = false

    private weak var captureController: CaptureStreamController?
    private let ocrService: OCREyedropperService
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var ocrGeneration: UInt64 = 0
    @ObservationIgnored private var lastScreenRead: (sequence: UInt64, luma: [UInt8]?, text: String, at: Date)?
    private let knowledgeStore: LocalKnowledgeFTSStore
    // 同一气泡先写入、后合并；避免两条音轨几乎同时返回时，旧内容最后落盘。
    private let transcriptWrites = DispatchQueue(label: "app.tally.listen.transcripts", qos: .utility)
    private let reasoningRouter: ReasoningRouter
    private let keychainStore: KeychainSecretStore
    private let permissionManager: PermissionManager
    private let webhookDispatcher: WebhookDispatcher
    private let configProvider: @MainActor () -> ListenSettingsConfig
    private let webhookConfigProvider: @MainActor () -> WebhookConfig
    private let updateListenConfig: @MainActor ((inout ListenSettingsConfig) -> Void) -> Void

    private let echoGuard = MicEchoGuard()
    private let autoGate = AutoAnswerGate()
    private let audioCapture = ListenAudioCaptureService()
    private let speechService: SpeechTranscriptionService
    private let speakerTracker = RemoteSpeakerTracker()
    private let visualSpeakerService: ActiveSpeakerVisualService

    private var latestVisualSpeakerName: String?
    private var latestVisualSpeakerDetectedAt: Date = .distantPast
    private var isDetectingVisualSpeaker: Bool = false

    private var sessionStartDate: Date?
    private var pausedAt: Date?
    private var accumulatedElapsedBeforePause: TimeInterval = 0
    private var currentSessionID: String = UUID().uuidString
    private var tickerTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?
    private var speculativePrefetchTask: Task<Void, Never>?
    private var cachedSpeculativePrefetch: (query: String, hits: [KnowledgeChunkMatch], fetchedAt: Date)?
    private var tickCounter: Int = 0
    private var lastSpeechActivityAt: Date = Date()
    private var lastWindowLevelAt: Date = .distantPast
    private var lastMicLevelAt: Date = .distantPast
    private var lastCommittedBubbleUpdatedAt: Date = .distantPast
    private var silenceAutoStopMinutesProvider: @MainActor () -> Int = { 15 }

    public init(
        pinID: UUID,
        isStandalone: Bool = false,
        windowTitle: String,
        appName: String,
        bundleID: String,
        captureController: CaptureStreamController?,
        ocrService: OCREyedropperService,
        knowledgeStore: LocalKnowledgeFTSStore,
        reasoningRouter: ReasoningRouter,
        keychainStore: KeychainSecretStore,
        permissionManager: PermissionManager,
        webhookDispatcher: WebhookDispatcher,
        configProvider: @escaping @MainActor () -> ListenSettingsConfig,
        webhookConfigProvider: @escaping @MainActor () -> WebhookConfig,
        updateListenConfig: @escaping @MainActor ((inout ListenSettingsConfig) -> Void) -> Void
    ) {
        self.pinID = pinID
        self.isStandalone = isStandalone
        self.windowTitle = windowTitle
        self.appName = appName
        self.bundleID = bundleID
        self.captureController = captureController
        self.ocrService = ocrService
        self.knowledgeStore = knowledgeStore
        self.reasoningRouter = reasoningRouter
        self.keychainStore = keychainStore
        self.permissionManager = permissionManager
        self.webhookDispatcher = webhookDispatcher
        self.configProvider = configProvider
        self.webhookConfigProvider = webhookConfigProvider
        self.updateListenConfig = updateListenConfig

        let cfg = configProvider()
        self.micEnabled = isStandalone && cfg.micDualTrackEnabled
        self.autoAnswerEnabled = isStandalone && cfg.autoAnswerEnabled
        self.activeMode = cfg.resolvedMode(id: cfg.defaultModeId)
        self.answerLength = cfg.answerLength
        self.seminarStrictMode = cfg.seminarStrictMode
        self.preBriefNotes = cfg.preBriefNotes
        self.customDictionaryTerms = cfg.customDictionaryTerms
        self.customActionButtons = cfg.customActionButtons
        self.activeEngineBadge = cfg.sttEngine.shortLabel
        self.speechService = SpeechTranscriptionService(echoGuard: echoGuard)
        self.visualSpeakerService = ActiveSpeakerVisualService(ocrService: ocrService)
        if isStandalone {
            self.statusBanner = "点击「开始」录制本场会议系统声音与麦克风，结束后一键生成结构化会议总结"
        }
        reloadKnowledgeSources()
        reloadPastSessions()
    }

    public func updateWindowMetadata(title: String, appName: String) {
        self.windowTitle = title
        self.appName = appName
    }

    public func attachCaptureController(_ controller: CaptureStreamController) {
        if captureController !== controller { resetScreenRead() }
        self.captureController = controller
    }

    public func setSilenceAutoStopMinutesProvider(_ provider: @escaping @MainActor () -> Int) {
        self.silenceAutoStopMinutesProvider = provider
    }

    public func applyCalendarMeetingContext(_ meeting: CalendarMeetingItem, preBrief: String) {
        if !meeting.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            windowTitle = meeting.title
        }
        let cleaned = preBrief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            if preBriefNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                preBriefNotes = cleaned
            } else if !preBriefNotes.contains(cleaned) {
                preBriefNotes = String("\(cleaned)\n\n---\n\(preBriefNotes)".prefix(8000))
            }
            updateListenConfig { [notes = preBriefNotes] cfg in
                cfg.preBriefNotes = notes
            }
        }
        statusBanner = "已同步日程《\(meeting.title)》议程与参会人"
    }

    public func selectMode(_ mode: ListenModePreset) {
        activeMode = mode
        updateLocalPreview()
        statusBanner = mode.id == "study"
            ? "课程伴学 · 按 Esc 收起后继续听，结束时点「总结」生成课程笔记"
            : "已切换为【\(mode.name)】模式"
    }

    // MARK: - Listen Lifecycle

    public func toggleListening() {
        if isListening || isStarting {
            stopListening()
        } else {
            Task { await startListening() }
        }
    }

    public func startListening() async {
        guard !isClosed, !isListening, !isStarting, !isFinishing else { return }
        guard canBeginListening?() != false else { errorBanner = "助手正在使用这个窗口或应用声音"; return }
        if nextSessionIsNew {
            clearCurrentSession()
            userNotepadText = ""
            nextSessionIsNew = false
        }
        resetScreenRead()
        cancelledStart = false
        liveStart = Date()
        lastCommittedBubbleUpdatedAt = .distantPast
        isStarting = true
        pausedAt = nil
        errorBanner = nil
        exportFeedback = nil

        let config = configProvider()
        customDictionaryTerms = config.customDictionaryTerms
        if config.ambientNoAudioMode && isStandalone {
            if sessionStartDate == nil {
                sessionStartDate = Date()
            }
            tickCounter = 0
            lastSpeechActivityAt = Date()
            autoGate.reset()
            let sessionRecord = MeetingSessionRecord(
                id: currentSessionID,
                startedAt: sessionStartDate ?? Date(),
                endedAt: nil,
                windowTitle: windowTitle,
                appBundleId: bundleID,
                modeId: activeMode.id,
                summaryMarkdown: cards.last?.markdownAnswer ?? "",
                notepadText: userNotepadText
            )
            if onFinalBotUtterance == nil { saveHistory { try $0.saveMeetingSession(sessionRecord) } }
            micEnabled = false
            activeEngineBadge = "无声副驾"
            isListening = true
            isStarting = false
            statusBanner = "无声 AI 副驾已就绪（零采集声卡与麦克风，仅融合屏幕与本地资料问答）"
            onListeningStateChanged?(true)
            startTickerLoop()
            return
        }

        statusBanner = "正在初始化音轨与语音引擎..."
        var effectiveSTTConfig = config
        var sttKey = resolvedSTTAPIKey()
        if config.sttEngine == .openAICompatibleSTT,
           config.useTallyCloudManagedSTT,
           let managed = cloudManagedAIConfigProvider?(),
           !managed.apiKey.isEmpty {
            effectiveSTTConfig.sttBaseURL = managed.baseURL
            sttKey = managed.apiKey
        }
        let localONNXReady = effectiveSTTConfig.sttEngine == .localONNX && LocalONNXModelManager.isModelReady(modelID: effectiveSTTConfig.localONNXModelId)
        let needsAppleSpeech = effectiveSTTConfig.sttEngine == .appleNative
            || (effectiveSTTConfig.sttEngine == .openAICompatibleSTT && sttKey.isEmpty)
            || (effectiveSTTConfig.sttEngine == .localONNX && !localONNXReady)
        if needsAppleSpeech {
            let speechGranted = await permissionManager.requestSpeechRecognitionAccess()
            guard !isClosed, !cancelledStart else { isStarting = false; return }
            guard speechGranted else {
                isStarting = false
                errorBanner = "未获得「语音识别」权限，请在系统设置隐私中允许 Tally 后重试。"
                statusBanner = "等待授权语音识别权限"
                return
            }
        }

        var effectiveMic = micEnabled
        if effectiveMic {
            let micGranted = await permissionManager.requestMicrophoneAccess()
            guard !isClosed, !cancelledStart else { isStarting = false; return }
            if !micGranted {
                effectiveMic = false
                micEnabled = false
                errorBanner = "麦克风未授权，已自动切换为「仅窗口声音」单轨监听。"
            }
        }

        do {
            if sessionStartDate == nil {
                sessionStartDate = Date()
            }
            tickCounter = 0
            autoGate.reset()

            let sessionRecord = MeetingSessionRecord(
                id: currentSessionID,
                startedAt: sessionStartDate ?? Date(),
                endedAt: nil,
                windowTitle: windowTitle,
                appBundleId: bundleID,
                modeId: activeMode.id,
                summaryMarkdown: cards.last?.markdownAnswer ?? "",
                notepadText: userNotepadText
            )
            if onFinalBotUtterance == nil { saveHistory { try $0.saveMeetingSession(sessionRecord) } }

            wireSpeechCallbacks()
            if LocalONNXModelManager.isSpeakerModelInstalled() {
                if let embedder = await LocalONNXModelManager.loadSpeakerEmbedder() {
                    speakerTracker.setCustomEmbeddingExtractor { samples, sampleRate in
                        embedder.extractEmbedding(samples: samples, sampleRate: sampleRate)
                    }
                } else {
                    errorBanner = "CAM++ 声纹模型加载失败，已使用原生轻量声纹区分。"
                }
            }
            guard !isClosed, !cancelledStart else { throw CancellationError() }
            try await speechService.start(
                config: effectiveSTTConfig,
                apiKey: sttKey,
                enableMicrophone: effectiveMic,
                contextualStrings: customDictionaryTerms
            )

            guard !isClosed, !cancelledStart else { throw CancellationError() }
            let speech = speechService
            let diarizer = speakerTracker
            audioCapture.onWindowPCM = { chunk in
                diarizer.ingestWindowAudioSamples(chunk.monoSamples, rms: chunk.rms)
                speech.appendAudioChunk(chunk, speaker: .window)
            }
            audioCapture.onMicPCM = { chunk in
                speech.appendAudioChunk(chunk, speaker: .mic)
            }
            audioCapture.onStatusError = { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.errorBanner = msg
                }
            }

            let targetPID = captureController?.currentTargetPID()
            let displayID = captureController?.currentSpec().displayID
            guard !isClosed, !cancelledStart else { throw CancellationError() }
            try await audioCapture.startWindowAudioCapture(bundleID: bundleID, pid: targetPID, displayID: displayID, standalone: isStandalone)
            guard !isClosed, !cancelledStart else { throw CancellationError() }

            if effectiveMic {
                do {
                    try audioCapture.startMicrophoneCapture(preferredDeviceUID: config.preferredMicDeviceUID)
                } catch {
                    effectiveMic = false
                    micEnabled = false
                    errorBanner = "麦克风采集未就绪（\(error.localizedDescription)），已保持仅窗口声音监听。"
                }
            }

            lastSpeechActivityAt = Date()
            isListening = true
            isStarting = false
            onListeningStateChanged?(true)
            if activeMode.id == "study" {
                statusBanner = effectiveMic ? "课程伴学 · 麦克风已开启，按 Esc 收起后继续听" : "课程伴学 · 按 Esc 收起后继续听，结束时点「总结」生成课程笔记"
            } else if isStandalone {
                statusBanner = effectiveMic
                    ? "正在独立听会（系统声音 + 我）"
                    : "正在独立听会（系统声音）"
            } else {
                statusBanner = effectiveMic
                    ? "正在双轨听窗（对方 + 我）"
                    : "正在监听对方窗口声音"
            }
            startTickerLoop()
        } catch {
            speakerTracker.setCustomEmbeddingExtractor(nil)
            await audioCapture.stopAll()
            await speechService.stop()
            isStarting = false
            if cancelledStart { statusBanner = "已取消启动"; return }
            errorBanner = "启动听窗失败：\(error.localizedDescription)"
            statusBanner = "启动失败"
        }
    }

    /// Permanent removal, including while a permission prompt or local model load is in flight.
    func closeSession() {
        isClosed = true
        summarizeWorkspace = false
        summarizeWhenFinished = false
        answerTask?.cancel()
        speculativePrefetchTask?.cancel()
        stopListening()
    }

    func endWorkspaceSession() {
        nextSessionIsNew = true
        stopListening()
    }

    public func stopListening() {
        if isStarting { cancelledStart = true; return }
        guard isListening, !isFinishing else { return }
        isFinishing = true
        tickerTask?.cancel()
        tickerTask = nil
        answerTask?.cancel()
        answerTask = nil
        isStreamingAnswer = false

        let stoppedAt = Date()
        pausedAt = stoppedAt
        speechService.setLocalPreviewHandler(nil)
        localPreviews.removeAll()
        audioCapture.onWindowPCM = nil
        audioCapture.onMicPCM = nil
        audioCapture.onStatusError = nil
        isListening = false
        windowLevel = 0
        micLevel = 0
        statusBanner = "正在保存最后一句…"
        if summarizeWorkspace { summarizeWhenFinished = true }
        onListeningStateChanged?(false)

        Task { @MainActor in
            await audioCapture.stopAll()
            await speechService.stop()
            // 尾句回调沿用本轮开始前的时间偏移与声纹；不把等待推理的时间算进录音。
            if let started = sessionStartDate {
                accumulatedElapsedBeforePause += stoppedAt.timeIntervalSince(started)
                sessionStartDate = nil
            }
            speakerTracker.setCustomEmbeddingExtractor(nil)
            activeWindowPartial = nil
            activeMicPartial = nil
            isFinishing = false
            statusBanner = "已暂停监听 · 保留对话历史供随时追问"
            if onFinalBotUtterance != nil {
                onBotAudioDrained?()
                onBotAudioDrained = nil
                return
            }
            saveEndedSession(at: stoppedAt)
            if summarizeWhenFinished && !isClosed {
                summarizeWhenFinished = false
                summarizeMeeting()
            }
        }
    }

    private func saveEndedSession(at stoppedAt: Date) {
        let summary = cards.last?.markdownAnswer ?? ""
        let endedRecord = MeetingSessionRecord(
            id: currentSessionID,
            startedAt: stoppedAt.addingTimeInterval(-accumulatedElapsedBeforePause),
            endedAt: stoppedAt,
            windowTitle: windowTitle,
            appBundleId: bundleID,
            modeId: activeMode.id,
            summaryMarkdown: summary,
            notepadText: userNotepadText
        )
        saveHistory { try $0.saveMeetingSession(endedRecord) }
        reloadPastSessions()
    }

    public func clearCurrentSession() {
        guard !isFinishing else { return }
        answerTask?.cancel()
        isStreamingAnswer = false
        speechService.resetLocalSession()
        localPreviews.removeAll()
        earlierEntries.removeAll()
        entries.removeAll()
        activeWindowPartial = nil
        activeMicPartial = nil
        cards.removeAll()
        accumulatedElapsedBeforePause = 0
        pausedAt = nil
        sessionStartDate = isListening ? Date() : nil
        elapsedClockText = "00:00"
        currentSessionID = UUID().uuidString
        resetScreenRead()
        autoGate.reset()
        speakerTracker.reset()
        capturedScreenSnippets.removeAll()
        capturedScreenImages.removeAll()
        latestVisualSpeakerName = nil
        latestVisualSpeakerDetectedAt = .distantPast
        exportFeedback = "已开启全新会话画布"
    }

    /// 连续截屏入上下文：抓取当前画面真图与 OCR 文字并追加到上下文队列（最多保留 4 屏，提问时连同原图交给 AI）
    public func captureScreenContextFrame() {
        guard isStandalone || screenEnabled else { errorBanner = "请先开启盯屏"; return }
        let generation = ocrGeneration
        guard !isCapturingScreenContext else { return }
        isCapturingScreenContext = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isCapturingScreenContext = false }

            guard self.permissionManager.hasScreenRecordingAccess() else {
                self.errorBanner = "未获得屏幕录制权限，请在「系统设置 → 隐私与安全性 → 屏幕录制」允许 Tally 后重试。"
                return
            }

            var extracted = ""
            var capturedJPEG: Data?

            if let buf = self.captureController?.snapshotLatestPixelBuffer() {
                let encoded = await Task.detached(priority: .utility) {
                    PinWatchRuntime.encodeJPEG(from: buf.buffer, maxWidth: 960, quality: 0.68)
                }.value
                capturedJPEG = encoded
                extracted = await self.ocrService.extractText(from: buf, visionROI: nil)
            } else if self.isStandalone, let cgImage = await self.audioCapture.captureOnDemandDisplayScreenshot(
                preferredBundleID: self.isStandalone ? "" : self.bundleID,
                preferredWindowTitle: self.isStandalone ? "" : self.windowTitle
            ) {
                capturedJPEG = await Task.detached(priority: .utility) {
                    Self.encodeCGImageAsJPEG(cgImage, maxWidth: 960, quality: 0.68)
                }.value
                extracted = await self.ocrService.extractText(from: cgImage, visionROI: nil)
            }

            let cleaned = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard generation == self.ocrGeneration else { return }
            guard !cleaned.isEmpty || capturedJPEG != nil else {
                self.errorBanner = "无法获取当前屏幕画面（请检查是否已授权屏幕录制权限）。"
                return
            }

            if !cleaned.isEmpty {
                self.latestScreenOCR = cleaned
                if !self.capturedScreenSnippets.contains(cleaned) {
                    self.capturedScreenSnippets.append(cleaned)
                    if self.capturedScreenSnippets.count > 4 {
                        self.capturedScreenSnippets.removeFirst(self.capturedScreenSnippets.count - 4)
                    }
                }
            }
            if let capturedJPEG {
                self.capturedScreenImages.append(capturedJPEG)
                if self.capturedScreenImages.count > 4 {
                    self.capturedScreenImages.removeFirst(self.capturedScreenImages.count - 4)
                }
            }
            let totalCount = max(self.capturedScreenSnippets.count, self.capturedScreenImages.count)
            self.exportFeedback = "已抓拍第 \(totalCount) 屏画面（提问时将连同原图交给 AI 分析）"
        }
    }

    public func clearCapturedScreenSnippets() {
        capturedScreenSnippets.removeAll()
        capturedScreenImages.removeAll()
        exportFeedback = "已清空追加的连续截屏上下文"
    }

    /// 一键生成会议纪要或课程笔记并持久化至历史记录
    public func summarizeMeeting() {
        if isFinishing {
            summarizeWhenFinished = true
            return
        }
        guard !entries.isEmpty || activeWindowPartial != nil || activeMicPartial != nil
            || !userNotepadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorBanner = "还没有可总结的转写或速记，请先监听一段内容。"
            return
        }
        let summary = ListenSessionSummary(modeID: activeMode.id)
        autoGate.markManualTrigger(promptText: summary.instruction)
        launchCopilotResponse(
            questionSummary: summary.title,
            llmInstruction: summary.instruction,
            triggerReason: .manualAction,
            persistSummaryOnFinish: true
        )
    }

    /// 停止录音，等最后一段转写提交后再生成总结。
    public func stopAndSummarize() {
        if isListening {
            stopListening()
        }
        summarizeMeeting()
    }

    private func resolvedSTTAPIKey() -> String {
        let cfg = configProvider()
        let configured = cfg.resolvedSTTAPIKey()
        if !configured.isEmpty {
            return configured
        }
        let dedicated = keychainStore.readSecret(account: KeychainSecretStore.defaultSTTAccount)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !dedicated.isEmpty {
            return dedicated
        }
        return keychainStore.readActiveOpenAISecret(presetID: cfg.aiProviderPresetID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func speakerColorIndex(for clusterID: String?) -> Int {
        speakerTracker.colorIndex(for: clusterID)
    }

    /// 一键改名：更新声纹聚类、整场已有气泡、实时草稿与 SQLite 持久化记录
    public func renameRemoteSpeaker(clusterID: String?, entryID: UUID, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        let targetCluster = clusterID
            ?? entries.first(where: { $0.id == entryID })?.speakerClusterID
            ?? "spk-1"

        speakerTracker.renameCluster(clusterID: targetCluster, to: clean)

        for idx in earlierEntries.indices where earlierEntries[idx].speakerClusterID == targetCluster {
            earlierEntries[idx].speakerName = clean
        }
        for idx in entries.indices where entries[idx].speaker == .window {
            if entries[idx].id == entryID || entries[idx].speakerClusterID == targetCluster {
                entries[idx].speakerClusterID = targetCluster
                entries[idx].speakerName = clean
            }
        }
        if var partial = activeWindowPartial,
           partial.speakerClusterID == targetCluster || partial.speakerClusterID == nil {
            partial.speakerClusterID = targetCluster
            partial.speakerName = clean
            activeWindowPartial = partial
        }

        let sid = currentSessionID
        saveHistory { try $0.updateSpeakerNameInSession(sessionId: sid, clusterID: targetCluster, newName: clean) }
        exportFeedback = "已将说话人「\(clean)」应用于本场同声纹全部记录"
    }

    public func toggleAutoAnswer() {
        autoAnswerEnabled.toggle()
        let next = autoAnswerEnabled
        updateListenConfig { $0.autoAnswerEnabled = next }
        statusBanner = next ? "已开启停顿自动接话" : "已切换为静默手动模式"
    }

    public func setSilenceTailMs(_ ms: Int) {
        let clamped = max(1000, min(8000, ms))
        updateListenConfig { $0.silenceTailMs = clamped }
        statusBanner = String(format: "自动接话停顿触发已设为 %.1f 秒", Double(clamped) / 1000.0)
    }

    public func setAutoAnswerCooldownSeconds(_ secs: Double) {
        let clamped = max(5.0, min(60.0, secs))
        updateListenConfig { $0.autoAnswerCooldownSeconds = clamped }
        statusBanner = "自动接话最小冷却间隔已设为 \(Int(clamped)) 秒"
    }

    public var currentConfig: ListenSettingsConfig {
        configProvider()
    }

    public func disableMicrophoneImmediately() {
        micEnabled = false
        audioCapture.stopMicrophoneCapture()
        Task { @MainActor in
            await speechService.setMicrophoneEnabled(false)
        }
        if isListening {
            statusBanner = "已关闭麦克风（仅监听对方声音）"
        }
    }

    @discardableResult
    public func setMicrophoneEnabled(_ enabled: Bool) async -> Bool {
        if !enabled {
            disableMicrophoneImmediately()
            return false
        }

        let granted = await permissionManager.requestMicrophoneAccess()
        guard granted else {
            micEnabled = false
            errorBanner = "请先在「系统设置 -> 隐私与安全性 -> 麦克风」允许 Tally 才能启用我方混音。"
            return false
        }
        micEnabled = true
        await speechService.setMicrophoneEnabled(true)
        if isListening {
            do {
                let micUID = configProvider().preferredMicDeviceUID
                try audioCapture.startMicrophoneCapture(preferredDeviceUID: micUID)
                statusBanner = isStandalone
                    ? "正在独立听会（系统声音 + 我）"
                    : "正在双轨听窗（对方 + 我）"
            } catch {
                micEnabled = false
                errorBanner = "启动麦克风失败：\(error.localizedDescription)"
                return false
            }
        }
        return true
    }

    public func toggleMicrophone() {
        let next = !micEnabled
        if !next {
            disableMicrophoneImmediately()
            return
        }

        Task { @MainActor in
            _ = await setMicrophoneEnabled(true)
        }
    }

    public func setSTTEngine(_ engine: ListenSTTEngineKind) {
        updateListenConfig { $0.sttEngine = engine }
        activeEngineBadge = engine.shortLabel
        statusBanner = "语音引擎已切换为【\(engine.shortLabel)】（下次开听或重连生效）"
    }

    public func setSpeechLocaleIdentifier(_ locale: String) {
        updateListenConfig { $0.speechLocaleIdentifier = locale }
        statusBanner = "识别语言已切换为 \(locale)"
    }

    public func setPreferredProvider(_ provider: ReasoningProviderKind) {
        updateListenConfig { $0.preferredProvider = provider }
        statusBanner = "AI 回答模型已切换为【\(provider.rawValue)】"
    }

    public var isStealthShareHidden: Bool {
        configProvider().stealthShareHidden
    }

    public var allAvailableModes: [ListenModePreset] {
        configProvider().allModes
    }

    public func toggleStealthShareHidden() {
        let next = !configProvider().stealthShareHidden
        updateListenConfig { $0.stealthShareHidden = next }
        statusBanner = next ? "已开启屏幕共享隐身（与偏好设置同步，截图暂不可见）" : "已关闭屏幕共享隐身（与偏好设置同步，当前支持自由截屏）"
        onStealthChanged?()
    }

    // MARK: - Actions & Copilot

    public func triggerQuickAction(_ action: ListenQuickActionKind, focusEntry: TranscriptEntry? = nil) {
        let displaySummary: String
        let question: String
        var forceMermaid = false
        var useDeepBrainCLI = false

        switch action {
        case .answerNow:
            if let focusEntry {
                displaySummary = focusEntry.text
                question = "请结合上下文深入解释或替我拟定回复这句话：\(focusEntry.text)"
            } else if let latestWin = entries.last(where: { $0.speaker == .window }) {
                displaySummary = latestWin.text
                question = "请立刻针对对方最新发言提供高质量接话/回答建议：\(latestWin.text)"
            } else if let liveWin = activeWindowPartial, !liveWin.text.isEmpty {
                displaySummary = liveWin.text
                question = "请立刻针对对方刚说的话提供高质量接话/回答建议：\(liveWin.text)"
            } else {
                displaySummary = "怎么回答 / 下一步建议"
                question = "请结合当前窗口画面与资料，给出我下一步最适合发言或采取的建议。"
            }
        case .suggestFollowUp:
            displaySummary = "分析漏洞并推荐专业反问"
            question = "请审视对方刚表达的方案或需求，指出其中潜在前提假设、性能/合规风险或模糊地带，并推荐 2 个高质量、礼貌且切中要害的专业反问。"
        case .catchUpMissed:
            displaySummary = "刚才漏了啥？总结近期重点"
            question = "我刚才走了 30 秒神，请帮我迅速提炼过去 2 分钟左右的核心结论、各方分歧、最新决定和需要我关注的待办。"
        case .drawArchitecture:
            displaySummary = "画系统架构 / 时序图"
            question = "请结合最近讨论与当前屏幕内容，先用 1 句话总结核心流转逻辑，并生成一张清晰的 Mermaid 流程图或时序图（优先 flowchart LR/TD 或 sequenceDiagram）。"
            forceMermaid = true
        case .askCodebase:
            if let focusEntry {
                displaySummary = "核对代码库：\(focusEntry.text)"
                question = "请查阅当前绑定的本地代码库，给出相关文件路径、核心符号与精确解释：\(focusEntry.text)"
            } else if let latestWin = entries.last(where: { $0.speaker == .window }) {
                displaySummary = "核对代码库：\(latestWin.text)"
                question = "请只读查阅本地绑定代码库，核实当前讨论涉及的真实实现、文件名和行号依据：\(latestWin.text)"
            } else if !latestScreenOCR.isEmpty {
                displaySummary = "核对屏幕报错与代码实现"
                question = "请只读查阅本地绑定代码库，排查当前屏幕出现的符号/报错涉及哪几个文件与调用路径。"
            } else {
                displaySummary = "概览本地绑定代码库"
                question = "请只读概览本地绑定代码库的模块划分与关键入口文件。"
            }
            useDeepBrainCLI = true
        case .explainScreen:
            displaySummary = "帮我解释当前屏幕画面"
            question = "请重点读取当前窗口屏幕画面与报错/关键数字，解释现状并给出具体排查或操作建议。"
        case .extractTodos:
            displaySummary = "提炼本场待办清单"
            question = "请从对话、画面与我的随手速记中提取所有明确的待办事项（To-Do）、责任对象与时间要求，以 Markdown 清单输出。"
        case .draftFollowUpEmail:
            displaySummary = "起草会后跟进邮件"
            question = "请根据本场讨论核心结论、待办清单与我的随手速记，按专业得体的中文商务/研发口吻起草一封可直接发送的会后跟进邮件（含邮件主题、致意、确认事项与下一步时间线）。"
        }

        autoGate.markManualTrigger(promptText: question)
        launchCopilotResponse(
            questionSummary: displaySummary,
            llmInstruction: question,
            triggerReason: .manualAction,
            forceMermaidDiagram: forceMermaid,
            useDeepBrainCLI: useDeepBrainCLI
        )
    }

    public func triggerCustomAction(_ button: CustomListenActionButton) {
        let instruction = button.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        let prompt = "请严格按用户自定义的【\(button.label)】指令执行：\(instruction)"
        autoGate.markManualTrigger(promptText: prompt)
        launchCopilotResponse(
            questionSummary: button.label,
            llmInstruction: prompt,
            triggerReason: .manualAction,
            forceMermaidDiagram: false,
            useDeepBrainCLI: button.useDeepBrainCLI
        )
    }

    public func setAnswerLength(_ length: ListenAnswerLength) {
        answerLength = length
        updateListenConfig { $0.answerLength = length }
        statusBanner = "回答长度已切换为【\(length.displayName)】"
    }

    public func toggleSeminarStrictMode() {
        seminarStrictMode.toggle()
        let next = seminarStrictMode
        updateListenConfig { $0.seminarStrictMode = next }
        statusBanner = next ? "已开启严格资料模式：仅依据绑定资料与画面作答" : "已关闭严格资料模式"
    }

    public func savePreBriefNotes(_ notes: String) {
        let capped = String(notes.prefix(8000))
        preBriefNotes = capped
        updateListenConfig { $0.preBriefNotes = capped }
        exportFeedback = "已保存会前背景卡（\(capped.count) / 8000 字）"
    }

    public func addDictionaryTerms(rawInput: String) {
        let separators = CharacterSet(charactersIn: ",，、;\n")
        let additions = rawInput
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !additions.isEmpty else { return }
        var updated = customDictionaryTerms
        for term in additions where !updated.contains(term) {
            updated.append(term)
        }
        customDictionaryTerms = Array(updated.prefix(80))
        let snapshot = customDictionaryTerms
        updateListenConfig { $0.customDictionaryTerms = snapshot }
        speechService.updateContextualStrings(snapshot)
        exportFeedback = "已向语音词典添加 \(additions.count) 个专有名词"
    }

    public func removeDictionaryTerm(_ term: String) {
        customDictionaryTerms.removeAll { $0 == term }
        let snapshot = customDictionaryTerms
        updateListenConfig { $0.customDictionaryTerms = snapshot }
        speechService.updateContextualStrings(snapshot)
    }

    public func addCustomActionButton(label: String, instruction: String, useDeepBrainCLI: Bool) {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLabel.isEmpty, !cleanInstruction.isEmpty else { return }
        let item = CustomListenActionButton(label: cleanLabel, instruction: cleanInstruction, useDeepBrainCLI: useDeepBrainCLI)
        customActionButtons.append(item)
        let snapshot = customActionButtons
        updateListenConfig { $0.customActionButtons = snapshot }
        exportFeedback = "已新增自定义按钮【\(cleanLabel)】"
    }

    public func removeCustomActionButton(id: UUID) {
        customActionButtons.removeAll { $0.id == id }
        let snapshot = customActionButtons
        updateListenConfig { $0.customActionButtons = snapshot }
    }

    public private(set) var historyError: String?
    public private(set) var saveError: String?
    public private(set) var moreSessions = false
    public private(set) var moreLines = false
    public private(set) var lineOffset = 0
    public private(set) var highlightedLine: UUID?
    public private(set) var loadingLines = false
    public private(set) var loadingSessions = false
    public private(set) var selectedRecord: MeetingSessionRecord?
    private var searchTask: Task<Void, Never>?
    private var listGeneration = 0
    private var lineGeneration = 0

    // Queue reads behind pending writes, including the last utterance at stop.
    private func historyOperation<T: Sendable>(
        _ work: @escaping @Sendable (LocalKnowledgeFTSStore) throws -> T,
        completion: @escaping @MainActor (Result<T, Error>) -> Void
    ) {
        let store = knowledgeStore
        transcriptWrites.async {
            let result = Result { try work(store) }
            Task { @MainActor in completion(result) }
        }
    }

    private func saveHistory(_ work: @escaping @Sendable (LocalKnowledgeFTSStore) throws -> Void) {
        historyOperation(work) { [weak self] result in
            if case let .failure(error) = result {
                self?.saveError = "保存失败，请先导出当前记录：\(error.localizedDescription)"
                self?.exportFeedback = self?.saveError
            }
        }
    }

    public func reloadPastSessions(more: Bool = false) {
        if more && (loadingSessions || !moreSessions) { return }
        loadingSessions = true
        historyError = nil
        listGeneration += 1
        let generation = listGeneration
        let cursor = more ? pastSessions.last : nil
        historyOperation({ try $0.listMeetingSessions(limit: 31, after: cursor) }) { [weak self] result in
            guard let self, generation == self.listGeneration else { return }
            self.loadingSessions = false
            do {
                let records = try result.get()
                self.moreSessions = records.count > 30
                self.pastSessions = (more ? self.pastSessions : []) + Array(records.prefix(30))
            } catch { self.historyError = error.localizedDescription }
        }
    }

    public func searchPastMeetings(_ query: String) {
        searchTask?.cancel()
        pastSearchQuery = query
        pastSearchHits = []
        historyError = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            self?.historyOperation({ try $0.searchAcrossPastMeetings(query: trimmed, limit: 12) }) { [weak self] result in
                guard let self, self.pastSearchQuery == query else { return }
                do { self.pastSearchHits = try result.get() }
                catch { self.historyError = error.localizedDescription }
            }
        }
    }

    public func deletePastSession(id: String) {
        historyOperation({ try $0.deleteMeetingSession(id: id) }) { [weak self] result in
            guard let self else { return }
            if case let .failure(error) = result { self.historyError = error.localizedDescription; return }
            if self.selectedPastSessionID == id {
                self.lineGeneration += 1
                self.loadingLines = false
                self.selectedPastSessionID = nil
                self.selectedRecord = nil
                self.selectedPastSessionTranscripts = []
            }
            self.reloadPastSessions()
            self.searchPastMeetings(self.pastSearchQuery)
        }
    }

    public func selectPastSession(_ session: MeetingSessionRecord) {
        loadLines(id: session.id)
    }

    public func openHit(_ hit: PastMeetingHit) {
        searchPastMeetings("")
        loadLines(id: hit.sessionId, hit: hit)
    }

    public func pageLines(back: Bool) {
        guard let id = selectedPastSessionID, !loadingLines else { return }
        loadLines(id: id, offset: back ? max(0, lineOffset - 250) : lineOffset + 250)
    }

    public func retryHistory() {
        reloadPastSessions()
        if !pastSearchQuery.isEmpty { searchPastMeetings(pastSearchQuery) }
        else if let id = selectedPastSessionID { loadLines(id: id, offset: lineOffset) }
    }

    private func loadLines(id: String, offset: Int = 0, hit: PastMeetingHit? = nil) {
        historyError = nil
        lineGeneration += 1
        let generation = lineGeneration
        loadingLines = true
        if selectedPastSessionID != id {
            selectedRecord = nil
            selectedPastSessionTranscripts = []
            lineOffset = 0
        }
        selectedPastSessionID = id
        historyOperation({ store in
            guard let session = try store.listMeetingSessions(limit: 1, id: id).first else {
                throw LocalKnowledgeStoreError.stepFailed("会议已删除，请刷新")
            }
            let target = try hit.map { try store.transcriptOffset(for: $0) }
            let start = target.map { max(0, $0 - 4) } ?? offset
            let rows = try store.fetchTranscriptLines(sessionId: id, limit: 251, offset: start)
            return (session, start, rows, target.map { $0 - start })
        }) { [weak self] result in
            guard let self, self.lineGeneration == generation else { return }
            self.loadingLines = false
            do {
                let (session, start, rows, index) = try result.get()
                self.selectedRecord = session
                self.lineOffset = start
                self.moreLines = rows.count > 250
                self.selectedPastSessionTranscripts = Array(rows.prefix(250))
                self.highlightedLine = index.flatMap { rows.indices.contains($0) ? rows[$0].id : nil }
            } catch { self.historyError = error.localizedDescription }
        }
    }

    public func pushSummaryToWebhook() {
        guard !isPushingWebhook else { return }
        isPushingWebhook = true
        let webhookCfg = webhookConfigProvider()
        let headline = cards.last?.questionSummary ?? "《\(windowTitle)》听窗纪要与跟进"
        let body = renderFullMarkdownNote()
        let title = "Tally 听窗 · \(appName)"

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPushingWebhook = false }
            let result = await self.webhookDispatcher.sendNote(
                title: title,
                headline: headline,
                bodyExcerpt: body,
                config: webhookCfg
            )
            switch result {
            case let .success(msg):
                self.exportFeedback = "纪要已直连推送：\(msg)"
            case let .failure(err):
                self.errorBanner = err.localizedDescription
            }
        }
    }

    public func submitCustomQuestion() {
        let trimmed = customQuestionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        customQuestionText = ""

        switch trimmed {
        case "/图", "/draw", "/架构":
            triggerQuickAction(.drawArchitecture)
            return
        case "/代码", "/code":
            triggerQuickAction(.askCodebase)
            return
        case "/总结":
            summarizeMeeting()
            return
        case "/漏", "/recap":
            triggerQuickAction(.catchUpMissed)
            return
        case "/反问", "/followup":
            triggerQuickAction(.suggestFollowUp)
            return
        case "/待办", "/todo", "/todos":
            triggerQuickAction(.extractTodos)
            return
        case "/邮件", "/email":
            triggerQuickAction(.draftFollowUpEmail)
            return
        case "/画面", "/看图":
            triggerQuickAction(.explainScreen)
            return
        default:
            break
        }

        autoGate.markManualTrigger(promptText: trimmed)
        launchCopilotResponse(questionSummary: trimmed, triggerReason: .manualAction)
    }

    public func toggleTodo(for entryID: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == entryID }) else { return }
        entries[idx].isTodo.toggle()
        exportFeedback = entries[idx].isTodo ? "已将该句标为待办（导出笔记时自动列入任务清单）" : "已取消待办标记"
    }

    public func addManualNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let elapsed = accumulatedElapsedBeforePause + (sessionStartDate.map { (pausedAt ?? Date()).timeIntervalSince($0) } ?? 0)
        commitEntry(TranscriptEntry(elapsedSeconds: elapsed, speaker: .note, text: trimmed, isFinal: true, isTodo: false))
    }

    // MARK: - Knowledge Base

    public func reloadKnowledgeSources() {
        knowledgeSources = (try? knowledgeStore.listKnowledgeSources()) ?? []
    }

    public func importKnowledgeFiles(urls: [URL]) {
        var addedCount = 0
        var lastErr: String?
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                _ = try LocalKnowledgeIndexer.importFile(at: url, into: knowledgeStore)
                addedCount += 1
            } catch {
                lastErr = error.localizedDescription
            }
        }
        reloadKnowledgeSources()
        if let lastErr {
            errorBanner = lastErr
        }
        if addedCount > 0 {
            exportFeedback = "已成功建立 \(addedCount) 份资料的本地 FTS5 索引"
        }
    }

    public func importPastedKnowledge(title: String, content: String) {
        do {
            _ = try LocalKnowledgeIndexer.importPastedNote(title: title, content: content, into: knowledgeStore)
            reloadKnowledgeSources()
            exportFeedback = "已将「\(title.isEmpty ? "随手备忘" : title)」加入本地知识库"
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteKnowledgeSource(id: String) {
        try? knowledgeStore.deleteKnowledgeSource(id: id)
        reloadKnowledgeSources()
    }

    // MARK: - Obsidian Export

    public func renderFullMarkdownNote() -> String {
        let record = MeetingSessionRecord(
            id: currentSessionID,
            startedAt: sessionStartDate ?? Date(),
            endedAt: isListening ? nil : Date(),
            windowTitle: windowTitle,
            appBundleId: bundleID,
            modeId: activeMode.id,
            summaryMarkdown: cards.last?.markdownAnswer ?? ""
        )
        return ObsidianNoteExporter.renderMarkdown(
            session: record,
            modeName: activeMode.name,
            transcripts: earlierEntries + entries,
            answers: cards,
            summaryMarkdown: cards.last?.markdownAnswer ?? "",
            notepadText: userNotepadText
        )
    }

    public func copyMarkdownNoteToPasteboard() {
        let md = renderFullMarkdownNote()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: .string)
        exportFeedback = "已复制完整 Obsidian Markdown 速记到剪贴板"
    }

    @discardableResult
    public func saveObsidianMarkdownToDisk() -> URL? {
        let config = configProvider()
        let dirURL: URL
        if !config.obsidianExportDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dirURL = URL(fileURLWithPath: (config.obsidianExportDirectory as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
            dirURL = docs.appendingPathComponent("Tally Notes", isDirectory: true)
        }

        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let record = MeetingSessionRecord(
                id: currentSessionID,
                startedAt: sessionStartDate ?? Date(),
                endedAt: Date(),
                windowTitle: windowTitle,
                appBundleId: bundleID,
                modeId: activeMode.id,
                summaryMarkdown: ""
            )
            let fileURL = dirURL.appendingPathComponent(ObsidianNoteExporter.suggestedFilename(for: record))
            try renderFullMarkdownNote().write(to: fileURL, atomically: true, encoding: .utf8)
            exportFeedback = "已保存到 \(fileURL.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            return fileURL
        } catch {
            errorBanner = "保存 Markdown 文件失败：\(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Private Internals

    private func scheduleSpeculativeKnowledgePrefetch(for partialText: String) {
        let cfg = configProvider()
        guard cfg.interviewSpeculativePrefetch else { return }
        let cleaned = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 8 else { return }

        speculativePrefetchTask?.cancel()
        let store = knowledgeStore
        speculativePrefetchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            let hits = await Task.detached(priority: .utility) {
                (try? store.searchKnowledge(query: cleaned, limit: 4)) ?? []
            }.value
            guard !Task.isCancelled else { return }
            self.cachedSpeculativePrefetch = (query: cleaned, hits: hits, fetchedAt: Date())
        }
    }

    /// 消费最近 8 秒内的面试增量 RAG 预检索缓存，节省触发首字延迟
    public func consumeSpeculativePrefetch(for query: String) -> [KnowledgeChunkMatch]? {
        guard let cached = cachedSpeculativePrefetch else { return nil }
        guard Date().timeIntervalSince(cached.fetchedAt) <= 8.0 else {
            cachedSpeculativePrefetch = nil
            return nil
        }
        let loweredQuery = query.lowercased()
        let cachedHead = String(cached.query.prefix(12)).lowercased()
        guard !cachedHead.isEmpty,
              loweredQuery.contains(cachedHead) || cached.query.lowercased().contains(String(loweredQuery.prefix(12)))
        else {
            return nil
        }
        cachedSpeculativePrefetch = nil
        return cached.hits
    }

    private func activeVisualSpeakerHint() -> String? {
        guard Date().timeIntervalSince(latestVisualSpeakerDetectedAt) <= 4.0 else { return nil }
        return latestVisualSpeakerName
    }

    private func updateLocalPreview() {
        localPreviews.removeAll()
        guard activeMode.id == "meeting" else {
            speechService.setLocalPreviewHandler(nil)
            return
        }
        speechService.setLocalPreviewHandler { [weak self] speaker, preview in
            guard let self, self.isListening else { return }
            self.localPreviews[speaker] = preview
        }
    }

    private func wireSpeechCallbacks() {
        updateLocalPreview()
        speechService.onTranscriptCommitted = { [weak self] entry in
            guard let self else { return }
            let resolved = entry.speaker == .window
                ? self.speakerTracker.resolveCurrentSpeaker(visualNameHint: self.activeVisualSpeakerHint())
                : nil
            let adjusted = TranscriptEntry(
                id: entry.id,
                timestamp: entry.timestamp,
                elapsedSeconds: self.accumulatedElapsedBeforePause + entry.elapsedSeconds,
                speaker: entry.speaker,
                text: entry.text,
                isFinal: true,
                isTodo: entry.isTodo,
                speakerClusterID: resolved?.clusterID,
                speakerName: resolved?.displayName
            )
            if entry.speaker == .window {
                self.autoGate.ingestWindowSpeech(entry.text, isFinal: true)
                self.activeWindowPartial = nil
            } else if entry.speaker == .mic {
                self.activeMicPartial = nil
            }
            if let bot = self.onFinalBotUtterance {
                self.lastSpeechActivityAt = Date()
                self.entries = [adjusted]
                bot(adjusted)
            } else {
                self.commitEntry(adjusted)
                if self.isListening { self.onUtterance?(adjusted) }
            }
        }

        speechService.onPartialChanged = { [weak self] speaker, partial in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let resolved = (speaker == .window && partial != nil)
                    ? self.speakerTracker.resolveCurrentSpeaker(visualNameHint: self.activeVisualSpeakerHint())
                    : nil
                let adjusted = partial.map {
                    TranscriptEntry(
                        id: $0.id,
                        timestamp: $0.timestamp,
                        elapsedSeconds: self.accumulatedElapsedBeforePause + $0.elapsedSeconds,
                        speaker: $0.speaker,
                        text: $0.text,
                        isFinal: false,
                        isTodo: false,
                        speakerClusterID: resolved?.clusterID,
                        speakerName: resolved?.displayName
                    )
                }
                if speaker == .window {
                    self.activeWindowPartial = adjusted
                    if let text = partial?.text {
                        self.autoGate.ingestWindowSpeech(text, isFinal: false)
                        if self.isStandalone { self.scheduleSpeculativeKnowledgePrefetch(for: text) }
                    }
                } else if speaker == .mic {
                    self.activeMicPartial = adjusted
                }
            }
        }

        speechService.onAudioLevel = { [weak self] speaker, rms in
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                let scaled = min(1.0, max(0, rms * 10.0))
                let now = Date()
                if scaled > 0.03 { self.lastSpeechActivityAt = now }
                if speaker == .window {
                    self.lastWindowLevelAt = now
                    self.windowLevel = scaled
                } else if speaker == .mic {
                    self.lastMicLevelAt = now
                    self.micLevel = scaled
                }
            }
        }

        speechService.onEngineStatusChanged = { [weak self] badge in
            Task { @MainActor [weak self] in
                self?.activeEngineBadge = badge
            }
        }

        speechService.onErrorMessage = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.statusBanner = msg
            }
        }
    }

    private func commitEntry(_ entry: TranscriptEntry) {
        let now = Date()
        lastSpeechActivityAt = now

        if let lastIndex = entries.indices.last,
           let mergedText = AdaptiveSpeechSegmenter.mergedConsecutiveBubbleText(
               last: entries[lastIndex],
               lastUpdatedAt: lastCommittedBubbleUpdatedAt,
               incoming: entry,
               now: now,
               latestCardCreatedAt: cards.last?.createdAt
           ) {
            entries[lastIndex].text = mergedText
            lastCommittedBubbleUpdatedAt = now
            let updatedEntry = entries[lastIndex]
            let sid = currentSessionID
            saveHistory { try $0.updateTranscriptLineText(sessionId: sid, entry: updatedEntry) }
            return
        }

        entries.append(entry)
        lastCommittedBubbleUpdatedAt = now
        if entries.count > 400 {
            earlierEntries.append(contentsOf: entries.prefix(entries.count - 400))
            entries.removeFirst(entries.count - 400)
        }
        let sid = currentSessionID
        saveHistory { try $0.appendTranscriptLine(sessionId: sid, entry: entry) }
    }

    private func startTickerLoop() {
        tickerTask?.cancel()
        tickerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isListening {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, self.isListening else { break }

                if let started = self.sessionStartDate {
                    let secs = max(0, Int(self.accumulatedElapsedBeforePause + Date().timeIntervalSince(started)))
                    self.elapsedClockText = String(format: "%02d:%02d", secs / 60, secs % 60)
                }

                // 静音尾巴自动接话判定
                let cfg = self.configProvider()
                // 视频停止播放后可能不再收到任何 PCM，不能用旧音量反复刷新最后发声时间。
                let now = Date()
                if now.timeIntervalSince(self.lastWindowLevelAt) > 0.5 { self.windowLevel = 0 }
                if now.timeIntervalSince(self.lastMicLevelAt) > 0.5 { self.micLevel = 0 }

                let autoStopMins = self.silenceAutoStopMinutesProvider()
                if autoStopMins > 0,
                   !cfg.ambientNoAudioMode,
                   !self.entries.isEmpty,
                   Date().timeIntervalSince(self.lastSpeechActivityAt) >= TimeInterval(autoStopMins * 60) {
                    if self.isStandalone { self.stopAndSummarize() } else { self.stopListening() }
                    self.onSilenceAutoStopped?()
                    break
                }
                guard self.isStandalone || self.onUtterance == nil else { continue }
                let effectiveSilenceTail = Double(cfg.silenceTailMs) / 1000.0
                let tailDecision = self.autoGate.evaluateSilenceTail(
                    at: Date(),
                    silenceTailDuration: effectiveSilenceTail,
                    cooldownSeconds: cfg.autoAnswerCooldownSeconds,
                    autoAnswerEnabled: self.autoAnswerEnabled,
                    isStreaming: self.isStreamingAnswer,
                    customKeywords: self.activeMode.customKeywords
                )
                if case let .trigger(reason, promptText) = tailDecision {
                    self.launchCopilotResponse(questionSummary: promptText, triggerReason: reason)
                }

                // 每 2.5 秒低频刷一次屏幕 Vision OCR 上下文；对方活跃发声时每 1 秒做一次说话人姓名牌探测
                guard self.screenEnabled, self.autoAnswerEnabled else { continue }
                self.tickCounter += 1
                if self.tickCounter % 5 == 0 {
                    await self.refreshScreenOCRAndCheckError(cfg: cfg)
                } else if self.tickCounter % 2 == 0, self.windowLevel > 0.04, !self.isDetectingVisualSpeaker {
                    await self.probeVisualActiveSpeaker()
                }
            }
        }
    }

    private func probeVisualActiveSpeaker() async {
        guard screenEnabled else { return }
        let generation = ocrGeneration
        isDetectingVisualSpeaker = true
        defer { isDetectingVisualSpeaker = false }
        let buffer = captureController?.snapshotLatestPixelBuffer()
        if let detected = await visualSpeakerService.detectActiveSpeakerName(
            from: buffer,
            cachedFullFrameOCR: latestScreenOCR
        ) {
            guard !Task.isCancelled, screenEnabled, generation == ocrGeneration else { return }
            latestVisualSpeakerName = detected
            latestVisualSpeakerDetectedAt = Date()
            let resolved = speakerTracker.resolveCurrentSpeaker(visualNameHint: detected)
            if var partial = activeWindowPartial,
               partial.speakerClusterID == nil || partial.speakerClusterID == resolved.clusterID {
                partial.speakerClusterID = resolved.clusterID
                partial.speakerName = resolved.displayName
                activeWindowPartial = partial
            }
        }
    }

    private func resetScreenRead() {
        ocrGeneration &+= 1
        lastScreenRead = nil
        latestScreenOCR = ""
    }

    private func refreshScreenOCRAndCheckError(cfg: ListenSettingsConfig) async {
        guard let snapshot = captureController?.latestFrameSnapshot() else { return }
        let text: String
        if let cached = lastScreenRead, cached.sequence == snapshot.sequence {
            text = cached.text
        } else {
            let generation = ocrGeneration
            let luma = await Task.detached(priority: .utility) {
                FrameChangeDetector.extractDownsampledLuma(from: snapshot.frame.buffer, gridSize: 128)
            }.value
            guard !Task.isCancelled, generation == ocrGeneration else { return }
            // Some sources deliver duplicate frames. Periodically check for small text between samples.
            if let cached = lastScreenRead, luma != nil, cached.luma == luma,
               Date().timeIntervalSince(cached.at) < 10 {
                text = cached.text
            } else {
                text = await ocrService.extractText(from: snapshot.frame, visionROI: nil)
                guard !Task.isCancelled, generation == ocrGeneration else { return }
                lastScreenRead = (snapshot.sequence, luma, text, Date())
            }
        }
        guard !text.isEmpty else { return }
        if latestScreenOCR != text { latestScreenOCR = text }

        let decision = autoGate.evaluateScreenOCR(
            text,
            at: Date(),
            cooldownSeconds: cfg.autoAnswerCooldownSeconds,
            autoAnswerEnabled: autoAnswerEnabled,
            isStreaming: isStreamingAnswer
        )
        if case let .trigger(reason, promptText) = decision {
            launchCopilotResponse(questionSummary: promptText, triggerReason: reason)
        }
    }

    private func launchCopilotResponse(
        questionSummary: String,
        llmInstruction: String? = nil,
        triggerReason: AutoAnswerTriggerReason,
        forceMermaidDiagram: Bool = false,
        useDeepBrainCLI: Bool = false,
        persistSummaryOnFinish: Bool = false
    ) {
        answerTask?.cancel()
        errorBanner = nil

        let cfg = configProvider()
        let mode = activeMode
        let effectiveQuestion = llmInstruction ?? questionSummary
        // 关键修复：同时合并“已落盘历史对话 + 实时尚未定稿的对方/我草稿”，确保大模型绝不错过刚说完的话！
        let merged = UtteranceCommitTracker.mergedTranscriptsForContext(
            committed: persistSummaryOnFinish ? earlierEntries + entries : entries,
            activeWindowPartial: activeWindowPartial,
            activeMicPartial: activeMicPartial
        )
        let recent = Array(merged.suffix(30))
        let ocrCaptureBuffer = persistSummaryOnFinish || !screenEnabled ? nil : captureController?.snapshotLatestPixelBuffer()
        var effectiveCfg = cfg
        var apiKey: String
        if cfg.preferredProvider == .openAICompatible,
           cfg.useTallyCloudManagedAI,
           let managed = cloudManagedAIConfigProvider?(),
           !managed.apiKey.isEmpty {
            effectiveCfg.openAIBaseURL = managed.baseURL
            apiKey = managed.apiKey
        } else {
            let configuredKey = cfg.resolvedOpenAIAPIKey()
            apiKey = configuredKey.isEmpty
                ? keychainStore.readActiveOpenAISecret(presetID: cfg.aiProviderPresetID)
                : configuredKey
        }
        let length = answerLength
        let strictMode = seminarStrictMode
        let brief = preBriefNotes
        let notepad = userNotepadText
        let terms = customDictionaryTerms
        let explicitlyWantsScreen = effectiveQuestion.contains("画面")
            || effectiveQuestion.contains("屏幕")
            || effectiveQuestion.contains("截图")
            || effectiveQuestion.contains("报错")
            || effectiveQuestion.contains("解析")
            || effectiveQuestion.contains("解惑")
        let shouldGrabStandaloneOCR = isStandalone && !persistSummaryOnFinish && ocrCaptureBuffer == nil && (
            explicitlyWantsScreen
            || (capturedScreenSnippets.isEmpty && capturedScreenImages.isEmpty && latestScreenOCR.isEmpty && permissionManager.hasScreenRecordingAccess())
        )
        let shouldAttachImage = !capturedScreenImages.isEmpty || explicitlyWantsScreen
        let initialAttachedJPEG = persistSummaryOnFinish ? nil : capturedScreenImages.last

        let cardID = UUID()
        let providerDisplay = useDeepBrainCLI
            ? "深脑代码库 (\(cfg.deepBrainCLICommand))"
            : cfg.preferredProvider.displayName
        let placeholder = CopilotAnswerCard(
            id: cardID,
            triggerReason: triggerReason,
            questionSummary: questionSummary,
            markdownAnswer: "",
            mermaidBlock: nil,
            citedSources: [],
            contextSummary: "",
            providerLabel: providerDisplay,
            isStreaming: true,
            snapshotJPEGData: initialAttachedJPEG
        )
        cards.append(placeholder)
        if cards.count > 30 {
            cards.removeFirst(cards.count - 30)
        }
        isStreamingAnswer = true

        answerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.cards.last?.id == cardID { self.isStreamingAnswer = false }
                if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    self.cards[idx].isStreaming = false
                }
            }

            var resolvedImageJPEG = initialAttachedJPEG

            // 先补充抓取一帧最新画面文字与真图，确保“看图解惑/刚切换界面/独立听会看屏”准确命中
            if let ocrCaptureBuffer {
                if resolvedImageJPEG == nil && shouldAttachImage {
                    resolvedImageJPEG = await Task.detached(priority: .utility) {
                        PinWatchRuntime.encodeJPEG(from: ocrCaptureBuffer.buffer, maxWidth: 960, quality: 0.65)
                    }.value
                }
                guard self.screenEnabled, !Task.isCancelled else { return }
                let freshOCR = await self.ocrService.extractText(from: ocrCaptureBuffer, visionROI: nil)
                guard self.screenEnabled, !Task.isCancelled else { return }
                if !freshOCR.isEmpty {
                    self.latestScreenOCR = freshOCR
                }
            } else if shouldGrabStandaloneOCR, let cgImage = await self.audioCapture.captureOnDemandDisplayScreenshot(
                preferredBundleID: self.isStandalone ? "" : self.bundleID,
                preferredWindowTitle: self.isStandalone ? "" : self.windowTitle
            ) {
                if resolvedImageJPEG == nil && shouldAttachImage {
                    resolvedImageJPEG = await Task.detached(priority: .utility) {
                        Self.encodeCGImageAsJPEG(cgImage, maxWidth: 960, quality: 0.65)
                    }.value
                }
                let freshOCR = await self.ocrService.extractText(from: cgImage, visionROI: nil)
                if !freshOCR.isEmpty {
                    self.latestScreenOCR = freshOCR
                }
            }

            if let candidateJPEG = resolvedImageJPEG {
                let isSensitive = cfg.skipSensitiveWindowsInVision && SensitivePrivacyGuard.isSensitiveWindow(
                    bundleID: self.bundleID,
                    appName: self.appName,
                    windowTitle: self.windowTitle,
                    ocrExcerpt: self.latestScreenOCR
                )
                if isSensitive {
                    resolvedImageJPEG = nil
                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].snapshotJPEGData = nil
                    }
                } else if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    self.cards[idx].snapshotJPEGData = candidateJPEG
                }
            }

            do {
                try Task.checkCancellation()
                let fused: FusedCopilotPrompt
                if persistSummaryOnFinish {
                    // 听课时用户可能在另一窗口工作，整场总结只用本场声音、手记和术语。
                    let budget: Int
                    switch cfg.preferredProvider {
                    case .appleIntelligence: budget = 1_600
                    case .ollama: budget = 2_400
                    case .openAICompatible, .localCLIAgent: budget = 6_000
                    }
                    let summary = ListenSessionSummary(modeID: mode.id)
                    fused = try await summary.makePrompt(
                        entries: merged, notepad: notepad, dictionaryTerms: terms, characterBudget: budget
                    ) { prompt, part, count in
                        if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                            self.cards[idx].contextSummary = "正在整理第 \(part)/\(count) 段"
                        }
                        var note = ""
                        for try await delta in self.reasoningRouter.streamAnswer(prompt: prompt, config: effectiveCfg, apiKey: apiKey) {
                            try Task.checkCancellation()
                            note += delta
                        }
                        try Task.checkCancellation()
                        self.onAICallCompleted?()
                        return note
                    }
                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].contextSummary = "整场总结 · \(merged.count) 条对话"
                    }
                } else {
                    let combinedScreenOCR: String = {
                        let live = self.latestScreenOCR.trimmingCharacters(in: .whitespacesAndNewlines)
                        if self.capturedScreenSnippets.isEmpty {
                            return live
                        }
                        var parts = self.capturedScreenSnippets.enumerated().map { idx, snippet in
                            "[截屏 #\(idx + 1)]\n\(snippet)"
                        }
                        if !live.isEmpty, !self.capturedScreenSnippets.contains(live) {
                            parts.append("[当前实时屏幕]\n\(live)")
                        }
                        return parts.joined(separator: "\n\n")
                    }()

                    let recentSnippet = recent.suffix(3).map(\.text).joined(separator: " ")
                    let searchQuery = effectiveQuestion + " " + recentSnippet + " " + String(combinedScreenOCR.prefix(240))
                    let hits = self.consumeSpeculativePrefetch(for: searchQuery)
                        ?? ((try? self.knowledgeStore.searchKnowledge(query: searchQuery, limit: 4)) ?? [])
                    let pastHits: [PastMeetingHit] = cfg.crossMeetingMemoryEnabled
                        ? ((try? self.knowledgeStore.searchAcrossPastMeetings(
                            query: searchQuery,
                            excludingSessionId: self.currentSessionID,
                            limit: 3
                        )) ?? [])
                        : []

                    let previousOpening: String? = cfg.repetitionGuardEnabled
                        ? self.cards.last(where: { !$0.isStreaming && !$0.markdownAnswer.isEmpty })?.markdownAnswer
                        : nil
                    fused = ContextFusionBuilder.buildPrompt(
                        mode: mode,
                        windowTitle: self.windowTitle,
                        appName: self.appName,
                        recentTranscripts: recent,
                        screenOCRText: combinedScreenOCR,
                        knowledgeMatches: hits,
                        triggerQuestion: effectiveQuestion,
                        answerLength: length,
                        seminarStrictMode: strictMode,
                        preBriefNotes: brief,
                        userNotepad: notepad,
                        customDictionaryTerms: terms,
                        pastMeetingHits: pastHits,
                        forceMermaidDiagram: forceMermaidDiagram,
                        activeSkills: cfg.skills,
                        previousAnswerOpening: previousOpening,
                        autoDetectMeetingType: cfg.autoDetectMeetingType,
                        includeSpeakerLabelsInNotes: cfg.includeSpeakerLabelsInNotes,
                        renderMermaidDiagrams: cfg.renderMermaidDiagrams
                    )

                    let badgeSummary = ContextFusionBuilder.summarizeContextBadges(
                        transcriptCount: recent.count,
                        hasScreenOCR: !combinedScreenOCR.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        kbCount: hits.count,
                        pastCount: pastHits.count,
                        hasBrief: !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )

                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].citedSources = fused.citedSourceTitles
                        self.cards[idx].contextSummary = badgeSummary
                    }
                }

                var accumulated = ""
                let isFastLaneMode = !persistSummaryOnFinish && !useDeepBrainCLI && (
                    mode.id.lowercased().contains("interview")
                    || mode.name.contains("面试")
                    || mode.name.contains("实时解答")
                    || effectiveCfg.preferredAgentLane == AgentExecutionLane.fast.rawValue
                )
                try Task.checkCancellation()
                let stream: AsyncThrowingStream<String, Error>
                if useDeepBrainCLI {
                    stream = self.reasoningRouter.streamDeepBrainCodebase(prompt: fused, config: effectiveCfg)
                } else if isFastLaneMode {
                    stream = self.reasoningRouter.streamFastAgentTurn(
                        prompt: fused,
                        config: effectiveCfg,
                        apiKey: apiKey,
                        attachedImageJPEG: resolvedImageJPEG
                    )
                } else {
                    stream = self.reasoningRouter.streamAnswer(
                        prompt: fused,
                        config: effectiveCfg,
                        apiKey: apiKey,
                        attachedImageJPEG: resolvedImageJPEG
                    )
                }

                var lastTeleprompterEmitAt = Date.distantPast
                let shouldEmitTeleprompter = effectiveCfg.syncLiveQAToMobile
                let teleprompterMode = (mode.id == "interview" || mode.name.contains("实时解答")) ? "live_qa" : "summary"

                for try await delta in stream {
                    try Task.checkCancellation()
                    accumulated.append(delta)
                    let parsed = effectiveCfg.renderMermaidDiagrams || forceMermaidDiagram
                        ? ContextFusionBuilder.extractMermaidBlock(from: accumulated)
                        : (cleanMarkdown: accumulated, mermaidCode: nil)
                    if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                        self.cards[idx].markdownAnswer = parsed.cleanMarkdown
                        self.cards[idx].mermaidBlock = parsed.mermaidCode
                    }
                    if shouldEmitTeleprompter, Date().timeIntervalSince(lastTeleprompterEmitAt) >= 0.18 {
                        lastTeleprompterEmitAt = Date()
                        self.onTeleprompterEvent?(LiveQATeleprompterEvent(
                            mode: teleprompterMode,
                            active: self.isListening,
                            question: questionSummary,
                            answerMarkdown: parsed.cleanMarkdown,
                            isStreaming: true,
                            citedSources: fused.citedSourceTitles,
                            elapsedSeconds: Int(self.accumulatedElapsedBeforePause)
                        ))
                    }
                }
                try Task.checkCancellation()
                if persistSummaryOnFinish && accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw ListenSessionSummary.SummaryError.empty
                }
                if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    let parsed = effectiveCfg.renderMermaidDiagrams || forceMermaidDiagram
                        ? ContextFusionBuilder.extractMermaidBlock(from: accumulated)
                        : (cleanMarkdown: accumulated, mermaidCode: nil)
                    self.cards[idx].markdownAnswer = parsed.cleanMarkdown
                    self.cards[idx].mermaidBlock = parsed.mermaidCode
                    self.cards[idx].isStreaming = false
                    self.onAICallCompleted?()
                    if shouldEmitTeleprompter {
                        self.onTeleprompterEvent?(LiveQATeleprompterEvent(
                            mode: teleprompterMode,
                            active: self.isListening,
                            question: questionSummary,
                            answerMarkdown: parsed.cleanMarkdown,
                            isStreaming: false,
                            citedSources: fused.citedSourceTitles,
                            elapsedSeconds: Int(self.accumulatedElapsedBeforePause)
                        ))
                    }

                    if persistSummaryOnFinish || self.cards.last?.id == cardID {
                        let summaryRecord = MeetingSessionRecord(
                            id: self.currentSessionID,
                            startedAt: (self.sessionStartDate ?? self.pausedAt ?? Date()).addingTimeInterval(-self.accumulatedElapsedBeforePause),
                            endedAt: self.isListening ? nil : (self.pausedAt ?? Date()),
                            windowTitle: self.windowTitle,
                            appBundleId: self.bundleID,
                            modeId: self.activeMode.id,
                            summaryMarkdown: parsed.cleanMarkdown,
                            notepadText: self.userNotepadText
                        )
                        self.saveHistory { try $0.saveMeetingSession(summaryRecord) }
                        if persistSummaryOnFinish { self.onSummary?(parsed.cleanMarkdown) }
                        self.reloadPastSessions()
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let idx = self.cards.firstIndex(where: { $0.id == cardID }) {
                    if self.cards[idx].markdownAnswer.isEmpty {
                        self.cards[idx].markdownAnswer = "生成失败：\(error.localizedDescription)"
                    }
                }
                self.errorBanner = error.localizedDescription
            }
        }
    }

    private nonisolated static func encodeCGImageAsJPEG(
        _ cgImage: CGImage,
        maxWidth: CGFloat,
        quality: CGFloat
    ) -> Data? {
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }
        let scale = srcW > maxWidth ? (maxWidth / srcW) : 1.0
        let targetW = max(1, Int((srcW * scale).rounded()))
        let targetH = max(1, Int((srcH * scale).rounded()))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }
        rep.size = NSSize(width: targetW, height: targetH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: cgImage, size: NSSize(width: srcW, height: srcH))
            .draw(in: NSRect(x: 0, y: 0, width: targetW, height: targetH))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}
