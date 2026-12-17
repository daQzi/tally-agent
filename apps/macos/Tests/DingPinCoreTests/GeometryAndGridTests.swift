import CoreGraphics
import DingPinCore
import Testing

@Suite("Geometry, Coordinate Transforms & 12px Magnetic Grid")
struct GeometryAndGridTests {
    @Test("NormalizedRect clamps bounds cleanly and round-trips to points")
    func normalizedRectClampAndRoundtrip() {
        let unClamped = NormalizedRect(x: 0.9, y: -0.2, width: 0.4, height: 0.5)
        let clamped = unClamped.clamped()
        #expect(clamped.x >= 0.0 && clamped.x + clamped.width <= 1.0001)
        #expect(clamped.y >= 0.0 && clamped.y + clamped.height <= 1.0001)

        let size = CGSize(width: 1000, height: 500)
        let rect = NormalizedRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4).toPointsRect(inSize: size)
        #expect(abs(rect.origin.x - 100) < 0.01)
        #expect(abs(rect.origin.y - 100) < 0.01)
        #expect(abs(rect.width - 500) < 0.01)
        #expect(abs(rect.height - 200) < 0.01)

        let roundTrip = NormalizedRect.from(pointsRect: rect, inSize: size)
        #expect(abs(roundTrip.x - 0.1) < 0.001)
        #expect(abs(roundTrip.y - 0.2) < 0.001)
    }

    @Test("AppKit <-> CG top-left coordinates flip vertically and crop windows accurately")
    func coordinateFlipAndWindowCrop() {
        let screenHeight: CGFloat = 1080
        let cgWindow = CGRect(x: 200, y: 100, width: 800, height: 600)
        let appKitWindow = CoordinateTransform.cgTopLeftRectToAppKit(cgWindow, primaryScreenHeight: screenHeight)
        #expect(appKitWindow.origin.y == 380)

        let backToCG = CoordinateTransform.appKitRectToCGTopLeft(appKitWindow, primaryScreenHeight: screenHeight)
        #expect(backToCG == cgWindow)

        let cropSelection = CGRect(x: 400, y: 250, width: 400, height: 300)
        let norm = CoordinateTransform.normalizedWindowCrop(selectionCG: cropSelection, windowFrameCG: cgWindow)
        #expect(norm != nil)
        if let norm {
            #expect(abs(norm.x - 0.25) < 0.001)
            #expect(abs(norm.y - 0.25) < 0.001)
            #expect(abs(norm.width - 0.5) < 0.001)
            #expect(abs(norm.height - 0.5) < 0.001)
        }

        // Tiny overlap < 16pt should reject cleanly
        let tinyMiss = CoordinateTransform.normalizedWindowCrop(
            selectionCG: CGRect(x: 190, y: 100, width: 18, height: 18),
            windowFrameCG: cgWindow
        )
        #expect(tinyMiss == nil)

        // Retina scaling produces clean even dimensions capped at 3840
        let pixels = CoordinateTransform.pixelDimensions(for: CGRect(x: 0, y: 0, width: 2501, height: 1501), scaleFactor: 2.0)
        #expect(pixels.width == 3840)
        #expect(pixels.width % 2 == 0)
        #expect(pixels.height % 2 == 0)
    }

    @Test("12px magnetic snap aligns to screen edges and sibling pins with 12pt gap")
    func gridSnapAndArrange() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let sibling = CGRect(x: 800, y: 650, width: 344, height: 234)
        // Candidate near 12pt gap below sibling (650 - 12 - 200 = 438) and flush x (800)
        let candidate = CGRect(x: 806, y: 444, width: 344, height: 200)
        let snappedToSibling = GridDockManager.snapFrame(candidate, visibleScreenFrame: visible, siblingFrames: [sibling])
        #expect(snappedToSibling.origin.x == 800)
        #expect(snappedToSibling.origin.y == 438)

        // Screen right margin (1440 - 12 - 344 = 1084) snap
        let edgeCandidate = CGRect(x: 1090, y: 20, width: 344, height: 200)
        let snappedToMargin = GridDockManager.snapFrame(edgeCandidate, visibleScreenFrame: visible, siblingFrames: [])
        #expect(snappedToMargin.origin.x == 1084)
        #expect(snappedToMargin.origin.y == 12)

        let inputs = [
            CGRect(x: 10, y: 10, width: 320, height: 200),
            CGRect(x: 50, y: 50, width: 320, height: 200),
            CGRect(x: 90, y: 90, width: 320, height: 200)
        ]
        let arranged = GridDockManager.arrangeGrid(frames: inputs, in: visible, gap: 12, margin: 16)
        #expect(arranged.count == 3)
        for i in 0..<arranged.count {
            #expect(visible.contains(arranged[i]))
            for j in (i + 1)..<arranged.count {
                #expect(!arranged[i].intersects(arranged[j]))
            }
        }
    }

    @Test("AspectRatioResizer locks inner viewport aspect ratio and clamps 1.8x hover zoom")
    func aspectRatioAndHoverZoom() {
        let current = CGRect(x: 100, y: 100, width: 336, height: 216) // inner 320x200 => 1.6 ratio
        let resized = AspectRatioResizer.resizeKeepingAspect(
            currentFrame: current,
            proposedSize: CGSize(width: 656, height: 500),
            aspectRatio: 1.6,
            chromePadding: 16
        )
        let innerW = resized.width - 16
        let innerH = resized.height - 16
        #expect(abs((innerW / innerH) - 1.6) < 0.01)

        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cornerPin = CGRect(x: 1180, y: 740, width: 250, height: 150)
        let zoomed = AspectRatioResizer.hoverZoomFrame(restingFrame: cornerPin, zoomFactor: 1.8, visibleScreenFrame: screen)
        #expect(zoomed.width > cornerPin.width)
        #expect(screen.contains(zoomed))

        let tallPin = CGRect(x: 200, y: 120, width: 800, height: 550)
        let zoomedWithChrome = AspectRatioResizer.hoverZoomFrame(
            restingFrame: tallPin,
            zoomFactor: 1.8,
            visibleScreenFrame: screen,
            margin: 8,
            topMargin: 48,
            bottomMargin: 64
        )
        #expect(screen.maxY - zoomedWithChrome.maxY >= 47.9)
        #expect(zoomedWithChrome.minY - screen.minY >= 63.9)
    }

    @Test("compactInitialPinSize & nextRightAlignedSlot align compact pins along right edge without overlap")
    func compactRightAlignedSlotPlacement() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let compactSize = GridDockManager.compactInitialPinSize(aspectRatio: 16.0 / 9.0, visibleScreenFrame: screen)
        #expect(compactSize.width >= 180 && compactSize.width <= 240)
        #expect(compactSize.height >= 120 && compactSize.height <= 280)

        let slot1 = GridDockManager.nextRightAlignedSlot(size: compactSize, existingFrames: [], in: screen)
        #expect(abs(slot1.maxX - (screen.maxX - 16)) < 0.5)
        #expect(abs(slot1.maxY - (screen.maxY - 16)) < 0.5)

        let slot2 = GridDockManager.nextRightAlignedSlot(size: compactSize, existingFrames: [slot1], in: screen)
        #expect(abs(slot2.minX - slot1.minX) < 0.5)
        #expect(slot2.maxY <= slot1.minY - 11.5)
        #expect(!slot2.intersects(slot1))

        let slot3 = GridDockManager.nextRightAlignedSlot(size: compactSize, existingFrames: [slot1, slot2], in: screen)
        #expect(!slot3.intersects(slot1) && !slot3.intersects(slot2))
        #expect(screen.contains(slot3))

        // Column wrap test on compact screen height: fills column 1 and wraps cleanly left to column 2
        let shortScreen = CGRect(x: 0, y: 0, width: 1200, height: 420)
        let tallCompact = CGSize(width: 220, height: 180)
        let col1a = GridDockManager.nextRightAlignedSlot(size: tallCompact, existingFrames: [], in: shortScreen)
        let col1b = GridDockManager.nextRightAlignedSlot(size: tallCompact, existingFrames: [col1a], in: shortScreen)
        let col2a = GridDockManager.nextRightAlignedSlot(size: tallCompact, existingFrames: [col1a, col1b], in: shortScreen)
        #expect(col2a.maxX <= min(col1a.minX, col1b.minX) - 11.5)
        #expect(!col2a.intersects(col1a) && !col2a.intersects(col1b))
        #expect(shortScreen.contains(col2a))
    }
}
