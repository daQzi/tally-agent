import AppKit
import DingPinCore
import SwiftUI

@MainActor
public final class CapsuleWormCoordinator {
    private weak var appState: AppState?
    private weak var studioDrawer: StudioDrawerPanel?
    private weak var clotheslineController: ClotheslineRackController?

    private var engine: CapsuleWormEngine
    private var idleWakeTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var foodPanels: [UInt64: CapsuleWormFoodPanel] = [:]
    private var stealthEnabled: Bool = false
    private var screensAsleep: Bool = false
    private var lastFrameWasActive: Bool = false

    nonisolated(unsafe) private var sleepObserver: NSObjectProtocol?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    nonisolated(unsafe) private var powerObserver: NSObjectProtocol?
    nonisolated(unsafe) private var escLocalMonitor: Any?
    nonisolated(unsafe) private var escGlobalMonitor: Any?

    public init(appState: AppState) {
        self.appState = appState
        self.engine = CapsuleWormEngine(config: appState.persisted.studioCapsuleWormConfig)
        self.stealthEnabled = appState.isStealthEnabled
        installSystemObservers()
    }

    deinit {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
        if let escLocalMonitor { NSEvent.removeMonitor(escLocalMonitor) }
        if let escGlobalMonitor { NSEvent.removeMonitor(escGlobalMonitor) }
    }

    public func bind(
        studioDrawer: StudioDrawerPanel,
        clotheslineController: ClotheslineRackController
    ) {
        self.studioDrawer = studioDrawer
        self.clotheslineController = clotheslineController
        if let track = currentTrack() {
            engine.syncRestAnchor(studioDrawer.state.dockAnchor, track: track)
        }
        refreshConfiguration()
    }

    public func setStealthEnabled(_ enabled: Bool) {
        stealthEnabled = enabled
        for panel in foodPanels.values {
            panel.sharingType = enabled ? .none : .readOnly
        }
    }

    public func refreshConfiguration() {
        guard let appState else { return }
        engine.updateConfig(appState.persisted.studioCapsuleWormConfig)

        if !canAnimateNow() {
            haltActiveMotionAndRestore()
            return
        }

        if engine.phase == .resting && !lastFrameWasActive {
            scheduleIdleWakeIfNeeded()
        } else {
            ensureTickLoopRunning()
        }
    }

    public func triggerEatRoundNow() {
        guard let appState, let studioDrawer else { return }
        if !studioDrawer.state.isVisible {
            appState.showStudioCapsuleCollapsed()
        }
        guard canTriggerInteractiveRound(), let track = currentTrack() else { return }
        if !studioDrawer.state.isMinimized {
            studioDrawer.setMinimized(true)
        }
        engine.syncRestAnchor(studioDrawer.state.dockAnchor, track: track)
        let targets = clotheslineController?.wormTargets() ?? []
        engine.triggerPatrolOrEatRound(track: track, targets: targets, preferEating: !targets.isEmpty)
        idleWakeTask?.cancel()
        idleWakeTask = nil
        ensureTickLoopRunning()
    }

    public func togglePatrolEnabled() {
        guard let appState else { return }
        var config = appState.persisted.studioCapsuleWormConfig
        if config.patrolPace == .off {
            config.patrolPace = .calm
        } else {
            config.patrolPace = .off
        }
        appState.persisted.studioCapsuleWormConfig = config
        appState.schedulePersist()
        refreshConfiguration()
        if config.patrolPace != .off {
            triggerEatRoundNow()
        }
    }

    public func toggleSnakeGame() {
        if engine.isSnakeGameActive {
            stopSnakeGame()
        } else {
            startSnakeGame()
        }
    }

    public func startSnakeGame() {
        guard let appState, let studioDrawer else { return }
        if !studioDrawer.state.isVisible {
            appState.showStudioCapsuleCollapsed()
        }
        guard canTriggerInteractiveRound(), let track = currentTrack() else { return }
        if !studioDrawer.state.isMinimized {
            studioDrawer.setMinimized(true)
        }
        engine.syncRestAnchor(studioDrawer.state.dockAnchor, track: track)
        let targets = clotheslineController?.wormTargets() ?? []
        engine.startSnakeGame(track: track, targets: targets)
        idleWakeTask?.cancel()
        idleWakeTask = nil
        installSnakeGameEscMonitors()
        ensureTickLoopRunning()
    }

    public func stopSnakeGame() {
        guard engine.isSnakeGameActive else { return }
        removeSnakeGameEscMonitors()
        clearAllFoodPanels()
        guard let track = currentTrack() else {
            engine.ejectAllSwallowedAppsImmediately()
            haltActiveMotionAndRestore()
            return
        }
        let allowFree = appState?.persisted.studioCapsuleAllowFreeFloat ?? false
        engine.stopSnakeGame(track: track, displayID: currentDisplayID(), allowFreeFloat: allowFree)
        performSingleStepAndPublish(dt: 0.016)
        haltActiveMotionAndRestore()
        scheduleIdleWakeIfNeeded()
    }

    public func handleWormClicked() {
        if engine.isSnakeGameActive {
            engine.reverseDirection()
            return
        }
        handleUserInteractedWithCapsule()
    }

    public func handleUserInteractedWithRack() {
        guard engine.swallowedAppCount > 0 || engine.activePoppingCount > 0 || engine.phase == .chomping || engine.phase == .stalking else {
            return
        }
        engine.ejectAllSwallowedAppsImmediately()
        clotheslineController?.applyWormReactions([:], superFruitPinID: nil)
        if !engine.isSnakeGameActive {
            haltActiveMotionAndRestore()
            scheduleIdleWakeIfNeeded()
        } else {
            performSingleStepAndPublish(dt: 0.016)
        }
    }

    public func handleUserInteractedWithCapsule() {
        guard !engine.isSnakeGameActive else { return }
        if engine.phase != .resting || lastFrameWasActive {
            engine.ejectAllSwallowedAppsImmediately()
            haltActiveMotionAndRestore()
            scheduleIdleWakeIfNeeded()
        }
    }

    public func handleNewAlert(for pinID: UUID?) {
        if engine.isSnakeGameActive {
            removeSnakeGameEscMonitors()
            clearAllFoodPanels()
        }
        guard let track = currentTrack(),
              let studioDrawer,
              studioDrawer.state.isVisible,
              studioDrawer.state.isMinimized,
              canAnimateNow(),
              appState?.persisted.studioCapsuleWormConfig.alertDashEnabled == true else {
            engine.ejectAllSwallowedAppsImmediately()
            haltActiveMotionAndRestore()
            return
        }
        engine.syncRestAnchor(studioDrawer.state.dockAnchor, track: track)
        let targets = clotheslineController?.wormTargets() ?? []
        engine.triggerAlertDash(targetPinID: pinID, track: track, targets: targets)
        idleWakeTask?.cancel()
        idleWakeTask = nil
        ensureTickLoopRunning()
    }

    public func teardown() {
        idleWakeTask?.cancel()
        idleWakeTask = nil
        tickTask?.cancel()
        tickTask = nil
        removeSnakeGameEscMonitors()
        clearAllFoodPanels()
        engine.ejectAllSwallowedAppsImmediately()
        clotheslineController?.applyWormReactions([:], superFruitPinID: nil)
        studioDrawer?.applyWormRenderFrame(nil)
    }

    // MARK: - Private Loop & Scheduling

    private func canAnimateNow() -> Bool {
        guard let appState else { return false }
        if screensAsleep { return false }
        if ThemeManager.shouldReduceMotion { return false }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        if appState.persisted.studioCapsuleMotionLevel == .off { return false }
        if !studioDrawerStateIsReady() { return false }
        return engine.config.patrolPace != .off || engine.phase != .resting || lastFrameWasActive
    }

    private func canTriggerInteractiveRound() -> Bool {
        guard let appState else { return false }
        return !screensAsleep
            && !ThemeManager.shouldReduceMotion
            && appState.persisted.studioCapsuleMotionLevel != .off
    }

    private func studioDrawerStateIsReady() -> Bool {
        guard let state = studioDrawer?.state else { return false }
        return state.isVisible && state.isMinimized && !state.isDragging
    }

    private func haltActiveMotionAndRestore() {
        tickTask?.cancel()
        tickTask = nil
        lastFrameWasActive = false
        removeSnakeGameEscMonitors()
        clearAllFoodPanels()
        clotheslineController?.applyWormReactions([:], superFruitPinID: nil)
        studioDrawer?.applyWormRenderFrame(nil)
    }

    private func scheduleIdleWakeIfNeeded() {
        idleWakeTask?.cancel()
        idleWakeTask = nil
        guard canAnimateNow(),
              !engine.isSnakeGameActive,
              engine.phase == .resting,
              let delay = engine.nextRandomIdleWakeDelay() else {
            return
        }

        idleWakeTask = Task { @MainActor [weak self] in
            defer { self?.idleWakeTask = nil }
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.beginScheduledPatrolIfAppropriate()
        }
    }

    private func beginScheduledPatrolIfAppropriate() {
        guard canAnimateNow(),
              let appState,
              let studioDrawer,
              engine.phase == .resting,
              !studioDrawer.state.isCapsuleHovered,
              !studioDrawer.state.isAlertPeeking,
              appState.bots.pendingCount == 0,
              let track = currentTrack() else {
            scheduleIdleWakeIfNeeded()
            return
        }

        engine.syncRestAnchor(studioDrawer.state.dockAnchor, track: track)
        let targets = clotheslineController?.wormTargets() ?? []
        engine.triggerPatrolOrEatRound(track: track, targets: targets, preferEating: !targets.isEmpty)
        ensureTickLoopRunning()
    }

    private func ensureTickLoopRunning() {
        guard tickTask == nil else { return }
        tickTask = Task { @MainActor [weak self] in
            var lastTime = ContinuousClock.now
            while let self, !Task.isCancelled {
                let now = ContinuousClock.now
                let dt = min(0.05, Double((now - lastTime).components.seconds) + Double((now - lastTime).components.attoseconds) / 1e18)
                lastTime = now

                let keepRunning = self.performSingleStepAndPublish(dt: dt)
                if !keepRunning {
                    self.tickTask = nil
                    self.scheduleIdleWakeIfNeeded()
                    return
                }

                let sleepMs = self.lastNeedsHighFPS ? 16 : 33
                do {
                    try await Task.sleep(for: .milliseconds(sleepMs))
                } catch {
                    return
                }
            }
        }
    }

    private var lastNeedsHighFPS = false

    @discardableResult
    private func performSingleStepAndPublish(dt: Double) -> Bool {
        guard canAnimateNow(),
              let appState,
              let studioDrawer,
              let track = currentTrack() else {
            engine.ejectAllSwallowedAppsImmediately()
            haltActiveMotionAndRestore()
            return false
        }

        let mouse = NSEvent.mouseLocation
        let hoveringRack = clotheslineController?.model.isHovered == true
        let hoveringWorm = studioDrawer.state.isWormActive
            && (studioDrawer.state.wormRenderFrame?.wormHitRect.insetBy(dx: -6, dy: -6).contains(mouse) == true)
        let turboPressed = engine.isSnakeGameActive && (NSEvent.pressedMouseButtons & 1) != 0

        let presetRadius: CGFloat = switch appState.persisted.studioCapsuleSizePreset {
        case .mini: 9.5
        case .compact: 11.5
        case .cozy: 13.0
        }

        let input = WormStepInput(
            pointerScreenPoint: mouse,
            isPointerHoveringWorm: hoveringWorm,
            isPointerHoveringRack: hoveringRack,
            isTurboPressed: turboPressed,
            baseBodyRadius: presetRadius,
            displayID: currentDisplayID(),
            allowFreeFloat: appState.persisted.studioCapsuleAllowFreeFloat
        )

        let targets = clotheslineController?.wormTargets() ?? []
        let frame = engine.step(dt: dt, track: track, targets: targets, input: input)
        lastNeedsHighFPS = frame.needsHighFrameRate
        lastFrameWasActive = frame.isActive

        // Persist high score or lifetime eaten count when increased
        let persistedWorm = appState.persisted.studioCapsuleWormConfig
        if engine.config.miniGameHighScore > persistedWorm.miniGameHighScore
            || engine.config.lifetimeEatenCount > persistedWorm.lifetimeEatenCount {
            appState.persisted.studioCapsuleWormConfig.miniGameHighScore = max(persistedWorm.miniGameHighScore, engine.config.miniGameHighScore)
            appState.persisted.studioCapsuleWormConfig.lifetimeEatenCount = max(persistedWorm.lifetimeEatenCount, engine.config.lifetimeEatenCount)
            appState.schedulePersist()
        }

        if let settledAnchor = frame.settledAnchor {
            studioDrawer.applyWormSettledAnchor(settledAnchor)
        }

        if frame.isActive {
            studioDrawer.applyWormRenderFrame(frame)
            clotheslineController?.applyWormReactions(
                frame.appReactions,
                superFruitPinID: frame.miniGame?.superFruitPinID
            )
            syncFoodPanels(with: frame.miniGame)
            return true
        } else {
            haltActiveMotionAndRestore()
            return false
        }
    }

    private func syncFoodPanels(with miniGame: WormMiniGameSnapshot?) {
        guard let miniGame else {
            clearAllFoodPanels()
            return
        }
        let activeIDs = Set(miniGame.foods.map(\.id))
        for key in Array(foodPanels.keys) where !activeIDs.contains(key) {
            foodPanels.removeValue(forKey: key)?.close()
        }
        for food in miniGame.foods {
            if let existing = foodPanels[food.id] {
                existing.update(item: food, stealthEnabled: stealthEnabled)
            } else {
                let panel = CapsuleWormFoodPanel(item: food, stealthEnabled: stealthEnabled)
                panel.orderFrontRegardless()
                foodPanels[food.id] = panel
            }
        }
    }

    private func clearAllFoodPanels() {
        for panel in foodPanels.values {
            panel.close()
        }
        foodPanels.removeAll()
    }

    private func currentTrack() -> CapsulePerimeterTrack? {
        guard let screen = targetScreen() else { return nil }
        let mode = appState?.persisted.studioCapsuleWormConfig.trackMode ?? .threeEdgeArch
        return CapsulePerimeterTrack(visibleFrame: screen.visibleFrame, mode: mode)
    }

    private func targetScreen() -> NSScreen? {
        if let storedID = studioDrawer?.state.dockAnchor.displayID,
           let matched = NSScreen.screens.first(where: { displayID(for: $0) == storedID }) {
            return matched
        }
        if let drawer = studioDrawer,
           let intersecting = NSScreen.screens.first(where: { $0.frame.intersects(drawer.frame) }) {
            return intersecting
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func currentDisplayID() -> UInt32? {
        displayID(for: targetScreen())
    }

    private func displayID(for screen: NSScreen?) -> UInt32? {
        guard let screen else { return nil }
        return (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    // MARK: - Esc Key Monitor (Snake Mini-Game Only)

    private func installSnakeGameEscMonitors() {
        guard escLocalMonitor == nil else { return }
        escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated {
                self?.stopSnakeGame()
            }
            return nil
        }
        escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated {
                self?.stopSnakeGame()
            }
        }
    }

    private func removeSnakeGameEscMonitors() {
        if let escLocalMonitor { NSEvent.removeMonitor(escLocalMonitor) }
        if let escGlobalMonitor { NSEvent.removeMonitor(escGlobalMonitor) }
        escLocalMonitor = nil
        escGlobalMonitor = nil
    }

    private func installSystemObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        sleepObserver = ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.screensAsleep = true
                self?.refreshConfiguration()
            }
        }
        wakeObserver = ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.screensAsleep = false
                self?.refreshConfiguration()
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshConfiguration()
            }
        }
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshConfiguration()
            }
        }
    }
}

// MARK: - Lightweight Food Popup Panel (Only during Snake Mini-Game)

@MainActor
private final class CapsuleWormFoodPanel: NSPanel {
    private var currentKind: WormFoodKind
    private var pulsePhase: Double

    init(item: WormFoodItem, stealthEnabled: Bool) {
        self.currentKind = item.kind
        self.pulsePhase = item.pulsePhase
        let rect = Self.frame(for: item)
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        sharingType = stealthEnabled ? .none : .readOnly

        let host = FirstMouseHostingView(
            rootView: CapsuleWormFoodView(kind: item.kind, pulsePhase: item.pulsePhase),
            sizingOptions: []
        )
        contentView = host
    }

    func update(item: WormFoodItem, stealthEnabled: Bool) {
        sharingType = stealthEnabled ? .none : .readOnly
        let target = Self.frame(for: item)
        if abs(frame.origin.x - target.origin.x) >= 0.5 || abs(frame.origin.y - target.origin.y) >= 0.5 {
            setFrameOrigin(target.origin)
        }
        if let host = contentView as? FirstMouseHostingView<CapsuleWormFoodView> {
            currentKind = item.kind
            pulsePhase = item.pulsePhase
            host.rootView = CapsuleWormFoodView(kind: currentKind, pulsePhase: pulsePhase)
        }
    }

    private static func frame(for item: WormFoodItem) -> CGRect {
        let side: CGFloat = 34
        return CGRect(
            x: (item.screenPoint.x - side * 0.5).rounded(),
            y: (item.screenPoint.y - side * 0.5).rounded(),
            width: side,
            height: side
        )
    }
}

private struct CapsuleWormFoodView: View {
    let kind: WormFoodKind
    let pulsePhase: Double

    var body: some View {
        let pulse = 1.0 + 0.14 * sin(pulsePhase)
        ZStack {
            switch kind {
            case .star:
                Circle()
                    .fill(Color(red: 0.98, green: 0.78, blue: 0.24).opacity(0.24))
                    .frame(width: 24, height: 24)
                Image(systemName: "star.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(red: 0.99, green: 0.80, blue: 0.26))
                    .shadow(color: .orange.opacity(0.65), radius: 4)

            case .treat:
                Circle()
                    .fill(Color(red: 0.96, green: 0.42, blue: 0.58).opacity(0.24))
                    .frame(width: 26, height: 26)
                Image(systemName: "fish.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(red: 0.98, green: 0.48, blue: 0.62))
                    .shadow(color: .pink.opacity(0.55), radius: 4)

            case .hazard:
                Circle()
                    .fill(Color(red: 0.94, green: 0.27, blue: 0.27).opacity(0.24))
                    .frame(width: 24, height: 24)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.96, green: 0.34, blue: 0.32))
            }
        }
        .scaleEffect(pulse)
        .frame(width: 34, height: 34)
    }
}
