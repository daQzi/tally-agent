import AVFoundation
import AppKit
import CoreImage
import CoreVideo
import DingPinCore
import IOSurface
import SwiftUI

/// Interactive draggable & bottom-right-resizable local Liquid Glass privacy blur strip
/// inside a pin's video canvas (`R_inner = 12pt`), masking secrets/API keys/private chats.
@MainActor
final class PrivacyBlurMaskView: NSView {
    private let effectView = NSVisualEffectView()
    private let labelField = NSTextField(labelWithString: "隐私遮罩")
    private let resizeGrip = NSView()

    var normalizedRect: NormalizedRect {
        didSet { layoutInParent() }
    }
    var onNormalizedRectChanged: ((NormalizedRect) -> Void)?

    private var dragStartPointInParent: CGPoint = .zero
    private var dragStartFrame: CGRect = .zero
    private var isResizing = false

    init(normalizedRect: NormalizedRect) {
        self.normalizedRect = normalizedRect
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor

        effectView.material = .hudWindow
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        addSubview(effectView)

        labelField.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        labelField.textColor = NSColor.white.withAlphaComponent(0.85)
        labelField.alignment = .center
        labelField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(labelField)

        resizeGrip.wantsLayer = true
        resizeGrip.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
        resizeGrip.layer?.cornerRadius = 2.5
        resizeGrip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(resizeGrip)

        NSLayoutConstraint.activate([
            labelField.centerXAnchor.constraint(equalTo: centerXAnchor),
            labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
            resizeGrip.widthAnchor.constraint(equalToConstant: 10),
            resizeGrip.heightAnchor.constraint(equalToConstant: 10),
            resizeGrip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            resizeGrip.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func layoutInParent() {
        guard let parent = superview, parent.bounds.width > 0, parent.bounds.height > 0 else { return }
        // VideoCanvasView uses standard AppKit bottom-left Y, whereas NormalizedRect uses top-left Y.
        let topLeftPts = normalizedRect.toPointsRect(inSize: parent.bounds.size)
        let appKitY = parent.bounds.height - topLeftPts.origin.y - topLeftPts.height
        frame = CGRect(x: topLeftPts.origin.x, y: appKitY, width: topLeftPts.width, height: topLeftPts.height)
    }

    override func mouseDown(with event: NSEvent) {
        guard let parent = superview else { return }
        let local = convert(event.locationInWindow, from: nil)
        isResizing = (bounds.width - local.x <= 18 && local.y <= 18)
        dragStartPointInParent = parent.convert(event.locationInWindow, from: nil)
        dragStartFrame = frame
    }

    override func mouseDragged(with event: NSEvent) {
        guard let parent = superview, parent.bounds.width > 0, parent.bounds.height > 0 else { return }
        let current = parent.convert(event.locationInWindow, from: nil)
        let dx = current.x - dragStartPointInParent.x
        let dy = current.y - dragStartPointInParent.y

        var next = dragStartFrame
        if isResizing {
            let newW = min(max(64, dragStartFrame.width + dx), parent.bounds.width - dragStartFrame.minX)
            let newH = min(max(24, dragStartFrame.height - dy), dragStartFrame.maxY)
            let newY = dragStartFrame.maxY - newH
            next = CGRect(x: dragStartFrame.minX, y: newY, width: newW, height: newH)
        } else {
            next.origin.x = min(max(0, dragStartFrame.origin.x + dx), parent.bounds.width - dragStartFrame.width)
            next.origin.y = min(max(0, dragStartFrame.origin.y + dy), parent.bounds.height - dragStartFrame.height)
        }

        frame = next
        let topLeftY = parent.bounds.height - next.maxY
        let topLeftRect = CGRect(x: next.minX, y: topLeftY, width: next.width, height: next.height)
        normalizedRect = NormalizedRect.from(pointsRect: topLeftRect, inSize: parent.bounds.size)
        onNormalizedRectChanged?(normalizedRect)
    }
}

/// Hosts zero-copy GPU `IOSurface` video `CALayer` (`R_inner = 12pt`) plus interactive privacy mask and status overlays.
@MainActor
public final class VideoCanvasView: NSView {
    public let videoLayer = CALayer()
    private var renderedPixelBuffer: SendablePixelBuffer?
    private let blurMaskView: PrivacyBlurMaskView
    private var statusHostingView: NSHostingView<PinStatusOverlayView>?

    private var currentCaptureState: CaptureState = .initializing

    // M3: Drop-to-Source, OCR Eyedropper, Zoom/Pan & Uncovered Scroll
    private let dropHighlightLayer = CAShapeLayer()
    private let dropBanner = NSTextField(labelWithString: "松手将文件或截图路径直接输入到源窗口")
    private let eyedropperLayer = CAShapeLayer()
    private let eyedropperHintLabel = NSTextField(labelWithString: "在预览中框选要识别的文字，按 Esc 取消")
    private let calibrationHintLabel = NSTextField(labelWithString: "点击画面中的输入框完成校准，按 Esc 取消")
    private let zoomResetContainer = NSView()
    private let zoomResetButton = NSButton(title: "1.0× 还原", target: nil, action: nil)
    private var eyedropperDragStart: CGPoint?
    private var eyedropperSelection: CGRect = .zero
    private var isDraggingEyedropper = false
    private var zoomState = CanvasZoomState.identity
    private var lastProcessedMagnifyTimestamp: TimeInterval = -1
    private var lastProcessedMagnifyDelta: CGFloat = 0
    private var lastProcessedScrollTimestamp: TimeInterval = -1
    private var lastProcessedScrollDeltaY: CGFloat = 0
    private var lastReportedZoomScale: CGFloat = 1.0
    private var isScrollZoomGestureActive = false
    private var allowDownwardScrollMomentum = false
    private var lastOpticalZoomResetTimestamp: TimeInterval = 0
    private var lastWindowZoomExitRequestTimestamp: TimeInterval = 0
    private var isPanningZoomedCanvas = false
    private var lastPanPoint: CGPoint = .zero
    private var mouseDownStartPoint: CGPoint?
    private var didDragSinceMouseDown = false

    public static let syntheticEventTag: Int64 = 0x464C4E53

    public var isOCREyedropperMode: Bool = false {
        didSet {
            eyedropperHintLabel.isHidden = !isOCREyedropperMode
            if !isOCREyedropperMode {
                eyedropperLayer.isHidden = true
                eyedropperSelection = .zero
                isDraggingEyedropper = false
            }
            window?.invalidateCursorRects(for: self)
        }
    }

    public var isInputAnchorCalibrationMode: Bool = false {
        didSet {
            calibrationHintLabel.isHidden = !isInputAnchorCalibrationMode
            window?.invalidateCursorRects(for: self)
        }
    }

    public var onRevealSource: (() -> Void)?
    public var onOpenSource: (() -> Void)?
    public var onReconnectRequested: (() -> Void)?
    public var onCloseRequested: (() -> Void)?
    public var onPrivacyMaskChanged: ((NormalizedRect) -> Void)?
    public var onCanvasMouseDown: ((NSEvent) -> Bool)?
    public var onCanvasMouseDragged: ((NSEvent) -> Void)?
    public var onCanvasMouseUp: ((NSEvent) -> Void)?
    public var isWindowZoomedProvider: (() -> Bool)?
    public var onRequestExitWindowZoom: (() -> Void)?
    public var onFilesDropped: (([String]) -> Void)?
    public var onOCREyedropperRectSelected: ((CGRect) -> Void)?
    public var onInputAnchorCalibrated: ((NormalizedPoint) -> Void)?
    public var onScrollPassthrough: ((CGFloat, CGFloat, Bool, CGPoint, CGRect) -> Void)?
    public var onZoomScaleChanged: ((CGFloat) -> Void)?
    public var onCanvasSingleTapFocus: (() -> Void)?

    public init(privacyMask: PrivacyMaskStrip) {
        self.blurMaskView = PrivacyBlurMaskView(normalizedRect: privacyMask.normalizedRect)
        super.init(frame: .zero)

        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.067, green: 0.071, blue: 0.078, alpha: 1.0).cgColor

        let disabledActions: [String: CAAction] = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "transform": NSNull(),
            "contents": NSNull(),
            "path": NSNull(),
            "hidden": NSNull(),
            "sublayers": NSNull()
        ]

        videoLayer.actions = disabledActions
        videoLayer.contentsGravity = .resizeAspect
        videoLayer.backgroundColor = NSColor(calibratedRed: 0.067, green: 0.071, blue: 0.078, alpha: 1.0).cgColor
        videoLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        videoLayer.isOpaque = true
        layer?.addSublayer(videoLayer)

        dropHighlightLayer.actions = disabledActions
        eyedropperLayer.actions = disabledActions

        blurMaskView.isHidden = !privacyMask.isEnabled
        blurMaskView.onNormalizedRectChanged = { [weak self] updated in
            self?.onPrivacyMaskChanged?(updated)
        }
        addSubview(blurMaskView)

        setupDropAndEyedropperOverlays()
        registerForDraggedTypes([.fileURL, .png, .tiff])
        updateCaptureState(.initializing)
    }

    private func setupDropAndEyedropperOverlays() {
        dropHighlightLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        dropHighlightLayer.strokeColor = NSColor.controlAccentColor.cgColor
        dropHighlightLayer.lineWidth = 2.5
        dropHighlightLayer.cornerRadius = 12
        dropHighlightLayer.isHidden = true
        layer?.addSublayer(dropHighlightLayer)

        dropBanner.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        dropBanner.textColor = .white
        dropBanner.alignment = .center
        dropBanner.drawsBackground = true
        dropBanner.backgroundColor = NSColor.black.withAlphaComponent(0.75)
        dropBanner.wantsLayer = true
        dropBanner.layer?.cornerRadius = 8
        dropBanner.layer?.masksToBounds = true
        dropBanner.isHidden = true
        dropBanner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dropBanner)

        eyedropperLayer.fillColor = NSColor.systemCyan.withAlphaComponent(0.16).cgColor
        eyedropperLayer.strokeColor = NSColor.systemCyan.cgColor
        eyedropperLayer.lineWidth = 1.75
        eyedropperLayer.lineDashPattern = [4, 3]
        eyedropperLayer.isHidden = true
        layer?.addSublayer(eyedropperLayer)

        eyedropperHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        eyedropperHintLabel.textColor = .white
        eyedropperHintLabel.drawsBackground = true
        eyedropperHintLabel.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.86)
        eyedropperHintLabel.wantsLayer = true
        eyedropperHintLabel.layer?.cornerRadius = 7
        eyedropperHintLabel.layer?.masksToBounds = true
        eyedropperHintLabel.isHidden = true
        eyedropperHintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(eyedropperHintLabel)

        calibrationHintLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        calibrationHintLabel.textColor = .white
        calibrationHintLabel.drawsBackground = true
        calibrationHintLabel.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.88)
        calibrationHintLabel.wantsLayer = true
        calibrationHintLabel.layer?.cornerRadius = 7
        calibrationHintLabel.layer?.masksToBounds = true
        calibrationHintLabel.isHidden = true
        calibrationHintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(calibrationHintLabel)

        NSLayoutConstraint.activate([
            dropBanner.centerXAnchor.constraint(equalTo: centerXAnchor),
            dropBanner.centerYAnchor.constraint(equalTo: centerYAnchor),
            eyedropperHintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            eyedropperHintLabel.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            calibrationHintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            calibrationHintLabel.topAnchor.constraint(equalTo: topAnchor, constant: 14)
        ])

        zoomResetContainer.wantsLayer = true
        zoomResetContainer.layer?.cornerRadius = 11
        zoomResetContainer.layer?.masksToBounds = true
        zoomResetContainer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        zoomResetContainer.layer?.borderWidth = 0.75
        zoomResetContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        zoomResetContainer.isHidden = true
        zoomResetContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(zoomResetContainer)

        zoomResetButton.isBordered = false
        zoomResetButton.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
        zoomResetButton.contentTintColor = .white
        zoomResetButton.toolTip = "点击、双击或右键还原 1.0×；放大后按住拖拽可平移查看任意位置"
        zoomResetButton.target = self
        zoomResetButton.action = #selector(handleZoomResetButtonClicked)
        zoomResetButton.translatesAutoresizingMaskIntoConstraints = false
        zoomResetContainer.addSubview(zoomResetButton)

        NSLayoutConstraint.activate([
            zoomResetContainer.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            zoomResetContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            zoomResetButton.leadingAnchor.constraint(equalTo: zoomResetContainer.leadingAnchor, constant: 8),
            zoomResetButton.trailingAnchor.constraint(equalTo: zoomResetContainer.trailingAnchor, constant: -8),
            zoomResetButton.topAnchor.constraint(equalTo: zoomResetContainer.topAnchor, constant: 3),
            zoomResetButton.bottomAnchor.constraint(equalTo: zoomResetContainer.bottomAnchor, constant: -3)
        ])
    }

    public func clearRenderedFrame() {
        guard renderedPixelBuffer != nil else { return }
        renderedPixelBuffer = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = nil
        CATransaction.commit()
    }

    public func restoreFrameIfNeeded(from controller: CaptureStreamController) {
        if renderedPixelBuffer == nil, let frame = controller.snapshotLatestPixelBuffer() {
            renderPixelBuffer(frame)
        }
    }

    public func renderPixelBuffer(_ wrapped: SendablePixelBuffer) {
        let pixelBuffer = wrapped.buffer
        renderedPixelBuffer = wrapped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let surfaceRef = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() {
            let surface: IOSurface = unsafeBitCast(surfaceRef, to: IOSurface.self)
            videoLayer.contents = surface
        } else {
            let ci = CIImage(cvPixelBuffer: pixelBuffer)
            if let cg = SharedCIContext.shared.createCGImage(ci, from: ci.extent) {
                videoLayer.contents = cg
            }
        }
        CATransaction.commit()
    }

    @objc private func handleZoomResetButtonClicked() {
        resetZoom(animated: true)
    }

    public func resetZoom(animated: Bool = true) {
        if zoomState.isZoomed {
            lastOpticalZoomResetTimestamp = ProcessInfo.processInfo.systemUptime
        }
        zoomState = .identity
        applyZoomTransform(animated: animated)
    }

    public func cancelActiveScrollGesture() {
        isScrollZoomGestureActive = false
        allowDownwardScrollMomentum = false
    }

    private func triggerExitWindowZoomIfAllowed(respectOpticalCooldown: Bool = true) {
        guard isWindowZoomedProvider?() == true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if respectOpticalCooldown, now - lastOpticalZoomResetTimestamp < 0.45 {
            return
        }
        guard now - lastWindowZoomExitRequestTimestamp >= 0.35 else { return }
        lastWindowZoomExitRequestTimestamp = now
        onRequestExitWindowZoom?()
    }

    public func zoomByStep(factor: CGFloat) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        if factor < 1.0 && !zoomState.isZoomed && (isWindowZoomedProvider?() == true) {
            triggerExitWindowZoomIfAllowed(respectOpticalCooldown: false)
            return
        }
        let wasZoomed = zoomState.isZoomed
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let targetScale = zoomState.isZoomed ? zoomState.scale * factor : (factor > 1.0 ? 1.8 : 1.0)
        zoomState = zoomState.zoomed(toScale: targetScale, anchorInBounds: center, bounds: bounds)
        if wasZoomed && !zoomState.isZoomed {
            lastOpticalZoomResetTimestamp = ProcessInfo.processInfo.systemUptime
        }
        applyZoomTransform(animated: true)
    }

    public func setOpticalZoomScale(_ scale: CGFloat, animated: Bool = true) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        if scale <= 1.01 {
            resetZoom(animated: animated)
            return
        }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        zoomState = zoomState.zoomed(toScale: scale, anchorInBounds: center, bounds: bounds)
        applyZoomTransform(animated: animated)
    }

    private func applyZoomTransform(animated: Bool) {
        let wasZoomed = !zoomResetContainer.isHidden
        let clamped = zoomState.clamped(in: bounds)
        zoomState = clamped

        let targetBounds = CGRect(
            x: 0,
            y: 0,
            width: max(1.0, bounds.width * clamped.scale),
            height: max(1.0, bounds.height * clamped.scale)
        )
        let targetPosition = CGPoint(
            x: bounds.midX + clamped.offsetX,
            y: bounds.midY + clamped.offsetY
        )

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.16)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        videoLayer.transform = CATransform3DIdentity
        videoLayer.bounds = targetBounds
        videoLayer.position = targetPosition
        CATransaction.commit()

        let shouldHideReset = !clamped.isZoomed
        if zoomResetContainer.isHidden != shouldHideReset {
            zoomResetContainer.isHidden = shouldHideReset
        }
        if clamped.isZoomed {
            let nextTitle = String(format: "%.1f× 还原", Double(clamped.scale))
            if zoomResetButton.title != nextTitle {
                zoomResetButton.title = nextTitle
            }
        }
        if wasZoomed != clamped.isZoomed {
            window?.invalidateCursorRects(for: self)
        }
        let reportedScale = clamped.isZoomed ? clamped.scale : 1.0
        if abs(reportedScale - lastReportedZoomScale) > 0.01 {
            lastReportedZoomScale = reportedScale
            onZoomScaleChanged?(reportedScale)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !dropHighlightLayer.isHidden {
            dropHighlightLayer.frame = bounds
            dropHighlightLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), cornerWidth: 10, cornerHeight: 10, transform: nil)
        }
        CATransaction.commit()
        applyZoomTransform(animated: false)
        if !blurMaskView.isHidden {
            blurMaskView.layoutInParent()
        }
    }

    public override func resetCursorRects() {
        if isOCREyedropperMode || isInputAnchorCalibrationMode {
            addCursorRect(bounds, cursor: .crosshair)
        } else if zoomState.isZoomed {
            addCursorRect(bounds, cursor: .openHand)
        } else {
            super.resetCursorRects()
        }
    }

    public func setPrivacyMask(_ mask: PrivacyMaskStrip) {
        blurMaskView.normalizedRect = mask.normalizedRect
        blurMaskView.isHidden = !mask.isEnabled
    }

    public func updateCaptureState(_ state: CaptureState) {
        currentCaptureState = state
        if state.isHealthyStreaming {
            statusHostingView?.removeFromSuperview()
            statusHostingView = nil
            return
        }

        let overlay = PinStatusOverlayView(
            state: state,
            hasLastFrame: renderedPixelBuffer != nil,
            onReveal: { [weak self] in self?.onRevealSource?() },
            onReconnect: { [weak self] in self?.onReconnectRequested?() },
            onClose: { [weak self] in self?.onCloseRequested?() }
        )
        if let existing = statusHostingView {
            existing.rootView = overlay
        } else {
            let hosting = FirstMouseHostingView(rootView: overlay, sizingOptions: [])
            hosting.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
                hosting.topAnchor.constraint(equalTo: topAnchor),
                hosting.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            statusHostingView = hosting
        }
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override var mouseDownCanMoveWindow: Bool {
        false
    }

    public func applyMagnify(
        delta: CGFloat,
        phase: NSEvent.Phase = [],
        anchorInCanvas: CGPoint,
        timestamp: TimeInterval
    ) {
        if abs(delta) > 0.0005,
           timestamp > 0,
           abs(timestamp - lastProcessedMagnifyTimestamp) < 0.0001,
           abs(delta - lastProcessedMagnifyDelta) < 0.0001 {
            return
        }
        lastProcessedMagnifyTimestamp = timestamp
        lastProcessedMagnifyDelta = delta

        let wasZoomed = zoomState.isZoomed
        if abs(delta) > 0.0005 {
            if !wasZoomed && delta < -0.045 && (isWindowZoomedProvider?() == true) {
                triggerExitWindowZoomIfAllowed()
                return
            }
            zoomState = zoomState.zoomed(byMagnification: delta, anchorInBounds: anchorInCanvas, bounds: bounds)
            let snappedToIdentity = wasZoomed && !zoomState.isZoomed
            if snappedToIdentity {
                lastOpticalZoomResetTimestamp = ProcessInfo.processInfo.systemUptime
            }
            applyZoomTransform(animated: snappedToIdentity)
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            if zoomState.isZoomed && zoomState.scale <= 1.14 {
                lastOpticalZoomResetTimestamp = ProcessInfo.processInfo.systemUptime
                resetZoom(animated: true)
            }
        }
    }

    public func applySmartMagnify(anchorInCanvas: CGPoint, timestamp: TimeInterval) {
        if timestamp > 0, abs(timestamp - lastProcessedMagnifyTimestamp) < 0.0001 {
            return
        }
        lastProcessedMagnifyTimestamp = timestamp
        if zoomState.isZoomed {
            resetZoom(animated: true)
        } else {
            zoomState = zoomState.zoomed(toScale: 2.2, anchorInBounds: anchorInCanvas, bounds: bounds)
            applyZoomTransform(animated: true)
        }
    }

    @discardableResult
    public func handleTrackpadOrWheelScroll(
        deltaY: CGFloat,
        deltaX: CGFloat,
        rawDeltaY: CGFloat,
        isPrecise: Bool,
        isDirectionInvertedFromDevice: Bool,
        modifiers: NSEvent.ModifierFlags,
        phase: NSEvent.Phase = [],
        momentumPhase: NSEvent.Phase = [],
        anchorInCanvas: CGPoint,
        timestamp: TimeInterval,
        isSyntheticTag: Bool
    ) -> Bool {
        guard !isSyntheticTag else { return true }
        let isMomentum = !momentumPhase.isEmpty
        let effectiveDeltaY = isPrecise
            ? deltaY
            : (abs(deltaY) > 0.01 ? deltaY : rawDeltaY * 10.0)

        if timestamp > 0,
           abs(timestamp - lastProcessedScrollTimestamp) < 0.0001,
           abs(effectiveDeltaY - lastProcessedScrollDeltaY) < 0.0001,
           phase.isEmpty,
           momentumPhase.isEmpty {
            return true
        }
        lastProcessedScrollTimestamp = timestamp
        lastProcessedScrollDeltaY = effectiveDeltaY

        if modifiers.contains(.command) {
            onScrollPassthrough?(deltaY, deltaX, isPrecise, anchorInCanvas, bounds)
            return true
        }

        let physicalUpDelta = isDirectionInvertedFromDevice ? -effectiveDeltaY : effectiveDeltaY

        if isPrecise {
            if phase.contains(.mayBegin) || phase.contains(.began) {
                isScrollZoomGestureActive = true
                allowDownwardScrollMomentum = false
            } else if phase.contains(.ended) || phase.contains(.cancelled) {
                let wasActive = isScrollZoomGestureActive
                isScrollZoomGestureActive = false
                allowDownwardScrollMomentum = wasActive && !phase.contains(.cancelled)
                if wasActive && zoomState.isZoomed && zoomState.scale <= 1.14 {
                    lastOpticalZoomResetTimestamp = ProcessInfo.processInfo.systemUptime
                    resetZoom(animated: true)
                }
                return wasActive
            } else if isMomentum {
                if momentumPhase.contains(.ended) || momentumPhase.contains(.cancelled) {
                    allowDownwardScrollMomentum = false
                    return zoomState.isZoomed
                }
                guard allowDownwardScrollMomentum,
                      physicalUpDelta < -0.5,
                      zoomState.isZoomed
                else {
                    return false
                }
            } else {
                guard isScrollZoomGestureActive else {
                    return false
                }
            }
        } else if isMomentum {
            return false
        }

        if zoomState.isZoomed,
           modifiers.contains(.shift) || modifiers.contains(.option) {
            zoomState = zoomState.panned(dx: deltaX, dy: -deltaY, bounds: bounds)
            applyZoomTransform(animated: false)
            return true
        }
        if zoomState.isZoomed,
           abs(deltaX) > abs(effectiveDeltaY) * 2.2,
           abs(deltaX) > 2.0 {
            zoomState = zoomState.panned(dx: deltaX, dy: 0, bounds: bounds)
            applyZoomTransform(animated: false)
            return true
        }
        if abs(effectiveDeltaY) > 0.01 {
            let wasZoomed = zoomState.isZoomed
            if !wasZoomed && physicalUpDelta < (isPrecise ? -1.8 : -0.5) && (isWindowZoomedProvider?() == true) {
                if isPrecise {
                    isScrollZoomGestureActive = false
                    allowDownwardScrollMomentum = false
                }
                triggerExitWindowZoomIfAllowed()
                return true
            }
            zoomState = zoomState.zoomed(
                byScrollDeltaY: effectiveDeltaY,
                isPrecise: isPrecise,
                isDirectionInvertedFromDevice: isDirectionInvertedFromDevice,
                anchorInBounds: anchorInCanvas,
                bounds: bounds
            )
            let snappedToIdentity = wasZoomed && !zoomState.isZoomed
            if snappedToIdentity {
                lastOpticalZoomResetTimestamp = ProcessInfo.processInfo.systemUptime
                allowDownwardScrollMomentum = false
            }
            applyZoomTransform(animated: snappedToIdentity)
            return true
        }
        return isPrecise && (phase.contains(.mayBegin) || phase.contains(.began))
    }

    public override func magnify(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        applyMagnify(delta: event.magnification, phase: event.phase, anchorInCanvas: local, timestamp: event.timestamp)
    }

    public override func smartMagnify(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        applySmartMagnify(anchorInCanvas: local, timestamp: event.timestamp)
    }

    public override func mouseDown(with event: NSEvent) {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag {
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        mouseDownStartPoint = pt
        didDragSinceMouseDown = false
        isPanningZoomedCanvas = false

        if isInputAnchorCalibrationMode {
            isInputAnchorCalibrationMode = false
            if bounds.width > 1, bounds.height > 1 {
                let unzoomedX = zoomState.isZoomed
                    ? ((pt.x - bounds.midX - zoomState.offsetX) / zoomState.scale + bounds.midX)
                    : pt.x
                let unzoomedY = zoomState.isZoomed
                    ? ((pt.y - bounds.midY - zoomState.offsetY) / zoomState.scale + bounds.midY)
                    : pt.y
                let nx = Double(unzoomedX / bounds.width)
                let nyTopLeft = Double(1.0 - (unzoomedY / bounds.height))
                onInputAnchorCalibrated?(NormalizedPoint(x: nx, y: nyTopLeft))
            }
            return
        }
        if isOCREyedropperMode || (event.modifierFlags.contains(.command) && event.modifierFlags.contains(.shift)) {
            isDraggingEyedropper = true
            eyedropperDragStart = pt
            eyedropperSelection = CGRect(origin: pt, size: .zero)
            updateEyedropperPath()
            return
        }
        if zoomState.isZoomed && event.clickCount == 2 {
            resetZoom(animated: true)
            return
        }
        if !zoomState.isZoomed && event.clickCount == 2 && (isWindowZoomedProvider?() == true) {
            triggerExitWindowZoomIfAllowed(respectOpticalCooldown: false)
            return
        }
        if event.clickCount == 2, !isOCREyedropperMode, !isInputAnchorCalibrationMode {
            onOpenSource?()
            return
        }
        if zoomState.isZoomed && !isOCREyedropperMode {
            let edgeMargin: CGFloat = 4
            if pt.x > edgeMargin && pt.x < bounds.width - edgeMargin &&
               pt.y > edgeMargin && pt.y < bounds.height - edgeMargin {
                isPanningZoomedCanvas = true
                lastPanPoint = pt
                return
            }
        }
        if onCanvasMouseDown?(event) == true {
            return
        }
        super.mouseDown(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        if zoomState.isZoomed {
            resetZoom(animated: true)
            return
        }
        if isWindowZoomedProvider?() == true {
            triggerExitWindowZoomIfAllowed(respectOpticalCooldown: false)
            return
        }
        super.rightMouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let start = mouseDownStartPoint, hypot(pt.x - start.x, pt.y - start.y) >= 3.0 {
            didDragSinceMouseDown = true
        }
        if isDraggingEyedropper, let origin = eyedropperDragStart {
            let x = min(origin.x, pt.x)
            let y = min(origin.y, pt.y)
            let w = abs(pt.x - origin.x)
            let h = abs(pt.y - origin.y)
            eyedropperSelection = CGRect(x: x, y: y, width: w, height: h).intersection(bounds)
            updateEyedropperPath()
            return
        }
        if isPanningZoomedCanvas {
            let dx = pt.x - lastPanPoint.x
            let dy = pt.y - lastPanPoint.y
            lastPanPoint = pt
            zoomState = zoomState.panned(dx: dx, dy: dy, bounds: bounds)
            applyZoomTransform(animated: false)
            return
        }
        onCanvasMouseDragged?(event)
    }

    public override func mouseUp(with event: NSEvent) {
        let wasStationarySingleTap = !didDragSinceMouseDown && event.clickCount == 1
        mouseDownStartPoint = nil
        didDragSinceMouseDown = false

        if isDraggingEyedropper {
            isDraggingEyedropper = false
            let selected = eyedropperSelection
            eyedropperSelection = .zero
            isOCREyedropperMode = false
            updateEyedropperPath()
            if let roi = PinInteractionGeometry.appKitViewRectToVisionROI(selected, viewBounds: bounds) {
                onOCREyedropperRectSelected?(roi)
            }
            return
        }
        if isPanningZoomedCanvas {
            isPanningZoomedCanvas = false
            if wasStationarySingleTap {
                onCanvasSingleTapFocus?()
            }
            return
        }
        onCanvasMouseUp?(event)
        if wasStationarySingleTap {
            onCanvasSingleTapFocus?()
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let isSynthetic = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag
        if handleTrackpadOrWheelScroll(
            deltaY: event.scrollingDeltaY,
            deltaX: event.scrollingDeltaX,
            rawDeltaY: event.deltaY,
            isPrecise: event.hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice,
            modifiers: event.modifierFlags,
            phase: event.phase,
            momentumPhase: event.momentumPhase,
            anchorInCanvas: local,
            timestamp: event.timestamp,
            isSyntheticTag: isSynthetic
        ) {
            return
        }
        super.scrollWheel(with: event)
    }

    // MARK: - Drop-to-Source (NSDraggingDestination)

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropHighlightLayer.frame = bounds
        dropHighlightLayer.path = CGPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), cornerWidth: 10, cornerHeight: 10, transform: nil)
        dropHighlightLayer.isHidden = false
        CATransaction.commit()
        dropBanner.isHidden = false
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHighlightLayer.isHidden = true
        dropBanner.isHidden = true
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        dropHighlightLayer.isHidden = true
        dropBanner.isHidden = true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlightLayer.isHidden = true
        dropBanner.isHidden = true

        let pb = sender.draggingPasteboard
        var collectedPaths: [String] = []

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            collectedPaths = urls.map(\.path)
        }

        if collectedPaths.isEmpty {
            if let pngData = pb.data(forType: .png), let saved = saveDroppedImageData(pngData, isPNG: true) {
                collectedPaths = [saved]
            } else if let tiffData = pb.data(forType: .tiff), let saved = saveDroppedImageData(tiffData, isPNG: false) {
                collectedPaths = [saved]
            }
        }

        guard !collectedPaths.isEmpty else { return false }
        onFilesDropped?(collectedPaths)
        return true
    }

    private func updateEyedropperPath() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if eyedropperSelection.width >= 3, eyedropperSelection.height >= 3 {
            eyedropperLayer.path = CGPath(roundedRect: eyedropperSelection, cornerWidth: 4, cornerHeight: 4, transform: nil)
            eyedropperLayer.isHidden = false
        } else {
            eyedropperLayer.isHidden = true
        }
        CATransaction.commit()
    }

    private func saveDroppedImageData(_ data: Data, isPNG: Bool) -> String? {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("Tally/Drops", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let dest = dir.appendingPathComponent("drop-\(stamp).png")

        if isPNG {
            do {
                try data.write(to: dest, options: .atomic)
                return dest.path
            } catch {
                return nil
            }
        }

        guard let rep = NSBitmapImageRep(data: data),
              let png = rep.representation(using: .png, properties: [:])
        else { return nil }
        try? png.write(to: dest, options: .atomic)
        return dest.path
    }
}

struct PinStatusOverlayView: View {
    let state: CaptureState
    let hasLastFrame: Bool
    let onReveal: () -> Void
    let onReconnect: () -> Void
    let onClose: () -> Void

    var body: some View {
        if state == .waitingForVisibility, hasLastFrame {
            VStack {
                HStack(spacing: 6) {
                    Label("画面已暂停", systemImage: "eye.slash")
                        .font(.system(size: 11, weight: .medium))
                    Button("显示原窗口", action: onReveal)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("显示原窗口以恢复实时画面")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.82), in: Capsule())
                .padding(.top, 38)
                Spacer(minLength: 0)
            }
        } else {
            statusCard
        }
    }

    private var statusCard: some View {
        ZStack {
            Color.black.opacity(0.62)

            VStack(spacing: 10) {
                switch state {
                case .initializing:
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("正在连接画面…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))

                case .waitingForVisibility:
                    Image(systemName: "eye.slash")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.orange)
                    Text("原窗口被最小化或完全遮挡")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button("显示原窗口", action: onReveal)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .help("暂时显示并置顶原窗口以恢复画面采集")

                case .reconnecting(let attempt, let maxAttempts):
                    ProgressView()
                        .controlSize(.small)
                        .tint(.yellow)
                    Text("正在自动重连 (\(attempt)/\(maxAttempts))…")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)

                case .sourceLost:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.red)
                    Text("原窗口已关闭或不可用")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 8) {
                        Button("重连", action: onReconnect)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .help("尝试重新捕获原窗口画面")
                        Button("停止监控", action: onClose)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("停止监控")
                    }

                case .streaming:
                    EmptyView()
                }
            }
            .padding(16)
        }
    }
}
