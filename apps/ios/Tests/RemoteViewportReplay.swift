import CoreGraphics
import Foundation

enum RemoteViewportReplay {
    static func run() {
        let landscape = CGSize(width: 1920, height: 1080)
        let portraitCanvas = CGSize(width: 390, height: 700)
        let fit = RemoteViewportProjection(container: portraitCanvas, video: landscape, fill: false)
        assert(fit.fittedSize.width == 390)
        assert(fit.normalizedPoint(CGPoint(x: 195, y: 0)) == CGPoint(x: 0.5, y: 0))
        assert(!fit.containsVideo(CGPoint(x: 195, y: 0)))
        assert(fit.containsVideo(CGPoint(x: 195, y: 350)))
        assert(fit.cursorPanDelta(CGPoint(x: 0.5, y: 0.5)) == .zero)

        let fill = RemoteViewportProjection(container: portraitCanvas, video: landscape, fill: true)
        assert(fill.normalizedPoint(CGPoint(x: 0, y: 350)).x > 0)
        assert(fill.normalizedPoint(CGPoint(x: 390, y: 350)).x < 1)

        let rotated = RemoteViewportProjection(
            container: CGSize(width: 690, height: 370), video: landscape, fill: true,
            scale: 1.4, offset: CGSize(width: 31, height: -67)
        )
        let point = CGPoint(x: 0.72, y: 0.61)
        let roundTrip = rotated.normalizedPoint(rotated.screenPoint(normalized: point))
        assert(abs(point.x - roundTrip.x) < 0.0001 && abs(point.y - roundTrip.y) < 0.0001)
        assert(rotated.containsVideo(rotated.screenPoint(normalized: point)))
        assert(rotated.cursorPanDelta(CGPoint(x: 1, y: 0.5)).width < 0)

        let insetCanvas = CGRect(x: 28, y: 44, width: 355, height: 625)
        assert(RemoteViewportProjection.keyboardOverlap(
            frame: CGRect(x: 0, y: 480, width: 390, height: 300), canvas: insetCanvas
        ) == 189)
        assert(RemoteViewportProjection.keyboardOverlap(
            frame: CGRect(x: 200, y: 360, width: 150, height: 150), canvas: insetCanvas
        ) == 0)
        let keyboard = CGRect(x: 200, y: 360, width: 150, height: 150)
        assert(RemoteViewportProjection.floatingKeyboardLift(frame: keyboard, canvas: insetCanvas,
                                                             focus: CGPoint(x: 210, y: 400)) == -104)
        assert(RemoteViewportProjection.floatingKeyboardLift(frame: keyboard, canvas: insetCanvas,
                                                             focus: CGPoint(x: 100, y: 400)) == 0)
        func decide(_ fingers: Int, span: CGFloat = 0, held: TimeInterval = 0,
                    trackpad: Bool = true, valid: Bool = true, control: Bool = true) -> WorkspaceTouchIntent {
            .decide(fingers: fingers, travel: 20, spanChange: span, held: held, trackpad: trackpad,
                    panSingle: false, zoomed: true, canControl: control, validStart: valid, doubleTap: false)
        }
        assert(decide(1, trackpad: false) == .scroll)
        assert(decide(1, trackpad: true) == .pointer)
        assert(decide(2, span: 4) == .scroll)
        assert(decide(2, span: 40) == .pinch)
        assert(decide(2, span: 40, valid: false) == .pinch)
        assert(decide(3) == .pan)
        assert(decide(2, trackpad: false) == .pan)
        assert(decide(1, held: 0.43) == .drag)
        assert(decide(1, held: 0.43, valid: false) == .ignored)
        assert(decide(1, held: 0.43, control: false) == .pan)
        assert(WorkspaceTouchIntent.decide(
            fingers: 2, travel: 20, spanChange: 40, held: 0, trackpad: false,
            panSingle: false, zoomed: true, canControl: true, validStart: true,
            doubleTap: false, zoomLocked: true
        ) == .scroll)
        assert(WorkspaceTouchIntent.decide(
            fingers: 2, travel: 4, spanChange: 40, held: 0, trackpad: true,
            panSingle: false, zoomed: true, canControl: true, validStart: true,
            doubleTap: false, zoomLocked: true
        ) == .pending)
        let smartPortrait = RemoteViewportProjection.fullDesktopSmartZoom(
            container: CGSize(width: 390, height: 844),
            video: CGSize(width: 1920, height: 1080)
        )
        assert(smartPortrait >= 1.6 && smartPortrait <= 2.4)
        let smartLandscape = RemoteViewportProjection.fullDesktopSmartZoom(
            container: CGSize(width: 844, height: 390),
            video: CGSize(width: 1920, height: 1080)
        )
        assert(smartLandscape == 1.0)

        assert(RemoteCursorShape.resolve("arrow") == .arrow)
        assert(RemoteCursorShape.resolve("ibeam") == .ibeam)
        assert(RemoteCursorShape.resolve("text") == .ibeam)
        assert(RemoteCursorShape.resolve("pointing_hand") == .pointingHand)
        assert(RemoteCursorShape.resolve("crosshair") == .crosshair)
        assert(RemoteCursorShape.resolve("resize_lr") == .resizeLR)
        assert(RemoteCursorShape.resolve("resize_up") == .resizeUD)
        assert(RemoteCursorShape.resolve("custom_unknown") == .arrow)

        let arrowGeo = RemoteCursorGeometry(shape: .arrow)
        for zoom in [CGFloat(1.0), 2.5, 5.0] {
            let zoomed = RemoteViewportProjection(
                container: portraitCanvas,
                video: landscape,
                fill: false,
                scale: zoom,
                offset: CGSize(width: 18, height: -24)
            )
            let hotspot = zoomed.screenPoint(normalized: CGPoint(x: 0.35, y: 0.62))
            let center = arrowGeo.centerPosition(for: hotspot)
            let frameOrigin = CGPoint(
                x: center.x - arrowGeo.canvasSize.width * 0.5,
                y: center.y - arrowGeo.canvasSize.height * 0.5
            )
            let mappedTip = CGPoint(
                x: frameOrigin.x + arrowGeo.hotspotInCanvas.x,
                y: frameOrigin.y + arrowGeo.hotspotInCanvas.y
            )
            assert(abs(mappedTip.x - hotspot.x) < 0.0001 && abs(mappedTip.y - hotspot.y) < 0.0001)
            assert(arrowGeo.canvasSize == CGSize(width: 24, height: 24))
        }
        for shape in [RemoteCursorShape.ibeam, .pointingHand, .crosshair, .resizeLR, .resizeUD] {
            let geo = RemoteCursorGeometry(shape: shape)
            let pt = CGPoint(x: 123, y: 456)
            assert(geo.centerPosition(for: pt) == pt)
        }
        print("Remote viewport: gestures, hit testing, rotation, cursor and keyboard checks passed")
    }
}
