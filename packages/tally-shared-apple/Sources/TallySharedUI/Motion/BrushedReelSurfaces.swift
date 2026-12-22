import SwiftUI

private typealias Reel = BrushedReelTokens

public struct BrushedReelBackdrop: View {
    public let isDark: Bool

    public init(isDark: Bool) {
        self.isDark = isDark
    }

    public var body: some View {
        let p = isDark ? Reel.dark : Reel.light
        p.plateTop
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

public struct EngravedLine: View {
    @Environment(\.colorScheme) private var scheme
    public init() {}
    public var body: some View {
        let p = scheme == .dark ? Reel.dark : Reel.light
        Rectangle().fill(p.hairlineSoft)
            .frame(height: 0.5).allowsHitTesting(false).accessibilityHidden(true)
    }
}

public struct ReelPlate: View {
    @Environment(\.colorScheme) private var scheme
    public init() {}
    public var body: some View {
        let p = scheme == .dark ? Reel.dark : Reel.light
        let shape = RoundedRectangle(cornerRadius: Reel.plateRadius, style: .continuous)
        shape.fill(p.surface)
            .overlay(shape.strokeBorder(p.engraveDark, lineWidth: 0.5))
            .shadow(color: Color.black.opacity(scheme == .dark ? 0 : 0.04), radius: 14, y: 5)
            .allowsHitTesting(false)
    }
}

public struct ReelKnob: View {
    public var selected = false
    public var pressed = false
    @Environment(\.colorScheme) private var scheme
    public init(selected: Bool = false, pressed: Bool = false) {
        self.selected = selected
        self.pressed = pressed
    }
    public var body: some View {
        let p = scheme == .dark ? Reel.dark : Reel.light
        Circle()
            .fill(pressed ? p.well : p.surface)
            .overlay {
                Circle().strokeBorder(selected ? p.ink : p.engraveDark, lineWidth: selected ? 1.2 : 0.6)
            }
            .shadow(color: Color.black.opacity(pressed || scheme == .dark ? 0 : 0.04), radius: 4, y: 1.5)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

public struct TapeReel: View {
    @Environment(\.colorScheme) private var scheme
    public init() {}
    public var body: some View {
        let p = scheme == .dark ? Reel.dark : Reel.light
        Canvas { ctx, size in
            let d = min(size.width, size.height)
            guard d > 0 else { return }
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: d / 100, y: d / 100)
            func disc(_ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2)) }
            func wedge(_ low: CGFloat, _ high: CGFloat) -> Path {
                var path = Path()
                path.addArc(center: .zero, radius: high, startAngle: .degrees(70), endAngle: .degrees(110), clockwise: false)
                path.addArc(center: .zero, radius: low, startAngle: .degrees(110), endAngle: .degrees(70), clockwise: true)
                path.closeSubpath()
                return path
            }
            ctx.fill(disc(49.5), with: .radialGradient(Gradient(colors: [p.plateTop, p.plateBottom]), center: CGPoint(x: -14, y: -15), startRadius: 0, endRadius: 64))
            ctx.stroke(disc(49.5), with: .color(p.engraveDark), lineWidth: 0.35)
            ctx.stroke(disc(48.3), with: .color(p.engraveLight), lineWidth: 0.45)
            for _ in 0..<3 {
                ctx.fill(wedge(16, 41), with: .color(p.sleeve))
                ctx.fill(wedge(16, 34), with: .color(p.strip))
                ctx.stroke(wedge(16, 41), with: .color(p.engraveDark), lineWidth: 0.35)
                ctx.fill(Path(ellipseIn: CGRect(x: -1.5, y: 14, width: 3, height: 3)), with: .color(p.engraveDark))
                ctx.rotate(by: .degrees(120))
            }
            ctx.fill(disc(11), with: .linearGradient(Gradient(colors: [p.plateTop, p.knobLow]), startPoint: CGPoint(x: -8, y: -8), endPoint: CGPoint(x: 9, y: 9)))
            ctx.stroke(disc(11), with: .color(p.engraveDark), lineWidth: 0.45)
            if d > 130 {
                ctx.draw(Text("TALLY").font(.system(size: 7, weight: .heavy)).tracking(0.65).foregroundColor(p.engraveDark.opacity(0.65)), at: CGPoint(x: 0, y: -32))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

public struct TallyLogo: View {
    public init() {}
    public var body: some View {
        #if os(macOS)
        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().scaledToFit()
        #else
        Image("Tally").resizable().scaledToFit()
        #endif
    }
}
