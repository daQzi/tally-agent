import CoreGraphics
import Foundation

public enum CapsuleWormTrackMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case threeEdgeArch
    case fourEdgeLoop

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .threeEdgeArch: return "左·顶·右三边"
        case .fourEdgeLoop: return "全屏四边闭环"
        }
    }
}

public enum CapsulePerimeterEdge: String, Codable, Sendable, Equatable {
    case left
    case top
    case right
    case bottom
}

public struct PerimeterSample: Sendable, Equatable {
    public let distance: CGFloat
    public let point: CGPoint
    public let tangent: CGVector
    public let inwardNormal: CGVector
    public let edge: CapsulePerimeterEdge
    public let isCorner: Bool

    public init(
        distance: CGFloat,
        point: CGPoint,
        tangent: CGVector,
        inwardNormal: CGVector,
        edge: CapsulePerimeterEdge,
        isCorner: Bool
    ) {
        self.distance = distance
        self.point = point
        self.tangent = tangent
        self.inwardNormal = inwardNormal
        self.edge = edge
        self.isCorner = isCorner
    }
}

/// Smooth rounded-corner 1D arc-length track along the screen perimeter (AppKit coordinates: +X right, +Y up).
/// - `.threeEdgeArch`: Left bottom → Top-Left corner → Top edge → Top-Right corner → Right bottom.
/// - `.fourEdgeLoop`: Closed clockwise loop adding Bottom-Right → Bottom → Bottom-Left.
public struct CapsulePerimeterTrack: Sendable, Equatable {
    private enum SegmentKind: Sendable, Equatable {
        case line(
            start: CGPoint,
            end: CGPoint,
            tangent: CGVector,
            inwardNormal: CGVector,
            edge: CapsulePerimeterEdge
        )
        case arc(
            center: CGPoint,
            radius: CGFloat,
            startAngle: CGFloat,
            endAngle: CGFloat,
            firstEdge: CapsulePerimeterEdge,
            secondEdge: CapsulePerimeterEdge
        )
    }

    private struct Segment: Sendable, Equatable {
        let startS: CGFloat
        let length: CGFloat
        let kind: SegmentKind

        var endS: CGFloat { startS + length }
    }

    public let visibleFrame: CGRect
    public let mode: CapsuleWormTrackMode
    public let edgeInset: CGFloat
    public let cornerRadius: CGFloat
    public let totalLength: CGFloat

    private let minX: CGFloat
    private let maxX: CGFloat
    private let minY: CGFloat
    private let maxY: CGFloat
    private let segments: [Segment]

    public var isClosedLoop: Bool { mode == .fourEdgeLoop }

    public init(
        visibleFrame: CGRect,
        mode: CapsuleWormTrackMode = .threeEdgeArch,
        edgeInset: CGFloat = 13,
        cornerRadius: CGFloat = 14,
        verticalEndMargin: CGFloat = 24
    ) {
        let safeW = max(120, visibleFrame.width)
        let safeH = max(120, visibleFrame.height)
        let normalizedVisible = CGRect(x: visibleFrame.minX, y: visibleFrame.minY, width: safeW, height: safeH)
        self.visibleFrame = normalizedVisible
        self.mode = mode

        let inset = min(max(6, edgeInset), min(safeW, safeH) * 0.2)
        self.edgeInset = inset
        let endMargin = mode == .fourEdgeLoop ? inset : min(max(inset, verticalEndMargin), safeH * 0.25)

        let x0 = normalizedVisible.minX + inset
        let x1 = normalizedVisible.maxX - inset
        let y0 = normalizedVisible.minY + endMargin
        let y1 = normalizedVisible.maxY - inset
        self.minX = x0
        self.maxX = x1
        self.minY = y0
        self.maxY = y1

        let cr = max(1, min(cornerRadius, (x1 - x0) * 0.25, (y1 - y0) * 0.25))
        self.cornerRadius = cr

        var built: [Segment] = []
        var cursor: CGFloat = 0

        func appendLine(
            from start: CGPoint,
            to end: CGPoint,
            tangent: CGVector,
            inward: CGVector,
            edge: CapsulePerimeterEdge
        ) {
            let len = hypot(end.x - start.x, end.y - start.y)
            guard len > 0.001 else { return }
            built.append(Segment(
                startS: cursor,
                length: len,
                kind: .line(start: start, end: end, tangent: tangent, inwardNormal: inward, edge: edge)
            ))
            cursor += len
        }

        func appendArc(
            center: CGPoint,
            startAngle: CGFloat,
            endAngle: CGFloat,
            firstEdge: CapsulePerimeterEdge,
            secondEdge: CapsulePerimeterEdge
        ) {
            let len = abs(endAngle - startAngle) * cr
            guard len > 0.001 else { return }
            built.append(Segment(
                startS: cursor,
                length: len,
                kind: .arc(
                    center: center,
                    radius: cr,
                    startAngle: startAngle,
                    endAngle: endAngle,
                    firstEdge: firstEdge,
                    secondEdge: secondEdge
                )
            ))
            cursor += len
        }

        let leftStartY = mode == .fourEdgeLoop ? (y0 + cr) : y0
        let rightEndY = mode == .fourEdgeLoop ? (y0 + cr) : y0

        // 1. Left edge (bottom -> top)
        appendLine(
            from: CGPoint(x: x0, y: leftStartY),
            to: CGPoint(x: x0, y: y1 - cr),
            tangent: CGVector(dx: 0, dy: 1),
            inward: CGVector(dx: 1, dy: 0),
            edge: .left
        )
        // 2. Top-left 90° corner
        appendArc(
            center: CGPoint(x: x0 + cr, y: y1 - cr),
            startAngle: .pi,
            endAngle: .pi * 0.5,
            firstEdge: .left,
            secondEdge: .top
        )
        // 3. Top edge (left -> right)
        appendLine(
            from: CGPoint(x: x0 + cr, y: y1),
            to: CGPoint(x: x1 - cr, y: y1),
            tangent: CGVector(dx: 1, dy: 0),
            inward: CGVector(dx: 0, dy: -1),
            edge: .top
        )
        // 4. Top-right 90° corner
        appendArc(
            center: CGPoint(x: x1 - cr, y: y1 - cr),
            startAngle: .pi * 0.5,
            endAngle: 0,
            firstEdge: .top,
            secondEdge: .right
        )
        // 5. Right edge (top -> bottom)
        appendLine(
            from: CGPoint(x: x1, y: y1 - cr),
            to: CGPoint(x: x1, y: rightEndY),
            tangent: CGVector(dx: 0, dy: -1),
            inward: CGVector(dx: -1, dy: 0),
            edge: .right
        )

        if mode == .fourEdgeLoop {
            // 6. Bottom-right 90° corner
            appendArc(
                center: CGPoint(x: x1 - cr, y: y0 + cr),
                startAngle: 0,
                endAngle: -.pi * 0.5,
                firstEdge: .right,
                secondEdge: .bottom
            )
            // 7. Bottom edge (right -> left)
            appendLine(
                from: CGPoint(x: x1 - cr, y: y0),
                to: CGPoint(x: x0 + cr, y: y0),
                tangent: CGVector(dx: -1, dy: 0),
                inward: CGVector(dx: 0, dy: 1),
                edge: .bottom
            )
            // 8. Bottom-left 90° corner
            appendArc(
                center: CGPoint(x: x0 + cr, y: y0 + cr),
                startAngle: -.pi * 0.5,
                endAngle: -.pi,
                firstEdge: .bottom,
                secondEdge: .left
            )
        }

        self.segments = built
        self.totalLength = max(1, cursor)
    }

    public func normalizeDistance(_ distance: CGFloat) -> CGFloat {
        guard distance.isFinite else { return totalLength * 0.5 }
        if isClosedLoop {
            let rem = distance.truncatingRemainder(dividingBy: totalLength)
            return rem >= 0 ? rem : rem + totalLength
        }
        return min(max(distance, 0), totalLength)
    }

    /// Shortest signed distance along the track from `from` to `to` (`+1` is clockwise along the perimeter).
    public func shortestSignedDelta(from: CGFloat, to: CGFloat) -> CGFloat {
        let a = normalizeDistance(from)
        let b = normalizeDistance(to)
        var delta = b - a
        if isClosedLoop {
            if delta > totalLength * 0.5 { delta -= totalLength }
            if delta < -totalLength * 0.5 { delta += totalLength }
        }
        return delta
    }

    public func sample(at rawDistance: CGFloat) -> PerimeterSample {
        let s = normalizeDistance(rawDistance)
        guard let segment = segments.first(where: { s <= $0.endS }) ?? segments.last else {
            return PerimeterSample(
                distance: s,
                point: CGPoint(x: visibleFrame.midX, y: maxY),
                tangent: CGVector(dx: 1, dy: 0),
                inwardNormal: CGVector(dx: 0, dy: -1),
                edge: .top,
                isCorner: false
            )
        }

        let u = min(max((s - segment.startS) / max(0.0001, segment.length), 0), 1)
        switch segment.kind {
        case let .line(start, end, tangent, inwardNormal, edge):
            let pt = CGPoint(
                x: start.x + (end.x - start.x) * u,
                y: start.y + (end.y - start.y) * u
            )
            return PerimeterSample(
                distance: s,
                point: pt,
                tangent: tangent,
                inwardNormal: inwardNormal,
                edge: edge,
                isCorner: false
            )

        case let .arc(center, radius, startAngle, endAngle, firstEdge, secondEdge):
            let angle = startAngle + (endAngle - startAngle) * u
            let pt = CGPoint(
                x: center.x + radius * cos(angle),
                y: center.y + radius * sin(angle)
            )
            // Clockwise angle decreases: derivative w.r.t. (-angle) is (sin(angle), -cos(angle))
            let tangent = CGVector(dx: sin(angle), dy: -cos(angle))
            let inward = CGVector(dx: -cos(angle), dy: -sin(angle))
            let edge = u < 0.5 ? firstEdge : secondEdge
            return PerimeterSample(
                distance: s,
                point: pt,
                tangent: tangent,
                inwardNormal: inward,
                edge: edge,
                isCorner: true
            )
        }
    }

    /// Projects an arbitrary screen point onto the closest point on the perimeter track.
    public func project(screenPoint: CGPoint) -> (distance: CGFloat, edgeDistance: CGFloat) {
        var bestS: CGFloat = 0
        var bestDistSq: CGFloat = .greatestFiniteMagnitude

        for segment in segments {
            switch segment.kind {
            case let .line(start, end, _, _, _):
                let vx = end.x - start.x
                let vy = end.y - start.y
                let lenSq = max(0.0001, vx * vx + vy * vy)
                let t = min(max(((screenPoint.x - start.x) * vx + (screenPoint.y - start.y) * vy) / lenSq, 0), 1)
                let px = start.x + vx * t
                let py = start.y + vy * t
                let dSq = (screenPoint.x - px) * (screenPoint.x - px) + (screenPoint.y - py) * (screenPoint.y - py)
                if dSq < bestDistSq {
                    bestDistSq = dSq
                    bestS = segment.startS + segment.length * t
                }

            case let .arc(center, radius, startAngle, endAngle, _, _):
                // Sample 5 points along the 90-degree corner to find nearest arc distance cleanly.
                for step in 0...4 {
                    let u = CGFloat(step) / 4.0
                    let angle = startAngle + (endAngle - startAngle) * u
                    let px = center.x + radius * cos(angle)
                    let py = center.y + radius * sin(angle)
                    let dSq = (screenPoint.x - px) * (screenPoint.x - px) + (screenPoint.y - py) * (screenPoint.y - py)
                    if dSq < bestDistSq {
                        bestDistSq = dSq
                        bestS = segment.startS + segment.length * u
                    }
                }
            }
        }

        return (normalizeDistance(bestS), sqrt(bestDistSq))
    }

    public func distance(for anchor: CapsuleDockAnchor) -> CGFloat {
        switch anchor.edge {
        case .top:
            let x = visibleFrame.minX + CGFloat(CapsuleDockAnchor.clampRatio(anchor.ratio)) * visibleFrame.width
            return project(screenPoint: CGPoint(x: x, y: maxY)).distance

        case .left:
            let y = visibleFrame.maxY - CGFloat(CapsuleDockAnchor.clampRatio(anchor.ratio)) * visibleFrame.height
            return project(screenPoint: CGPoint(x: minX, y: y)).distance

        case .right:
            let y = visibleFrame.maxY - CGFloat(CapsuleDockAnchor.clampRatio(anchor.ratio)) * visibleFrame.height
            return project(screenPoint: CGPoint(x: maxX, y: y)).distance

        case .floating:
            let nx = CGFloat(anchor.freeNormalizedX ?? 0.5)
            let ny = CGFloat(anchor.freeNormalizedY ?? 0.92)
            let pt = CGPoint(
                x: visibleFrame.minX + nx * visibleFrame.width,
                y: visibleFrame.minY + ny * visibleFrame.height
            )
            return project(screenPoint: pt).distance
        }
    }

    public func anchor(
        for distance: CGFloat,
        displayID: UInt32?,
        allowFreeFloat: Bool = false
    ) -> CapsuleDockAnchor {
        let s = sample(at: distance)
        switch s.edge {
        case .top:
            let ratio = Double((s.point.x - visibleFrame.minX) / max(1, visibleFrame.width))
            return CapsuleDockAnchor(edge: .top, ratio: ratio, displayID: displayID)

        case .left:
            let ratio = Double((visibleFrame.maxY - s.point.y) / max(1, visibleFrame.height))
            return CapsuleDockAnchor(edge: .left, ratio: ratio, displayID: displayID)

        case .right:
            let ratio = Double((visibleFrame.maxY - s.point.y) / max(1, visibleFrame.height))
            return CapsuleDockAnchor(edge: .right, ratio: ratio, displayID: displayID)

        case .bottom:
            if allowFreeFloat {
                let safe = visibleFrame.insetBy(dx: 8, dy: 8)
                let nx = Double(min(max((s.point.x - safe.minX) / max(1, safe.width), 0), 1))
                let ny = Double(min(max((s.point.y - safe.minY) / max(1, safe.height), 0), 1))
                return CapsuleDockAnchor(
                    edge: .floating,
                    ratio: 0.5,
                    freeNormalizedX: nx,
                    freeNormalizedY: ny,
                    displayID: displayID
                )
            }
            let sideEdge: CapsuleDockEdge = s.point.x < visibleFrame.midX ? .left : .right
            return CapsuleDockAnchor(edge: sideEdge, ratio: 0.92, displayID: displayID)
        }
    }
}
