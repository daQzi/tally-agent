import AppKit
import DingPinCore
import SwiftUI

/// Running apps lead both the workbench and the compact desktop rail.
struct BotQuickStrip: View {
    let host: AppState
    var desktop = false
    private var access: BotQuickAccess { host.bots.quick }
    @Environment(\.colorScheme) private var appearance
    private var palette: PrismPalette { ThemeManager.shared.resolvedPalette(for: appearance) }
    private var displayedItems: [BotQuickItem] {
        let active = access.runningItems(host.bots.runs.filter { $0.missingPins.count < $0.targets.count })
        if desktop && !access.pinned { return active }
        return active + access.available.filter { item in
            !active.contains { $0.bundle == item.bundle }
        }
    }
    var body: some View {
        VStack(spacing: 6) {
            if !desktop { Text("快捷关注").font(.caption).foregroundStyle(.secondary) }
            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    ForEach(displayedItems) { item in button(item) }
                    if displayedItems.isEmpty && !desktop {
                        if host.hasScreenRecordingPermission() {
                            Text("打开常用应用后显示").font(.caption2).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).frame(maxWidth: 62).padding(.vertical, 6)
                        } else {
                            Button("开启权限") { host.presentPermissionGuide(for: .pin) {} }.controlSize(.small)
                        }
                    }
                    if !desktop {
                        Button {
                            host.bots.closePanels(); host.openMainHome(section: .bots); host.bots.showLibrary = true
                        } label: {
                            Image(systemName: "plus").frame(width: 30, height: 30).background(ReelKnob())
                        }.buttonStyle(.plain).help("从我的 Bot 添加快捷关注").accessibilityLabel("添加快捷关注")
                    }
                }.padding(.vertical, 4).padding(.horizontal, 2)
            }.scrollIndicators(.hidden)
            EngravedLine().padding(.horizontal, 8)
            Button {
                host.toggleClotheslineVisibility()
            } label: {
                Image(systemName: "sidebar.right")
                    .frame(width: 30, height: 30)
                    .background(ReelKnob(selected: host.clotheslineController.isShown))
            }
            .buttonStyle(.plain)
            .disabled(!host.clotheslineController.hasItems)
            .help(host.clotheslineController.toggleTitle)
            .accessibilityLabel(host.clotheslineController.toggleTitle)
        }
        .padding(.vertical, 10).padding(.horizontal, 4)
        .frame(width: desktop ? 52 : 82)
        .foregroundStyle(palette.homeInk)
        .background(WorkbenchSurface(palette: palette, sidebar: true))
        .preferredColorScheme(ThemeManager.shared.preferredSwiftUIColorScheme)
        .task(id: access.saved.map(\.id)) {
            if !desktop || access.pinned {
                await access.refreshItems(host: host, force: true)
            }
            let stream = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
                final class TokenBox: @unchecked Sendable {
                    let tokens: [NSObjectProtocol]
                    init(_ tokens: [NSObjectProtocol]) { self.tokens = tokens }
                }
                let center = NSWorkspace.shared.notificationCenter
                let names: [NSNotification.Name] = [
                    NSWorkspace.didLaunchApplicationNotification,
                    NSWorkspace.didTerminateApplicationNotification,
                    NSWorkspace.didHideApplicationNotification,
                    NSWorkspace.didUnhideApplicationNotification
                ]
                let box = TokenBox(names.map { name in
                    center.addObserver(forName: name, object: nil, queue: .main) { _ in
                        continuation.yield(())
                    }
                })
                continuation.onTermination = { _ in
                    for token in box.tokens {
                        center.removeObserver(token)
                    }
                }
            }
            var debounceTask: Task<Void, Never>?
            defer { debounceTask?.cancel() }
            for await _ in stream {
                guard !Task.isCancelled else { break }
                debounceTask?.cancel()
                debounceTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                    guard !Task.isCancelled, host.homeWindowController.isOpen || (desktop && access.pinned) else { return }
                    await access.refreshItems(host: host, force: true)
                }
            }
        }
        .task(id: host.homeWindowController.isKeyWindow) {
            guard host.homeWindowController.isKeyWindow, !desktop || access.pinned else { return }
            await access.refreshItems(host: host, force: true)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard host.homeWindowController.isKeyWindow, !desktop || access.pinned else { return }
                await access.refreshItems(host: host)
            }
        }
    }
    private func title(for run: BotRun) -> String {
        let names = run.profile.name + " · " + (run.focus.isEmpty ? run.titles.values.sorted().joined(separator: "、") : run.focus)
        return "\(names.isEmpty ? run.artifact.app : names) · \(run.artifact.started.formatted(date: .omitted, time: .standard)) · \(run.status)"
    }
    private func open(_ run: BotRun) {
        host.bots.open(run.id, event: run.artifact.pending.last?.id)
    }
    @ViewBuilder private func actions(_ run: BotRun) -> some View {
        Button("打开对话") { open(run) }
        if run.profile.isPersistent {
            Button(run.paused ? "继续关注" : "暂停关注") {
                if run.paused {
                    if run.missingPins.isEmpty { run.resume() }
                    if run.paused { host.bots.resumeDormant(run.artifact, host: host) }
                } else {
                    run.pause("已暂停")
                }
            }.disabled(run.finishing)
            Button("停止关注") { host.bots.stopPersistent(run) }.disabled(run.finishing)
            Button("归档并新建会话") { host.bots.archiveAndStartNew(run.artifact, host: host) }.disabled(run.finishing)
        } else {
            Button(run.paused ? "继续" : "暂停") { if run.paused { run.resume() } else { run.pause() } }.disabled(run.finishing)
            Button("结束关注") { host.bots.finish(run) }.disabled(run.finishing)
        }
    }
    @ViewBuilder private func button(_ item: BotQuickItem) -> some View {
        let runs = access.active(item, center: host.bots)
        let shortcut = access.saved.first { $0.id == item.id }
        let summary = runs.count > 1 ? "\(runs.count) 项关注，选择对话" : runs.first?.status
        let template = BotTemplate.catalog.first { $0.id == item.templateID }
        let audio = (shortcut?.profile.audio ?? template?.audio) == true
        let action = (shortcut?.profile.name ?? template?.name ?? "关注") + (audio ? " · 含应用声音" : "")
        let text = item.title + " · " + (summary ?? action)
        Group {
            if runs.count > 1 {
                Menu {
                    ForEach(runs) { run in Button(title(for: run)) { open(run) } }
                    Divider()
                    Button("新建同应用关注…") { access.launch(item, host: host, edit: true, newTask: true) }
                } label: { icon(item, runs: runs) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            } else {
                Button {
                    if let run = runs.first { open(run) } else { access.launch(item, host: host) }
                } label: { icon(item, runs: runs) }
                    .buttonStyle(.plain)
            }
        }.disabled(access.loadingID != nil).help(text).accessibilityLabel(text)
        .contextMenu {
            if runs.count > 1 {
                ForEach(runs) { run in Menu(title(for: run)) { actions(run) } }
            } else if let run = runs.first {
                actions(run)
            } else {
                Button("选择窗口与提醒条件…") { access.launch(item, host: host, edit: true) }
            }
            if !runs.isEmpty {
                Button("新建同应用关注…") { access.launch(item, host: host, edit: true, newTask: true) }
            }
            Menu("换个场景") {
                ForEach(BotTemplate.scenes(bundle: item.bundle, name: item.name), id: \.self) { scene in
                    if let template = BotTemplate.catalog.first(where: { $0.id == scene }) {
                        Button(template.name) {
                            access.launch(.init(bundle: item.bundle, name: item.name, templateID: scene), host: host, edit: true, newTask: true)
                        }
                    }
                }
            }
            if shortcut != nil { Button("取消快捷绑定") { access.forget(item.id) } }
        }
    }
    private func icon(_ item: BotQuickItem, runs: [BotRun]) -> some View {
        let pending = runs.contains { !$0.artifact.pending.isEmpty }
        let paused = runs.allSatisfy(\.paused)
        return VStack(spacing: 3) {
            Group {
                if !item.bundle.isEmpty, let icon = AppIconCache.shared.icon(pid: nil, bundleID: item.bundle) {
                    Image(nsImage: icon).resizable().scaledToFit()
                } else {
                    Image(systemName: BotTemplate.catalog.first { $0.id == item.templateID }?.symbol ?? "macwindow")
                        .font(.system(size: 15, weight: .medium)).frame(maxWidth: .infinity, maxHeight: .infinity).background(ReelKnob())
                }
            }.frame(width: 30, height: 30)
            .overlay(alignment: .topTrailing) {
                if access.loadingID == item.id { ProgressView().controlSize(.mini) }
                else if !runs.isEmpty {
                    Image(systemName: pending ? "bell.circle.fill" : paused ? "pause.circle.fill" : "eye.circle.fill")
                        .symbolRenderingMode(.palette).foregroundStyle(.white, pending ? BrushedReelTokens.light.signal : paused ? Color.gray : Color.green)
                        .font(.system(size: 14)).offset(x: 4, y: -2)
                }
            }
            if !desktop {
                Text(item.title).font(.caption).lineLimit(1).truncationMode(.tail).frame(maxWidth: 66)
                if runs.isEmpty, (access.saved.first { $0.id == item.id }?.profile.audio ?? BotTemplate.catalog.first { $0.id == item.templateID }?.audio) == true {
                    Label("含声音", systemImage: "waveform").font(.caption2).foregroundStyle(.secondary)
                }
                if let run = runs.first {
                    Text(runs.count == 1 ? run.stateLabel : "\(runs.count) 项关注").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }.frame(minWidth: 36, minHeight: 38).padding(.vertical, desktop ? 0 : 2).contentShape(Rectangle())
    }
}

@MainActor final class BotQuickPanel {
    static let shared = BotQuickPanel()
    private var panel: NSPanel?
    func close() {
        panel?.orderOut(nil); panel?.contentView = nil; panel = nil
    }
    func setVisible(_ visible: Bool, host: AppState) {
        host.bots.quick.pinned = false
        UserDefaults.standard.set(false, forKey: "tally.quickPinned")
        close()
    }
    func sync(host: AppState) {
        close()
    }
}
