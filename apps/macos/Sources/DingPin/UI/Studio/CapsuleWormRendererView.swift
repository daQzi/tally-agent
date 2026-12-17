import AppKit
import DingPinCore
import SwiftUI

struct CapsuleWormRendererView: View {
    let frame: CapsuleWormRenderFrame
    let persona: StudioCapsulePersona
    let material: StudioCapsuleMaterial
    let sizePreset: StudioCapsuleSizePreset
    let customAvatar: StudioCapsuleCustomAvatar
    let isDark: Bool
    let isBlinking: Bool
    let onStopSnakeGame: () -> Void

    private var paper: BrushedReelTokens.Palette { isDark ? BrushedReelTokens.dark : BrushedReelTokens.light }

    private var bodyFill: Color {
        switch material {
        case .brushedStrip:
            return paper.strip
        case .frostedGlass:
            return Color(red: 0.11, green: 0.14, blue: 0.20).opacity(0.92)
        case .adaptivePlate:
            return isDark ? paper.stripRaised : paper.plateTop
        }
    }

    private var foregroundInk: Color {
        switch material {
        case .brushedStrip, .frostedGlass:
            return paper.readout
        case .adaptivePlate:
            return isDark ? paper.readout : paper.ink
        }
    }

    private var strokeColor: Color {
        if frame.mood == .alertDash {
            return paper.signal.opacity(0.95)
        }
        if frame.isSnakeGame {
            return Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.82)
        }
        switch material {
        case .brushedStrip:
            return Color.white.opacity(0.18)
        case .frostedGlass:
            return Color.white.opacity(0.28)
        case .adaptivePlate:
            return isDark ? Color.white.opacity(0.20) : paper.engraveDark.opacity(0.85)
        }
    }

    private var accentEyeGreen: Color {
        frame.mood == .alertDash ? paper.signal : Color(red: 0.20, green: 0.78, blue: 0.35)
    }

    private func toLocal(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: screenPoint.x - frame.panelScreenFrame.minX,
            y: frame.panelScreenFrame.maxY - screenPoint.y
        )
    }

    private func toLocal(_ screenVector: CGVector) -> CGVector {
        CGVector(dx: screenVector.dx, dy: -screenVector.dy)
    }

    var body: some View {
        let panelSize = frame.panelScreenFrame.size

        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                drawWormScene(in: &context)
            }
            .frame(width: panelSize.width, height: panelSize.height)
            .allowsHitTesting(false)

            if let game = frame.miniGame {
                let hudOriginX = game.hudScreenFrame.minX - frame.panelScreenFrame.minX
                let hudOriginY = frame.panelScreenFrame.maxY - game.hudScreenFrame.maxY
                miniGameHUD(game)
                    .position(
                        x: hudOriginX + game.hudScreenFrame.width * 0.5,
                        y: hudOriginY + game.hudScreenFrame.height * 0.5
                    )
            }
        }
        .frame(width: panelSize.width, height: panelSize.height, alignment: .topLeading)
    }

    private func miniGameHUD(_ game: WormMiniGameSnapshot) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "star.fill")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(Color(red: 0.96, green: 0.72, blue: 0.24))
            Text("\(game.score)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(foregroundInk)
            if game.combo > 1 {
                Text("×\(game.combo)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color(red: 0.20, green: 0.78, blue: 0.35))
            }
            Button(action: onStopSnakeGame) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(foregroundInk.opacity(0.68))
            }
            .buttonStyle(.plain)
            .help("退出边缘贪吃蛇 (Esc)")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .frame(height: 24)
        .background(bodyFill.opacity(0.94), in: Capsule())
        .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 0.9))
        .shadow(color: .black.opacity(0.22), radius: 4, y: 1.5)
    }

    private func drawWormScene(in context: inout GraphicsContext) {
        let segs = frame.segments
        guard !segs.isEmpty else { return }

        // 1. Soft shadow beneath the caterpillar body
        for pose in segs.reversed() {
            let c = toLocal(pose.center)
            let shadowRect = CGRect(
                x: c.x - pose.radius + 1,
                y: c.y - pose.radius + 2.5,
                width: pose.radius * 2,
                height: pose.radius * 2
            )
            context.fill(Path(ellipseIn: shadowRect), with: .color(.black.opacity(0.18)))
        }

        // 2. Cute stepping feet on the screen-edge side (omitted for minimal)
        if persona != .minimal {
            for idx in 1..<segs.count {
                let pose = segs[idx]
                let c = toLocal(pose.center)
                let t = toLocal(pose.tangent)
                let out = CGVector(dx: -toLocal(pose.inwardNormal).dx, dy: -toLocal(pose.inwardNormal).dy)
                let stride = sin(pose.legPhase) * 2.4
                let lift = max(0, cos(pose.legPhase)) * 1.4
                let legDist = pose.radius * 0.76 - lift
                let footPt = CGPoint(
                    x: c.x + out.dx * legDist + t.dx * stride,
                    y: c.y + out.dy * legDist + t.dy * stride
                )
                let footRect = CGRect(x: footPt.x - 2.3, y: footPt.y - 2.3, width: 4.6, height: 4.6)
                context.fill(Path(ellipseIn: footRect), with: .color(bodyFill))
                context.stroke(Path(ellipseIn: footRect), with: .color(strokeColor.opacity(0.7)), lineWidth: 0.6)
            }
        }

        // 3. Outer border halo so overlapping segments look like one unified smooth caterpillar body
        for idx in (0..<segs.count).reversed() {
            let pose = segs[idx]
            let c = toLocal(pose.center)
            let r = pose.radius + 1.0
            context.fill(
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .color(strokeColor)
            )
            if idx > 0 {
                let prev = toLocal(segs[idx - 1].center)
                var bridge = Path()
                bridge.move(to: prev)
                bridge.addLine(to: c)
                let bridgeW = min(segs[idx - 1].radius, pose.radius) * 1.86 + 2.0
                context.stroke(bridge, with: .color(strokeColor), style: StrokeStyle(lineWidth: bridgeW, lineCap: .round))
            }
        }

        // 4. Inner unified soft body fill (tail -> head)
        for idx in (0..<segs.count).reversed() {
            let pose = segs[idx]
            let c = toLocal(pose.center)
            let r = pose.radius
            context.fill(
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .color(bodyFill)
            )
            if idx > 0 {
                let prev = toLocal(segs[idx - 1].center)
                var bridge = Path()
                bridge.move(to: prev)
                bridge.addLine(to: c)
                let bridgeW = min(segs[idx - 1].radius, pose.radius) * 1.86
                context.stroke(bridge, with: .color(bodyFill), style: StrokeStyle(lineWidth: bridgeW, lineCap: .round))
            }
        }

        // 5. Subtle dorsal highlight and edgeCat tail tip
        if persona == .edgeCat, let tail = segs.last {
            drawEdgeCatTail(tail, in: &context)
        }
        if persona == .miniCamera, segs.count > 1 {
            drawFilmPerforations(segs: segs, in: &context)
        }

        // 6. Belly bulges showing swallowed App icons sliding toward the tail
        for pose in segs where pose.bellyBulge > 0.05 {
            let c = toLocal(pose.center)
            let ringR = pose.radius * 0.72
            let glowRect = CGRect(x: c.x - ringR, y: c.y - ringR, width: ringR * 2, height: ringR * 2)
            context.fill(
                Path(ellipseIn: glowRect),
                with: .color(accentEyeGreen.opacity(0.18 * Double(pose.bellyBulge)))
            )
            context.stroke(
                Path(ellipseIn: glowRect),
                with: .color(accentEyeGreen.opacity(0.45 * Double(pose.bellyBulge))),
                lineWidth: 0.9
            )

            if let bundleID = pose.bellyBundleID,
               let icon = AppIconCache.shared.icon(pid: nil, bundleID: bundleID) {
                let iconSide: CGFloat = min(15.5, pose.radius * 1.15)
                let iconRect = CGRect(
                    x: c.x - iconSide * 0.5,
                    y: c.y - iconSide * 0.5,
                    width: iconSide,
                    height: iconSide
                )
                context.drawLayer { layerCtx in
                    layerCtx.opacity = min(1.0, 0.45 + 0.55 * Double(pose.bellyBulge))
                    layerCtx.clip(to: Path(roundedRect: iconRect, cornerRadius: 3.8))
                    layerCtx.draw(Image(nsImage: icon), in: iconRect)
                }
            }
        }

        // 7. Persona face & chomp mouth on the head segment
        if let head = segs.first {
            drawHeadFace(head, in: &context)
        }

        // 8. Popping-out App icons arcing back to their clothesline slots
        for popping in frame.poppingIcons {
            let c = toLocal(popping.currentPoint)
            let side = 24.0 * popping.scale
            let rect = CGRect(x: c.x - side * 0.5, y: c.y - side * 0.5, width: side, height: side)
            context.drawLayer { layerCtx in
                layerCtx.translateBy(x: c.x, y: c.y)
                layerCtx.rotate(by: .degrees(popping.rotationDegrees))
                layerCtx.translateBy(x: -c.x, y: -c.y)

                let bgRect = rect.insetBy(dx: -2, dy: -2)
                layerCtx.fill(Path(roundedRect: bgRect, cornerRadius: 7), with: .color(bodyFill.opacity(0.85)))
                layerCtx.stroke(Path(roundedRect: bgRect, cornerRadius: 7), with: .color(accentEyeGreen.opacity(0.75)), lineWidth: 1.0)

                if let icon = AppIconCache.shared.icon(pid: nil, bundleID: popping.bundleID) {
                    layerCtx.clip(to: Path(roundedRect: rect, cornerRadius: 5.5))
                    layerCtx.draw(Image(nsImage: icon), in: rect)
                } else {
                    let dot = Path(ellipseIn: rect.insetBy(dx: 4, dy: 4))
                    layerCtx.fill(dot, with: .color(accentEyeGreen))
                }
            }
        }

        // 9. Sparkle / puff / heart / crumb particles
        for particle in frame.particles {
            drawParticle(particle, in: &context)
        }
    }

    private func drawHeadFace(_ head: WormSegmentPose, in context: inout GraphicsContext) {
        let c = toLocal(head.center)
        let t = toLocal(head.tangent)
        let n = toLocal(head.inwardNormal)

        // Subtle forward lean toward travel tangent
        let faceCenter = CGPoint(x: c.x + t.dx * 1.4, y: c.y + t.dy * 1.4)
        let eyeShiftX = CGFloat(frame.gazeVector.width) * 1.4
        let eyeShiftY = CGFloat(-frame.gazeVector.height) * 1.4

        switch persona {
        case .minimal:
            let dotR: CGFloat = frame.mood == .alertDash ? 4.2 : 3.5
            let dotRect = CGRect(x: faceCenter.x - dotR, y: faceCenter.y - dotR, width: dotR * 2, height: dotR * 2)
            context.fill(Path(ellipseIn: dotRect), with: .color(accentEyeGreen))

        case .miniCamera:
            let lensR = head.radius * 0.56
            let outer = Path(ellipseIn: CGRect(x: faceCenter.x - lensR, y: faceCenter.y - lensR, width: lensR * 2, height: lensR * 2))
            context.stroke(outer, with: .color(foregroundInk), lineWidth: 1.2)
            let irisR = lensR * 0.48
            let iris = Path(ellipseIn: CGRect(x: faceCenter.x + eyeShiftX * 0.5 - irisR, y: faceCenter.y + eyeShiftY * 0.5 - irisR, width: irisR * 2, height: irisR * 2))
            context.fill(iris, with: .color(accentEyeGreen))

        case .edgeCat:
            // Two little pointed cat ears on the inward edge
            let earBase = CGPoint(x: c.x + n.dx * (head.radius * 0.65), y: c.y + n.dy * (head.radius * 0.65))
            let leftEarTip = CGPoint(x: earBase.x - 4.2 + n.dx * 4.8, y: earBase.y + n.dy * 4.8 - 1)
            let rightEarTip = CGPoint(x: earBase.x + 4.2 + n.dx * 4.8, y: earBase.y + n.dy * 4.8 - 1)
            var ears = Path()
            ears.move(to: CGPoint(x: earBase.x - 5.5, y: earBase.y))
            ears.addLine(to: leftEarTip)
            ears.addLine(to: CGPoint(x: earBase.x - 1.2, y: earBase.y + 1))
            ears.move(to: CGPoint(x: earBase.x + 1.2, y: earBase.y + 1))
            ears.addLine(to: rightEarTip)
            ears.addLine(to: CGPoint(x: earBase.x + 5.5, y: earBase.y))
            context.fill(ears, with: .color(bodyFill))
            context.stroke(ears, with: .color(strokeColor), style: StrokeStyle(lineWidth: 1.1, lineJoin: .round))
            drawSentryEyes(center: faceCenter, shiftX: eyeShiftX, shiftY: eyeShiftY, headRadius: head.radius, in: &context)

        case .custom:
            let trimmed = customAvatar.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            let symbol = trimmed.isEmpty
                ? (customAvatar.emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "🐱" : customAvatar.emoji)
                : String(trimmed.prefix(2))
            if let imgName = customAvatar.imageFilename,
               let loaded = CapsuleAvatarStorage.shared.loadAvatar(filename: imgName),
               let firstFrame = loaded.frames.first {
                let side = head.radius * 1.45
                let rect = CGRect(x: c.x - side * 0.5, y: c.y - side * 0.5, width: side, height: side)
                context.drawLayer { layerCtx in
                    layerCtx.clip(to: Path(ellipseIn: rect))
                    layerCtx.draw(Image(nsImage: firstFrame), in: rect)
                }
            } else {
                context.draw(
                    Text(symbol).font(.system(size: head.radius * 1.05)),
                    at: faceCenter
                )
            }

        case .mochi:
            let faceStr: String = switch frame.mood {
            case .stunned: "> <"
            case .happy, .pausedHover: "^ ◡ ^"
            case .chomping: "• 〇 •"
            case .alertDash: "✦ ✦"
            default: isBlinking ? "－ －" : "• ᴗ •"
            }
            context.draw(
                Text(faceStr)
                    .font(.system(size: max(8.5, head.radius * 0.68), weight: .bold))
                    .foregroundStyle(foregroundInk),
                at: faceCenter
            )

        case .sentryEyes:
            drawSentryEyes(center: faceCenter, shiftX: eyeShiftX, shiftY: eyeShiftY, headRadius: head.radius, in: &context)
        }

        // Open chomp mouth when actively swallowing an app
        if frame.mouthOpen > 0.08 {
            let mouthPt = CGPoint(
                x: c.x + t.dx * (head.radius * 0.72),
                y: c.y + t.dy * (head.radius * 0.72)
            )
            let rx = max(2.2, 4.4 * frame.mouthOpen)
            let ry = max(2.2, 5.0 * frame.mouthOpen)
            let mouthRect = CGRect(x: mouthPt.x - rx, y: mouthPt.y - ry, width: rx * 2, height: ry * 2)
            context.fill(Path(ellipseIn: mouthRect), with: .color(Color(red: 0.96, green: 0.42, blue: 0.46)))
            context.stroke(Path(ellipseIn: mouthRect), with: .color(foregroundInk.opacity(0.85)), lineWidth: 0.8)
        }
    }

    private func drawSentryEyes(
        center: CGPoint,
        shiftX: CGFloat,
        shiftY: CGFloat,
        headRadius: CGFloat,
        in context: inout GraphicsContext
    ) {
        if frame.mood == .stunned {
            var left = Path()
            left.move(to: CGPoint(x: center.x - 5.5, y: center.y - 2.5))
            left.addLine(to: CGPoint(x: center.x - 2.2, y: center.y))
            left.addLine(to: CGPoint(x: center.x - 5.5, y: center.y + 2.5))
            var right = Path()
            right.move(to: CGPoint(x: center.x + 5.5, y: center.y - 2.5))
            right.addLine(to: CGPoint(x: center.x + 2.2, y: center.y))
            right.addLine(to: CGPoint(x: center.x + 5.5, y: center.y + 2.5))
            context.stroke(left, with: .color(foregroundInk), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            context.stroke(right, with: .color(foregroundInk), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            return
        }

        if frame.mood == .happy || frame.mood == .pausedHover {
            var left = Path()
            left.move(to: CGPoint(x: center.x - 6.0, y: center.y + 1.0))
            left.addQuadCurve(to: CGPoint(x: center.x - 1.5, y: center.y + 1.0), control: CGPoint(x: center.x - 3.75, y: center.y - 3.2))
            var right = Path()
            right.move(to: CGPoint(x: center.x + 1.5, y: center.y + 1.0))
            right.addQuadCurve(to: CGPoint(x: center.x + 6.0, y: center.y + 1.0), control: CGPoint(x: center.x + 3.75, y: center.y - 3.2))
            context.stroke(left, with: .color(foregroundInk), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            context.stroke(right, with: .color(foregroundInk), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            return
        }

        let eyeW: CGFloat = max(4.2, headRadius * 0.42)
        let eyeH: CGFloat = isBlinking ? 1.8 : max(6.8, headRadius * 0.68)
        let sep: CGFloat = max(3.6, headRadius * 0.34)
        let leftRect = CGRect(x: center.x - sep - eyeW * 0.5, y: center.y - eyeH * 0.5, width: eyeW, height: eyeH)
        let rightRect = CGRect(x: center.x + sep - eyeW * 0.5, y: center.y - eyeH * 0.5, width: eyeW, height: eyeH)
        let corner = min(eyeW, eyeH) * 0.5

        context.fill(Path(roundedRect: leftRect, cornerRadius: corner), with: .color(foregroundInk))
        context.fill(Path(roundedRect: rightRect, cornerRadius: corner), with: .color(foregroundInk))

        if !isBlinking {
            let pSize: CGFloat = frame.mood == .chomping || frame.mood == .alertDash ? 3.2 : 2.7
            let dx = min(max(shiftX, -eyeW * 0.25), eyeW * 0.25)
            let dy = min(max(shiftY, -eyeH * 0.22), eyeH * 0.22)
            let lp = CGRect(x: leftRect.midX + dx - pSize * 0.5, y: leftRect.midY + dy - pSize * 0.5, width: pSize, height: pSize)
            let rp = CGRect(x: rightRect.midX + dx - pSize * 0.5, y: rightRect.midY + dy - pSize * 0.5, width: pSize, height: pSize)
            context.fill(Path(ellipseIn: lp), with: .color(accentEyeGreen))
            context.fill(Path(ellipseIn: rp), with: .color(accentEyeGreen))
        }
    }

    private func drawEdgeCatTail(_ tail: WormSegmentPose, in context: inout GraphicsContext) {
        let c = toLocal(tail.center)
        let t = toLocal(tail.tangent)
        let n = toLocal(tail.inwardNormal)
        let wag = sin(tail.legPhase * 1.4) * 4.5
        let tip = CGPoint(
            x: c.x - t.dx * (tail.radius + 7.5) + n.dx * (5.5 + wag),
            y: c.y - t.dy * (tail.radius + 7.5) + n.dy * (5.5 + wag)
        )
        var path = Path()
        path.move(to: c)
        path.addQuadCurve(
            to: tip,
            control: CGPoint(x: c.x - t.dx * 7 + n.dx * 7, y: c.y - t.dy * 7 + n.dy * 7)
        )
        context.stroke(path, with: .color(bodyFill), style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
        context.stroke(path, with: .color(strokeColor.opacity(0.6)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
    }

    private func drawFilmPerforations(segs: [WormSegmentPose], in context: inout GraphicsContext) {
        for idx in 1..<segs.count {
            let c = toLocal(segs[idx].center)
            let rect = CGRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)
            context.fill(Path(roundedRect: rect, cornerRadius: 0.7), with: .color(foregroundInk.opacity(0.26)))
        }
    }

    private func drawParticle(_ particle: WormParticle, in context: inout GraphicsContext) {
        let c = toLocal(particle.position)
        let alpha = max(0, min(1, particle.opacity))
        guard alpha > 0.02 else { return }

        switch particle.kind {
        case .sparkle:
            let r = particle.size
            var star = Path()
            star.move(to: CGPoint(x: c.x, y: c.y - r))
            star.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: c)
            star.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: c)
            star.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: c)
            star.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: c)
            context.fill(star, with: .color(Color(red: 0.98, green: 0.80, blue: 0.30).opacity(alpha)))

        case .puff:
            let r = particle.size * 0.75
            context.fill(
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .color(foregroundInk.opacity(alpha * 0.45))
            )

        case .heart:
            context.draw(
                Text("✦")
                    .font(.system(size: max(8, particle.size * 1.4), weight: .bold))
                    .foregroundStyle(Color(red: 0.96, green: 0.45, blue: 0.56).opacity(alpha)),
                at: c
            )

        case .crumb:
            let r = particle.size * 0.45
            context.fill(
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .color(accentEyeGreen.opacity(alpha))
            )

        case .alertRing:
            let r = particle.size
            context.stroke(
                Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .color(paper.signal.opacity(alpha * 0.85)),
                lineWidth: 1.5
            )
        }
    }
}
