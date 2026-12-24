import SwiftUI

/// Screen-space vector cursor overlay that keeps a constant physical size across 1.0x–5.0x pinch zoom
/// and anchors its true hotspot directly onto the projected remote pointer coordinate.
struct MacCursorOverlayView: View {
    let hotspot: CGPoint
    let cursorKind: String
    let accentColor: Color

    var body: some View {
        let geometry = RemoteCursorGeometry(shape: RemoteCursorShape.resolve(cursorKind))
        Canvas { context, _ in
            let origin = geometry.hotspotInCanvas
            switch geometry.shape {
            case .arrow:
                let s: CGFloat = 18
                var path = Path()
                path.move(to: origin)
                path.addLine(to: CGPoint(x: origin.x, y: origin.y + s))
                path.addLine(to: CGPoint(x: origin.x + s * 0.32, y: origin.y + s * 0.72))
                path.addLine(to: CGPoint(x: origin.x + s * 0.56, y: origin.y + s * 1.08))
                path.addLine(to: CGPoint(x: origin.x + s * 0.74, y: origin.y + s * 0.96))
                path.addLine(to: CGPoint(x: origin.x + s * 0.50, y: origin.y + s * 0.62))
                path.addLine(to: CGPoint(x: origin.x + s * 0.85, y: origin.y + s * 0.58))
                path.closeSubpath()
                context.fill(path, with: .color(.black))
                context.stroke(
                    path,
                    with: .color(.white),
                    style: StrokeStyle(lineWidth: 1.8, lineJoin: .round)
                )

            case .ibeam:
                let halfH: CGFloat = 9
                let serif: CGFloat = 4
                var path = Path()
                path.move(to: CGPoint(x: origin.x, y: origin.y - halfH))
                path.addLine(to: CGPoint(x: origin.x, y: origin.y + halfH))
                path.move(to: CGPoint(x: origin.x - serif, y: origin.y - halfH))
                path.addLine(to: CGPoint(x: origin.x + serif, y: origin.y - halfH))
                path.move(to: CGPoint(x: origin.x - serif, y: origin.y + halfH))
                path.addLine(to: CGPoint(x: origin.x + serif, y: origin.y + halfH))
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
                context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

            case .pointingHand:
                let haloRect = CGRect(x: origin.x - 10, y: origin.y - 10, width: 20, height: 20)
                let ringRect = CGRect(x: origin.x - 6, y: origin.y - 6, width: 12, height: 12)
                let coreRect = CGRect(x: origin.x - 3.5, y: origin.y - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: haloRect), with: .color(.white.opacity(0.32)))
                context.fill(Path(ellipseIn: ringRect), with: .color(.white))
                context.fill(Path(ellipseIn: coreRect), with: .color(accentColor))

            case .crosshair:
                let half: CGFloat = 8
                var path = Path()
                path.move(to: CGPoint(x: origin.x - half, y: origin.y))
                path.addLine(to: CGPoint(x: origin.x + half, y: origin.y))
                path.move(to: CGPoint(x: origin.x, y: origin.y - half))
                path.addLine(to: CGPoint(x: origin.x, y: origin.y + half))
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 4.0, lineCap: .round))
                context.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

            case .resizeLR:
                let half: CGFloat = 8.5
                let tip: CGFloat = 3.5
                var path = Path()
                path.move(to: CGPoint(x: origin.x - half, y: origin.y))
                path.addLine(to: CGPoint(x: origin.x + half, y: origin.y))
                path.move(to: CGPoint(x: origin.x - half + tip, y: origin.y - tip))
                path.addLine(to: CGPoint(x: origin.x - half, y: origin.y))
                path.addLine(to: CGPoint(x: origin.x - half + tip, y: origin.y + tip))
                path.move(to: CGPoint(x: origin.x + half - tip, y: origin.y - tip))
                path.addLine(to: CGPoint(x: origin.x + half, y: origin.y))
                path.addLine(to: CGPoint(x: origin.x + half - tip, y: origin.y + tip))
                context.stroke(
                    path,
                    with: .color(.white),
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                )
                context.stroke(
                    path,
                    with: .color(.black),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )

            case .resizeUD:
                let half: CGFloat = 8.5
                let tip: CGFloat = 3.5
                var path = Path()
                path.move(to: CGPoint(x: origin.x, y: origin.y - half))
                path.addLine(to: CGPoint(x: origin.x, y: origin.y + half))
                path.move(to: CGPoint(x: origin.x - tip, y: origin.y - half + tip))
                path.addLine(to: CGPoint(x: origin.x, y: origin.y - half))
                path.addLine(to: CGPoint(x: origin.x + tip, y: origin.y - half + tip))
                path.move(to: CGPoint(x: origin.x - tip, y: origin.y + half - tip))
                path.addLine(to: CGPoint(x: origin.x, y: origin.y + half))
                path.addLine(to: CGPoint(x: origin.x + tip, y: origin.y + half - tip))
                context.stroke(
                    path,
                    with: .color(.white),
                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                )
                context.stroke(
                    path,
                    with: .color(.black),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .frame(width: geometry.canvasSize.width, height: geometry.canvasSize.height)
        .position(geometry.centerPosition(for: hotspot))
        .allowsHitTesting(false)
    }
}

/// Isolated cursor layer so 60–120Hz trackpad cursor moves only re-render the cursor,
/// never invalidating `RemoteWorkspaceView.body`.
struct RemoteCursorOverlayLayer: View {
    let viewModel: MobileSessionViewModel
    let transform: RemoteViewportProjection
    let accentColor: Color

    var body: some View {
        MacCursorOverlayView(
            hotspot: transform.screenPoint(normalized: viewModel.cursorPos),
            cursorKind: viewModel.cursorKind,
            accentColor: accentColor
        )
    }
}
