import CoreGraphics
import Foundation

/// Resolves half-screen opposite-edge auto-docking for side custom action rails,
/// side-wing settings panels, and macOS Sequoia-style window snap presets.
public enum SideRailGeometryResolver {
    public struct SideRailResolution: Sendable, Equatable {
        public let side: ResolvedEdgeSide
        public let style: SideRailAttachmentStyle

        public init(side: ResolvedEdgeSide, style: SideRailAttachmentStyle) {
            self.side = side
            self.style = style
        }
    }

    public struct SideWingResolution: Sendable, Equatable {
        public let originX: CGFloat
        public let side: ResolvedEdgeSide

        public init(originX: CGFloat, side: ResolvedEdgeSide) {
            self.originX = originX
            self.side = side
        }
    }

    /// Resolves which horizontal side of `pinFrame` the custom rail should dock to,
    /// and whether it should attach outside or fold inside if screen space is tight.
    /// In `.autoOpposite` mode:
    /// - Pin in right half of screen (`pin.midX >= screen.midX`) docks on pin's `.left` edge.
    /// - Pin in left half of screen (`pin.midX < screen.midX`) docks on pin's `.right` edge.
    public static func resolveSide(
        pinFrame: CGRect,
        visibleScreenFrame: CGRect,
        mode: SideRailDockMode,
        preferredStyle: SideRailAttachmentStyle,
        previousSide: ResolvedEdgeSide?,
        hysteresis: CGFloat = 24.0,
        requiredOutsideWidth: CGFloat = 172.0
    ) -> SideRailResolution {
        let baseSide: ResolvedEdgeSide = switch mode {
        case .fixedLeft:
            .left
        case .fixedRight:
            .right
        case .autoOpposite:
            resolveOppositeSideForScreenHalf(
                pinFrame: pinFrame,
                visibleScreenFrame: visibleScreenFrame,
                previousSide: previousSide,
                hysteresis: hysteresis
            )
        }

        if preferredStyle == .inside {
            return SideRailResolution(side: baseSide, style: .inside)
        }

        let margin: CGFloat = 8.0
        let leftSpace = pinFrame.minX - (visibleScreenFrame.minX + margin)
        let rightSpace = (visibleScreenFrame.maxX - margin) - pinFrame.maxX
        let fitsLeft = leftSpace >= requiredOutsideWidth
        let fitsRight = rightSpace >= requiredOutsideWidth

        switch baseSide {
        case .left:
            if fitsLeft {
                return SideRailResolution(side: .left, style: .outside)
            }
            if mode == .autoOpposite && fitsRight {
                return SideRailResolution(side: .right, style: .outside)
            }
            return SideRailResolution(side: .left, style: .inside)

        case .right:
            if fitsRight {
                return SideRailResolution(side: .right, style: .outside)
            }
            if mode == .autoOpposite && fitsLeft {
                return SideRailResolution(side: .left, style: .outside)
            }
            return SideRailResolution(side: .right, style: .inside)
        }
    }

    /// Resolves X origin & side for the external `⚙️` Side Wing Settings panel using the same
    /// half-screen opposite-edge rule so Settings always opens toward screen center when possible.
    public static func resolveSideWingOriginX(
        pinFrame: CGRect,
        wingWidth: CGFloat,
        sideGap: CGFloat = 10.0,
        visibleScreenFrame: CGRect,
        previousSide: ResolvedEdgeSide?,
        hysteresis: CGFloat = 24.0
    ) -> SideWingResolution {
        let preferredSide = resolveOppositeSideForScreenHalf(
            pinFrame: pinFrame,
            visibleScreenFrame: visibleScreenFrame,
            previousSide: previousSide,
            hysteresis: hysteresis
        )

        let leftCandidateX = pinFrame.minX - sideGap - wingWidth
        let rightCandidateX = pinFrame.maxX + sideGap
        let fitsLeft = leftCandidateX >= visibleScreenFrame.minX + 8
        let fitsRight = rightCandidateX + wingWidth <= visibleScreenFrame.maxX - 8

        let chosenSide: ResolvedEdgeSide
        let rawX: CGFloat
        switch preferredSide {
        case .left:
            if fitsLeft {
                chosenSide = .left
                rawX = leftCandidateX
            } else if fitsRight {
                chosenSide = .right
                rawX = rightCandidateX
            } else {
                let spaceLeft = pinFrame.minX - visibleScreenFrame.minX
                let spaceRight = visibleScreenFrame.maxX - pinFrame.maxX
                chosenSide = spaceLeft >= spaceRight ? .left : .right
                rawX = chosenSide == .left ? leftCandidateX : rightCandidateX
            }
        case .right:
            if fitsRight {
                chosenSide = .right
                rawX = rightCandidateX
            } else if fitsLeft {
                chosenSide = .left
                rawX = leftCandidateX
            } else {
                let spaceRight = visibleScreenFrame.maxX - pinFrame.maxX
                let spaceLeft = pinFrame.minX - visibleScreenFrame.minX
                chosenSide = spaceRight >= spaceLeft ? .right : .left
                rawX = chosenSide == .right ? rightCandidateX : leftCandidateX
            }
        }

        let clampedX = max(visibleScreenFrame.minX + 8, min(visibleScreenFrame.maxX - wingWidth - 8, rawX))
        return SideWingResolution(originX: clampedX.rounded(), side: chosenSide)
    }

    /// Computes target aspect-ratio-preserving panel frame for Sequoia-inspired `🟢` zoom & snap presets.
    public static func resolveSnapFrame(
        preset: WindowSnapPreset,
        currentFrame: CGRect,
        restingFrame: CGRect?,
        aspectRatio: CGFloat,
        visibleScreenFrame: CGRect
    ) -> CGRect {
        let baseFrame = restingFrame ?? currentFrame
        if preset == .restoreOriginal {
            return GridDockManager.clampFrame(baseFrame, inside: visibleScreenFrame)
        }
        if preset == .largeZoom {
            return AspectRatioResizer.hoverZoomFrame(
                restingFrame: baseFrame,
                zoomFactor: 1.8,
                visibleScreenFrame: visibleScreenFrame,
                margin: 8.0,
                topMargin: 48.0,
                bottomMargin: 64.0
            )
        }

        let safeRatio = max(0.25, min(4.0, aspectRatio))
        let safeArea = CGRect(
            x: visibleScreenFrame.minX + 12.0,
            y: visibleScreenFrame.minY + 62.0,
            width: max(220.0, visibleScreenFrame.width - 24.0),
            height: max(160.0, visibleScreenFrame.height - 110.0)
        )

        func fitAspect(maxW: CGFloat, maxH: CGFloat) -> CGSize {
            var w = max(180.0, maxW)
            var h = max(120.0, (w / safeRatio).rounded())
            if h > maxH && maxH > 120.0 {
                h = maxH.rounded()
                w = max(180.0, (h * safeRatio).rounded())
            }
            if w > safeArea.width {
                w = safeArea.width.rounded()
                h = max(120.0, (w / safeRatio).rounded())
            }
            if h > safeArea.height {
                h = safeArea.height.rounded()
                w = max(180.0, (h * safeRatio).rounded())
            }
            return CGSize(width: w, height: h)
        }

        let target: CGRect
        switch preset {
        case .leftHalf:
            let size = fitAspect(maxW: safeArea.width * 0.48, maxH: safeArea.height)
            let y = (safeArea.midY - size.height * 0.5).rounded()
            target = CGRect(x: safeArea.minX, y: y, width: size.width, height: size.height)

        case .rightHalf:
            let size = fitAspect(maxW: safeArea.width * 0.48, maxH: safeArea.height)
            let y = (safeArea.midY - size.height * 0.5).rounded()
            target = CGRect(x: safeArea.maxX - size.width, y: y, width: size.width, height: size.height)

        case .topHalf:
            let size = fitAspect(maxW: safeArea.width * 0.72, maxH: safeArea.height * 0.48)
            let x = (safeArea.midX - size.width * 0.5).rounded()
            target = CGRect(x: x, y: safeArea.maxY - size.height, width: size.width, height: size.height)

        case .bottomHalf:
            let size = fitAspect(maxW: safeArea.width * 0.72, maxH: safeArea.height * 0.48)
            let x = (safeArea.midX - size.width * 0.5).rounded()
            target = CGRect(x: x, y: safeArea.minY, width: size.width, height: size.height)

        case .compactSmall:
            let size = fitAspect(maxW: 300.0, maxH: safeArea.height * 0.65)
            target = CGRect(
                x: (currentFrame.midX - size.width * 0.5).rounded(),
                y: (currentFrame.midY - size.height * 0.5).rounded(),
                width: size.width,
                height: size.height
            )

        case .standardMedium:
            let size = fitAspect(maxW: 440.0, maxH: safeArea.height * 0.80)
            target = CGRect(
                x: (currentFrame.midX - size.width * 0.5).rounded(),
                y: (currentFrame.midY - size.height * 0.5).rounded(),
                width: size.width,
                height: size.height
            )

        case .largeZoom, .restoreOriginal:
            target = currentFrame
        }

        return GridDockManager.clampFrame(target, inside: safeArea)
    }

    private static func resolveOppositeSideForScreenHalf(
        pinFrame: CGRect,
        visibleScreenFrame: CGRect,
        previousSide: ResolvedEdgeSide?,
        hysteresis: CGFloat
    ) -> ResolvedEdgeSide {
        let screenMidX = visibleScreenFrame.midX
        let pinMidX = pinFrame.midX
        if pinMidX >= screenMidX + hysteresis {
            return .left
        }
        if pinMidX <= screenMidX - hysteresis {
            return .right
        }
        if let previousSide {
            return previousSide
        }
        return pinMidX >= screenMidX ? .left : .right
    }
}
