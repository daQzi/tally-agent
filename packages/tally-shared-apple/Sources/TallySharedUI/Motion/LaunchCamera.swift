import SwiftUI

/// Shared by the desktop and phone launch overlays.
/// 点亮 Tally: the tracing light returns to its starting point, then falls into the lamp.
public struct LaunchCameraScene: View {
    public let progress: CGFloat
    public let tagline: String
    @Environment(\.colorScheme) private var scheme

    public init(progress: CGFloat, tagline: String) {
        self.progress = progress
        self.tagline = tagline
    }

    public var body: some View {
        let paper = scheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
        GeometryReader { geometry in
            let compact = geometry.size.height < 320
            let markSize = min(216, geometry.size.width * 0.56, geometry.size.height * 0.46)
            VStack(spacing: compact ? 10 : 22) {
                LaunchCamera(progress: progress)
                    .frame(width: markSize, height: markSize)
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 10)
                    .accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text("Tally").font(.system(size: compact ? 28 : 38, weight: .medium))
                        .foregroundStyle(paper.ink)
                    if !compact {
                        Text(tagline).font(.body).foregroundStyle(paper.label)
                            .multilineTextAlignment(.center).padding(.horizontal, 22)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Animated "Tally Window" (哨灯视窗) mark driven by `progress` in 0...1.
public struct LaunchCamera: View, Animatable {
    nonisolated public var progress: CGFloat
    private typealias Tokens = BrushedReelTokens
    private static let motionMs = Tokens.launchMs - Tokens.launchFadeMs
    public static let duration = Double(motionMs) / 1000

    public init(progress: CGFloat) {
        self.progress = progress
    }

    // The silver bezel is 23 units wide. Start directly above the unlit LED.
    private static let track = Path { path in
        path.move(to: CGPoint(x: 377, y: 65.5))
        path.addLine(to: CGPoint(x: 124, y: 65.5))
        path.addCurve(to: CGPoint(x: 65.5, y: 124), control1: CGPoint(x: 91.7, y: 65.5), control2: CGPoint(x: 65.5, y: 91.7))
        path.addLine(to: CGPoint(x: 65.5, y: 388))
        path.addCurve(to: CGPoint(x: 124, y: 446.5), control1: CGPoint(x: 65.5, y: 420.3), control2: CGPoint(x: 91.7, y: 446.5))
        path.addLine(to: CGPoint(x: 388, y: 446.5))
        path.addCurve(to: CGPoint(x: 446.5, y: 388), control1: CGPoint(x: 420.3, y: 446.5), control2: CGPoint(x: 446.5, y: 420.3))
        path.addLine(to: CGPoint(x: 446.5, y: 124))
        path.addCurve(to: CGPoint(x: 388, y: 65.5), control1: CGPoint(x: 446.5, y: 91.7), control2: CGPoint(x: 420.3, y: 65.5))
        path.addLine(to: CGPoint(x: 377, y: 65.5))
    }

    nonisolated public var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func phase(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let time = progress * CGFloat(Self.motionMs)
        let t = min(1, max(0, (time - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    public var body: some View {
        let traceEnd = CGFloat(Tokens.launchTraceMs)
        let ignition = CGFloat(Tokens.launchIgniteMs)
        let bodyReveal = phase(0, traceEnd * 0.55)
        let grooveSweep = phase(traceEnd * 0.42, traceEnd)
        let trace = 0.32 * min(1, progress * CGFloat(Self.motionMs) / traceEnd) + 0.68 * phase(0, traceEnd)
        let drop = phase(traceEnd, ignition)
        let lamp = phase(ignition, CGFloat(Tokens.launchLitMs))
        let ring = phase(ignition, CGFloat(Self.motionMs))
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let scaleFactor = (side / 512.0) * (0.966 + 0.034 * bodyReveal)
            let offsetX = (size.width - 512.0 * scaleFactor) / 2.0
            let offsetY = (size.height - 512.0 * scaleFactor) / 2.0

            ctx.opacity = Double(0.58 + 0.42 * bodyReveal)
            ctx.translateBy(x: offsetX, y: offsetY)
            ctx.scaleBy(x: scaleFactor, y: scaleFactor)

            let canvasRect = CGRect(x: 0, y: 0, width: 512, height: 512)
            let outerShape = Path(roundedRect: canvasRect, cornerRadius: 114, style: .continuous)

            // 1. Deep anodized Flight Deck midnight-slate chassis
            let bodyGradient = Gradient(colors: [
                Color(red: 0.176, green: 0.208, blue: 0.290),
                Color(red: 0.102, green: 0.118, blue: 0.176),
                Color(red: 0.055, green: 0.067, blue: 0.102),
            ])
            ctx.fill(
                outerShape,
                with: .linearGradient(bodyGradient, startPoint: CGPoint(x: 256, y: 0), endPoint: CGPoint(x: 256, y: 512))
            )
            ctx.fill(
                outerShape,
                with: .radialGradient(
                    Gradient(colors: [Color(red: 0.557, green: 0.486, blue: 0.973).opacity(0.18), .clear]),
                    center: CGPoint(x: 180, y: 82),
                    startRadius: 20,
                    endRadius: 340
                )
            )
            let rimPath = Path(roundedRect: canvasRect.insetBy(dx: 2, dy: 2), cornerRadius: 112, style: .continuous)
            ctx.stroke(
                rimPath,
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.26), .white.opacity(0.04), .black.opacity(0.48)]),
                    startPoint: CGPoint(x: 256, y: 0),
                    endPoint: CGPoint(x: 256, y: 512)
                ),
                lineWidth: 3.5
            )

            // 2. Machined brushed-silver inner bezel
            let bezelRect = canvasRect.insetBy(dx: 54, dy: 54)
            let track = Self.track
            let traced = track.trimmedPath(from: 0, to: trace)
            ctx.stroke(track, with: .color(.black.opacity(0.62)), lineWidth: 28)
            let silverGradient = Gradient(stops: [
                .init(color: Color(red: 0.96, green: 0.97, blue: 0.99), location: 0.00),
                .init(color: Color(red: 0.82, green: 0.85, blue: 0.89), location: 0.24),
                .init(color: Color(red: 0.62, green: 0.66, blue: 0.72), location: 0.52),
                .init(color: Color(red: 0.88, green: 0.91, blue: 0.94), location: 0.80),
                .init(color: Color(red: 0.69, green: 0.73, blue: 0.79), location: 1.00),
            ])
            ctx.stroke(traced, with: .linearGradient(
                silverGradient,
                startPoint: CGPoint(x: bezelRect.minX, y: bezelRect.minY),
                endPoint: CGPoint(x: bezelRect.maxX, y: bezelRect.maxY)
            ), style: StrokeStyle(lineWidth: 23, lineCap: .round))

            // 3. Recessed Flight Deck workbench window interior
            let innerRect = bezelRect.insetBy(dx: 23, dy: 23)
            let innerPath = Path(roundedRect: innerRect, cornerRadius: 47)

            let windowGradient = Gradient(colors: [
                Color(red: 0.149, green: 0.141, blue: 0.212),
                Color(red: 0.106, green: 0.114, blue: 0.157),
                Color(red: 0.078, green: 0.086, blue: 0.122),
            ])
            ctx.fill(
                innerPath,
                with: .linearGradient(
                    windowGradient,
                    startPoint: CGPoint(x: 256, y: innerRect.minY),
                    endPoint: CGPoint(x: 256, y: innerRect.maxY)
                )
            )

            var innerCtx = ctx
            innerCtx.clip(to: innerPath)

            let topBarY = innerRect.minY + innerRect.height * 0.285
            let sidebarX = innerRect.minX + innerRect.width * 0.245

            innerCtx.fill(
                Path(CGRect(x: innerRect.minX, y: innerRect.minY, width: innerRect.width, height: topBarY - innerRect.minY)),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.045 * grooveSweep), .clear]),
                    startPoint: CGPoint(x: 256, y: innerRect.minY),
                    endPoint: CGPoint(x: 256, y: topBarY)
                )
            )

            // Animated horizontal header groove & vertical sidebar groove
            let grooveW: CGFloat = 4
            let hiW: CGFloat = 1.5
            let hWidth = innerRect.width * grooveSweep
            let vHeight = (innerRect.maxY - topBarY) * grooveSweep
            if hWidth > 0.5 {
                innerCtx.fill(
                    Path(CGRect(x: innerRect.minX, y: topBarY - grooveW / 2, width: hWidth, height: grooveW)),
                    with: .color(Color(red: 0.031, green: 0.039, blue: 0.071))
                )
                innerCtx.fill(
                    Path(CGRect(x: innerRect.minX, y: topBarY + grooveW / 2, width: hWidth, height: hiW)),
                    with: .color(.white.opacity(0.11))
                )
            }
            if vHeight > 0.5 {
                innerCtx.fill(
                    Path(CGRect(x: sidebarX - grooveW / 2, y: topBarY, width: grooveW, height: vHeight)),
                    with: .color(Color(red: 0.031, green: 0.039, blue: 0.071))
                )
                innerCtx.fill(
                    Path(CGRect(x: sidebarX + grooveW / 2, y: topBarY + hiW, width: hiW, height: vHeight)),
                    with: .color(.white.opacity(0.09))
                )
            }

            // Machined `>_` terminal command prompt revealed with the workbench grooves
            if grooveSweep > 0.02 {
                let paneCenterX = (sidebarX + innerRect.maxX) / 2 - 4
                let paneCenterY = (topBarY + innerRect.maxY) / 2
                var promptCtx = innerCtx
                promptCtx.opacity *= Double(grooveSweep)
                let style = StrokeStyle(lineWidth: 21, lineCap: .round, lineJoin: .round)
                var chevron = Path()
                chevron.move(to: CGPoint(x: paneCenterX - 65, y: paneCenterY - 40))
                chevron.addLine(to: CGPoint(x: paneCenterX - 17, y: paneCenterY))
                chevron.addLine(to: CGPoint(x: paneCenterX - 65, y: paneCenterY + 40))
                var cursor = Path()
                cursor.move(to: CGPoint(x: paneCenterX + 1, y: paneCenterY + 40))
                cursor.addLine(to: CGPoint(x: paneCenterX + 65, y: paneCenterY + 40))
                let shadowOffset = CGAffineTransform(translationX: 0, y: 3)
                promptCtx.stroke(chevron.applying(shadowOffset), with: .color(.black.opacity(0.45)), style: style)
                promptCtx.stroke(cursor.applying(shadowOffset), with: .color(.black.opacity(0.45)), style: style)
                promptCtx.stroke(
                    chevron,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.961, green: 0.969, blue: 0.988),
                            Color(red: 0.714, green: 0.753, blue: 0.831),
                        ]),
                        startPoint: CGPoint(x: paneCenterX, y: paneCenterY - 48),
                        endPoint: CGPoint(x: paneCenterX, y: paneCenterY + 48)
                    ),
                    style: style
                )
                promptCtx.stroke(
                    cursor,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.659, green: 0.608, blue: 1.000),
                            Color(red: 0.522, green: 0.443, blue: 0.961),
                        ]),
                        startPoint: CGPoint(x: paneCenterX, y: paneCenterY + 26),
                        endPoint: CGPoint(x: paneCenterX, y: paneCenterY + 56)
                    ),
                    style: style
                )
            }

            innerCtx.stroke(innerPath, with: .color(.black.opacity(0.75)), lineWidth: 5)

            // 4. Signal-Red Tally Lamp ignition
            let lampCenter = CGPoint(
                x: innerRect.maxX - 58,
                y: (innerRect.minY + topBarY) / 2
            )

            let spillRadius: CGFloat = 88 * (0.65 + 0.35 * lamp)
            if lamp > 0.01 {
                ctx.fill(
                    Path(ellipseIn: CGRect(
                        x: lampCenter.x - spillRadius,
                        y: lampCenter.y - spillRadius,
                        width: spillRadius * 2,
                        height: spillRadius * 2
                    )),
                    with: .radialGradient(
                        Gradient(colors: [
                            BrushedReelTokens.light.signal.opacity(0.48 * lamp),
                            BrushedReelTokens.light.signal.opacity(0.16 * lamp),
                            .clear,
                        ]),
                        center: lampCenter,
                        startRadius: 6,
                        endRadius: spillRadius
                    )
                )
            }

            let ringRadius: CGFloat = 26
            let ringRect = CGRect(
                x: lampCenter.x - ringRadius,
                y: lampCenter.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
            ctx.fill(Path(ellipseIn: ringRect.insetBy(dx: -2, dy: -2)), with: .color(.black.opacity(0.65)))
            ctx.fill(
                Path(ellipseIn: ringRect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.92, green: 0.94, blue: 0.97),
                        Color(red: 0.45, green: 0.49, blue: 0.55),
                        Color(red: 0.80, green: 0.83, blue: 0.88),
                    ]),
                    startPoint: CGPoint(x: ringRect.minX, y: ringRect.minY),
                    endPoint: CGPoint(x: ringRect.maxX, y: ringRect.maxY)
                )
            )

            let ledRadius: CGFloat = 20.5
            let ledRect = CGRect(
                x: lampCenter.x - ledRadius,
                y: lampCenter.y - ledRadius,
                width: ledRadius * 2,
                height: ledRadius * 2
            )
            // Unlit glass base
            ctx.fill(
                Path(ellipseIn: ledRect),
                with: .color(Tokens.dark.ledOff)
            )
            // Lit crimson LED dome
            var litCtx = ctx
            litCtx.opacity = Double(lamp)
            litCtx.fill(
                Path(ellipseIn: ledRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 1.00, green: 0.82, blue: 0.78), location: 0.00),
                        .init(color: Color(red: 1.00, green: 0.34, blue: 0.28), location: 0.34),
                        .init(color: Color(red: 0.93, green: 0.16, blue: 0.16), location: 0.76),
                        .init(color: Color(red: 0.62, green: 0.06, blue: 0.08), location: 1.00),
                    ]),
                    center: CGPoint(x: lampCenter.x - ledRadius * 0.22, y: lampCenter.y - ledRadius * 0.22),
                    startRadius: 1,
                    endRadius: ledRadius * 1.15
                )
            )

            // Crisp specular lens catchlight
            let spotRect = CGRect(
                x: lampCenter.x - ledRadius * 0.48,
                y: lampCenter.y - ledRadius * 0.52,
                width: ledRadius * 0.56,
                height: ledRadius * 0.38
            )
            ctx.fill(
                Path(ellipseIn: spotRect),
                with: .color(.white.opacity(0.62 * (0.35 + 0.65 * lamp)))
            )

            func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                       width: radius * 2, height: radius * 2))
            }
            func glow(_ center: CGPoint, _ radius: CGFloat, _ color: Color) {
                ctx.fill(circle(center, radius), with: .radialGradient(
                    Gradient(colors: [color, color.opacity(0)]), center: center, startRadius: 0, endRadius: radius
                ))
            }
            if lamp < 1 {
                let ice = Color(red: 0.42, green: 0.77, blue: 1)
                func tail(_ fraction: CGFloat, _ width: CGFloat, _ color: Color) {
                    let segment = track.trimmedPath(from: max(0, trace - fraction), to: trace)
                    ctx.stroke(segment, with: .color(color.opacity(1 - drop)),
                               style: StrokeStyle(lineWidth: width, lineCap: .round))
                }
                tail(0.19, 26, ice.opacity(0.64))
                tail(0.10, 11, .white.opacity(0.72))
                tail(0.04, 4, .white)
                let tip = traced.currentPoint ?? CGPoint(x: 377, y: 65.5)
                let point = CGPoint(x: tip.x + 6 * sin(.pi * drop), y: tip.y + (lampCenter.y - tip.y) * drop)
                let light = drop > 0.55 ? Color(red: 1, green: 0.54, blue: 0.28) : ice
                ctx.opacity *= 1 - lamp
                glow(point, 82, light.opacity(0.66))
                glow(point, 36, light)
                ctx.stroke(circle(point, 15 - 5 * drop), with: .color(.white), lineWidth: 2.5)
                ctx.fill(circle(point, 5), with: .color(.white))
                ctx.opacity = 1
            }
            if lamp > 0 && ring < 1 {
                let strength = lamp * (1 - ring)
                let red = Tokens.light.signal
                glow(lampCenter, 134, red.opacity(0.44 * strength))
                glow(lampCenter, 35, Color.orange.opacity(0.62 * strength))
                ctx.stroke(circle(lampCenter, 23 + 105 * sqrt(ring)), with: .color(red.opacity(0.8 * strength)), lineWidth: 2.8)
                ctx.fill(circle(lampCenter, 7), with: .color(.white.opacity(0.78 * strength)))
            }
        }
    }
}
