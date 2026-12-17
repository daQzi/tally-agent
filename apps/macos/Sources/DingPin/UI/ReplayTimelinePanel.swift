import AppKit
import DingPinCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class ReplayTimelineWindowController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var hostingView: FirstMouseHostingView<ReplayTimelineRootView>?

    public func show(
        pinID: UUID,
        pinTitle: String,
        recorder: PinReplayRecorder,
        ocrService: OCREyedropperService,
        reasoningRouter: ReasoningRouter,
        keychainStore: KeychainSecretStore,
        configProvider: @escaping @MainActor () -> ListenSettingsConfig,
        stealthEnabled: Bool
    ) {
        let rootView = ReplayTimelineRootView(
            pinID: pinID,
            pinTitle: pinTitle,
            recorder: recorder,
            ocrService: ocrService,
            reasoningRouter: reasoningRouter,
            keychainStore: keychainStore,
            configProvider: configProvider,
            onClose: { [weak self] in self?.close() }
        )

        if let existing = panel {
            existing.sharingType = stealthEnabled ? .none : .readOnly
            hostingView?.rootView = rootView
            existing.orderFrontRegardless()
            return
        }

        let screen = (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 680, height: 580)
        let origin = CGPoint(
            x: (screen.midX - size.width / 2.0).rounded(),
            y: (screen.midY - size.height / 2.0).rounded()
        )

        let p = NSPanel(
            contentRect: CGRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.minSize = NSSize(width: 520, height: 460)
        p.maxSize = NSSize(width: 1080, height: 860)
        p.sharingType = stealthEnabled ? .none : .readOnly
        p.delegate = self

        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 16
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        glass.translatesAutoresizingMaskIntoConstraints = false

        let hosting = FirstMouseHostingView(rootView: rootView, sizingOptions: [])
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        p.contentView = root
        root.addSubview(glass)
        glass.addSubview(hosting)

        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            glass.topAnchor.constraint(equalTo: root.topAnchor),
            glass.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            hosting.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: glass.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: glass.bottomAnchor)
        ])

        panel = p
        hostingView = hosting
        p.orderFrontRegardless()
    }

    public func setStealthEnabled(_ hiddenInShare: Bool) {
        panel?.sharingType = hiddenInShare ? .none : .readOnly
    }

    public func closeIfShowing(pinID: UUID) {
        if hostingView?.rootView.pinID == pinID { close() }
    }

    public func close() {
        panel?.close()
        panel = nil
        hostingView = nil
    }

    public func windowWillClose(_ notification: Notification) {
        panel = nil
        hostingView = nil
    }
}

private struct ReplayTimelineRootView: View {
    let pinID: UUID
    let pinTitle: String
    let recorder: PinReplayRecorder
    let ocrService: OCREyedropperService
    let reasoningRouter: ReasoningRouter
    let keychainStore: KeychainSecretStore
    let configProvider: @MainActor () -> ListenSettingsConfig
    var onClose: () -> Void

    @State private var frames: [ReplayFrameEntry] = []
    @State private var selectedIndex: Int = 0
    @State private var ocrCacheByFrameID: [UUID: String] = [:]
    @State private var isExtractingOCR: Bool = false
    @State private var showOCRExcerpt: Bool = false
    @State private var questionText: String = ""
    @State private var answerText: String = ""
    @State private var isAsking: Bool = false
    @State private var feedbackText: String?
    @State private var errorText: String?
    @State private var askTask: Task<Void, Never>?

    private var selectedFrame: ReplayFrameEntry? {
        guard frames.indices.contains(selectedIndex) else { return nil }
        return frames[selectedIndex]
    }

    private var memoryBadgeText: String {
        let bytes = Int64(frames.reduce(0) { $0 + $1.byteCount })
        let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "共 \(frames.count) 帧 · \(sizeStr) · 仅内存零写盘"
    }

    var body: some View {
        VStack(spacing: 10) {
            headerBar

            if let feedback = feedbackText {
                statusStrip(feedback, isWarning: false)
            } else if let error = errorText {
                statusStrip(error, isWarning: true)
            }

            if frames.isEmpty {
                emptyStateView
            } else {
                frameStageView
                timelineControlsBar
                if showOCRExcerpt, let frame = selectedFrame, let cached = ocrCacheByFrameID[frame.id] {
                    ocrPreviewBox(cached)
                }
                visualAskSection
            }
        }
        .padding(14)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .onAppear {
            reloadFrames(jumpToLatest: true)
        }
        .onChange(of: pinID) { _, _ in
            askTask?.cancel()
            reloadFrames(jumpToLatest: true)
        }
        .onDisappear {
            askTask?.cancel()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.purple)
            Text("60 秒时光回放 · \(pinTitle)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)

            Text(memoryBadgeText)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: Capsule())

            Spacer()

            Button {
                reloadFrames(jumpToLatest: true)
            } label: {
                Label("刷新最新帧", systemImage: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .help("刷新最近 60 秒的监控画面")

            Button {
                recorder.clear()
                frames = []
                ocrCacheByFrameID.removeAll()
                answerText = ""
                feedbackText = "已清空当前监控的回放缓存"
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .help("立即清空当前 60 秒内存回放帧释放 RAM")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("关闭时光回放面板（不会停止后台继续记录）")
        }
    }

    private func statusStrip(_ text: String, isWarning: Bool) -> some View {
        let tint: Color = isWarning ? .orange : .green
        return HStack(spacing: 6) {
            Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(tint)
                .font(.system(size: 11))
            Text(text)
                .font(.system(size: 11))
                .lineLimit(2)
            Spacer()
            Button {
                if isWarning { errorText = nil } else { feedbackText = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: "clock.badge.questionmark")
                .font(.system(size: 28))
                .foregroundStyle(.white.opacity(0.5))
            Text("暂无可回放帧")
                .font(.system(size: 13, weight: .semibold))
            Text("开启回放后，Tally 每秒在内存中保留一帧画面，最多保留最近 60 秒。")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var frameStageView: some View {
        ZStack(alignment: .topTrailing) {
            if let frame = selectedFrame, let nsImage = NSImage(data: frame.jpegData) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let frame = selectedFrame {
                Text(frameOffsetBadge(for: frame, index: selectedIndex))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.72), in: Capsule())
                    .padding(8)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 180, maxHeight: 240)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
        )
    }

    private var timelineControlsBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    selectedIndex = max(0, selectedIndex - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(selectedIndex <= 0)
                .help("后退 1 秒查看上一帧")

                Slider(
                    value: Binding(
                        get: { Double(selectedIndex) },
                        set: { selectedIndex = min(max(0, frames.count - 1), max(0, Int($0.rounded()))) }
                    ),
                    in: 0...Double(max(1, frames.count - 1)),
                    step: 1
                )
                .disabled(frames.count <= 1)
                .help("拖动时间轴查看过去 60 秒内的任意历史画面")

                Button {
                    selectedIndex = min(max(0, frames.count - 1), selectedIndex + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(selectedIndex >= frames.count - 1)
                .help("前进 1 秒查看下一帧")
            }

            HStack(spacing: 8) {
                Button {
                    extractAndCopyOCR()
                } label: {
                    if isExtractingOCR {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("识别中…")
                        }
                    } else {
                        Label("OCR 复制文字", systemImage: "text.viewfinder")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(selectedFrame == nil || isExtractingOCR)
                .help("离线识别当前选中历史画面的全部文字并复制到剪贴板")

                if let frame = selectedFrame, ocrCacheByFrameID[frame.id] != nil {
                    Button(showOCRExcerpt ? "收起识别文本" : "查看识别文本") {
                        showOCRExcerpt.toggle()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("预览该历史帧识别出来的 OCR 原文")
                }

                Button {
                    exportSelectedFrameJPEG()
                } label: {
                    Label("保存图片…", systemImage: "square.and.arrow.down")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(selectedFrame == nil)
                .help("把这一秒的历史画面导出保存为 JPEG 图片")

                Spacer()
            }
        }
    }

    private func ocrPreviewBox(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.white.opacity(0.86))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 68)
        .padding(8)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var visualAskSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Label("✨ 历史帧问屏", systemImage: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.purple)

                Button("解释此画面报错") {
                    askSelectedFrame(question: "请基于这张历史画面的报错、栈信息或状态异常，直接给出根因分析与排查命令。")
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
                .disabled(selectedFrame == nil || isAsking)
                .help("让 AI 结合这张历史画面直接排查其中出现的报错与异常")

                Button("总结画面核心信息") {
                    askSelectedFrame(question: "请提炼这张历史画面中的关键指标、状态结论与我下一步需要注意的事项。")
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
                .disabled(selectedFrame == nil || isAsking)
                .help("让 AI 浓缩提炼该历史帧的核心数字与信息")

                Spacer()
            }

            HStack(spacing: 6) {
                TextField("针对这张历史画面向 AI 提问（例如：第 3 行的异常是什么意思？）", text: $questionText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit {
                        submitQuestion()
                    }
                    .help("自动对当前选中的历史画面做本地 Vision OCR 并交给 AI 解答")

                Button {
                    submitQuestion()
                } label: {
                    if isAsking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("提问")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .controlSize(.small)
                .disabled(selectedFrame == nil || isAsking || questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("结合这张历史帧文字向 AI 发起提问")
            }

            if !answerText.isEmpty || isAsking {
                ScrollView {
                    Text(answerText.isEmpty ? "正在读取历史帧视觉文字并流式推理…" : answerText)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.94))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 72, maxHeight: 120)
                .padding(10)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if !answerText.isEmpty && !isAsking {
                        Button {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(answerText, forType: .string)
                            feedbackText = "已复制 AI 历史帧解答到剪贴板"
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.68))
                        .help("复制这段解答全文")
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func reloadFrames(jumpToLatest: Bool) {
        let next = recorder.snapshotFrames()
        frames = next
        if jumpToLatest || !next.indices.contains(selectedIndex) {
            selectedIndex = max(0, next.count - 1)
        }
    }

    private func frameOffsetBadge(for frame: ReplayFrameEntry, index: Int) -> String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        let timeStr = df.string(from: frame.capturedAt)
        if index == frames.count - 1 {
            return "最新帧 · \(timeStr)"
        }
        let newest = frames.last?.capturedAt ?? frame.capturedAt
        let diff = max(1, Int(newest.timeIntervalSince(frame.capturedAt).rounded()))
        return "-\(diff) 秒 · \(timeStr)"
    }

    private func decodeCGImage(from jpegData: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(jpegData as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private func extractOCR(for frame: ReplayFrameEntry) async -> String {
        if let cached = ocrCacheByFrameID[frame.id] {
            return cached
        }
        guard let cg = decodeCGImage(from: frame.jpegData) else { return "" }
        let extracted = await ocrService.extractText(from: cg, visionROI: nil)
        if !extracted.isEmpty {
            ocrCacheByFrameID[frame.id] = extracted
        }
        return extracted
    }

    private func extractAndCopyOCR() {
        guard let frame = selectedFrame else { return }
        isExtractingOCR = true
        feedbackText = nil
        errorText = nil
        Task { @MainActor in
            defer { isExtractingOCR = false }
            let text = await extractOCR(for: frame)
            guard !text.isEmpty else {
                errorText = "这一秒的历史画面中未识别到可提取文字。"
                return
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            showOCRExcerpt = true
            feedbackText = "已从该历史帧识别并复制 \(text.count) 字到剪贴板"
        }
    }

    private func exportSelectedFrameJPEG() {
        guard let frame = selectedFrame else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg]
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "Tally-回放-\(df.string(from: frame.capturedAt)).jpg"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try frame.jpegData.write(to: url, options: .atomic)
                feedbackText = "已保存历史帧到 \(url.lastPathComponent)"
            } catch {
                errorText = "保存失败：\(error.localizedDescription)"
            }
        }
    }

    private func submitQuestion() {
        let trimmed = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        questionText = ""
        askSelectedFrame(question: trimmed)
    }

    private func askSelectedFrame(question: String) {
        guard let frame = selectedFrame else { return }
        askTask?.cancel()
        errorText = nil
        feedbackText = nil
        answerText = ""
        isAsking = true

        let cfg = configProvider()
        let configuredKey = cfg.resolvedOpenAIAPIKey()
        let apiKey = configuredKey.isEmpty
            ? keychainStore.readActiveOpenAISecret(presetID: cfg.aiProviderPresetID)
            : configuredKey
        let mode = ListenModePreset.builtInPresets.first { $0.id == "coding" } ?? ListenModePreset.builtInPresets[0]
        let timeLabel = frameOffsetBadge(for: frame, index: selectedIndex)

        askTask = Task { @MainActor in
            defer { isAsking = false }
            let ocr = await extractOCR(for: frame)
            let fused = ContextFusionBuilder.buildPrompt(
                mode: mode,
                windowTitle: "\(pinTitle) [时光回放 \(timeLabel)]",
                appName: pinTitle,
                recentTranscripts: [],
                screenOCRText: ocr.isEmpty ? "（当前历史帧未识别到明显文字，请提示用户先确认画面是否可读或切换到清晰一帧）" : ocr,
                knowledgeMatches: [],
                triggerQuestion: question,
                answerLength: cfg.answerLength
            )
            do {
                var accumulated = ""
                for try await delta in reasoningRouter.streamAnswer(prompt: fused, config: cfg, apiKey: apiKey) {
                    if Task.isCancelled { break }
                    accumulated.append(delta)
                    answerText = accumulated
                }
            } catch {
                errorText = "历史帧推理失败：\(error.localizedDescription)"
            }
        }
    }
}
