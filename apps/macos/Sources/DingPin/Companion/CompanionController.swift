import AppKit
import DingPinCore
import Foundation
import os
@preconcurrency import Speech
import TallySharedUI

@Observable
@MainActor
public final class CompanionController {
    public var isRunning: Bool = false
    public var isStarting: Bool = false
    public var isClientConnected: Bool { openuuClientConnected }
    public var port: UInt16 = 0
    public var sessionToken: String = CompanionSecurityToken.generateHexToken(byteCount: 16)
    public var allowControl: Bool = true {
        didSet {
            syncFastInputState()
            if !allowControl {
                openuuInjector.releaseRemoteInput()
                openuuCaptureManager?.cancelWindowFollow()
                if oldValue && openuuClientConnected {
                    cancelOpenUUSessionEvents()
                    openuuCaptureManager?.useVirtualDisplayMode = false
                    openuuSessionTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.releaseLayout()
                        guard !Task.isCancelled else { return }
                        self.resetLayoutFocus(self.layout.window)
                        self.openuuSessionTask = nil
                        self.drainOpenUUSessionEvents()
                    }
                }
            }
            if oldValue != allowControl { pushHostStatusSnapshot() }
            syncRemoteToolsPolicy()
            refreshAccessNotice()
        }
    }

    public func syncRemoteToolsPolicy() {
        let allowFiles = allowControl && (appState?.persisted.allowRemoteFiles ?? true)
        let allowTerminal = allowControl && (appState?.persisted.allowRemoteTerminal ?? true)
        openuuBridge?.setRemoteToolsPolicy(allowFiles: allowFiles, allowTerminal: allowTerminal)
    }

    public var openuuPort: UInt16 = 0
    public var openuuDeviceCode: String = ""
    public var openuuFormattedCode: String = ""
    public var openuuPin: String = UserDefaults.standard.string(forKey: "dingpin.openuu.pin") ?? ""
    public var openuuTicket: String = ""
    public var openuuClientConnected: Bool = false {
        didSet { syncFastInputState() }
    }
    public var hasConnectedMobileClient: Bool { openuuClientConnected }
    public var openuuLinkMode: String = ""
    public var openuuLinkRTTMs: UInt32 = 0
    public var openuuStatusText: String = "未启动"
    public private(set) var directOnlyNoRelay: Bool = (UserDefaults.standard.object(forKey: "dingpin.openuu.directOnlyNoRelay") as? Bool) ?? false
    public private(set) var allowDingPinNetwork = UserDefaults.standard.object(forKey: "dingpin.companion.allowDingPinNetwork") as? Bool ?? true
    public private(set) var allowTailscale = UserDefaults.standard.object(forKey: "dingpin.companion.allowTailscale") as? Bool ?? true
    private var pairingDeviceID = ""
    private var pairingFingerprint = ""
    public var availableAddresses: [CompanionNetworkAddress] = []
    public var selectedAddressIndex: Int = 0
    public var lastClientIP: String?
    @ObservationIgnored public var lastClientActivityAt: Date?
    public var lastActionToast: String = ""
    public var errorMessage: String?
    public var isPrivacyCurtainActive: Bool = false { didSet { refreshAccessNotice() } }
    public private(set) var accessPaused = UserDefaults.standard.bool(forKey: "dingpin.remote.accessPaused") {
        didSet { syncFastInputState() }
    }
    @ObservationIgnored private nonisolated let fastInputState = OSAllocatedUnfairLock(
        initialState: (connected: false, allowControl: true, paused: false, lastWindowID: UInt32(0))
    )

    private func syncFastInputState() {
        let connected = openuuClientConnected
        let control = allowControl
        let paused = accessPaused
        fastInputState.withLock { state in
            state.connected = connected
            state.allowControl = control
            state.paused = paused
            if !connected { state.lastWindowID = 0 }
        }
    }
    public private(set) var hasActiveVirtualDisplay: Bool = false
    private var rescueStateRevision: Int = 0
    public var needsWindowOrVirtualDisplayRescue: Bool {
        _ = rescueStateRevision
        return hasActiveVirtualDisplay
            || openuuVirtualDisplay.hasActiveOrParkedVirtualDisplay
            || openuuVirtualDisplay.hasTrackedMovedWindows
            || mobileViewportCoordinator.hasTrackedWindows
    }
    private let accessPanel = RemoteAccessPanel()
    private var remoteDevice = ""
    private var sharedTargets: [UInt32: String] = [:]
    private var lastInputBundle: String?

    private let server = CompanionServer()
    private let privacyCurtainManager = MacPrivacyCurtainManager()
    private let screenUnlocker = MacScreenUnlocker()
    private let nativeFileDrop = NativeFileDropService()
    public var isMobileClientBackgrounded: Bool = false
    @ObservationIgnored private lazy var cachedWolMacAddress: String? = WakeOnLAN.primaryHardwareMACAddress()

    private var openuuBridge: OpenUUBridge?
    private var pendingCloudRelayToken: RelayTokenResponse?
    private var openuuCaptureManager: MultiWindowCaptureManager?
    private let openuuInjector = InputInjector()
    private let openuuVirtualDisplay = VirtualDisplayManager()
    private let openuuClipboard = ClipboardSyncManager()
    private let openuuSleepPreventer = SleepPreventer()
    private var openuuIdentityPollTask: Task<Void, Never>?
    private var openuuPendingDroppedFiles: [UInt32: [URL]] = [:]
    private var openuuPendingDropTasks: [UInt32: Task<Void, Never>] = [:]

    func isRemoteFocus(_ bundleID: String) -> Bool {
        guard openuuClientConnected, let active = openuuActiveBundleID else { return false }
        return active == MultiWindowCaptureManager.fullDesktopBundleID
            || active.caseInsensitiveCompare(bundleID) == .orderedSame
    }

    private var openuuActiveBundleID: String? {
        didSet { previewTask?.cancel() }
    }
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    private var lastPreviewRequest = Date.distantPast
    private var openuuSessionEvents: [ControlEventMessage] = []
    private var openuuSessionTask: Task<Void, Never>?
    private var connectionCleanup: Task<Void, Never>?
    private var openSequence: UInt64 = 0
    private var openStartedAt: TimeInterval = 0
    private var suspendedForSystemSleep: Bool = false
    public let linkDiagnosticsCoordinator = LinkDiagnosticsCoordinator()
    private let mobileViewportCoordinator = MobileViewportCoordinator()
    private let hostAppLibraryCatalog = HostAppLibraryCatalog()

    private var stageGraceTask: Task<Void, Never>?
    private var appIconBase64Cache: [String: String] = [:]
    private var appListPushTask: Task<Void, Never>?
    private var appListPushPendingIncludeInstalled = false
    private var appListPushPending = false

    private weak var appState: AppState?

    public init(appState: AppState) {
        self.appState = appState
        for key in ["coordURL", "relayURL", "relayAuthToken", "publicFallback", "allowInsecureTls"] {
            UserDefaults.standard.removeObject(forKey: "dingpin.openuu.\(key)")
        }
        refreshNetworkAddresses()
        privacyCurtainManager.onStateChanged = { [weak self] active, message in
            guard let self else { return }
            self.isPrivacyCurtainActive = active
            self.lastActionToast = message
            self.appState?.refreshWatchListenKeepAwake()
            self.pushOpenUUPrivacyState(messageOverride: message)
        }
        openuuVirtualDisplay.onLifecycleStateChanged = { [weak self] in
            guard let self else { return }
            self.hasActiveVirtualDisplay = self.openuuVirtualDisplay.hasActiveOrParkedVirtualDisplay
        }
    }

    public var tailscaleAddress: String? {
        availableAddresses.first(where: { $0.kind == .tailscale })?.ip
    }

    public var tailscaleEndpoint: String? {
        guard let address = tailscaleAddress else { return nil }
        let host = address.contains(":") ? "[\(address)]" : address
        return "\(host):\(openuuPort > 0 ? openuuPort : 39481)"
    }

    public func setConnectionModes(dingPin: Bool, tailscale: Bool) {
        guard !isStarting, dingPin != allowDingPinNetwork || tailscale != allowTailscale else { return }
        allowDingPinNetwork = dingPin
        allowTailscale = tailscale
        UserDefaults.standard.set(dingPin, forKey: "dingpin.companion.allowDingPinNetwork")
        UserDefaults.standard.set(tailscale, forKey: "dingpin.companion.allowTailscale")
        if isRunning {
            stop()
            Task { await start() }
        }
    }

    public var selectedAddress: CompanionNetworkAddress? {
        guard !availableAddresses.isEmpty else { return nil }
        let idx = min(max(0, selectedAddressIndex), availableAddresses.count - 1)
        return availableAddresses[idx]
    }

    #if DEBUG
    var localTestAPKURL: String? {
        guard allowDingPinNetwork, isRunning, port > 0,
              let ip = availableAddresses.first(where: { $0.kind == .lan })?.ip,
              Self.locateAndroidAPKURL() != nil else { return nil }
        return RemotePairURI.apkDownloadURL(host: ip, httpPort: port)
    }
    #endif

    public var apkDownloadURLString: String? {
        guard isRunning, port > 0, let addr = selectedAddress else { return nil }
        return RemotePairURI.apkDownloadURL(host: addr.ip, httpPort: port)
    }

    public var openuuLinkBadge: String {
        if !openuuLinkMode.isEmpty {
            let tierLabel = StreamNetworkTier(rawValue: openuuLinkMode)?.label ?? openuuLinkMode
            return openuuLinkRTTMs > 0 ? "\(tierLabel) · \(openuuLinkRTTMs)ms" : tierLabel
        }
        if openuuClientConnected {
            return "QUIC 已连接"
        }
        return isRunning && openuuPort > 0 ? "QUIC 等待连接" : "未启动"
    }

    public var openuuPairQRString: String? { pairingURL(lanOnly: false) }

    #if DEBUG
    var localTestQR: String? { pairingURL(lanOnly: true) }
    #endif

    private func pairingURL(lanOnly: Bool) -> String? {
        guard isRunning, openuuPort > 0 else { return nil }
        let lan = allowDingPinNetwork ? availableAddresses.first(where: { $0.kind == .lan })?.ip : nil
        if lanOnly && (lan == nil || openuuPin.isEmpty || pairingFingerprint.isEmpty) { return nil }
        let tailscale = !lanOnly && allowTailscale ? tailscaleAddress : nil
        guard tailscale != nil || (allowDingPinNetwork && (!openuuDeviceCode.isEmpty || lan != nil)) else { return nil }

        var comps = URLComponents()
        comps.scheme = "tally"
        comps.host = "connect"
        var items = [
            URLQueryItem(name: "network", value: allowDingPinNetwork ? "1" : "0"),
            URLQueryItem(name: "id", value: pairingDeviceID),
            URLQueryItem(name: "fp", value: pairingFingerprint),
            URLQueryItem(name: "code", value: lanOnly ? "" : openuuDeviceCode),
            URLQueryItem(name: "pin", value: openuuPin),
            URLQueryItem(name: "name", value: Host.current().localizedName ?? "Tally Mac"),
            URLQueryItem(name: "port", value: "\(openuuPort)")
        ]
        if let lan { items.append(URLQueryItem(name: "lan", value: lan)) }
        if let tailscale { items.append(URLQueryItem(name: "ts", value: tailscale)) }
        if !lanOnly, let bc = appState?.cloudAccount.latestBindingCode, !bc.isEmpty {
            items.append(URLQueryItem(name: "bc", value: bc))
        }
        comps.queryItems = items
        return comps.string
    }

    public var isClientRecentlyActive: Bool {
        if openuuClientConnected { return true }
        guard let lastClientActivityAt else { return false }
        return Date().timeIntervalSince(lastClientActivityAt) <= 12.0
    }

    public var statusSummaryText: String {
        if accessPaused { return L10n.tr("remote.access.paused", default: "远控已暂停。恢复后，设备才能重新连接。") }
        if !isRunning { return "未启动" }
        if openuuClientConnected { return "QUIC · \(openuuLinkBadge)" }
        if isClientRecentlyActive, let ip = lastClientIP { return "手机已连 (\(ip))" }
        return openuuPort > 0 ? "QUIC :\(openuuPort) · 等待手机连接" : "等待手机扫码"
    }

    public func refreshNetworkAddresses() {
        let previousIP = selectedAddress?.ip
        let lan = CompanionNetworkInspector.discoverLocalAddresses().filter { $0.kind == .lan }
        let tailscale = OpenUUBridge.tailscaleAddresses().map {
            CompanionNetworkAddress(kind: .tailscale, interfaceName: "Tailscale", ip: $0)
        }
        let discovered = lan + tailscale
        if availableAddresses != discovered { availableAddresses = discovered }
        if let previousIP, let matchIdx = discovered.firstIndex(where: { $0.ip == previousIP }) {
            selectedAddressIndex = matchIdx
        } else {
            selectedAddressIndex = 0
        }
    }

    private func refreshAccessNotice() {
        var notices: [RemoteAccessNotice] = []
        let desktop = L10n.tr("remote.access.desktop", default: "整个桌面")
        let unknown = L10n.tr("remote.access.unknown", default: "未知设备")
        if openuuClientConnected {
            let all = RemoteAccess.targets(
                Set(sharedTargets.values),
                focused: lastInputBundle ?? openuuActiveBundleID,
                desktop: MultiWindowCaptureManager.fullDesktopBundleID
            )
            let apps = all.map { bundle in
                if bundle == MultiWindowCaptureManager.fullDesktopBundleID { return desktop }
                return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName ?? bundle
            }
            notices.append(RemoteAccessNotice(
                device: remoteDevice.isEmpty ? unknown : remoteDevice,
                target: apps.isEmpty ? nil : apps.joined(separator: " · "),
                allowsControl: allowControl
            ))
        }
        accessPanel.update(accessPaused ? [] : notices, privacy: isPrivacyCurtainActive) { [weak self] in
            self?.stopRemoteAccess()
        }
    }

    func stopRemoteAccess() {
        accessPaused = true
        UserDefaults.standard.set(true, forKey: "dingpin.remote.accessPaused")
        stop()
        rotateToken()
        lastActionToast = statusSummaryText
    }

    func resumeRemoteAccess() async {
        accessPaused = false
        UserDefaults.standard.removeObject(forKey: "dingpin.remote.accessPaused")
        await start()
    }

    public func start() async {
        guard !accessPaused, !isRunning, !isStarting else { return }
        guard allowDingPinNetwork || allowTailscale else {
            errorMessage = L10n.tr("connection.no_modes", default: "Enable an available connection method.")
            return
        }
        isStarting = true
        await recovery?.value
        guard isStarting, !accessPaused else { return }
        errorMessage = nil
        refreshNetworkAddresses()

        server.setAllowsTailscale(allowTailscale)
        server.requestHandler = { [weak self] request in
            guard let self else {
                return CompanionHTTPResponse.text("Unavailable", statusCode: 503, statusText: "Service Unavailable")
            }
            return await self.handleHTTPRequest(request)
        }

        do {
            if allowDingPinNetwork {
                port = try await server.start()
                guard isStarting, !accessPaused else { stop(); return }
            }
            startOpenUUHost()
            if openuuPort == 0 && port == 0 {
                stop()
                errorMessage = L10n.tr("settings.remote.host_failed", default: "Failed to start remote host service")
                return
            }
            isRunning = true
            isStarting = false
            appState?.cloudAccount.notifyHostRunningStateChanged()
            if openuuPort > 0 {
                lastActionToast = L10n.format("settings.remote.service_started", default: "已启动高速远控服务（QUIC 端口 %d）", Int(openuuPort))
            } else if port > 0 {
                lastActionToast = L10n.format("settings.remote.service_started", default: "手机伴侣已启动（端口 %d）", Int(port))
            }
        } catch {
            isRunning = false
            isStarting = false
            port = 0
            errorMessage = error.localizedDescription
        }
    }

    public func stop(synchronousForShutdown: Bool = false) {
        stageGraceTask?.cancel()
        stageGraceTask = nil
        stopOpenUUHost(synchronousForShutdown: synchronousForShutdown)
        refreshAccessNotice()
        privacyCurtainManager.disable(reason: .companionStopped)
        isPrivacyCurtainActive = false
        server.stop()
        server.requestHandler = nil
        isRunning = false
        isStarting = false
        port = 0
        lastClientActivityAt = nil
        lastClientIP = nil
        appState?.cloudAccount.notifyHostRunningStateChanged()
    }

    func appLink(for pinID: UUID? = nil) -> String? {
        let code = openuuDeviceCode.filter { $0.isASCII && $0.isNumber }
        var items: [URLQueryItem] = []
        if code.count == 9 { items.append(URLQueryItem(name: "code", value: code)) }
        if let pinID { items.append(URLQueryItem(name: "pin", value: pinID.uuidString)) }
        guard !items.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "tally"
        comps.host = "remote"
        comps.queryItems = items
        return comps.string
    }

    public func rotateToken() {
        sessionToken = CompanionSecurityToken.generateHexToken(byteCount: 16)
        lastClientActivityAt = nil
        lastClientIP = nil
        lastActionToast = "已重置会话令牌，旧手机端需重新扫码"
    }

    @discardableResult
    public func enablePrivacyCurtainLocally(lockOnDisconnect: Bool = false) -> (ok: Bool, message: String) {
        let excludeID: CGDirectDisplayID? = openuuVirtualDisplay.displayID != 0 ? openuuVirtualDisplay.displayID : nil
        let res = privacyCurtainManager.enable(
            excludingVirtualDisplayID: excludeID,
            lockOnDisconnect: lockOnDisconnect
        )
        isPrivacyCurtainActive = privacyCurtainManager.isActive
        appState?.refreshWatchListenKeepAwake()
        pushOpenUUPrivacyState(messageOverride: res.ok ? nil : res.message)
        lastActionToast = res.ok ? "已开启纯黑熄屏防窥（连按 3 次 Esc / ⌃⌥Esc / 动鼠标点「解除防窥」退出）" : res.message
        return res
    }

    public func disablePrivacyCurtainLocally() {
        privacyCurtainManager.disable(reason: .emergencyEscape)
        isPrivacyCurtainActive = privacyCurtainManager.isActive
        appState?.refreshWatchListenKeepAwake()
        pushOpenUUPrivacyState()
    }

    // MARK: - HTTP Request Routing (Local Android APK download helper)

    private func handleHTTPRequest(_ req: CompanionHTTPRequest) async -> CompanionHTTPResponse {
        guard !accessPaused, isRunning else { return .text("Unavailable", statusCode: 503) }
        if !isAllowedHostHeader(req.headers["host"]) {
            return CompanionHTTPResponse.text("Forbidden Host", statusCode: 403, statusText: "Forbidden")
        }
        if req.method == "GET" && req.path == "/download/dingpin-android.apk" {
            return handleDownloadAndroidAPK()
        }
        return .text("Not Found", statusCode: 404, statusText: "Not Found")
    }

    private func isAllowedHostHeader(_ rawHost: String?) -> Bool {
        guard let rawHost, !rawHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let cleaned = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostWithoutPort: String
        if let colon = cleaned.lastIndex(of: ":"), !cleaned.hasSuffix("]") {
            let portPart = String(cleaned[cleaned.index(after: colon)...])
            if port > 0 && UInt16(portPart) != port { return false }
            hostWithoutPort = String(cleaned[..<colon])
        } else {
            hostWithoutPort = cleaned
        }
        if hostWithoutPort == "localhost" || hostWithoutPort == "127.0.0.1" { return true }
        if availableAddresses.contains(where: { $0.ip.lowercased() == hostWithoutPort }) { return true }
        return hostWithoutPort.hasSuffix(".local") || hostWithoutPort.hasSuffix(".ts.net")
    }

    private func handleDownloadAndroidAPK() -> CompanionHTTPResponse {
        if let url = Self.locateAndroidAPKURL(),
           let data = try? Data(contentsOf: url),
           !data.isEmpty {
            return CompanionHTTPResponse(
                statusCode: 200,
                statusText: "OK",
                contentType: "application/vnd.android.package-archive",
                body: data,
                extraHeaders: ["Content-Disposition": "attachment; filename=\"Tally-Android.apk\""]
            )
        }
        let hint = "这台电脑尚未提供 Android 安装包。"
        return CompanionHTTPResponse(
            statusCode: 404,
            statusText: "Not Found",
            contentType: "text/plain; charset=utf-8",
            body: Data(hint.utf8)
        )
    }

    private static func locateAndroidAPKURL() -> URL? {
        var candidates: [URL] = []
        if let envPath = ProcessInfo.processInfo.environment["DINGPIN_ANDROID_APK_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            candidates.append(URL(fileURLWithPath: envPath))
        }
        if let bundleRes = Bundle.main.resourceURL?.appendingPathComponent("dingpin-android.apk") {
            candidates.append(bundleRes)
        }
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSupport.appendingPathComponent("Tally/dingpin-android.apk"))
        }
        return candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    private func scheduleStageGraceCleanup() {
        stageGraceTask?.cancel()
        stageGraceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, !self.openuuClientConnected else { return }
            if self.privacyCurtainManager.isActive {
                self.privacyCurtainManager.disable(reason: .disconnectTimeout)
                self.isPrivacyCurtainActive = self.privacyCurtainManager.isActive
            }
        }
    }

    // MARK: - OpenUU (MIT) QUIC / iroh Host + Tally Agent Extension Orchestration

    private struct OpenUUHostStateExt: Encodable {
        struct Capabilities: Encodable {
            let protocolVersion = 1
            let supportsDedicatedDisplay = AXIsProcessTrusted() && CGPreflightScreenCaptureAccess() &&
                NSClassFromString("CGVirtualDisplay") != nil
            let supportsMaximize = AXIsProcessTrusted()
        }
        let windowLayout = Capabilities()
        let allowControl: Bool
        let pins: [String] = []
        let watchRules: [String: String] = [:]
        let hostScreenLocked: Bool
        let hostDisplayAsleep: Bool
        let keepAwakeActive: Bool
        let wolMacAddress: String?
    }

    private struct OpenUUPowerStateExt: Encodable {
        let hostScreenLocked: Bool
        let hostDisplayAsleep: Bool
        let keepAwakeActive: Bool
        let reason: String
    }

    private struct OpenUUPrivacyStateExt: Codable {
        let privacyEnabled: Bool
        let lockOnExit: Bool
        let message: String
    }

    private struct OpenUUAdaptStateExt: Codable {
        let pinId: String?
        let bundleId: String
        let profile: String
        let splitPaneRatio: Double?
        let recommendedGesturePreset: String
        let adaptStatus: String?
        let zoomSupported: Bool?
        let recommendedSplitFocus: String?
        let actualWindowWidth: Double?
        let actualWindowHeight: Double?
        let adaptReason: String?
    }

    private struct OpenUUTouchNativeFeedbackExt: Codable {
        let windowId: UInt32
        let snapped: Bool
        let controlLabel: String
        let controlRole: String
        let normX: Float
        let normY: Float
        let imeFocused: Bool
        let isSecure: Bool
        let timestampMs: UInt64
    }

    private struct PreviewTarget: Decodable { let windowId, pid: UInt32 }
    private struct WindowPreview: Encodable {
        let requestId, bundleId: String
        let windowId, pid: UInt32
        let imageBase64: String
    }

    private func shareWindowPreviews(_ request: OpenUUDingPinExtIncoming) {
        guard openuuClientConnected, allowControl, let bundle = openuuActiveBundleID,
              !bundle.isEmpty, bundle != MultiWindowCaptureManager.fullDesktopBundleID,
              request.bundleId?.caseInsensitiveCompare(bundle) == .orderedSame,
              let id = request.requestId, UUID(uuidString: id) != nil,
              let targets = request.previewTargets, (1...12).contains(targets.count),
              Date().timeIntervalSince(lastPreviewRequest) > 0.5 else { return }
        lastPreviewRequest = Date()
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let snapshot = try? await WindowDiscovery.fetchSelectableTargets(bundleID: bundle) else { return }
            let cache = WindowThumbnailCache()
            for target in targets {
                guard let self, !Task.isCancelled, self.allowControl, self.openuuClientConnected,
                      self.openuuActiveBundleID == bundle else { return }
                guard let window = snapshot.windows.first(where: {
                    $0.id == target.windowId && $0.processID == pid_t(exactly: target.pid) &&
                        $0.bundleID.caseInsensitiveCompare(bundle) == .orderedSame
                }), !SensitivePrivacyGuard.isSensitiveWindow(
                    bundleID: bundle,
                    appName: window.appName,
                    windowTitle: window.title,
                    ocrExcerpt: ""
                ),
                let image = await cache.requestThumbnail(for: window, rawWindow: snapshot.rawWindowsByID[window.id]),
                let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.54]),
                data.count < 45_000 else { continue }
                guard !Task.isCancelled, self.openuuClientConnected, self.allowControl,
                      self.openuuActiveBundleID == bundle else { return }
                let preview = WindowPreview(
                    requestId: id,
                    bundleId: bundle,
                    windowId: window.id,
                    pid: target.pid,
                    imageBase64: data.base64EncodedString()
                )
                if let json = Self.encodeJSONString(preview) {
                    _ = self.openuuBridge?.sendDingPinExt(kind: "workspace_preview", payloadJSON: json)
                }
            }
        }
    }

    private struct OpenUUDingPinExtIncoming: Decodable {
        let requestId: String?
        let previewTargets: [PreviewTarget]?
        let windowId: UInt32?
        let enabled: Bool?
        let lockOnExit: Bool?
        let magneticSnapEnabled: Bool?
        let macNativeGesturesEnabled: Bool?
        let bundleId: String?
        let pid: UInt32?
        let action: Int32?
        let includeInstalled: Bool?
    }

    private static func encodeJSONString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func rotateOpenUUPin() {
        let generated = openuuBridge?.generateAccessCode(strongAlphanumeric: false)
            ?? String(format: "%06d", Int.random(in: 0...999999))
        openuuPin = generated
        UserDefaults.standard.set(generated, forKey: "dingpin.openuu.pin")
        if isRunning {
            stopOpenUUHost()
            startOpenUUHost()
        }
        lastActionToast = L10n.tr("settings.remote.pin_rotated", default: "已重置远控连接密码，旧设备需重新扫码或输入新密码")
    }

    public func setDirectOnlyNoRelay(_ enabled: Bool) {
        guard directOnlyNoRelay != enabled else { return }
        directOnlyNoRelay = enabled
        UserDefaults.standard.set(enabled, forKey: "dingpin.openuu.directOnlyNoRelay")
        if isRunning {
            startOpenUUHost()
        }
    }

    private func startOpenUUHost() {
        stopOpenUUHost()
        guard allowDingPinNetwork || allowTailscale else { return }

        let deviceName = Host.current().localizedName ?? "Tally Mac"
        let bridge = OpenUUBridge(deviceName: deviceName) { [weak self] in
            Task { @MainActor [weak self] in self?.refreshNetworkAddresses() }
        }
        let capManager = MultiWindowCaptureManager()

        _ = bridge.setDirectOnly(directOnlyNoRelay)
        let initAllowFiles = allowControl && (appState?.persisted.allowRemoteFiles ?? true)
        let initAllowTerminal = allowControl && (appState?.persisted.allowRemoteTerminal ?? true)
        bridge.setRemoteToolsPolicy(allowFiles: initAllowFiles, allowTerminal: initAllowTerminal)

        capManager.virtualDisplayManager = openuuVirtualDisplay
        capManager.useVirtualDisplayMode = false
        capManager.dynamicResolutionEnabled = true

        openuuVirtualDisplay.onDisplayIDChanged = { [weak self] dispID in
            guard let self else { return }
            self.openuuInjector.setVirtualDisplayID(self.allowControl ? dispID : 0)
            self.privacyCurtainManager.updateExcludedVirtualDisplay(dispID != 0 ? dispID : nil)
            self.hasActiveVirtualDisplay = self.openuuVirtualDisplay.hasActiveOrParkedVirtualDisplay
        }

        capManager.videoEncodeBudget = { [weak bridge] id in
            bridge?.videoEncodeBudget(windowID: id) ?? (false, 0)
        }
        capManager.onEncodedFrame = { [weak bridge, weak capManager] codec, flags, winID, pts, w, h, data in
            guard let bridge, let capManager else { return false }
            return bridge.captureGeneration.sendIfCurrent(capManager.currentSessionGeneration, default: false) {
                bridge.sendVideoFrame(
                    codec: codec,
                    flags: flags,
                    windowID: winID,
                    timestampUS: pts,
                    width: w,
                    height: h,
                    data: data
                )
            }
        }
        capManager.onCaptureState = { [weak self, weak bridge, weak capManager] id, state, reason in
            guard let self, let bridge, let capManager, self.openuuBridge === bridge,
                  self.openuuClientConnected, capManager.currentSessionGeneration == bridge.captureGeneration.current else { return }
            let ms = Int((ProcessInfo.processInfo.systemUptime - self.openStartedAt) * 1000)
            OpenUULogger.shared.info("CAPTURE", "state=\(state) reason=\(reason ?? "-") win=\(id) open=\(self.openSequence) elapsedMs=\(ms)")
            let reasonPart = reason.map { #","reason":"\#($0)""# } ?? ""
            _ = bridge.sendDingPinExt(kind: "capture_state", payloadJSON: #"{"windowId":\#(id),"state":"\#(state)"\#(reasonPart)}"#)
        }
        capManager.ensureDisplayAwakeProvider = { [weak self] in
            guard let appState = self?.appState else { return CGDisplayIsAsleep(CGMainDisplayID()) == 0 }
            return await appState.ensureDisplayAwakeForRemote(timeoutSeconds: 3.0)
        }
        capManager.isScreenLockedProvider = { [weak self] in
            self?.appState?.isHostScreenLocked ?? PowerManager.queryScreenLocked()
        }
        capManager.setHighFPSAllowed(appState?.isCloudHighFPSAllowed ?? true)
        capManager.onTopologyChanged = { [weak self, weak bridge, weak capManager] items in
            guard let self, let bridge, let capManager,
                  self.openuuBridge === bridge,
                  self.openuuCaptureManager === capManager,
                  self.openuuClientConnected else { return }
            let session = capManager.currentSessionGeneration
            guard session == bridge.captureGeneration.current else { return }
            var targets: [UInt32: String] = [:]
            for item in items { targets[item.window_id] = item.bundle_id }
            if targets != self.sharedTargets {
                self.sharedTargets = targets
                self.refreshAccessNotice()
            }
            bridge.captureGeneration.sendIfCurrent(session) {
                bridge.sendWindowTopology(items)
            }
        }
        capManager.onWindowContentInset = { [weak self] winID, inset, size in
            self?.openuuInjector.setContentInset(for: winID, inset: inset, croppedSize: size)
        }
        capManager.onBackdropWindowsChanged = { [weak self, weak capManager] ids in
            guard let self, self.openuuCaptureManager === capManager else { return }
            self.openuuInjector.setBackdropWindows(ids)
        }
        capManager.onStatus = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
            }
        }

        openuuInjector.silentMode = true
        openuuInjector.hoverCursorSync = true
        openuuInjector.magneticSnapEnabled = true
        openuuInjector.onInputActivity = { [weak capManager] winID in
            Task { @MainActor [weak capManager] in
                capManager?.notifyInputActivity(windowID: winID)
            }
        }
        openuuInjector.onWindowLeftClickReleased = { [weak self, weak capManager] id, uptime in
            Task { @MainActor [weak self, weak capManager] in
                guard let self, let capManager, self.openuuCaptureManager === capManager,
                      self.openuuClientConnected, self.allowControl, let bundleID = self.openuuActiveBundleID else { return }
                capManager.noteMobileClick(windowID: id, bundleID: bundleID, uptime: uptime)
            }
        }
        openuuInjector.onCursorKindChanged = { [weak bridge] kind in
            bridge?.sendCursorUpdate(kind: kind)
        }
        openuuInjector.onSmartTouchFeedback = { [weak self, weak bridge, weak capManager] id, snapped, label, role, nx, ny, imeFocused, isSecure in
            guard let self, let capManager, self.openuuCaptureManager === capManager,
                  self.openuuClientConnected, self.allowControl,
                  let target = capManager.touchFeedbackTarget(windowID: id, requiresMainWindow: role == "chatComposer") else { return }
            let ext = OpenUUTouchNativeFeedbackExt(
                windowId: target,
                snapped: snapped,
                controlLabel: label,
                controlRole: role,
                normX: nx,
                normY: ny,
                imeFocused: imeFocused,
                isSecure: isSecure,
                timestampMs: UInt64(Date().timeIntervalSince1970 * 1000)
            )
            if let payloadJSON = Self.encodeJSONString(ext) {
                _ = bridge?.sendDingPinExt(kind: "touch_native_feedback", payloadJSON: payloadJSON)
            }
        }
        openuuInjector.onDragOutFilesDetected = { [weak self, weak bridge] urls in
            Task { @MainActor [weak self] in
                guard let self, self.openuuClientConnected else { return }
                for url in urls {
                    bridge?.sendFileBlob(windowID: 0xFFFF_FFFE, x: 0, y: 0, fileURL: url)
                }
            }
        }

        openuuClipboard.isEnabled = true
        openuuClipboard.onSendText = { [weak self, weak bridge] hash, text in
            guard let self, self.openuuClientConnected else { return }
            bridge?.sendClipboardText(hash: hash, text: text)
        }
        openuuClipboard.onSendImage = { [weak self, weak bridge] hash, mime, data in
            guard let self, self.openuuClientConnected else { return }
            bridge?.sendClipboardImage(hash: hash, mimeType: mime, data: data)
        }

        bridge.onStatus = { [weak self, weak bridge] msg in
            let statusGeneration = bridge?.captureGeneration.current ?? 0
            Task { @MainActor [weak self, weak bridge] in
                guard let self, let bridge, self.openuuBridge === bridge, !self.accessPaused else { return }
                if msg.hasPrefix("client connected:") {
                    guard statusGeneration == bridge.captureGeneration.current else { return }
                    self.connectionCleanup?.cancel()
                    self.connectionCleanup = nil
                    let wasReplacingActive = self.openuuClientConnected || self.restorePending || self.recovery != nil
                        || self.mobileViewportCoordinator.hasTrackedWindows
                        || (self.openuuCaptureManager?.activeStreamCount ?? 0) > 0
                        || self.openuuVirtualDisplay.hasActiveOrParkedVirtualDisplay
                    self.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                    self.cancelOpenUUSessionEvents()
                    self.openuuInjector.releaseRemoteInput()
                    if wasReplacingActive {
                        OpenUULogger.shared.info("REMOTE", "session replaced -> cleaning prior streams/windows")
                        self.openuuClientConnected = false
                    self.isMobileClientBackgrounded = false
                        self.openuuCaptureManager?.stopAll()
                        let cleanup = Task { @MainActor in
                            guard !Task.isCancelled else { return }
                            await self.releaseLayout()
                        }
                        self.connectionCleanup = cleanup
                        await cleanup.value
                        guard !cleanup.isCancelled, self.openuuBridge === bridge,
                              statusGeneration == bridge.captureGeneration.current else { return }
                        self.connectionCleanup = nil
                        self.sharedTargets.removeAll()
                        self.openuuActiveBundleID = nil
                    }
                    OpenUULogger.shared.info("REMOTE", "client connected gen=\(statusGeneration) replaced=\(wasReplacingActive)")
                    self.remoteDevice = RemoteAccess.deviceName(msg)
                    self.lastInputBundle = nil
                    self.layout = WindowLayoutSequence()
                    self.resetLayoutFocus(0)
                    self.openuuClientConnected = true
                    self.isMobileClientBackgrounded = false
                    self.appState?.markInitialAgentSetupCompletedIfNeeded(requireIntroPlayed: false)
                    self.refreshAccessNotice()
                    self.openuuCaptureManager?.setSessionGeneration(statusGeneration)
                    self.openuuCaptureManager?.setMobileFocusWindow(nil)
                    self.stageGraceTask?.cancel()
                    self.stageGraceTask = nil
                    self.lastClientActivityAt = Date()
                    self.appState?.wakeDisplayForRemote()
                    self.openuuCaptureManager?.clientQuality = .default
                    self.refreshOpenUUIdentitySnapshot()
                    self.refreshNetworkAddresses()
                    self.refreshOpenUUDiagState()
                    self.openuuClipboard.start()
                    self.openuuSleepPreventer.setEnabled(true)
                    self.appState?.cloudAccount.isActivelyStreamingVideo = true
                    self.openuuCaptureManager?.requestAllKeyframes()
                    self.pushHostStatusSnapshot()
                    self.pushAgentHooksFeed()
                    self.pushOpenUUPrivacyState()
                    self.pushOpenUUAppLibraryList()
                    self.drainOpenUUSessionEvents()
                } else if msg == "client disconnected" {
                    guard statusGeneration == bridge.captureGeneration.current else { return }
                    OpenUULogger.shared.info("REMOTE", "client disconnected gen=\(statusGeneration)")
                    self.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                    self.openuuInjector.releaseRemoteInput()
                    self.openuuClientConnected = false
                    self.isMobileClientBackgrounded = false
                    self.appListPushTask?.cancel()
                    self.appListPushTask = nil
                    self.appListPushPending = false
                    self.appListPushPendingIncludeInstalled = false
                    self.sharedTargets.removeAll()
                    self.refreshAccessNotice()
                    self.cancelOpenUUSessionEvents()
                    self.openuuLinkMode = ""
                    self.openuuLinkRTTMs = 0
                    self.openuuActiveBundleID = nil
                    self.refreshOpenUUDiagState()
                    self.openuuCaptureManager?.networkTier = .lan
                    self.openuuCaptureManager?.linkRTTMs = 0
                    self.openuuCaptureManager?.clientQuality = .default
                    self.openuuClipboard.stop()
                    self.openuuSleepPreventer.scheduleIdleRelease(after: 30.0)
                    self.appState?.cloudAccount.isActivelyStreamingVideo = false
                    self.openuuCaptureManager?.stopAll()
                    guard self.openuuBridge === bridge,
                          !self.openuuClientConnected,
                          statusGeneration == bridge.captureGeneration.current else { return }
                    self.connectionCleanup?.cancel()
                    let cleanup = Task { @MainActor in
                        guard !Task.isCancelled else { return }
                        await self.releaseLayout()
                    }
                    self.connectionCleanup = cleanup
                    await cleanup.value
                    guard !cleanup.isCancelled, self.openuuBridge === bridge,
                          !self.openuuClientConnected,
                          statusGeneration == bridge.captureGeneration.current else { return }
                    self.connectionCleanup = nil
                    self.resetLayoutFocus(0)
                    self.scheduleStageGraceCleanup()
                } else {
                    self.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                }
            }
        }

        bridge.onControlEvent = { [weak self, weak bridge] evt in
            let eventGeneration = bridge?.captureGeneration.current ?? 0
            // Fast-path high-frequency mouse/scroll/key events straight onto the injector queue
            // without hopping through @MainActor on every 60-120Hz touch sample.
            if let self,
               evt.type == "mouse" || evt.type == "scroll" || evt.type == "key" || evt.type == "text_commit" {
                let route = self.fastInputState.withLock { state -> (deliver: Bool, windowChanged: Bool) in
                    guard state.connected, state.allowControl, !state.paused else {
                        return (false, false)
                    }
                    let wid = evt.window_id ?? 0
                    let changed = wid != 0 && wid != state.lastWindowID
                    if changed { state.lastWindowID = wid }
                    return (true, changed)
                }
                if route.deliver {
                    self.openuuInjector.handleControlEvent(evt)
                    if route.windowChanged, let wid = evt.window_id {
                        Task { @MainActor [weak self, weak bridge] in
                            guard let self, let bridge, self.openuuBridge === bridge,
                                  eventGeneration == bridge.captureGeneration.current,
                                  self.openuuClientConnected, !self.accessPaused else { return }
                            if let bundle = self.sharedTargets[wid], bundle != self.lastInputBundle {
                                self.lastInputBundle = bundle
                                self.refreshAccessNotice()
                            }
                        }
                    }
                    return
                }
            }
            let clipToken: UInt64? = (evt.type == "clipboard_sync")
                ? self?.openuuInjector.beginPendingClipboardSync()
                : nil
            Task { @MainActor [weak self, weak bridge] in
                defer {
                    if let clipToken {
                        self?.openuuInjector.endPendingClipboardSync(clipToken)
                    }
                }
                guard let self, let bridge, self.openuuBridge === bridge,
                      eventGeneration == bridge.captureGeneration.current, !self.accessPaused else { return }
                // A replacement can send its first start while the previous desktop is still
                // restoring. Queue setup only; never replay input against a different window.
                guard self.openuuClientConnected || self.connectionCleanup != nil else { return }
                switch (evt.type, evt.kind) {
                case ("start_session", _), ("stop_session", _), ("dingpin_ext", "window_layout"),
                     ("dingpin_ext", "mobile_focus_window"), ("dingpin_ext", "exit_fullscreen_for_snug"):
                    self.enqueueOpenUUSessionEvent(evt)
                case ("app_action", _) where evt.action == 0:
                    self.enqueueOpenUUSessionEvent(evt)
                default:
                    if !self.openuuClientConnected {
                        if evt.type == "stream_quality" || evt.type == "link_quality" {
                            self.enqueueOpenUUSessionEvent(evt)
                        }
                        return
                    }
                    await self.handleOpenUUControlEvent(evt)
                }
            }
        }

        if pendingCloudURL.isEmpty, let cloud = appState?.cloudAccount, cloud.isAuthenticated {
            pendingCloudURL = cloud.config.cloudURL
            pendingCloudBearerToken = cloud.currentAccessTokenSnapshot()
        }
        if pendingCloudRelayToken != nil || !pendingCloudBearerToken.isEmpty {
            _ = bridge.applyRuntimeRelayAuth(
                pendingCloudRelayToken,
                cloudURL: pendingCloudURL,
                cloudBearerToken: pendingCloudBearerToken
            )
        }

        let preferredPIN = openuuPin.trimmingCharacters(in: .whitespacesAndNewlines)
        let startResult = bridge.startHost(preferredPIN: preferredPIN, dingPin: allowDingPinNetwork, tailscale: allowTailscale)
            ?? bridge.startHost(port: 0, preferredPIN: preferredPIN, dingPin: allowDingPinNetwork, tailscale: allowTailscale)

        guard let result = startResult else {
            openuuPort = 0
            openuuStatusText = L10n.tr("settings.remote.host_failed", default: "远控服务启动失败")
            return
        }

        openuuBridge = bridge
        openuuCaptureManager = capManager
        if let cap = appState?.cloudAccount.currentRelayCap {
            capManager.setEntitlementRelayCap(cap)
        }
        mobileViewportCoordinator.virtualDisplayIDProvider = { [weak self] in
            self?.openuuVirtualDisplay.effectiveVirtualDisplayID ?? 0
        }
        mobileViewportCoordinator.virtualDisplayOriginalFrameProvider = { [weak self] winID in
            self?.openuuVirtualDisplay.originalPhysicalFrame(for: CGWindowID(winID))
        }
        mobileViewportCoordinator.onSyncVirtualDisplayOriginalFrame = { [weak self] winID, pid, frame in
            self?.openuuVirtualDisplay.syncOriginalPhysicalFrame(for: CGWindowID(winID), pid: pid, frame: frame)
        }
        mobileViewportCoordinator.onWindowFitted = { [weak self] winID in
            self?.openuuCaptureManager?.notifyWindowResized(windowID: winID)
            self?.openuuCaptureManager?.requestKeyframe(windowID: winID)
        }
        mobileViewportCoordinator.onRequestVirtualDisplayWidth = { [weak self] minWidth in
            guard let self else { return }
            let cur = self.openuuVirtualDisplay.configuredLogicalSize
            let targetW = max(CGFloat(cur.width), min(2560, minWidth))
            let targetH = CGFloat(cur.height)
            _ = await self.openuuVirtualDisplay.reconfigureIfNeededAndWait(
                preferredLogicalSize: CGSize(width: targetW, height: targetH)
            )
        }
        refreshOpenUUDiagState()
        openuuPort = result.boundPort
        openuuPin = result.pin
        UserDefaults.standard.set(result.pin, forKey: "dingpin.openuu.pin")
        openuuStatusText = L10n.format("settings.remote.service_started", default: "已启动高速远控服务（QUIC 端口 %d）", Int(result.boundPort))
        OpenUULogger.shared.info("REMOTE", "host started port=\(result.boundPort)")
        ScreenCaptureEngine.prewarmVideoEncoderIfNeeded()
        refreshOpenUUIdentitySnapshot()

        openuuIdentityPollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.openuuBridge != nil {
                let registered = !self.openuuDeviceCode.isEmpty && !self.openuuTicket.isEmpty
                try? await Task.sleep(for: .seconds(registered ? 30 : 3))
                guard !Task.isCancelled else { break }
                if self.openuuClientConnected && registered { continue }
                self.refreshOpenUUIdentitySnapshot()
            }
        }
    }

    private func stopOpenUUHost(synchronousForShutdown: Bool = false) {
        let hadBridge = openuuBridge != nil
        openuuClientConnected = false
        appListPushTask?.cancel()
        appListPushTask = nil
        appListPushPending = false
        appListPushPendingIncludeInstalled = false
        sharedTargets.removeAll()
        refreshAccessNotice()
        openuuInjector.releaseRemoteInput()
        openuuBridge?.stopHost()
        openuuBridge?.disconnect()
        openuuBridge = nil
        connectionCleanup?.cancel()
        connectionCleanup = nil
        cancelOpenUUSessionEvents()
        resetLayoutFocus(0)
        mobileViewportCoordinator.stopViewportFitting()
        if synchronousForShutdown {
            recovery?.cancel()
            mobileViewportCoordinator.restoreAllNow(reason: "app_shutdown")
        }
        openuuIdentityPollTask?.cancel()
        openuuIdentityPollTask = nil
        for (_, t) in openuuPendingDropTasks { t.cancel() }
        openuuPendingDropTasks.removeAll()
        openuuPendingDroppedFiles.removeAll()

        let cap = openuuCaptureManager
        openuuCaptureManager = nil
        openuuInjector.setBackdropWindows([])
        if let cap {
            cap.stopAll()
        }
        openuuClipboard.stop()
        openuuSleepPreventer.setEnabled(false)
        appState?.cloudAccount.isActivelyStreamingVideo = false
        openuuInjector.setVirtualDisplayID(0)
        if synchronousForShutdown {
            openuuVirtualDisplay.destroyVirtualDisplay(forceImmediate: true)
        } else if hadBridge {
            rescueCrashLeftoversOnStartup()
        }
        privacyCurtainManager.updateExcludedVirtualDisplay(nil)
        hasActiveVirtualDisplay = openuuVirtualDisplay.hasActiveOrParkedVirtualDisplay
        rescueStateRevision &+= 1
        openuuPort = 0
        openuuLinkMode = ""
        openuuLinkRTTMs = 0
        openuuActiveBundleID = nil
        openuuStatusText = "未启动"
        if hadBridge {
            OpenUULogger.shared.info("REMOTE", "host stopped sync=\(synchronousForShutdown)")
        }
    }

    private var recovery: Task<Void, Never>?

    public func rescueCrashLeftoversOnStartup() {
        guard !openuuClientConnected, recovery == nil else { return }
        recovery = Task { @MainActor in
            await releaseLayout()
            recovery = nil
        }
    }

    private func refreshOpenUUIdentitySnapshot() {
        guard let snap = openuuBridge?.getIdentitySnapshot() else { return }
        var identityUpdated = false
        if pairingDeviceID != snap.device_id { pairingDeviceID = snap.device_id }
        if pairingFingerprint != snap.cert_fingerprint { pairingFingerprint = snap.cert_fingerprint }
        if currentHostEndpointID != snap.endpoint_id {
            currentHostEndpointID = snap.endpoint_id
            identityUpdated = true
        }
        if openuuDeviceCode != snap.device_code {
            openuuDeviceCode = snap.device_code
            identityUpdated = true
        }
        if openuuFormattedCode != snap.formatted_code { openuuFormattedCode = snap.formatted_code }
        if openuuTicket != snap.host_ticket { openuuTicket = snap.host_ticket }
        if identityUpdated, snap.endpoint_id.count == 64 {
            Task { @MainActor [weak self] in
                await self?.appState?.cloudAccount.ensureHostSelfRegistered()
            }
        }
    }

    public var currentHostDeviceID: String { pairingDeviceID }
    public private(set) var currentHostEndpointID: String = ""
    private var pendingCloudURL: String = ""
    private var pendingCloudBearerToken: String = ""

    public func applyCloudAuthContext(cloudURL: String, accessToken: String) {
        pendingCloudURL = cloudURL
        pendingCloudBearerToken = accessToken
        if let bridge = openuuBridge {
            _ = bridge.applyRuntimeRelayAuth(
                pendingCloudRelayToken,
                cloudURL: cloudURL,
                cloudBearerToken: accessToken,
                clearAll: accessToken.isEmpty && cloudURL.isEmpty
            )
            if let net = appState?.cloudAccount.latestNetworkConfig {
                _ = bridge.applyRuntimeNetworkConfig(net)
            }
        }
        if !accessToken.isEmpty && currentHostEndpointID.count == 64 {
            Task { @MainActor [weak self] in
                await self?.appState?.cloudAccount.ensureHostSelfRegistered()
            }
        }
    }

    public func applyCloudNetworkConfig(_ net: CloudNetworkConfig) {
        if let bridge = openuuBridge {
            _ = bridge.applyRuntimeNetworkConfig(net)
        }
    }

    public func clearAllCloudRuntimeAuth() {
        pendingCloudRelayToken = nil
        pendingCloudURL = ""
        pendingCloudBearerToken = ""
        if let bridge = openuuBridge {
            _ = bridge.applyRuntimeRelayAuth(nil, clearAll: true)
        }
        openuuCaptureManager?.setEntitlementRelayCap(nil)
    }

    public func applyCloudRelayAuth(_ token: RelayTokenResponse?) {
        let prevTicket = pendingCloudRelayToken?.relayAuthToken ?? ""
        let nextTicket = token?.relayAuthToken ?? ""
        let changed = prevTicket != nextTicket
        pendingCloudRelayToken = token
        if pendingCloudURL.isEmpty, let cloud = appState?.cloudAccount, cloud.isAuthenticated {
            pendingCloudURL = cloud.config.cloudURL
            pendingCloudBearerToken = cloud.currentAccessTokenSnapshot()
        }
        if let bridge = openuuBridge {
            // Core supervisor rotates the shared `iroh::Endpoint` in-place (or defers until the
            // active session ends) without firing `/v1/unregister` or restarting the LAN listener.
            let rc = bridge.applyRuntimeRelayAuth(
                token,
                cloudURL: pendingCloudURL,
                cloudBearerToken: pendingCloudBearerToken,
                clearRelay: token == nil
            )
            OpenUULogger.shared.info(
                "REMOTE",
                "applyCloudRelayAuth profile=\(token?.relayProfile.rawValue ?? "none") changed=\(changed) rc=\(rc) connected=\(openuuClientConnected)"
            )
        }
        let cap: EntitlementRelayCap? = if let token {
            token.relayProfile == .pro ? .pro : .economy
        } else {
            appState?.cloudAccount.currentRelayCap
        }
        openuuCaptureManager?.setEntitlementRelayCap(cap)
        openuuCaptureManager?.setHighFPSAllowed(appState?.isCloudHighFPSAllowed ?? true)
    }

    public func copyDiagAITroubleshootPrompt(scenario: String, error: String) {
        Task { @MainActor [weak self] in
            guard let appState = self?.appState else { return }
            _ = await appState.copyAITroubleshootPrompt(scenario: scenario, error: error)
            self?.linkDiagnosticsCoordinator.copiedBadgeText = "已复制脱敏排障信息给 AI"
        }
    }

    public func pushHostStatusSnapshot() {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        let ext = OpenUUHostStateExt(
            allowControl: allowControl,
            hostScreenLocked: appState?.isHostScreenLocked ?? false,
            hostDisplayAsleep: appState?.isHostDisplayAsleep ?? false,
            keepAwakeActive: appState?.isKeepAwakeActive ?? false,
            wolMacAddress: cachedWolMacAddress
        )
        if let json = Self.encodeJSONString(ext) {
            _ = bridge.sendDingPinExt(kind: "watch_pins_snapshot", payloadJSON: json)
        }
    }

    public func pushPowerState(reason: String) {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        let ext = OpenUUPowerStateExt(
            hostScreenLocked: appState?.isHostScreenLocked ?? false,
            hostDisplayAsleep: appState?.isHostDisplayAsleep ?? false,
            keepAwakeActive: appState?.isKeepAwakeActive ?? false,
            reason: reason
        )
        if let json = Self.encodeJSONString(ext) {
            _ = bridge.sendDingPinExt(kind: "host_power_state", payloadJSON: json)
        }
    }

    public func pushAgentHooksFeed() {
        guard openuuClientConnected, let bridge = openuuBridge, let appState else { return }
        _ = appState.agentHooks.reconcileStaleWorkingSessions(notify: false)
        struct AgentSessionDTO: Encodable {
            let session_id: String
            let agent: String
            let agent_name: String
            let project_name: String
            let session_title: String
            let cwd: String
            let phase: String
            let headline: String
            let detail: String
            let markdown_body: String
            let updated_at_ms: Int64
            let matched_window_id: UInt32?
            let matched_bundle_id: String
        }
        struct FeedPayload: Encodable {
            let sessions: [AgentSessionDTO]
        }
        let items = appState.agentHooks.sessions.values
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(24)
            .map { s in
                AgentSessionDTO(
                    session_id: s.sessionID,
                    agent: s.agent.rawValue,
                    agent_name: s.agent.displayName,
                    project_name: s.projectName,
                    session_title: s.sessionTitle,
                    cwd: s.cwd,
                    phase: s.phase.rawValue,
                    headline: s.headline,
                    detail: s.detail,
                    markdown_body: s.effectiveMarkdown,
                    updated_at_ms: Int64(s.updatedAt.timeIntervalSince1970 * 1000),
                    matched_window_id: s.matchedWindowID,
                    matched_bundle_id: s.matchedBundleID ?? ""
                )
            }
        if let json = Self.encodeJSONString(FeedPayload(sessions: Array(items))) {
            _ = bridge.sendDingPinExt(kind: "agent_hooks_feed", payloadJSON: json)
        }
    }

    public func notifyMobileAgentAlert(
        agentName: String,
        projectName: String = "",
        headline: String,
        body: String,
        timestampMs: UInt64
    ) {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        let title = (projectName.isEmpty || projectName == agentName)
            ? agentName
            : "\(agentName) · \(projectName)"
        let formattedBody = AgentHookNormalizer.formatMarkdownForNotification(body, maxLength: 2400)
        bridge.sendNotification(
            bundleID: "app.tally.agent",
            title: title,
            subtitle: headline,
            body: formattedBody.isEmpty ? headline : formattedBody,
            timestampMS: timestampMs
        )
    }

    private func pushOpenUUPrivacyState(messageOverride: String? = nil) {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        let msg = messageOverride ?? (privacyCurtainManager.isActive ? "Mac 纯黑熄屏防窥运行中" : "Mac 防窥已关闭")
        let ext = OpenUUPrivacyStateExt(
            privacyEnabled: privacyCurtainManager.isActive,
            lockOnExit: privacyCurtainManager.lockOnDisconnect,
            message: msg
        )
        if let payloadJSON = Self.encodeJSONString(ext) {
            _ = bridge.sendDingPinExt(kind: "privacy_state", payloadJSON: payloadJSON)
        }
    }

    private var layout = WindowLayoutSequence()
    private var layoutRevision = 0
    private var layoutResult = "applied"
    private var layoutFailure: String?
    private var restorePending = false
    private var maximizeActive = false
    private var layoutWatch: Task<Void, Never>?

    private func resetLayoutFocus(_ id: UInt32) {
        layoutWatch?.cancel()
        layout.focus(id)
        layoutResult = restorePending ? "failed" : "applied"
        layoutFailure = restorePending ? "restore_pending" : nil
        maximizeActive = false
    }

    private func reportLayout(_ request: WindowLayoutRequest, phase: String = "stable", rejection: String? = nil) {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        layoutRevision += 1
        let dedicated = openuuCaptureManager?.useVirtualDisplayMode == true
        let blocked: String = {
            guard allowControl, !accessPaused else { return "permission_denied" }
            guard AXIsProcessTrusted() else { return "accessibility_required" }
            guard rejection == nil, let (_, element) = mobileViewportCoordinator.target(request.windowId),
                  !AXWindowLookup.isMinimized(element) else { return "window_not_resizable" }
            if AXWindowLookup.isFullScreen(element) { return "fullscreen_window" }
            return ""
        }()
        let result = rejection == nil ? layoutResult : (rejection == "superseded" ? "superseded" : "rejected")
        let payload: [String: Any] = [
            "protocolVersion": 1, "requestId": request.requestId, "windowId": request.windowId,
            "layoutSessionId": layout.session, "targetEpoch": layout.epoch,
            "bundleId": openuuActiveBundleID ?? "", "clientRevision": layout.latest?.clientRevision ?? 0,
            "stateRevision": layoutRevision, "phase": rejection != nil || result == "failed" ? "failed" : phase,
            "allowControl": allowControl, "adjustable": blocked.isEmpty, "blockedReason": blocked,
            "result": result, "effectiveMode": restorePending ? "unknown" : (dedicated ? "dedicated" : "original"),
            "maximizeActive": maximizeActive, "restorePending": restorePending,
            "ownsPlacement": mobileViewportCoordinator.hasTrackedWindows || openuuVirtualDisplay.hasTrackedMovedWindows,
            "reason": rejection ?? layoutFailure ?? ""
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            _ = bridge.sendDingPinExt(kind: "window_layout_state", payloadJSON: String(decoding: data, as: UTF8.self))
        }
    }

    private var releasingLayout = false

    @discardableResult
    private func releaseLayout(explicit: Bool = false) async -> Bool {
        while releasingLayout {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        guard !Task.isCancelled else { return false }
        releasingLayout = true
        defer { releasingLayout = false }
        layoutWatch?.cancel()
        let cap = openuuCaptureManager
        let moved = cap?.useVirtualDisplayMode == true || openuuVirtualDisplay.isActive
        cap?.useVirtualDisplayMode = false
        cap?.isRelocationPaused = true
        mobileViewportCoordinator.stopViewportFitting()
        restorePending = true
        if !explicit, openuuVirtualDisplay.returnedByUser(layout.window) {
            mobileViewportCoordinator.yieldPlacement(layout.window)
        }
        let virtual = await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified(force: explicit)
        guard !Task.isCancelled, !virtual.ledgerUnavailable, virtual.pending.isEmpty else { return false }
        let viewport = await mobileViewportCoordinator.restoreAllNowVerified(reason: "layout_change", forceRestoreGeometry: explicit)
        guard !Task.isCancelled, !viewport.ledgerUnavailable, viewport.pending.isEmpty else { return false }
        if moved {
            openuuInjector.setVirtualDisplayID(0)
            openuuVirtualDisplay.destroyVirtualDisplay()
            privacyCurtainManager.updateExcludedVirtualDisplay(nil)
        }
        maximizeActive = false
        restorePending = false
        if moved, openuuClientConnected, openuuActiveBundleID != nil {
            await cap?.restartNormalEnginesForDisplayMove()
        }
        return !Task.isCancelled
    }

    private func handleLayout(_ json: String) async {
        guard let request = try? JSONDecoder().decode(WindowLayoutRequest.self, from: Data(json.utf8)),
              let cap = openuuCaptureManager else { return }
        let id = request.windowId
        guard id != 0, id != MultiWindowCaptureManager.fullDesktopWindowID,
              let bundle = openuuActiveBundleID, sharedTargets[id] == bundle,
              cap.acceptsMobileViewport(windowID: id) else {
            reportLayout(request, rejection: "stale_target")
            return
        }
        if request.action == "query", request.validationError == nil, layout.window == 0 { resetLayoutFocus(id) }
        switch layout.accept(request, allowed: allowControl && AXIsProcessTrusted() && !accessPaused) {
        case .reject(let error): reportLayout(request, rejection: error); return
        case .replay: reportLayout(request); return
        case .apply: break
        }
        let generation = cap.currentSessionGeneration
        let selection = openSequence
        func current() -> Bool {
            !Task.isCancelled && openuuClientConnected && allowControl && !accessPaused && AXIsProcessTrusted() &&
                layout.latest == request && selection == openSequence && openuuCaptureManager === cap && sharedTargets[id] == bundle &&
                openuuBridge?.captureGeneration.current == generation && cap.acceptsMobileViewport(windowID: id)
        }
        let dedicated = request.mode == "dedicated" && request.action == "set"
        let maximize = request.maximize == true && request.action == "set"
        let alreadyDedicated = cap.useVirtualDisplayMode && openuuVirtualDisplay.isActive
        if dedicated && alreadyDedicated && openuuVirtualDisplay.returnedByUser(id) {
            let restored = await releaseLayout()
            guard !Task.isCancelled else { return }
            layoutResult = restored ? "applied" : "failed"
            layoutFailure = restored ? nil : "restore_pending"
            reportLayout(request, phase: "user_overridden")
            return
        }
        let returningToDesktop = request.action == "set" && request.mode == "original" && !maximize
        if restorePending && request.action != "restore" && !returningToDesktop {
            layoutResult = "failed"
            layoutFailure = "restore_pending"
            reportLayout(request)
            return
        }
        // A previous return can have stopped relocation but still own a display or windows.
        let needsRelease = request.action == "restore" || restorePending ||
            (!dedicated && (openuuVirtualDisplay.isActive || openuuVirtualDisplay.hasTrackedMovedWindows)) ||
            (maximizeActive && (!maximize || mobileViewportCoordinator.maximizeWasOverridden(id))) ||
            (!alreadyDedicated && !maximizeActive && mobileViewportCoordinator.hasTrackedWindows)
        layoutFailure = nil
        layoutResult = "pending"
        reportLayout(request, phase: needsRelease ? "restoring" : "applying")
        var outcome = "applied"
        if needsRelease {
            if !(await releaseLayout(explicit: request.action == "restore")) { outcome = "restore_pending" }
        }
        guard current() else {
            if !Task.isCancelled {
                layoutResult = "failed"
                layoutFailure = restorePending ? "restore_pending" : "stale_target"
                reportLayout(request)
            }
            return
        }
        if outcome == "applied", dedicated, let viewport = request.viewport {
            outcome = await applyDedicated(viewport, id: id, cap: cap, current: current)
        } else if outcome == "applied", maximize, !maximizeActive {
            outcome = await mobileViewportCoordinator.maximize(id, current: current)
            maximizeActive = outcome == "applied" || outcome == "applied_limited"
        }
        guard !Task.isCancelled, layout.latest == request else { return }
        if outcome == "applied" || outcome == "applied_limited" {
            await cap.syncNow()
            let confirmed = current() ? await cap.confirmLayoutStream(id) : false
            if !confirmed || !current() { outcome = "apply_failed" }
        }
        guard !Task.isCancelled, layout.latest == request else { return }
        if outcome != "applied" && outcome != "applied_limited" {
            if outcome != "restore_pending" { await releaseLayout(explicit: maximize && !maximizeActive) }
            layoutResult = "failed"
            layoutFailure = restorePending ? "restore_pending" : outcome
        } else {
            layoutResult = outcome
            cap.requestKeyframe(windowID: id)
            if maximizeActive || dedicated { watchPlacement(request) }
        }
        guard !Task.isCancelled, layout.latest == request else { return }
        reportLayout(request)
        pushOpenUUAdaptState()
    }

    private func watchPlacement(_ request: WindowLayoutRequest) {
        layoutWatch?.cancel()
        layoutWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                guard let self, self.layout.latest == request else { return }
                guard self.openuuSessionTask == nil else { continue }
                let lostPermission = !AXIsProcessTrusted() || !CGPreflightScreenCaptureAccess()
                if lostPermission || self.openuuVirtualDisplay.returnedByUser(request.windowId) {
                    self.openuuSessionTask = Task { @MainActor in
                        let restored = await self.releaseLayout()
                        guard !Task.isCancelled else { return }
                        self.layoutResult = restored && !lostPermission ? "applied" : "failed"
                        self.layoutFailure = !restored ? "restore_pending" : (lostPermission ? "permission_denied" : nil)
                        self.reportLayout(request, phase: lostPermission ? "failed" : "user_overridden")
                        self.pushHostStatusSnapshot()
                        self.openuuSessionTask = nil
                        self.drainOpenUUSessionEvents()
                    }
                    return
                }
                if self.maximizeActive && self.mobileViewportCoordinator.maximizeWasOverridden(request.windowId) {
                    self.maximizeActive = false
                    self.reportLayout(request, phase: "user_overridden")
                    return
                }
            }
        }
    }

    private func applyDedicated(_ viewport: WindowLayoutRequest.Viewport, id: UInt32,
                                cap: MultiWindowCaptureManager, current: () -> Bool) async -> String {
        guard let (_, element) = mobileViewportCoordinator.target(id), !AXWindowLookup.isFullScreen(element),
              !AXWindowLookup.isMinimized(element) else { return "fullscreen_window" }
        let size = VirtualDisplayLayoutPolicy.preferredVirtualDisplaySize(
            canvasWidthPt: CGFloat(viewport.canvasWidthPt), canvasHeightPt: CGFloat(viewport.canvasHeightPt),
            preferredBaseWidth: viewport.preferredBaseWidth ?? 0, deviceKind: viewport.deviceKind)
        guard OpenUUHostStateExt.Capabilities().supportsDedicatedDisplay else { return "unsupported_mode" }
        let starting = !cap.useVirtualDisplayMode
        if starting {
            guard await openuuVirtualDisplay.ensureVirtualDisplayReady(preferredLogicalSize: size), current() else { return "apply_failed" }
            cap.isRelocationPaused = false
            cap.useVirtualDisplayMode = true
            openuuInjector.setVirtualDisplayID(openuuVirtualDisplay.displayID)
            privacyCurtainManager.updateExcludedVirtualDisplay(openuuVirtualDisplay.displayID)
        } else if let size {
            guard await openuuVirtualDisplay.reconfigureIfNeededAndWait(preferredLogicalSize: size) else { return "apply_failed" }
        }
        guard current() else { return "stale_target" }
        await cap.syncNow()
        guard current(), let frame = AXWindowLookup.frame(of: element), openuuVirtualDisplay.isWindowOnVirtualDisplay(frame),
              openuuVirtualDisplay.originalPhysicalFrame(for: id) != nil else { return "apply_failed" }
        await mobileViewportCoordinator.applyViewport(viewport, targetWindowID: id)
        guard current(), let live = AXWindowLookup.frame(of: element), openuuVirtualDisplay.isWindowOnVirtualDisplay(live),
              let status = mobileViewportCoordinator.lastTelemetry(for: id)?.status else { return "apply_failed" }
        guard status == .snugExact || status == .minWidthClamped else { return "apply_failed" }
        if starting { await cap.restartNormalEnginesForDisplayMove() }
        return status == .snugExact ? "applied" : "applied_limited"
    }

    private func pushOpenUUAdaptState() {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        if let bid = openuuActiveBundleID,
           !bid.isEmpty,
           bid != MultiWindowCaptureManager.fullDesktopBundleID {
            let appName = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.localizedName ?? bid
            let rec = AppMobileAdaptationEngine.recommend(
                bundleID: bid,
                appName: appName,
                windowTitle: "",
                sourceKind: .window,
                profileOverride: nil
            )
            let resolvedProfile = AppContextClassifier.classify(
                bundleID: bid,
                appName: appName,
                windowTitle: ""
            ).profile
            let targetWinID = mobileViewportCoordinator.activeTargetWindowID
            let telemetry = targetWinID != 0 ? mobileViewportCoordinator.lastTelemetry(for: targetWinID) : nil
            let resolvedStatus: String = {
                if !allowControl { return ViewportAdaptStatus.readOnlyMode.rawValue }
                if !AXIsProcessTrusted() { return ViewportAdaptStatus.permissionMissing.rawValue }
                return telemetry?.status.rawValue ?? ViewportAdaptStatus.snugExact.rawValue
            }()
            let resolvedReason: String? = {
                if !allowControl { return "只读观看模式：未移动桌面端原窗口，可在手机端使用局部聚焦查看" }
                if !AXIsProcessTrusted() { return "宿主机未授予「辅助功能」权限，无法重排原窗口" }
                return telemetry?.reasonText
            }()
            let ext = OpenUUAdaptStateExt(
                pinId: nil,
                bundleId: bid,
                profile: resolvedProfile.rawValue,
                splitPaneRatio: rec.splitPaneRatio,
                recommendedGesturePreset: rec.recommendedGesturePreset.rawValue,
                adaptStatus: resolvedStatus,
                zoomSupported: telemetry?.zoomSupported ?? MobileZoomBook.isZoomable(bid),
                recommendedSplitFocus: telemetry?.recommendedSplitFocus ?? (rec.splitPaneRatio != nil ? "right_chat" : nil),
                actualWindowWidth: telemetry?.actualWidth,
                actualWindowHeight: telemetry?.actualHeight,
                adaptReason: resolvedReason
            )
            if let payloadJSON = Self.encodeJSONString(ext) {
                _ = bridge.sendDingPinExt(kind: "adapt_state", payloadJSON: payloadJSON)
            }
        } else {
            let ext = OpenUUAdaptStateExt(
                pinId: nil,
                bundleId: MultiWindowCaptureManager.fullDesktopBundleID,
                profile: AppContextProfile.generic.rawValue,
                splitPaneRatio: nil,
                recommendedGesturePreset: CompanionGesturePreset.trackpad.rawValue,
                adaptStatus: allowControl && !AXIsProcessTrusted()
                    ? ViewportAdaptStatus.permissionMissing.rawValue : ViewportAdaptStatus.fullDesktop.rawValue,
                zoomSupported: false,
                recommendedSplitFocus: nil,
                actualWindowWidth: nil,
                actualWindowHeight: nil,
                adaptReason: nil
            )
            if let payloadJSON = Self.encodeJSONString(ext) {
                _ = bridge.sendDingPinExt(kind: "adapt_state", payloadJSON: payloadJSON)
            }
        }
    }

    private func pushOpenUUAppLibraryList(includeInstalled: Bool = true) {
        guard openuuBridge != nil, openuuClientConnected else { return }
        if appListPushTask != nil {
            appListPushPending = true
            appListPushPendingIncludeInstalled = appListPushPendingIncludeInstalled || includeInstalled
            return
        }
        appListPushPending = false
        appListPushPendingIncludeInstalled = false
        appListPushTask = Task { @MainActor [weak self] in
            var wantInstalled = includeInstalled
            while let self, !Task.isCancelled, self.openuuClientConnected, let bridge = self.openuuBridge {
                let summaries = await self.hostAppLibraryCatalog.buildAppListAsync(
                    includeInstalled: wantInstalled,
                    zoomSummaryProvider: { [weak self] bid in
                        self?.mobileViewportCoordinator.zoomSummary(for: bid) ?? (false, 0)
                    },
                    cachedRunningIconProvider: { [weak self] bid in
                        let key = bid.trimmingCharacters(in: .whitespacesAndNewlines)
                        return key.isEmpty ? nil : self?.appIconBase64Cache[key]
                    },
                    storeRunningIcon: { [weak self] bid, b64 in
                        let key = bid.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !key.isEmpty { self?.appIconBase64Cache[key] = b64 }
                    }
                )
                guard !Task.isCancelled, self.openuuClientConnected, self.openuuBridge === bridge else { break }
                bridge.sendAppList(summaries)
                if self.appListPushPending {
                    wantInstalled = self.appListPushPendingIncludeInstalled
                    self.appListPushPending = false
                    self.appListPushPendingIncludeInstalled = false
                } else {
                    break
                }
            }
            if let self {
                self.appListPushTask = nil
                self.appListPushPending = false
                self.appListPushPendingIncludeInstalled = false
            }
        }
    }

    private func enqueueOpenUUSessionEvent(_ event: ControlEventMessage) {
        if event.type == "start_session" || (event.type == "stop_session" && event.window_id == layout.window) {
            openSequence &+= 1
        }
        if event.type == "stop_session", (event.window_id ?? 0) == 0 {
            openSequence &+= 1
            openuuSessionEvents.removeAll()
        }
        openuuSessionEvents.append(event)
        drainOpenUUSessionEvents()
    }

    private func drainOpenUUSessionEvents() {
        guard openuuClientConnected, openuuSessionTask == nil, !openuuSessionEvents.isEmpty else { return }
        openuuSessionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, !self.openuuSessionEvents.isEmpty {
                let event = self.openuuSessionEvents.removeFirst()
                await self.handleOpenUUControlEvent(event)
            }
            if !Task.isCancelled { self?.openuuSessionTask = nil }
        }
    }

    private func cancelOpenUUSessionEvents() {
        openSequence &+= 1
        openuuSessionTask?.cancel()
        openuuSessionTask = nil
        openuuSessionEvents.removeAll()
    }

    private func handleOpenUUControlEvent(_ evt: ControlEventMessage) async {
        guard openuuClientConnected, !accessPaused, !Task.isCancelled else { return }
        lastClientActivityAt = Date()

        switch evt.type {
        case "link_quality":
            let modeRaw = evt.link_mode ?? "lan"
            let rtt = evt.rtt_ms ?? 0
            let tier = StreamNetworkTier(rawValue: modeRaw) ?? .lan
            if openuuLinkMode != modeRaw {
                openuuLinkMode = modeRaw
            }
            if abs(Int(openuuLinkRTTMs) - Int(rtt)) >= 8 || (openuuLinkRTTMs == 0 && rtt > 0) {
                openuuLinkRTTMs = rtt
            }
            openuuCaptureManager?.networkTier = tier
            openuuCaptureManager?.linkRTTMs = rtt
            let activeUnlimited = openuuCaptureManager?.clientQuality.mode == .unlimited
                && (appState?.persisted.allowUnlimitedDirectQuality ?? false)
                && tier != .wanRelay
            openuuBridge?.setVideoUnlimitedDirect(activeUnlimited)

        case "stream_quality":
            let requestedMode = StreamQualityMode(rawValue: evt.quality_mode ?? 0) ?? .auto
            let hostAllowsUnlimited = appState?.persisted.allowUnlimitedDirectQuality ?? false
            let isRelay = openuuLinkMode == "wan_relay"
            let effectiveMode: StreamQualityMode
            if requestedMode == .unlimited {
                effectiveMode = (hostAllowsUnlimited && !isRelay) ? .unlimited : (isRelay ? .locked : .high)
            } else {
                effectiveMode = requestedMode
            }
            let hevcUnsupported = evt.hevc_unsupported ?? false
            let cfg = ClientStreamQualityConfig(
                mode: effectiveMode,
                maxLongEdge: Int(evt.max_long_edge ?? 0),
                maxFPS: Int(evt.max_fps ?? 0),
                maxBitrateKbps: Int(evt.max_bitrate_kbps ?? 0),
                preferHEVC: (evt.prefer_hevc ?? false) && !hevcUnsupported,
                hevcUnsupported: hevcUnsupported
            )
            openuuBridge?.setVideoUnlimitedDirect(effectiveMode == .unlimited && !isRelay)
            openuuCaptureManager?.setHighFPSAllowed(appState?.isCloudHighFPSAllowed ?? true)
            openuuCaptureManager?.clientQuality = cfg
            refreshOpenUUDiagState()

        case "video_delivery":
            guard let id = evt.window_id, let fps = evt.write_fps, let queueMs = evt.queue_ms,
                  let metrics = openuuCaptureManager?.takeVideoMetrics(windowID: id) else { return }
            let timeouts = evt.write_timeouts ?? 0
            let resets = evt.stream_resets ?? 0
            let idrNudges = evt.idr_nudges ?? 0
            if timeouts > 0 || resets > 0 || metrics.encoderRebuilds > 0 || (openuuLinkMode == "wan_relay" && metrics.keyframesSent > 1) {
                OpenUULogger.shared.info(
                    "CAPTURE",
                    "delivery win=\(id) link=\(openuuLinkMode) rttMs=\(openuuLinkRTTMs) capFPS=\(metrics.captureFPS) encFPS=\(metrics.encodedFPS) writeFPS=\(fps) queueMs=\(queueMs) timeouts=\(timeouts) resets=\(resets) idrNudges=\(idrNudges) rebuilds=\(metrics.encoderRebuilds) idrs=\(metrics.keyframesSent)"
                )
            }
            let payload = #"{"windowId":\#(id),"captureFps":\#(metrics.captureFPS),"encodeFps":\#(metrics.encodedFPS),"encodeMs":\#(metrics.encodeMs),"writeFps":\#(fps),"queueMs":\#(queueMs),"writeTimeouts":\#(timeouts),"streamResets":\#(resets),"idrNudges":\#(idrNudges),"encoderRebuilds":\#(metrics.encoderRebuilds),"keyframesSent":\#(metrics.keyframesSent)}"#
            _ = openuuBridge?.sendDingPinExt(kind: "video_stats", payloadJSON: payload)

        case "congestion_hint":
            openuuCaptureManager?.handleCongestion(windowID: evt.window_id ?? 0)

        case "list_apps_req":
            pushOpenUUAppLibraryList(includeInstalled: evt.include_installed ?? true)

        case "app_action":
            guard allowControl else { return }
            let act = evt.action ?? 0
            let bid = evt.bundle_id ?? ""
            let pid = evt.pid ?? 0
            let wid = evt.window_id ?? 0
            guard act != 2 || (openuuClientConnected && !bid.isEmpty &&
                bid != MultiWindowCaptureManager.fullDesktopBundleID &&
                openuuActiveBundleID?.caseInsensitiveCompare(bid) == .orderedSame) else { return }
            _ = await hostAppLibraryCatalog.performAction(action: act, bundleID: bid, pid: pid, windowID: wid)
            if act != 0 { try? await Task.sleep(for: .milliseconds(280)) }
            guard !Task.isCancelled else { return }
            pushOpenUUAppLibraryList(includeInstalled: true)

        case "start_session":
            openSequence &+= 1
            openStartedAt = ProcessInfo.processInfo.systemUptime
            lastInputBundle = nil
            let bid = evt.bundle_id ?? ""
            guard !bid.isEmpty else { return }
            appState?.wakeDisplayForRemote()
            OpenUULogger.shared.info("REMOTE", "start_session bundle=\(bid) win=\(evt.window_id ?? 0) open=\(openSequence)")
            let requested = evt.window_id ?? 0
            let changed = openuuActiveBundleID != bid || (requested != 0 && requested != layout.window)
            if changed {
                let previous = openuuActiveBundleID
                openuuActiveBundleID = nil
                if previous != bid { openuuCaptureManager?.stopAll() }
                if previous != nil || restorePending || needsWindowOrVirtualDisplayRescue {
                    await releaseLayout()
                }
                guard !Task.isCancelled else { return }
                resetLayoutFocus(requested)
            }
            openuuActiveBundleID = bid
            openuuCaptureManager?.setHighFPSAllowed(appState?.isCloudHighFPSAllowed ?? true)
            openuuInjector.magneticSnapEnabled = bid != MultiWindowCaptureManager.fullDesktopBundleID
            pushOpenUUAdaptState()
            await openuuCaptureManager?.addSharedApp(bundleID: bid, requestedWindowID: requested)
            refreshOpenUUDiagState()

        case "stop_session":
            let id = evt.window_id ?? 0
            if id == 0 || id == layout.window {
                openuuInjector.releaseRemoteInput()
                openuuActiveBundleID = nil
                openuuCaptureManager?.stopAll()
                sharedTargets.removeAll()
                refreshAccessNotice()
                await releaseLayout()
                resetLayoutFocus(0)
            } else if sharedTargets[id] != nil {
                await openuuCaptureManager?.stopWindow(windowID: id)
                let returned = await openuuVirtualDisplay.returnWindowToMainDisplay(windowID: id)
                if !returned { restorePending = true }
                else if !(await mobileViewportCoordinator.restoreWindowNowVerified(id)) { restorePending = true }
            }
            refreshOpenUUDiagState()

        case "request_keyframe":
            openuuCaptureManager?.requestKeyframe(windowID: evt.window_id ?? 0)

        case "clipboard_sync":
            openuuClipboard.applyRemoteClipboard(
                hash: evt.content_hash ?? "",
                clipKind: evt.clip_kind ?? 0,
                text: evt.text,
                mimeType: evt.mime_type,
                imageBase64: evt.image_b64
            )

        case "file_drop":
            if let path = evt.local_path, !path.isEmpty {
                let dropNorm: CGPoint? = if let x = evt.x, let y = evt.y, x > 0 || y > 0 {
                    CGPoint(x: CGFloat(x), y: CGFloat(y))
                } else {
                    nil
                }
                enqueueOpenUUDroppedFile(
                    windowID: evt.window_id ?? 0,
                    fileURL: URL(fileURLWithPath: path),
                    normalizedPoint: dropNorm
                )
            }

        case "dingpin_ext":
            await handleOpenUUDingPinExtension(kind: evt.kind ?? "", payloadJSON: evt.payload_json ?? "{}")

        default:
            guard allowControl else { return }
            openuuSleepPreventer.touchActivity()
            if let id = evt.window_id, let bundle = sharedTargets[id], bundle != lastInputBundle {
                lastInputBundle = bundle
                refreshAccessNotice()
            }
            openuuInjector.handleControlEvent(evt)
        }
    }

    private func handleOpenUUDingPinExtension(kind: String, payloadJSON: String) async {
        let incoming = (payloadJSON.data(using: .utf8)).flatMap {
            try? JSONDecoder().decode(OpenUUDingPinExtIncoming.self, from: $0)
        }

        switch kind {
        case "watch_request_snapshot":
            appState?.wakeDisplayForRemote()
            pushHostStatusSnapshot()
            pushAgentHooksFeed()
            pushOpenUUPrivacyState()

        case "workspace_previews":
            if let incoming { shareWindowPreviews(incoming) }

        case "request_app_library":
            pushOpenUUAppLibraryList(includeInstalled: incoming?.includeInstalled ?? true)

        case "app_library_action", "workspace_close_window":
            guard allowControl, let act = incoming?.action,
                  kind != "workspace_close_window" || act == 2 else { return }
            let bid = incoming?.bundleId ?? ""
            let pid = incoming?.pid ?? 0
            let wid = incoming?.windowId ?? 0
            guard act != 2 || (openuuClientConnected && !bid.isEmpty &&
                bid != MultiWindowCaptureManager.fullDesktopBundleID &&
                openuuActiveBundleID?.caseInsensitiveCompare(bid) == .orderedSame) else { return }
            _ = await hostAppLibraryCatalog.performAction(action: act, bundleID: bid, pid: pid, windowID: wid)
            try? await Task.sleep(for: .milliseconds(280))
            pushOpenUUAppLibraryList(includeInstalled: true)

        case "agent_voice_reply":
            if let data = payloadJSON.data(using: .utf8),
               let reply = try? JSONDecoder().decode(AgentVoiceReplyPayload.self, from: data) {
                struct AckPayload: Encodable {
                    let request_id: String
                    let session_id: String
                    let ok: Bool
                    let reason: String
                }
                let result: (ok: Bool, reason: String)
                if !allowControl {
                    result = (false, "control_disabled")
                } else if let hookCenter = appState?.agentHooks {
                    result = await hookCenter.receiveMobileVoiceDraftReplyDetailed(reply)
                } else {
                    result = (false, "host_stopped")
                }
                if let bridge = openuuBridge,
                   let ackJSON = Self.encodeJSONString(AckPayload(
                       request_id: reply.requestID ?? "",
                       session_id: reply.sessionID,
                       ok: result.ok,
                       reason: result.reason
                   )) {
                    _ = bridge.sendDingPinExt(kind: "agent_voice_reply_ack", payloadJSON: ackJSON)
                }
                pushAgentHooksFeed()
            }

        case "agent_mark_handled":
            if let data = payloadJSON.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let sid = obj["session_id"] as? String, !sid.isEmpty {
                appState?.agentHooks.markSessionHandled(sid)
                pushAgentHooksFeed()
            }

        case "agent_dismiss_session":
            if let data = payloadJSON.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let sid = obj["session_id"] as? String, !sid.isEmpty {
                appState?.agentHooks.dismissSession(sid)
                pushAgentHooksFeed()
            }

        case "agent_clear_sessions":
            var keepWorking = false
            if let data = payloadJSON.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let kw = obj["keep_working"] as? Bool {
                keepWorking = kw
            }
            appState?.agentHooks.clearSessions(keepWorking: keepWorking)
            pushAgentHooksFeed()

        case "agent_voice_transcribe":
            handleMobileVoiceTranscribeRequest(payloadJSON)

        case "request_agent_hooks_feed":
            pushAgentHooksFeed()

        case "privacy_toggle":
            guard allowControl else {
                pushOpenUUPrivacyState(messageOverride: "当前为只读观看模式")
                return
            }
            let wantEnabled = incoming?.enabled ?? !privacyCurtainManager.isActive
            let lockOnExit = incoming?.lockOnExit ?? true
            if wantEnabled {
                let excludeID: CGDirectDisplayID? = openuuVirtualDisplay.displayID != 0 ? openuuVirtualDisplay.displayID : nil
                let res = privacyCurtainManager.enable(
                    excludingVirtualDisplayID: excludeID,
                    lockOnDisconnect: lockOnExit
                )
                isPrivacyCurtainActive = privacyCurtainManager.isActive
                if !res.ok {
                    pushOpenUUPrivacyState(messageOverride: res.message)
                }
            } else {
                privacyCurtainManager.disable(reason: .explicitToggleOff)
                isPrivacyCurtainActive = privacyCurtainManager.isActive
            }
            appState?.refreshWatchListenKeepAwake()

        case "wake_display":
            let woke = await (appState?.ensureDisplayAwakeForRemote(timeoutSeconds: 2.5) ?? true)
            let locked = appState?.isHostScreenLocked ?? false
            pushHostStatusSnapshot()
            pushPowerState(reason: locked ? "screen_locked" : (woke ? "awake" : "display_asleep"))
            pushOpenUUPrivacyState()
            if woke && !locked {
                openuuCaptureManager?.displayDidWake()
            }
            lastActionToast = locked ? "屏幕已唤醒（当前处于锁屏界面）" : "已响应手机熄屏唤醒请求"

        case "unlock_host":
            struct UnlockResultPayload: Encodable {
                let requestId: String
                let ok: Bool
                let reason: String
                let message: String
            }
            let obj = (payloadJSON.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
            let requestId = (obj?["requestId"] as? String) ?? ""
            let password = (obj?["password"] as? String) ?? ""
            let outcome: MacScreenUnlocker.UnlockOutcome
            if !allowControl {
                outcome = .init(ok: false, reason: "control_disabled", message: "当前为只读观看模式，无法解锁电脑")
            } else {
                outcome = await screenUnlocker.attemptUnlock(
                    password: password,
                    isScreenLocked: { [weak self] in self?.appState?.isHostScreenLocked ?? false },
                    ensureDisplayAwake: { [weak self] in
                        await (self?.appState?.ensureDisplayAwakeForRemote(timeoutSeconds: 2.5) ?? true)
                    }
                )
            }
            if let bridge = openuuBridge,
               let resultJSON = Self.encodeJSONString(UnlockResultPayload(
                   requestId: requestId,
                   ok: outcome.ok,
                   reason: outcome.reason,
                   message: outcome.message
               )) {
                _ = bridge.sendDingPinExt(kind: "unlock_host_result", payloadJSON: resultJSON)
            }
            if outcome.ok {
                pushHostStatusSnapshot()
                pushPowerState(reason: "screen_unlocked")
                pushOpenUUPrivacyState()
                openuuCaptureManager?.displayDidWake()
                lastActionToast = "已响应手机远程解锁"
            }

        case "lock_host":
            guard allowControl else { return }
            if screenUnlocker.lockScreen() {
                pushPowerState(reason: "screen_locked")
            }

        case "keep_awake_toggle":
            guard allowControl else {
                pushOpenUUPrivacyState(messageOverride: "当前为只读观看模式")
                return
            }
            let wantKeepAwake = incoming?.enabled ?? !(appState?.persisted.manualKeepAwakeEnabled ?? false)
            appState?.setManualKeepAwake(wantKeepAwake)
            pushHostStatusSnapshot()
            lastActionToast = wantKeepAwake ? "已开启 Mac 常亮防锁屏" : "已恢复系统默认休眠策略"

        case "window_layout":
            await handleLayout(payloadJSON)

        case "mobile_focus_window":
            guard let id = incoming?.windowId, id != 0, let bundle = openuuActiveBundleID,
                  sharedTargets[id] == bundle else { return }
            if layout.window != id {
                openuuInjector.releaseRemoteInput()
                if layout.window != 0 { await releaseLayout() }
                guard !Task.isCancelled else { return }
                resetLayoutFocus(id)
            }
            openuuCaptureManager?.setMobileFocusWindow(id)
            pushOpenUUAdaptState()

        case "exit_fullscreen_for_snug":
            guard allowControl else { return }
            let targetWinID = incoming?.windowId ?? mobileViewportCoordinator.activeTargetWindowID
            if targetWinID != 0, targetWinID == layout.window, sharedTargets[targetWinID] != nil {
                _ = await mobileViewportCoordinator.exitFullscreenIfRequested(windowID: targetWinID)
            }
            pushOpenUUAdaptState()

        case "touch_native_config":
            guard allowControl else { return }
            openuuInjector.magneticSnapEnabled = incoming?.magneticSnapEnabled ?? true
            if let nativeGestures = incoming?.macNativeGesturesEnabled {
                openuuInjector.macNativeGesturesEnabled = nativeGestures
            }

        case "mobile_presence":
            if let data = payloadJSON.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let bg = obj["background"] as? Bool {
                isMobileClientBackgrounded = bg
            }

        default:
            break
        }
    }

    private func enqueueOpenUUDroppedFile(windowID: UInt32, fileURL: URL, normalizedPoint: CGPoint? = nil) {
        openuuPendingDroppedFiles[windowID, default: []].append(fileURL)
        openuuPendingDropTasks[windowID]?.cancel()
        openuuPendingDropTasks[windowID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self, !Task.isCancelled else { return }
            self.openuuPendingDropTasks.removeValue(forKey: windowID)
            guard let urls = self.openuuPendingDroppedFiles.removeValue(forKey: windowID), !urls.isEmpty else { return }
            if windowID == 0 {
                self.openuuClipboard.applyRemoteClipboardFiles(urls)
            } else {
                _ = await self.nativeFileDrop.deliverFiles(
                    urls,
                    toWindowID: windowID,
                    normalizedPoint: normalizedPoint,
                    injector: self.openuuInjector,
                    clipboard: self.openuuClipboard
                )
                self.lastActionToast = "已将 \(urls.count) 个文件直拖进远控窗口"
            }
        }
    }

    public func restoreAllRemoteHostWindows() async {
        openuuInjector.releaseRemoteInput()
        openuuCaptureManager?.stopAll()
        cancelOpenUUSessionEvents()
        resetLayoutFocus(0)
        openuuCaptureManager?.useVirtualDisplayMode = false
        let virtualResult = await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified(force: true)
        let viewportResult: WindowRestoreResult
        if virtualResult.ledgerUnavailable || !virtualResult.pending.isEmpty {
            viewportResult = WindowRestoreResult()
        } else {
            viewportResult = await mobileViewportCoordinator.restoreAllNowVerified(reason: "manual_restore", forceRestoreGeometry: true)
        }
        openuuInjector.setVirtualDisplayID(0)
        privacyCurtainManager.updateExcludedVirtualDisplay(nil)
        restorePending = !virtualResult.pending.isEmpty || virtualResult.ledgerUnavailable ||
            !viewportResult.pending.isEmpty || viewportResult.ledgerUnavailable
        if !restorePending { openuuVirtualDisplay.destroyVirtualDisplay(forceImmediate: true) }
        hasActiveVirtualDisplay = openuuVirtualDisplay.hasActiveOrParkedVirtualDisplay
        rescueStateRevision &+= 1
        let result = virtualResult.merging(viewportResult)
        if result.ledgerUnavailable {
            lastActionToast = L10n.tr("remote.restore_ledger_unavailable", default: "Some saved window positions could not be read.")
        } else if result.restored.isEmpty && result.pending.isEmpty {
            lastActionToast = L10n.tr("remote.restore_none", default: "No windows to restore.")
        } else if result.pending.isEmpty {
            lastActionToast = L10n.format("remote.restore_done", default: "Windows restored: %d.", result.restored.count)
        } else {
            lastActionToast = L10n.format(
                "remote.restore_partial",
                default: "Windows restored: %d. Still pending: %d.",
                result.restored.count,
                result.pending.count
            )
        }
    }

    func remoteDisplayDidSleep() {
        guard openuuClientConnected else { return }
        let locked = appState?.isHostScreenLocked ?? false
        pushHostStatusSnapshot()
        pushPowerState(reason: locked ? "screen_locked" : "display_asleep")
        openuuCaptureManager?.displayDidSleep(reason: locked ? "screen_locked" : "display_asleep")
    }

    func remoteDisplayDidWake() {
        guard openuuClientConnected else { return }
        let locked = appState?.isHostScreenLocked ?? false
        pushHostStatusSnapshot()
        pushPowerState(reason: locked ? "screen_locked" : "awake")
        if !locked {
            openuuCaptureManager?.displayDidWake()
        }
    }

    func remoteScreenLockDidChange(_ locked: Bool) {
        guard openuuClientConnected else { return }
        pushHostStatusSnapshot()
        pushPowerState(reason: locked ? "screen_locked" : "screen_unlocked")
        if locked {
            openuuCaptureManager?.displayDidSleep(reason: "screen_locked")
        } else {
            openuuCaptureManager?.displayDidWake()
        }
    }

    func remoteSystemDidSleep() {
        OpenUULogger.shared.info("REMOTE", "system will sleep isRunning=\(isRunning) connected=\(openuuClientConnected)")
        if openuuClientConnected {
            pushPowerState(reason: "system_sleep")
            openuuCaptureManager?.displayDidSleep(reason: "system_sleep")
        }
        // Proactively mark host offline in Coord & Cloud before macOS freezes networking
        // so mobile clients immediately see offline instead of lingering as "跨网在线".
        if isRunning {
            suspendedForSystemSleep = true
            let cloud = appState?.cloudAccount
            Task.detached(priority: .userInitiated) {
                await cloud?.notifyHostOfflineNow()
            }
            stop(synchronousForShutdown: true)
        }
    }

    func remoteSystemDidWake() {
        OpenUULogger.shared.info("REMOTE", "system did wake isRunning=\(isRunning) suspendedForSleep=\(suspendedForSystemSleep) connected=\(openuuClientConnected)")
        if suspendedForSystemSleep {
            suspendedForSystemSleep = false
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                await self?.start()
            }
            return
        }
        if isRunning {
            openuuBridge?.notifyNetworkChange()
            refreshNetworkAddresses()
        }
        if openuuClientConnected {
            let locked = appState?.isHostScreenLocked ?? false
            pushHostStatusSnapshot()
            pushPowerState(reason: locked ? "screen_locked" : "awake")
            if !locked {
                openuuCaptureManager?.displayDidWake()
            }
        }
    }

    public func refreshOpenUUDiagState() {
        openuuBridge?.updateHostDiagState(
            activeStreams: UInt32(openuuCaptureManager?.activeStreamCount ?? 0),
            targetFPS: UInt32(openuuCaptureManager?.targetFPS ?? 45),
            dynamicResolutionEnabled: openuuCaptureManager?.dynamicResolutionEnabled ?? true,
            hasScreenPermission: CGPreflightScreenCaptureAccess(),
            hasInputPermission: AXIsProcessTrusted()
        )
    }

    public func runActiveLinkDiagnosis() {
        refreshOpenUUDiagState()
        linkDiagnosticsCoordinator.runActiveSessionDiagnosis(bridge: openuuBridge)
    }

    public func runTargetLinkDiagnosis(target: String, pin: String) {
        linkDiagnosticsCoordinator.runTargetDiagnosis(bridge: openuuBridge, target: target, pin: pin)
    }

    // MARK: - Host-Side Native Speech Transcription (Android OEM ROM Bypass)

    private func handleMobileVoiceTranscribeRequest(_ payloadJSON: String) {
        struct Req: Decodable {
            let request_id: String
            let locale: String?
            let audio_wav_b64: String
        }
        struct Resp: Encodable {
            let request_id: String
            let ok: Bool
            let text: String
            let error: String
        }
        guard let data = payloadJSON.data(using: .utf8),
              let req = try? JSONDecoder().decode(Req.self, from: data),
              let wavData = Data(base64Encoded: req.audio_wav_b64),
              !wavData.isEmpty,
              wavData.count <= 4 * 1024 * 1024
        else {
            if let data = payloadJSON.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let rid = obj["request_id"] as? String,
               let json = Self.encodeJSONString(Resp(request_id: rid, ok: false, text: "", error: "invalid_audio_payload")) {
                _ = openuuBridge?.sendDingPinExt(kind: "agent_voice_transcribe_result", payloadJSON: json)
            }
            return
        }

        let requestID = req.request_id
        let localeID = (req.locale ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        Task { @MainActor [weak self] in
            let sendReply: @MainActor (Bool, String, String) -> Void = { ok, text, err in
                guard let self,
                      let json = Self.encodeJSONString(Resp(request_id: requestID, ok: ok, text: text, error: err))
                else { return }
                _ = self.openuuBridge?.sendDingPinExt(kind: "agent_voice_transcribe_result", payloadJSON: json)
            }

            let authStatus = await Self.requestSpeechAuthorizationNonisolated()
            guard authStatus == .authorized else {
                sendReply(false, "", "host_speech_permission_denied")
                return
            }

            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("tally-voice-\(UUID().uuidString).wav")
            do {
                try wavData.write(to: tempURL, options: .atomic)
            } catch {
                sendReply(false, "", "host_audio_io_failed")
                return
            }

            let result = await Self.transcribeVoiceFileNonisolated(localeID: localeID, audioURL: tempURL)
            sendReply(result.0, result.1, result.2)
        }
    }

    private nonisolated static func requestSpeechAuthorizationNonisolated() async -> SFSpeechRecognizerAuthorizationStatus {
        let cur = SFSpeechRecognizer.authorizationStatus()
        guard cur == .notDetermined else { return cur }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }

    private nonisolated static func transcribeVoiceFileNonisolated(
        localeID: String,
        audioURL: URL
    ) async -> (Bool, String, String) {
        let candidates: [Locale] = [
            localeID.isEmpty ? nil : Locale(identifier: localeID),
            Locale(identifier: "zh-Hans"),
            Locale(identifier: "zh-CN"),
            Locale.current,
            Locale(identifier: "en-US")
        ].compactMap { $0 }
        let recognizer = candidates
            .compactMap { SFSpeechRecognizer(locale: $0) }
            .first(where: { $0.isAvailable })
            ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable else {
            try? FileManager.default.removeItem(at: audioURL)
            return (false, "", "host_speech_unavailable")
        }

        return await withCheckedContinuation { cont in
            let resumedLock = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Bool, String, String) -> Void = { ok, text, err in
                let shouldResume = resumedLock.withLock { done -> Bool in
                    if done { return false }
                    done = true
                    return true
                }
                guard shouldResume else { return }
                try? FileManager.default.removeItem(at: audioURL)
                cont.resume(returning: (ok, text, err))
            }
            let speechReq = SFSpeechURLRecognitionRequest(url: audioURL)
            speechReq.shouldReportPartialResults = false
            if recognizer.supportsOnDeviceRecognition {
                speechReq.requiresOnDeviceRecognition = true
            }
            let task = recognizer.recognitionTask(with: speechReq) { recResult, err in
                if let recResult, recResult.isFinal {
                    let text = recResult.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    finish(!text.isEmpty, text, text.isEmpty ? "empty_transcript" : "")
                } else if let err {
                    finish(false, "", err.localizedDescription)
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 12.0) {
                let alreadyDone = resumedLock.withLock { $0 }
                if !alreadyDone {
                    task.cancel()
                    finish(false, "", "transcribe_timeout")
                }
            }
        }
    }

    public func cancelLinkDiagnosis() {
        linkDiagnosticsCoordinator.cancel(bridge: openuuBridge)
    }

    public func copyDiagDirectRules() {
        linkDiagnosticsCoordinator.copyDirectRules(coordURL: "", relayURL: "", enablePublicFallback: false)
    }

    public func copyDiagProxyAIPrompt() {
        linkDiagnosticsCoordinator.copyProxyAIPrompt(coordURL: "", relayURL: "", enablePublicFallback: false)
    }

    public func copyDiagRouterAIPrompt() {
        linkDiagnosticsCoordinator.copyRouterAIPrompt()
    }

    public func copyDiagFullReport() {
        let label = linkDiagnosticsCoordinator.activeTargetKey == "__live_session__"
            ? L10n.tr("diag.live_session_tag", default: "Connected · Live Check")
            : linkDiagnosticsCoordinator.activeTargetKey
        linkDiagnosticsCoordinator.copyFullReport(targetLabel: label)
    }
}
