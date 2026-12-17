import AppKit
import CryptoKit
import DingPinCore
import Foundation

struct BotQuickItem: Identifiable, Equatable {
    let bundle: String
    let name: String
    let templateID: String
    var id: String { bundle + ":" + templateID }
    var title: String {
        if templateID == "coding" && bundle.lowercased() == "com.openai.codex" { return "Codex" }
        return name
    }
}

@MainActor @Observable final class BotQuickAccess {
    private let file = BotCenter.root.appendingPathComponent("shortcuts.json")
    private(set) var saved: [BotShortcut] = []
    private(set) var loadingID: String?
    private(set) var startingPins = Set<UUID>()
    private(set) var alert = ""
    private(set) var available: [BotQuickItem] = []
    private var refreshing = false
    private var lastRefresh = Date.distantPast
    private var operation: Task<Void, Never>?
    private var notice: Task<Void, Never>?
    var pinned = UserDefaults.standard.bool(forKey: "tally.quickPinned")

    init() {
        if let data = try? Data(contentsOf: file) { saved = (try? JSONDecoder().decode([BotShortcut].self, from: data)) ?? [] }
    }

    func runningItems(_ runs: [BotRun]) -> [BotQuickItem] {
        var seen = Set<String>()
        return runs.compactMap { run in
            let item = BotQuickItem(bundle: run.bundle, name: run.artifact.app, templateID: run.profile.templateID)
            return seen.insert(item.bundle).inserted ? item : nil
        }
    }
    // The desktop strip and workbench share a single inventory. Query window
    // metadata only for open apps with a known or saved workflow.
    func refreshItems(host: AppState, force: Bool = false) async {
        guard !refreshing, force || lastRefresh.timeIntervalSinceNow < -2 else { return }
        guard host.hasScreenRecordingPermission() else {
            if !available.isEmpty { available = [] }
            return
        }
        refreshing = true
        defer { refreshing = false }
        let savedBundles = Set(saved.map(\.bundle))
        let bundles = Set(NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy == .regular,
                  let id = app.bundleIdentifier,
                  !RemoteRunningAppFilter.isAppHelper(id),
                  savedBundles.contains(id) || !BotTemplate.scenes(bundle: id, name: app.localizedName ?? "").isEmpty else { return nil }
            return id
        })
        if bundles.isEmpty {
            if !available.isEmpty { available = [] }
            lastRefresh = Date()
            return
        }
        let snapshot = try? await WindowDiscovery.quickTargets(bundles)
        guard !Task.isCancelled else { return }
        let next = items(snapshot?.windows ?? [])
        if next != available {
            available = next
        }
        lastRefresh = Date()
    }
    func items(_ windows: [WindowIdentity]) -> [BotQuickItem] {
        var seen = Set<String>()
        return windows.compactMap { app in
            guard app.canFollow, seen.insert(app.bundleID).inserted else { return nil }
            let preferred = saved.first { $0.bundle == app.bundleID }?.profile.templateID
            guard let scene = preferred ?? BotTemplate.scenes(bundle: app.bundleID, name: app.botName).first else { return nil }
            return BotQuickItem(bundle: app.bundleID, name: app.botName, templateID: scene)
        }
    }

    func active(_ item: BotQuickItem, center: BotCenter) -> [BotRun] {
        center.runs.filter { $0.bundle == item.bundle && $0.missingPins.count < $0.targets.count }
    }
    func forget(profile: UUID) {
        guard saved.contains(where: { $0.profile.id == profile }) else { return }
        write(saved.filter { $0.profile.id != profile })
    }
    func forget(_ id: String) { write(saved.filter { $0.id != id }) }
    private func write(_ list: [BotShortcut]) {
        do {
            try FileManager.default.createDirectory(at: BotCenter.root, withIntermediateDirectories: true)
            try JSONEncoder().encode(list).write(to: file, options: .atomic)
            saved = list; lastRefresh = .distantPast
        } catch { show("快捷设置保存失败") }
    }
    // Bind the user's consent to the chosen services, not to a mutable "default model" label.
    private func scope(_ profile: BotProfile, host: AppState) -> String {
        let cfg = host.persisted.listenConfig
        var keys = ["local"]
        if !profile.local {
            keys += [cfg.preferredProvider.rawValue, cfg.aiProviderPresetID, cfg.openAIBaseURL, cfg.openAIModel, cfg.ollamaBaseURL, cfg.ollamaModel]
        }
        if profile.audio { keys += [cfg.sttEngine.rawValue, cfg.sttBaseURL, cfg.sttModel, cfg.localONNXModelId] }
        return Data(SHA256.hash(data: Data(keys.joined(separator: "\u{0}").utf8))).base64EncodedString()
    }
    func remember(_ profile: BotProfile, pins: [PinSession], host: AppState) {
        guard let first = pins.first else { return }
        let sources = Set(pins.compactMap { pin -> BotShortcut.Source? in
            guard let window = pin.record.source.windowID, let pid = pin.controller.currentTargetPID(),
                  let launched = NSRunningApplication(processIdentifier: pid)?.launchDate else { return nil }
            return .init(window: window, pid: pid, launched: launched)
        })
        let shortcut = BotShortcut(bundle: first.record.source.bundleID, name: first.record.source.appName,
            profile: profile, sources: sources.count == pins.count ? sources : [], scope: scope(profile, host: host))
        write([shortcut] + saved.filter { $0.id != shortcut.id })
    }
    func show(_ message: String) {
        alert = message; notice?.cancel()
        notice = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.alert = ""
        }
    }
    func cancel() {
        operation?.cancel(); operation = nil; loadingID = nil
    }
    func launch(
        _ item: BotQuickItem,
        host: AppState,
        edit: Bool = false,
        newTask: Bool = false,
        focus: String = "",
        project: String = "",
        targetRecordID: UUID? = nil,
        overrideProfile: BotProfile? = nil
    ) {
        let center = host.bots
        guard host.canUseMainFeatures, loadingID == nil else { return }
        guard center.draft == nil else {
            host.openMainHome(section: .bots)
            center.message = "请先保存或取消当前设置。"
            return
        }
        if !edit, !newTask, targetRecordID == nil, let run = active(item, center: center).first {
            if run.paused && run.missingPins.isEmpty {
                run.resume()
            }
            center.open(run.id, event: run.artifact.pending.last?.id); return
        }
        guard let template = BotTemplate.catalog.first(where: { $0.id == item.templateID }) else { show("未找到对应 Bot"); return }
        let binding = saved.first { $0.id == item.id }
        var profile = overrideProfile ?? binding?.profile ?? BotProfile(template)
        if overrideProfile != nil {
            profile.apps.insert(item.bundle)
        } else if binding == nil && !edit {
            // An app click only grants the local preset. Never opt into sending text,
            // sound or images to an external service on the user's behalf.
            profile.mode = "local"; profile.apps = [item.bundle]
            if profile.templateID == "messages" { profile.keyword = UserDefaults.standard.string(forKey: "tally.messageAliases") ?? "" }
        }
        let requirement = focus.isEmpty ? profile.defaultFocus ?? "" : focus
        func configure(_ pins: [PinSession], message: String = "") {
            center.project = project
            center.forceNewSessionDraft = newTask
            center.resumingRecordID = newTask ? nil : targetRecordID
            host.openMainHome(section: .bots)
            center.edit(profile, pin: pins.first?.id, focus: requirement, pins: Set(pins.map(\.id)), quick: true)
            center.message = message
        }
        guard !item.bundle.isEmpty else { configure([]); return }
        guard host.hasScreenRecordingPermission() else {
            host.presentPermissionGuide(for: .pin) { [weak host] in
                guard let host, host.hasScreenRecordingPermission() else { return }
                self.launch(item, host: host, edit: edit, newTask: newTask, focus: focus, project: project, targetRecordID: targetRecordID, overrideProfile: overrideProfile)
            }
            return
        }
        loadingID = item.id
        operation = Task { @MainActor [weak host] in
            defer { if !Task.isCancelled { self.operation = nil; self.loadingID = nil } }
            guard let host else { return }
            let snapshot = try? await WindowDiscovery.fetchSelectableTargets(bundleID: item.bundle)
            guard !Task.isCancelled, center.draft == nil else { return }
            let windows = (snapshot?.windows ?? []).filter { window in
                window.bundleID == item.bundle && window.canFollow
            }
            guard !windows.isEmpty else {
                configure([], message: "未找到可用的\(item.title)窗口，请打开应用后选择窗口。")
                return
            }
            var launches: [Int32: Date] = [:]
            for window in windows { launches[window.processID] = NSRunningApplication(processIdentifier: window.processID)?.launchDate }
            let matches = binding?.matches(windows, launches: launches, scope: self.scope(profile, host: host))
            // WindowDiscovery preserves front-to-back order. Never silently expand to all windows.
            if matches == nil && binding != nil && (windows.count > 1 || binding?.sources.count != 1) {
                configure([], message: "之前选择的窗口已变化，请重新选择。")
                center.suggestedWindows = windows; return
            }
            let selection = matches ?? Array(windows.prefix(1))
            var pins: [PinSession] = []
            for window in selection {
                host.pinWindow(window, observationOnly: true)
                guard let pin = host.sessions.first(where: { $0.record.source.windowID == window.id && $0.record.source.bundleID == item.bundle }) else {
                    center.releaseUnused(); configure([], message: "窗口已变化，请重新选择。")
                    return
                }
                pins.append(pin)
            }
            if edit || (matches == nil && binding != nil && (!profile.local || profile.mic || profile.share || !profile.documents.isEmpty || profile.audio)) {
                configure(pins, message: !edit ? "窗口或数据权限已变化，请重新选择。" : ""); return
            }
            // Another run can finish while these windows are waiting for their first frame.
            self.startingPins = Set(pins.map(\.id))
            defer {
                self.startingPins.removeAll()
                if center.draft == nil { center.releaseUnused() }
            }
            for _ in 0..<45 {
                if pins.allSatisfy({ $0.captureState.isHealthyStreaming && $0.botEligible }) { break }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard !Task.isCancelled, center.draft == nil else { return }
            guard host.canUseMainFeatures, host.hasScreenRecordingPermission() else { return }
            let savedStillValid = binding.map { original in
                self.saved.contains { $0.id == item.id && $0.profile == original.profile && $0.sources == original.sources } &&
                    (matches == nil || original.scope == self.scope(profile, host: host))
            } ?? true
            guard savedStillValid, pins.count == selection.count,
                  zip(pins, selection).allSatisfy({ pin, window in
                      pin.controller.currentTargetPID() == window.processID && pin.controller.currentSpec().windowID == window.id &&
                      pin.controller.currentSpec().normalizedCrop == .full && host.sessions.contains(where: { $0 === pin })
                  }) else { configure(pins, message: "来源或设置已变化，请确认后开始。"); return }
            guard let run = center.start(
                profile,
                pins: pins,
                host: host,
                focus: requirement,
                project: project,
                reuseExisting: !newTask,
                targetRecordID: newTask ? nil : targetRecordID
            ) else {
                configure(pins, message: center.message); return
            }
            center.closePanels(); center.project = project; center.selectedID = run.id; center.eventID = run.artifact.pending.last?.id; center.composing = false
            center.forceNewSessionDraft = false; center.resumingRecordID = nil
            if run.paused { self.show(run.status) }
            else { self.show("已开始 · \(run.artifact.app) · \(pins.count) 窗" + (profile.audio ? " · 已选应用声音" : "")) }
        }
    }
}
