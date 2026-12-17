import SwiftUI

/// Shared by the desktop and phone launch overlays.
/// Animates the "Tally Window" (哨灯视窗) brand mark: chassis settle, workbench split grooves, and signal-red tally lamp ignition.
struct LaunchCameraScene: View {
    let progress: CGFloat
    let tagline: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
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
struct LaunchCamera: View, Animatable {
    nonisolated var progress: CGFloat
    var compact = false
    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private func phase(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let t = min(1, max(0, (progress - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }

    var body: some View {
        let bodyReveal = phase(0.0, 0.36)
        let grooveSweep = phase(0.22, 0.62)
        let lamp = phase(0.55, 1.0)
        Canvas { ctx, size in
            let side = min(size.width, size.height)
            let scaleFactor = (side / 512.0) * (0.93 + 0.07 * bodyReveal)
            let offsetX = (size.width - 512.0 * scaleFactor) / 2.0
            let offsetY = (size.height - 512.0 * scaleFactor) / 2.0

            ctx.opacity = Double(0.15 + 0.85 * bodyReveal)
            ctx.translateBy(x: offsetX, y: offsetY)
            ctx.scaleBy(x: scaleFactor, y: scaleFactor)

            let canvasRect = CGRect(x: 0, y: 0, width: 512, height: 512)
            let outerShape = Path(roundedRect: canvasRect, cornerRadius: 114, style: .continuous)

            // 1. Deep anodized midnight-slate chassis
            let bodyGradient = Gradient(colors: [
                Color(red: 0.175, green: 0.220, blue: 0.285),
                Color(red: 0.095, green: 0.125, blue: 0.175),
                Color(red: 0.055, green: 0.075, blue: 0.110),
            ])
            ctx.fill(
                outerShape,
                with: .linearGradient(bodyGradient, startPoint: CGPoint(x: 256, y: 0), endPoint: CGPoint(x: 256, y: 512))
            )
            ctx.fill(
                outerShape,
                with: .radialGradient(
                    Gradient(colors: [.white.opacity(0.08), .clear]),
                    center: CGPoint(x: 190, y: 90),
                    startRadius: 20,
                    endRadius: 340
                )
            )
            let rimPath = Path(roundedRect: canvasRect.insetBy(dx: 2, dy: 2), cornerRadius: 112, style: .continuous)
            ctx.stroke(
                rimPath,
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.24), .white.opacity(0.04), .black.opacity(0.45)]),
                    startPoint: CGPoint(x: 256, y: 0),
                    endPoint: CGPoint(x: 256, y: 512)
                ),
                lineWidth: 3.5
            )

            // 2. Machined brushed-silver inner bezel
            let bezelInset: CGFloat = compact ? 48 : 54
            let bezelRadius: CGFloat = compact ? 72 : 70
            let bezelRect = canvasRect.insetBy(dx: bezelInset, dy: bezelInset)
            let bezelOuterPath = Path(roundedRect: bezelRect, cornerRadius: bezelRadius, style: .continuous)

            ctx.stroke(
                Path(roundedRect: bezelRect.insetBy(dx: -2, dy: -2), cornerRadius: bezelRadius + 2, style: .continuous),
                with: .color(.black.opacity(0.68)),
                lineWidth: compact ? 5 : 4
            )
            let silverGradient = Gradient(stops: [
                .init(color: Color(red: 0.96, green: 0.97, blue: 0.99), location: 0.00),
                .init(color: Color(red: 0.82, green: 0.85, blue: 0.89), location: 0.24),
                .init(color: Color(red: 0.62, green: 0.66, blue: 0.72), location: 0.52),
                .init(color: Color(red: 0.88, green: 0.91, blue: 0.94), location: 0.80),
                .init(color: Color(red: 0.69, green: 0.73, blue: 0.79), location: 1.00),
            ])
            ctx.fill(
                bezelOuterPath,
                with: .linearGradient(
                    silverGradient,
                    startPoint: CGPoint(x: bezelRect.minX, y: bezelRect.minY),
                    endPoint: CGPoint(x: bezelRect.maxX, y: bezelRect.maxY)
                )
            )
            ctx.stroke(
                Path(roundedRect: bezelRect.insetBy(dx: 1.5, dy: 1.5), cornerRadius: bezelRadius - 1.5, style: .continuous),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.85), .white.opacity(0.10), .black.opacity(0.32)]),
                    startPoint: CGPoint(x: 256, y: bezelRect.minY),
                    endPoint: CGPoint(x: 256, y: bezelRect.maxY)
                ),
                lineWidth: compact ? 3 : 2.5
            )

            // 3. Recessed workbench window interior
            let bezelThickness: CGFloat = compact ? 28 : 23
            let innerRect = bezelRect.insetBy(dx: bezelThickness, dy: bezelThickness)
            let innerRadius = max(24, bezelRadius - bezelThickness)
            let innerPath = Path(roundedRect: innerRect, cornerRadius: innerRadius, style: .continuous)

            let windowGradient = Gradient(colors: [
                Color(red: 0.145, green: 0.180, blue: 0.235),
                Color(red: 0.105, green: 0.132, blue: 0.176),
                Color(red: 0.082, green: 0.106, blue: 0.145),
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

            let topBarY = innerRect.minY + (compact ? innerRect.height * 0.34 : innerRect.height * 0.285)
            let sidebarX = innerRect.minX + (compact ? innerRect.width * 0.30 : innerRect.width * 0.255)

            innerCtx.fill(
                Path(CGRect(x: innerRect.minX, y: innerRect.minY, width: innerRect.width, height: topBarY - innerRect.minY)),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.045 * grooveSweep), .clear]),
                    startPoint: CGPoint(x: 256, y: innerRect.minY),
                    endPoint: CGPoint(x: 256, y: topBarY)
                )
            )

            // Animated horizontal header groove & vertical sidebar groove
            let grooveW: CGFloat = compact ? 7.0 : 4.0
            let hiW: CGFloat = compact ? 2.5 : 1.5
            let hWidth = innerRect.width * grooveSweep
            let vHeight = (innerRect.maxY - topBarY) * grooveSweep
            if hWidth > 0.5 {
                innerCtx.fill(
                    Path(CGRect(x: innerRect.minX, y: topBarY - grooveW / 2, width: hWidth, height: grooveW)),
                    with: .color(Color(red: 0.03, green: 0.045, blue: 0.07))
                )
                innerCtx.fill(
                    Path(CGRect(x: innerRect.minX, y: topBarY + grooveW / 2, width: hWidth, height: hiW)),
                    with: .color(.white.opacity(compact ? 0.16 : 0.11))
                )
            }
            if vHeight > 0.5 {
                innerCtx.fill(
                    Path(CGRect(x: sidebarX - grooveW / 2, y: topBarY, width: grooveW, height: vHeight)),
                    with: .color(Color(red: 0.03, green: 0.045, blue: 0.07))
                )
                innerCtx.fill(
                    Path(CGRect(x: sidebarX + grooveW / 2, y: topBarY + hiW, width: hiW, height: vHeight)),
                    with: .color(.white.opacity(compact ? 0.14 : 0.09))
                )
            }

            innerCtx.stroke(innerPath, with: .color(.black.opacity(0.75)), lineWidth: compact ? 6 : 5)

            // 4. Signal-Red Tally Lamp ignition
            let lampCenter = CGPoint(
                x: innerRect.maxX - (compact ? 64 : 58),
                y: (innerRect.minY + topBarY) / 2
            )

            let spillRadius: CGFloat = (compact ? 105 : 88) * (0.65 + 0.35 * lamp)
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
                            BrushedReelTokens.light.signal.opacity((compact ? 0.58 : 0.48) * lamp),
                            BrushedReelTokens.light.signal.opacity(0.16 * lamp),
                            .clear,
                        ]),
                        center: lampCenter,
                        startRadius: 6,
                        endRadius: spillRadius
                    )
                )
            }

            let ringRadius: CGFloat = compact ? 37 : 26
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

            let ledRadius: CGFloat = compact ? 29.5 : 20.5
            let ledRect = CGRect(
                x: lampCenter.x - ledRadius,
                y: lampCenter.y - ledRadius,
                width: ledRadius * 2,
                height: ledRadius * 2
            )
            // Unlit glass base
            ctx.fill(
                Path(ellipseIn: ledRect),
                with: .color(Color(red: 0.24, green: 0.07, blue: 0.08))
            )
            // Lit crimson LED dome
            var litCtx = ctx
            litCtx.opacity = Double(0.18 + 0.82 * lamp)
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
                with: .color(.white.opacity((compact ? 0.52 : 0.62) * (0.35 + 0.65 * lamp)))
            )
        }
    }
}
