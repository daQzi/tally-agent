import AppKit
import DingPinCore
import SwiftUI

struct CapsuleAlertPeekView: View {
    let event: ObservationEvent
    let bundleID: String
    let unreadCount: Int
    let edge: CapsuleDockEdge
    let material: StudioCapsuleMaterial
    let sizePreset: StudioCapsuleSizePreset
    let onVisit: () -> Void
    let onMarkRead: () -> Void
    let onHoverChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool {
        material == .adaptivePlate ? ThemeManager.shared.effectiveIsDark(systemScheme: colorScheme) : true
    }
    private var paper: BrushedReelTokens.Palette { isDark ? BrushedReelTokens.dark : BrushedReelTokens.light }
    private var metrics: CapsuleSizeMetrics { sizePreset.metrics }

    private var primaryInk: Color {
        material == .adaptivePlate && !isDark ? paper.ink : paper.readout
    }

    private var secondaryInk: Color {
        material == .adaptivePlate && !isDark ? paper.label : Color(red: 0.78, green: 0.80, blue: 0.83)
    }

    private var borderStroke: Color {
        material == .adaptivePlate && !isDark ? paper.engraveDark.opacity(0.6) : Color.white.opacity(0.16)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .center, spacing: 9) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if !bundleID.isEmpty, let icon = AppIconCache.shared.icon(pid: nil, bundleID: bundleID) {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(paper.signal.opacity(0.20))
                            .overlay(
                                Image(systemName: "bell.badge.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(paper.signal)
                            )
                    }
                }
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Circle()
                    .fill(paper.signal)
                    .frame(width: 7, height: 7)
                    .offset(x: 2, y: -2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(event.source)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(primaryInk)
                        .lineLimit(1)

                    Text(timeLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(secondaryInk.opacity(0.85))
                        .lineLimit(1)

                    if unreadCount > 1 {
                        Text("+\(unreadCount - 1)")
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(paper.signal, in: Capsule())
                    }
                }

                Text(event.displayText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onMarkRead) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(primaryInk)
                    .frame(width: 22, height: 22)
                    .background(primaryInk.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(borderStroke, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .help("标记这条提醒为已读")
            .accessibilityLabel("标记已读")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: metrics.alertCardWidth)
        .frame(minHeight: metrics.alertCardHeight)
        .background {
            switch material {
            case .brushedStrip:
                shape.fill(paper.strip)
            case .frostedGlass:
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(Color.black.opacity(0.32)))
            case .adaptivePlate:
                shape.fill(isDark ? paper.stripRaised : paper.plateTop)
            }
        }
        .overlay(
            shape.strokeBorder(borderStroke, lineWidth: 0.85)
        )
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
        .contentShape(shape)
        .onTapGesture(perform: onVisit)
        .onHover(perform: onHoverChanged)
        .help("点击直达原窗口 · \(event.source)")
    }

    private var timeLabel: String {
        if abs(event.at.timeIntervalSinceNow) < 45 {
            return "刚刚"
        }
        return event.at.formatted(date: .omitted, time: .shortened)
    }
}
