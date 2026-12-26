import AppKit
import DingPinCore
import SwiftUI
import TallySharedUI

@Observable
@MainActor
public final class AppState {
    public var persisted: PersistedAppState
    public var hotkeyBindings: [HotkeyAction: HotkeyBinding]
    public var hotkeyConflicts: [HotkeyAction: HotkeyConflictStatus] = [:]

    let agentHooks = AgentHookCenter()
    public var isStealthEnabled: Bool = false
    public var launchAtLogin: Bool = false
    public var loginItemStatus: LoginItemStatus = .disabled
    public var unlockDaemonStatus: PrivilegedUnlockDaemonStatus = .disabled
    public var unlockDaemonError: String?
    public var languageRevision: Int = 0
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
    public private(set) var keepAwakeAssertionActive: Bool = false

    private let store: CoalescedStore<PersistedAppState>
    private let hotkeyManager = HotkeyManager()
    private let permissionManager = PermissionManager()
    private let loginItemManager = LoginItemManager()
    private let powerManager = PowerManager()

    public let homeWindowController = MainHomeWindowController()
    private let permissionGuideWindow = PermissionGuideWindowController()
    public private(set) var companionController: CompanionController?

    @ObservationIgnored private var cmdCommaMonitor: Any?

    public var hasPlayedLaunchIntro: Bool = false
    public var hasPendingStartupPermissionCheck: Bool = false

    public let studioDrawerState = StudioDrawerState()
    public var studioDrawer: StudioDrawerPanel?

    private let webhookDispatcher = WebhookDispatcher()

    public let keychainStore = KeychainSecretStore()
    public let cloudAccount: CloudAccountManager
    public let sparkleUpdater = SparkleUpdaterCoordinator()

    private var didBootstrap = false
    private var isSmokeTestLaunch = false
    private var isShuttingDown = false
    @ObservationIgnored private var quickPersistTask: Task<Void, Never>?

    public init() {
        LegacyDataMigrator.migrateApplicationSupportIfNeeded()
        let keyStore = KeychainSecretStore()
        self.cloudAccount = CloudAccountManager(
            config: ManagedCloudConfigLoader.current(),
            secretStore: keyStore,
            enableHostSync: true,
            httpRequestHandler: { method, url, headers, body, timeoutMs in
                let res = await ManagedCloudConfigLoader.httpRequest(
                    method: method,
                    url: url,
                    headers: headers,
                    body: body,
                    timeoutMs: timeoutMs
                )
                return CloudHTTPWireResult(status: res.status, body: res.body, error: res.error)
            }
        )

        let stateURL = CoalescedStore<PersistedAppState>.defaultStateFileURL()
        let backingStore = CoalescedStore<PersistedAppState>(fileURL: stateURL, coalesceInterval: 180.0)
        let loaded = backingStore.load() ?? PersistedAppState()

        self.store = backingStore
        self.persisted = loaded
        self.isStealthEnabled = loaded.stealthInScreenShare
        ThemeManager.shared.preset = loaded.visualTheme
        ThemeManager.shared.appearanceMode = loaded.appearanceMode
        L10n.setOverrideLanguage(loaded.appLanguage)
        self.hotkeyBindings = HotkeySpec.deserializeBindings(loaded.hotkeyBindings)
        self.loginItemStatus = loginItemManager.status
        self.launchAtLogin = loginItemManager.isEnabled
        self.unlockDaemonStatus = PrivilegedUnlockService.shared.status
    }

    public func bootstrapIfNeeded(launchArguments: [String] = CommandLine.arguments) {
        guard !didBootstrap else { return }
        didBootstrap = true
        isSmokeTestLaunch = launchArguments.contains("--smoke-test")

        DiagnosticLogger.app.info("Tally Agent bootstrapped (dock=\(self.persisted.dockPresenceMode.rawValue))")

        wireSubcontrollers()
        wireCloudAccountLifecycle()
        refreshDockActivationPolicy()

        if isSmokeTestLaunch {
            applyHotkeys()
            return
        }

        // Always rescue any crash-leftover windows from previous virtual-display or viewport runs,
        // even when autoStartRemoteHost is disabled.
        if permissionManager.hasAccessibilityAccess() {
            ensureCompanionController().rescueCrashLeftoversOnStartup()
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

        if !persisted.hasCompletedInitialAgentSetup || persisted.openHomeOnLaunch || cloudAccount.requiresLoginGate {
            hasPendingStartupPermissionCheck = true
            openMainHome(section: .bots)
        }
        performUpdateCheck(onLaunch: true)
    }

    private func startMainFeaturesIfAllowed() {
        guard canUseMainFeatures else { return }
        applyHotkeys()
        if didStartMainFeatures {
            startRemoteHostOnLaunchIfEnabled()
            return
        }
        didStartMainFeatures = true

        agentHooks.start()
        refreshWatchListenKeepAwake()
        if persisted.studioCapsuleVisible && persisted.studioAutoShowCapsuleOnLaunch {
            showStudioCapsuleCollapsed()
        }
        startRemoteHostOnLaunchIfEnabled()

        if persisted.hasCompletedInitialAgentSetup && !persisted.openHomeOnLaunch && launchUpdate == nil && !homeWindowController.isOpen {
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
        isShuttingDown = true
        if let cmdCommaMonitor {
            NSEvent.removeMonitor(cmdCommaMonitor)
            self.cmdCommaMonitor = nil
        }
        studioDrawer?.close()
        homeWindowController.close()
        permissionGuideWindow.close()
        let cloud = cloudAccount
        Task.detached(priority: .userInitiated) {
            await cloud.notifyHostOfflineNow()
        }
        companionController?.stop(synchronousForShutdown: true)
        agentHooks.stop()
        cloudAccount.stopBackgroundLifecycle()
        hotkeyManager.unregisterAll()
        powerManager.setKeepAwake(false, reason: "shutdown")
        _ = try? store.flushNow()
        DiagnosticLogger.app.info("Tally Agent shutdown complete and persisted state flushed")
    }

    // MARK: - Subcontroller Wiring

    private func wireSubcontrollers() {
        agentHooks.host = self
        hotkeyManager.onAction = { [weak self] action in
            self?.handleHotkeyAction(action)
        }

        powerManager.onSleep = { [weak self] in
            self?.companionController?.remoteDisplayDidSleep()
        }

        powerManager.onWake = { [weak self] in
            guard let self, self.canUseMainFeatures else { return }
            self.companionController?.remoteDisplayDidWake()
        }

        powerManager.onSystemSleep = { [weak self] in
            self?.companionController?.remoteSystemDidSleep()
        }

        powerManager.onSystemWake = { [weak self] in
            guard let self, self.canUseMainFeatures else { return }
            self.companionController?.remoteSystemDidWake()
            self.cloudAccount.refreshAfterSystemWake()
        }

        powerManager.onScreenLockChanged = { [weak self] locked in
            self?.companionController?.remoteScreenLockDidChange(locked)
        }

        powerManager.onScreenParametersChanged = { [weak self] in
            self?.refreshSpatialHUDs()
        }

        MacSystemNotificationNotifier.shared.configureIfPossible()
        MacSystemNotificationNotifier.shared.onOpenHookEvent = { [weak self] eventID in
            guard let self, let item = self.agentHooks.unpinnedAlerts.first(where: { $0.id == eventID }) else { return }
            self.agentHooks.visitUnpinnedAlert(item)
        }

        homeWindowController.onWindowVisibilityChanged = { [weak self] in
            self?.refreshDockActivationPolicy()
        }
        homeWindowController.onWindowClosed = { [weak self] in
            self?.markInitialAgentSetupCompletedIfNeeded()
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

    // MARK: - User Actions & Hotkeys

    public func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .pinPicker:
            openMainHome(section: .bots)
        case .gridAlign, .toggleEdgeDock, .toggleListenHUD, .toggleClothesline:
            break
        case .toggleVisibility:
            toggleCapsuleVisibility()
        case .toggleStealth:
            toggleStealth()
        }
    }

    public func showSettings() {
        openMainHome(section: .settings, settingsSection: .general)
    }

    public func openSettings(initialSection: SettingsSection) {
        openMainHome(section: .settings, settingsSection: initialSection)
    }

    public func ensureCompanionController() -> CompanionController {
        if let existing = companionController { return existing }
        let created = CompanionController(appState: self)
        companionController = created
        return created
    }

    public func openCompanionPanel() {
        guard canUseMainFeatures else { openMainHome(); return }
        let controller = ensureCompanionController()
        controller.refreshNetworkAddresses()
        if !controller.isRunning && !controller.isStarting {
            Task { @MainActor in await controller.start() }
        }
        openMainHome(section: .phoneRemote)
    }

    public func openMainHome(
        section: MainHomeSection = .bots,
        settingsSection: SettingsSection? = nil
    ) {
        homeWindowController.show(
            appState: self,
            section: section,
            settingsSection: settingsSection
        )
    }

    public func setStealthEnabled(_ enabled: Bool) {
        isStealthEnabled = enabled
        persisted.stealthInScreenShare = enabled
        studioDrawer?.setStealthEnabled(enabled)
        schedulePersist()
        DiagnosticLogger.ui.info("Screen-Share Stealth set to \(enabled)")
    }

    public func toggleStealth() {
        setStealthEnabled(!isStealthEnabled)
    }

    // MARK: - Hotkeys, Language, Appearance & Persistence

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
        for action in HotkeyAction.agentShortcutCases {
            if let binding = hotkeyBindings[action] {
                activeOnly[action] = binding
            }
        }
        hotkeyConflicts = hotkeyManager.applyBindings(activeOnly)
    }

    public func refreshLaunchAtLoginStatus() {
        loginItemStatus = loginItemManager.status
        launchAtLogin = loginItemManager.isEnabled
        unlockDaemonStatus = PrivilegedUnlockService.shared.status
    }

    public func refreshUnlockDaemonStatus() {
        unlockDaemonStatus = PrivilegedUnlockService.shared.status
    }

    public func openLoginItemsSettings() {
        loginItemManager.openLoginItemsSettings()
    }

    public func setUnlockDaemonEnabled(_ enabled: Bool) {
        unlockDaemonError = nil
        do {
            let next = try PrivilegedUnlockService.shared.setEnabled(enabled)
            unlockDaemonStatus = next
            if next == .requiresApproval {
                PrivilegedUnlockService.shared.openLoginItemsSettings()
            }
        } catch {
            unlockDaemonStatus = PrivilegedUnlockService.shared.status
            unlockDaemonError = error.localizedDescription
            DiagnosticLogger.app.warning("Unlock daemon toggle failed: \(error.localizedDescription)")
        }
    }

    public func setAutoStartRemoteHost(_ enabled: Bool) {
        persisted.autoStartRemoteHost = enabled
        store.scheduleSave(persisted)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try loginItemManager.setEnabled(enabled)
            refreshLaunchAtLoginStatus()
            if loginItemStatus == .requiresApproval {
                loginItemManager.openLoginItemsSettings()
            }
        } catch {
            refreshLaunchAtLoginStatus()
            DiagnosticLogger.app.warning("Launch at login update failed: \(error.localizedDescription)")
        }
    }

    public func setAppearanceMode(_ mode: AppAppearanceMode) {
        persisted.appearanceMode = mode
        ThemeManager.shared.appearanceMode = mode
        homeWindowController.refreshAppearance()
        refreshSpatialHUDs()
        schedulePersist()
    }

    public func setAppLanguage(_ language: AppLanguage) {
        persisted.appLanguage = language
        L10n.setOverrideLanguage(language)
        languageRevision &+= 1
        schedulePersist()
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

    // MARK: - Permissions (Screen Recording + Accessibility ONLY)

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

    public func requestAllPromptablePermissions() async {
        await permissionManager.requestAllPromptablePermissions()
    }

    public func notificationPermissionState() async -> SimplePermissionState {
        await permissionManager.notificationPermissionState()
    }

    public func speechRecognitionPermissionState() -> SimplePermissionState {
        permissionManager.speechRecognitionPermissionState()
    }

    @discardableResult
    public func requestNotificationPermission() async -> Bool {
        await permissionManager.requestNotificationAccess()
    }

    @discardableResult
    public func requestSpeechRecognitionPermission() async -> Bool {
        await permissionManager.requestSpeechRecognitionAccess()
    }

    public func triggerLocalNetworkPermission() {
        permissionManager.triggerLocalNetworkPromptIfNeeded()
    }

    @discardableResult
    public func copyAITroubleshootPrompt(scenario: String, error: String = "") async -> String {
        refreshLaunchAtLoginStatus()
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let shortVer = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "unknown"
        let buildVer = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        let screenOK = permissionManager.hasScreenRecordingAccess()
        let ax = permissionManager.passthroughPermissionStatus()
        let notifState = await permissionManager.notificationPermissionState()
        let speechState = permissionManager.speechRecognitionPermissionState()
        let inApps = PrivilegedUnlockService.shared.isInstalledInApplications
        let daemonReachable = await Task.detached(priority: .utility) {
            PrivilegedUnlockService.shared.isSocketReachable
        }.value

        var statusLines: [String] = [
            "屏幕录制: \(screenOK ? "已授权" : "未授权")",
            "辅助功能: trusted=\(ax.accessibilityTrusted), postEvent=\(ax.postEventPreflight)",
            "系统通知: \(notifState.rawValue), 语音识别: \(speechState.rawValue)",
            "开机自启: \(loginItemStatus), 锁屏解锁服务: \(unlockDaemonStatus.rawValue) (socket=\(daemonReachable), inApplications=\(inApps))"
        ]
        if let comp = companionController {
            statusLines.append("远控服务: running=\(comp.isRunning), connected=\(comp.openuuClientConnected), link=\(comp.openuuLinkMode.isEmpty ? "idle" : comp.openuuLinkMode), rttMs=\(comp.openuuLinkRTTMs)")
        }
        let snapshot = DiagnosticPromptBuilder.Snapshot(
            platform: "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(arch))",
            appVersion: "Tally Agent \(shortVer) (\(buildVer))",
            scenario: scenario,
            error: error,
            statusLines: statusLines
        )
        let prompt = DiagnosticPromptBuilder.buildPrompt(snapshot, chinese: true)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        return prompt
    }

    public func presentPermissionGuide(
        for scenario: PermissionGuideScenario,
        onContinue: (() -> Void)? = nil
    ) {
        // The compact companion card is 388pt wide; the multi-step permission guide
        // always opens in its own appropriately sized window.
        permissionGuideWindow.show(
            scenario: scenario,
            permissionManager: permissionManager,
            appState: self,
            onContinue: { [weak self] in
                self?.markInitialAgentSetupCompletedIfNeeded(requireIntroPlayed: false)
                onContinue?()
            },
            onClose: {}
        )
    }

    public func markInitialAgentSetupCompletedIfNeeded(requireIntroPlayed: Bool = true) {
        guard CapsuleDockGeometry.shouldMarkInitialSetupCompleted(
            alreadyCompleted: persisted.hasCompletedInitialAgentSetup,
            isShuttingDown: isShuttingDown,
            canUseMainFeatures: canUseMainFeatures,
            hasPendingLaunchUpdate: launchUpdate != nil,
            requiresLoginGate: cloudAccount.requiresLoginGate,
            hasPlayedLaunchIntro: !requireIntroPlayed || hasPlayedLaunchIntro
        ) else {
            return
        }
        persisted.hasCompletedInitialAgentSetup = true
        schedulePersist()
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

    // MARK: - Floating Agent Capsule

    private func ensureStudioDrawer() -> StudioDrawerPanel {
        if let existing = studioDrawer { return existing }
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

    public func showStudioCapsuleCollapsed() {
        guard !isSmokeTestLaunch else { return }
        let shouldAnchor = !studioDrawerState.isVisible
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
        guard CapsuleDockGeometry.shouldWakeCapsuleForAlert(
            isCurrentlyVisible: studioDrawerState.isVisible && studioDrawer != nil,
            userVisiblePreference: persisted.studioCapsuleVisible,
            wakeOnAlertWhenHidden: persisted.studioWakeOnAlertWhenHidden
        ) else {
            return
        }
        if !studioDrawerState.isVisible || studioDrawer == nil {
            showStudioCapsuleCollapsed()
        } else {
            studioDrawer?.orderFrontRegardless()
        }
    }

    public func toggleCapsuleVisibility() {
        if studioDrawerState.isVisible {
            setCapsuleVisible(false)
        } else {
            setCapsuleVisible(true)
        }
    }

    public func setCapsuleVisible(_ visible: Bool) {
        persisted.studioCapsuleVisible = visible
        schedulePersist()
        if visible {
            showStudioCapsuleCollapsed()
        } else {
            studioDrawer?.close()
        }
    }

    public func hideCapsule() {
        setCapsuleVisible(false)
    }

    public func showCapsule() {
        setCapsuleVisible(true)
    }

    // MARK: - Cloud Account Lifecycle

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
        cloudAccount.isHostRunningProvider = { [weak self] in
            self?.companionController?.isRunning == true
        }
        cloudAccount.onCloudAuthContextUpdated = { [weak self] cloudURL, token in
            guard let self else { return }
            self.companionController?.applyCloudAuthContext(cloudURL: cloudURL, accessToken: token)
            if self.cloudAccount.isAuthenticated {
                self.agentHooks.rescanIfNeeded()
                self.markInitialAgentSetupCompletedIfNeeded(requireIntroPlayed: false)
                if self.persisted.studioCapsuleVisible {
                    self.showStudioCapsuleCollapsed()
                }
            }
        }
        cloudAccount.onCloudNetworkConfigUpdated = { [weak self] net in
            self?.companionController?.applyCloudNetworkConfig(net)
        }
        cloudAccount.onCloudSessionCleared = { [weak self] in
            self?.companionController?.clearAllCloudRuntimeAuth()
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
            if let cachedNet = cloudAccount.latestNetworkConfig {
                companionController?.applyCloudNetworkConfig(cachedNet)
            }
        }
        agentHooks.onSessionsChanged = { [weak self] in
            self?.companionController?.pushAgentHooksFeed()
        }
        cloudAccount.startBackgroundLifecycle()
    }

    // MARK: - Agent Alerts, Presence & External Push

    public func sendTestWebhook() async -> Result<String, Error> {
        let sampleRemoteURL = makeExternalRemoteURL()
        return await webhookDispatcher.sendTest(config: persisted.webhookConfig, sampleRemoteURL: sampleRemoteURL)
    }

    func currentHIDIdleSeconds() -> TimeInterval {
        let k = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let m = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let c = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        return max(0, min(k, min(m, c)))
    }

    var isAlertsMutedEffective: Bool {
        if persisted.watchAlertsPaused { return true }
        if let until = persisted.alertsMutedUntil, until > Date() { return true }
        return false
    }

    func muteAlertsFor(minutes: Int) {
        persisted.alertsMutedUntil = Date().addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        schedulePersist()
        refreshSpatialHUDs()
    }

    func resumeAlerts() {
        persisted.watchAlertsPaused = false
        persisted.alertsMutedUntil = nil
        schedulePersist()
        refreshSpatialHUDs()
    }

    func presenceRoutingDecision(forPIDs pids: [Int32], windowID: UInt32?, allowRemote: Bool) -> AlertRoutingDecision {
        let cfg = persisted.agentHookConfig
        let locked = isHostScreenLocked
        var isTargetFocused = false
        if !locked, let frontApp = NSWorkspace.shared.frontmostApplication {
            let frontPID = frontApp.processIdentifier
            if pids.contains(frontPID) {
                if let windowID, windowID != 0, AXIsProcessTrusted(), let focusedID = AXWindowLookup.focusedWindowID(pid: frontPID) {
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
            alertsPaused: isAlertsMutedEffective
        )
        let webhookReady = cfg.botExternalPushEnabled && persisted.webhookConfig.provider != .disabled
        return AlertPresenceRouter.route(snapshot, allowRemote: allowRemote, externalPushConfigured: webhookReady)
    }

    func makeExternalRemoteURL(for pinID: UUID? = nil) -> String? {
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
        agentHooks.unpinnedAlerts.sorted { $0.at > $1.at }
    }

    var totalUnreadCapsuleCount: Int {
        agentHooks.unpinnedAlerts.count
    }

    func visitCapsuleAlert(_ event: ObservationEvent) {
        agentHooks.visitUnpinnedAlert(event)
    }

    func markCapsuleAlertRead(_ event: ObservationEvent) {
        agentHooks.markUnpinnedAlertsRead([event.id])
    }

    func markAllCapsuleAlertsRead() {
        agentHooks.markAllAlertsRead()
    }

    func jumpToLatestCapsuleAlert() {
        if let first = totalUnreadCapsuleAlerts.first {
            visitCapsuleAlert(first)
        } else if let latest = agentHooks.sessions.values.sorted(by: { $0.updatedAt > $1.updatedAt }).first {
            agentHooks.activateSessionWindow(latest)
        }
    }

    func visitSingleCapsuleAlert() -> Bool {
        guard totalUnreadCapsuleCount == 1, let event = totalUnreadCapsuleAlerts.first else { return false }
        visitCapsuleAlert(event)
        return true
    }

    public func refreshSpatialHUDs() {
        if Bundle.main.bundleURL.pathExtension == "app" {
            let unreadTotal = totalUnreadCapsuleCount
            NSApp?.dockTile.badgeLabel = unreadTotal > 0 ? "\(unreadTotal)" : ""
        }
        if !studioDrawerState.isVisible,
           persisted.studioWakeOnAlertWhenHidden,
           totalUnreadCapsuleCount > 0 {
            showStudioCapsuleCollapsed()
        }
        if studioDrawerState.isVisible {
            studioDrawer?.syncAlertsAndLayout()
        }
    }

    // MARK: - Power, Privacy Curtain & Remote Keep-Awake

    public var isHostScreenLocked: Bool {
        PowerManager.queryScreenLocked()
    }

    public var isHostDisplayAsleep: Bool {
        PowerManager.queryDisplayAsleep()
    }

    public var isCloudHighFPSAllowed: Bool {
        guard cloudAccount.isFeatureEnabled, cloudAccount.isAuthenticated else { return true }
        return cloudAccount.entitlementPayload.features.highFPS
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

    public func ensureDisplayAwakeForRemote(timeoutSeconds: Double = 3.0) async -> Bool {
        await powerManager.ensureDisplayAwake(timeoutSeconds: timeoutSeconds)
    }

    public func setManualKeepAwake(_ enabled: Bool) {
        persisted.manualKeepAwakeEnabled = enabled
        refreshWatchListenKeepAwake()
        schedulePersist()
        companionController?.pushHostStatusSnapshot()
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

    public var needsRemoteWindowOrVirtualDisplayRescue: Bool {
        companionController?.needsWindowOrVirtualDisplayRescue ?? false
    }

    public func restoreAllRemoteHostWindows() {
        let controller = ensureCompanionController()
        Task { @MainActor in await controller.restoreAllRemoteHostWindows() }
    }

    public func refreshWatchListenKeepAwake() {
        let manualKeepAwake = persisted.manualKeepAwakeEnabled
        let privacyActive = companionController?.isPrivacyCurtainActive ?? false
        let shouldKeepAwake = manualKeepAwake || privacyActive
        let reason = manualKeepAwake ? "Tally Agent Manual Keep Awake" : "Tally Agent Privacy Curtain"
        powerManager.setKeepAwake(shouldKeepAwake, display: shouldKeepAwake, reason: reason)
        keepAwakeAssertionActive = powerManager.isKeepAwakeActive
    }

    // MARK: - Dock Presence, Diagnostics & Updates

    public func setDockPresenceMode(_ mode: DockPresenceMode) {
        persisted.dockPresenceMode = mode
        refreshDockActivationPolicy()
        schedulePersist()
    }

    public func hideToMenuBarOnly() {
        setDockPresenceMode(.menuBarOnly)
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
        _ = hasVisibleWindows
        openMainHome(section: .bots)
    }

    public var isDistractionFreeSessionActive: Bool {
        isStealthEnabled || (companionController?.openuuClientConnected ?? false) || isPrivacyCurtainActive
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
        companionController?.stop(synchronousForShutdown: true)
        studioDrawer?.close()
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

    public func copyPowerBenchmarkReport() -> String {
        let snap = MemoryAndPowerSnapshot.sampleCurrentProcess()
        let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.1"
        let buildVer = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "20002"
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let report = """
        Tally Agent \(appVer) (\(buildVer)) 功耗与内存基准报告
        - macOS: \(osVer)
        - 已接入 Agent: \(agentHooks.statuses.values.filter { $0 == .installed }.count)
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
