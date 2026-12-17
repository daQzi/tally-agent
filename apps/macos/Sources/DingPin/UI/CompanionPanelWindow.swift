import AppKit
import CoreImage
import DingPinCore
import SwiftUI

@MainActor
public final class CompanionPanelController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    public var isOpen: Bool {
        window != nil && (window?.isVisible ?? false)
    }

    public func show(appState: AppState, companion: CompanionController) {
        if let existing = window {
            existing.appearance = ThemeManager.shared.preferredNSAppearance
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 438, height: 610),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.tr("settings.remote.panel_title", default: "Tally 手机伴侣")
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.appearance = ThemeManager.shared.preferredNSAppearance
        win.isReleasedWhenClosed = false
        win.delegate = self

        let hosting = NSHostingController(
            rootView: CompanionWorkspaceContentView(appState: appState, companion: companion)
        )
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: 438, height: 610))
        win.center()
        window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func close() {
        window?.close()
    }

    public func refreshAppearance() {
        window?.appearance = ThemeManager.shared.preferredNSAppearance
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}

private enum CompanionQRMode: String, CaseIterable {
    case androidNative
    case webFallback
}

public struct CompanionWorkspaceContentView: View {
    @Bindable var appState: AppState
    @Bindable var companion: CompanionController

    public init(appState: AppState, companion: CompanionController) {
        self.appState = appState
        self.companion = companion
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedCodeFeedback: Bool = false
    @State private var copiedFeedback: Bool = false
    @State private var copiedAPKFeedback: Bool = false
    @State private var qrMode: CompanionQRMode = .androidNative
    #if DEBUG
    @State private var localTest = true
    private var useLAN: Bool { localTest && companion.allowDingPinNetwork && qrMode == .androidNative }
    private var androidURL: String? { useLAN ? companion.localTestAPKURL : companion.apkDownloadURLString }
    private var nativeQR: String? { useLAN ? companion.localTestQR : companion.openuuPairQRString }
    #else
    private var useLAN: Bool { false }
    private var androidURL: String? { companion.apkDownloadURLString }
    private var nativeQR: String? { companion.openuuPairQRString }
    #endif
    @State private var hasInputPermission = true

    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    public var body: some View {
        let _ = appState.languageRevision
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerCard
                if companion.allowControl && !hasInputPermission {
                    HStack(spacing: 12) {
                        Label("手机可以看到画面，但 Mac 未授权 Tally 执行点击和键盘输入。", systemImage: "hand.raised")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("开启辅助功能") { appState.openAccessibilitySettings() }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                    }
                    .padding(12).background(ReelPlate())
                }
                if !companion.accessPaused {
                    if !useLAN { openuuIdentityCard }
                    qrCard
                }
                footerActionCard
            }
            .padding(18)
        }
        .background(palette.homeBackground)
        .foregroundStyle(palette.homeInk)
        .onChange(of: companion.openuuClientConnected, initial: true) { _, _ in
            hasInputPermission = appState.hasAccessibilityPermission()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasInputPermission = appState.hasAccessibilityPermission()
            companion.refreshNetworkAddresses()
        }
    }

    private var headerCard: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(companion.isRunning ? (companion.isClientRecentlyActive ? Color.green : palette.homeAccent) : Color.secondary)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(L10n.tr("nav.remote", default: "手机伴侣"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(companion.openuuLinkBadge)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (companion.openuuClientConnected ? Color.green : palette.homeAccent).opacity(0.16),
                            in: Capsule()
                        )
                        .foregroundStyle(companion.openuuClientConnected ? Color.green : palette.homeAccent)
                }
                Text(companion.statusSummaryText)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.homeMuted)
            }

            Spacer()

            Button(companion.accessPaused ? L10n.tr("remote.access.resume", default: "恢复远控") :
                (companion.isRunning ? L10n.tr("common.stop", default: "停止") : L10n.tr("common.start", default: "启动"))) {
                if companion.isRunning {
                    companion.stopRemoteAccess()
                } else {
                    Task { await companion.resumeRemoteAccess() }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(companion.isStarting || (!companion.isRunning &&
                !companion.allowDingPinNetwork && !companion.allowTailscale))
        }
        .padding(12)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 0.5))
    }

    private var openuuIdentityCard: some View {
        VStack(alignment: .leading, spacing: 10) {

            if companion.allowDingPinNetwork {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("9 位设备识别码")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.homeMuted)
                        Text(companion.openuuFormattedCode.isEmpty ? "--- --- ---" : companion.openuuFormattedCode)
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }

                    Spacer()

                    Button(copiedCodeFeedback ? "已复制" : "复制") {
                        let textToCopy = companion.openuuFormattedCode.isEmpty ? companion.openuuDeviceCode : companion.openuuFormattedCode
                        guard !textToCopy.isEmpty else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(textToCopy, forType: .string)
                        copiedCodeFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                            copiedCodeFeedback = false
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(companion.openuuDeviceCode.isEmpty)
                }

                Divider()

            } else if companion.allowTailscale, let endpoint = companion.tailscaleEndpoint {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Tailscale")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                    Text(endpoint)
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                }
                Divider()
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("6 位访问密码")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.homeMuted)
                    Text(companion.openuuPin.isEmpty ? "------" : companion.openuuPin)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .textSelection(.enabled)
                }

                Spacer()

                Button("重置密码") {
                    companion.rotateOpenUUPin()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 0.5))
    }

    private var pairingSummary: String {
        if useLAN { return "同一 Wi-Fi · 局域网直连" }
        if companion.allowDingPinNetwork && companion.allowTailscale && companion.tailscaleAddress != nil {
            return L10n.tr("connection.qr_both", default: "One scan saves both connection methods")
        }
        return companion.allowDingPinNetwork
            ? L10n.tr("connection.with_code", default: "Connect using the device code") : "Tailscale"
    }

    private var qrCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if companion.allowDingPinNetwork {
                Picker("配对模式", selection: $qrMode) {
                    Text(L10n.tr("settings.remote.tab_app_qr", default: "手机 App 扫码")).tag(CompanionQRMode.androidNative)
                    Text(L10n.tr("settings.remote.tab_web_console", default: "浏览器访问")).tag(CompanionQRMode.webFallback)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            let native = qrMode == .androidNative || !companion.allowDingPinNetwork
            #if DEBUG
            if companion.allowDingPinNetwork && native {
                Toggle("局域网调试 · 无需远程授权码", isOn: $localTest)
                if localTest { Text("手机和电脑连同一 Wi-Fi，在 Tally 手机端扫码。首次配对请点「连接」。")
                    .font(.callout).foregroundStyle(palette.homeMuted) }
            }
            #endif
            let activeQRString = native ? nativeQR : companion.webDirectQRURLString
            let copyTargetString = native
                ? activeQRString
                : (companion.webDirectShareURLString ?? activeQRString)
            if let urlString = activeQRString, let qrImage = generateQRNSImage(from: urlString) {
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 172, height: 172)
                            .padding(10)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        if native {
                            Text(L10n.tr("settings.remote.qr_hint", default: "打开 Tally 手机端（iOS / Android）扫一扫即可连接"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.homeMuted)
                                .multilineTextAlignment(.center)
                        } else {
                            Text(L10n.tr("settings.remote.web_qr_hint", default: "用手机浏览器扫码打开（无需安装 App）"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.homeMuted)
                        }
                    }
                    Spacer()
                }

                HStack(spacing: 8) {
                    let displayCopyText = native
                        ? pairingSummary
                        : (copyTargetString ?? urlString)
                    Text(displayCopyText)
                        .font(.system(size: 11, design: qrMode == .androidNative ? .default : .monospaced))
                        .foregroundStyle(palette.homeMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer()

                    let copyTitle = native
                        ? L10n.tr("settings.remote.copy_pair_code", default: "复制配对链接")
                        : L10n.tr("settings.remote.copy_web_link", default: "复制 Web 链接")
                    Button(copiedFeedback ? L10n.tr("common.copied", default: "已复制") : copyTitle) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyTargetString ?? urlString, forType: .string)
                        copiedFeedback = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                            copiedFeedback = false
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }

                if qrMode == .androidNative, let apkURL = androidURL {
                    HStack(spacing: 8) {
                        Text("Android 局域网安装包")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.homeMuted)
                            .lineLimit(1)

                        Spacer()

                        Button(copiedAPKFeedback ? L10n.tr("common.copied", default: "已复制") : "复制 APK 链接") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(apkURL, forType: .string)
                            copiedAPKFeedback = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                copiedAPKFeedback = false
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Text(companion.errorMessage ?? (useLAN && companion.isRunning ? "等待局域网地址和配对信息，请检查 Wi-Fi 或刷新网络。" : companion.allowDingPinNetwork || (companion.allowTailscale && companion.tailscaleAddress != nil)
                         ? L10n.tr("connection.qr_waiting", default: "Waiting for the pairing code…")
                         : L10n.tr("connection.no_modes", default: "Enable an available connection method.")))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeMuted)
                    Button("刷新网络并启动") {
                        companion.refreshNetworkAddresses()
                        if !companion.isRunning {
                            Task { await companion.start() }
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
        }
        .padding(12)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 0.5))
    }

    private var footerActionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if companion.isPrivacyCurtainActive {
                    Button(L10n.tr("settings.remote.privacy_exit", default: "解除防窥")) {
                        companion.disablePrivacyCurtainLocally()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button(L10n.tr("settings.remote.privacy_btn", default: "熄屏防窥")) {
                        _ = companion.enablePrivacyCurtainLocally(lockOnDisconnect: false)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }

                if companion.reflowedPinCount > 0 {
                    Button("还原窗口 (\(companion.reflowedPinCount))") {
                        companion.restoreAllReflowedWindows()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("连接设置…") {
                    appState.openSettings(initialSection: .phoneRemote)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            HStack {
                Text(companion.lastActionToast.isEmpty
                    ? "正在关注 \(appState.bots.activeCount) 件事 · 高级开关请在连接设置调整"
                    : companion.lastActionToast)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.homeMuted)
                    .lineLimit(1)

                Spacer()

                if appState.sessions.isEmpty {
                    Button("新建关注") {
                        appState.bots.newConversation(); appState.openMainHome()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(12)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.homeBorder, lineWidth: 0.5))
    }

    private static var cachedQRString: String = ""
    private static var cachedQRImage: NSImage?

    private func generateQRNSImage(from string: String) -> NSImage? {
        if Self.cachedQRString == string, let cached = Self.cachedQRImage {
            return cached
        }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = SharedCIContext.shared.createCGImage(scaled, from: scaled.extent) else { return nil }
        let img = NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
        Self.cachedQRString = string
        Self.cachedQRImage = img
        return img
    }
}
