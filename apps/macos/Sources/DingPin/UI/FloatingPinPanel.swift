import AppKit
import DingPinCore
import SwiftUI

@Observable
@MainActor
final class PinPanelHUDModel {
    let pinID: UUID
    var title: String
    var appName: String
    var bundleID: String
    var windowTitle: String
    var appWindows: [WindowIdentity] = []
    var windowPreviews: [UInt32: NSImage] = [:]
    var displayedWindowID: UInt32?
    var selectAppWindow: ((WindowIdentity, Bool) -> Void)?
    var captureState: CaptureState = .initializing
    var opacity: Double
    var keepRendering: Bool
    var blurMaskEnabled: Bool
    var cursorDodgeEnabled: Bool
    var isZoomed: Bool = false
    var opticalZoomScale: CGFloat = 1.0
    var isStealthEnabled: Bool
    var isAlwaysOnTop: Bool = true
    var showInAllSpaces: Bool = true
    var botAction = "关注"
    var botCount = 0
    var botActive = false
    var botPaused = false
    var botWindowCount = 0
    var canMark = false
    var canShowCue = false
    var isFrozen: Bool = false
    var isHovered: Bool = false
    var showInFrameTopBar: Bool = false
    var showInFrameBottomBar: Bool = false
    var innerCornerRadius: CGFloat = 12.0

    var pinWidth: CGFloat = 420
    var pinHeight: CGFloat = 280
    var maxBottomChromeWidth: CGFloat = 860

    // M2 Watch Sentinel & Hub badge state
    var displayMode: PinDisplayMode
    var watchConfig: WatchRuleConfig
    var aiCallsThisHour: Int = 0
    var isWatchActive: Bool { watchConfig.hasAnyActiveRule }
    var isWatchDrawerSelected: Bool = false
    var unreadWatchAlertCount: Int = 0
    var unreadWatchSeverity: WatchAlertSeverity? = nil
    var unreadWatchHeadline: String? = nil
    var keepDockBadgeVisibleWhenUnread: Bool = true
    var isListenActive: Bool = false
    var snapshotCount: Int = 0
    var activeAlert: WatchAlertEvent?
    var queuedTriageCount: Int = 0

    // M3 Contextual / Per-App Custom Actions & Side Wing Popovers
    var detectedProfile: AppContextProfile
    var customAppProfile: PerAppProfileConfig
    var effectiveProfile: AppContextProfile {
        customAppProfile.overrideProfile ?? detectedProfile
    }
    var activePopoverMode: PinPopoverMode? = nil

    var isAnalyzingAIVision: Bool = false
    var isOCREyedropperActive: Bool = false
    var isMoreMenuOpen: Bool = false
    var isZoomPopoverOpen: Bool = false
    var zoomPopoverCaretOffsetX: CGFloat = 58
    var isDodgingVisual: Bool = false
    var accessibilityPromptReason: String?
    var feedbackToast: String?

    init(
        record: PinRecord,
        alias: String?,
        stealth: Bool,
        initialAppProfile: PerAppProfileConfig? = nil
    ) {
        self.pinID = record.id
        self.title = alias?.isEmpty == false ? alias! : record.source.appName
        self.appName = record.source.appName
        self.bundleID = record.source.bundleID
        self.windowTitle = record.source.windowTitle
        self.opacity = record.opacity
        self.keepRendering = record.keepRendering
        self.blurMaskEnabled = record.privacyMask.isEnabled
        self.cursorDodgeEnabled = record.cursorDodge
        self.isStealthEnabled = stealth
        self.isAlwaysOnTop = record.isAlwaysOnTop
        self.showInAllSpaces = record.showInAllSpaces
        self.pinWidth = record.panelFrame.width
        self.pinHeight = record.panelFrame.height
        self.displayMode = (record.displayMode == .kpiChip) ? .canvas : record.displayMode
        self.watchConfig = record.watchConfig
        let detected = AppContextClassifier.classify(
            bundleID: record.source.bundleID,
            appName: record.source.appName,
            windowTitle: record.source.windowTitle
        ).profile
        self.detectedProfile = detected
        let resolvedProfile = initialAppProfile ?? PerAppProfileConfig(
            bundleID: AppContextClassifier.normalizedAppKey(for: record.source),
            appName: record.source.appName
        )
        self.customAppProfile = resolvedProfile
    }
}

/// Borderless child panel for floating controls, alerts, and quick actions.
@MainActor
private final class PinExternalChromePanel: NSPanel {
    var allowsKeyFocus: Bool = false
    var onHoverChanged: ((Bool) -> Void)?
    var onDidResignKey: (() -> Void)?
    private var chromeTrackingArea: NSTrackingArea?

    init(frame: CGRect, hostingView: NSView, stealthEnabled: Bool) {
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        sharingType = stealthEnabled ? .none : .readOnly

        let root = NSView(frame: CGRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        self.contentView = root

        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = root.bounds
        root.addSubview(hostingView)
        installTrackingArea()
    }

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onDidResignKey?()
    }

    func installTrackingArea() {
        guard let root = contentView else { return }
        if let existing = chromeTrackingArea {
            root.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: root.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        root.addTrackingArea(area)
        chromeTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

/// Non-activating macOS Liquid Glass `NSPanel` (`18pt outer -> 6pt inset -> 12pt inner canvas`)
/// supporting optical pinch-to-zoom, 12px magnetic snap drag, aspect-ratio-locked edge resize,
/// external floating top/bottom toolbars, Cursor Dodge, Screen-Share Stealth (`sharingType = .none`),
/// and AI Visual Sentinel Action Cards.
@MainActor
public final class FloatingPinPanel: NSPanel, NSWindowDelegate {
    private enum HoverRegion {
        case main
        case bottomChrome
        case sideWing
        case zoomPopover
    }

    public let pinID: UUID
    public private(set) var record: PinRecord

    public let canvasView: VideoCanvasView
    private let glassContainer = NSVisualEffectView()
    private let snapStore: AutoSnapDiskStore
    private let hudModel: PinPanelHUDModel
    private var hudHostingView: FirstMouseHostingView<PinHoverHUDView>?
    private var inFrameBottomHostingView: FirstMouseHostingView<PinInFrameBottomBarView>?
    private var alertHostingView: FirstMouseHostingView<PinAlertBannerView>?
    private var sideWingHostingView: FirstMouseHostingView<PinPopoverContainerView>?
    private var zoomPopoverHostingView: FirstMouseHostingView<PinZoomPopoverView>?
    private var bottomChromePanel: PinExternalChromePanel?
    private var sideWingPanel: PinExternalChromePanel?
    private var zoomPopoverPanel: PinExternalChromePanel?

    private var hoverTrackingArea: NSTrackingArea?
    nonisolated(unsafe) private var dodgeAndModifierTimer: Timer?
    nonisolated(unsafe) private var hoverSafetyTimer: Timer?
    nonisolated(unsafe) private var keyMonitor: Any?
    nonisolated(unsafe) private var localMagnifyMonitor: Any?
    nonisolated(unsafe) private var localOutsideClickMonitor: Any?
    nonisolated(unsafe) private var globalOutsideClickMonitor: Any?

    private var isDraggingPanel = false
    private var dragStartMouseLocation: CGPoint = .zero
    private var dragStartPanelOrigin: CGPoint = .zero
    private var isProgrammaticFrameChange = false
    private var isInLiveResize = false
    private var lastAppliedAspectRatio: CGFloat = 0
    private var restingFrameBeforeZoom: CGRect?
    private var isDodgingCurrently = false
    private var isExternallyOrderedOut = false
    private var cornerRadius: CGFloat = 16.0
    private var autoHideChrome: Bool = true
    private var pointerInsideMain = false
    private var pointerInsideBottomChrome = false
    private var pointerInsideSideWing = false
    private var pointerInsideZoomPopover = false
    private var pointerInsideGreenTrafficLight = false
    private var hoverHideTask: Task<Void, Never>?
    private var chromeLayoutRetryTask: Task<Void, Never>?
    private var zoomPopoverDelayTask: Task<Void, Never>?
    private var zoomPopoverHideTask: Task<Void, Never>?
    private var measuredBottomChromeSize: CGSize = .zero
    private var measuredZoomPopoverSize: CGSize = .zero
    private var lastResolvedWingSide: ResolvedEdgeSide?
    private var allowsCanvasKeyFocus = false
    private var toastClearTask: Task<Void, Never>?

    public var siblingFramesProvider: ((UUID) -> [CGRect])?
    public var onRecordUpdated: ((PinRecord) -> Void)?
    private var windowListTask: Task<Void, Never>?

    func configureWindowSelection(_ select: @escaping (WindowIdentity, Bool) -> Void) {
        hudModel.selectAppWindow = select
    }

    private func refreshAppWindows() {
        guard record.source.kind == .window, let id = record.source.windowID else { return }
        let bundle = record.source.bundleID
        windowListTask?.cancel()
        windowListTask = Task { @MainActor [weak self] in
            guard let snapshot = try? await WindowDiscovery.fetchSelectableTargets(bundleID: bundle),
                  !Task.isCancelled, let self, self.record.source.windowID == id else { return }
            let current = snapshot.windows.first { $0.windowID == id }
            self.hudModel.displayedWindowID = id
            self.hudModel.appWindows = snapshot.windows.filter {
                bundle.isEmpty ? $0.processID == current?.processID : $0.bundleID == bundle
            }
            self.hudModel.windowPreviews = [:]
            guard self.hudModel.appWindows.count > 1 else { return }
            let previews = WindowThumbnailCache()
            for window in self.hudModel.appWindows.prefix(12) {
                guard !Task.isCancelled else { return }
                let image = await previews.requestThumbnail(for: window, rawWindow: snapshot.rawWindowsByID[window.id])
                guard !Task.isCancelled, self.record.source.windowID == id else { return }
                if let image {
                    image.size = NSSize(width: 64, height: 64 * image.size.height / image.size.width)
                    self.hudModel.windowPreviews[window.id] = image
                }
            }
        }
    }

    func setBackgroundAppWindow(_ background: Bool) {
        record.backgroundAppWindow = background
        setIndividuallyHidden(background)
    }
    public var onLocateSource: (() -> Void)?
    var onBotAction: ((String) -> Void)?
    private weak var cueRun: BotRun?
    func updateBot(_ run: BotRun?, count: Int) {
        let pin = record.id
        hudModel.botActive = run != nil && run?.finishing == false
        hudModel.botPaused = run?.paused == true
        hudModel.botWindowCount = run?.targets.count ?? 0
        hudModel.botCount = count
        cueRun = hudModel.botActive && run?.profile.mode == "realtime" ? run : nil
        hudModel.canShowCue = cueRun != nil
        hudModel.canMark = run?.profile.screen == true && run?.paused == false && run?.missingPins.contains(pin) == false
        if run?.missingPins.contains(pin) == true { hudModel.botAction = "重选" }
        else if hudModel.botCount > 0 { hudModel.botAction = "提醒" }
        else if hudModel.canShowCue { hudModel.botAction = "实时提示" }
        else if hudModel.canMark && run?.profile.needsNotes == true { hudModel.botAction = "标记画面" }
        else { hudModel.botAction = run == nil ? "关注" : "查看" }
        syncChromeVisibility()
    }
    public var onOpenSource: (() -> Void)?
    public var onReconnectRequested: (() -> Void)?
    public var onCloseRequested: (() -> Void)?
    public var onToggleFreeze: (() -> Void)?
    public var onKeepRenderingToggled: ((Bool) -> Void)?
    public var onWatchConfigSaved: ((WatchRuleConfig, Bool, Bool) -> Void)?
    public var onPerAppProfileSaved: ((PerAppProfileConfig) -> Void)?
    public var onFetchAICallsThisHour: (() -> Int)?
    public var onSnapshotsCleared: (() -> Void)?
    public var onTriggerManualAIAnalysis: (() -> Void)?
    public var onOpenReplayRequested: (() -> Void)?
    public var onDockToEdgeRequested: (() -> Void)?
    public var onDragHoverChanged: ((CGPoint, CGRect, Bool) -> Void)?
    public var onAcknowledgeAlert: ((Bool) -> Void)?
    public var onOCRFullFrame: (() -> Void)?
    public var onFilesDropped: (([String]) -> Void)?
    public var onOCREyedropperSelected: ((CGRect) -> Void)?
    public var onScrollPassthrough: ((CGFloat, CGFloat, Bool, CGPoint, CGRect) -> Void)?
    public var onGrantAccessibilityRequested: (() -> Void)?

    public init(
        record: PinRecord,
        alias: String?,
        stealthEnabled: Bool,
        snapStore: AutoSnapDiskStore = AutoSnapDiskStore(),
        initialAppProfile: PerAppProfileConfig? = nil,
        cornerRadius: CGFloat = 16.0,
        autoHideChrome: Bool = true
    ) {
        var sanitized = record
        if sanitized.displayMode == .kpiChip {
            sanitized.displayMode = .canvas
        }
        if sanitized.panelFrame.width < 180 || sanitized.panelFrame.height < 120 {
            let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let ratio = max(0.25, min(4.0, sanitized.source.effectiveAspectRatio))
            let defaultW: CGFloat = 340.0
            let defaultH = max(120.0, (defaultW / ratio).rounded())
            let candidate = CGRect(
                x: visible.maxX - defaultW - 20,
                y: visible.maxY - defaultH - 20,
                width: defaultW,
                height: defaultH
            )
            sanitized.panelFrame = GridDockManager.clampFrame(candidate, inside: visible)
        }

        self.pinID = sanitized.id
        self.record = sanitized
        self.snapStore = snapStore
        self.cornerRadius = min(max(cornerRadius, 0.0), 18.0)
        self.autoHideChrome = autoHideChrome
        self.canvasView = VideoCanvasView(privacyMask: sanitized.privacyMask)
        self.hudModel = PinPanelHUDModel(
            record: sanitized,
            alias: alias,
            stealth: stealthEnabled,
            initialAppProfile: initialAppProfile
        )
        self.isExternallyOrderedOut = sanitized.backgroundAppWindow

        super.init(
            contentRect: sanitized.panelFrame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: true
        )

        configurePanelWindow(stealthEnabled: stealthEnabled)
        setupConcentricHierarchy()
        wireCanvasCallbacks()
        if !sanitized.backgroundAppWindow {
            ensureVisibleChromeLoaded()
        }
    }

    private func ensureVisibleChromeLoaded() {
        guard hudHostingView == nil else { return }

        var hudView = PinHoverHUDView(model: hudModel)
        let hudHost = FirstMouseHostingView(rootView: hudView, sizingOptions: [])
        hudHost.isHitTestInteractive = false

        var inFrameBottomView = PinInFrameBottomBarView(model: hudModel)
        let inFrameHost = FirstMouseHostingView(rootView: inFrameBottomView, sizingOptions: [])
        inFrameHost.isHitTestInteractive = false

        var alertView = PinAlertBannerView(model: hudModel)
        let alertHost = FirstMouseHostingView(rootView: alertView, sizingOptions: [])

        let bottomPanel = PinExternalChromePanel(
            frame: CGRect(x: frame.minX, y: frame.minY - 38, width: 220, height: 36),
            hostingView: alertHost,
            stealthEnabled: hudModel.isStealthEnabled
        )
        bottomPanel.level = level
        bottomPanel.collectionBehavior = collectionBehavior

        hudView.onResetOpticalZoom = { [weak self] in
            guard let self else { return }
            self.focusCanvasForPinchAndShortcuts()
            self.canvasView.resetZoom(animated: true)
        }
        hudView.onStepOpticalZoom = { [weak self] factor in
            guard let self else { return }
            self.focusCanvasForPinchAndShortcuts()
            self.canvasView.zoomByStep(factor: factor)
        }
        hudView.onToggleOpticalZoom = { [weak self] in
            guard let self else { return }
            self.focusCanvasForPinchAndShortcuts()
            self.canvasView.zoomByStep(factor: 1.8)
        }
        hudView.onDockToEdge = { [weak self] in
            self?.closeZoomPopover()
            self?.closeInspector()
            self?.onDockToEdgeRequested?()
        }
        hudView.onToggleZoom = { [weak self] in
            self?.closeZoomPopover()
            self?.togglePersistentZoom()
        }
        hudView.onGreenDotHoverChanged = { [weak self] hovered in
            self?.handleGreenTrafficLightHoverChanged(hovered)
        }
        hudView.onToggleAlwaysOnTop = { [weak self] in
            guard let self else { return }
            self.setAlwaysOnTop(!self.record.isAlwaysOnTop)
        }
        hudView.onOpenPinSettings = { [weak self] in
            self?.closeZoomPopover()
            self?.hudModel.isMoreMenuOpen = false
            self?.togglePopover(.windowAppearance)
        }
        hudView.onTitleDragTick = { [weak self] in self?.handleTitleDragTick() }
        hudView.onTitleDragEnd = { [weak self] in self?.handleTitleDragEnd() }
        hudView.onClose = { [weak self] in
            self?.closeZoomPopover()
            self?.onCloseRequested?()
        }
        hudHost.rootView = hudView

        inFrameBottomView.onFollow = { [weak self] command in
            self?.setMoreMenuOpen(false)
            if command == "cue" { self?.cueRun?.showCue() }
            else { self?.onBotAction?(command) }
        }
        alertView.onFollow = inFrameBottomView.onFollow
        inFrameBottomView.onLocate = { [weak self] in
            self?.closePopover()
            self?.closeZoomPopover()
            self?.hudModel.isMoreMenuOpen = false
            self?.refreshBottomVisibility()
            self?.syncOutsideClickMonitors()
            self?.onOpenSource?()
        }
        inFrameBottomView.onToggleMoreMenu = { [weak self] in
            guard let self else { return }
            self.closePopover()
            self.closeZoomPopover()
            self.setMoreMenuOpen(!self.hudModel.isMoreMenuOpen)
        }
        inFrameHost.rootView = inFrameBottomView

        alertView.onLocate = { [weak self] in
            self?.closePopover()
            self?.closeZoomPopover()
            self?.hudModel.isMoreMenuOpen = false
            self?.refreshBottomVisibility()
            self?.syncOutsideClickMonitors()
            self?.onLocateSource?()
        }
        alertView.onOpenSnapshots = { [weak self] in
            self?.openPopover(.snapshots)
        }
        alertView.onDone = { [weak self] reDockAndAdvance in
            self?.onAcknowledgeAlert?(reDockAndAdvance)
        }
        alertView.onTriggerManualAIAnalysis = { [weak self] in
            self?.onTriggerManualAIAnalysis?()
        }
        alertView.onDismissMoreMenu = { [weak self] in
            self?.setMoreMenuOpen(false)
        }
        alertView.onOpenReplay = { [weak self] in
            self?.onOpenReplayRequested?()
        }
        alertView.onOCRFullFrame = { [weak self] in
            self?.onOCRFullFrame?()
        }
        alertView.onToggleOCREyedropper = { [weak self] in
            guard let self else { return }
            self.setOCREyedropperActive(!self.hudModel.isOCREyedropperActive)
        }
        alertView.onToggleOpticalZoom = { [weak self] in
            guard let self else { return }
            self.focusCanvasForPinchAndShortcuts()
            if self.hudModel.opticalZoomScale > 1.01 {
                self.canvasView.resetZoom(animated: true)
            } else {
                self.canvasView.zoomByStep(factor: 1.8)
            }
        }
        alertView.onGrantAccessibility = { [weak self] in
            self?.hudModel.accessibilityPromptReason = nil
            self?.refreshBottomVisibility()
            self?.onGrantAccessibilityRequested?()
        }
        alertView.onDismissAccessibilityPrompt = { [weak self] in
            self?.hudModel.accessibilityPromptReason = nil
            self?.refreshBottomVisibility()
        }
        alertView.onPreferredSizeChanged = { [weak self] size in
            self?.handleBottomChromeSizeChanged(size)
        }
        alertHost.rootView = alertView

        bottomPanel.onHoverChanged = { [weak self] hovered in
            self?.handleRegionHoverChanged(.bottomChrome, hovered: hovered)
        }

        bottomPanel.onDidResignKey = { [weak self] in
            guard let self, let panel = self.bottomChromePanel else { return }
            if panel.allowsKeyFocus {
                panel.allowsKeyFocus = false
                self.refreshBottomVisibility()
            }
        }

        hudHost.translatesAutoresizingMaskIntoConstraints = false
        hudHost.wantsLayer = true
        glassContainer.addSubview(hudHost)

        inFrameHost.translatesAutoresizingMaskIntoConstraints = false
        inFrameHost.wantsLayer = true
        glassContainer.addSubview(inFrameHost)

        NSLayoutConstraint.activate([
            hudHost.leadingAnchor.constraint(equalTo: canvasView.leadingAnchor),
            hudHost.trailingAnchor.constraint(equalTo: canvasView.trailingAnchor),
            hudHost.topAnchor.constraint(equalTo: canvasView.topAnchor),
            hudHost.heightAnchor.constraint(equalToConstant: 34),

            inFrameHost.leadingAnchor.constraint(equalTo: canvasView.leadingAnchor),
            inFrameHost.trailingAnchor.constraint(equalTo: canvasView.trailingAnchor),
            inFrameHost.bottomAnchor.constraint(equalTo: canvasView.bottomAnchor),
            inFrameHost.heightAnchor.constraint(equalToConstant: PinInFrameBottomBarView.height)
        ])

        self.hudHostingView = hudHost
        self.inFrameBottomHostingView = inFrameHost
        self.alertHostingView = alertHost
        self.bottomChromePanel = bottomPanel

        updateHoverTracker()
        if localMagnifyMonitor == nil {
            installMagnifyMonitors()
        }
        syncCursorDodgeTimer()
        refreshGlassBorder()
        syncChromeVisibility()
    }

    deinit {
        dodgeAndModifierTimer?.invalidate()
        hoverSafetyTimer?.invalidate()
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localMagnifyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = globalOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    public func setListenActive(_ active: Bool) {
        hudModel.isListenActive = active
    }

    public func setAnalyzingAIVision(_ analyzing: Bool) {
        hudModel.isAnalyzingAIVision = analyzing
    }

    public var currentOpticalZoomScale: CGFloat {
        hudModel.opticalZoomScale
    }

    public override var canBecomeKey: Bool {
        allowsCanvasKeyFocus
    }
    public override var canBecomeMain: Bool { false }

    public override func resignKey() {
        super.resignKey()
        allowsCanvasKeyFocus = false
    }

    private func focusCanvasForPinchAndShortcuts() {
        allowsCanvasKeyFocus = true
        installLocalKeyMonitorIfNeeded()
        NSApp?.activate()
        makeKey()
    }

    public override func orderFrontRegardless() {
        isExternallyOrderedOut = false
        ensureVisibleChromeLoaded()
        super.orderFrontRegardless()
        syncChromeVisibility()
    }

    public override func orderOut(_ sender: Any?) {
        isExternallyOrderedOut = true
        hoverHideTask?.cancel()
        hoverSafetyTimer?.invalidate()
        hoverSafetyTimer = nil
        dodgeAndModifierTimer?.invalidate()
        dodgeAndModifierTimer = nil
        restoreFromDodgeIfNeeded()
        zoomPopoverDelayTask?.cancel()
        zoomPopoverHideTask?.cancel()
        pointerInsideMain = false
        pointerInsideBottomChrome = false
        pointerInsideSideWing = false
        pointerInsideZoomPopover = false
        pointerInsideGreenTrafficLight = false
        hudModel.isHovered = false
        hudModel.showInFrameTopBar = false
        hudModel.showInFrameBottomBar = false
        hudHostingView?.isHitTestInteractive = false
        inFrameBottomHostingView?.isHitTestInteractive = false
        hudModel.isMoreMenuOpen = false
        hudModel.isZoomPopoverOpen = false
        hudModel.activePopoverMode = nil
        sideWingPanel?.allowsKeyFocus = false
        syncOutsideClickMonitors()
        hideChromePanels()
        super.orderOut(sender)
    }

    public override func close() {
        isExternallyOrderedOut = true
        hoverHideTask?.cancel()
        hoverSafetyTimer?.invalidate()
        hoverSafetyTimer = nil
        dodgeAndModifierTimer?.invalidate()
        dodgeAndModifierTimer = nil
        chromeLayoutRetryTask?.cancel()
        zoomPopoverDelayTask?.cancel()
        zoomPopoverHideTask?.cancel()
        toastClearTask?.cancel()
        hudModel.activePopoverMode = nil
        hudModel.isMoreMenuOpen = false
        hudModel.isZoomPopoverOpen = false
        sideWingPanel?.allowsKeyFocus = false
        if let monitor = localMagnifyMonitor {
            NSEvent.removeMonitor(monitor)
            localMagnifyMonitor = nil
        }
        removeOutsideClickMonitors()
        hideChromePanels()
        bottomChromePanel?.close()
        sideWingPanel?.close()
        zoomPopoverPanel?.close()
        super.close()
    }

    private func configurePanelWindow(stealthEnabled: Bool) {
        delegate = self
        level = record.isAlwaysOnTop ? .floating : .normal
        collectionBehavior = record.showInAllSpaces
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        alphaValue = 1.0
        canvasView.alphaValue = CGFloat(record.opacity)
        sharingType = stealthEnabled ? .none : .readOnly
        for child in [bottomChromePanel, sideWingPanel, zoomPopoverPanel].compactMap({ $0 }) {
            child.level = level
            child.collectionBehavior = collectionBehavior
        }
        syncWindowAspectRatioConstraints()
    }

    private static let canvasInset: CGFloat = 6

    private func syncWindowAspectRatioConstraints(refitFrame: Bool = false) {
        let ratio = max(0.25, min(4.0, record.source.effectiveAspectRatio))
        let ratioChanged = abs(ratio - lastAppliedAspectRatio) > 0.005
        guard ratioChanged || refitFrame else { return }
        let hadPreviousRatio = lastAppliedAspectRatio > 0.01
        lastAppliedAspectRatio = ratio
        let padding = Self.canvasInset * 2
        if ratioChanged {
            contentAspectRatio = NSSize(width: ratio, height: 1.0)
            let minW = max(180.0, ((120.0 - padding) * ratio + padding).rounded())
            let minH = max(120.0, ((minW - padding) / ratio + padding).rounded())
            let maxH = min(1400.0, ((1600.0 - padding) / ratio + padding).rounded())
            let maxW = min(1600.0, ((maxH - padding) * ratio + padding).rounded())
            minSize = CGSize(width: minW, height: minH)
            maxSize = CGSize(width: maxW, height: maxH)
        }

        guard (hadPreviousRatio || refitFrame), !isInLiveResize, !inLiveResize,
              restingFrameBeforeZoom == nil, record.displayMode == .canvas,
              abs((frame.width - padding) - (frame.height - padding) * ratio) > 2
        else { return }
        let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let newFrame = GridDockManager.resizedFramePreservingTopAnchor(
            currentFrame: frame,
            targetAspectRatio: ratio,
            minSize: minSize,
            maxSize: maxSize,
            visibleBounds: visible,
            chromePadding: padding
        )
        guard newFrame != frame else { return }
        isProgrammaticFrameChange = true
        setFrame(newFrame, display: true, animate: false)
        isProgrammaticFrameChange = false
        hudModel.pinWidth = frame.width
        hudModel.pinHeight = frame.height
        repositionExternalChromePanels()
        persistCurrentFrame()
    }

    private func setupConcentricHierarchy() {
        let root = NSView(frame: CGRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        contentView = root

        glassContainer.material = .hudWindow
        glassContainer.blendingMode = .behindWindow
        glassContainer.wantsLayer = true
        syncGlassContainerBacking()
        glassContainer.layer?.cornerRadius = cornerRadius
        glassContainer.layer?.masksToBounds = true
        glassContainer.layer?.borderWidth = 1.0
        glassContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        glassContainer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(glassContainer)

        canvasView.layer?.cornerRadius = max(0, cornerRadius - 4)
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        glassContainer.addSubview(canvasView)

        NSLayoutConstraint.activate([
            glassContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            glassContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            glassContainer.topAnchor.constraint(equalTo: root.topAnchor),
            glassContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            // Strict concentric geometry: 18pt outer - 6pt padding = 12pt inner canvas
            canvasView.leadingAnchor.constraint(equalTo: glassContainer.leadingAnchor, constant: Self.canvasInset),
            canvasView.trailingAnchor.constraint(equalTo: glassContainer.trailingAnchor, constant: -Self.canvasInset),
            canvasView.topAnchor.constraint(equalTo: glassContainer.topAnchor, constant: Self.canvasInset),
            canvasView.bottomAnchor.constraint(equalTo: glassContainer.bottomAnchor, constant: -Self.canvasInset)
        ])
    }

    private func wireCanvasCallbacks() {
        canvasView.onRevealSource = { [weak self] in self?.onLocateSource?() }
        canvasView.onOpenSource = { [weak self] in self?.onOpenSource?() }
        canvasView.onReconnectRequested = { [weak self] in self?.onReconnectRequested?() }
        canvasView.onCloseRequested = { [weak self] in self?.onCloseRequested?() }
        canvasView.isWindowZoomedProvider = { [weak self] in
            self?.hudModel.isZoomed ?? false
        }
        canvasView.onRequestExitWindowZoom = { [weak self] in
            self?.setZoomed(false)
        }
        canvasView.onPrivacyMaskChanged = { [weak self] updatedRect in
            guard let self else { return }
            self.record.privacyMask.normalizedRect = updatedRect
            self.record.updatedAt = Date()
            self.onRecordUpdated?(self.record)
        }

        canvasView.onCanvasMouseDown = { [weak self] event in
            guard let self else { return false }
            let localInRoot = self.contentView?.convert(event.locationInWindow, from: nil) ?? .zero
            // Leave outer 9pt edge free for macOS native borderless resize handles
            let edgeMargin: CGFloat = 9
            let b = self.contentView?.bounds ?? .zero
            if localInRoot.x <= edgeMargin ||
               localInRoot.x >= b.width - edgeMargin ||
               localInRoot.y <= edgeMargin ||
               localInRoot.y >= b.height - edgeMargin {
                return false
            }
            self.isDraggingPanel = true
            self.dragStartMouseLocation = NSEvent.mouseLocation
            self.dragStartPanelOrigin = self.frame.origin
            return true
        }

        canvasView.onCanvasMouseDragged = { [weak self] _ in
            guard let self, self.isDraggingPanel else { return }
            let current = NSEvent.mouseLocation
            let dx = current.x - self.dragStartMouseLocation.x
            let dy = current.y - self.dragStartMouseLocation.y
            let proposed = CGRect(
                x: self.dragStartPanelOrigin.x + dx,
                y: self.dragStartPanelOrigin.y + dy,
                width: self.frame.width,
                height: self.frame.height
            )
            let visible = (self.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let siblings = self.siblingFramesProvider?(self.pinID) ?? []
            let snapped = GridDockManager.snapFrame(proposed, visibleScreenFrame: visible, siblingFrames: siblings)
            self.isProgrammaticFrameChange = true
            self.setFrameOrigin(snapped.origin)
            self.isProgrammaticFrameChange = false
            self.onDragHoverChanged?(current, self.frame, true)
        }

        canvasView.onCanvasMouseUp = { [weak self] _ in
            guard let self, self.isDraggingPanel else { return }
            self.isDraggingPanel = false
            self.repositionExternalChromePanels()
            self.persistCurrentFrame()
            self.onDragHoverChanged?(NSEvent.mouseLocation, self.frame, false)
        }
        canvasView.onFilesDropped = { [weak self] paths in
            self?.onFilesDropped?(paths)
        }
        canvasView.onOCREyedropperRectSelected = { [weak self] roi in
            self?.hudModel.isOCREyedropperActive = false
            self?.onOCREyedropperSelected?(roi)
        }
        canvasView.onScrollPassthrough = { [weak self] dy, dx, isPrecise, pt, bounds in
            self?.onScrollPassthrough?(dy, dx, isPrecise, pt, bounds)
        }
        canvasView.onZoomScaleChanged = { [weak self] scale in
            guard let self else { return }
            self.hudModel.opticalZoomScale = scale
            if self.hudModel.isHovered || self.hudModel.isZoomed {
                self.refreshBottomVisibility()
            }
        }
        canvasView.onCanvasSingleTapFocus = { [weak self] in
            self?.focusCanvasForPinchAndShortcuts()
        }
    }

    private func handleTitleDragTick() {
        if !isDraggingPanel {
            isDraggingPanel = true
            dragStartMouseLocation = NSEvent.mouseLocation
            dragStartPanelOrigin = frame.origin
            return
        }
        let current = NSEvent.mouseLocation
        let dx = current.x - dragStartMouseLocation.x
        let dy = current.y - dragStartMouseLocation.y
        let proposed = CGRect(
            x: dragStartPanelOrigin.x + dx,
            y: dragStartPanelOrigin.y + dy,
            width: frame.width,
            height: frame.height
        )
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let siblings = siblingFramesProvider?(pinID) ?? []
        let snapped = GridDockManager.snapFrame(proposed, visibleScreenFrame: visible, siblingFrames: siblings)
        isProgrammaticFrameChange = true
        setFrameOrigin(snapped.origin)
        isProgrammaticFrameChange = false
        onDragHoverChanged?(current, frame, true)
    }

    private func handleTitleDragEnd() {
        guard isDraggingPanel else { return }
        isDraggingPanel = false
        repositionExternalChromePanels()
        persistCurrentFrame()
        onDragHoverChanged?(NSEvent.mouseLocation, frame, false)
    }


    private func updateHoverTracker() {
        guard let root = contentView else { return }
        if let existing = hoverTrackingArea {
            root.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: root.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        root.addTrackingArea(area)
        hoverTrackingArea = area
    }

    private func installMagnifyMonitors() {
        localMagnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .smartMagnify:
                return self.handleMonitorMagnifyEvent(
                    isSmartMagnify: true,
                    magnification: 0,
                    phaseRaw: event.phase.rawValue,
                    timestamp: event.timestamp
                ) ? nil : event
            case .magnify:
                return self.handleMonitorMagnifyEvent(
                    isSmartMagnify: false,
                    magnification: event.magnification,
                    phaseRaw: event.phase.rawValue,
                    timestamp: event.timestamp
                ) ? nil : event
            case .scrollWheel:
                let isSynthetic = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == VideoCanvasView.syntheticEventTag
                return self.handleMonitorScrollEvent(
                    deltaY: event.scrollingDeltaY,
                    deltaX: event.scrollingDeltaX,
                    rawDeltaY: event.deltaY,
                    isPrecise: event.hasPreciseScrollingDeltas,
                    isDirectionInverted: event.isDirectionInvertedFromDevice,
                    modifierRaw: event.modifierFlags.rawValue,
                    phaseRaw: event.phase.rawValue,
                    momentumPhaseRaw: event.momentumPhase.rawValue,
                    timestamp: event.timestamp,
                    isSyntheticTag: isSynthetic
                ) ? nil : event
            default:
                return event
            }
        }
    }

    @discardableResult
    public func handleForwardedGlobalMonitorEvent(
        type: NSEvent.EventType,
        magnification: CGFloat,
        deltaY: CGFloat,
        deltaX: CGFloat,
        rawDeltaY: CGFloat,
        isPrecise: Bool,
        isDirectionInverted: Bool,
        modifierRaw: UInt,
        phaseRaw: UInt,
        momentumPhaseRaw: UInt,
        timestamp: TimeInterval,
        isSyntheticTag: Bool
    ) -> Bool {
        switch type {
        case .smartMagnify:
            return handleMonitorMagnifyEvent(
                isSmartMagnify: true,
                magnification: 0,
                phaseRaw: phaseRaw,
                timestamp: timestamp
            )
        case .magnify:
            return handleMonitorMagnifyEvent(
                isSmartMagnify: false,
                magnification: magnification,
                phaseRaw: phaseRaw,
                timestamp: timestamp
            )
        case .scrollWheel:
            return handleMonitorScrollEvent(
                deltaY: deltaY,
                deltaX: deltaX,
                rawDeltaY: rawDeltaY,
                isPrecise: isPrecise,
                isDirectionInverted: isDirectionInverted,
                modifierRaw: modifierRaw,
                phaseRaw: phaseRaw,
                momentumPhaseRaw: momentumPhaseRaw,
                timestamp: timestamp,
                isSyntheticTag: isSyntheticTag
            )
        default:
            return false
        }
    }

    private func canvasLocationUnderMouseScreen() -> CGPoint? {
        guard isVisible,
              !ignoresMouseEvents,
              !isExternallyOrderedOut,
              !isInLiveResize,
              !inLiveResize
        else {
            return nil
        }
        let mouseScreen = NSEvent.mouseLocation
        guard frame.contains(mouseScreen) else { return nil }
        guard NSWindow.windowNumber(at: mouseScreen, belowWindowWithWindowNumber: 0) == windowNumber else {
            return nil
        }
        let pointInWindow = convertPoint(fromScreen: mouseScreen)
        let localInCanvas = canvasView.convert(pointInWindow, from: nil)
        guard canvasView.bounds.contains(localInCanvas) else { return nil }
        return localInCanvas
    }

    private func handleMonitorMagnifyEvent(
        isSmartMagnify: Bool,
        magnification: CGFloat,
        phaseRaw: UInt,
        timestamp: TimeInterval
    ) -> Bool {
        guard let localInCanvas = canvasLocationUnderMouseScreen() else { return false }
        if isSmartMagnify {
            canvasView.applySmartMagnify(anchorInCanvas: localInCanvas, timestamp: timestamp)
        } else {
            canvasView.applyMagnify(
                delta: magnification,
                phase: NSEvent.Phase(rawValue: phaseRaw),
                anchorInCanvas: localInCanvas,
                timestamp: timestamp
            )
        }
        return true
    }

    private func handleMonitorScrollEvent(
        deltaY: CGFloat,
        deltaX: CGFloat,
        rawDeltaY: CGFloat,
        isPrecise: Bool,
        isDirectionInverted: Bool,
        modifierRaw: UInt,
        phaseRaw: UInt,
        momentumPhaseRaw: UInt,
        timestamp: TimeInterval,
        isSyntheticTag: Bool
    ) -> Bool {
        guard let localInCanvas = canvasLocationUnderMouseScreen() else { return false }
        return canvasView.handleTrackpadOrWheelScroll(
            deltaY: deltaY,
            deltaX: deltaX,
            rawDeltaY: rawDeltaY,
            isPrecise: isPrecise,
            isDirectionInvertedFromDevice: isDirectionInverted,
            modifiers: NSEvent.ModifierFlags(rawValue: modifierRaw),
            phase: NSEvent.Phase(rawValue: phaseRaw),
            momentumPhase: NSEvent.Phase(rawValue: momentumPhaseRaw),
            anchorInCanvas: localInCanvas,
            timestamp: timestamp,
            isSyntheticTag: isSyntheticTag
        )
    }

    public override func mouseEntered(with event: NSEvent) {
        guard !isInLiveResize && !inLiveResize else { return }
        handleRegionHoverChanged(.main, hovered: true)
    }

    public override func mouseExited(with event: NSEvent) {
        guard !isInLiveResize && !inLiveResize else { return }
        handleRegionHoverChanged(.main, hovered: false)
    }

    private var hasSideWingOpen: Bool {
        hudModel.activePopoverMode != nil
    }

    private var isAnyRegionHovered: Bool {
        pointerInsideMain ||
            pointerInsideBottomChrome ||
            pointerInsideSideWing ||
            pointerInsideZoomPopover
    }

    private func handleRegionHoverChanged(_ region: HoverRegion, hovered: Bool) {
        switch region {
        case .main: pointerInsideMain = hovered
        case .bottomChrome: pointerInsideBottomChrome = hovered
        case .sideWing: pointerInsideSideWing = hovered
        case .zoomPopover:
            pointerInsideZoomPopover = hovered
            if hovered {
                zoomPopoverHideTask?.cancel()
                zoomPopoverHideTask = nil
            } else {
                scheduleZoomPopoverHideIfNeeded()
            }
        }

        if hovered {
            hoverHideTask?.cancel()
            hoverHideTask = nil
            if !hudModel.isHovered {
                refreshAppWindows()
                hudModel.isHovered = true
                refreshBottomVisibility()
                installLocalKeyMonitorIfNeeded()
            }
            if region == .main {
                syncCursorDodgeTimer()
            }
            syncHoverSafetyTimer()
        } else {
            if region == .main && !isDodgingCurrently {
                syncCursorDodgeTimer()
            }
            if !isAnyRegionHovered {
                scheduleHoverHideIfPointerStillOutside()
            }
        }
    }

    private func handleGreenTrafficLightHoverChanged(_ hovered: Bool) {
        pointerInsideGreenTrafficLight = hovered
        zoomPopoverDelayTask?.cancel()
        zoomPopoverDelayTask = nil

        if hovered {
            zoomPopoverHideTask?.cancel()
            zoomPopoverHideTask = nil
            guard !hudModel.isZoomPopoverOpen else { return }
            zoomPopoverDelayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(240))
                guard let self, !Task.isCancelled, self.pointerInsideGreenTrafficLight else { return }
                self.openZoomPopover()
            }
        } else {
            scheduleZoomPopoverHideIfNeeded()
        }
    }

    @discardableResult
    private func ensureSideWingPanel() -> PinExternalChromePanel {
        if let existing = sideWingPanel {
            return existing
        }
        let sideWingView = PinPopoverContainerView(
            model: hudModel,
            snapStore: snapStore,
            onOpacityChanged: { [weak self] val in
                self?.setOpacity(val)
            },
            onKeepRenderingChanged: { [weak self] enabled in
                self?.setKeepRendering(enabled)
            },
            onBlurMaskChanged: { [weak self] enabled in
                self?.setBlurMaskEnabled(enabled)
            },
            onCursorDodgeChanged: { [weak self] enabled in
                self?.setCursorDodgeEnabled(enabled)
            },
            onLocateSource: { [weak self] in
                self?.closePopover()
                self?.onLocateSource?()
            },
            onClearSnapshots: { [weak self] in
                guard let self else { return }
                self.hudModel.snapshotCount = 0
                self.onSnapshotsCleared?()
            },
            onSwitchMode: { [weak self] mode in
                self?.openPopover(mode)
            },
            onClose: { [weak self] in
                self?.closePopover()
            }
        )
        let hosting = FirstMouseHostingView(rootView: sideWingView, sizingOptions: [])
        let panel = PinExternalChromePanel(
            frame: CGRect(x: frame.maxX + 10, y: frame.minY, width: 360, height: 480),
            hostingView: hosting,
            stealthEnabled: hudModel.isStealthEnabled
        )
        panel.level = level
        panel.collectionBehavior = collectionBehavior
        panel.sharingType = sharingType
        panel.onHoverChanged = { [weak self] hovered in
            self?.handleRegionHoverChanged(.sideWing, hovered: hovered)
        }
        sideWingHostingView = hosting
        sideWingPanel = panel
        return panel
    }

    @discardableResult
    private func ensureZoomPopoverPanel() -> PinExternalChromePanel {
        if let existing = zoomPopoverPanel {
            return existing
        }
        var zoomView = PinZoomPopoverView(model: hudModel)
        zoomView.onSelectSnapPreset = { [weak self] preset in
            self?.closeZoomPopover()
            self?.applyWindowSnapPreset(preset)
        }
        zoomView.onSelectOpticalScale = { [weak self] scale in
            guard let self else { return }
            self.closeZoomPopover()
            self.focusCanvasForPinchAndShortcuts()
            self.canvasView.setOpticalZoomScale(scale, animated: true)
        }
        zoomView.onDockToEdge = { [weak self] in
            self?.closeZoomPopover()
            self?.closePopover()
            self?.onDockToEdgeRequested?()
        }
        zoomView.onClose = { [weak self] in
            self?.closeZoomPopover()
            self?.onCloseRequested?()
        }
        zoomView.onPreferredSizeChanged = { [weak self] size in
            self?.handleZoomPopoverSizeChanged(size)
        }
        let hosting = FirstMouseHostingView(rootView: zoomView, sizingOptions: [])
        let panel = PinExternalChromePanel(
            frame: CGRect(x: frame.minX, y: frame.maxY - 260, width: 252, height: 270),
            hostingView: hosting,
            stealthEnabled: hudModel.isStealthEnabled
        )
        panel.level = level
        panel.collectionBehavior = collectionBehavior
        panel.sharingType = sharingType
        panel.onHoverChanged = { [weak self] hovered in
            self?.handleRegionHoverChanged(.zoomPopover, hovered: hovered)
        }
        zoomPopoverHostingView = hosting
        zoomPopoverPanel = panel
        return panel
    }

    private func openZoomPopover() {
        guard !isDodgingCurrently, !isExternallyOrderedOut else { return }
        _ = ensureZoomPopoverPanel()
        hudModel.isMoreMenuOpen = false
        hudModel.isZoomPopoverOpen = true
        installLocalKeyMonitorIfNeeded()
        syncOutsideClickMonitors()
        refreshBottomVisibility()
    }

    private func closeZoomPopover() {
        zoomPopoverDelayTask?.cancel()
        zoomPopoverDelayTask = nil
        zoomPopoverHideTask?.cancel()
        zoomPopoverHideTask = nil
        pointerInsideZoomPopover = false
        guard hudModel.isZoomPopoverOpen else { return }
        hudModel.isZoomPopoverOpen = false
        syncOutsideClickMonitors()
        refreshBottomVisibility()
    }

    private func scheduleZoomPopoverHideIfNeeded() {
        zoomPopoverHideTask?.cancel()
        guard hudModel.isZoomPopoverOpen else { return }
        zoomPopoverHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            guard let self, !Task.isCancelled else { return }
            let mouse = NSEvent.mouseLocation
            let insidePopover = (self.zoomPopoverPanel?.isVisible == true) &&
                (self.zoomPopoverPanel?.frame.insetBy(dx: -6, dy: -8).contains(mouse) == true)
            if !self.pointerInsideGreenTrafficLight && !insidePopover {
                self.closeZoomPopover()
            }
        }
    }

    private func scheduleHoverHideIfPointerStillOutside() {
        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled else { return }
            if NSEvent.pressedMouseButtons != 0 {
                self.scheduleHoverHideIfPointerStillOutside()
                return
            }
            let mouse = NSEvent.mouseLocation
            // Bridge vertical and side gaps so pointer traversal from pin canvas to external bars never flickers off
            let bridgedMainFrame = self.frame.insetBy(dx: -6, dy: -8)
            let stillInsideMain = bridgedMainFrame.contains(mouse)
            let stillInsideBottom = (self.bottomChromePanel?.isVisible == true) && (self.bottomChromePanel?.frame.insetBy(dx: -4, dy: -8).contains(mouse) == true)
            let stillInsideSideWing = (self.sideWingPanel?.isVisible == true) && (self.sideWingPanel?.frame.insetBy(dx: -10, dy: 0).contains(mouse) == true)
            let stillInsideZoomPopover = (self.zoomPopoverPanel?.isVisible == true) && (self.zoomPopoverPanel?.frame.insetBy(dx: -6, dy: -8).contains(mouse) == true)

            self.pointerInsideMain = self.frame.contains(mouse)
            self.pointerInsideBottomChrome = stillInsideBottom
            self.pointerInsideSideWing = stillInsideSideWing
            self.pointerInsideZoomPopover = stillInsideZoomPopover

            if self.hasSideWingOpen || self.hudModel.isZoomPopoverOpen {
                return
            }
            if !self.isAnyRegionHovered && stillInsideMain {
                self.scheduleHoverHideIfPointerStillOutside()
                return
            }

            if !self.isAnyRegionHovered {
                self.completeHoverExit()
            }
        }
    }

    private func completeHoverExit() {
        hoverSafetyTimer?.invalidate()
        hoverSafetyTimer = nil
        pointerInsideMain = false
        pointerInsideBottomChrome = false
        pointerInsideSideWing = false
        pointerInsideZoomPopover = false
        pointerInsideGreenTrafficLight = false
        hudModel.isHovered = false
        hudModel.showInFrameTopBar = false
        hudModel.showInFrameBottomBar = false
        hudHostingView?.isHitTestInteractive = false
        inFrameBottomHostingView?.isHitTestInteractive = false
        hudModel.isMoreMenuOpen = false
        closeZoomPopover()
        canvasView.cancelActiveScrollGesture()
        syncChromeVisibility()
        syncOutsideClickMonitors()
        if !hudModel.isZoomed, let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        syncCursorDodgeTimer()
    }

    private func syncHoverSafetyTimer() {
        let shouldRun = (hudModel.isHovered || pointerInsideMain || pointerInsideBottomChrome) &&
            autoHideChrome &&
            !isExternallyOrderedOut
        if !shouldRun {
            hoverSafetyTimer?.invalidate()
            hoverSafetyTimer = nil
            return
        }
        guard hoverSafetyTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkHoverSafetyFallback()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverSafetyTimer = timer
    }

    private func checkHoverSafetyFallback() {
        guard hudModel.isHovered || pointerInsideMain || pointerInsideBottomChrome,
              autoHideChrome,
              !isExternallyOrderedOut,
              !isDraggingPanel,
              !isInLiveResize,
              NSEvent.pressedMouseButtons == 0,
              !hasSideWingOpen,
              !hudModel.isZoomPopoverOpen,
              !hudModel.isMoreMenuOpen
        else { return }

        let mouse = NSEvent.mouseLocation
        let inMain = frame.insetBy(dx: -6, dy: -6).contains(mouse)
        let inBottom = (bottomChromePanel?.isVisible == true) && (bottomChromePanel?.frame.insetBy(dx: -4, dy: -4).contains(mouse) == true)
        if !inMain && !inBottom {
            completeHoverExit()
        }
    }

    public func setMoreMenuOpen(_ open: Bool) {
        guard hudModel.isMoreMenuOpen != open else { return }
        hudModel.isMoreMenuOpen = open
        measuredBottomChromeSize = .zero
        refreshBottomVisibility()
        syncOutsideClickMonitors()
    }

    private func installLocalKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                if self.hudModel.isOCREyedropperActive {
                    self.setOCREyedropperActive(false)
                    return nil
                }
                if self.hudModel.isZoomPopoverOpen {
                    self.closeZoomPopover()
                    return nil
                }
                if self.hudModel.isMoreMenuOpen {
                    self.hudModel.isMoreMenuOpen = false
                    self.syncOutsideClickMonitors()
                    self.refreshBottomVisibility()
                    return nil
                }
                if self.hudModel.activePopoverMode != nil {
                    self.closePopover()
                    return nil
                }
                if self.hudModel.isZoomed {
                    self.setZoomed(false)
                    return nil
                }
            }
            return event
        }
    }

    private func syncOutsideClickMonitors() {
        let needsMonitor = hudModel.activePopoverMode != nil ||
            hudModel.isMoreMenuOpen ||
            hudModel.isZoomPopoverOpen

        if needsMonitor {
            guard localOutsideClickMonitor == nil else { return }
            localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                self?.handleLocalOutsideMouseDown(event: event)
                return event
            }
            globalOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.dismissAllTransientPopovers()
                }
            }
        } else {
            removeOutsideClickMonitors()
        }
    }

    private func removeOutsideClickMonitors() {
        if let monitor = localOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            localOutsideClickMonitor = nil
        }
        if let monitor = globalOutsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalOutsideClickMonitor = nil
        }
    }

    private func dismissAllTransientPopovers() {
        var changed = false
        if hudModel.activePopoverMode != nil {
            hudModel.activePopoverMode = nil
            sideWingPanel?.allowsKeyFocus = false
            pointerInsideSideWing = false
            changed = true
        }
        if hudModel.isMoreMenuOpen {
            hudModel.isMoreMenuOpen = false
            changed = true
        }
        if hudModel.isZoomPopoverOpen {
            hudModel.isZoomPopoverOpen = false
            pointerInsideZoomPopover = false
            changed = true
        }
        if changed {
            syncOutsideClickMonitors()
            refreshBottomVisibility()
            scheduleHoverHideIfPointerStillOutside()
        }
    }

    private func handleLocalOutsideMouseDown(event: NSEvent) {
        let hitWin = event.window
        // Never dismiss popovers when interacting with SwiftUI Picker dropdown menu windows
        if let hitWin, hitWin.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
            return
        }

        let localPt = event.locationInWindow
        var changed = false

        if hudModel.activePopoverMode != nil {
            let clickingGearToggle = (hitWin === self) && (localPt.y >= frame.height - 44) && (localPt.x >= frame.width - 54)
            if hitWin !== sideWingPanel && !clickingGearToggle {
                hudModel.activePopoverMode = nil
                sideWingPanel?.allowsKeyFocus = false
                pointerInsideSideWing = false
                changed = true
            }
        }

        if hudModel.isZoomPopoverOpen {
            let clickingTrafficCluster = (hitWin === self) && (localPt.y >= frame.height - 44) && (localPt.x <= 88)
            if hitWin !== zoomPopoverPanel && !clickingTrafficCluster {
                hudModel.isZoomPopoverOpen = false
                pointerInsideZoomPopover = false
                changed = true
            }
        }

        if hudModel.isMoreMenuOpen {
            let clickingMoreToggle = (hitWin === self) && (localPt.y <= 46) && (localPt.x >= frame.width - 96)
            if hitWin !== bottomChromePanel && !clickingMoreToggle {
                hudModel.isMoreMenuOpen = false
                changed = true
            }
        }

        if changed {
            syncOutsideClickMonitors()
            refreshBottomVisibility()
        }
    }

    // MARK: - NSWindowDelegate (Native 120Hz Live Resize via contentAspectRatio)

    public func windowWillStartLiveResize(_ notification: Notification) {
        isInLiveResize = true
        if restingFrameBeforeZoom != nil {
            restingFrameBeforeZoom = nil
            hudModel.isZoomed = false
        }
        hideChromePanels()
    }

    public func windowDidMove(_ notification: Notification) {
        guard !isDraggingPanel && !isInLiveResize && !inLiveResize else { return }
        repositionExternalChromePanels()
    }

    public func windowDidResize(_ notification: Notification) {
        if !isInLiveResize && !inLiveResize {
            repositionExternalChromePanels()
            if !isProgrammaticFrameChange && restingFrameBeforeZoom == nil {
                persistCurrentFrame()
            }
        }
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        isInLiveResize = false
        syncWindowAspectRatioConstraints(refitFrame: true)
        persistCurrentFrame()

        let mouse = NSEvent.mouseLocation
        pointerInsideMain = frame.contains(mouse)
        hudModel.isHovered = isAnyRegionHovered
        refreshBottomVisibility()
        syncCursorDodgeTimer()
    }

    // MARK: - State & Control Updates

    public func updateCaptureState(_ state: CaptureState, spec: PinSourceSpec) {
        record.source = spec
        hudModel.captureState = state
        hudModel.appName = spec.appName
        hudModel.bundleID = spec.bundleID
        hudModel.windowTitle = spec.windowTitle
        hudModel.detectedProfile = AppContextClassifier.classify(
            bundleID: spec.bundleID,
            appName: spec.appName,
            windowTitle: spec.windowTitle
        ).profile
        canvasView.updateCaptureState(state)
        if !isInLiveResize && !inLiveResize {
            syncWindowAspectRatioConstraints()
        }
    }

    public func updatePerAppProfile(_ profile: PerAppProfileConfig?) {
        let resolved = profile ?? PerAppProfileConfig(
            bundleID: AppContextClassifier.normalizedAppKey(for: record.source),
            appName: record.source.appName
        )
        hudModel.customAppProfile = resolved
        repositionExternalChromePanels()
    }

    public func openPopover(_ mode: PinPopoverMode) {
        let wing = ensureSideWingPanel()
        hudModel.aiCallsThisHour = onFetchAICallsThisHour?() ?? 0
        hudModel.isMoreMenuOpen = false
        closeZoomPopover()
        hudModel.activePopoverMode = mode
        wing.allowsKeyFocus = true
        installLocalKeyMonitorIfNeeded()
        syncOutsideClickMonitors()
        refreshBottomVisibility()
    }

    public func togglePopover(_ mode: PinPopoverMode) {
        if hudModel.activePopoverMode == mode {
            closePopover()
        } else {
            openPopover(mode)
        }
    }

    public func closePopover() {
        guard hudModel.activePopoverMode != nil else { return }
        hudModel.activePopoverMode = nil
        sideWingPanel?.allowsKeyFocus = false
        pointerInsideSideWing = false
        syncOutsideClickMonitors()
        refreshBottomVisibility()
        scheduleHoverHideIfPointerStillOutside()
    }

    public func closeInspector() {
        closePopover()
    }

    public func updateAlert(_ alert: WatchAlertEvent?, snapshotCount: Int, queuedCount: Int) {
        hudModel.activeAlert = alert
        hudModel.snapshotCount = snapshotCount
        hudModel.queuedTriageCount = queuedCount
        refreshBottomVisibility()
        refreshGlassBorder()
    }

    public func updateWatchUnreadState(
        count: Int,
        severity: WatchAlertSeverity?,
        headline: String?,
        keepDockVisible: Bool,
        isDrawerSelected: Bool
    ) {
        hudModel.unreadWatchAlertCount = max(0, count)
        hudModel.unreadWatchSeverity = count > 0 ? severity : nil
        hudModel.unreadWatchHeadline = count > 0 ? headline : nil
        hudModel.keepDockBadgeVisibleWhenUnread = keepDockVisible
        hudModel.isWatchDrawerSelected = isDrawerSelected
        refreshBottomVisibility()
        refreshGlassBorder()
    }

    public func showInCanvasDoneToast(_ message: String) {
        showFeedbackToast(message)
    }

    public func showDeliveryOutcome(_ result: QuickActDeliveryResult) {
        switch result {
        case .delivered(_, let msg):
            hudModel.accessibilityPromptReason = nil
            showFeedbackToast(msg)

        case .blockedHighRisk:
            break

        case .needsAccessibilityPermission(let summary):
            hudModel.accessibilityPromptReason = summary
            refreshBottomVisibility()

        case .failed(let msg):
            showFeedbackToast(msg)
        }
    }

    public func showFeedbackToast(_ message: String) {
        hudModel.feedbackToast = message
        refreshBottomVisibility()
        toastClearTask?.cancel()
        toastClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard let self, !Task.isCancelled else { return }
            self.hudModel.feedbackToast = nil
            self.refreshBottomVisibility()
        }
    }

    public func setOCREyedropperActive(_ active: Bool) {
        hudModel.isOCREyedropperActive = active
        canvasView.isOCREyedropperMode = active
    }

    private func handleBottomChromeSizeChanged(_ size: CGSize) {
        guard size.width > 20, size.height > 20 else { return }
        let next = CGSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2)
        guard abs(next.width - measuredBottomChromeSize.width) > 0.5 ||
              abs(next.height - measuredBottomChromeSize.height) > 0.5
        else { return }
        measuredBottomChromeSize = next
        repositionExternalChromePanels()
    }

    private func handleZoomPopoverSizeChanged(_ size: CGSize) {
        let next = CGSize(width: ceil(size.width) + 2, height: ceil(size.height) + 2)
        guard abs(next.width - measuredZoomPopoverSize.width) > 0.5 ||
              abs(next.height - measuredZoomPopoverSize.height) > 0.5
        else { return }
        measuredZoomPopoverSize = next
        repositionExternalChromePanels()
    }

    private func refreshBottomVisibility() {
        syncChromeVisibility()
        chromeLayoutRetryTask?.cancel()
        chromeLayoutRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(24))
            guard let self, !Task.isCancelled else { return }
            self.repositionExternalChromePanels()
        }
    }

    private func syncChromeVisibility() {
        guard !isDodgingCurrently,
              !isExternallyOrderedOut,
              !isInLiveResize,
              !inLiveResize,
              record.displayMode == .canvas,
              let hudHostingView,
              let inFrameBottomHostingView,
              let alertHostingView,
              let bottomChromePanel
        else {
            hideChromePanels()
            return
        }

        repositionExternalChromePanels()

        let showTopOverlay = hudModel.isHovered ||
            hudModel.activePopoverMode != nil ||
            hudModel.isZoomed ||
            hudModel.isZoomPopoverOpen ||
            !autoHideChrome
        hudModel.showInFrameTopBar = showTopOverlay
        hudHostingView.isHitTestInteractive = showTopOverlay

        let hasUnreadDockStay = (hudModel.unreadWatchAlertCount > 0 && hudModel.keepDockBadgeVisibleWhenUnread)
        let showBottomOverlay = hudModel.isHovered ||
            hudModel.activePopoverMode != nil ||
            hudModel.isMoreMenuOpen ||
            hasUnreadDockStay || hudModel.botCount > 0 || hudModel.botAction == "重选" || hudModel.canShowCue ||
            !autoHideChrome
        hudModel.showInFrameBottomBar = showBottomOverlay
        inFrameBottomHostingView.isHitTestInteractive = showBottomOverlay

        // Bottom external panel only surfaces overflow elements (`...` card, permission prompt, toast, or unread micro-hint when bar hidden)
        let hasInteractiveOverflow =
            hudModel.isMoreMenuOpen ||
            hudModel.accessibilityPromptReason != nil ||
            (hudModel.unreadWatchAlertCount > 0 && !showBottomOverlay)
        let hasBottomOverflowContent = hasInteractiveOverflow || hudModel.feedbackToast != nil

        alertHostingView.isHitTestInteractive = hasInteractiveOverflow
        if hasBottomOverflowContent {
            if bottomChromePanel.parent !== self {
                addChildWindow(bottomChromePanel, ordered: .above)
            }
            bottomChromePanel.orderFrontRegardless()
        } else {
            if bottomChromePanel.parent === self {
                removeChildWindow(bottomChromePanel)
            }
            bottomChromePanel.orderOut(nil)
        }

        if hudModel.activePopoverMode != nil {
            let wing = ensureSideWingPanel()
            if wing.parent !== self {
                addChildWindow(wing, ordered: .above)
            }
            wing.orderFrontRegardless()
        } else if let wing = sideWingPanel {
            if wing.parent === self {
                removeChildWindow(wing)
            }
            wing.orderOut(nil)
        }

        if hudModel.isZoomPopoverOpen {
            let pop = ensureZoomPopoverPanel()
            if pop.parent !== self {
                addChildWindow(pop, ordered: .above)
            }
            pop.orderFrontRegardless()
        } else if let pop = zoomPopoverPanel {
            if pop.parent === self {
                removeChildWindow(pop)
            }
            pop.orderOut(nil)
        }
    }

    private func hideChromePanels() {
        hudModel.showInFrameTopBar = false
        hudModel.showInFrameBottomBar = false
        hudHostingView?.isHitTestInteractive = false
        inFrameBottomHostingView?.isHitTestInteractive = false
        for panel in [bottomChromePanel, sideWingPanel, zoomPopoverPanel].compactMap({ $0 }) {
            if panel.parent === self {
                removeChildWindow(panel)
            }
            panel.orderOut(nil)
        }
    }

    private func repositionExternalChromePanels() {
        guard !isDraggingPanel && !isInLiveResize && !inLiveResize else { return }
        guard NSEvent.pressedMouseButtons == 0 else { return }
        guard let alertHostingView, let bottomChromePanel else { return }
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pinFrame = frame
        let gap: CGFloat = 4.0

        if abs(hudModel.pinWidth - pinFrame.width) > 0.5 {
            hudModel.pinWidth = pinFrame.width
        }
        if abs(hudModel.pinHeight - pinFrame.height) > 0.5 {
            hudModel.pinHeight = pinFrame.height
        }

        let bottomExpanded = hudModel.isMoreMenuOpen ||
            hudModel.accessibilityPromptReason != nil ||
            hudModel.unreadWatchAlertCount > 0
        let bottomCap = max(
            bottomExpanded ? 240 : 144,
            min(visible.width - 12, bottomExpanded ? max(pinFrame.width, 260) : pinFrame.width)
        )
        if abs(hudModel.maxBottomChromeWidth - bottomCap) > 1 {
            hudModel.maxBottomChromeWidth = bottomCap
        }

        // 1. Sequoia-style Zoom Popover anchored directly beneath the in-frame top-left Green dot (`🟢`)
        if hudModel.isZoomPopoverOpen {
            let popPanel = ensureZoomPopoverPanel()
            let fallbackPop = zoomPopoverHostingView?.fittingSize ?? CGSize(width: 252, height: 272)
            let rawPopSize: CGSize = (measuredZoomPopoverSize.width > 20 && measuredZoomPopoverSize.height > 20)
                ? measuredZoomPopoverSize
                : CGSize(
                    width: fallbackPop.width.isFinite && fallbackPop.width > 40 ? ceil(fallbackPop.width) + 2 : 252,
                    height: fallbackPop.height.isFinite && fallbackPop.height > 40 ? ceil(fallbackPop.height) + 2 : 272
                )
            let popW = max(252, ceil(rawPopSize.width))
            let popH = max(210, ceil(rawPopSize.height))
            // [🔴][🟡][🟢] sits on in-frame top-left (~60pt from panel minX)
            let greenDotAnchorX = pinFrame.minX + 6 + 54
            let popX = max(visible.minX + 8, min(visible.maxX - popW - 8, (greenDotAnchorX - 48).rounded()))
            let popY = max(visible.minY + 8, (pinFrame.maxY - 6 - 34 - popH - 4).rounded())
            let caretX = max(24, min(popW - 24, greenDotAnchorX - popX))
            if abs(hudModel.zoomPopoverCaretOffsetX - caretX) > 0.5 {
                hudModel.zoomPopoverCaretOffsetX = caretX
            }
            let popFrame = CGRect(x: popX, y: popY, width: popW, height: popH)
            if popPanel.frame != popFrame {
                popPanel.setFrame(popFrame, display: true)
                popPanel.installTrackingArea()
            }
        }

        // 2. Overflow Bottom Panel (only toast / AX prompt / `⋯` expanded card / unread hint)
        let fallbackBottom = alertHostingView.fittingSize
        let rawBottomSize: CGSize = (measuredBottomChromeSize.width > 20 && measuredBottomChromeSize.height > 20)
            ? measuredBottomChromeSize
            : CGSize(
                width: fallbackBottom.width.isFinite && fallbackBottom.width > 20 ? ceil(fallbackBottom.width) + 2 : 214,
                height: fallbackBottom.height.isFinite && fallbackBottom.height > 20 ? ceil(fallbackBottom.height) + 2 : 36
            )
        let bottomW = min(visible.width - 12, max(124, ceil(rawBottomSize.width)))
        let bottomH = min(440, max(34, ceil(rawBottomSize.height)))
        let desiredBottomX: CGFloat
        if hudModel.isMoreMenuOpen {
            desiredBottomX = pinFrame.maxX - Self.canvasInset - PinInFrameBottomBarView.horizontalInset(for: pinFrame.width) - bottomW
        } else if (visible.maxX - pinFrame.maxX) < 8 && bottomW > pinFrame.width {
            desiredBottomX = visible.maxX - bottomW - 4
        } else if (pinFrame.minX - visible.minX) < 8 && bottomW > pinFrame.width {
            desiredBottomX = visible.minX + 4
        } else {
            desiredBottomX = (pinFrame.midX - bottomW / 2.0).rounded()
        }
        let bottomX = max(visible.minX + 4, min(visible.maxX - bottomW - 4, desiredBottomX))

        let belowPin = pinFrame.minY - gap - bottomH
        let aboveButton = pinFrame.minY + Self.canvasInset + PinInFrameBottomBarView.height + gap
        let bottomY: CGFloat
        if hudModel.isMoreMenuOpen && (aboveButton + bottomH <= visible.maxY - 4 || belowPin < visible.minY + 4) {
            bottomY = max(visible.minY + 4, min(visible.maxY - bottomH - 4, aboveButton))
        } else if belowPin >= (visible.minY + 4) {
            bottomY = belowPin
        } else {
            bottomY = min(visible.maxY - bottomH - 4, max(visible.minY + 4, pinFrame.minY + 3))
        }

        let bottomFrame = CGRect(x: bottomX, y: bottomY.rounded(), width: bottomW.rounded(), height: bottomH.rounded())
        if bottomChromePanel.frame != bottomFrame {
            bottomChromePanel.setFrame(bottomFrame, display: true)
            bottomChromePanel.installTrackingArea()
        }

        // 4. Independent Side Wing Popover (uses half-screen opposite-edge rule)
        if let activeMode = hudModel.activePopoverMode {
            let wingPanel = ensureSideWingPanel()
            let sideGap: CGFloat = 10
            let wingW: CGFloat = 360
            let wingH = min(visible.height - 28, activeMode.preferredHeight)
            let wingRes = SideRailGeometryResolver.resolveSideWingOriginX(
                pinFrame: pinFrame,
                wingWidth: wingW,
                sideGap: sideGap,
                visibleScreenFrame: visible,
                previousSide: lastResolvedWingSide,
                hysteresis: 24
            )
            lastResolvedWingSide = wingRes.side
            let wingY = max(visible.minY + 12, min(visible.maxY - wingH - 12, pinFrame.maxY - wingH))
            let wingFrame = CGRect(x: wingRes.originX, y: wingY.rounded(), width: wingW, height: wingH.rounded())
            if wingPanel.frame != wingFrame {
                wingPanel.setFrame(wingFrame, display: true)
                wingPanel.installTrackingArea()
            }
        }
    }

    public func updateAlias(_ alias: String?) {
        hudModel.title = alias?.isEmpty == false ? alias! : record.source.appName
    }

    public func updateWindowTitle(_ title: String) {
        record.source.windowTitle = title
        hudModel.windowTitle = title
    }

    public func setStealthEnabled(_ stealth: Bool) {
        hudModel.isStealthEnabled = stealth
        let type: NSWindow.SharingType = stealth ? .none : .readOnly
        sharingType = type
        bottomChromePanel?.sharingType = type
        sideWingPanel?.sharingType = type
        zoomPopoverPanel?.sharingType = type
    }

    public func updateWatchConfig(_ config: WatchRuleConfig) {
        record.watchConfig = config
        hudModel.watchConfig = config
        refreshGlassBorder()
        record.updatedAt = Date()
        onRecordUpdated?(record)
    }

    public func setDisplayMode(_ mode: PinDisplayMode, persist: Bool = true) {
        let effectiveMode: PinDisplayMode = (mode == .kpiChip) ? .canvas : mode
        let isRestoringCanvas = effectiveMode == .canvas && record.displayMode != .canvas
        record.displayMode = effectiveMode
        hudModel.displayMode = effectiveMode

        canvasView.isHidden = false
        hudHostingView?.isHidden = false
        glassContainer.layer?.cornerRadius = cornerRadius
        canvasView.layer?.cornerRadius = max(0, cornerRadius - 4)

        if frame.width < 180 || frame.height < 120 {
            let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let ratio = max(0.25, min(4.0, record.source.effectiveAspectRatio))
            let restoreW: CGFloat = 340.0
            let restoreH = max(120.0, (restoreW / ratio).rounded())
            let raw = CGRect(
                x: frame.maxX - restoreW,
                y: frame.maxY - restoreH,
                width: restoreW,
                height: restoreH
            )
            let restored = GridDockManager.clampFrame(raw, inside: visible)
            isProgrammaticFrameChange = true
            setFrame(restored, display: true, animate: persist)
            isProgrammaticFrameChange = false
        }
        syncWindowAspectRatioConstraints(refitFrame: isRestoringCanvas)

        refreshBottomVisibility()
        refreshGlassBorder()

        if persist {
            if record.displayMode == .canvas {
                record.panelFrame = frame
            }
            record.updatedAt = Date()
            onRecordUpdated?(record)
        }
    }

    public func animateEntranceIfNeeded() {
        guard !ThemeManager.shouldReduceMotion else {
            alphaValue = 1.0
            return
        }
        alphaValue = 0.0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1.0
        }
    }

    public func refreshThemeAppearance() {
        refreshGlassBorder()
    }

    private func refreshGlassBorder() {
        glassContainer.layer?.removeAnimation(forKey: "dingpin.alertPulse")
        let palette = ThemeManager.shared.palette

        if hudModel.unreadWatchAlertCount > 0 {
            let severity = hudModel.unreadWatchSeverity ?? hudModel.activeAlert?.severity
            let borderColor: NSColor
            let width: CGFloat
            switch severity {
            case .critical:
                borderColor = NSColor(calibratedRed: 0.898, green: 0.282, blue: 0.302, alpha: 0.94)
                width = 1.8
            case .warning:
                borderColor = NSColor.systemOrange.withAlphaComponent(0.90)
                width = 1.6
            case .success:
                borderColor = NSColor.systemGreen.withAlphaComponent(0.85)
                width = 1.4
            case .info, .none:
                borderColor = palette.nsAccent.withAlphaComponent(0.90)
                width = 1.4
            }
            glassContainer.layer?.borderWidth = width
            glassContainer.layer?.borderColor = borderColor.cgColor
        } else if hudModel.isWatchActive {
            glassContainer.layer?.borderWidth = 1.1
            glassContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        } else {
            glassContainer.layer?.borderWidth = 1.0
            glassContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        }
    }

    public func applyFrameProgrammatically(_ newFrame: CGRect, animated: Bool = true) {
        restingFrameBeforeZoom = nil
        hudModel.isZoomed = false
        isProgrammaticFrameChange = true
        setFrame(newFrame, display: true, animate: animated)
        isProgrammaticFrameChange = false
        persistCurrentFrame()
    }

    public func setKeepRendering(_ enabled: Bool) {
        record.keepRendering = enabled
        hudModel.keepRendering = enabled
        record.updatedAt = Date()
        onKeepRenderingToggled?(enabled)
        onRecordUpdated?(record)
    }

    private func syncGlassContainerBacking() {
        let isOpaquePin = record.opacity >= 0.99
        glassContainer.state = isOpaquePin ? .inactive : .active
        glassContainer.layer?.backgroundColor = isOpaquePin
            ? NSColor(calibratedRed: 0.075, green: 0.082, blue: 0.098, alpha: 1.0).cgColor
            : nil
    }

    public func setOpacity(_ value: Double) {
        let clamped = min(max(value, 0.25), 1.0)
        record.opacity = clamped
        hudModel.opacity = clamped
        canvasView.alphaValue = CGFloat(clamped)
        syncGlassContainerBacking()
        record.updatedAt = Date()
        onRecordUpdated?(record)
    }

    public func setCornerRadius(_ radius: CGFloat) {
        let clamped = min(max(radius, 0.0), 18.0)
        cornerRadius = clamped
        let inner = max(0, clamped - 4)
        glassContainer.layer?.cornerRadius = clamped
        canvasView.layer?.cornerRadius = inner
        hudModel.innerCornerRadius = inner
    }

    public func setAutoHideChrome(_ autoHide: Bool) {
        autoHideChrome = autoHide
        syncHoverSafetyTimer()
        syncChromeVisibility()
    }

    public func setFrozen(_ frozen: Bool) {
        hudModel.isFrozen = frozen
        refreshBottomVisibility()
    }

    public func setAlwaysOnTop(_ enabled: Bool) {
        record.isAlwaysOnTop = enabled
        hudModel.isAlwaysOnTop = enabled
        let targetLevel: NSWindow.Level = enabled ? .floating : .normal
        level = targetLevel
        for child in [bottomChromePanel, sideWingPanel, zoomPopoverPanel].compactMap({ $0 }) {
            child.level = targetLevel
        }
        record.updatedAt = Date()
        onRecordUpdated?(record)
    }

    public func setShowInAllSpaces(_ enabled: Bool) {
        record.showInAllSpaces = enabled
        hudModel.showInAllSpaces = enabled
        let behavior: NSWindow.CollectionBehavior = enabled
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            : [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        collectionBehavior = behavior
        for child in [bottomChromePanel, sideWingPanel, zoomPopoverPanel].compactMap({ $0 }) {
            child.collectionBehavior = behavior
        }
        record.updatedAt = Date()
        onRecordUpdated?(record)
    }

    public func setIndividuallyHidden(_ hidden: Bool) {
        if hidden {
            orderOut(nil)
        } else {
            orderFrontRegardless()
        }
    }

    public func applyProportionalScalePercent(_ percent: Double) {
        let clampedPercent = min(max(percent, 20.0), 100.0)
        record.scalePercent = clampedPercent
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cropped = record.source.normalizedCrop.toPointsRect(inSize: record.source.sourceSizePoints)
        let baseW = max(320.0, cropped.width)
        let ratio = max(0.25, min(4.0, record.source.effectiveAspectRatio))
        let targetW = max(minSize.width, min(visible.width - 24, (baseW * clampedPercent / 100.0).rounded()))
        let targetH = max(minSize.height, min(visible.height - 24, (targetW / ratio).rounded()))
        let raw = CGRect(
            x: frame.midX - targetW * 0.5,
            y: frame.midY - targetH * 0.5,
            width: targetW,
            height: targetH
        )
        let snapped = GridDockManager.clampFrame(raw, inside: visible)
        applyFrameProgrammatically(snapped, animated: true)
    }

    public func setBlurMaskEnabled(_ enabled: Bool) {
        record.privacyMask.isEnabled = enabled
        hudModel.blurMaskEnabled = enabled
        canvasView.setPrivacyMask(record.privacyMask)
        record.updatedAt = Date()
        onRecordUpdated?(record)
    }

    public func setCursorDodgeEnabled(_ enabled: Bool) {
        record.cursorDodge = enabled
        hudModel.cursorDodgeEnabled = enabled
        record.updatedAt = Date()
        onRecordUpdated?(record)
        syncCursorDodgeTimer()
    }

    private func applyWindowSnapPreset(_ preset: WindowSnapPreset) {
        if preset == .largeZoom {
            setZoomed(true)
            return
        }
        if preset == .restoreOriginal {
            if restingFrameBeforeZoom != nil {
                setZoomed(false)
            } else {
                canvasView.resetZoom(animated: true)
            }
            return
        }

        if restingFrameBeforeZoom == nil {
            restingFrameBeforeZoom = frame
        }
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let snapped = SideRailGeometryResolver.resolveSnapFrame(
            preset: preset,
            currentFrame: frame,
            restingFrame: restingFrameBeforeZoom,
            aspectRatio: record.source.effectiveAspectRatio,
            visibleScreenFrame: visible
        )
        hudModel.isZoomed = false
        installLocalKeyMonitorIfNeeded()
        isProgrammaticFrameChange = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            self.animator().setFrame(snapped, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isProgrammaticFrameChange = false
                self.repositionExternalChromePanels()
                self.refreshBottomVisibility()
            }
        })
    }

    private func togglePersistentZoom() {
        let shouldZoom = restingFrameBeforeZoom == nil
        if shouldZoom {
            focusCanvasForPinchAndShortcuts()
        }
        setZoomed(shouldZoom)
    }

    private func setZoomed(_ zoomed: Bool) {
        if zoomed {
            guard restingFrameBeforeZoom == nil else { return }
            let resting = frame
            restingFrameBeforeZoom = resting
            hudModel.isZoomed = true
            let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            let expanded = AspectRatioResizer.hoverZoomFrame(
                restingFrame: resting,
                zoomFactor: 1.8,
                visibleScreenFrame: visible,
                margin: 8.0,
                topMargin: 48.0,
                bottomMargin: 64.0
            )
            installLocalKeyMonitorIfNeeded()
            refreshBottomVisibility()
            isProgrammaticFrameChange = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().setFrame(expanded, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.isProgrammaticFrameChange = false
                    let mouse = NSEvent.mouseLocation
                    self.pointerInsideMain = self.frame.contains(mouse)
                    self.hudModel.isHovered = self.isAnyRegionHovered
                    self.refreshBottomVisibility()
                }
            })
        } else if let resting = restingFrameBeforeZoom {
            restingFrameBeforeZoom = nil
            hudModel.isZoomed = false
            isProgrammaticFrameChange = true
            refreshBottomVisibility()
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().setFrame(resting, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.isProgrammaticFrameChange = false
                    let mouse = NSEvent.mouseLocation
                    self.pointerInsideMain = self.frame.contains(mouse)
                    self.hudModel.isHovered = self.isAnyRegionHovered
                    if !self.hudModel.isHovered && !self.hudModel.isZoomed, let monitor = self.keyMonitor {
                        NSEvent.removeMonitor(monitor)
                        self.keyMonitor = nil
                    }
                    self.refreshBottomVisibility()
                }
            })
        }
    }

    private func syncCursorDodgeTimer() {
        let needsTimer = !isExternallyOrderedOut && (
            (record.cursorDodge && (pointerInsideMain || isDodgingCurrently)) ||
            hudModel.isHovered
        )
        if !needsTimer {
            dodgeAndModifierTimer?.invalidate()
            dodgeAndModifierTimer = nil
            restoreFromDodgeIfNeeded()
            return
        }
        guard dodgeAndModifierTimer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.evaluatePointerAndModifierState()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dodgeAndModifierTimer = timer
    }

    private func evaluatePointerAndModifierState() {
        guard !isInLiveResize && !inLiveResize else { return }
        let mouse = NSEvent.mouseLocation
        let flags = NSEvent.modifierFlags
        let insideFrame = frame.contains(mouse)

        guard record.cursorDodge,
              !pointerInsideSideWing,
              !pointerInsideZoomPopover,
              !hasSideWingOpen,
              !hudModel.isZoomPopoverOpen,
              (isDodgingCurrently || !pointerInsideBottomChrome)
        else {
            restoreFromDodgeIfNeeded()
            return
        }

        let hudSafeZone = CGRect(
            x: frame.minX,
            y: frame.maxY - 40,
            width: frame.width,
            height: 40
        )
        let shouldDodge = insideFrame && !hudSafeZone.contains(mouse) && !flags.contains(.command)
        if shouldDodge != isDodgingCurrently {
            isDodgingCurrently = shouldDodge
            hudModel.isDodgingVisual = shouldDodge
            ignoresMouseEvents = shouldDodge
            bottomChromePanel?.ignoresMouseEvents = shouldDodge
            zoomPopoverPanel?.ignoresMouseEvents = shouldDodge
            if shouldDodge {
                hudModel.isMoreMenuOpen = false
                closeZoomPopover()
            } else {
                pointerInsideMain = frame.contains(mouse)
                hudModel.isHovered = isAnyRegionHovered
                syncCursorDodgeTimer()
            }
            syncChromeVisibility()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                self.animator().alphaValue = shouldDodge ? 0.15 : 1.0
            }
        }
    }

    private func restoreFromDodgeIfNeeded() {
        if isDodgingCurrently {
            isDodgingCurrently = false
            hudModel.isDodgingVisual = false
            ignoresMouseEvents = false
            bottomChromePanel?.ignoresMouseEvents = false
            zoomPopoverPanel?.ignoresMouseEvents = false
            alphaValue = 1.0
            let mouse = NSEvent.mouseLocation
            pointerInsideMain = frame.contains(mouse)
            hudModel.isHovered = isAnyRegionHovered
            syncChromeVisibility()
        }
    }

    private func persistCurrentFrame() {
        if record.displayMode == .canvas && restingFrameBeforeZoom == nil && frame.width >= 180 && frame.height >= 120 {
            record.panelFrame = frame
        }
        record.updatedAt = Date()
        onRecordUpdated?(record)
    }
}

struct PinHoverHUDView: View {
    var model: PinPanelHUDModel
    var onResetOpticalZoom: () -> Void = {}
    var onStepOpticalZoom: (CGFloat) -> Void = { _ in }
    var onToggleOpticalZoom: () -> Void = {}
    var onDockToEdge: () -> Void = {}
    var onToggleZoom: () -> Void = {}
    var onGreenDotHoverChanged: (Bool) -> Void = { _ in }
    var onToggleAlwaysOnTop: () -> Void = {}
    var onOpenPinSettings: () -> Void = {}
    var onTitleDragTick: () -> Void = {}
    var onTitleDragEnd: () -> Void = {}
    var onClose: () -> Void = {}

    @State private var isTrafficHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        let chromeVisible = model.showInFrameTopBar
        let showTitleText = model.pinWidth >= 205
        let isCompactTop = model.pinWidth < 260
        let topShape = UnevenRoundedRectangle(
            topLeadingRadius: model.innerCornerRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: model.innerCornerRadius,
            style: .continuous
        )

        HStack(spacing: isCompactTop ? 6 : 8) {
            // Leftmost: macOS native traffic-light order [🔴 Close · 🟡 Dock · 🟢 Zoom (+hover popover)]
            HStack(spacing: isCompactTop ? 5 : 6) {
                TrafficLightDotButton(
                    fillColor: Color(red: 1.0, green: 0.373, blue: 0.341),
                    glyphSymbol: "xmark",
                    showGlyph: isTrafficHovered || model.isZoomPopoverOpen,
                    helpText: "停止监控，保留原窗口",
                    action: onClose
                )

                TrafficLightDotButton(
                    fillColor: Color(red: 0.996, green: 0.737, blue: 0.180),
                    glyphSymbol: "minus",
                    showGlyph: isTrafficHovered || model.isZoomPopoverOpen,
                    helpText: "放回侧边栏",
                    action: onDockToEdge
                )

                TrafficLightDotButton(
                    fillColor: Color(red: 0.157, green: 0.784, blue: 0.251),
                    glyphSymbol: model.isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    showGlyph: isTrafficHovered || model.isZoomPopoverOpen || model.isZoomed,
                    isRingHighlighted: model.isZoomed || model.isZoomPopoverOpen,
                    helpText: "点按切换 1.8× 大窗 · 悬停弹出尺寸与贴靠预设",
                    action: onToggleZoom
                )
                .onHover { hovering in
                    onGreenDotHoverChanged(hovering)
                }
            }
            .padding(.horizontal, isCompactTop ? 5 : 6)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.08), in: Capsule())
            .onHover { isTrafficHovered = $0 }
            .fixedSize()
            .layoutPriority(2)

            // Center: status breathing dot + draggable title + optional frozen badge + flexible drag bar
            HStack(spacing: 6) {
                BreathingDotView(
                    color: model.isFrozen ? Color.orange : statusColor,
                    size: 7,
                    isPulsing: chromeVisible && !model.isFrozen && (model.isWatchActive || model.activeAlert != nil)
                )
                .fixedSize()

                if showTitleText {
                    Text(model.appWindows.count > 1 && !model.windowTitle.isEmpty ? "\(model.title) · \(model.windowTitle)" : model.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(.white.opacity(0.95))
                        .shadow(color: Color.black.opacity(0.35), radius: 2, y: 1)
                }

                if model.isFrozen && (showTitleText || model.pinWidth >= 175) {
                    Label("已定格", systemImage: "pause.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.20), in: Capsule())
                        .fixedSize()
                }

                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in onTitleDragTick() }
                    .onEnded { _ in onTitleDragEnd() }
            )
            .help("拖动预览，靠近屏幕边缘时自动吸附")

            if model.appWindows.count > 1 {
                Menu {
                    ForEach(model.appWindows) { window in
                        Button {
                            model.selectAppWindow?(window, false)
                        } label: {
                            Label {
                                let title = window.title.isEmpty ? "#\(window.id)" : window.title
                                Text(window.id == model.displayedWindowID ? "✓  " + title : title)
                            } icon: {
                                if let image = model.windowPreviews[window.id] { Image(nsImage: image) }
                                else { Image(systemName: "macwindow") }
                            }
                        }
                    }
                    Divider()
                    Menu(L10n.tr("workspace.detach", default: "单独在桌面预览")) {
                        ForEach(model.appWindows.filter { $0.id != model.displayedWindowID }) { window in
                            Button(window.title.isEmpty ? "#\(window.id)" : window.title) {
                                model.selectAppWindow?(window, true)
                            }
                        }
                    }
                } label: {
                    let index = model.appWindows.firstIndex { $0.id == model.displayedWindowID }
                    Text("\((index ?? -1) + 1)/\(model.appWindows.count)").font(.caption.monospacedDigit())
                }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.white)
                .help(L10n.tr("workspace.windows", default: "切换窗口"))
            }

            if model.opticalZoomScale > 1.01 {
                HStack(spacing: 2) {
                    Button {
                        onStepOpticalZoom(0.76)
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 15, height: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.92))
                    .help("缩小局部画面")

                    Button(action: onResetOpticalZoom) {
                        Text(String(format: "%.1f×", Double(model.opticalZoomScale)))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .help("点击还原 1.0× 原始画面")

                    Button {
                        onStepOpticalZoom(1.30)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .bold))
                            .frame(width: 15, height: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.92))
                    .help("继续放大局部细节")
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(palette.accentGradient, in: Capsule())
                .fixedSize()
            }

            HUDIconButton(
                symbol: model.isAlwaysOnTop ? "pin.fill" : "pin.slash",
                active: model.isAlwaysOnTop,
                activeColor: palette.darkSurfaceHighlight,
                helpText: model.isAlwaysOnTop ? "已始终置顶：点击取消置顶" : "未置顶：点击恢复始终置顶",
                action: onToggleAlwaysOnTop
            )
            .fixedSize()
            .layoutPriority(2)

            HUDIconButton(
                symbol: "gearshape.fill",
                active: model.activePopoverMode == .windowAppearance,
                activeColor: palette.darkSurfaceHighlight,
                helpText: "预览设置：透明度、后台渲染、隐私遮罩与鼠标避让",
                action: onOpenPinSettings
            )
            .fixedSize()
            .layoutPriority(2)
        }
        .padding(.horizontal, isCompactTop ? 8 : 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if chromeVisible {
                if reduceTransparency {
                    topShape.fill(Color(red: 0.098, green: 0.102, blue: 0.114).opacity(0.94))
                } else {
                    topShape
                        .fill(.ultraThinMaterial)
                        .overlay(
                            topShape.fill(
                                LinearGradient(
                                    colors: [Color.black.opacity(0.60), Color.black.opacity(0.28)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        )
                }
            }
        }
        .overlay(alignment: .bottom) {
            if chromeVisible {
                Rectangle()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 0.5)
            }
        }
        .clipShape(topShape)
        .opacity(chromeVisible ? 1.0 : 0.0)
        .allowsHitTesting(chromeVisible)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: chromeVisible)
        .environment(\.colorScheme, .dark)
    }

    private var statusColor: Color {
        switch model.captureState {
        case .streaming: return .green
        case .initializing, .reconnecting: return .yellow
        case .waitingForVisibility: return .orange
        case .sourceLost: return .red
        }
    }
}

/// 浮窗仅保留当前操作、原窗和更多。
struct PinInFrameBottomBarView: View {
    static let height: CGFloat = 38

    static func horizontalInset(for width: CGFloat) -> CGFloat {
        width < 365 ? 8 : 11
    }

    @Bindable var model: PinPanelHUDModel
    var onFollow: (String) -> Void = { _ in }
    var onLocate: () -> Void = {}
    var onToggleMoreMenu: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        let showBar = model.showInFrameBottomBar
        let iconOnlyDock = model.pinWidth < 365
        let showLiveText = model.pinWidth >= 290
        let bottomShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: model.innerCornerRadius,
            bottomTrailingRadius: model.innerCornerRadius,
            topTrailingRadius: 0,
            style: .continuous
        )

        HStack(spacing: iconOnlyDock ? 6 : 8) {
            // Left: Freeze / Play toggle + Live indicator
            HStack(spacing: 6) {
                let isStreamingCapture: Bool = {
                    if case .streaming = model.captureState { return true }
                    return false
                }()
                BreathingDotView(
                    color: model.isFrozen || !isStreamingCapture ? palette.updateAmber : (model.unreadWatchAlertCount > 0 ? palette.liveVermilion : palette.liveEmerald),
                    size: 6,
                    isPulsing: showBar && !model.isFrozen && isStreamingCapture
                )

                if showLiveText {
                    Text(model.isFrozen ? "已定格" : (isStreamingCapture ? "实时画面" : "等待画面"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.90))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            // Right: Sleek translucent action controls
            HStack(spacing: iconOnlyDock ? 4 : 5) {
                let count = max(model.botCount, model.unreadWatchAlertCount)
                let primary = !model.botActive && (model.isWatchActive || model.isListenActive) ? "查看" : model.botAction
                let isCue = primary == "实时提示"
                DockActionPill(
                    title: primary,
                    symbol: isCue ? "text.bubble" : primary == "标记画面" ? "camera" : count > 0 ? "bell" : "eye",
                    isHighlighted: model.botActive || model.isWatchActive || model.isListenActive,
                    compact: true, iconOnly: iconOnlyDock,
                    helpText: primary,
                    action: { onFollow(isCue ? "cue" : primary == "标记画面" ? "mark" : "open") }
                )
                .overlay(alignment: .topTrailing) {
                    if count > 0 { MessageRedBadgeView(count: count).offset(x: 4, y: -5).allowsHitTesting(false) }
                }

                DockActionPill(
                    title: model.botAction == "重选" ? "不可用" : "原窗",
                    symbol: "arrow.up.forward.app",
                    isHighlighted: false,
                    compact: true,
                    iconOnly: iconOnlyDock,
                    helpText: "打开原窗口，将预览放回侧边栏（也可双击画面）",
                    action: onLocate
                ).disabled(model.botAction == "重选")

                DockActionPill(
                    title: "更多",
                    symbol: "ellipsis",
                    isHighlighted: model.isMoreMenuOpen,
                    compact: true,
                    iconOnly: iconOnlyDock,
                    helpText: "展开回放、AI 诊断、OCR 与放大工具",
                    action: onToggleMoreMenu
                )
            }
        }
        .padding(.horizontal, Self.horizontalInset(for: model.pinWidth))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if showBar {
                if reduceTransparency {
                    bottomShape.fill(palette.capsuleBackground.opacity(0.95))
                } else {
                    bottomShape
                        .fill(.ultraThinMaterial)
                        .overlay(
                            bottomShape.fill(
                                LinearGradient(
                                    colors: [palette.capsuleBackground.opacity(0.45), palette.capsuleBackground.opacity(0.82)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        )
                }
            }
        }
        .overlay(alignment: .top) {
            if showBar {
                Rectangle()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 0.5)
            }
        }
        .clipShape(bottomShape)
        .opacity(showBar ? 1.0 : 0.0)
        .allowsHitTesting(showBar)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showBar)
        .environment(\.colorScheme, .dark)
    }
}

private struct TrafficLightDotButton: View {
    let fillColor: Color
    let glyphSymbol: String
    let showGlyph: Bool
    var isRingHighlighted: Bool = false
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(fillColor)
                    .frame(width: 12.5, height: 12.5)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isRingHighlighted ? Color.white.opacity(0.85) : Color.black.opacity(0.25),
                                lineWidth: isRingHighlighted ? 1.1 : 0.5
                            )
                    )
                if showGlyph {
                    Image(systemName: glyphSymbol)
                        .font(.system(size: 7.5, weight: .heavy))
                        .foregroundStyle(Color.black.opacity(0.75))
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.88))
        .help(helpText)
    }
}

struct PinAlertBannerView: View {
    @Bindable var model: PinPanelHUDModel
    var onLocate: () -> Void = {}
    var onOpenSnapshots: () -> Void = {}
    var onDone: (Bool) -> Void = { _ in }
    var onTriggerManualAIAnalysis: () -> Void = {}
    var onFollow: (String) -> Void = { _ in }
    var onDismissMoreMenu: () -> Void = {}
    var onOpenReplay: () -> Void = {}
    var onOCRFullFrame: () -> Void = {}
    var onToggleOCREyedropper: () -> Void = {}
    var onToggleOpticalZoom: () -> Void = {}
    var onGrantAccessibility: () -> Void = {}
    var onDismissAccessibilityPrompt: () -> Void = {}
    var onPreferredSizeChanged: (CGSize) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hoveredToolID: String?
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        let showMicroHint = model.unreadWatchAlertCount > 0 && !model.isMoreMenuOpen && !model.showInFrameBottomBar
        VStack(alignment: model.isMoreMenuOpen ? .trailing : .center, spacing: 7) {
            if let toast = model.feedbackToast {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    if reduceTransparency {
                        Capsule().fill(Color(red: 0.098, green: 0.102, blue: 0.114))
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(Color.black.opacity(0.28)))
                    }
                }
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
            }

            if let axReason = model.accessibilityPromptReason {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.circle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("此交互需要「设备控制 / 辅助功能」权限")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(axReason)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    Spacer()
                    Button("去授权", action: onGrantAccessibility)
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)
                    Button("✕", action: onDismissAccessibilityPrompt)
                        .controlSize(.mini)
                        .buttonStyle(.plain)
                }
                .padding(10)
                .frame(maxWidth: 440)
                .background {
                    if reduceTransparency {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(red: 0.098, green: 0.102, blue: 0.114))
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.32)))
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.65), lineWidth: 1))
            }

            if model.isMoreMenuOpen {
                overflowMenu
            }

            // External 1-line micro-hint pill above dock (only when in-frame bottom bar is hidden)
            if showMicroHint {
                unreadMicroHintPill
            }
        }
        .padding(1)
        .fixedSize(horizontal: true, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            onPreferredSizeChanged(newSize)
        }
        .animation(reduceMotion ? nil : ThemeManager.snappySpring, value: model.isMoreMenuOpen)
        .environment(\.colorScheme, .dark)
    }

    private var overflowMenu: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let tools = Self.resolvedUniversalOverflowTools(isOpticalZoomed: model.opticalZoomScale > 1.01)
        return VStack(alignment: .leading, spacing: 2) {
            Group {
                if model.botActive {
                    Button("查看关注与要求") { onFollow("open") }
                    if model.canShowCue && model.botAction != "实时提示" { Button("打开实时提示") { onFollow("cue") } }
                    if model.canMark { Button("标记本窗画面") { onFollow("mark") } }
                    Button((model.botPaused ? "继续" : "暂停") + "关注 · \(model.botWindowCount) 窗") { onFollow("pause") }
                    Button("结束关注 · \(model.botWindowCount) 窗") { onFollow("end") }
                } else {
                    Button(model.isFrozen ? "恢复实时画面" : "定格预览") { onFollow("freeze") }
                    Button("选择 Bot 与关注范围…") { onDismissMoreMenu(); onFollow("open") }
                }
            }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.white).padding(.vertical, 5).padding(.horizontal, 10)
            ForEach(tools) { tool in
                let isActive = tool.command == .ocrEyedropper && model.isOCREyedropperActive
                Button {
                    onDismissMoreMenu()
                    switch tool.id {
                    case "sys.ai": onTriggerManualAIAnalysis()
                    case "sys.replay": onOpenReplay()
                    case "sys.ocrFull": onOCRFullFrame()
                    case "sys.ocrROI": onToggleOCREyedropper()
                    case "sys.opticalZoom": onToggleOpticalZoom()
                    default: break
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: tool.symbol)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        Text(tool.label)
                        Spacer(minLength: 0)
                        if isActive {
                            Image(systemName: "checkmark")
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(
                        .white.opacity(hoveredToolID == tool.id || isActive ? 0.15 : 0),
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressButtonStyle(pressedScale: 0.98))
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .onHover { hovering in
                    if hovering { hoveredToolID = tool.id }
                    else if hoveredToolID == tool.id { hoveredToolID = nil }
                }
                .help(tool.tooltip.isEmpty ? tool.label : tool.tooltip)
            }
        }
        .padding(6)
        .frame(width: 162)
        .background {
            if reduceTransparency {
                shape.fill(Color(red: 0.098, green: 0.102, blue: 0.114))
            } else {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(Color.black.opacity(0.36)))
            }
        }
        .overlay(shape.strokeBorder(palette.specularRimGradient, lineWidth: 0.9))
        .onDisappear { hoveredToolID = nil }
        .transition(.offset(y: 5).combined(with: .opacity))
    }

    private var unreadMicroHintPill: some View {
        let isCritical = (model.unreadWatchSeverity == .critical)
        let headline = model.unreadWatchHeadline?.isEmpty == false
            ? model.unreadWatchHeadline!
            : "检测到 \(model.unreadWatchAlertCount) 条窗口变化"
        return Button(action: onLocate) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isCritical ? palette.alertVermilion : .orange)
                    .frame(width: 6, height: 6)
                Text("⚠️ \(headline) · 点此跳回原 App ›")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .frame(maxWidth: min(360, max(220, model.maxBottomChromeWidth - 20)))
            .background {
                if reduceTransparency {
                    Capsule().fill(Color(red: 0.098, green: 0.102, blue: 0.114))
                } else {
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(palette.floatingGlassFill))
                }
            }
            .overlay(
                Capsule()
                    .strokeBorder((isCritical ? palette.alertVermilion : palette.darkSurfaceHighlight).opacity(0.75), lineWidth: 0.9)
            )
        }
        .buttonStyle(TactilePressButtonStyle())
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .help("点击立即跳回并置顶原应用窗口")
    }

    private static func resolvedUniversalOverflowTools(
        isOpticalZoomed: Bool
    ) -> [QuickActButtonSpec] {
        var result: [QuickActButtonSpec] = [
            QuickActButtonSpec(
                id: "sys.ai",
                label: "AI 诊断",
                symbol: "sparkles",
                command: .aiDiagnose,
                tooltip: "立即让视觉 AI 分析当前画面"
            ),
            QuickActButtonSpec(
                id: "sys.replay",
                label: "60s 回放",
                symbol: "clock.arrow.circlepath",
                command: .openReplay,
                tooltip: "打开 60 秒时光回放轴"
            ),
            QuickActButtonSpec(
                id: "sys.ocrFull",
                label: "识别文字",
                symbol: "doc.text.viewfinder",
                command: .ocrFullFrame,
                tooltip: "识别当前画面文字并复制"
            ),
            QuickActButtonSpec(
                id: "sys.ocrROI",
                label: "框选文字",
                symbol: "eyedropper",
                command: .ocrEyedropper,
                tooltip: "框选局部区域文字识别并复制"
            )
        ]

        if !isOpticalZoomed {
            result.append(QuickActButtonSpec(
                id: "sys.opticalZoom",
                label: "局部放大",
                symbol: "plus.magnifyingglass",
                command: .toggleScrollPassthrough,
                tooltip: "局部 1.8× 放大（也支持双指捏合或上下滑动）"
            ))
        }

        return result
    }

    private func iconName(for severity: WatchAlertSeverity) -> String {
        switch severity {
        case .critical: return "exclamationmark.octagon.fill"
        case .warning: return "bell.badge.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func color(for severity: WatchAlertSeverity) -> Color {
        switch severity {
        case .critical: return .red
        case .warning: return .orange
        case .success: return .green
        case .info: return .blue
        }
    }
}

private struct DockActionPill: View {
    let title: String
    let symbol: String
    var dotColor: Color? = nil
    let isHighlighted: Bool
    var tintBorder: Color? = nil
    var compact: Bool = false
    var iconOnly: Bool = false
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        let hPadding: CGFloat = iconOnly ? 8 : (compact ? 7 : 9)
        let vPadding: CGFloat = compact ? 4.5 : 5

        Button(action: action) {
            HStack(spacing: compact ? 4 : 5) {
                if let dotColor {
                    BreathingDotView(color: dotColor, size: 6, isPulsing: true)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                }
                if !iconOnly && !title.isEmpty {
                    Text(title)
                        .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: true)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(.white)
            .padding(.horizontal, hPadding)
            .padding(.vertical, vPadding)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.capsuleBackground)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(isHovered ? 0.18 : 0.10))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isHighlighted
                            ? Color.white.opacity(0.28)
                            : (tintBorder ?? Color.white.opacity(isHovered ? 0.22 : 0.12)),
                        lineWidth: 0.8
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

private struct HUDIconButton: View {
    let symbol: String
    let active: Bool
    var activeColor: Color = .accentColor
    let helpText: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? activeColor : Color.white.opacity(isHovered ? 1.0 : 0.90))
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(
                        active
                            ? activeColor.opacity(0.24)
                            : (isHovered ? Color.white.opacity(0.16) : Color.clear)
                    )
                )
                .overlay(
                    Circle().strokeBorder(active ? activeColor.opacity(0.45) : Color.clear, lineWidth: 0.75)
                )
                .contentShape(Circle())
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.90))
        .onHover { isHovered = $0 }
        .help(helpText)
    }
}

private struct DockAdaptiveTwoGroupLayout: Layout {
    var maxWidth: CGFloat
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else {
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        let limit = max(240, maxWidth)
        let g1 = subviews[0].sizeThatFits(.unspecified)
        let div = subviews[1].sizeThatFits(.unspecified)
        let g2 = subviews[2].sizeThatFits(ProposedViewSize(width: limit, height: nil))

        let singleRowW = g1.width + horizontalSpacing * 2 + div.width + g2.width
        let g2IsSingleLine = g2.height <= max(36, g1.height + 6)
        if singleRowW <= limit && g2IsSingleLine {
            return CGSize(width: singleRowW, height: max(g1.height, max(div.height, g2.height)))
        }
        return CGSize(
            width: min(limit, max(g1.width, g2.width)),
            height: g1.height + verticalSpacing + g2.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let limit = max(240, maxWidth)
        let g1 = subviews[0].sizeThatFits(.unspecified)
        let div = subviews[1].sizeThatFits(.unspecified)
        let g2 = subviews[2].sizeThatFits(ProposedViewSize(width: limit, height: nil))

        let singleRowW = g1.width + horizontalSpacing * 2 + div.width + g2.width
        let g2IsSingleLine = g2.height <= max(36, g1.height + 6)
        if singleRowW <= limit && g2IsSingleLine {
            var x = bounds.midX - singleRowW * 0.5
            subviews[0].place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(g1)
            )
            x += g1.width + horizontalSpacing
            subviews[1].place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(div)
            )
            x += div.width + horizontalSpacing
            subviews[2].place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(g2)
            )
        } else {
            subviews[0].place(
                at: CGPoint(x: bounds.midX, y: bounds.minY),
                anchor: .top,
                proposal: ProposedViewSize(g1)
            )
            subviews[1].place(
                at: CGPoint(x: bounds.minX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: 0, height: 0)
            )
            subviews[2].place(
                at: CGPoint(x: bounds.midX, y: bounds.minY + g1.height + verticalSpacing),
                anchor: .top,
                proposal: ProposedViewSize(g2)
            )
        }
    }
}
