import AppKit
import DingPinCore
import SwiftUI

public struct NotchWatchItem: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let subtitle: String
    public let severity: WatchAlertSeverity?
    public let latestSnapshotURL: URL?
}

@Observable
@MainActor
final class NotchWatchHUDModel {
    var items: [NotchWatchItem] = []
    var isExpanded: Bool = false
    var hasHardwareNotch: Bool = false
    var decodedThumbnails: [URL: NSImage] = [:]
}

/// Optional MacBook Notch Dynamic Island watch HUD (auto-falls back to top-center Liquid Glass pill on non-notch screens).
@MainActor
public final class NotchWatchHUDController {
    private var panel: NotchWatchFloatingPanel?
    private let model = NotchWatchHUDModel()
    private var isEnabled = false
    private var stealthEnabled = false
    private var collapseTask: Task<Void, Never>?

    public var onPopPin: ((UUID) -> Void)?
    public var onLocatePin: ((UUID) -> Void)?
    public var onAcknowledgeAlert: ((UUID) -> Void)?

    public func update(items: [NotchWatchItem], enabled: Bool, stealthEnabled: Bool) {
        self.isEnabled = enabled
        self.stealthEnabled = stealthEnabled
        model.items = items

        guard enabled else {
            teardown()
            return
        }

        if panel == nil {
            createPanel()
        }
        panel?.sharingType = stealthEnabled ? .none : .readOnly
        relayout(animated: false)
        panel?.orderFrontRegardless()
        if model.isExpanded {
            refreshThumbnailsAsync()
        }
    }

    private func refreshThumbnailsAsync() {
        let urls = model.items.compactMap(\.latestSnapshotURL)
        let activeSet = Set(urls)
        for existing in Array(model.decodedThumbnails.keys) where !activeSet.contains(existing) {
            model.decodedThumbnails.removeValue(forKey: existing)
        }
        let missing = urls.filter { model.decodedThumbnails[$0] == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            var loaded: [URL: NSImage] = [:]
            for url in missing {
                if let img = NSImage(contentsOf: url) {
                    loaded[url] = img
                }
            }
            guard !loaded.isEmpty else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                for (u, img) in loaded {
                    self.model.decodedThumbnails[u] = img
                }
            }
        }
    }

    public func setStealthEnabled(_ stealth: Bool) {
        stealthEnabled = stealth
        panel?.sharingType = stealth ? .none : .readOnly
    }

    public func teardown() {
        collapseTask?.cancel()
        collapseTask = nil
        model.isExpanded = false
        panel?.close()
        panel = nil
    }

    private func createPanel() {
        let p = NotchWatchFloatingPanel()
        p.sharingType = stealthEnabled ? .none : .readOnly
        p.onHoverChanged = { [weak self] hovering in
            self?.handleHoverChanged(hovering)
        }
        let view = NotchWatchHUDView(
            model: model,
            onPopPin: { [weak self] id in self?.onPopPin?(id) },
            onLocatePin: { [weak self] id in self?.onLocatePin?(id) },
            onAcknowledge: { [weak self] id in self?.onAcknowledgeAlert?(id) }
        )
        let hosting = FirstMouseHostingView(rootView: view, sizingOptions: [])
        p.contentView = hosting
        p.installTrackingBoundsOnce()
        panel = p
    }

    private func handleHoverChanged(_ hovering: Bool) {
        if hovering {
            collapseTask?.cancel()
            collapseTask = nil
            if !model.isExpanded {
                model.isExpanded = true
                refreshThumbnailsAsync()
                relayout(animated: true)
            }
            return
        }

        collapseTask?.cancel()
        collapseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled, let panel = self.panel else { return }
            let mouse = NSEvent.mouseLocation
            // Keep expanded if pointer is still inside (with 14pt hysteresis margin)
            guard !panel.frame.insetBy(dx: -14, dy: -14).contains(mouse) else { return }
            if self.model.isExpanded {
                self.model.isExpanded = false
                self.relayout(animated: true)
            }
        }
    }

    private func relayout(animated: Bool) {
        guard isEnabled, let panel, let screen = NSScreen.main else { return }
        let layout = NotchGeometryCalculator.computeHUDLayout(
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxTopLeft: screen.auxiliaryTopLeftArea,
            auxTopRight: screen.auxiliaryTopRightArea,
            isExpanded: model.isExpanded,
            itemCount: model.items.count
        )
        model.hasHardwareNotch = layout.hasHardwareNotch

        let cur = panel.frame
        let target = layout.panelFrame
        if abs(cur.origin.x - target.origin.x) < 1 &&
           abs(cur.origin.y - target.origin.y) < 1 &&
           abs(cur.size.width - target.size.width) < 1 &&
           abs(cur.size.height - target.size.height) < 1 {
            return
        }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true, animate: false)
        }
    }
}

@MainActor
private final class NotchWatchFloatingPanel: NSPanel {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    init() {
        super.init(
            contentRect: CGRect(x: 600, y: 860, width: 228, height: 30),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func installTrackingBoundsOnce() {
        guard let view = contentView, trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        view.addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

private struct NotchWatchHUDView: View {
    var model: NotchWatchHUDModel
    let onPopPin: (UUID) -> Void
    let onLocatePin: (UUID) -> Void
    let onAcknowledge: (UUID) -> Void

    private var activeAlertCount: Int {
        model.items.filter { $0.severity != nil }.count
    }

    private var palette: PrismPalette { ThemeManager.shared.palette }

    private var accentBorderStyle: AnyShapeStyle {
        if model.items.contains(where: { $0.severity == .critical }) { return AnyShapeStyle(Color.red.opacity(0.9)) }
        if model.items.contains(where: { $0.severity == .warning }) { return AnyShapeStyle(Color.orange.opacity(0.9)) }
        if model.items.contains(where: { $0.severity == .success }) { return AnyShapeStyle(Color.green.opacity(0.85)) }
        return AnyShapeStyle(palette.specularRimGradient)
    }

    var body: some View {
        VStack(spacing: 8) {
            // Compact bar aligned to hardware notch or top-center pill
            HStack(spacing: 8) {
                BreathingDotView(
                    color: activeAlertCount > 0 ? Color.orange : (model.items.isEmpty ? Color.secondary : Color.green),
                    size: 7,
                    isPulsing: activeAlertCount > 0
                )

                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.darkSurfaceHighlight)

                Text("Tally")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)

                Spacer()

                if activeAlertCount > 0 {
                    Text("\(activeAlertCount) 条提醒")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.85), in: Capsule())
                        .contentTransition(.numericText())
                } else {
                    Text("\(model.items.count) 个关注")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.76))
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)

            if model.isExpanded {
                Divider()
                    .overlay(Color.white.opacity(0.18))

                if model.items.isEmpty {
                    Text("暂无关注，点新对话开始")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                } else {
                    VStack(spacing: 6) {
                        ForEach(model.items.prefix(6)) { item in
                            HStack(spacing: 8) {
                                if let thumbURL = item.latestSnapshotURL, let img = model.decodedThumbnails[thumbURL] {
                                    Image(nsImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 44, height: 28)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                } else {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.white.opacity(0.08))
                                        .frame(width: 44, height: 28)
                                        .overlay(
                                            Image(systemName: "macwindow")
                                                .font(.system(size: 12))
                                                .foregroundStyle(.white.opacity(0.6))
                                        )
                                }

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .lineLimit(1)
                                }

                                Spacer()

                                if item.severity != nil {
                                    Button("知道了") { onAcknowledge(item.id) }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.mini)
                                        .help("清除此监控的当前提醒")
                                }

                                Button { onPopPin(item.id) } label: {
                                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 10))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .help("在桌面显示监控预览")

                                Button { onLocatePin(item.id) } label: {
                                    Image(systemName: "arrow.up.forward.app")
                                        .font(.system(size: 10))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .help("打开并置顶原窗口")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: model.hasHardwareNotch ? 16 : 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: model.hasHardwareNotch ? 16 : 14, style: .continuous)
                .strokeBorder(accentBorderStyle, lineWidth: activeAlertCount > 0 ? 1.5 : 0.85)
        )
        .environment(\.colorScheme, .dark)
    }
}
