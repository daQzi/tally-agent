import OSLog
import CryptoKit
import Foundation
import Observation
import UIKit
import UserNotifications

public enum MobileMainRoute: Equatable, Sendable {
    case pairing
    case home
    case remote
}

public enum MobileDetailTab: String, CaseIterable, Sendable {
    case watch
    case listen
}

@MainActor
@Observable
public final class MobileSessionViewModel {
    // Navigation & Intro
    public var route: MobileMainRoute = .pairing
    public var selectedPinDetailID: String?
    var workspaceDrafts: [String: String] = [:]
    var workspaceSkills: [String: String] = [:]
    public var detailTab: MobileDetailTab = .watch

    // Connection & Discovery
    public var connectionPhase: ConnectionPhase = .idle {
        didSet {
            guard oldValue != connectionPhase else { return }
            let phase: String
            switch connectionPhase {
            case .idle: phase = "idle"
            case .connecting: phase = "connecting"
            case .connected: phase = "connected"
            case .error: phase = "error"
            }
            connectionLog.append("\(ISO8601DateFormatter().string(from: Date())) connection=\(phase)")
            if connectionLog.count > 80 { connectionLog.removeFirst() }
        }
    }
    public var showsPairingPinPrompt = false
    public var connectionProgress: ConnectionProgressState?
    public var relayProPrompt: RelayProPromptState?
    private var lastCloudConnectFailure: CloudConnectFailureKind = .none
    public var hostName: String = ""
    public var linkQuality = LinkQualityState()
    public var discoveredPeers: [DiscoveredPeerModel] = []
    public private(set) var isDiscoveringNearby = false
    public private(set) var isNearbyScanStarting = false
    public private(set) var isRefreshingDevices = false
    public var savedDevices: [DeviceBookEntry] = []
    private(set) var otherUnread: [String: Int] = [:]
    public var probeResults: [String: DeviceProbeResultModel] = [:]
    public private(set) var directOnlyNoRelay = false
    public var autoReconnectLastHost: Bool = false
    public var appearanceMode: AppAppearanceMode = .system
    public var updateChannel: UpdateChannel = .stable
    public var updateState: MobileUpdateCheckState = .idle

    // Host Snapshot State
    public var allowControl: Bool = true {
        willSet { if !newValue { releasePointer(); clearWindowPreviews() } }
    }
    private var hevcFailedThisSession = false
    public var watchedPins: [CompanionPinSummary] = []
    var follows: [FollowStatus]?
    public var remoteApps: [RemoteAppSummary] = []
    public var rightClickArmed: Bool = false
    public var pinThumbnails: [String: RemotePinThumbnail] = [:]
    public var watchRules: [String: DingPinWatchRuleState] = [:]
    public var candidateWindows: [DingPinCandidateWindow] = []
    public var hostScreenLocked: Bool = false
    public var keepAwakeActive: Bool = false

    // Cloud Account & Agent Companion State
    public let cloudAccount = CloudAccountStore()
    public var agentHookSessions: [MobileAgentHookSession] = []

    // Privacy & Adapt State
    public var privacyCurtainEnabled: Bool = false
    public var privacyLockOnExit: Bool = true
    public var privacyStatusMessage: String = ""
    public var activeAdaptState: DingPinAdaptState = .empty
    public var splitFocus: SplitFocusMode = .rightChat

    // Remote Stream & Input State
    public var windowTopology: [WindowTopologyItem] = []
    public var activeWindowId: UInt32 = 0 {
        willSet { if newValue != activeWindowId { releasePointer() } }
        didSet {
            guard oldValue != activeWindowId else { return }
            rightClickArmed = false
            touchMode = Self.savedTouchMode(for: activeWindowId)
            if connectionPhase.isConnected {
                sendExt("mobile_focus_window", payload: ["windowId": activeWindowId])
                syncTouchMode()
            }
        }
    }
    public var newWindowBanner: NewWindowFollowBanner? = nil
    public private(set) var pendingRemoteTitle: String?
    private(set) var videoStage: RemoteVideoStage = .waiting
    public var videoTelemetry = VideoTelemetry()
    public var touchFeedback: DingPinTouchFeedback?
    public var cursorPos: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @ObservationIgnored private var heldPointer: (windowID: UInt32, x: Float, y: Float, button: UInt32, clicks: UInt32)?
    public var cursorKind: String = "arrow"
    public var touchMode: TouchMode = .directTouch
    public var videoFitMode: VideoFitMode = .fit
    public var remoteBezelMode: RemoteBezelMode = .handheldBezel
    public var fullDesktopViewMode: FullDesktopViewMode = .autoLandscape
    public var virtualDisplayEnabled: Bool = true
    public var streamQualityPreset: StreamQualityPreset = .stable
    public var highRefreshEnabled: Bool = false
    public var stickyModifiers: UInt32 = 0
    public var audioEnabled: Bool = false
    public var muteHostSpeakers: Bool = false

    public struct PendingScanBindConflict: Identifiable, Equatable {
        public let id = UUID()
        public let bindingCode: String
        public let scannedEntry: DeviceBookEntry
        public let conflict: MobileBindHostQuotaConflict
    }
    public var pendingScanBindConflict: PendingScanBindConflict?

    // Alerts & Toast
    public var toastMessage: String?
    public var inAppWatchAlert: RemoteWatchAlertPush?
    private var pendingWatchTarget: WatchNotificationTarget?
    private var pendingDeepLinkPinID: String?

    public let videoPipeline = IOSVideoPipeline()
    public let audioPlayer = IOSAudioStreamPlayer()
    public let snugController = SnugViewportController()
    public let diagStore = LinkDiagnosticsStore()
    @ObservationIgnored private var connectionLog: [String] = []

    private let bookStore = DeviceBookStore()
    private var bridge: DingPinTransportBridge?
    private var discoveryTask: Task<Void, Never>?
    private var nearbyScanHintTask: Task<Void, Never>?
    private var deviceRefreshHintTask: Task<Void, Never>?
    private var peerReprobeTask: Task<Void, Never>?
    private var lobbyMonitorTask: Task<Void, Never>?
    private var backgroundReleaseTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var pausedRemoteTargetForBackground: RemoteWindowTarget?
    private var lastPeerSignature: String = ""
    private var sceneIsForeground = false
    private var snapshotPollTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    public private(set) var connectionSource = ""
    public private(set) var scannedPairing: DeviceBookEntry?
    public private(set) var tailscaleReady = false
    private var pendingConnection: DeviceBookEntry?
    private var probeGeneration = 0
    private var didAttemptAutoReconnectOnLaunch = false
    private var usedTimeoutRetry = false
    private var lastSyncedClipboardText: String = ""
    private var knownNormalWindowIds: Set<UInt32> = []
    private var previousWindowId: UInt32 = 0
    private var pendingWindowTarget: RemoteWindowTarget?
    private var pendingRemotePinID: String?
    private var pendingWindowTimeout: Task<Void, Never>?
    private var pictureTimeout: Task<Void, Never>?
    private var catalogRevision: UInt64 = 0
    private(set) var hostVideoStats: HostVideoStats?

    public func exitFullscreenForSnug() {
        var payload: [String: Any] = [:]
        if activeWindowId != 0 {
            payload["windowId"] = activeWindowId
        }
        sendExt("exit_fullscreen_for_snug", payload: payload)
    }

    private static let directOnlyPrefKey = "dingpin.wan.direct_only"
    private static let qualityPrefKey = "dingpin.stream.quality"
    private static let highRefreshPrefKey = "dingpin.stream.high_refresh"
    private static func touchModePrefKey(for windowID: UInt32) -> String {
        windowID == DingPinLinkConstants.fullDesktopWindowID ? "dingpin.touch.mode" : "dingpin.touch.mode.window"
    }

    private static func savedTouchMode(for windowID: UInt32) -> TouchMode {
        let saved = UserDefaults.standard.string(forKey: touchModePrefKey(for: windowID))
        return saved.flatMap(TouchMode.init(rawValue:)) ?? (windowID == DingPinLinkConstants.fullDesktopWindowID ? .trackpad : .directTouch)
    }
    private static let bezelModePrefKey = "dingpin.remote.bezel_mode"
    private static let fullDesktopViewModePrefKey = "dingpin.remote.full_desktop_view_mode"
    private(set) var supportsVirtualDisplay = true
    private(set) var lastWatchSync: Date?
    private var notifiedEvents: [String] = []
    private var seenNotificationKeys: [String] = []
    private var awaitingAlerts: [RemoteWatchAlertPush] = []

    private func stillUnread(_ push: RemoteWatchAlertPush) -> Bool {
        guard watchedPins.contains(where: { $0.id == push.pinId }), let rule = watchRules[push.pinId] else { return false }
        let keys = [push.alertId, "wa-" + push.alertId, "wr-" + push.alertId]
        return rule.timelineItems.contains { keys.contains($0.id) && $0.unread == true }
            || rule.live?.bot?.pending.contains { keys.contains($0.id) } == true
    }

    private func reconcileAlerts() {
        if let alert = inAppWatchAlert, !stillUnread(alert) { inAppWatchAlert = nil }
        for push in awaitingAlerts where stillUnread(push) {
            inAppWatchAlert = push
            deliverLocalAlertNotification(push)
        }
        awaitingAlerts.removeAll()
    }

    private var displayPreferenceKey: String {
        let id = bookStore.lastDeviceID
        return Self.virtualDisplayPrefKey + (id.isEmpty ? "" : "." + id)
    }
    var displayMode: String {
        if !snugController.spec.enabled { return "original" }
        return supportsVirtualDisplay && virtualDisplayEnabled ? "dedicated" : "fit"
    }
    func setDisplayMode(_ mode: String) {
        guard allowControl, connectionPhase.isConnected else { return }
        if snugController.spec.enabled != (mode != "original") { snugController.toggleEnabled() }
        toggleVirtualDisplayAdapt(mode == "dedicated")
        if route == .remote { syncSnugViewport(forceRestoreAll: mode == "original") }
    }

    private static let virtualDisplayPrefKey = "dingpin.remote.use_virtual_display_v2"
    private static let updateChannelPrefKey = "dingpin.update.channel"
    private static let requiredUpdatePrefKey = "dingpin.update.required"

    public private(set) var requiredUpdate: MobileUpdateRelease?
    public private(set) var launchUpdate: MobileUpdateRelease?
    public private(set) var launchCheckComplete = false
    public private(set) var introComplete = false
    public var canUseApp: Bool {
        launchCheckComplete && introComplete && requiredUpdate == nil && launchUpdate == nil
    }

    private var didStartLaunchCheck = false
    private var didSetUpSession = false
    private var pendingLaunchURL: URL?

    public init() {
        self.savedDevices = bookStore.loadEntries()
        self.autoReconnectLastHost = bookStore.autoReconnectLastHost
        self.appearanceMode = bookStore.appearanceMode
        self.updateChannel = UpdateChannel(
            rawValue: UserDefaults.standard.string(forKey: Self.updateChannelPrefKey) ?? ""
        ) ?? .stable
        if let data = UserDefaults.standard.data(forKey: Self.requiredUpdatePrefKey),
           let release = try? JSONDecoder().decode(MobileUpdateRelease.self, from: data),
           let minimum = release.minimumVersion,
           AppUpdateService.compareSemVer(AppUpdateService.currentVersion, minimum) == .orderedAscending {
            self.requiredUpdate = release
        } else {
            UserDefaults.standard.removeObject(forKey: Self.requiredUpdatePrefKey)
        }
        self.streamQualityPreset = StreamQualityPreset(
            rawValue: UserDefaults.standard.string(forKey: Self.qualityPrefKey) ?? ""
        ) ?? .stable
        self.highRefreshEnabled = UserDefaults.standard.bool(forKey: Self.highRefreshPrefKey)
        self.touchMode = Self.savedTouchMode(for: 0)
        self.remoteBezelMode = RemoteBezelMode(
            rawValue: UserDefaults.standard.string(forKey: Self.bezelModePrefKey) ?? ""
        ) ?? .handheldBezel
        self.fullDesktopViewMode = FullDesktopViewMode(
            rawValue: UserDefaults.standard.string(forKey: Self.fullDesktopViewModePrefKey) ?? ""
        ) ?? .autoLandscape
        let initialVD = UserDefaults.standard.object(forKey: Self.virtualDisplayPrefKey) as? Bool ?? true
        self.virtualDisplayEnabled = initialVD
        self.activeAdaptState.useVirtualDisplay = initialVD
        self.directOnlyNoRelay = UserDefaults.standard.bool(forKey: Self.directOnlyPrefKey)
        for key in ["coord", "relay", "token", "fallback", "insecure"] {
            UserDefaults.standard.removeObject(forKey: "dingpin.wan.\(key)")
        }

    }

    public var activePinDetail: CompanionPinSummary? {
        guard let id = selectedPinDetailID else { return nil }
        return watchedPins.first(where: { $0.id == id })
    }

    // MARK: - Lifecycle & Discovery

    public func requestNotificationPermissionIfNeeded() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    public func handleSceneDidBecomeActive() {
        guard canUseApp else { return }
        let returnedToForeground = !sceneIsForeground
        sceneIsForeground = true
        if !didSetUpSession {
            didSetUpSession = true
            setupMediaCallbacks()
            setupBridge()
            setupCloudCallbacks()
            requestNotificationPermissionIfNeeded()
        }
        if cloudAccount.isCloudEnabled && cloudAccount.isLoggedIn {
            cloudAccount.bootstrap()
        }
        if let target = pendingWatchTarget, !connectionPhase.isConnected && !connectionPhase.isConnecting {
            openWatchNotification(target)
        }
        if let url = pendingLaunchURL {
            pendingLaunchURL = nil
            handleIncomingURL(url)
            didAttemptAutoReconnectOnLaunch = true
        }
        if returnedToForeground && route == .pairing {
            refreshDiscovery()
            probeSavedDevicesOnline()
        }
        cancelBackgroundReleaseTask()
        if let paused = pausedRemoteTargetForBackground {
            pausedRemoteTargetForBackground = nil
            if route == .remote && connectionPhase.isConnected {
                guard paused.canResume else { exitRemoteToHome(); return }
                reopenTarget(paused)
                requestSnapshot()
            }
        }
        if route == .remote {
            videoPipeline.flushForForegroundResume()
        }
        attemptAutoReconnectIfEligible()
    }

    public func handleSceneDidEnterBackground() {
        sceneIsForeground = false
        finishNearbyDiscovery()
        guard route == .remote && connectionPhase.isConnected else { return }
        cancelBackgroundReleaseTask()
        let app = UIApplication.shared
        backgroundTaskID = app.beginBackgroundTask(withName: "TallyRemoteBackgroundRelease") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.releaseRemoteSessionForBackgroundNow()
                self.endBackgroundTaskIfNeeded()
            }
        }
        backgroundReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled, !self.sceneIsForeground else { return }
            self.releaseRemoteSessionForBackgroundNow()
            // Brief flush so the QUIC `stop_session(0)` packet leaves the NIC before suspension.
            try? await Task.sleep(for: .milliseconds(300))
            self.endBackgroundTaskIfNeeded()
            self.backgroundReleaseTask = nil
        }
    }

    public func handleAppWillTerminate() {
        cancelBackgroundReleaseTask()
        if route == .remote && connectionPhase.isConnected {
            bridge?.stopRemoteSession(windowID: 0)
        }
        disconnect()
    }

    private func cancelBackgroundReleaseTask() {
        backgroundReleaseTask?.cancel()
        backgroundReleaseTask = nil
        endBackgroundTaskIfNeeded()
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    private func releaseRemoteSessionForBackgroundNow() {
        guard route == .remote && connectionPhase.isConnected else { return }
        guard pausedRemoteTargetForBackground == nil else { return }
        pausedRemoteTargetForBackground = currentRemoteTarget
        clearPendingWindowSelection()
        setActiveRemoteWindow(0)
        windowTopology = []
        audioPlayer.stop()
        bridge?.stopRemoteSession(windowID: 0)
    }

    public func attemptAutoReconnectIfEligible() {
        guard !didAttemptAutoReconnectOnLaunch else { return }
        didAttemptAutoReconnectOnLaunch = true
        guard autoReconnectLastHost,
              case .idle = connectionPhase,
              scannedPairing == nil,
              route == .pairing
        else { return }
        let lastTarget = bookStore.lastTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry = savedDevices.first(where: { $0.id == bookStore.lastDeviceID })
            ?? savedDevices.first(where: { $0.target == lastTarget }) {
            connectToDeviceBookEntry(entry)
        } else if !lastTarget.isEmpty {
            connectSmart(target: lastTarget, pin: bookStore.lastPin,
                         mode: ConnectionMode.isTailscaleAddress(lastTarget) ? .tailscale : .dingpin,
                         port: bookStore.lastPort)
        }
    }

    @discardableResult
    public func refreshTailscaleState() -> Bool {
        let ready = DingPinTransportBridge.hasTailscaleAddress()
        if tailscaleReady != ready { tailscaleReady = ready }
        return ready
    }

    public func refreshDiscovery() {
        guard sceneIsForeground, route == .pairing, !connectionPhase.isConnected, !connectionPhase.isConnecting, let bridge else { return }
        refreshTailscaleState()
        if lobbyMonitorTask == nil {
            lobbyMonitorTask = Task { @MainActor [weak self] in
                while let self, !Task.isCancelled, self.sceneIsForeground, self.route == .pairing,
                      !self.connectionPhase.isConnected, !self.connectionPhase.isConnecting {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled, self.sceneIsForeground, self.route == .pairing,
                          !self.connectionPhase.isConnected, !self.connectionPhase.isConnecting else { break }
                    self.refreshTailscaleState()
                    self.probeSavedDevicesOnline()
                }
                self?.lobbyMonitorTask = nil
            }
        }
        if discoveryTask != nil {
            updateDiscoveredPeers(bridge.listPeers())
            return
        }
        guard bridge.startDiscovery() else { return }
        isDiscoveringNearby = true
        showNearbyScanStarting()
        discoveryTask = Task { @MainActor [weak self] in
            var tick = 0
            while let self, !Task.isCancelled, self.sceneIsForeground, self.route == .pairing,
                  !self.connectionPhase.isConnected, !self.connectionPhase.isConnecting {
                try? await Task.sleep(for: .seconds(tick < 3 ? 1 : 2))
                tick += 1
                guard !Task.isCancelled, let peers = self.bridge?.listPeers() else { return }
                self.updateDiscoveredPeers(peers)
            }
            self?.discoveryTask = nil
        }
    }

    private func showNearbyScanStarting() {
        nearbyScanHintTask?.cancel()
        isNearbyScanStarting = true
        nearbyScanHintTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.isNearbyScanStarting = false
            self?.nearbyScanHintTask = nil
        }
    }

    public func refreshDevices() {
        isRefreshingDevices = true
        deviceRefreshHintTask?.cancel()
        deviceRefreshHintTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.isRefreshingDevices = false
            self?.deviceRefreshHintTask = nil
        }
        if isDiscoveringNearby { showNearbyScanStarting() }
        refreshDiscovery()
        probeSavedDevicesOnline()
        Task { await cloudAccount.refreshAll() }
    }

    private func updateDiscoveredPeers(_ peers: [DiscoveredPeerModel]) {
        let sorted = peers.filter { !$0.addresses.isEmpty }.sorted {
            let order = $0.device_name.localizedStandardCompare($1.device_name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        discoveredPeers = sorted
        let signature = sorted.map { "\($0.device_id)|\($0.primaryAddress)|\($0.port)|\($0.endpoint_id ?? "")" }.joined(separator: ";")
        if signature != lastPeerSignature {
            lastPeerSignature = signature
            if sceneIsForeground, route == .pairing, case .idle = connectionPhase, !savedDevices.isEmpty {
                peerReprobeTask?.cancel()
                peerReprobeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, !Task.isCancelled, self.sceneIsForeground, self.route == .pairing,
                          case .idle = self.connectionPhase else { return }
                    self.probeSavedDevicesOnline()
                }
            }
        }
    }

    private func finishNearbyDiscovery() {
        nearbyScanHintTask?.cancel()
        nearbyScanHintTask = nil
        isNearbyScanStarting = false
        deviceRefreshHintTask?.cancel()
        deviceRefreshHintTask = nil
        isRefreshingDevices = false
        peerReprobeTask?.cancel()
        peerReprobeTask = nil
        lobbyMonitorTask?.cancel()
        lobbyMonitorTask = nil
        discoveryTask?.cancel()
        discoveryTask = nil
        guard isDiscoveringNearby else { return }
        bridge?.stopDiscovery()
        isDiscoveringNearby = false
    }

    public func probeSavedDevicesOnline() {
        guard !savedDevices.isEmpty else { return }
        probeGeneration += 1
        let generation = probeGeneration
        let trusted = bridge?.getIdentitySnapshot()?.trusted_peers ?? []
        let queries = savedDevices.filter { !$0.connectionTarget.isEmpty }.map { entry -> DeviceProbeQueryModel in
            let trustedMatch = trusted.first { tp in
                (entry.resolvedEndpointId.count == 64 && tp.endpoint_id.caseInsensitiveCompare(entry.resolvedEndpointId) == .orderedSame) ||
                    (!entry.remoteDeviceId.isEmpty && tp.device_id == entry.remoteDeviceId) ||
                    (entry.deviceCode.count == 9 && tp.device_code == entry.deviceCode)
            }
            let endpointId = entry.resolvedEndpointId.count == 64
                ? entry.resolvedEndpointId
                : (trustedMatch?.endpoint_id ?? "")
            let fingerprint = {
                let raw = (entry.certFingerprint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.count == 64 { return raw }
                let tfp = (trustedMatch?.cert_fingerprint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return tfp.count == 64 ? tfp : ""
            }()
            let matchedPeer: DiscoveredPeerModel? = entry.connectionMode == .tailscale ? nil : discoveredPeers.first { peer in
                (endpointId.count == 64 && (peer.endpoint_id ?? "").caseInsensitiveCompare(endpointId) == .orderedSame) ||
                    (!entry.remoteDeviceId.isEmpty && peer.device_id == entry.remoteDeviceId) ||
                    (entry.deviceCode.count == 9 && (peer.device_code ?? "") == entry.deviceCode)
            }
            let lanAddress = matchedPeer?.primaryAddress ?? (
                entry.connectionMode != .tailscale && fingerprint.count == 64
                    ? (entry.lanAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    : ""
            )
            let lanPort = matchedPeer.map { Int($0.port) } ?? (lanAddress.isEmpty ? 0 : entry.port)
            return DeviceProbeQueryModel(
                id: entry.id,
                target: entry.connectionTarget,
                pin: entry.savedPin,
                port: entry.port,
                mode: entry.connectionMode,
                peer_hint: entry.peerHint,
                cert_fingerprint: fingerprint,
                endpoint_id: endpointId,
                lan_address: lanAddress,
                lan_port: lanPort
            )
        }
        guard !queries.isEmpty else { return }
        bridge?.probeDevicesOnline(queries) { [weak self] results in
            Task { @MainActor [weak self] in
                guard let self, generation == self.probeGeneration else { return }
                self.probeResults = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            }
        }
    }

    public func setAppearanceMode(_ mode: AppAppearanceMode) {
        appearanceMode = mode
        bookStore.appearanceMode = mode
    }

    public func setAutoReconnectLastHost(_ enabled: Bool) {
        autoReconnectLastHost = enabled
        bookStore.autoReconnectLastHost = enabled
    }

    public func setRemoteBezelMode(_ mode: RemoteBezelMode) {
        remoteBezelMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.bezelModePrefKey)
    }

    public func toggleRemoteBezelMode() {
        setRemoteBezelMode(remoteBezelMode == .handheldBezel ? .frameless : .handheldBezel)
    }

    public func setFullDesktopViewMode(_ mode: FullDesktopViewMode) {
        fullDesktopViewMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.fullDesktopViewModePrefKey)
    }

    public var hasSilentUpdateBadge: Bool {
        if case .available = updateState { return requiredUpdate == nil }
        return false
    }

    public func setUpdateChannel(_ channel: UpdateChannel) {
        guard requiredUpdate == nil, updateState != .checking, updateChannel != channel else { return }
        updateChannel = channel
        UserDefaults.standard.set(channel.rawValue, forKey: Self.updateChannelPrefKey)
        updateState = .idle
    }

    public func completeLaunchIntro() {
        introComplete = true
    }

    public func startLaunchUpdateCheck() {
        guard !didStartLaunchCheck else { return }
        didStartLaunchCheck = true
        performUpdateCheck(onLaunch: true)
    }

    public func checkForUpdates() {
        performUpdateCheck(onLaunch: false)
    }

    public func dismissLaunchUpdate() {
        launchUpdate = nil
    }

    private func performUpdateCheck(onLaunch: Bool) {
        guard updateState != .checking else { return }
        updateState = .checking
        let channel = updateChannel
        Task { @MainActor [weak self] in
            let outcome = await AppUpdateService.checkForUpdates(channel: channel, forceRefresh: !onLaunch)
            guard let self else { return }
            switch outcome {
            case .available(let release):
                if release.minimumVersion != nil {
                    let wasUsable = self.canUseApp
                    self.requiredUpdate = release
                    if let data = try? JSONEncoder().encode(release) {
                        UserDefaults.standard.set(data, forKey: Self.requiredUpdatePrefKey)
                    }
                    if wasUsable { self.disconnect() }
                } else {
                    self.clearRequiredUpdate()
                    if onLaunch { self.launchUpdate = release }
                }
            case .upToDate:
                self.clearRequiredUpdate()
            case .failed, .checking, .idle:
                break
            }
            if onLaunch, case .failed = outcome, self.requiredUpdate == nil {
                self.updateState = .idle
            } else {
                self.updateState = outcome
            }
            if onLaunch { self.launchCheckComplete = true }
        }
    }

    private func clearRequiredUpdate() {
        requiredUpdate = nil
        UserDefaults.standard.removeObject(forKey: Self.requiredUpdatePrefKey)
    }

    public func setDirectOnlyNoRelay(_ enabled: Bool) {
        directOnlyNoRelay = enabled
        UserDefaults.standard.set(enabled, forKey: Self.directOnlyPrefKey)
        _ = bridge?.setDirectOnly(enabled)
    }

    // MARK: - Pairing & Connect

    public func handleIncomingURL(_ url: URL) {
        guard canUseApp && didSetUpSession else {
            pendingLaunchURL = url
            return
        }
        if handleDingPinActionURL(url) {
            return
        }
        connectFromScannedQR(url.absoluteString)
    }

    private func handleDingPinActionURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "tally" || scheme == "dingpin",
              let host = url.host?.lowercased(),
              host == "alert" || host == "remote" else {
            return false
        }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            if let value = item.value, !value.isEmpty {
                query[item.name] = value
            }
        }
        let deviceID = query["deviceId"] ?? query["device_id"] ?? ""
        let pinID = query["pin"] ?? query["pinId"] ?? query["pin_id"] ?? ""
        let alertID = query["alertId"] ?? query["alert_id"] ?? ""
        let code = (query["code"] ?? "").filter(\.isNumber)

        if host == "alert", !deviceID.isEmpty, !pinID.isEmpty {
            openWatchNotification(WatchNotificationTarget(deviceID: deviceID, pinID: pinID, alertID: alertID))
            return true
        }
        if !pinID.isEmpty {
            pendingDeepLinkPinID = pinID
        }
        if connectionPhase.isConnected {
            let currentCode = savedDevices.first(where: { $0.id == bookStore.lastDeviceID })?.deviceCode
            if code.isEmpty || currentCode == code {
                if !pinID.isEmpty, watchedPins.contains(where: { $0.id == pinID }) {
                    pendingDeepLinkPinID = nil
                    openWatchedPinRemoteById(pinID)
                }
                return true
            }
        }
        if let entry = (!code.isEmpty ? savedDevices.first(where: { $0.deviceCode == code }) : nil)
            ?? (code.isEmpty ? (savedDevices.first(where: { $0.id == bookStore.lastDeviceID }) ?? savedDevices.first) : nil) {
            connectToDeviceBookEntry(entry)
            return true
        }
        if code.count == 9 {
            var synthetic = DeviceBookEntry(alias: code, target: code)
            synthetic.connectionMode = .dingpin
            synthetic.deviceCode = code
            connectToDeviceBookEntry(synthetic)
            return true
        }
        return false
    }

    public func connectFromScannedQR(_ raw: String, fromScanner: Bool = false) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if handleCloudLoginQRIfNeeded(trimmed) {
            return
        }
        let bindingCode = URLComponents(string: trimmed)?
            .queryItems?
            .first(where: { $0.name == "bc" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !connectionPhase.isConnected, !connectionPhase.isConnecting else { return }
        guard let parsed = DingPinPairUri.parse(trimmed) else {
            if trimmed.hasPrefix("openuu://") {
                connectSmart(target: trimmed, pin: "")
            } else {
                showToast(L10nStore.shared.t("pair.scan_prompt"))
            }
            return
        }
        let code = parsed.code.filter(\.isASCII).filter(\.isNumber)
        let tailnet = !parsed.tsIp.isEmpty ? parsed.tsIp
            : (ConnectionMode.isTailscaleAddress(parsed.lanIp) ? parsed.lanIp : "")
        let target = parsed.dingPinTarget
        guard !target.isEmpty || !tailnet.isEmpty else {
            showToast(L10nStore.shared.t("pair.scan_prompt"))
            return
        }
        let parsedEndpoint = DeviceBookEntry.isHexEndpointId(target) ? target.lowercased() : ""
        let known = savedDevices.first {
            (!parsedEndpoint.isEmpty && $0.resolvedEndpointId.caseInsensitiveCompare(parsedEndpoint) == .orderedSame) ||
                (code.count == 9 && $0.deviceCode == code) ||
                (!parsed.deviceID.isEmpty && $0.remoteDeviceId == parsed.deviceID) ||
                (code.isEmpty && !tailnet.isEmpty && $0.tailscaleAddress == tailnet && parsed.port == $0.port)
        }
        var entry = known ?? DeviceBookEntry(alias: parsed.name, target: target)
        let directLAN = !target.isEmpty && target == parsed.lanIp && code.isEmpty && tailnet.isEmpty
        if target.isEmpty { entry.connectionMode = .tailscale }
        else if tailnet.isEmpty { entry.connectionMode = .dingpin }
        if directLAN { entry.deviceCode = "" }
        entry.target = target.isEmpty ? (code.count == 9 ? code : entry.target) : target
        entry.port = parsed.port
        if !parsed.pin.isEmpty { entry.savedPin = parsed.pin }
        if !parsed.deviceID.isEmpty { entry.remoteDeviceId = parsed.deviceID }
        if code.count == 9 { entry.deviceCode = code }
        if !parsedEndpoint.isEmpty { entry.endpointId = parsedEndpoint }
        entry.dingPinAvailable = !target.isEmpty
        entry.tailscaleAddress = tailnet
        entry.lanAddress = entry.dingPinAvailable && !ConnectionMode.isTailscaleAddress(parsed.lanIp) ? parsed.lanIp : nil
        if !parsed.certFingerprint.isEmpty { entry.certFingerprint = parsed.certFingerprint }
        connectionPhase = .idle
        connectionSource = "scan"

        let canAutoReconnect: Bool = {
            guard fromScanner, let known,
                  let trusted = bridge?.getIdentitySnapshot()?.trusted_peers.first(where: { $0.device_id == parsed.deviceID })
            else { return false }
            return parsed.canReconnectFromScanner(savedID: known.remoteDeviceId, trustedFingerprint: trusted.cert_fingerprint)
        }()

        if !bindingCode.isEmpty && cloudAccount.isLoggedIn {
            let capturedEntry = entry
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await self.cloudAccount.bindHostWithCode(
                    bindingCode,
                    displayName: parsed.name.isEmpty ? nil : parsed.name
                )
                switch result {
                case .bound:
                    self.scannedPairing = capturedEntry
                    if canAutoReconnect {
                        self.beginConnection(capturedEntry, source: "scan")
                    }
                case .quotaExceeded(let conflict):
                    self.scannedPairing = nil
                    self.pendingScanBindConflict = PendingScanBindConflict(
                        bindingCode: bindingCode,
                        scannedEntry: capturedEntry,
                        conflict: conflict
                    )
                case .failed(let message):
                    self.showToast(message)
                    self.scannedPairing = capturedEntry
                }
            }
            return
        }
        scannedPairing = entry
        if canAutoReconnect {
            beginConnection(entry, source: "scan")
        }
    }

    public func confirmReplaceAndBindScannedHost(replaceHostID: String) {
        guard let pending = pendingScanBindConflict, !replaceHostID.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.cloudAccount.bindHostWithCode(
                pending.bindingCode,
                displayName: pending.scannedEntry.alias.isEmpty ? nil : pending.scannedEntry.alias,
                replaceHostID: replaceHostID
            )
            switch result {
            case .bound:
                self.pendingScanBindConflict = nil
                var targetEntry = self.savedDevices.first {
                    (!pending.scannedEntry.resolvedEndpointId.isEmpty &&
                        $0.resolvedEndpointId.caseInsensitiveCompare(pending.scannedEntry.resolvedEndpointId) == .orderedSame) ||
                    (pending.scannedEntry.deviceCode.count == 9 && $0.deviceCode == pending.scannedEntry.deviceCode)
                } ?? pending.scannedEntry
                if targetEntry.savedPin.isEmpty { targetEntry.savedPin = pending.scannedEntry.savedPin }
                if (targetEntry.lanAddress ?? "").isEmpty { targetEntry.lanAddress = pending.scannedEntry.lanAddress }
                self.scannedPairing = targetEntry
                self.beginConnection(targetEntry, source: "scan")
            case .quotaExceeded(let conflict):
                self.pendingScanBindConflict = PendingScanBindConflict(
                    bindingCode: pending.bindingCode,
                    scannedEntry: pending.scannedEntry,
                    conflict: conflict
                )
            case .failed(let message):
                self.showToast(message)
            }
        }
    }

    public func continueScannedAsTemporary() {
        guard let pending = pendingScanBindConflict else { return }
        pendingScanBindConflict = nil
        scannedPairing = pending.scannedEntry
        beginConnection(pending.scannedEntry, source: "scan")
    }

    public func dismissScanBindConflict() {
        pendingScanBindConflict = nil
    }

    public func dismissScannedPairing() {
        scannedPairing = nil
        if connectionSource == "scan", case .error = connectionPhase { connectionPhase = .idle }
    }

    public func changeConnectionMode(_ entry: DeviceBookEntry, mode: ConnectionMode, tailscale: String? = nil) {
        var updated = entry
        updated.connectionMode = mode
        if let tailscale { updated.tailscaleAddress = tailscale.trimmingCharacters(in: .whitespacesAndNewlines) }
        if scannedPairing?.id == entry.id {
            scannedPairing = updated
        } else {
            savedDevices = bookStore.upsert(updated)
            probeResults[entry.id] = nil
            probeSavedDevicesOnline()
        }
        if case .error = connectionPhase { connectionPhase = .idle }
    }

    public func connectToDiscoveredPeer(_ peer: DiscoveredPeerModel, pin: String) {
        let lan = peer.addresses.first { !ConnectionMode.isTailscaleAddress($0) } ?? ""
        let code = peer.device_code ?? ""
        let ep = (peer.endpoint_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = savedDevices.first(where: {
            (ep.count == 64 && $0.resolvedEndpointId.caseInsensitiveCompare(ep) == .orderedSame) ||
                (code.count == 9 && $0.deviceCode == code) ||
                (!peer.device_id.isEmpty && $0.remoteDeviceId == peer.device_id)
        }) {
            connectToDeviceBookEntry(existing)
            return
        }
        let target = code.count == 9 ? code : (!lan.isEmpty ? lan : peer.endpoint_id ?? peer.device_id)
        var entry = DeviceBookEntry(alias: peer.device_name, target: target, port: Int(peer.port),
                                    savedPin: pin, remoteDeviceId: peer.device_id, deviceCode: code,
                                    endpointId: ep.count == 64 ? ep.lowercased() : nil)
        entry.lanAddress = lan
        beginConnection(entry, source: "nearby:\(peer.device_id)")
    }

    public func connectToDeviceBookEntry(_ entry: DeviceBookEntry) {
        beginConnection(entry, source: scannedPairing?.id == entry.id ? "scan" : entry.id)
    }

    public func connectSmart(target: String, pin: String, mode: ConnectionMode = .dingpin, port: Int = DingPinLinkConstants.defaultPort) {
        let raw = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = raw.filter(\.isASCII).filter(\.isNumber)
        let code = digits.count == 9 && raw.allSatisfy { $0.isNumber || $0 == " " || $0 == "-" } ? digits : ""
        let clean = code.isEmpty ? raw : code
        let known = savedDevices.first {
            mode == .dingpin
                ? ($0.target == clean || (!code.isEmpty && $0.deviceCode == code))
                : $0.tailscaleAddress == clean
        }
        var entry = known ?? DeviceBookEntry(alias: clean, target: clean, port: port, deviceCode: code)
        entry.connectionMode = mode
        if known == nil { entry.dingPinAvailable = mode == .dingpin }
        if mode == .tailscale { entry.tailscaleAddress = clean }
        let cleanPin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPin.isEmpty { entry.savedPin = cleanPin }
        beginConnection(entry, source: "manual")
    }

    private func beginConnection(_ entry: DeviceBookEntry, source: String, timeoutRetry: Bool = false) {
        guard !connectionPhase.isConnected, !connectionPhase.isConnecting else { return }
        usedTimeoutRetry = timeoutRetry
        let l10n = L10nStore.shared
        connectionSource = source
        pendingConnection = entry
        showsPairingPinPrompt = false
        if entry.connectionMode == .tailscale {
            if entry.tailscaleAddress.isEmpty {
                connectionPhase = .error(l10n.t("connection.tailscale_enter"))
                return
            }
            if !refreshTailscaleState() {
                connectionPhase = .error(l10n.t("connection.tailscale_enable_phone"))
                return
            }
        } else if !entry.dingPinAvailable {
            connectionPhase = .error(l10n.t("connection.dingpin_enable_computer"))
            return
        }
        guard !entry.connectionTarget.isEmpty else {
            connectionPhase = .error(l10n.t("lobby.otp_placeholder"))
            return
        }
        connectionProgress = ConnectionProgressState(targetLabel: entry.displayAlias)
        relayProPrompt = nil
        lastCloudConnectFailure = .none
        connectionPhase = .connecting
        finishNearbyDiscovery()
        let shouldUseCloudSession = cloudAccount.isLoggedIn && (entry.connectionMode == .dingpin || entry.savedPin.isEmpty)
        if shouldUseCloudSession {
            let allowRelay = (entry.connectionMode == .dingpin && !directOnlyNoRelay)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let cloudAuth = await self.cloudAccount.prepareCloudSessionForConnect(
                    targetEndpointOrCode: entry.target,
                    remoteDeviceID: entry.remoteDeviceId,
                    allowRelay: allowRelay,
                    cloudHostID: entry.resolvedCloudHostId,
                    endpointID: entry.resolvedEndpointId
                )
                guard case .connecting = self.connectionPhase, self.pendingConnection?.id == entry.id else { return }
                self.lastCloudConnectFailure = cloudAuth.failure
                var connectEntry = entry
                if connectEntry.savedPin.isEmpty && !cloudAuth.grantToken.isEmpty {
                    connectEntry.savedPin = cloudAuth.grantToken
                }
                if self.bridge?.connect(connectEntry) != true {
                    self.connectionPhase = .error(l10n.t("pair.connection_failed"))
                }
            }
        } else {
            if bridge?.connect(entry) != true {
                connectionPhase = .error(l10n.t("pair.connection_failed"))
            }
        }
    }

    public func retryPairing(pin: String) {
        let pin = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pin.isEmpty, var entry = pendingConnection else { return }
        entry.savedPin = pin
        beginConnection(entry, source: connectionSource)
    }

    public func dismissRelayProPrompt() {
        relayProPrompt = nil
        if !connectionPhase.isConnecting {
            connectionProgress = nil
        }
    }

    public func unbindCloudHost(hostID: String, localEntryID: String? = nil) {
        guard !hostID.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.cloudAccount.unbindHost(hostID: hostID)
            if ok {
                if let localEntryID, !localEntryID.isEmpty {
                    self.removeSavedDevice(id: localEntryID)
                }
                self.showToast(L10nStore.shared.t("hosts.unbind_btn") + " ✓")
            } else {
                self.showToast(self.cloudAccount.errorMessage ?? L10nStore.shared.t("lobby.remove_failed"))
            }
        }
    }

    public func activateCloudHost(hostID: String) {
        guard !hostID.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.cloudAccount.activateHost(hostID: hostID)
            if ok {
                self.showToast(L10nStore.shared.t("hosts.activate_btn") + " ✓")
            } else {
                self.showToast(self.cloudAccount.errorMessage ?? L10nStore.shared.t("pair.connection_failed"))
            }
        }
    }

    public func disconnect() {
        pausedRemoteTargetForBackground = nil
        cancelBackgroundReleaseTask()
        endConnection(retrying: false)
    }

    private func endConnection(retrying: Bool) {
        didAttemptAutoReconnectOnLaunch = true
        showsPairingPinPrompt = false
        connectionProgress = nil
        relayProPrompt = nil
        lastCloudConnectFailure = .none
        pendingConnection = nil
        let wasConnected = connectionPhase.isConnected
        snapshotPollTask?.cancel()
        snapshotPollTask = nil
        releasePointer()
        bridge?.disconnect()
        cloudAccount.stopRelayLease()
        audioPlayer.stop()
        layoutWait?.cancel()
        pictureTimeout?.cancel()
        hostVideoStats = nil
        videoStage = .waiting
        pendingVisit = nil
        videoSelection &+= 1
        videoPipeline.resetForWindow(0, selection: videoSelection)

        connectionPhase = .idle
        if wasConnected { connectionSource = "" }
        route = .pairing
        selectedPinDetailID = nil
        hostName = ""
        linkQuality = LinkQualityState()
        allowControl = true
        remoteApps = []
        candidateWindows = []
        hostScreenLocked = false
        keepAwakeActive = false
        if wasConnected, !bookStore.lastDeviceID.isEmpty {
            otherUnread[bookStore.lastDeviceID] = watchedPins.reduce(0) { $0 + ($1.unreadAlertCount ?? 0) }
        }
        watchedPins = []
        lastWatchSync = nil
        awaitingAlerts.removeAll()
        inAppWatchAlert = nil
        follows = nil
        pinThumbnails = [:]
        clearWindowPreviews()
        watchRules = [:]
        workspaceDrafts.removeAll()
        workspaceSkills.removeAll()
        agentHookSessions = []
        windowTopology = []
        clearPendingWindowSelection()
        pendingDeepLinkPinID = nil
        activeWindowId = 0
        knownNormalWindowIds = []
        previousWindowId = 0
        newWindowBanner = nil
        privacyCurtainEnabled = false
        privacyLockOnExit = true
        privacyStatusMessage = ""
        var resetAdapt = DingPinAdaptState.empty
        resetAdapt.useVirtualDisplay = virtualDisplayEnabled
        activeAdaptState = resetAdapt
        inAppWatchAlert = nil
        pendingWatchTarget = nil
        selectedEntryID = nil
        if wasConnected && !retrying {
            showToast(L10nStore.shared.t("vm.disconnected"))
            refreshDiscovery()
            probeSavedDevicesOnline()
        }
    }

    public func removeSavedDevice(id: String) {
        guard !connectionPhase.isConnected, !connectionPhase.isConnecting,
              let entry = savedDevices.first(where: { $0.id == id }) else { return }
        var peerID = entry.remoteDeviceId
        if peerID.isEmpty {
            peerID = bridge?.getIdentitySnapshot()?.trusted_peers.first {
                (entry.deviceCode.count == 9 && $0.device_code == entry.deviceCode) ||
                    (!entry.target.isEmpty && $0.last_ticket == entry.target)
            }?.device_id ?? ""
        }
        if !peerID.isEmpty, let bridge, !bridge.removeTrustedPeer(deviceID: peerID) {
            showToast(L10nStore.shared.t("lobby.remove_failed"))
            return
        }
        savedDevices = bookStore.remove(id: id)
        otherUnread[id] = nil
        probeGeneration += 1
        probeResults[id] = nil
        probeSavedDevicesOnline()
        if bookStore.lastDeviceID == id { bookStore.lastDeviceID = "" }
        if !entry.target.isEmpty && bookStore.lastTarget == entry.target {
            bookStore.lastTarget = ""
            bookStore.lastPin = ""
        }
        if connectionSource == id {
            connectionSource = ""
            pendingConnection = nil
            showsPairingPinPrompt = false
            connectionPhase = .idle
        }
    }

    public func toggleSavedDeviceFavorite(id: String) {
        guard var item = savedDevices.first(where: { $0.id == id }) else { return }
        item.favorite.toggle()
        savedDevices = bookStore.upsert(item, preserveDetails: false)
    }

    // MARK: - Home & Pin Control

    func openWatchNotification(_ target: WatchNotificationTarget) {
        pendingWatchTarget = target
        guard canUseApp && didSetUpSession else { return }
        if connectionPhase.isConnected {
            requestSnapshot()
        } else if !connectionPhase.isConnecting {
            guard let entry = savedDevices.first(where: { $0.id == target.deviceID }) else {
                pendingWatchTarget = nil
                showToast(L10nStore.shared.t("remote.window_unavailable"))
                return
            }
            connectToDeviceBookEntry(entry)
        }
    }

    private func resolveWatchNotification() {
        guard let target = pendingWatchTarget, connectionPhase.isConnected else { return }
        pendingWatchTarget = nil
        guard target.deviceID == bookStore.lastDeviceID,
              watchedPins.contains(where: { $0.id == target.pinID }),
              let item = watchRules[target.pinID]?.timelineItems.first(where: {
                  $0.id == target.alertID || $0.id == "wa-" + target.alertID || $0.id == "wr-" + target.alertID
              }) else {
            showToast(L10nStore.shared.t("remote.window_unavailable"))
            return
        }
        if route == .remote { exitRemoteToHome() }
        openPinDetail(target.pinID, entryID: item.id)
    }

    private(set) var selectedEntryID: String?

    func markVisibleRead(_ rows: [InboxRow]) {
        guard allowControl, follows != nil else { return }
        for (pin, entries) in Dictionary(grouping: rows, by: { $0.pin.id }) {
            sendReadItems(pin, ids: entries.compactMap { $0.entry?.id })
        }
    }

    private func sendReadItems(_ pin: String, ids: [String]) {
        for batch in WorkspaceRead.batches(ids) {
            sendExt("workspace_read_items", payload: ["pinId": pin, "botId": watchRules[pin]?.live?.bot?.id ?? "", "entryIds": batch])
        }
    }

    func markPinAllRead(_ pinId: String) {
        guard allowControl, follows != nil else { return }
        let rule = watchRules[pinId]
        let pending = rule?.live?.bot?.pending.map(\.id) ?? []
        let timeline = rule?.timelineItems.filter { $0.unread == true }.map(\.id) ?? []
        sendReadItems(pinId, ids: pending + timeline)
    }

    func markEntryRead(_ pinId: String, entryID: String) {
        guard allowControl, follows != nil, !entryID.isEmpty else { return }
        sendExt("workspace_read_items", payload: ["pinId": pinId, "botId": watchRules[pinId]?.live?.bot?.id ?? "", "entryIds": [entryID]])
    }

    public func openPinDetail(_ pinId: String, tab: MobileDetailTab = .watch, entryID: String? = nil) {
        selectedEntryID = entryID
        if let entryID, allowControl, watchRules[pinId]?.live?.bot?.pending.contains(where: { $0.id == entryID }) != true {
            sendExt("workspace_read_item", payload: ["pinId": pinId, "entryId": entryID])
        }
        selectedPinDetailID = pinId
        detailTab = tab
    }

    public func closePinDetail() {
        selectedEntryID = nil
        selectedPinDetailID = nil
    }

    private var videoSelection: UInt64 = 0
    private var pendingVisit: WorkspaceRead?

    private func validVisit(_ visit: WorkspaceRead, pin: String?, window: UInt32) -> Bool {
        guard let rule = watchRules[visit.pin], watchedPins.contains(where: { $0.id == visit.pin && $0.windowId == window }) else { return false }
        let bot = rule.live?.bot
        let pending = bot?.pending.contains { $0.id == visit.event } == true
        let unread = pending || rule.timelineItems.contains { $0.id == visit.event && $0.unread == true }
        return visit.matches(host: bookStore.lastDeviceID, pin: pin, window: window,
                             control: connectionPhase.isConnected && allowControl && !hostScreenLocked,
                             unread: unread, bot: pending ? bot?.id : nil)
    }

    public func openWatchedPinRemote(_ pin: CompanionPinSummary, entryID: String? = nil) {
        selectedPinDetailID = nil
        if pin.isFullDesktop == true {
            openFullDesktopFallback()
            return
        }

        awaitRemoteWindow(RemoteWindowTarget(bundleID: pin.bundleID, windowID: pin.windowId ?? 0),
                          title: pin.title.isEmpty ? pin.appName : pin.title, pinID: pin.id)
        if let entryID, let id = pin.windowId {
            let bot = watchRules[pin.id]?.live?.bot
            let visit = WorkspaceRead(host: bookStore.lastDeviceID, pin: pin.id, window: id,
                                      bot: bot?.pending.contains { $0.id == entryID } == true ? bot?.id : nil, event: entryID)
            if validVisit(visit, pin: pin.id, window: id) { pendingVisit = visit }
        }
        let wantVD = displayMode == "dedicated" && allowControl
        sendExt("start_watch_pin_remote", payload: ["pinId": pin.id, "useVirtualDisplay": wantVD])
        if (pin.windowId ?? 0) == 0 && !remoteApps.contains(where: { $0.bundle_id == pin.bundleID && !($0.windows ?? []).isEmpty }) {
            bridge?.requestAppList(includeInstalled: false)
        }
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    public func toggleVirtualDisplayAdapt(_ enabled: Bool? = nil) {
        let next = enabled ?? !virtualDisplayEnabled
        virtualDisplayEnabled = next
        UserDefaults.standard.set(next, forKey: displayPreferenceKey)
        if connectionPhase.isConnected && allowControl && route == .remote {
            sendExt("adapt_config", payload: ["useVirtualDisplay": next])
        }
    }

    public func requestRestoreAllHostWindows() {
        guard connectionPhase.isConnected else { return }
        sendExt("restore_all_windows", payload: [:])
        showToast(L10nStore.shared.t("settings.restore_windows_sent", default: "已发送指令：正在还原电脑窗口原始分辨率"))
    }

    public func openWatchedPinRemoteById(_ pinId: String) {
        if let pin = watchedPins.first(where: { $0.id == pinId }) {
            openWatchedPinRemote(pin)
        }
    }

    private func resolvePendingDeepLinkPin() {
        guard let pinID = pendingDeepLinkPinID, connectionPhase.isConnected else { return }
        guard let pin = watchedPins.first(where: { $0.id == pinID }) else { return }
        pendingDeepLinkPinID = nil
        openWatchedPinRemote(pin)
    }

    public func openFullDesktopFallback() {
        awaitRemoteWindow(RemoteWindowTarget(bundleID: DingPinLinkConstants.fullDesktopBundleID,
                                             windowID: DingPinLinkConstants.fullDesktopWindowID),
                          title: L10nStore.shared.t("ws.full_desktop_title"))
        startRemoteSession(bundleID: DingPinLinkConstants.fullDesktopBundleID,
                           windowID: DingPinLinkConstants.fullDesktopWindowID)
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    public func exitRemoteToHome() {
        pausedRemoteTargetForBackground = nil
        cancelBackgroundReleaseTask()
        closeRefresh?.cancel()
        let wasRemote = route == .remote
        clearPendingWindowSelection()
        route = .home
        setActiveRemoteWindow(0)
        windowTopology = []
        knownNormalWindowIds = []
        previousWindowId = 0
        newWindowBanner = nil
        audioPlayer.stop()
        if wasRemote {
            bridge?.stopRemoteSession(windowID: 0)
            requestHostAppLibrary()
        }
        requestSnapshot()
    }

    public func requestSnapshot() {
        sendExt("watch_request_snapshot", payload: [:])
    }

    public func requestAgentHooksFeed() {
        sendExt("request_agent_hooks_feed", payload: [:])
    }

    public func sendAgentVoiceReply(sessionID: String, agent: String, text: String, submit: Bool = true) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        sendExt("agent_voice_reply", payload: [
            "session_id": sessionID,
            "agent": agent,
            "text": clean,
            "submit": submit,
            "source": "voice_draft"
        ])
        showToast("已发送到电脑端 Agent")
    }

    public func openAgentSessionRemote(_ session: MobileAgentHookSession) {
        let needles = [session.agent, session.agentName, session.projectName]
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        if let app = remoteApps.first(where: { app in
            let hay = "\(app.name) \(app.bundle_id)".lowercased()
            return needles.contains(where: { hay.contains($0) })
        }) {
            openHostApp(app)
            return
        }
        openFullDesktopFallback()
    }

    @discardableResult
    public func handleCloudLoginQRIfNeeded(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ticket: String?
        if trimmed.lowercased().hasPrefix("tally-login://") {
            let suffix = String(trimmed.dropFirst("tally-login://".count))
            ticket = suffix.components(separatedBy: CharacterSet(charactersIn: "/?")).first(where: { !$0.isEmpty })
        } else if let comps = URLComponents(string: trimmed),
                  comps.scheme?.lowercased() == "tally",
                  comps.host?.lowercased() == "login",
                  let q = comps.queryItems?.first(where: { $0.name == "ticket" })?.value,
                  !q.isEmpty {
            ticket = q
        } else {
            ticket = nil
        }
        guard let ticket, !ticket.isEmpty else { return false }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.cloudAccount.confirmQRLogin(ticket: ticket)
            self.showToast(ok ? "已授权电脑端登录" : (self.cloudAccount.errorMessage ?? "扫码登录授权失败"))
        }
        return true
    }

    private func setupCloudCallbacks() {
        cloudAccount.deviceIdentityProvider = { [weak self] in
            guard let snap = self?.bridge?.getIdentitySnapshot() else { return ("", "") }
            return (snap.device_id, snap.endpoint_id)
        }
        cloudAccount.onDevicesSynced = { [weak self] devices in
            guard let self else { return }
            let result = self.bookStore.mergeCloudDevicesReconciled(
                devices,
                reconcileRemovals: self.cloudAccount.isCloudEnabled && self.cloudAccount.isLoggedIn
            )
            for peerID in result.removedPeerIDs {
                _ = self.bridge?.removeTrustedPeer(deviceID: peerID)
            }
            self.savedDevices = result.entries
            self.probeSavedDevicesOnline()
        }
        cloudAccount.onNetworkConfigUpdated = { [weak self] coordURL, directDomains in
            guard let self else { return }
            _ = self.bridge?.setRuntimeNetworkConfig(coordURL: coordURL, directDomains: directDomains)
            if !coordURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.route == .pairing {
                self.probeSavedDevicesOnline()
            }
        }
        cloudAccount.onSessionCleared = { [weak self] in
            _ = self?.bridge?.setRuntimeRelayAuth(nil, clearAll: true)
        }
        cloudAccount.onRelayTokenUpdated = { [weak self] token in
            _ = self?.bridge?.setRuntimeRelayAuth(token, clearRelay: token == nil)
        }
        if let cachedNet = cloudAccount.latestNetworkConfig {
            _ = bridge?.setRuntimeNetworkConfig(coordURL: cachedNet.coordURL, directDomains: cachedNet.directDomains)
        }
        if let cachedRelay = cloudAccount.relayToken {
            _ = bridge?.setRuntimeRelayAuth(cachedRelay)
        }
    }

    public func requestCandidates() {
        sendExt("watch_list_candidates", payload: [:])
    }

    public func pinHostWindow(windowId: UInt32) {
        sendExt("watch_pin_window", payload: ["windowId": windowId])
    }

    public func closeRemotePin(_ pinId: String) {
        sendExt("watch_close_pin", payload: ["pinId": pinId])
        if selectedPinDetailID == pinId {
            selectedPinDetailID = nil
        }
    }

    public func togglePinWatch(_ pinId: String, enabled: Bool? = nil) {
        var body: [String: Any] = ["pinId": pinId]
        if let enabled { body["enabled"] = enabled }
        sendExt("watch_toggle", payload: body)
    }

    public func updatePinWatchRule(
        pinId: String,
        awaitingConfirmationEnabled: Bool? = nil,
        errorAnomalyEnabled: Bool? = nil,
        idleCompletionEnabled: Bool? = nil,
        aiVisionEnabled: Bool? = nil,
        aiPrompt: String? = nil
    ) {
        var body: [String: Any] = ["pinId": pinId]
        if let v = awaitingConfirmationEnabled { body["awaitingConfirmationEnabled"] = v }
        if let v = errorAnomalyEnabled { body["errorAnomalyEnabled"] = v }
        if let v = idleCompletionEnabled { body["idleCompletionEnabled"] = v }
        if let v = aiVisionEnabled { body["aiVisionEnabled"] = v }
        if let v = aiPrompt { body["aiPrompt"] = v }
        sendExt("watch_update_rule", payload: body)
    }

    public func triggerManualAIWatchAnalysis(_ pinId: String) {
        sendExt("watch_ai_analyze_once", payload: ["pinId": pinId])
    }

    public func askWatchAgent(pinId: String, question: String, setAsGoal: Bool, attachFrame: Bool = true) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        sendExt(
            "watch_agent_ask",
            payload: [
                "pinId": pinId,
                "question": q,
                "setAsGoal": setAsGoal,
                "attachFrame": attachFrame
            ]
        )
    }

    public func selectWatchSkill(pinId: String, skillId: String, saveAsAppDefault: Bool) {
        sendExt(
            "watch_skill_select",
            payload: [
                "pinId": pinId,
                "skillId": skillId,
                "saveAsAppDefault": saveAsAppDefault
            ]
        )
    }

    public func toggleListen(_ pinId: String, enabled: Bool? = nil) {
        guard allowControl else { return }
        var payload: [String: Any] = ["pinId": pinId]
        if let enabled { payload["enabled"] = enabled }
        sendExt("listen_toggle", payload: payload)
    }

    func workspaceAction(_ kind: String, pinId: String) {
        guard allowControl else { return }
        sendExt(kind, payload: ["pinId": pinId])
    }

    func follow(_ action: String, pin: String = "", botID: String = "", keyword: String = "") {
        guard allowControl else { return }
        let bot = watchRules[pin]?.live?.bot
        switch action {
        case "start": guard !hostScreenLocked, bot?.id.isEmpty == true, bot?.quickStart?.isEmpty == false else { return }
        case "request": guard !hostScreenLocked, follows?.contains(where: { $0.id == botID && $0.canRequest == true }) == true else { return }
        case "unshare": guard bot?.canUnshare == true, bot?.id == botID else { return }
        default: return
        }
        sendExt("workspace_follow", payload: ["actionKind": action, "pinId": pin, "botId": botID,
                                               "keyword": keyword.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    func updateLiveTask(_ pinId: String, _ action: String, value: String = "", enabled: Bool? = nil, name: String? = nil, keyword: String? = nil) {
        guard allowControl, watchRules[pinId]?.live != nil else { return }
        var payload: [String: Any] = ["pinId": pinId, "actionKind": action, "question": value]
        if let enabled { payload["enabled"] = enabled }
        if let name { payload["newName"] = name }
        if let keyword { payload["keyword"] = keyword }
        sendExt("workspace_task", payload: payload)
    }

    public func triggerListenQuickAction(_ pinId: String, actionKind: String) {
        sendExt("listen_quick_action", payload: ["pinId": pinId, "actionKind": actionKind])
    }

    public func askListenQuestion(_ pinId: String, question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        sendExt("listen_ask", payload: ["pinId": pinId, "question": q])
    }

    public func updateListenConfig(_ pinId: String, micEnabled: Bool? = nil, autoAnswerEnabled: Bool? = nil) {
        var body: [String: Any] = ["pinId": pinId]
        if let m = micEnabled { body["micEnabled"] = m }
        if let a = autoAnswerEnabled { body["autoAnswerEnabled"] = a }
        sendExt("listen_config", payload: body)
    }

    public func selectListenSkill(_ pinId: String, skillId: String) {
        sendExt("listen_skill_select", payload: ["pinId": pinId, "skillId": skillId])
    }

    public func renameListenSpeaker(pinId: String, entryId: String?, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var body: [String: Any] = ["pinId": pinId, "newName": clean]
        if let entryId { body["entryId"] = entryId }
        sendExt("listen_rename_speaker", payload: body)
    }

    // MARK: - Power & Privacy Curtain

    public func togglePrivacyCurtain(_ enabled: Bool, lockOnExit: Bool? = nil) {
        privacyCurtainEnabled = enabled
        if let lock = lockOnExit {
            privacyLockOnExit = lock
        }
        sendExt(
            "privacy_toggle",
            payload: [
                "enabled": enabled,
                "lockOnExit": lockOnExit ?? privacyLockOnExit
            ]
        )
    }

    public func toggleKeepAwake(_ enabled: Bool) {
        keepAwakeActive = enabled
        sendExt("keep_awake_toggle", payload: ["enabled": enabled])
    }

    public func wakeHostDisplay() {
        sendExt("wake_display", payload: [:])
    }

    public func toggleMobileStageFit(targetWidth: Int = 430, targetHeight: Int = 840) {
        let next = !activeAdaptState.mobileStageFitActive
        sendExt(
            "mobile_stage_fit",
            payload: [
                "enabled": next,
                "targetWidth": targetWidth,
                "targetHeight": targetHeight
            ]
        )
    }

    // MARK: - Remote Media & Input Control

    public func activateWindow(_ windowId: UInt32) {
        guard route == .remote, pendingWindowTarget == nil, windowId != activeWindowId,
              windowTopology.contains(where: { $0.window_id == windowId }) else { return }
        setActiveRemoteWindow(windowId)
        if newWindowBanner?.windowId != windowId {
            newWindowBanner = nil
        }
    }

    public func dismissNewWindowBanner() {
        newWindowBanner = nil
    }

    public func returnToPreviousWindow() {
        let target = (newWindowBanner?.previousWindowId ?? 0) != 0
            ? newWindowBanner!.previousWindowId
            : previousWindowId
        newWindowBanner = nil
        if target != 0, windowTopology.contains(where: { $0.kind != 2 && $0.window_id == target }) {
            activateWindow(target)
        }
    }

    public func cycleTopWindow(_ step: Int) -> (item: WindowTopologyItem, index: Int, total: Int)? {
        let topWindows = windowTopology.filter { $0.kind != 2 }
        guard topWindows.count > 1 else { return nil }
        let curIdx = topWindows.firstIndex(where: { $0.window_id == activeWindowId }) ?? -1
        let delta = step >= 0 ? 1 : -1
        let nextIdx = curIdx < 0 ? 0 : ((curIdx + delta) % topWindows.count + topWindows.count) % topWindows.count
        let nextItem = topWindows[nextIdx]
        newWindowBanner = nil
        activateWindow(nextItem.window_id)
        return (nextItem, nextIdx + 1, topWindows.count)
    }

    private var closeRefresh: Task<Void, Never>?

    func requestWindowClose(_ window: AppWindowBrief) {
        guard allowControl, route == .remote, let app = currentApp, let pid = window.ownerPID, pid > 0,
              pendingWindowTarget == nil, switchableWindows.contains(window) else { return }
        // Only hosts that understand targeted close may handle this. Never substitute a key press.
        sendExt("workspace_close_window", payload: ["action": 2, "bundleId": app.bundle_id,
                                                   "pid": pid, "windowId": window.id])
        closeRefresh?.cancel()
        closeRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.requestHostAppLibrary(includeInstalled: false)
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.route == .remote,
                  self.currentApp?.bundle_id == app.bundle_id,
                  self.switchableWindows.contains(where: { $0.id == window.id }) else { return }
            self.showToast(L10nStore.shared.t("workspace.still_open"))
        }
    }

    private func syncTouchMode() {
        guard allowControl, activeWindowId != 0, connectionPhase.isConnected else { return }
        let snap = activeWindowId != DingPinLinkConstants.fullDesktopWindowID && touchMode == .directTouch
        sendExt("touch_native_config", payload: ["magneticSnapEnabled": snap])
    }

    public func toggleTouchMode() {
        touchMode = (touchMode == .directTouch) ? .trackpad : .directTouch
        if touchMode == .trackpad {
            rightClickArmed = false
        }
        UserDefaults.standard.set(touchMode.rawValue, forKey: Self.touchModePrefKey(for: activeWindowId))
        syncTouchMode()
        showToast(L10nStore.shared.f("ws.toast_mode", touchMode.label))
    }

    public func triggerOrArmRightClick() {
        guard allowControl else {
            showToast(L10nStore.shared.t("ws.adapt_readonly"))
            return
        }
        if touchMode == .trackpad {
            dispatchRightClickNormalized(nx: Float(cursorPos.x), ny: Float(cursorPos.y))
        } else {
            rightClickArmed.toggle()
        }
    }

    public func dispatchRightClickNormalized(nx: Float, ny: Float) {
        rightClickArmed = false
        sendMouseNormalized(nx: nx, ny: ny, eventType: 0, button: 1, clickCount: 0)
        sendMouseNormalized(nx: nx, ny: ny, eventType: 1, button: 1, clickCount: 1)
        sendMouseNormalized(nx: nx, ny: ny, eventType: 2, button: 1, clickCount: 1)
    }

    public func requestHostAppLibrary(includeInstalled: Bool = true) {
        bridge?.requestAppList(includeInstalled: includeInstalled)
    }

    public func performAppAction(action: Int32, bundleID: String, pid: UInt32 = 0, windowID: UInt32 = 0) {
        guard allowControl else {
            showToast(L10nStore.shared.t("ws.adapt_readonly"))
            return
        }
        let sent = bridge?.sendAppAction(action: action, bundleID: bundleID, pid: pid, windowID: windowID) ?? false
        if !sent {
            sendExt("app_library_action", payload: [
                "action": Int(action),
                "bundleId": bundleID,
                "pid": pid,
                "windowId": windowID
            ])
        }
        if action != 0 {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.requestHostAppLibrary(includeInstalled: true)
            }
        }
    }

    private func clearPendingWindowSelection() {
        pendingWindowTimeout?.cancel()
        pendingWindowTimeout = nil
        pendingWindowTarget = nil
        pendingRemotePinID = nil
        pendingRemoteTitle = nil
    }

    private func awaitRemoteWindow(_ target: RemoteWindowTarget, title: String, pinID: String? = nil) {
        sendCurrentStreamQuality()
        if route != .remote, target.windowID != DingPinLinkConstants.fullDesktopWindowID {
            requestHostAppLibrary(includeInstalled: false)
        }
        clearPendingWindowSelection()
        pendingWindowTarget = target
        pendingRemotePinID = pinID
        pendingRemoteTitle = title
        splitFocus = .rightChat
        activeAdaptState = .empty
        activeAdaptState.pinId = pinID
        activeAdaptState.bundleId = target.bundleID
        activeAdaptState.useVirtualDisplay = displayMode == "dedicated" && target.windowID != DingPinLinkConstants.fullDesktopWindowID
        route = .remote
        setActiveRemoteWindow(0)
        windowTopology = []
        knownNormalWindowIds = []
        previousWindowId = 0
        newWindowBanner = nil
        let selection = videoSelection
        pendingWindowTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, self.videoSelection == selection, self.pendingWindowTarget == target else { return }
            let revision = self.catalogRevision
            self.requestHostAppLibrary(includeInstalled: false)
            self.bridge?.requestKeyframe(windowID: 0) // Ask for fresh topology before reopening.
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard self.videoSelection == selection, self.pendingWindowTarget == target else { return }
            if pinID == nil, target.isDesktop || revision != self.catalogRevision,
               let id = target.retryID(in: self.remoteApps) {
                self.startRemoteSession(bundleID: target.bundleID, windowID: id)
            }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard self.videoSelection == selection, self.pendingWindowTarget == target else { return }
            self.startupFailed(.windowTimeout)
        }
    }

    private var currentRemoteTarget: RemoteWindowTarget {
        if let pendingWindowTarget { return pendingWindowTarget }
        let owner = windowTopology.first(where: { $0.window_id == activeWindowId })?.bundle_id ?? ""
        let bundle = owner.isEmpty ? activeAdaptState.bundleId : owner
        return RemoteWindowTarget(bundleID: bundle, windowID: activeWindowId)
    }

    private func startRemoteSession(bundleID: String, windowID: UInt32) {
        if bridge?.startRemoteSession(bundleID: bundleID, windowID: windowID) != true { startupFailed(.busy) }
    }

    private func startupFailed(_ stage: RemoteVideoStage) {
        pendingWindowTimeout?.cancel()
        pictureTimeout?.cancel()
        layoutWait?.cancel()
        videoStage = stage
    }

    private func reopenTarget(_ target: RemoteWindowTarget) {
        if target.isDesktop { openFullDesktopFallback(); return }
        let app = remoteApps.first { $0.bundle_id.caseInsensitiveCompare(target.bundleID) == .orderedSame }
        guard target.canResume else {
            if target.windowID == 0, let app { openHostApp(app) } else { exitRemoteToHome() }
            return
        }
        awaitRemoteWindow(target, title: app?.name ?? target.bundleID)
        if allowControl && supportsVirtualDisplay {
            sendExt("adapt_config", payload: ["useVirtualDisplay": displayMode == "dedicated"])
        }
        startRemoteSession(bundleID: target.bundleID, windowID: target.windowID)
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    func retryRemoteWindow() {
        guard route == .remote, videoStage.isError, connectionPhase.isConnected else { return }
        let target = currentRemoteTarget
        bridge?.stopRemoteSession(windowID: 0)
        if let pinID = pendingRemotePinID, let pin = watchedPins.first(where: { $0.id == pinID }) {
            openWatchedPinRemote(pin)
        } else {
            reopenTarget(target)
        }
    }

    private func watchFirstPicture() {
        pictureTimeout?.cancel()
        let selection = videoSelection
        pictureTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard let self, self.videoSelection == selection, self.route == .remote,
                  self.activeWindowId != 0, !self.videoStage.isError, self.videoStage != .ready else { return }
            self.startupFailed(.pictureTimeout)
        }
    }

    private func selectPendingRemoteWindow() {
        guard let target = pendingWindowTarget,
              let selected = target.find(in: windowTopology, apps: remoteApps) else { return }
        knownNormalWindowIds = Set(windowTopology.lazy.filter { $0.kind != 2 }.map(\.window_id))
        clearPendingWindowSelection()
        setActiveRemoteWindow(selected.window_id)
    }

    private func setActiveRemoteWindow(_ windowID: UInt32) {
        if pendingVisit?.window != windowID { pendingVisit = nil }
        releasePointer()
        touchFeedback = nil
        stickyModifiers = 0
        videoTelemetry = VideoTelemetry()
        hostVideoStats = nil
        pictureTimeout?.cancel()
        layoutWait?.cancel()
        videoStage = .waiting
        videoSelection &+= 1
        videoPipeline.resetForWindow(windowID, selection: videoSelection)
        activeWindowId = windowID
        if windowID != 0 {
            watchFirstPicture()
            bridge?.requestKeyframe(windowID: windowID)
        }
    }

    private func showWindowUnavailable() {
        exitRemoteToHome()
        showToast(L10nStore.shared.t("remote.window_unavailable", default: "The selected window is unavailable. Try opening it again."))
    }

    private func lastWindowKey(_ bundle: String) -> String {
        "tally.lastWindow.\(bookStore.lastDeviceID).\(bundle.lowercased())"
    }

    func preferredWindow(_ app: RemoteAppSummary) -> UInt32 {
        let last = UInt32(clamping: UserDefaults.standard.integer(forKey: lastWindowKey(app.bundle_id)))
        let pins = watchedPins.filter { $0.bundleID.caseInsensitiveCompare(app.bundle_id) == .orderedSame }
        return app.preferredWindow(last: last, pinned: pins.compactMap(\.windowId))
    }

    var currentApp: RemoteAppSummary? {
        guard activeWindowId != 0, activeWindowId != DingPinLinkConstants.fullDesktopWindowID else { return nil }
        let bundle = activeAdaptState.bundleId
        return remoteApps.first { $0.bundle_id.caseInsensitiveCompare(bundle) == .orderedSame }
    }

    var switchableWindows: [AppWindowBrief] {
        guard let app = currentApp else { return [] }
        var list = app.windows ?? []
        for item in windowTopology where item.bundle_id?.caseInsensitiveCompare(app.bundle_id) == .orderedSame {
            if item.kind == 2 { list.removeAll { $0.id == item.id } }
            else if !list.contains(where: { $0.id == item.id }) {
                list.append(AppWindowBrief(window_id: item.id, title: item.displayTitle))
            }
        }
        return list
    }

    private var previewRequest: String?
    private var previews: [UInt32: AppWindowPreview] = [:]

    func clearWindowPreviews() {
        previewRequest = nil
        previews.removeAll()
    }

    func requestWindowPreviews() {
        clearWindowPreviews()
        guard route == .remote, allowControl, let app = currentApp else { return }
        let targets = switchableWindows.compactMap { window -> [String: UInt32]? in
            guard let pid = window.ownerPID, pid > 0, !window.is_minimized else { return nil }
            return ["pid": pid, "windowId": window.id]
        }
        guard !targets.isEmpty else { return }
        let id = UUID().uuidString
        previewRequest = id
        sendExt("workspace_previews", payload: ["requestId": id, "bundleId": app.bundle_id,
                                                  "previewTargets": Array(targets.prefix(12))])
    }

    func previewImage(for window: AppWindowBrief) -> String? {
        guard let app = currentApp else { return nil }
        if let image = previews[window.id], image.matches(request: previewRequest, app: app) { return image.imageBase64 }
        guard let pin = watchedPins.first(where: { $0.windowId == window.id &&
            $0.bundleID.caseInsensitiveCompare(app.bundle_id) == .orderedSame }) else { return nil }
        return pinThumbnails[pin.id]?.imageBase64
    }

    func switchAppWindow(_ id: UInt32) {
        guard let app = currentApp, id != activeWindowId, switchableWindows.contains(where: { $0.id == id }) else { return }
        if windowTopology.contains(where: { $0.id == id && $0.kind != 2 && $0.bundle_id?.caseInsensitiveCompare(app.bundle_id) == .orderedSame }) {
            previousWindowId = activeWindowId
            activateWindow(id)
        } else {
            let previous = activeWindowId
            openHostApp(app, windowID: id)
            previousWindowId = previous
        }
    }

    public func openHostApp(_ app: RemoteAppSummary, windowID requested: UInt32 = 0) {
        let windowID = requested == 0 ? preferredWindow(app) : requested
        if windowID != 0, let pin = watchedPins.first(where: {
            $0.bundleID.caseInsensitiveCompare(app.bundle_id) == .orderedSame && $0.windowId == windowID
        }) { openWatchedPinRemote(pin); return }
        guard allowControl || (app.is_installed_only != true && windowID != 0) else { return }
        selectedPinDetailID = nil
        awaitRemoteWindow(RemoteWindowTarget(bundleID: app.bundle_id, windowID: windowID), title: app.name)
        if app.is_installed_only == true || windowID == 0 {
            performAppAction(action: 0, bundleID: app.bundle_id, pid: app.pid, windowID: windowID)
        }
        if allowControl && supportsVirtualDisplay {
            sendExt("adapt_config", payload: ["useVirtualDisplay": displayMode == "dedicated"])
        }
        startRemoteSession(bundleID: app.bundle_id, windowID: windowID)
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    public func toggleVideoFitMode() {
        videoFitMode = (videoFitMode == .fit) ? .fill : .fit
    }

    private func sendCurrentStreamQuality() {
        bridge?.sendStreamQuality(
            preset: streamQualityPreset,
            link: linkQuality,
            disableHEVC: hevcFailedThisSession,
            highRefreshEnabled: highRefreshEnabled && UIScreen.main.maximumFramesPerSecond > 60
        )
    }

    public func setHighRefreshEnabled(_ enabled: Bool) {
        guard highRefreshEnabled != enabled else { return }
        highRefreshEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.highRefreshPrefKey)
        sendCurrentStreamQuality()
    }

    public func selectStreamQuality(_ preset: StreamQualityPreset) {
        streamQualityPreset = preset
        UserDefaults.standard.set(preset.rawValue, forKey: Self.qualityPrefKey)
        sendCurrentStreamQuality()
        showToast(L10nStore.shared.f("ws.toast_quality", preset.shortLabel))
    }

    public func toggleAudio() {
        audioEnabled.toggle()
        audioPlayer.setMuted(!audioEnabled)
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    public func toggleMuteHostSpeakers() {
        muteHostSpeakers.toggle()
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    public func toggleStickyModifier(_ bit: UInt32) {
        if (stickyModifiers & bit) != 0 {
            stickyModifiers &= ~bit
        } else {
            stickyModifiers |= bit
        }
    }

    func sendHardwarePointer(nx: Float, ny: Float, eventType: UInt8, button: UInt32, clickCount: UInt32) {
        guard activeWindowId != 0, allowControl else { return }
        switch eventType {
        case 1:
            releasePointer()
            heldPointer = (activeWindowId, nx, ny, button, clickCount)
        case 2, 3:
            // A drag may finish after its original window was closed or switched.
            guard heldPointer?.windowID == activeWindowId, heldPointer?.button == button else { return }
            if eventType == 2 { heldPointer = nil }
            else { heldPointer = (activeWindowId, nx, ny, button, clickCount) }
        default:
            guard heldPointer == nil else { return }
        }
        sendMouseNormalized(nx: nx, ny: ny, eventType: eventType, button: button, clickCount: clickCount)
    }

    func releasePointer() {
        guard let held = heldPointer else { return }
        heldPointer = nil
        guard held.windowID == activeWindowId else { return }
        sendMouseNormalized(nx: held.x, ny: held.y, eventType: 2, button: held.button, clickCount: held.clicks)
    }

    public func sendMouseNormalized(
        nx: Float,
        ny: Float,
        eventType: UInt8,
        button: UInt32 = 0,
        clickCount: UInt32 = 1
    ) {
        let wid = activeWindowId
        guard wid != 0, allowControl else { return }
        let clampedX = max(0, min(1, nx))
        let clampedY = max(0, min(1, ny))
        cursorPos = CGPoint(x: CGFloat(clampedX), y: CGFloat(clampedY))
        bridge?.sendMouseEvent(
            windowID: wid,
            x: clampedX,
            y: clampedY,
            eventType: eventType,
            button: button,
            clickCount: clickCount,
            modifiers: stickyModifiers
        )
    }

    public func sendScrollNormalized(nx: Float, ny: Float, dx: Float, dy: Float) {
        guard activeWindowId != 0, allowControl else { return }
        bridge?.sendScrollEvent(
            windowID: activeWindowId,
            x: max(0, min(1, nx)),
            y: max(0, min(1, ny)),
            deltaX: dx,
            deltaY: dy,
            isContinuous: true,
            modifiers: stickyModifiers
        )
    }

    public func sendScrollNormalizedPhased(
        nx: Float,
        ny: Float,
        dx: Float,
        dy: Float,
        scrollPhase: UInt32,
        momentumPhase: UInt32
    ) {
        guard activeWindowId != 0, allowControl else { return }
        bridge?.sendScrollEventPhased(
            windowID: activeWindowId,
            x: max(0, min(1, nx)),
            y: max(0, min(1, ny)),
            deltaX: dx,
            deltaY: dy,
            isContinuous: true,
            modifiers: stickyModifiers,
            scrollPhase: scrollPhase,
            momentumPhase: momentumPhase
        )
    }

    public func toggleSnugEnabled() {
        snugController.toggleEnabled()
        syncSnugViewport(forceRestoreAll: !snugController.spec.enabled)
    }

    public func setSnugDensity(_ preset: SnugDensityPreset) {
        let delta = snugController.setDensity(preset)
        if snugController.spec.enabled { syncSnugViewport(explicitFontZoomDelta: delta) }
    }

    public func setSnugDensityPercent(_ percent: Int) {
        snugController.setDensityPercent(percent)
        if snugController.spec.enabled { syncSnugViewport() }
    }

    public func stepSnugDensityPercent(_ delta: Int) {
        snugController.stepDensityPercent(delta)
        if snugController.spec.enabled { syncSnugViewport() }
    }

    public func toggleSnugFollowRotation() {
        snugController.toggleFollowRotation()
        syncSnugViewport()
    }

    public func toggleSnugExcludedBundle(_ bundleID: String) {
        snugController.toggleExcludedBundle(bundleID)
        syncSnugViewport()
    }

    public func setSnugDisconnectGrace(_ grace: SnugDisconnectGrace) {
        snugController.setDisconnectGrace(grace)
        if snugController.spec.enabled { syncSnugViewport() }
    }

    public func toggleSnugPreserveWidth() {
        snugController.togglePreserveWidth()
        if snugController.spec.enabled { syncSnugViewport() }
    }

    public func stepSnugFontZoom(_ delta: Int) {
        guard let applied = snugController.stepFontZoom(delta) else { return }
        syncSnugViewport(explicitFontZoomDelta: applied)
    }

    public func restoreSnugWindowsNow() {
        snugController.disableForRestore()
        syncSnugViewport(forceRestoreAll: true)
    }

    public func syncSnugViewport(
        canvasWidthPt: Float? = nil,
        canvasHeightPt: Float? = nil,
        densityScale: Float? = nil,
        isTablet: Bool? = nil,
        explicitFontZoomDelta: Int = 0,
        forceRestoreAll: Bool = false
    ) {
        if let canvasWidthPt { snugController.spec.canvasWidthPt = canvasWidthPt }
        if let canvasHeightPt { snugController.spec.canvasHeightPt = canvasHeightPt }
        if let densityScale { snugController.spec.densityScale = densityScale }
        if let isTablet { snugController.spec.isTablet = isTablet }

        let spec = snugController.spec
        guard connectionPhase.isConnected || forceRestoreAll else { return }
        if (spec.canvasWidthPt < 180 || spec.canvasHeightPt < 180) && !forceRestoreAll { return }

        let isExcluded = snugController.isBundleExcluded(activeAdaptState.bundleId)
        let isLandscapePhone = !spec.isTablet && spec.canvasWidthPt > spec.canvasHeightPt && spec.canvasHeightPt > 0
        let blockedByRotation = !spec.followRotation && isLandscapePhone
        let shouldEnable = spec.enabled && !forceRestoreAll && !isExcluded && !blockedByRotation

        _ = bridge?.sendMobileViewport(
            enabled: shouldEnable,
            canvasWidthPt: max(180, spec.canvasWidthPt),
            canvasHeightPt: max(180, spec.canvasHeightPt),
            devicePixelRatio: max(1, spec.densityScale),
            preferredBaseWidth: spec.preferredBaseWidth,
            deviceKind: spec.deviceKind,
            targetWindowID: activeWindowId,
            fontZoomDelta: Int32(explicitFontZoomDelta),
            hasDefaultZoomOverride: true,
            defaultZoomSteps: Int32(spec.fontZoomSteps),
            heightOverflowPolicy: spec.preserveWidthOnOverflow ? 1 : 0,
            deferRestoreUntilDisconnect: spec.deferRestoreUntilDisconnect,
            hasDisconnectGraceOverride: true,
            disconnectGraceSecs: UInt32(spec.disconnectGrace.rawValue),
            forceRestoreAll: forceRestoreAll
        )
    }

    public func cycleWatchedPin(_ stepDelta: Int) {
        let appPins = watchedPins.filter { $0.isFullDesktop != true }
        guard !appPins.isEmpty else {
            openFullDesktopFallback()
            return
        }
        let curId = activeAdaptState.pinId
        let curIdx = appPins.firstIndex(where: { $0.id == curId }) ?? -1
        let nextIdx = curIdx < 0 ? 0 : ((curIdx + stepDelta) % appPins.count + appPins.count) % appPins.count
        openWatchedPinRemote(appPins[nextIdx])
    }

    public func startLiveLinkDiagnosis() {
        guard let bridge else {
            diagStore.failEarly()
            return
        }
        diagStore.beginRun()
        let storeRef = diagStore
        let ok = bridge.diagnoseActiveSession(
            onProgress: { step in
                Task { @MainActor in storeRef.handleProgress(step) }
            },
            onResult: { json in
                Task { @MainActor in storeRef.handleResultJSON(json) }
            }
        )
        if !ok {
            diagStore.failEarly()
        }
    }

    public var preferredDiagnosticDevice: DeviceBookEntry? {
        savedDevices.first { $0.id == bookStore.lastDeviceID } ?? savedDevices.max { $0.lastConnectedMs < $1.lastConnectedMs }
    }

    public func startTargetLinkDiagnosis(target: String, pin: String, mode: ConnectionMode = .dingpin) {
        let clean = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bridge, !clean.isEmpty else {
            diagStore.failEarly()
            return
        }
        var entry = savedDevices.first { $0.connectionMode == mode && $0.connectionTarget == clean }
            ?? DeviceBookEntry(alias: "", target: clean)
        entry.connectionMode = mode
        if mode == .tailscale { entry.tailscaleAddress = clean }
        if !pin.isEmpty { entry.savedPin = pin.trimmingCharacters(in: .whitespacesAndNewlines) }
        diagStore.beginRun()
        let storeRef = diagStore
        let ok = bridge.diagnoseTarget(
            entry,
            onProgress: { step in
                Task { @MainActor in storeRef.handleProgress(step) }
            },
            onResult: { json in
                Task { @MainActor in storeRef.handleResultJSON(json) }
            }
        )
        if !ok {
            diagStore.failEarly()
        }
    }

    public func cancelLinkDiagnosis() {
        bridge?.cancelDiagnosis()
        diagStore.failEarly()
    }

    func diagnosticLog() -> String {
        var lines = [
            "Tally \(AppUpdateService.currentVersion) · iOS \(UIDevice.current.systemVersion)",
            ISO8601DateFormatter().string(from: Date())
        ]
        lines += connectionLog
        if let report = diagStore.report {
            lines.append("diagnosis ok=\(report.ok) rtt=\(report.rtt_avg_ms)ms jitter=\(report.jitter_ms)ms")
            lines.append("loss=\(report.loss_percent)% downlink=\(report.downlink_mbps)Mbps")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func sendKeyTap(keyCode: UInt32, modifiers: UInt32? = nil, isRepeat: Bool = false) {
        let wid = activeWindowId
        guard wid != 0, allowControl, videoStage == .ready, pendingWindowTarget == nil else { return }
        let mods = modifiers ?? stickyModifiers
        bridge?.sendKeyEvent(windowID: wid, keyCode: keyCode, isDown: true, isRepeat: isRepeat, modifiers: mods)
        bridge?.sendKeyEvent(windowID: wid, keyCode: keyCode, isDown: false, isRepeat: false, modifiers: mods)
        if modifiers == nil && stickyModifiers != 0 {
            stickyModifiers = 0
        }
    }

    public func commitImeText(_ text: String) {
        guard !text.isEmpty, activeWindowId != 0, allowControl, videoStage == .ready, pendingWindowTarget == nil else { return }
        if stickyModifiers != 0, text.count == 1, let ch = text.first,
           let mapped = MacKeyCodes.asciiKey(for: ch) {
            let mods = stickyModifiers | mapped.extraModifiers
            stickyModifiers = 0
            sendKeyTap(keyCode: mapped.keyCode, modifiers: mods)
            return
        }
        bridge?.sendTextCommit(windowID: activeWindowId, text: text)
    }

    public func sendQuickCommand(_ command: String, pressReturn: Bool = true) {
        guard activeWindowId != 0, allowControl, videoStage == .ready, pendingWindowTarget == nil else { return }
        if !command.isEmpty {
            bridge?.sendTextCommit(windowID: activeWindowId, text: command)
        }
        if pressReturn {
            sendKeyTap(keyCode: MacKeyCodes.return, modifiers: 0)
        }
    }

    public func requestKeyframe() {
        guard activeWindowId != 0 else { return }
        bridge?.requestKeyframe(windowID: activeWindowId)
        showToast(L10nStore.shared.t("ws.toast_keyframe"))
    }

    public func resizeActiveWindowToViewport(_ size: CGSize) {
        guard activeWindowId != 0, activeWindowId != DingPinLinkConstants.fullDesktopWindowID else { return }
        bridge?.sendResizeWindow(windowID: activeWindowId, width: Float(size.width), height: Float(size.height))
    }

    public func pushClipboardTextToHost() {
        let text = UIPasteboard.general.string ?? ""
        guard !text.isEmpty else { return }
        let hash = Self.sha256Hex(text)
        lastSyncedClipboardText = text
        bridge?.sendClipboardText(hash: hash, text: text)
        showToast(L10nStore.shared.t("vm.clipboard_pushed"))
    }

    public func dismissInAppWatchAlert() {
        inAppWatchAlert = nil
    }

    public func showToast(_ text: String) {
        toastMessage = text
        toastClearTask?.cancel()
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            self?.toastMessage = nil
        }
    }

    // MARK: - Private Setup & Event Handling

    private func setupBridge() {
        let created = DingPinTransportBridge(deviceName: UIDevice.current.name)
        created?.setDirectOnly(directOnlyNoRelay)

        created?.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.handleStatusUpdate(status)
            }
        }
        created?.onControlEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleControlEvent(event)
            }
        }
        created?.onVideoFrame = { [weak self] packet in
            self?.videoPipeline.consumeFrame(packet)
        }
        created?.onAudioFrame = { [weak self] packet in
            self?.audioPlayer.consumeFrame(packet)
        }

        self.bridge = created
    }

    @ObservationIgnored private var layoutWait: Task<Void, Never>?
    private var needsMobileLayout: Bool {
        let spec = snugController.spec
        return spec.enabled && activeWindowId != DingPinLinkConstants.fullDesktopWindowID &&
            !snugController.isBundleExcluded(activeAdaptState.bundleId) &&
            (spec.followRotation || spec.isTablet || spec.canvasWidthPt <= spec.canvasHeightPt)
    }
    private func firstPicture(_ id: UInt32) {
        pictureTimeout?.cancel()
        layoutWait?.cancel()
        guard needsMobileLayout else { revealPicture(id); return }
        videoStage = .adapting
        layoutWait = Task { @MainActor [weak self] in
            var gate = MobileLayoutGate()
            let start = DispatchTime.now().uptimeNanoseconds
            while !Task.isCancelled {
                guard let self, self.activeWindowId == id, self.route == .remote, self.videoStage == .adapting else { return }
                let spec = self.snugController.spec, frame = self.videoTelemetry
                let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                if !self.needsMobileLayout || gate.ready(width: frame.width, height: frame.height, canvasWidth: spec.canvasWidthPt,
                                                        canvasHeight: spec.canvasHeightPt, elapsed: elapsed) {
                    self.revealPicture(id); return
                }
                do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
            }
        }
    }
    private func revealPicture(_ id: UInt32) {
        guard id != 0, activeWindowId == id, route == .remote else { return }
        videoStage = .ready
        if let visit = self.pendingVisit {
            self.pendingVisit = nil
            if validVisit(visit, pin: activeAdaptState.pinId, window: id) {
                if follows != nil {
                    sendReadItems(visit.pin, ids: [visit.event])
                } else if let bot = visit.bot {
                    updateLiveTask(visit.pin, "botHandle", value: bot, name: visit.event)
                } else {
                    sendExt("workspace_read_item", payload: ["pinId": visit.pin, "entryId": visit.event])
                }
            }
        }
        if let app = self.currentApp, app.windows?.contains(where: { $0.id == id }) == true {
            UserDefaults.standard.set(Int(id), forKey: self.lastWindowKey(app.bundle_id))
        }
    }

    private func setupMediaCallbacks() {
        videoPipeline.onVideoStage = { [weak self] id, stage, selection in
            Task { @MainActor [weak self] in
                guard let self, self.videoSelection == selection, self.activeWindowId == id else { return }
                if self.videoStage.isError && stage != .ready { return }
                if stage == .waiting && [.recovering, .inTransit].contains(self.videoStage) { return }
                if stage == .waiting && self.videoStage == .ready { self.watchFirstPicture() }
                if stage == .ready { self.firstPicture(id) }
                else { self.layoutWait?.cancel(); self.videoStage = stage }
            }
        }
        videoPipeline.onTelemetryUpdate = { [weak self] id, snap, selection in
            Task { @MainActor [weak self] in
                guard self?.videoSelection == selection, self?.activeWindowId == id else { return }
                self?.videoTelemetry = snap
            }
        }
        videoPipeline.onHevcFailure = { [weak self] wid in
            Task { @MainActor [weak self] in
                guard let self, self.connectionPhase.isConnected, self.activeWindowId == wid,
                      !self.videoStage.isError, !self.hevcFailedThisSession else { return }
                self.hevcFailedThisSession = true
                self.sendCurrentStreamQuality()
                self.bridge?.requestKeyframe(windowID: wid)
            }
        }
        videoPipeline.onNeedKeyframe = { [weak self] wid in
            Task { @MainActor [weak self] in
                guard let self, self.activeWindowId == wid, !self.videoStage.isError else { return }
                self.bridge?.requestKeyframe(windowID: wid)
            }
        }
    }

    private var isAlreadyProAccount: Bool {
        cloudAccount.isPro || cloudAccount.entitlement.features.proRelay
    }

    private func markPendingHostOffline() {
        guard let entry = pendingConnection, !entry.id.isEmpty else { return }
        let existing = probeResults[entry.id]
        probeResults[entry.id] = DeviceProbeResultModel(
            id: entry.id,
            online: false,
            via: "offline",
            remote_name: existing?.remote_name ?? ""
        )
    }

    private func handleStatusUpdate(_ raw: String) {
        if raw.hasPrefix("progress|") {
            let base = connectionProgress ?? ConnectionProgressState(targetLabel: pendingConnection?.displayAlias ?? "")
            connectionProgress = base.applyingProgressLine(raw, isAlreadyPro: isAlreadyProAccount)
        } else if raw.hasPrefix("connected to host:") {
            guard connectionPhase.isConnecting else { return }
            let actualHost = raw.dropFirst("connected to host:".count)
                .components(separatedBy: " (").first?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedAlias = (actualHost ?? L10nStore.shared.t("pair.computer"))
                .replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
            hostName = resolvedAlias
            hevcFailedThisSession = false
            lastCloudConnectFailure = .none
            connectionProgress = nil
            relayProPrompt = nil
            connectionPhase = .connected(resolvedAlias)
            sendCurrentStreamQuality()
            finishNearbyDiscovery()
            Logger(subsystem: "app.dingpin.remote", category: "video").info("Transport connected")
            if route == .pairing {
                route = .home
            }
            recordSuccessfulConnection(alias: resolvedAlias)
            supportsVirtualDisplay = true
            snugController.selectHost(bookStore.lastDeviceID)
            virtualDisplayEnabled = UserDefaults.standard.object(forKey: displayPreferenceKey) as? Bool
                ?? UserDefaults.standard.object(forKey: Self.virtualDisplayPrefKey) as? Bool ?? true
            requestSnapshot()
            requestAgentHooksFeed()
            startSnapshotPolling()
        } else if raw.hasPrefix("disconnected") || raw.hasPrefix("closed") {
            if case .connected = connectionPhase {
                if raw == "disconnected from host: timeout", !usedTimeoutRetry,
                   autoReconnectLastHost, canUseApp, sceneIsForeground, scannedPairing == nil,
                   let saved = savedDevices.first(where: {
                       $0.id == bookStore.lastDeviceID && !$0.remoteDeviceId.isEmpty &&
                           $0.remoteDeviceId == pendingConnection?.remoteDeviceId && $0.port == pendingConnection?.port &&
                           $0.connectionTarget == pendingConnection?.connectionTarget &&
                           $0.connectionMode == pendingConnection?.connectionMode
                   }) {
                    endConnection(retrying: true)
                    beginConnection(saved, source: saved.id, timeoutRetry: true)
                } else {
                    disconnect()
                }
            } else if case .connecting = connectionPhase {
                if relayProPrompt == nil { connectionProgress = nil }
                connectionPhase = .error(L10nStore.shared.t("pair.connection_failed"))
            }
        } else if raw.hasPrefix("connect failed:") {
            guard connectionPhase.isConnecting else { return }
            let rawReason = String(raw.dropFirst("connect failed:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let probeOnline = pendingConnection.flatMap { probeResults[$0.id]?.online }
            if let resolution = ConnectionFailurePolicy.resolveRelayRequiresPro(
                rawReason: rawReason,
                isAlreadyPro: isAlreadyProAccount,
                cloudFailure: lastCloudConnectFailure,
                probeOnline: probeOnline,
                deviceID: pendingConnection?.id ?? "",
                targetLabel: pendingConnection?.displayAlias ?? ""
            ) {
                switch resolution {
                case .showProUpgrade(let prompt):
                    relayProPrompt = prompt
                    var nextProgress = connectionProgress ?? ConnectionProgressState(targetLabel: prompt.targetLabel)
                    nextProgress.relay = .requiresPro
                    if !prompt.localNat.isEmpty { nextProgress.localNat = prompt.localNat }
                    if !prompt.remoteNat.isEmpty { nextProgress.remoteNat = prompt.remoteNat }
                    connectionProgress = nextProgress
                    connectionPhase = .error(L10nStore.shared.t("conn.relay_requires_pro_title"))
                case .showError(let reasonKey, let markHostOffline):
                    relayProPrompt = nil
                    connectionProgress = nil
                    if markHostOffline {
                        markPendingHostOffline()
                    }
                    connectionPhase = .error(L10nStore.shared.t(reasonKey))
                }
                return
            }
            connectionProgress = nil
            let isLanPairing = pendingConnection.map { $0.connectionMode == .dingpin && $0.target == $0.lanAddress } ?? false
            let hasSavedPin = pendingConnection?.savedPin.isEmpty == false
            let reasonKey = ConnectionFailurePolicy.classifyConnectionFailureKey(
                rawReason: rawReason,
                cloudFailure: lastCloudConnectFailure,
                hasSavedPin: hasSavedPin,
                isLanPairing: isLanPairing,
                localizedBadCodeOrPin: L10nStore.shared.t("home.error_bad_code_or_pin"),
                localizedRateLimited: L10nStore.shared.t("home.error_rate_limited")
            )
            if reasonKey == "conn.error_host_offline" {
                markPendingHostOffline()
                showsPairingPinPrompt = false
            } else if reasonKey == "home.error_bad_code_or_pin" &&
                (!hasSavedPin || connectionSource.hasPrefix("nearby:")) {
                showsPairingPinPrompt = true
            }
            connectionPhase = .error(L10nStore.shared.t(reasonKey))
        }
    }

    private func handleControlEvent(_ evt: ControlEventMessage) {
        guard connectionPhase.isConnected else { return }
        switch evt.type {
        case "link_quality":
            let previous = linkQuality
            linkQuality = LinkQualityState(
                linkMode: evt.link_mode ?? "",
                rttMs: evt.rtt_ms ?? 0,
                remoteAddr: evt.remote_addr ?? "",
                previous: previous
            )
            if streamQualityPreset.resolve(for: previous, highRefreshEnabled: highRefreshEnabled) !=
                streamQualityPreset.resolve(for: linkQuality, highRefreshEnabled: highRefreshEnabled) {
                sendCurrentStreamQuality()
            }

        case "list_apps_resp":
            catalogRevision &+= 1
            remoteApps = RemoteAppSummary.grouped(evt.apps ?? [])
            // A partial app list during an exit/reopen is not a close notification.
            selectPendingRemoteWindow()

        case "window_topology":
            guard route == .remote, pausedRemoteTargetForBackground == nil else { return }
            let prevActive = activeWindowId
            let previousWindow = windowTopology.first(where: { $0.window_id == prevActive })
            let rawItems = evt.windows ?? []
            let items = rawItems.map { item -> WindowTopologyItem in
                if item.kind == 1,
                   item.parent_window_id != 0,
                   (item.icon_png_b64 ?? "").isEmpty,
                   (item.width < 200 || item.height < 200) {
                    return WindowTopologyItem(
                        window_id: item.window_id,
                        parent_window_id: item.parent_window_id,
                        kind: 2,
                        rel_x: item.rel_x,
                        rel_y: item.rel_y,
                        width: item.width,
                        height: item.height,
                        title: item.title,
                        icon_png_b64: nil,
                        bundle_id: item.bundle_id
                    )
                }
                return item
            }
            windowTopology = items
            if pendingWindowTarget != nil {
                selectPendingRemoteWindow()
                return
            }
            let activeWindows = items.filter { $0.kind != 2 }
            let activeIds = Set(activeWindows.map(\.window_id))
            if !knownNormalWindowIds.isSubset(of: activeIds) { requestHostAppLibrary(includeInstalled: false) }
            if !activeIds.contains(previousWindowId) {
                previousWindowId = 0
            }
            if let curBanner = newWindowBanner, !activeIds.contains(curBanner.windowId) {
                newWindowBanner = nil
            }

            if prevActive != 0 && prevActive != DingPinLinkConstants.fullDesktopWindowID {
                let currentWindow = activeWindows.first(where: { $0.window_id == prevActive })
                let appWindow = currentWindow ?? previousWindow
                let siblings = appWindow.map { owner in activeWindows.filter { $0.isInSameApp(as: owner) } } ?? []
                if currentWindow != nil, !knownNormalWindowIds.isEmpty,
                   let newlyOpened = siblings.first(where: {
                       $0.window_id != prevActive && !knownNormalWindowIds.contains($0.window_id) && $0.kind == 1
                   }) {
                    previousWindowId = prevActive
                    activateWindow(newlyOpened.window_id)
                    newWindowBanner = NewWindowFollowBanner(
                        windowId: newlyOpened.window_id,
                        title: newlyOpened.displayTitle,
                        previousWindowId: prevActive
                    )
                } else if currentWindow == nil {
                    let fallback = siblings.first(where: { $0.window_id == previousWindowId }) ?? siblings.first
                    if let fallback {
                        activateWindow(fallback.window_id)
                    } else {
                        let bundleID = previousWindow?.bundle_id ?? activeAdaptState.bundleId
                        // A transient capture gap is not confirmation that the last window closed.
                        awaitRemoteWindow(RemoteWindowTarget(bundleID: bundleID, windowID: prevActive),
                                          title: previousWindow?.displayTitle ?? L10nStore.shared.t("ws.current_window"))
                        requestHostAppLibrary(includeInstalled: false)
                        return
                    }
                    newWindowBanner = nil
                }
            }
            knownNormalWindowIds = activeIds

        case "cursor":
            cursorKind = evt.kind ?? "arrow"

        case "clipboard_sync":
            if evt.clip_kind == 0, let text = evt.text, !text.isEmpty, text != lastSyncedClipboardText {
                lastSyncedClipboardText = text
                UIPasteboard.general.string = text
            }

        case "notification":
            let title = (evt.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = (evt.subtitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = (evt.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isAgent = evt.app_bundle_id == "app.tally.agent"
            guard isAgent || !title.isEmpty || !body.isEmpty else { break }
            let dedupKey = "\(bookStore.lastDeviceID):\(evt.timestamp_ms ?? 0):\(title):\(subtitle)"
            guard !seenNotificationKeys.contains(dedupKey) else { break }
            seenNotificationKeys.append(dedupKey)
            if seenNotificationKeys.count > 256 { seenNotificationKeys.removeFirst() }

            let content = UNMutableNotificationContent()
            content.title = title.isEmpty ? "Tally Agent" : title
            if !subtitle.isEmpty {
                content.subtitle = subtitle
            }
            content.body = body.isEmpty ? subtitle : body
            content.sound = .default
            content.userInfo = [
                "kind": isAgent ? "agent_alert" : "host_notification",
                "deviceID": bookStore.lastDeviceID
            ]
            let idSuffix = "\(evt.timestamp_ms ?? UInt64(Date().timeIntervalSince1970 * 1000))-\(abs(dedupKey.hashValue))"
            let req = UNNotificationRequest(
                identifier: "tally-agent-\(idSuffix)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(req)
            if isAgent {
                requestAgentHooksFeed()
            }
            if route == .remote {
                let toastHeadline = subtitle.isEmpty ? title : subtitle
                if !toastHeadline.isEmpty {
                    showToast(toastHeadline)
                }
            }

        case "dingpin_ext":
            handleExtensionEvent(kind: evt.kind ?? "", payloadJSON: evt.payload_json ?? "{}")

        default:
            break
        }
    }

    private func handleExtensionEvent(kind: String, payloadJSON: String) {
        guard let data = payloadJSON.data(using: .utf8) else { return }
        let decoder = JSONDecoder()

        switch kind {
        case "video_stats":
            if let stats = try? decoder.decode(HostVideoStats.self, from: data),
               activeWindowId != 0, stats.windowId == activeWindowId { hostVideoStats = stats }

        case "capture_state":
            guard activeWindowId != 0, let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (response["windowId"] as? NSNumber)?.uint32Value == activeWindowId else { return }
            switch response["state"] as? String {
            case "recovering", "failed":
                layoutWait?.cancel()
                videoStage = response["state"] as? String == "failed" ? .failed : .recovering
                if videoStage == .failed { pendingVisit = nil; pictureTimeout?.cancel() }
                videoSelection &+= 1
                if videoStage == .recovering { watchFirstPicture() }
                videoPipeline.resetForWindow(activeWindowId, selection: videoSelection)
            case "streaming" where [.waiting, .recovering, .failed].contains(videoStage):
                let resuming = videoStage != .waiting
                videoStage = .inTransit
                if resuming { watchFirstPicture(); bridge?.requestKeyframe(windowID: activeWindowId) }
            default: break
            }

        case "session_target_unavailable":
            guard route == .remote,
                  let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let failedID = (response["windowId"] as? NSNumber)?.uint32Value ?? 0
            let pending = pendingWindowTarget
            func unavailable() {
                if response["closed"] as? Bool == true { showWindowUnavailable() }
                else { startupFailed(.busy) }
            }
            if let pinID = response["pinId"] as? String {
                if pinID == pendingRemotePinID { unavailable() }
            } else if failedID != 0 {
                guard failedID == (pending?.windowID ?? activeWindowId) else { return }
                if pending == nil, response["closed"] as? Bool == true, let app = currentApp {
                    let remaining = switchableWindows.filter { $0.id != failedID }
                    if let next = remaining.first(where: { $0.id == previousWindowId }) ?? remaining.first {
                        requestHostAppLibrary(includeInstalled: false)
                        openHostApp(app, windowID: next.id)
                    } else {
                        exitRemoteToHome()
                    }
                    return
                }
                unavailable()
            } else if let bundleID = response["bundleId"] as? String, let pending,
                      bundleID.caseInsensitiveCompare(pending.bundleID) == .orderedSame {
                unavailable()
            }

        case "watch_pins_snapshot":
            if let snap = try? decoder.decode(DingPinPinsSnapshotExt.self, from: data) {
                supportsVirtualDisplay = snap.supportsVirtualDisplay ?? true
                lastWatchSync = Date()
                allowControl = snap.allowControl
                follows = snap.follows
                watchedPins = snap.pins.filter { ($0.sourceKind ?? "window") == "window" && $0.isFullDesktop != true }
                let visible = Set(watchedPins.map(\.id))
                pinThumbnails = pinThumbnails.filter { visible.contains($0.key) }
                if let selectedPinDetailID, !visible.contains(selectedPinDetailID) { closePinDetail() }
                if let alert = inAppWatchAlert, !visible.contains(alert.pinId) { inAppWatchAlert = nil }
                workspaceDrafts = workspaceDrafts.filter { snap.watchRules[$0.key] != nil }
                workspaceSkills = workspaceSkills.filter { snap.watchRules[$0.key] != nil }
                watchRules = snap.watchRules
                reconcileAlerts()
                otherUnread[bookStore.lastDeviceID] = nil
                hostScreenLocked = snap.hostScreenLocked
                if let visit = pendingVisit, !validVisit(visit, pin: visit.pin, window: visit.window) { pendingVisit = nil }
                keepAwakeActive = snap.keepAwakeActive
                resolveWatchNotification()
                resolvePendingDeepLinkPin()
            }

        case "workspace_preview":
            guard route == .remote, allowControl, let image = try? decoder.decode(AppWindowPreview.self, from: data),
                  image.matches(request: previewRequest, app: currentApp) else { return }
            previews[image.windowId] = image
        case "watch_thumbnails":
            if let ext = try? decoder.decode(DingPinThumbnailsExt.self, from: data) {
                var updated = pinThumbnails
                for thumb in ext.thumbnails where watchedPins.contains(where: { $0.id == thumb.pinId }) {
                    updated[thumb.pinId] = thumb
                }
                pinThumbnails = updated
            }

        case "watch_candidates":
            if let ext = try? decoder.decode(DingPinCandidatesExt.self, from: data) {
                candidateWindows = ext.windows
            }

        case "workspace_follow_result":
            if let status = (try? decoder.decode([String: String].self, from: data))?["status"],
               ["started", "unshared", "requested", "shared", "declined", "unavailable"].contains(status) {
                showToast(L10nStore.shared.t("follow." + status))
            }
        case "watch_pin_created":
            if let ext = try? decoder.decode(DingPinPinCreatedExt.self, from: data) {
                selectedPinDetailID = ext.pinId
                requestSnapshot()
            }

        case "watch_alert_push":
            if let push = try? decoder.decode(RemoteWatchAlertPush.self, from: data) {
                let key = "\(bookStore.lastDeviceID):\(push.pinId):\(push.alertId)"
                guard !push.alertId.isEmpty, !notifiedEvents.contains(key) else { return }
                notifiedEvents.append(key)
                if notifiedEvents.count > 512 { notifiedEvents.removeFirst() }
                if awaitingAlerts.count == 120 { awaitingAlerts.removeFirst() }
                awaitingAlerts.append(push)
                requestSnapshot()
            }

        case "agent_hooks_feed":
            struct FeedEnvelope: Decodable { let sessions: [MobileAgentHookSession] }
            if let feed = try? decoder.decode(FeedEnvelope.self, from: data) {
                agentHookSessions = feed.sessions
            }

        case "privacy_state":
            if let ext = try? decoder.decode(DingPinPrivacyStateExt.self, from: data) {
                privacyCurtainEnabled = ext.privacyEnabled
                privacyLockOnExit = ext.lockOnExit
                privacyStatusMessage = ext.message
            }

        case "adapt_state":
            if let ext = try? decoder.decode(DingPinAdaptState.self, from: data) {
                let selectedBundle = pendingWindowTarget?.bundleID
                    ?? windowTopology.first(where: { $0.window_id == activeWindowId })?.bundle_id
                if let selectedBundle, !selectedBundle.isEmpty,
                   selectedBundle.caseInsensitiveCompare(ext.bundleId) != .orderedSame { return }
                if route == .remote, allowControl, ext.adaptStatus == "permission_missing" {
                    if activeAdaptState.adaptStatus != ext.adaptStatus { showToast(L10nStore.shared.t("ws.adapt_perm")) }
                } else if allowControl, displayMode == "dedicated", activeAdaptState.useVirtualDisplay, !ext.useVirtualDisplay,
                   ext.bundleId != DingPinLinkConstants.fullDesktopBundleID, route == .remote {
                    showToast(L10nStore.shared.t("settings.fallback"))
                }
                activeAdaptState = ext
                if let name = watchedPins.first(where: { $0.id == ext.pinId })?.appName,
                   hostName.isEmpty {
                    hostName = name
                }
            }

        case "touch_native_feedback":
            if route == .remote, allowControl, let ext = try? decoder.decode(DingPinTouchFeedback.self, from: data),
               ext.applies(to: activeWindowId) {
                touchFeedback = ext
            }

        default:
            break
        }
    }

    private func deliverLocalAlertNotification(_ alert: RemoteWatchAlertPush) {
        let content = UNMutableNotificationContent()
        content.title = "[\(alert.appName)] \(alert.headline)"
        content.body = alert.summary
        content.userInfo = ["deviceID": bookStore.lastDeviceID, "pinID": alert.pinId, "alertID": alert.alertId]
        content.sound = .default
        let req = UNNotificationRequest(identifier: "watch-\(bookStore.lastDeviceID)-\(alert.pinId)-\(alert.alertId)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func startSnapshotPolling() {
        snapshotPollTask?.cancel()
        snapshotPollTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.connectionPhase.isConnected {
                try? await Task.sleep(for: .seconds(5))
                // Pause background snapshot/hook polling during active `.remote` video streaming
                // so zero periodic control bursts compete with low-latency frame delivery.
                if !Task.isCancelled && self.route == .home {
                    self.sendExt("watch_request_snapshot", payload: [:])
                    self.sendExt("request_agent_hooks_feed", payload: [:])
                }
            }
        }
    }

    private func recordSuccessfulConnection(alias: String) {
        guard var entry = pendingConnection else { return }
        let snapshot = bridge?.getIdentitySnapshot()
        entry.alias = alias
        if let peerID = snapshot?.last_connected_peer, !peerID.isEmpty, !DeviceBookEntry.isCloudRecordId(peerID) {
            entry.remoteDeviceId = peerID
            if let peer = snapshot?.trusted_peers.first(where: { $0.device_id == peerID }) {
                if !peer.device_code.isEmpty { entry.deviceCode = peer.device_code }
                if DeviceBookEntry.isHexEndpointId(peer.endpoint_id) {
                    entry.endpointId = peer.endpoint_id.lowercased()
                }
                if !peer.cert_fingerprint.isEmpty { entry.certFingerprint = peer.cert_fingerprint }
            }
        }
        entry.lastConnectedMs = UInt64(Date().timeIntervalSince1970 * 1000)
        pendingConnection = entry

        let isCloudManaged = cloudAccount.isCloudEnabled && cloudAccount.isLoggedIn
        let existingBound = savedDevices.first { existing in
            (!entry.id.isEmpty && existing.id == entry.id) ||
                (!entry.resolvedCloudHostId.isEmpty && existing.resolvedCloudHostId == entry.resolvedCloudHostId) ||
                (!entry.resolvedEndpointId.isEmpty && existing.resolvedEndpointId.caseInsensitiveCompare(entry.resolvedEndpointId) == .orderedSame) ||
                (entry.deviceCode.count == 9 && existing.deviceCode == entry.deviceCode) ||
                (!entry.remoteDeviceId.isEmpty && existing.remoteDeviceId == entry.remoteDeviceId)
        }
        if !isCloudManaged || existingBound != nil {
            savedDevices = bookStore.upsert(entry)
            bookStore.lastDeviceID = savedDevices.first {
                $0.id == entry.id ||
                    (!entry.remoteDeviceId.isEmpty && $0.remoteDeviceId == entry.remoteDeviceId) ||
                    (!entry.resolvedEndpointId.isEmpty && $0.resolvedEndpointId.caseInsensitiveCompare(entry.resolvedEndpointId) == .orderedSame)
            }?.id ?? ""
        }
        if entry.connectionMode == .dingpin {
            bookStore.lastTarget = entry.target
            bookStore.lastPort = entry.port
            bookStore.lastPin = entry.savedPin
        }
        scannedPairing = nil
    }

    private func sendExt(_ kind: String, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8)
        else { return }
        _ = bridge?.sendDingPinExt(kind: kind, payloadJSON: json)
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
