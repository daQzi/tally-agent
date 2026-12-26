import Combine
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

private enum ZoomSingleFingerMode {
    case scrollPage
    case panView
}

public struct RemoteWorkspaceView: View {
    @Bindable public var viewModel: MobileSessionViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private let l10n = L10nStore.shared

    @FocusState private var canvasFocused: Bool
    @State private var zoom: CGFloat = 1.0
    @State private var pan: CGSize = .zero
    @State private var zoomLocked: Bool = false
    @State private var zoomSingleFingerMode: ZoomSingleFingerMode = .scrollPage
    @State private var manualFullDesktopLandscape: Bool? = nil
    @State private var wasFullDesktopOrientationApplied: Bool = false
    @State private var appliedSmartZoomKey: String? = nil
    @State private var snugSyncGate = MobileViewportSyncGate()
    @State private var snugSyncTask: Task<Void, Never>? = nil
    @State private var showWindows = false
    @State private var closeTarget: AppWindowBrief?
    @State private var showSessionMenu: Bool = false
    @State private var showPaywallFromRemote: Bool = false
    @State private var portraitChromeHidden: Bool = false
    @State private var showRemoteTerminalSheet: Bool = false
    @State private var showUnlockPasswordSheet: Bool = false
    @State private var showRemoteFilesSheet: Bool = false
    @State private var showDiagSheet: Bool = false
    @State private var showKeyboardDock: Bool = false
    @State private var autoOpenedKeyboard: Bool = false
    @State private var imeSecureField: Bool = false
    @State private var keyboardFocusSeq: Int = 0
    @State private var hudExpanded: Bool = true
    @State private var hudAutoHideTask: Task<Void, Never>? = nil
    @State private var showDebugHUD: Bool = false
    @State private var showAdvancedControls: Bool = false
    @State private var showGestureGuide: Bool = false
    @State private var imeDraft: String = ""
    @State private var inertialScroll: InertialScrollEngine?
    @State private var canvasSizePt: CGSize = .zero
    @State private var swipeToastTitle: String? = nil
    @State private var swipeToastTask: Task<Void, Never>? = nil
    @State private var rightClickRipplePoint: CGPoint? = nil
    @State private var keyboardFrame: CGRect = .null
    @State private var canvasFrame: CGRect = .null
    @State private var focusedInputNormX: CGFloat = 0.5
    @State private var focusedInputNormY: CGFloat = 0.88
    @AppStorage("dingpin.ios.gesture_hint_v1") private var hasSeenGestureHint: Bool = false
    @State private var showFirstGestureHint: Bool = false
    @State private var dismissedPopoverWindowIds: Set<UInt32> = []

    public init(viewModel: MobileSessionViewModel) {
        self.viewModel = viewModel
    }

    private var palette: DingPinMobilePalette {
        DingPinMobilePalette.palette(for: colorScheme)
    }

    private var chatPanes: ChatPanes? {
        guard UIDevice.current.userInterfaceIdiom == .phone, verticalSizeClass != .compact,
              viewModel.snugController.spec.enabled else { return nil }
        return ChatPanes(window: viewModel.windowTopology.first { $0.id == viewModel.activeWindowId },
                         adapt: viewModel.activeAdaptState)
    }

    private var visiblePane: SplitFocusMode { chatPanes == nil ? .full : viewModel.splitFocus }

    public var body: some View {
        let isFullDesktop = viewModel.activeWindowId == DingPinLinkConstants.fullDesktopWindowID ||
            viewModel.activeAdaptState.bundleId == DingPinLinkConstants.fullDesktopBundleID
        let isHandheldBezel = viewModel.remoteBezelMode == .handheldBezel

        GeometryReader { outerGeo in
            let isTablet = UIDevice.current.userInterfaceIdiom == .pad || min(outerGeo.size.width, outerGeo.size.height) >= 600
            let isLandscape = outerGeo.size.width > outerGeo.size.height
            let useImmersiveFullBleed = isFullDesktop || isLandscape

            ZStack(alignment: .bottom) {
                if useImmersiveFullBleed {
                    // Full-bleed edge-to-edge canvas: zero static borders/paddings in landscape or full-desktop mode.
                    ZStack(alignment: .topTrailing) {
                        remoteVideoViewport(palette: palette, isTablet: isTablet, isFullDesktop: isFullDesktop)
                            .frame(width: outerGeo.size.width, height: outerGeo.size.height)

                        immersiveFloatingHud(
                            isLandscape: isLandscape,
                            isFullDesktop: isFullDesktop,
                            viewportSize: canvasSizePt.width > 0 ? canvasSizePt : outerGeo.size
                        )
                        .padding(.top, max(8, outerGeo.safeAreaInsets.top + 4))
                        .padding(.trailing, max(10, outerGeo.safeAreaInsets.trailing + 4))
                    }
                } else {
                    // Glass Cockpit portrait single-window frame (#121216 deep cockpit + floating frosted dock).
                    let topInset = outerGeo.safeAreaInsets.top
                    let bottomInset = outerGeo.safeAreaInsets.bottom
                    let headerHeight: CGFloat = portraitChromeHidden ? 0 : 44
                    let dockHeight: CGFloat = portraitChromeHidden ? 0 : 66
                    let cornerRadius: CGFloat = isHandheldBezel ? 20 : (portraitChromeHidden ? 0 : 14)
                    ZStack {
                        Color(hex: 0x121216).ignoresSafeArea()

                        remoteVideoViewport(palette: palette, isTablet: isTablet, isFullDesktop: false)
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                            .overlay {
                                if !portraitChromeHidden {
                                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                        .strokeBorder(Color(hex: 0x2E2E36), lineWidth: 0.65)
                                        .allowsHitTesting(false)
                                }
                            }
                            .padding(.top, topInset + headerHeight)
                            .padding(.bottom, bottomInset + dockHeight)
                            .padding(.horizontal, portraitChromeHidden ? 0 : 6)

                        if portraitChromeHidden {
                            VStack {
                                HStack {
                                    Spacer()
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.2)) { portraitChromeHidden = false }
                                    } label: {
                                        HStack(spacing: 5) {
                                            FlightDeckLiveDot(color: palette.stateOk, active: true, size: 6)
                                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(.white)
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(height: 28)
                                        .background(Color(hex: 0x1C1C22).opacity(0.82), in: Capsule())
                                        .overlay(Capsule().strokeBorder(Color(hex: 0x3A3A44), lineWidth: 0.6))
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.top, topInset + 8)
                                    .padding(.trailing, 10)
                                }
                                Spacer()
                            }
                        } else {
                            VStack(spacing: 0) {
                                VStack(spacing: 0) {
                                    remoteSessionHeader(isFullDesktop: false)
                                        .padding(.top, topInset)
                                    if chatPanes != nil && !showKeyboardDock {
                                        Picker(l10n.t("ws.split_focus"), selection: $viewModel.splitFocus) {
                                            ForEach(SplitFocusMode.allCases) { Text($0.label).tag($0) }
                                        }
                                        .pickerStyle(.segmented)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 4)
                                    }
                                }
                                .background(Color(hex: 0x121216))

                                Spacer()

                                if !showKeyboardDock {
                                    remoteFrameDock(isLandscape: isLandscape, isFullDesktop: false)
                                        .padding(.horizontal, 12)
                                        .padding(.bottom, bottomInset + 7)
                                }
                            }
                        }
                    }
                }

                if showKeyboardDock {
                    RemoteKeyboardStrip(
                        viewModel: viewModel,
                        imeDraft: $imeDraft,
                        palette: palette,
                        autoFocusInput: autoOpenedKeyboard,
                        focusRequestSeq: keyboardFocusSeq,
                        isSecureField: imeSecureField,
                        showRefocusInput: showKeyboardDock && pan.height != 0,
                        onRefocusInput: { pan = CGSize(width: pan.width, height: 0) },
                        onDismiss: {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                autoOpenedKeyboard = false
                                imeSecureField = false
                                showKeyboardDock = false
                            }
                        }
                    )
                    .padding(.bottom, outerGeo.safeAreaInsets.bottom > 0 && keyboardFrame.isNull ? outerGeo.safeAreaInsets.bottom : 0)
                }
            }
            .onAppear {
                updateFullDesktopOrientation(isFullDesktop: isFullDesktop)
                scheduleHudAutoCollapse(active: useImmersiveFullBleed)
            }
            .onChange(of: useImmersiveFullBleed) { _, immersive in
                if immersive {
                    hudExpanded = true
                    scheduleHudAutoCollapse(active: true)
                } else {
                    hudAutoHideTask?.cancel()
                }
            }
            .onChange(of: isFullDesktop) { _, _ in
                updateFullDesktopOrientation(isFullDesktop: isFullDesktop)
            }
            .onChange(of: viewModel.fullDesktopViewMode) { _, _ in
                manualFullDesktopLandscape = nil
                appliedSmartZoomKey = nil
                updateFullDesktopOrientation(isFullDesktop: isFullDesktop)
            }
            .onChange(of: manualFullDesktopLandscape) { _, _ in
                updateFullDesktopOrientation(isFullDesktop: isFullDesktop)
            }
        }
        .ignoresSafeArea()
        .task(id: viewModel.inAppWatchAlert?.alertId) {
            guard viewModel.inAppWatchAlert != nil else { return }
            try? await Task.sleep(for: .milliseconds(4500))
            guard !Task.isCancelled else { return }
            viewModel.inAppWatchAlert = nil
        }
        .task(id: viewModel.newWindowBanner) {
            guard viewModel.newWindowBanner != nil else { return }
            try? await Task.sleep(for: .milliseconds(3500))
            guard !Task.isCancelled else { return }
            viewModel.dismissNewWindowBanner()
        }
        .onChange(of: viewModel.touchFeedback) { _, fb in
            guard let fb, !showSessionMenu, !showWindows, !showDiagSheet, !showGestureGuide else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                if fb.imeFocused {
                    focusedInputNormX = CGFloat(fb.normX)
                    if fb.normY > 0.01 && fb.normY < 0.99 {
                        focusedInputNormY = CGFloat(fb.normY)
                    }
                    imeSecureField = fb.isSecureField
                    autoOpenedKeyboard = true
                    showKeyboardDock = true
                } else if autoOpenedKeyboard {
                    imeSecureField = false
                    autoOpenedKeyboard = false
                    showKeyboardDock = false
                } else {
                    imeSecureField = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notif in
            guard let frame = notif.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                keyboardFrame = window.convert(frame, from: window.screen.coordinateSpace)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) { keyboardFrame = .null }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $showWindows, onDismiss: { closeTarget = nil }) {
            windowList.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSessionMenu) {
            sessionControlSheet(palette: palette)
                .onAppear { viewModel.refreshLayoutIfNeeded() }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showGestureGuide) {
            gestureGuideSheet(palette: palette)
        }
        .sheet(isPresented: $showRemoteTerminalSheet) {
            RemoteTerminalView(viewModel: viewModel, onClose: { showRemoteTerminalSheet = false })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showUnlockPasswordSheet) {
            UnlockHostPasswordSheet(
                hostName: viewModel.hostName,
                biometricAvailable: BiometricHostVault.isBiometricAvailable(),
                biometricLabel: BiometricHostVault.biometricLabel(),
                hasSavedCredential: viewModel.hasSavedUnlockCredential,
                isUnlocking: viewModel.hostUnlocking,
                feedback: viewModel.hostUnlockFeedback,
                onSubmit: { pwd, save in
                    viewModel.unlockHostWithPassword(pwd, saveForBiometric: save)
                },
                onWakeOnly: { viewModel.wakeHostDisplay() },
                onClearSaved: { viewModel.clearSavedUnlockCredential() }
            )
        }
        .sheet(isPresented: $showRemoteFilesSheet) {
            RemoteFileManagerView(viewModel: viewModel, onClose: { showRemoteFilesSheet = false })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPaywallFromRemote) {
            ProUpgradePaywallSheetView(cloudAccount: viewModel.cloudAccount) {
                showPaywallFromRemote = false
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDiagSheet) {
            LinkDiagnosticsSheetView(
                store: viewModel.diagStore,
                coordURL: "",
                relayURL: "",
                enablePublicFallback: false,
                hasActiveConnection: true,
                defaultTarget: "",
                defaultPin: "",
                onRunLive: { viewModel.startLiveLinkDiagnosis() },
                onRunTarget: { t, p, mode in viewModel.startTargetLinkDiagnosis(target: t, pin: p, mode: mode) },
                onCancel: { viewModel.cancelLinkDiagnosis() },
                onDismiss: { showDiagSheet = false }
            )
        }
    }

    private func rotateSessionOrientation(isLandscape: Bool, isFullDesktop: Bool) {
        let nextLandscape = !isLandscape
        if isFullDesktop {
            manualFullDesktopLandscape = nextLandscape
        }
        OrientationController.setPreferred(landscape: nextLandscape)
        zoom = 1.0
        pan = .zero
        zoomLocked = false
        zoomSingleFingerMode = .scrollPage
        triggerSwipeToast(message: l10n.t(nextLandscape ? "ws.overlay_rotate_landscape" : "ws.overlay_rotate_portrait"))
    }

    private func updateFullDesktopOrientation(isFullDesktop: Bool) {
        guard isFullDesktop else {
            if wasFullDesktopOrientationApplied {
                OrientationController.setPreferred(landscape: nil)
                wasFullDesktopOrientationApplied = false
            }
            return
        }
        let targetLandscape: Bool? = manualFullDesktopLandscape ?? {
            switch viewModel.fullDesktopViewMode {
            case .autoLandscape: return true
            case .portraitFocus: return false
            case .fitOverview: return nil
            }
        }()
        OrientationController.setPreferred(landscape: targetLandscape)
        wasFullDesktopOrientationApplied = true
    }

    private func applyFullDesktopSmartZoomIfNeeded(size: CGSize, isFullDesktop: Bool) {
        guard isFullDesktop, viewModel.activeWindowId != 0, size.width >= 180, size.height >= 180 else { return }
        let isLandscape = size.width > size.height
        let shouldPortraitFocus = !isLandscape && (
            viewModel.fullDesktopViewMode == .portraitFocus ||
            (viewModel.fullDesktopViewMode == .autoLandscape && manualFullDesktopLandscape == false)
        )
        if !shouldPortraitFocus {
            if appliedSmartZoomKey != nil && !zoomLocked && zoom > 1.03 {
                zoom = 1.0
                pan = .zero
            }
            appliedSmartZoomKey = nil
            return
        }
        let videoSize = viewModel.videoDimensions
        guard videoSize.width > 0, videoSize.height > 0 else { return }
        let key = "\(viewModel.activeWindowId)|\(isLandscape)|\(viewModel.fullDesktopViewMode.rawValue)"
        guard appliedSmartZoomKey != key, !zoomLocked else { return }
        let targetZoom = RemoteViewportProjection.fullDesktopSmartZoom(container: size, video: videoSize)
        appliedSmartZoomKey = key
        if targetZoom > 1.05, zoom <= 1.03 {
            zoom = targetZoom
            pan = .zero
        }
    }

    private func scheduleHudAutoCollapse(active: Bool) {
        hudAutoHideTask?.cancel()
        guard active else { return }
        hudAutoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(3200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.22)) {
                hudExpanded = false
            }
        }
    }

    @ViewBuilder
    private func immersiveFloatingHud(isLandscape: Bool, isFullDesktop: Bool, viewportSize: CGSize) -> some View {
        let windows = viewModel.switchableWindows
        if !hudExpanded {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.68)) {
                    hudExpanded = true
                }
                scheduleHudAutoCollapse(active: true)
            } label: {
                HStack(spacing: 5) {
                    FlightDeckLiveDot(color: palette.stateOk, active: true, size: 6)
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(palette.stageBg.opacity(0.76), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.stageHairline.opacity(0.85), lineWidth: 0.65))
                .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("ws.toolbar_expand"))
        } else {
            HStack(spacing: 2) {
                Button {
                    viewModel.exitRemoteToHome()
                } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("ws.overlay_back"))

                // 1-tap Touch / Trackpad toggle (previously missing in landscape / full-desktop HUD)
                Button {
                    viewModel.toggleTouchMode()
                    let isTrackpad = viewModel.touchMode == .trackpad
                    triggerSwipeToast(message: l10n.t(isTrackpad ? "remote.pod.touch_trackpad" : "remote.pod.touch_direct"))
                    scheduleHudAutoCollapse(active: true)
                } label: {
                    Image(systemName: viewModel.touchMode == .trackpad ? "cursorarrow" : "hand.tap")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(viewModel.touchMode == .trackpad ? palette.selectedViolet : .white)
                        .frame(width: 32, height: 32)
                        .background(viewModel.touchMode == .trackpad ? palette.selectedViolet.opacity(0.22) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t(viewModel.touchMode == .trackpad ? "remote.pod.touch_trackpad" : "remote.pod.touch_direct"))

                // 1-tap Fit / Fill toggle for instant landscape full-bleed control
                Button {
                    viewModel.toggleVideoFitMode()
                    triggerSwipeToast(message: l10n.t(viewModel.videoFitMode == .fill ? "fill.short" : "fit.short"))
                    scheduleHudAutoCollapse(active: true)
                } label: {
                    Image(systemName: viewModel.videoFitMode == .fill
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(viewModel.videoFitMode == .fill ? palette.selectedViolet : .white)
                        .frame(width: 32, height: 32)
                        .background(viewModel.videoFitMode == .fill ? palette.selectedViolet.opacity(0.22) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("ws.fit_picker"))

                if isFullDesktop {
                    Button {
                        if zoom > 1.03 {
                            zoom = 1.0
                            pan = .zero
                            zoomLocked = false
                            zoomSingleFingerMode = .scrollPage
                        } else {
                            let videoSize = viewModel.videoDimensions
                            let smart = videoSize.width > 0
                                ? RemoteViewportProjection.fullDesktopSmartZoom(container: viewportSize, video: videoSize)
                                : 1.8
                            zoom = smart > 1.05 ? smart : 1.8
                            pan = .zero
                        }
                        scheduleHudAutoCollapse(active: true)
                    } label: {
                        Text(l10n.t(zoom > 1.03 ? "ws.overview_short" : "ws.focus_short"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(zoom > 1.03 ? palette.azure : .white)
                            .padding(.horizontal, 7)
                            .frame(height: 26)
                            .background(zoom > 1.03 ? palette.azure.opacity(0.22) : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else if windows.count > 1 {
                    Button {
                        viewModel.requestHostAppLibrary(includeInstalled: false)
                        showWindows = true
                        scheduleHudAutoCollapse(active: true)
                    } label: {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(l10n.t("workspace.windows"))
                }

                Button {
                    autoOpenedKeyboard = true
                    keyboardFocusSeq &+= 1
                    showKeyboardDock = true
                    scheduleHudAutoCollapse(active: true)
                } label: {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("remote.pod.keyboard"))

                Button {
                    rotateSessionOrientation(isLandscape: isLandscape, isFullDesktop: isFullDesktop)
                    scheduleHudAutoCollapse(active: true)
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t(isLandscape ? "ws.overlay_rotate_portrait" : "ws.overlay_rotate_landscape"))

                Button {
                    showSessionMenu = true
                    scheduleHudAutoCollapse(active: true)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("common.more"))

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        hudExpanded = false
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.68))
                        .frame(width: 24, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("ws.toolbar_collapse"))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(palette.stageBg.opacity(0.88), in: Capsule())
            .overlay(Capsule().strokeBorder(palette.stageHairline.opacity(0.9), lineWidth: 0.65))
            .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
        }
    }

    private func remoteSessionHeader(isFullDesktop: Bool) -> some View {
        let linkMode = viewModel.linkQuality.linkMode
        let linkPart = linkMode == "lan" ? "LAN" : (linkMode == "tailscale" ? "TS" : (linkMode == "wan_relay" ? "Relay" : "P2P"))
        let rttPart = viewModel.linkQuality.rttMs > 0 ? "\(viewModel.linkQuality.rttMs)ms" : nil
        let fpsPart = viewModel.videoTelemetry.fps > 0 ? "\(viewModel.videoTelemetry.fps)fps" : nil
        let fitPart = (viewModel.supportsVirtualDisplay && viewModel.snugController.spec.enabled) ? "手机适配" : nil
        let telemetryLine = [linkPart, rttPart, fpsPart, fitPart].compactMap { $0 }.joined(separator: " · ")

        return HStack(spacing: 8) {
            Button {
                viewModel.exitRemoteToHome()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.09), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("ws.overlay_back"))

            VStack(alignment: .leading, spacing: 1) {
                Text(activePinDisplayTitle(isFullDesktop: isFullDesktop))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(viewModel.videoStage == .ready ? palette.stateOk : palette.stateCaution)
                        .frame(width: 5, height: 5)
                    Text(telemetryLine.isEmpty ? viewModel.hostName : telemetryLine)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(hex: 0xB5B4C2))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            let windows = viewModel.switchableWindows
            if let index = windows.firstIndex(where: { $0.id == viewModel.activeWindowId }),
               windows.count > 1 || viewModel.allowControl {
                Button {
                    viewModel.requestHostAppLibrary(includeInstalled: false)
                    showWindows = true
                } label: {
                    Text("\(index + 1)/\(windows.count) ▾")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 9)
                        .frame(height: 28)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("workspace.windows"))
            }
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { portraitChromeHidden = true }
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.08), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("隐藏工具栏")
        }
        .frame(height: 44)
        .padding(.horizontal, 10)
    }

    private var windowList: some View {
        NavigationStack {
            List(viewModel.switchableWindows) { window in
                let name = window.title.isEmpty ? "#\(window.id)" : window.title
                HStack {
                    Button {
                        showWindows = false
                        viewModel.switchAppWindow(window.id)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Color.secondary.opacity(0.1)
                                if let image = viewModel.previewImage(for: window) {
                                    Base64ThumbnailView(base64: image, contentMode: .fit)
                                } else { Image(systemName: "macwindow").foregroundStyle(.secondary) }
                            }.frame(width: 80, height: 52).clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
                            Text(name).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            if window.id == viewModel.activeWindowId { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityAddTraits(window.id == viewModel.activeWindowId ? .isSelected : [])
                    if viewModel.allowControl, (window.ownerPID ?? 0) > 0 {
                        Menu {
                            Button(l10n.t("workspace.close_window"), role: .destructive) { closeTarget = window }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        }.accessibilityLabel(name + " · " + l10n.t("workspace.close_window"))
                    }
                }
            }
            .task(id: viewModel.switchableWindows.map(\.id)) { viewModel.requestWindowPreviews() }
            .onDisappear { viewModel.clearWindowPreviews() }
            .navigationTitle(viewModel.currentApp?.name ?? l10n.t("workspace.windows"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(item: $closeTarget) { window in
                let tracked = viewModel.watchedPins.contains {
                    $0.windowId == window.id && ($0.isWatching == true || $0.isListening == true)
                }
                let name = window.title.isEmpty ? "#\(window.id)" : window.title
                return Alert(title: Text(l10n.t("workspace.close_window") + " · " + name),
                             message: Text(l10n.t(tracked ? "workspace.close_tracked" : "workspace.close_notice")),
                             primaryButton: .destructive(Text(l10n.t("btn.close"))) {
                                 viewModel.requestWindowClose(window)
                                 showWindows = false
                             }, secondaryButton: .cancel(Text(l10n.t("btn.cancel"))))
            }
        }
    }

    private func remoteFrameDock(isLandscape: Bool, isFullDesktop: Bool) -> some View {
        let trackpad = viewModel.touchMode == .trackpad
        let supportsMobileFit = !isFullDesktop && viewModel.supportsVirtualDisplay && viewModel.allowControl && viewModel.layoutReady
        let mobileFitActive = viewModel.snugController.spec.enabled
        return HStack(spacing: 3) {
            remoteFrameTool(trackpad ? "cursorarrow" : "hand.tap",
                            l10n.t(trackpad ? "remote.pod.touch_trackpad" : "remote.pod.touch_direct"),
                            selected: trackpad) {
                viewModel.toggleTouchMode()
            }
            remoteFrameTool("keyboard", l10n.t("remote.pod.keyboard")) {
                autoOpenedKeyboard = true
                keyboardFocusSeq &+= 1
                showKeyboardDock = true
            }
            if supportsMobileFit {
                remoteFrameTool(mobileFitActive ? "iphone" : "macwindow",
                                mobileFitActive ? "手机适配" : "电脑布局",
                                selected: mobileFitActive) {
                    let nextMode = mobileFitActive ? "original" : "dedicated"
                    viewModel.setDisplayMode(nextMode)
                    triggerSwipeToast(message: nextMode == "dedicated" ? "已切换为手机适配" : "已切换为电脑布局")
                }
            } else {
                remoteFrameTool(viewModel.videoFitMode == .fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                l10n.t(viewModel.videoFitMode == .fill ? "fill.short" : "fit.short"),
                                selected: viewModel.videoFitMode == .fill) {
                    viewModel.toggleVideoFitMode()
                }
            }
            remoteFrameTool("rotate.right", l10n.t(isLandscape ? "ws.overlay_rotate_portrait" : "ws.overlay_rotate_landscape")) {
                rotateSessionOrientation(isLandscape: isLandscape, isFullDesktop: isFullDesktop)
            }
            remoteFrameTool("ellipsis", l10n.t("common.more")) {
                showSessionMenu = true
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 52)
        .background(Color(hex: 0x1E1E24).opacity(0.92), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(hex: 0x3A3A44), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.36), radius: 14, y: 5)
    }

    private func remoteFrameTool(
        _ icon: String, _ label: String, selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 14.5, weight: .medium))
                Text(label)
                    .font(.system(size: 9.5, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? .white : Color(hex: 0xC4C3D0))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? Color.white.opacity(0.14) : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func remoteVideoViewport(palette: DingPinMobilePalette, isTablet: Bool, isFullDesktop: Bool) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let tf = viewportTransform(in: size, isFullDesktop: isFullDesktop)
            ZStack {
                Color.black

                IOSVideoDisplayRenderer(
                    pipeline: viewModel.videoPipeline,
                    fitMode: chatPanes == nil ? viewModel.videoFitMode : .fit
                )
                .scaleEffect(tf.scale)
                .offset(x: tf.offset.width, y: tf.offset.height)

                touchSurface(tf, size: size, isFullDesktop: isFullDesktop)
                    .frame(width: size.width, height: size.height)

                if let rp = rightClickRipplePoint {
                    Circle()
                        .stroke(palette.amber, lineWidth: 2.2)
                        .background(Circle().fill(palette.amber.opacity(0.22)))
                        .frame(width: 44, height: 44)
                        .position(rp)
                        .allowsHitTesting(false)
                        .transition(.scale.combined(with: .opacity))
                }

                if viewModel.touchMode == .trackpad {
                    RemoteCursorOverlayLayer(
                        viewModel: viewModel,
                        transform: tf,
                        accentColor: palette.emerald
                    )
                }

                if viewModel.videoStage != .ready {
                    remoteDarkStageStatusOverlay(size: size)
                }

                if (zoom > 1.03 || zoomLocked) && !showKeyboardDock {
                    VStack {
                        Spacer()
                        HStack(spacing: 4) {
                            if viewModel.touchMode == .directTouch && viewModel.allowControl && zoom > 1.03 {
                                Button {
                                    zoomSingleFingerMode = .scrollPage
                                } label: {
                                    Label(l10n.t("ws.zoom_mode_scroll"), systemImage: "arrow.up.arrow.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.ink)
                                        .padding(.horizontal, 11)
                                        .frame(minHeight: 40)
                                        .background(zoomSingleFingerMode == .scrollPage ? palette.azureSoft : Color.clear, in: Capsule())
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    zoomSingleFingerMode = .panView
                                } label: {
                                    Label(l10n.t("ws.zoom_mode_pan"), systemImage: "hand.raised")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.ink)
                                        .padding(.horizontal, 11)
                                        .frame(minHeight: 40)
                                        .background(zoomSingleFingerMode == .panView ? palette.azureSoft : Color.clear, in: Capsule())
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                zoomLocked.toggle()
                                triggerSwipeToast(message: l10n.t(zoomLocked ? "ws.zoom_locked" : "ws.zoom_unlocked"))
                            } label: {
                                Label(l10n.t(zoomLocked ? "ws.zoom_locked" : "ws.zoom_lock"), systemImage: zoomLocked ? "lock.fill" : "lock.open")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(zoomLocked ? palette.amber : palette.ink)
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 40)
                                    .background(zoomLocked ? palette.amberSoft : Color.clear, in: Capsule())
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if zoom > 1.03 {
                                Button {
                                    zoom = 1.0
                                    pan = .zero
                                    zoomLocked = false
                                    zoomSingleFingerMode = .scrollPage
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(String(format: "%.1f×", Double(zoom)))
                                            .font(.caption.monospaced().bold())
                                            .foregroundStyle(palette.azure)
                                        Text(l10n.t("ws.zoom_reset_short"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(palette.ink)
                                    }
                                    .padding(.horizontal, 11)
                                    .frame(minHeight: 40)
                                    .background(palette.recessed, in: Capsule())
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(4)
                        .background(palette.surface.opacity(0.98), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 0.75))
                        .padding(.bottom, isFullDesktop ? 20 : 16)
                    }
                }

                if viewModel.rightClickArmed && viewModel.touchMode == .directTouch {
                    VStack {
                        Button {
                            viewModel.triggerOrArmRightClick()
                        } label: {
                            Text(l10n.t("ws.right_click_armed"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color(hex: 0x090A0C))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.amber.opacity(0.95), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 14)
                        Spacer()
                    }
                }

                if let toast = swipeToastTitle {
                    VStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(palette.emerald)
                                .frame(width: 6, height: 6)
                            Text(toast)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.capsuleInk)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.capsuleBg.opacity(0.94), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.capsuleBorder, lineWidth: 0.75))
                        .padding(.top, 14)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                let availablePopovers = viewModel.windowTopology.filter {
                    $0.kind == 2
                        && $0.window_id != viewModel.activeWindowId
                        && !dismissedPopoverWindowIds.contains($0.window_id)
                }
                if !isFullDesktop, !showFirstGestureHint, (viewModel.newWindowBanner != nil || !availablePopovers.isEmpty) {
                    VStack(spacing: 8) {
                        if let banner = viewModel.newWindowBanner {
                            HStack(spacing: 8) {
                                Text(l10n.f("remote.window_follow_banner", banner.title))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(palette.capsuleInk)
                                    .lineLimit(1)
                                Button {
                                    viewModel.returnToPreviousWindow()
                                } label: {
                                    Text(l10n.t("remote.window_return_prev"))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(palette.capsuleInk)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(Color.white.opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                if viewModel.allowControl {
                                    Button(l10n.t("workspace.windows")) {
                                        viewModel.requestHostAppLibrary(includeInstalled: false)
                                        showWindows = true
                                    }.font(.caption2.weight(.semibold)).foregroundStyle(palette.capsuleInk)
                                }
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 6)
                            .padding(.vertical, 5)
                            .background(palette.capsuleBg.opacity(0.94), in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.capsuleBorder, lineWidth: 0.75))
                        }

                        if let pop = availablePopovers.first {
                            HStack(spacing: 8) {
                                Button {
                                    viewModel.activateWindow(pop.window_id)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "macwindow.on.rectangle")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(palette.amber)
                                        Text(pop.displayTitle)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(palette.capsuleInk)
                                            .lineLimit(1)
                                        if availablePopovers.count > 1 {
                                            Text("+\(availablePopovers.count - 1)")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(palette.capsuleInk.opacity(0.75))
                                        }
                                    }
                                }
                                .buttonStyle(.plain)

                                Button {
                                    dismissedPopoverWindowIds.insert(pop.window_id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(palette.capsuleInk.opacity(0.78))
                                        .frame(width: 24, height: 24)
                                        .background(Color.white.opacity(0.14), in: Circle())
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(l10n.t("ws.dismiss"))
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 6)
                            .padding(.vertical, 5)
                            .background(palette.capsuleBg.opacity(0.94), in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.capsuleBorder, lineWidth: 0.75))
                        }
                        Spacer()
                    }
                    .padding(.top, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if showFirstGestureHint {
                    VStack {
                        Button {
                            hasSeenGestureHint = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                showFirstGestureHint = false
                            }
                        } label: {
                            Text(l10n.t("ws.first_gesture_hint"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.capsuleInk)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(palette.capsuleBg.opacity(0.92), in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.capsuleBorder, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 14)
                        Spacer()
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if showDebugHUD {
                    VStack {
                        HStack {
                            RemoteDebugHudLayer(viewModel: viewModel)
                            Spacer()
                        }
                        .padding(10)
                        Spacer()
                    }
                }
            }
            .clipped()
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { canvasFrame = $0 }
            .onAppear {
                ensureInertialEngine()
                canvasSizePt = size
                applyFullDesktopSmartZoomIfNeeded(size: size, isFullDesktop: isFullDesktop)
                syncSnugIfNeeded(size: size, isTablet: isTablet, isFullDesktop: isFullDesktop)
                if !hasSeenGestureHint {
                    showFirstGestureHint = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(3500))
                        hasSeenGestureHint = true
                        withAnimation(.easeOut(duration: 0.2)) {
                            showFirstGestureHint = false
                        }
                    }
                }
            }
            .onChange(of: size) { oldSize, newSize in
                canvasSizePt = newSize
                if !isFullDesktop, !zoomLocked, (oldSize.width > oldSize.height) != (newSize.width > newSize.height) {
                    zoom = 1
                    pan = .zero
                    zoomSingleFingerMode = .scrollPage
                }
                pan = clampPan(pan, zoom: zoom, in: newSize, isFullDesktop: isFullDesktop)
                applyFullDesktopSmartZoomIfNeeded(size: newSize, isFullDesktop: isFullDesktop)
                if keyboardFrame.isNull {
                    syncSnugIfNeeded(size: newSize, isTablet: isTablet, isFullDesktop: isFullDesktop)
                }
            }
            .onChange(of: viewModel.videoDimensions) { _, _ in
                let targetSize = canvasSizePt.width > 0 ? canvasSizePt : size
                applyFullDesktopSmartZoomIfNeeded(size: targetSize, isFullDesktop: isFullDesktop)
            }
            .onChange(of: keyboardFrame.isNull) { _, hidden in
                if hidden {
                    let targetSize = canvasSizePt.width > 0 ? canvasSizePt : size
                    pan = clampPan(pan, zoom: zoom, in: targetSize, isFullDesktop: isFullDesktop)
                    syncSnugIfNeeded(size: targetSize, isTablet: isTablet, isFullDesktop: isFullDesktop)
                }
            }
            .onChange(of: showKeyboardDock) { _, opened in
                if !opened && keyboardFrame.isNull {
                    let targetSize = canvasSizePt.width > 0 ? canvasSizePt : size
                    syncSnugIfNeeded(size: targetSize, isTablet: isTablet, isFullDesktop: isFullDesktop)
                }
            }
            .onChange(of: visiblePane) { _, mode in
                zoom = 1
                pan = .zero
                if let panes = chatPanes, viewModel.touchMode == .trackpad {
                    viewModel.cursorPos.x = mode == .leftList ? panes.ratio / 2 : (1 + panes.ratio) / 2
                }
            }
            .onChange(of: viewModel.activeWindowId) { _, _ in
                ensureInertialEngine()
                snugSyncGate.reset()
                snugSyncTask?.cancel()
                manualFullDesktopLandscape = nil
                appliedSmartZoomKey = nil
                zoomLocked = false
                autoOpenedKeyboard = false
                showKeyboardDock = false
                imeDraft = ""
                zoom = 1.0
                pan = .zero
                zoomSingleFingerMode = .scrollPage
                let targetSize = canvasSizePt.width > 0 ? canvasSizePt : size
                applyFullDesktopSmartZoomIfNeeded(size: targetSize, isFullDesktop: isFullDesktop)
                syncSnugIfNeeded(size: targetSize, isTablet: isTablet, isFullDesktop: isFullDesktop)
            }
            .onChange(of: viewModel.snugController.spec) { _, _ in
                let targetSize = canvasSizePt.width > 0 ? canvasSizePt : size
                syncSnugIfNeeded(size: targetSize, isTablet: isTablet, isFullDesktop: isFullDesktop)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                viewModel.releasePointer()
            }
            .onDisappear {
                viewModel.releasePointer()
                inertialScroll?.cancelMomentumAndBrake()
                swipeToastTask?.cancel()
                hudAutoHideTask?.cancel()
                snugSyncTask?.cancel()
                OrientationController.setPreferred(landscape: nil)
            }
        }
    }

    private var canvasKeyboardEnabled: Bool {
        viewModel.allowControl && viewModel.videoStage == .ready &&
        viewModel.activeWindowId != 0 && !showKeyboardDock && !showSessionMenu && !showDiagSheet && !showGestureGuide
    }

    private func handleCanvasKey(_ press: KeyPress) -> KeyPress.Result {
        guard canvasKeyboardEnabled else { return .ignored }
        var mods: UInt32 = 0
        if press.modifiers.contains(.command) { mods |= MacModifiers.command }
        if press.modifiers.contains(.shift) { mods |= MacModifiers.shift }
        if press.modifiers.contains(.control) { mods |= MacModifiers.control }
        if press.modifiers.contains(.option) { mods |= MacModifiers.option }
        let special: [KeyEquivalent: UInt32] = [
            .return: MacKeyCodes.return, .delete: MacKeyCodes.delete, .deleteForward: MacKeyCodes.forwardDelete,
            .escape: MacKeyCodes.escape, .tab: MacKeyCodes.tab, .leftArrow: MacKeyCodes.left,
            .rightArrow: MacKeyCodes.right, .upArrow: MacKeyCodes.up, .downArrow: MacKeyCodes.down,
            .home: MacKeyCodes.home, .end: MacKeyCodes.end, .pageUp: MacKeyCodes.pageUp, .pageDown: MacKeyCodes.pageDown
        ]
        if let code = special[press.key] {
            viewModel.sendKeyTap(keyCode: code, modifiers: mods, isRepeat: press.phase == .repeat)
        } else if mods & (MacModifiers.command | MacModifiers.control | MacModifiers.option) != 0 {
            let keys = Array("abcdefghijklmnopqrstuvwxyz1234567890-=[];,./ ")
            let codes: [UInt32] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
                                   18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 33, 30, 41, 43, 47, 44, 49]
            guard let key = press.key.character.lowercased().first, let i = keys.firstIndex(of: key) else { return .ignored }
            viewModel.sendKeyTap(keyCode: codes[i], modifiers: mods, isRepeat: press.phase == .repeat)
        } else {
            guard !press.characters.isEmpty, press.characters.rangeOfCharacter(from: .controlCharacters) == nil else { return .ignored }
            viewModel.commitImeText(press.characters)
        }
        return .handled
    }

    private func touchSurface(_ tf: RemoteViewportProjection, size: CGSize, isFullDesktop: Bool) -> some View {
        WorkspaceTouchSurface(
            windowID: viewModel.activeWindowId,
            trackpad: viewModel.touchMode == .trackpad,
            canControl: viewModel.allowControl && viewModel.videoStage == .ready,
            panSingle: zoom > 1.03 && zoomSingleFingerMode == .panView,
            zoomed: zoom > 1.03,
            zoomLocked: zoomLocked,
            projection: tf, model: viewModel, scroll: inertialScroll,
            onPointerDown: { canvasFocused = canvasKeyboardEnabled },
            onDoubleTapLocalZoom: { tapPoint in
                if zoom > 1.03 {
                    zoom = 1.0
                    pan = .zero
                    zoomSingleFingerMode = .scrollPage
                } else {
                    let target: CGFloat = 2.0
                    let ratio = target / max(0.01, zoom)
                    let x = tapPoint.x - size.width * 0.5
                    let y = tapPoint.y - size.height * 0.5
                    let candidate = CGSize(width: (pan.width - x) * ratio + x,
                                           height: (pan.height - y) * ratio + y)
                    pan = clampPan(candidate, zoom: target, in: size, isFullDesktop: isFullDesktop)
                    zoom = target
                }
            },
            onClick: { norm, count in
                focusedInputNormX = norm.x
                focusedInputNormY = norm.y
                let x = Float(norm.x), y = Float(norm.y)
                if viewModel.rightClickArmed && viewModel.touchMode == .directTouch {
                    viewModel.dispatchRightClickNormalized(nx: x, ny: y)
                    return
                }
                viewModel.sendMouseNormalized(nx: x, ny: y, eventType: 0, clickCount: 0)
                viewModel.sendMouseNormalized(nx: x, ny: y, eventType: 1, clickCount: count)
                viewModel.sendMouseNormalized(nx: x, ny: y, eventType: 2, clickCount: count)
                if visiblePane == .leftList, count == 1,
                   chatPanes?.isConversationRow(x: norm.x, y: norm.y) == true {
                    viewModel.splitFocus = .rightChat
                }
            },
            onRightClick: { point in
                triggerRightClickRipple(at: point, in: size, isFullDesktop: isFullDesktop)
            },
            onKeyboard: {
                showKeyboardDock.toggle()
                autoOpenedKeyboard = showKeyboardDock
                if showKeyboardDock { keyboardFocusSeq &+= 1 }
            },
            onTransform: { center, delta, factor in
                let next = zoomLocked ? zoom : max(1, min(4, zoom * factor))
                let ratio = next / max(0.01, zoom)
                let x = center.x - size.width * 0.5
                let y = center.y - size.height * 0.5
                let candidate = CGSize(width: (pan.width - x) * ratio + x + delta.width,
                                       height: (pan.height - y) * ratio + y + delta.height)
                pan = clampPan(candidate, zoom: next, in: size, isFullDesktop: isFullDesktop)
                zoom = next
                if next <= 1.03 { zoomSingleFingerMode = .scrollPage }
            },
            onFollow: { cursor in
                let delta = tf.cursorPanDelta(cursor)
                guard delta != .zero else { return }
                pan = clampPan(CGSize(width: pan.width + delta.width, height: pan.height + delta.height),
                               zoom: zoom, in: size, isFullDesktop: isFullDesktop)
            }
        )
        .focusable()
        .focused($canvasFocused)
        .onKeyPress(phases: [.down, .repeat], action: handleCanvasKey)
        .task(id: canvasKeyboardEnabled) { canvasFocused = canvasKeyboardEnabled }
    }

    private func triggerRightClickRipple(at point: CGPoint, in size: CGSize, isFullDesktop: Bool) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let norm = resolveNormalized(location: point, in: size, isFullDesktop: isFullDesktop)
        viewModel.dispatchRightClickNormalized(nx: Float(norm.x), ny: Float(norm.y))
        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
            rightClickRipplePoint = viewModel.touchMode == .trackpad
                ? viewportTransform(in: size, isFullDesktop: isFullDesktop).screenPoint(normalized: norm) : point
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeOut(duration: 0.16)) {
                rightClickRipplePoint = nil
            }
        }
    }

    private func triggerSwipeToast(message: String) {
        swipeToastTask?.cancel()
        withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
            swipeToastTitle = message
        }
        swipeToastTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                swipeToastTitle = nil
            }
        }
    }

    private func ensureInertialEngine() {
        inertialScroll?.cancelMomentumAndBrake()
        let vm = viewModel
        let windowID = vm.activeWindowId
        inertialScroll = InertialScrollEngine { nx, ny, dx, dy, scrollPhase, momentumPhase in
            guard vm.activeWindowId == windowID else { return }
            vm.sendScrollNormalizedPhased(
                nx: nx,
                ny: ny,
                dx: dx,
                dy: dy,
                scrollPhase: scrollPhase,
                momentumPhase: momentumPhase
            )
        }
    }

    private func snugSyncSignature(isTablet: Bool) -> String {
        let s = viewModel.snugController.spec
        return "\(s.densityPreset.rawValue)|\(s.followRotation)|\(viewModel.activeAdaptState.bundleId)|\(isTablet)"
    }

    private func syncSnugIfNeeded(size: CGSize, isTablet: Bool, isFullDesktop: Bool) {
        let windowID = viewModel.activeWindowId
        let wPt = Float(size.width)
        let hPt = Float(size.height)
        let kbdVisible = showKeyboardDock || !keyboardFrame.isNull
        let zoomed = zoom > 1.03
        let sig = snugSyncSignature(isTablet: isTablet)
        guard snugSyncGate.shouldSync(
            windowID: windowID,
            widthPt: wPt,
            heightPt: hPt,
            isFullDesktop: isFullDesktop,
            isKeyboardVisible: kbdVisible,
            isZoomed: zoomed,
            specSignature: sig
        ) else {
            return
        }
        let scale = Float(displayScale)
        snugSyncTask?.cancel()
        snugSyncTask = Task { @MainActor in
            // Debounce rapid geometry ticks during rotation / split-screen settling to prevent encoder rebuilds.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let curSize = canvasSizePt.width > 0 ? canvasSizePt : size
            let curW = Float(curSize.width)
            let curH = Float(curSize.height)
            let curFullDesktop = viewModel.activeWindowId == DingPinLinkConstants.fullDesktopWindowID ||
                viewModel.activeAdaptState.bundleId == DingPinLinkConstants.fullDesktopBundleID
            let curKbd = showKeyboardDock || !keyboardFrame.isNull
            let curZoomed = zoom > 1.03
            let curSig = snugSyncSignature(isTablet: isTablet)
            guard snugSyncGate.shouldSync(
                windowID: viewModel.activeWindowId,
                widthPt: curW,
                heightPt: curH,
                isFullDesktop: curFullDesktop,
                isKeyboardVisible: curKbd,
                isZoomed: curZoomed,
                specSignature: curSig
            ) else {
                return
            }
            viewModel.syncSnugViewport(
                canvasWidthPt: curW,
                canvasHeightPt: curH,
                densityScale: scale,
                isTablet: isTablet
            )
            snugSyncGate.markSynced(windowID: viewModel.activeWindowId, widthPt: curW, heightPt: curH, specSignature: curSig)

        }
    }

    private func activePinDisplayTitle(isFullDesktop: Bool) -> String {
        if isFullDesktop {
            return l10n.t("ws.full_desktop_title")
        }
        if let title = viewModel.pendingRemoteTitle { return title }
        if let active = viewModel.windowTopology.first(where: { $0.window_id == viewModel.activeWindowId && $0.kind != 2 }) {
            if !active.title.isEmpty { return active.title }
            return viewModel.currentApp?.windows?.first { $0.id == active.id && !$0.title.isEmpty }?.title ?? active.displayTitle
        }
        if let pin = viewModel.watchedPins.first(where: { $0.id == viewModel.activeAdaptState.pinId }) {
            return "\(pin.appName) · \(pin.title)"
        }
        return l10n.t("ws.current_window")
    }

    private func sessionControlSheet(palette: DingPinMobilePalette) -> some View {
        let isFullDesktop = viewModel.activeWindowId == DingPinLinkConstants.fullDesktopWindowID ||
            viewModel.activeAdaptState.bundleId == DingPinLinkConstants.fullDesktopBundleID
        return NavigationStack {
            Form {
                // 1. Top 4 high-frequency quick tiles (keeps Restore Window outside for fast mobile/desktop switching)
                Section {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        quickTile(l10n.t("mobile.remote.terminal"), symbol: "terminal", palette: palette) {
                            showSessionMenu = false
                            showRemoteTerminalSheet = true
                        }
                        quickTile(viewModel.keepAwakeActive ? "防休眠开" : "防休眠", symbol: "sun.max", active: viewModel.keepAwakeActive, palette: palette) {
                            viewModel.toggleKeepAwake(!viewModel.keepAwakeActive)
                        }
                        quickTile(l10n.t("ws.quick_privacy"), symbol: "eye.slash", active: viewModel.privacyCurtainEnabled, palette: palette) {
                            viewModel.togglePrivacyCurtain(!viewModel.privacyCurtainEnabled, lockOnExit: viewModel.privacyLockOnExit)
                        }
                        quickTile(l10n.t("ws.quick_audio"), symbol: "speaker.wave.2", active: viewModel.audioEnabled, palette: palette) {
                            viewModel.toggleAudio()
                        }
                    }
                    if viewModel.privacyCurtainEnabled {
                        Toggle(l10n.t("ws.privacy_lock_exit"), isOn: Binding(
                            get: { viewModel.privacyLockOnExit },
                            set: { viewModel.togglePrivacyCurtain(true, lockOnExit: $0) }
                        ))
                    }
                    if viewModel.audioEnabled {
                        Toggle(l10n.t("ws.toggle_mute_host"), isOn: Binding(
                            get: { viewModel.muteHostSpeakers },
                            set: { _ in viewModel.toggleMuteHostSpeakers() }
                        ))
                    }
                }

                // 2. Quality (3-tier inline capsule)
                Section {
                    HStack(spacing: 4) {
                        ForEach(StreamQualityPreset.compactCases) { tier in
                            let selected = viewModel.streamQualityPreset.compactTier == tier
                            Button {
                                if viewModel.streamQualityPreset != tier {
                                    viewModel.selectStreamQuality(tier)
                                }
                            } label: {
                                Text(tier.compactLabel)
                                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? palette.ctaInk : palette.ink)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 34)
                                    .background(selected ? palette.ctaStart : Color.clear, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(palette.recessed, in: Capsule())

                    Text(viewModel.streamQualityPreset.detailLabel)
                        .font(.caption)
                        .foregroundStyle(palette.muted)

                    // First-class High-FPS (60 / 120 FPS) Limited-Free / Pro row
                    let maxRefresh = UIScreen.main.maximumFramesPerSecond
                    let highAllowed = viewModel.isHighFPSAllowed
                    let limitedFree = viewModel.isHighFPSLimitedFree
                    let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(maxRefresh > 60 ? "高帧率高刷（60/\(maxRefresh) FPS）" : "高帧率流畅（60 FPS）")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Text(limitedFree ? "限免" : (highAllowed ? "PRO" : "PRO 专享"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(limitedFree ? metal.chipSageInk : (highAllowed ? metal.chipMistInk : metal.chipButterInk))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(limitedFree ? metal.chipSage : (highAllowed ? metal.chipMist : metal.chipButter), in: Capsule())
                            }
                            Text(
                                !highAllowed
                                    ? "免费版当前限制 30 FPS，升级 Pro 解锁 60/\(maxRefresh) FPS 高帧率"
                                    : (limitedFree
                                       ? (maxRefresh > 60 ? "限时免费开放，开启后局域网/极速直连可达 \(maxRefresh) FPS（后续转 Pro）" : "限时免费开放，已自动解锁 60 FPS（当前屏幕 60Hz，后续转 Pro）")
                                       : (maxRefresh > 60 ? "局域网与极速直连下可提升至 \(maxRefresh) FPS" : "已解锁 60 FPS 高帧率流畅传输"))
                            )
                            .font(.caption)
                            .foregroundStyle(palette.muted)
                        }
                        Spacer(minLength: 4)
                        if !highAllowed {
                            Button("解锁") {
                                showSessionMenu = false
                                showPaywallFromRemote = true
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.ctaInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(palette.ctaStart, in: Capsule())
                            .buttonStyle(.plain)
                        } else if maxRefresh > 60 {
                            Toggle("", isOn: Binding(
                                get: { viewModel.highRefreshEnabled },
                                set: { viewModel.setHighRefreshEnabled($0) }
                            ))
                            .labelsHidden()
                        } else {
                            Text("已生效")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(metal.chipSageInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(metal.chipSage, in: Capsule())
                        }
                    }
                    .padding(.vertical, 2)
                } header: {
                    HStack {
                        Text(l10n.t("ws.quality_header"))
                        Spacer()
                        RemoteSheetLinkChip(viewModel: viewModel, palette: palette)
                    }
                }

                // 3. Mode-isolated Display Adapt
                if isFullDesktop || viewModel.allowControl {
                    Section(l10n.t("ws.adapt_header")) {
                        if isFullDesktop {
                            Picker(l10n.t("ws.desktop_view_title"), selection: Binding(
                                get: { viewModel.fullDesktopViewMode },
                                set: { viewModel.setFullDesktopViewMode($0) }
                            )) {
                                ForEach(FullDesktopViewMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            Text(l10n.t("ws.desktop_view_hint"))
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                        } else if viewModel.allowControl {
                            if !viewModel.layoutMessage.isEmpty {
                                Text(l10n.t(viewModel.layoutMessage)).font(.caption).foregroundStyle(palette.muted)
                            }
                            if viewModel.layoutReady {
                                if viewModel.supportsVirtualDisplay {
                                    Picker(l10n.t("ws.adapt_header"), selection: Binding(
                                        get: { viewModel.displayMode }, set: { viewModel.setDisplayMode($0) }
                                    )) {
                                        Text(l10n.t("settings.dedicated")).tag("dedicated")
                                        Text(l10n.t("settings.original")).tag("original")
                                    }.pickerStyle(.segmented)
                                } else {
                                    Text(l10n.t("layout.computer_only")).font(.caption).foregroundStyle(palette.muted)
                                }
                                if viewModel.displayMode == "original" && viewModel.supportsMaximize {
                                    Toggle(l10n.t("settings.maximize"), isOn: Binding(
                                        get: { viewModel.maximizeWindow }, set: { viewModel.setMaximizeWindow($0) }
                                    ))
                                    Text(l10n.t("settings.maximize_hint")).font(.caption).foregroundStyle(palette.muted)
                                }
                            }
                            if viewModel.layoutReady && viewModel.snugController.spec.enabled {
                                Picker(l10n.t("ws.text_size_label"), selection: Binding(
                                    get: { viewModel.snugController.spec.densityPreset },
                                    set: { viewModel.setSnugDensity($0) }
                                )) {
                                    ForEach(SnugDensityPreset.allCases) { preset in
                                        Text(l10n.t(preset.labelKey)).tag(preset)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                        }
                    }
                }

                // 4. Single-level More Settings (no nested DisclosureGroups)
                Section {
                    DisclosureGroup(l10n.t("remote.pod.more"), isExpanded: $showAdvancedControls) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l10n.t("ws.quality_advanced"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.muted)
                            qualityPresetGrid(palette: palette)
                        }
                        .padding(.vertical, 2)

                        Toggle(isOn: Binding(
                            get: { viewModel.highRefreshEnabled },
                            set: { viewModel.setHighRefreshEnabled($0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l10n.t("ws.high_refresh_title"))
                                    .font(.subheadline)
                                Text(l10n.t("ws.high_refresh_desc"))
                                    .font(.caption)
                                    .foregroundStyle(palette.muted)
                            }
                        }

                        Picker(l10n.t("ws.zoom_label"), selection: Binding(
                            get: { viewModel.videoFitMode },
                            set: { if $0 != viewModel.videoFitMode { viewModel.toggleVideoFitMode() } }
                        )) {
                            Text(l10n.t("fit.short")).tag(VideoFitMode.fit)
                            Text(l10n.t("fill.short")).tag(VideoFitMode.fill)
                        }
                        .pickerStyle(.segmented)

                        if !isFullDesktop {
                            if viewModel.layoutReady && viewModel.snugController.spec.enabled {
                                Toggle(l10n.t("snug.follow_rotation"), isOn: Binding(
                                    get: { viewModel.snugController.spec.followRotation },
                                    set: { _ in viewModel.toggleSnugFollowRotation() }
                                ))
                            }
                            Toggle(l10n.t("ws.show_round_bezel"), isOn: Binding(
                                get: { viewModel.remoteBezelMode == .handheldBezel },
                                set: { viewModel.setRemoteBezelMode($0 ? .handheldBezel : .frameless) }
                            ))
                        }

                        Button(l10n.t("ws.quick_clipboard")) {
                            viewModel.pushClipboardTextToHost()
                            showSessionMenu = false
                        }
                        if !isFullDesktop && viewModel.canRestoreLayout {
                            Button(l10n.t("ws.quick_restore")) {
                                viewModel.requestRestoreAllHostWindows()
                                showSessionMenu = false
                            }
                        }
                        Button(l10n.t("mobile.remote.files")) {
                            showSessionMenu = false
                            showRemoteFilesSheet = true
                        }
                        Button(l10n.t("remote.longpress_rightclick")) {
                            viewModel.triggerOrArmRightClick()
                            showSessionMenu = false
                        }
                        Button(l10n.t("ws.action_gestures")) {
                            showSessionMenu = false
                            showGestureGuide = true
                        }
                        Button(l10n.t("tab.link_diagnostics")) {
                            showSessionMenu = false
                            showDiagSheet = true
                        }
                        Button(l10n.t("ws.action_keyframe")) {
                            viewModel.requestKeyframe()
                            showSessionMenu = false
                        }
                        Toggle(l10n.t("ws.toggle_hud"), isOn: $showDebugHUD)

                        RemoteSheetDiagnosticsFooter(viewModel: viewModel, palette: palette)
                    }
                }

                // 5. Hold-to-Confirm Disconnect (DESIGN.md)
                Section {
                    HoldToConfirmFillButton(
                        text: l10n.t("lobby.back_to_devices"),
                        holdingHint: "继续按住断开远控…",
                        nudgeText: "请长按确认断开连接",
                        doneText: "已断开",
                        holdDuration: 0.85,
                        accentColor: palette.stateAlert,
                        height: 46,
                        palette: palette
                    ) {
                        showSessionMenu = false
                        viewModel.disconnect()
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.canvas)
            .navigationTitle(l10n.t("workspace.settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        showSessionMenu = false
                    } label: {
                        Label(l10n.t("btn.back"), systemImage: "chevron.backward")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func remoteDarkStageStatusOverlay(size: CGSize) -> some View {
        let reason = viewModel.captureErrorReason
        let isLocked = reason == "screen_locked" || (viewModel.videoStage.isError && viewModel.hostScreenLocked)
        let isAsleep = !isLocked && (reason == "display_asleep" || (viewModel.videoStage.isError && viewModel.hostDisplayAsleep))
        let isSystemSleep = reason == "system_sleep"
        let isWaking = reason == "waking_display"
        let isError = viewModel.videoStage.isError || isLocked || isAsleep || isSystemSleep
        let canBio = viewModel.hasSavedUnlockCredential && BiometricHostVault.isBiometricAvailable()
        let bioLabel = BiometricHostVault.biometricLabel()

        ZStack {
            Color(hex: 0x141418)
            VStack(spacing: 11) {
                if isLocked && viewModel.hostUnlocking {
                    ProgressView().tint(Color(hex: 0x3AD16F))
                } else if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Color(hex: 0xF6B94C))
                } else if isAsleep || isSystemSleep {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Color(hex: 0x8E7CF8))
                } else if !isError {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "arrow.clockwise.circle")
                        .font(.system(size: 26))
                        .foregroundStyle(Color(hex: 0xE5383B))
                }

                Text(
                    isLocked && viewModel.hostUnlocking ? "正在解锁电脑…"
                    : isLocked ? "电脑已锁屏"
                    : isSystemSleep ? "电脑已进入休眠"
                    : isAsleep ? "电脑屏幕已熄灭"
                    : isWaking ? "正在唤醒电脑屏幕…"
                    : l10n.t(viewModel.videoStage.labelKey)
                )
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

                if let detail: String = (
                    isLocked && viewModel.hostUnlocking ? "正在唤醒显示器并验证电脑解锁，解锁后将自动恢复画面…"
                    : isLocked && canBio ? "可通过手机\(bioLabel)一键解锁电脑，或直接使用远程终端。"
                    : isLocked ? "支持远程输入电脑开机密码解锁（首次解锁可开启\(bioLabel)一键解锁），远程终端亦可直接使用。"
                    : isSystemSleep ? "电脑进入深度休眠后已暂停连接，唤醒电脑后将自动恢复在线。"
                    : isAsleep ? "屏幕当前处于熄屏状态，可点击下方按钮尝试唤醒显示器。"
                    : isWaking ? "正在点亮显示器并准备单窗采集，请稍候…"
                    : nil
                ) {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0xB5B4C2))
                        .multilineTextAlignment(.center)
                }

                if isLocked, let fb = viewModel.hostUnlockFeedback, !fb.isEmpty {
                    Text(fb)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(hex: 0xFFB4B4))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Color(hex: 0xE5383B).opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if isLocked {
                    Button {
                        guard !viewModel.hostUnlocking else { return }
                        if canBio {
                            viewModel.triggerBiometricUnlock {
                                showUnlockPasswordSheet = true
                            }
                        } else {
                            viewModel.hostUnlockFeedback = nil
                            showUnlockPasswordSheet = true
                        }
                    } label: {
                        Label(
                            viewModel.hostUnlocking ? "正在解锁…" : (canBio ? "\(bioLabel)一键解锁" : "输入密码解锁电脑"),
                            systemImage: canBio ? "faceid" : "lock.open.fill"
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x0E1113))
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(canBio ? Color(hex: 0x3AD16F) : Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)

                    HStack(spacing: 8) {
                        if canBio {
                            Button("改用密码") {
                                viewModel.hostUnlockFeedback = nil
                                showUnlockPasswordSheet = true
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(Color.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                            .buttonStyle(.plain)
                        }
                        Button {
                            showRemoteTerminalSheet = true
                        } label: {
                            Label("远程终端", systemImage: "terminal")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 36)
                                .background(Color.white.opacity(0.12), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)

                        Button("重试") { viewModel.retryRemoteWindow() }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 13)
                            .frame(height: 36)
                            .background(Color.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                            .buttonStyle(.plain)
                    }

                    Text("● 正在监听电脑解锁，解锁后自动恢复…")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0x3AD16F))
                } else if isAsleep {
                    HStack(spacing: 8) {
                        Button("唤醒屏幕并打开") {
                            viewModel.wakeHostDisplay()
                            viewModel.retryRemoteWindow()
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x111114))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(Color.white, in: Capsule())
                        .buttonStyle(.plain)

                        Button("终端") { showRemoteTerminalSheet = true }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(Color.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                            .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                } else if isError {
                    Button(l10n.t("ws.retry_window")) { viewModel.retryRemoteWindow() }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x111114))
                        .padding(.horizontal, 20)
                        .frame(height: 36)
                        .background(Color.white, in: Capsule())
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .frame(maxWidth: 340)
            .background(Color(hex: 0x1F1F26), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color(hex: 0x34343E), lineWidth: 0.7))
            .padding(.horizontal, 28)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .tint(palette.azure)
    }

    private func quickTile(
        _ title: String,
        symbol: String,
        active: Bool = false,
        palette: DingPinMobilePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? palette.azure : palette.ink)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(active ? palette.azureSoft : palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? palette.azure : palette.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func qualityPresetGrid(palette: DingPinMobilePalette) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 84), spacing: 8)],
            spacing: 8
        ) {
            ForEach(StreamQualityPreset.allCases) { preset in
                let selected = viewModel.streamQualityPreset == preset
                Button {
                    viewModel.selectStreamQuality(preset)
                } label: {
                    Text(preset.shortLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selected ? palette.azure : palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(
                            selected ? palette.azureSoft : palette.surface,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? palette.azure : palette.border, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func gestureGuideSheet(palette: DingPinMobilePalette) -> some View {
        NavigationStack {
            List {
                ForEach(1...6, id: \.self) { idx in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l10n.t("gesture.g\(idx)_t"))
                            .font(.subheadline.bold())
                            .foregroundStyle(palette.ink)
                        Text(l10n.t("gesture.g\(idx)_d"))
                            .font(.caption)
                            .foregroundStyle(palette.muted)
                    }
                }
            }
            .navigationTitle(l10n.t("gesture.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("btn.got_it")) { showGestureGuide = false }
                }
            }
        }
    }

    private func clampPan(_ candidate: CGSize, zoom: CGFloat, in size: CGSize, isFullDesktop: Bool) -> CGSize {
        let tf = viewportTransform(in: size, isFullDesktop: isFullDesktop)
        let effScale = zoom * (tf.scale / max(0.01, self.zoom))
        let maxX = max(0, (tf.fittedSize.width * effScale - size.width) * 0.5)
        let maxY = max(0, (tf.fittedSize.height * effScale - size.height) * 0.5)
        let splitX = (tf.offset.width - pan.width) * zoom / max(0.01, self.zoom)
        return CGSize(
            width: min(maxX, max(-maxX, candidate.width + splitX)) - splitX,
            height: min(maxY, max(-maxY, candidate.height))
        )
    }

    private func viewportTransform(in size: CGSize, isFullDesktop: Bool) -> RemoteViewportProjection {
        let safeW = max(1, size.width)
        let safeH = max(1, size.height)
        let video = viewModel.videoDimensions
        let fill = chatPanes == nil && viewModel.videoFitMode == .fill
        let base = RemoteViewportProjection(container: size, video: video, fill: fill)
        let fittedW = base.fittedSize.width
        let fittedH = base.fittedSize.height

        var splitScale: CGFloat = 1.0
        var splitOffsetX: CGFloat = 0.0
        if !isFullDesktop, let panes = chatPanes, visiblePane != .full {
            let left = visiblePane == .leftList
            let fraction = left ? panes.ratio + 0.06 : 1 - panes.ratio
            splitScale = max(1, min(safeW / max(1, fittedW * fraction), safeH / max(1, fittedH)))
            // Align the outer edge even if the height limit prevents filling the width.
            splitOffsetX = (left ? 1 : -1) * max(0, fittedW * splitScale - safeW) * 0.5
        }

        let stripHeight: CGFloat = showKeyboardDock ? (autoOpenedKeyboard ? 78 : 42) : 0
        let imeOcclusion = RemoteViewportProjection.keyboardOverlap(frame: keyboardFrame, canvas: canvasFrame) + stripHeight
        let effectiveScale = zoom * splitScale
        let effectiveOffsetX = pan.width + splitOffsetX * zoom
        var imeLiftY: CGFloat = 0
        if imeOcclusion > 0 {
            let visibleBottomY = max(safeH * 0.25, safeH - imeOcclusion - 20)
            let projection = RemoteViewportProjection(container: size, video: video, fill: fill,
                                                      scale: effectiveScale, offset: pan)
            let focusScreenY = projection.screenPoint(normalized: CGPoint(x: 0.5, y: focusedInputNormY)).y
            if focusScreenY > visibleBottomY {
                let maxPanY = max(0, (fittedH * effectiveScale - safeH) * 0.5) + imeOcclusion
                imeLiftY = max(-maxPanY, -(focusScreenY - visibleBottomY))
            }
        }
        let projectedFocus = RemoteViewportProjection(
            container: size, video: video, fill: fill, scale: effectiveScale,
            offset: CGSize(width: effectiveOffsetX, height: pan.height + imeLiftY)
        ).screenPoint(normalized: CGPoint(x: focusedInputNormX, y: focusedInputNormY))
        let floatingLift = RemoteViewportProjection.floatingKeyboardLift(frame: keyboardFrame, canvas: canvasFrame, focus: projectedFocus)
        let effectiveOffsetY = pan.height + imeLiftY + floatingLift
        return RemoteViewportProjection(container: size, video: video, fill: fill, scale: effectiveScale,
                                        offset: CGSize(width: effectiveOffsetX, height: effectiveOffsetY))
    }

    private func resolveNormalized(location: CGPoint, in size: CGSize, isFullDesktop: Bool) -> CGPoint {
        if viewModel.touchMode == .trackpad {
            return viewModel.cursorPos
        }
        return screenToNormalized(point: location, in: size, isFullDesktop: isFullDesktop)
    }

    private func screenToNormalized(point: CGPoint, in size: CGSize, isFullDesktop: Bool) -> CGPoint {
        viewportTransform(in: size, isFullDesktop: isFullDesktop).normalizedPoint(point)
    }
}

/// Isolates 1Hz `videoTelemetry` and `linkQuality` observation to the optional debug HUD overlay.
private struct RemoteDebugHudLayer: View {
    var viewModel: MobileSessionViewModel
    private let l10n = L10nStore.shared

    var body: some View {
        let t = viewModel.videoTelemetry
        let fps = t.fps > 0 ? String(t.fps) : "—"
        VStack(alignment: .leading, spacing: 2) {
            Text("\(t.codec)  \(t.actualWidth)×\(t.actualHeight)  \(fps) FPS")
                .font(.caption.monospaced().bold())
                .foregroundStyle(Color(hex: 0x30D158))
            Text(String(format: "%.2f Mbps · %@/%@", t.bitrateMbps, viewModel.touchMode.label, viewModel.videoFitMode.label))
                .font(.caption2.monospaced())
                .foregroundStyle(.white)
            Text(linkBadgeText())
                .font(.caption2.monospaced())
                .foregroundStyle(Color.white.opacity(0.75))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func linkBadgeText() -> String {
        let mode: String
        switch viewModel.linkQuality.linkMode.lowercased() {
        case "lan": mode = l10n.t("link.lan")
        case "tailscale": mode = l10n.t("link.tailscale")
        case "wan_relay", "relay": mode = l10n.t("link.relay")
        default: mode = l10n.t("link.p2p")
        }
        var parts = [mode]
        if viewModel.videoTelemetry.fps > 0 { parts.append("\(viewModel.videoTelemetry.fps)fps") }
        if viewModel.linkQuality.rttMs > 0 { parts.append("\(viewModel.linkQuality.rttMs)ms") }
        return parts.joined(separator: " · ")
    }
}

private struct RemoteSheetLinkChip: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        let mode: String = switch viewModel.linkQuality.linkMode.lowercased() {
        case "lan": l10n.t("link.lan")
        case "tailscale": l10n.t("link.tailscale")
        case "wan_relay", "relay": l10n.t("link.relay")
        default: l10n.t("link.p2p")
        }
        let parts = [
            mode,
            viewModel.videoTelemetry.fps > 0 ? "\(viewModel.videoTelemetry.fps)fps" : nil,
            viewModel.linkQuality.rttMs > 0 ? "\(viewModel.linkQuality.rttMs)ms" : nil
        ].compactMap { $0 }
        Text(parts.joined(separator: " · "))
            .font(.caption2.monospacedDigit())
            .foregroundStyle(palette.muted)
            .textCase(nil)
    }
}

private struct RemoteSheetDiagnosticsFooter: View {
    var viewModel: MobileSessionViewModel
    let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    var body: some View {
        let media = viewModel.videoTelemetry
        VStack(alignment: .leading, spacing: 3) {
            Text(l10n.t(viewModel.videoStage.labelKey))
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.ink)
            if let stats = viewModel.hostVideoStats {
                Text(String(format: l10n.t("ws.stats_host"), stats.captureFps, stats.encodeFps, stats.writeFps)
                     + " · "
                     + String(format: l10n.t("ws.stats_delay"), stats.encodeMs, stats.queueMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.muted)
            }
            Text(String(format: l10n.t("ws.stats_layer"), media.fps, media.queueMs, media.resyncs))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.muted)
        }
        .padding(.vertical, 2)
    }
}

/// One touch stream owns taps, drags, scrolling and transforms. Once a gesture
/// commits, a noisy change in finger spacing cannot turn a scroll into a pinch.
private struct WorkspaceTouchSurface: UIViewRepresentable {
    let windowID: UInt32
    let trackpad: Bool
    let canControl: Bool
    let panSingle: Bool
    let zoomed: Bool
    let zoomLocked: Bool
    let projection: RemoteViewportProjection
    let model: MobileSessionViewModel
    let scroll: InertialScrollEngine?
    let onPointerDown: () -> Void
    let onDoubleTapLocalZoom: (CGPoint) -> Void
    let onClick: (CGPoint, UInt32) -> Void
    let onRightClick: (CGPoint) -> Void
    let onKeyboard: () -> Void
    let onTransform: (CGPoint, CGSize, CGFloat) -> Void
    let onFollow: (CGPoint) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.isMultipleTouchEnabled = true
        view.installPointerRecognizers()
        view.surface = self
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        if let old = view.surface, old.windowID != windowID || old.trackpad != trackpad || old.canControl != canControl ||
            old.projection.center != projection.center {
            view.cancelInteraction()
        }
        view.surface = self
    }

    static func dismantleUIView(_ view: TouchView, coordinator: ()) {
        view.cancelInteraction()
        view.surface = nil
    }

    final class TouchView: UIView {
        var surface: WorkspaceTouchSurface?
        private var touches = Set<UITouch>()
        private var intent = WorkspaceTouchIntent.pending
        private var start = CGPoint.zero
        private var previous = CGPoint.zero
        private var anchor = CGPoint.zero
        private var previousSpan: CGFloat = 0
        private var beganAt: TimeInterval = 0
        private var doubleTap = false
        private var braked = false
        private var validStart = false
        private var fingers = 0

        func installPointerRecognizers() {
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:))))
            let wheel = UIPanGestureRecognizer(target: self, action: #selector(handleWheel(_:)))
            wheel.allowedTouchTypes = []
            wheel.allowedScrollTypesMask = .all
            addGestureRecognizer(wheel)
            let pointer = PointerButtonRecognizer(target: self, action: #selector(handleButton(_:)))
            pointer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            addGestureRecognizer(pointer)
        }

        @objc private func handleHover(_ gr: UIHoverGestureRecognizer) {
            guard gr.state == .began || gr.state == .changed else { return }
            sendPointer(gr.location(in: self), type: 0, button: 0, clicks: 0)
        }

        @objc private func handleWheel(_ gr: UIPanGestureRecognizer) {
            let delta = gr.translation(in: self)
            gr.setTranslation(.zero, in: self)
            let point = gr.location(in: self)
            guard delta != .zero, let surface, surface.canControl, surface.windowID == surface.model.activeWindowId,
                  surface.projection.containsVideo(point) else { return }
            let norm = surface.projection.normalizedPoint(point)
            surface.model.sendScrollNormalized(nx: Float(norm.x), ny: Float(norm.y), dx: Float(delta.x), dy: Float(delta.y))
        }

        @objc private func handleButton(_ gr: PointerButtonRecognizer) {
            let type: UInt8
            switch gr.state {
            case .began: type = 1
            case .changed: type = 3
            case .ended, .cancelled: type = 2
            default: return
            }
            sendPointer(gr.location(in: self), type: type, button: gr.button, clicks: gr.clicks)
        }

        private func sendPointer(_ point: CGPoint, type: UInt8, button: UInt32, clicks: UInt32) {
            guard touches.isEmpty, let surface, surface.canControl, surface.windowID == surface.model.activeWindowId,
                  type >= 2 || surface.projection.containsVideo(point) else { return }
            if type == 1 {
                surface.scroll?.cancelMomentumAndBrake()
                surface.onPointerDown()
            }
            let norm = surface.projection.normalizedPoint(point)
            surface.model.sendHardwarePointer(nx: Float(norm.x), ny: Float(norm.y), eventType: type, button: button, clickCount: clicks)
        }

        private func geometry() -> (CGPoint, CGFloat) {
            let points = touches.map { $0.location(in: self) }
            let n = CGFloat(max(1, points.count))
            let center = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / n, y: $0.y + $1.y / n) }
            let span = points.count == 2 ? hypot(points[1].x - points[0].x, points[1].y - points[0].y) : 0
            return (center, span)
        }

        override func touchesBegan(_ added: Set<UITouch>, with event: UIEvent?) {
            let added = added.filter { $0.type != .indirectPointer }
            guard let surface, let first = added.first else { return }
            if touches.isEmpty {
                surface.model.releasePointer()
                braked = surface.scroll?.cancelMomentumAndBrake() == true && !surface.trackpad
            } else {
                finish(cancelled: true)
            }
            touches.formUnion(added)
            fingers = touches.count
            intent = fingers <= 3 ? .pending : .ignored
            (start, previousSpan) = geometry()
            previous = start
            beganAt = first.timestamp
            doubleTap = fingers == 1 && first.tapCount == 2
            validStart = surface.trackpad || surface.projection.containsVideo(start)
            anchor = surface.trackpad ? surface.model.cursorPos : surface.projection.normalizedPoint(start)
        }

        override func touchesMoved(_ moved: Set<UITouch>, with event: UIEvent?) {
            guard let surface, surface.windowID == surface.model.activeWindowId, touches.count == fingers,
                  intent != .ignored, let time = moved.first(where: { touches.contains($0) })?.timestamp else { return }
            let (point, span) = geometry()
            if intent == .pending {
                intent = .decide(fingers: fingers, travel: hypot(point.x - start.x, point.y - start.y),
                                 spanChange: abs(span - previousSpan), held: time - beganAt,
                                 trackpad: surface.trackpad, panSingle: surface.panSingle, zoomed: surface.zoomed,
                                 canControl: surface.canControl, validStart: validStart, doubleTap: doubleTap,
                                 zoomLocked: surface.zoomLocked)
                if intent == .pending { return }
                if intent == .drag {
                    surface.model.sendHardwarePointer(nx: Float(anchor.x), ny: Float(anchor.y), eventType: 1, button: 0, clickCount: 1)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } else if intent == .scroll {
                    surface.scroll?.onScrollBegan(nx: Float(anchor.x), ny: Float(anchor.y), now: time)
                }
            }
            let delta = CGSize(width: point.x - previous.x, height: point.y - previous.y)
            switch intent {
            case .drag, .pointer:
                let tf = surface.projection
                let next: CGPoint
                if surface.trackpad {
                    let cursor = surface.model.cursorPos
                    next = CGPoint(x: cursor.x + delta.width * 1.35 / max(1, tf.fittedSize.width * tf.scale),
                                   y: cursor.y + delta.height * 1.35 / max(1, tf.fittedSize.height * tf.scale))
                } else {
                    next = tf.normalizedPoint(point)
                }
                surface.model.sendHardwarePointer(nx: Float(next.x), ny: Float(next.y), eventType: intent == .drag ? 3 : 0, button: 0,
                                                  clickCount: intent == .drag ? 1 : 0)
                if surface.trackpad { surface.onFollow(surface.model.cursorPos) }
            case .scroll:
                let tf = surface.projection
                let renderedW = max(1.0, tf.fittedSize.width * tf.scale)
                let renderedH = max(1.0, tf.fittedSize.height * tf.scale)
                let topo = surface.model.windowTopology.first { $0.window_id == surface.windowID }
                let adapt = surface.model.activeAdaptState
                let logicalW: CGFloat = {
                    if let aw = adapt.actualWindowWidth, aw > 1 { return CGFloat(aw) }
                    if let tw = topo?.width, tw > 1 { return CGFloat(tw) }
                    if surface.model.videoTelemetry.width > 1 { return CGFloat(surface.model.videoTelemetry.width) * 0.5 }
                    return 1280
                }()
                let logicalH: CGFloat = {
                    if let ah = adapt.actualWindowHeight, ah > 1 { return CGFloat(ah) }
                    if let th = topo?.height, th > 1 { return CGFloat(th) }
                    if surface.model.videoTelemetry.height > 1 { return CGFloat(surface.model.videoTelemetry.height) * 0.5 }
                    return 720
                }()
                let sx = min(3.0, max(0.15, logicalW / renderedW))
                let sy = min(3.0, max(0.15, logicalH / renderedH))
                surface.scroll?.onScrollDelta(
                    nx: Float(anchor.x),
                    ny: Float(anchor.y),
                    dx: Float(delta.width * sx),
                    dy: Float(delta.height * sy),
                    now: time
                )
            case .pan, .pinch:
                let factor = intent == .pinch && previousSpan > 0 ? span / previousSpan : 1
                surface.onTransform(previous, delta, factor)
            default: break
            }
            previous = point
            previousSpan = span
        }

        override func touchesEnded(_ ended: Set<UITouch>, with event: UIEvent?) {
            let ended = ended.intersection(touches)
            guard !ended.isEmpty else { return }
            defer { touches.subtract(ended) }
            guard let surface, surface.windowID == surface.model.activeWindowId, let first = ended.first else {
                finish(cancelled: true)
                return
            }
            if intent == .pending {
                let held = first.timestamp - beganAt
                if fingers == 3 && held <= 0.35 && surface.canControl {
                    surface.onKeyboard()
                } else if !surface.canControl && !surface.zoomLocked && !braked && fingers == 1 && doubleTap {
                    surface.onDoubleTapLocalZoom(start)
                } else if validStart && surface.canControl && !braked {
                    if (fingers == 2 && held <= 0.35) || (fingers == 1 && held >= 0.42) {
                        surface.onRightClick(start)
                    } else if fingers == 1 {
                        surface.onClick(anchor, doubleTap ? 2 : 1)
                    }
                }
            }
            finish(cancelled: false, now: first.timestamp)
        }

        override func touchesCancelled(_ cancelled: Set<UITouch>, with event: UIEvent?) {
            if !touches.isDisjoint(with: cancelled) { cancelInteraction() }
        }

        func cancelInteraction() {
            finish(cancelled: true)
            surface?.model.releasePointer()
            touches.removeAll()
        }

        private func finish(cancelled: Bool, now: TimeInterval = CACurrentMediaTime()) {
            if intent == .drag { surface?.model.releasePointer() }
            if intent == .scroll { surface?.scroll?.onScrollEnded(now: now, cancelled: cancelled) }
            if cancelled { surface?.scroll?.cancelMomentumAndBrake() }
            intent = .ignored
        }
    }
}

// Start recognition immediately on a mouse press so SwiftUI's touch gestures
// do not also turn a trackpad drag into a tap or a long press.
private final class PointerButtonRecognizer: UIGestureRecognizer {
    private(set) var button: UInt32 = 0
    private(set) var clicks: UInt32 = 1

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, touch.type == .indirectPointer else { state = .failed; return }
        button = event.buttonMask.contains(.secondary) ? 1 : (event.buttonMask.contains(.primary) ? 0 : 2)
        clicks = UInt32(max(1, touch.tapCount))
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { state = .changed }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .ended }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
}
