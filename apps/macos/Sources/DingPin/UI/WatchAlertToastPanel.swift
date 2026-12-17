import AppKit
import DingPinCore
import SwiftUI

public struct WatchAlertToastItem: Identifiable, Sendable {
    public var id: UUID { alert.id }
    public let alert: WatchAlertEvent
    public let appName: String
    public let bundleID: String
    public let effectiveProfile: AppContextProfile
    public let snapshotImageURL: URL?

    public init(
        alert: WatchAlertEvent,
        appName: String,
        bundleID: String,
        effectiveProfile: AppContextProfile,
        snapshotImageURL: URL?
    ) {
        self.alert = alert
        self.appName = appName
        self.bundleID = bundleID
        self.effectiveProfile = effectiveProfile
        self.snapshotImageURL = snapshotImageURL
    }
}

@Observable
@MainActor
final class WatchAlertToastModel {
    var currentItem: WatchAlertToastItem?
    var queuedCount: Int = 0
    var isHovered: Bool = false
}

@MainActor
private final class WatchAlertFloatingPanel: NSPanel {
    var allowsKeyFocus: Bool = false
    var onHoverChanged: ((Bool) -> Void)?
    var onDidResignKey: (() -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 372, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
    }

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onDidResignKey?()
    }

    func installTrackingArea() {
        guard let root = contentView else { return }
        if let existing = hoverTrackingArea {
            root.removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: root.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        root.addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
}

/// Top-right global Screen Alert Card for Watch alerts (zero focus steal; click jumps to source App).
@MainActor
public final class WatchAlertToastController {
    private var panel: WatchAlertFloatingPanel?
    private let model = WatchAlertToastModel()
    private var queue: [WatchAlertToastItem] = []
    private var stealthEnabled = false
    private var measuredSize = CGSize(width: 372, height: 180)
    private var autoDismissTask: Task<Void, Never>?

    public var onExpandPin: ((UUID) -> Void)?
    public var onLocateSource: ((UUID) -> Void)?
    public var onDismiss: ((UUID) -> Void)?

    public init() {}

    public func setStealthEnabled(_ stealth: Bool) {
        stealthEnabled = stealth
        panel?.sharingType = stealth ? .none : .readOnly
    }

    public func show(_ item: WatchAlertToastItem) {
        if let current = model.currentItem, current.alert.pinID == item.alert.pinID {
            present(item)
            return
        }
        if model.currentItem == nil {
            present(item)
        } else {
            queue.removeAll { $0.alert.pinID == item.alert.pinID }
            queue.append(item)
            model.queuedCount = queue.count
        }
    }

    public func dismissForPin(_ pinID: UUID) {
        queue.removeAll { $0.alert.pinID == pinID }
        model.queuedCount = queue.count
        if model.currentItem?.alert.pinID == pinID {
            advanceOrClose()
        }
    }

    public func dismissAll() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        queue.removeAll()
        model.currentItem = nil
        model.queuedCount = 0
        panel?.orderOut(nil)
    }

    private func present(_ item: WatchAlertToastItem) {
        ensurePanel()
        autoDismissTask?.cancel()
        model.currentItem = item
        model.queuedCount = queue.count

        repositionPanel()
        panel?.orderFrontRegardless()
        scheduleAutoDismissIfNeeded(for: item)
    }

    private func advanceOrClose() {
        autoDismissTask?.cancel()
        if !queue.isEmpty {
            let next = queue.removeFirst()
            present(next)
        } else {
            model.currentItem = nil
            model.queuedCount = 0
            panel?.orderOut(nil)
        }
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = WatchAlertFloatingPanel()
        p.sharingType = stealthEnabled ? .none : .readOnly
        p.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            self.model.isHovered = hovering
            if hovering {
                self.autoDismissTask?.cancel()
            } else if let current = self.model.currentItem {
                self.scheduleAutoDismissIfNeeded(for: current)
            }
        }
        p.onDidResignKey = { [weak self] in
            self?.panel?.allowsKeyFocus = false
        }

        let view = WatchAlertToastView(
            model: model,
            onExpandPin: { [weak self] pinID in
                self?.onExpandPin?(pinID)
                self?.advanceOrClose()
            },
            onLocateSource: { [weak self] pinID in
                self?.onLocateSource?(pinID)
                self?.advanceOrClose()
            },
            onDismissCurrent: { [weak self] pinID in
                self?.onDismiss?(pinID)
                self?.advanceOrClose()
            },
            onSizeChanged: { [weak self] newSize in
                guard let self else { return }
                let next = CGSize(width: ceil(newSize.width), height: ceil(newSize.height))
                if abs(next.width - self.measuredSize.width) > 1 || abs(next.height - self.measuredSize.height) > 1 {
                    self.measuredSize = next
                    self.repositionPanel()
                }
            }
        )
        p.contentView = FirstMouseHostingView(rootView: view, sizingOptions: [])
        p.installTrackingArea()
        panel = p
    }

    private func scheduleAutoDismissIfNeeded(for item: WatchAlertToastItem) {
        autoDismissTask?.cancel()
        guard item.alert.severity == .info || item.alert.severity == .success else { return }
        guard !model.isHovered else { return }
        let targetID = item.id
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled else { return }
            if self.model.currentItem?.id == targetID && !self.model.isHovered {
                self.advanceOrClose()
            }
        }
    }

    private func repositionPanel() {
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(384, max(352, measuredSize.width))
        let h = min(520, max(120, measuredSize.height))
        let target = CGRect(
            x: (visible.maxX - w - 16).rounded(),
            y: (visible.maxY - h - 16).rounded(),
            width: w,
            height: h
        )
        if panel.frame != target {
            panel.setFrame(target, display: true)
            panel.installTrackingArea()
        }
    }
}

private struct WatchAlertToastView: View {
    @Bindable var model: WatchAlertToastModel
    let onExpandPin: (UUID) -> Void
    let onLocateSource: (UUID) -> Void
    let onDismissCurrent: (UUID) -> Void
    let onSizeChanged: (CGSize) -> Void

    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        Group {
            if let item = model.currentItem {
                let accent = color(for: item.alert.severity)
                VStack(alignment: .leading, spacing: 9) {
                    // Header
                    HStack(spacing: 7) {
                        if let icon = AppIconCache.shared.icon(pid: nil, bundleID: item.bundleID) {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        } else {
                            BreathingDotView(color: accent, size: 8, isPulsing: true)
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(item.alert.headline)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if model.queuedCount > 0 {
                                    Text("+\(model.queuedCount)")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(accent.opacity(0.65), in: Capsule())
                                }
                            }
                            Text("\(item.appName) · \(item.alert.aiSummary?.isEmpty == false ? "AI 辅助盯屏提醒" : "盯屏实时提醒")")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Button {
                            onDismissCurrent(item.alert.pinID)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.78))
                                .frame(width: 20, height: 20)
                                .background(Color.white.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    // Snapshot preview if captured
                    if let snapURL = item.snapshotImageURL, let img = NSImage(contentsOf: snapURL) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                            )
                            .onTapGesture {
                                onExpandPin(item.alert.pinID)
                            }
                    }

                    // Summary / OCR snippet
                    let bodyText = (item.alert.aiSummary?.isEmpty == false)
                        ? (item.alert.aiSummary ?? "")
                        : item.alert.ocrExcerpt
                    if !bodyText.isEmpty {
                        Text(bodyText)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Footer Controls: Pure Watch / AI Watch reminder only (locate source or dismiss)
                    HStack(spacing: 6) {
                        Button("跳回原 App") {
                            onLocateSource(item.alert.pinID)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.borderedProminent)

                        Spacer()

                        Button(model.queuedCount > 0 ? "下一条" : "知道了") {
                            onDismissCurrent(item.alert.pinID)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                    }
                }
                .padding(12)
                .frame(width: 364)
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.42)))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(accent.opacity(0.70), lineWidth: 1.1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .onTapGesture {
                    onLocateSource(item.alert.pinID)
                }
                .padding(2)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                    onSizeChanged(newSize)
                }
                .environment(\.colorScheme, .dark)
            }
        }
    }

    private func color(for severity: WatchAlertSeverity) -> Color {
        switch severity {
        case .critical: return .red
        case .warning: return .orange
        case .success: return .green
        case .info: return .blue
        }
    }
}
