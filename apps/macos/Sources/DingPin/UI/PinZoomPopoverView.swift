import DingPinCore
import SwiftUI

/// macOS Sequoia-inspired glass popover anchored below the top-left Green (`🟢`) traffic light,
/// providing screen-half snap presets, pin size presets, and 1.0x~3.0x optical canvas zoom.
struct PinZoomPopoverView: View {
    var model: PinPanelHUDModel
    var onSelectSnapPreset: (WindowSnapPreset) -> Void = { _ in }
    var onSelectOpticalScale: (CGFloat) -> Void = { _ in }
    var onDockToEdge: () -> Void = {}
    var onClose: () -> Void = {}
    var onPreferredSizeChanged: (CGSize) -> Void = { _ in }

    private var palette: PrismPalette { ThemeManager.shared.palette }
    private let popoverWidth: CGFloat = 248

    var body: some View {
        let clampedCaretOffset = min(max(24.0, model.zoomPopoverCaretOffsetX), popoverWidth - 24.0)

        VStack(alignment: .leading, spacing: 0) {
            // Top triangular pointer caret aimed straight at the Green traffic light
            Canvas { ctx, size in
                var p = Path()
                p.move(to: CGPoint(x: clampedCaretOffset - 7, y: size.height))
                p.addLine(to: CGPoint(x: clampedCaretOffset, y: 1))
                p.addLine(to: CGPoint(x: clampedCaretOffset + 7, y: size.height))
                p.closeSubpath()
                ctx.fill(p, with: .color(Color(white: 0.14).opacity(0.92)))
                var rim = Path()
                rim.move(to: CGPoint(x: clampedCaretOffset - 7, y: size.height))
                rim.addLine(to: CGPoint(x: clampedCaretOffset, y: 1))
                rim.addLine(to: CGPoint(x: clampedCaretOffset + 7, y: size.height))
                ctx.stroke(rim, with: .color(Color.white.opacity(0.22)), lineWidth: 0.85)
            }
            .frame(width: popoverWidth, height: 7)

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("移动与调整大小")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))

                    HStack(spacing: 6) {
                        SnapWireframeTile(title: "左半屏", layout: .leftHalf, active: false) {
                            onSelectSnapPreset(.leftHalf)
                        }
                        SnapWireframeTile(title: "右半屏", layout: .rightHalf, active: false) {
                            onSelectSnapPreset(.rightHalf)
                        }
                        SnapWireframeTile(title: "上半屏", layout: .topHalf, active: false) {
                            onSelectSnapPreset(.topHalf)
                        }
                        SnapWireframeTile(title: "下半屏", layout: .bottomHalf, active: false) {
                            onSelectSnapPreset(.bottomHalf)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("预览大小")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))

                    HStack(spacing: 6) {
                        SnapWireframeTile(title: "小窗", layout: .compactSmall, active: false) {
                            onSelectSnapPreset(.compactSmall)
                        }
                        SnapWireframeTile(title: "中窗", layout: .standardMedium, active: false) {
                            onSelectSnapPreset(.standardMedium)
                        }
                        SnapWireframeTile(title: "1.8×大", layout: .largeZoom, active: model.isZoomed) {
                            onSelectSnapPreset(.largeZoom)
                        }
                        SnapWireframeTile(title: "还原", layout: .restoreOriginal, active: false) {
                            onSelectSnapPreset(.restoreOriginal)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("画面局部放大")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))

                    HStack(spacing: 5) {
                        ForEach([1.0, 1.5, 2.0, 3.0], id: \.self) { scale in
                            let isSelected = abs(Double(model.opticalZoomScale) - scale) < 0.12
                            Button {
                                onSelectOpticalScale(CGFloat(scale))
                            } label: {
                                Text(String(format: "%.1f×", scale))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(isSelected ? 1.0 : 0.78))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(isSelected ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(Color.white.opacity(0.08)))
                                    )
                            }
                            .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
                        }
                    }
                }

                Divider()
                    .overlay(Color.white.opacity(0.12))

                HStack(spacing: 6) {
                    Button {
                        onDockToEdge()
                    } label: {
                        Label("缩边停靠", systemImage: "sidebar.right")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(TactilePressButtonStyle(pressedScale: 0.95))

                    Button {
                        onClose()
                    } label: {
                        Label("停止监控", systemImage: "xmark.circle")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.red.opacity(0.92))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(TactilePressButtonStyle(pressedScale: 0.95))
                }
            }
            .padding(11)
            .frame(width: popoverWidth)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.black.opacity(0.38))
                    )
            }
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.specularRimGradient, lineWidth: 0.9)
            )
        }
        .padding(2)
        .fixedSize(horizontal: true, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            onPreferredSizeChanged(newSize)
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct SnapWireframeTile: View {
    let title: String
    let layout: WindowSnapPreset
    let active: Bool
    let action: () -> Void

    @State private var isHovered = false
    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                WireframeGlyph(layout: layout, highlighted: active || isHovered)
                    .frame(width: 28, height: 19)
                Text(title)
                    .font(.system(size: 9.5, weight: active ? .bold : .medium))
                    .foregroundStyle(.white.opacity(active || isHovered ? 1.0 : 0.78))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? AnyShapeStyle(palette.softFill) : AnyShapeStyle(Color.white.opacity(isHovered ? 0.14 : 0.06)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? palette.accentStart.opacity(0.85) : Color.white.opacity(0.10), lineWidth: 0.85)
            )
        }
        .buttonStyle(TactilePressButtonStyle(pressedScale: 0.94))
        .onHover { isHovered = $0 }
    }
}

private struct WireframeGlyph: View {
    let layout: WindowSnapPreset
    let highlighted: Bool

    var body: some View {
        let fillColor = highlighted ? Color.white : Color.white.opacity(0.82)
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let inset: CGFloat = 2.5
            let innerW = w - inset * 2
            let innerH = h - inset * 2

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(Color.white.opacity(highlighted ? 0.92 : 0.62), lineWidth: 1.3)

                Group {
                    switch layout {
                    case .leftHalf:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW * 0.52, height: innerH)
                            .offset(x: inset, y: inset)
                    case .rightHalf:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW * 0.52, height: innerH)
                            .offset(x: inset + innerW * 0.48, y: inset)
                    case .topHalf:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW, height: innerH * 0.52)
                            .offset(x: inset, y: inset)
                    case .bottomHalf:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW, height: innerH * 0.52)
                            .offset(x: inset, y: inset + innerH * 0.48)
                    case .compactSmall:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW * 0.48, height: innerH * 0.58)
                            .offset(x: inset + innerW * 0.26, y: inset + innerH * 0.21)
                    case .standardMedium:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW * 0.72, height: innerH * 0.76)
                            .offset(x: inset + innerW * 0.14, y: inset + innerH * 0.12)
                    case .largeZoom:
                        RoundedRectangle(cornerRadius: 1.8)
                            .fill(fillColor)
                            .frame(width: innerW, height: innerH)
                            .offset(x: inset, y: inset)
                    case .restoreOriginal:
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(fillColor)
                            .frame(width: w, height: h)
                    }
                }
            }
        }
    }
}
