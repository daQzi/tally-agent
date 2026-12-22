import CoreGraphics
import Foundation

// Stringers Edge Magnetic Quick Island, in points. Keep in sync with MagneticIslandMotion.kt.
// Gesture targets drive the springs; the reference's scripted finger is preview-only.
struct MagneticIslandMotion {
    private typealias T = BrushedReelTokens
    private struct Spring {
        let k: CGFloat, c: CGFloat
        var x: CGFloat = 0, v: CGFloat = 0

        init(_ k: CGFloat, _ c: CGFloat) { self.k = k; self.c = c }

        mutating func step(_ target: CGFloat, _ h: CGFloat) {
            v += (-k * (x - target) - c * v) * h
            x += v * h
            if abs(x - target) < 0.0001 && abs(v) < 0.001 { x = target; v = 0 }
        }
    }

    private var button = Spring(T.islandButtonStiffness, T.islandButtonDamping)
    private var reveal = Spring(T.islandRevealStiffness, T.islandRevealDamping)
    private var magnet = Spring(T.islandMagnetStiffness, T.islandMagnetDamping)
    private var panel = Spring(T.islandSheetStiffness, T.islandSheetDamping)
    private var alert = Spring(T.islandAlertStiffness, T.islandAlertDamping)
    private var finger = Spring(T.islandContactStiffness, T.islandContactDamping)
    private var press = Spring(T.islandPressStiffness, T.islandPressDamping)
    private var glow = Spring(T.islandGlowStiffness, T.islandGlowDamping)
    private var elapsed: CGFloat = 0
    private var openedAt: CGFloat?
    private(set) var ripples: [(point: CGPoint, time: CGFloat)] = []
    var contact = CGPoint.zero
    var center: CGFloat = 0
    var count = 5
    var dragging = false
    var expanded = false
    var reduced = false
    var sheet: CGFloat { max(0, panel.x) }
    var highlight: CGFloat { min(1, max(0, glow.x)) }
    var checkScale: CGFloat { 0.82 + 0.18 * alert.x }
    var checkAlpha: CGFloat { Self.smooth(alert.x * 1.4) }
    var light: CGFloat { min(1, max(0, finger.x)) * (0.62 + 0.2 * press.x) }
    var handleAlpha: CGFloat { max(0, 1 - reveal.x * 3) * (1 - Self.smooth(sheet * 4)) }
    var closeAlpha: CGFloat { Self.smooth((button.x - 0.4) / 0.5) }
    var headerAlpha: CGFloat { Self.smooth((sheet - 0.5) / 0.4) }
    var labelAlpha: CGFloat { min(1, max(0, magnet.x)) * (1 - Self.smooth(sheet * 3)) }
    var fly: CGFloat { Self.smooth((sheet - 0.05) / 0.85) }
    var visible: Bool { expanded || dragging || reveal.x != 0 || panel.x != 0 || !ripples.isEmpty }
    var atRest: Bool { !dragging && (expanded ? panel.x == 1 && alert.x == 1 : !visible) }

    static func smooth(_ value: CGFloat) -> CGFloat {
        let x = max(0, min(1, value))
        return x * x * (3 - 2 * x)
    }

    mutating func ripple(at point: CGPoint) {
        if !reduced { ripples.append((point, elapsed)) }
    }

    func rippleProgress(_ time: CGFloat) -> CGFloat {
        min(1, (elapsed - time) * 1000 / CGFloat(T.islandRippleMs))
    }

    mutating func advance(_ seconds: CGFloat) {
        let dt = min(1 / 20, max(0, seconds))
        elapsed += dt
        ripples.removeAll { elapsed - $0.time > 0.6 }
        if !expanded { openedAt = nil } else if openedAt == nil { openedAt = elapsed }
        let showCheck = expanded && elapsed - (openedAt ?? elapsed) >= CGFloat(T.islandAlertDelayMs) / 1000
        let open: CGFloat = dragging || expanded ? 1 : 0
        if reduced {
            button.x = open; reveal.x = open; magnet.x = dragging ? 1 : 0
            panel.x = expanded ? 1 : 0; glow.x = panel.x; alert.x = panel.x
            finger.x = 0; press.x = 0; ripples.removeAll()
            return
        }
        let steps = max(1, Int(ceil(dt * T.islandStepHz - 1e-6)))
        let h = dt / CGFloat(steps)
        for _ in 0..<steps {
            button.step(open, h)
            reveal.step(open, h)
            magnet.step(dragging ? 1 : 0, h)
            panel.step(expanded ? 1 : 0, h)
            alert.step(showCheck ? 1 : 0, h)
            finger.step(dragging ? 1 : 0, h)
            press.step(dragging ? 1 : 0, h)
            glow.step(expanded ? 1 : 0, h)
        }
    }

    func nearest(_ y: CGFloat) -> Int {
        min(count - 1, max(0, Int(floor((y - center) / T.islandSpacing + CGFloat(count) / 2))))
    }

    func rowAlpha(_ index: Int) -> CGFloat {
        Self.smooth((sheet - 0.42 - CGFloat(min(index, 7)) * 0.035) / 0.38)
    }

    struct Profile {
        let depth: CGFloat, halfHeight: CGFloat, bulge: CGFloat, touchY: CGFloat, center: CGFloat

        func width(at y: CGFloat) -> CGFloat {
            let e = halfHeight - abs(y - center)
            guard e > 0, depth > 0 else { return 0 }
            let rc = min(depth * 0.4, 26), rv = min(depth * 0.6, 40)
            let base: CGFloat
            if e < rc { base = rc - sqrt(rc * rc - e * e) }
            else if e < rc + rv {
                let q = rv - (e - rc)
                base = depth - rv + sqrt(max(0, rv * rv - q * q))
            } else { base = depth }
            let dy = y - touchY
            return base + bulge * exp(-dy * dy / (2 * 50 * 50)) * (base / max(depth, 1))
        }
    }

    func profile(_ size: CGSize) -> Profile {
        let pull = min(36, max(0, (size.width - 33 - contact.x) * 0.55))
        let depth = max(0, reveal.x) * T.islandDepth + Self.smooth(sheet) * (size.width + 30) + max(0, sheet - 1) * 60
        let half = 150 - CGFloat(5 - count) * T.islandSpacing / 2 + 34 * min(1.3, max(0, reveal.x))
        return Profile(depth: depth, halfHeight: half + 10 * magnet.x + sheet * size.height * 1.7,
                       bulge: max(0, magnet.x) * (8 + pull) * max(0, 1 - sheet * 1.5), touchY: contact.y, center: center)
    }

    struct Icon {
        let x: CGFloat, y: CGFloat, scale: CGFloat, opacity: CGFloat, ring: CGFloat
    }

    func icon(_ index: Int, selected: Bool, size: CGSize, listTop: CGFloat) -> Icon {
        let m = min(1.2, max(0, magnet.x))
        let offset = CGFloat(index) - CGFloat(count - 1) / 2
        let base = center + offset * T.islandSpacing
        let dy = base - contact.y
        let pull = exp(-dy * dy / (2 * 36 * 36))
        let y = base + m * 15 * (dy / T.islandSpacing) * exp(-dy * dy / (2 * 80 * 80))
        let x = size.width - min(profile(size).width(at: y), 130) + 33 + m * pull * 4
        let appear = max(Self.smooth((reveal.x - 0.2 - abs(offset) * 0.08) / 0.5), Self.smooth(sheet))
        let arc = sin(fly * .pi) * -24 * (selected ? 1.6 : 1)
        let scale = (1 + 0.42 * m * pull) * (0.4 + 0.6 * appear)
        let focus = max(pull * m, 1 - m * 0.55, fly)
        let row = listTop + CGFloat(index) * (T.islandRowHeight + T.islandRowGap) + T.islandRowHeight / 2
        return Icon(x: x + (58 - x) * fly, y: y + (row - y) * fly + arc,
                    scale: scale + (1 - scale) * fly, opacity: min(1, appear * (0.45 + 0.55 * focus)),
                    ring: min(1, max(0, m * pull * (1 - fly * 2))))
    }
}
