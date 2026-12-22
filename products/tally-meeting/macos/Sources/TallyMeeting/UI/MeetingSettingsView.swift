import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedUI

struct MeetingSettingsView: View {
    @Bindable var appState: MeetingAppState
    let palette: PrismPalette

    @State private var isTestingAI = false
    @State private var connectionResult: (ok: Bool, message: String)?
    @State private var inputDevices: [AudioDeviceInfo] = []
    @State private var testMonitor = AudioLevelTestMonitor()
    @State private var modernSTTStatus: SpeechTranscriptionService.ModernSTTAssetStatus?
    @State private var isDownloadingSTTAsset = false
    @State private var sttAssetFeedback: (ok: Bool, message: String)?
    @State private var onnxTestResult: (ok: Bool, message: String)?
    @State private var showMoreONNXModels = false
    @State private var showONNXMirrorInput = false
    @State private var newDictionaryTermInput = ""

    private var activePresetID: String {
        appState.persisted.listenConfig.aiProviderPresetID
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center) {
                    Text("设置")
                        .font(.system(size: 28, weight: .medium, design: .serif))
                        .foregroundStyle(palette.homeInk)
                    Spacer()
                    Picker("", selection: $appState.selectedSettingsSection) {
                        ForEach(MeetingSettingsSection.allCases) { sec in
                            Text(sec.title).tag(sec)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 300)
                }

                switch appState.selectedSettingsSection {
                case .aiModel:
                    aiModelSection
                case .voiceAndMeeting:
                    voiceAndMeetingSection
                case .generalAndAccount:
                    generalAndAccountSection
                }
            }
            .padding(28)
            .frame(maxWidth: 840, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.homeBackground)
        .onAppear {
            inputDevices = AudioDeviceCatalog.listInputDevices()
            appState.localONNXManager.refreshInventory()
            let loc = appState.persisted.listenConfig.speechLocaleIdentifier
            Task { @MainActor in
                modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: loc)
            }
        }
        .onDisappear {
            testMonitor.stop()
            appState.persistNow()
        }
    }

    // MARK: - 1. AI 模型

    private var aiModelSection: some View {
        SettingsCardGroup(
            title: "模型配置（自带 Key / 本地免费使用）",
            subtitle: "用于会议总结与实时解答，API Key 仅保存在本机 TallyMeeting 加密库。",
            palette: palette
        ) {
            SettingsIconRow(symbol: "cpu", title: "主推理通道", palette: palette) {
                Picker("", selection: Binding(
                    get: { appState.persisted.listenConfig.preferredProvider },
                    set: {
                        appState.persisted.listenConfig.preferredProvider = $0
                        appState.schedulePersist()
                        connectionResult = nil
                    }
                )) {
                    ForEach(ReasoningProviderKind.allCases.filter { $0 != .localCLIAgent }) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 220)
            }

            SettingsRowDivider(palette: palette)

            if appState.persisted.listenConfig.preferredProvider == .openAICompatible {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                        spacing: 10
                    ) {
                        ForEach(AIProviderPreset.catalog) { preset in
                            let selected = activePresetID == preset.id
                            let hasStored = appState.persisted.listenConfig.hasStoredOpenAIAPIKey(for: preset.id)
                            Button {
                                appState.persisted.listenConfig.aiProviderPresetID = preset.id
                                appState.persisted.listenConfig.openAIBaseURL = preset.baseURL
                                appState.persisted.listenConfig.openAIModel = preset.defaultModel
                                appState.scheduleQuickPersist()
                                connectionResult = nil
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(preset.name)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(palette.homeInk)
                                        Spacer()
                                        Text(hasStored ? "已存 Key" : preset.badge)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(selected ? palette.homeAccentInk : (hasStored ? Color.green : palette.homeAccent))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(selected ? palette.homeAccent : (hasStored ? Color.green.opacity(0.14) : palette.homeSoftSelection), in: Capsule())
                                    }
                                    Text(preset.defaultModel)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(palette.homeMuted)
                                        .lineLimit(1)
                                }
                                .padding(11)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? palette.homeSoftSelection.opacity(0.7) : palette.homeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(selected ? palette.homeAccent : palette.homeBorder, lineWidth: selected ? 1.3 : 0.8)
                                )
                            }
                            .buttonStyle(TactilePressButtonStyle())
                        }
                    }

                    HStack {
                        Text("Base URL")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 84, alignment: .leading)
                        TextField(AIProviderPreset.code1024.baseURL, text: Binding(
                            get: { appState.persisted.listenConfig.openAIBaseURL },
                            set: {
                                appState.persisted.listenConfig.openAIBaseURL = $0
                                appState.scheduleQuickPersist()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    HStack {
                        Text("模型名称")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 84, alignment: .leading)
                        TextField("gpt-4o-mini / deepseek-chat", text: Binding(
                            get: { appState.persisted.listenConfig.openAIModel },
                            set: {
                                appState.persisted.listenConfig.openAIModel = $0
                                appState.scheduleQuickPersist()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        Text("API Key")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 84, alignment: .leading)
                        RevealableAPIKeyField(
                            placeholder: "sk-...",
                            text: Binding(
                                get: { appState.persisted.listenConfig.resolvedOpenAIAPIKey(for: activePresetID) },
                                set: {
                                    appState.persisted.listenConfig.setOpenAIAPIKey($0, for: activePresetID)
                                    appState.scheduleQuickPersist()
                                }
                            ),
                            palette: palette,
                            onCommit: { appState.persistNow() }
                        )
                    }

                    HStack(spacing: 10) {
                        Button {
                            isTestingAI = true
                            Task { @MainActor in
                                appState.persistNow()
                                connectionResult = await appState.testListenConnection()
                                isTestingAI = false
                            }
                        } label: {
                            if isTestingAI {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("测试当前模型连通性")
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                        .disabled(isTestingAI)

                        if let res = connectionResult {
                            Label(res.message, systemImage: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(res.ok ? Color.green : Color.orange)
                        }
                    }
                }
                .padding(14)
            } else if appState.persisted.listenConfig.preferredProvider == .appleIntelligence {
                HStack(spacing: 10) {
                    Image(systemName: appState.isAppleIntelligenceReady() ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(appState.isAppleIntelligenceReady() ? .green : .orange)
                    Text(appState.isAppleIntelligenceReady()
                        ? "Apple 端侧大模型 (macOS 26+) 已就绪，完全离线零费用。"
                        : "当前系统暂未就绪（需 macOS 26 且在系统设置启用 Apple 智能）。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeMuted)
                }
                .padding(14)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Ollama 地址")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 90, alignment: .leading)
                        TextField("http://127.0.0.1:11434", text: Binding(
                            get: { appState.persisted.listenConfig.ollamaBaseURL },
                            set: {
                                appState.persisted.listenConfig.ollamaBaseURL = $0
                                appState.schedulePersist()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("Ollama 模型")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 90, alignment: .leading)
                        TextField("qwen2.5:7b", text: Binding(
                            get: { appState.persisted.listenConfig.ollamaModel },
                            set: {
                                appState.persisted.listenConfig.ollamaModel = $0
                                appState.schedulePersist()
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - 2. 语音转写与会议

    private var voiceAndMeetingSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardGroup(
                title: "语音转写与麦克风",
                subtitle: "支持 Apple 原生、本机离线 ONNX（免费无限）与云端 Whisper。",
                palette: palette
            ) {
                SettingsIconRow(symbol: "waveform.and.mic", title: "语音识别引擎", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.listenConfig.sttEngine },
                        set: {
                            appState.persisted.listenConfig.sttEngine = $0
                            appState.schedulePersist()
                        }
                    )) {
                        Text("Apple 原生").tag(ListenSTTEngineKind.appleNative)
                        Text("本机离线").tag(ListenSTTEngineKind.localONNX)
                        Text("云端 Whisper").tag(ListenSTTEngineKind.openAICompatibleSTT)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 248)
                }

                if appState.persisted.listenConfig.sttEngine == .appleNative {
                    SettingsRowDivider(palette: palette)
                    HStack(spacing: 8) {
                        Image(systemName: modernSTTStatus?.isInstalled == true ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(modernSTTStatus?.isInstalled == true ? .green : .secondary)
                        Text(modernSTTStatus?.summary ?? "正在检测端侧语音识别状态…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.homeMuted)
                        Spacer()
                        if modernSTTStatus?.canDownload == true {
                            Button(isDownloadingSTTAsset ? "下载中…" : "下载高精度语音包") {
                                guard !isDownloadingSTTAsset else { return }
                                isDownloadingSTTAsset = true
                                let loc = appState.persisted.listenConfig.speechLocaleIdentifier
                                Task { @MainActor in
                                    sttAssetFeedback = await SpeechTranscriptionService.downloadModernAnalyzerAsset(localeIdentifier: loc)
                                    modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: loc)
                                    isDownloadingSTTAsset = false
                                }
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                            .disabled(isDownloadingSTTAsset)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                } else if appState.persisted.listenConfig.sttEngine == .localONNX {
                    SettingsRowDivider(palette: palette)
                    localONNXSection.padding(14)
                } else {
                    SettingsRowDivider(palette: palette)
                    cloudSTTSection.padding(14)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "globe", title: "主识别语种", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.listenConfig.speechLocaleIdentifier },
                        set: { newValue in
                            appState.persisted.listenConfig.speechLocaleIdentifier = newValue
                            appState.schedulePersist()
                            Task { @MainActor in
                                modernSTTStatus = await SpeechTranscriptionService.inspectModernAnalyzerStatus(localeIdentifier: newValue)
                            }
                        }
                    )) {
                        Text("自动 (中英双语)").tag("auto")
                        Text("简体中文 (zh-CN)").tag("zh-CN")
                        Text("英文 (en-US)").tag("en-US")
                        Text("日语 (ja-JP)").tag("ja-JP")
                        Text("韩语 (ko-KR)").tag("ko-KR")
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "mic.fill", title: "输入麦克风", palette: palette) {
                    HStack(spacing: 8) {
                        Picker("", selection: Binding(
                            get: { appState.persisted.listenConfig.preferredMicDeviceUID },
                            set: {
                                appState.persisted.listenConfig.preferredMicDeviceUID = $0
                                appState.schedulePersist()
                                if testMonitor.isTesting {
                                    testMonitor.start(preferredMicUID: $0)
                                }
                            }
                        )) {
                            Text("系统默认").tag("")
                            ForEach(inputDevices) { dev in
                                Text(dev.name).tag(dev.uid)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        Button(testMonitor.isTesting ? "停止检测" : "测试声卡") {
                            if !testMonitor.isTesting {
                                inputDevices = AudioDeviceCatalog.listInputDevices()
                            }
                            testMonitor.toggleTest(preferredMicUID: appState.persisted.listenConfig.preferredMicDeviceUID)
                        }
                        .buttonStyle(DingPinButtonStyle(testMonitor.isTesting ? .destructive : .secondary, size: .compact, palette: palette))
                    }
                }
            }

            SettingsCardGroup(title: "会议与专有热词", palette: palette) {
                SettingsIconRow(symbol: "video", title: "识别会议应用并提示创建纪要", palette: palette) {
                    Toggle("", isOn: Binding(
                        get: { appState.persisted.autoDetectMeetingsEnabled },
                        set: {
                            appState.persisted.autoDetectMeetingsEnabled = $0
                            appState.refreshCalendarConfig()
                            appState.schedulePersist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "moon.zzz", title: "连续静音自动结束并总结", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.autoStopMeetingAfterSilenceMinutes },
                        set: {
                            appState.persisted.autoStopMeetingAfterSilenceMinutes = $0
                            appState.schedulePersist()
                        }
                    )) {
                        Text("关闭").tag(0)
                        Text("5 分钟").tag(5)
                        Text("10 分钟").tag(10)
                        Text("15 分钟（推荐）").tag(15)
                        Text("30 分钟").tag(30)
                    }
                    .labelsHidden()
                    .frame(width: 148)
                }

                SettingsRowDivider(palette: palette)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField("添加专有热词、人名或缩写（逗号分隔）", text: $newDictionaryTermInput)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { addDictionaryTerms() }
                        Button("添加", action: addDictionaryTerms)
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }
                    if !appState.persisted.listenConfig.customDictionaryTerms.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(appState.persisted.listenConfig.customDictionaryTerms, id: \.self) { term in
                                    HStack(spacing: 4) {
                                        Text(term).font(.system(size: 11, weight: .medium))
                                        Button {
                                            appState.persisted.listenConfig.customDictionaryTerms.removeAll { $0 == term }
                                            appState.schedulePersist()
                                        } label: {
                                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(palette.homeSoftSelection, in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - 3. 通用、权限与免费账号

    private var generalAndAccountSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardGroup(
                title: "Tally 账号（Tally Meeting 全功能免费）",
                subtitle: "与 Tally Agent 共用同一云账号，不占用远程电脑绑定名额，无付费墙。",
                palette: palette
            ) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(appState.cloudAccount.user?.displayName ?? "未登录")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.homeInk)
                            Text("FREE · 全功能开放")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(BrushedReelTokens.light.chipSageInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(BrushedReelTokens.light.chipSage, in: Capsule())
                        }
                        Text("本机数据独立存放于 Application Support/TallyMeeting，与 Tally Agent 完全隔离。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.homeMuted)
                    }
                    Spacer()
                    if appState.cloudAccount.isAuthenticated {
                        Button("退出登录") {
                            Task { await appState.cloudAccount.logout() }
                        }
                        .buttonStyle(DingPinButtonStyle(.destructive, size: .compact, palette: palette))
                    }
                }
                .padding(14)
            }

            SettingsCardGroup(title: "隐私与外观", palette: palette) {
                SettingsIconRow(symbol: "eye.slash", title: "防录屏隐身提词浮窗", subtitle: "开启后共享屏幕或录屏时自动隐藏实时解答浮窗。", palette: palette) {
                    Toggle("", isOn: Binding(
                        get: { appState.isStealthEnabled },
                        set: { appState.isStealthEnabled = $0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(palette.homeSwitchAccent)
                }

                SettingsRowDivider(palette: palette)

                SettingsIconRow(symbol: "circle.lefthalf.filled", title: "界面外观", palette: palette) {
                    Picker("", selection: Binding(
                        get: { appState.persisted.appearanceMode },
                        set: {
                            appState.persisted.appearanceMode = $0
                            ThemeManager.shared.appearanceMode = $0
                            appState.schedulePersist()
                        }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
            }

            SettingsCardGroup(title: "系统权限（仅音频与可选日历，零辅助功能权限）", palette: palette) {
                permissionRow("系统声音回采（ScreenCaptureKit）", granted: appState.permissionManager.hasScreenRecordingAccess()) {
                    _ = appState.permissionManager.requestScreenRecordingAccess()
                    appState.permissionManager.openScreenRecordingPreferences()
                }
                SettingsRowDivider(palette: palette)
                permissionRow("麦克风（双轨分人）", granted: appState.permissionManager.hasMicrophoneAccess()) {
                    Task {
                        let ok = await appState.permissionManager.requestMicrophoneAccess()
                        if !ok { appState.permissionManager.openMicrophonePreferences() }
                    }
                }
                SettingsRowDivider(palette: palette)
                permissionRow("Apple 语音识别（端侧转写）", granted: appState.permissionManager.hasSpeechRecognitionAccess()) {
                    Task {
                        let ok = await appState.permissionManager.requestSpeechRecognitionAccess()
                        if !ok { appState.permissionManager.openSpeechRecognitionPreferences() }
                    }
                }
                SettingsRowDivider(palette: palette)
                permissionRow("Apple 本地日历（可选日程一键开听）", granted: appState.permissionManager.hasCalendarAccess()) {
                    Task {
                        let ok = await appState.permissionManager.requestCalendarAccess()
                        if ok {
                            appState.persisted.calendarSyncEnabled = true
                            appState.refreshCalendarConfig()
                            appState.schedulePersist()
                        } else {
                            appState.permissionManager.openCalendarPreferences()
                        }
                    }
                }
            }
        }
    }

    private func permissionRow(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(palette.homeInk)
            Spacer()
            if granted {
                Text("已授权").font(.system(size: 11.5)).foregroundStyle(.green)
            } else {
                Button("前往授权", action: action)
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func addDictionaryTerms() {
        let seps = CharacterSet(charactersIn: ",，、;\n")
        let additions = newDictionaryTermInput
            .components(separatedBy: seps)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        newDictionaryTermInput = ""
        guard !additions.isEmpty else { return }
        for item in additions where !appState.persisted.listenConfig.customDictionaryTerms.contains(item) {
            appState.persisted.listenConfig.customDictionaryTerms.append(item)
        }
        appState.schedulePersist()
    }

    @ViewBuilder
    private var cloudSTTSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("STT Base URL（留空复用 AI 模型接口）", text: Binding(
                get: { appState.persisted.listenConfig.sttBaseURL },
                set: { appState.persisted.listenConfig.sttBaseURL = $0; appState.scheduleQuickPersist() }
            ))
            .textFieldStyle(.roundedBorder)

            TextField("模型（如 FunAudioLLM/SenseVoiceSmall / whisper-1）", text: Binding(
                get: { appState.persisted.listenConfig.sttModel },
                set: { appState.persisted.listenConfig.sttModel = $0; appState.scheduleQuickPersist() }
            ))
            .textFieldStyle(.roundedBorder)

            RevealableAPIKeyField(
                placeholder: "语音专用 API Key（留空复用当前 AI Key）",
                text: Binding(
                    get: { appState.persisted.listenConfig.sttAPIKey },
                    set: { appState.persisted.listenConfig.sttAPIKey = $0.trimmingCharacters(in: .whitespacesAndNewlines); appState.scheduleQuickPersist() }
                ),
                palette: palette,
                onCommit: { appState.persistNow() }
            )
        }
    }

    @ViewBuilder
    private var localONNXSection: some View {
        let manager = appState.localONNXManager
        let selectedID = appState.persisted.listenConfig.localONNXModelId
        let mirrorPrefix = appState.persisted.listenConfig.localONNXDownloadMirror
        let localeID = appState.persisted.listenConfig.speechLocaleIdentifier
        let primaryIDs: Set<String> = ["sensevoice-small-int8", "sensevoice-small-fp32", "qwen3-asr-0.6b-int8"]
        let primaryPresets = LocalONNXModelCatalog.presets.filter { preset in
            let assessment = preset.qualityAssessment(forLocale: localeID)
            return assessment.isRecommendedForLocale || primaryIDs.contains(preset.id) || selectedID == preset.id || manager.installedModelIDs.contains(preset.id)
        }
        let primarySet = Set(primaryPresets.map(\.id))
        let secondaryPresets = LocalONNXModelCatalog.presets.filter { !primarySet.contains($0.id) }

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: manager.isRuntimeInstalled ? "checkmark.seal.fill" : "shippingbox")
                    .foregroundStyle(manager.isRuntimeInstalled ? .green : .secondary)
                Text(manager.isRuntimeInstalled ? "sherpa-onnx \(LocalONNXModelCatalog.runtimeVersion) 就绪" : "运行时未安装（首次下载模型时自动安装）")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if manager.installedModelIDs.contains(selectedID) && manager.isRuntimeInstalled {
                    Button(manager.isTesting ? "自检中…" : "测试模型") {
                        onnxTestResult = nil
                        Task { @MainActor in
                            onnxTestResult = await manager.testModel(id: selectedID, localeIdentifier: localeID)
                        }
                    }
                    .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                    .disabled(manager.isTesting || manager.isBusy)
                }
                Button("打开目录") { manager.revealStorageInFinder() }
                    .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
            }

            if manager.isBusy {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(manager.activeStageTitle ?? "正在处理本地模型…").font(.system(size: 11.5, weight: .medium))
                        Spacer()
                        Button("取消") { manager.cancelActiveDownload() }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                    }
                    ProgressView(value: manager.downloadProgress).progressViewStyle(.linear)
                }
            }

            if let res = onnxTestResult {
                Label(res.message, systemImage: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(res.ok ? .green : .orange)
            }

            ForEach(primaryPresets) { preset in
                onnxRow(preset: preset, manager: manager, selectedID: selectedID, mirrorPrefix: mirrorPrefix)
            }

            if !secondaryPresets.isEmpty {
                DisclosureGroup(isExpanded: $showMoreONNXModels) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(secondaryPresets) { preset in
                            onnxRow(preset: preset, manager: manager, selectedID: selectedID, mirrorPrefix: mirrorPrefix)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("展开更多离线语音模型（\(secondaryPresets.count)）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                }
            }

            DisclosureGroup(isExpanded: $showONNXMirrorInput) {
                TextField("可选下载镜像前缀（留空直连 GitHub Releases）", text: Binding(
                    get: { appState.persisted.listenConfig.localONNXDownloadMirror },
                    set: { appState.persisted.listenConfig.localONNXDownloadMirror = $0; appState.scheduleQuickPersist() }
                ))
                .textFieldStyle(.roundedBorder)
                .padding(.top, 6)
            } label: {
                Text("下载镜像加速（国内网络可选）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.homeMuted)
            }
        }
    }

    private func onnxRow(preset: LocalONNXModelPreset, manager: LocalONNXModelManager, selectedID: String, mirrorPrefix: String) -> some View {
        let isInstalled = manager.installedModelIDs.contains(preset.id)
        let isReady = isInstalled && manager.isRuntimeInstalled
        let isSelected = selectedID == preset.id
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(preset.name).font(.system(size: 12, weight: .semibold))
                Text("\(preset.summary) · \(manager.modelDiskSizes[preset.id] ?? "\(preset.approxSizeMB) MB")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.homeMuted)
            }
            Spacer()
            if isReady && isSelected {
                Text("使用中").font(.caption2.bold()).foregroundStyle(.green)
            } else if isReady {
                Button("启用") {
                    appState.persisted.listenConfig.localONNXModelId = preset.id
                    appState.schedulePersist()
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
            } else {
                Button(manager.isBusy && manager.activeModelDownloadID == preset.id ? "下载中" : "下载") {
                    manager.installAndActivate(modelID: preset.id, mirrorPrefix: mirrorPrefix) { activatedID in
                        appState.persisted.listenConfig.localONNXModelId = activatedID
                        appState.schedulePersist()
                    }
                }
                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                .disabled(manager.isBusy)
            }
        }
        .padding(.vertical, 4)
    }
}
