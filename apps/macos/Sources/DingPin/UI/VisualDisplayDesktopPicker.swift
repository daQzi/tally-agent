import AppKit
import DingPinCore
import Foundation
@preconcurrency import ScreenCaptureKit
import SwiftUI

public enum VisualScreenPickerMode: Sendable {
    case display
    case desktop

    public var modalTitle: String {
        switch self {
        case .display: return "选择显示器"
        case .desktop: return "选择桌面"
        }
    }
}

public struct VisualScreenCandidate: Identifiable, @unchecked Sendable {
    public let id: CGDirectDisplayID
    public let display: SCDisplay
    public let localizedName: String
    public let subtitle: String
    public let thumbnail: NSImage?
    public let desktopWindowIDs: [UInt32]
    public let windowCount: Int
}

@Observable
@MainActor
private final class VisualScreenPickerModel {
    var mode: VisualScreenPickerMode = .display
    var candidates: [VisualScreenCandidate] = []
    var selectedIndex: Int = 0
    var isLoading: Bool = true
}

@MainActor
private final class VisualScreenPickerPanel: NSPanel {
    var onCancelKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancelKey?()
    }
}

/// iFloat-inspired frosted visual picker modal for selecting a Display (`选择显示器`)
/// or pinning the current Desktop's window set (`选择桌面 · 不随桌面切换`).
@MainActor
public final class VisualDisplayDesktopPickerController: NSObject, NSWindowDelegate {
    private var panel: VisualScreenPickerPanel?
    private let model = VisualScreenPickerModel()
    nonisolated(unsafe) private var keyMonitor: Any?

    private var onConfirmDisplay: ((SCDisplay, String) -> Void)?
    private var onConfirmDesktop: ((SCDisplay, String, [UInt32]) -> Void)?
    private var onCancel: (() -> Void)?

    public func show(
        mode: VisualScreenPickerMode,
        onConfirmDisplay: @escaping (SCDisplay, String) -> Void = { _, _ in },
        onConfirmDesktop: @escaping (SCDisplay, String, [UInt32]) -> Void = { _, _, _ in },
        onCancel: @escaping () -> Void = {}
    ) {
        close(notifyCancel: false)

        self.onConfirmDisplay = onConfirmDisplay
        self.onConfirmDesktop = onConfirmDesktop
        self.onCancel = onCancel

        model.mode = mode
        model.candidates = []
        model.selectedIndex = 0
        model.isLoading = true

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = targetScreen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let screenCount = max(1, NSScreen.screens.count)
        let panelWidth: CGFloat = min(visible.width - 48, screenCount > 1 ? 680 : 440)
        let panelHeight: CGFloat = 356
        let origin = CGPoint(
            x: (visible.midX - panelWidth / 2.0).rounded(),
            y: (visible.midY - panelHeight / 2.0).rounded()
        )
        let panelFrame = CGRect(origin: origin, size: CGSize(width: panelWidth, height: panelHeight))

        let rootView = VisualScreenPickerRootView(
            model: model,
            onSelectIndex: { [weak self] idx in
                self?.model.selectedIndex = idx
            },
            onConfirmIndex: { [weak self] idx in
                self?.model.selectedIndex = idx
                self?.confirmSelection()
            },
            onConfirmCurrent: { [weak self] in
                self?.confirmSelection()
            },
            onClose: { [weak self] in
                self?.close(notifyCancel: true)
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = CGRect(origin: .zero, size: panelFrame.size)
        hosting.autoresizingMask = [.width, .height]

        let created = VisualScreenPickerPanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .modalPanel
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.becomesKeyOnlyIfNeeded = false
        created.appearance = ThemeManager.shared.preferredNSAppearance
        created.delegate = self
        created.contentView = hosting
        created.onCancelKey = { [weak self] in
            self?.close(notifyCancel: true)
        }

        panel = created
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)

        Task { @MainActor [weak self] in
            await self?.loadCandidates(mode: mode)
        }
    }

    public func close() {
        close(notifyCancel: false)
    }

    private func close(notifyCancel: Bool) {
        removeKeyMonitor()
        let cancelHandler = notifyCancel ? onCancel : nil
        onConfirmDisplay = nil
        onConfirmDesktop = nil
        onCancel = nil

        if let panel {
            panel.delegate = nil
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panel = nil
        cancelHandler?()
    }

    public func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        onConfirmDisplay = nil
        onConfirmDesktop = nil
        onCancel = nil
        panel = nil
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel != nil else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.close(notifyCancel: true)
                return nil
            case 36, 76: // Return / Enter
                self.confirmSelection()
                return nil
            case 123: // Left arrow
                if !self.model.candidates.isEmpty {
                    self.model.selectedIndex = max(0, self.model.selectedIndex - 1)
                }
                return nil
            case 124: // Right arrow
                if !self.model.candidates.isEmpty {
                    self.model.selectedIndex = min(self.model.candidates.count - 1, self.model.selectedIndex + 1)
                }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func confirmSelection() {
        guard !model.candidates.isEmpty else { return }
        let idx = min(max(0, model.selectedIndex), model.candidates.count - 1)
        let selected = model.candidates[idx]
        let displayHandler = onConfirmDisplay
        let desktopHandler = onConfirmDesktop
        let mode = model.mode
        close(notifyCancel: false)

        switch mode {
        case .display:
            displayHandler?(selected.display, selected.localizedName)
        case .desktop:
            desktopHandler?(selected.display, selected.localizedName, selected.desktopWindowIDs)
        }
    }

    private func loadCandidates(mode: VisualScreenPickerMode) async {
        let screensByID = Dictionary(
            NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, NSScreen)? in
                guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                return (num.uint32Value, screen)
            },
            uniquingKeysWith: { first, _ in first }
        )

        guard let snapshot = try? await WindowDiscovery.fetchShareableTargets(onScreenOnly: true) else {
            model.isLoading = false
            return
        }
        guard panel != nil else { return }

        let excludedApps = snapshot.ownApplication.map { [$0] } ?? []
        var built: [VisualScreenCandidate] = []

        for (index, display) in snapshot.displays.enumerated() {
            let localized = screensByID[display.displayID]?.localizedName ?? "显示器 #\(display.displayID)"
            let desktopWindowIDs = snapshot.windows
                .filter { $0.isOnScreen && $0.frame.intersects(display.frame) }
                .map(\.windowID)

            let subtitle: String = {
                switch mode {
                case .display:
                    return "\(display.width) × \(display.height)"
                case .desktop:
                    return "桌面 \(index + 1) · \(desktopWindowIDs.count) 个当前窗口"
                }
            }()

            let filter: SCContentFilter
            if mode == .desktop, !desktopWindowIDs.isEmpty {
                let included = desktopWindowIDs.compactMap { snapshot.rawWindowsByID[$0] }
                if !included.isEmpty {
                    filter = SCContentFilter(display: display, including: included)
                } else {
                    filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
                }
            } else {
                filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            }

            let config = SCStreamConfiguration()
            let aspect = CGFloat(display.height) / max(1.0, CGFloat(display.width))
            config.width = 560
            config.height = max(200, Int((560.0 * aspect).rounded()))
            config.showsCursor = false

            var thumbnailImage: NSImage?
            if let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                thumbnailImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }

            built.append(
                VisualScreenCandidate(
                    id: display.displayID,
                    display: display,
                    localizedName: localized,
                    subtitle: subtitle,
                    thumbnail: thumbnailImage,
                    desktopWindowIDs: desktopWindowIDs,
                    windowCount: desktopWindowIDs.count
                )
            )
        }

        guard panel != nil else { return }
        model.candidates = built
        if let mainID = (NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let mainIdx = built.firstIndex(where: { $0.display.displayID == mainID }) {
            model.selectedIndex = mainIdx
        } else {
            model.selectedIndex = 0
        }
        model.isLoading = false
    }
}

private struct VisualScreenPickerRootView: View {
    @Bindable var model: VisualScreenPickerModel
    var onSelectIndex: (Int) -> Void
    var onConfirmIndex: (Int) -> Void
    var onConfirmCurrent: () -> Void
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var palette: PrismPalette {
        ThemeManager.shared.resolvedPalette(for: colorScheme)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(model.mode.modalTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.homeMuted)
                        .frame(width: 26, height: 26)
                        .background(palette.homeInk.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("关闭 (Esc)")
            }

            if model.isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在捕获画面预览…")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.candidates.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "display.trianglebadge.exclamationmark")
                        .font(.system(size: 26))
                        .foregroundStyle(palette.homeMuted)
                    Text("未能获取可用屏幕或桌面内容")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.homeInk)
                    Text("请确认已在系统设置中授予 Tally「屏幕录制」权限")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(Array(model.candidates.enumerated()), id: \.element.id) { idx, candidate in
                            candidateCard(candidate, index: idx)
                        }
                    }
                    .frame(minWidth: model.candidates.count == 1 ? 372 : 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Text(model.mode == .desktop ? "固定展示该桌面当前窗口集合，不随 Spaces 切换" : "实时映射整块显示器，随当前桌面切换")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.homeMuted)
                    .lineLimit(1)

                Spacer()

                Button(action: onConfirmCurrent) {
                    HStack(spacing: 6) {
                        Text("新建监控")
                        Image(systemName: "return")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(model.candidates.isEmpty || model.isLoading)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(palette.homeBorder.opacity(0.9), lineWidth: 1)
        )
    }

    private func candidateCard(_ candidate: VisualScreenCandidate, index: Int) -> some View {
        let isSelected = index == model.selectedIndex
        return VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                if let thumbnail = candidate.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 248, height: 148)
                        .clipped()
                } else {
                    Image(systemName: model.mode == .desktop ? "macwindow.on.rectangle" : "display")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 248, height: 148)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(spacing: 2) {
                Text(candidate.localizedName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.homeInk)
                    .lineLimit(1)
                Text(candidate.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.homeMuted)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.homeSurface.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : palette.homeBorder.opacity(0.8), lineWidth: isSelected ? 2.4 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(count: 2) {
            onConfirmIndex(index)
        }
        .onTapGesture {
            onSelectIndex(index)
        }
    }
}
