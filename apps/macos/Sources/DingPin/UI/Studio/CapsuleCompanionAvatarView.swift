import AppKit
import DingPinCore
import SwiftUI

enum CompanionMood: Equatable {
    case sleeping
    case idle
    case watching
    case listening
    case alerting
    case happy
    case dragging
}

struct CapsuleCompanionAvatarView: View {
    let persona: StudioCapsulePersona
    let mood: CompanionMood
    let edge: CapsuleDockEdge
    let sizePreset: StudioCapsuleSizePreset
    let motionLevel: StudioCapsuleMotionLevel
    let customAvatar: StudioCapsuleCustomAvatar
    let foreground: Color
    let surfaceBackground: Color
    let signalColor: Color
    let gazeOffset: CGSize
    let isBlinking: Bool
    let isTucked: Bool
    let activeCount: Int
    let unreadCount: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var allowMotion: Bool {
        motionLevel != .off && !reduceMotion && !ThemeManager.shouldReduceMotion
    }

    private var statusColor: Color {
        if unreadCount > 0 { return signalColor }
        switch mood {
        case .alerting: return signalColor
        case .watching: return Color(red: 0.20, green: 0.78, blue: 0.35)
        case .listening: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .happy: return Color(red: 0.95, green: 0.70, blue: 0.26)
        case .sleeping, .idle, .dragging: return foreground.opacity(0.45)
        }
    }

    private var iconScale: CGFloat {
        switch sizePreset {
        case .mini: return 0.86
        case .compact: return 1.0
        case .cozy: return 1.15
        }
    }

    var body: some View {
        Group {
            if isTucked && edge.isVerticalSide {
                tuckedSideHandle
            } else {
                contentForPersona
            }
        }
        .foregroundStyle(foreground)
    }

    private var tuckedSideHandle: some View {
        VStack(spacing: 4) {
            Circle()
                .fill(statusColor)
                .frame(width: 5, height: 5)
            Capsule()
                .fill(foreground.opacity(0.52))
                .frame(width: 2.5, height: sizePreset == .mini ? 14 : 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var contentForPersona: some View {
        switch persona {
        case .sentryEyes:
            sentryEyesLayout
        case .minimal:
            minimalLayout
        case .miniCamera:
            miniCameraLayout
        case .edgeCat:
            edgeCatLayout
        case .mochi:
            mochiLayout
        case .custom:
            customLayout
        }
    }

    // MARK: - 1. Sentry Eyes (Default)

    @ViewBuilder
    private var sentryEyesLayout: some View {
        if edge.isVerticalSide {
            VStack(spacing: 3) {
                sentryEyesGlyph
                sideStatusAccessory
            }
        } else {
            HStack(spacing: 5) {
                sentryEyesGlyph
                horizontalStatusAccessory
            }
        }
    }

    private var sentryEyesGlyph: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            switch mood {
            case .dragging:
                var left = Path()
                left.move(to: CGPoint(x: w * 0.16, y: h * 0.26))
                left.addLine(to: CGPoint(x: w * 0.38, y: h * 0.5))
                left.addLine(to: CGPoint(x: w * 0.16, y: h * 0.74))
                var right = Path()
                right.move(to: CGPoint(x: w * 0.84, y: h * 0.26))
                right.addLine(to: CGPoint(x: w * 0.62, y: h * 0.5))
                right.addLine(to: CGPoint(x: w * 0.84, y: h * 0.74))
                context.stroke(left, with: .color(foreground), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                context.stroke(right, with: .color(foreground), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))

            case .happy:
                var left = Path()
                left.move(to: CGPoint(x: w * 0.14, y: h * 0.62))
                left.addQuadCurve(to: CGPoint(x: w * 0.42, y: h * 0.62), control: CGPoint(x: w * 0.28, y: h * 0.26))
                var right = Path()
                right.move(to: CGPoint(x: w * 0.58, y: h * 0.62))
                right.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.62), control: CGPoint(x: w * 0.72, y: h * 0.26))
                context.stroke(left, with: .color(foreground), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                context.stroke(right, with: .color(foreground), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            case .sleeping:
                var left = Path()
                left.move(to: CGPoint(x: w * 0.14, y: h * 0.52))
                left.addQuadCurve(to: CGPoint(x: w * 0.42, y: h * 0.52), control: CGPoint(x: w * 0.28, y: h * 0.68))
                var right = Path()
                right.move(to: CGPoint(x: w * 0.58, y: h * 0.52))
                right.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.52), control: CGPoint(x: w * 0.72, y: h * 0.68))
                context.stroke(left, with: .color(foreground.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                context.stroke(right, with: .color(foreground.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            case .idle, .watching, .listening, .alerting:
                let scaleY: CGFloat = isBlinking ? 0.14 : 1.0
                let eyeW = w * 0.27
                let eyeH = max(2, h * 0.62 * scaleY)
                let eyeY = (h - eyeH) * 0.5
                let leftRect = CGRect(x: w * 0.14, y: eyeY, width: eyeW, height: eyeH)
                let rightRect = CGRect(x: w * 0.59, y: eyeY, width: eyeW, height: eyeH)
                let r = min(eyeW, eyeH) * 0.5
                context.fill(Path(roundedRect: leftRect, cornerRadius: r), with: .color(foreground))
                context.fill(Path(roundedRect: rightRect, cornerRadius: r), with: .color(foreground))

                if !isBlinking {
                    let maxOffsetX = eyeW * 0.22
                    let maxOffsetY = eyeH * 0.18
                    let dx = min(max(gazeOffset.width, -1), 1) * maxOffsetX
                    let dy = min(max(-gazeOffset.height, -1), 1) * maxOffsetY
                    let pupilSize: CGFloat = unreadCount > 0 ? 3.5 : 3.0
                    let pupilColor: Color = unreadCount > 0 ? signalColor : (mood == .watching ? Color(red: 0.20, green: 0.78, blue: 0.35) : surfaceBackground)

                    let lp = CGRect(x: leftRect.midX + dx - pupilSize * 0.5, y: leftRect.midY + dy - pupilSize * 0.5, width: pupilSize, height: pupilSize)
                    let rp = CGRect(x: rightRect.midX + dx - pupilSize * 0.5, y: rightRect.midY + dy - pupilSize * 0.5, width: pupilSize, height: pupilSize)
                    context.fill(Path(ellipseIn: lp), with: .color(pupilColor))
                    context.fill(Path(ellipseIn: rp), with: .color(pupilColor))
                }
            }
        }
        .frame(width: 22 * iconScale, height: 14 * iconScale)
    }

    // MARK: - 2. Minimal Tally

    @ViewBuilder
    private var minimalLayout: some View {
        if edge.isVerticalSide {
            VStack(spacing: 4) {
                statusDot(size: 7)
                if unreadCount > 0 {
                    unreadBadge
                } else if activeCount > 0 {
                    Text("\(activeCount)")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                } else {
                    Capsule()
                        .fill(foreground.opacity(0.45))
                        .frame(width: 3, height: 12)
                }
            }
        } else {
            HStack(spacing: 5) {
                statusDot(size: 7)
                if unreadCount > 0 {
                    unreadBadge
                } else if mood == .listening {
                    FluidWaveformView(isActive: allowMotion, barColor: statusColor, height: 10)
                } else if activeCount > 0 {
                    Text("\(activeCount)")
                        .font(.system(size: sizePreset == .mini ? 10 : 11, weight: .semibold))
                        .monospacedDigit()
                } else {
                    Text("Tally")
                        .font(.system(size: sizePreset == .mini ? 10 : 11, weight: .semibold))
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - 3. Mini Camera (Echoing Tally Rangefinder)

    @ViewBuilder
    private var miniCameraLayout: some View {
        if edge.isVerticalSide {
            VStack(spacing: 3) {
                miniCameraGlyph
                sideStatusAccessory
            }
        } else {
            HStack(spacing: 5) {
                miniCameraGlyph
                horizontalStatusAccessory
            }
        }
    }

    private var miniCameraGlyph: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let bodyRect = CGRect(x: 1, y: h * 0.18, width: w - 2, height: h * 0.74)
            let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 3)
            context.fill(bodyPath, with: .color(foreground.opacity(0.14)))
            context.stroke(bodyPath, with: .color(foreground.opacity(0.8)), lineWidth: 1.2)

            let shutter = Path(roundedRect: CGRect(x: w * 0.20, y: h * 0.06, width: w * 0.18, height: h * 0.14), cornerRadius: 1)
            context.fill(shutter, with: .color(foreground.opacity(0.8)))

            let center = CGPoint(x: bodyRect.midX, y: bodyRect.midY)
            let lensRadius = min(bodyRect.width, bodyRect.height) * 0.34
            let outerLens = Path(ellipseIn: CGRect(x: center.x - lensRadius, y: center.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2))
            context.stroke(outerLens, with: .color(foreground), lineWidth: 1.2)

            let irisRadius = lensRadius * (mood == .watching ? 0.56 : 0.45)
            let iris = Path(ellipseIn: CGRect(x: center.x - irisRadius, y: center.y - irisRadius, width: irisRadius * 2, height: irisRadius * 2))
            context.fill(iris, with: .color(unreadCount > 0 ? signalColor : (mood == .watching ? Color(red: 0.20, green: 0.78, blue: 0.35) : foreground.opacity(0.65))))

            let led = Path(ellipseIn: CGRect(x: bodyRect.maxX - 4.2, y: bodyRect.minY + 2.0, width: 2.5, height: 2.5))
            context.fill(led, with: .color(statusColor))
        }
        .frame(width: 22 * iconScale, height: 16 * iconScale)
    }

    // MARK: - 4. Edge Cat

    @ViewBuilder
    private var edgeCatLayout: some View {
        if edge.isVerticalSide {
            VStack(spacing: 3) {
                edgeCatGlyph
                sideStatusAccessory
            }
        } else {
            HStack(spacing: 5) {
                edgeCatGlyph
                horizontalStatusAccessory
            }
        }
    }

    private var edgeCatGlyph: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            var head = Path()
            head.move(to: CGPoint(x: w * 0.16, y: h * 0.45))
            head.addLine(to: CGPoint(x: w * 0.20, y: h * 0.10))
            head.addLine(to: CGPoint(x: w * 0.40, y: h * 0.32))
            head.addLine(to: CGPoint(x: w * 0.60, y: h * 0.32))
            head.addLine(to: CGPoint(x: w * 0.80, y: h * 0.10))
            head.addLine(to: CGPoint(x: w * 0.84, y: h * 0.45))
            head.addCurve(
                to: CGPoint(x: w * 0.16, y: h * 0.45),
                control1: CGPoint(x: w * 0.90, y: h * 0.96),
                control2: CGPoint(x: w * 0.10, y: h * 0.96)
            )
            context.fill(head, with: .color(foreground.opacity(0.16)))
            context.stroke(head, with: .color(foreground), style: StrokeStyle(lineWidth: 1.25, lineJoin: .round))

            if mood == .happy {
                var l = Path()
                l.move(to: CGPoint(x: w * 0.28, y: h * 0.60))
                l.addQuadCurve(to: CGPoint(x: w * 0.42, y: h * 0.60), control: CGPoint(x: w * 0.35, y: h * 0.46))
                var r = Path()
                r.move(to: CGPoint(x: w * 0.58, y: h * 0.60))
                r.addQuadCurve(to: CGPoint(x: w * 0.72, y: h * 0.60), control: CGPoint(x: w * 0.65, y: h * 0.46))
                context.stroke(l, with: .color(foreground), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                context.stroke(r, with: .color(foreground), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            } else if isBlinking || mood == .sleeping {
                let l = Path(roundedRect: CGRect(x: w * 0.28, y: h * 0.56, width: w * 0.14, height: 1.4), cornerRadius: 0.7)
                let r = Path(roundedRect: CGRect(x: w * 0.58, y: h * 0.56, width: w * 0.14, height: 1.4), cornerRadius: 0.7)
                context.fill(l, with: .color(foreground))
                context.fill(r, with: .color(foreground))
            } else {
                let eyeColor = unreadCount > 0 ? signalColor : foreground
                let l = Path(ellipseIn: CGRect(x: w * 0.30, y: h * 0.50, width: 2.6, height: 2.6))
                let r = Path(ellipseIn: CGRect(x: w * 0.60, y: h * 0.50, width: 2.6, height: 2.6))
                context.fill(l, with: .color(eyeColor))
                context.fill(r, with: .color(eyeColor))
            }

            let nose = Path(ellipseIn: CGRect(x: w * 0.46, y: h * 0.68, width: 2.2, height: 1.8))
            context.fill(nose, with: .color(unreadCount > 0 ? signalColor : Color(red: 0.96, green: 0.68, blue: 0.25)))
        }
        .frame(width: 22 * iconScale, height: 16 * iconScale)
    }

    // MARK: - 5. Mochi

    @ViewBuilder
    private var mochiLayout: some View {
        let face: String = switch mood {
        case .dragging: "> <"
        case .happy: "^ ◡ ^"
        case .alerting: "✦ ✦"
        case .sleeping: "－ －"
        case .idle, .watching, .listening: isBlinking ? "－ －" : "• ᴗ •"
        }

        if edge.isVerticalSide {
            VStack(spacing: 3) {
                Text(unreadCount > 0 ? "✦" : (mood == .happy ? "◡" : "•ᴗ•"))
                    .font(.system(size: 10 * iconScale, weight: .semibold))
                    .lineLimit(1)
                sideStatusAccessory
            }
        } else {
            HStack(spacing: 4) {
                statusDot(size: 5.5)
                Text(face)
                    .font(.system(size: 11 * iconScale, weight: .semibold))
                    .lineLimit(1)
                horizontalStatusAccessory
            }
        }
    }

    // MARK: - 6. Custom Emoji / Text / Image / GIF

    @ViewBuilder
    private var customLayout: some View {
        let avatarSide: CGFloat = sizePreset == .mini ? 15 : (sizePreset == .compact ? 18 : 21)
        let loaded = CapsuleAvatarStorage.shared.loadAvatar(filename: customAvatar.imageFilename)

        if edge.isVerticalSide {
            VStack(spacing: 3) {
                customAvatarBadge(loaded: loaded, side: avatarSide)
                sideStatusAccessory
            }
        } else {
            HStack(spacing: 5) {
                customAvatarBadge(loaded: loaded, side: avatarSide)
                horizontalStatusAccessory
            }
        }
    }

    @ViewBuilder
    private func customAvatarBadge(loaded: CapsuleAvatarStorage.LoadedAvatar?, side: CGFloat) -> some View {
        if let loaded {
            AnimatedCapsuleAvatarImageView(
                avatarKey: customAvatar.imageFilename ?? "",
                loaded: loaded,
                animate: allowMotion && motionLevel == .lively
            )
            .frame(width: side, height: side)
            .clipShape(Circle())
        } else {
            let trimmedCaption = customAvatar.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmedCaption.isEmpty
                ? (customAvatar.emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "🐱" : customAvatar.emoji)
                : String(trimmedCaption.prefix(4))
            Text(label)
                .font(.system(size: side * 0.72, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: - Shared Status Accessories

    @ViewBuilder
    private var horizontalStatusAccessory: some View {
        if unreadCount > 0 {
            unreadBadge
        } else if mood == .listening {
            FluidWaveformView(isActive: allowMotion, barColor: statusColor, height: 10)
        } else if activeCount > 0 {
            Text("\(activeCount)")
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(foreground.opacity(0.88))
        }
    }

    @ViewBuilder
    private var sideStatusAccessory: some View {
        if unreadCount > 0 {
            unreadBadge
        } else if mood == .listening {
            FluidWaveformView(isActive: allowMotion, barColor: statusColor, height: 8)
        } else if activeCount > 0 {
            HStack(spacing: 2) {
                statusDot(size: 5)
                Text("\(activeCount)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
            }
        }
    }

    private func statusDot(size: CGFloat) -> some View {
        Circle()
            .fill(statusColor)
            .frame(width: size, height: size)
    }

    private var unreadBadge: some View {
        Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
            .font(.system(size: 10, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 4.5)
            .frame(minWidth: 16)
            .frame(height: 15)
            .background(signalColor, in: Capsule())
    }
}

private struct AnimatedCapsuleAvatarImageView: View {
    let avatarKey: String
    let loaded: CapsuleAvatarStorage.LoadedAvatar
    let animate: Bool
    @State private var frameIndex: Int = 0

    var body: some View {
        let safeIndex = min(frameIndex, max(0, loaded.frames.count - 1))
        Image(nsImage: loaded.frames[safeIndex])
            .resizable()
            .aspectRatio(contentMode: .fill)
            .task(id: "\(avatarKey):\(animate)") {
                frameIndex = 0
                guard animate, loaded.isAnimated else { return }
                while !Task.isCancelled {
                    let duration = loaded.durations.indices.contains(frameIndex) ? loaded.durations[frameIndex] : 0.1
                    do {
                        try await Task.sleep(for: .seconds(duration))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    frameIndex = (frameIndex + 1) % loaded.frames.count
                }
            }
    }
}
