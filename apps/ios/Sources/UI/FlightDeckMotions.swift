import SwiftUI
import UIKit

/// 60fps Stringers Motion Primitives adapted for Flight Deck (iOS 17+ pure SwiftUI, zero Metal requirement):
/// 1. HoldToConfirmFillButton       (hold-to-confirm-fill-button)
/// 2. SendPaperPlaneButton          (send-paper-plane-micro-flight)
/// 3. DynamicPillToastBanner        (dynamic-pill-toast-notification)
/// 4. SonarVoicePulseButton         (deep-sapphire-sonar-pulse)
/// 5. ListeningAuroraEdgeGlow       (listening-aurora-edge-glow)
/// 6. SwipeToActionSpringRow        (swipe-to-action-spring-row)
/// 7. EdgeMagneticQuickIslandShell  (edge-magnetic-quick-island)

// MARK: - 1. Hold-to-Confirm Liquid Wave Fill Button

public struct HoldToConfirmFillButton: View {
    public let text: String
    public var holdingHint: String
    public var nudgeText: String
    public var doneText: String
    public var holdDuration: Double
    public var accentColor: Color
    public var height: CGFloat
    public let palette: DingPinMobilePalette
    public let onConfirmed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHolding = false
    @State private var isDone = false
    @State private var showNudge = false
    @State private var progress: Double = 0
    @State private var wavePhase: Double = 0
    @State private var shakeOffset: CGFloat = 0
    @State private var holdStart: Date?

    public init(
        text: String,
        holdingHint: String = "继续按住确认…",
        nudgeText: String = "请长按 1 秒以防误触",
        doneText: String = "已确认",
        holdDuration: Double = 1.1,
        accentColor: Color = Color(hex: 0xE5383B),
        height: CGFloat = 46,
        palette: DingPinMobilePalette,
        onConfirmed: @escaping () -> Void
    ) {
        self.text = text
        self.holdingHint = holdingHint
        self.nudgeText = nudgeText
        self.doneText = doneText
        self.holdDuration = holdDuration
        self.accentColor = accentColor
        self.height = height
        self.palette = palette
        self.onConfirmed = onConfirmed
    }

    public var body: some View {
        TimelineView(.animation(paused: !isHolding && !isDone)) { tl in
            let _ = stepIfHolding(tl.date)
            let p = isDone ? 1.0 : progress
            let tremble: CGFloat = (!reduceMotion && isHolding) ? CGFloat(pow(p, 2.4) * 2.2 * sin(wavePhase * 3.1)) : 0
            let filledEnough = isDone || p > 0.48

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.isDark ? palette.stagePanel : palette.surface)

                // Liquid wave fill
                Canvas { ctx, size in
                    guard p > 0.002 else { return }
                    let edge = p * (size.width + 16) - 8
                    let amp = (reduceMotion ? 0 : (isHolding ? 1.0 : 0.4)) * min(1, p * 6) * min(1, (1 - p) * 8)
                    var path = Path()
                    path.move(to: .zero)
                    for i in 0...24 {
                        let u = Double(i) / 24.0
                        let y = size.height * u
                        let w = amp * (7 * sin(u * 5.2 + wavePhase) + 3.2 * sin(u * 9.4 - wavePhase * 1.4))
                        path.addLine(to: CGPoint(x: edge + w, y: y))
                    }
                    path.addLine(to: CGPoint(x: 0, y: size.height))
                    path.closeSubpath()
                    ctx.fill(path, with: .color(isDone ? palette.stateOk : accentColor))
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                HStack(spacing: 7) {
                    if isDone {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    Text(isDone ? doneText : (isHolding ? holdingHint : (showNudge ? nudgeText : text)))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(filledEnough ? Color.white : accentColor)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder((isHolding || isDone) ? accentColor : accentColor.opacity(0.45), lineWidth: 0.85)
            )
            .scaleEffect(x: isHolding ? 0.975 : 1.0, y: isHolding ? 0.945 : 1.0)
            .offset(x: shakeOffset + tremble)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.62), value: isHolding)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isDone else { return }
                        if abs(value.translation.height) > 64 {
                            cancelHold()
                            return
                        }
                        if !isHolding {
                            showNudge = false
                            isHolding = true
                            holdStart = Date()
                            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                        }
                    }
                    .onEnded { _ in
                        cancelHold()
                    }
            )
        }
    }

    private func stepIfHolding(_ now: Date) {
        guard isHolding, !isDone, let start = holdStart else { return }
        let elapsed = now.timeIntervalSince(start)
        let raw = min(1.0, max(0.0, elapsed / holdDuration))
        let curved = raw * (0.72 + 0.28 * raw)
        DispatchQueue.main.async {
            guard isHolding, !isDone else { return }
            progress = curved
            wavePhase += 0.22 + 0.16 * curved
            if raw >= 1.0 {
                isDone = true
                isHolding = false
                holdStart = nil
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onConfirmed()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    isDone = false
                    progress = 0
                }
            }
        }
    }

    private func cancelHold() {
        guard isHolding else { return }
        let hadProgress = progress > 0.05 && progress < 0.96
        isHolding = false
        holdStart = nil
        withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
            progress = 0
        }
        if hadProgress {
            showNudge = true
            Task { @MainActor in
                withAnimation(.easeOut(duration: 0.05)) { shakeOffset = 9 }
                try? await Task.sleep(for: .milliseconds(55))
                withAnimation(.easeOut(duration: 0.055)) { shakeOffset = -7 }
                try? await Task.sleep(for: .milliseconds(60))
                withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { shakeOffset = 0 }
                try? await Task.sleep(for: .milliseconds(950))
                showNudge = false
            }
        }
    }
}

// MARK: - 2. Send Paper Plane Micro-Flight Button

public struct SendPaperPlaneButton: View {
    public let title: String
    public var sentTitle: String
    public let enabled: Bool
    public var height: CGFloat
    public var compactWhenDisabled: Bool
    public let palette: DingPinMobilePalette
    public let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stage: Int = 0 // 0 idle, 1 flying, 2 sent
    @State private var flight: Double = 0

    public init(
        title: String,
        sentTitle: String = "已发送",
        enabled: Bool,
        height: CGFloat = 44,
        compactWhenDisabled: Bool = false,
        palette: DingPinMobilePalette,
        onSend: @escaping () -> Void
    ) {
        self.title = title
        self.sentTitle = sentTitle
        self.enabled = enabled
        self.height = height
        self.compactWhenDisabled = compactWhenDisabled
        self.palette = palette
        self.onSend = onSend
    }

    public var body: some View {
        let isCompact = compactWhenDisabled && !enabled && stage == 0
        let bg: Color = stage == 2
            ? palette.stateOk
            : (enabled ? palette.ctaStart : (isCompact ? palette.surface : palette.recessed))
        let fg: Color = stage == 2 ? .white : (enabled ? palette.ctaInk : palette.muted)

        Button {
            guard enabled && stage == 0 else { return }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            if reduceMotion {
                stage = 2
                onSend()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    stage = 0
                }
                return
            }
            stage = 1
            flight = 0
            withAnimation(.easeInOut(duration: 0.34)) {
                flight = 1
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(340))
                stage = 2
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                onSend()
                try? await Task.sleep(for: .milliseconds(420))
                stage = 0
                flight = 0
            }
        } label: {
            HStack(spacing: isCompact ? 0 : 6) {
                if stage == 2 {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13.5, weight: .bold))
                } else {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: isCompact ? 15 : 13, weight: .semibold))
                        .offset(
                            x: stage == 1 ? CGFloat(flight * 26) : 0,
                            y: stage == 1 ? CGFloat(-sin(flight * .pi) * 14 - flight * 8) : 0
                        )
                        .rotationEffect(.degrees(stage == 1 ? -28 * flight : 0))
                        .scaleEffect(stage == 1 ? CGFloat(1 - 0.3 * flight) : 1)
                        .opacity(stage == 1 ? (1 - flight * 0.85) : 1)
                }
                if !isCompact {
                    Text(stage == 2 ? sentTitle : title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, isCompact ? 0 : 16)
            .frame(width: isCompact ? height : nil, height: height)
            .background(bg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isCompact ? palette.border : .clear, lineWidth: isCompact ? 0.75 : 0)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled || stage != 0)
        .animation(.spring(response: 0.26, dampingFraction: 0.8), value: isCompact)
    }
}

// MARK: - 3. Dynamic Pill Toast Banner

public struct DynamicPillToastBanner: View {
    public let message: String?
    public let palette: DingPinMobilePalette
    public var onDismiss: () -> Void

    @State private var dragY: CGFloat = 0

    public init(message: String?, palette: DingPinMobilePalette, onDismiss: @escaping () -> Void = {}) {
        self.message = message
        self.palette = palette
        self.onDismiss = onDismiss
    }

    public var body: some View {
        if let text = message, !text.isEmpty {
            let isError = text.contains("失败") || text.contains("错误") || text.contains("无法")
            HStack(spacing: 8) {
                FlightDeckLiveDot(
                    color: isError ? palette.stateCaution : palette.stateOk,
                    active: true,
                    size: 7
                )
                Text(text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.stageBg.opacity(0.96), in: Capsule())
            .overlay(Capsule().strokeBorder(palette.stageHairline, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
            .offset(y: dragY)
            .gesture(
                DragGesture()
                    .onChanged { v in
                        dragY = min(18, max(-56, v.translation.height))
                    }
                    .onEnded { v in
                        if v.translation.height < -24 { onDismiss() }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { dragY = 0 }
                    }
            )
            .onTapGesture(perform: onDismiss)
            .transition(.move(edge: .top).combined(with: .scale(scale: 0.82)).combined(with: .opacity))
        }
    }
}

// MARK: - 4. Sonar Voice Pulse Backdrop & 5. Listening Aurora Edge Glow

public struct SonarPulseRingOverlay: View {
    public let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(active: Bool) { self.active = active }

    public var body: some View {
        if active && !reduceMotion {
            TimelineView(.animation) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                let w1 = t.truncatingRemainder(dividingBy: 1.25) / 1.25
                let w2 = (t + 0.625).truncatingRemainder(dividingBy: 1.25) / 1.25
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width * 0.22, y: size.height / 2)
                    let maxR = size.width * 0.65
                    for prog in [w1, w2] {
                        let r = 10 + prog * maxR
                        let a = pow(1 - prog, 1.6) * 0.55
                        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                        ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(a)), lineWidth: 1.6)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

public struct ListeningAuroraEdgeGlow: View {
    public let active: Bool
    public let palette: DingPinMobilePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(active: Bool, palette: DingPinMobilePalette) {
        self.active = active
        self.palette = palette
    }

    public var body: some View {
        if active {
            TimelineView(.animation(paused: reduceMotion)) { tl in
                let phase = reduceMotion ? 0.0 : tl.date.timeIntervalSinceReferenceDate * 2.8
                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height
                    let drift = sin(phase) * w * 0.14
                    let center = CGPoint(x: w * 0.5 + drift, y: h * 1.15)
                    ctx.fill(
                        Path(CGRect(origin: .zero, size: size)),
                        with: .radialGradient(
                            Gradient(colors: [
                                palette.stateInfo.opacity(0.55),
                                palette.selectedViolet.opacity(0.32),
                                .clear
                            ]),
                            center: center,
                            startRadius: 4,
                            endRadius: w * 0.62
                        )
                    )
                    var crest = Path()
                    crest.move(to: CGPoint(x: 0, y: h - 2))
                    for i in 0...36 {
                        let u = Double(i) / 36.0
                        let env = pow(sin(u * .pi), 1.4)
                        let y = h - 3 - env * (5 + 4 * sin(u * 10 + phase * 2))
                        crest.addLine(to: CGPoint(x: u * w, y: y))
                    }
                    ctx.stroke(
                        crest,
                        with: .linearGradient(
                            Gradient(colors: [.clear, palette.stateInfo, palette.selectedViolet, palette.stateOk, .clear]),
                            startPoint: .zero,
                            endPoint: CGPoint(x: w, y: 0)
                        ),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            .frame(height: 22)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 6. Swipe-to-Action Spring Row

public struct SwipeToActionSpringRow<Content: View>: View {
    public let canSwipeRight: Bool
    public let rightLabel: String
    public let rightIcon: String
    public let rightColor: Color
    public let onSwipeRight: () -> Void
    public let canSwipeLeft: Bool
    public let leftLabel: String
    public let leftIcon: String
    public let leftColor: Color
    public let onSwipeLeft: () -> Void
    public let revealLeftButtonOnSwipe: Bool
    @ViewBuilder public var content: () -> Content

    @State private var offsetX: CGFloat = 0
    @State private var crossedDetent = false
    private let threshold: CGFloat = 78
    private let revealOffset: CGFloat = 86
    private let deepSwipeThreshold: CGFloat = 148

    public init(
        canSwipeRight: Bool,
        rightLabel: String,
        rightIcon: String,
        rightColor: Color,
        onSwipeRight: @escaping () -> Void,
        canSwipeLeft: Bool,
        leftLabel: String,
        leftIcon: String,
        leftColor: Color,
        onSwipeLeft: @escaping () -> Void,
        revealLeftButtonOnSwipe: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.canSwipeRight = canSwipeRight
        self.rightLabel = rightLabel
        self.rightIcon = rightIcon
        self.rightColor = rightColor
        self.onSwipeRight = onSwipeRight
        self.canSwipeLeft = canSwipeLeft
        self.leftLabel = leftLabel
        self.leftIcon = leftIcon
        self.leftColor = leftColor
        self.onSwipeLeft = onSwipeLeft
        self.revealLeftButtonOnSwipe = revealLeftButtonOnSwipe
        self.content = content
    }

    public var body: some View {
        ZStack {
            if abs(offsetX) > 2 {
                let isRight = offsetX > 0
                let progress = min(1.0, abs(offsetX) / threshold)
                let tint = isRight ? rightColor : leftColor
                let fg: Color = (!isRight && revealLeftButtonOnSwipe) ? .white : (progress >= 0.72 ? .white : tint)
                HStack {
                    if !isRight { Spacer() }
                    Button {
                        guard !isRight && revealLeftButtonOnSwipe else { return }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            offsetX = 0
                        }
                        onSwipeLeft()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isRight ? rightIcon : leftIcon)
                                .font(.system(size: 14, weight: .semibold))
                            Text(isRight ? rightLabel : leftLabel)
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(fg)
                        .padding(.horizontal, 18)
                        .frame(maxHeight: .infinity)
                    }
                    .buttonStyle(.plain)
                    if isRight { Spacer() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background((!isRight && revealLeftButtonOnSwipe) ? tint : tint.opacity(0.14 + 0.86 * progress))
            }

            content()
                .offset(x: offsetX)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
                            let raw = value.translation.width
                            let maxDrag: CGFloat = revealLeftButtonOnSwipe ? 168 : 120
                            let clamped: CGFloat
                            if raw > 0 && !canSwipeRight {
                                clamped = raw * 0.12
                            } else if raw < 0 && !canSwipeLeft {
                                clamped = raw * 0.12
                            } else if abs(raw) > threshold {
                                let sign: CGFloat = raw > 0 ? 1 : -1
                                clamped = sign * min(maxDrag, threshold + (abs(raw) - threshold) * 0.45)
                            } else {
                                clamped = raw
                            }
                            offsetX = clamped
                            let crossed = (clamped >= threshold && canSwipeRight) ||
                                (clamped <= -(revealLeftButtonOnSwipe ? revealOffset * 0.65 : threshold) && canSwipeLeft)
                            if crossed && !crossedDetent {
                                crossedDetent = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } else if !crossed {
                                crossedDetent = false
                            }
                        }
                        .onEnded { _ in
                            let finalX = offsetX
                            crossedDetent = false
                            if finalX >= threshold && canSwipeRight {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                onSwipeRight()
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) { offsetX = 0 }
                            } else if revealLeftButtonOnSwipe && finalX <= -deepSwipeThreshold && canSwipeLeft {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                onSwipeLeft()
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) { offsetX = 0 }
                            } else if revealLeftButtonOnSwipe && finalX <= -(revealOffset * 0.45) && canSwipeLeft {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) { offsetX = -revealOffset }
                            } else if !revealLeftButtonOnSwipe && finalX <= -threshold && canSwipeLeft {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                onSwipeLeft()
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) { offsetX = 0 }
                            } else {
                                withAnimation(.spring(response: 0.38, dampingFraction: 0.74)) { offsetX = 0 }
                            }
                        }
                )
        }
        .clipped()
    }
}

// MARK: - 7. WeChat-Style Hold-to-Talk Button & Live Recording HUD

public struct WeChatHoldToTalkButton: View {
    public let isRecording: Bool
    @Binding public var isCancelZone: Bool
    public var idleLabel: String
    public var holdingLabel: String
    public var cancelLabel: String
    public var height: CGFloat
    public let palette: DingPinMobilePalette
    public let onStartRecording: () -> Void
    public let onFinishRecording: () -> Void
    public let onCancelRecording: () -> Void

    @State private var isHolding = false

    public init(
        isRecording: Bool,
        isCancelZone: Binding<Bool>,
        idleLabel: String = "按住 说话",
        holdingLabel: String = "松开 转写 · 上滑取消",
        cancelLabel: String = "松开手指，取消录音",
        height: CGFloat = 44,
        palette: DingPinMobilePalette,
        onStartRecording: @escaping () -> Void,
        onFinishRecording: @escaping () -> Void,
        onCancelRecording: @escaping () -> Void
    ) {
        self.isRecording = isRecording
        self._isCancelZone = isCancelZone
        self.idleLabel = idleLabel
        self.holdingLabel = holdingLabel
        self.cancelLabel = cancelLabel
        self.height = height
        self.palette = palette
        self.onStartRecording = onStartRecording
        self.onFinishRecording = onFinishRecording
        self.onCancelRecording = onCancelRecording
    }

    public var body: some View {
        let active = isRecording || isHolding
        let bg: Color = active
            ? (isCancelZone ? palette.vermilion : palette.stateInfo)
            : (palette.isDark ? palette.elevated : palette.surface)
        let fg: Color = active ? .white : palette.ink
        let border: Color = active
            ? (isCancelZone ? palette.vermilion : palette.selectedViolet)
            : palette.borderStrong

        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(bg)
            SonarPulseRingOverlay(active: active && !isCancelZone)
            HStack(spacing: 6) {
                Image(systemName: active ? (isCancelZone ? "xmark" : "waveform") : "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text(active ? (isCancelZone ? cancelLabel : holdingLabel) : idleLabel)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(fg)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .scaleEffect(active ? 0.985 : 1.0)
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: active)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(border, lineWidth: 0.8)
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isHolding {
                        isHolding = true
                        isCancelZone = false
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onStartRecording()
                    }
                    let nextCancel = value.translation.height < -56
                    if nextCancel != isCancelZone {
                        isCancelZone = nextCancel
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                }
                .onEnded { _ in
                    let shouldCancel = isCancelZone
                    isHolding = false
                    isCancelZone = false
                    if shouldCancel {
                        onCancelRecording()
                    } else {
                        onFinishRecording()
                    }
                }
        )
    }
}

public struct WeChatVoiceRecordingHud: View {
    public let isRecording: Bool
    public let isCancelZone: Bool
    public let audioLevel: Float
    public var partialText: String = ""
    public let palette: DingPinMobilePalette

    @State private var elapsedSeconds: Int = 0

    public init(
        isRecording: Bool,
        isCancelZone: Bool,
        audioLevel: Float,
        partialText: String = "",
        palette: DingPinMobilePalette
    ) {
        self.isRecording = isRecording
        self.isCancelZone = isCancelZone
        self.audioLevel = audioLevel
        self.partialText = partialText
        self.palette = palette
    }

    public var body: some View {
        if isRecording {
            HStack(spacing: 12) {
                if isCancelZone {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    TimelineView(.animation(minimumInterval: 0.06)) { timeline in
                        let t = timeline.date.timeIntervalSinceReferenceDate
                        let lvl = max(0.14, min(1.0, Double(audioLevel)))
                        HStack(spacing: 2.5) {
                            ForEach(0..<7, id: \.self) { idx in
                                let wave = 0.55 + 0.45 * sin(t * 7.0 + Double(idx) * 0.9)
                                let h = max(4, min(20, 4 + 16 * lvl * wave))
                                Capsule()
                                    .fill(Color.white)
                                    .frame(width: 2.6, height: h)
                            }
                        }
                        .frame(width: 34, height: 20)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(isCancelZone ? "松开手指，取消本次录音" : "正在录音 · 上滑取消，松开转写")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !isCancelZone && !partialText.isEmpty {
                        Text(partialText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Text(String(format: "%02d:%02d", elapsedSeconds / 60, elapsedSeconds % 60))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                (isCancelZone ? palette.vermilion : palette.stageBg).opacity(0.96),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
            .transition(.scale(scale: 0.94).combined(with: .opacity))
            .task(id: isRecording) {
                elapsedSeconds = 0
                while !Task.isCancelled && isRecording {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled && isRecording {
                        elapsedSeconds += 1
                    }
                }
            }
        }
    }
}
