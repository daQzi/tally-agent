import CoreGraphics
import Foundation

public struct PlacedMobileWindowRecord: Codable, Sendable, Equatable {
    public let windowID: UInt32
    public let pid: Int32
    public let bundleID: String
    public let title: String
    public let originalX: Double
    public let originalY: Double
    public let originalWidth: Double
    public let originalHeight: Double
    public let wasFullScreen: Bool
    public let wasMinimized: Bool
    public var appliedZoomSteps: Int
    public var maximizedFrame: CGRect?
    public var placedWidth: Double
    public var placedHeight: Double
    public var hasPlacedGeometry: Bool?
    public var userOverridden: Bool?
    public var updatedAtEpochSec: Int64
    public var processLaunchDate: Date?
    public var geometryRestored: Bool?

    public init(
        windowID: UInt32,
        pid: Int32,
        bundleID: String,
        title: String,
        originalX: Double,
        originalY: Double,
        originalWidth: Double,
        originalHeight: Double,
        wasFullScreen: Bool,
        wasMinimized: Bool,
        appliedZoomSteps: Int,
        placedWidth: Double,
        placedHeight: Double,
        hasPlacedGeometry: Bool? = false,
        userOverridden: Bool? = false,
        updatedAtEpochSec: Int64,
        processLaunchDate: Date? = nil,
        geometryRestored: Bool? = nil
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleID = bundleID
        self.title = title
        self.originalX = originalX
        self.originalY = originalY
        self.originalWidth = originalWidth
        self.originalHeight = originalHeight
        self.wasFullScreen = wasFullScreen
        self.wasMinimized = wasMinimized
        self.appliedZoomSteps = appliedZoomSteps
        self.placedWidth = placedWidth
        self.placedHeight = placedHeight
        self.hasPlacedGeometry = hasPlacedGeometry
        self.userOverridden = userOverridden
        self.updatedAtEpochSec = updatedAtEpochSec
        self.processLaunchDate = processLaunchDate
        self.geometryRestored = geometryRestored
    }

    public func matchesProcess(pid: Int32, bundleID: String, launchDate: Date?) -> Bool {
        self.pid == pid &&
            (self.bundleID.isEmpty || self.bundleID == bundleID) &&
            (processLaunchDate == nil || processLaunchDate == launchDate)
    }

    public static func matchesRestoredFrame(
        _ frame: CGRect?, origin: CGPoint, size: CGSize
    ) -> Bool {
        guard let frame else { return false }
        return abs(frame.width - size.width) <= 4 && abs(frame.height - size.height) <= 4 &&
            abs(frame.minX - origin.x) <= 6 && abs(frame.minY - origin.y) <= 6
    }

    public var originalFrame: CGRect {
        CGRect(x: originalX, y: originalY, width: originalWidth, height: originalHeight)
    }
}

/// Computes safe physical-screen restoration targets using real display `visibleFrame` bounds
/// (in CoreGraphics top-left coordinates) without arbitrary insets that reject edge-snapped or
/// full-width windows (e.g. `x=0, w=1470` on a `1470x956` laptop screen).
public enum PhysicalDisplayRestoreGeometry {
    public struct TargetFrame: Equatable, Sendable {
        public let origin: CGPoint
        public let size: CGSize

        public init(origin: CGPoint, size: CGSize) {
            self.origin = origin
            self.size = size
        }
    }

    public static func cocoaVisibleFrameToCG(_ visibleFrame: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: visibleFrame.minX,
            y: primaryScreenHeight - visibleFrame.maxY,
            width: visibleFrame.width,
            height: visibleFrame.height
        )
    }

    /// Only shrink on the source screen. A wide desktop window may not fit there yet.
    public static func preMoveSize(current: CGSize, target: CGSize) -> CGSize {
        CGSize(width: min(current.width, target.width), height: min(current.height, target.height))
    }

    /// Give WindowServer time to settle without delaying a successful move. Share the
    /// retry deadline across a batch, but always give each window its first attempt.
    @MainActor
    public static func restoreWithRetry(
        deadline: ContinuousClock.Instant,
        isCurrent: () -> Bool,
        wait: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        attempt: (Int) async -> Bool
    ) async -> Bool {
        for (index, delay) in [0, 180, 450, 850].enumerated() {
            guard !Task.isCancelled, isCurrent() else { return false }
            if delay > 0 {
                let duration = Duration.milliseconds(delay)
                guard ContinuousClock.now + duration < deadline else { return false }
                do { try await wait(duration) } catch { return false }
                guard !Task.isCancelled, isCurrent(), ContinuousClock.now < deadline else { return false }
            }
            if await attempt(index + 1) { return !Task.isCancelled && isCurrent() }
        }
        return false
    }

    public static func needsPreMoveShrink(
        currentSize: CGSize,
        targetSize: CGSize,
        destinationVisibleFrame: CGRect
    ) -> Bool {
        currentSize.width > destinationVisibleFrame.width
            || currentSize.height > destinationVisibleFrame.height
            || currentSize.width > targetSize.width + 24
            || currentSize.height > targetSize.height + 24
    }

    public static func resolveTarget(
        originalFrame: CGRect,
        targetSize: CGSize,
        physicalVisibleFrames: [CGRect],
        fallbackVisibleFrame: CGRect
    ) -> TargetFrame {
        let validScreens = physicalVisibleFrames.filter { $0.width >= 60 && $0.height >= 60 }
        let fallback = (fallbackVisibleFrame.width >= 60 && fallbackVisibleFrame.height >= 60)
            ? fallbackVisibleFrame
            : CGRect(x: 0, y: 0, width: max(200, targetSize.width), height: max(200, targetSize.height))
        let origCenter = CGPoint(x: originalFrame.midX, y: originalFrame.midY)

        let matchedScreen: CGRect? = validScreens.first(where: { $0.contains(origCenter) })
            ?? validScreens
                .filter { $0.intersects(originalFrame) }
                .max(by: { lhs, rhs in
                    let li = lhs.intersection(originalFrame)
                    let ri = rhs.intersection(originalFrame)
                    return (li.width * li.height) < (ri.width * ri.height)
                })
        let targetScreen = matchedScreen ?? fallback

        let clampedWidth = min(max(targetSize.width, 60), targetScreen.width)
        let clampedHeight = min(max(targetSize.height, 60), targetScreen.height)
        let clampedSize = CGSize(width: clampedWidth, height: clampedHeight)

        let rawOrigin: CGPoint
        if matchedScreen != nil {
            rawOrigin = originalFrame.origin
        } else {
            rawOrigin = CGPoint(
                x: targetScreen.minX + max(0, (targetScreen.width - clampedWidth) * 0.5),
                y: targetScreen.minY + max(0, (targetScreen.height - clampedHeight) * 0.5)
            )
        }
        let maxX = max(targetScreen.minX, targetScreen.maxX - clampedWidth)
        let maxY = max(targetScreen.minY, targetScreen.maxY - clampedHeight)
        let clampedOrigin = CGPoint(
            x: min(max(rawOrigin.x, targetScreen.minX), maxX),
            y: min(max(rawOrigin.y, targetScreen.minY), maxY)
        )
        return TargetFrame(origin: clampedOrigin, size: clampedSize)
    }
}

public enum ZoomAppCategory: String, Codable, Sendable, Equatable {
    case ideOrTerminal = "ide_or_terminal"
    case browserOrWebApp = "browser_or_web"
    case unsupported = "unsupported"
}

public enum ViewportAdaptStatus: String, Codable, Sendable, Equatable {
    case snugExact = "snug_exact"
    case minWidthClamped = "min_width_clamped"
    case fullscreenLocked = "fullscreen_locked"
    case permissionMissing = "permission_missing"
    case readOnlyMode = "read_only_mode"
    case fullDesktop = "full_desktop"
}

public struct ViewportAdaptTelemetry: Codable, Sendable, Equatable {
    public var status: ViewportAdaptStatus
    public var requestedWidth: Double
    public var actualWidth: Double
    public var actualHeight: Double
    public var zoomSupported: Bool
    public var zoomCategory: ZoomAppCategory
    public var recommendedSplitFocus: String?
    public var reasonText: String

    public init(
        status: ViewportAdaptStatus,
        requestedWidth: Double,
        actualWidth: Double,
        actualHeight: Double,
        zoomSupported: Bool,
        zoomCategory: ZoomAppCategory,
        recommendedSplitFocus: String? = nil,
        reasonText: String = ""
    ) {
        self.status = status
        self.requestedWidth = requestedWidth
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.zoomSupported = zoomSupported
        self.zoomCategory = zoomCategory
        self.recommendedSplitFocus = recommendedSplitFocus
        self.reasonText = reasonText
    }

    public static func evaluate(
        isFullScreen: Bool,
        requestedSize: CGSize,
        actualSize: CGSize,
        bundleID: String
    ) -> ViewportAdaptTelemetry {
        let cat = MobileZoomBook.classifyCategory(bundleID)
        let zoomOK = cat != .unsupported
        if isFullScreen {
            return ViewportAdaptTelemetry(
                status: .fullscreenLocked,
                requestedWidth: Double(requestedSize.width),
                actualWidth: Double(actualSize.width),
                actualHeight: Double(actualSize.height),
                zoomSupported: zoomOK,
                zoomCategory: cat,
                recommendedSplitFocus: "right_chat",
                reasonText: "目标应用处于 macOS 系统全屏，系统禁止原地缩小；已建议局部聚焦或可点击退出全屏适配"
            )
        }
        if actualSize.width > requestedSize.width + 40 {
            return ViewportAdaptTelemetry(
                status: .minWidthClamped,
                requestedWidth: Double(requestedSize.width),
                actualWidth: Double(actualSize.width),
                actualHeight: Double(actualSize.height),
                zoomSupported: zoomOK,
                zoomCategory: cat,
                recommendedSplitFocus: "right_chat",
                reasonText: "目标窗口存在最小宽度限制（目标 \(Int(requestedSize.width))pt → 实际 \(Int(actualSize.width))pt），已自动聚焦主内容区"
            )
        }
        return ViewportAdaptTelemetry(
            status: .snugExact,
            requestedWidth: Double(requestedSize.width),
            actualWidth: Double(actualSize.width),
            actualHeight: Double(actualSize.height),
            zoomSupported: zoomOK,
            zoomCategory: cat,
            recommendedSplitFocus: nil,
            reasonText: "单窗比例已精准贴合手机视口"
        )
    }
}

public struct MobileZoomBook: Codable, Sendable, Equatable {
    public var phoneByBundle: [String: Int] = [:]
    public var tabletByBundle: [String: Int] = [:]
    public var defaultStepsOverride: Int?

    public static let stepRange: ClosedRange<Int> = -4...8

    public static let supportedBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "dev.warp.warp-stable",
        "dev.warp.warp",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf",
        "com.trae.app",
        "com.google.antigravity",
        "com.antigravity.ide",
        "dev.antigravity",
        "dev.zed.zed",
        "com.apple.dt.xcode",
        "com.jetbrains.intellij",
        "com.jetbrains.pycharm",
        "com.jetbrains.goland",
        "com.jetbrains.webstorm",
        "com.jetbrains.clion",
        "com.jetbrains.rustrover",
        "md.obsidian"
    ]

    public static let browserAndWebBundleIDs: Set<String> = [
        "com.google.chrome",
        "com.google.chrome.canary",
        "com.apple.safari",
        "com.microsoft.edgemac",
        "company.thebrowser.browser",
        "company.thebrowser.dia",
        "com.brave.browser",
        "org.mozilla.firefox",
        "com.operasoftware.opera",
        "com.vivaldi.vivaldi",
        "com.kagi.kagimacos",
        "notion.id",
        "com.electron.lark",
        "com.bytedance.feishu",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "com.alibaba.dingtalkmac",
        "com.tencent.xinwechat",
        "ru.keepcoder.telegram",
        "com.linear",
        "com.figma.desktop"
    ]

    public init(
        phoneByBundle: [String: Int] = [:],
        tabletByBundle: [String: Int] = [:],
        defaultStepsOverride: Int? = nil
    ) {
        self.phoneByBundle = phoneByBundle
        self.tabletByBundle = tabletByBundle
        self.defaultStepsOverride = defaultStepsOverride
    }

    public static func classifyCategory(_ bundleID: String) -> ZoomAppCategory {
        let low = bundleID.lowercased()
        guard !low.isEmpty else { return .unsupported }
        if supportedBundleIDs.contains(low)
            || low.contains("terminal")
            || low.contains("iterm")
            || low.contains("warp")
            || low.contains("ghostty")
            || low.contains("wezterm")
            || low.contains("alacritty")
            || low.contains("kitty")
            || low.contains("vscode")
            || low.contains("cursor")
            || low.contains("windsurf")
            || low.contains("antigravity")
            || low.contains("xcode")
            || low.contains("jetbrains")
            || low.contains("zed")
            || low.contains("obsidian") {
            return .ideOrTerminal
        }
        if browserAndWebBundleIDs.contains(low)
            || low.contains("chrome")
            || low.contains("safari")
            || low.contains("edgemac")
            || low.contains("firefox")
            || low.contains("brave")
            || low.contains("browser")
            || low.contains("notion")
            || low.contains("feishu")
            || low.contains("lark")
            || low.contains("slack")
            || low.contains("discord")
            || low.contains("dingtalk")
            || low.contains("xinwechat")
            || low.contains("figma") {
            return .browserOrWebApp
        }
        return .unsupported
    }

    public static func isZoomable(_ bundleID: String) -> Bool {
        classifyCategory(bundleID) != .unsupported
    }

    public func defaultSteps(for deviceKind: String) -> Int {
        defaultSteps(for: deviceKind, bundleID: "")
    }

    public func defaultSteps(for deviceKind: String, bundleID: String) -> Int {
        if let ov = defaultStepsOverride {
            return min(max(ov, Self.stepRange.lowerBound), Self.stepRange.upperBound)
        }
        if !bundleID.isEmpty && Self.classifyCategory(bundleID) == .browserOrWebApp {
            return 0
        }
        switch deviceKind.lowercased() {
        case "phone": return 2
        case "tablet": return 1
        default: return 0
        }
    }

    public func targetSteps(for bundleID: String, deviceKind: String) -> Int {
        let low = bundleID.lowercased()
        let dict = (deviceKind.lowercased() == "tablet") ? tabletByBundle : phoneByBundle
        if let v = dict[low] {
            return min(max(v, Self.stepRange.lowerBound), Self.stepRange.upperBound)
        }
        return defaultSteps(for: deviceKind, bundleID: bundleID)
    }

    public mutating func recordSteps(_ steps: Int, for bundleID: String, deviceKind: String) {
        let low = bundleID.lowercased()
        guard !low.isEmpty else { return }
        let clamped = min(max(steps, Self.stepRange.lowerBound), Self.stepRange.upperBound)
        if deviceKind.lowercased() == "tablet" {
            tabletByBundle[low] = clamped
        } else {
            phoneByBundle[low] = clamped
        }
    }
}

public struct MobileViewportRequestSpec: Equatable, Sendable {
    public var enabled: Bool
    public var canvasWidthPt: CGFloat
    public var canvasHeightPt: CGFloat
    public var devicePixelRatio: CGFloat
    public var preferredBaseWidth: UInt32
    public var deviceKind: String
    public var targetWindowID: UInt32
    public var heightOverflowPolicy: UInt32
    public var deferRestoreUntilDisconnect: Bool
    public var disconnectGraceSecs: UInt32

    public init(
        enabled: Bool,
        canvasWidthPt: CGFloat,
        canvasHeightPt: CGFloat,
        devicePixelRatio: CGFloat,
        preferredBaseWidth: UInt32,
        deviceKind: String,
        targetWindowID: UInt32,
        heightOverflowPolicy: UInt32,
        deferRestoreUntilDisconnect: Bool,
        disconnectGraceSecs: UInt32
    ) {
        self.enabled = enabled
        self.canvasWidthPt = canvasWidthPt
        self.canvasHeightPt = canvasHeightPt
        self.devicePixelRatio = devicePixelRatio
        self.preferredBaseWidth = preferredBaseWidth
        self.deviceKind = deviceKind
        self.targetWindowID = targetWindowID
        self.heightOverflowPolicy = heightOverflowPolicy
        self.deferRestoreUntilDisconnect = deferRestoreUntilDisconnect
        self.disconnectGraceSecs = disconnectGraceSecs
    }
}

public enum SnugViewportGeometry {
    public static let manualOverrideThresholdPt: CGFloat = 28
    public static let physicalManualOverrideThresholdPt: CGFloat = 48
    public static let rigidMinWidthBundleMarkers: [String] = [
        "com.tencent.xinwechat",
        "com.tencent.weworkmac",
        "com.tencent.qq",
        "wechatappex",
        "weixinappex",
        "radiumwmpf",
        "wechatplayer"
    ]

    public static func isRigidMinWidthBundle(_ bundleID: String) -> Bool {
        let low = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return false }
        return rigidMinWidthBundleMarkers.contains { marker in
            low == marker || low.contains(marker)
        }
    }

    public static func clampedAspectRatio(spec: MobileViewportRequestSpec) -> Double {
        min(max(Double(spec.canvasHeightPt / max(spec.canvasWidthPt, 1)), 0.36), 2.50)
    }

    public static func computePlacedRect(
        workArea: CGRect,
        spec: MobileViewportRequestSpec,
        originalFrame: CGRect,
        attachedSheetSize: CGSize? = nil
    ) -> CGRect {
        let availW = max(300, workArea.width)
        let availH = max(300, workArea.height)
        let ratio = clampedAspectRatio(spec: spec)

        let baseLogicalW: CGFloat
        if spec.preferredBaseWidth > 0 {
            baseLogicalW = CGFloat(min(max(spec.preferredBaseWidth, 300), 1920))
        } else if spec.deviceKind.lowercased() == "tablet" {
            baseLogicalW = max(640, (spec.canvasWidthPt / 1.24).rounded())
        } else {
            baseLogicalW = ratio >= 1.0 ? 430 : max(760, CGFloat((430.0 / ratio).rounded()))
        }

        var targetW = min(availW, max(300, baseLogicalW))
        var targetH = CGFloat((Double(targetW) * ratio).rounded())
        if targetH > availH {
            targetH = availH
            if spec.heightOverflowPolicy == 0 {
                targetW = min(availW, max(300, CGFloat((Double(targetH) / ratio).rounded())))
            }
        }

        if let sheet = attachedSheetSize {
            let widened = min(availW, max(targetW, sheet.width))
            if widened > targetW {
                targetW = widened
                targetH = min(availH, (widened * ratio).rounded())
            }
            targetH = min(availH, max(targetH, sheet.height))
        }

        let origin = clampedOrigin(
            width: targetW,
            height: targetH,
            workArea: workArea,
            anchorFrame: originalFrame
        )
        return CGRect(x: origin.x, y: origin.y, width: targetW, height: targetH)
    }

    public static func promotedRectForMinWidth(
        actualSize: CGSize,
        plannedWidth: CGFloat,
        workArea: CGRect,
        spec: MobileViewportRequestSpec,
        originalFrame: CGRect
    ) -> CGRect? {
        guard spec.heightOverflowPolicy == 0, actualSize.width > plannedWidth + 8 else {
            return nil
        }
        let availH = max(300, workArea.height)
        let ratio = clampedAspectRatio(spec: spec)
        let promotedH = min(availH, CGFloat((Double(actualSize.width) * ratio).rounded()))
        guard promotedH > actualSize.height + 6 else {
            return nil
        }
        let origin = clampedOrigin(
            width: actualSize.width,
            height: promotedH,
            workArea: workArea,
            anchorFrame: originalFrame
        )
        return CGRect(x: origin.x, y: origin.y, width: actualSize.width, height: promotedH)
    }

    public static func clampedOrigin(
        width: CGFloat,
        height: CGFloat,
        workArea: CGRect,
        anchorFrame: CGRect
    ) -> CGPoint {
        let x = min(max(anchorFrame.midX - width * 0.5, workArea.minX), max(workArea.minX, workArea.maxX - width))
        let y = min(max(anchorFrame.minY, workArea.minY), max(workArea.minY, workArea.maxY - height))
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    public static func isManualResizeOverride(
        liveSize: CGSize,
        placedWidth: Double,
        placedHeight: Double
    ) -> Bool {
        abs(liveSize.width - placedWidth) > manualOverrideThresholdPt
            || abs(liveSize.height - placedHeight) > manualOverrideThresholdPt
    }

    public static func isTrueHostManualResize(
        liveSize: CGSize,
        placedWidth: Double,
        placedHeight: Double,
        onVirtualDisplay: Bool
    ) -> Bool {
        if onVirtualDisplay {
            return false
        }
        return abs(liveSize.width - placedWidth) > physicalManualOverrideThresholdPt
            || abs(liveSize.height - placedHeight) > physicalManualOverrideThresholdPt
    }

    public static func shouldRestoreGeometry(
        forceRestore: Bool,
        userOverridden: Bool,
        wasFullScreen: Bool,
        isCurrentlyFullScreen: Bool
    ) -> Bool {
        if wasFullScreen || isCurrentlyFullScreen {
            return false
        }
        if forceRestore {
            return true
        }
        return !userOverridden
    }
}

public enum RemoteOverlayWindowFilter {
    /// Codex keeps an empty, display-sized panel named after the app. WindowServer
    /// reports alpha 1 even when every pixel is transparent. Keep real dialogs.
    public static func isCodexBackdrop(
        bundleID: String, title: String?, layer: Int, size: CGSize,
        isDialog: Bool, hasControls: Bool, isModal: Bool?, isMain: Bool?, isFocused: Bool?
    ) -> Bool {
        bundleID == "com.openai.codex" && title == "ChatGPT" && layer == 3 &&
            size.width >= 520 && size.height >= 480 && isDialog && !hasControls &&
            isModal == false && isMain == false && isFocused == false
    }

    /// WindowServer retains closed windows and inactive tabs, sometimes even on the current Space.
    /// A minimized or hidden application window needs an exact AX target to restore it.
    public static func isSelectableWindow(
        layer: Int, width: Double, height: Double, alpha: Double,
        isOnScreen: Bool, isOnOtherSpace: Bool,
        canClose: Bool?, isMinimized: Bool, isAppHidden: Bool
    ) -> Bool {
        guard width >= 200, height >= 180, (0...25).contains(layer) else { return false }
        // Without Accessibility permission we can still offer normal windows for viewing.
        if let canClose {
            guard canClose else { return false }
            if isMinimized || isAppHidden { return true }
        } else if layer != 0 {
            return false
        }
        return alpha > 0.01 && (isOnScreen || isOnOtherSpace)
    }

    /// Rejects borderless transient popovers (e.g. WeChat 4.0 Qt 352x136 inline sticker strip)
    /// that falsely report `AXStandardWindow` without any native window buttons.
    public static func isStandaloneStandardWindow(
        hasDialogOrControls: Bool,
        isStandardSubrole: Bool,
        width: Double,
        height: Double
    ) -> Bool {
        if hasDialogOrControls { return true }
        guard isStandardSubrole else { return false }
        return width >= 460 && height >= 360
    }

    /// Client-side defensive normalization when an older Host misreports a compact child
    /// popover without its own icon as `kind == 1`.
    public static func shouldNormalizeToOverlay(
        kind: Int,
        parentWindowID: UInt32,
        hasIcon: Bool,
        width: Double,
        height: Double
    ) -> Bool {
        kind == 1 && parentWindowID != 0 && !hasIcon && (width < 200 || height < 200)
    }
}

public enum VirtualDisplayLayoutPolicy {
    public static let defaultWidth: UInt32 = 1920
    public static let defaultHeight: UInt32 = 1280
    public static let minWidth: UInt32 = 1024
    public static let maxWidth: UInt32 = 2560
    public static let minHeight: UInt32 = 960
    public static let maxHeight: UInt32 = 1920

    public static func resolveLogicalSize(forPreferredSize preferred: CGSize?) -> (width: UInt32, height: UInt32) {
        guard let preferred,
              preferred.width.isFinite,
              preferred.height.isFinite,
              preferred.width > 0,
              preferred.height > 0 else {
            return (defaultWidth, defaultHeight)
        }
        let clampedW = min(Int(maxWidth), max(Int(minWidth), Int(ceil(preferred.width))))
        let clampedH = min(Int(maxHeight), max(Int(minHeight), Int(ceil(preferred.height))))
        let evenW = min(Int(maxWidth), (clampedW + 1) & ~1)
        let evenH = min(Int(maxHeight), (clampedH + 1) & ~1)
        return (UInt32(evenW), UInt32(evenH))
    }

    public static func preferredVirtualDisplaySize(
        canvasWidthPt: CGFloat,
        canvasHeightPt: CGFloat,
        preferredBaseWidth: UInt32,
        deviceKind: String
    ) -> CGSize? {
        guard canvasWidthPt.isFinite, canvasHeightPt.isFinite, canvasWidthPt > 0, canvasHeightPt > 0 else {
            return nil
        }
        let ratio = min(max(Double(canvasHeightPt / max(canvasWidthPt, 1)), 0.36), 2.25)
        let baseW: Double
        if preferredBaseWidth > 0 {
            let clamped = Double(min(max(preferredBaseWidth, 300), 1920))
            if deviceKind.lowercased() == "phone" && ratio >= 1.0 {
                switch preferredBaseWidth {
                case 0...380: baseW = 430.0
                case 381...465: baseW = 520.0
                case 466...560: baseW = 620.0
                default: baseW = clamped
                }
            } else {
                baseW = clamped
            }
        } else if deviceKind.lowercased() == "tablet" {
            baseW = max(640.0, Double(canvasWidthPt) / 1.24)
        } else {
            baseW = ratio >= 1.0 ? 520.0 : max(760.0, 430.0 / ratio)
        }
        let expectedBaseW = (deviceKind.lowercased() == "phone" && ratio >= 1.0) ? max(baseW, 560.0) : baseW
        let expectedSnugH = expectedBaseW * ratio
        let widthMargin = 48.0
        let heightMargin = 64.0
        if ratio >= 1.0 {
            let wantedW = max(1440.0, max(Double(canvasWidthPt) + widthMargin, baseW + widthMargin))
            let wantedH = max(1280.0, max(Double(canvasHeightPt) + heightMargin, expectedSnugH + heightMargin))
            return CGSize(width: wantedW, height: wantedH)
        }
        let wantedW = max(1440.0, Double(canvasWidthPt) + widthMargin)
        let wantedH = max(960.0, Double(canvasHeightPt) + heightMargin)
        return CGSize(width: wantedW, height: wantedH)
    }
}
