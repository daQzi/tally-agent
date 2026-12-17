import AppKit
import DingPinCore
import Foundation

@Observable
@MainActor
public final class CompanionController {
    public var isRunning: Bool = false
    public var isStarting: Bool = false
    public var port: UInt16 = 0
    public var tlsPort: UInt16 = 0
    public var tlsFingerprintSHA256: String = ""
    public var activeRemotePinID: UUID? { didSet { refreshAccessNotice() } }
    public var sessionToken: String = CompanionSecurityToken.generateHexToken(byteCount: 16)
    let studio = PhoneStudio()
    public var allowControl: Bool = true {
        didSet {
            if !allowControl {
                pendingShare = nil
                studio.disconnect()
                openuuInjector.releaseRemoteInput()
                openuuCaptureManager?.cancelWindowFollow()
            }
            refreshAccessNotice()
        }
    }

    public var openuuPort: UInt16 = 0
    public var openuuDeviceCode: String = ""
    public var openuuFormattedCode: String = ""
    public var openuuPin: String = UserDefaults.standard.string(forKey: "dingpin.openuu.pin") ?? ""
    public var openuuTicket: String = ""
    public var openuuClientConnected: Bool = false {
        didSet { pendingShare = nil; studio.disconnect() }
    }
    public var hasConnectedMobileClient: Bool {
        openuuClientConnected || remoteTLSServer?.hasControlClient() == true
    }
    struct ShareRequest: Identifiable {
        let id = UUID()
        let runID: UUID
        let windows: [UUID: UInt32]
        let expires = Date().addingTimeInterval(60)
    }
    private(set) var pendingShare: ShareRequest?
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
    public var lastClientActivityAt: Date?
    public var lastActionToast: String = ""
    public var errorMessage: String?
    public var isPrivacyCurtainActive: Bool = false { didSet { refreshAccessNotice() } }
    public private(set) var accessPaused = UserDefaults.standard.bool(forKey: "dingpin.remote.accessPaused")
    private let accessPanel = RemoteAccessPanel()
    private var remoteDevice = ""
    private var tlsDevice: (name: String, ip: String)?
    private var mediaDevice: (name: String, ip: String)?
    private var sharedTargets: [UInt32: String] = [:]
    private var lastInputBundle: String?
    private var webActivity: [String: (pin: UUID?, time: Date)] = [:]
    @ObservationIgnored private var webExpiry: Task<Void, Never>?

    private var savedOriginalFrames: [UUID: CGRect] = [:]
    private var challengeStore = CompanionSafetyChallengeStore(ttlSeconds: 15.0)
    private var claimStore = CompanionOneTimeClaimStore(ttlSeconds: 300.0)
    private let server = CompanionServer()
    private let stageManager = StageVirtualDisplayManager()
    private let privacyCurtainManager = MacPrivacyCurtainManager()
    private var remoteTLSIdentity: RemoteTLSIdentity?
    private var remoteTLSServer: RemoteTLSServer?
    private var videoEncoder: VideoToolboxH264Encoder?
    private let remoteMediaState = RemoteMediaStreamState()

    private var openuuBridge: OpenUUBridge?
    private var openuuCaptureManager: MultiWindowCaptureManager?
    private let openuuInjector = InputInjector()
    private let openuuVirtualDisplay = VirtualDisplayManager()
    private var lastMobileVirtualDisplaySize: CGSize?
    private let openuuClipboard = ClipboardSyncManager()
    private let openuuSleepPreventer = SleepPreventer()
    private var openuuIdentityPollTask: Task<Void, Never>?
    private var openuuPendingDroppedFiles: [UInt32: [URL]] = [:]
    private var openuuPendingDropTasks: [UInt32: Task<Void, Never>] = [:]
    private var openuuActiveWatchPinID: UUID?
    // A remote focus change also fires NSWorkspace.didActivateApplicationNotification.
    func isRemoteFocus(_ bundleID: String) -> Bool {
        guard openuuClientConnected, let active = openuuActiveBundleID else { return false }
        return active == MultiWindowCaptureManager.fullDesktopBundleID || active.caseInsensitiveCompare(bundleID) == .orderedSame
    }

    private var openuuActiveBundleID: String? {
        didSet { previewTask?.cancel() }
    }
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    private var lastPreviewRequest = Date.distantPast
    private var openuuSessionEvents: [ControlEventMessage] = []
    private var openuuSessionTask: Task<Void, Never>?
    private var stopSessionVDTeardownTask: Task<Void, Never>?
    public let linkDiagnosticsCoordinator = LinkDiagnosticsCoordinator()
    private let mobileViewportCoordinator = MobileViewportCoordinator()
    private let hostAppLibraryCatalog = HostAppLibraryCatalog()

    private struct ActiveWSClient {
        let connection: CompanionWebSocketConnection
        var subscribedPinID: UUID?
        var maxWidth: CGFloat = 900
        var quality: CGFloat = 0.68
        var lastFrameHash: String = ""
        var lastPushedAt: TimeInterval = 0
        var frameSeq: UInt64 = 0
        var isEncodingFrame: Bool = false
    }

    private var wsClients: [UUID: ActiveWSClient] = [:]
    private var wsHeartbeatTask: Task<Void, Never>?
    private var stageGraceTask: Task<Void, Never>?
    private var monitorSyncTask: Task<Void, Never>?
    private var observedPinID: UUID?
    private var appIconBase64Cache: [String: String] = [:]
    private var watchAlertThumbBase64Cache: [UUID: String] = [:]
    private var lastThumbnailHashes: [UUID: String] = [:]
    private var lastThumbnailSequences: [UUID: UInt64] = [:]
    private var thumbnailTask: Task<Void, Never>?
    private var lastPinsSignature: String = ""
    private var lastListenSignature: String = ""

    private weak var appState: AppState?
    private let quickActController: QuickActController
    private let windowMover: AccessibilityWindowMover

    public init(
        appState: AppState,
        quickActController: QuickActController,
        windowMover: AccessibilityWindowMover
    ) {
        self.appState = appState
        self.quickActController = quickActController
        self.windowMover = windowMover
        for key in ["coordURL", "relayURL", "relayAuthToken", "publicFallback", "allowInsecureTls"] {
            UserDefaults.standard.removeObject(forKey: "dingpin.openuu.\(key)")
        }
        refreshNetworkAddresses()
        privacyCurtainManager.onStateChanged = { [weak self] active, message in
            guard let self else { return }
            self.isPrivacyCurtainActive = active
            self.lastActionToast = message
            self.remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(
                    type: "privacyState",
                    ok: true,
                    message: message,
                    privacyEnabled: active,
                    lockOnExit: self.privacyCurtainManager.lockOnDisconnect
                )
            )
            self.appState?.refreshWatchListenKeepAwake()
            self.pushOpenUUPrivacyState(messageOverride: message)
        }
    }

    public var reflowedPinCount: Int {
        savedOriginalFrames.count + (stageManager.hasActiveStage ? 1 : 0)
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

    public var companionURLString: String? {
        guard allowDingPinNetwork, isRunning, port > 0,
              let addr = availableAddresses.first(where: { $0.kind == .lan })
        else { return nil }
        return "http://\(addr.ip):\(port)/#t=\(sessionToken)"
    }

    #if DEBUG
    var localTestAPKURL: String? {
        guard allowDingPinNetwork, isRunning, port > 0, let ip = availableAddresses.first(where: { $0.kind == .lan })?.ip,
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
        comps.queryItems = items
        return comps.string
    }

    /// Public Web client QR payload (embeds `#pin=` fragment locally for one-scan mobile browser connect).
    public var webDirectQRURLString: String? {
        guard allowDingPinNetwork, isRunning else { return nil }
        return WebDirectLinkBuilder.buildQRURL(
            deviceCode: openuuDeviceCode,
            pin: openuuPin,
            offlineFallback: companionURLString
        )
    }

    /// Public Web client shareable URL (never includes `#pin=` so copying/sending in chat stays safe).
    public var webDirectShareURLString: String? {
        guard allowDingPinNetwork, isRunning else { return nil }
        return WebDirectLinkBuilder.buildShareURL(
            deviceCode: openuuDeviceCode,
            offlineFallback: companionURLString
        )
    }

    private final class RemoteMediaStreamState: @unchecked Sendable {
        private let lock = NSLock()
        private var seq: UInt32 = 0
        private var sentConfigForPin = false
        private var portraitStageActive = false

        func resetForNewPin(isPortraitStage: Bool) {
            lock.withLock {
                sentConfigForPin = false
                portraitStageActive = isPortraitStage
            }
        }

        func setPortraitStage(_ active: Bool) {
            lock.withLock {
                portraitStageActive = active
            }
        }

        func nextPacketInfo(hasConfig: Bool) -> (configSeq: UInt32?, frameSeq: UInt32, flags: RemoteMediaFrameFlags) {
            lock.withLock {
                let flags: RemoteMediaFrameFlags = portraitStageActive ? [.portraitStage] : []
                var cfgSeq: UInt32?
                if hasConfig || !sentConfigForPin {
                    seq &+= 1
                    cfgSeq = seq
                    sentConfigForPin = true
                }
                seq &+= 1
                let fSeq = seq
                return (cfgSeq, fSeq, flags)
            }
        }
    }

    public var isClientRecentlyActive: Bool {
        if openuuClientConnected { return true }
        guard let lastClientActivityAt else { return false }
        return Date().timeIntervalSince(lastClientActivityAt) <= 12.0
    }

    public var statusSummaryText: String {
        if accessPaused { return L10n.tr("remote.access.paused", default: "远控已暂停。恢复后，设备才能重新连接。") }
        if !isRunning {
            return "未启动"
        }
        if openuuClientConnected {
            return "QUIC · \(openuuLinkBadge)"
        }
        if isClientRecentlyActive, let ip = lastClientIP {
            return "手机已连 (\(ip))"
        }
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
        func add(_ device: String, pin: UUID?, control: Bool = true) {
            let spec = appState?.sessions.first { $0.id == pin }?.controller.currentSpec()
            let name = spec.map { $0.kind == .window ? $0.appName : desktop }
            notices.append(RemoteAccessNotice(device: device.isEmpty ? unknown : device, target: name, allowsControl: control && allowControl))
        }
        if openuuClientConnected {
            let all = RemoteAccess.targets(Set(sharedTargets.values), focused: lastInputBundle ?? openuuActiveBundleID,
                                           desktop: MultiWindowCaptureManager.fullDesktopBundleID)
            let apps = all.map { bundle in
                if bundle == MultiWindowCaptureManager.fullDesktopBundleID { return desktop }
                return NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName ?? bundle
            }
            notices.append(RemoteAccessNotice(device: remoteDevice.isEmpty ? unknown : remoteDevice,
                target: apps.isEmpty ? nil : apps.joined(separator: " · "), allowsControl: allowControl))
        }
        if let tlsDevice { add(tlsDevice.name, pin: activeRemotePinID) }
        if let mediaDevice, mediaDevice.ip != tlsDevice?.ip {
            add(mediaDevice.name, pin: activeRemotePinID, control: false)
        }
        for client in wsClients.values { add("Web · \(client.connection.remoteIP)", pin: client.subscribedPinID) }
        for (ip, activity) in webActivity { add("Web · \(ip)", pin: activity.pin) }
        accessPanel.update(accessPaused ? [] : notices, privacy: isPrivacyCurtainActive) { [weak self] in
            self?.stopRemoteAccess()
        }
    }

    // The HTTP fallback polls for frames and has no disconnect callback.
    private func noteWebActivity(_ ip: String, pin: UUID?) {
        guard !wsClients.values.contains(where: { $0.connection.remoteIP == ip }) else { return }
        let previous = webActivity[ip]
        webActivity[ip] = (pin ?? previous?.pin, Date())
        if previous == nil || previous?.pin != webActivity[ip]?.pin { refreshAccessNotice() }
        guard webExpiry == nil else { return }
        webExpiry = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                self.webActivity = self.webActivity.filter { Date().timeIntervalSince($0.value.time) < 12 }
                self.refreshAccessNotice()
                if self.webActivity.isEmpty { self.webExpiry = nil; return }
            }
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
        errorMessage = nil
        refreshNetworkAddresses()

        server.setAllowsTailscale(allowTailscale)
        server.onActivity = { [weak self] remoteIP in
            Task { @MainActor [weak self] in
                self?.lastClientIP = remoteIP
                self?.lastClientActivityAt = Date()
            }
        }
        server.requestHandler = { [weak self] request in
            guard let self else {
                return CompanionHTTPResponse.text("Unavailable", statusCode: 503, statusText: "Service Unavailable")
            }
            return await self.handleHTTPRequest(request)
        }
        server.webSocketUpgradeHandler = { [weak self] request, wsConn in
            guard let self else {
                return CompanionHTTPResponse.text("Unavailable", statusCode: 503, statusText: "Service Unavailable")
            }
            return await self.handleWebSocketUpgrade(request, connection: wsConn)
        }

        do {
            if allowDingPinNetwork {
                port = try await server.start()
                await startRemoteTLSStreamingHost()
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
            if openuuPort > 0 {
                lastActionToast = L10n.format("settings.remote.service_started", default: "已启动高速远控服务（QUIC 端口 %d）", Int(openuuPort))
            } else if port > 0 {
                lastActionToast = L10n.format("settings.remote.service_started", default: "手机伴侣已启动（端口 %d）", Int(port))
            }
        } catch {
            isRunning = false
            isStarting = false
            port = 0
            tlsPort = 0
            errorMessage = error.localizedDescription
        }
    }

    public func stop() {
        webExpiry?.cancel()
        webExpiry = nil
        webActivity.removeAll()
        tlsDevice = nil
        mediaDevice = nil
        wsHeartbeatTask?.cancel()
        wsHeartbeatTask = nil
        stageGraceTask?.cancel()
        stageGraceTask = nil
        stopMonitorSync()
        stopOpenUUHost()
        lastPinsSignature = ""
        lastListenSignature = ""
        observedPinID = nil
        activeRemotePinID = nil
        if let appState {
            for session in appState.sessions {
                session.controller.setCompanionFrameObserver(nil)
                session.controller.setVideoFrameHandler(nil)
                session.controller.setStageDisplayOverride(displayID: nil, includeOnlyPID: nil)
            }
        }
        wsClients.removeAll()
        refreshAccessNotice()
        videoEncoder?.invalidate()
        videoEncoder = nil
        remoteTLSServer?.onClientActivity = nil
        remoteTLSServer?.onControlConnected = nil
        remoteTLSServer?.onMediaConnected = nil
        remoteTLSServer?.onControlMessage = nil
        remoteTLSServer?.onControlDisconnected = nil
        remoteTLSServer?.onMediaDisconnected = nil
        remoteTLSServer?.stop()
        remoteTLSServer = nil
        privacyCurtainManager.disable(reason: .companionStopped)
        isPrivacyCurtainActive = false
        quickActController.endRemoteTakeoverSession(restoreCursor: true)
        stageManager.leaveAllStagesSync(windowMover: windowMover)
        restoreAllReflowedWindows()
        server.stop()
        server.requestHandler = nil
        server.webSocketUpgradeHandler = nil
        server.onActivity = nil
        isRunning = false
        isStarting = false
        port = 0
        tlsPort = 0
        tlsFingerprintSHA256 = ""
        lastClientActivityAt = nil
        lastClientIP = nil
    }

    public func makeAlertDeepLinkURL(for pinID: UUID, mode: CompanionDeepLinkMode) -> String? {
        guard mode != .disabled, isRunning, port > 0, let addr = selectedAddress else {
            return nil
        }
        switch mode {
        case .disabled:
            return nil
        case .pinOnly:
            return "http://\(addr.ip):\(port)/?pin=\(pinID.uuidString)"
        case .oneTimeClaim:
            let code = claimStore.issue(pinID: pinID, now: ProcessInfo.processInfo.systemUptime)
            return "http://\(addr.ip):\(port)/?pin=\(pinID.uuidString)&claim=\(code)"
        }
    }

    public func rotateToken() {
        sessionToken = CompanionSecurityToken.generateHexToken(byteCount: 16)
        remoteTLSServer?.updateToken(sessionToken)
        challengeStore = CompanionSafetyChallengeStore(ttlSeconds: 15.0)
        claimStore = CompanionOneTimeClaimStore(ttlSeconds: 300.0)
        lastClientActivityAt = nil
        lastClientIP = nil
        lastActionToast = "已重置会话令牌，旧手机端需重新扫码"
    }

    @discardableResult
    public func enablePrivacyCurtainLocally(lockOnDisconnect: Bool = false) -> (ok: Bool, message: String) {
        let excludeID = openuuVirtualDisplay.displayID != 0 ? openuuVirtualDisplay.displayID : stageManager.activeDisplayID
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

    public func restoreAllReflowedWindows() {
        if let appState {
            for session in appState.sessions {
                session.controller.setStageDisplayOverride(displayID: nil, includeOnlyPID: nil)
            }
        }
        stageManager.leaveAllStagesSync(windowMover: windowMover)
        privacyCurtainManager.updateExcludedVirtualDisplay(stageManager.activeDisplayID)
        guard !savedOriginalFrames.isEmpty else { return }
        let snapshot = savedOriginalFrames
        savedOriginalFrames.removeAll()

        guard let appState else { return }
        for (pinID, origFrame) in snapshot {
            guard let session = appState.sessions.first(where: { $0.id == pinID }) else { continue }
            let spec = session.controller.currentSpec()
            guard let pid = resolveTargetPID(for: session, spec: spec) else { continue }
            _ = windowMover.setWindowFrameCG(origFrame, pid: pid, matchingTitle: spec.windowTitle)
        }
        lastActionToast = "已还原所有临时重排的 Mac 窗口"
    }

    // MARK: - HTTP Request Routing

    private func handleHTTPRequest(_ req: CompanionHTTPRequest) async -> CompanionHTTPResponse {
        guard !accessPaused, isRunning else { return .text("Unavailable", statusCode: 503) }
        if !isAllowedHostHeader(req.headers["host"]) {
            return CompanionHTTPResponse.text("Forbidden Host", statusCode: 403, statusText: "Forbidden")
        }

        if req.method == "GET" && req.path == "/" {
            return CompanionHTTPResponse(
                statusCode: 200,
                statusText: "OK",
                contentType: "text/html; charset=utf-8",
                body: Data(CompanionMobileWebApp.html.utf8)
            )
        }

        if req.method == "GET" && req.path == "/download/dingpin-android.apk" {
            return handleDownloadAndroidAPK()
        }

        if req.method == "POST" && req.path == "/api/claim" {
            return handleClaimExchange(body: req.body)
        }

        guard req.path.hasPrefix("/api/") else {
            return CompanionHTTPResponse.text("Not Found", statusCode: 404, statusText: "Not Found")
        }

        let providedToken = req.headers["x-dingpin-token"] ?? ""
        guard CompanionSecurityToken.constantTimeEqual(providedToken, sessionToken) else {
            return CompanionHTTPResponse.text("Unauthorized", statusCode: 401, statusText: "Unauthorized")
        }

        if req.method == "GET" && req.path == "/api/pins" {
            noteWebActivity(req.remoteIP, pin: nil)
            return handleListPins()
        }

        let parts = req.path.split(separator: "/").map(String.init)
        // Expected: ["api", "pins", "<uuid>", "<verb>"]
        guard parts.count == 4,
              parts[0] == "api",
              parts[1] == "pins",
              let pinID = UUID(uuidString: parts[2])
        else {
            return CompanionHTTPResponse.text("Not Found", statusCode: 404, statusText: "Not Found")
        }

        let verb = parts[3]
        noteWebActivity(req.remoteIP, pin: pinID)
        switch (req.method, verb) {
        case ("GET", "frame"):
            return await handleGetFrame(pinID: pinID, query: req.query)
        case ("POST", "click"):
            return await handleClick(pinID: pinID, body: req.body)
        case ("POST", "drag"):
            return await handleDrag(pinID: pinID, body: req.body)
        case ("POST", "scroll"):
            return handleScroll(pinID: pinID, body: req.body)
        case ("POST", "action"):
            return await handleAction(pinID: pinID, body: req.body)
        case ("POST", "reflow"):
            return handleReflow(pinID: pinID, body: req.body)
        default:
            return CompanionHTTPResponse.text("Method Not Allowed", statusCode: 405, statusText: "Method Not Allowed")
        }
    }

    private func isAllowedHostHeader(_ rawHost: String?) -> Bool {
        guard let rawHost, !rawHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let cleaned = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hostWithoutPort: String
        if let colon = cleaned.lastIndex(of: ":"), !cleaned.hasSuffix("]") {
            let portPart = String(cleaned[cleaned.index(after: colon)...])
            if port > 0 && UInt16(portPart) != port {
                return false
            }
            hostWithoutPort = String(cleaned[..<colon])
        } else {
            hostWithoutPort = cleaned
        }

        if hostWithoutPort == "localhost" || hostWithoutPort == "127.0.0.1" {
            return true
        }
        if availableAddresses.contains(where: { $0.ip.lowercased() == hostWithoutPort }) {
            return true
        }
        return hostWithoutPort.hasSuffix(".local") || hostWithoutPort.hasSuffix(".ts.net")
    }

    private func handleListPins() -> CompanionHTTPResponse {
        CompanionHTTPResponse.json(CompanionPinsResponse(allowControl: allowControl, pins: buildPinSummaries()))
    }

    private func buildPinSummaries() -> [CompanionPinSummary] {
        guard let appState else { return [] }
        return appState.companionSessions.map { session in
            let spec = session.controller.currentSpec()
            let appKey = AppContextClassifier.normalizedAppKey(for: spec)
            let profileConfig = appState.persisted.perAppProfiles[appKey]
            let classification = AppContextClassifier.resolve(spec: spec, perAppProfile: profileConfig)
            let title = appState.studioWindowTitle(for: session)

            let stateLabel: String
            switch session.captureState {
            case .streaming(let fps):
                stateLabel = "\(fps) fps"
            case .waitingForVisibility:
                stateLabel = "等待可见"
            case .initializing:
                stateLabel = "连接中"
            case .reconnecting(let attempt, _):
                stateLabel = "重连 #\(attempt)"
            case .sourceLost:
                stateLabel = "窗口关闭"
            }

            let ocrText = session.record.watchConfig.aiVision.isEnabled ? session.latestOCRSnippet : ""

            let isFullDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
            let watchEntry = appState.watchHubStore.entries.first(where: { $0.pinID == session.id })
            let listenEntry = appState.listenHubStore.entry(for: session.id)
            let unreadCount = watchEntry.map { $0.unreadIDs.intersection($0.remoteTimeline(control: allowControl).map(\.id)).count } ?? 0
            let alertSummary = session.latestAlert?.aiSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? session.latestAlert?.aiSummary
                : (session.latestAlert?.ocrExcerpt.isEmpty == false ? session.latestAlert?.ocrExcerpt : nil)
            let isWatching = session.record.watchConfig.hasAnyActiveRule
            let isListening = listenEntry?.coordinator.isListening == true || listenEntry?.coordinator.isStarting == true
            let resolvedPID = resolveTargetPID(for: session, spec: spec)
            let iconB64 = isFullDesktop ? nil : cachedIconBase64(forBundleID: spec.bundleID, pid: resolvedPID)

            return CompanionPinSummary(
                id: session.id.uuidString,
                appName: spec.appName,
                title: title,
                bundleID: spec.bundleID,
                profile: classification.profile.rawValue,
                profileLabel: classification.profile.displayName,
                stateLabel: stateLabel,
                ocrSummary: String(ocrText.prefix(120)),
                alertHeadline: session.latestAlertLocal ? nil : session.latestAlert?.headline,
                isReflowed: savedOriginalFrames[session.id] != nil || stageManager.isStaged(pinID: session.id),
                aspectRatio: Double(spec.effectiveAspectRatio),
                supportsReflow: spec.kind == .window && classification.profile != .media,
                sourceKind: spec.kind.rawValue,
                isFullDesktop: isFullDesktop,
                quickPresets: [],
                isWatching: isWatching,
                isListening: isListening,
                unreadAlertCount: unreadCount,
                alertSeverity: session.latestAlertLocal ? nil : session.latestAlert?.severity.rawValue,
                alertSummary: session.latestAlertLocal ? nil : alertSummary.map { String($0.prefix(160)) },
                iconBase64: iconB64,
                windowId: isFullDesktop ? MultiWindowCaptureManager.fullDesktopWindowID : spec.windowID
            )
        }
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
                extraHeaders: [
                    "Content-Disposition": "attachment; filename=\"Tally-Android.apk\""
                ]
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
        let appSupportAPK = RemoteTLSIdentity.defaultStorageDirectoryURL()
            .deletingLastPathComponent()
            .appendingPathComponent("dingpin-android.apk")
        candidates.append(appSupportAPK)

        return candidates.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    private func handleGetFrame(pinID: UUID, query: [String: String]) async -> CompanionHTTPResponse {
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }) else {
            return CompanionHTTPResponse.text("Pin not found", statusCode: 404, statusText: "Not Found")
        }

        let reqWidth = Double(query["w"] ?? "900") ?? 900.0
        let reqQuality = Double(query["q"] ?? "65") ?? 65.0
        let clampedW = CGFloat(min(max(reqWidth, 240.0), 1400.0))
        let clampedQ = CGFloat(min(max(reqQuality > 1.0 ? reqQuality / 100.0 : reqQuality, 0.25), 0.90))
        let sinceHash = query["since"]
        let controller = session.controller

        let snapshot = await Task.detached(priority: .utility) {
            controller.snapshotJPEGFrame(maxWidth: clampedW, quality: clampedQ, skipIfMatchingHash: sinceHash)
        }.value

        if snapshot.unchanged {
            return CompanionHTTPResponse(statusCode: 204, statusText: "No Content", contentType: "image/jpeg", body: Data())
        }
        guard let frame = snapshot.frame else {
            return CompanionHTTPResponse.text("No frame available", statusCode: 404, statusText: "Not Found")
        }
        return CompanionHTTPResponse(
            statusCode: 200,
            statusText: "OK",
            contentType: "image/jpeg",
            body: frame.jpegData,
            extraHeaders: [
                "X-Frame-Hash": frame.frameHash,
                "X-Frame-Width": "\(frame.width)",
                "X-Frame-Height": "\(frame.height)"
            ]
        )
    }

    private func handleClick(pinID: UUID, body: Data) async -> CompanionHTTPResponse {
        guard allowControl else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "当前为只读观看模式"), statusCode: 403)
        }
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }),
              let req = try? JSONDecoder().decode(CompanionClickRequest.self, from: body)
        else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "无效点击请求"), statusCode: 400)
        }

        let spec = session.controller.currentSpec()
        let pid = resolveTargetPID(for: session, spec: spec)
        let fallbackFrame = session.controller.currentSourceFrameCG() ?? CGRect(origin: .zero, size: spec.sourceSizePoints)

        let outcome = await quickActController.forwardRemoteClick(
            nx: req.nx,
            ny: req.ny,
            clickCount: req.clickCount ?? 1,
            isRightClick: req.rightClick ?? false,
            allowPullFromOtherSpace: true,
            spec: spec,
            targetPID: pid,
            fallbackSourceFrameCG: fallbackFrame
        )

        let resp = mapPointerOutcome(outcome)
        lastActionToast = "\(spec.appName): \(resp.message)"
        return CompanionHTTPResponse.json(resp)
    }

    private func handleDrag(pinID: UUID, body: Data) async -> CompanionHTTPResponse {
        guard allowControl else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "当前为只读观看模式"), statusCode: 403)
        }
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }),
              let req = try? JSONDecoder().decode(CompanionDragRequest.self, from: body)
        else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "无效拖拽请求"), statusCode: 400)
        }

        let spec = session.controller.currentSpec()
        let pid = resolveTargetPID(for: session, spec: spec)
        let fallbackFrame = session.controller.currentSourceFrameCG() ?? CGRect(origin: .zero, size: spec.sourceSizePoints)

        let outcome = await quickActController.forwardRemoteDrag(
            fromNx: req.fromNx,
            fromNy: req.fromNy,
            toNx: req.toNx,
            toNy: req.toNy,
            allowPullFromOtherSpace: true,
            spec: spec,
            targetPID: pid,
            fallbackSourceFrameCG: fallbackFrame
        )

        let resp = mapPointerOutcome(outcome)
        lastActionToast = "\(spec.appName): \(resp.message)"
        return CompanionHTTPResponse.json(resp)
    }

    private func handleScroll(pinID: UUID, body: Data) -> CompanionHTTPResponse {
        guard allowControl else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "当前为只读观看模式"), statusCode: 403)
        }
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }),
              let req = try? JSONDecoder().decode(CompanionScrollRequest.self, from: body)
        else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "无效滚动请求"), statusCode: 400)
        }

        let spec = session.controller.currentSpec()
        let pid = resolveTargetPID(for: session, spec: spec)
        let fallbackFrame = session.controller.currentSourceFrameCG() ?? CGRect(origin: .zero, size: spec.sourceSizePoints)

        let outcome = quickActController.forwardRemoteScroll(
            nx: req.nx,
            ny: req.ny,
            deltaX: req.deltaX,
            deltaY: req.deltaY,
            spec: spec,
            targetPID: pid,
            fallbackSourceFrameCG: fallbackFrame
        )
        return CompanionHTTPResponse.json(mapPointerOutcome(outcome))
    }

    private func handleAction(pinID: UUID, body: Data) async -> CompanionHTTPResponse {
        guard allowControl else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "当前为只读观看模式"), statusCode: 403)
        }
        guard let appState,
              let session = appState.companionSessions.first(where: { $0.id == pinID }),
              let req = try? JSONDecoder().decode(CompanionActionRequest.self, from: body)
        else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "无效操作请求"), statusCode: 400)
        }

        let spec = session.controller.currentSpec()
        let pid = resolveTargetPID(for: session, spec: spec)
        let sourceFrame = session.controller.currentSourceFrameCG()
        let appKey = AppContextClassifier.normalizedAppKey(for: spec)
        let appProfile = appState.persisted.perAppProfiles[appKey]
        let ocrContext = session.latestOCRSnippet.isEmpty
            ? (session.latestAlert?.ocrExcerpt ?? "")
            : session.latestOCRSnippet

        switch req.kind {
        case .specialKey:
            guard let key = RemoteSpecialKey(rawValue: req.payload) else {
                return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "未知按键"), statusCode: 400)
            }
            let result = await quickActController.deliverRemoteSpecialKey(key, spec: spec, targetPID: pid)
            let mapped = mapDeliveryResult(result, commandText: req.payload, pinID: pinID)
            lastActionToast = "\(spec.appName): \(mapped.message)"
            return CompanionHTTPResponse.json(mapped)

        case .quickCommand, .sendText, .browserRefresh:
            let command: QuickActCommand
            let commandSummary: String
            switch req.kind {
            case .browserRefresh:
                command = .browserRefresh
                commandSummary = "browserRefresh"
            case .quickCommand:
                switch req.payload {
                case "approveYes":
                    command = .approveYes
                    commandSummary = "y"
                case "rejectNo":
                    command = .rejectNo
                    commandSummary = "n"
                case "interruptCtrlC":
                    command = .interruptCtrlC
                    commandSummary = "^C"
                default:
                    return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "未知快捷命令"), statusCode: 400)
                }
            case .sendText:
                command = .sendText(req.payload, pressReturn: req.pressReturn ?? true)
                commandSummary = req.payload
            case .specialKey:
                return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "无效分支"), statusCode: 400)
            }

            let now = ProcessInfo.processInfo.systemUptime
            var bypassSafety = false
            if let challengeID = req.challengeId, !challengeID.isEmpty {
                guard challengeStore.consume(challengeID: challengeID, pinID: pinID, commandText: commandSummary, now: now) else {
                    return CompanionHTTPResponse.json(
                        CompanionActionResponse(ok: false, message: "高危确认令牌已过期或无效，请重新触发"),
                        statusCode: 403
                    )
                }
                bypassSafety = true
            }

            let result = await quickActController.deliver(
                command: command,
                spec: spec,
                targetPID: pid,
                visibleOCRContext: ocrContext,
                bypassSafetyCheck: bypassSafety,
                appProfile: appProfile,
                sourceFrameCG: sourceFrame
            )

            if case .delivered(_, let msg) = result {
                session.panel.showInCanvasDoneToast(msg)
                if session.latestAlert != nil || appState.edgeDockQueue.activePoppedAlertPinID == pinID {
                    appState.acknowledgeAlert(for: pinID, reDockCurrent: appState.edgeDockQueue.activePoppedAlertPinID == pinID)
                }
            }

            let mapped = mapDeliveryResult(result, commandText: commandSummary, pinID: pinID)
            lastActionToast = "\(spec.appName): \(mapped.message)"
            return CompanionHTTPResponse.json(mapped)
        }
    }

    private func handleReflow(pinID: UUID, body: Data) -> CompanionHTTPResponse {
        guard allowControl else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "当前为只读观看模式"), statusCode: 403)
        }
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }),
              let req = try? JSONDecoder().decode(CompanionReflowRequest.self, from: body)
        else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "无效重排请求"), statusCode: 400)
        }

        let spec = session.controller.currentSpec()
        guard spec.kind == .window else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "仅独立应用窗口支持竖屏适配"))
        }
        guard let pid = resolveTargetPID(for: session, spec: spec) else {
            return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "未找到目标应用进程"))
        }

        if req.enabled {
            if savedOriginalFrames[pinID] == nil {
                if let current = windowMover.readWindowFrameCG(pid: pid, matchingTitle: spec.windowTitle) {
                    savedOriginalFrames[pinID] = current
                } else if let fallback = session.controller.currentSourceFrameCG() {
                    savedOriginalFrames[pinID] = fallback
                }
            }
            let baseOrigin = savedOriginalFrames[pinID]?.origin ?? CGPoint(x: 120, y: 80)
            let desired = CGRect(
                x: baseOrigin.x,
                y: baseOrigin.y,
                width: CGFloat(req.targetWidth ?? 430.0),
                height: CGFloat(req.targetHeight ?? 820.0)
            )
            guard let actual = windowMover.setWindowFrameCG(desired, pid: pid, matchingTitle: spec.windowTitle) else {
                return CompanionHTTPResponse.json(CompanionActionResponse(ok: false, message: "请在系统设置开启「辅助功能」权限以重排窗口"))
            }
            lastActionToast = "\(spec.appName): 已临时适配为 \(Int(actual.width))×\(Int(actual.height))"
            return CompanionHTTPResponse.json(
                CompanionActionResponse(
                    ok: true,
                    message: "已临时重排为 \(Int(actual.width))×\(Int(actual.height))（退出自动还原）",
                    actualWidth: Double(actual.width),
                    actualHeight: Double(actual.height)
                )
            )
        } else {
            guard let original = savedOriginalFrames.removeValue(forKey: pinID) else {
                return CompanionHTTPResponse.json(CompanionActionResponse(ok: true, message: "窗口已是原始尺寸"))
            }
            let restored = windowMover.setWindowFrameCG(original, pid: pid, matchingTitle: spec.windowTitle) ?? original
            lastActionToast = "\(spec.appName): 已恢复原窗尺寸"
            return CompanionHTTPResponse.json(
                CompanionActionResponse(
                    ok: true,
                    message: "已恢复原窗尺寸",
                    actualWidth: Double(restored.width),
                    actualHeight: Double(restored.height)
                )
            )
        }
    }

    // MARK: - v1.0 Deep-Link Claim & WebSocket Real-Time Session

    private func handleClaimExchange(body: Data) -> CompanionHTTPResponse {
        guard let req = try? JSONDecoder().decode(CompanionClaimRequest.self, from: body) else {
            return CompanionHTTPResponse.json(
                CompanionClaimResponse(ok: false, message: "无效直连兑换请求"),
                statusCode: 400
            )
        }
        let expectedPinID = req.pinId.flatMap(UUID.init(uuidString:))
        guard let claimedPinID = claimStore.consume(
            code: req.claim,
            expectedPinID: expectedPinID,
            now: ProcessInfo.processInfo.systemUptime
        ) else {
            return CompanionHTTPResponse.json(
                CompanionClaimResponse(ok: false, message: "直连码已失效或过期，请在电脑前重新扫码"),
                statusCode: 401
            )
        }
        lastActionToast = "手机已通过提醒直连码配对"
        return CompanionHTTPResponse.json(
            CompanionClaimResponse(
                ok: true,
                token: sessionToken,
                pinId: claimedPinID.uuidString,
                message: "直连验证成功"
            )
        )
    }

    private func handleWebSocketUpgrade(
        _ request: CompanionHTTPRequest,
        connection: CompanionWebSocketConnection
    ) -> CompanionHTTPResponse? {
        guard !accessPaused, isRunning else { return .text("Unavailable", statusCode: 503) }
        guard isAllowedHostHeader(request.headers["host"]) else {
            return CompanionHTTPResponse.text("Forbidden Host", statusCode: 403, statusText: "Forbidden")
        }
        let queryToken = request.query["token"] ?? request.headers["x-dingpin-token"] ?? ""
        let tokenOK = CompanionSecurityToken.constantTimeEqual(queryToken, sessionToken)
        if !tokenOK {
            return CompanionHTTPResponse.text("Unauthorized", statusCode: 401, statusText: "Unauthorized")
        }

        stageGraceTask?.cancel()
        stageGraceTask = nil
        wsClients[connection.id] = ActiveWSClient(connection: connection)
        webActivity.removeValue(forKey: connection.remoteIP)
        refreshAccessNotice()
        ensureWSHeartbeatRunning()

        connection.configureHandlers(
            onText: { [weak self] text in
                Task { @MainActor [weak self] in
                    await self?.handleWebSocketText(text, from: connection.id)
                }
            },
            onClose: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleWebSocketClosed(connectionID: connection.id)
                }
            }
        )
        return nil
    }

    private func handleWebSocketClosed(connectionID: UUID) {
        server.unregisterWebSocket(id: connectionID)
        wsClients.removeValue(forKey: connectionID)
        if wsClients.isEmpty {
            wsHeartbeatTask?.cancel()
            wsHeartbeatTask = nil
            updateFrameObserverBinding()
            if !(remoteTLSServer?.hasControlClient() ?? false) {
                quickActController.endRemoteTakeoverSession(restoreCursor: true)
                scheduleStageGraceCleanup()
            }
        } else {
            updateFrameObserverBinding()
        }
    }

    private func scheduleStageGraceCleanup() {
        stageGraceTask?.cancel()
        stageGraceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self,
                  !Task.isCancelled,
                  self.wsClients.isEmpty,
                  !(self.remoteTLSServer?.hasControlClient() ?? false),
                  !self.openuuClientConnected
            else { return }
            self.unbindAllRemoteVideoHandlers()
            self.activeRemotePinID = nil
            if self.privacyCurtainManager.isActive {
                self.privacyCurtainManager.disable(reason: .disconnectTimeout)
                self.isPrivacyCurtainActive = self.privacyCurtainManager.isActive
            }
            if let appState = self.appState {
                for session in appState.sessions {
                    session.controller.setStageDisplayOverride(displayID: nil, includeOnlyPID: nil)
                }
            }
            await self.stageManager.leaveAllStages(windowMover: self.windowMover)
            self.restoreAllReflowedWindows()
        }
    }

    private func handleWebSocketText(_ rawText: String, from clientID: UUID) async {
        guard let data = rawText.data(using: .utf8),
              let msg = try? JSONDecoder().decode(CompanionWSClientMessage.self, from: data),
              wsClients[clientID] != nil
        else {
            return
        }

        stageGraceTask?.cancel()
        stageGraceTask = nil
        lastClientActivityAt = Date()

        switch msg.type {
        case "subscribe":
            guard let rawPin = msg.pinId, let pinID = UUID(uuidString: rawPin),
                  appState?.companionSessions.contains(where: { $0.id == pinID }) == true else {
                wsClients[clientID]?.subscribedPinID = nil
                updateFrameObserverBinding()
                return
            }
            let prevPinID = wsClients[clientID]?.subscribedPinID
            if let prevPinID, prevPinID != pinID {
                await teardownStageIfActive(for: prevPinID)
            }
            let clampedW = CGFloat(min(max(msg.maxWidth ?? 900.0, 240.0), 1400.0))
            let rawQ = msg.quality ?? 0.68
            let clampedQ = CGFloat(min(max(rawQ > 1.0 ? rawQ / 100.0 : rawQ, 0.25), 0.90))
            wsClients[clientID]?.subscribedPinID = pinID
            wsClients[clientID]?.maxWidth = clampedW
            wsClients[clientID]?.quality = clampedQ
            wsClients[clientID]?.lastFrameHash = ""
            quickActController.beginRemoteTakeoverSession(pinID: pinID)
            updateFrameObserverBinding()
            pushFramesForSubscribers(of: pinID, force: true)
            let isStaged = stageManager.isStaged(pinID: pinID)
            sendWSMessage(
                CompanionWSServerMessage(
                    type: "stageStatus",
                    ok: true,
                    pinId: pinID.uuidString,
                    stageActive: isStaged || savedOriginalFrames[pinID] != nil,
                    stageMode: isStaged ? (stageManager.currentOrientation(for: pinID) ?? "portrait") : (savedOriginalFrames[pinID] != nil ? "inplace" : "off"),
                    stageSupported: stageManager.isVirtualDisplaySupported
                ),
                to: clientID
            )

        case "pointerMove":
            guard allowControl,
                  let (session, spec, pid, fallback, stageID) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            _ = session
            _ = quickActController.handleRemotePointerMove(
                nx: msg.nx,
                ny: msg.ny,
                dx: msg.dx,
                dy: msg.dy,
                isRelative: msg.relative ?? false,
                spec: spec,
                targetPID: pid,
                fallbackSourceFrameCG: fallback,
                stageDisplayID: stageID
            )

        case "pointerDown":
            guard allowControl,
                  let (_, spec, pid, fallback, stageID) = resolveWSContext(msg: msg, clientID: clientID)
            else {
                if !allowControl {
                    sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: "当前为只读观看模式"), to: clientID)
                }
                return
            }
            let outcome = await quickActController.handleRemotePointerDown(
                nx: msg.nx,
                ny: msg.ny,
                button: msg.button ?? .left,
                clickCount: msg.clickCount ?? 1,
                modifiers: msg.modifiers,
                spec: spec,
                targetPID: pid,
                fallbackSourceFrameCG: fallback,
                stageDisplayID: stageID
            )
            notifyIfPointerRejected(outcome, to: clientID)

        case "pointerDrag":
            guard allowControl,
                  let (_, spec, pid, fallback, stageID) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            _ = quickActController.handleRemotePointerDrag(
                nx: msg.nx,
                ny: msg.ny,
                dx: msg.dx,
                dy: msg.dy,
                isRelative: msg.relative ?? false,
                button: msg.button ?? .left,
                modifiers: msg.modifiers,
                spec: spec,
                targetPID: pid,
                fallbackSourceFrameCG: fallback,
                stageDisplayID: stageID
            )

        case "pointerUp":
            guard allowControl,
                  let (session, spec, pid, fallback, stageID) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            let outcome = quickActController.handleRemotePointerUp(
                nx: msg.nx,
                ny: msg.ny,
                button: msg.button ?? .left,
                modifiers: msg.modifiers,
                spec: spec,
                targetPID: pid,
                fallbackSourceFrameCG: fallback,
                stageDisplayID: stageID
            )
            notifyIfPointerRejected(outcome, to: clientID)

            if spec.kind != .display && spec.kind != .pinnedDesktop, let pid {
                let targetPinID = session.id
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let drift = await self.quickActController.detectFocusDrift(expectedPID: pid, spec: spec) {
                        self.sendWSMessage(
                            CompanionWSServerMessage(
                                type: "focusDrift",
                                ok: true,
                                message: "操作切到了「\(drift.appName)」",
                                pinId: targetPinID.uuidString,
                                driftedAppName: drift.appName,
                                driftedBundleId: drift.bundleID
                            ),
                            to: clientID
                        )
                    }
                }
            }

        case "scroll":
            guard allowControl,
                  let (_, spec, pid, fallback, stageID) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            _ = quickActController.handleRemoteContinuousScroll(
                nx: msg.nx,
                ny: msg.ny,
                deltaX: msg.deltaX ?? 0,
                deltaY: msg.deltaY ?? 0,
                isPinchZoom: msg.isPinchZoom ?? false,
                spec: spec,
                targetPID: pid,
                fallbackSourceFrameCG: fallback,
                stageDisplayID: stageID
            )

        case "keyEvent":
            guard allowControl else {
                sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: "当前为只读观看模式"), to: clientID)
                return
            }
            guard let keyCode = msg.keyCode,
                  let (_, spec, pid, _, _) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            let res = await quickActController.handleRemoteKeyEvent(
                keyCode: keyCode,
                isDown: msg.isDown ?? true,
                modifiers: msg.modifiers,
                spec: spec,
                targetPID: pid
            )
            if !res.ok {
                sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: res.message), to: clientID)
            }

        case "textCommit":
            guard allowControl else {
                sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: "当前为只读观看模式"), to: clientID)
                return
            }
            guard let text = msg.text,
                  let (_, spec, pid, _, _) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            let pressReturn = (msg.submitMode ?? "none") == "return"
            let res = await quickActController.commitRemoteText(text, pressReturn: pressReturn, spec: spec, targetPID: pid)
            switch res {
            case .delivered(_, let m):
                sendWSMessage(CompanionWSServerMessage(type: "toast", ok: true, message: m), to: clientID)
            case .failed(let m), .needsAccessibilityPermission(let m):
                sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: m), to: clientID)
            case .blockedHighRisk(let safety, _):
                sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: safety.reasonSummary), to: clientID)
            }

        case "stageMode":
            guard allowControl,
                  let (session, spec, pid, fallback, _) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            let pinID = session.id
            guard spec.kind == .window else {
                sendWSMessage(
                    CompanionWSServerMessage(
                        type: "stageStatus",
                        ok: false,
                        message: "整屏或区域源无需切换舞台",
                        pinId: pinID.uuidString,
                        stageActive: false,
                        stageMode: "off",
                        stageSupported: stageManager.isVirtualDisplaySupported
                    ),
                    to: clientID
                )
                return
            }

            let enable = msg.stageEnabled ?? true
            let orientation = msg.stageOrientation ?? "portrait"
            if enable {
                guard let pid else {
                    sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: "未找到目标应用进程"), to: clientID)
                    return
                }
                let enterRes = await stageManager.enterStage(
                    pinID: pinID,
                    pid: pid,
                    windowTitle: spec.windowTitle,
                    orientation: orientation,
                    viewportWidth: msg.viewportWidth,
                    viewportHeight: msg.viewportHeight,
                    fallbackOriginalFrameCG: fallback,
                    windowMover: windowMover
                )
                if !enterRes.usedFallbackInPlace, let dispID = enterRes.displayID {
                    savedOriginalFrames.removeValue(forKey: pinID)
                    session.controller.setStageDisplayOverride(displayID: dispID, includeOnlyPID: pid)
                    invalidateFrameCache(for: pinID)
                    pushFramesForSubscribers(of: pinID, force: true)
                    sendWSMessage(
                        CompanionWSServerMessage(
                            type: "stageStatus",
                            ok: true,
                            message: enterRes.message,
                            pinId: pinID.uuidString,
                            stageActive: true,
                            stageMode: enterRes.modeLabel,
                            actualWidth: enterRes.actualFrame.map { Double($0.width) },
                            actualHeight: enterRes.actualFrame.map { Double($0.height) },
                            stageSupported: true
                        ),
                        to: clientID
                    )
                } else {
                    let reflowPayload = CompanionReflowRequest(
                        enabled: true,
                        targetWidth: msg.viewportWidth ?? 430,
                        targetHeight: msg.viewportHeight ?? 820
                    )
                    let reqData = (try? JSONEncoder().encode(reflowPayload)) ?? Data()
                    _ = handleReflow(pinID: pinID, body: reqData)
                    invalidateFrameCache(for: pinID)
                    pushFramesForSubscribers(of: pinID, force: true)
                    sendWSMessage(
                        CompanionWSServerMessage(
                            type: "stageStatus",
                            ok: true,
                            message: enterRes.message,
                            pinId: pinID.uuidString,
                            stageActive: savedOriginalFrames[pinID] != nil,
                            stageMode: "inplace",
                            stageSupported: stageManager.isVirtualDisplaySupported
                        ),
                        to: clientID
                    )
                }
            } else {
                await teardownStageIfActive(for: pinID)
                if savedOriginalFrames[pinID] != nil {
                    let offPayload = (try? JSONEncoder().encode(CompanionReflowRequest(enabled: false))) ?? Data()
                    _ = handleReflow(pinID: pinID, body: offPayload)
                }
                invalidateFrameCache(for: pinID)
                pushFramesForSubscribers(of: pinID, force: true)
                sendWSMessage(
                    CompanionWSServerMessage(
                        type: "stageStatus",
                        ok: true,
                        message: "已还原窗口原始位置与尺寸",
                        pinId: pinID.uuidString,
                        stageActive: false,
                        stageMode: "off",
                        stageSupported: stageManager.isVirtualDisplaySupported
                    ),
                    to: clientID
                )
            }

        case "returnToTargetApp":
            guard allowControl,
                  let (_, spec, pid, _, _) = resolveWSContext(msg: msg, clientID: clientID)
            else { return }
            let ok = quickActController.returnFocusToTargetApp(spec: spec, targetPID: pid)
            sendWSMessage(
                CompanionWSServerMessage(type: "toast", ok: ok, message: ok ? "已切回 \(spec.appName)" : "切回原应用失败"),
                to: clientID
            )

        default:
            break
        }
    }

    private func teardownStageIfActive(for pinID: UUID) async {
        if let session = appState?.companionSessions.first(where: { $0.id == pinID }) {
            session.controller.setStageDisplayOverride(displayID: nil, includeOnlyPID: nil)
        }
        await stageManager.leaveStage(pinID: pinID, windowMover: windowMover)
        privacyCurtainManager.updateExcludedVirtualDisplay(stageManager.activeDisplayID)
    }

    private func resolveWSContext(
        msg: CompanionWSClientMessage,
        clientID: UUID
    ) -> (session: PinSession, spec: PinSourceSpec, pid: Int32?, fallbackFrame: CGRect, stageDisplayID: CGDirectDisplayID?)? {
        let pinID: UUID?
        if let raw = msg.pinId, let parsed = UUID(uuidString: raw) {
            pinID = parsed
        } else {
            pinID = wsClients[clientID]?.subscribedPinID
        }
        guard let targetID = pinID,
              let session = appState?.companionSessions.first(where: { $0.id == targetID })
        else {
            return nil
        }
        let spec = session.controller.currentSpec()
        let pid = resolveTargetPID(for: session, spec: spec)
        let fallback = session.controller.currentSourceFrameCG() ?? CGRect(origin: .zero, size: spec.sourceSizePoints)
        let stageID = stageManager.stageDisplayID(for: targetID)
        return (session, spec, pid, fallback, stageID)
    }

    private func notifyIfPointerRejected(_ outcome: RemotePointerOutcome, to clientID: UUID) {
        switch outcome {
        case .delivered:
            break
        default:
            let mapped = mapPointerOutcome(outcome)
            sendWSMessage(CompanionWSServerMessage(type: "toast", ok: false, message: mapped.message), to: clientID)
        }
    }

    private func sendWSMessage(_ msg: CompanionWSServerMessage, to clientID: UUID) {
        guard let client = wsClients[clientID],
              let data = try? JSONEncoder().encode(msg),
              let text = String(data: data, encoding: .utf8)
        else {
            return
        }
        client.connection.sendText(text)
    }

    private func invalidateFrameCache(for pinID: UUID) {
        for key in wsClients.keys where wsClients[key]?.subscribedPinID == pinID {
            wsClients[key]?.lastFrameHash = ""
        }
    }

    private func updateFrameObserverBinding() {
        refreshAccessNotice()
        let activeTarget = wsClients.values.compactMap(\.subscribedPinID).first
        guard activeTarget != observedPinID else { return }

        if let prevID = observedPinID,
           let prevSession = appState?.companionSessions.first(where: { $0.id == prevID }) {
            prevSession.controller.setCompanionFrameObserver(nil)
        }
        observedPinID = activeTarget

        if let nextID = activeTarget,
           let nextSession = appState?.companionSessions.first(where: { $0.id == nextID }) {
            nextSession.controller.setCompanionFrameObserver { [weak self] in
                Task { @MainActor [weak self] in
                    self?.pushFramesForSubscribers(of: nextID, force: false)
                }
            }
        }
    }

    private func ensureWSHeartbeatRunning() {
        guard wsHeartbeatTask == nil else { return }
        wsHeartbeatTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.wsClients.isEmpty {
                let subscribedPins = Set(self.wsClients.values.compactMap(\.subscribedPinID))
                for pinID in subscribedPins {
                    self.pushFramesForSubscribers(of: pinID, force: false)
                }
                try? await Task.sleep(for: .milliseconds(240))
            }
            self?.wsHeartbeatTask = nil
        }
    }

    private func pushFramesForSubscribers(of pinID: UUID, force: Bool) {
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }) else { return }
        let now = ProcessInfo.processInfo.systemUptime

        for clientID in Array(wsClients.keys) {
            guard var client = wsClients[clientID],
                  client.subscribedPinID == pinID,
                  !client.isEncodingFrame
            else {
                continue
            }
            if !force && (now - client.lastPushedAt) < 0.032 {
                continue
            }

            client.isEncodingFrame = true
            wsClients[clientID] = client

            let maxWidth = client.maxWidth
            let quality = client.quality
            let sinceHash = force ? nil : (client.lastFrameHash.isEmpty ? nil : client.lastFrameHash)
            let controller = session.controller
            let connection = client.connection

            Task.detached(priority: .userInitiated) { [weak self] in
                let snapshot = controller.snapshotJPEGFrame(
                    maxWidth: maxWidth,
                    quality: quality,
                    skipIfMatchingHash: sinceHash
                )
                await MainActor.run { [weak self] in
                    guard let self, var currentClient = self.wsClients[clientID] else { return }
                    currentClient.isEncodingFrame = false
                    if let frame = snapshot.frame {
                        currentClient.frameSeq &+= 1
                        currentClient.lastFrameHash = frame.frameHash
                        currentClient.lastPushedAt = ProcessInfo.processInfo.systemUptime
                        self.wsClients[clientID] = currentClient

                        let header = CompanionWSFrameHeader(
                            pinId: pinID.uuidString,
                            width: frame.width,
                            height: frame.height,
                            hash: frame.frameHash,
                            seq: currentClient.frameSeq
                        )
                        if let packet = CompanionWSBinaryFrame.encode(header: header, jpegData: frame.jpegData) {
                            _ = connection.trySendBinaryIfIdle(packet)
                        }
                    } else {
                        self.wsClients[clientID] = currentClient
                    }
                }
            }
        }
    }

    private func resolveTargetPID(for session: PinSession, spec: PinSourceSpec) -> Int32? {
        if let pid = session.controller.currentTargetPID(), NSRunningApplication(processIdentifier: pid) != nil {
            return pid
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: spec.bundleID).first?.processIdentifier
    }

    private func mapPointerOutcome(_ outcome: RemotePointerOutcome) -> CompanionActionResponse {
        switch outcome {
        case .delivered(let msg):
            return CompanionActionResponse(ok: true, message: msg)
        case .needsAccessibility:
            return CompanionActionResponse(ok: false, message: "Mac 缺少辅助功能权限")
        case .sourceOnOtherSpace:
            return CompanionActionResponse(ok: false, message: "窗口在其它桌面空间")
        case .sourceMinimized:
            return CompanionActionResponse(ok: false, message: "窗口已最小化")
        case .sourceUnavailable:
            return CompanionActionResponse(ok: false, message: "未找到目标窗口")
        case .outOfWindowFence:
            return CompanionActionResponse(ok: false, message: "点击超出窗口围栏范围")
        case .blockedByCoveringWindow:
            return CompanionActionResponse(ok: false, message: "目标位置被弹窗遮挡，已拦截")
        }
    }

    private func mapDeliveryResult(
        _ result: QuickActDeliveryResult,
        commandText: String,
        pinID: UUID
    ) -> CompanionActionResponse {
        switch result {
        case .delivered(_, let message):
            return CompanionActionResponse(ok: true, message: message)
        case .blockedHighRisk(let safety, _):
            let challenge = challengeStore.issue(
                pinID: pinID,
                commandText: commandText,
                reasonSummary: safety.reasonSummary,
                now: ProcessInfo.processInfo.systemUptime
            )
            return CompanionActionResponse(
                ok: false,
                message: safety.reasonSummary,
                blockedHighRisk: true,
                challengeId: challenge.challengeID,
                matchedRules: safety.matchedRules
            )
        case .needsAccessibilityPermission(let summary):
            return CompanionActionResponse(ok: false, message: summary)
        case .failed(let message):
            return CompanionActionResponse(ok: false, message: message)
        }
    }

    // MARK: - Phase 1 Native Dual-Socket TLS 1.3 + VideoToolbox H.264 Host

    private func startRemoteTLSStreamingHost() async {
        do {
            let tlsIdentity: RemoteTLSIdentity
            if let existing = remoteTLSIdentity {
                tlsIdentity = existing
            } else {
                let loaded = try RemoteTLSIdentity.loadOrCreate()
                remoteTLSIdentity = loaded
                tlsIdentity = loaded
            }

            let encoder = VideoToolboxH264Encoder(targetBitrateBps: 3_500_000, targetFPS: 60)
            let tlsSrv = RemoteTLSServer(identity: tlsIdentity, initialToken: sessionToken, advertiseBonjour: true)

            encoder.setEncodedPacketHandler { [weak tlsSrv, weak encoder, mediaState = remoteMediaState] isKeyframe, ptsUs, frameData, configData in
                guard let tlsSrv else { return }
                let info = mediaState.nextPacketInfo(hasConfig: configData != nil)
                if let cfgSeq = info.configSeq, let cfgData = configData, !cfgData.isEmpty {
                    _ = tlsSrv.sendMediaFrame(
                        type: .spsPps,
                        flags: info.flags,
                        seq: cfgSeq,
                        ptsUs: ptsUs,
                        payload: cfgData
                    )
                }
                let frameType: RemoteMediaFrameType = isKeyframe ? .idrKeyframe : .pFrame
                var frameFlags = info.flags
                if isKeyframe {
                    frameFlags.insert(.keyframe)
                }
                let sent = tlsSrv.sendMediaFrame(
                    type: frameType,
                    flags: frameFlags,
                    seq: info.frameSeq,
                    ptsUs: ptsUs,
                    payload: frameData
                )
                if !sent && !isKeyframe {
                    encoder?.forceNextKeyframe()
                }
            }

            tlsSrv.setAllowsTailscale(allowTailscale)
            tlsSrv.onClientActivity = { [weak self] remoteIP in
                Task { @MainActor [weak self] in
                    self?.lastClientIP = remoteIP
                    self?.lastClientActivityAt = Date()
                }
            }

            tlsSrv.onControlConnected = { [weak self, weak tlsSrv] hello, ip in
                Task { @MainActor [weak self, weak tlsSrv] in
                    guard let self, let tlsSrv, self.remoteTLSServer === tlsSrv, !self.accessPaused else { return }
                    self.tlsDevice = (RemoteAccess.deviceName(hello.deviceName ?? ip), ip)
                    self.refreshAccessNotice()
                    await self.handleRemoteControlHelloConnected(hello)
                }
            }

            tlsSrv.onMediaConnected = { [weak self, weak tlsSrv] hello, ip in
                Task { @MainActor [weak self, weak tlsSrv] in
                    guard let self, let tlsSrv, self.remoteTLSServer === tlsSrv, !self.accessPaused else { return }
                    self.mediaDevice = (RemoteAccess.deviceName(hello.deviceName ?? ip), ip)
                    self.refreshAccessNotice()
                    self.handleRemoteMediaConnected(hello)
                }
            }

            tlsSrv.onMediaDisconnected = { [weak self, weak tlsSrv] in
                Task { @MainActor [weak self, weak tlsSrv] in
                    guard let self, let tlsSrv, self.remoteTLSServer === tlsSrv, !tlsSrv.hasMediaClient() else { return }
                    self.mediaDevice = nil
                    self.refreshAccessNotice()
                }
            }

            tlsSrv.onControlMessage = { [weak self, weak tlsSrv] msg in
                guard let tlsSrv else { return }
                await self?.receiveRemoteControlMessage(msg, from: tlsSrv)
            }

            tlsSrv.onControlDisconnected = { [weak self, weak tlsSrv] in
                Task { @MainActor [weak self, weak tlsSrv] in
                    guard let self, let tlsSrv, self.remoteTLSServer === tlsSrv, !tlsSrv.hasControlClient() else { return }
                    self.tlsDevice = nil
                    self.handleRemoteControlDisconnected()
                }
            }

            let boundTLSPort = try await tlsSrv.start()
            videoEncoder?.invalidate()
            videoEncoder = encoder
            remoteTLSServer = tlsSrv
            tlsPort = boundTLSPort
            tlsFingerprintSHA256 = tlsIdentity.fingerprintSHA256Hex
        } catch {
            DiagnosticLogger.app.warning("RemoteTLSServer startup failed (Web fallback remains active): \(error.localizedDescription)")
            tlsPort = 0
        }
    }

    private func receiveRemoteControlMessage(_ msg: RemoteControlClientMessage, from server: RemoteTLSServer) async {
        guard !accessPaused, remoteTLSServer === server, server.hasControlClient() else { return }
        stageGraceTask?.cancel()
        stageGraceTask = nil
        lastClientActivityAt = Date()
        await handleRemoteControlMessage(msg)
    }

    private func handleRemoteControlHelloConnected(_ hello: RemoteConnectionHello) async {
        stageGraceTask?.cancel()
        stageGraceTask = nil
        lastClientActivityAt = Date()

        let requestedPinID = hello.pinId.flatMap(UUID.init(uuidString:)) ?? activeRemotePinID ?? appState?.companionSessions.first?.id
        if let requestedPinID, let session = appState?.companionSessions.first(where: { $0.id == requestedPinID }) {
            bindRemoteVideoStream(to: session)
            quickActController.beginRemoteTakeoverSession(pinID: session.id)
        }

        remoteTLSServer?.sendControlMessage(
            RemoteControlServerMessage(
                type: "helloAck",
                ok: true,
                message: "已连接 Tally Host",
                sessionId: UUID().uuidString,
                protocolVersion: 2,
                allowControl: allowControl,
                serverCapabilities: ["h264", "dualTls13", "stageVirtualDisplay", "ghostStage", "macPrivacyCurtain", "watchMonitorWall", "watchAlertPush", "listenSync", "runningApps", "clipboardSync"],
                apkDownloadUrl: apkDownloadURLString,
                pins: buildPinSummaries(),
                activePinId: activeRemotePinID?.uuidString
            )
        )

        if privacyCurtainManager.isActive {
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(
                    type: "privacyState",
                    ok: true,
                    message: "Mac 纯黑防窥运行中",
                    privacyEnabled: true,
                    lockOnExit: privacyCurtainManager.lockOnDisconnect
                )
            )
        }

        if let activePinID = activeRemotePinID,
           let session = appState?.companionSessions.first(where: { $0.id == activePinID }) {
            sendActivePinChanged(session: session)
        }

        ensureMonitorSyncRunning()
        pushMonitorThumbnails(force: true)
        pushListenState(force: true)
        Task { @MainActor [weak self] in
            await self?.pushRunningAppsList()
        }
    }

    private func handleRemoteMediaConnected(_ hello: RemoteConnectionHello) {
        if let pinStr = hello.pinId, let requestedID = UUID(uuidString: pinStr),
           let session = appState?.companionSessions.first(where: { $0.id == requestedID }) {
            bindRemoteVideoStream(to: session)
        } else if let activePinID = activeRemotePinID,
                  let session = appState?.companionSessions.first(where: { $0.id == activePinID }) {
            bindRemoteVideoStream(to: session)
        }
        videoEncoder?.forceNextKeyframe()
    }

    private func handleRemoteControlDisconnected() {
        if !openuuClientConnected { stopMonitorSync() }
        unbindAllRemoteVideoHandlers()
        activeRemotePinID = nil
        if wsClients.isEmpty {
            quickActController.endRemoteTakeoverSession(restoreCursor: true)
            scheduleStageGraceCleanup()
        }
    }

    private func unbindAllRemoteVideoHandlers() {
        guard let appState else { return }
        for session in appState.sessions {
            session.controller.setVideoFrameHandler(nil)
        }
    }

    private func bindRemoteVideoStream(to session: PinSession) {
        unbindAllRemoteVideoHandlers()
        activeRemotePinID = session.id
        let isPortrait = (stageManager.currentOrientation(for: session.id) == "portrait")
        remoteMediaState.resetForNewPin(isPortraitStage: isPortrait)

        let encoder = videoEncoder
        session.controller.setVideoFrameHandler { wrapped, pts in
            encoder?.encode(pixelBuffer: wrapped.buffer, presentationTimeStamp: pts)
        }
        encoder?.forceNextKeyframe()
    }

    private func sendActivePinChanged(session: PinSession) {
        let spec = session.controller.currentSpec()
        let appKey = AppContextClassifier.normalizedAppKey(for: spec)
        let profileConfig = appState?.persisted.perAppProfiles[appKey]
        let recommendation = AppMobileAdaptationEngine.recommend(
            bundleID: spec.bundleID,
            appName: spec.appName,
            windowTitle: spec.windowTitle,
            sourceKind: spec.kind,
            profileOverride: profileConfig?.overrideProfile
        )
        let latestBuf = session.controller.snapshotLatestPixelBuffer()?.buffer
        let pixelW = latestBuf.map { CVPixelBufferGetWidth($0) } ?? Int(spec.sourceSizePoints.width)
        let pixelH = latestBuf.map { CVPixelBufferGetHeight($0) } ?? Int(spec.sourceSizePoints.height)
        let isStaged = stageManager.isStaged(pinID: session.id)
        let stageMode = isStaged
            ? (stageManager.currentOrientation(for: session.id) ?? "portrait")
            : (savedOriginalFrames[session.id] != nil ? "inplace" : "off")

        remoteTLSServer?.sendControlMessage(
            RemoteControlServerMessage(
                type: "activePinChanged",
                ok: true,
                pinId: session.id.uuidString,
                width: pixelW,
                height: pixelH,
                bundleId: spec.bundleID,
                appName: spec.appName,
                recommendedGesturePreset: recommendation.recommendedGesturePreset,
                splitPaneRatio: recommendation.splitPaneRatio,
                shouldAutoStage: recommendation.shouldAutoStage,
                stageActive: isStaged || savedOriginalFrames[session.id] != nil,
                stageMode: stageMode,
                stageSupported: stageManager.isVirtualDisplaySupported
            )
        )
    }

    public func broadcastWatchAlert(
        _ alert: WatchAlertEvent,
        pinID: UUID,
        appName: String,
        bundleID: String,
        snapshotURL: URL?,
        botID: UUID? = nil,
        agentKind: String? = nil,
        deepLink: String? = nil
    ) {
        guard isRunning, (remoteTLSServer?.hasControlClient() == true || openuuClientConnected) else { return }

        let rawSummary = (alert.aiSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? (alert.aiSummary ?? "")
            : alert.ocrExcerpt
        let cleanSummary = AgentHookNormalizer.stripMarkdownForPreview(rawSummary, maxLength: 240)
        let summary = cleanSummary.isEmpty ? rawSummary : cleanSummary

        let session = appState?.companionSessions.first(where: { $0.id == pinID })
        let sessionController = session?.record.watchConfig.aiVision.isEnabled == true ? session?.controller : nil
        let tsMs = UInt64(alert.triggeredAt.timeIntervalSince1970 * 1000)
        let deviceCodeSnapshot = openuuDeviceCode.isEmpty ? nil : openuuDeviceCode
        let resolvedDeepLink = deepLink ?? appState?.makeExternalRemoteURL(for: pinID)

        Task.detached(priority: .utility) { [weak self] in
            var thumbB64: String?
            if let snapURL = snapshotURL,
               let img = NSImage(contentsOf: snapURL),
               let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.45]) {
                if jpg.count <= 90_000 {
                    thumbB64 = jpg.base64EncodedString()
                }
            }
            if thumbB64 == nil,
               let snap = sessionController?.snapshotJPEGFrame(maxWidth: 400, quality: 0.50, skipIfMatchingHash: nil).frame {
                thumbB64 = snap.jpegData.base64EncodedString()
            }

            let push = RemoteWatchAlertPush(
                alertId: alert.id.uuidString,
                pinId: pinID.uuidString,
                appName: appName,
                bundleId: bundleID,
                headline: alert.headline,
                summary: String(summary.prefix(240)),
                severity: alert.severity.rawValue,
                timestampMs: tsMs,
                thumbnailBase64: thumbB64,
                deviceCode: deviceCodeSnapshot,
                agentKind: agentKind,
                deepLink: resolvedDeepLink
            )

            await MainActor.run { [weak self] in
                guard let self else { return }
                // Sharing or the unread state may have changed while the image was encoded.
                if let botID {
                    guard self.allowControl, let run = self.appState?.bots.sharedRun(pinID), run.id == botID,
                          run.artifact.alertForVisit(pin: pinID, event: alert.id) != nil else { return }
                }
                if self.remoteTLSServer?.hasControlClient() == true {
                    self.remoteTLSServer?.sendControlMessage(
                        RemoteControlServerMessage(type: "watchAlert", ok: true, watchAlert: push)
                    )
                }
                if self.openuuClientConnected {
                    if let payloadJSON = Self.encodeJSONString(push) {
                        _ = self.openuuBridge?.sendDingPinExt(kind: "watch_alert_push", payloadJSON: payloadJSON)
                    }
                    self.openuuBridge?.sendNotification(
                        bundleID: bundleID,
                        title: "[\(appName)] \(alert.headline)",
                        subtitle: "",
                        body: String(summary.prefix(180)),
                        timestampMS: tsMs
                    )
                }
                self.pushPinsUpdate(force: true)
            }
        }
    }

    private func stopMonitorSync() {
        monitorSyncTask?.cancel()
        monitorSyncTask = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        lastThumbnailHashes.removeAll()
        lastThumbnailSequences.removeAll()
    }

    private func ensureMonitorSyncRunning() {
        guard monitorSyncTask == nil else { return }
        monitorSyncTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isRunning {
                if self.remoteTLSServer?.hasControlClient() == true || self.openuuClientConnected {
                    self.pushPinsUpdate(force: false)
                    self.pushMonitorThumbnails(force: false)
                    self.pushListenState(force: false)
                }
                try? await Task.sleep(for: .milliseconds(1500))
            }
            if !Task.isCancelled { self?.stopMonitorSync() }
        }
    }

    public func pushPinsUpdate(force: Bool = false) {
        syncStudio(force: false)
        let summaries = buildPinSummaries()
        let appWindowPins = summaries.filter { $0.sourceKind == PinSourceKind.window.rawValue && !$0.isFullDesktop }
        let ruleMap = buildWatchRuleStateMap(for: appWindowPins)
        let shared = Set(ruleMap.values.compactMap { $0.live.bot?.id })
        let follows = appState?.bots.followStatuses(excluding: shared) ?? []
        let hostLocked = appState?.isHostScreenLocked ?? false
        let keepAwake = appState?.isKeepAwakeActive ?? false
        let sig = "\(hostLocked):\(keepAwake):\(allowControl):\(follows.hashValue)|" + summaries.map { s in
            let r = ruleMap[s.id]
            let lastItemID = r?.timelineItems.last?.id ?? ""
            let ruleSig = r.map {
                "\($0.errorAnomalyEnabled):\($0.awaitingConfirmationEnabled):\($0.numericOrKeywordEnabled):\($0.idleCompletionEnabled):\($0.aiVisionEnabled):\($0.keyword):\($0.aiPrompt):\($0.focus):\($0.focusPaused):\($0.canUndoFocus):\($0.workspaceStatus):\($0.isReplying):\($0.analyzing):\($0.strategyPreset):\($0.timelineItems.count):\(lastItemID)"
            } ?? ""
            return "\(s.id)|\(s.unreadAlertCount)|\(s.isWatching)|\(s.isListening)|\(s.alertHeadline ?? "")|\(s.stateLabel)|\(s.ocrSummary.prefix(64))|\(ruleSig)|\(r?.live.hashValue ?? 0)"
        }.joined(separator: ";")
        if !force && sig == lastPinsSignature {
            return
        }
        lastPinsSignature = sig
        if remoteTLSServer?.hasControlClient() == true {
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(type: "pinsUpdate", ok: true, allowControl: allowControl, pins: summaries)
            )
        }
        if openuuClientConnected {
            let ext = OpenUUPinsSnapshotExt(
                allowControl: allowControl,
                pins: appWindowPins,
                follows: follows,
                watchRules: ruleMap,
                hostScreenLocked: hostLocked,
                keepAwakeActive: keepAwake
            )
            if let payloadJSON = Self.encodeJSONString(ext) {
                _ = openuuBridge?.sendDingPinExt(kind: "watch_pins_snapshot", payloadJSON: payloadJSON)
            }
        }
    }

    private func buildWatchRuleStateMap(for pins: [CompanionPinSummary]) -> [String: OpenUUWatchRuleStateDTO] {
        guard let appState else { return [:] }
        let allWatchSkills = SceneSkillRegistry.watchSkills().map {
            OpenUUSkillOptionDTO(id: $0.id, name: $0.name, badge: $0.badge, summary: $0.summary)
        }
        var map: [String: OpenUUWatchRuleStateDTO] = [:]
        for pin in pins {
            guard let uuid = UUID(uuidString: pin.id),
                  let session = appState.companionSessions.first(where: { $0.id == uuid })
            else { continue }
            let cfg = session.record.watchConfig
            let spec = session.record.source
            let key = AppContextClassifier.normalizedAppKey(for: spec)
            let resolvedProfile = AppContextClassifier.resolve(spec: spec, perAppProfile: appState.persisted.perAppProfiles[key]).profile
            let route = SceneSkillRegistry.route(
                bundleID: spec.bundleID,
                appName: spec.appName,
                windowTitle: spec.windowTitle,
                profile: resolvedProfile
            )
            let activePreset = cfg.aiVision.strategyPreset
            let chips = SceneSkillRegistry.quickChipsForWatch(preset: activePreset).map {
                OpenUUQuickChipDTO(id: $0.id, label: $0.label, actionKind: $0.actionKind)
            }
            let timelineDTOs = buildWatchTimelineDTOs(for: uuid)
            let work = session.workspace
            let options = work.options
            let live = LiveState(task: options.kind.rawValue, trigger: options.trigger.rawValue, name: options.name,
                endOnly: options.endOnly, agent: work.agentSelected, shared: true,
                prompt: String(work.prompt.prefix(600)), suggestion: String(work.suggestion.prefix(2400)),
                notes: String(work.notes.prefix(6000)), evidence: String(work.citations.joined(separator: "\n").prefix(1200)),
                skills: allowControl ? appState.companionAgentRuntime.enabledSkills.prefix(64).map(\.name) : [],
                materials: allowControl ? work.materialIDs.compactMapValues { work.materialNames[$0] } : [:],
                excluded: allowControl ? work.materialIDs.compactMap { work.excludedMaterials.contains($0.value) ? $0.key : nil }.sorted() : [],
                bot: allowControl ? appState.bots.sharedState(session) : nil)
            map[pin.id] = OpenUUWatchRuleStateDTO(
                live: live,
                errorAnomalyEnabled: cfg.errorAnomalyEnabled,
                awaitingConfirmationEnabled: cfg.awaitingConfirmationEnabled,
                numericOrKeywordEnabled: cfg.numericOrKeywordEnabled,
                keyword: cfg.keyword,
                idleCompletionEnabled: cfg.idleCompletionEnabled,
                aiVisionEnabled: cfg.aiVision.isEnabled,
                aiPrompt: cfg.aiVision.customPrompt,
                focus: session.workspace.focus,
                focusPaused: session.workspace.focusPaused,
                canUndoFocus: session.workspace.previousFocus != nil,
                workspaceStatus: session.listenCoordinator?.isStarting == true ? "正在接入应用声音…" :
                    session.listenCoordinator?.errorBanner ?? session.workspace.status,
                isReplying: appState.companionAgentRuntime.isStreaming(for: uuid),
                analyzing: session.workspace.analyzing || session.listenCoordinator?.isStarting == true,
                hasAnyActiveRule: cfg.hasAnyActiveRule,
                strategyPreset: activePreset.rawValue,
                watchSkillName: activePreset.displayName,
                watchSkillAutoMatched: activePreset == route.watchPreset,
                categoryBadge: route.categoryBadge,
                availableWatchSkills: allWatchSkills,
                watchQuickChips: chips,
                timelineItems: timelineDTOs
            )
        }
        return map
    }

    private func buildWatchTimelineDTOs(for pinID: UUID) -> [OpenUUWatchTimelineDTO] {
        guard let entry = appState?.watchHubStore.entries.first(where: { $0.id == pinID }) else {
            return []
        }
        let shared = entry.remoteTimeline(control: allowControl)
        // Keep recent conversation intact and include older actionable entries without duplicating them.
        let recent = Array(shared.dropLast(10).filter { entry.unreadIDs.contains($0.id) }.suffix(20)) + shared.suffix(10)
        let imageCutoffIDs = Set(
            recent.reversed()
                .filter { if case .userQuestion = $0 { return false }; return true }
                .prefix(3)
                .map(\.id)
        )
        return recent.map { item in
            switch item {
            case let .userQuestion(_, _, _, text, attachedFrame):
                return OpenUUWatchTimelineDTO(
                    id: item.id,
                    kind: "user",
                    timeText: item.formattedWallClockTime,
                    headline: attachedFrame ? "📷 附带当前画面提问" : "提问",
                    summary: text,
                    severity: "info",
                    imageBase64: nil
                )
            case let .ruleOrSnapshot(alertID, _, _, kind, severity, _, headline, ocrExcerpt, markdownBody, snapURL):
                let img = imageCutoffIDs.contains(item.id)
                    ? cachedWatchSnapshotBase64(id: alertID, url: snapURL)
                    : nil
                let plainSummary = AgentHookNormalizer.stripMarkdownForPreview(ocrExcerpt, maxLength: 240)
                return OpenUUWatchTimelineDTO(
                    unread: entry.unreadIDs.contains(item.id),
                    timestampMs: Int64(item.timestamp.timeIntervalSince1970 * 1000),
                    activity: kind == .awaitingConfirmation ? "waiting" : kind == .errorAnomaly ? "error" :
                        kind == .idleCompletion ? "idle" : nil,
                    id: item.id,
                    kind: "rule",
                    timeText: item.formattedWallClockTime,
                    headline: headline,
                    summary: plainSummary.isEmpty ? ocrExcerpt : plainSummary,
                    markdown: markdownBody,
                    severity: severity.rawValue,
                    imageBase64: img
                )
            case let .aiSuggestion(alertID, _, _, alert, snapURL, _):
                let img = imageCutoffIDs.contains(item.id)
                    ? cachedWatchSnapshotBase64(id: alertID, url: snapURL)
                    : nil
                let rawSummary = (alert.aiSummary?.isEmpty == false) ? (alert.aiSummary ?? "") : alert.ocrExcerpt
                let plainSummary = AgentHookNormalizer.stripMarkdownForPreview(rawSummary, maxLength: 240)
                let richMarkdown = (alert.markdownBody?.isEmpty == false)
                    ? alert.markdownBody
                    : (plainSummary != rawSummary || rawSummary.contains("\n") ? rawSummary : nil)
                return OpenUUWatchTimelineDTO(
                    unread: entry.unreadIDs.contains(item.id),
                    timestampMs: Int64(item.timestamp.timeIntervalSince1970 * 1000),
                    activity: alert.needsQuickInput ? "waiting" : alert.severity == .critical ? "error" :
                        alert.taskCompleted ? "done" : nil,
                    evidence: alert.ocrExcerpt.isEmpty ? nil : alert.ocrExcerpt,
                    id: item.id,
                    kind: "ai",
                    timeText: item.formattedWallClockTime,
                    headline: alert.headline,
                    summary: plainSummary.isEmpty ? rawSummary : plainSummary,
                    markdown: richMarkdown,
                    severity: alert.severity.rawValue,
                    imageBase64: img
                )
            }
        }
    }

    func cacheWorkspaceImage(id: UUID, data: Data) {
        guard isRunning, let image = NSImage(data: data) else { return }
        _ = cachedWatchSnapshotBase64(id: id, url: nil, source: image)
    }

    private func cachedWatchSnapshotBase64(id: UUID, url: URL?, source: NSImage? = nil) -> String? {
        if let cached = watchAlertThumbBase64Cache[id] {
            return cached
        }
        guard let image = source ?? url.flatMap(NSImage.init(contentsOf:)),
              image.size.width > 0,
              image.size.height > 0
        else { return nil }
        let maxW: CGFloat = 420
        let scale = image.size.width > maxW ? (maxW / image.size.width) : 1.0
        let targetW = max(1, Int((image.size.width * scale).rounded()))
        let targetH = max(1, Int((image.size.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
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
        ),
        let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .medium
        image.draw(
            in: NSRect(x: 0, y: 0, width: targetW, height: targetH),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.50]) else {
            return nil
        }
        let b64 = jpeg.base64EncodedString()
        if watchAlertThumbBase64Cache.count > 40 {
            watchAlertThumbBase64Cache.removeAll()
        }
        watchAlertThumbBase64Cache[id] = b64
        return b64
    }

    private func pushMonitorThumbnails(force: Bool) {
        guard let appState, openuuClientConnected || remoteTLSServer?.hasControlClient() == true else { return }
        if force {
            thumbnailTask?.cancel()
            thumbnailTask = nil
        }
        guard thumbnailTask == nil else { return }
        let ids = Set(appState.companionSessions.map(\.id))
        lastThumbnailHashes = lastThumbnailHashes.filter { ids.contains($0.key) }
        lastThumbnailSequences = lastThumbnailSequences.filter { ids.contains($0.key) }
        let jobs: [(UUID, CaptureStreamController, UInt64, String?)] = appState.companionSessions.compactMap { session in
            let sequence = session.controller.currentFrameSequence()
            guard force || lastThumbnailSequences[session.id] != sequence else { return nil }
            return (session.id, session.controller, sequence, force ? nil : lastThumbnailHashes[session.id])
        }
        guard !jobs.isEmpty else { return }

        thumbnailTask = Task.detached(priority: .utility) { [weak self] in
            var results: [(UUID, String, RemotePinThumbnail)] = []
            var processed: [UUID: UInt64] = [:]
            let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
            for (pinID, controller, sequence, prevHash) in jobs {
                guard !Task.isCancelled else { return }
                let snap = controller.snapshotJPEGFrame(
                    maxWidth: 720,
                    quality: 0.68,
                    skipIfMatchingHash: prevHash
                )
                if snap.unchanged || snap.frame != nil { processed[pinID] = sequence }
                if let frame = snap.frame {
                    results.append((
                        pinID,
                        frame.frameHash,
                        RemotePinThumbnail(
                            pinId: pinID.uuidString,
                            imageBase64: frame.jpegData.base64EncodedString(),
                            width: frame.width,
                            height: frame.height,
                            updatedAtMs: nowMs
                        )
                    ))
                }
            }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.thumbnailTask = nil
                guard self.isRunning, let sessions = self.appState?.companionSessions else { return }
                let live = Set(sessions.map(\.id))
                for (id, sequence) in processed where live.contains(id) {
                    self.lastThumbnailSequences[id] = sequence
                }
                let current = results.filter { live.contains($0.0) }
                guard !current.isEmpty else { return }
                for (pinID, hash, _) in current {
                    self.lastThumbnailHashes[pinID] = hash
                }
                let thumbs = current.map(\.2)
                if self.remoteTLSServer?.hasControlClient() == true {
                    self.remoteTLSServer?.sendControlMessage(
                        RemoteControlServerMessage(
                            type: "pinThumbnails",
                            ok: true,
                            thumbnails: thumbs
                        )
                    )
                }
                if self.openuuClientConnected {
                    let ext = OpenUUThumbnailsExt(thumbnails: thumbs)
                    if let payloadJSON = Self.encodeJSONString(ext) {
                        _ = self.openuuBridge?.sendDingPinExt(kind: "watch_thumbnails", payloadJSON: payloadJSON)
                    }
                }
            }
        }
    }

    private func pushRunningAppsList() async {
        guard let snapshot = try? await WindowDiscovery.fetchSelectableTargets() else {
            return
        }
        var grouped: [String: (first: WindowIdentity, count: Int)] = [:]
        var orderedKeys: [String] = []
        for win in snapshot.windows {
            let key = win.bundleID.isEmpty ? win.appName : win.bundleID
            if var existing = grouped[key] {
                existing.count += 1
                grouped[key] = existing
            } else {
                grouped[key] = (win, 1)
                orderedKeys.append(key)
            }
        }
        let items: [RemoteRunningAppItem] = orderedKeys.prefix(40).compactMap { key in
            guard let entry = grouped[key] else { return nil }
            let win = entry.first
            return RemoteRunningAppItem(
                windowId: win.windowID,
                bundleId: win.bundleID,
                appName: win.appName,
                windowTitle: win.title,
                windowCount: entry.count,
                iconBase64: cachedIconBase64(forBundleID: win.bundleID, pid: win.processID)
            )
        }
        remoteTLSServer?.sendControlMessage(
            RemoteControlServerMessage(type: "runningAppsUpdate", ok: true, runningApps: items)
        )
    }

    private func pushListenState(force: Bool) {
        guard let appState else { return }
        let hub = appState.listenHubStore
        let summaries: [RemoteListenSessionSummary] = hub.entries.map { entry in
            let coord = entry.coordinator
            let transcripts = coord.entries.suffix(40).map { item in
                RemoteListenTranscriptItem(
                    id: item.id.uuidString,
                    speaker: item.speakerName?.isEmpty == false ? (item.speakerName ?? "") : item.speaker.rawValue,
                    text: item.text,
                    isFinal: item.isFinal,
                    elapsedSeconds: item.elapsedSeconds
                )
            }
            let cards = coord.cards.suffix(10).map { card in
                RemoteListenCardItem(
                    id: card.id.uuidString,
                    questionSummary: card.questionSummary,
                    markdownAnswer: card.markdownAnswer,
                    providerLabel: card.providerLabel,
                    isStreaming: card.isStreaming
                )
            }
            return RemoteListenSessionSummary(
                pinId: entry.pinID.uuidString,
                isStandalone: entry.isStandalone,
                appName: entry.appName,
                title: entry.title,
                isListening: coord.isListening,
                elapsedClockText: coord.elapsedClockText,
                statusBanner: coord.errorBanner ?? coord.statusBanner,
                entries: transcripts,
                activeWindowPartial: coord.activeWindowPartial?.text,
                activeMicPartial: coord.activeMicPartial?.text,
                cards: cards
            )
        }

        let activeID = hub.activePinID?.uuidString
        var metaMap: [String: OpenUUListenMetaDTO] = [:]
        for entry in hub.entries {
            let coord = entry.coordinator
            let modeOptions = SceneSkillRegistry.listenSkills(
                customModes: appState.persisted.listenConfig.customModes,
                localSkills: appState.persisted.listenConfig.skills
            ).map {
                OpenUUSkillOptionDTO(id: $0.id, name: $0.name, badge: $0.badge, summary: $0.summary)
            }
            let chips = SceneSkillRegistry.quickChipsForListen(modeId: coord.activeMode.id).map {
                OpenUUQuickChipDTO(id: $0.id, label: $0.label, actionKind: $0.actionKind)
            }
            let frameCount = max(coord.capturedScreenSnippets.count, coord.capturedScreenImages.count)
            metaMap[entry.pinID.uuidString] = OpenUUListenMetaDTO(
                micEnabled: coord.micEnabled,
                autoAnswerEnabled: coord.autoAnswerEnabled,
                activeModeId: coord.activeMode.id,
                activeModeName: coord.activeMode.name,
                availableModes: modeOptions,
                quickChips: chips,
                capturedFrameCount: frameCount
            )
        }
        let sig = "\(activeID ?? "")|" + summaries.map { s in
            let meta = metaMap[s.pinId]
            return "\(s.pinId):\(s.isListening):\(meta?.micEnabled ?? true):\(meta?.autoAnswerEnabled ?? false):\(meta?.activeModeId ?? ""):\(meta?.capturedFrameCount ?? 0):\(s.entries.count):\(s.activeWindowPartial ?? ""):\(s.activeMicPartial ?? ""):\(s.cards.last?.markdownAnswer.count ?? 0):\(s.cards.last?.isStreaming ?? false)"
        }.joined(separator: ";")
        if !force && sig == lastListenSignature {
            return
        }
        lastListenSignature = sig

        if remoteTLSServer?.hasControlClient() == true {
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(
                    type: "listenState",
                    ok: true,
                    listenSessions: summaries,
                    activeListenPinId: activeID
                )
            )
        }
        if openuuClientConnected {
            let ext = OpenUUListenStateExt(activeListenPinId: activeID, listenSessions: summaries, listenMeta: metaMap)
            if let payloadJSON = Self.encodeJSONString(ext) {
                _ = openuuBridge?.sendDingPinExt(kind: "listen_state", payloadJSON: payloadJSON)
            }
        }
    }

    private func cachedIconBase64(forBundleID bundleID: String, pid: Int32? = nil) -> String? {
        let key = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        if let existing = appIconBase64Cache[key] {
            return existing
        }
        guard let image = AppIconCache.shared.icon(pid: pid, bundleID: key) else {
            return nil
        }
        let targetPx = 48
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetPx,
            pixelsHigh: targetPx,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(
            in: NSRect(x: 0, y: 0, width: targetPx, height: targetPx),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let encoded = pngData.base64EncodedString()
        appIconBase64Cache[key] = encoded
        return encoded
    }

    private func handleRemoteControlMessage(_ msg: RemoteControlClientMessage) async {
        switch msg.type {
        case "listPins":
            pushPinsUpdate(force: true)

        case "requestMonitorSnapshot":
            pushPinsUpdate(force: true)
            pushMonitorThumbnails(force: true)
            pushListenState(force: true)
            await pushRunningAppsList()

        case "listRunningApps":
            await pushRunningAppsList()

        case "requestListenState":
            pushListenState(force: true)

        case "toggleListen":
            let targetPin = msg.pinId.flatMap(UUID.init(uuidString:))
            appState?.toggleListenFromRemote(pinID: targetPin)
            try? await Task.sleep(for: .milliseconds(120))
            pushListenState(force: true)
            pushPinsUpdate(force: true)

        case "selectListenSession":
            if let targetPin = msg.pinId.flatMap(UUID.init(uuidString:)) {
                appState?.listenHubStore.select(pinID: targetPin)
            }
            pushListenState(force: true)

        case "ackAlert":
            if let targetPin = msg.pinId.flatMap(UUID.init(uuidString:)) {
                appState?.acknowledgeAlert(for: targetPin, reDockCurrent: false)
                pushPinsUpdate(force: true)
            }

        case "openRunningApp":
            guard allowControl, let appState else { return }
            guard let snapshot = try? await WindowDiscovery.fetchSelectableTargets() else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "error", ok: false, message: "读取 Mac 应用列表失败")
                )
                return
            }
            let targetWin = snapshot.windows.first(where: { win in
                if let wid = msg.windowId, win.windowID == wid { return true }
                if let bid = msg.bundleId, !bid.isEmpty, win.bundleID == bid { return true }
                return false
            })
            guard let window = targetWin,
                  let session = appState.ensurePinnedSession(
                      for: window,
                      targetMode: appState.persisted.remoteCreatedPinsStartMinimized ? .clothesline : nil
                  ) else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "error", ok: false, message: "未找到该应用窗口（可能已关闭）")
                )
                return
            }
            try? await Task.sleep(for: .milliseconds(160))
            if let previousPin = activeRemotePinID, previousPin != session.id {
                await teardownStageIfActive(for: previousPin)
            }
            bindRemoteVideoStream(to: session)
            quickActController.beginRemoteTakeoverSession(pinID: session.id)
            let spec = session.controller.currentSpec()
            let appKey = AppContextClassifier.normalizedAppKey(for: spec)
            let profileConfig = appState.persisted.perAppProfiles[appKey]
            let rec = AppMobileAdaptationEngine.recommend(
                bundleID: spec.bundleID,
                appName: spec.appName,
                windowTitle: spec.windowTitle,
                sourceKind: spec.kind,
                profileOverride: profileConfig?.overrideProfile
            )
            let requestedStage = msg.stageMode ?? msg.orientation
            if requestedStage == "auto" {
                if rec.shouldAutoStage && rec.splitPaneRatio == nil {
                    _ = await applyStageTransition(
                        pinID: session.id,
                        mode: rec.preferredOrientation,
                        viewportWidth: msg.viewportWidth,
                        viewportHeight: msg.viewportHeight
                    )
                }
            } else if let requestedStage, requestedStage != "off" {
                _ = await applyStageTransition(
                    pinID: session.id,
                    mode: requestedStage,
                    viewportWidth: msg.viewportWidth,
                    viewportHeight: msg.viewportHeight
                )
            }
            pushPinsUpdate(force: true)
            sendActivePinChanged(session: session)

        case "selectPin":
            guard let rawPin = msg.pinId, let targetPinID = UUID(uuidString: rawPin),
                  let session = appState?.companionSessions.first(where: { $0.id == targetPinID })
            else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "error", ok: false, message: "未找到指定的在盯应用窗口", code: "pin_not_found")
                )
                return
            }

            if let previousPin = activeRemotePinID, previousPin != targetPinID {
                await teardownStageIfActive(for: previousPin)
            }
            bindRemoteVideoStream(to: session)
            quickActController.beginRemoteTakeoverSession(pinID: targetPinID)

            if allowControl, let requestedMode = msg.stageMode ?? msg.orientation, requestedMode != "off" {
                let spec = session.controller.currentSpec()
                let appKey = AppContextClassifier.normalizedAppKey(for: spec)
                let profileConfig = appState?.persisted.perAppProfiles[appKey]
                let rec = AppMobileAdaptationEngine.recommend(
                    bundleID: spec.bundleID,
                    appName: spec.appName,
                    windowTitle: spec.windowTitle,
                    sourceKind: spec.kind,
                    profileOverride: profileConfig?.overrideProfile
                )
                if requestedMode == "auto" {
                    if rec.shouldAutoStage && rec.splitPaneRatio == nil {
                        _ = await applyStageTransition(
                            pinID: targetPinID,
                            mode: rec.preferredOrientation,
                            viewportWidth: msg.viewportWidth,
                            viewportHeight: msg.viewportHeight
                        )
                    }
                } else {
                    _ = await applyStageTransition(
                        pinID: targetPinID,
                        mode: requestedMode,
                        viewportWidth: msg.viewportWidth,
                        viewportHeight: msg.viewportHeight
                    )
                }
            }

            sendActivePinChanged(session: session)

        case "pointerMove":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else { return }
            _ = quickActController.handleRemotePointerMove(
                nx: msg.nx,
                ny: msg.ny,
                dx: msg.dx,
                dy: msg.dy,
                isRelative: msg.relative ?? false,
                spec: ctx.spec,
                targetPID: ctx.pid,
                fallbackSourceFrameCG: ctx.fallbackFrame,
                stageDisplayID: ctx.stageDisplayID
            )

        case "pointerDown":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else {
                if !allowControl {
                    remoteTLSServer?.sendControlMessage(
                        RemoteControlServerMessage(type: "actionResult", ok: false, message: "当前为只读观看模式")
                    )
                }
                return
            }
            let outcome = await quickActController.handleRemotePointerDown(
                nx: msg.nx,
                ny: msg.ny,
                button: msg.button ?? .left,
                clickCount: msg.clickCount ?? 1,
                modifiers: msg.modifiers,
                spec: ctx.spec,
                targetPID: ctx.pid,
                fallbackSourceFrameCG: ctx.fallbackFrame,
                stageDisplayID: ctx.stageDisplayID
            )
            sendTLSOutcomeIfRejected(outcome, pinID: ctx.session.id)

        case "pointerDrag":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else { return }
            _ = quickActController.handleRemotePointerDrag(
                nx: msg.nx,
                ny: msg.ny,
                dx: msg.dx,
                dy: msg.dy,
                isRelative: msg.relative ?? false,
                button: msg.button ?? .left,
                modifiers: msg.modifiers,
                spec: ctx.spec,
                targetPID: ctx.pid,
                fallbackSourceFrameCG: ctx.fallbackFrame,
                stageDisplayID: ctx.stageDisplayID
            )

        case "pointerUp":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else { return }
            let outcome = quickActController.handleRemotePointerUp(
                nx: msg.nx,
                ny: msg.ny,
                button: msg.button ?? .left,
                modifiers: msg.modifiers,
                spec: ctx.spec,
                targetPID: ctx.pid,
                fallbackSourceFrameCG: ctx.fallbackFrame,
                stageDisplayID: ctx.stageDisplayID
            )
            sendTLSOutcomeIfRejected(outcome, pinID: ctx.session.id)

            if ctx.spec.kind != .display && ctx.spec.kind != .pinnedDesktop, let pid = ctx.pid {
                let targetPinID = ctx.session.id
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let drift = await self.quickActController.detectFocusDrift(expectedPID: pid, spec: ctx.spec) {
                        self.remoteTLSServer?.sendControlMessage(
                            RemoteControlServerMessage(
                                type: "focusDrift",
                                ok: true,
                                message: "操作切到了「\(drift.appName)」",
                                pinId: targetPinID.uuidString,
                                driftedAppName: drift.appName,
                                driftedBundleId: drift.bundleID
                            )
                        )
                    }
                }
            }

        case "scroll":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else { return }
            _ = quickActController.handleRemoteContinuousScroll(
                nx: msg.nx,
                ny: msg.ny,
                deltaX: msg.deltaX ?? 0,
                deltaY: msg.deltaY ?? 0,
                isPinchZoom: msg.isPinchZoom ?? false,
                spec: ctx.spec,
                targetPID: ctx.pid,
                fallbackSourceFrameCG: ctx.fallbackFrame,
                stageDisplayID: ctx.stageDisplayID
            )

        case "keyDown", "keyUp":
            guard allowControl else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "actionResult", ok: false, message: "当前为只读观看模式")
                )
                return
            }
            guard let keyCode = msg.keyCode, let ctx = resolveTLSContext(msg: msg) else { return }
            let res = await quickActController.handleRemoteKeyEvent(
                keyCode: keyCode,
                isDown: msg.type == "keyDown",
                modifiers: msg.modifiers,
                spec: ctx.spec,
                targetPID: ctx.pid
            )
            if !res.ok {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "actionResult", ok: false, message: res.message, pinId: ctx.session.id.uuidString)
                )
            }

        case "textInput":
            guard allowControl else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "actionResult", ok: false, message: "当前为只读观看模式")
                )
                return
            }
            guard let text = msg.text, let ctx = resolveTLSContext(msg: msg) else { return }
            let pressReturn = (msg.submitMode ?? "none") == "return"
            let res = await quickActController.commitRemoteText(text, pressReturn: pressReturn, spec: ctx.spec, targetPID: ctx.pid)
            let mapped = mapDeliveryResult(res, commandText: text, pinID: ctx.session.id)
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(type: "actionResult", ok: mapped.ok, message: mapped.message, pinId: ctx.session.id.uuidString)
            )

        case "clipboardSet":
            guard allowControl, let text = msg.text else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(type: "actionResult", ok: true, message: "已同步剪贴板到 Mac")
            )

        case "quickAction":
            guard allowControl, let ctx = resolveTLSContext(msg: msg),
                  let kind = msg.actionKind, let payload = msg.actionPayload
            else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(type: "actionResult", ok: false, message: allowControl ? "无效快捷操作参数" : "当前为只读观看模式")
                )
                return
            }
            let req = CompanionActionRequest(
                kind: kind,
                payload: payload,
                pressReturn: msg.pressReturn,
                challengeId: msg.challengeId
            )
            let reqData = (try? JSONEncoder().encode(req)) ?? Data()
            let resp = await handleAction(pinID: ctx.session.id, body: reqData)
            if let decoded = try? JSONDecoder().decode(CompanionActionResponse.self, from: resp.body) {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(
                        type: "actionResult",
                        ok: decoded.ok,
                        message: decoded.message,
                        pinId: ctx.session.id.uuidString,
                        blockedHighRisk: decoded.blockedHighRisk,
                        challengeId: decoded.challengeId,
                        matchedRules: decoded.matchedRules
                    )
                )
            }

        case "stageMode":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else { return }
            let targetMode = msg.stageMode ?? msg.orientation ?? "portrait"
            let stageMsg = await applyStageTransition(
                pinID: ctx.session.id,
                mode: targetMode,
                viewportWidth: msg.viewportWidth,
                viewportHeight: msg.viewportHeight
            )
            remoteTLSServer?.sendControlMessage(stageMsg)

        case "privacyCurtain":
            guard allowControl else {
                remoteTLSServer?.sendControlMessage(
                    RemoteControlServerMessage(
                        type: "privacyState",
                        ok: false,
                        message: "当前为只读观看模式",
                        privacyEnabled: privacyCurtainManager.isActive,
                        lockOnExit: privacyCurtainManager.lockOnDisconnect
                    )
                )
                return
            }
            let wantEnabled = msg.enabled ?? !privacyCurtainManager.isActive
            let lockOnExit = msg.lockOnExit ?? true
            if wantEnabled {
                let res = privacyCurtainManager.enable(
                    excludingVirtualDisplayID: stageManager.activeDisplayID,
                    lockOnDisconnect: lockOnExit
                )
                isPrivacyCurtainActive = privacyCurtainManager.isActive
                if !res.ok {
                    remoteTLSServer?.sendControlMessage(
                        RemoteControlServerMessage(
                            type: "privacyState",
                            ok: false,
                            message: res.message,
                            privacyEnabled: privacyCurtainManager.isActive,
                            lockOnExit: lockOnExit
                        )
                    )
                }
            } else {
                privacyCurtainManager.disable(reason: .explicitToggleOff)
                isPrivacyCurtainActive = privacyCurtainManager.isActive
            }

        case "returnToTargetApp":
            guard allowControl, let ctx = resolveTLSContext(msg: msg) else { return }
            let ok = quickActController.returnFocusToTargetApp(spec: ctx.spec, targetPID: ctx.pid)
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(
                    type: "actionResult",
                    ok: ok,
                    message: ok ? "已切回 \(ctx.spec.appName)" : "切回原应用失败",
                    pinId: ctx.session.id.uuidString
                )
            )

        case "requestKeyframe":
            videoEncoder?.forceNextKeyframe()

        case "ping":
            let serverMs = UInt64(Date().timeIntervalSince1970 * 1000)
            remoteTLSServer?.sendControlMessage(
                RemoteControlServerMessage(
                    type: "pong",
                    ok: true,
                    clientTimeMs: msg.clientTimeMs,
                    serverTimeMs: serverMs
                )
            )

        default:
            break
        }
    }

    private func resolveTLSContext(msg: RemoteControlClientMessage) -> (
        session: PinSession,
        spec: PinSourceSpec,
        pid: Int32?,
        fallbackFrame: CGRect,
        stageDisplayID: CGDirectDisplayID?
    )? {
        let pinID: UUID? = msg.pinId.flatMap(UUID.init(uuidString:)) ?? activeRemotePinID
        guard let targetID = pinID,
              let session = appState?.companionSessions.first(where: { $0.id == targetID })
        else {
            return nil
        }
        let spec = session.controller.currentSpec()
        let pid = resolveTargetPID(for: session, spec: spec)
        let fallback = session.controller.currentSourceFrameCG() ?? CGRect(origin: .zero, size: spec.sourceSizePoints)
        let stageID = stageManager.stageDisplayID(for: targetID)
        return (session, spec, pid, fallback, stageID)
    }

    private func sendTLSOutcomeIfRejected(_ outcome: RemotePointerOutcome, pinID: UUID) {
        if case .delivered = outcome { return }
        let mapped = mapPointerOutcome(outcome)
        remoteTLSServer?.sendControlMessage(
            RemoteControlServerMessage(type: "actionResult", ok: false, message: mapped.message, pinId: pinID.uuidString)
        )
    }

    private func applyStageTransition(
        pinID: UUID,
        mode: String,
        viewportWidth: Double?,
        viewportHeight: Double?
    ) async -> RemoteControlServerMessage {
        guard let session = appState?.companionSessions.first(where: { $0.id == pinID }) else {
            return RemoteControlServerMessage(type: "stageState", ok: false, message: "未找到目标窗口", pinId: pinID.uuidString)
        }
        let spec = session.controller.currentSpec()
        guard spec.kind == .window else {
            return RemoteControlServerMessage(
                type: "stageState",
                ok: false,
                message: "整屏或区域源无需切换舞台",
                pinId: pinID.uuidString,
                stageActive: false,
                stageMode: "off",
                stageSupported: stageManager.isVirtualDisplaySupported
            )
        }

        let lowerMode = mode.lowercased()
        if lowerMode == "off" {
            await teardownStageIfActive(for: pinID)
            if savedOriginalFrames[pinID] != nil {
                let offPayload = (try? JSONEncoder().encode(CompanionReflowRequest(enabled: false))) ?? Data()
                _ = handleReflow(pinID: pinID, body: offPayload)
            }
            remoteMediaState.setPortraitStage(false)
            invalidateFrameCache(for: pinID)
            pushFramesForSubscribers(of: pinID, force: true)
            videoEncoder?.forceNextKeyframe()
            return RemoteControlServerMessage(
                type: "stageState",
                ok: true,
                message: "已还原窗口原始位置与尺寸",
                pinId: pinID.uuidString,
                stageActive: false,
                stageMode: "off",
                stageSupported: stageManager.isVirtualDisplaySupported
            )
        }

        guard let pid = resolveTargetPID(for: session, spec: spec) else {
            return RemoteControlServerMessage(type: "stageState", ok: false, message: "未找到目标应用进程", pinId: pinID.uuidString)
        }
        let orientation = (lowerMode == "landscape") ? "landscape" : "portrait"
        let fallback = session.controller.currentSourceFrameCG() ?? CGRect(origin: .zero, size: spec.sourceSizePoints)
        let enterRes = await stageManager.enterStage(
            pinID: pinID,
            pid: pid,
            windowTitle: spec.windowTitle,
            orientation: orientation,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            fallbackOriginalFrameCG: fallback,
            windowMover: windowMover
        )
        if !enterRes.usedFallbackInPlace, let dispID = enterRes.displayID {
            savedOriginalFrames.removeValue(forKey: pinID)
            session.controller.setStageDisplayOverride(displayID: dispID, includeOnlyPID: pid)
            privacyCurtainManager.updateExcludedVirtualDisplay(dispID)
            remoteMediaState.setPortraitStage(orientation == "portrait")
            invalidateFrameCache(for: pinID)
            pushFramesForSubscribers(of: pinID, force: true)
            videoEncoder?.forceNextKeyframe()
            return RemoteControlServerMessage(
                type: "stageState",
                ok: true,
                message: enterRes.message,
                pinId: pinID.uuidString,
                stageActive: true,
                stageMode: enterRes.modeLabel,
                actualWidth: enterRes.actualFrame.map { Double($0.width) },
                actualHeight: enterRes.actualFrame.map { Double($0.height) },
                stageSupported: true
            )
        } else {
            let reflowPayload = CompanionReflowRequest(
                enabled: true,
                targetWidth: viewportWidth ?? 430,
                targetHeight: viewportHeight ?? 820
            )
            let reqData = (try? JSONEncoder().encode(reflowPayload)) ?? Data()
            _ = handleReflow(pinID: pinID, body: reqData)
            remoteMediaState.setPortraitStage(false)
            invalidateFrameCache(for: pinID)
            pushFramesForSubscribers(of: pinID, force: true)
            videoEncoder?.forceNextKeyframe()
            return RemoteControlServerMessage(
                type: "stageState",
                ok: true,
                message: enterRes.message,
                pinId: pinID.uuidString,
                stageActive: savedOriginalFrames[pinID] != nil,
                stageMode: "inplace",
                stageSupported: stageManager.isVirtualDisplaySupported
            )
        }
    }

    // MARK: - OpenUU (MIT) QUIC / iroh Host + DingPin Extension Orchestration

    private struct OpenUUSkillOptionDTO: Codable {
        let id: String
        let name: String
        let badge: String
        let summary: String
    }

    private struct OpenUUQuickChipDTO: Codable {
        let id: String
        let label: String
        let actionKind: String
    }

    struct OpenUUWatchTimelineDTO: Codable, Hashable {
        var unread = false
        var timestampMs: Int64? = nil
        var activity: String? = nil
        var evidence: String? = nil
        let id: String
        let kind: String
        let timeText: String
        let headline: String
        let summary: String
        var markdown: String? = nil
        let severity: String
        let imageBase64: String?
    }

    private struct LiveState: Codable, Hashable {
        let task, trigger, name: String
        let endOnly, agent, shared: Bool
        let prompt, suggestion, notes, evidence: String
        let skills: [String]
        let materials: [String: String]
        let excluded: [String]
        let bot: BotLive?
    }

    private struct OpenUUWatchRuleStateDTO: Codable {
        let live: LiveState
        let errorAnomalyEnabled: Bool
        let awaitingConfirmationEnabled: Bool
        let numericOrKeywordEnabled: Bool
        let keyword: String
        let idleCompletionEnabled: Bool
        let aiVisionEnabled: Bool
        let aiPrompt: String
        let focus: String
        let focusPaused: Bool
        let canUndoFocus: Bool
        let workspaceStatus: String
        let isReplying: Bool
        let analyzing: Bool
        let hasAnyActiveRule: Bool
        let strategyPreset: String
        let watchSkillName: String
        let watchSkillAutoMatched: Bool
        let categoryBadge: String
        let availableWatchSkills: [OpenUUSkillOptionDTO]
        let watchQuickChips: [OpenUUQuickChipDTO]
        let timelineItems: [OpenUUWatchTimelineDTO]
    }

    private struct OpenUUPinsSnapshotExt: Encodable {
        let supportsVirtualDisplay = true
        let allowControl: Bool
        let pins: [CompanionPinSummary]
        let follows: [FollowStatus]
        let watchRules: [String: OpenUUWatchRuleStateDTO]
        let hostScreenLocked: Bool
        let keepAwakeActive: Bool
    }

    private struct OpenUUThumbnailsExt: Codable {
        let thumbnails: [RemotePinThumbnail]
    }

    private struct OpenUUListenMetaDTO: Codable {
        let micEnabled: Bool
        let autoAnswerEnabled: Bool
        let activeModeId: String
        let activeModeName: String
        let availableModes: [OpenUUSkillOptionDTO]
        let quickChips: [OpenUUQuickChipDTO]
        let capturedFrameCount: Int
    }

    private struct OpenUUListenStateExt: Codable {
        let activeListenPinId: String?
        let listenSessions: [RemoteListenSessionSummary]
        let listenMeta: [String: OpenUUListenMetaDTO]
    }

    private struct OpenUUCandidateWindowDTO: Codable {
        let windowId: UInt32
        let bundleId: String
        let appName: String
        let title: String
        let iconBase64: String?
        let alreadyPinned: Bool
    }

    private struct OpenUUCandidateWindowsExt: Codable {
        let windows: [OpenUUCandidateWindowDTO]
    }

    private struct OpenUUPinCreatedExt: Codable {
        let pinId: String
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
        let useVirtualDisplay: Bool
        let splitPaneRatio: Double?
        let recommendedGesturePreset: String
        let mobileStageFitActive: Bool
        let supportsMobileStageFit: Bool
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
                }), !SensitivePrivacyGuard.isSensitiveWindow(bundleID: bundle, appName: window.appName,
                    windowTitle: window.title, ocrExcerpt: ""),
                    let image = await cache.requestThumbnail(for: window, rawWindow: snapshot.rawWindowsByID[window.id]),
                    let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                    let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.54]),
                    data.count < 45000 else { continue }
                guard !Task.isCancelled, self.openuuClientConnected, self.allowControl,
                      self.openuuActiveBundleID == bundle else { return }
                let preview = WindowPreview(requestId: id, bundleId: bundle, windowId: window.id,
                                            pid: target.pid, imageBase64: data.base64EncodedString())
                if let json = Self.encodeJSONString(preview) {
                    _ = self.openuuBridge?.sendDingPinExt(kind: "workspace_preview", payloadJSON: json)
                }
            }
        }
    }

    private struct OpenUUDingPinExtIncoming: Decodable {
        let requestId: String?
        let previewTargets: [PreviewTarget]?
        let pinId: String?
        let windowId: UInt32?
        let enabled: Bool?
        let lockOnExit: Bool?
        let useVirtualDisplay: Bool?
        let errorAnomalyEnabled: Bool?
        let awaitingConfirmationEnabled: Bool?
        let numericOrKeywordEnabled: Bool?
        let keyword: String?
        let idleCompletionEnabled: Bool?
        let aiVisionEnabled: Bool?
        let aiPrompt: String?
        let question: String?
        let entryId: String?
        let entryIds: [String]?
        let botId: String?
        let newName: String?
        let micEnabled: Bool?
        let autoAnswerEnabled: Bool?
        let setAsGoal: Bool?
        let attachFrame: Bool?
        let skillId: String?
        let saveAsAppDefault: Bool?
        let actionKind: String?
        let targetWidth: Int?
        let targetHeight: Int?
        let magneticSnapEnabled: Bool?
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

        capManager.virtualDisplayManager = openuuVirtualDisplay
        dedicatedDisplayFailed = false
        capManager.useVirtualDisplayMode = allowControl
        capManager.dynamicResolutionEnabled = true
        capManager.targetFPS = 45

        openuuVirtualDisplay.onDisplayIDChanged = { [weak self] dispID in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.openuuInjector.setVirtualDisplayID(dispID)
                let fallbackID = dispID != 0 ? dispID : self.stageManager.activeDisplayID
                self.privacyCurtainManager.updateExcludedVirtualDisplay(fallbackID)
            }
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
        capManager.onCaptureState = { [weak bridge] id, state in
            _ = bridge?.sendDingPinExt(kind: "capture_state", payloadJSON: #"{"windowId":\#(id),"state":"\#(state)"}"#)
        }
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
        capManager.onStatus = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
            }
        }

        openuuInjector.silentMode = true
        openuuInjector.hoverCursorSync = true
        openuuInjector.magneticSnapEnabled = true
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
        openuuInjector.onSmartTouchFeedback = { [weak self, weak bridge, weak capManager] id, snapped, label, role, nx, ny, imeFocused in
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
                    self.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                    self.cancelOpenUUSessionEvents()
                    self.openuuInjector.releaseRemoteInput()
                    self.remoteDevice = RemoteAccess.deviceName(msg)
                    self.lastInputBundle = nil
                    self.openuuClientConnected = true
                    self.refreshAccessNotice()
                    self.openuuCaptureManager?.setSessionGeneration(statusGeneration)
                    self.openuuCaptureManager?.setMobileFocusWindow(nil)
                    self.mobileViewportCoordinator.cancelDisconnectRestore()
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
                    self.openuuCaptureManager?.requestAllKeyframes()
                    self.ensureMonitorSyncRunning()
                    self.pushPinsUpdate(force: true)
                    self.pushMonitorThumbnails(force: true)
                    self.pushListenState(force: true)
                    self.pushOpenUUPrivacyState()
                    self.pushOpenUUWatchedAppList()
                } else if msg == "client disconnected" {
                    guard statusGeneration == bridge.captureGeneration.current else { return }
                    self.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                    self.openuuInjector.releaseRemoteInput()
                    self.openuuClientConnected = false
                    self.sharedTargets.removeAll()
                    self.refreshAccessNotice()
                    if self.remoteTLSServer?.hasControlClient() != true { self.stopMonitorSync() }
                    self.cancelOpenUUSessionEvents()
                    self.openuuLinkMode = ""
                    self.openuuLinkRTTMs = 0
                    self.openuuActiveWatchPinID = nil
                    self.openuuActiveBundleID = nil
                    self.lastMobileVirtualDisplaySize = nil
                    self.refreshOpenUUDiagState()
                    self.openuuCaptureManager?.networkTier = .lan
                    self.openuuCaptureManager?.linkRTTMs = 0
                    self.openuuCaptureManager?.clientQuality = .default
                    self.openuuClipboard.stop()
                    self.openuuSleepPreventer.setEnabled(false)
                    await self.openuuCaptureManager?.stopAll()
                    guard self.openuuBridge === bridge,
                          !self.openuuClientConnected,
                          statusGeneration == bridge.captureGeneration.current else { return }
                    self.mobileViewportCoordinator.scheduleDisconnectRestore { [weak self] in
                        guard let self, !self.openuuClientConnected else { return }
                        self.openuuInjector.setVirtualDisplayID(0)
                        self.openuuVirtualDisplay.destroyVirtualDisplay()
                        self.privacyCurtainManager.updateExcludedVirtualDisplay(self.stageManager.activeDisplayID)
                    }
                    self.scheduleStageGraceCleanup()
                } else {
                    self.openuuStatusText = msg.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
                }
            }
        }

        bridge.onControlEvent = { [weak self, weak bridge] evt in
            let eventGeneration = bridge?.captureGeneration.current ?? 0
            Task { @MainActor [weak self, weak bridge] in
                guard let self, let bridge, self.openuuBridge === bridge,
                      eventGeneration == bridge.captureGeneration.current,
                      self.openuuClientConnected, !self.accessPaused else { return }
                switch (evt.type, evt.kind) {
                case ("start_session", _), ("stop_session", _), ("dingpin_ext", "start_watch_pin_remote"):
                    self.enqueueOpenUUSessionEvent(evt)
                case ("app_action", _) where evt.action == 0:
                    self.enqueueOpenUUSessionEvent(evt)
                default:
                    await self.handleOpenUUControlEvent(evt)
                }
            }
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
        mobileViewportCoordinator.virtualDisplayIDProvider = { [weak self] in
            guard let self else { return 0 }
            let vd = self.openuuVirtualDisplay.displayID
            return vd != 0 ? vd : (self.stageManager.activeDisplayID ?? 0)
        }
        mobileViewportCoordinator.virtualDisplayOriginalFrameProvider = { [weak self] winID in
            self?.openuuVirtualDisplay.originalPhysicalFrame(for: CGWindowID(winID))
        }
        mobileViewportCoordinator.onSyncVirtualDisplayOriginalFrame = { [weak self] winID, pid, frame in
            self?.openuuVirtualDisplay.syncOriginalPhysicalFrame(for: CGWindowID(winID), pid: pid, frame: frame)
        }
        openuuVirtualDisplay.restoreCrashLeftoversOnStartup()
        mobileViewportCoordinator.restoreCrashLeftoversOnStartup()
        mobileViewportCoordinator.onWindowFitted = { [weak self] winID in
            self?.openuuCaptureManager?.requestKeyframe(windowID: winID)
        }
        refreshOpenUUDiagState()
        openuuPort = result.boundPort
        openuuPin = result.pin
        UserDefaults.standard.set(result.pin, forKey: "dingpin.openuu.pin")
        openuuStatusText = L10n.format("settings.remote.service_started", default: "已启动高速远控服务（QUIC 端口 %d）", Int(result.boundPort))
        refreshOpenUUIdentitySnapshot()

        openuuIdentityPollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.openuuBridge != nil {
                let registered = !self.openuuDeviceCode.isEmpty && !self.openuuTicket.isEmpty
                try? await Task.sleep(for: .seconds(registered ? 30 : 3))
                guard !Task.isCancelled else { break }
                self.refreshOpenUUIdentitySnapshot()
            }
        }
    }

    private func stopOpenUUHost() {
        openuuClientConnected = false
        sharedTargets.removeAll()
        refreshAccessNotice()
        openuuInjector.releaseRemoteInput()
        openuuBridge?.stopHost()
        openuuBridge?.disconnect()
        openuuBridge = nil
        cancelOpenUUSessionEvents()
        stopSessionVDTeardownTask?.cancel()
        stopSessionVDTeardownTask = nil
        mobileViewportCoordinator.restoreAllNow(reason: "host_stop")
        openuuIdentityPollTask?.cancel()
        openuuIdentityPollTask = nil
        for (_, t) in openuuPendingDropTasks {
            t.cancel()
        }
        openuuPendingDropTasks.removeAll()
        openuuPendingDroppedFiles.removeAll()

        let cap = openuuCaptureManager
        openuuCaptureManager = nil
        if let cap {
            Task { @MainActor in
                await cap.stopAll()
            }
        }
        openuuClipboard.stop()
        openuuSleepPreventer.setEnabled(false)
        openuuInjector.setVirtualDisplayID(0)
        openuuVirtualDisplay.destroyVirtualDisplay()
        if remoteTLSServer?.hasControlClient() != true { stopMonitorSync() }
        openuuPort = 0
        openuuLinkMode = ""
        openuuLinkRTTMs = 0
        openuuActiveWatchPinID = nil
        openuuActiveBundleID = nil
        openuuStatusText = "未启动"
    }

    private func refreshOpenUUIdentitySnapshot() {
        guard let snap = openuuBridge?.getIdentitySnapshot() else { return }
        if pairingDeviceID != snap.device_id { pairingDeviceID = snap.device_id }
        if pairingFingerprint != snap.cert_fingerprint { pairingFingerprint = snap.cert_fingerprint }
        if openuuDeviceCode != snap.device_code {
            openuuDeviceCode = snap.device_code
        }
        if openuuFormattedCode != snap.formatted_code {
            openuuFormattedCode = snap.formatted_code
        }
        if openuuTicket != snap.host_ticket {
            openuuTicket = snap.host_ticket
        }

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

    private var dedicatedDisplayFailed = false

    private func prepareDedicatedDisplay() async {
        let ready = await openuuVirtualDisplay.ensureVirtualDisplayReady(preferredLogicalSize: lastMobileVirtualDisplaySize)
        guard !Task.isCancelled else { return }
        dedicatedDisplayFailed = !ready
        openuuCaptureManager?.useVirtualDisplayMode = ready
        guard ready else { return }
        openuuInjector.setVirtualDisplayID(openuuVirtualDisplay.displayID)
        privacyCurtainManager.updateExcludedVirtualDisplay(openuuVirtualDisplay.displayID)
    }

    private func pushOpenUUAdaptState(for session: PinSession?) {
        guard openuuClientConnected, let bridge = openuuBridge else { return }
        let useVD = openuuCaptureManager?.useVirtualDisplayMode ?? false
        if let session {
            let spec = session.controller.currentSpec()
            let appKey = AppContextClassifier.normalizedAppKey(for: spec)
            let profileConfig = appState?.persisted.perAppProfiles[appKey]
            let rec = AppMobileAdaptationEngine.recommend(
                bundleID: spec.bundleID,
                appName: spec.appName,
                windowTitle: spec.windowTitle,
                sourceKind: spec.kind,
                profileOverride: profileConfig?.overrideProfile
            )
            let resolvedProfile = profileConfig?.overrideProfile
                ?? AppContextClassifier.classify(
                    bundleID: spec.bundleID,
                    appName: spec.appName,
                    windowTitle: spec.windowTitle
                ).profile
            let winID: UInt32 = spec.kind == .window ? (spec.windowID ?? 0) : 0
            let telemetry = winID != 0 ? mobileViewportCoordinator.lastTelemetry(for: winID) : nil
            let isDesktop = spec.kind != .window || spec.bundleID == MultiWindowCaptureManager.fullDesktopBundleID
            let resolvedStatus: String = {
                if !allowControl { return ViewportAdaptStatus.readOnlyMode.rawValue }
                if isDesktop { return ViewportAdaptStatus.fullDesktop.rawValue }
                if !AXIsProcessTrusted() { return ViewportAdaptStatus.permissionMissing.rawValue }
                return telemetry?.status.rawValue ?? ViewportAdaptStatus.snugExact.rawValue
            }()
            let resolvedReason: String? = {
                if !allowControl { return "只读观看模式：未移动桌面端原窗口，可在手机端使用局部聚焦查看" }
                if !AXIsProcessTrusted() && !isDesktop { return "宿主机未授予「辅助功能」权限，已建议手机端局部聚焦" }
                return telemetry?.reasonText
            }()
            let ext = OpenUUAdaptStateExt(
                pinId: session.id.uuidString,
                bundleId: spec.bundleID,
                profile: resolvedProfile.rawValue,
                useVirtualDisplay: useVD,
                splitPaneRatio: rec.splitPaneRatio,
                recommendedGesturePreset: rec.recommendedGesturePreset.rawValue,
                mobileStageFitActive: mobileViewportCoordinator.activeTargetWindowID != 0,
                supportsMobileStageFit: !isDesktop,
                adaptStatus: resolvedStatus,
                zoomSupported: telemetry?.zoomSupported ?? MobileZoomBook.isZoomable(spec.bundleID),
                recommendedSplitFocus: telemetry?.recommendedSplitFocus ?? (rec.splitPaneRatio != nil ? "right_chat" : nil),
                actualWindowWidth: telemetry?.actualWidth,
                actualWindowHeight: telemetry?.actualHeight,
                adaptReason: resolvedReason
            )
            if let payloadJSON = Self.encodeJSONString(ext) {
                _ = bridge.sendDingPinExt(kind: "adapt_state", payloadJSON: payloadJSON)
            }
        } else if let bid = openuuActiveBundleID,
                  !bid.isEmpty,
                  bid != MultiWindowCaptureManager.fullDesktopBundleID {
            let appName = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first?.localizedName ?? bid
            let appKey = bid.lowercased()
            let profileConfig = appState?.persisted.perAppProfiles[appKey]
            let rec = AppMobileAdaptationEngine.recommend(
                bundleID: bid,
                appName: appName,
                windowTitle: "",
                sourceKind: .window,
                profileOverride: profileConfig?.overrideProfile
            )
            let resolvedProfile = profileConfig?.overrideProfile
                ?? AppContextClassifier.classify(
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
                useVirtualDisplay: useVD,
                splitPaneRatio: rec.splitPaneRatio,
                recommendedGesturePreset: rec.recommendedGesturePreset.rawValue,
                mobileStageFitActive: targetWinID != 0,
                supportsMobileStageFit: true,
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
                useVirtualDisplay: false,
                splitPaneRatio: nil,
                recommendedGesturePreset: CompanionGesturePreset.trackpad.rawValue,
                mobileStageFitActive: false,
                supportsMobileStageFit: false,
                adaptStatus: ViewportAdaptStatus.fullDesktop.rawValue,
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

    private func pushOpenUUWatchedAppList(includeInstalled: Bool = true) {
        guard let bridge = openuuBridge else { return }
        let watchedSessions = (appState?.companionSessions ?? []).filter { session in
            let kind = session.controller.currentSpec().kind
            return kind != .display && kind != .pinnedDesktop
        }
        let fallbackWatched: [(bundleID: String, name: String, pid: pid_t)] = watchedSessions.compactMap { session in
            let spec = session.controller.currentSpec()
            let key = spec.bundleID.isEmpty ? spec.appName : spec.bundleID
            guard !key.isEmpty else { return nil }
            let pid = pid_t(max(0, resolveTargetPID(for: session, spec: spec) ?? 0))
            return (key, spec.appName, pid)
        }
        let summaries = hostAppLibraryCatalog.buildAppList(
            includeInstalled: includeInstalled,
            watchedFallbackApps: fallbackWatched,
            zoomSummaryProvider: { [weak self] bid in
                self?.mobileViewportCoordinator.zoomSummary(for: bid) ?? (false, 0)
            },
            iconProvider: { [weak self] bid, pid in
                self?.cachedIconBase64(forBundleID: bid, pid: pid)
            }
        )
        bridge.sendAppList(summaries)
    }

    private func enqueueOpenUUSessionEvent(_ event: ControlEventMessage) {
        // Restoring a window can suspend. Keep the next start from racing that restore.
        openuuSessionEvents.append(event)
        guard openuuSessionTask == nil else { return }
        openuuSessionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, !self.openuuSessionEvents.isEmpty {
                let event = self.openuuSessionEvents.removeFirst()
                await self.handleOpenUUControlEvent(event)
            }
            if !Task.isCancelled { self?.openuuSessionTask = nil }
        }
    }

    private func cancelOpenUUSessionEvents() {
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
            openuuLinkMode = modeRaw
            openuuLinkRTTMs = rtt
            openuuCaptureManager?.networkTier = tier
            openuuCaptureManager?.linkRTTMs = rtt

        case "stream_quality":
            let qMode = StreamQualityMode(rawValue: evt.quality_mode ?? 0) ?? .auto
            let hevcUnsupported = evt.hevc_unsupported ?? false
            let cfg = ClientStreamQualityConfig(
                mode: qMode,
                maxLongEdge: Int(evt.max_long_edge ?? 0),
                maxFPS: Int(evt.max_fps ?? 0),
                maxBitrateKbps: Int(evt.max_bitrate_kbps ?? 0),
                preferHEVC: (evt.prefer_hevc ?? false) && !hevcUnsupported,
                hevcUnsupported: hevcUnsupported
            )
            openuuCaptureManager?.clientQuality = cfg
            refreshOpenUUDiagState()

        case "congestion_hint":
            openuuCaptureManager?.handleCongestion(windowID: evt.window_id ?? 0)

        case "list_apps_req":
            pushOpenUUWatchedAppList(includeInstalled: evt.include_installed ?? true)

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
            pushOpenUUWatchedAppList(includeInstalled: true)

        case "start_session":
            lastInputBundle = nil
            stopSessionVDTeardownTask?.cancel()
            stopSessionVDTeardownTask = nil
            let bid = evt.bundle_id ?? ""
            guard !bid.isEmpty else { return }
            mobileViewportCoordinator.stopViewportFitting()
            openuuCaptureManager?.isRelocationPaused = false
            if bid == MultiWindowCaptureManager.fullDesktopBundleID {
                await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
                await mobileViewportCoordinator.restoreAllNowVerified(reason: "switch_full_desktop", forceRestoreGeometry: true)
                guard !Task.isCancelled else { return }
                openuuActiveWatchPinID = nil
                openuuActiveBundleID = MultiWindowCaptureManager.fullDesktopBundleID
                openuuInjector.magneticSnapEnabled = false
                pushOpenUUAdaptState(for: nil)
                await openuuCaptureManager?.addSharedApp(bundleID: bid, requestedWindowID: evt.window_id ?? 0)
                refreshOpenUUDiagState()
            } else {
                let matchedSession = appState?.companionSessions.first { session in
                    let spec = session.controller.currentSpec()
                    return spec.kind == .window && spec.bundleID == bid && spec.windowID == evt.window_id && (evt.window_id ?? 0) != 0
                }
                openuuActiveWatchPinID = matchedSession?.id
                openuuActiveBundleID = bid
                openuuInjector.magneticSnapEnabled = true
                if allowControl && openuuCaptureManager?.useVirtualDisplayMode == true {
                    await prepareDedicatedDisplay()
                    guard !Task.isCancelled else { return }
                }
                pushOpenUUAdaptState(for: matchedSession)
                await openuuCaptureManager?.addSharedApp(bundleID: bid, requestedWindowID: evt.window_id ?? 0)
                refreshOpenUUDiagState()
            }

        case "stop_session":
            let winID = evt.window_id ?? 0
            let focused = openuuCaptureManager?.mobileFocusWindowID
            if winID == 0 || focused == nil || focused == winID {
                openuuInjector.releaseRemoteInput()
            }
            if winID == 0 {
                sharedTargets.removeAll()
                refreshAccessNotice()
                mobileViewportCoordinator.stopViewportFitting()
                openuuActiveWatchPinID = nil
                openuuActiveBundleID = nil
                lastMobileVirtualDisplaySize = nil
                await openuuCaptureManager?.stopAll()
                await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
                await mobileViewportCoordinator.restoreAllNowVerified(reason: "stop_session_all", forceRestoreGeometry: true)
                guard !Task.isCancelled else { return }
                scheduleDebouncedStopSessionVDTeardown()
            } else {
                await openuuCaptureManager?.stopWindow(windowID: winID)
                await openuuVirtualDisplay.returnWindowToMainDisplay(windowID: CGWindowID(winID))
                await mobileViewportCoordinator.restoreWindowNowVerified(winID, forceRestoreGeometry: true)
                guard !Task.isCancelled else { return }
                if (openuuCaptureManager?.activeStreamCount ?? 0) == 0 {
                    scheduleDebouncedStopSessionVDTeardown()
                }
            }
            refreshOpenUUDiagState()

        case "mobile_viewport":
            guard allowControl else { return }
            let targetID = evt.target_window_id ?? 0
            let changesWindow = evt.enabled == true && evt.force_restore_all != true
            if changesWindow && dedicatedDisplayFailed { return }
            if changesWindow && openuuCaptureManager?.acceptsMobileViewport(windowID: targetID) != true { return }
            if evt.force_restore_all == true {
                lastMobileVirtualDisplaySize = nil
            } else if evt.enabled == true {
                let vdSize = VirtualDisplayLayoutPolicy.preferredVirtualDisplaySize(
                    canvasWidthPt: CGFloat(evt.canvas_width_pt ?? 0),
                    canvasHeightPt: CGFloat(evt.canvas_height_pt ?? 0),
                    preferredBaseWidth: evt.preferred_base_width ?? 0,
                    deviceKind: evt.device_kind ?? "phone"
                )
                lastMobileVirtualDisplaySize = vdSize
                if openuuCaptureManager?.useVirtualDisplayMode == true,
                   openuuVirtualDisplay.isActive,
                   let vdSize,
                   openuuVirtualDisplay.reconfigureIfNeeded(preferredLogicalSize: vdSize) {
                    try? await Task.sleep(for: .milliseconds(120))
                }
            } else {
                lastMobileVirtualDisplaySize = nil
            }
            if changesWindow && openuuCaptureManager?.acceptsMobileViewport(windowID: targetID) != true { return }
            await mobileViewportCoordinator.applyViewport(
                enabled: evt.enabled ?? false,
                canvasWidthPt: evt.canvas_width_pt ?? 0,
                canvasHeightPt: evt.canvas_height_pt ?? 0,
                devicePixelRatio: evt.device_pixel_ratio ?? 2.0,
                preferredBaseWidth: evt.preferred_base_width ?? 0,
                deviceKind: evt.device_kind ?? "phone",
                targetWindowID: targetID,
                fontZoomDelta: evt.font_zoom_delta ?? 0,
                hasDefaultZoomOverride: evt.has_default_zoom_override ?? false,
                defaultZoomSteps: evt.default_zoom_steps ?? 0,
                heightOverflowPolicy: evt.height_overflow_policy ?? 0,
                deferRestoreUntilDisconnect: evt.defer_restore_until_disconnect ?? false,
                hasDisconnectGraceOverride: evt.has_disconnect_grace_override ?? false,
                disconnectGraceSecs: evt.disconnect_grace_secs ?? 0,
                forceRestoreAll: evt.force_restore_all ?? false
            )
            let activeSession = openuuActiveWatchPinID.flatMap { id in appState?.companionSessions.first(where: { $0.id == id }) }
            pushOpenUUAdaptState(for: activeSession)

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
                let url = URL(fileURLWithPath: path)
                enqueueOpenUUDroppedFile(windowID: evt.window_id ?? 0, fileURL: url)
            }

        case "dingpin_ext":
            await handleOpenUUDingPinExtension(kind: evt.kind ?? "", payloadJSON: evt.payload_json ?? "{}")

        default:
            guard allowControl else { return }
            if let id = evt.window_id, let bundle = sharedTargets[id], bundle != lastInputBundle {
                lastInputBundle = bundle
                refreshAccessNotice()
            }
            openuuInjector.handleControlEvent(evt)
        }
    }

    private func syncStudio(force: Bool, request: String? = nil) {
        guard openuuClientConnected, !accessPaused, allowControl, let host = appState,
              host.canUseMainFeatures, !host.isHostScreenLocked else {
            if studio.connected {
                studio.disconnect()
                _ = openuuBridge?.sendDingPinExt(kind: "workspace_studio_state", payloadJSON: "{}")
            }
            return
        }
        studio.sync(host, force: force, request: request, device: remoteDevice) { [weak self] snapshot in
            guard let payload = Self.encodeJSONString(snapshot) else { return }
            _ = self?.openuuBridge?.sendDingPinExt(kind: "workspace_studio_state", payloadJSON: payload)
        }
    }

    private func followResult(_ status: String) {
        pushPinsUpdate(force: true)
        _ = openuuBridge?.sendDingPinExt(kind: "workspace_follow_result", payloadJSON: "{\"status\":\"\(status)\"}")
    }

    func answerShareRequest(_ request: ShareRequest, accept: Bool) {
        guard pendingShare?.id == request.id else { return }
        pendingShare = nil
        guard accept, allowControl, openuuClientConnected, !accessPaused, request.expires > Date(),
              let state = appState, !state.isHostScreenLocked,
              let run = state.bots.runs.first(where: { $0.id == request.runID }), run.targets == request.windows,
              !run.finishing else { followResult("declined"); return }
        run.setPhoneSharing(true)
        followResult(run.phoneSyncEnabled ? "shared" : "unavailable")
    }

    private func mobileFollow(_ command: OpenUUDingPinExtIncoming?) {
        guard let command, allowControl, openuuClientConnected, !accessPaused, let state = appState,
              state.canUseMainFeatures else { followResult("unavailable"); return }
        let center = state.bots
        if command.actionKind == "request" {
            if !state.isHostScreenLocked, let id = command.botId.flatMap(UUID.init(uuidString:)),
               let run = center.runs.first(where: { $0.id == id }), !run.finishing, run.phoneSyncEnabled {
                followResult("shared")
            } else {
                followResult("unavailable")
            }
            return
        }
        guard let id = command.pinId.flatMap(UUID.init(uuidString:)),
              let pin = state.companionSessions.first(where: { $0.id == id }) else { followResult("unavailable"); return }
        switch command.actionKind {
        case "start":
            guard !state.isHostScreenLocked, state.hasScreenRecordingPermission(),
                  let profile = center.phonePreset(pin, keyword: command.keyword ?? ""),
                  let run = center.start(profile, pins: [pin], host: state, focus: ""), !run.paused else {
                followResult("unavailable"); return
            }
            followResult("started")
        case "unshare":
            guard let run = center.sharedRun(id), run.id.uuidString == command.botId, !run.finishing else {
                followResult("unavailable"); return
            }
            run.setPhoneSharing(false)
            followResult("unshared")
        default: return
        }
    }

    private func handleOpenUUDingPinExtension(kind: String, payloadJSON: String) async {
        let incoming = (payloadJSON.data(using: .utf8)).flatMap {
            try? JSONDecoder().decode(OpenUUDingPinExtIncoming.self, from: $0)
        }

        switch kind {
        case "watch_request_snapshot":
            syncStudio(force: true)
            appState?.wakeDisplayForRemote()
            pushPinsUpdate(force: true)
            pushMonitorThumbnails(force: true)
            pushListenState(force: true)
            pushOpenUUPrivacyState()

        case "workspace_studio":
            syncStudio(force: true, request: payloadJSON)

        case "workspace_previews":
            if let incoming { shareWindowPreviews(incoming) }

        case "request_app_library":
            pushOpenUUWatchedAppList(includeInstalled: incoming?.includeInstalled ?? true)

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
            pushOpenUUWatchedAppList(includeInstalled: true)

        case "watch_ack_alert":
            if let rawID = incoming?.pinId, let pinUUID = UUID(uuidString: rawID) {
                appState?.acknowledgeAlert(for: pinUUID, reDockCurrent: false)
                pushPinsUpdate(force: true)
            }

        case "watch_list_candidates":
            guard let snapshot = try? await WindowDiscovery.fetchSelectableTargets() else { return }
            let selfBundle = Bundle.main.bundleIdentifier ?? "app.tally.desktop"
            let existingWinIDs = Set(
                (appState?.companionSessions ?? []).compactMap { session -> UInt32? in
                    let spec = session.controller.currentSpec()
                    return spec.kind == .window ? spec.windowID : nil
                }
            )
            let dtos: [OpenUUCandidateWindowDTO] = snapshot.windows.compactMap { win in
                if win.bundleID == selfBundle { return nil }
                if win.appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
                let icon = cachedIconBase64(forBundleID: win.bundleID, pid: win.processID)
                let title = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return OpenUUCandidateWindowDTO(
                    windowId: win.windowID,
                    bundleId: win.bundleID,
                    appName: win.appName,
                    title: title.isEmpty ? win.appName : title,
                    iconBase64: icon,
                    alreadyPinned: existingWinIDs.contains(win.windowID)
                )
            }
            if let payloadJSON = Self.encodeJSONString(OpenUUCandidateWindowsExt(windows: Array(dtos.prefix(60)))) {
                _ = openuuBridge?.sendDingPinExt(kind: "watch_candidates", payloadJSON: payloadJSON)
            }

        case "watch_pin_window":
            guard allowControl, let appState, let targetWinID = incoming?.windowId else { return }
            if let existing = appState.companionSessions.first(where: {
                let s = $0.controller.currentSpec()
                return s.kind == .window && s.windowID == targetWinID
            }) {
                pushPinsUpdate(force: true)
                if let payloadJSON = Self.encodeJSONString(OpenUUPinCreatedExt(pinId: existing.id.uuidString)) {
                    _ = openuuBridge?.sendDingPinExt(kind: "watch_pin_created", payloadJSON: payloadJSON)
                }
                return
            }
            guard let snapshot = try? await WindowDiscovery.fetchSelectableTargets(),
                  let win = snapshot.windows.first(where: { $0.windowID == targetWinID })
            else { return }
            appState.pinWindow(win, targetMode: appState.persisted.remoteCreatedPinsStartMinimized ? .clothesline : nil)
            try? await Task.sleep(for: .milliseconds(200))
            let created = appState.companionSessions.first {
                let s = $0.controller.currentSpec()
                return s.kind == .window && s.windowID == targetWinID && s.bundleID == win.bundleID
            }
            pushPinsUpdate(force: true)
            pushMonitorThumbnails(force: true)
            if let created, let payloadJSON = Self.encodeJSONString(OpenUUPinCreatedExt(pinId: created.id.uuidString)) {
                _ = openuuBridge?.sendDingPinExt(kind: "watch_pin_created", payloadJSON: payloadJSON)
            }

        case "watch_close_pin":
            guard allowControl, let rawID = incoming?.pinId, let pinUUID = UUID(uuidString: rawID) else { return }
            appState?.closePin(pinUUID)
            pushPinsUpdate(force: true)
            pushListenState(force: true)

        case "watch_toggle":
            guard allowControl,
                  let appState,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let session = appState.companionSessions.first(where: { $0.id == pinUUID })
            else { return }
            let wantOn = incoming?.enabled ?? !session.record.watchConfig.hasAnyActiveRule
            appState.setWatchEnabled(wantOn, for: pinUUID)
            pushPinsUpdate(force: true)

        case "workspace_follow":
            mobileFollow(incoming)

        case "workspace_task":
            guard allowControl, let appState, let incoming, let id = incoming.pinId.flatMap(UUID.init(uuidString:)),
                  let session = appState.companionSessions.first(where: { $0.id == id }) else { return }
            let work = session.workspace
            var options = work.options
            let value = incoming.question ?? ""
            if let action = incoming.actionKind, action.hasPrefix("bot"), let key = UUID(uuidString: value) {
                appState.bots.mobile(action, id: key, text: String((incoming.newName ?? "").prefix(600)), pin: session, host: appState)
                pushPinsUpdate(force: true)
                return
            }
            switch incoming.actionKind {
            case "task":
                guard let kind = LiveTaskKind(rawValue: value) else { return }
                options.select(kind)
            case "trigger":
                guard let trigger = ReplyTrigger(rawValue: value) else { return }
                options.trigger = trigger
                if trigger == .name { options.name = String((incoming.newName ?? "").prefix(60)) }
            case "endOnly": options.endOnly = incoming.enabled == true
            case "agent": work.agentSelected = incoming.enabled == true
            case "watch":
                guard work.watching else { return }
                appState.setWorkspaceWatch(session, ai: incoming.enabled == true, keyword: incoming.keyword.map { String($0.prefix(128)) })
            case "suggest": appState.suggestReply(session)
            case "dismiss": work.reply?.cancel(); work.prompt = ""; work.suggestion = ""; work.citations = []
            case "summary": session.listenCoordinator?.summarizeMeeting()
            case "once": appState.askWatchAgent(for: id, question: value.isEmpty ? "解释当前画面" : value, once: true)
            case "material":
                guard let key = work.materialIDs[value] else { return }
                if incoming.enabled == true { work.excludedMaterials.remove(key) } else { work.excludedMaterials.insert(key) }
                appState.changeLiveOptions(options, session: session, refresh: true)
            default: return
            }
            if options != work.options { appState.changeLiveOptions(options, session: session) }
            pushPinsUpdate(force: true)

        case "workspace_read_items":
            guard allowControl, let appState, let id = incoming?.pinId.flatMap(UUID.init(uuidString:)),
                  appState.companionSessions.contains(where: { $0.id == id }),
                  let ids = incoming?.entryIds, !ids.isEmpty, ids.count <= 120 else { return }
            let requested = Set(ids)
            let entry = appState.watchHubStore.entries.first { $0.id == id }
            let sharedIDs = Set((entry?.remoteTimeline(control: true) ?? []).map(\.id)).intersection(requested)
            for item in entry?.sharedTimeline ?? [] where sharedIDs.contains(item.id) {
                appState.watchHubStore.markRead(pinID: id, entryID: item.id)
            }
            var visible = Set<UUID>()
            if let run = appState.bots.sharedRun(id), !run.finishing, run.id.uuidString == incoming?.botId {
                for item in run.artifact.pending where item.pinID == id && requested.contains("wr-" + item.id.uuidString) {
                    visible.insert(item.id)
                }
            }
            // Finished tasks have no live bot ID. Only accept events still in this pin's shared timeline.
            if !sharedIDs.isEmpty {
                for file in appState.bots.records {
                    for item in file.pending where item.pinID == id && sharedIDs.contains("wr-" + item.id.uuidString) {
                        visible.insert(item.id)
                    }
                }
            }
            appState.bots.updateInbox(visible)
            appState.syncWatchUnreadBadgesToPanels()
            appState.refreshSpatialHUDs()
            pushPinsUpdate()

        case "workspace_end", "workspace_stop_reply", "workspace_read", "workspace_read_item":
            guard allowControl, let appState, let id = incoming?.pinId.flatMap(UUID.init(uuidString:)),
                  let pin = appState.companionSessions.first(where: { $0.id == id }) else { return }
            if kind == "workspace_end" { appState.endWorkspace(id) }
            else if kind == "workspace_stop_reply" { appState.companionAgentRuntime.stopStreaming(for: id) }
            else {
                if kind == "workspace_read_item" {
                    guard let entryID = incoming?.entryId,
                          let entry = appState.watchHubStore.entries.first(where: { $0.id == id }),
                          !entry.localItemIDs.contains(entryID) else { return }
                    appState.watchHubStore.markRead(pinID: id, entryID: entryID)
                } else if let entry = appState.watchHubStore.entries.first(where: { $0.id == id }) {
                    for entryID in entry.unreadIDs.subtracting(entry.localItemIDs) {
                        appState.watchHubStore.markRead(pinID: id, entryID: entryID)
                    }
                    appState.acknowledgeUnreadAlerts(forBundleID: pin.controller.currentSpec().bundleID, pinID: id)
                } else {
                    appState.acknowledgeUnreadAlerts(forBundleID: pin.controller.currentSpec().bundleID, pinID: id)
                }
                pin.unreadAlertCount = appState.watchHubStore.entries.first { $0.id == id }?.unreadCount ?? 0
                appState.syncWatchUnreadBadgesToPanels()
                appState.refreshSpatialHUDs()
            }
            pushPinsUpdate(force: true)

        case "watch_update_rule":
            guard allowControl,
                  let appState,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let session = appState.companionSessions.first(where: { $0.id == pinUUID })
            else { return }
            var cfg = session.record.watchConfig
            if let v = incoming?.errorAnomalyEnabled { cfg.errorAnomalyEnabled = v }
            if let v = incoming?.awaitingConfirmationEnabled { cfg.awaitingConfirmationEnabled = v }
            if let v = incoming?.numericOrKeywordEnabled { cfg.numericOrKeywordEnabled = v }
            if let v = incoming?.keyword { cfg.keyword = v }
            if let v = incoming?.idleCompletionEnabled { cfg.idleCompletionEnabled = v }
            if let v = incoming?.aiVisionEnabled { cfg.aiVision.isEnabled = v }
            if let v = incoming?.aiPrompt { cfg.aiVision.customPrompt = v }
            appState.updateWatchConfig(cfg, for: pinUUID)
            pushPinsUpdate(force: true)

        case "watch_ai_analyze_once":
            guard allowControl, let rawID = incoming?.pinId, let pinUUID = UUID(uuidString: rawID) else { return }
            appState?.triggerManualAIWatchAnalysis(for: pinUUID)
            try? await Task.sleep(for: .milliseconds(350))
            pushPinsUpdate(force: true)

        case "watch_agent_ask":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let q = incoming?.question?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !q.isEmpty
            else { return }
            appState?.askWatchAgent(for: pinUUID, question: q, setAsPersistentGoal: incoming?.setAsGoal ?? false,
                                    attachFrame: incoming?.attachFrame ?? true)
            pushPinsUpdate(force: true)

        case "watch_skill_select":
            guard allowControl,
                  let appState,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let skillId = incoming?.skillId,
                  let preset = AIVisionStrategyPreset(rawValue: skillId),
                  let session = appState.companionSessions.first(where: { $0.id == pinUUID })
            else { return }
            var cfg = session.record.watchConfig
            cfg.aiVision.strategyPreset = preset
            appState.updateWatchConfig(cfg, for: pinUUID)
            if incoming?.saveAsAppDefault == true {
                appState.saveDefaultWatchStrategy(cfg, forSpec: session.record.source)
            }
            pushPinsUpdate(force: true)

        case "listen_skill_select":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let skillId = incoming?.skillId,
                  let coord = appState?.ensureListenEntryFromRemote(for: pinUUID)
            else { return }
            if let mode = coord.allAvailableModes.first(where: { $0.id == skillId }) {
                coord.selectMode(mode)
            }
            pushListenState(force: true)

        case "listen_quick_action":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let actionKind = incoming?.actionKind,
                  let coord = appState?.ensureListenEntryFromRemote(for: pinUUID)
            else { return }
            switch actionKind {
            case "listen_answer":
                coord.triggerQuickAction(.answerNow)
            case "listen_explain":
                coord.triggerQuickAction(.explainScreen)
            case "listen_catchup":
                coord.triggerQuickAction(.catchUpMissed)
            case "listen_followup":
                coord.triggerQuickAction(.suggestFollowUp)
            case "listen_summarize":
                coord.summarizeMeeting()
            case "listen_capture_frame":
                coord.captureScreenContextFrame()
                try? await Task.sleep(for: .milliseconds(350))
            default:
                break
            }
            pushListenState(force: true)

        case "listen_toggle":
            guard allowControl, let pinUUID = incoming?.pinId.flatMap(UUID.init(uuidString:)) else { return }
            appState?.toggleListenFromRemote(pinID: pinUUID, enabled: incoming?.enabled)
            try? await Task.sleep(for: .milliseconds(120))
            pushListenState(force: true)
            pushPinsUpdate(force: true)

        case "listen_select":
            if let rawID = incoming?.pinId, let pinUUID = UUID(uuidString: rawID) {
                _ = appState?.ensureListenEntryFromRemote(for: pinUUID)
                appState?.listenHubStore.select(pinID: pinUUID)
                pushListenState(force: true)
            }

        case "listen_config":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let coord = appState?.ensureListenEntryFromRemote(for: pinUUID)
            else { return }
            if let mic = incoming?.micEnabled {
                _ = await coord.setMicrophoneEnabled(mic)
            }
            if let auto = incoming?.autoAnswerEnabled, coord.autoAnswerEnabled != auto {
                coord.toggleAutoAnswer()
            }
            pushListenState(force: true)

        case "listen_summarize":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let coord = appState?.ensureListenEntryFromRemote(for: pinUUID)
            else { return }
            coord.summarizeMeeting()
            pushListenState(force: true)

        case "listen_ask":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let q = incoming?.question?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !q.isEmpty,
                  let coord = appState?.ensureListenEntryFromRemote(for: pinUUID)
            else { return }
            coord.customQuestionText = q
            coord.submitCustomQuestion()
            pushListenState(force: true)

        case "listen_rename_speaker":
            guard allowControl,
                  let rawID = incoming?.pinId,
                  let pinUUID = UUID(uuidString: rawID),
                  let newName = incoming?.newName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !newName.isEmpty,
                  let coord = appState?.ensureListenEntryFromRemote(for: pinUUID)
            else { return }
            let targetEntry: TranscriptEntry? = if let entryRaw = incoming?.entryId,
                                                   let entryUUID = UUID(uuidString: entryRaw) {
                coord.entries.first(where: { $0.id == entryUUID })
            } else {
                coord.entries.last(where: { $0.speaker == .window })
            }
            if let targetEntry {
                coord.renameRemoteSpeaker(clusterID: targetEntry.speakerClusterID, entryID: targetEntry.id, newName: newName)
            }
            pushListenState(force: true)

        case "privacy_toggle":
            guard allowControl else {
                pushOpenUUPrivacyState(messageOverride: "当前为只读观看模式")
                return
            }
            let wantEnabled = incoming?.enabled ?? !privacyCurtainManager.isActive
            let lockOnExit = incoming?.lockOnExit ?? true
            if wantEnabled {
                let excludeID = openuuVirtualDisplay.displayID != 0 ? openuuVirtualDisplay.displayID : stageManager.activeDisplayID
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
            appState?.wakeDisplayForRemote()
            pushPinsUpdate(force: true)
            pushOpenUUPrivacyState()
            lastActionToast = "已响应手机熄屏唤醒请求"

        case "keep_awake_toggle":
            guard allowControl else {
                pushOpenUUPrivacyState(messageOverride: "当前为只读观看模式")
                return
            }
            let wantKeepAwake = incoming?.enabled ?? !(appState?.persisted.manualKeepAwakeEnabled ?? false)
            appState?.setManualKeepAwake(wantKeepAwake)
            pushPinsUpdate(force: true)
            lastActionToast = wantKeepAwake ? "已开启 Mac 常亮防锁屏" : "已恢复系统默认休眠策略"

        case "adapt_config":
            guard allowControl else { return }
            let wantVD = incoming?.useVirtualDisplay ?? !(openuuCaptureManager?.useVirtualDisplayMode ?? false)
            if !dedicatedDisplayFailed, openuuCaptureManager?.useVirtualDisplayMode == wantVD,
               openuuVirtualDisplay.isActive == wantVD { return }
            dedicatedDisplayFailed = false
            openuuCaptureManager?.useVirtualDisplayMode = wantVD
            openuuCaptureManager?.isRelocationPaused = false
            if wantVD {
                stopSessionVDTeardownTask?.cancel()
                stopSessionVDTeardownTask = nil
                await prepareDedicatedDisplay()
                guard !Task.isCancelled else { return }
            } else {
                await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
                openuuInjector.setVirtualDisplayID(0)
                openuuVirtualDisplay.destroyVirtualDisplay()
                privacyCurtainManager.updateExcludedVirtualDisplay(stageManager.activeDisplayID)
                await mobileViewportCoordinator.restoreAllNowVerified(reason: "vd_toggle_off", forceRestoreGeometry: true)
            }
            await openuuCaptureManager?.syncNow()
            await openuuCaptureManager?.restartNormalEnginesForDisplayMove()
            if !dedicatedDisplayFailed { await mobileViewportCoordinator.refitActiveWindowForDisplayChange() }
            let activeSession = openuuActiveWatchPinID.flatMap { id in appState?.companionSessions.first(where: { $0.id == id }) }
            pushOpenUUAdaptState(for: activeSession)

        case "mobile_focus_window":
            if let id = incoming?.windowId {
                if (openuuCaptureManager?.mobileFocusWindowID ?? 0) != id {
                    openuuInjector.releaseRemoteInput()
                }
                openuuCaptureManager?.setMobileFocusWindow(id)
                if id != 0, let bundle = openuuActiveBundleID, bundle != MultiWindowCaptureManager.fullDesktopBundleID {
                    let matched = appState?.companionSessions.first { session in
                        let spec = session.controller.currentSpec()
                        return spec.kind == .window && spec.bundleID == bundle && spec.windowID == id
                    }
                    if matched?.id != openuuActiveWatchPinID {
                        openuuActiveWatchPinID = matched?.id
                        pushOpenUUAdaptState(for: matched)
                    }
                }
            }

        case "restore_all_windows":
            await restoreAllRemoteHostWindows()
            let activeSession = openuuActiveWatchPinID.flatMap { id in appState?.companionSessions.first(where: { $0.id == id }) }
            pushOpenUUAdaptState(for: activeSession)

        case "mobile_stage_fit":
            guard allowControl else { return }
            let wantFit = incoming?.enabled ?? (mobileViewportCoordinator.activeTargetWindowID == 0)
            if wantFit {
                let reqW = CGFloat(max(360, min(680, incoming?.targetWidth ?? 430)))
                let reqH = CGFloat(max(620, min(1100, incoming?.targetHeight ?? 840)))
                let session = openuuActiveWatchPinID.flatMap { id in appState?.companionSessions.first(where: { $0.id == id }) }
                let spec = session?.controller.currentSpec()
                let resolvedWinID = incoming?.windowId ?? spec?.windowID ?? 0
                if resolvedWinID != 0 {
                    await mobileViewportCoordinator.fitLegacyStageRect(windowID: resolvedWinID, width: reqW, height: reqH)
                }
            } else {
                mobileViewportCoordinator.restoreAllNow(reason: "legacy_stage_fit_off")
            }
            let activeSession = openuuActiveWatchPinID.flatMap { id in appState?.companionSessions.first(where: { $0.id == id }) }
            pushOpenUUAdaptState(for: activeSession)

        case "exit_fullscreen_for_snug":
            guard allowControl else { return }
            let activeSession = openuuActiveWatchPinID.flatMap { id in appState?.companionSessions.first(where: { $0.id == id }) }
            let targetWinID = incoming?.windowId
                ?? (activeSession?.controller.currentSpec().windowID)
                ?? mobileViewportCoordinator.activeTargetWindowID
            if targetWinID != 0 {
                _ = await mobileViewportCoordinator.exitFullscreenIfRequested(windowID: targetWinID)
            }
            pushOpenUUAdaptState(for: activeSession)

        case "touch_native_config":
            guard allowControl else { return }
            openuuInjector.magneticSnapEnabled = incoming?.magneticSnapEnabled ?? true

        case "start_watch_pin_remote":
            guard let rawID = incoming?.pinId else { return }
            guard let pinUUID = UUID(uuidString: rawID),
                  let session = appState?.companionSessions.first(where: { $0.id == pinUUID }) else {
                if let response = Self.encodeJSONString(["pinId": rawID]) {
                    _ = openuuBridge?.sendDingPinExt(kind: "session_target_unavailable", payloadJSON: response)
                }
                return
            }
            stopSessionVDTeardownTask?.cancel()
            stopSessionVDTeardownTask = nil
            mobileViewportCoordinator.stopViewportFitting()
            appState?.wakeDisplayForRemote()
            openuuActiveWatchPinID = session.id
            let spec = session.controller.currentSpec()
            let isDesktop = (spec.kind == .display || spec.kind == .pinnedDesktop)
            openuuActiveBundleID = isDesktop ? MultiWindowCaptureManager.fullDesktopBundleID : spec.bundleID
            openuuInjector.magneticSnapEnabled = !isDesktop
            if isDesktop {
                await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
                guard !Task.isCancelled else { return }
                await mobileViewportCoordinator.restoreAllNowVerified(reason: "switch_desktop_pin", forceRestoreGeometry: true)
            }
            let targetBundleID = isDesktop ? MultiWindowCaptureManager.fullDesktopBundleID : spec.bundleID

            if !isDesktop && allowControl {
                dedicatedDisplayFailed = false
                let wantVD = incoming?.useVirtualDisplay ?? (openuuCaptureManager?.useVirtualDisplayMode ?? true)
                openuuCaptureManager?.useVirtualDisplayMode = wantVD
                if wantVD {
                    await prepareDedicatedDisplay()
                    guard !Task.isCancelled else { return }
                } else {
                    await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
                    guard !Task.isCancelled else { return }
                    openuuInjector.setVirtualDisplayID(0)
                    openuuVirtualDisplay.destroyVirtualDisplay()
                    privacyCurtainManager.updateExcludedVirtualDisplay(stageManager.activeDisplayID)
                    await mobileViewportCoordinator.restoreAllNowVerified(reason: "vd_toggle_off_pin", forceRestoreGeometry: true)
                }
            }

            guard !Task.isCancelled else { return }
            pushOpenUUAdaptState(for: isDesktop ? nil : session)
            await openuuCaptureManager?.addSharedApp(bundleID: targetBundleID, requestedWindowID: spec.windowID ?? 0)

        default:
            break
        }
    }

    private func enqueueOpenUUDroppedFile(windowID: UInt32, fileURL: URL) {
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
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects(urls as [NSURL])
                self.openuuClipboard.ignoreCurrentPasteboardChange(forFiles: urls)
                self.openuuInjector.pasteDroppedFiles(windowID: CGWindowID(windowID), fileURLs: urls)
                self.lastActionToast = "已将 \(urls.count) 个文件注入远控窗口"
            }
        }
    }

    private func restoreMobileStageFitWindows() {
        mobileViewportCoordinator.restoreAllNow(reason: "legacy_restore")
    }

    public func restoreAllRemoteHostWindows() async {
        let virtualResult = await openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
        let viewportResult = await mobileViewportCoordinator.restoreAllNowVerified(reason: "manual_restore", forceRestoreGeometry: true)
        let result = virtualResult.merging(viewportResult)
        if result.ledgerUnavailable {
            lastActionToast = L10n.tr("remote.restore_ledger_unavailable", default: "Some saved window positions could not be read.")
        } else if result.restored.isEmpty && result.pending.isEmpty {
            lastActionToast = L10n.tr("remote.restore_none", default: "No windows to restore.")
        } else if result.pending.isEmpty {
            lastActionToast = L10n.format("remote.restore_done", default: "Windows restored: %d.", result.restored.count)
        } else {
            lastActionToast = L10n.format("remote.restore_partial", default: "Windows restored: %d. Still pending: %d.",
                                          result.restored.count, result.pending.count)
        }
    }

    private func scheduleDebouncedStopSessionVDTeardown() {
        stopSessionVDTeardownTask?.cancel()
        stopSessionVDTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled, let self else { return }
            guard (self.openuuCaptureManager?.activeStreamCount ?? 0) == 0 else { return }
            await self.openuuVirtualDisplay.returnAllWindowsToMainDisplayVerified()
            guard !Task.isCancelled, (self.openuuCaptureManager?.activeStreamCount ?? 0) == 0 else { return }
            self.openuuInjector.setVirtualDisplayID(0)
            self.openuuVirtualDisplay.destroyVirtualDisplay()
            self.privacyCurtainManager.updateExcludedVirtualDisplay(self.stageManager.activeDisplayID)
        }
    }

    func remoteDisplayDidSleep() {
        guard openuuClientConnected else { return }
        openuuCaptureManager?.displayDidSleep()
    }

    func remoteDisplayDidWake() {
        guard openuuClientConnected else { return }
        openuuCaptureManager?.displayDidWake()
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

    public func cancelLinkDiagnosis() {
        linkDiagnosticsCoordinator.cancel(bridge: openuuBridge)
    }

    public func copyDiagDirectRules() {
        linkDiagnosticsCoordinator.copyDirectRules(
            coordURL: "",
            relayURL: "",
            enablePublicFallback: false
        )
    }

    public func copyDiagProxyAIPrompt() {
        linkDiagnosticsCoordinator.copyProxyAIPrompt(
            coordURL: "",
            relayURL: "",
            enablePublicFallback: false
        )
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
