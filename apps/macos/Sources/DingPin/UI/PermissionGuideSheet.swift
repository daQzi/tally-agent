import AppKit
import DingPinCore
import SwiftUI

public enum PermissionGuideScenario: String, Identifiable, Equatable, Sendable {
    case startupCore
    case pin
    case listen
    case accessibility
    case calendar

    public var id: String { rawValue }

    public var headline: String {
        switch self {
        case .startupCore: return "开启 Tally 核心权限"
        case .pin: return "允许屏幕录制以支持手机远控与看屏解惑"
        case .listen: return "允许使用应用声音和语音识别"
        case .accessibility: return "开启辅助功能以使用后台操控与透传"
        case .calendar: return "连接 Apple 本地日历"
        }
    }

    public var subtitle: String {
        switch self {
        case .startupCore:
            return "手机远控与实时解答的「看屏解惑」会用到以下两项权限。"
        case .pin:
            return "允许「屏幕录制」后，手机远控可流畅显示电脑画面，实时解答也可一键看屏解惑。"
        case .listen:
            return "转写会读取所选应用的声音。需要记录你自己的发言时，再开启麦克风。"
        case .accessibility:
            return "在预览中滚动、点击或恢复已最小化的原窗口，需要「辅助功能」权限。授权后可能需要重启 Tally。"
        case .calendar:
            return "仅本地只读读取系统日历中的会议时间、参会人与备注，在开会前为你提供「一键开听」并自动填充背景卡。"
        }
    }

    public var systemSettingBreadcrumbs: String {
        switch self {
        case .startupCore, .pin:
            return "系统设置 → 隐私与安全性 → 屏幕录制与系统录音"
        case .listen:
            return "系统设置 → 隐私与安全性 → 语音识别 / 麦克风"
        case .accessibility:
            return "系统设置 → 隐私与安全性 → 辅助功能"
        case .calendar:
            return "系统设置 → 隐私与安全性 → 日历"
        }
    }

    public var dialogPromptText: String {
        switch self {
        case .startupCore, .pin: return "“Tally”想要录制此电脑的屏幕与音频内容。"
        case .listen: return "“Tally”想要访问语音识别与麦克风。"
        case .accessibility: return "“Tally”想要使用辅助功能控制此电脑。"
        case .calendar: return "“Tally”想要完全访问您的日程安排。"
        }
    }
}

@MainActor
public final class PermissionGuideWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    public var onWindowVisibilityChanged: (() -> Void)?

    public var isOpen: Bool { window != nil && (window?.isVisible ?? false) }

    public func show(
        scenario: PermissionGuideScenario,
        permissionManager: PermissionManager,
        onContinue: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        let rootView = PermissionGuideModalView(
            scenario: scenario,
            permissionManager: permissionManager,
            onContinue: { [weak self] in
                self?.close()
                onContinue()
            },
            onDismiss: { [weak self] in
                self?.close()
                onClose()
            }
        )

        if let existing = window {
            existing.contentViewController = NSHostingController(rootView: rootView)
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            onWindowVisibilityChanged?()
            return
        }

        let preferredSize = scenario == .startupCore
            ? NSSize(width: 668, height: 424)
            : NSSize(width: 656, height: 390)
        let win = NSWindow(
            contentRect: CGRect(origin: .zero, size: preferredSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = .clear
        win.isOpaque = false
        win.hasShadow = true
        win.isReleasedWhenClosed = false
        win.delegate = self

        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(preferredSize)
        win.center()
        win.level = .normal
        window = win
        onWindowVisibilityChanged?()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        onWindowVisibilityChanged?()
    }
}

private enum StartupCoreFocus {
    case screenRecording
    case accessibility
}

public struct PermissionGuideModalView: View {
    public let scenario: PermissionGuideScenario
    public let permissionManager: PermissionManager
    public var onContinue: () -> Void
    public var onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var screenGranted = false
    @State private var axStatus = PassthroughPermissionStatus(accessibilityTrusted: false, postEventPreflight: false)
    @State private var speechGranted = false
    @State private var micGranted = false
    @State private var calendarGranted = false
    @State private var isWaitingSettingsToggle = false
    @State private var waitingScreenToggle = false
    @State private var waitingAXToggle = false
    @State private var startupFocus: StartupCoreFocus = .screenRecording
    @State private var toggleDemoOn = true

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    public init(
        scenario: PermissionGuideScenario,
        permissionManager: PermissionManager,
        onContinue: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.scenario = scenario
        self.permissionManager = permissionManager
        self.onContinue = onContinue
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: 0) {
            leftColumn
                .frame(width: 344)
                .padding(.horizontal, 26)
                .padding(.vertical, 24)
                .background(palette.homeSurface)

            Rectangle()
                .fill(palette.homeBorder)
                .frame(width: 1)

            rightIllustrationColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.homeSidebar.opacity(0.75))
        }
        .frame(width: scenario == .startupCore ? 668 : 656, height: scenario == .startupCore ? 424 : 390)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 28, x: 0, y: 12)
        .onAppear {
            refreshStatuses()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatuses()
        }
        .task(id: scenario) {
            while !Task.isCancelled {
                refreshStatuses()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: - Left Action Column

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PERMISSIONS · 权限引导")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.homeMuted)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(scenario.headline)
                    .font(.system(size: 18.5, weight: .bold))
                    .foregroundStyle(palette.homeInk)

                Text(scenario.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.homeMuted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 9) {
                switch scenario {
                case .startupCore:
                    permissionRow(
                        title: "屏幕录制权限（手机远控与看屏解惑必需）",
                        detail: screenGranted
                            ? "已授权，手机远控与看屏解惑已就绪"
                            : (waitingScreenToggle ? "请在系统弹窗点击「打开系统设置」勾选；再次点击本行也可打开设置" : "点击弹出系统授权框，再点「打开系统设置」勾选 Tally"),
                        symbol: "macwindow",
                        granted: screenGranted,
                        waiting: waitingScreenToggle && !screenGranted,
                        emphasized: startupFocus == .screenRecording && !screenGranted
                    ) {
                        startupFocus = .screenRecording
                        if !waitingScreenToggle {
                            _ = permissionManager.requestScreenRecordingAccess()
                            waitingScreenToggle = true
                        } else {
                            permissionManager.openScreenRecordingPreferences()
                        }
                    }

                    permissionRow(
                        title: "辅助功能与后台操控（远控 / 透传必需）",
                        detail: axStatus.isFullyVerified
                            ? "已授权，手机伴侣与滚轮透传已就绪"
                            : (axStatus.needsRelaunchForPostEventCache
                                ? "系统已勾选，需要重启 Tally 让事件通道生效"
                                : (waitingAXToggle ? "请在系统弹窗点击「打开系统设置」勾选；再次点击本行也可打开设置" : "点击弹出系统授权框，在「辅助功能」中勾选 Tally")),
                        symbol: "hand.tap.fill",
                        granted: axStatus.isFullyVerified,
                        waiting: axStatus.needsRelaunchForPostEventCache || (waitingAXToggle && !axStatus.isFullyVerified),
                        emphasized: startupFocus == .accessibility && !axStatus.isFullyVerified
                    ) {
                        startupFocus = .accessibility
                        if !waitingAXToggle {
                            _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                            waitingAXToggle = true
                        } else {
                            permissionManager.openAccessibilityPreferences()
                        }
                    }

                case .pin:
                    permissionRow(
                        title: "屏幕录制与画面读取",
                        detail: screenGranted
                            ? "已授权，手机远控与看屏解惑已就绪"
                            : (isWaitingSettingsToggle ? "请在系统弹窗点击「打开系统设置」勾选；再次点击本行也可打开设置" : "点击弹出系统授权框，再点「打开系统设置」勾选 Tally"),
                        symbol: "macwindow",
                        granted: screenGranted,
                        waiting: isWaitingSettingsToggle
                    ) {
                        if !isWaitingSettingsToggle {
                            _ = permissionManager.requestScreenRecordingAccess()
                            isWaitingSettingsToggle = true
                        } else {
                            permissionManager.openScreenRecordingPreferences()
                        }
                    }

                case .listen:
                    permissionRow(
                        title: "语音识别",
                        detail: speechGranted ? "端侧与云端语音转写均已就绪" : "用于在本机离线实时转写对话",
                        symbol: "waveform",
                        granted: speechGranted,
                        waiting: isWaitingSettingsToggle
                    ) {
                        Task { @MainActor in
                            _ = await permissionManager.requestSpeechRecognitionAccess()
                            refreshStatuses()
                            if !permissionManager.hasSpeechRecognitionAccess() {
                                permissionManager.openSpeechRecognitionPreferences()
                                isWaitingSettingsToggle = true
                            }
                        }
                    }

                    permissionRow(
                        title: "麦克风（可选 · 我方音轨）",
                        detail: micGranted ? "支持“对方 + 我”双轨实时分离" : "仅开启我方语音混音时需要，不开启也能单轨听系统声音",
                        symbol: "mic.fill",
                        granted: micGranted,
                        waiting: false
                    ) {
                        Task { @MainActor in
                            _ = await permissionManager.requestMicrophoneAccess()
                            refreshStatuses()
                            if !permissionManager.hasMicrophoneAccess() {
                                permissionManager.openMicrophonePreferences()
                            }
                        }
                    }

                case .accessibility:
                    permissionRow(
                        title: "辅助功能与后台控制",
                        detail: axStatus.isFullyVerified
                            ? "已就绪，支持滚轮透传与静默点击"
                            : (axStatus.needsRelaunchForPostEventCache
                                ? "系统已勾选，需要重启 Tally 让事件通道生效"
                                : (isWaitingSettingsToggle ? "请在系统弹窗点击「打开系统设置」勾选；再次点击本行也可打开设置" : "点击弹出系统授权框，在「辅助功能」中勾选 Tally")),
                        symbol: "hand.tap.fill",
                        granted: axStatus.isFullyVerified,
                        waiting: axStatus.needsRelaunchForPostEventCache || isWaitingSettingsToggle
                    ) {
                        if !isWaitingSettingsToggle {
                            _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                            isWaitingSettingsToggle = true
                        } else {
                            permissionManager.openAccessibilityPreferences()
                        }
                    }

                case .calendar:
                    permissionRow(
                        title: "Apple 日历（仅只读）",
                        detail: calendarGranted ? "已就绪，正在同步今日日程" : "用于读取会议议程、时间并提前推送「一键开听」",
                        symbol: "calendar",
                        granted: calendarGranted,
                        waiting: isWaitingSettingsToggle
                    ) {
                        Task { @MainActor in
                            let ok = await permissionManager.requestCalendarAccess()
                            refreshStatuses()
                            if !ok {
                                permissionManager.openCalendarPreferences()
                                isWaitingSettingsToggle = true
                            }
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            VStack(spacing: 8) {
                Button(action: handlePrimaryCTA) {
                    HStack(spacing: 7) {
                        Image(systemName: primaryCTASymbol)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(primaryCTALabel)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(palette.homeCTAGradient, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .shadow(color: palette.homeCTAGradientEnd.opacity(0.28), radius: 8, x: 0, y: 4)
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))

                if scenario == .startupCore && !screenGranted && waitingScreenToggle && !axStatus.isFullyVerified {
                    Button("先去开启辅助功能权限") {
                        startupFocus = .accessibility
                        _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                        waitingAXToggle = true
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.homeAccent)
                    .buttonStyle(.plain)
                }

                if needsRelaunchForCurrentScenario {
                    Button("未弹出系统提示？手动打开系统设置") {
                        openFallbackSystemPreferences()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.homeAccent)
                    .buttonStyle(.plain)
                }

                Button("稍后再说，先继续浏览", action: onDismiss)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.homeMuted)
                    .buttonStyle(.plain)
            }
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        symbol: String,
        granted: Bool,
        waiting: Bool,
        emphasized: Bool = false,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(granted ? Color.green.opacity(0.14) : palette.homeSoftSelection)
                    .frame(width: 32, height: 32)
                    .overlay(
                        Image(systemName: symbol)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(granted ? Color.green : palette.homeAccent)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.homeMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.green)
                } else if waiting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.homeMuted.opacity(0.65))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        granted
                            ? Color.green.opacity(0.35)
                            : (emphasized ? palette.homeAccent.opacity(0.75) : palette.homeBorder),
                        lineWidth: emphasized && !granted ? 1.4 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Dot-Grid Illustration Column

    private var rightIllustrationColumn: some View {
        ZStack(alignment: .topTrailing) {
            // Subtle architectural blueprint grid background
            Canvas { ctx, size in
                let step: CGFloat = 18
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += step
                }
                ctx.stroke(path, with: .color(palette.homeInk.opacity(0.055)), lineWidth: 0.7)
            }

            VStack(spacing: 14) {
                Spacer(minLength: 10)

                // Mock macOS System Permission Dialog Card
                VStack(spacing: 10) {
                    PrismBrandMark(size: 32, palette: palette)

                    Text(activePromptText)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)

                    HStack(spacing: 8) {
                        Text("拒绝")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.homeMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(palette.homeBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.homeBorder, lineWidth: 0.8)
                            )

                        Text("打开系统设置")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(palette.homeCTAGradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .padding(14)
                .frame(width: 224)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.homeBorder, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 14, x: 0, y: 6)

                Rectangle()
                    .fill(palette.homeBorder)
                    .frame(width: 1, height: 14)

                // Mock Privacy & Security Switch Card
                HStack(spacing: 10) {
                    PrismBrandMark(size: 20, palette: palette)
                    Text("Tally")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.homeInk)
                    Spacer()
                    ZStack(alignment: toggleDemoOn ? .trailing : .leading) {
                        Capsule()
                            .fill(Color(red: 0.19, green: 0.78, blue: 0.45))
                            .frame(width: 34, height: 19)
                        Circle()
                            .fill(.white)
                            .frame(width: 15, height: 15)
                            .padding(2)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(width: 224)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.homeBorder, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.05), radius: 8, x: 0, y: 3)

                Text(activeBreadcrumbs)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.homeMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)

                Spacer(minLength: 4)

                Button {
                    permissionManager.revealAppInFinder()
                } label: {
                    Label("在访达中定位 Tally", systemImage: "folder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.homeMuted)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.homeSurface.opacity(0.85), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.homeBorder, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.homeMuted)
                    .frame(width: 26, height: 26)
                    .background(palette.homeSurface.opacity(0.85), in: Circle())
                    .overlay(Circle().strokeBorder(palette.homeBorder, lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .padding(12)
        }
    }

    // MARK: - Helpers

    private var activePromptText: String {
        if scenario == .startupCore {
            switch startupFocus {
            case .screenRecording:
                return "“Tally”想要录制此电脑的屏幕与音频内容。"
            case .accessibility:
                return "“Tally”想要使用辅助功能控制此电脑。"
            }
        }
        return scenario.dialogPromptText
    }

    private var activeBreadcrumbs: String {
        if scenario == .startupCore {
            switch startupFocus {
            case .screenRecording:
                return "系统设置 → 隐私与安全性 → 屏幕录制与系统录音"
            case .accessibility:
                return "系统设置 → 隐私与安全性 → 辅助功能"
            }
        }
        return scenario.systemSettingBreadcrumbs
    }

    private var isScenarioSatisfied: Bool {
        switch scenario {
        case .startupCore: return screenGranted && axStatus.isFullyVerified
        case .pin: return screenGranted
        case .listen: return speechGranted
        case .accessibility: return axStatus.isFullyVerified
        case .calendar: return calendarGranted
        }
    }

    private var needsRelaunchForCurrentScenario: Bool {
        switch scenario {
        case .startupCore:
            return (!screenGranted && waitingScreenToggle) || axStatus.needsRelaunchForPostEventCache
        case .accessibility:
            return axStatus.needsRelaunchForPostEventCache
        case .pin:
            return isWaitingSettingsToggle && !screenGranted
        default:
            return false
        }
    }

    private var primaryCTALabel: String {
        if isScenarioSatisfied {
            return "核心权限已就绪，立即继续"
        }
        switch scenario {
        case .startupCore:
            if !screenGranted {
                return waitingScreenToggle ? "已勾选屏幕录制？重启 Tally 生效" : "请求「屏幕录制」授权"
            }
            return axStatus.needsRelaunchForPostEventCache ? "重启 Tally 使辅助功能生效" : "请求「辅助功能」授权"
        case .accessibility:
            return axStatus.needsRelaunchForPostEventCache ? "重启 Tally 立即生效" : "请求「辅助功能」授权"
        case .pin:
            return isWaitingSettingsToggle ? "已勾选？重启 Tally 生效" : "请求「屏幕录制」授权"
        case .listen:
            return "授权语音与系统设置"
        case .calendar:
            return calendarGranted ? "完成" : "请求访问本地日历"
        }
    }

    private var primaryCTASymbol: String {
        if isScenarioSatisfied { return "checkmark.circle.fill" }
        if needsRelaunchForCurrentScenario { return "arrow.clockwise" }
        return "gearshape"
    }

    private func handlePrimaryCTA() {
        if isScenarioSatisfied {
            onContinue()
            return
        }
        switch scenario {
        case .startupCore:
            if !screenGranted {
                startupFocus = .screenRecording
                if waitingScreenToggle {
                    permissionManager.relaunchApp()
                } else {
                    _ = permissionManager.requestScreenRecordingAccess()
                    waitingScreenToggle = true
                }
            } else {
                startupFocus = .accessibility
                if axStatus.needsRelaunchForPostEventCache {
                    permissionManager.relaunchApp()
                } else if !waitingAXToggle {
                    _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                    waitingAXToggle = true
                } else {
                    permissionManager.openAccessibilityPreferences()
                }
            }
        case .pin:
            if isWaitingSettingsToggle {
                permissionManager.relaunchApp()
            } else {
                _ = permissionManager.requestScreenRecordingAccess()
                isWaitingSettingsToggle = true
            }
        case .listen:
            Task { @MainActor in
                let speechOk = await permissionManager.requestSpeechRecognitionAccess()
                refreshStatuses()
                if !speechOk {
                    permissionManager.openSpeechRecognitionPreferences()
                    isWaitingSettingsToggle = true
                }
            }
        case .accessibility:
            if axStatus.needsRelaunchForPostEventCache {
                permissionManager.relaunchApp()
            } else if !isWaitingSettingsToggle {
                _ = permissionManager.requestEventPassthroughAccess(openPreferencesIfDenied: false)
                isWaitingSettingsToggle = true
            } else {
                permissionManager.openAccessibilityPreferences()
            }
        case .calendar:
            Task { @MainActor in
                let ok = await permissionManager.requestCalendarAccess()
                refreshStatuses()
                if ok {
                    onContinue()
                } else {
                    permissionManager.openCalendarPreferences()
                    isWaitingSettingsToggle = true
                }
            }
        }
    }

    private func refreshStatuses() {
        screenGranted = permissionManager.hasScreenRecordingAccess()
        axStatus = permissionManager.passthroughPermissionStatus()
        speechGranted = permissionManager.hasSpeechRecognitionAccess()
        micGranted = permissionManager.hasMicrophoneAccess()
        calendarGranted = permissionManager.hasCalendarAccess()
        if scenario == .startupCore, screenGranted, !axStatus.isFullyVerified {
            startupFocus = .accessibility
        }
    }

    private func openFallbackSystemPreferences() {
        switch scenario {
        case .startupCore:
            if !screenGranted && startupFocus == .screenRecording {
                permissionManager.openScreenRecordingPreferences()
            } else {
                permissionManager.openAccessibilityPreferences()
            }
        case .pin:
            permissionManager.openScreenRecordingPreferences()
        case .accessibility:
            permissionManager.openAccessibilityPreferences()
        case .listen:
            permissionManager.openSpeechRecognitionPreferences()
        case .calendar:
            permissionManager.openCalendarPreferences()
        }
    }
}
