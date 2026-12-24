import AVFoundation
import Speech
import SwiftUI

public struct MobileAgentFeedView: View {
    public var viewModel: MobileSessionViewModel
    public let onDisconnectTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared

    @State private var replyingSession: MobileAgentHookSession?
    @State private var viewingFullSession: MobileAgentHookSession?
    @State private var draftText: String = ""
    @State private var submitOnSend: Bool = true
    @State private var voiceRecorder = MobileVoiceDraftRecorder()

    public init(viewModel: MobileSessionViewModel, onDisconnectTap: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onDisconnectTap = onDisconnectTap
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        let sessions = viewModel.agentHookSessions
        let attentionCount = sessions.filter(\.needsAttention).count
        let runningCount = sessions.filter(\.isWorking).count

        VStack(spacing: 0) {
            // Porcelain Deck top chrome: 44pt white hairline circle buttons + quiet metadata
            HStack(spacing: 12) {
                Button(action: onDisconnectTap) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .frame(width: 44, height: 44)
                        .background(palette.surface, in: Circle())
                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
                        .shadow(color: .black.opacity(palette.isDark ? 0 : 0.04), radius: 8, y: 3)
                }
                .buttonStyle(.plain)

                Spacer()

                HStack(spacing: 6) {
                    Circle()
                        .fill(attentionCount > 0 ? metal.signal : palette.emerald)
                        .frame(width: 6, height: 6)
                    Text(viewModel.hostName.isEmpty ? l10n.t("device.default_host") : viewModel.hostName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(palette.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))

                Spacer()

                Button {
                    viewModel.requestAgentHooksFeed()
                    viewModel.requestSnapshot()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .frame(width: 44, height: 44)
                        .background(palette.surface, in: Circle())
                        .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
                        .shadow(color: .black.opacity(palette.isDark ? 0 : 0.04), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Serif Display Headline
                    Text(attentionCount > 0 ? "有 \(attentionCount) 件事\n等你拍板" : "一切顺畅，\n暂无待处理项")
                        .font(.system(size: 32, weight: .medium, design: .serif))
                        .tracking(-0.7)
                        .foregroundStyle(palette.ink)
                        .padding(.top, 6)

                    // Porcelain Deck soft grey assistant bubble (no border, no tail)
                    Text(
                        attentionCount > 0
                            ? "电脑端有 \(attentionCount) 条会话等待你的确认或回复，可以直接语音发草稿，或一键远控接管。"
                            : (runningCount > 0
                                ? "已连接 \(viewModel.hostName.isEmpty ? "电脑" : viewModel.hostName)，当前有 \(runningCount) 个会话正在运行；需要审批或完成回复时会自动推送。"
                                : "已连接 \(viewModel.hostName.isEmpty ? "电脑" : viewModel.hostName)，当前有 \(sessions.count) 个编程会话记录。任意 Agent 需要审批时会自动置顶推送。")
                    )
                    .font(.system(size: 15))
                    .lineSpacing(4)
                    .foregroundStyle(metal.label)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(metal.bubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                    if sessions.isEmpty {
                        emptyStateCard(palette: palette)
                    } else {
                        ForEach(Array(sessions.enumerated()), id: \.element.id) { idx, session in
                            agentSessionCard(
                                session,
                                counter: "\(idx + 1) / \(sessions.count)",
                                palette: palette,
                                metal: metal
                            )
                        }
                    }

                    // Quick shortcut to Full Desktop Remote Control
                    Button {
                        viewModel.openFullDesktopFallback()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "display")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(palette.ink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("device.full_desktop"))
                                    .font(.system(size: 16, weight: .medium, design: .serif))
                                    .foregroundStyle(palette.ink)
                                Text("随时接管电脑完整桌面或开启防窥黑屏")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(metal.tertiary)
                        }
                        .padding(18)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .refreshable {
                viewModel.requestAgentHooksFeed()
                viewModel.requestSnapshot()
            }
        }
        .sheet(item: $replyingSession, onDismiss: {
            voiceRecorder.stop()
        }) { session in
            voiceDraftSheet(session: session, palette: palette, metal: metal)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $viewingFullSession) { session in
            fullReplySheet(session: session, palette: palette, metal: metal)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func emptyStateCard(palette: DingPinMobilePalette) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(palette.muted)
            Text("暂无活跃的 Coding Agent 会话")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.ink)
            Text("在电脑端使用 Claude Code、Codex、Cursor 或 Gemini CLI 时，任务完成或等待确认会自动推送到这里。")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 18)
        .background(ReelPlate())
    }

    private func agentSessionCard(
        _ session: MobileAgentHookSession,
        counter: String,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let urgent = session.needsAttention
        let showProject = !session.projectName.isEmpty && session.projectName != session.agentName
        let fullReply = session.fullReplyMarkdown
        let isLongReply = fullReply.count > 260 || fullReply.components(separatedBy: "\n").count >= 5
        let phaseChip = phaseChipColors(session.phase, metal: metal)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(session.agentName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(urgent ? metal.chipButterInk : metal.chipMistInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(urgent ? metal.chipButter : metal.chipMist, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                if showProject {
                    Text(session.projectName)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }

                Text(phaseDisplayLabel(session.phase))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(phaseChip.fg)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(phaseChip.bg, in: Capsule())

                Spacer()

                Text(counter)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(metal.tertiary)
            }

            if !session.headline.isEmpty {
                Text(session.headline)
                    .font(.system(size: 20, weight: .medium, design: .serif))
                    .tracking(-0.3)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !fullReply.isEmpty {
                MobileMarkdownView(
                    markdown: fullReply,
                    palette: palette,
                    collapsible: true,
                    collapsedBlockLimit: 4,
                    onCopyCode: { code in
                        UIPasteboard.general.string = code
                        viewModel.showToast("已复制代码")
                    }
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if isLongReply {
                    Button {
                        viewingFullSession = session
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.caption.weight(.semibold))
                            Text("查看完整回复")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(palette.azure)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                Button {
                    draftText = ""
                    submitOnSend = true
                    replyingSession = session
                } label: {
                    Text("语音/文字回复")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(palette.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(metal.sleeve, lineWidth: 0.7))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.openAgentSessionRemote(session)
                } label: {
                    Text("一键远控")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(palette.ctaInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(palette.ctaStart, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(urgent ? metal.signal.opacity(0.45) : palette.border, lineWidth: urgent ? 0.9 : 0.6)
        )
        .shadow(color: .black.opacity(palette.isDark ? 0 : 0.045), radius: 18, y: 6)
    }

    private func fullReplySheet(
        session: MobileAgentHookSession,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let headerParts = [
            session.agentName,
            (session.projectName.isEmpty || session.projectName == session.agentName) ? "" : session.projectName,
            phaseDisplayLabel(session.phase)
        ].filter { !$0.isEmpty }
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(headerParts.joined(separator: " · "))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.muted)

                    if !session.headline.isEmpty {
                        Text(session.headline)
                            .font(.system(size: 20, weight: .medium, design: .serif))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    MobileMarkdownView(
                        markdown: session.fullReplyMarkdown,
                        palette: palette,
                        collapsible: false,
                        onCopyCode: { code in
                            UIPasteboard.general.string = code
                            viewModel.showToast("已复制代码")
                        }
                    )
                    .padding(14)
                    .background(palette.recessed, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(18)
            }
            .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
            .navigationTitle("完整回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        viewingFullSession = nil
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("复制") {
                        UIPasteboard.general.string = session.fullReplyMarkdown
                        viewModel.showToast("已复制完整回复")
                    }
                }
            }
        }
    }

    private func voiceDraftSheet(
        session: MobileAgentHookSession,
        palette: DingPinMobilePalette,
        metal: BrushedReelTokens.Palette
    ) -> some View {
        let projectSuffix = (!session.projectName.isEmpty && session.projectName != session.agentName) ? " · \(session.projectName)" : ""
        return NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(session.agentName)\(projectSuffix)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                    if !session.headline.isEmpty {
                        Text(session.headline)
                            .font(.caption)
                            .foregroundStyle(palette.muted)
                            .lineLimit(2)
                    }
                }

                if !session.fullReplyMarkdown.isEmpty {
                    ScrollView {
                        MobileMarkdownView(
                            markdown: session.fullReplyMarkdown,
                            palette: palette,
                            collapsible: false,
                            onCopyCode: { code in
                                UIPasteboard.general.string = code
                                viewModel.showToast("已复制代码")
                            }
                        )
                        .padding(10)
                    }
                    .frame(maxHeight: 150)
                    .background(palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
                }

                // Quick action chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["同意执行", "继续下一步", "只运行单测", "先解释修改方案"], id: \.self) { chip in
                            Button {
                                draftText = chip
                            } label: {
                                Text(chip)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(palette.recessed, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Editable draft box (Sharkode voice-to-draft pattern: never auto-send blind audio)
                TextEditor(text: $draftText)
                    .font(.subheadline)
                    .frame(minHeight: 110)
                    .padding(8)
                    .scrollContentBackground(.hidden)
                    .background(palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))

                if let voiceErr = voiceRecorder.errorText, !voiceErr.isEmpty {
                    Text(voiceErr)
                        .font(.caption2)
                        .foregroundStyle(palette.amber)
                }

                Toggle("发送后自动按回车提交", isOn: $submitOnSend)
                    .font(.caption)
                    .tint(palette.azure)

                HStack(spacing: 10) {
                    // Hold or tap voice dictation button -> fills editable draftText
                    Button {
                        if voiceRecorder.isRecording {
                            voiceRecorder.stop()
                        } else {
                            let existing = draftText
                            voiceRecorder.start { transcript in
                                let prefix = existing.trimmingCharacters(in: .whitespacesAndNewlines)
                                draftText = prefix.isEmpty ? transcript : "\(prefix) \(transcript)"
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: voiceRecorder.isRecording ? "stop.circle.fill" : "mic.fill")
                            Text(voiceRecorder.isRecording ? "停止转写" : l10n.t("mobile.agent.voice_draft_hint", default: "语音转草稿"))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(voiceRecorder.isRecording ? .white : palette.ink)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 46)
                        .background(
                            voiceRecorder.isRecording ? metal.signal : palette.recessed,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        voiceRecorder.stop()
                        let clean = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !clean.isEmpty else { return }
                        viewModel.sendAgentVoiceReply(
                            sessionID: session.sessionID,
                            agent: session.agent,
                            text: clean,
                            submit: submitOnSend
                        )
                        replyingSession = nil
                    } label: {
                        Text("发送给 Agent")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ctaInk)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 46)
                            .background(
                                draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.muted.opacity(0.4) : palette.azure,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Spacer(minLength: 0)
            }
            .padding(18)
            .background(BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea())
            .navigationTitle("语音转草稿回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.cancel")) {
                        voiceRecorder.stop()
                        replyingSession = nil
                    }
                }
            }
        }
    }

    private func phaseDisplayLabel(_ phase: String) -> String {
        switch phase.lowercased() {
        case "needs_attention", "waiting_approval": return "待确认"
        case "waiting_input": return "待回复"
        case "failed", "error", "blocked": return "执行异常"
        case "completed", "done": return "已完成"
        case "working", "running", "busy": return "运行中"
        case "idle": return "空闲"
        default: return "运行中"
        }
    }

    private func phaseChipColors(_ phase: String, metal: BrushedReelTokens.Palette) -> (bg: Color, fg: Color) {
        switch phase.lowercased() {
        case "needs_attention", "waiting_approval", "waiting_input":
            return (metal.chipButter, metal.chipButterInk)
        case "failed", "error", "blocked":
            return (metal.signal.opacity(0.14), metal.signal)
        case "working", "running", "busy":
            return (metal.chipSage, metal.chipSageInk)
        default:
            return (metal.chipMist, metal.chipMistInk)
        }
    }
}

@MainActor
@Observable
private final class MobileVoiceDraftRecorder {
    private(set) var isRecording = false
    private(set) var errorText: String?

    @ObservationIgnored private let audioEngine = AVAudioEngine()
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?

    func start(onText: @escaping (String) -> Void) {
        errorText = nil
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorText = "未开启语音识别权限，可直接使用键盘听写或文字输入。"
                    return
                }
                self.beginAudioSession(onText: onText)
            }
        }
    }

    private func beginAudioSession(onText: @escaping (String) -> Void) {
        stop()
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        guard let recognizer, recognizer.isAvailable else {
            errorText = "当前设备语音转写不可用，请直接输入草稿。"
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorText = "麦克风启动失败，请检查系统权限。"
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.recognitionRequest = request

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            isRecording = true
        } catch {
            errorText = "录音引擎启动失败。"
            stop()
            return
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, err in
            Task { @MainActor [weak self] in
                if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                    onText(text)
                }
                if err != nil || (result?.isFinal == true) {
                    self?.stop()
                }
            }
        }
    }

    func stop() {
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isRecording = false
    }
}
