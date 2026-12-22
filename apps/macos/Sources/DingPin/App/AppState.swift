import AppKit
import DingPinCore
@preconcurrency import ScreenCaptureKit
import SwiftUI

@Observable
@MainActor
public final class PinSession: Identifiable {
    public let id: UUID
    public var record: PinRecord
    public var captureState: CaptureState = .initializing
    public var panel: FloatingPinPanel
    public var controller: CaptureStreamController
    let workspace = WindowWorkspace()
    public var watchRuntime: PinWatchRuntime?
    public var replayRecorder: PinReplayRecorder?
    public var listenCoordinator: ListenSessionCoordinator?
    public var latestAlert: WatchAlertEvent?
    var latestAlertLocal = false
    public var kpiReading: KPIChipReading?
    public var snapshotCount: Int = 0
    public var latestOCRSnippet: String = ""
    public var unreadAlertCount: Int = 0
    public var lastHandledAlertFingerprint: String?
    public var lastHandledAlertAt: Date = .distantPast
    public var isFrozen: Bool = false
    public var isIndividuallyHidden: Bool = false
    weak var previousAppWindow: PinSession?
    var floatingGroupID: UUID?

    init(record: PinRecord, panel: FloatingPinPanel, controller: CaptureStreamController) {
        self.id = record.id
        self.record = record
        self.panel = panel
        self.controller = controller
    }
}

@Observable
@MainActor
public final class AppState {
    public var persisted: PersistedAppState
    public var hotkeyBindings: [HotkeyAction: HotkeyBinding]
    public var hotkeyConflicts: [HotkeyAction: HotkeyConflictStatus] = [:]

    let bots = BotCenter()
    let agentHooks = AgentHookCenter()
    public var sessions: [PinSession] = []
    public var isStealthEnabled: Bool = false
    public var arePinsHidden: Bool = false
    public var launchAtLogin: Bool = false
    public var loginItemStatus: LoginItemStatus = .disabled
    public var languageRevision: Int = 0
    public var edgeDockQueue = EdgeDockTriageQueue()
    public var pendingSceneSuggestion: SceneCoOccurrenceSuggestion?
    public var scenePresetFeedback: String?
    public var isDockVisible: Bool = false
    public var updateCheckOutcome: UpdateCheckOutcome?
    public var isCheckingForUpdates: Bool = false
    public var updateSessionDismissed: Bool = false
    public private(set) var startupUpdateCheckComplete = false
    public private(set) var requiredUpdate: MacUpdateRelease?
    public private(set) var launchUpdate: MacUpdateRelease?
    public var canUseMainFeatures: Bool { isSmokeTestLaunch || (startupUpdateCheckComplete && requiredUpdate == nil) }
    public private(set) var updateInstallFailed = false
    private static let requiredUpdateKey = "tally.update.required"
    private var didStartMainFeatures = false
    private var restoreVisiblePinsAfterUpdate = false
    public private(set) var keepAwakeAssertionActive: Bool = false

    private var lastRecordedComboKey: String?

    private let store: CoalescedStore<PersistedAppState>
    private let hotkeyManager = HotkeyManager()
    private let permissionManager = PermissionManager()
    private let loginItemManager = LoginItemManager()
    private let powerManager = PowerManager()

    private let pickerController = PickerHUDController()
    private let systemWindowPicker = SystemWindowPickerService()
    private let visualScreenPicker = VisualDisplayDesktopPickerController()
    public let homeWindowController = MainHomeWindowController()
    private let replayPanelController = ReplayTimelineWindowController()
    private let permissionGuideWindow = PermissionGuideWindowController()
    private let companionPanelController = CompanionPanelController()
    public private(set) var companionController: CompanionController?

    private var fallbackListenHubCoordinator: ListenSessionCoordinator?
    private var preferredListenHubPinID: UUID?
    @ObservationIgnored private var cmdCommaMonitor: Any?
    @ObservationIgnored private var globalPinScrollMonitor: Any?
    @ObservationIgnored private var frontmostAppObserver: NSObjectProtocol?
    @ObservationIgnored private var frontmostReadTask: Task<Void, Never>?

    public let calendarService = CalendarMeetingService()
    public let meetingDetector = MeetingCallDetector()
    public var activePermissionGuideScenario: PermissionGuideScenario?
    public var permissionGuideContinueAction: (() -> Void)?
    public var hasPlayedLaunchIntro: Bool = false
    public var hasPendingStartupPermissionCheck: Bool = false

    public let watchHubStore = WatchHubStore()
    public var watchDrawer: WatchDrawerPanel?
    public let listenHubStore = ListenHubStore()
    public var listenHubDrawer: ListenDrawerPanel?
    public let studioDrawerState = StudioDrawerState()
    public var studioDrawer: StudioDrawerPanel?
    public var capsuleWormCoordinator: CapsuleWormCoordinator?

    private let edgeDockController = EdgeDockPanelController()
    private let notchHUDController = NotchWatchHUDController()
    private let watchAlertToastController = WatchAlertToastController()
    public let clotheslineController = ClotheslineRackController()
    public let snapStore: AutoSnapDiskStore
    private let webhookDispatcher = WebhookDispatcher()
    private let speechNotifier = SpeechNotifier()

    // M3 Live Window Interaction services
    private let windowMover = AccessibilityWindowMover()
    let ocrService = OCREyedropperService()
    private let quickActController: QuickActController

    // M4 Smart Listen & Local Knowledge Copilot services
    public let keychainStore = KeychainSecretStore()
    public let cloudAccount: CloudAccountManager
    public let localONNXManager: LocalONNXModelManager
    let reasoningRouter = ReasoningRouter()
    public let sparkleUpdater = SparkleUpdaterCoordinator()
    let knowledgeStore: LocalKnowledgeFTSStore?
    public let mcpClientManager = MCPClientManager()
    @ObservationIgnored private var _companionAgentRuntime: CompanionAgentRuntime?
    public var companionAgentRuntime: CompanionAgentRuntime { _companionAgentRuntime! }
    public var standaloneListenCoordinator: ListenSessionCoordinator?
    private var standaloneListenPinID: UUID { studioDrawerState.fallbackWorkspacePinID }

    private var didBootstrap = false
    private var isSmokeTestLaunch = false
    private var minimizedAXWatchTasks: [UUID: Task<Void, Never>] = [:]
    public var cachedKnowledgeSources: [KnowledgeSourceRecord] = []
    @ObservationIgnored private var quickPersistTask: Task<Void, Never>?

    public init() {
        LegacyDataMigrator.migrateApplicationSupportIfNeeded()
        self.snapStore = AutoSnapDiskStore()
        self.cloudAccount = CloudAccountManager(secretStore: keychainStore)
        self.localONNXManager = LocalONNXModelManager()

        let stateURL = CoalescedStore<PersistedAppState>.defaultStateFileURL()
        let backingStore = CoalescedStore<PersistedAppState>(fileURL: stateURL, coalesceInterval: 180.0)
        let loaded = backingStore.load() ?? PersistedAppState()

        let localKeychain = KeychainSecretStore()

        self.store = backingStore
        var migratedLoaded = loaded
        if migratedLoaded.listenConfig.preferredProvider == .localCLIAgent {
            migratedLoaded.listenConfig.preferredProvider = .ollama
        }
        migratedLoaded.clotheslineAlwaysVisible = true
        migratedLoaded.listenConfig.stealthShareHidden = migratedLoaded.stealthInScreenShare
        var migratedSecretsToState = false
        if migratedLoaded.listenConfig.openAIAPIKeysByPreset.isEmpty {
            for preset in AIProviderPreset.catalog where localKeychain.hasStoredKey(forPresetID: preset.id) {
                let stored = localKeychain.readSecret(account: KeychainSecretStore.accountForProviderPreset(preset.id))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !stored.isEmpty {
                    migratedLoaded.listenConfig.openAIAPIKeysByPreset[preset.id] = stored
                    migratedSecretsToState = true
                }
            }
            let legacyDefault = localKeychain.readSecret(account: KeychainSecretStore.defaultOpenAIAccount)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacyDefault.isEmpty {
                let activeID = migratedLoaded.listenConfig.aiProviderPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
                let targetID = activeID.isEmpty || activeID == AIProviderPreset.code1024.id ? "openai" : activeID
                if migratedLoaded.listenConfig.openAIAPIKeysByPreset[targetID]?.isEmpty ?? true {
                    migratedLoaded.listenConfig.openAIAPIKeysByPreset[targetID] = legacyDefault
                }
                if migratedLoaded.listenConfig.openAIAPIKeysByPreset["default"]?.isEmpty ?? true {
                    migratedLoaded.listenConfig.openAIAPIKeysByPreset["default"] = legacyDefault
                }
                migratedSecretsToState = true
            }
        }
        if migratedLoaded.listenConfig.sttAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let legacySTT = localKeychain.readSecret(account: KeychainSecretStore.defaultSTTAccount)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacySTT.isEmpty {
                migratedLoaded.listenConfig.sttAPIKey = legacySTT
                migratedSecretsToState = true
            }
        }
        if migratedSecretsToState {
            backingStore.scheduleSave(migratedLoaded)
            _ = try? backingStore.flushNow()
        }
        self.persisted = migratedLoaded
        self.isStealthEnabled = migratedLoaded.stealthInScreenShare
        ThemeManager.shared.preset = loaded.visualTheme
        ThemeManager.shared.appearanceMode = loaded.appearanceMode
        L10n.setOverrideLanguage(loaded.appLanguage)
        self.hotkeyBindings = HotkeySpec.deserializeBindings(loaded.hotkeyBindings)
        self.loginItemStatus = loginItemManager.status
        self.launchAtLogin = loginItemManager.isEnabled
        self.quickActController = QuickActController(
            windowMover: windowMover,
            permissionManager: permissionManager
        )
        self.quickActController.passthroughMode = loaded.silentPassthroughMode
        self.knowledgeStore = (try? LocalKnowledgeFTSStore(databaseURL: LocalKnowledgeFTSStore.defaultDatabaseURL()))
            ?? (try? LocalKnowledgeFTSStore(inMemory: true))
        self._companionAgentRuntime = CompanionAgentRuntime(
            reasoningRouter: reasoningRouter,
            mcpClientManager: mcpClientManager,
            keychainStore: keychainStore,
            ocrService: ocrService,
            permissionManager: permissionManager,
            knowledgeStore: knowledgeStore,
            configProvider: { [weak self] in
                self?.persisted.listenConfig ?? ListenSettingsConfig()
            },
            updateListenConfig: { [weak self] mutate in
                guard let self else { return }
                mutate(&self.persisted.listenConfig)
                self.schedulePersist()
            }
        )
    }

    public var activePinCount: Int { sessions.count }

    public func bootstrapIfNeeded(launchArguments: [String] = CommandLine.arguments) {
        guard !didBootstrap else { return }
        didBootstrap = true
        isSmokeTestLaunch = launchArguments.contains("--smoke-test")

        DiagnosticLogger.app.info("Tally bootstrapped (savedPins=\(self.persisted.savedPins.count), p3=\(self.persisted.useDisplayP3), dock=\(self.persisted.dockPresenceMode.rawValue))")

        // One-time v0.9.5 migration: switch legacy untouched systemPicker default to DockDoor Liquid Glass picker.
        if !persisted.migratedDefaultVisualPickerV095 {
            if persisted.windowPickerMode == .systemPicker {
                persisted.windowPickerMode = .visualGrid
            }
            persisted.migratedDefaultVisualPickerV095 = true
            schedulePersist()
        }

        // One-time v0.9.6 migration: legacy untouched floating default moves to the clothesline.
        if !persisted.migratedDefaultClotheslineTargetV096 {
            if persisted.defaultNewPinTarget == .floating {
                persisted.defaultNewPinTarget = .clothesline
            }
            persisted.migratedDefaultClotheslineTargetV096 = true
            schedulePersist()
        }

        wireSubcontrollers()
        wireCloudAccountLifecycle()
        refreshDockActivationPolicy()

        if isSmokeTestLaunch {
            applyHotkeys()
            return
        }

        if let data = UserDefaults.standard.data(forKey: Self.requiredUpdateKey),
           let cached = try? JSONDecoder().decode(MacUpdateRelease.self, from: data),
           let minimum = cached.minimumVersion.flatMap(SemanticVersion.init(parsing:)),
           let current = SemanticVersion(parsing: AppUpdateChecker.currentVersion),
           current < minimum {
            requiredUpdate = cached
        } else {
            UserDefaults.standard.removeObject(forKey: Self.requiredUpdateKey)
        }

        if persisted.openHomeOnLaunch {
            hasPendingStartupPermissionCheck = true
            openMainHome(section: .bots)
        }
        performUpdateCheck(onLaunch: true)
    }

    private func startMainFeaturesIfAllowed() {
        guard canUseMainFeatures else { return }
        applyHotkeys()
        if restoreVisiblePinsAfterUpdate {
            restoreVisiblePinsAfterUpdate = false
            if arePinsHidden { toggleAllVisibility() }
        }
        if didStartMainFeatures {
            sessions.forEach { $0.controller.resumeAfterWake() }
            startRemoteHostOnLaunchIfEnabled()
            return
        }
        didStartMainFeatures = true
        if frontmostAppObserver == nil {
            frontmostAppObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundleID = app.bundleIdentifier,
                      !bundleID.isEmpty,
                      bundleID != Bundle.main.bundleIdentifier else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.frontmostReadTask?.cancel()
                    guard self.companionController?.isRemoteFocus(bundleID) != true else { return }
                    self.frontmostReadTask = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                        guard let self, !Task.isCancelled, !self.isHostScreenLocked else { return }
                        guard self.companionController?.isRemoteFocus(bundleID) != true,
                              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID else { return }
                        let normalized = bundleID.lowercased()
                        let matchingSessions = self.sessions.filter { $0.record.source.bundleID.lowercased() == normalized }
                        var focusedPinID: UUID?
                        if matchingSessions.count > 1, AXIsProcessTrusted(),
                           let focusedWindowID = AXWindowLookup.focusedWindowID(pid: pid) {
                            focusedPinID = matchingSessions.first { $0.record.source.windowID == focusedWindowID }?.id
                        }
                        guard matchingSessions.count <= 1 || focusedPinID != nil else { return }
                        self.acknowledgeUnreadAlerts(forBundleID: bundleID, pinID: focusedPinID)
                    }
                }
            }
        }
        if bots.quick.pinned {
            bots.quick.pinned = false
            UserDefaults.standard.set(false, forKey: "tally.quickPinned")
        }
        BotQuickPanel.shared.close()

        refreshCalendarConfig()
        agentHooks.start()
        refreshWatchListenKeepAwake()

        // Launch the unified desktop Capsule at startup (no watch/pin window required).
        showStudioCapsuleCollapsed()

        startRemoteHostOnLaunchIfEnabled()
        if !persisted.openHomeOnLaunch && launchUpdate == nil && !homeWindowController.isOpen {
            showStartupCorePermissionGuideIfNeeded()
        } else {
            hasPendingStartupPermissionCheck = true
            runPendingStartupPermissionCheckAfterHomeEntered()
        }
    }

    private func startRemoteHostOnLaunchIfEnabled() {
        if persisted.autoStartRemoteHost,
           permissionManager.hasScreenRecordingAccess(),
           permissionManager.hasAccessibilityAccess() {
            let controller = ensureCompanionController()
            if !controller.isRunning && !controller.isStarting {
                Task { @MainActor [weak self] in
                    guard self?.canUseMainFeatures == true else { return }
                    await controller.start()
                }
            }
        }
    }

    public func shutdown() {
        if let cmdCommaMonitor {
            NSEvent.removeMonitor(cmdCommaMonitor)
            self.cmdCommaMonitor = nil
        }
        if let globalPinScrollMonitor {
            NSEvent.removeMonitor(globalPinScrollMonitor)
            self.globalPinScrollMonitor = nil
        }
        frontmostReadTask?.cancel()
        frontmostReadTask = nil
        if let frontmostAppObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostAppObserver)
            self.frontmostAppObserver = nil
        }
        visualScreenPicker.close()
        systemWindowPicker.cancel()
        watchDrawer?.close()
        listenHubDrawer?.close()
        studioDrawer?.close()
        capsuleWormCoordinator?.teardown()
        homeWindowController.close()
        permissionGuideWindow.close()
        companionPanelController.close()
        companionController?.stop()
        let mcp = mcpClientManager
        Task {
            await mcp.shutdownAll()
        }
        meetingDetector.stop()
        calendarService.stop()
        edgeDockController.close()
        notchHUDController.teardown()
        clotheslineController.teardown()
        replayPanelController.close()
        localONNXManager.cancelActiveDownload()
        agentHooks.stop()
        cloudAccount.stopBackgroundLifecycle()
        bots.stopAll()
        Task { await PiRuntime.shutdownPool() }
        standaloneListenCoordinator?.closeSession()
        speechNotifier.stop()
        for session in sessions {
            session.listenCoordinator?.closeSession()
            session.watchRuntime?.stop()
            session.replayRecorder?.setEnabled(false)
            session.controller.onWatchFrame = nil
            session.controller.onReplayFrame = nil
            session.controller.stop()
            session.panel.close()
        }
        sessions.removeAll()
        hotkeyManager.unregisterAll()
        powerManager.setKeepAwake(false, reason: "shutdown")
        _ = try? store.flushNow()
        DiagnosticLogger.app.info("Tally shutdown complete and persisted state flushed")
    }

    // MARK: - Subcontroller Wiring

    private func wireSubcontrollers() {
        bots.host = self
        agentHooks.host = self
        refreshCachedKnowledgeSources()
        hotkeyManager.onAction = { [weak self] action in
            self?.handleHotkeyAction(action)
        }

        companionAgentRuntime.onRuleProposalAccepted = { [weak self] proposal, pinID in
            self?.applyAgentRuleProposal(proposal, for: pinID)
        }
        companionAgentRuntime.onOpenModelSettingsRequested = { [weak self] in
            self?.openSettings(initialSection: .aiModel)
        }
        companionAgentRuntime.onOpenScreenPermissionRequested = { [weak self] in
            self?.presentPermissionGuide(for: .startupCore)
        }
        companionAgentRuntime.onAICallCompleted = { [weak self] in
            guard let self else { return }
            self.persisted.localAICallCount += 1
            self.schedulePersist()
        }

        powerManager.onSleep = { [weak self] in
            guard let self else { return }
            self.bots.pauseAll("电脑休眠 · 已暂停")
            self.companionController?.remoteDisplayDidSleep()
            for session in self.sessions {
                session.controller.pauseForSleep()
            }
        }

        powerManager.onWake = { [weak self] in
            guard let self, self.canUseMainFeatures else { return }
            self.companionController?.remoteDisplayDidWake()
            for session in self.sessions {
                session.controller.resumeAfterWake()
            }
        }

        powerManager.onScreenParametersChanged = { [weak self] in
            self?.refreshSpatialHUDs()
        }

        edgeDockController.onPopPin = { [weak self] pinID in
            self?.undockPin(pinID)
        }
        edgeDockController.onClosePin = { [weak self] pinID in
            self?.closePin(pinID)
        }
        edgeDockController.onPopNextQueued = { [weak self] in
            self?.popNextQueuedAlert()
        }
        edgeDockController.onLocateSource = { [weak self] pinID in
            self?.locateSource(for: pinID)
        }
        edgeDockController.onOpenWatchDrawer = { [weak self] pinID in
            self?.openWatchDrawer(for: pinID)
        }
        edgeDockController.onDockPositionChanged = { [weak self] side, verticalRatio in
            self?.updateEdgeDockPosition(side: side, verticalRatio: verticalRatio)
        }

        notchHUDController.onPopPin = { [weak self] pinID in
            self?.undockPin(pinID)
        }
        notchHUDController.onLocatePin = { [weak self] pinID in
            self?.locateSource(for: pinID)
        }
        notchHUDController.onAcknowledgeAlert = { [weak self] pinID in
            self?.acknowledgeAlert(for: pinID, reDockCurrent: false)
        }

        MacSystemNotificationNotifier.shared.configureIfPossible()
        MacSystemNotificationNotifier.shared.onOpenBot = { [weak self] run, event in
            guard let self else { return }
            if let item = self.bots.unread.first(where: { $0.id == event }) { self.bots.visit(item) }
            else { self.bots.open(run, event: event) }
        }
        MacSystemNotificationNotifier.shared.onOpenHookEvent = { [weak self] eventID in
            guard let self, let item = self.agentHooks.unpinnedAlerts.first(where: { $0.id == eventID }) else { return }
            self.agentHooks.visitUnpinnedAlert(item)
        }
        MacSystemNotificationNotifier.shared.onLocatePin = { [weak self] pinID in
            self?.locateSource(for: pinID)
        }

        watchAlertToastController.onExpandPin = { [weak self] pinID in
            self?.undockPin(pinID)
        }
        watchAlertToastController.onLocateSource = { [weak self] pinID in
            self?.locateSource(for: pinID)
        }
        watchAlertToastController.onDismiss = { [weak self] pinID in
            self?.acknowledgeAlert(for: pinID, reDockCurrent: false)
        }

        pickerController.aliasProvider = { [weak self] win in
            self?.alias(for: win)
        }
        pickerController.pinnedWindowIDsProvider = { [weak self] in
            guard let self else { return [] }
            return Set(self.sessions.compactMap { $0.record.source.windowID })
        }
        pickerController.onSaveAlias = { [weak self] win, newAlias in
            self?.saveAlias(newAlias, for: win)
        }
        pickerController.onPinWindow = { [weak self] win in
            self?.pinApplication(win)
        }
        pickerController.onHangWindow = { [weak self] win in
            self?.pinApplication(win, targetMode: .clothesline)
        }
        pickerController.onBatchPinWindows = { [weak self] wins, hang in
            guard let self else { return }
            let target: NewPinTarget = hang ? .clothesline : .floating
            for win in wins {
                self.pinApplication(win, targetMode: target)
            }
        }
        pickerController.onPinDisplay = { [weak self] display in
            self?.pinDisplay(display)
        }
        pickerController.onPullWindowToSpace = { [weak self] win in
            self?.pullWindowToCurrentSpace(pid: win.processID, title: win.title, appName: win.appName)
        }
        pickerController.onRequestPermission = { [weak self] in
            _ = self?.requestScreenRecordingPermission()
        }
        pickerController.onOpenPermissionSettings = { [weak self] in
            self?.openScreenRecordingSettings()
        }

        clotheslineController.configure(stealthEnabled: isStealthEnabled)
        clotheslineController.onVisibilityChanged = { [weak self] shown in
            guard let self else { return }
            for session in self.sessions where (session.record.displayMode == .clothesline && !session.record.backgroundAppWindow) || self.bots.current(session.id) != nil {
                session.controller.setVisibilityMode(shown ? .dockedThumbnail : .backgroundWatchOnly)
            }
        }
        clotheslineController.onTearOffPin = { [weak self] pinID, mousePt, card in
            self?.tearOffPinFromClothesline(pinID, at: mousePt, from: card)
        }
        clotheslineController.onLocatePin = { [weak self] pinID in
            self?.locateSource(for: pinID)
        }
        clotheslineController.onSelectStudioPin = { [weak self] pinID in
            guard let self else { return }
            let isBotObservation = self.sessions.first(where: { $0.id == pinID })?.record.backgroundAppWindow == true
            self.selectStudioSource(pinID, open: true, syncPanel: !isBotObservation)
        }
        clotheslineController.onAnalyzeStudioPin = { [weak self] pinID in
            self?.openStudioChatTab(for: pinID)
        }
        clotheslineController.onToggleBotPause = { [weak self] runID in
            guard let self, let run = self.bots.runs.first(where: { $0.id == runID }), !run.finishing else { return }
            if run.paused { run.resume() } else { run.pause() }
            self.refreshSpatialHUDs()
        }
        clotheslineController.onFinishBot = { [weak self] runID in
            guard let self, let run = self.bots.runs.first(where: { $0.id == runID }), !run.finishing else { return }
            self.bots.finish(run)
            self.refreshSpatialHUDs()
        }
        clotheslineController.onClosePin = { [weak self] pinID in
            self?.closePin(pinID)
        }
        clotheslineController.onReorderPinPositions = { [weak self] positions in
            guard let self else { return }
            for session in self.sessions {
                if let position = positions[session.id] {
                    session.record.clotheslinePositionT = min(max(position, 0.06), 0.94)
                }
            }
            self.refreshSpatialHUDs()
            self.syncSavedPinsSnapshot()
        }
        clotheslineController.onUserInteractedWithRack = { [weak self] in
            self?.capsuleWormCoordinator?.handleUserInteractedWithRack()
        }

        homeWindowController.onWindowVisibilityChanged = { [weak self] in
            self?.refreshDockActivationPolicy()
        }
        permissionGuideWindow.onWindowVisibilityChanged = { [weak self] in
            self?.refreshDockActivationPolicy()
        }

        cmdCommaMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers == "," {
                self.openMainHome(section: .settings)
                return nil
            }
            return event
        }
    }

    private func syncGlobalPinScrollMonitor() {
        let needed = !arePinsHidden && sessions.contains {
            $0.record.displayMode == .canvas && !$0.isIndividuallyHidden && $0.panel.isVisible
        }
        guard needed else {
            if let globalPinScrollMonitor { NSEvent.removeMonitor(globalPinScrollMonitor) }
            globalPinScrollMonitor = nil
            return
        }
        guard globalPinScrollMonitor == nil else { return }
        globalPinScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.magnify, .smartMagnify, .scrollWheel]) { [weak self] event in
            let type = event.type
            let mag = event.magnification
            let ts = event.timestamp
            let dy = event.scrollingDeltaY
            let dx = event.scrollingDeltaX
            let rawDy = event.deltaY
            let isPrecise = event.hasPreciseScrollingDeltas
            let isInverted = event.isDirectionInvertedFromDevice
            let modRaw = event.modifierFlags.rawValue
            let phaseRaw = event.phase.rawValue
            let momentumPhaseRaw = event.momentumPhase.rawValue
            let isSynthetic = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == VideoCanvasView.syntheticEventTag

            let dispatch: @MainActor () -> Void = { [weak self] in
                guard let self, !self.arePinsHidden else { return }
                let mouseScreen = NSEvent.mouseLocation
                let hitWindowNumber = NSWindow.windowNumber(at: mouseScreen, belowWindowWithWindowNumber: 0)
                guard let session = self.sessions.first(where: {
                    !$0.isIndividuallyHidden && $0.panel.isVisible && $0.panel.windowNumber == hitWindowNumber
                }) else {
                    return
                }
                _ = session.panel.handleForwardedGlobalMonitorEvent(
                    type: type,
                    magnification: mag,
                    deltaY: dy,
                    deltaX: dx,
                    rawDeltaY: rawDy,
                    isPrecise: isPrecise,
                    isDirectionInverted: isInverted,
                    modifierRaw: modRaw,
                    phaseRaw: phaseRaw,
                    momentumPhaseRaw: momentumPhaseRaw,
                    timestamp: ts,
                    isSyntheticTag: isSynthetic
                )
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated(dispatch)
            } else {
                Task { @MainActor in dispatch() }
            }
        }
    }

    // MARK: - User Actions & Hotkeys

    public func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .pinPicker:
            openMainHome(section: .bots)
        case .gridAlign, .toggleEdgeDock:
            break
        case .toggleVisibility:
            toggleCapsuleVisibility()
        case .toggleStealth:
            toggleStealth()
        case .toggleListenHUD:
            toggleDualLineListen(modeID: "meeting")
        case .toggleClothesline:
            toggleDualLineListen(modeID: "interview")
        }
    }

    public func togglePicker() {
        if pickerController.isOpen {
            pickerController.toggle()
        } else {
            showWindowPicker()
        }
    }

    public func showPicker() {
        showWindowPicker()
    }

    public func showWindowPicker(forceQuickSearch: Bool = false) {
        guard canUseMainFeatures else { openMainHome(); return }
        if !isSmokeTestLaunch && !permissionManager.hasScreenRecordingAccess() {
            presentPermissionGuide(for: .pin) { [weak self] in
                self?.showWindowPicker(forceQuickSearch: forceQuickSearch)
            }
            return
        }
        if !forceQuickSearch && persisted.windowPickerMode == .systemPicker {
            systemWindowPicker.presentSingleWindowPicker(
                onSelected: { [weak self] selection in
                    self?.pinWindow(selection.window, initialFilter: selection.filter.filter)
                },
                onCancelled: {},
                onFailed: { [weak self] _ in
                    self?.pickerController.show()
                }
            )
        } else {
            pickerController.show()
        }
    }

    public func showDisplayPicker() {
        guard canUseMainFeatures else { openMainHome(); return }
        if !isSmokeTestLaunch && !permissionManager.hasScreenRecordingAccess() {
            presentPermissionGuide(for: .pin) { [weak self] in
                self?.showDisplayPicker()
            }
            return
        }
        visualScreenPicker.show(
            mode: .display,
            onConfirmDisplay: { [weak self] display, localizedName in
                self?.pinDisplay(display, localizedName: localizedName)
            }
        )
    }

    public func showDesktopPicker() {
        guard canUseMainFeatures else { openMainHome(); return }
        if !isSmokeTestLaunch && !permissionManager.hasScreenRecordingAccess() {
            presentPermissionGuide(for: .pin) { [weak self] in
                self?.showDesktopPicker()
            }
            return
        }
        visualScreenPicker.show(
            mode: .desktop,
            onConfirmDesktop: { [weak self] display, localizedName, pinnedWindowIDs in
                self?.pinDesktop(display, localizedName: localizedName, pinnedWindowIDs: pinnedWindowIDs)
            }
        )
    }

    public func showSettings() {
        openMainHome(section: .settings, settingsSection: .general)
    }

    public func ensureCompanionController() -> CompanionController {
        if let existing = companionController {
            return existing
        }
        let created = CompanionController(
            appState: self,
            quickActController: quickActController,
            windowMover: windowMover
        )
        companionController = created
        return created
    }

    public func openCompanionPanel() {
        guard canUseMainFeatures else { openMainHome(); return }
        let controller = ensureCompanionController()
        controller.refreshNetworkAddresses()
        if !controller.isRunning && !controller.isStarting {
            Task { @MainActor in
                await controller.start()
            }
        }
        openMainHome(section: .phoneRemote)
    }

    public func openMainHome(
        section: MainHomeSection = .bots,
        settingsSection: SettingsSection? = nil,
        listenHubSection: ListenHubSection? = nil
    ) {
        homeWindowController.show(
            appState: self,
            section: section,
            settingsSection: settingsSection,
            listenHubSection: listenHubSection
        )
    }

    public func alignGrid() {
        guard !sessions.isEmpty else { return }
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frames = sessions.map { $0.panel.frame }
        let arranged = GridDockManager.arrangeGrid(frames: frames, in: visible, gap: 12.0, margin: 16.0)
        for (idx, session) in sessions.enumerated() where idx < arranged.count {
            session.panel.applyFrameProgrammatically(arranged[idx], animated: true)
            session.record.panelFrame = arranged[idx]
        }
        syncSavedPinsSnapshot()
    }

    public func toggleAllVisibility() {
        arePinsHidden.toggle()
        for session in sessions where !session.record.backgroundAppWindow {
            session.isIndividuallyHidden = arePinsHidden
            if arePinsHidden {
                session.panel.orderOut(nil)
            } else if session.record.displayMode != .clothesline && session.record.displayMode != .edgeDocked {
                session.panel.orderFrontRegardless()
            }
            syncCaptureVisibility(for: session)
        }
    }

    private func syncCaptureVisibility(for session: PinSession) {
        defer { syncGlobalPinScrollMonitor() }
        if session.record.displayMode == .clothesline {
            session.panel.canvasView.clearRenderedFrame()
            let visible = clotheslineController.isShown && !session.record.backgroundAppWindow
            session.controller.setVisibilityMode(visible ? .dockedThumbnail : .backgroundWatchOnly)
        } else if arePinsHidden || session.isIndividuallyHidden || session.record.displayMode == .edgeDocked {
            session.panel.canvasView.clearRenderedFrame()
            session.controller.setVisibilityMode(.backgroundWatchOnly)
        } else {
            session.panel.canvasView.restoreFrameIfNeeded(from: session.controller)
            session.controller.setVisibilityMode(
                .activeCanvas(
                    targetSizePoints: session.panel.frame.size,
                    opticalZoom: session.panel.currentOpticalZoomScale
                )
            )
        }
    }

    public func setStealthEnabled(_ enabled: Bool) {
        isStealthEnabled = enabled
        persisted.stealthInScreenShare = enabled
        persisted.listenConfig.stealthShareHidden = enabled
        for session in sessions {
            session.panel.setStealthEnabled(enabled)
        }
        watchDrawer?.setStealthEnabled(enabled)
        listenHubDrawer?.setStealthEnabled(enabled)
        studioDrawer?.setStealthEnabled(enabled)
        capsuleWormCoordinator?.setStealthEnabled(enabled)
        replayPanelController.setStealthEnabled(enabled)
        edgeDockController.setStealthEnabled(enabled)
        notchHUDController.setStealthEnabled(enabled)
        watchAlertToastController.setStealthEnabled(enabled)
        clotheslineController.setStealthEnabled(enabled)
        BotQuickPanel.shared.close()
        schedulePersist()
        DiagnosticLogger.ui.info("Screen-Share Stealth set to \(enabled)")
    }

    public func toggleStealth() {
        setStealthEnabled(!isStealthEnabled)
    }

    // MARK: - Pin Lifecycle

    func pinApplication(_ window: WindowIdentity, targetMode: NewPinTarget? = nil) {
        let matching = sessions.filter {
            let spec = $0.controller.currentSpec()
            return spec.kind == .window && (window.bundleID.isEmpty
                ? $0.controller.currentTargetPID() == window.processID : spec.bundleID == window.bundleID)
        }
        if let current = matching.first(where: { !$0.record.backgroundAppWindow }) ?? matching.first {
            if case .sourceLost = current.captureState, current.controller.currentSpec().windowID != window.id {
                selectAppWindow(window, from: current, separately: false)
                return
            }
            revealAppWindow(current)
            if targetMode == .clothesline { hangPinOnClothesline(current.id) }
        } else {
            pinWindow(window, targetMode: targetMode)
        }
    }

    private func revealAppWindow(_ session: PinSession) {
        arePinsHidden = false
        session.record.backgroundAppWindow = false
        session.isIndividuallyHidden = false
        if session.record.displayMode == .clothesline { tearOffPinFromClothesline(session.id) }
        if session.record.displayMode == .edgeDocked { undockPin(session.id) }
        session.panel.setBackgroundAppWindow(false)
        syncCaptureVisibility(for: session)
        syncSavedPinsSnapshot()
    }

    @discardableResult
    func selectAppWindow(_ window: WindowIdentity, from current: PinSession, separately: Bool) -> PinSession? {
        let source = current.controller.currentSpec()
        guard sessions.contains(where: { $0 === current }), source.kind == .window, source.windowID != window.windowID,
              source.bundleID == window.bundleID,
              !source.bundleID.isEmpty || current.controller.currentTargetPID() == window.processID else { return nil }
        let existing = sessions.first { $0.controller.currentSpec().windowID == window.id && $0.record.source.kind == .window }
        if existing == nil { pinWindow(window, targetMode: .floating) }
        guard let next = existing ?? sessions.first(where: { $0.record.source.windowID == window.id && $0.record.source.kind == .window }),
              next !== current, next.controller.currentSpec().bundleID == window.bundleID else { return nil }
        if separately {
            next.floatingGroupID = nil
            if next.record.backgroundAppWindow {
                next.panel.applyFrameProgrammatically(current.panel.frame.offsetBy(dx: 28, dy: -28), animated: false)
            }
            revealAppWindow(next)
        } else {
            if current.panel.isVisible && (existing == nil || next.record.backgroundAppWindow) {
                replaceFloatingWindow(current, with: next)
            } else if next.record.backgroundAppWindow {
                showStudioWindow(next)
            } else {
                revealAppWindow(next)
            }
            if studioDrawerState.activePinID == current.id || studioDrawerState.activePinID == nil {
                selectStudioSource(next.id, syncPanel: false)
            }
        }
        return next
    }

    private func replaceFloatingWindow(_ current: PinSession, with next: PinSession) {
        // Keep the original capture and workspace attached to their own source.
        let group = current.floatingGroupID ?? UUID()
        current.floatingGroupID = group
        next.floatingGroupID = group
        next.previousAppWindow = current
        current.record.backgroundAppWindow = true
        current.isIndividuallyHidden = true
        current.panel.setBackgroundAppWindow(true)
        syncCaptureVisibility(for: current)
        next.panel.applyFrameProgrammatically(current.panel.frame, animated: false)
        revealAppWindow(next)
    }

    func showStudioWindow(_ target: PinSession) {
        let spec = target.controller.currentSpec()
        guard spec.kind == .window, !arePinsHidden else { return }
        if case .sourceLost = target.captureState { return }
        if !target.record.backgroundAppWindow {
            if target.panel.isVisible { target.panel.orderFrontRegardless() }
            return
        }
        let siblings = sessions.filter { session in
            let other = session.controller.currentSpec()
            guard session !== target, session.panel.isVisible, !session.record.backgroundAppWindow,
                  other.kind == .window, other.bundleID == spec.bundleID else { return false }
            if !spec.bundleID.isEmpty { return true }
            guard let pid = target.controller.currentTargetPID() else { return false }
            return session.controller.currentTargetPID() == pid
        }
        // Older saved pins have no in-memory group. Never guess between two separately floated panels.
        let current = target.floatingGroupID.flatMap { group in siblings.first { $0.floatingGroupID == group } }
            ?? (target.floatingGroupID == nil && siblings.count == 1 ? siblings.first : nil)
        if let current {
            replaceFloatingWindow(current, with: target)
        } else {
            revealAppWindow(target)
        }
    }

    private func returnFromClosedWindow(_ session: PinSession) async {
        let spec = session.controller.currentSpec()
        guard spec.kind == .window, !spec.bundleID.isEmpty, session.panel.isVisible,
              let snapshot = try? await WindowDiscovery.fetchSelectableTargets(bundleID: spec.bundleID),
              session.panel.isVisible, session.captureState == .sourceLost(reason: .windowClosed),
              sessions.contains(where: { $0 === session }) else { return }
        let visibleIDs = Set(sessions.filter { $0.panel.isVisible }.compactMap { $0.controller.currentSpec().windowID })
        let remaining = snapshot.windows.filter { $0.bundleID == spec.bundleID && $0.id != spec.windowID && !visibleIDs.contains($0.id) }
        let previous = session.previousAppWindow?.controller.currentSpec().windowID
        if let target = remaining.first(where: { $0.id == previous }) ?? remaining.first {
            selectAppWindow(target, from: session, separately: false)
        }
    }

    public func pinWindow(
        _ window: WindowIdentity,
        initialFilter: SCContentFilter? = nil,
        targetMode: NewPinTarget? = nil, observationOnly: Bool = false
    ) {
        if let existing = sessions.first(where: {
            $0.record.source.kind == .window && $0.record.source.windowID == window.windowID
        }) {
            let trimmed = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && existing.record.source.windowTitle != trimmed {
                existing.record.source.windowTitle = trimmed
                existing.panel.updateWindowTitle(trimmed)
            }
            return
        }
        let spec = PinSourceSpec(
            kind: .window,
            windowID: window.windowID,
            displayID: nil,
            bundleID: window.bundleID,
            appName: window.appName,
            windowTitle: window.title,
            normalizedCrop: .full,
            sourceSizePoints: window.frame.size
        )
        createPinSession(
            spec: spec,
            savedRecord: nil,
            initialContentFilter: initialFilter,
            targetMode: targetMode, observationOnly: observationOnly
        )
    }

    public func pinDisplay(_ display: SCDisplay, localizedName: String? = nil) {
        let size = CGSize(width: CGFloat(display.width), height: CGFloat(display.height))
        let displayLabel = (localizedName?.isEmpty == false) ? localizedName! : "显示器 #\(display.displayID)"
        let spec = PinSourceSpec(
            kind: .display,
            windowID: nil,
            displayID: display.displayID,
            bundleID: "com.apple.windowserver.display",
            appName: displayLabel,
            windowTitle: "\(display.width)×\(display.height)",
            normalizedCrop: .full,
            sourceSizePoints: size
        )
        createPinSession(spec: spec, savedRecord: nil)
    }

    public func pinDesktop(_ display: SCDisplay, localizedName: String? = nil, pinnedWindowIDs: [UInt32]) {
        let size = CGSize(width: CGFloat(display.width), height: CGFloat(display.height))
        let displayLabel = (localizedName?.isEmpty == false) ? localizedName! : "显示器 #\(display.displayID)"
        let spec = PinSourceSpec(
            kind: .pinnedDesktop,
            windowID: nil,
            displayID: display.displayID,
            bundleID: "com.apple.windowserver.desktop",
            appName: "\(displayLabel) · 桌面",
            windowTitle: "固定桌面（不随 Spaces 切换）",
            normalizedCrop: .full,
            sourceSizePoints: size,
            pinnedWindowIDs: pinnedWindowIDs
        )
        createPinSession(spec: spec, savedRecord: nil)
    }


    private func createPinSession(
        spec: PinSourceSpec,
        savedRecord: PinRecord?,
        initialContentFilter: SCContentFilter? = nil,
        targetMode: NewPinTarget? = nil, observationOnly: Bool = false
    ) {
        let visible = (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cropped = spec.normalizedCrop.toPointsRect(inSize: spec.sourceSizePoints)
        let safeRatio = max(0.25, min(4.0, spec.effectiveAspectRatio))

        let fallbackFrame: CGRect
        if savedRecord == nil && persisted.defaultPinSpawnCompactRightAligned {
            let compactSize = GridDockManager.compactInitialPinSize(aspectRatio: safeRatio, visibleScreenFrame: visible)
            let visibleFrames = sessions
                .filter { $0.record.displayMode == .canvas }
                .map { $0.panel.frame }
            fallbackFrame = GridDockManager.nextRightAlignedSlot(
                size: compactSize,
                existingFrames: visibleFrames,
                in: visible
            )
        } else {
            let baseW = max(320.0, cropped.width)
            let scaledW = (baseW * persisted.defaultInitialScalePercent / 100.0).rounded()
            let defaultWidth = min(min(visible.width - 40, 760.0), max(280.0, scaledW))
            let defaultSize = CGSize(
                width: defaultWidth,
                height: max(120.0, min(visible.height - 60, (defaultWidth / safeRatio).rounded()))
            )
            let cascade = CGFloat(sessions.count * 24)
            let rawOrigin: CGPoint = {
                switch persisted.defaultSpawnCorner {
                case .topRight:
                    return CGPoint(x: visible.maxX - defaultSize.width - 20.0, y: visible.maxY - defaultSize.height - 20.0 - cascade)
                case .topLeft:
                    return CGPoint(x: visible.minX + 20.0, y: visible.maxY - defaultSize.height - 20.0 - cascade)
                case .bottomRight:
                    return CGPoint(x: visible.maxX - defaultSize.width - 20.0, y: visible.minY + 20.0 + cascade)
                case .bottomLeft:
                    return CGPoint(x: visible.minX + 20.0, y: visible.minY + 20.0 + cascade)
                case .center:
                    return CGPoint(x: visible.midX - defaultSize.width * 0.5 + cascade * 0.5, y: visible.midY - defaultSize.height * 0.5 - cascade * 0.5)
                case .nearCursor:
                    let mouse = NSEvent.mouseLocation
                    return CGPoint(x: mouse.x - defaultSize.width * 0.5, y: mouse.y - defaultSize.height * 0.5)
                }
            }()
            let fallbackCandidate = CGRect(origin: rawOrigin, size: defaultSize)
            fallbackFrame = GridDockManager.snapFrame(
                fallbackCandidate,
                visibleScreenFrame: visible,
                siblingFrames: sessions.map { $0.panel.frame }
            )
        }

        let appKey = AppContextClassifier.normalizedAppKey(for: spec)
        let customApp = persisted.perAppProfiles[appKey]

        var initialRecord: PinRecord = {
            if var restored = savedRecord {
                if restored.displayMode == .edgeDocked {
                    restored.displayMode = .clothesline
                }
                if restored.displayMode == .kpiChip {
                    restored.displayMode = .canvas
                }
                if restored.panelFrame.width < 180 || restored.panelFrame.height < 120 {
                    restored.panelFrame = fallbackFrame
                }
                restored.watchConfig = WatchRuleConfig()
                return restored
            }
            let resolvedTarget = targetMode ?? persisted.defaultNewPinTarget
            return PinRecord(
                id: UUID(),
                source: spec,
                panelFrame: fallbackFrame,
                opacity: persisted.defaultPinOpacity,
                keepRendering: persisted.defaultKeepRendering,
                cursorDodge: persisted.defaultCursorDodge,
                privacyMask: PrivacyMaskStrip(),
                displayMode: resolvedTarget == .clothesline ? .clothesline : .canvas,
                watchConfig: WatchRuleConfig(),
                updatedAt: Date(),
                isAlwaysOnTop: persisted.defaultAlwaysOnTop,
                showInAllSpaces: persisted.defaultShowInAllSpaces,
                frameRateMode: persisted.defaultPinFPSMode,
                scalePercent: persisted.defaultInitialScalePercent
            )
        }()

        if observationOnly {
            initialRecord.backgroundAppWindow = true
            initialRecord.displayMode = .clothesline
            initialRecord.watchConfig = WatchRuleConfig()
            bots.temporary.insert(initialRecord.id)
        }
        let record = initialRecord
        let pinAlias = alias(forBundleID: record.source.bundleID, title: record.source.windowTitle)
        let panel = FloatingPinPanel(
            record: record,
            alias: pinAlias,
            stealthEnabled: isStealthEnabled,
            snapStore: snapStore,
            initialAppProfile: customApp,
            cornerRadius: CGFloat(persisted.pinCornerRadius),
            autoHideChrome: persisted.autoHidePinChrome
        )
        let controller = CaptureStreamController(
            pinID: record.id,
            spec: record.source,
            onRenderFrame: { [weak panel] frame in
                panel?.canvasView.renderPixelBuffer(frame)
            },
            useDisplayP3: persisted.useDisplayP3,
            dynamicFPSEnabled: persisted.dynamicFPSEnabled,
            showsCursor: persisted.showsCursorInCapture,
            keepRendering: record.keepRendering,
            frameRateMode: record.frameRateMode,
            initialContentFilter: initialContentFilter
        )

        let session = PinSession(record: record, panel: panel, controller: controller)
        session.isIndividuallyHidden = record.backgroundAppWindow
        panel.configureWindowSelection { [weak self, weak session] window, separately in
            guard let self, let session else { return }
            self.selectAppWindow(window, from: session, separately: separately)
        }
        if !observationOnly { session.replayRecorder = PinReplayRecorder(enabled: persisted.replayBufferEnabled) }
        session.snapshotCount = snapStore.snapshots(for: record.id).count
        sessions.append(session)
        syncReplayRecorders()
        if !observationOnly { arePinsHidden = false }

        panel.siblingFramesProvider = { [weak self] selfID in
            self?.sessions
                .filter { $0.id != selfID && !self!.edgeDockQueue.isDocked($0.id) }
                .map { $0.panel.frame } ?? []
        }
        panel.onRecordUpdated = { [weak self] updatedRecord in
            guard let self else { return }
            if let idx = self.sessions.firstIndex(where: { $0.id == updatedRecord.id }) {
                var mergedRecord = updatedRecord
                mergedRecord.clotheslinePositionT = self.sessions[idx].record.clotheslinePositionT
                self.sessions[idx].record = mergedRecord
                self.syncCaptureVisibility(for: self.sessions[idx])
                self.syncSavedPinsSnapshot()
            }
        }
        panel.onLocateSource = { [weak self] in
            self?.locateSource(for: record.id)
        }
        panel.onOpenSource = { [weak self] in
            self?.locateSource(for: record.id, hangFloatingPin: true)
        }
        panel.onReconnectRequested = { [weak controller] in
            controller?.start()
        }
        panel.onCloseRequested = { [weak self] in
            guard let self else { return }
            if self.bots.current(record.id) != nil { self.hangPinOnClothesline(record.id) }
            else { self.closePin(record.id) }
        }
        panel.onBotAction = { [weak self, weak session] command in
            guard let self, let session else { return }
            let run = self.bots.current(session.id)
            switch command {
            case "mark": run?.manual.insert(session.id)
            case "pause": if let run { if run.paused { run.resume() } else { run.pause() } }
            case "end": if let run { self.bots.finish(run) }
            case "freeze": if run == nil { self.toggleFreezePin(session.id) }
            case "open" where run == nil && self.bots.openPending(for: session.id): break
            default: self.bots.present(session)
            }
        }
        panel.onKeepRenderingToggled = { [weak self, weak controller] enabled in
            guard let self, let controller else { return }
            controller.updateOptions(
                useDisplayP3: self.persisted.useDisplayP3,
                dynamicFPSEnabled: self.persisted.dynamicFPSEnabled,
                showsCursor: self.persisted.showsCursorInCapture,
                keepRendering: enabled
            )
        }
        panel.onWatchConfigSaved = { [weak self] updatedConfig, dockAfterSave, saveAsAppDefault in
            guard let self else { return }
            self.updateWatchConfig(updatedConfig, for: record.id)
            if saveAsAppDefault {
                self.saveDefaultWatchStrategy(updatedConfig, forSpec: spec)
            }
            if dockAfterSave {
                self.dockPin(record.id)
            }
        }
        panel.onPerAppProfileSaved = { [weak self] updatedProfile in
            self?.savePerAppProfile(updatedProfile)
        }
        panel.onFetchAICallsThisHour = { [weak self] in
            self?.sessions.first(where: { $0.id == record.id })?.watchRuntime?.aiCallsInLastHour() ?? 0
        }
        panel.onSnapshotsCleared = { [weak self] in
            guard let self, let s = self.sessions.first(where: { $0.id == record.id }) else { return }
            s.snapshotCount = 0
            s.panel.updateAlert(s.latestAlert, snapshotCount: 0, queuedCount: self.edgeDockQueue.pendingAlertPinIDs.count)
            self.refreshSpatialHUDs()
        }
        let resolvedProfile = AppContextClassifier.resolve(spec: record.source, perAppProfile: customApp).profile
        watchHubStore.upsertEntry(
            pinID: record.id,
            appName: record.source.appName,
            title: displayTitle(for: session),
            bundleID: record.source.bundleID,
            appProfile: resolvedProfile,
            watchConfig: record.watchConfig,
            aiCallsThisHour: 0
        )

        panel.onToggleFreeze = { [weak self] in
            self?.toggleFreezePin(record.id)
        }
        panel.onOpenReplayRequested = { [weak self] in
            self?.openReplayTimeline(for: record.id)
        }
        panel.onDockToEdgeRequested = { [weak self] in
            self?.dockPin(record.id)
        }
        panel.onDragHoverChanged = { [weak self] pointer, _, dragging in
            guard let self else { return }
            let inside = self.clotheslineController.isIslandDropTarget(pointer)
            self.clotheslineController.setDragDropZoneHighlight(inside && dragging)
            if inside && !dragging {
                self.hangPinOnClothesline(record.id, animatedFromDrag: true, dropScreenY: pointer.y)
            }
        }
        panel.onAcknowledgeAlert = { [weak self] reDockCurrent in
            self?.acknowledgeAlert(for: record.id, reDockCurrent: reDockCurrent)
        }
        panel.onOCRFullFrame = { [weak self] in
            self?.executeQuickAct(.ocrFullFrame, for: record.id)
        }
        panel.onFilesDropped = { [weak self] paths in
            self?.handleFilesDropped(paths, for: record.id)
        }
        panel.onOCREyedropperSelected = { [weak self] visionROI in
            self?.handleOCREyedropper(visionROI: visionROI, for: record.id)
        }
        panel.onScrollPassthrough = { [weak self] dy, dx, isPrecise, localPt, bounds in
            self?.handleScrollPassthrough(
                deltaY: dy,
                deltaX: dx,
                isPrecise: isPrecise,
                localPoint: localPt,
                canvasBounds: bounds,
                for: record.id
            )
        }
        panel.onTriggerManualAIAnalysis = { [weak self] in
            self?.triggerManualAIWatchAnalysis(for: record.id)
        }
        panel.onGrantAccessibilityRequested = { [weak self] in
            _ = self?.requestEventPassthroughPermission()
        }

        controller.onStateChanged = { [weak self, weak panel] state, updatedSpec in
            Task { @MainActor in
                guard let self, let panel else { return }
                panel.updateCaptureState(state, spec: updatedSpec)
                if let idx = self.sessions.firstIndex(where: { $0.id == record.id }) {
                    self.sessions[idx].captureState = state
                    if case .sourceLost = state {
                        self.bots.interrupt(record.id)
                        self.endWorkspace(record.id)
                        self.sessions[idx].workspace.status = "窗口已关闭或连接中断"
                    }
                    let sourceChanged = updatedSpec.windowID != self.sessions[idx].record.source.windowID ||
                        updatedSpec.bundleID != self.sessions[idx].record.source.bundleID
                    if sourceChanged { self.bots.interrupt(record.id) }
                    else if state.awaitingFrame { for run in self.bots.watching(record.id) { run.waitForFrame(self.sessions[idx]) } }
                    if sourceChanged || !state.isHealthyStreaming {
                        self.detachReference(record.id)
                        self.sessions[idx].workspace.frame = nil
                    }
                    self.sessions[idx].record.source = updatedSpec
                    self.sessions[idx].listenCoordinator?.updateWindowMetadata(
                        title: updatedSpec.windowTitle,
                        appName: updatedSpec.appName
                    )
                    self.refreshSpatialHUDs()
                    self.syncMinimizedAXWatchTask(for: record.id)
                    if state == .sourceLost(reason: .windowClosed) {
                        await self.returnFromClosedWindow(self.sessions[idx])
                    }
                }
            }
        }

        syncWatchRuntime(for: record.id)

        if record.backgroundAppWindow {
            panel.orderOut(nil)
        } else if record.displayMode == .clothesline {
            panel.orderOut(nil)
            if !studioDrawerState.isVisible { showStudioCapsuleCollapsed(for: record.id) }
        } else {
            panel.orderFrontRegardless()
            panel.animateEntranceIfNeeded()
        }
        syncCaptureVisibility(for: session)
        controller.start()
        refreshSpatialHUDs()
        recordCoOccurrenceIfChanged()
        refreshWatchListenKeepAwake()
        syncSavedPinsSnapshot()
    }

    public func closePin(_ pinID: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == pinID }) else { return }
        bots.interrupt(pinID)
        bots.temporary.remove(pinID)
        clotheslineController.cancelTransfer(for: pinID)
        minimizedAXWatchTasks[pinID]?.cancel()
        minimizedAXWatchTasks[pinID] = nil
        let removed = sessions.remove(at: idx)
        detachReference(pinID)
        removed.workspace.invalidate()
        companionAgentRuntime.invalidateSource(pinID)
        companionAgentRuntime.removeConversation(for: pinID)
        studioDrawerState.reconcileSources(studioSources.map(\.id))
        removed.listenCoordinator?.closeSession()
        listenHubStore.remove(pinID: pinID)
        if listenHubStore.entries.isEmpty {
            listenHubDrawer?.orderOut(nil)
            listenHubStore.isDrawerVisible = false
        }
        watchHubStore.removeEntry(pinID: pinID)
        if watchHubStore.entries.isEmpty {
            watchDrawer?.orderOut(nil)
            watchHubStore.isDrawerVisible = false
        } else {
            syncWatchUnreadBadgesToPanels()
        }
        removed.watchRuntime?.stop()
        replayPanelController.closeIfShowing(pinID: pinID)
        removed.replayRecorder?.setEnabled(false)
        syncReplayRecorders()
        removed.controller.onWatchFrame = nil
        removed.controller.onReplayFrame = nil
        removed.controller.onAudioSample = nil
        removed.controller.onMicrophoneSample = nil
        removed.controller.stop()
        removed.panel.canvasView.clearRenderedFrame()
        removed.panel.close()
        syncGlobalPinScrollMonitor()
        edgeDockQueue.remove(pinID)
        watchAlertToastController.dismissForPin(pinID)
        snapStore.removePinStorage(for: pinID)
        refreshSpatialHUDs()
        recordCoOccurrenceIfChanged()
        refreshWatchListenKeepAwake()
        syncSavedPinsSnapshot()
    }

    public func setKeepRendering(_ enabled: Bool, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.panel.setKeepRendering(enabled)
        session.record.keepRendering = enabled
        syncSavedPinsSnapshot()
    }

    public func locateSource(for pinID: UUID, hangFloatingPin: Bool = false, eventID: UUID? = nil, acknowledge: Bool = true) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.panel.setMoreMenuOpen(false)
        let spec = session.controller.currentSpec()
        if let run = bots.current(pinID, event: eventID) {
            // Bind to the event the user saw, not a newer one that arrives during activation.
            let receipt: ObservationEvent?
            if let eventID {
                guard let alert = run.artifact.alertForVisit(pin: pinID, event: eventID) else { return }
                receipt = acknowledge ? alert : nil
            } else if acknowledge {
                receipt = run.artifact.alertForVisit(pin: pinID, event: bots.eventID) ?? run.artifact.alertForVisit(pin: pinID)
            } else { receipt = nil }
            Task { @MainActor in
                let snapshot = try? await WindowDiscovery.fetchShareableTargets(onScreenOnly: false)
                guard bots.runs.contains(where: { $0 === run }), run.canOpen(session), let match = snapshot?.windows.first(where: {
                    $0.windowID == run.targets[pinID] && $0.bundleID == run.bundle && $0.processID == session.controller.currentTargetPID()
                }) else {
                    bots.open(run.id, event: receipt?.id); bots.message = "原窗口已不可用，已保留提醒。"; return
                }
                WindowDiscovery.activateSourceWindow(pid: match.processID, windowID: match.windowID, frame: match.frame)
                if hangFloatingPin, session.panel.isVisible { hangPinOnClothesline(pinID, animatedFromDrag: true) }
                guard let receipt else { return }
                for _ in 0..<12 {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard bots.runs.contains(where: { $0 === run }), run.canOpen(session), run.targets[pinID] == match.windowID,
                          run.artifact.alertForVisit(pin: pinID, event: receipt.id) != nil else { return }
                    if WindowDiscovery.isFocused(match) {
                        acknowledgeUnreadAlerts(forBundleID: run.bundle, pinID: pinID); return
                    }
                }
                bots.quick.show("未确认切回原窗，提醒已保留。")
            }
            return
        }
        guard eventID == nil else { return }
        Task { @MainActor in
            let snapshot = try? await WindowDiscovery.fetchShareableTargets(onScreenOnly: false)
            guard sessions.contains(where: { $0 === session }), bots.current(pinID) == nil else { return }
            let foundSourceWindow: Bool
            if let snapshot, let match = WindowReconnectMatcher.findBestMatch(target: spec, candidates: snapshot.windows) {
                WindowDiscovery.activateSourceWindow(pid: match.processID, windowID: match.windowID, frame: match.frame)
                foundSourceWindow = true
            } else if let app = NSRunningApplication.runningApplications(withBundleIdentifier: spec.bundleID).first {
                foundSourceWindow = WindowDiscovery.activateSourceWindow(pid: app.processIdentifier, windowID: spec.windowID)
            } else {
                return
            }
            if foundSourceWindow && session.unreadAlertCount > 0 {
                acknowledgeUnreadAlerts(forBundleID: spec.bundleID, pinID: pinID)
            }
            if hangFloatingPin, foundSourceWindow, session.record.displayMode == .canvas, session.panel.isVisible {
                hangPinOnClothesline(pinID, animatedFromDrag: true)
            }
        }
    }

    private func restoreSavedPinsOnLaunch() {
        guard !persisted.savedPins.isEmpty else { return }
        // Only auto-reconnect if Screen Recording permission is already granted so cold launch stays silent
        guard permissionManager.hasScreenRecordingAccess() else { return }

        let recordsToRestore = persisted.savedPins
        Task { @MainActor in
            guard let snapshot = try? await WindowDiscovery.fetchShareableTargets(onScreenOnly: false) else {
                return
            }
            for saved in recordsToRestore {
                switch saved.source.kind {
                case .windowRegion, .spaceRegion: continue
                case .window:
                    if let matched = WindowReconnectMatcher.findBestMatch(target: saved.source, candidates: snapshot.windows) {
                        var updated = saved
                        updated.source.windowID = matched.windowID
                        updated.source.windowTitle = matched.title
                        updated.source.sourceSizePoints = matched.frame.size
                        self.createPinSession(spec: updated.source, savedRecord: updated)
                    }
                case .display, .pinnedDesktop:
                    if snapshot.displays.contains(where: { $0.displayID == saved.source.displayID }) || !snapshot.displays.isEmpty {
                        self.createPinSession(spec: saved.source, savedRecord: saved)
                    }
                }
            }
        }
    }

    // MARK: - Settings, Aliases & Persistence

    public func displayTitle(for session: PinSession) -> String {
        if let custom = alias(forBundleID: session.record.source.bundleID, title: session.record.source.windowTitle),
           !custom.isEmpty {
            return custom
        }
        return session.record.source.appName
    }

    func studioWindowTitle(for session: PinSession) -> String {
        let source = session.record.source
        let windowTitle = source.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = alias(forBundleID: source.bundleID, title: source.windowTitle)
        return [alias, windowTitle, source.appName].compactMap { $0 }.first { !$0.isEmpty } ?? "未命名窗口"
    }

    func syncLiveWindowTitle(for session: PinSession) {
        guard session.record.source.kind == .window,
              let wid = session.record.source.windowID,
              let pid = session.controller.currentTargetPID(),
              let live = WindowDiscovery.currentWindowTitle(window: wid, pid: pid),
              !live.isEmpty else { return }
        if session.record.source.windowTitle != live {
            session.record.source.windowTitle = live
            session.panel.updateWindowTitle(live)
        }
    }

    public func alias(for window: WindowIdentity) -> String? {
        alias(forBundleID: window.bundleID, title: window.title)
    }

    public func alias(forBundleID bundleID: String, title: String) -> String? {
        let fullKey = WindowIdentity.aliasKey(bundleID: bundleID, title: title)
        if let exact = persisted.customAliases[fullKey], !exact.isEmpty {
            return exact
        }
        return persisted.customAliases[bundleID]
    }

    public func saveAlias(_ alias: String, for window: WindowIdentity) {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = window.aliasLookupKey
        if trimmed.isEmpty {
            persisted.customAliases.removeValue(forKey: key)
        } else {
            persisted.customAliases[key] = trimmed
        }
        for session in sessions where session.record.source.bundleID == window.bundleID {
            let resolved = self.alias(forBundleID: session.record.source.bundleID, title: session.record.source.windowTitle)
            session.panel.updateAlias(resolved)
        }
        schedulePersist()
    }
    public func applyCaptureSettingsToActivePins() {
        for session in sessions {
            session.controller.updateOptions(
                useDisplayP3: persisted.useDisplayP3,
                dynamicFPSEnabled: persisted.dynamicFPSEnabled,
                showsCursor: persisted.showsCursorInCapture,
                keepRendering: session.record.keepRendering
            )
        }
        schedulePersist()
    }
    public func updateHotkey(_ action: HotkeyAction, keyCode: UInt32, carbonModifiers: UInt32) {
        hotkeyBindings[action] = HotkeyBinding(keyCode: keyCode, carbonModifiers: carbonModifiers, isEnabled: true)
        applyHotkeys()
        persisted.hotkeyBindings = HotkeySpec.serializeBindings(hotkeyBindings)
        schedulePersist()
    }
    public func clearHotkey(_ action: HotkeyAction) {
        var existing = hotkeyBindings[action] ?? HotkeySpec.defaultBindings[action]!
        existing.isEnabled = false
        hotkeyBindings[action] = existing
        applyHotkeys()
        persisted.hotkeyBindings = HotkeySpec.serializeBindings(hotkeyBindings)
        schedulePersist()
    }
    public func resetDefaultHotkeys() {
        hotkeyBindings = HotkeySpec.defaultBindings
        applyHotkeys()
        persisted.hotkeyBindings = HotkeySpec.serializeBindings(hotkeyBindings)
        schedulePersist()
    }
    private func applyHotkeys() {
        var activeOnly: [HotkeyAction: HotkeyBinding] = [:]
        for action in HotkeyAction.activeShortcutCases {
            if let binding = hotkeyBindings[action] {
                activeOnly[action] = binding
            }
        }
        hotkeyConflicts = hotkeyManager.applyBindings(activeOnly)
    }

    public func refreshLaunchAtLoginStatus() {
        loginItemStatus = loginItemManager.status
        launchAtLogin = loginItemManager.isEnabled
    }

    public func openLoginItemsSettings() {
        loginItemManager.openLoginItemsSettings()
    }

    public func setAutoStartRemoteHost(_ enabled: Bool) {
        persisted.autoStartRemoteHost = enabled
        store.scheduleSave(persisted)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginItemManager.setEnabled(enabled)
            refreshLaunchAtLoginStatus()
        } catch {
            refreshLaunchAtLoginStatus()
            DiagnosticLogger.app.warning("Launch at login update failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func requestScreenRecordingPermission() -> Bool {
        permissionManager.requestScreenRecordingAccess()
    }

    public func hasScreenRecordingPermission() -> Bool {
        permissionManager.hasScreenRecordingAccess()
    }

    public func openScreenRecordingSettings() {
        permissionManager.openScreenRecordingPreferences()
    }

    public func hasAccessibilityPermission() -> Bool {
        permissionManager.hasAccessibilityAccess()
    }

    @discardableResult
    public func requestAccessibilityPermission() -> Bool {
        permissionManager.requestAccessibilityAccess()
    }

    public func openAccessibilitySettings() {
        permissionManager.openAccessibilityPreferences()
    }

    public func passthroughPermissionStatus() -> PassthroughPermissionStatus {
        permissionManager.passthroughPermissionStatus()
    }

    public func hasEventPassthroughPermission() -> Bool {
        permissionManager.hasEventPassthroughAccess()
    }

    @discardableResult
    public func requestEventPassthroughPermission() -> Bool {
        let granted = permissionManager.requestEventPassthroughAccess()
        if !granted && !isSmokeTestLaunch {
            presentPermissionGuide(for: .accessibility)
        }
        return granted
    }

    public func showStartupCorePermissionGuideIfNeeded(force: Bool = false) {
        if !force {
            let screenOK = permissionManager.hasScreenRecordingAccess()
            // Mobile input requires Accessibility even if local event posting is available.
            let axOK = permissionManager.passthroughPermissionStatus().isFullyVerified
            guard !screenOK || !axOK else { return }
        }
        presentPermissionGuide(for: .startupCore)
    }

    public func runPendingStartupPermissionCheckAfterHomeEntered() {
        guard canUseMainFeatures, launchUpdate == nil, hasPlayedLaunchIntro,
              hasPendingStartupPermissionCheck else { return }
        hasPendingStartupPermissionCheck = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !self.isSmokeTestLaunch, self.canUseMainFeatures else { return }
            self.showStartupCorePermissionGuideIfNeeded()
        }
    }

    public func presentPermissionGuide(
        for scenario: PermissionGuideScenario,
        onContinue: (() -> Void)? = nil
    ) {
        if homeWindowController.isOpen {
            permissionGuideContinueAction = onContinue
            activePermissionGuideScenario = scenario
        } else {
            permissionGuideWindow.show(
                scenario: scenario,
                permissionManager: permissionManager,
                onContinue: {
                    onContinue?()
                },
                onClose: {}
            )
        }
    }

    public func dismissPermissionGuide() {
        activePermissionGuideScenario = nil
        permissionGuideContinueAction = nil
    }

    public func completePermissionGuideAndContinue() {
        let action = permissionGuideContinueAction
        activePermissionGuideScenario = nil
        permissionGuideContinueAction = nil
        action?()
    }

    public func revealCurrentAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    public func relaunchApplication() {
        _ = try? store.flushNow()
        let appPath = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.35; open -n \"$1\"", "_", appPath]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        NSApp?.terminate(nil)
    }

    // MARK: - Module 4: Smart Listen & Unified Tabbed Studio

    private func ensureStudioDrawer() -> StudioDrawerPanel {
        if let existing = studioDrawer {
            return existing
        }
        studioDrawerState.dockAnchor = persisted.studioCapsuleDockAnchor
        let created = StudioDrawerPanel(
            appState: self,
            state: studioDrawerState,
            stealthEnabled: isStealthEnabled
        )
        created.onDockAnchorChanged = { [weak self] anchor in
            guard let self else { return }
            self.persisted.studioCapsuleDockAnchor = anchor
            self.schedulePersist()
        }
        studioDrawer = created
        return created
    }

    public func showStudioCapsuleCollapsed(for pinID: UUID? = nil) {
        guard !isSmokeTestLaunch else { return }
        let shouldAnchor = !studioDrawerState.isVisible
        let resolvedID = pinID ?? studioDrawerState.activePinID ?? sessions.first?.id
        studioDrawerState.activePinID = resolvedID
        studioDrawerState.isVisible = true
        if shouldAnchor {
            studioDrawerState.dockAnchor = persisted.studioCapsuleDockAnchor
        }
        let drawer = ensureStudioDrawer()
        drawer.setMinimized(true)
        drawer.setStealthEnabled(isStealthEnabled)
        drawer.relayoutCollapsedFrame(animated: false)
        drawer.syncAlertsAndLayout()
        drawer.orderFrontRegardless()
    }

    public func ensureCapsuleVisibleForAlert() {
        guard !isSmokeTestLaunch else { return }
        if !studioDrawerState.isVisible || studioDrawer == nil {
            showStudioCapsuleCollapsed()
        } else {
            studioDrawer?.orderFrontRegardless()
        }
    }

    public func toggleCapsuleVisibility() {
        if studioDrawerState.isVisible {
            studioDrawer?.close()
        } else {
            showStudioCapsuleCollapsed()
        }
    }

    public var activeListenCoordinator: ListenSessionCoordinator? {
        if let standalone = standaloneListenCoordinator, standalone.isListening || standalone.isStarting {
            return standalone
        }
        return standaloneListenCoordinator
    }

    public var isListenActive: Bool {
        standaloneListenCoordinator?.isListening == true || standaloneListenCoordinator?.isStarting == true
    }

    public var isLiveQAActive: Bool {
        isListenActive && standaloneListenCoordinator?.activeMode.id == "interview"
    }

    public var isMeetingSummaryActive: Bool {
        isListenActive && standaloneListenCoordinator?.activeMode.id != "interview"
    }

    public func toggleDualLineListen(modeID: String) {
        if let coordinator = standaloneListenCoordinator,
           coordinator.isListening,
           coordinator.activeMode.id == modeID {
            if let drawer = listenHubDrawer, drawer.isVisible, !drawer.isMinimized {
                drawer.setMinimized(true)
            } else {
                openActiveListenDrawer()
            }
            return
        }
        startDualLineListen(modeID: modeID)
    }

    public func openActiveListenDrawer() {
        guard let coordinator = standaloneListenCoordinator else { return }
        let drawer = ensureListenHubDrawer(fallbackCoordinator: coordinator, placement: .topCenter)
        drawer.setStealthEnabled(persisted.listenConfig.stealthShareHidden || isStealthEnabled)
        if drawer.isMinimized {
            drawer.setMinimized(false)
        }
        drawer.orderFrontRegardless()
        listenHubStore.isDrawerVisible = true
        syncListenPanelBadges()
    }

    public func appendListenHighlightAnchor() {
        guard let coordinator = standaloneListenCoordinator else { return }
        let stamp = coordinator.elapsedClockText
        let latestLine = coordinator.entries.last?.text ?? coordinator.displayedWindowPartial?.text ?? ""
        let excerpt = latestLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = excerpt.isEmpty
            ? "[\(stamp)] ★ 重点标记"
            : "[\(stamp)] ★ \(String(excerpt.prefix(80)))"
        if coordinator.userNotepadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            coordinator.userNotepadText = entry
        } else {
            coordinator.userNotepadText += "\n" + entry
        }
        studioDrawer?.relayoutCollapsedFrame(animated: false)
    }

    public func stopAndSummarizeActiveListen() {
        guard let coordinator = standaloneListenCoordinator else { return }
        openActiveListenDrawer()
        coordinator.stopAndSummarize()
        studioDrawer?.relayoutCollapsedFrame(animated: true)
    }

    public func triggerActiveLiveQAAction(_ action: ListenQuickActionKind) {
        guard let coordinator = standaloneListenCoordinator else {
            startDualLineListen(modeID: "interview")
            return
        }
        openActiveListenDrawer()
        coordinator.triggerQuickAction(action)
    }

    public func openStudioChatTab(for pinID: UUID) {
        if bots.openPending(for: pinID) { return }
        if let pin = sessions.first(where: { $0.id == pinID }) { bots.present(pin) }
        else { bots.showReminders() }
    }

    public func openListenDrawer(for pinID: UUID) { openStudioChatTab(for: pinID) }
    public func toggleListenDrawer(for pinID: UUID) { openStudioChatTab(for: pinID) }

    public func closeListenDrawer(for pinID: UUID) {
        studioDrawer?.setMinimized(true)
        listenHubDrawer?.orderOut(nil)
        listenHubStore.isDrawerVisible = false
        syncListenPanelBadges()
    }

    public func refreshListenStealth() {
        setStealthEnabled(persisted.listenConfig.stealthShareHidden)
    }

    public func toggleStandaloneListenHUD() {
        toggleDualLineListen(modeID: "meeting")
    }

    public func closeStandaloneListenDrawer() {
        studioDrawer?.setMinimized(true)
        listenHubDrawer?.orderOut(nil)
        listenHubStore.isDrawerVisible = false
        syncListenPanelBadges()
    }

    @discardableResult
    public func ensureListenEntryFromRemote(for pinID: UUID) -> ListenSessionCoordinator? {
        if let entry = listenHubStore.entry(for: pinID) {
            return entry.coordinator
        }
        guard let session = sessions.first(where: { $0.id == pinID }),
              let coordinator = ensureListenCoordinator(for: session)
        else { return nil }
        listenHubStore.upsert(
            pinID: session.id,
            isStandalone: false,
            appName: session.record.source.appName,
            title: displayTitle(for: session),
            coordinator: coordinator
        )
        listenHubStore.select(pinID: session.id)
        syncListenPanelBadges()
        return coordinator
    }

    func endWorkspace(_ id: UUID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if session.record.watchConfig.hasAnyActiveRule { setWatchEnabled(false, for: id) }
        session.listenCoordinator?.endWorkspaceSession()
    }

    // The general picker groups windows by app; a bot needs the exact window the user chose.
    func followFrontWindow() {
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task { @MainActor in
            if let pid, pid != ProcessInfo.processInfo.processIdentifier, permissionManager.hasScreenRecordingAccess(),
               let snapshot = try? await WindowDiscovery.fetchSelectableTargets() {
                let matches = snapshot.windows.filter { $0.isOnScreen && $0.processID == pid }
                if matches.count == 1, let window = matches.first {
                    pinWindow(window, observationOnly: true)
                    if let pin = sessions.first(where: { $0.record.source.windowID == window.id }) {
                        bots.present(pin); return
                    }
                }
            }
            chooseBotWindow { pin in self.bots.present(pin) }
        }
    }

    func chooseBotWindow(_ selected: @escaping @MainActor (PinSession) -> Void) {
        guard canUseMainFeatures else { return }
        guard permissionManager.hasScreenRecordingAccess() else {
            presentPermissionGuide(for: .pin) { [weak self] in self?.chooseBotWindow(selected) }
            return
        }
        systemWindowPicker.presentSingleWindowPicker(onSelected: { [weak self] selection in
            guard let self else { return }
            self.pinWindow(selection.window, initialFilter: selection.filter.filter, observationOnly: true)
            if let pin = self.sessions.first(where: { $0.record.source.windowID == selection.window.windowID }) { selected(pin) }
        }, onFailed: { [weak self] error in self?.bots.message = error })
    }

    public func toggleListenFromRemote(pinID: UUID?, enabled: Bool? = nil) {
        if let pinID {
            guard let session = sessions.first(where: { $0.id == pinID }),
                  let coordinator = ensureListenEntryFromRemote(for: pinID) else { return }
            let active = coordinator.isListening || coordinator.isStarting
            guard (enabled ?? !active) != active else { return }
            if active { coordinator.stopListening() }
            else if session.record.source.windowID == nil {
                session.workspace.status = "请先选择有声音的应用窗口"
            } else {
                coordinator.micEnabled = false
                coordinator.toggleListening()
            }
            syncListenPanelBadges()
            return
        }
        if let active = listenHubStore.activeEntry {
            active.coordinator.toggleListening()
            syncListenPanelBadges()
            return
        }
        guard let store = knowledgeStore ?? (try? LocalKnowledgeFTSStore(inMemory: true)) else { return }
        let coordinator: ListenSessionCoordinator
        if let existing = standaloneListenCoordinator {
            coordinator = existing
        } else {
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            let created = makeConfiguredListenCoordinator(
                pinID: standaloneListenPinID,
                isStandalone: true,
                windowTitle: "独立会议 · \(df.string(from: Date()))",
                appName: "独立听会",
                bundleID: "",
                captureController: nil,
                store: store
            )
            if let meetingPreset = ListenModePreset.builtInPresets.first(where: { $0.id == "meeting" }) {
                created.selectMode(meetingPreset)
            }
            standaloneListenCoordinator = created
            coordinator = created
        }
        listenHubStore.upsert(
            pinID: coordinator.pinID,
            isStandalone: true,
            appName: "独立听会",
            title: coordinator.windowTitle,
            coordinator: coordinator
        )
        listenHubStore.select(pinID: coordinator.pinID)
        coordinator.toggleListening()
        syncListenPanelBadges()
    }

    public func ensurePinnedSession(for window: WindowIdentity, targetMode: NewPinTarget? = nil) -> PinSession? {
        if let existing = sessions.first(where: {
            $0.record.source.windowID == window.windowID ||
            (!window.bundleID.isEmpty &&
             $0.record.source.bundleID == window.bundleID &&
             $0.record.source.windowTitle == window.title)
        }) {
            return existing
        }
        pinWindow(window, targetMode: targetMode)
        return sessions.last
    }

    public func recentMeetingSessions(limit: Int = 20) -> [MeetingSessionRecord] {
        (try? knowledgeStore?.listMeetingSessions(limit: limit)) ?? []
    }

    private func ensureListenCoordinator(for session: PinSession) -> ListenSessionCoordinator? {
        if let existing = session.listenCoordinator {
            return existing
        }
        guard let store = knowledgeStore ?? (try? LocalKnowledgeFTSStore(inMemory: true)) else {
            return nil
        }
        let created = makeConfiguredListenCoordinator(
            pinID: session.id,
            isStandalone: false,
            windowTitle: session.record.source.windowTitle,
            appName: session.record.source.appName,
            bundleID: session.record.source.bundleID,
            captureController: session.controller,
            store: store
        )
        created.screenEnabled = session.record.watchConfig.aiVision.isEnabled
        session.listenCoordinator = created
        return created
    }

    func makeConfiguredListenCoordinator(
        pinID: UUID,
        isStandalone: Bool,
        windowTitle: String,
        appName: String,
        bundleID: String,
        captureController: CaptureStreamController?,
        store: LocalKnowledgeFTSStore
    ) -> ListenSessionCoordinator {
        let created = ListenSessionCoordinator(
            pinID: pinID,
            isStandalone: isStandalone,
            windowTitle: windowTitle,
            appName: appName,
            bundleID: bundleID,
            captureController: captureController,
            ocrService: ocrService,
            knowledgeStore: store,
            reasoningRouter: reasoningRouter,
            keychainStore: keychainStore,
            permissionManager: permissionManager,
            webhookDispatcher: webhookDispatcher,
            configProvider: { [weak self] in
                self?.persisted.listenConfig ?? ListenSettingsConfig()
            },
            webhookConfigProvider: { [weak self] in
                self?.persisted.webhookConfig ?? WebhookConfig()
            },
            updateListenConfig: { [weak self] mutate in
                guard let self else { return }
                mutate(&self.persisted.listenConfig)
                self.schedulePersist()
            }
        )
        created.canBeginListening = { [weak self] in
            guard let self else { return false }
            return self.bots.current(pinID) == nil && !self.bots.runs.contains {
                $0.id != pinID && $0.bundle == bundleID && $0.profile.audio && !$0.paused
            }
        }
        created.setSilenceAutoStopMinutesProvider { [weak self] in
            self?.persisted.autoStopMeetingAfterSilenceMinutes ?? 15
        }
        created.onAICallCompleted = { [weak self] in
            guard let self else { return }
            self.persisted.localAICallCount += 1
            self.schedulePersist()
        }
        created.cloudManagedAIConfigProvider = { [weak self] in
            guard let self,
                  self.cloudAccount.isFeatureEnabled,
                  self.cloudAccount.isAuthenticated
            else { return nil }
            let token = self.cloudAccount.currentAccessTokenSnapshot()
            guard !token.isEmpty else { return nil }
            return (baseURL: self.cloudAccount.managedAIBaseURL, apiKey: token)
        }
        created.onTeleprompterEvent = { [weak self] event in
            self?.companionController?.pushLiveQATeleprompter(event)
        }
        created.onUtterance = { [weak self] entry in
            guard let self, let session = self.sessions.first(where: { $0.id == pinID }) else { return }
            self.receiveSpeech(entry, in: session)
        }
        created.onSummary = { [weak self] summary in
            guard let self, let session = self.sessions.first(where: { $0.id == pinID }) else { return }
            session.workspace.notes = summary
            session.workspace.status = "已整理 · 可追问本轮记录"
            self.companionController?.pushPinsUpdate(force: true)
        }
        created.onListeningStateChanged = { [weak self, weak created] listening in
            guard let self, let created else { return }
            if let session = self.sessions.first(where: { $0.id == pinID }) {
                self.syncWorkspace(session)
                self.companionController?.pushPinsUpdate(force: true)
            }
            if !listening {
                let parts = created.elapsedClockText.split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 {
                    self.persisted.localTranscribedSeconds = max(
                        self.persisted.localTranscribedSeconds,
                        parts[0] * 60 + parts[1]
                    )
                    self.schedulePersist()
                }
            }
            self.refreshWatchListenKeepAwake()
            self.syncListenPanelBadges()
            self.meetingDetector.evaluateNow()
        }
        created.onStealthChanged = { [weak self] in
            self?.refreshListenStealth()
        }
        if !isStandalone {
            let route = SceneSkillRegistry.route(
                bundleID: bundleID,
                appName: appName,
                windowTitle: windowTitle
            )
            let autoMode = persisted.listenConfig.resolvedMode(id: route.listenSkillId)
            created.selectMode(autoMode)
        }
        return created
    }

    private func ensureListenHubDrawer(
        fallbackCoordinator: ListenSessionCoordinator,
        placement: ListenDrawerPlacement
    ) -> ListenDrawerPanel {
        if let existing = listenHubDrawer {
            return existing
        }
        let created = ListenDrawerPanel(
            hubStore: listenHubStore,
            fallbackCoordinator: fallbackCoordinator,
            placement: placement,
            stealthEnabled: isStealthEnabled,
            onOpenHub: { [weak self] section in
                guard let self else { return }
                let targetPin = self.listenHubStore.activePinID
                self.showListenHub(for: targetPin, initialSection: section)
            },
            onOpenSettings: { [weak self] in
                self?.openSettings(initialSection: .aiModel)
            },
            onOpenPermissionSettings: { [weak self] kind in
                if kind == "mic" {
                    self?.openMicrophoneSettings()
                } else {
                    self?.openSpeechRecognitionSettings()
                }
            }
        )
        created.onCloseRequested = { [weak self] in
            self?.closeStandaloneListenDrawer()
        }
        created.onSwitchToWatch = { [weak self] pinID in
            self?.listenHubDrawer?.orderOut(nil)
            self?.listenHubStore.isDrawerVisible = false
            self?.syncListenPanelBadges()
            self?.openWatchDrawer(for: pinID)
        }
        listenHubDrawer = created
        return created
    }

    public func syncListenPanelBadges() {
        for session in sessions {
            let active = session.listenCoordinator?.isListening == true || session.listenCoordinator?.isStarting == true
            session.panel.setListenActive(active)
        }
    }

    public func openSettings(initialSection: SettingsSection) {
        openMainHome(section: .settings, settingsSection: initialSection)
    }

    public func resolveListenHubCoordinator(for pinID: UUID? = nil) -> ListenSessionCoordinator? {
        let lookupID = pinID ?? preferredListenHubPinID
        if let lookupID, let entry = listenHubStore.entry(for: lookupID) {
            return entry.coordinator
        }
        if let lookupID,
           let session = sessions.first(where: { $0.id == lookupID }),
           let coord = session.listenCoordinator {
            return coord
        }
        if let activeEntry = listenHubStore.activeEntry {
            return activeEntry.coordinator
        }
        if let standalone = standaloneListenCoordinator {
            return standalone
        }
        if let anyExisting = sessions.compactMap(\.listenCoordinator).first {
            return anyExisting
        }
        if let fallbackListenHubCoordinator {
            return fallbackListenHubCoordinator
        }
        guard let store = knowledgeStore else { return nil }
        let created = ListenSessionCoordinator(
            pinID: UUID(),
            windowTitle: "通用资料与历史",
            appName: "Tally",
            bundleID: Bundle.main.bundleIdentifier ?? "app.tally.desktop",
            captureController: nil,
            ocrService: ocrService,
            knowledgeStore: store,
            reasoningRouter: reasoningRouter,
            keychainStore: keychainStore,
            permissionManager: permissionManager,
            webhookDispatcher: webhookDispatcher,
            configProvider: { [weak self] in
                self?.persisted.listenConfig ?? ListenSettingsConfig()
            },
            webhookConfigProvider: { [weak self] in
                self?.persisted.webhookConfig ?? WebhookConfig()
            },
            updateListenConfig: { [weak self] mutate in
                guard let self else { return }
                mutate(&self.persisted.listenConfig)
                self.schedulePersist()
            }
        )
        fallbackListenHubCoordinator = created
        return created
    }

    public func showListenHub(for pinID: UUID? = nil, initialSection: ListenHubSection = .briefAndDictionary) {
        if let pinID {
            preferredListenHubPinID = pinID
        }
        openMainHome(
            section: .extensions,
            listenHubSection: initialSection
        )
    }

    public func testListenConnection() async -> (ok: Bool, message: String) {
        persistNow()
        let (cfg, key) = effectiveOpenAIConfigAndKey()
        return await reasoningRouter.testConnection(config: cfg, apiKey: key)
    }

    public func effectiveOpenAIConfigAndKey() -> (ListenSettingsConfig, String) {
        var cfg = persisted.listenConfig
        if cfg.preferredProvider == .openAICompatible,
           cfg.useTallyCloudManagedAI,
           cloudAccount.isFeatureEnabled,
           cloudAccount.isAuthenticated {
            let token = cloudAccount.currentAccessTokenSnapshot()
            if !token.isEmpty {
                cfg.openAIBaseURL = cloudAccount.managedAIBaseURL
                return (cfg, token)
            }
        }
        return (cfg, resolvedOpenAIAPIKey(presetID: cfg.aiProviderPresetID))
    }

    private func wireCloudAccountLifecycle() {
        cloudAccount.deviceRegistrationProvider = { [weak self] in
            let controller = self?.companionController
            let hostName = Host.current().localizedName ?? "Tally Mac"
            let deviceID = controller?.currentHostDeviceID ?? "mac-\(hostName)"
            let endpointID = controller?.currentHostEndpointID ?? ""
            let deviceCode = controller?.openuuDeviceCode ?? ""
            let lanIP = controller?.availableAddresses.first?.ip ?? ""
            return CloudDeviceRegistration(
                deviceID: deviceID,
                endpointID: endpointID,
                deviceCode: deviceCode,
                deviceName: hostName,
                platform: "macos",
                deviceRole: "host",
                appVersion: AppUpdateChecker.currentVersion,
                lanHint: lanIP,
                tailscaleIP: controller?.tailscaleAddress ?? ""
            )
        }
        cloudAccount.onCloudAuthContextUpdated = { [weak self] cloudURL, token in
            guard let self else { return }
            self.companionController?.applyCloudAuthContext(cloudURL: cloudURL, accessToken: token)
            if self.cloudAccount.isAuthenticated {
                self.agentHooks.rescanIfNeeded()
                self.showStudioCapsuleCollapsed()
            }
        }
        cloudAccount.onRelayTokenUpdated = { [weak self] token in
            guard let self else { return }
            self.companionController?.applyCloudRelayAuth(token)
        }
        if cloudAccount.isAuthenticated {
            companionController?.applyCloudAuthContext(
                cloudURL: cloudAccount.config.cloudURL,
                accessToken: cloudAccount.currentAccessTokenSnapshot()
            )
        }
        agentHooks.onSessionsChanged = { [weak self] in
            self?.companionController?.pushAgentHooksFeed()
        }
        cloudAccount.startBackgroundLifecycle()
    }

    public func startDualLineListen(modeID: String, titleOverride: String? = nil) {
        guard let store = knowledgeStore ?? (try? LocalKnowledgeFTSStore(inMemory: true)) else { return }
        let coordinator: ListenSessionCoordinator
        if let existing = standaloneListenCoordinator {
            coordinator = existing
        } else {
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            let label = modeID == "interview" ? "实时解答" : "会议总结"
            let created = makeConfiguredListenCoordinator(
                pinID: standaloneListenPinID,
                isStandalone: true,
                windowTitle: titleOverride ?? "\(label) · \(df.string(from: Date()))",
                appName: label,
                bundleID: "",
                captureController: nil,
                store: store
            )
            standaloneListenCoordinator = created
            coordinator = created
        }
        let targetPreset = persisted.listenConfig.resolvedMode(id: modeID)
        coordinator.selectMode(targetPreset)
        if modeID == "interview" && persisted.listenConfig.stealthShareHidden && !isStealthEnabled {
            setStealthEnabled(true)
        }
        if let titleOverride, !titleOverride.isEmpty {
            coordinator.windowTitle = titleOverride
        }
        meetingDetector.dismissCurrentSuggestion()
        listenHubStore.upsert(
            pinID: coordinator.pinID,
            isStandalone: true,
            appName: targetPreset.name,
            title: coordinator.windowTitle,
            coordinator: coordinator
        )
        listenHubStore.select(pinID: coordinator.pinID)
        showStudioCapsuleCollapsed()
        let drawer = ensureListenHubDrawer(fallbackCoordinator: coordinator, placement: .topCenter)
        drawer.setStealthEnabled(persisted.listenConfig.stealthShareHidden || isStealthEnabled)
        if modeID == "interview" {
            if drawer.isMinimized { drawer.setMinimized(false) }
            drawer.orderFrontRegardless()
            listenHubStore.isDrawerVisible = true
        } else {
            // Meeting summary starts quietly inside the top Capsule; user can expand transcript anytime.
            drawer.orderOut(nil)
            listenHubStore.isDrawerVisible = false
        }
        if !coordinator.isListening && !coordinator.isStarting {
            coordinator.toggleListening()
        }
        syncListenPanelBadges()
        studioDrawer?.relayoutCollapsedFrame(animated: true)
    }

    public func isAppleIntelligenceReady() -> Bool {
        reasoningRouter.isAppleIntelligenceAvailable()
    }

    public func hasMicrophonePermission() -> Bool {
        permissionManager.hasMicrophoneAccess()
    }

    public func requestMicrophonePermission() async -> Bool {
        await permissionManager.requestMicrophoneAccess()
    }

    public func openMicrophoneSettings() {
        permissionManager.openMicrophonePreferences()
    }

    public func hasSpeechRecognitionPermission() -> Bool {
        permissionManager.hasSpeechRecognitionAccess()
    }

    public func requestSpeechRecognitionPermission() async -> Bool {
        await permissionManager.requestSpeechRecognitionAccess()
    }

    public func openSpeechRecognitionSettings() {
        permissionManager.openSpeechRecognitionPreferences()
    }

    public func exportDiagnosticLog() -> String {
        do {
            let summary = companionController?.linkDiagnosticsCoordinator.latestReport.map { report in
                "diagnosis ok=\(report.ok) rtt=\(report.rtt_avg_ms)ms jitter=\(report.jitter_ms)ms " +
                    "loss=\(report.loss_percent)% downlink=\(report.downlink_mbps)Mbps"
            }
            let url = try DiagnosticLogger.exportRedactedLog(networkSummary: summary)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return "已导出到 \(url.lastPathComponent)"
        } catch {
            return "导出失败：\(error.localizedDescription)"
        }
    }

    public func resolvedOpenAIAPIKey(presetID: String? = nil) -> String {
        let fromConfig = persisted.listenConfig.resolvedOpenAIAPIKey(for: presetID)
        if !fromConfig.isEmpty {
            return fromConfig
        }
        let targetPreset = presetID ?? persisted.listenConfig.aiProviderPresetID
        return keychainStore.readActiveOpenAISecret(presetID: targetPreset)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func schedulePersist() {
        store.scheduleSave(persisted)
    }

    public func scheduleQuickPersist() {
        store.scheduleSave(persisted)
        quickPersistTask?.cancel()
        quickPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    public func persistNow() {
        quickPersistTask?.cancel()
        quickPersistTask = nil
        store.scheduleSave(persisted)
        _ = try? store.flushNow()
    }

    private func syncSavedPinsSnapshot() {
        let legacyRegions = persisted.savedPins.filter { $0.source.kind == .windowRegion || $0.source.kind == .spaceRegion }
        persisted.savedPins = sessions.filter { !bots.temporary.contains($0.id) }.map(\.record) + legacyRegions
        schedulePersist()
    }

    // MARK: - Module 2: Watch Sentinel Hub, Edge Dock Triage, Notch HUD

    public func openWatchDrawer(for pinID: UUID) { openStudioChatTab(for: pinID) }

    public func toggleWatchDrawer(for pinID: UUID) { openStudioChatTab(for: pinID) }

    public func setWatchEnabled(_ enabled: Bool, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        var next = session.record.watchConfig
        if enabled {
            if let saved = session.workspace.pausedRules { next = saved; session.workspace.pausedRules = nil }
            if !next.hasAnyActiveRule {
                next.enableLocalDefaults()
            }
        } else {
            if next.hasAnyActiveRule { session.workspace.pausedRules = next }
            next.awaitingConfirmationEnabled = false
            next.errorAnomalyEnabled = false
            next.idleCompletionEnabled = false
            next.numericOrKeywordEnabled = false
            next.aiVision.isEnabled = false
        }
        updateWatchConfig(next, for: pinID)
    }

    public func stopAllWatchingFromStudio() {
        bots.pauseAll("已暂停全部助手")
        for session in sessions {
            var next = session.record.watchConfig
            next.awaitingConfirmationEnabled = false
            next.errorAnomalyEnabled = false
            next.idleCompletionEnabled = false
            next.numericOrKeywordEnabled = false
            next.aiVision.isEnabled = false
            updateWatchConfig(next, for: session.id)
        }
    }

    public func triggerAllWatchAIAnalysis() {
        let targetIDs = sessions.filter(\.record.watchConfig.hasAnyActiveRule).map(\.id)
        for id in (targetIDs.isEmpty ? sessions.map(\.id) : targetIDs) {
            triggerManualAIWatchAnalysis(for: id)
        }
    }

    public func markAllWatchReadFromStudio() {
        watchHubStore.markRead(scope: .all)
        for session in sessions {
            session.unreadAlertCount = 0
        }
        syncWatchUnreadBadgesToPanels()
        refreshSpatialHUDs()
    }

    public func expandWatchToUrgentUnread() {
        if let urgent = watchHubStore.entries.first(where: { $0.unreadCount > 0 }) {
            openStudioChatTab(for: urgent.pinID)
        }
    }

    private func ensureWatchDrawer() -> WatchDrawerPanel {
        if let existing = watchDrawer {
            return existing
        }
        let drawer = WatchDrawerPanel(store: watchHubStore, stealthEnabled: isStealthEnabled)
        drawer.onHideRequested = { [weak self] in
            guard let self else { return }
            self.watchDrawer?.orderOut(nil)
            self.watchHubStore.isDrawerVisible = false
            self.syncWatchUnreadBadgesToPanels()
        }
        drawer.onSelectScope = { [weak self] _ in
            guard let self else { return }
            for session in self.sessions {
                session.unreadAlertCount = self.watchHubStore.entries.first(where: { $0.pinID == session.id })?.unreadCount ?? 0
            }
            self.syncWatchUnreadBadgesToPanels()
            self.refreshSpatialHUDs()
        }
        drawer.onToggleWatchForPin = { [weak self] pinID, enabled in
            self?.setWatchEnabled(enabled, for: pinID)
        }
        drawer.onStopAllWatching = { [weak self] in
            guard let self else { return }
            for session in self.sessions {
                var next = session.record.watchConfig
                next.awaitingConfirmationEnabled = false
                next.errorAnomalyEnabled = false
                next.idleCompletionEnabled = false
                next.numericOrKeywordEnabled = false
                next.aiVision.isEnabled = false
                self.updateWatchConfig(next, for: session.id)
            }
        }
        drawer.onUpdateWatchConfig = { [weak self] pinID, cfg, saveAsAppDefault in
            guard let self, let session = self.sessions.first(where: { $0.id == pinID }) else { return }
            self.updateWatchConfig(cfg, for: pinID)
            if saveAsAppDefault {
                self.saveDefaultWatchStrategy(cfg, forSpec: session.record.source)
            }
        }
        drawer.onTriggerManualAIAnalysis = { [weak self] pinID in
            self?.triggerManualAIWatchAnalysis(for: pinID)
        }
        drawer.onTriggerAllAIAnalysis = { [weak self] in
            guard let self else { return }
            let targetIDs = self.sessions.filter(\.record.watchConfig.hasAnyActiveRule).map(\.id)
            for id in (targetIDs.isEmpty ? self.sessions.map(\.id) : targetIDs) {
                self.triggerManualAIWatchAnalysis(for: id)
            }
        }
        drawer.onAskWatchAgent = { [weak self] pinID, question, setAsGoal in
            self?.askWatchAgent(for: pinID, question: question, setAsPersistentGoal: setAsGoal)
        }
        drawer.onSwitchToListen = { [weak self] pinID in
            self?.openListenDrawer(for: pinID)
        }
        drawer.onCaptureFrameSnippet = { [weak self] pinID in
            self?.captureWatchFrameSnippet(for: pinID)
        }
        drawer.onLocateSource = { [weak self] pinID in
            self?.locateSource(for: pinID)
        }
        drawer.onDockPin = { [weak self] pinID in
            self?.dockPin(pinID)
        }
        drawer.onDockAllPins = { [weak self] in
            self?.toggleDockAllPins()
        }
        drawer.onMarkAllRead = { [weak self] in
            guard let self else { return }
            self.watchHubStore.markRead(scope: .all)
            for session in self.sessions {
                session.unreadAlertCount = 0
            }
            self.syncWatchUnreadBadgesToPanels()
            self.refreshSpatialHUDs()
        }
        watchDrawer = drawer
        return drawer
    }

    public func captureWatchFrameSnippet(for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }),
              let sendable = session.controller.snapshotLatestPixelBuffer()
        else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let text = await self.ocrService.extractText(from: sendable, visionROI: nil)
            let excerpt = WatchRuleEngine.cleanExcerpt(from: text)
            if !excerpt.isEmpty,
               let entry = self.watchHubStore.entries.first(where: { $0.pinID == pinID }) {
                entry.capturedScreenSnippets.insert(excerpt, at: 0)
                if entry.capturedScreenSnippets.count > 6 {
                    entry.capturedScreenSnippets = Array(entry.capturedScreenSnippets.prefix(6))
                }
            }
        }
    }

    public func syncWatchUnreadBadgesToPanels() {
        for session in sessions {
            let entry = watchHubStore.entries.first(where: { $0.pinID == session.id })
            let unread = entry?.unreadCount ?? session.unreadAlertCount
            let isSelected = watchHubStore.isDrawerVisible && (watchHubStore.effectiveScope == .pin(session.id) || (watchHubStore.effectiveScope == .all && sessions.count > 1))
            session.panel.updateWatchUnreadState(
                count: unread,
                severity: entry?.highestUnreadSeverity ?? session.latestAlert?.severity,
                headline: entry?.latestUnreadHeadline ?? session.latestAlert?.headline,
                keepDockVisible: session.record.watchConfig.keepDockBadgeVisibleWhenUnread,
                isDrawerSelected: isSelected
            )
        }
        watchDrawer?.syncCollapsedHeightIfNeeded()
    }

    public func savePerAppProfile(_ profile: PerAppProfileConfig) {
        let key = profile.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        var normalized = profile
        normalized.bundleID = key
        normalized.updatedAt = Date()
        persisted.perAppProfiles[key] = normalized
        for session in sessions where AppContextClassifier.normalizedAppKey(for: session.record.source) == key {
            session.panel.updatePerAppProfile(normalized)
        }
        schedulePersist()
    }

    public func removePerAppProfile(key: String) {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        persisted.perAppProfiles.removeValue(forKey: normalizedKey)
        for session in sessions where AppContextClassifier.normalizedAppKey(for: session.record.source) == normalizedKey {
            session.panel.updatePerAppProfile(nil)
        }
        schedulePersist()
    }

    public func saveDefaultWatchStrategy(_ config: WatchRuleConfig, forSpec spec: PinSourceSpec) {
        let key = AppContextClassifier.normalizedAppKey(for: spec)
        guard !key.isEmpty else { return }
        var profile = persisted.perAppProfiles[key] ?? PerAppProfileConfig(
            bundleID: key,
            appName: spec.appName
        )
        profile.defaultWatchConfig = config
        profile.updatedAt = Date()
        savePerAppProfile(profile)
    }

    public func updateWatchConfig(_ config: WatchRuleConfig, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        if config.hasAnyActiveRule, bots.current(pinID) != nil { return }
        let previous = session.record.watchConfig
        session.record.watchConfig = config
        if previous.hasAnyActiveRule && config.hasAnyActiveRule && previous.aiVision != config.aiVision {
            companionAgentRuntime.invalidateSource(pinID)
            session.workspace.invalidate()
            session.workspace.firstFrame = true
            session.workspace.lastConclusion = ""
            session.latestOCRSnippet = ""
            if config.aiVision.isEnabled { requestInitialFrame(session) }
        }
        session.panel.updateWatchConfig(config)
        let key = AppContextClassifier.normalizedAppKey(for: session.record.source)
        let profile = AppContextClassifier.resolve(spec: session.record.source, perAppProfile: persisted.perAppProfiles[key]).profile
        watchHubStore.upsertEntry(
            pinID: pinID,
            appName: session.record.source.appName,
            title: displayTitle(for: session),
            bundleID: session.record.source.bundleID,
            appProfile: profile,
            watchConfig: config,
            aiCallsThisHour: session.watchRuntime?.aiCallsInLastHour() ?? 0
        )
        syncWatchRuntime(for: pinID)
        syncWatchUnreadBadgesToPanels()
        refreshWatchListenKeepAwake()
        refreshSpatialHUDs()
        syncSavedPinsSnapshot()
    }

    public func applyWatchPacePreset(_ preset: WatchPacePreset) {
        persisted.watchPacePreset = preset
        for session in sessions {
            var cfg = session.record.watchConfig
            cfg.aiVision.minIntervalSeconds = preset.minIntervalSeconds
            cfg.aiVision.maxCallsPerHour = preset.maxCallsPerHour
            cfg.idleCompletionSeconds = preset.idleCompletionSeconds
            updateWatchConfig(cfg, for: session.id)
        }
        schedulePersist()
    }

    private var pinsToDock: [PinSession] {
        sessions.filter { !$0.record.backgroundAppWindow && $0.record.displayMode != .clothesline }
    }

    var dockAllTitle: String {
        pinsToDock.isEmpty ? clotheslineController.toggleTitle : "一键靠边"
    }

    public func toggleDockAllPins() {
        let floating = pinsToDock
        if floating.isEmpty {
            toggleClotheslineVisibility()
        } else {
            for session in floating { dockPin(session.id) }
        }
    }

    public func toggleClotheslineVisibility() {
        clotheslineController.toggleManualReveal()
    }

    public func hangPinOnClothesline(_ pinID: UUID, animatedFromDrag: Bool = false, dropScreenY: CGFloat? = nil) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        if !studioDrawerState.isVisible { showStudioCapsuleCollapsed(for: pinID) }
        edgeDockQueue.undock(pinID)
        let from = animatedFromDrag && session.panel.isVisible ? session.panel.frame : nil
        let snapshot = from != nil && !session.record.privacyMask.isEnabled ? session.controller.snapshotLatestPixelBuffer() : nil
        if let dropScreenY {
            session.record.clotheslinePositionT = clotheslineController.hangPosition(forScreenY: dropScreenY)
        }
        session.record.displayMode = .clothesline
        session.panel.setDisplayMode(.clothesline, persist: false)
        session.panel.orderOut(nil)
        syncCaptureVisibility(for: session)
        refreshSpatialHUDs()
        syncSavedPinsSnapshot()
        let target = clotheslineController.cardFrame(for: pinID)
        clotheslineController.animateTransfer(pinID: pinID, snapshot: snapshot, from: from, to: target)
    }

    public func tearOffPinFromClothesline(_ pinID: UUID, at screenPoint: CGPoint? = nil, from cardFrame: CGRect? = nil) {
        guard let session = sessions.first(where: { $0.id == pinID }),
              session.record.displayMode == .clothesline || session.record.backgroundAppWindow else { return }
        let sourceFrame = cardFrame ?? clotheslineController.cardFrame(for: pinID)
        let snapshot = session.record.privacyMask.isEnabled ? nil : session.controller.snapshotLatestPixelBuffer()
        arePinsHidden = false
        session.isIndividuallyHidden = false
        session.record.backgroundAppWindow = false
        session.record.displayMode = .canvas
        session.panel.setDisplayMode(.canvas, persist: false)
        let originalFrame = session.panel.frame
        let anchor = screenPoint ?? CGPoint(x: originalFrame.midX, y: originalFrame.midY)
        let visible = (NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? studioDrawer?.screen ?? NSScreen.main)?.visibleFrame
                ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let candidate: CGRect
        if let screenPoint {
            candidate = CGRect(x: (screenPoint.x - originalFrame.width * 0.5).rounded(),
                               y: (screenPoint.y - originalFrame.height + 24).rounded(),
                               width: originalFrame.width, height: originalFrame.height)
        } else {
            candidate = originalFrame
        }
        let clamped = GridDockManager.clampFrame(candidate, inside: visible)
        if clamped != originalFrame {
            session.panel.applyFrameProgrammatically(clamped, animated: false)
        }
        session.record.panelFrame = clamped
        if let snapshot { session.panel.canvasView.renderPixelBuffer(snapshot) }
        session.panel.alphaValue = 1
        session.panel.orderFrontRegardless()
        clotheslineController.animateTransfer(pinID: pinID, snapshot: snapshot, from: sourceFrame, to: clamped)
        syncCaptureVisibility(for: session)
        refreshSpatialHUDs()
        syncSavedPinsSnapshot()
    }

    public func dockPin(_ pinID: UUID) {
        hangPinOnClothesline(pinID, animatedFromDrag: true)
    }

    public func undockPin(_ pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.unreadAlertCount = 0
        edgeDockQueue.undock(pinID)
        session.record.displayMode = .canvas
        session.panel.setDisplayMode(.canvas, persist: false)
        if !arePinsHidden {
            session.panel.orderFrontRegardless()
        }
        syncCaptureVisibility(for: session)
        session.panel.updateAlert(
            session.latestAlert,
            snapshotCount: session.snapshotCount,
            queuedCount: edgeDockQueue.pendingAlertPinIDs.count
        )
        refreshSpatialHUDs()
        syncSavedPinsSnapshot()
    }

    public func popNextQueuedAlert() {
        let transition = edgeDockQueue.acknowledgeActiveAlert(reDockCurrent: true)
        applyTriageTransition(transition)
    }

    public func acknowledgeUnreadAlerts(forBundleID bundleID: String, pinID: UUID? = nil) {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty || pinID != nil else { return }

        var matchedPinIDs = Set<UUID>()
        if let pinID {
            matchedPinIDs.insert(pinID)
        } else {
            for session in sessions where session.record.source.bundleID.lowercased() == normalized {
                matchedPinIDs.insert(session.id)
            }
            for entry in watchHubStore.entries where entry.bundleID.lowercased() == normalized {
                matchedPinIDs.insert(entry.id)
            }
        }

        var pendingBotEventIDs = Set<UUID>()
        for run in bots.runs {
            let bundleMatch = !normalized.isEmpty && run.bundle.lowercased() == normalized
            let pinMatch = !matchedPinIDs.isDisjoint(with: run.targets.keys)
            guard bundleMatch || pinMatch else { continue }
            for item in run.artifact.pending {
                if let pinID {
                    if item.pinID == pinID || item.pinID == nil { pendingBotEventIDs.insert(item.id) }
                } else if let itemPin = item.pinID {
                    if matchedPinIDs.contains(itemPin) || bundleMatch { pendingBotEventIDs.insert(item.id) }
                } else if bundleMatch {
                    pendingBotEventIDs.insert(item.id)
                }
            }
        }
        for file in bots.records {
            let bundleMatch = !normalized.isEmpty && file.recipe?.apps.contains(where: { $0.lowercased() == normalized }) == true
            for item in file.pending {
                if let pinID {
                    if item.pinID == pinID { pendingBotEventIDs.insert(item.id) }
                } else if let itemPin = item.pinID, matchedPinIDs.contains(itemPin) {
                    pendingBotEventIDs.insert(item.id)
                } else if bundleMatch && item.pinID == nil {
                    pendingBotEventIDs.insert(item.id)
                }
            }
        }

        var didChange = false
        if !pendingBotEventIDs.isEmpty {
            bots.updateInbox(pendingBotEventIDs)
            didChange = true
        }

        for pid in matchedPinIDs {
            if let entry = watchHubStore.entries.first(where: { $0.id == pid }), !entry.unreadIDs.isEmpty {
                watchHubStore.markRead(scope: .pin(pid))
                didChange = true
            }
            if let session = sessions.first(where: { $0.id == pid }),
               session.latestAlert != nil || session.unreadAlertCount > 0 {
                if let existingFP = session.latestAlert?.dedupFingerprint {
                    session.lastHandledAlertFingerprint = existingFP
                    session.lastHandledAlertAt = Date()
                }
                session.latestAlert = nil
                session.unreadAlertCount = 0
                watchAlertToastController.dismissForPin(pid)
                session.panel.updateAlert(nil, snapshotCount: session.snapshotCount, queuedCount: edgeDockQueue.pendingAlertPinIDs.count)
                didChange = true
            }
        }

        if didChange {
            syncWatchUnreadBadgesToPanels()
            refreshSpatialHUDs()
            companionController?.pushPinsUpdate(force: true)
        }
    }

    public func acknowledgeAlert(for pinID: UUID, reDockCurrent: Bool) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        if let existingFP = session.latestAlert?.dedupFingerprint {
            session.lastHandledAlertFingerprint = existingFP
            session.lastHandledAlertAt = Date()
        }
        session.latestAlert = nil
        session.unreadAlertCount = 0
        watchHubStore.markRead(scope: .pin(pinID))
        session.watchRuntime?.suppressAlerts(forSeconds: 4.5)
        watchAlertToastController.dismissForPin(pinID)
        session.panel.updateAlert(nil, snapshotCount: session.snapshotCount, queuedCount: edgeDockQueue.pendingAlertPinIDs.count)
        syncWatchUnreadBadgesToPanels()

        if edgeDockQueue.activePoppedAlertPinID == pinID {
            let transition = edgeDockQueue.acknowledgeActiveAlert(reDockCurrent: reDockCurrent)
            applyTriageTransition(transition)
        } else {
            refreshSpatialHUDs()
        }
    }

    private func applyTriageTransition(_ transition: (reDocked: UUID?, nextPopped: UUID?)) {
        if let reDockedID = transition.reDocked,
           let reDockedSession = sessions.first(where: { $0.id == reDockedID }) {
            reDockedSession.record.displayMode = .edgeDocked
            reDockedSession.panel.orderOut(nil)
            syncCaptureVisibility(for: reDockedSession)
        }
        if let nextID = transition.nextPopped,
           let nextSession = sessions.first(where: { $0.id == nextID }) {
            nextSession.record.displayMode = .canvas
            nextSession.panel.setDisplayMode(.canvas, persist: false)
            nextSession.panel.orderFrontRegardless()
            syncCaptureVisibility(for: nextSession)
        }
        for session in sessions {
            session.panel.updateAlert(
                session.latestAlert,
                snapshotCount: session.snapshotCount,
                queuedCount: edgeDockQueue.pendingAlertPinIDs.count
            )
        }
        refreshSpatialHUDs()
        syncSavedPinsSnapshot()
    }

    public func setNotchHUDEnabled(_ enabled: Bool) {
        persisted.notchHUDEnabled = enabled
        refreshSpatialHUDs()
        schedulePersist()
    }

    public func sendTestWebhook() async -> Result<String, Error> {
        let sampleRemoteURL = makeExternalRemoteURL(for: sessions.first?.id)
        return await webhookDispatcher.sendTest(config: persisted.webhookConfig, sampleRemoteURL: sampleRemoteURL)
    }

    func currentHIDIdleSeconds() -> TimeInterval {
        let k = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let m = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let c = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        return max(0, min(k, min(m, c)))
    }

    func presenceRoutingDecision(for pin: PinSession?, allowRemote: Bool) -> AlertRoutingDecision {
        var pids: [Int32] = []
        var windowID: UInt32?
        if let pin {
            if let tpid = pin.controller.currentTargetPID(), tpid > 0 {
                pids.append(tpid)
            }
            windowID = pin.record.source.windowID
        }
        return presenceRoutingDecision(forPIDs: pids, windowID: windowID, allowRemote: allowRemote)
    }

    func presenceRoutingDecision(forPIDs pids: [Int32], windowID: UInt32?, allowRemote: Bool) -> AlertRoutingDecision {
        let cfg = persisted.agentHookConfig
        let locked = isHostScreenLocked
        var isTargetFocused = false
        if !locked, let frontApp = NSWorkspace.shared.frontmostApplication {
            let frontPID = frontApp.processIdentifier
            if pids.contains(frontPID) {
                if let windowID, AXIsProcessTrusted(), let focusedID = AXWindowLookup.focusedWindowID(pid: frontPID) {
                    isTargetFocused = (focusedID == windowID)
                } else {
                    isTargetFocused = true
                }
            }
        }
        let hasMobile = companionController?.hasConnectedMobileClient == true
        let snapshot = PresenceSnapshot(
            isScreenLocked: locked,
            idleSeconds: currentHIDIdleSeconds(),
            isTargetWindowFocused: isTargetFocused,
            hasConnectedMobile: hasMobile,
            awayThresholdSeconds: cfg.presenceAwaySeconds,
            alwaysExternalPush: cfg.alwaysDispatchExternalPush,
            alertsPaused: persisted.watchAlertsPaused
        )
        let webhookReady = cfg.botExternalPushEnabled && persisted.webhookConfig.provider != .disabled
        return AlertPresenceRouter.route(snapshot, allowRemote: allowRemote, externalPushConfigured: webhookReady)
    }

    func makeExternalRemoteURL(for pinID: UUID?) -> String? {
        guard persisted.agentHookConfig.externalPushLinkMode != .disabled else { return nil }
        return companionController?.appLink(for: pinID)
    }

    func dispatchExternalPush(alert: WatchAlertEvent, pinID: UUID?) {
        let cfg = persisted.webhookConfig
        guard cfg.provider != .disabled || !cfg.shortcutsName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let remoteURL = makeExternalRemoteURL(for: pinID)
        webhookDispatcher.dispatch(
            alert: alert,
            config: cfg,
            remoteURL: remoteURL,
            hideDetails: persisted.watchNotificationHideDetails
        )
    }

    var totalUnreadCapsuleAlerts: [ObservationEvent] {
        (bots.unread + agentHooks.unpinnedAlerts).sorted { $0.at > $1.at }
    }

    var totalUnreadCapsuleCount: Int {
        bots.pendingCount + agentHooks.unpinnedAlerts.count
    }

    func canVisitCapsuleAlert(_ event: ObservationEvent) -> Bool {
        if agentHooks.unpinnedAlerts.contains(where: { $0.id == event.id }) { return true }
        return bots.canVisit(event)
    }

    func visitCapsuleAlert(_ event: ObservationEvent) {
        if agentHooks.unpinnedAlerts.contains(where: { $0.id == event.id }) {
            agentHooks.visitUnpinnedAlert(event)
            return
        }
        bots.visit(event)
    }

    func markCapsuleAlertRead(_ event: ObservationEvent) {
        if agentHooks.unpinnedAlerts.contains(where: { $0.id == event.id }) {
            agentHooks.markUnpinnedAlertsRead([event.id])
            return
        }
        bots.updateInbox([event.id])
    }

    func visitSingleCapsuleAlert() -> Bool {
        guard totalUnreadCapsuleCount == 1, let event = totalUnreadCapsuleAlerts.first else { return false }
        visitCapsuleAlert(event)
        return true
    }

    public func testVoiceAlert() {
        speechNotifier.speak("Tally 语音播报测试正常。", volume: persisted.ttsVolume, force: true)
    }

    public func updateEdgeDockPosition(side: EdgeDockSide, verticalRatio: Double) {
        let clampedRatio = min(max(verticalRatio, 0.05), 0.95)
        let changed = persisted.edgeDockSide != side || abs(persisted.edgeDockVerticalRatio - clampedRatio) > 0.002
        guard changed else { return }
        persisted.edgeDockSide = side
        persisted.edgeDockVerticalRatio = clampedRatio
        schedulePersist()
    }

    public func refreshSpatialHUDs() {
        notchHUDController.teardown()
        clotheslineController.updateItems([])
        BotQuickPanel.shared.close()
        if Bundle.main.bundleURL.pathExtension == "app" {
            let unreadTotal = totalUnreadCapsuleCount
            NSApp?.dockTile.badgeLabel = unreadTotal > 0 ? "\(unreadTotal)" : ""
        }
        if studioDrawerState.isVisible {
            studioDrawer?.syncAlertsAndLayout()
        }
    }

    private func syncWatchRuntime(for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        defer { syncWorkspace(session) }
        let needsPipeline = session.record.watchConfig.hasAnyActiveRule

        if !needsPipeline {
            session.watchRuntime?.stop()
            session.watchRuntime = nil
            session.controller.onWatchFrame = nil
            syncMinimizedAXWatchTask(for: pinID)
            return
        }

        let title = displayTitle(for: session)
        let kpiActive = (session.record.displayMode == .kpiChip)

        if let existing = session.watchRuntime {
            existing.update(pinTitle: title, config: session.record.watchConfig, kpiEnabled: kpiActive)
            return
        }

        let runtimeID = UUID()
        let aiAnalyzer: AIVisionFrameAnalyzer = { [weak self] jpegData, ocrText, _ in
            await self?.acceptWorkspaceFrame(pinID, runtimeID: runtimeID, jpeg: jpegData, ocr: ocrText)
            return nil // WindowWorkspace publishes one result for both sources.
        }

        let runtime = PinWatchRuntime(
            identity: runtimeID,
            pinID: pinID,
            pinTitle: title,
            config: session.record.watchConfig,
            kpiEnabled: kpiActive,
            snapStore: snapStore,
            aiAnalyzer: aiAnalyzer
        )
        runtime.onAlert = { [weak self] alert, snap in
            Task { @MainActor in
                guard let self, let session = self.sessions.first(where: { $0.id == pinID }),
                      session.watchRuntime?.identity == runtimeID else { return }
                guard !session.workspace.focusPaused else { return }
                if !session.workspace.focus.isEmpty && session.record.watchConfig.aiVision.isEnabled && alert.ruleKind != .aiVision {
                    self.scheduleWorkspaceCheck(session)
                    return
                }
                self.handleWatchAlert(alert, snapshot: snap, for: pinID, quiet: WorkspaceIntent.quiet(session.workspace.focus))
            }
        }
        runtime.onKPIUpdated = { [weak self] reading in
            Task { @MainActor in
                guard let self, let s = self.sessions.first(where: { $0.id == pinID }) else { return }
                if let existing = s.kpiReading, existing.isSemanticallyEqual(to: reading) {
                    return
                }
                s.kpiReading = reading
                self.refreshSpatialHUDs()
            }
        }
        runtime.onAIAnalysisStateChanged = { [weak self] analyzing in
            Task { @MainActor in
                guard let self, let s = self.sessions.first(where: { $0.id == pinID }) else { return }
                s.panel.setAnalyzingAIVision(analyzing)
            }
        }
        session.watchRuntime = runtime
        session.controller.onWatchFrame = { [weak runtime] frame in
            runtime?.enqueueFrame(frame)
        }
        syncMinimizedAXWatchTask(for: pinID)
    }

    private func syncMinimizedAXWatchTask(for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }),
              session.captureState == .waitingForVisibility,
              session.record.watchConfig.hasAnyActiveRule,
              session.watchRuntime != nil,
              permissionManager.hasAccessibilityAccess()
        else {
            minimizedAXWatchTasks[pinID]?.cancel()
            minimizedAXWatchTasks[pinID] = nil
            return
        }

        if minimizedAXWatchTasks[pinID] != nil {
            return
        }

        minimizedAXWatchTasks[pinID] = Task { @MainActor [weak self, weak session] in
            while !Task.isCancelled {
                guard let self,
                      let session,
                      session.captureState == .waitingForVisibility,
                      let runtime = session.watchRuntime,
                      session.record.watchConfig.hasAnyActiveRule,
                      self.permissionManager.hasAccessibilityAccess()
                else {
                    break
                }

                let spec = session.controller.currentSpec()
                let pid = session.controller.currentTargetPID()
                if let axText = self.quickActController.readMinimizedWindowAXText(targetPID: pid, spec: spec) {
                    runtime.evaluateExternalText(axText)
                }

                try? await Task.sleep(for: .seconds(3.0))
            }
            self?.minimizedAXWatchTasks[pinID] = nil
        }
    }

    func handleWatchAlert(_ alert: WatchAlertEvent, snapshot: AutoSnapEntry?, for pinID: UUID, quiet: Bool = false, image: Data? = nil) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        let appKey = AppContextClassifier.normalizedAppKey(for: session.record.source)
        let customApp = persisted.perAppProfiles[appKey]
        let effectiveProfile = AppContextClassifier.resolve(spec: session.record.source, perAppProfile: customApp).profile

        let fp = alert.dedupFingerprint
        let keywordEdge = alert.ruleKind == .numericOrKeyword && session.record.watchConfig.numericThreshold == nil
        if !keywordEdge && session.latestAlert?.dedupFingerprint == fp && Date().timeIntervalSince(session.latestAlert?.triggeredAt ?? .distantPast) < 120 {
            return
        }
        if !keywordEdge && session.lastHandledAlertFingerprint == fp && Date().timeIntervalSince(session.lastHandledAlertAt) < 120 {
            return
        }

        session.latestAlert = alert
        session.latestAlertLocal = alert.ruleKind != .aiVision && !session.record.watchConfig.aiVision.isEnabled
        let summary = alert.aiSummary ?? ""
        companionAgentRuntime.appendWatchEventMessage(pinID: pinID,
            headline: alert.headline + (summary.isEmpty ? "" : "\n" + summary),
            ocrExcerpt: alert.ocrExcerpt, attachedJPEG: image)
        if let image { companionController?.cacheWorkspaceImage(id: alert.id, data: image) }
        if quiet {
            watchHubStore.appendAlert(alert, snapshotURL: nil, markUnread: false, for: pinID)
            companionController?.pushPinsUpdate(force: true)
            return
        }
        if !alert.ocrExcerpt.isEmpty && image == nil && alert.ruleKind != .aiVision {
            session.latestOCRSnippet = alert.ocrExcerpt
        }
        session.snapshotCount = snapStore.snapshots(for: pinID).count

        if persisted.ttsEnabled && session.record.watchConfig.ttsEnabled {
            speechNotifier.speak(alert.headline, volume: persisted.ttsVolume)
        }
        if session.record.watchConfig.soundAlertEnabled {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }
        if persisted.watchSystemNotificationEnabled {
            let hideDetails = persisted.watchNotificationHideDetails
            let bodyText = (alert.aiSummary?.isEmpty == false) ? (alert.aiSummary ?? "") : alert.ocrExcerpt
            MacSystemNotificationNotifier.shared.postWatchAlert(
                pinID: pinID,
                appName: session.record.source.appName,
                headline: hideDetails ? "有新的关注提醒" : alert.headline,
                body: hideDetails ? "点击返回原窗口" : bodyText,
                severity: alert.severity
            )
        }
        if session.record.watchConfig.webhookEnabled && session.record.watchConfig.aiVision.isEnabled {
            let configSnapshot = persisted.webhookConfig
            let remoteURL = configSnapshot.companionDeepLinkMode == .disabled ? nil : companionController?.appLink(for: pinID)
            webhookDispatcher.dispatch(alert: alert, config: configSnapshot, remoteURL: remoteURL)
        }

        let snapURL = snapshot.map { snapStore.imageURL(for: $0) }
        let currentScope = watchHubStore.effectiveScope
        let isViewingInWatchDrawer = watchHubStore.isDrawerVisible &&
            !watchHubStore.isDrawerMinimized &&
            (currentScope == .all || currentScope == .pin(pinID))

        watchHubStore.upsertEntry(
            pinID: pinID,
            appName: session.record.source.appName,
            title: displayTitle(for: session),
            bundleID: session.record.source.bundleID,
            appProfile: effectiveProfile,
            watchConfig: session.record.watchConfig,
            aiCallsThisHour: session.watchRuntime?.aiCallsInLastHour() ?? 0
        )
        watchHubStore.appendAlert(
            alert,
            snapshotURL: snapURL,
            markUnread: !isViewingInWatchDrawer,
            for: pinID
        )
        session.unreadAlertCount = watchHubStore.entries.first(where: { $0.pinID == pinID })?.unreadCount ?? 0
        if !session.latestAlertLocal {
            companionController?.broadcastWatchAlert(
                alert,
                pinID: pinID,
                appName: session.record.source.appName,
                bundleID: session.record.source.bundleID,
                snapshotURL: snapURL
            )
        }

        let shouldExpandDrawer = WatchHubCoordinatorLogic.shouldAutoExpandDrawer(
            policy: session.record.watchConfig.notificationPolicy,
            severity: alert.severity
        )

        if persisted.watchWindowBannerEnabled {
            let isDocked = edgeDockQueue.isDocked(pinID) || session.record.displayMode == .edgeDocked
            let isClotheslined = (session.record.displayMode == .clothesline)
            if isClotheslined {
                watchAlertToastController.dismissForPin(pinID)
                clotheslineController.peekForWatchAlert(pinID: pinID)
                if shouldExpandDrawer && clotheslineController.isShown {
                    openStudioChatTab(for: pinID)
                }
            } else if !isDocked && !arePinsHidden {
                watchAlertToastController.dismissForPin(pinID)
                session.panel.updateAlert(
                    alert,
                    snapshotCount: session.snapshotCount,
                    queuedCount: edgeDockQueue.pendingAlertPinIDs.count
                )
                if shouldExpandDrawer {
                    openStudioChatTab(for: pinID)
                } else {
                    watchDrawer?.syncCollapsedHeightIfNeeded()
                }
            } else if isDocked {
                if persisted.watchAlertPresentation == .popPinWindow && persisted.autoPopEdgeDockOnAlert {
                    if let poppedID = edgeDockQueue.enqueueAlert(for: pinID, autoPop: true),
                       poppedID == pinID {
                        session.record.displayMode = .canvas
                        session.panel.setDisplayMode(.canvas, persist: false)
                        if !arePinsHidden {
                            session.panel.orderFrontRegardless()
                        }
                        syncCaptureVisibility(for: session)
                        session.panel.updateAlert(
                            alert,
                            snapshotCount: session.snapshotCount,
                            queuedCount: edgeDockQueue.pendingAlertPinIDs.count
                        )
                    }
                } else {
                    watchAlertToastController.dismissForPin(pinID)
                }
                if shouldExpandDrawer {
                    openStudioChatTab(for: pinID)
                } else {
                    watchDrawer?.syncCollapsedHeightIfNeeded()
                }
            } else if persisted.watchAlertPresentation == .screenToastCard {
                let item = WatchAlertToastItem(
                    alert: alert,
                    appName: session.record.source.appName,
                    bundleID: session.record.source.bundleID,
                    effectiveProfile: effectiveProfile,
                    snapshotImageURL: snapURL
                )
                watchAlertToastController.show(item)
            }
        } else {
            watchAlertToastController.dismissForPin(pinID)
            watchDrawer?.syncCollapsedHeightIfNeeded()
        }

        syncWatchUnreadBadgesToPanels()
        refreshSpatialHUDs()
    }

    private func statusLabel(for state: CaptureState) -> String {
        switch state {
        case .streaming(let fps): return "实时 · \(fps)fps"
        case .initializing: return "连接中…"
        case .waitingForVisibility: return "已最小化或被遮挡"
        case .reconnecting(let a, let max): return "重连中 \(a)/\(max)"
        case .sourceLost: return "原窗口已关闭"
        }
    }

    // MARK: - Module 3: Live Window Interaction (Quick Act, OCR Eyedropper & Drop-to-Source)

    public func executeQuickAct(
        _ command: QuickActCommand,
        for pinID: UUID,
        bypassSafety: Bool = false,
        submitHotkeyOverride: SendSubmitHotkey? = nil
    ) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }

        switch command {
        case .locateSource:
            locateSource(for: pinID)
            return

        case .ocrFullFrame:
            handleOCREyedropper(visionROI: nil, for: pinID)
            return

        case .aiDiagnose:
            triggerManualAIWatchAnalysis(for: pinID)
            return

        case .openReplay:
            openReplayTimeline(for: pinID)
            return

        case .dockToEdge:
            dockPin(pinID)
            return

        case .browserRefresh:
            session.watchRuntime?.suppressAlerts(forSeconds: 4.0)

        case .aiSilentAction, .ocrEyedropper, .toggleScrollPassthrough, .openQuickInput, .toggleWindowZoom:
            return

        default:
            break
        }

        let spec = session.controller.currentSpec()
        let pid = session.controller.currentTargetPID()
        let sourceFrameCG = session.controller.currentSourceFrameCG()
        let appKey = AppContextClassifier.normalizedAppKey(for: spec)
        let appProfile = persisted.perAppProfiles[appKey]
        let ocrContext = session.latestOCRSnippet.isEmpty
            ? (session.latestAlert?.ocrExcerpt ?? "")
            : session.latestOCRSnippet

        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            let result = await self.quickActController.deliver(
                command: command,
                spec: spec,
                targetPID: pid,
                visibleOCRContext: ocrContext,
                bypassSafetyCheck: bypassSafety,
                appProfile: appProfile,
                submitHotkeyOverride: submitHotkeyOverride,
                sourceFrameCG: sourceFrameCG
            )
            session.panel.showDeliveryOutcome(result)

            // Auto-acknowledge and show crisp in-canvas confirmation toast when action succeeds on an alert
            if case .delivered(_, let deliveredMsg) = result {
                switch command {
                case .approveYes, .rejectNo, .interruptCtrlC:
                    if session.latestAlert != nil || self.edgeDockQueue.activePoppedAlertPinID == pinID {
                        session.panel.showInCanvasDoneToast(deliveredMsg)
                        self.acknowledgeAlert(for: pinID, reDockCurrent: self.edgeDockQueue.activePoppedAlertPinID == pinID)
                    }
                case .sendText, .browserRefresh:
                    if session.latestAlert != nil {
                        session.panel.showInCanvasDoneToast(deliveredMsg)
                        self.acknowledgeAlert(for: pinID, reDockCurrent: false)
                    }
                default:
                    break
                }
            }
        }
    }

    public func handleFilesDropped(_ paths: [String], for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        let formatted = ShellPathEscaper.formatPathsForTerminal(paths)
        guard !formatted.isEmpty else { return }

        let spec = session.controller.currentSpec()
        let pid = session.controller.currentTargetPID()
        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            let result = await self.quickActController.deliver(
                command: .sendText(formatted, pressReturn: false),
                spec: spec,
                targetPID: pid,
                visibleOCRContext: "",
                bypassSafetyCheck: true
            )
            session.panel.showDeliveryOutcome(result)
        }
    }

    public func handleOCREyedropper(visionROI: CGRect?, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        guard let buffer = session.controller.snapshotLatestPixelBuffer() else {
            session.panel.showFeedbackToast("画面尚未就绪")
            return
        }

        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            let extracted = await self.ocrService.extractText(from: buffer, visionROI: visionROI)
            guard !extracted.isEmpty else {
                session.panel.showFeedbackToast("未识别到文字")
                return
            }
            session.latestOCRSnippet = extracted
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(extracted, forType: .string)
            session.panel.showDeliveryOutcome(.delivered(tier: .localOCR, message: "已复制 \(extracted.count) 字到剪贴板"))
        }
    }

    public func setSilentPassthroughMode(_ mode: SilentPassthroughMode) {
        persisted.silentPassthroughMode = mode
        quickActController.passthroughMode = mode
        schedulePersist()
    }

    public func setVisualTheme(_ preset: VisualThemePreset) {
        persisted.visualTheme = preset
        ThemeManager.shared.preset = preset
        for session in sessions {
            session.panel.refreshThemeAppearance()
        }
        refreshSpatialHUDs()
        schedulePersist()
    }

    public func setAppearanceMode(_ mode: AppAppearanceMode) {
        persisted.appearanceMode = mode
        ThemeManager.shared.appearanceMode = mode
        homeWindowController.refreshAppearance()
        companionPanelController.refreshAppearance()
        for session in sessions {
            session.panel.refreshThemeAppearance()
        }
        refreshSpatialHUDs()
        schedulePersist()
    }

    public func setAppLanguage(_ language: AppLanguage) {
        persisted.appLanguage = language
        L10n.setOverrideLanguage(language)
        languageRevision &+= 1
        schedulePersist()
    }

    // MARK: - Per-Pin Live Controls & Global Chrome Preferences

    public func toggleFreezePin(_ pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.isFrozen.toggle()
        session.controller.setFrozen(session.isFrozen)
        session.panel.setFrozen(session.isFrozen)
    }

    public func setPinFrameRateMode(_ mode: PinFrameRateMode, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.record.frameRateMode = mode
        session.controller.setFrameRateMode(mode)
        syncSavedPinsSnapshot()
    }

    public func setPinAlwaysOnTop(_ enabled: Bool, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.panel.setAlwaysOnTop(enabled)
        syncSavedPinsSnapshot()
    }

    public func setPinShowInAllSpaces(_ enabled: Bool, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.panel.setShowInAllSpaces(enabled)
        syncSavedPinsSnapshot()
    }

    public func setPinOpacity(_ opacity: Double, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.panel.setOpacity(opacity)
        syncSavedPinsSnapshot()
    }

    public func setPinScalePercent(_ percent: Double, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        session.panel.applyProportionalScalePercent(percent)
        syncSavedPinsSnapshot()
    }

    public func toggleIndividualPinHidden(_ pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        if session.record.backgroundAppWindow { revealAppWindow(session); return }
        session.isIndividuallyHidden.toggle()
        if session.record.displayMode != .clothesline && session.record.displayMode != .edgeDocked {
            if !session.isIndividuallyHidden { arePinsHidden = false }
            session.panel.setIndividuallyHidden(session.isIndividuallyHidden)
        }
        syncCaptureVisibility(for: session)
    }


    public func applyGlobalPinChromePreferences() {
        let radius = CGFloat(persisted.pinCornerRadius)
        let autoHide = persisted.autoHidePinChrome
        for session in sessions {
            session.panel.setCornerRadius(radius)
            session.panel.setAutoHideChrome(autoHide)
        }
        schedulePersist()
    }

    // MARK: - Local Apple Calendar & Meeting Detection

    public func hasCalendarPermission() -> Bool {
        permissionManager.hasCalendarAccess()
    }

    public func enableCalendarSyncAndAuthorize() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await self.permissionManager.requestCalendarAccess()
            if granted {
                self.persisted.calendarSyncEnabled = true
                self.refreshCalendarConfig()
            } else {
                self.presentPermissionGuide(for: .calendar) { [weak self] in
                    guard let self else { return }
                    self.persisted.calendarSyncEnabled = true
                    self.refreshCalendarConfig()
                }
            }
        }
    }

    public func refreshCalendarConfig() {
        calendarService.configure(
            enabled: persisted.calendarSyncEnabled,
            selectedCalendarIdentifiers: persisted.selectedCalendarIdentifiers,
            preAlertMinutes: persisted.calendarPreAlertMinutes
        )
        meetingDetector.configure(
            enabled: persisted.autoDetectMeetingsEnabled,
            preAlertMinutes: persisted.calendarPreAlertMinutes,
            calendarService: calendarService,
            isListeningProvider: { [weak self] in
                guard let self else { return false }
                return self.standaloneListenCoordinator?.isListening == true
                    || self.sessions.contains(where: { $0.listenCoordinator?.isListening == true })
            }
        )
        schedulePersist()
    }

    public func startMeetingListen(for meeting: CalendarMeetingItem?) {
        meetingDetector.dismissCurrentSuggestion()
        startDualLineListen(modeID: "meeting", titleOverride: meeting?.title)
    }

    func readMinimizedAXText(for pin: PinSession) -> String? {
        guard permissionManager.hasAccessibilityAccess() else { return nil }
        return quickActController.readMinimizedWindowAXText(
            targetPID: pin.controller.currentTargetPID(),
            spec: pin.controller.currentSpec()
        )
    }

    public var hasConfiguredAIModel: Bool {
        let cfg = persisted.listenConfig
        switch cfg.preferredProvider {
        case .appleIntelligence:
            return reasoningRouter.isAppleIntelligenceAvailable()
        case .ollama:
            return !cfg.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .openAICompatible:
            let modelReady = !cfg.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let keyReady = !resolvedOpenAIAPIKey(presetID: cfg.aiProviderPresetID)
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return modelReady && keyReady
        case .localCLIAgent:
            return false
        }
    }

    public func refreshCachedKnowledgeSources() {
        guard let store = knowledgeStore else {
            cachedKnowledgeSources = []
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            let sources = (try? store.listKnowledgeSources()) ?? []
            await MainActor.run { [weak self] in
                self?.cachedKnowledgeSources = sources
            }
        }
    }

    public func totalLocalKnowledgeChunks() -> Int {
        guard let sources = try? knowledgeStore?.listKnowledgeSources() else {
            return persisted.localKnowledgeChunksCount
        }
        cachedKnowledgeSources = sources
        let sum = sources.reduce(0) { $0 + $1.chunkCount }
        return max(sum, persisted.localKnowledgeChunksCount)
    }

    public var isHostScreenLocked: Bool {
        PowerManager.queryScreenLocked()
    }

    public var isKeepAwakeActive: Bool {
        keepAwakeAssertionActive || powerManager.isKeepAwakeActive
    }

    public var isPrivacyCurtainActive: Bool {
        companionController?.isPrivacyCurtainActive ?? false
    }

    public func wakeDisplayForRemote() {
        powerManager.wakeDisplayIfNeeded()
    }

    public func setManualKeepAwake(_ enabled: Bool) {
        persisted.manualKeepAwakeEnabled = enabled
        refreshWatchListenKeepAwake()
        schedulePersist()
        companionController?.pushPinsUpdate(force: true)
    }

    @discardableResult
    public func togglePrivacyCurtainLocally(lockOnDisconnect: Bool = false) -> (ok: Bool, message: String) {
        let controller = ensureCompanionController()
        if controller.isPrivacyCurtainActive {
            controller.disablePrivacyCurtainLocally()
            return (true, "已解除纯黑熄屏防窥")
        }
        return controller.enablePrivacyCurtainLocally(lockOnDisconnect: lockOnDisconnect)
    }

    public func restoreAllRemoteHostWindows() {
        guard let controller = companionController else { return }
        Task { @MainActor in
            await controller.restoreAllRemoteHostWindows()
        }
    }

    public func refreshWatchListenKeepAwake() {
        let manualKeepAwake = persisted.manualKeepAwakeEnabled
        let privacyActive = companionController?.isPrivacyCurtainActive ?? false
        let anyWatchActive = sessions.contains { $0.record.watchConfig.hasAnyActiveRule } || bots.watching > 0
        let anyListenActive = bots.listening > 0 || (standaloneListenCoordinator?.isListening == true)
            || listenHubStore.entries.contains { $0.coordinator.isListening }
        let shouldKeepAwake = manualKeepAwake || privacyActive || anyWatchActive || anyListenActive
        let reason: String
        if manualKeepAwake {
            reason = "Tally Manual Keep Awake"
        } else if privacyActive {
            reason = "Tally Privacy Curtain"
        } else if anyListenActive {
            reason = "Tally Active Listen Session"
        } else {
            reason = "Tally Active Watch Session"
        }
        // Audio uses an independent stream. Listening alone need not keep the display lit.
        let visualListen = anyListenActive && persisted.listenConfig.ambientNoAudioMode
        let keepDisplayOn = manualKeepAwake || privacyActive || anyWatchActive || visualListen
        powerManager.setKeepAwake(shouldKeepAwake, display: keepDisplayOn, reason: reason)
        keepAwakeAssertionActive = powerManager.isKeepAwakeActive
    }

    public func applyAgentRuleProposal(_ proposal: AgentRuleProposal, for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        var next = session.record.watchConfig
        next.numericOrKeywordEnabled = true
        let newKw = proposal.ocrKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !newKw.isEmpty {
            let existing = next.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            if existing.isEmpty {
                next.keyword = newKw
            } else if !existing.localizedCaseInsensitiveContains(newKw) {
                next.keyword = "\(existing), \(newKw)"
            }
        }
        if proposal.severityRaw.lowercased() == "critical" {
            next.errorAnomalyEnabled = true
        }
        updateWatchConfig(next, for: pinID)
        session.panel.showFeedbackToast("已添加盯屏规则：\(proposal.title)")
    }

    public func askWatchAgent(
        for pinID: UUID,
        question: String,
        setAsPersistentGoal: Bool = false,
        attachFrame: Bool = true,
        references: Set<UUID>? = nil,
        once: Bool = false
    ) {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let session = sessions.first(where: { $0.id == pinID })
        else { return }
        let work = session.workspace
        let local = work.watching && !session.record.watchConfig.aiVision.isEnabled
        let focusControl = setAsPersistentGoal || WorkspaceIntent.isFocusControl(trimmed)
        if !once && !work.agentSelected, handleLiveCommand(trimmed, session: session) { return }
        let intent = WorkspaceIntent(trimmed, current: work.focus, explicit: setAsPersistentGoal, questionOnly: once || (work.agentSelected && !focusControl))
        if intent.focus != nil || intent.undo || intent.pause != nil {
            work.changeFocus(intent)
            if work.focusPaused { detachReference(pinID) }
            if local && !work.focus.isEmpty && !work.focusPaused {
                work.status = "仅本地规则生效，分析画面需选择 AI 判断"
            }
            if work.listening { configureListening(session) }
            if work.watching || work.listening { scheduleWorkspaceCheck(session) }
            companionController?.pushPinsUpdate(force: true)
        }
        guard !intent.question.isEmpty else { return }
        if !once && !focusControl && local && !work.agentSelected && !trimmed.hasPrefix("/") && (!work.listening || LiveTaskOptions.isScreenQuestion(intent.question)) {
            readLocalFrame(session, question: intent.question)
            return
        }
        let ids = (references ?? []).union([pinID])
        var sources = studioSources.filter { ids.contains($0.id) }.map(\.agentSource)
        if once {
            sources = [AgentWindowSource(pinID: pinID, title: displayTitle(for: session), appName: session.record.source.appName,
                bundleID: session.record.source.bundleID, captureController: session.controller, cachedOCR: "", listenCoordinator: nil)]
        }
        let includeImage = attachFrame && sources.contains { $0.captureController != nil }
        watchHubStore.appendUserQuestion(intent.question, attachedFrame: includeImage, for: pinID)
        let listenCoord = work.listening && !once ? session.listenCoordinator : nil
        companionAgentRuntime.sendMessage(
            pinID: pinID,
            pinTitle: displayTitle(for: session),
            appName: session.record.source.appName,
            bundleID: session.record.source.bundleID,
            userText: intent.question,
            attachFrame: includeImage,
            laneOverride: work.agentSelected && !once ? .agentMCP : nil,
            captureController: nil,
            cachedOCRSnippet: "",
            listenCoordinator: listenCoord,
            contextSources: sources,
            ruleTargetPinID: pinID,
            watchStrategy: work.watching && !local ? session.record.watchConfig.aiVision.strategyPreset : nil,
            options: once ? LiveTaskOptions() : work.activeOptions,
            taskContext: once ? "" : work.notes,
            keepConversation: !once && ids.count == 1,
            onWatchReply: { [weak self] answer in
                guard let self, let current = self.sessions.first(where: { $0.id == pinID }) else { return }
                let reply = WatchAlertEvent(pinID: pinID, pinTitle: self.displayTitle(for: current),
                                            ruleKind: .aiVision, severity: .info, headline: "Tally AI",
                                            ocrExcerpt: "", aiSummary: answer)
                self.watchHubStore.appendAlert(reply, snapshotURL: nil, markUnread: false, for: pinID)
                self.companionController?.pushPinsUpdate(force: true)
            }
        )
    }

    public func triggerManualAIWatchAnalysis(for pinID: UUID, questionOverride: String? = nil) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        guard session.record.watchConfig.aiVision.isEnabled else {
            readLocalFrame(session, question: questionOverride ?? "当前画面")
            return
        }
        guard let sendable = session.controller.snapshotLatestPixelBuffer() else {
            session.panel.showFeedbackToast("画面尚未就绪，请稍候再试")
            return
        }
        let cleanedOverride = questionOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let revision = session.workspace.revision
        let title = displayTitle(for: session)
        let appName = session.record.source.appName
        var mutableAICfg = session.record.watchConfig.aiVision
        mutableAICfg.isEnabled = true
        if let cleanedOverride, !cleanedOverride.isEmpty {
            mutableAICfg.customPrompt = "用户主动询问/指令：\(cleanedOverride)\n请直接围绕当前窗口画面解答用户的问题，并明确给出结论与下一步建议。"
        }
        let aiCfg = mutableAICfg
        let listenConfig = persisted.listenConfig
        let apiKey = resolvedOpenAIAPIKey(presetID: listenConfig.aiProviderPresetID)

        session.panel.setAnalyzingAIVision(true)
        watchHubStore.entries.first(where: { $0.pinID == pinID })?.isAnalyzingAIVision = true
        Task { @MainActor [weak self, weak session] in
            guard let self else { return }
            defer {
                session?.panel.setAnalyzingAIVision(false)
                self.watchHubStore.entries.first(where: { $0.pinID == pinID })?.isAnalyzingAIVision = false
            }
            let ocrText = await self.ocrService.extractText(from: sendable, visionROI: nil)
            if listenConfig.skipSensitiveWindowsInVision,
               SensitivePrivacyGuard.isSensitiveWindow(
                   bundleID: session?.record.source.bundleID ?? "",
                   appName: appName,
                   windowTitle: session?.record.source.windowTitle ?? title,
                   ocrExcerpt: ocrText
               ) {
                session?.panel.showFeedbackToast("已拦截敏感/密码窗口，跳过云端视觉上传")
                return
            }
            let jpeg = await Task.detached(priority: .utility) {
                PinWatchRuntime.encodeJPEG(from: sendable.buffer, maxWidth: 960, quality: 0.65)
            }.value
            do {
                let decision = try await self.reasoningRouter.analyzeWatchFrame(
                    jpegData: jpeg,
                    ocrText: ocrText,
                    pinTitle: title,
                    appName: appName,
                    aiConfig: aiCfg,
                    listenConfig: listenConfig,
                    apiKey: apiKey
                )
                guard session?.workspace.revision == revision else { return }
                let excerpt = WatchRuleEngine.cleanExcerpt(from: ocrText)
                var alert = WatchAlertEvent(
                    pinID: pinID,
                    pinTitle: title,
                    ruleKind: .aiVision,
                    severity: decision.shouldAlert ? decision.severity : .info,
                    headline: decision.headline,
                    ocrExcerpt: excerpt,
                    detectedValue: nil,
                    triggeredAt: Date(),
                    snapshotID: nil,
                    aiSummary: decision.summary,
                    complexity: decision.complexity,
                    needsQuickInput: decision.needsQuickInput,
                    aiSuggestedActions: decision.suggestedActions
                )
                let snapStore = self.snapStore
                let alertCopy = alert
                let snap = await Task.detached(priority: .utility) {
                    snapStore.saveSnapshot(for: pinID, pixelBuffer: sendable.buffer, alert: alertCopy)
                }.value
                guard session?.workspace.revision == revision else { return }
                alert.snapshotID = snap?.id
                self.handleWatchAlert(alert, snapshot: snap, for: pinID, image: jpeg)
            } catch {
                DiagnosticLogger.app.error("Manual AI watch analysis failed: \(error.localizedDescription)")
                session?.panel.showDeliveryOutcome(.failed("AI 视觉分析失败：\(error.localizedDescription)"))
            }
        }
    }

    public func handleScrollPassthrough(
        deltaY: CGFloat,
        deltaX: CGFloat,
        isPrecise: Bool,
        localPoint: CGPoint,
        canvasBounds: CGRect,
        for pinID: UUID
    ) {
        guard let session = sessions.first(where: { $0.id == pinID }) else { return }
        let spec = session.controller.currentSpec()
        let sourceFrameCG = session.controller.currentSourceFrameCG()
            ?? CGRect(origin: .zero, size: spec.sourceSizePoints)

        let outcome = quickActController.forwardScroll(
            deltaY: deltaY,
            deltaX: deltaX,
            isPrecise: isPrecise,
            localPointAppKit: localPoint,
            canvasBounds: canvasBounds,
            normalizedCrop: spec.normalizedCrop,
            fallbackSourceFrameCG: sourceFrameCG,
            targetPID: session.controller.currentTargetPID(),
            spec: spec,
            pinPanel: session.panel
        )
        handlePassthroughOutcome(outcome, for: session.panel, showSuccessToast: false)
    }

    private func handlePassthroughOutcome(
        _ outcome: PassthroughOutcome,
        for panel: FloatingPinPanel,
        showSuccessToast: Bool
    ) {
        switch outcome {
        case .delivered(let channel):
            if showSuccessToast {
                panel.showFeedbackToast(channel.feedbackLabel)
            }
        case .needsAccessibility:
            panel.showDeliveryOutcome(
                .needsAccessibilityPermission(
                    actionSummary: "请在「系统设置 → 隐私与安全性 → 设备控制和数据访问 / 辅助功能」开启 Tally，完成后重启 Tally 生效"
                )
            )
        case .sourceOnOtherSpace:
            panel.showFeedbackToast("原窗口在其它桌面，请先点「定位原窗」或用 ⇧↩ 拉到当前桌面")
        case .sourceMinimized:
            panel.showFeedbackToast("原窗口已最小化或隐藏，请先点「定位原窗」恢复")
        case .sourceUnavailable:
            panel.showFeedbackToast("未找到原窗口，请尝试重连")
        case .silentAXUnsupported:
            panel.showFeedbackToast("该区域不支持静默 AX 点击，按住 ⇧ 点击可聚焦交互")
        }
    }

    public func pullWindowToCurrentSpace(pid: Int32, title: String, appName: String) {
        guard permissionManager.hasAccessibilityAccess() else {
            _ = permissionManager.requestAccessibilityAccess()
            return
        }
        let visible = (NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? visible.height
        _ = windowMover.pullWindowToCurrentSpace(
            pid: pid,
            matchingTitle: title,
            targetVisibleFrameAppKit: visible,
            primaryScreenHeight: primaryHeight
        )
        DiagnosticLogger.ui.info("Pulled window '\(appName)' to current Space")
    }

    // MARK: - Module 5A: 60s Time-Shift Replay & Scene Presets Self-Discovery

    public func setReplayBufferEnabled(_ enabled: Bool) {
        persisted.replayBufferEnabled = enabled
        if !enabled { replayPanelController.close() }
        syncReplayRecorders()
        schedulePersist()
    }

    private func syncReplayRecorders() {
        let enabled = persisted.replayBufferEnabled
        let limit = min(6 * 1024 * 1024, 24 * 1024 * 1024 / max(1, sessions.count))
        for session in sessions {
            guard let recorder = session.replayRecorder else { continue }
            recorder.setByteLimit(limit)
            recorder.setEnabled(enabled)
            if enabled {
                session.controller.onReplayFrame = { [weak recorder] frame, changed in
                    recorder?.ingestPixelBuffer(frame, hasVisualChange: changed)
                }
            } else {
                session.controller.onReplayFrame = nil
            }
        }
    }

    public func openReplayTimeline(for pinID: UUID) {
        guard let session = sessions.first(where: { $0.id == pinID }),
              let recorder = session.replayRecorder else { return }
        replayPanelController.show(
            pinID: pinID,
            pinTitle: displayTitle(for: session),
            recorder: recorder,
            ocrService: ocrService,
            reasoningRouter: reasoningRouter,
            keychainStore: keychainStore,
            configProvider: { [weak self] in
                self?.persisted.listenConfig ?? ListenSettingsConfig()
            },
            stealthEnabled: isStealthEnabled
        )
    }

    public func saveCurrentLayoutAsScenePreset(name: String, symbolName: String = "rectangle.3.group") {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !sessions.isEmpty else { return }

        let templates: [ScenePinTemplate] = sessions.map { session in
            var copy = session.record
            if copy.displayMode == .canvas && session.panel.frame.width >= 180 && session.panel.frame.height >= 120 {
                copy.panelFrame = session.panel.frame
            }
            return ScenePinTemplate(from: copy)
        }
        let preset = ScenePreset(
            name: cleanName,
            symbolName: symbolName,
            pins: templates,
            enableStealth: isStealthEnabled,
            autoOpenStandaloneListen: standaloneListenCoordinator?.isListening == true
        )
        persisted.scenePresets.insert(preset, at: 0)
        if persisted.scenePresets.count > 20 {
            persisted.scenePresets = Array(persisted.scenePresets.prefix(20))
        }
        refreshSceneSuggestion()
        schedulePersist()
        scenePresetFeedback = "已保存剧本「\(cleanName)」(\(templates.count) 窗)"
    }

    public func saveSuggestedComboAsScenePreset(_ suggestion: SceneCoOccurrenceSuggestion) {
        let matchingSessions = sessions.filter { suggestion.bundleIDs.contains($0.record.source.bundleID) }
        let templates: [ScenePinTemplate]
        if matchingSessions.count >= 2 {
            templates = matchingSessions.map { session in
                var copy = session.record
                if copy.displayMode == .canvas && session.panel.frame.width >= 180 && session.panel.frame.height >= 120 {
                    copy.panelFrame = session.panel.frame
                }
                return ScenePinTemplate(from: copy)
            }
        } else {
            let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            templates = suggestion.bundleIDs.enumerated().map { idx, bid in
                let appName = suggestion.appNames.indices.contains(idx) ? suggestion.appNames[idx] : bid
                let spec = PinSourceSpec(kind: .window, bundleID: bid, appName: appName, windowTitle: "")
                let rect = CGRect(
                    x: visible.maxX - 360 - CGFloat(idx) * 28,
                    y: visible.maxY - 240 - CGFloat(idx) * 28,
                    width: 340,
                    height: 220
                )
                return ScenePinTemplate(source: spec, panelFrame: rect)
            }
        }

        let preset = ScenePreset(
            name: suggestion.suggestedName,
            symbolName: "sparkles.rectangle.stack",
            pins: templates,
            enableStealth: isStealthEnabled,
            autoOpenStandaloneListen: standaloneListenCoordinator?.isListening == true
        )
        persisted.scenePresets.insert(preset, at: 0)
        if persisted.scenePresets.count > 20 {
            persisted.scenePresets = Array(persisted.scenePresets.prefix(20))
        }
        refreshSceneSuggestion()
        schedulePersist()
        scenePresetFeedback = "已将该高频组合存为剧本「\(suggestion.suggestedName)」"
    }

    public func dismissSceneSuggestion(_ key: String) {
        persisted.coOccurrenceState.dismissedKeys.insert(key)
        refreshSceneSuggestion()
        schedulePersist()
    }

    public func deleteScenePreset(id: UUID) {
        persisted.scenePresets.removeAll { $0.id == id }
        refreshSceneSuggestion()
        schedulePersist()
    }

    public func applyScenePreset(_ preset: ScenePreset) {
        guard permissionManager.hasScreenRecordingAccess() else {
            _ = requestScreenRecordingPermission()
            scenePresetFeedback = "请先授予「屏幕录制」权限后再一键展开剧本"
            return
        }

        scenePresetFeedback = "正在恢复剧本「\(preset.name)」…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let snapshot = try? await WindowDiscovery.fetchShareableTargets(onScreenOnly: false) else {
                self.scenePresetFeedback = "扫描桌面窗口失败，请稍后重试"
                return
            }

            var restoredCount = 0
            for tpl in preset.pins {
                switch tpl.source.kind {
                case .windowRegion, .spaceRegion: continue
                case .window:
                    if let matched = WindowReconnectMatcher.findBestMatch(target: tpl.source, candidates: snapshot.windows) {
                        var updatedSource = tpl.source
                        updatedSource.windowID = matched.windowID
                        updatedSource.windowTitle = matched.title
                        updatedSource.sourceSizePoints = matched.frame.size

                        if let existing = self.sessions.first(where: {
                            $0.record.source.bundleID == updatedSource.bundleID
                                && ($0.record.source.windowID == matched.windowID || $0.record.source.windowTitle == matched.title)
                        }) {
                            existing.panel.applyFrameProgrammatically(tpl.panelFrame, animated: true)
                            restoredCount += 1
                        } else {
                            let record = PinRecord(
                                id: UUID(),
                                source: updatedSource,
                                panelFrame: tpl.panelFrame,
                                opacity: tpl.opacity,
                                keepRendering: tpl.keepRendering,
                                cursorDodge: tpl.cursorDodge,
                                privacyMask: tpl.privacyMask,
                                displayMode: tpl.displayMode,
                                watchConfig: tpl.watchConfig,
                                updatedAt: Date()
                            )
                            self.createPinSession(spec: updatedSource, savedRecord: record)
                            restoredCount += 1
                        }
                    }

                case .display, .pinnedDesktop:
                    if snapshot.displays.contains(where: { $0.displayID == tpl.source.displayID }) || !snapshot.displays.isEmpty {
                        let record = PinRecord(
                            id: UUID(),
                            source: tpl.source,
                            panelFrame: tpl.panelFrame,
                            opacity: tpl.opacity,
                            keepRendering: tpl.keepRendering,
                            cursorDodge: tpl.cursorDodge,
                            privacyMask: tpl.privacyMask,
                            displayMode: tpl.displayMode,
                            watchConfig: tpl.watchConfig,
                            updatedAt: Date()
                        )
                        self.createPinSession(spec: tpl.source, savedRecord: record)
                        restoredCount += 1
                    }
                }
            }

            if preset.enableStealth && !self.isStealthEnabled {
                self.toggleStealth()
            }
            if preset.autoOpenStandaloneListen {
                self.bots.compose(template: "meeting")
            }
            if let idx = self.persisted.scenePresets.firstIndex(where: { $0.id == preset.id }) {
                self.persisted.scenePresets[idx].lastUsedAt = Date()
            }
            self.schedulePersist()
            self.scenePresetFeedback = restoredCount > 0
                ? "已展开剧本「\(preset.name)」(\(restoredCount)/\(preset.pins.count) 窗)"
                : "未找到剧本「\(preset.name)」对应的已打开窗口"
        }
    }

    private func recordCoOccurrenceIfChanged() {
        let apps = sessions.map { (bundleID: $0.record.source.bundleID, appName: $0.record.source.appName) }
        let key = SceneCoOccurrenceTracker.canonicalKey(for: apps.map(\.bundleID))
        if key != lastRecordedComboKey {
            lastRecordedComboKey = key
            if key != nil {
                SceneCoOccurrenceTracker.recordActiveCombo(apps: apps, state: &persisted.coOccurrenceState)
                schedulePersist()
            }
        }
        refreshSceneSuggestion()
    }

    private func refreshSceneSuggestion() {
        pendingSceneSuggestion = SceneCoOccurrenceTracker.nextSuggestion(
            state: persisted.coOccurrenceState,
            existingPresets: persisted.scenePresets,
            threshold: 3
        )
    }

    // MARK: - Module 5.3: Dock 常驻 / 菜单栏托管 / Ed25519 离线授权 / 更新检查

    public func setDockPresenceMode(_ mode: DockPresenceMode) {
        persisted.dockPresenceMode = mode
        refreshDockActivationPolicy()
        schedulePersist()
    }

    public func hideToMenuBarOnly() {
        setDockPresenceMode(.menuBarOnly)
    }

    public func showInDockPermanently() {
        setDockPresenceMode(.alwaysInDock)
    }

    public func refreshDockActivationPolicy() {
        guard let app = NSApp else { return }
        let target: NSApplication.ActivationPolicy
        if isSmokeTestLaunch {
            target = .accessory
        } else {
            switch persisted.dockPresenceMode {
            case .alwaysInDock:
                target = .regular
            case .dockWhenWindowOpen:
                let hasStandardWindow = homeWindowController.isOpen || permissionGuideWindow.isOpen
                target = hasStandardWindow ? .regular : .accessory
            case .menuBarOnly:
                target = .accessory
            }
        }
        if app.activationPolicy() != target {
            app.setActivationPolicy(target)
        }
        isDockVisible = (target == .regular)
    }

    public func handleDockIconReopen(hasVisibleWindows: Bool) {
        if !canUseMainFeatures || launchUpdate != nil {
            openMainHome()
            return
        }
        if arePinsHidden {
            toggleAllVisibility()
            return
        }
        if homeWindowController.isOpen {
            openMainHome(section: .bots)
            return
        }
        if persisted.openHomeOnLaunch {
            openMainHome(section: .bots)
            return
        }
        openMainHome(section: .bots)
    }

    public var isDistractionFreeSessionActive: Bool {
        listenHubStore.activeListeningCount > 0
            || isStealthEnabled
            || (companionController?.openuuClientConnected ?? false)
            || isPrivacyCurtainActive
    }

    public var updateBannerVisibility: UpdateBannerVisibility {
        guard case .updateAvailable(let item) = updateCheckOutcome else { return .hidden }
        return SilentUpdatePolicy.shouldSurfaceUpdate(
            candidateVersion: item.shortVersion,
            ignoredVersion: persisted.ignoredUpdateVersion,
            isDistractionFreeSessionActive: isDistractionFreeSessionActive,
            sessionDismissed: updateSessionDismissed
        )
    }

    public func setUpdateChannel(_ channel: String) {
        guard requiredUpdate == nil, !isCheckingForUpdates else { return }
        let normalized = channel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "beta" ? "beta" : "stable"
        guard persisted.updateChannel != normalized else { return }
        persisted.updateChannel = normalized
        updateCheckOutcome = nil
        updateSessionDismissed = false
        schedulePersist()
    }

    public func installAvailableUpdate() {
        let release: MacUpdateRelease?
        if let gate = requiredUpdate ?? launchUpdate {
            release = gate
        } else if case .updateAvailable(let selected) = updateCheckOutcome {
            release = selected
        } else {
            release = nil
        }
        guard let release else { return }
        updateInstallFailed = !sparkleUpdater.install(from: release.sparkleFeedURL)
        if updateInstallFailed && canUseMainFeatures && launchUpdate == nil {
            openMainHome(section: .settings, settingsSection: .about)
        }
    }

    public func dismissLaunchUpdate() {
        launchUpdate = nil
        updateInstallFailed = false
        updateSessionDismissed = true
        runPendingStartupPermissionCheckAfterHomeEntered()
    }

    public func checkForUpdatesNow() {
        performUpdateCheck(onLaunch: false)
    }

    private func performUpdateCheck(onLaunch: Bool) {
        guard !isCheckingForUpdates, !isSmokeTestLaunch else { return }
        isCheckingForUpdates = true
        updateInstallFailed = false
        let channel = persisted.updateChannel
        Task { @MainActor [weak self] in
            let outcome = await AppUpdateChecker.checkForUpdates(channel: channel, manual: !onLaunch)
            guard let self else { return }
            let wasRequired = self.requiredUpdate != nil
            switch outcome {
            case .updateAvailable(let release):
                if release.minimumVersion != nil {
                    let wasUsable = self.canUseMainFeatures
                    self.requiredUpdate = release
                    if let data = try? JSONEncoder().encode(release) {
                        UserDefaults.standard.set(data, forKey: Self.requiredUpdateKey)
                    }
                    if wasUsable { self.suspendMainFeaturesForUpdate() }
                } else {
                    self.clearRequiredUpdate()
                    if onLaunch { self.launchUpdate = release }
                }
            case .upToDate:
                self.clearRequiredUpdate()
            case .failed:
                break
            }
            self.updateCheckOutcome = outcome
            self.isCheckingForUpdates = false
            if onLaunch { self.startupUpdateCheckComplete = true }
            if onLaunch || (wasRequired && self.requiredUpdate == nil) {
                self.startMainFeaturesIfAllowed()
            }
        }
    }

    private func clearRequiredUpdate() {
        requiredUpdate = nil
        UserDefaults.standard.removeObject(forKey: Self.requiredUpdateKey)
    }

    private func suspendMainFeaturesForUpdate() {
        hotkeyManager.unregisterAll()
        companionController?.stop()
        if !arePinsHidden {
            restoreVisiblePinsAfterUpdate = true
            toggleAllVisibility()
        }
        sessions.forEach { $0.controller.pauseForSleep() }
        visualScreenPicker.close()
        systemWindowPicker.cancel()
        watchDrawer?.close()
        listenHubDrawer?.close()
        studioDrawer?.close()
        capsuleWormCoordinator?.teardown()
    }

    public func ignoreCurrentUpdateVersion() {
        if case .updateAvailable(let item) = updateCheckOutcome {
            persisted.ignoredUpdateVersion = SilentUpdatePolicy.normalizedVersionTag(item.shortVersion)
            schedulePersist()
        }
    }

    public func dismissUpdateChipForSession() {
        updateSessionDismissed = true
    }

    public func copyPowerBenchmarkReport() -> String {
        let snap = MemoryAndPowerSnapshot.sampleCurrentProcess()
        let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let buildVer = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let report = """
        Tally \(appVer) (\(buildVer)) 功耗与内存基准报告
        - macOS: \(osVer)
        - 监控任务数: \(activePinCount)
        - 物理内存占用 (phys_footprint): \(String(format: "%.1f MB", snap.physicalFootprintMB))
        - 常驻内存 (resident_size): \(String(format: "%.1f MB", snap.residentMemoryMB))
        - 累积空闲唤醒 (ri_pkg_idle_wkups): \(snap.packageIdleWakeups)
        - 累计磁盘写入 (ri_diskio_byteswritten): \(snap.diskBytesWritten) bytes
        - 累计 CPU 时间: \(String(format: "%.2f s", snap.cpuSeconds))
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        return "已复制当前资源与功耗基准报告到剪贴板"
    }
}
