import SwiftUI
import UIKit

/// Flight Deck Design System Primitives for iOS (DESIGN.md):
/// - Near-black stage (#1C1C1E -> #262436 violet shadow), hairline polar backdrop, glowing green live dot
/// - 28pt rising white/dark-panel reading sheet, 0.5pt hairline rows, state-only capsules
/// - 64pt floating capsule tab bar with soft violet (#8E7CF8) selected tab well

public enum FlightDeckStateTone {
    case ok
    case caution
    case alert
    case info
    case neutral
}

public struct FlightDeckStageBackground: View {
    public let palette: DingPinMobilePalette
    public var forceDark: Bool

    public init(palette: DingPinMobilePalette, forceDark: Bool = false) {
        self.palette = palette
        self.forceDark = forceDark
    }

    public var body: some View {
        let dark = forceDark || palette.isDark
        let topColor = dark ? palette.stageShadow : Color(hex: 0xEEEFF7)
        let baseColor = dark ? palette.stageBg : palette.canvas
        LinearGradient(
            stops: [
                .init(color: topColor, location: 0.0),
                .init(color: baseColor, location: 0.38),
                .init(color: baseColor, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

public struct FlightDeckLiveDot: View {
    public var color: Color
    public var active: Bool
    public var size: CGFloat

    public init(color: Color = Color(hex: 0x1DB954), active: Bool = true, size: CGFloat = 10) {
        self.color = color
        self.active = active
        self.size = size
    }

    public var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [color.opacity(0.36), .clear],
                            center: .center,
                            startRadius: size * 0.25,
                            endRadius: size * 1.25
                        )
                    )
                    .frame(width: size * 2.4, height: size * 2.4)
            }
            Circle()
                .fill(active ? color : Color(hex: 0x77768A).opacity(0.45))
                .overlay(
                    Circle().strokeBorder(active ? Color.white : .clear, lineWidth: 1.6)
                )
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.0, height: size * 2.0)
    }
}

public struct FlightDeckStatePill: View {
    public let text: String
    public let tone: FlightDeckStateTone
    public var quiet: Bool
    public var onDarkStage: Bool
    public let palette: DingPinMobilePalette

    public init(
        _ text: String,
        tone: FlightDeckStateTone,
        quiet: Bool = false,
        onDarkStage: Bool = false,
        palette: DingPinMobilePalette
    ) {
        self.text = text
        self.tone = tone
        self.quiet = quiet
        self.onDarkStage = onDarkStage
        self.palette = palette
    }

    private var darkSurface: Bool { onDarkStage && palette.isDark }

    private var toneColor: Color {
        switch tone {
        case .ok: return palette.stateOk
        case .caution: return palette.stateCaution
        case .alert: return palette.stateAlert
        case .info: return palette.stateInfo
        case .neutral: return darkSurface ? palette.stageTertiary : palette.tertiary
        }
    }

    public var body: some View {
        let useQuiet = quiet || tone == .info || tone == .neutral
        if useQuiet {
            HStack(spacing: 5) {
                Circle()
                    .strokeBorder(toneColor, lineWidth: 2)
                    .frame(width: 8, height: 8)
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(darkSurface ? palette.stageSecondary : palette.muted)
                    .lineLimit(1)
            }
        } else {
            let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
            let pillBg: Color = switch tone {
            case .caution: metal.chipButter
            case .ok: metal.chipSage
            default: toneColor
            }
            let fg: Color = switch tone {
            case .caution: metal.chipButterInk
            case .ok: metal.chipSageInk
            default: .white
            }
            let dotColor: Color = switch tone {
            case .caution: palette.stateCaution
            case .ok: palette.stateOk
            default: fg
            }
            let borderCol: Color = switch tone {
            case .caution: palette.stateCaution.opacity(palette.isDark ? 0.35 : 0.28)
            case .ok: palette.stateOk.opacity(palette.isDark ? 0.32 : 0.24)
            default: .clear
            }
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(text)
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(fg)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(pillBg, in: Capsule())
            .overlay(Capsule().strokeBorder(borderCol, lineWidth: 0.6))
        }
    }
}

public struct FlightDeckPolarDialBackdrop: View {
    public var active: Bool
    public var accentColor: Color
    public let palette: DingPinMobilePalette

    public init(active: Bool = true, accentColor: Color = Color(hex: 0x1DB954), palette: DingPinMobilePalette) {
        self.active = active
        self.accentColor = accentColor
        self.palette = palette
    }

    public var body: some View {
        Canvas { ctx, size in
            let cx = size.width * 0.78
            let cy = size.height * 0.56
            let outerR = min(size.width, size.height) * 0.72
            let ringColor = palette.isDark ? palette.stageHairline.opacity(0.75) : Color(hex: 0xD9D9E4)
            let majorTick = palette.isDark ? palette.stageTertiary : Color(hex: 0xB4B4C4)
            let arcColor = palette.isDark ? Color.white : palette.ink

            for frac in [0.35, 0.68, 1.0] {
                let r = outerR * frac
                let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                ctx.stroke(Path(ellipseIn: rect), with: .color(ringColor), lineWidth: frac == 1.0 ? 1.0 : 0.5)
            }

            var cross = Path()
            cross.move(to: CGPoint(x: cx - outerR, y: cy))
            cross.addLine(to: CGPoint(x: cx + outerR, y: cy))
            cross.move(to: CGPoint(x: cx, y: cy - outerR))
            cross.addLine(to: CGPoint(x: cx, y: cy + outerR))
            ctx.stroke(cross, with: .color(ringColor), lineWidth: 0.5)

            for deg in stride(from: 0, to: 360, by: 15) {
                let rad = Double(deg) * .pi / 180.0
                let inner = outerR - (deg % 45 == 0 ? 6 : 3)
                var tick = Path()
                tick.move(to: CGPoint(x: cx + cos(rad) * inner, y: cy + sin(rad) * inner))
                tick.addLine(to: CGPoint(x: cx + cos(rad) * outerR, y: cy + sin(rad) * outerR))
                ctx.stroke(tick, with: .color(deg % 45 == 0 ? majorTick : ringColor), lineWidth: 0.8)
            }

            var arc = Path()
            arc.move(to: CGPoint(x: cx - outerR * 0.78, y: cy + outerR * 0.36))
            arc.addQuadCurve(
                to: CGPoint(x: cx + outerR * 0.68, y: cy - outerR * 0.28),
                control: CGPoint(x: cx - outerR * 0.08, y: cy - outerR * 0.64)
            )
            ctx.stroke(
                arc,
                with: .color(arcColor.opacity(active ? (palette.isDark ? 0.88 : 0.68) : 0.28)),
                style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
            )

            let dotCenter = CGPoint(x: cx + outerR * 0.08, y: cy - outerR * 0.28)
            if active {
                let glowRect = CGRect(x: dotCenter.x - 16, y: dotCenter.y - 16, width: 32, height: 32)
                ctx.fill(
                    Path(ellipseIn: glowRect),
                    with: .radialGradient(
                        Gradient(colors: [accentColor.opacity(0.36), .clear]),
                        center: dotCenter,
                        startRadius: 2,
                        endRadius: 16
                    )
                )
            }
            let dotRect = CGRect(x: dotCenter.x - 4.5, y: dotCenter.y - 4.5, width: 9, height: 9)
            ctx.fill(Path(ellipseIn: dotRect), with: .color(active ? accentColor : majorTick))
            ctx.stroke(Path(ellipseIn: dotRect), with: .color(.white), lineWidth: 1.4)
        }
        .allowsHitTesting(false)
    }
}

public struct FlightDeckStatStrip: View {
    public let items: [(String, String)]
    public let palette: DingPinMobilePalette

    public init(items: [(String, String)], palette: DingPinMobilePalette) {
        self.items = items
        self.palette = palette
    }

    public var body: some View {
        let bg = palette.isDark ? palette.stagePanel : palette.surface
        let stroke = palette.isDark ? palette.stageHairline : palette.border
        let labelCol = palette.isDark ? palette.stageTertiary : palette.tertiary
        let valCol: Color = palette.isDark ? .white : palette.ink

        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                if idx > 0 {
                    Rectangle()
                        .fill(stroke)
                        .frame(width: 0.5, height: 26)
                }
                VStack(spacing: 3) {
                    Text(item.0)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(labelCol)
                        .lineLimit(1)
                    Text(item.1)
                        .font(.system(size: 13.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(valCol)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
            }
        }
        .padding(.vertical, 10)
        .background(bg, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(stroke, lineWidth: 0.6)
        )
    }
}

public struct FlightDeckRisingSheet<Content: View>: View {
    public var title: String?
    public var meta: String?
    public var showGrabber: Bool
    public let palette: DingPinMobilePalette
    @ViewBuilder public var content: () -> Content

    public init(
        title: String? = nil,
        meta: String? = nil,
        showGrabber: Bool = true,
        palette: DingPinMobilePalette,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.meta = meta
        self.showGrabber = showGrabber
        self.palette = palette
        self.content = content
    }

    public var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 28,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: 28,
            style: .continuous
        )
        VStack(alignment: .leading, spacing: 0) {
            if showGrabber {
                HStack {
                    Spacer()
                    Capsule()
                        .fill(palette.tertiary.opacity(0.4))
                        .frame(width: 36, height: 4)
                    Spacer()
                }
                .padding(.top, 8)
                .padding(.bottom, 4)
            }
            if (title?.isEmpty == false) || (meta?.isEmpty == false) {
                HStack(alignment: .firstTextBaseline) {
                    if let title, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 18, weight: .bold))
                            .tracking(-0.2)
                            .foregroundStyle(palette.ink)
                    }
                    Spacer(minLength: 8)
                    if let meta, !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.tertiary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.isDark ? palette.stagePanel : palette.surface, in: shape)
        .shadow(color: .black.opacity(palette.isDark ? 0 : 0.22), radius: 22, y: -5)
    }
}

public struct FlightDeckDottedLeader: View {
    public var color: Color
    public init(color: Color = Color(hex: 0xA3A3AB).opacity(0.55)) { self.color = color }

    public var body: some View {
        Canvas { ctx, size in
            var p = Path()
            p.move(to: CGPoint(x: 0, y: size.height / 2))
            p.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
        }
        .frame(height: 2)
    }
}

public struct FlightDeckButtonStyle: ButtonStyle {
    public var background: Color
    public var foreground: Color
    public var minHeight: CGFloat
    public var cornerRadius: CGFloat
    public var borderColor: Color?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        background: Color = Color(hex: 0x111114),
        foreground: Color = .white,
        minHeight: CGFloat = 46,
        cornerRadius: CGFloat = 14,
        borderColor: Color? = nil
    ) {
        self.background = background
        self.foreground = foreground
        self.minHeight = minHeight
        self.cornerRadius = cornerRadius
        self.borderColor = borderColor
    }

    public func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .padding(.horizontal, 14)
            .background(background, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if let borderColor {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 0.75)
                }
            }
            .scaleEffect(pressed ? 0.97 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.68), value: pressed)
            .sensoryFeedback(.impact(weight: .light), trigger: pressed)
    }
}

public struct FlightDeckControlTile: View {
    public let title: String
    public let subtitle: String
    public let systemImage: String
    public var stateTone: FlightDeckStateTone
    public var active: Bool
    public let palette: DingPinMobilePalette
    public let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false

    public init(
        title: String,
        subtitle: String,
        systemImage: String,
        stateTone: FlightDeckStateTone = .neutral,
        active: Bool = false,
        palette: DingPinMobilePalette,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.stateTone = stateTone
        self.active = active
        self.palette = palette
        self.action = action
    }

    private var dotColor: Color {
        switch stateTone {
        case .ok: return palette.stateOk
        case .caution: return palette.stateCaution
        case .alert: return palette.stateAlert
        case .info: return palette.stateInfo
        case .neutral: return palette.tertiary
        }
    }

    public var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    if active || stateTone != .neutral {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 7, height: 7)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.isDark ? palette.stageBg : palette.canvas,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(active ? dotColor.opacity(0.55) : palette.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(FlightDeckTilePressStyle())
    }
}

private struct FlightDeckTilePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.68), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed)
    }
}

// MARK: - Flight Deck Pro Upgrade & Epay Checkout Sheet

public struct ProUpgradePaywallSheetView: View {
    public var cloudAccount: CloudAccountStore
    public let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @State private var selectedOfferCode: String = ""
    @State private var selectedMethod: String = "alipay"
    @State private var showFullComparison: Bool = false
    @State private var showRedeemInput: Bool = false
    @State private var redeemCode: String = ""

    public init(cloudAccount: CloudAccountStore, onDismiss: @escaping () -> Void) {
        self.cloudAccount = cloudAccount
        self.onDismiss = onDismiss
    }

    private var epayOffers: [MobileCloudOfferItem] {
        cloudAccount.epayOffers
    }

    private var selectedOffer: MobileCloudOfferItem? {
        epayOffers.first(where: { $0.offerID == selectedOfferCode })
            ?? epayOffers.first(where: \.recommended)
            ?? epayOffers.first
    }

    private var availableMethods: [String] {
        let m = selectedOffer?.paymentMethods ?? []
        return m.isEmpty ? ["alipay", "wxpay"] : m
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)

        ZStack {
            FlightDeckStageBackground(palette: palette)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Minimalist Flight Deck Paywall Header (4 bullets + collapsible matrix)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            if cloudAccount.isPro {
                                FlightDeckStatePill("PRO 已激活", tone: .ok, palette: palette)
                            } else {
                                Text("TALLY PRO")
                                    .font(.system(size: 11, weight: .semibold))
                                    .tracking(0.6)
                                    .foregroundStyle(palette.selectedViolet)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(palette.selectedViolet.opacity(0.14), in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.selectedViolet.opacity(0.35), lineWidth: 0.6))
                            }
                            Spacer()
                            Button(action: onDismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                    .frame(width: 34, height: 34)
                                    .background(palette.surface, in: Circle())
                                    .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("随时跨网接管你的电脑")
                                .font(.system(size: 23, weight: .bold))
                                .tracking(-0.4)
                                .foregroundStyle(palette.ink)
                            Text("按期买断有效期 · 不自动续费 · 四端实时同步")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.muted)
                        }

                        // 4 crisp single-line bullets + collapsible comparison
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach([
                                "最多绑定 4 台电脑主机",
                                "全球多节点高速中继，外出随时连",
                                "跨网远程终端与文件管理",
                                "离线云端推送（2000 次/天）与高帧率"
                            ], id: \.self) { line in
                                HStack(spacing: 9) {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(palette.stateOk)
                                    Text(line)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(palette.ink)
                                }
                            }

                            Rectangle().fill(palette.border).frame(height: 0.5)

                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showFullComparison.toggle()
                                }
                            } label: {
                                HStack {
                                    Text("查看免费版与 Pro 完整对比")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(palette.muted)
                                    Spacer()
                                    Image(systemName: showFullComparison ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(palette.muted)
                                }
                            }
                            .buttonStyle(.plain)

                            if showFullComparison {
                                VStack(spacing: 6) {
                                    HStack {
                                        Text("能力项").frame(maxWidth: .infinity, alignment: .leading)
                                        Text("免费版").frame(width: 82, alignment: .leading)
                                        Text("Pro").foregroundStyle(palette.stateOk).frame(width: 84, alignment: .trailing)
                                    }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.tertiary)
                                    ForEach([
                                        ("绑定电脑", "1 台", "最多 4 台"),
                                        ("连接方式", "局域网/TS/P2P", "多节点中继"),
                                        ("终端/文件", "直连可用", "跨网可用"),
                                        ("离线推送", "30 次/天", "2000 次/天")
                                    ], id: \.0) { row in
                                        Rectangle().fill(palette.border).frame(height: 0.5)
                                        HStack {
                                            Text(row.0).foregroundStyle(palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                                            Text(row.1).foregroundStyle(palette.muted).frame(width: 82, alignment: .leading)
                                            Text(row.2).foregroundStyle(palette.stateOk).fontWeight(.semibold).frame(width: 84, alignment: .trailing)
                                        }
                                        .font(.system(size: 11.5))
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.6))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)

                    // Rising sheet for trial, offers & redemption
                    FlightDeckRisingSheet(
                        title: epayOffers.isEmpty ? "开通或兑换 Pro" : "选择 Pro 方案",
                        meta: epayOffers.isEmpty ? "兑换码" : "\(epayOffers.count) 个档位",
                        showGrabber: false,
                        palette: palette
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            if !cloudAccount.isPro && cloudAccount.trialAvailable {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("新用户 7 天免费体验 Pro")
                                                .font(.system(size: 14.5, weight: .bold))
                                                .foregroundStyle(palette.ink)
                                            Text("零绑卡 · 到期自动回退免费版，绝不扣费")
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.muted)
                                        }
                                        Spacer()
                                        Text("¥0")
                                            .font(.system(size: 22, weight: .bold).monospacedDigit())
                                            .foregroundStyle(palette.selectedViolet)
                                    }
                                    Button("免费领取 7 天 Pro") {
                                        Task {
                                            if await cloudAccount.claimFreeTrial() {
                                                onDismiss()
                                            }
                                        }
                                    }
                                    .buttonStyle(FlightDeckButtonStyle(background: palette.ctaStart, foreground: palette.ctaInk, minHeight: 42))
                                    .disabled(cloudAccount.isBusy)
                                }
                                .padding(14)
                                .background(palette.indigoSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.selectedViolet.opacity(0.45), lineWidth: 0.8))
                            }

                            if let order = cloudAccount.activeCheckoutOrder {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text("等待支付结果确认")
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundStyle(palette.ink)
                                        Spacer()
                                        FlightDeckStatePill("核验中", tone: .caution, palette: palette)
                                    }
                                    Text(String(format: "单号 %@ · ¥%.2f", order.orderID, Double(order.amountMinor) / 100.0))
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(palette.muted)

                                    HStack(spacing: 8) {
                                        Button("我已完成支付") {
                                            Task {
                                                if await cloudAccount.verifyOrderPayment(orderID: order.orderID) {
                                                    onDismiss()
                                                }
                                            }
                                        }
                                        .buttonStyle(FlightDeckButtonStyle(background: palette.ctaStart, foreground: palette.ctaInk, minHeight: 40))

                                        if let url = URL(string: order.checkoutURL), !order.checkoutURL.isEmpty {
                                            Button("重新打开") { openURL(url) }
                                                .buttonStyle(FlightDeckButtonStyle(background: palette.surface, foreground: palette.ink, minHeight: 40, borderColor: palette.borderStrong))
                                        }
                                    }

                                    Button("取消等待") { cloudAccount.clearActiveCheckoutOrder() }
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(palette.muted)
                                        .buttonStyle(.plain)
                                }
                                .padding(14)
                                .background(palette.amberSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(palette.stateCaution.opacity(0.5), lineWidth: 0.75))
                            }

                            if !epayOffers.isEmpty {
                                VStack(spacing: 8) {
                                    ForEach(epayOffers) { offer in
                                        let selected = offer.offerID == selectedOffer?.offerID
                                        let badgeText = offer.badge.isEmpty ? (offer.recommended ? "推荐" : "") : offer.badge
                                        let subText = offer.subtitle.isEmpty
                                            ? "\(offer.durationDays) 天有效期"
                                            : offer.subtitle
                                        Button {
                                            selectedOfferCode = offer.offerID
                                        } label: {
                                            HStack {
                                                VStack(alignment: .leading, spacing: 3) {
                                                    HStack(spacing: 6) {
                                                        Text(offer.title.isEmpty ? "\(offer.durationDays) 天 Pro" : offer.title)
                                                            .font(.system(size: 15, weight: .semibold))
                                                            .foregroundStyle(palette.ink)
                                                        if !badgeText.isEmpty {
                                                            FlightDeckStatePill(badgeText, tone: .ok, palette: palette)
                                                        }
                                                    }
                                                    Text(subText)
                                                        .font(.system(size: 12).monospacedDigit())
                                                        .foregroundStyle(palette.muted)
                                                }
                                                Spacer()
                                                VStack(alignment: .trailing, spacing: 1) {
                                                    Text(offer.displayPriceYuan)
                                                        .font(.system(size: 22, weight: .bold).monospacedDigit())
                                                        .foregroundStyle(palette.ink)
                                                    if let orig = offer.displayOriginalYuan {
                                                        Text(orig)
                                                            .font(.system(size: 11.5).monospacedDigit())
                                                            .strikethrough()
                                                            .foregroundStyle(palette.tertiary)
                                                    }
                                                }
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 13)
                                            .background(selected ? palette.indigoSoft : palette.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .strokeBorder(selected ? palette.selectedViolet : palette.border, lineWidth: selected ? 1.5 : 0.75)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                // Method selector pill
                                HStack(spacing: 3) {
                                    ForEach(availableMethods, id: \.self) { method in
                                        let selected = selectedMethod == method
                                        Button {
                                            selectedMethod = method
                                        } label: {
                                            Text(method == "alipay" ? "支付宝" : (method == "wxpay" ? "微信支付" : method.uppercased()))
                                                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                                .foregroundStyle(selected ? palette.ink : palette.muted)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 34)
                                                .background(selected ? palette.surface : .clear, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(3)
                                .background(palette.tabWell, in: Capsule())

                                Button {
                                    guard let offer = selectedOffer else { return }
                                    Task {
                                        if let order = await cloudAccount.createEpayOrder(offerID: offer.offerID, paymentMethod: selectedMethod),
                                           let url = URL(string: order.checkoutURL), !order.checkoutURL.isEmpty {
                                            openURL(url)
                                            if await cloudAccount.pollOrderPaid(orderID: order.orderID) {
                                                onDismiss()
                                            }
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        if cloudAccount.isBusy {
                                            ProgressView().tint(palette.ctaInk)
                                        } else {
                                            Image(systemName: "bolt.fill")
                                        }
                                        Text(selectedOffer.map { "立即支付 \($0.displayPriceYuan)" } ?? "立即开通 Pro")
                                            .monospacedDigit()
                                    }
                                }
                                .buttonStyle(FlightDeckButtonStyle(background: palette.ctaStart, foreground: palette.ctaInk))
                                .disabled(selectedOffer == nil || cloudAccount.isBusy)
                            }

                            if let status = cloudAccount.statusBanner, !status.isEmpty {
                                Text(status).font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.stateOk)
                            }
                            if let err = cloudAccount.errorMessage, !err.isEmpty {
                                Text(err).font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.stateAlert)
                            }

                            if !epayOffers.isEmpty {
                                Rectangle().fill(palette.border).frame(height: 0.5)
                                HStack {
                                    Button(showRedeemInput ? "收起兑换码" : "使用兑换码激活") {
                                        showRedeemInput.toggle()
                                    }
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.muted)
                                    .buttonStyle(.plain)
                                    Spacer()
                                    Button("刷新权益") {
                                        Task { await cloudAccount.refreshAll() }
                                    }
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.muted)
                                    .buttonStyle(.plain)
                                }
                            }

                            if showRedeemInput || epayOffers.isEmpty {
                                VStack(spacing: 10) {
                                    HStack(spacing: 8) {
                                        TextField("输入或粘贴 Pro 兑换码", text: $redeemCode)
                                            .textInputAutocapitalization(.characters)
                                            .autocorrectionDisabled()
                                            .font(.system(size: 14, weight: .medium, design: .monospaced))
                                            .foregroundStyle(palette.ink)
                                        Button {
                                            if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
                                                redeemCode = pasted
                                            }
                                        } label: {
                                            Image(systemName: "doc.on.clipboard")
                                                .font(.system(size: 14))
                                                .foregroundStyle(palette.muted)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 44)
                                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 0.75))

                                    Button("验证并激活 Pro") {
                                        let code = redeemCode
                                        Task {
                                            if await cloudAccount.redeemCode(code) {
                                                redeemCode = ""
                                            }
                                        }
                                    }
                                    .buttonStyle(FlightDeckButtonStyle(background: palette.ctaStart, foreground: palette.ctaInk, minHeight: 42))
                                    .disabled(redeemCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cloudAccount.isBusy)

                                    if epayOffers.isEmpty {
                                        HStack {
                                            Spacer()
                                            Button("刷新权益状态") {
                                                Task { await cloudAccount.refreshAll() }
                                            }
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(palette.muted)
                                            .buttonStyle(.plain)
                                            Spacer()
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 28)
                    }
                }
            }
        }
        .task {
            await cloudAccount.fetchOffers()
            if selectedOfferCode.isEmpty {
                selectedOfferCode = epayOffers.first(where: \.recommended)?.offerID
                    ?? epayOffers.first(where: { $0.durationDays >= 300 })?.offerID
                    ?? epayOffers.first?.offerID ?? ""
            }
            if !availableMethods.contains(selectedMethod), let first = availableMethods.first {
                selectedMethod = first
            }
        }
    }
}
