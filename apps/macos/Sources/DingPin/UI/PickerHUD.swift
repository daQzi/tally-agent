import AppKit
import QuartzCore
import DingPinCore
@preconcurrency import ScreenCaptureKit
import SwiftUI

public enum PickerModeTab: String, CaseIterable {
    case windows
    case displays
}

@Observable
@MainActor
final class PickerHUDModel {
    var query: String = ""
    var activeTab: PickerModeTab = .windows
    var scope: PickerWindowScope = .allWindows
    var currentDisplayBounds: CGRect = WindowDiscovery.currentDisplayBounds()
    var scrollRequestID: UInt32?
    var scrollRequestNonce: UInt64 = 0
    var windows: [WindowIdentity] = []
    var displays: [SCDisplay] = []
    var rawWindowsByID: [UInt32: SCWindow] = [:]
    var pinnedWindowIDs: Set<UInt32> = []
    var selectedWindowID: UInt32?
    var multiSelectedWindowIDs: Set<UInt32> = []
    var quickLookWindowID: UInt32?
    var hasScreenPermission: Bool = true
    var isLoading: Bool = false
    var aliasEditingWindow: WindowIdentity?
    var aliasDraft: String = ""
    var installed: [HostAppLibraryCatalog.InstalledAppEntry] = []
    var showInstalled = false

    func applications(alias: (WindowIdentity) -> String?) -> [WindowIdentity] {
        let scoped = WindowDiscovery.filterWindows(windows, scope: scope, currentDisplayBounds: currentDisplayBounds)
        let groups = Dictionary(grouping: scoped, by: \.applicationKey)
        return scoped.applicationRepresentatives.compactMap { app -> (WindowIdentity, Int)? in
            let score = groups[app.applicationKey]?.map { window in
                PinyinSearch.score(query: query, appName: window.appName, windowTitle: window.title,
                                   bundleID: window.bundleID, alias: alias(window))
            }.max() ?? 0
            return score > 0 ? (app, score) : nil
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

@MainActor
public final class PickerHUDController: NSObject, NSWindowDelegate {
    private var panel: PickerFloatingPanel?
    private let model = PickerHUDModel()
    private let catalog = HostAppLibraryCatalog()

    public var aliasProvider: ((WindowIdentity) -> String?)?
    public var pinnedWindowIDsProvider: (() -> Set<UInt32>)?
    public var onSaveAlias: ((WindowIdentity, String) -> Void)?
    public var onPinWindow: ((WindowIdentity) -> Void)?
    public var onHangWindow: ((WindowIdentity) -> Void)?
    public var onBatchPinWindows: (([WindowIdentity], Bool) -> Void)?
    public var onPinDisplay: ((SCDisplay) -> Void)?
    public var onPullWindowToSpace: ((WindowIdentity) -> Void)?
    public var onRequestPermission: (() -> Void)?
    public var onOpenPermissionSettings: (() -> Void)?

    public var isOpen: Bool { panel?.isVisible == true }

    public func toggle() {
        if let panel, panel.isVisible {
            dismiss()
        } else {
            show()
        }
    }

    public func show() {
        if panel == nil {
            createPanel()
        }
        model.pinnedWindowIDs = pinnedWindowIDsProvider?() ?? []
        model.currentDisplayBounds = WindowDiscovery.currentDisplayBounds()
        refreshTargets()
        relayoutAndPresentPanel()
    }

    public func dismiss() {
        WindowThumbnailCache.shared.cancelAllPending()
        panel?.orderOut(nil)
        panel?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        WindowThumbnailCache.shared.cancelAllPending()
        model.query = ""
        model.showInstalled = false
        model.activeTab = .windows
        model.multiSelectedWindowIDs.removeAll()
        model.quickLookWindowID = nil
        model.aliasEditingWindow = nil
        model.scrollRequestID = nil
    }

    public func windowDidResignKey(_ notification: Notification) {
        if model.aliasEditingWindow == nil {
            dismiss()
        }
    }

    public func refreshTargets() {
        model.hasScreenPermission = CGPreflightScreenCaptureAccess()
        model.currentDisplayBounds = WindowDiscovery.currentDisplayBounds()
        model.isLoading = true
        model.pinnedWindowIDs = pinnedWindowIDsProvider?() ?? []
        Task { @MainActor in
            defer { model.isLoading = false }
            do {
                let snapshot = try await WindowDiscovery.fetchSelectableTargets()
                self.model.rawWindowsByID = snapshot.rawWindowsByID
                self.model.windows = snapshot.windows
                let running = Set(snapshot.windows.map(\.applicationKey))
                self.model.installed = catalog.installedApplications().filter { !running.contains($0.bundleID.lowercased()) }
                self.model.displays = snapshot.displays
                self.model.selectedWindowID = self.currentFilteredWindows().first?.windowID
            } catch {
                self.model.hasScreenPermission = CGPreflightScreenCaptureAccess()
                DiagnosticLogger.ui.warning("Picker failed to fetch shareable content: \(error.localizedDescription)")
            }
        }
    }

    private func relayoutAndPresentPanel(expandForQuickLook: Bool = false) {
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let sf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let dockW = min(sf.width - 32, 704)
        let dockH = min(sf.height - 64, expandForQuickLook ? 520 : 468)
        let preferredBottomY = min(sf.maxY - dockH - 24, max(sf.minY + 34, expandForQuickLook ? sf.midY - dockH * 0.5 : sf.minY + 92))
        let targetFrame = CGRect(
            x: (sf.midX - dockW * 0.5).rounded(),
            y: preferredBottomY.rounded(),
            width: dockW.rounded(),
            height: dockH.rounded()
        )

        if panel.isVisible {
            panel.setFrame(targetFrame, display: true, animate: !ThemeManager.shouldReduceMotion)
            return
        }

        if ThemeManager.shouldReduceMotion {
            panel.alphaValue = 1.0
            panel.setFrame(targetFrame, display: true)
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            let startFrame = CGRect(x: targetFrame.minX, y: targetFrame.minY - 12, width: targetFrame.width, height: targetFrame.height)
            panel.alphaValue = 0.0
            panel.setFrame(startFrame, display: true)
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
                panel.animator().setFrame(targetFrame, display: true)
            }
        }
    }

    private func createPanel() {
        let p = PickerFloatingPanel(contentRect: CGRect(x: 0, y: 0, width: 1020, height: 362))
        p.delegate = self
        p.onEscape = { [weak self] in
            guard let self else { return }
            if self.model.quickLookWindowID != nil {
                self.model.quickLookWindowID = nil
                self.relayoutAndPresentPanel(expandForQuickLook: false)
            } else {
                self.dismiss()
            }
        }
        p.onShiftReturn = { [weak self] in
            guard let self else { return }
            let rows = self.currentFilteredWindows()
            guard let target = rows.first(where: { $0.windowID == self.model.selectedWindowID }) ?? rows.first else {
                return
            }
            self.dismiss()
            if self.onHangWindow != nil {
                self.onHangWindow?(target)
            } else {
                self.onPullWindowToSpace?(target)
            }
        }
        p.onToggleQuickLook = { [weak self] in
            guard let self else { return false }
            let optionHeld = NSEvent.modifierFlags.contains(.option)
            guard (self.model.query.isEmpty || optionHeld), self.model.activeTab == .windows else {
                return false
            }
            if self.model.quickLookWindowID != nil {
                self.model.quickLookWindowID = nil
                self.relayoutAndPresentPanel(expandForQuickLook: false)
                return true
            }
            let rows = self.currentFilteredWindows()
            if let sel = self.model.selectedWindowID ?? rows.first?.windowID {
                self.model.quickLookWindowID = sel
                self.relayoutAndPresentPanel(expandForQuickLook: true)
                return true
            }
            return false
        }
        p.onMoveSelection = { [weak self] delta in
            guard let self, self.model.aliasEditingWindow == nil, self.model.activeTab == .windows else { return }
            self.moveWindowSelection(by: delta)
        }

        let rootView = PickerHUDView(
            model: model,
            aliasForWindow: { [weak self] win in self?.aliasProvider?(win) },
            onPinWindow: { [weak self] win in
                guard let self else { return }
                self.dismiss()
                self.onPinWindow?(win)
            },
            onLaunch: { [weak self] app in self?.launchAndPin(app) },
            onHangWindow: { [weak self] win in
                self?.dismiss()
                self?.onHangWindow?(win)
            },
            onBatchAction: { [weak self] hang in
                guard let self else { return }
                let picked = self.model.windows.filter { self.model.multiSelectedWindowIDs.contains($0.windowID) }.applicationRepresentatives
                guard !picked.isEmpty else { return }
                self.dismiss()
                self.onBatchPinWindows?(picked, hang)
            },
            onPullWindow: { [weak self] win in
                self?.dismiss()
                self?.onPullWindowToSpace?(win)
            },
            onSaveAlias: { [weak self] win, alias in
                self?.onSaveAlias?(win, alias)
            },
            onPinDisplay: { [weak self] display in
                self?.dismiss()
                self?.onPinDisplay?(display)
            },
            onRequestPermission: { [weak self] in
                self?.onRequestPermission?()
                self?.refreshTargets()
            },
            onOpenSettings: { [weak self] in
                self?.onOpenPermissionSettings?()
            },
            onQuickLookChanged: { [weak self] active in
                self?.relayoutAndPresentPanel(expandForQuickLook: active)
            },
            onMultiSelectCountChanged: { [weak self] in
                guard let self, self.model.quickLookWindowID == nil else { return }
                self.relayoutAndPresentPanel(expandForQuickLook: false)
            },
            onDismiss: { [weak self] in self?.dismiss() }
        )

        let hosting = FirstMouseHostingView(rootView: rootView, sizingOptions: [])
        p.contentView = hosting
        panel = p
    }

    private func currentFilteredWindows() -> [WindowIdentity] {
        model.applications { aliasProvider?($0) }
    }

    private func launchAndPin(_ app: HostAppLibraryCatalog.InstalledAppEntry) {
        dismiss()
        Task { @MainActor in
            do {
                _ = try await NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(350))
                    let snapshot = try await WindowDiscovery.fetchSelectableTargets()
                    if let window = snapshot.windows.first(where: { $0.bundleID == app.bundleID }) {
                        onPinWindow?(window)
                        return
                    }
                }
                let alert = NSAlert()
                alert.messageText = app.name
                alert.informativeText = L10n.tr("remote.window_unavailable", default: "暂无可用窗口")
                alert.runModal()
            } catch { NSApp.presentError(error) }
        }
    }

    private func moveWindowSelection(by delta: Int) {
        let rows = currentFilteredWindows()
        guard !rows.isEmpty else { return }
        let currentIndex = rows.firstIndex(where: { $0.windowID == model.selectedWindowID }) ?? 0
        let nextIndex = (currentIndex + delta % rows.count + rows.count) % rows.count
        let nextID = rows[nextIndex].windowID
        if ThemeManager.shouldReduceMotion {
            model.selectedWindowID = nextID
        } else {
            withAnimation(ThemeManager.snappySpring) {
                model.selectedWindowID = nextID
            }
        }
        model.scrollRequestID = nextID
        model.scrollRequestNonce &+= 1
    }

}

@MainActor
private final class PickerFloatingPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onShiftReturn: (() -> Void)?
    var onToggleQuickLook: (() -> Bool)?
    var onMoveSelection: ((Int) -> Void)?

    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isReleasedWhenClosed = false
        // 选择器要盖住工作台（floating + 1），失焦时仍按原逻辑关闭。
        level = .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if event.keyCode == 36, event.modifierFlags.contains(.shift) {
                onShiftReturn?()
                return
            }
            if event.keyCode == 49, onToggleQuickLook?() == true { // Space quick look
                return
            }
            switch event.keyCode {
            case 123: // Left
                onMoveSelection?(-1)
                return
            case 124: // Right
                onMoveSelection?(1)
                return
            case 126: // Up
                onMoveSelection?(-5)
                return
            case 125: // Down
                onMoveSelection?(5)
                return
            default:
                break
            }
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

private struct PickerHUDView: View {
    @Bindable var model: PickerHUDModel
    let aliasForWindow: (WindowIdentity) -> String?
    let onPinWindow: (WindowIdentity) -> Void
    let onLaunch: (HostAppLibraryCatalog.InstalledAppEntry) -> Void
    let onHangWindow: (WindowIdentity) -> Void
    let onBatchAction: (Bool) -> Void
    let onPullWindow: (WindowIdentity) -> Void
    let onSaveAlias: (WindowIdentity, String) -> Void
    let onPinDisplay: (SCDisplay) -> Void
    let onRequestPermission: () -> Void
    let onOpenSettings: () -> Void
    let onQuickLookChanged: (Bool) -> Void
    let onMultiSelectCountChanged: () -> Void
    let onDismiss: () -> Void

    @FocusState private var searchFocused: Bool

    private var theme: ThemeManager { ThemeManager.shared }
    private var palette: PrismPalette { theme.palette }
    private let dockBlue = Color(red: 0.176, green: 0.498, blue: 0.976) // #2D7FF9

    private var scopedWindows: [WindowIdentity] {
        WindowDiscovery.filterWindows(
            model.windows,
            scope: model.scope,
            currentDisplayBounds: model.currentDisplayBounds
        )
    }


    private var filteredWindows: [WindowIdentity] { model.applications(alias: aliasForWindow) }
    private var installed: [HostAppLibraryCatalog.InstalledAppEntry] {
        model.installed.filter {
            model.query.isEmpty || PinyinSearch.score(query: model.query, appName: $0.name, windowTitle: $0.englishName,
                                                      bundleID: $0.bundleID, alias: nil) > 0
        }
    }

    var body: some View {
        ZStack {
            NativeVisualEffectView(material: .hudWindow, blendingMode: .behindWindow, cornerRadius: 28, forcedDark: true)
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.10, blue: 0.16).opacity(0.32))
                )

            VStack(spacing: 0) {
                headerStrip

                if !model.hasScreenPermission {
                    permissionBanner
                }

                if model.activeTab == .windows {
                    applicationGrid
                } else {
                    horizontalDisplayStrip
                }

                // Batch Bar OR Micro-Hint Footer Strip
                footerStrip
            }

            if let qlID = model.quickLookWindowID,
               let win = filteredWindows.first(where: { $0.windowID == qlID }) ?? model.windows.first(where: { $0.windowID == qlID }) {
                QuickLookPreviewOverlay(
                    window: win,
                    rawWindow: model.rawWindowsByID[qlID],
                    alias: aliasForWindow(win),
                    onPin: { onPinWindow(win) },
                    onHang: { onHangWindow(win) },
                    onClose: {
                        model.quickLookWindowID = nil
                        onQuickLookChanged(false)
                    }
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.34), Color.white.opacity(0.10)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.0
                )
        )
        .environment(\.colorScheme, .dark)
        .onAppear { searchFocused = true }
        .onChange(of: model.query) { _, _ in
            if let firstID = filteredWindows.first?.windowID {
                model.selectedWindowID = firstID
            }
        }
        .onChange(of: model.multiSelectedWindowIDs.count) { _, _ in
            onMultiSelectCountChanged()
        }
        .sheet(item: $model.aliasEditingWindow) { win in
            AliasEditorSheet(
                window: win,
                draft: $model.aliasDraft,
                onSave: {
                    onSaveAlias(win, model.aliasDraft)
                    model.aliasEditingWindow = nil
                },
                onCancel: {
                    model.aliasEditingWindow = nil
                }
            )
        }
    }

    // MARK: - App picker

    private var headerStrip: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    appFilterPill(
                        title: "全部应用 (\(scopedWindows.applicationRepresentatives.count))",
                        icon: nil,
                        isSelected: model.activeTab == .windows
                    ) {
                        model.activeTab = .windows
                        model.selectedWindowID = filteredWindows.first?.windowID
                    }

                    Button {
                        model.activeTab = (model.activeTab == .displays) ? .windows : .displays
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "display")
                                .font(.system(size: 11, weight: .semibold))
                            Text("显示器")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(model.activeTab == .displays ? .white : .white.opacity(0.76))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(model.activeTab == .displays ? dockBlue : Color.white.opacity(0.10))
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 2)
            }

            // Scope and search
            HStack(spacing: 8) {
                if model.activeTab == .windows {
                    Button {
                        let order: [PickerWindowScope] = [.currentDisplay, .onScreenOnly, .allWindows]
                        let currentIndex = order.firstIndex(of: model.scope) ?? 0
                        let next = order[(currentIndex + 1) % order.count]
                        model.scope = next
                        model.selectedWindowID = filteredWindows.first?.windowID
                    } label: {
                        Text(model.scope.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(model.scope != .allWindows ? .white : .white.opacity(0.75))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(model.scope != .allWindows ? dockBlue.opacity(0.85) : Color.white.opacity(0.10))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("切换当前屏幕 / 当前可见 / 全部窗口")
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.70))

                    TextField(L10n.tr("workspace.search", default: "搜索应用"), text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .focused($searchFocused)
                        .onSubmit {
                            guard model.activeTab == .windows else { return }
                            if let first = filteredWindows.first(where: { $0.windowID == model.selectedWindowID }) ?? filteredWindows.first {
                                onPinWindow(first)
                            } else if !model.query.isEmpty, let first = installed.first {
                                onLaunch(first)
                            }
                        }

                    if !model.query.isEmpty {
                        Button {
                            model.query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.60))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(width: 186)
                .background(Color.black.opacity(0.24), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))

            }
            .fixedSize()
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func appFilterPill(
        title: String,
        icon: NSImage?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 14, height: 14)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.84))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(isSelected ? dockBlue.opacity(0.88) : Color.white.opacity(0.10))
            )
            .overlay(
                Capsule().strokeBorder(Color.white.opacity(isSelected ? 0.35 : 0.14), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private var permissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(.orange)
            Text("需要「屏幕录制」权限以展示窗口实时缩略图。")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))
            Spacer()
            Button("立即授权", action: onRequestPermission)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("系统设置", action: onOpenSettings)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.18))
    }

    private var applicationGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)
        let groups = Dictionary(grouping: model.windows, by: \.applicationKey)
        let rows = filteredWindows
        return ScrollViewReader { reader in
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(rows) { win in
                        let members = groups[win.applicationKey] ?? []
                        let pinned = members.contains { model.pinnedWindowIDs.contains($0.id) }
                        let multi = model.multiSelectedWindowIDs.contains(win.id)
                        Button {
                            let flags = NSEvent.modifierFlags
                            if flags.contains(.command) {
                                if multi { model.multiSelectedWindowIDs.remove(win.id) }
                                else { model.multiSelectedWindowIDs.insert(win.id) }
                            } else if flags.contains(.shift) { onHangWindow(win) }
                            else { onPinWindow(win) }
                        } label: {
                            appTile(win.appName, icon: AppIconCache.shared.icon(pid: win.processID, bundleID: win.bundleID),
                                    count: members.count, pinned: pinned, selected: multi || model.selectedWindowID == win.id)
                        }
                        .buttonStyle(.plain).id(win.id)
                        .contextMenu {
                            Button("放入侧边栏") { onHangWindow(win) }
                            Button("聚焦并拉回原窗") { onPullWindow(win) }
                            Button("设置搜索别名…") {
                                model.aliasDraft = aliasForWindow(win) ?? ""
                                model.aliasEditingWindow = win
                            }
                        }
                    }
                }
                if !model.installed.isEmpty {
                    DisclosureGroup(L10n.tr("workspace.installed", default: "其他已安装应用"), isExpanded: $model.showInstalled) {
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(installed, id: \.bundleID) { app in
                                Button { onLaunch(app) } label: {
                                    appTile(app.name, icon: AppIconCache.shared.icon(pid: nil, bundleID: app.bundleID),
                                            count: 0, pinned: false, selected: false)
                                }.buttonStyle(.plain).help(L10n.tr("workspace.launch", default: "打开并监控"))
                            }
                        }
                    }.padding(.vertical, 12)
                }
                if !model.isLoading && rows.isEmpty && installed.isEmpty {
                    Text(L10n.tr("picker.empty_windows", default: "没有可用应用")).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 22)
            .onChange(of: model.query) { _, query in model.showInstalled = !query.isEmpty }
            .onChange(of: model.scrollRequestNonce) { _, _ in
                if let id = model.scrollRequestID { reader.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func appTile(_ name: String, icon: NSImage?, count: Int, pinned: Bool, selected: Bool) -> some View {
        VStack(spacing: 5) {
            Image(nsImage: icon ?? NSWorkspace.shared.icon(for: .application)).resizable().scaledToFit()
                .frame(width: 48, height: 48)
                .overlay(alignment: .bottomTrailing) {
                    if pinned { Image(systemName: "pin.fill").font(.caption2).padding(4).background(.black, in: Circle()) }
                }
            Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            HStack(spacing: 4) {
                if count > 1 { Label(String(count), systemImage: "macwindow.on.rectangle") }
                if pinned { Text(L10n.tr("workspace.pinned", default: "已监控")) }
            }.font(.caption).foregroundStyle(.secondary).frame(height: 15)
        }.padding(7).frame(maxWidth: .infinity)
            .background(selected ? dockBlue.opacity(0.30) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle()).help(name)
    }

    private var horizontalDisplayStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(Array(model.displays.enumerated()), id: \.element.displayID) { idx, display in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "display")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(dockBlue)
                            Text("显示器 \(idx + 1)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("\(display.width)×\(display.height)")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            Spacer()
                            Button {
                                onPinDisplay(display)
                            } label: {
                                Text("监控整个屏幕")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(dockBlue, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .frame(width: 248, height: 186)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer Strip (Batch Multi-Select or Micro Hints)

    @ViewBuilder
    private var footerStrip: some View {
        if !model.multiSelectedWindowIDs.isEmpty {
            HStack(spacing: 10) {
                Text("已选择 \(model.multiSelectedWindowIDs.count) 个应用")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("清空") {
                    model.multiSelectedWindowIDs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    onBatchAction(true)
                } label: {
                    Label("批量放入侧边栏", systemImage: "sidebar.right")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    onBatchAction(false)
                } label: {
                    Text("批量在桌面预览")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(dockBlue, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .background(dockBlue.opacity(0.16))
        } else {
            HStack(spacing: 14) {
                Text(L10n.tr("workspace.add", default: "添加窗口"))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.66))
                    .lineLimit(1)
                Spacer()
                Button("Esc 关闭", action: onDismiss)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 12)
        }
    }
}

private struct QuickLookPreviewOverlay: View {
    let window: WindowIdentity
    let rawWindow: SCWindow?
    let alias: String?
    let onPin: () -> Void
    let onHang: () -> Void
    let onClose: () -> Void

    @State private var previewImage: NSImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.58)
                .onTapGesture(perform: onClose)

            VStack(spacing: 12) {
                HStack {
                    Text(alias?.isEmpty == false ? "\(alias!) — \(window.title)" : "\(window.appName) — \(window.title)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .buttonStyle(.plain)
                }

                ZStack {
                    Color(red: 0.07, green: 0.08, blue: 0.10)
                    if let previewImage {
                        Image(nsImage: previewImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else if let icon = AppIconCache.shared.icon(pid: window.processID, bundleID: window.bundleID) {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 64, height: 64)
                    }
                }
                .frame(maxWidth: 620, maxHeight: 370)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 10) {
                    Text("\(Int(window.frame.width))×\(Int(window.frame.height)) · Space 关闭预览")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                    Spacer()
                    Button("放入侧边栏", action: onHang)
                        .buttonStyle(.bordered)
                    Button("开始监控", action: onPin)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
            .frame(width: 660)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
            )
            .shadow(radius: 26)
        }
        .task(id: window.windowID) {
            previewImage = WindowThumbnailCache.shared.cachedThumbnail(for: window.windowID)
            if previewImage == nil {
                previewImage = await WindowThumbnailCache.shared.requestThumbnail(for: window, rawWindow: rawWindow)
            }
        }
    }
}

private struct AliasEditorSheet: View {
    let window: WindowIdentity
    @Binding var draft: String
    let onSave: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义窗口别名")
                .font(.headline)
            Text("\(window.appName) — \(window.title)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            TextField(
                "输入便于搜索的简短别名（留空则清除）",
                text: $draft
            )
            .textFieldStyle(.roundedBorder)
            .onSubmit(onSave)

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                Button("保存", action: onSave)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}
