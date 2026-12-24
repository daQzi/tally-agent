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
    @AppStorage("dingpin.ios.full_bleed_canvas") private var fullBleedCanvas: Bool = false
    @State private var fullDesktopToolbarExpanded: Bool = false
    @State private var manualFullDesktopLandscape: Bool? = nil
    @State private var wasFullDesktopOrientationApplied: Bool = false
    @State private var appliedSmartZoomKey: String? = nil
    @State private var snugSyncGate = MobileViewportSyncGate()
    @State private var snugSyncTask: Task<Void, Never>? = nil
    @State private var showWindows = false
    @State private var closeTarget: AppWindowBrief?
    @State private var showSessionMenu: Bool = false
    @State private var showDiagSheet: Bool = false
    @State private var showKeyboardDock: Bool = false
    @State private var autoOpenedKeyboard: Bool = false
    @State private var showDebugHUD: Bool = false
    @State private var showDiagnosticsSection: Bool = false
    @State private var showAdvancedQuality: Bool = false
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
              viewModel.snugController.spec.enabled,
              !viewModel.snugController.isBundleExcluded(viewModel.activeAdaptState.bundleId) else { return nil }
        return ChatPanes(window: viewModel.windowTopology.first { $0.id == viewModel.activeWindowId },
                         adapt: viewModel.activeAdaptState)
    }

    private var visiblePane: SplitFocusMode { chatPanes == nil ? .full : viewModel.splitFocus }

    public var body: some View {
        let isFullDesktop = viewModel.activeWindowId == DingPinLinkConstants.fullDesktopWindowID ||
            viewModel.activeAdaptState.bundleId == DingPinLinkConstants.fullDesktopBundleID
        let isHandheldBezel = viewModel.remoteBezelMode == .handheldBezel
        let fullBleed = !isHandheldBezel && fullBleedCanvas

        GeometryReader { outerGeo in
            let isTablet = UIDevice.current.userInterfaceIdiom == .pad || min(outerGeo.size.width, outerGeo.size.height) >= 600
            let isLandscape = outerGeo.size.width > outerGeo.size.height

            ZStack(alignment: .bottom) {
                if isFullDesktop {
                    ZStack(alignment: .topTrailing) {
                        remoteVideoViewport(palette: palette, isTablet: isTablet, isFullDesktop: true)
                            .ignoresSafeArea()

                        fullDesktopFloatingToolbar(
                            isLandscape: isLandscape,
                            isFullDesktop: true,
                            viewportSize: canvasSizePt.width > 0 ? canvasSizePt : outerGeo.size
                        )
                        .padding(.top, 10)
                        .padding(.trailing, 10)
                    }
                } else {
                    ZStack {
                        // Keep viewport size constant when toggling dock / keyboard strip.
                        remoteVideoViewport(palette: palette, isTablet: isTablet, isFullDesktop: false)
                            .clipShape(RoundedRectangle(cornerRadius: isHandheldBezel ? 24 : 0, style: .continuous))
                            .overlay {
                                if isHandheldBezel {
                                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                                        .strokeBorder(palette.border, lineWidth: 1)
                                        .allowsHitTesting(false)
                                }
                            }
                            .padding(.top, fullBleed ? 0 : 54)
                            .padding(.bottom, fullBleed ? 0 : 62)
                            .padding(.horizontal, isHandheldBezel ? 9 : 0)
                            .ignoresSafeArea(fullBleed ? .container : [], edges: .all)

                        VStack(spacing: 0) {
                            VStack(spacing: 0) {
                                remoteSessionHeader(isFullDesktop: false)
                                if chatPanes != nil && !showKeyboardDock {
                                    Picker(l10n.t("ws.split_focus"), selection: $viewModel.splitFocus) {
                                        ForEach(SplitFocusMode.allCases) { Text($0.label).tag($0) }
                                    }
                                    .pickerStyle(.segmented)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                }
                            }
                            .background(fullBleed ? palette.surface.opacity(0.86) : Color.clear)

                            Spacer()

                            if !showKeyboardDock {
                                remoteFrameDock(isLandscape: isLandscape, isFullDesktop: false)
                                    .background(fullBleed ? palette.surface : palette.canvas)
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
                        showRefocusInput: showKeyboardDock && pan.height != 0,
                        onRefocusInput: { pan = CGSize(width: pan.width, height: 0) },
                        onDismiss: {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                autoOpenedKeyboard = false
                                showKeyboardDock = false
                            }
                        }
                    )
                }
            }
            .onAppear {
                updateFullDesktopOrientation(isFullDesktop: isFullDesktop)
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
                    autoOpenedKeyboard = true
                    showKeyboardDock = true
                } else if autoOpenedKeyboard {
                    autoOpenedKeyboard = false
                    showKeyboardDock = false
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
        .background(palette.canvas.ignoresSafeArea())
        .sheet(isPresented: $showWindows, onDismiss: { closeTarget = nil }) {
            windowList.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSessionMenu) {
            sessionControlSheet(palette: palette)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showGestureGuide) {
            gestureGuideSheet(palette: palette)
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
        guard viewModel.videoTelemetry.width > 0, viewModel.videoTelemetry.height > 0 else { return }
        let key = "\(viewModel.activeWindowId)|\(isLandscape)|\(viewModel.fullDesktopViewMode.rawValue)"
        guard appliedSmartZoomKey != key, !zoomLocked else { return }
        let videoSize = CGSize(width: CGFloat(viewModel.videoTelemetry.width), height: CGFloat(viewModel.videoTelemetry.height))
        let targetZoom = RemoteViewportProjection.fullDesktopSmartZoom(container: size, video: videoSize)
        appliedSmartZoomKey = key
        if targetZoom > 1.05, zoom <= 1.03 {
            zoom = targetZoom
            pan = .zero
        }
    }

    @ViewBuilder
    private func fullDesktopFloatingToolbar(isLandscape: Bool, isFullDesktop: Bool, viewportSize: CGSize) -> some View {
        HStack(spacing: 2) {
            Button {
                viewModel.exitRemoteToHome()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("ws.overlay_back"))

            if fullDesktopToolbarExpanded {
                Text(activePinDisplayTitle(isFullDesktop: isFullDesktop))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .frame(maxWidth: 120)
                    .padding(.horizontal, 4)
            }

            Button {
                if zoom > 1.03 {
                    zoom = 1.0
                    pan = .zero
                    zoomLocked = false
                    zoomSingleFingerMode = .scrollPage
                } else {
                    let videoSize = CGSize(
                        width: CGFloat(max(1, viewModel.videoTelemetry.width)),
                        height: CGFloat(max(1, viewModel.videoTelemetry.height))
                    )
                    let smart = viewModel.videoTelemetry.width > 0
                        ? RemoteViewportProjection.fullDesktopSmartZoom(container: viewportSize, video: videoSize)
                        : 1.8
                    zoom = smart > 1.05 ? smart : 1.8
                    pan = .zero
                }
            } label: {
                Text(l10n.t(zoom > 1.03 ? "ws.overview_short" : "ws.focus_short"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(zoom > 1.03 ? palette.azure : palette.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(zoom > 1.03 ? palette.azureSoft : Color.clear, in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                rotateSessionOrientation(isLandscape: isLandscape, isFullDesktop: isFullDesktop)
            } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t(isLandscape ? "ws.overlay_rotate_portrait" : "ws.overlay_rotate_landscape"))

            Button {
                autoOpenedKeyboard = true
                showKeyboardDock = true
            } label: {
                Image(systemName: "keyboard")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("remote.pod.keyboard"))

            if fullDesktopToolbarExpanded {
                Button {
                    zoomLocked.toggle()
                    triggerSwipeToast(message: l10n.t(zoomLocked ? "ws.zoom_locked" : "ws.zoom_unlocked"))
                } label: {
                    Image(systemName: zoomLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(zoomLocked ? palette.amber : palette.ink)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t(zoomLocked ? "ws.zoom_locked" : "ws.zoom_lock"))

                Button {
                    viewModel.toggleTouchMode()
                } label: {
                    Image(systemName: viewModel.touchMode == .directTouch ? "hand.tap" : "cursorarrow")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.ink)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t(viewModel.touchMode == .directTouch ? "remote.pod.touch_direct" : "remote.pod.touch_trackpad"))
            }

            Button {
                showSessionMenu = true
            } label: {
                Image(systemName: fullDesktopToolbarExpanded ? "ellipsis" : "slider.horizontal.3")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.ink)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("common.more"))

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    fullDesktopToolbarExpanded.toggle()
                }
            } label: {
                Image(systemName: fullDesktopToolbarExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.muted)
                    .frame(width: 32, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t(fullDesktopToolbarExpanded ? "ws.toolbar_collapse" : "ws.toolbar_expand"))
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(palette.surface.opacity(0.92), in: Capsule())
        .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: 0.75))
    }

    private func remoteSessionHeader(isFullDesktop: Bool) -> some View {
        HStack(spacing: 9) {
            Button {
                viewModel.exitRemoteToHome()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(l10n.t("ws.overlay_back"))
            VStack(alignment: .leading, spacing: 2) {
                Text(activePinDisplayTitle(isFullDesktop: isFullDesktop))
                    .font(.headline)
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                if !viewModel.hostName.isEmpty {
                    Text(viewModel.hostName)
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            let windows = viewModel.switchableWindows
            if let index = windows.firstIndex(where: { $0.id == viewModel.activeWindowId }),
               windows.count > 1 || viewModel.allowControl {
                Button {
                    viewModel.requestHostAppLibrary(includeInstalled: false)
                    showWindows = true
                } label: {
                    Label("\(index + 1)/\(windows.count)", systemImage: "rectangle.on.rectangle")
                        .font(.subheadline.monospacedDigit()).frame(minHeight: 44)
                }.accessibilityLabel(l10n.t("workspace.windows"))
            } else {
            Circle().fill(palette.emerald).frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(l10n.t("common.connected"))
                .font(.caption)
                .foregroundStyle(palette.muted)
                .fixedSize()
            }
        }
        .frame(minHeight: 50)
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
        let zoomed = zoom > 1.03
        return HStack(spacing: 5) {
            remoteFrameTool(trackpad ? "cursorarrow" : "hand.tap",
                            l10n.t(trackpad ? "remote.pod.touch_trackpad" : "remote.pod.touch_direct"),
                            selected: trackpad) {
                viewModel.toggleTouchMode()
            }
            remoteFrameTool("keyboard", l10n.t("remote.pod.keyboard")) {
                autoOpenedKeyboard = true
                showKeyboardDock = true
            }
            remoteFrameTool("rotate.right", l10n.t(isLandscape ? "ws.overlay_rotate_portrait" : "ws.overlay_rotate_landscape")) {
                rotateSessionOrientation(isLandscape: isLandscape, isFullDesktop: isFullDesktop)
            }
            remoteFrameTool(zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            l10n.t(zoomed ? "ws.zoom_reset_short" : "workspace.zoom_in"), selected: zoomed) {
                if zoomed {
                    zoom = 1.0
                    pan = .zero
                    zoomLocked = false
                    zoomSingleFingerMode = .scrollPage
                } else {
                    zoom = 1.7
                    pan = .zero
                }
            }
            remoteFrameTool("ellipsis", l10n.t("common.more")) {
                showSessionMenu = true
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
    }

    private func remoteFrameTool(
        _ icon: String, _ label: String, selected: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                Text(label)
                    .font(.caption2.weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(selected ? palette.azure : palette.ink)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(selected ? palette.azureSoft : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func remoteTouchPicker() -> some View {
        Picker(l10n.t("workspace.gestures"), selection: Binding(
            get: { viewModel.touchMode },
            set: { newValue in
                if newValue != viewModel.touchMode { viewModel.toggleTouchMode() }
            }
        )) {
            ForEach(TouchMode.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .tint(palette.azure)
    }

    private func remoteVideoViewport(palette: DingPinMobilePalette, isTablet: Bool, isFullDesktop: Bool) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let tf = viewportTransform(in: size, isFullDesktop: isFullDesktop)
            ZStack {
                isFullDesktop ? Color.black : palette.canvas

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
                    MacCursorOverlayView(
                        hotspot: tf.screenPoint(normalized: viewModel.cursorPos),
                        cursorKind: viewModel.cursorKind,
                        accentColor: palette.emerald
                    )
                }

                if viewModel.videoStage != .ready {
                    ZStack {
                        Color(uiColor: .systemBackground)
                        VStack(spacing: 14) {
                            if !viewModel.videoStage.isError { ProgressView() }
                            Text(l10n.t(viewModel.videoStage.labelKey)).font(.callout).foregroundStyle(palette.ink)
                            if viewModel.videoStage.isError {
                                Button(l10n.t("ws.retry_window")) { viewModel.retryRemoteWindow() }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }.frame(width: size.width, height: size.height).contentShape(Rectangle())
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
                            debugHudView()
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
            .onChange(of: "\(viewModel.videoTelemetry.width)x\(viewModel.videoTelemetry.height)") { _, _ in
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
        let excluded = s.excludedBundleIDs.sorted().joined(separator: ",")
        let pct = s.densityPercent.map(String.init) ?? "nil"
        return "\(s.enabled)|\(s.densityPreset.rawValue)|\(pct)|\(s.followRotation)|\(excluded)|\(viewModel.activeAdaptState.bundleId)|\(s.disconnectGrace.rawValue)|\(s.preserveWidthOnOverflow)|\(isTablet)"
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

            let syncedWindowID = viewModel.activeWindowId
            guard viewModel.snugController.spec.enabled,
                  !curFullDesktop,
                  viewModel.allowControl else {
                return
            }
            for delayMs in [700, 1100] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled, viewModel.activeWindowId == syncedWindowID else { return }
                let status = viewModel.activeAdaptState.adaptStatus ?? ""
                if viewModel.activeAdaptState.mobileStageFitActive ||
                    status == "permission_missing" ||
                    status == "read_only_mode" ||
                    status == "fullscreen_locked" {
                    return
                }
                let retryBundle = viewModel.activeAdaptState.bundleId
                if !retryBundle.isEmpty && viewModel.snugController.isBundleExcluded(retryBundle) {
                    return
                }
                let retrySize = canvasSizePt.width > 0 ? canvasSizePt : curSize
                guard retrySize.width >= 180, retrySize.height >= 180,
                      !showKeyboardDock, keyboardFrame.isNull, zoom <= 1.03 else {
                    return
                }
                viewModel.syncSnugViewport(
                    canvasWidthPt: Float(retrySize.width),
                    canvasHeightPt: Float(retrySize.height),
                    densityScale: scale,
                    isTablet: isTablet
                )
            }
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
                Section {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                        spacing: 8
                    ) {
                        quickTile(l10n.t("ws.quick_privacy"), symbol: "eye.slash", active: viewModel.privacyCurtainEnabled, palette: palette) {
                            viewModel.togglePrivacyCurtain(!viewModel.privacyCurtainEnabled, lockOnExit: viewModel.privacyLockOnExit)
                        }
                        quickTile(l10n.t("ws.quick_audio"), symbol: "speaker.wave.2", active: viewModel.audioEnabled, palette: palette) {
                            viewModel.toggleAudio()
                        }
                        quickTile(l10n.t("ws.quick_clipboard"), symbol: "doc.on.clipboard", palette: palette) {
                            viewModel.pushClipboardTextToHost()
                            showSessionMenu = false
                        }
                        quickTile(l10n.t("ws.quick_restore"), symbol: "arrow.uturn.backward.square", palette: palette) {
                            viewModel.requestRestoreAllHostWindows()
                            showSessionMenu = false
                        }
                    }
                    if viewModel.privacyCurtainEnabled {
                        Toggle(l10n.t("ws.privacy_lock_exit"), isOn: Binding(
                            get: { viewModel.privacyLockOnExit },
                            set: { viewModel.togglePrivacyCurtain(true, lockOnExit: $0) }
                        ))
                    }
                }

                Section(l10n.t("ws.quality_header")) {
                    Picker(l10n.t("ws.quality_header"), selection: Binding(
                        get: { viewModel.streamQualityPreset.compactTier },
                        set: { tier in
                            if tier != viewModel.streamQualityPreset {
                                viewModel.selectStreamQuality(tier)
                            }
                        }
                    )) {
                        ForEach(StreamQualityPreset.compactCases) { preset in
                            Text(preset.compactLabel).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(viewModel.streamQualityPreset.detailLabel)
                        .font(.caption)
                        .foregroundStyle(palette.muted)

                    DisclosureGroup(l10n.t("ws.quality_advanced"), isExpanded: $showAdvancedQuality) {
                        qualityPresetGrid(palette: palette)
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
                    }
                }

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
                    } else {
                        Picker(l10n.t("ws.adapt_header"), selection: Binding(
                            get: { viewModel.displayMode },
                            set: { viewModel.setDisplayMode($0) }
                        )) {
                            if viewModel.supportsVirtualDisplay {
                                Text(l10n.t("settings.dedicated")).tag("dedicated")
                            }
                            Text(l10n.t("settings.fit")).tag("fit")
                            Text(l10n.t("settings.original")).tag("original")
                        }
                        .pickerStyle(.segmented)

                        if viewModel.displayMode != "original" && viewModel.snugController.spec.enabled {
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

                Section {
                    DisclosureGroup(l10n.t("ws.more_diagnostics"), isExpanded: $showAdvancedControls) {
                        Toggle(l10n.t("ws.zoom_lock"), isOn: Binding(
                            get: { zoomLocked },
                            set: { newValue in
                                zoomLocked = newValue
                                triggerSwipeToast(message: l10n.t(newValue ? "ws.zoom_locked" : "ws.zoom_unlocked"))
                            }
                        ))
                        Toggle(l10n.t("ws.toggle_mute_host"), isOn: Binding(
                            get: { viewModel.muteHostSpeakers },
                            set: { _ in viewModel.toggleMuteHostSpeakers() }
                        ))
                        Toggle(l10n.t("ws.show_round_bezel"), isOn: Binding(
                            get: { viewModel.remoteBezelMode == .handheldBezel },
                            set: { viewModel.setRemoteBezelMode($0 ? .handheldBezel : .frameless) }
                        ))
                        if viewModel.remoteBezelMode == .frameless {
                            Toggle(l10n.t("ws.full_bleed_canvas"), isOn: $fullBleedCanvas)
                        }
                        Picker(l10n.t("ws.zoom_label"), selection: Binding(
                            get: { viewModel.videoFitMode },
                            set: { if $0 != viewModel.videoFitMode { viewModel.toggleVideoFitMode() } }
                        )) {
                            Text(l10n.t("fit.short")).tag(VideoFitMode.fit)
                            Text(l10n.t("fill.short")).tag(VideoFitMode.fill)
                        }
                        .pickerStyle(.segmented)

                        remoteTouchPicker()

                        if viewModel.snugController.spec.enabled {
                            Toggle(l10n.t("snug.follow_rotation"), isOn: Binding(
                                get: { viewModel.snugController.spec.followRotation },
                                set: { _ in viewModel.toggleSnugFollowRotation() }
                            ))
                            Button(l10n.t("snug.restore_all_now")) {
                                viewModel.restoreSnugWindowsNow()
                                showSessionMenu = false
                            }
                        }
                        if viewModel.activeAdaptState.supportsMobileStageFit {
                            Toggle(l10n.t("ws.stage_fit"), isOn: Binding(
                                get: { viewModel.activeAdaptState.mobileStageFitActive },
                                set: { _ in viewModel.toggleMobileStageFit() }
                            ))
                        }

                        Button(l10n.t("tab.link_diagnostics")) {
                            showSessionMenu = false
                            showDiagSheet = true
                        }
                        Button(l10n.t("ws.action_gestures")) {
                            showSessionMenu = false
                            showGestureGuide = true
                        }
                        Button(l10n.t("remote.longpress_rightclick")) {
                            viewModel.triggerOrArmRightClick()
                            showSessionMenu = false
                        }

                        DisclosureGroup(l10n.t("ws.diagnostics"), isExpanded: $showDiagnosticsSection) {
                            Text(l10n.t(viewModel.videoStage.labelKey))
                            if let stats = viewModel.hostVideoStats {
                                Text(String(format: l10n.t("ws.stats_host"), stats.captureFps, stats.encodeFps, stats.writeFps))
                                Text(String(format: l10n.t("ws.stats_delay"), stats.encodeMs, stats.queueMs))
                            }
                            let media = viewModel.videoTelemetry
                            Text(String(format: l10n.t("ws.stats_layer"), media.fps, media.queueMs, media.resyncs))
                            Toggle(l10n.t("ws.toggle_hud"), isOn: $showDebugHUD)
                            Button(l10n.t("ws.action_keyframe")) {
                                viewModel.requestKeyframe()
                                showSessionMenu = false
                            }
                        }
                    }
                }

                Section {
                    Button(l10n.t("lobby.back_to_devices"), role: .destructive) {
                        showSessionMenu = false
                        viewModel.disconnect()
                    }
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

    private func legacySessionControlSheet(palette: DingPinMobilePalette) -> some View {
        NavigationStack {
            Form {
                Section(l10n.t("ws.quality_header")) {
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
                    Text(viewModel.streamQualityPreset.detailLabel)
                        .font(.caption)
                        .foregroundStyle(palette.muted)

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
                }

                Section(l10n.t("ws.desktop_view_title")) {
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
                    Toggle(l10n.t("ws.zoom_lock"), isOn: Binding(
                        get: { zoomLocked },
                        set: { newValue in
                            zoomLocked = newValue
                            triggerSwipeToast(message: l10n.t(newValue ? "ws.zoom_locked" : "ws.zoom_unlocked"))
                        }
                    ))
                }

                Section {
                    remoteTouchPicker()
                } header: {
                    Text(l10n.t("workspace.gestures"))
                }
                Section {
                    Toggle(l10n.t("workspace.show_frame"), isOn: Binding(
                        get: { viewModel.remoteBezelMode == .handheldBezel },
                        set: { viewModel.setRemoteBezelMode($0 ? .handheldBezel : .frameless) }
                    ))
                }

                Section(l10n.t("ws.controls")) {
                    Toggle(l10n.t("ws.toggle_audio"), isOn: Binding(
                        get: { viewModel.audioEnabled },
                        set: { _ in viewModel.toggleAudio() }
                    ))
                    Toggle(l10n.t("ws.toggle_mute_host"), isOn: Binding(
                        get: { viewModel.muteHostSpeakers },
                        set: { _ in viewModel.toggleMuteHostSpeakers() }
                    ))
                    Toggle(l10n.t("ws.privacy_curtain_title"), isOn: Binding(
                        get: { viewModel.privacyCurtainEnabled },
                        set: { viewModel.togglePrivacyCurtain($0, lockOnExit: viewModel.privacyLockOnExit) }
                    ))
                    if viewModel.privacyCurtainEnabled {
                        Toggle(l10n.t("ws.privacy_lock_exit"), isOn: Binding(
                            get: { viewModel.privacyLockOnExit },
                            set: { viewModel.togglePrivacyCurtain(true, lockOnExit: $0) }
                        ))
                    }
                    if viewModel.activeAdaptState.supportsMobileStageFit {
                        Toggle(l10n.t("ws.stage_fit"), isOn: Binding(
                            get: { viewModel.activeAdaptState.mobileStageFitActive },
                            set: { _ in viewModel.toggleMobileStageFit() }
                        ))
                    }
                    if viewModel.remoteBezelMode == .frameless {
                        Toggle(l10n.t("ws.full_bleed_canvas"), isOn: $fullBleedCanvas)
                    }
                }

                Section(viewModel.snugController.spec.enabled ? l10n.t("snug.layout_fit") : l10n.t("snug.layout_original")) {
                    Toggle(l10n.t("snug.layout_fit"), isOn: Binding(
                        get: { viewModel.snugController.spec.enabled },
                        set: { _ in viewModel.toggleSnugEnabled() }
                    ))
                    if viewModel.snugController.spec.enabled {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l10n.t("ws.text_size_label"))
                                .font(.caption)
                                .foregroundStyle(palette.muted)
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

                        Toggle(l10n.t("snug.follow_rotation"), isOn: Binding(
                            get: { viewModel.snugController.spec.followRotation },
                            set: { _ in viewModel.toggleSnugFollowRotation() }
                        ))

                        Button(l10n.t("snug.restore_all_now")) {
                            viewModel.restoreSnugWindowsNow()
                            showSessionMenu = false
                        }
                    }
                }

                Section {
                    Button(l10n.t("tab.link_diagnostics")) {
                        showSessionMenu = false
                        showDiagSheet = true
                    }
                    Button(l10n.t("ws.action_push_clip")) {
                        viewModel.pushClipboardTextToHost()
                        showSessionMenu = false
                    }
                    Button(l10n.t("ws.action_gestures")) {
                        showSessionMenu = false
                        showGestureGuide = true
                    }
                    Button(l10n.t("remote.longpress_rightclick")) {
                        viewModel.triggerOrArmRightClick()
                        showSessionMenu = false
                    }
                }

                Section {
                    DisclosureGroup(l10n.t("ws.diagnostics"), isExpanded: $showDiagnosticsSection) {
                        Text(l10n.t(viewModel.videoStage.labelKey))
                        if let stats = viewModel.hostVideoStats {
                            Text(String(format: l10n.t("ws.stats_host"), stats.captureFps, stats.encodeFps, stats.writeFps))
                            Text(String(format: l10n.t("ws.stats_delay"), stats.encodeMs, stats.queueMs))
                        }
                        let media = viewModel.videoTelemetry
                        Text(String(format: l10n.t("ws.stats_layer"), media.fps, media.queueMs, media.resyncs))
                        Toggle(l10n.t("ws.toggle_hud"), isOn: $showDebugHUD)
                        Button(l10n.t("ws.action_keyframe")) {
                            viewModel.requestKeyframe()
                            showSessionMenu = false
                        }
                    }
                }

                Section {
                    Button(l10n.t("lobby.back_to_devices"), role: .destructive) {
                        showSessionMenu = false
                        viewModel.disconnect()
                    }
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
        .tint(palette.azure)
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

    private func debugHudView() -> some View {
        let t = viewModel.videoTelemetry
        let fps = t.fps > 0 ? String(t.fps) : "—"
        return VStack(alignment: .leading, spacing: 2) {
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
        let video = CGSize(width: CGFloat(viewModel.videoTelemetry.width), height: CGFloat(viewModel.videoTelemetry.height))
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

    private func linkBadgeText() -> String {
        let mode: String
        switch viewModel.linkQuality.linkMode.lowercased() {
        case "lan": mode = l10n.t("link.lan")
        case "tailscale": mode = l10n.t("link.tailscale")
        case "wan_relay", "relay": mode = l10n.t("link.relay")
        default: mode = l10n.t("link.p2p")
        }
        var parts = [mode]
        if viewModel.videoTelemetry.fps > 0 {
            parts.append("\(viewModel.videoTelemetry.fps)fps")
        }
        if viewModel.linkQuality.rttMs > 0 {
            parts.append("\(viewModel.linkQuality.rttMs)ms")
        }
        return parts.joined(separator: " · ")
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
