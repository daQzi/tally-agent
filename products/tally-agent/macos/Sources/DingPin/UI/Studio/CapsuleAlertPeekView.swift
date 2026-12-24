import TallySharedUI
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

    private var paper: BrushedReelTokens.Palette { BrushedReelTokens.dark }
    private var metrics: CapsuleSizeMetrics { sizePreset.metrics }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(paper.signal)
                    .frame(width: 7, height: 7)
                Text(event.source)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(paper.readout)
                    .lineLimit(1)
                Text(timeLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(paper.readoutDim)
                    .lineLimit(1)
                Spacer()
                if unreadCount > 1 {
                    Text("+\(unreadCount - 1)")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(paper.signal, in: Capsule())
                }
            }

            Text(event.displayText)
                .font(.system(size: 13, weight: .medium, design: .serif))
                .foregroundStyle(paper.readout)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            HStack(spacing: 8) {
                Button("已读", action: onMarkRead)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(paper.readout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(paper.stripRaised, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))

                Button("跳回原窗口", action: onVisit)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(paper.strip)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(paper.readout, in: Capsule())
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: max(280, metrics.alertCardWidth), alignment: .leading)
        .background(shape.fill(paper.strip))
        .overlay(shape.strokeBorder(paper.signal.opacity(0.55), lineWidth: 0.85))
        .shadow(color: .black.opacity(0.32), radius: 14, y: 5)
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
