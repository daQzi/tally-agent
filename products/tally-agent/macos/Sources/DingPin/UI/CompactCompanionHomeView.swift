import AppKit
import CoreImage
import DingPinCore
import SwiftUI
import TallySharedUI

/// 388×500 single-column companion card: one pending decision, one phone pairing block.
struct CompactCompanionHomeView: View {
    @Bindable var appState: AppState
    let onOpenSettings: () -> Void
    let onOpenFullWorkbench: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var controller: CompanionController?
    @State private var copiedCodeFeedback = false

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    private var allSessions: [AgentSessionSnapshot] {
        appState.agentHooks.sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var pendingSessions: [AgentSessionSnapshot] {
        allSessions.filter { $0.phase == .needsAttention || $0.phase == .failed }
    }

    private var runningCount: Int {
        allSessions.filter { $0.phase == .working }.count
    }

    private var detectedToolCount: Int {
        AgentKind.installableCases.filter {
            (appState.agentHooks.statuses[$0] ?? .notDetected) != .notDetected
        }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(paper.hairlineSoft).frame(height: 0.5)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    agentSection
                    phoneSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let permission = missingPermission {
                permissionBar(permission)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
        .background(paper.plateTop)
        .foregroundStyle(paper.ink)
        .onAppear(perform: prepareCompanion)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(paper.signal)
                .frame(width: 7, height: 7)
            Text("Tally Agent")
                .font(.system(size: 16.5, weight: .semibold, design: .serif))
                .foregroundStyle(paper.ink)
            Text(L10n.tr("agent.compact.resident", default: "常驻伴侣"))
                .font(.system(size: 9.5))
                .foregroundStyle(paper.tertiary)
            Spacer(minLength: 4)

            Button {
                appState.setCapsuleVisible(!appState.studioDrawerState.isVisible)
            } label: {
                HStack(spacing: 5) {
                    Text(L10n.tr(
                        appState.studioDrawerState.isVisible ? "agent.compact.capsule_on" : "agent.compact.capsule_off",
                        default: appState.studioDrawerState.isVisible ? "胶囊 开" : "胶囊 关"
                    ))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(paper.label)
                    capsuleSwitch
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(paper.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.engraveDark, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appState.studioDrawerState.isVisible ? "隐藏桌面胶囊" : "显示桌面胶囊")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(paper.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("settings.compact.title", default: "设置"))
            .accessibilityLabel(L10n.tr("settings.compact.title", default: "设置"))
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private var capsuleSwitch: some View {
        Capsule()
            .fill(appState.studioDrawerState.isVisible ? paper.ink : paper.tertiary.opacity(0.35))
            .frame(width: 24, height: 14)
            .overlay(alignment: appState.studioDrawerState.isVisible ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .frame(width: 10, height: 10)
                    .padding(2)
            }
    }

    // MARK: - Agent guard

    private var agentSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L10n.tr("agent.compact.guard_title", default: "Agent 守护"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(paper.secondary)
                Spacer()
                Button(action: onOpenFullWorkbench) {
                    Text(pendingSessions.isEmpty
                         ? "\(L10n.tr("agent.compact.all_sessions", default: "全部会话")) ›"
                         : "\(L10n.format("agent.compact.all_pending", default: "全部 %d 条", pendingSessions.count)) ›")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(paper.secondary)
                }
                .buttonStyle(.plain)
            }

            if let session = pendingSessions.first {
                decisionCard(session, counter: "1 / \(pendingSessions.count)")
            } else {
                Button(action: onOpenFullWorkbench) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(runningCount > 0 ? paper.chipSageInk : paper.tertiary)
                            .frame(width: 6, height: 6)
                        Text(runningCount > 0
                             ? L10n.format("agent.compact.guarded_running", default: "已自动守护 %d 个工具 · %d 运行中", detectedToolCount, runningCount)
                             : L10n.format("agent.compact.guarded_idle", default: "已自动守护 %d 个工具 · 一切顺畅", detectedToolCount))
                            .font(.system(size: 10.5))
                            .foregroundStyle(paper.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(paper.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(paper.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func decisionCard(_ session: AgentSessionSnapshot, counter: String) -> some View {
        let showProject = !session.projectName.isEmpty && session.projectName != session.agent.displayName
        let detail = session.detail.isEmpty
            ? AgentHookNormalizer.stripMarkdownForPreview(session.effectiveMarkdown, maxLength: 96)
            : session.detail
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Circle().fill(paper.signal).frame(width: 6, height: 6)
                Text(session.agent.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(paper.label)
                if showProject {
                    Text("· \(session.projectName)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(paper.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(session.updatedAt, style: .relative)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(paper.tertiary)
                Text(counter)
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(paper.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(paper.well, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }

            Text(session.headline.isEmpty ? session.agent.displayName : session.headline)
                .font(.system(size: 18, weight: .semibold, design: .serif))
                .foregroundStyle(paper.ink)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(paper.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 7) {
                Button(L10n.tr("agent.compact.later_read", default: "稍后 / 已读")) {
                    markHandled(session)
                }
                .buttonStyle(CompactPillButtonStyle(kind: .secondary, paper: paper))

                Button(L10n.tr("agent.compact.jump_back", default: "跳回原窗口 ↗")) {
                    appState.agentHooks.activateSessionWindow(session)
                    markHandled(session)
                }
                .buttonStyle(CompactPillButtonStyle(kind: .primary, paper: paper))
            }
            .padding(.top, 1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 10, y: 4)
    }

    private func markHandled(_ session: AgentSessionSnapshot) {
        let matchingAlertIDs = Set(
            appState.agentHooks.unpinnedAlerts
                .filter { $0.source == session.agent.displayName }
                .map(\.id)
        )
        appState.agentHooks.markUnpinnedAlertsRead(matchingAlertIDs)
        appState.agentHooks.sessions[session.sessionID] = AgentSessionSnapshot(
            id: session.sessionID,
            agent: session.agent,
            sessionID: session.sessionID,
            cwd: session.cwd,
            projectName: session.projectName,
            sessionTitle: session.sessionTitle,
            phase: .completed,
            headline: session.headline,
            detail: session.detail,
            markdownBody: session.markdownBody,
            matchedPinID: session.matchedPinID,
            matchedWindowID: session.matchedWindowID,
            matchedPID: session.matchedPID,
            ancestorPIDs: session.ancestorPIDs,
            updatedAt: Date(),
            lastAlertAt: session.lastAlertAt
        )
        appState.agentHooks.onSessionsChanged?()
    }

    // MARK: - Phone remote

    private var phoneSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(L10n.tr("agent.compact.phone_remote", default: "手机远控"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(paper.secondary)
                Spacer()
                if let controller {
                    Text(L10n.tr(controller.openuuClientConnected ? "common.connected" : "common.disconnected",
                                 default: controller.openuuClientConnected ? "已连接" : "未连接"))
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(controller.openuuClientConnected ? paper.chipSageInk : paper.chipMistInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(controller.openuuClientConnected ? paper.chipSage : paper.chipMist, in: Capsule())
                }
            }

            if let controller {
                if controller.openuuClientConnected {
                    connectedCard(controller)
                } else if !controller.isRunning && !controller.isStarting {
                    startRemoteCard(controller)
                } else if controller.isStarting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("agent.compact.starting_remote", default: "正在启动手机远控…"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(paper.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(paper.engraveDark, lineWidth: 0.5)
                    )
                } else {
                    pairingCard(controller)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("agent.compact.preparing_remote", default: "正在准备手机远控…"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(paper.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private func startRemoteCard(_ controller: CompanionController) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "iphone.gen3")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(paper.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("agent.compact.remote_off", default: "手机远控已关闭"))
                        .font(.system(size: 12.5, weight: .semibold, design: .serif))
                        .foregroundStyle(paper.ink)
                    Text(L10n.tr("agent.compact.remote_off_hint", default: "开启后显示二维码和 9 位识别码"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(paper.secondary)
                }
                Spacer(minLength: 4)
                Button(L10n.tr("agent.compact.start_remote", default: "开启手机远控")) {
                    Task { @MainActor in await controller.start() }
                }
                .buttonStyle(CompactPillButtonStyle(kind: .primary, paper: paper))
                .frame(width: 96)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.5)
        )
    }

    private func pairingCard(_ controller: CompanionController) -> some View {
        let qrString = controller.openuuPairQRString
        let qrImage = qrString.flatMap { CompactQRCode.image(from: $0) }
        return HStack(spacing: 12) {
            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 92, height: 92)
                    .padding(6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(paper.hairlineSoft, lineWidth: 0.5)
                    )
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "qrcode")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(paper.tertiary)
                    Text(controller.errorMessage ?? L10n.tr("connection.qr_waiting", default: "等待配对信息…"))
                        .font(.system(size: 9))
                        .foregroundStyle(paper.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .frame(width: 92, height: 92)
                .padding(6)
                .background(paper.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.tr("agent.compact.scan_title", default: "扫码连接这台 Mac"))
                    .font(.system(size: 14, weight: .semibold, design: .serif))
                    .foregroundStyle(paper.ink)
                    .lineLimit(1)
                Text(L10n.tr("agent.compact.scan_hint", default: "打开 Tally 手机端扫一扫即可连接"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(paper.secondary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(controller.openuuFormattedCode.isEmpty ? "--- --- ---" : controller.openuuFormattedCode)
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(paper.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .textSelection(.enabled)
                    Button {
                        copyDeviceCode(controller)
                    } label: {
                        Image(systemName: copiedCodeFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(paper.secondary)
                            .frame(width: 22, height: 22)
                            .background(paper.well, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.openuuFormattedCode.isEmpty)
                    .help(L10n.tr("agent.compact.copy_code", default: "复制设备识别码"))
                }
                .padding(.top, 3)

                HStack(spacing: 6) {
                    if appState.cloudAccount.isFeatureEnabled,
                       appState.cloudAccount.isAuthenticated,
                       !appState.cloudAccount.boundHostID.isEmpty {
                        Text(L10n.tr("agent.compact.same_account", default: "同账号免扫码"))
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundStyle(paper.chipSageInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(paper.chipSage, in: Capsule())
                    }
                    Button(L10n.tr("settings.remote.rotate_pin", default: "重置密码")) {
                        controller.rotateOpenUUPin()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9))
                    .foregroundStyle(paper.secondary)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 10, y: 4)
    }

    private func connectedCard(_ controller: CompanionController) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(paper.chipSageInk).frame(width: 7, height: 7)
                Text(L10n.tr("agent.compact.phone_connected", default: "手机已连接"))
                    .font(.system(size: 14.5, weight: .semibold, design: .serif))
                    .foregroundStyle(paper.ink)
                Text(controller.openuuLinkBadge)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(paper.chipSageInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(paper.chipSage, in: Capsule())
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Button(L10n.tr(controller.isPrivacyCurtainActive ? "agent.compact.privacy_off" : "agent.compact.privacy_on",
                               default: controller.isPrivacyCurtainActive ? "解除防窥" : "熄屏防窥")) {
                    if controller.isPrivacyCurtainActive {
                        controller.disablePrivacyCurtainLocally()
                    } else {
                        _ = controller.enablePrivacyCurtainLocally(lockOnDisconnect: false)
                    }
                }
                .buttonStyle(CompactPillButtonStyle(kind: .secondary, paper: paper))

                Button(L10n.tr("agent.compact.restore_window", default: "还原窗口")) {
                    Task { await controller.restoreAllRemoteHostWindows() }
                }
                .buttonStyle(CompactPillButtonStyle(kind: .secondary, paper: paper))

                Spacer(minLength: 0)

                Button(L10n.tr("agent.compact.disconnect", default: "断开")) {
                    controller.stopRemoteAccess()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(paper.signal)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.04), radius: 10, y: 4)
    }

    private func copyDeviceCode(_ controller: CompanionController) {
        let text = controller.openuuFormattedCode.isEmpty ? controller.openuuDeviceCode : controller.openuuFormattedCode
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedCodeFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            copiedCodeFeedback = false
        }
    }

    private func prepareCompanion() {
        guard controller == nil else { return }
        let created = appState.ensureCompanionController()
        created.refreshNetworkAddresses()
        if appState.persisted.autoStartRemoteHost && !created.isRunning && !created.isStarting {
            Task { @MainActor in
                await created.start()
            }
        }
        controller = created
    }

    // MARK: - Permission bar

    private enum MissingPermission {
        case screenRecording
        case accessibility
    }

    private var missingPermission: MissingPermission? {
        if !appState.hasScreenRecordingPermission() { return .screenRecording }
        if !appState.passthroughPermissionStatus().isFullyVerified { return .accessibility }
        return nil
    }

    private func permissionBar(_ permission: MissingPermission) -> some View {
        Button {
            switch permission {
            case .screenRecording:
                appState.presentPermissionGuide(for: .startupCore)
            case .accessibility:
                appState.presentPermissionGuide(for: .accessibility)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10, weight: .semibold))
                Text(L10n.tr(
                    permission == .screenRecording ? "agent.compact.permission_screen" : "agent.compact.permission_accessibility",
                    default: permission == .screenRecording ? "还差屏幕录制权限，点此一步开启" : "还差辅助功能权限，点此一步开启"
                ))
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .opacity(0.75)
            }
            .foregroundStyle(paper.chipButterInk)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(paper.chipButter, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct CompactPillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }

    let kind: Kind
    let paper: BrushedReelTokens.Palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(kind == .primary ? paper.readout : paper.label)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(
                kind == .primary ? paper.ink : paper.surface,
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    kind == .primary ? Color.clear : paper.engraveDark,
                    lineWidth: 0.5
                )
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

@MainActor
private enum CompactQRCode {
    private static let context = CIContext()
    private static var cachedString = ""
    private static var cachedImage: NSImage?

    static func image(from string: String) -> NSImage? {
        if cachedString == string, let cachedImage { return cachedImage }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        cachedString = string
        cachedImage = image
        return image
    }
}
