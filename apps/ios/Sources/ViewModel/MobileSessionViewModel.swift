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

@MainActor
@Observable
public final class MobileSessionViewModel {
    // Navigation & Intro
    public var route: MobileMainRoute = .pairing
    var workspaceDrafts: [String: String] = [:]
    var workspaceSkills: [String: String] = [:]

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
    public var hostDisplayAsleep: Bool = false
    public var hostUnlocking: Bool = false
    public var hostUnlockFeedback: String? = nil
    public var hasSavedUnlockCredential: Bool = false
    @ObservationIgnored private var pendingUnlockRequestId: String? = nil
    @ObservationIgnored private var pendingUnlockSavePassword: String? = nil
    @ObservationIgnored private var unlockTimeoutTask: Task<Void, Never>? = nil
    public var captureErrorReason: String? = nil
    public var keepAwakeActive: Bool = false
    @ObservationIgnored private var recentOfflineOverrides: [String: Date] = [:]
    @ObservationIgnored private var nextChoicePersist: Bool = true
    @ObservationIgnored private var pendingLayoutAutoDefault: Bool = false

    // Cloud Account & Agent Companion State
    public let cloudAccount = CloudAccountStore()
    public var agentHookSessions: [MobileAgentHookSession] = []
    public var alertHideDetails: Bool = UserDefaults.standard.bool(forKey: "tally.ios.alert_hide_details")
    @ObservationIgnored private var foregroundInboxPollTask: Task<Void, Never>?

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
            bindLayout()
        }
    }
    public var newWindowBanner: NewWindowFollowBanner? = nil
    public private(set) var pendingRemoteTitle: String?
    private(set) var videoStage: RemoteVideoStage = .waiting
    public var videoTelemetry = VideoTelemetry()
    /// Separated from 1Hz `videoTelemetry` so layout/projection only invalidates when dimensions actually change.
    public var videoDimensions: CGSize = .zero
    public var touchFeedback: DingPinTouchFeedback?
    public var cursorPos: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @ObservationIgnored private var heldPointer: (windowID: UInt32, x: Float, y: Float, button: UInt32, clicks: UInt32)?
    public var cursorKind: String = "arrow"
    public var touchMode: TouchMode = .directTouch
    public var videoFitMode: VideoFitMode = (UserDefaults.standard.string(forKey: "dingpin.remote.video_fit") == "fill") ? .fill : .fit
    public var remoteBezelMode: RemoteBezelMode = .frameless
    public var fullDesktopViewMode: FullDesktopViewMode = .autoLandscape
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

    // Phase 6: Remote Terminal (PTY/ConPTY) & Remote File Manager
    public var remoteTermSessionId: String = ""
    public var remoteTermConnected: Bool = false
    public var remoteTermConnecting: Bool = false
    public var remoteTermCwd: String = ""
    public var remoteTermShell: String = ""
    public var remoteTermOutput: String = ""
    public var remoteTermError: String?

    public var remoteFsPath: String = ""
    public var remoteFsParentPath: String = ""
    public var remoteFsEntries: [RemoteFsEntry] = []
    public var remoteFsLoading: Bool = false
    public var remoteFsError: String?
    public var remoteFsTransferLabel: String?
    public var remoteFsTransferProgress: Double = 0
    public var remoteFsDownloadedURL: URL?
    @ObservationIgnored private var pendingFsContinuations: [String: CheckedContinuation<ControlEventMessage, Never>] = [:]
    @ObservationIgnored private var fsListRequestID: String = ""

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

    private var layoutCapabilities: LayoutCapabilities?
    private(set) var layoutMessage = ""
    private(set) var maximizeWindow = false
    private var binding: LayoutReport?
    private var layoutRevision = 0
    private var queryID: String?
    private var pendingID: String?
    private var pendingChoice: LayoutChoice?
    private var nextChoice: LayoutChoice?
    private var preferenceKey: String?
    @ObservationIgnored private var layoutTimeout: Task<Void, Never>?

    var supportsVirtualDisplay: Bool { layoutCapabilities?.supportsDedicatedDisplay == true }
    var supportsMaximize: Bool { layoutCapabilities?.supportsMaximize == true }
    var canRestoreLayout: Bool { allowControl && binding?.allowControl == true }
    var layoutReady: Bool { canRestoreLayout && binding?.adjustable == true && binding?.restorePending == false }
    var displayMode: String { snugController.spec.enabled ? "dedicated" : "original" }

    private func bindLayout() {
        layoutTimeout?.cancel()
        binding = nil
        preferenceKey = nil
        pendingChoice = nil
        pendingID = nil
        nextChoice = nil
        queryID = nil
        maximizeWindow = false
        snugController.spec.enabled = false
        layoutMessage = ""
        guard connectionPhase.isConnected, allowControl, activeWindowId != 0,
              activeWindowId != DingPinLinkConstants.fullDesktopWindowID else { return }
        guard layoutCapabilities?.protocolVersion == 1 else { layoutMessage = "layout.update"; return }
        queryLayout()
        waitForLayout()
    }

    func refreshLayoutIfNeeded() {
        guard connectionPhase.isConnected, allowControl, layoutCapabilities?.protocolVersion == 1,
              activeWindowId != 0, activeWindowId != DingPinLinkConstants.fullDesktopWindowID,
              layoutMessage == "layout.wait" || (binding != nil && !layoutReady) else { return }
        queryLayout()
    }

    private func queryLayout() {
        let id = UUID().uuidString
        queryID = id
        sendExt("window_layout", payload: ["action": "query", "windowId": activeWindowId, "protocolVersion": 1, "requestId": id])
    }

    private func waitForLayout() {
        layoutTimeout?.cancel()
        layoutMessage = "layout.pending"
        layoutTimeout = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
                self?.layoutMessage = "layout.wait"
                try await Task.sleep(for: .seconds(7))
                self?.queryLayout()
            } catch { return }
        }
    }

    func setDisplayMode(_ mode: String) { chooseLayout(mode == "dedicated" ? .dedicated : .original, persist: true) }
    func setMaximizeWindow(_ value: Bool) { chooseLayout(value ? .maximize : .original, persist: true) }
    func requestRestoreAllHostWindows() { chooseLayout(.restore, persist: true) }

    private func chooseLayout(_ choice: LayoutChoice, persist: Bool = true) {
        guard canRestoreLayout, layoutReady || choice == .restore,
              choice != .dedicated || supportsVirtualDisplay, choice != .maximize || supportsMaximize else { return }
        nextChoice = choice
        nextChoicePersist = persist
        submitLayout()
    }

    private func submitLayout() {
        guard let state = binding, let choice = nextChoice, pendingID == nil, connectionPhase.isConnected,
              state.windowId == activeWindowId, allowControl else { return }
        let id = UUID().uuidString
        var payload: [String: Any] = ["requestId": id, "protocolVersion": 1, "windowId": activeWindowId,
            "layoutSessionId": state.layoutSessionId, "targetEpoch": state.targetEpoch,
            "action": choice == .restore ? "restore" : "set"]
        if choice == .restore {
            payload["scope"] = "session"
        } else {
            payload["mode"] = choice == .dedicated ? "dedicated" : "original"
            payload["maximize"] = choice == .maximize
            if choice == .dedicated {
                var spec = snugController.spec
                guard spec.canvasWidthPt >= 180, spec.canvasHeightPt >= 180 else { return }
                if !spec.followRotation && !spec.isTablet && spec.canvasWidthPt > spec.canvasHeightPt {
                    (spec.canvasWidthPt, spec.canvasHeightPt) = (spec.canvasHeightPt, spec.canvasWidthPt)
                }
                payload["viewport"] = ["canvasWidthPt": spec.canvasWidthPt, "canvasHeightPt": spec.canvasHeightPt,
                    "devicePixelRatio": spec.densityScale, "deviceKind": spec.deviceKind,
                    "preferredBaseWidth": spec.preferredBaseWidth, "fontZoomSteps": spec.fontZoomSteps] as [String: Any]
            }
        }
        layoutRevision += 1
        payload["clientRevision"] = layoutRevision
        queryID = nil
        pendingID = id
        pendingChoice = choice
        pendingLayoutAutoDefault = !nextChoicePersist
        nextChoice = nil
        nextChoicePersist = true
        waitForLayout()
        sendExt("window_layout", payload: payload)
    }

    private func receiveLayout(_ state: LayoutReport) {
        guard allowControl, state.windowId == activeWindowId, state.protocolVersion == 1 else { return }
        let queried = queryID == state.requestId
        let overridden = state.phase == "user_overridden"
        guard queried || pendingID == state.requestId || (overridden && binding != nil && pendingID == nil) else { return }
        let first = binding == nil
        if let previous = binding {
            guard state.isNewer(than: previous) else { return }
        }
        if state.reason == "stale_target" || state.bundleId.isEmpty {
            layoutMessage = "layout.wait"
            return
        }
        guard !state.layoutSessionId.isEmpty, state.targetEpoch > 0 else { return }
        binding = state
        guard state.result != "pending" else { return }
        layoutTimeout?.cancel()
        let choice = pendingChoice
        let wasAutoDefault = pendingLayoutAutoDefault
        pendingChoice = nil
        pendingLayoutAutoDefault = false
        pendingID = nil
        queryID = nil
        let host = bookStore.lastDeviceID
        if first && !host.isEmpty { preferenceKey = "remote.windowLayout.v1.\(host).\(state.bundleId)" }
        snugController.spec.enabled = state.effectiveMode == "dedicated"
        maximizeWindow = state.maximizeActive
        layoutMessage = state.message
        if !layoutMessage.isEmpty && !(wasAutoDefault && layoutMessage == "layout.limited") {
            showToast(L10nStore.shared.t(layoutMessage))
        }
        if !layoutReady || overridden { nextChoice = nil; return }
        guard state.success else { submitLayout(); return }
        if let key = preferenceKey {
            if first, queried {
                if let raw = UserDefaults.standard.string(forKey: key), let saved = LayoutChoice(rawValue: raw), saved != .restore {
                    if !state.matches(saved) { chooseLayout(saved, persist: false); return }
                } else if supportsVirtualDisplay && !state.matches(.dedicated) {
                    // Default single-window remote sessions to Mobile Fit (dedicated) unless user explicitly chose original.
                    chooseLayout(.dedicated, persist: false)
                    return
                }
            }
            if let choice, !wasAutoDefault, state.matches(choice), state.clientRevision == layoutRevision {
                UserDefaults.standard.set(choice == .restore ? nil : choice.rawValue, forKey: key)
            }
        }
        submitLayout()
    }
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
        ) ?? .frameless
        self.fullDesktopViewMode = FullDesktopViewMode(
            rawValue: UserDefaults.standard.string(forKey: Self.fullDesktopViewModePrefKey) ?? ""
        ) ?? .autoLandscape
        for key in ["coord", "relay", "token", "fallback", "insecure", "direct_only"] {
            UserDefaults.standard.removeObject(forKey: "dingpin.wan.\(key)")
        }
        UserDefaults.standard.removeObject(forKey: "dingpin.ios.full_bleed_canvas")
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
            Task { [weak self] in
                await self?.syncOfflineInboxAlerts()
            }
        }
        if connectionPhase.isConnected {
            sendMobilePresence(background: false)
        }
        updateForegroundInboxPolling()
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
        foregroundInboxPollTask?.cancel()
        foregroundInboxPollTask = nil
        if connectionPhase.isConnected {
            sendMobilePresence(background: true)
        }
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
                let now = Date()
                var merged = self.probeResults
                for res in results {
                    let inCooldown = self.recentOfflineOverrides[res.id].map { now.timeIntervalSince($0) < 30.0 } ?? false
                    if res.online && res.via == "wan" && inCooldown {
                        merged[res.id] = DeviceProbeResultModel(id: res.id, online: false, via: "offline", remote_name: res.remote_name)
                    } else {
                        if res.online && res.via == "lan" {
                            self.recentOfflineOverrides.removeValue(forKey: res.id)
                        }
                        merged[res.id] = res
                    }
                }
                self.probeResults = merged
                if case .error(let msg) = self.connectionPhase,
                   let pendingID = self.pendingConnection?.id,
                   !pendingID.isEmpty,
                   merged[pendingID]?.online == true,
                   msg == L10nStore.shared.t("conn.error_host_offline") {
                    self.connectionPhase = .idle
                }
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
        probeGeneration += 1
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
            let allowRelay = (entry.connectionMode == .dingpin)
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
        updateForegroundInboxPolling()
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
        hostName = ""
        linkQuality = LinkQualityState()
        allowControl = true
        remoteApps = []
        candidateWindows = []
        hostScreenLocked = false
        hostUnlocking = false
        hostUnlockFeedback = nil
        hasSavedUnlockCredential = false
        pendingUnlockRequestId = nil
        pendingUnlockSavePassword = nil
        unlockTimeoutTask?.cancel()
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
        activeAdaptState = .empty
        inAppWatchAlert = nil
        pendingWatchTarget = nil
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
              let pin = watchedPins.first(where: { $0.id == target.pinID }),
              let item = watchRules[target.pinID]?.timelineItems.first(where: {
                  $0.id == target.alertID || $0.id == "wa-" + target.alertID || $0.id == "wr-" + target.alertID
              }) else {
            showToast(L10nStore.shared.t("remote.window_unavailable"))
            return
        }
        openWatchedPinRemote(pin, entryID: item.id)
    }

    private func sendReadItems(_ pin: String, ids: [String]) {
        for batch in WorkspaceRead.batches(ids) {
            sendExt("workspace_read_items", payload: ["pinId": pin, "botId": watchRules[pin]?.live?.bot?.id ?? "", "entryIds": batch])
        }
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
        sendExt("start_watch_pin_remote", payload: ["pinId": pin.id])
        if (pin.windowId ?? 0) == 0 && !remoteApps.contains(where: { $0.bundle_id == pin.bundleID && !($0.windows ?? []).isEmpty }) {
            bridge?.requestAppList(includeInstalled: false)
        }
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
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
        guard connectionPhase.isConnected else {
            showToast(L10nStore.shared.f("mobile.agent.voice_failed_prefix", "disconnected"))
            return
        }
        sendExt("agent_voice_reply", payload: [
            "request_id": UUID().uuidString,
            "session_id": sessionID,
            "agent": agent,
            "text": clean,
            "submit": submit,
            "source": "voice_draft"
        ])
    }

    public func markAgentSessionHandled(_ sessionID: String) {
        guard !sessionID.isEmpty else { return }
        sendExt("agent_mark_handled", payload: ["session_id": sessionID])
        agentHookSessions = agentHookSessions.map { s in
            guard s.sessionID == sessionID, s.needsAttention else { return s }
            return MobileAgentHookSession(
                sessionID: s.sessionID,
                agent: s.agent,
                agentName: s.agentName,
                projectName: s.projectName,
                sessionTitle: s.sessionTitle,
                cwd: s.cwd,
                phase: "completed",
                headline: s.headline,
                detail: s.detail,
                markdownBody: s.markdownBody,
                updatedAtMs: s.updatedAtMs,
                matchedWindowID: s.matchedWindowID,
                matchedBundleID: s.matchedBundleID
            )
        }
    }

    public func dismissAgentSession(_ sessionID: String) {
        guard !sessionID.isEmpty else { return }
        sendExt("agent_dismiss_session", payload: ["session_id": sessionID])
        agentHookSessions.removeAll { $0.sessionID == sessionID }
    }

    public func clearAgentSessions(keepWorking: Bool = false) {
        sendExt("agent_clear_sessions", payload: ["keep_working": keepWorking])
        if keepWorking {
            agentHookSessions = agentHookSessions.filter(\.isWorking)
        } else {
            agentHookSessions = []
        }
    }

    public func setAlertHideDetails(_ enabled: Bool) {
        alertHideDetails = enabled
        UserDefaults.standard.set(enabled, forKey: "tally.ios.alert_hide_details")
    }

    public func sendTestAgentNotification() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral:
                    self.postAgentSystemNotification(
                        identifier: "tally-test-\(Int(Date().timeIntervalSince1970))",
                        title: "Tally Agent · 推送测试",
                        subtitle: "通知通道正常，锁屏与前台提醒已就绪",
                        body: "当 Mac 上的编程助手完成任务或等待确认时，你会在这里收到提醒。",
                        sessionID: nil
                    )
                    self.showToast("测试通知已发送，请留意顶部横幅")
                case .notDetermined:
                    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if granted {
                                self.sendTestAgentNotification()
                            } else {
                                self.showToast("未授予通知权限，请前往系统设置开启")
                            }
                        }
                    }
                default:
                    self.showToast("系统通知已关闭，请先在系统设置中开启")
                }
            }
        }
    }

    private func sendMobilePresence(background: Bool) {
        guard connectionPhase.isConnected else { return }
        sendExt("mobile_presence", payload: ["background": background])
    }

    private func updateForegroundInboxPolling() {
        let shouldPoll = sceneIsForeground &&
            cloudAccount.isCloudEnabled &&
            cloudAccount.isLoggedIn &&
            !connectionPhase.isConnected
        guard shouldPoll else {
            foregroundInboxPollTask?.cancel()
            foregroundInboxPollTask = nil
            return
        }
        if foregroundInboxPollTask != nil { return }
        foregroundInboxPollTask = Task { @MainActor [weak self] in
            var cursorMs = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
            while let self, !Task.isCancelled, self.sceneIsForeground,
                  self.cloudAccount.isLoggedIn, !self.connectionPhase.isConnected {
                let items = await self.cloudAccount.fetchOfflineInboxAlerts(
                    sinceMs: cursorMs,
                    waitSeconds: 20
                )
                guard !Task.isCancelled else { break }
                if !items.isEmpty {
                    let maxTs = items.compactMap(\.occurred_at_ms).max() ?? cursorMs
                    if maxTs > cursorMs { cursorMs = maxTs }
                    await self.deliverOfflineInboxAlerts(items)
                } else {
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            self?.foregroundInboxPollTask = nil
        }
    }

    public func syncOfflineInboxAlerts() async {
        let items = await cloudAccount.fetchOfflineInboxAlerts()
        await deliverOfflineInboxAlerts(items)
    }

    private func deliverOfflineInboxAlerts(_ items: [CloudAccountStore.CloudInboxAlertItem]) async {
        guard !items.isEmpty else { return }
        var ackIDs: [String] = []
        for item in items {
            ackIDs.append(item.id)
            let dedupKey = "inbox:\(item.id)"
            guard !seenNotificationKeys.contains(dedupKey) else { continue }
            seenNotificationKeys.append(dedupKey)
            if seenNotificationKeys.count > 256 { seenNotificationKeys.removeFirst() }
            let agent = (item.agent_name?.isEmpty == false ? item.agent_name! : "Tally Agent")
            let ctx = (item.project_name?.isEmpty == false ? item.project_name! : (item.host_name ?? ""))
            let title = ctx.isEmpty || ctx == agent ? agent : "\(agent) · \(ctx)"
            let subtitle = (item.title?.isEmpty == false ? item.title! : "有新的编程助手提醒")
            let body = (item.body?.isEmpty == false ? item.body! : subtitle)
            postAgentSystemNotification(
                identifier: "inbox-\(item.id)",
                title: title,
                subtitle: subtitle,
                body: body,
                sessionID: item.session_id
            )
            if alertHideDetails {
                showToast("Tally Agent：有新的编程助手动态")
            } else {
                showToast("\(title)：\(subtitle)")
            }
        }
        await cloudAccount.ackOfflineInboxAlerts(ackIDs)
    }

    private func postAgentSystemNotification(
        identifier: String,
        title: String,
        subtitle: String,
        body: String,
        sessionID: String?
    ) {
        let content = UNMutableNotificationContent()
        if alertHideDetails {
            content.title = "Tally Agent"
            content.subtitle = "有新的编程助手动态"
            content.body = "已隐藏详细内容，请打开 Tally 查看"
        } else {
            content.title = title
            content.subtitle = subtitle
            content.body = body
        }
        content.sound = .default
        if let sessionID, !sessionID.isEmpty {
            content.userInfo = ["agentSessionID": sessionID]
        }
        let req = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    public func openAgentSessionRemote(_ session: MobileAgentHookSession) {
        // 1. Exact host-snapshotted window ID
        if let wid = session.matchedWindowID, wid != 0,
           let byWin = remoteApps.first(where: { $0.windows?.contains(where: { $0.window_id == wid }) == true }) {
            openHostApp(byWin, windowID: wid)
            return
        }
        // 2. Exact host bundle ID
        if !session.matchedBundleID.isEmpty,
           let byBundle = remoteApps.first(where: { $0.bundle_id.caseInsensitiveCompare(session.matchedBundleID) == .orderedSame }) {
            openHostApp(byBundle)
            return
        }
        // 3. Project name matched against running window titles (covers CLI agents in terminals/IDEs)
        let projectNeedle = session.projectName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if projectNeedle.count >= 2 {
            for app in remoteApps {
                if let win = app.windows?.first(where: { $0.title.lowercased().contains(projectNeedle) }) {
                    openHostApp(app, windowID: win.window_id)
                    return
                }
            }
        }
        // 4. Fallback app name/bundle substring match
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
            self?.foregroundInboxPollTask?.cancel()
            self?.foregroundInboxPollTask = nil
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

    public func closeRemotePin(_ pinId: String) {
        sendExt("watch_close_pin", payload: ["pinId": pinId])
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

    public var currentHostVaultKey: String {
        let id = bookStore.lastDeviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? hostName.trimmingCharacters(in: .whitespacesAndNewlines) : id
    }

    public func refreshSavedUnlockCredential() {
        let key = currentHostVaultKey
        hasSavedUnlockCredential = !key.isEmpty && BiometricHostVault.hasSavedPassword(for: key)
    }

    public func clearSavedUnlockCredential() {
        let key = currentHostVaultKey
        if !key.isEmpty {
            BiometricHostVault.clearPassword(for: key)
        }
        hasSavedUnlockCredential = false
    }

    private func persistLearnedWolMacAddress(_ rawMac: String) {
        guard let normalized = Self.normalizeWolMAC(rawMac) else { return }
        let lastID = bookStore.lastDeviceID
        guard let idx = savedDevices.firstIndex(where: {
            (!lastID.isEmpty && ($0.id == lastID || $0.remoteDeviceId == lastID || $0.deviceCode == lastID || $0.resolvedEndpointId == lastID))
        }) else { return }
        if savedDevices[idx].wolMacAddress?.caseInsensitiveCompare(normalized) == .orderedSame { return }
        var updated = savedDevices[idx]
        updated.wolMacAddress = normalized
        savedDevices = bookStore.upsert(updated)
    }

    public func copyAITroubleshootPrompt(scenario: String, error: String = "") {
        let phaseError: String = {
            if case .error(let msg) = connectionPhase { return msg }
            return ""
        }()
        let rawError = error.isEmpty ? phaseError : error
        let redactPatterns: [(String, String)] = [
            (#"(?i)\b(Bearer\s+)[A-Za-z0-9._\-+/=]{8,}"#, "$1<redacted>"),
            (#"(?i)\b((?:access_|refresh_|relay_|auth_|session_)?token\s*[=:]\s*)[^\s&'"`,;)\]]+"#, "$1<redacted>"),
            (#"(?i)\b((?:password|passwd|pwd|pin|secret|apikey|api_key)\s*[=:]\s*)[^\s&'"`,;)\]]+"#, "$1<redacted>"),
            (#"(?i)(Authorization\s*:\s*)[^\r\n]+"#, "$1<redacted>")
        ]
        func redact(_ text: String) -> String {
            var out = text
            for (pat, rep) in redactPatterns {
                if let rx = try? NSRegularExpression(pattern: pat) {
                    let r = NSRange(out.startIndex..<out.endIndex, in: out)
                    out = rx.stringByReplacingMatches(in: out, options: [], range: r, withTemplate: rep)
                }
            }
            return out
        }
        let sysVer = UIDevice.current.systemVersion
        let model = UIDevice.current.model
        var lines = [
            "请帮我排查 Tally Agent (iOS) 遇到的以下问题（已自动脱敏）：",
            "平台: iOS \(sysVer) (\(model))",
            "版本: Tally Agent v\(AppUpdateService.currentVersion)",
            "场景: \(redact(scenario))"
        ]
        let cleanErr = redact(rawError.trimmingCharacters(in: .whitespacesAndNewlines))
        if !cleanErr.isEmpty {
            lines.append("现象/错误: \(cleanErr)")
        }
        lines.append("运行状态:")
        lines.append("- 连接状态: \(connectionPhase), link=\(linkQuality.linkMode.isEmpty ? "idle" : linkQuality.linkMode), rttMs=\(linkQuality.rttMs)")
        lines.append("- 已保存电脑数: \(savedDevices.count), hostScreenLocked=\(hostScreenLocked)")
        lines.append("参考文档: https://github.com/daQzi/tally-agent#readme")
        UIPasteboard.general.string = lines.joined(separator: "\n")
        showToast("已复制脱敏排障信息，可直接粘贴给 AI")
    }

    public func wakeSavedDeviceOnLan(_ entry: DeviceBookEntry) {
        guard let mac = Self.normalizeWolMAC(entry.wolMacAddress ?? "") else {
            showToast("请先连上该电脑一次以自动记录网卡地址")
            return
        }
        let lanAddr = entry.lanAddress ?? ""
        Task.detached(priority: .userInitiated) {
            let sent = Self.sendWolMagicPacket(macAddress: mac, lanAddress: lanAddr)
            await MainActor.run { [weak self] in
                if sent {
                    self?.showToast("已发送局域网唤醒包（WoL），等待电脑唤醒…")
                } else {
                    self?.showToast("发送局域网唤醒包失败，请确认与电脑在同一 Wi-Fi")
                }
            }
            if sent {
                try? await Task.sleep(for: .milliseconds(3200))
                await MainActor.run { [weak self] in
                    self?.probeSavedDevicesOnline()
                }
            }
        }
    }

    nonisolated private static func normalizeWolMAC(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == "-" })
        guard parts.count == 6 else { return nil }
        let bytes = parts.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard bytes.count == 6,
              !bytes.allSatisfy({ $0 == 0x00 }),
              !bytes.allSatisfy({ $0 == 0xFF }) else { return nil }
        return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    nonisolated private static func sendWolMagicPacket(macAddress: String, lanAddress: String, port: UInt16 = 9) -> Bool {
        let octets = macAddress.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        guard octets.count == 6 else { return false }
        var packet = Data(capacity: 102)
        packet.append(contentsOf: repeatElement(UInt8(0xFF), count: 6))
        for _ in 0..<16 { packet.append(contentsOf: octets) }

        var targets = ["255.255.255.255"]
        let host = lanAddress.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":").first.map(String.init) ?? ""
        let ipParts = host.split(separator: ".").compactMap { UInt8($0) }
        if ipParts.count == 4 {
            targets.append("\(ipParts[0]).\(ipParts[1]).\(ipParts[2]).255")
        }

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var broadcastFlag: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcastFlag, socklen_t(MemoryLayout<Int32>.size))

        var sentAny = false
        for target in targets {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            guard inet_pton(AF_INET, target, &addr.sin_addr) == 1 else { continue }
            let sent = packet.withUnsafeBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.sendto(fd, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if sent == packet.count { sentAny = true }
        }
        return sentAny
    }

    public func unlockHostWithPassword(_ password: String, saveForBiometric: Bool = false) {
        guard !password.isEmpty else {
            hostUnlockFeedback = "请输入电脑锁屏密码"
            return
        }
        guard allowControl else {
            hostUnlockFeedback = "当前为只读观看模式，无法解锁电脑"
            return
        }
        let reqId = UUID().uuidString
        pendingUnlockRequestId = reqId
        pendingUnlockSavePassword = saveForBiometric ? password : nil
        hostUnlocking = true
        hostUnlockFeedback = nil
        sendExt("unlock_host", payload: ["requestId": reqId, "password": password])
        unlockTimeoutTask?.cancel()
        unlockTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(6500))
            guard let self, self.pendingUnlockRequestId == reqId, self.hostUnlocking else { return }
            self.hostUnlocking = false
            self.pendingUnlockSavePassword = nil
            self.hostUnlockFeedback = "等待电脑响应超时：请确认电脑端 Tally 为最新版本且网络正常"
        }
    }

    public func triggerBiometricUnlock(fallbackToPassword: @escaping () -> Void) {
        let key = currentHostVaultKey
        let label = hostName
        Task { @MainActor [weak self] in
            let result = await BiometricHostVault.authenticateAndLoadPassword(for: key, hostLabel: label)
            guard let self else { return }
            switch result {
            case .success(let pwd):
                self.unlockHostWithPassword(pwd, saveForBiometric: false)
            case .failure(.canceled):
                fallbackToPassword()
            case .failure(.notFound):
                self.refreshSavedUnlockCredential()
                fallbackToPassword()
            case .failure(.unavailable(let msg)):
                self.hostUnlockFeedback = msg
            }
        }
    }

    public func lockHostScreen() {
        guard allowControl else { return }
        sendExt("lock_host", payload: [:])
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
        let macNativeGestures = UserDefaults.standard.bool(forKey: "tally.ios.mac_native_gestures")
        sendExt("touch_native_config", payload: [
            "magneticSnapEnabled": snap,
            "macNativeGesturesEnabled": macNativeGestures
        ])
    }

    public func refreshRemotePreferences() {
        syncTouchMode()
        sendCurrentStreamQuality()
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
        videoDimensions = .zero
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
        awaitRemoteWindow(RemoteWindowTarget(bundleID: app.bundle_id, windowID: windowID), title: app.name)
        if app.is_installed_only == true || windowID == 0 {
            performAppAction(action: 0, bundleID: app.bundle_id, pid: app.pid, windowID: windowID)
        }
        startRemoteSession(bundleID: app.bundle_id, windowID: windowID)
        bridge?.sendAudioControl(enabled: audioEnabled, muteHost: muteHostSpeakers)
    }

    public func toggleVideoFitMode() {
        videoFitMode = (videoFitMode == .fit) ? .fill : .fit
        UserDefaults.standard.set(videoFitMode == .fill ? "fill" : "fit", forKey: "dingpin.remote.video_fit")
    }

    public var isHighFPSAllowed: Bool {
        guard cloudAccount.isCloudEnabled, cloudAccount.isLoggedIn else { return true }
        return cloudAccount.isPro || cloudAccount.entitlement.features.highFPS
    }

    public var isHighFPSLimitedFree: Bool {
        guard cloudAccount.isCloudEnabled, cloudAccount.isLoggedIn, !cloudAccount.isPro else { return false }
        return cloudAccount.entitlement.features.highFPS && cloudAccount.entitlement.features.highFPSLimitedFree
    }

    private func sendCurrentStreamQuality() {
        let highAllowed = isHighFPSAllowed
        let allowUnlimitedDirect = UserDefaults.standard.bool(forKey: "tally.ios.unlimited_direct_quality") && highAllowed
        bridge?.sendStreamQuality(
            preset: streamQualityPreset,
            link: linkQuality,
            disableHEVC: hevcFailedThisSession,
            highRefreshEnabled: highRefreshEnabled && highAllowed && UIScreen.main.maximumFramesPerSecond > 60,
            allowUnlimitedDirect: allowUnlimitedDirect,
            highFPSAllowed: highAllowed
        )
    }

    public func setHighRefreshEnabled(_ enabled: Bool) {
        if enabled && !isHighFPSAllowed { return }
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

    public func setSnugDensity(_ preset: SnugDensityPreset) {
        _ = snugController.setDensity(preset)
    }

    public func toggleSnugFollowRotation() {
        snugController.toggleFollowRotation()
    }

    public func syncSnugViewport(
        canvasWidthPt: Float? = nil,
        canvasHeightPt: Float? = nil,
        densityScale: Float? = nil,
        isTablet: Bool? = nil
    ) {
        if let canvasWidthPt { snugController.spec.canvasWidthPt = canvasWidthPt }
        if let canvasHeightPt { snugController.spec.canvasHeightPt = canvasHeightPt }
        if let densityScale { snugController.spec.densityScale = densityScale }
        if let isTablet { snugController.spec.isTablet = isTablet }

        if nextChoice != nil { submitLayout() }
        else if snugController.spec.enabled && (pendingChoice == nil || pendingChoice == .dedicated) {
            chooseLayout(.dedicated)
        }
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
        // Split newlines and tabs into explicit Return / Tab key taps so multi-line voice dictation works cleanly.
        var segment = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\r" || ch == "\n" {
                if !segment.isEmpty {
                    bridge?.sendTextCommit(windowID: activeWindowId, text: segment)
                    segment = ""
                }
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                sendKeyTap(keyCode: MacKeyCodes.return, modifiers: 0)
            } else if ch == "\t" {
                if !segment.isEmpty {
                    bridge?.sendTextCommit(windowID: activeWindowId, text: segment)
                    segment = ""
                }
                sendKeyTap(keyCode: MacKeyCodes.tab, modifiers: 0)
            } else {
                segment.append(ch)
            }
            i += 1
        }
        if !segment.isEmpty {
            bridge?.sendTextCommit(windowID: activeWindowId, text: segment)
        }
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
        created?.setDirectOnly(false)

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
                guard let self, self.videoSelection == selection, self.activeWindowId == id else { return }
                self.videoTelemetry = snap
                let dims = CGSize(width: CGFloat(snap.width), height: CGFloat(snap.height))
                if dims.width > 0, dims.height > 0, self.videoDimensions != dims {
                    self.videoDimensions = dims
                }
            }
        }
        videoPipeline.onPendingWindowVideoArrived = { [weak self] packet in
            Task { @MainActor [weak self] in
                guard let self, self.route == .remote, self.pausedRemoteTargetForBackground == nil,
                      let target = self.pendingWindowTarget,
                      target.windowID != 0, packet.windowID == target.windowID else { return }
                if !self.windowTopology.contains(where: { $0.window_id == target.windowID }) {
                    self.windowTopology = [
                        WindowTopologyItem(
                            window_id: target.windowID,
                            parent_window_id: 0,
                            kind: 0,
                            rel_x: 0,
                            rel_y: 0,
                            width: Float(max(1, packet.width)),
                            height: Float(max(1, packet.height)),
                            title: self.pendingRemoteTitle ?? L10nStore.shared.t("ws.full_desktop_title"),
                            icon_png_b64: nil,
                            bundle_id: target.bundleID
                        )
                    ]
                }
                self.knownNormalWindowIds.insert(target.windowID)
                self.clearPendingWindowSelection()
                self.setActiveRemoteWindow(target.windowID)
                self.videoPipeline.consumeFrame(packet)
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
        probeGeneration += 1
        guard let entry = pendingConnection else { return }
        let matchedID: String = if !entry.id.isEmpty {
            entry.id
        } else {
            savedDevices.first { cand in
                (!entry.resolvedEndpointId.isEmpty && cand.resolvedEndpointId.caseInsensitiveCompare(entry.resolvedEndpointId) == .orderedSame) ||
                    (!entry.deviceCode.isEmpty && cand.deviceCode == entry.deviceCode)
            }?.id ?? ""
        }
        guard !matchedID.isEmpty else { return }
        recentOfflineOverrides[matchedID] = Date()
        let existing = probeResults[matchedID]
        probeResults[matchedID] = DeviceProbeResultModel(
            id: matchedID,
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
            updateForegroundInboxPolling()
            sendMobilePresence(background: !sceneIsForeground)
            sendCurrentStreamQuality()
            finishNearbyDiscovery()
            Logger(subsystem: "app.dingpin.remote", category: "video").info("Transport connected")
            if route == .pairing {
                route = .home
            }
            recordSuccessfulConnection(alias: resolvedAlias)
            layoutCapabilities = nil
            layoutRevision = 0
            bindLayout()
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
            if windowTopology != items {
                windowTopology = items
            }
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
            let nextKind = evt.kind ?? "arrow"
            if cursorKind != nextKind {
                cursorKind = nextKind
            }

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
            let toastHeadline = subtitle.isEmpty ? title : "\(title) · \(subtitle)"
            if !toastHeadline.isEmpty {
                showToast(toastHeadline)
            }

        case "dingpin_ext":
            handleExtensionEvent(kind: evt.kind ?? "", payloadJSON: evt.payload_json ?? "{}")

        case "fs_response":
            handleRemoteFsResponse(evt)

        case "term_opened":
            guard (evt.session_id ?? "") == remoteTermSessionId else { break }
            remoteTermConnecting = false
            if evt.ok == true {
                remoteTermConnected = true
                remoteTermError = nil
                remoteTermCwd = evt.cwd ?? remoteTermCwd
                remoteTermShell = evt.shell ?? ""
            } else {
                remoteTermConnected = false
                remoteTermError = localizedRemoteToolsError(evt.error ?? "remote_terminal_disabled")
            }

        case "term_data":
            guard (evt.session_id ?? "") == remoteTermSessionId else { break }
            if let b64 = evt.data_b64, let raw = Data(base64Encoded: b64), !raw.isEmpty {
                appendRemoteTermBytes(raw)
                sendTermCommand(["cmd": "credit", "session_id": remoteTermSessionId, "add_bytes": raw.count])
            }

        case "term_closed":
            guard (evt.session_id ?? "") == remoteTermSessionId else { break }
            remoteTermConnecting = false
            remoteTermConnected = false
            let code = evt.exit_code ?? 0
            remoteTermOutput += "\n[\(L10nStore.shared.t("mobile.term.closed")) (code \(code))]\n"

        default:
            break
        }
    }

    // MARK: - Phase 6: Remote Terminal & Remote File Manager

    private func localizedRemoteToolsError(_ raw: String) -> String {
        switch raw {
        case "remote_terminal_disabled":
            return L10nStore.shared.t("mobile.term.disabled")
        case "remote_files_disabled":
            return L10nStore.shared.t("mobile.files.disabled")
        case "protected_path":
            return L10nStore.shared.t("mobile.files.protected")
        default:
            return raw
        }
    }

    private func sendTermCommand(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = bridge?.sendTermCommandJSON(json)
    }

    private func sendFsRequest(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = bridge?.sendFsRequestJSON(json)
    }

    public func openRemoteTerminal(cwd: String? = nil, cols: Int = 80, rows: Int = 24) {
        if !remoteTermSessionId.isEmpty {
            sendTermCommand(["cmd": "close", "session_id": remoteTermSessionId])
        }
        let sid = "ios-\(UUID().uuidString.prefix(8))"
        remoteTermSessionId = sid
        remoteTermConnected = false
        remoteTermConnecting = true
        remoteTermError = nil
        remoteTermCwd = cwd ?? ""
        sendTermCommand([
            "cmd": "open",
            "session_id": sid,
            "cwd": cwd ?? "",
            "cols": cols,
            "rows": rows
        ])
    }

    public func sendRemoteTerminalInput(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        sendRemoteTerminalRawBytes(data)
    }

    public func sendRemoteTerminalRawBytes(_ data: Data) {
        guard !remoteTermSessionId.isEmpty, remoteTermConnected, !data.isEmpty else { return }
        sendTermCommand([
            "cmd": "data",
            "session_id": remoteTermSessionId,
            "data_b64": data.base64EncodedString()
        ])
    }

    public func resizeRemoteTerminal(cols: Int, rows: Int) {
        guard !remoteTermSessionId.isEmpty, remoteTermConnected else { return }
        sendTermCommand([
            "cmd": "resize",
            "session_id": remoteTermSessionId,
            "cols": max(20, cols),
            "rows": max(6, rows)
        ])
    }

    public func closeRemoteTerminal() {
        guard !remoteTermSessionId.isEmpty else { return }
        sendTermCommand(["cmd": "close", "session_id": remoteTermSessionId])
        remoteTermConnected = false
        remoteTermConnecting = false
        remoteTermSessionId = ""
    }

    public func clearRemoteTerminalOutput() {
        remoteTermOutput = ""
    }

    private func appendRemoteTermBytes(_ data: Data) {
        let rawStr = String(decoding: data, as: UTF8.self)
        let cleaned = Self.stripAnsiSequences(rawStr)
        remoteTermOutput.append(cleaned)
        let maxChars = 100_000
        if remoteTermOutput.count > maxChars {
            remoteTermOutput = String(remoteTermOutput.suffix(80_000))
        }
    }

    private static func stripAnsiSequences(_ input: String) -> String {
        // Strip CSI (`\u{1B}[...m/K/H/J`), OSC (`\u{1B}]...\u{07}` or ST), and standalone CR before LF.
        var out = input.replacingOccurrences(of: "\r\n", with: "\n")
        if let regex = try? NSRegularExpression(pattern: "\\u{001B}(?:\\[[0-?]*[ -/]*[@-~]|\\][^\\u{0007}\\u{001B}]*(?:\\u{0007}|\\u{001B}\\\\)|[@-Z\\\\-_])") {
            let range = NSRange(out.startIndex..<out.endIndex, in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: "")
        }
        return out.replacingOccurrences(of: "\r", with: "")
    }

    private func handleRemoteFsResponse(_ evt: ControlEventMessage) {
        let reqID = evt.request_id ?? ""
        if let cont = pendingFsContinuations.removeValue(forKey: reqID) {
            cont.resume(returning: evt)
            return
        }
        guard reqID == fsListRequestID else { return }
        remoteFsLoading = false
        if evt.ok == true {
            remoteFsError = nil
            remoteFsPath = evt.resolved_path ?? remoteFsPath
            remoteFsParentPath = evt.parent_path ?? ""
            remoteFsEntries = evt.entries ?? []
        } else {
            remoteFsError = localizedRemoteToolsError(evt.error ?? "list_failed")
        }
    }

    private func awaitFsRequest(_ payload: [String: Any]) async -> ControlEventMessage {
        let reqID = UUID().uuidString
        var full = payload
        full["request_id"] = reqID
        return await withCheckedContinuation { cont in
            pendingFsContinuations[reqID] = cont
            sendFsRequest(full)
        }
    }

    public func listRemoteDirectory(path: String? = nil) {
        let target = path ?? remoteFsPath
        let reqID = UUID().uuidString
        fsListRequestID = reqID
        remoteFsLoading = true
        remoteFsError = nil
        sendFsRequest([
            "request_id": reqID,
            "op": "list_dir",
            "path": target
        ])
    }

    public func createRemoteFolder(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !remoteFsPath.isEmpty else { return }
        let sep = remoteFsPath.contains("\\") ? "\\" : "/"
        let base = remoteFsPath.hasSuffix(sep) ? remoteFsPath : (remoteFsPath + sep)
        Task { @MainActor in
            let resp = await awaitFsRequest([
                "op": "mkdir",
                "path": base + trimmed
            ])
            if resp.ok == true {
                listRemoteDirectory(path: remoteFsPath)
            } else {
                remoteFsError = localizedRemoteToolsError(resp.error ?? "mkdir_failed")
            }
        }
    }

    public func renameRemoteEntry(_ entry: RemoteFsEntry, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sep = entry.path.contains("\\") ? "\\" : "/"
        let parent = (entry.path as NSString).deletingLastPathComponent
        let dest = parent.hasSuffix(sep) ? (parent + trimmed) : (parent + sep + trimmed)
        Task { @MainActor in
            let resp = await awaitFsRequest([
                "op": "rename",
                "path": entry.path,
                "dest_path": dest
            ])
            if resp.ok == true {
                listRemoteDirectory(path: remoteFsPath)
            } else {
                remoteFsError = localizedRemoteToolsError(resp.error ?? "rename_failed")
            }
        }
    }

    public func deleteRemoteEntry(_ entry: RemoteFsEntry) {
        Task { @MainActor in
            let resp = await awaitFsRequest([
                "op": "delete",
                "path": entry.path
            ])
            if resp.ok == true {
                listRemoteDirectory(path: remoteFsPath)
            } else {
                remoteFsError = localizedRemoteToolsError(resp.error ?? "delete_failed")
            }
        }
    }

    public func uploadLocalFileToRemote(_ fileURL: URL) {
        guard !remoteFsPath.isEmpty else { return }
        Task { @MainActor in
            let granted = fileURL.startAccessingSecurityScopedResource()
            defer { if granted { fileURL.stopAccessingSecurityScopedResource() } }
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                remoteFsError = "Unable to read selected file"
                return
            }
            defer { try? handle.close() }
            let attrs = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)) ?? [:]
            let totalSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            let name = fileURL.lastPathComponent
            let sep = remoteFsPath.contains("\\") ? "\\" : "/"
            let base = remoteFsPath.hasSuffix(sep) ? remoteFsPath : (remoteFsPath + sep)
            let remoteDest = base + name
            let chunkSize = 256 * 1024
            var offset: UInt64 = 0
            remoteFsError = nil
            remoteFsTransferLabel = L10nStore.shared.f("mobile.files.transferring", name)
            remoteFsTransferProgress = 0
            defer {
                remoteFsTransferLabel = nil
                remoteFsTransferProgress = 0
            }
            while true {
                let chunk = (try? handle.read(upToCount: chunkSize)) ?? Data()
                let isFirst = offset == 0
                if chunk.isEmpty && !isFirst { break }
                let resp = await awaitFsRequest([
                    "op": "write_chunk",
                    "path": remoteDest,
                    "offset": offset,
                    "data_b64": chunk.base64EncodedString(),
                    "truncate": isFirst
                ])
                guard resp.ok == true else {
                    remoteFsError = localizedRemoteToolsError(resp.error ?? "write_failed")
                    return
                }
                offset += UInt64(chunk.count)
                if totalSize > 0 {
                    remoteFsTransferProgress = min(1.0, Double(offset) / Double(totalSize))
                }
                if chunk.count < chunkSize { break }
            }
            showToast(L10nStore.shared.t("mobile.files.upload_done"))
            listRemoteDirectory(path: remoteFsPath)
        }
    }

    public func downloadRemoteFile(_ entry: RemoteFsEntry) {
        guard !entry.is_dir else { return }
        Task { @MainActor in
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("TallyDownloads", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let outURL = tmpDir.appendingPathComponent(entry.name)
            try? FileManager.default.removeItem(at: outURL)
            FileManager.default.createFile(atPath: outURL.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: outURL) else {
                remoteFsError = "Unable to create local file"
                return
            }
            defer { try? handle.close() }

            var offset: UInt64 = 0
            let chunkSize = 256 * 1024
            remoteFsError = nil
            remoteFsDownloadedURL = nil
            remoteFsTransferLabel = L10nStore.shared.f("mobile.files.transferring", entry.name)
            remoteFsTransferProgress = 0
            defer {
                remoteFsTransferLabel = nil
                remoteFsTransferProgress = 0
            }

            while true {
                let resp = await awaitFsRequest([
                    "op": "read_chunk",
                    "path": entry.path,
                    "offset": offset,
                    "length": chunkSize
                ])
                guard resp.ok == true else {
                    remoteFsError = localizedRemoteToolsError(resp.error ?? "read_failed")
                    return
                }
                let data = resp.data_b64.flatMap { Data(base64Encoded: $0) } ?? Data()
                if !data.isEmpty {
                    try? handle.write(contentsOf: data)
                    offset += UInt64(data.count)
                }
                let total = max(entry.size, resp.total_size ?? 0)
                if total > 0 {
                    remoteFsTransferProgress = min(1.0, Double(offset) / Double(total))
                }
                if resp.eof == true || data.isEmpty { break }
            }
            remoteFsDownloadedURL = outURL
            showToast(L10nStore.shared.t("mobile.files.download_done"))
        }
    }

    private func handleExtensionEvent(kind: String, payloadJSON: String) {
        guard let data = payloadJSON.data(using: .utf8) else { return }
        let decoder = JSONDecoder()

        switch kind {
        case "video_stats":
            if let stats = try? decoder.decode(HostVideoStats.self, from: data),
               activeWindowId != 0, stats.windowId == activeWindowId { hostVideoStats = stats }

        case "host_power_state":
            if let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let locked = (response["hostScreenLocked"] as? Bool) ?? hostScreenLocked
                let asleep = (response["hostDisplayAsleep"] as? Bool) ?? false
                let keepAwake = (response["keepAwakeActive"] as? Bool) ?? keepAwakeActive
                let reason = (response["reason"] as? String) ?? ""
                let wasBlocked = captureErrorReason == "screen_locked" || captureErrorReason == "display_asleep" || captureErrorReason == "system_sleep"
                hostScreenLocked = locked
                hostDisplayAsleep = asleep
                keepAwakeActive = keepAwake
                if !locked {
                    hostUnlocking = false
                    hostUnlockFeedback = nil
                }
                if route == .remote {
                    if reason == "screen_locked" || reason == "display_asleep" || reason == "system_sleep" {
                        captureErrorReason = reason
                        layoutWait?.cancel()
                        pictureTimeout?.cancel()
                        videoStage = .failed
                    } else if (reason == "screen_unlocked" || reason == "awake"), !locked, !asleep,
                              (wasBlocked || videoStage.isError) {
                        captureErrorReason = nil
                        retryRemoteWindow()
                    }
                }
            }

        case "unlock_host_result":
            if let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let reqId = (response["requestId"] as? String) ?? ""
                if !reqId.isEmpty, let expected = pendingUnlockRequestId, reqId != expected { return }
                unlockTimeoutTask?.cancel()
                hostUnlocking = false
                let ok = (response["ok"] as? Bool) ?? false
                let message = ((response["message"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let pwdToSave = pendingUnlockSavePassword
                pendingUnlockSavePassword = nil
                pendingUnlockRequestId = nil
                if ok {
                    if let pwdToSave, !pwdToSave.isEmpty, !currentHostVaultKey.isEmpty {
                        BiometricHostVault.savePassword(pwdToSave, for: currentHostVaultKey)
                    }
                    refreshSavedUnlockCredential()
                    hostScreenLocked = false
                    hostUnlockFeedback = nil
                    if route == .remote {
                        captureErrorReason = nil
                        retryRemoteWindow()
                    }
                } else {
                    hostUnlockFeedback = message.isEmpty ? "未能自动解锁电脑，请核对密码后重试" : message
                }
            }

        case "capture_state":
            guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let wid = (response["windowId"] as? NSNumber)?.uint32Value ?? 0
            let reason = (response["reason"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let matchesTarget = (wid != 0 && wid == activeWindowId) || (activeWindowId == 0 && route == .remote) || (wid == 0 && route == .remote)
            guard matchesTarget else { return }
            switch response["state"] as? String {
            case "recovering", "failed":
                layoutWait?.cancel()
                captureErrorReason = reason
                if reason == "screen_locked" { hostScreenLocked = true }
                if reason == "display_asleep" || reason == "waking_display" { hostDisplayAsleep = true }
                videoStage = response["state"] as? String == "failed" ? .failed : .recovering
                if videoStage == .failed { pendingVisit = nil; pictureTimeout?.cancel() }
                videoSelection &+= 1
                if videoStage == .recovering { watchFirstPicture() }
                if activeWindowId != 0 { videoPipeline.resetForWindow(activeWindowId, selection: videoSelection) }
            case "streaming" where [.waiting, .recovering, .failed, .pictureTimeout].contains(videoStage):
                captureErrorReason = nil
                hostDisplayAsleep = false
                let resuming = videoStage != .waiting
                videoStage = .inTransit
                let targetWid = wid != 0 ? wid : activeWindowId
                if resuming && targetWid != 0 { watchFirstPicture(); bridge?.requestKeyframe(windowID: targetWid) }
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
                let changed = layoutCapabilities != snap.windowLayout || allowControl != snap.allowControl
                layoutCapabilities = snap.windowLayout
                lastWatchSync = Date()
                allowControl = snap.allowControl
                if changed { bindLayout() }
                follows = snap.follows
                watchedPins = snap.pins.filter { ($0.sourceKind ?? "window") == "window" && $0.isFullDesktop != true }
                let visible = Set(watchedPins.map(\.id))
                pinThumbnails = pinThumbnails.filter { visible.contains($0.key) }
                if let alert = inAppWatchAlert, !visible.contains(alert.pinId) { inAppWatchAlert = nil }
                workspaceDrafts = workspaceDrafts.filter { snap.watchRules[$0.key] != nil }
                workspaceSkills = workspaceSkills.filter { snap.watchRules[$0.key] != nil }
                watchRules = snap.watchRules
                reconcileAlerts()
                otherUnread[bookStore.lastDeviceID] = nil
                hostScreenLocked = snap.hostScreenLocked
                refreshSavedUnlockCredential()
                if let learnedMac = snap.wolMacAddress, !learnedMac.isEmpty {
                    persistLearnedWolMacAddress(learnedMac)
                }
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
            if (try? decoder.decode(DingPinPinCreatedExt.self, from: data)) != nil {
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
            if let feed = try? decoder.decode(FeedEnvelope.self, from: data),
               agentHookSessions != feed.sessions {
                agentHookSessions = feed.sessions
            }

        case "agent_voice_reply_ack":
            struct AckEnvelope: Decodable {
                let request_id: String?
                let session_id: String?
                let ok: Bool
                let reason: String?
            }
            if let ack = try? decoder.decode(AckEnvelope.self, from: data) {
                if ack.ok {
                    showToast(L10nStore.shared.t("mobile.agent.voice_delivered"))
                } else {
                    let reason: String = switch ack.reason ?? "" {
                    case "accessibility_denied": "macOS 缺少辅助功能权限"
                    case "control_disabled": "电脑端已关闭远程控制"
                    case "window_not_found": "未找到对应会话窗口"
                    default: (ack.reason?.isEmpty == false) ? ack.reason! : "unknown"
                    }
                    showToast(L10nStore.shared.f("mobile.agent.voice_failed_prefix", reason))
                }
            }

        case "privacy_state":
            if let ext = try? decoder.decode(DingPinPrivacyStateExt.self, from: data) {
                privacyCurtainEnabled = ext.privacyEnabled
                privacyLockOnExit = ext.lockOnExit
                privacyStatusMessage = ext.message
            }

        case "window_layout_state":
            if let state = try? decoder.decode(LayoutReport.self, from: data) { receiveLayout(state) }
        case "adapt_state":
            if let ext = try? decoder.decode(DingPinAdaptState.self, from: data) {
                let selectedBundle = pendingWindowTarget?.bundleID
                    ?? windowTopology.first(where: { $0.window_id == activeWindowId })?.bundle_id
                if let selectedBundle, !selectedBundle.isEmpty,
                   selectedBundle.caseInsensitiveCompare(ext.bundleId) != .orderedSame { return }
                if route == .remote, allowControl, ext.adaptStatus == "permission_missing" {
                    if activeAdaptState.adaptStatus != ext.adaptStatus { showToast(L10nStore.shared.t("ws.adapt_perm")) }
                }
                if activeAdaptState != ext {
                    activeAdaptState = ext
                }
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
