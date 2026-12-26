import AppKit
import DingPinCore
import SwiftUI
import TallySharedUI

/// Slim single-line capsule alert toast (228–256 × 34–38pt).
/// Tap anywhere to jump directly to the originating session and clear; tap `×` to dismiss.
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private var paper: BrushedReelTokens.Palette { BrushedReelTokens.dark }
    private var metrics: CapsuleSizeMetrics { sizePreset.metrics }

    private var compactLabel: String {
        let project = (event.projectName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !project.isEmpty && project.caseInsensitiveCompare(event.source) != .orderedSame {
            return "\(event.source) · \(project)"
        }
        return event.source
    }

    private var compactDetail: String {
        let raw = event.displayText
            .replacingOccurrences(of: "[\(event.source)]", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? event.source : raw
    }

    var body: some View {
        let width = max(228, metrics.alertCardWidth)
        let height = max(34, metrics.alertCardHeight)

        HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(paper.stateAlert.opacity(0.32))
                    .frame(width: 14, height: 14)
                Circle()
                    .fill(paper.stateAlert)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.1))
                    .frame(width: 7, height: 7)
            }

            Text(compactLabel)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .layoutPriority(1)

            Text(compactDetail)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(paper.readoutDim)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 2)

            if unreadCount > 1 {
                Text("+\(unreadCount - 1)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(paper.stateAlert, in: Capsule())
            }

            Button(action: onMarkRead) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(paper.readoutDim)
                    .frame(width: 20, height: 20)
                    .background(paper.stagePanel, in: Circle())
            }
            .buttonStyle(.plain)
            .help("忽略")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .frame(width: width, height: height, alignment: .leading)
        .background(paper.stageBg, in: Capsule())
        .overlay(Capsule().strokeBorder(paper.stageHairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
        .scaleEffect(appeared ? 1.0 : 0.88)
        .opacity(appeared ? 1.0 : 0.0)
        .contentShape(Capsule())
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.68)) {
                    appeared = true
                }
            }
        }
        .onTapGesture(perform: onVisit)
        .onHover(perform: onHoverChanged)
        .help("点击定位到会话 · \(compactLabel)")
    }
}
