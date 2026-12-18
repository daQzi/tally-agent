import AppKit
import DingPinCore
import Foundation

/// Manages native CLI/IDE Agent Hook lifecycle, window correlation, active-watch gating, and presence routing.
@MainActor @Observable final class AgentHookCenter {
    weak var host: AppState?
    @ObservationIgnored private let server = AgentHookServer()

    var sessions: [String: AgentSessionSnapshot] = [:]
    var unpinnedAlerts: [ObservationEvent] = []
    var statuses: [AgentKind: AgentInstallStatus] = [:]
    var syncedBinaryPath: String = AgentHookInstaller.defaultHookBinaryURL().path
    var statusMessage: String = ""

    @ObservationIgnored private var unpinnedWindowTargets: [UUID: (pid: Int32, windowID: UInt32?, cwd: String, agent: AgentKind)] = [:]
    @ObservationIgnored private var recentHookByPin: [UUID: Date] = [:]
    @ObservationIgnored private var lastHookActivityByPin: [UUID: Date] = [:]
    @ObservationIgnored private var lastHookActivityByAgent: [AgentKind: Date] = [:]
    @ObservationIgnored private var lastUnpinnedCooldown: [String: Date] = [:]

    var codexStatus = ""
    private var checkingCodex = false

    func start() {
        server.start { [weak self] payload in
            Task { @MainActor [weak self] in
                self?.handleRawPayload(payload)
            }
        }
        if host?.persisted.agentHookConfig.enabled == true,
           host?.persisted.agentHookConfig.autoInstallDetectedAgents == true {
            autoInstallDetectedAgents()
        } else {
            syncHookBinary()
            refreshStatuses()
        }
    }

    private func prepareHelper() -> Bool {
        syncHookBinary()
        guard FileManager.default.isExecutableFile(atPath: syncedBinaryPath) else {
            refreshStatuses()
            statusMessage = "无法安装 Tally 事件助手，请重新启动 Tally。"
            return false
        }
        return true
    }

    func autoInstallDetectedAgents() {
        guard prepareHelper() else { return }
        let disabled = Set(host?.persisted.agentHookConfig.disabledAgents ?? [])
        let installedNow = AgentHookInstaller(hookBinaryPath: syncedBinaryPath)
            .autoInstallDetected(disabledAgents: disabled)
        refreshStatuses()
        if !installedNow.isEmpty {
            statusMessage = "已自动配置 \(installedNow.map(\.displayName).joined(separator: "、"))。"
        }
        if statuses[.codex] == .installed, !disabled.contains(where: { $0.lowercased() == "codex" }) {
            reviewCodex(automatic: true)
        }
    }

    func reviewCodex(automatic: Bool = false) {
        guard !checkingCodex, statuses[.codex] == .installed else { return }
        checkingCodex = true
        codexStatus = "正在检查授权"
        Task {
            defer { checkingCodex = false }
            var result = await Self.codexInventory()
            guard statuses[.codex] == .installed else { return }
            let key = "Tally.codex.lastHookReview"
            if result.hasPrefix("review:"), !automatic || UserDefaults.standard.string(forKey: key) != result {
                let alert = NSAlert()
                alert.messageText = "允许 Tally 接收 Codex 事件？"
                alert.informativeText = "Codex 将运行以下本机助手，向 Tally 发送会话开始、提交提示、工具调用、权限请求、完成和中断事件。事件可能包含项目路径和任务内容。只授权这 6 类 Tally Hook，不批准任何工具操作。\n\n\(syncedBinaryPath)"
                alert.addButton(withTitle: "允许接入")
                alert.addButton(withTitle: "稍后")
                alert.buttons.last?.keyEquivalent = "\u{1b}"
                UserDefaults.standard.set(result, forKey: key)
                if alert.runModal() == .alertFirstButtonReturn {
                    result = await Self.codexInventory(confirmed: result)
                }
            }
            switch result {
            case "trusted": codexStatus = "已授权"
            case "disabled": codexStatus = "Codex 中已停用"
            default: codexStatus = result.hasPrefix("review:") ? "待授权" : "请在 Codex 中检查信任"
            }
        }
    }

    nonisolated private static func codexInventory(confirmed: String? = nil) async -> String {
        await Task.detached(priority: .utility) {
            guard let runtime = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("TallyPi"),
                  let script = Bundle.main.resourceURL?.appendingPathComponent("Pi/codex-hooks.mjs") else { return "manual" }
            let process = Process()
            let output = Pipe()
            process.executableURL = runtime
            process.arguments = [script.path] + (confirmed.map { [$0] } ?? [])
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return "manual" }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return "manual" }
            return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    func stop() {
        server.stop()
    }

    func refreshStatuses() {
        let installer = AgentHookInstaller(hookBinaryPath: syncedBinaryPath)
        var next: [AgentKind: AgentInstallStatus] = [:]
        for kind in AgentKind.installableCases {
            next[kind] = installer.detectStatus(for: kind)
        }
        statuses = next
    }

    func install(_ kind: AgentKind) {
        guard prepareHelper() else { return }
        if let host {
            var disabled = host.persisted.agentHookConfig.disabledAgents
            let before = disabled.count
            disabled.removeAll { $0.caseInsensitiveCompare(kind.rawValue) == .orderedSame }
            if disabled.count != before {
                host.persisted.agentHookConfig.disabledAgents = disabled
                host.schedulePersist()
            }
        }
        let installer = AgentHookInstaller(hookBinaryPath: syncedBinaryPath)
        do {
            try installer.install(kind)
            statusMessage = kind.trustNote ?? "已为 \(kind.displayName) 启用原生事件关注。"
            refreshStatuses()
            if kind == .codex { reviewCodex() }
        } catch {
            statusMessage = "安装 \(kind.displayName) Hook 失败：\(error.localizedDescription)"
        }
    }

    func uninstall(_ kind: AgentKind) {
        if let host {
            var disabled = host.persisted.agentHookConfig.disabledAgents
            if !disabled.contains(where: { $0.caseInsensitiveCompare(kind.rawValue) == .orderedSame }) {
                disabled.append(kind.rawValue)
                host.persisted.agentHookConfig.disabledAgents = disabled
                host.schedulePersist()
            }
        }
        let installer = AgentHookInstaller(hookBinaryPath: syncedBinaryPath)
        do {
            try installer.uninstall(kind)
            statusMessage = "已从 \(kind.displayName) 移除 Tally Hook。"
            refreshStatuses()
        } catch {
            statusMessage = "卸载 \(kind.displayName) Hook 失败：\(error.localizedDescription)"
        }
    }

    func recentHookTimestamp(for pinID: UUID) -> Date? {
        recentHookByPin[pinID]
    }

    func nativeHookCoverage(forBundleID bundleID: String, appName: String, pinID: UUID) -> BotNativeHookCoverage {
        guard host?.persisted.agentHookConfig.enabled == true else { return .none }
        let disabled = Set((host?.persisted.agentHookConfig.disabledAgents ?? []).map { $0.lowercased() })
        let now = Date()

        if let pinAt = lastHookActivityByPin[pinID], now.timeIntervalSince(pinAt) < 1800 {
            return .activeRecently
        }

        if let kind = AgentKind.installableCases.first(where: { isDirectAgentApp(bundleID: bundleID, appName: appName, agent: $0) }),
           !disabled.contains(kind.rawValue.lowercased()),
           statuses[kind] == .installed {
            if let agentAt = lastHookActivityByAgent[kind], now.timeIntervalSince(agentAt) < 1800 {
                return .activeRecently
            }
            return .installedUnverified
        }

        return .none
    }

    func visitUnpinnedAlert(_ event: ObservationEvent) {
        let meta = unpinnedWindowTargets.removeValue(forKey: event.id)
        unpinnedAlerts.removeAll { $0.id == event.id }
        if !event.id.uuidString.isEmpty {
            MacSystemNotificationNotifier.shared.dismissBotAlerts([event.id])
        }
        host?.refreshSpatialHUDs()
        guard let meta else { return }
        if !WindowDiscovery.activateSourceWindow(pid: meta.pid, windowID: meta.windowID) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let snap = try? await WindowDiscovery.fetchSelectableTargets()
                if let match = snap?.windows.first(where: {
                    $0.processID == meta.pid ||
                    (!meta.cwd.isEmpty && $0.title.localizedCaseInsensitiveContains(URL(fileURLWithPath: meta.cwd).lastPathComponent))
                }) {
                    WindowDiscovery.activateSourceWindow(pid: match.processID, windowID: match.windowID, frame: match.frame)
                }
                self.host?.refreshSpatialHUDs()
            }
        }
    }

    func markUnpinnedAlertsRead(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        unpinnedAlerts.removeAll { ids.contains($0.id) }
        for id in ids {
            unpinnedWindowTargets.removeValue(forKey: id)
        }
        MacSystemNotificationNotifier.shared.dismissBotAlerts(ids)
        host?.refreshSpatialHUDs()
    }

    func handleRawPayload(_ raw: AgentHookRawPayload) {
        guard let host, host.persisted.agentHookConfig.enabled else { return }
        guard let event = AgentHookNormalizer.normalize(raw) else { return }

        let cfg = host.persisted.agentHookConfig
        guard !cfg.disabledAgents.contains(where: { $0.lowercased() == event.agent.rawValue }) else { return }
        let isMuted = cfg.mutedDirectories.contains { dir in
            let clean = dir.trimmingCharacters(in: .whitespacesAndNewlines)
            return !clean.isEmpty && (event.cwd == clean || event.cwd.hasPrefix(clean + "/"))
        }

        let matches = findMatchingRuns(for: event, host: host)
        let primaryMatch = matches.first

        let now = Date()
        lastHookActivityByAgent[event.agent] = now

        sessions[event.sessionID] = AgentSessionSnapshot(
            id: event.sessionID,
            agent: event.agent,
            sessionID: event.sessionID,
            cwd: event.cwd,
            projectName: event.projectName,
            phase: event.phase,
            headline: event.headline,
            detail: event.detail,
            matchedPinID: primaryMatch?.pin.id,
            matchedWindowID: primaryMatch?.pin.record.source.windowID,
            matchedPID: primaryMatch?.pin.controller.currentTargetPID() ?? event.ancestorPIDs.first,
            updatedAt: now,
            lastAlertAt: event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) ? now : sessions[event.sessionID]?.lastAlertAt
        )
        pruneOldSessions()

        // Strict global mute / pause kill-switch: always update internal session state, never notify or push.
        guard !host.persisted.watchAlertsPaused, !isMuted else { return }

        if !matches.isEmpty {
            for (run, pin) in matches {
                lastHookActivityByPin[pin.id] = now
                if event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) {
                    recentHookByPin[pin.id] = now
                }
                run.receiveAgentHookEvent(event, pin: pin)
            }
            return
        }

        // Strict active-watch gating: by default do NOT notify or push if no running watch covers this window.
        guard cfg.autoWatchUnpinnedSessions,
              event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) else {
            return
        }

        dispatchUnpinnedAlert(event, host: host)
    }

    private func dispatchUnpinnedAlert(_ event: AgentHookEvent, host: AppState) {
        let dedupKey = "\(event.sessionID):\(event.phase.rawValue):\(event.headline)"
        if let prev = lastUnpinnedCooldown[dedupKey], Date().timeIntervalSince(prev) < 10 {
            return
        }
        lastUnpinnedCooldown[dedupKey] = Date()
        lastUnpinnedCooldown = lastUnpinnedCooldown.filter { Date().timeIntervalSince($0.value) < 60 }

        let routing = host.presenceRoutingDecision(
            forPIDs: [event.pid] + event.ancestorPIDs,
            windowID: nil,
            allowRemote: host.companionController?.allowControl ?? false
        )

        let severity: WatchAlertSeverity = switch event.phase {
        case .failed: .warning
        case .needsAttention: .warning
        case .completed: .success
        case .working, .idle: .info
        }

        let obs = ObservationEvent(
            source: event.agent.displayName,
            text: event.summaryText,
            at: Date(),
            pinID: nil,
            handled: routing.updateCapsuleAndDock ? false : true,
            title: event.displayTitle,
            markdown: event.markdownText,
            severity: severity.rawValue
        )

        if routing.updateCapsuleAndDock {
            unpinnedAlerts.insert(obs, at: 0)
            if unpinnedAlerts.count > 24 {
                let overflow = unpinnedAlerts.dropFirst(24)
                for old in overflow { unpinnedWindowTargets.removeValue(forKey: old.id) }
                unpinnedAlerts = Array(unpinnedAlerts.prefix(24))
            }
            unpinnedWindowTargets[obs.id] = (
                pid: event.ancestorPIDs.first ?? event.pid,
                windowID: nil,
                cwd: event.cwd,
                agent: event.agent
            )
        }

        let alert = WatchAlertEvent(
            id: obs.id,
            pinID: UUID(),
            pinTitle: event.projectName.isEmpty ? event.agent.displayName : event.projectName,
            ruleKind: event.phase == .needsAttention ? .awaitingConfirmation : .idleCompletion,
            severity: severity,
            headline: event.headline,
            ocrExcerpt: event.detail,
            triggeredAt: obs.at,
            markdownBody: event.markdownText
        )

        if routing.showDesktopBanner && host.persisted.watchSystemNotificationEnabled {
            let hide = host.persisted.watchNotificationHideDetails
            MacSystemNotificationNotifier.shared.postWatchAlert(
                pinID: alert.pinID,
                appName: event.agent.displayName,
                headline: hide ? "有新的 Agent 提醒" : event.agent.displayName,
                body: hide ? "点击返回原窗口" : String(obs.previewText.prefix(160)),
                severity: severity,
                runID: nil,
                eventID: obs.id
            )
        }

        if routing.dispatchExternalWebhook && host.persisted.agentHookConfig.botExternalPushEnabled {
            host.dispatchExternalPush(alert: alert, pinID: nil)
        }

        host.refreshSpatialHUDs()
    }

    private func findMatchingRuns(for event: AgentHookEvent, host: AppState) -> [(run: BotRun, pin: PinSession)] {
        let activeRuns = host.bots.runs.filter { !$0.paused && !$0.finishing }
        guard !activeRuns.isEmpty else { return [] }

        let pidSet = Set([event.pid] + event.ancestorPIDs)
        var pidMatched: [(BotRun, PinSession)] = []

        for run in activeRuns {
            for pin in host.sessions where run.targets[pin.id] != nil && !run.missingPins.contains(pin.id) {
                if let targetPID = pin.controller.currentTargetPID(), targetPID > 0, pidSet.contains(targetPID) {
                    pidMatched.append((run, pin))
                }
            }
        }
        if !pidMatched.isEmpty {
            return pidMatched
        }

        // Secondary match: active terminal / IDE / coding Bot whose window title contains projectName.
        if event.projectName.count >= 2 {
            var titleMatched: [(BotRun, PinSession)] = []
            for run in activeRuns where isLikelyAgentContainer(bundleID: run.bundle, appName: run.artifact.app, agent: event.agent) {
                for pin in host.sessions where run.targets[pin.id] != nil && !run.missingPins.contains(pin.id) {
                    let title = host.studioWindowTitle(for: pin)
                    if title.localizedCaseInsensitiveContains(event.projectName) {
                        titleMatched.append((run, pin))
                    }
                }
            }
            if !titleMatched.isEmpty {
                return titleMatched
            }
        }

        // Tertiary fallback: direct app identity match when there is an unambiguous active Bot for that app.
        let appMatchedRuns = activeRuns.filter { isDirectAgentApp(bundleID: $0.bundle, appName: $0.artifact.app, agent: event.agent) }
        if appMatchedRuns.count == 1, let soleRun = appMatchedRuns.first {
            let activePins = host.sessions.filter { soleRun.targets[$0.id] != nil && !soleRun.missingPins.contains($0.id) }
            if !event.projectName.isEmpty,
               let titleHit = activePins.first(where: { host.studioWindowTitle(for: $0).localizedCaseInsensitiveContains(event.projectName) }) {
                return [(soleRun, titleHit)]
            }
            if let firstPin = activePins.first {
                return [(soleRun, firstPin)]
            }
        }

        return []
    }

    private func isDirectAgentApp(bundleID: String, appName: String, agent: AgentKind) -> Bool {
        let hay = (bundleID + " " + appName).lowercased()
        switch agent {
        case .antigravity: return hay.contains("antigravity")
        case .cursor: return hay.contains("cursor")
        case .windsurf: return hay.contains("windsurf") || hay.contains("codeium")
        case .trae: return hay.contains("trae")
        case .kiro: return hay.contains("kiro")
        case .codex: return hay.contains("codex") || hay.contains("aperitif")
        case .workBuddy: return hay.contains("workbuddy") || hay.contains("codebuddy")
        case .deepSeekHarness: return hay.contains("deepseek") || hay.contains("dsh")
        case .cline: return hay.contains("cline")
        case .qwenCode: return hay.contains("qwen")
        case .iFlow: return hay.contains("iflow")
        case .augment: return hay.contains("augment")
        case .claudeCode: return hay.contains("claude")
        default: return false
        }
    }

    private func isLikelyAgentContainer(bundleID: String, appName: String, agent: AgentKind) -> Bool {
        if isDirectAgentApp(bundleID: bundleID, appName: appName, agent: agent) { return true }
        let hay = (bundleID + " " + appName).lowercased()
        let containers = [
            "terminal", "iterm", "ghostty", "wezterm", "alacritty", "kitty", "warp",
            "tabby", "hyper", "rio", "cmux", "vscode", "code", "zed", "fleet",
            "cursor", "windsurf", "trae", "kiro", "droid", "factory", "codex",
            "claude", "workbuddy", "codebuddy", "deepseek", "dsh", "cline", "qwen", "iflow", "augment", "antigravity", "chatgpt", "orca", "xcode", "idea"
        ]
        return containers.contains { hay.contains($0) }
    }

    private func pruneOldSessions() {
        guard sessions.count > 40 else { return }
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        sessions = sessions.filter { $0.value.updatedAt > cutoff }
    }

    private func syncHookBinary() {
        let dstURL = AgentHookInstaller.defaultHookBinaryURL()
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.url(forAuxiliaryExecutable: "tally-hook"),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("tally-hook"),
            locateDebugSwiftPMBinary()
        ]

        guard let srcURL = candidates.compactMap({ $0 }).first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            syncedBinaryPath = dstURL.path
            return
        }

        do {
            try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let needsCopy: Bool
            if fm.fileExists(atPath: dstURL.path) {
                let srcAttr = try? fm.attributesOfItem(atPath: srcURL.path)
                let dstAttr = try? fm.attributesOfItem(atPath: dstURL.path)
                let srcSize = srcAttr?[.size] as? UInt64
                let dstSize = dstAttr?[.size] as? UInt64
                let srcDate = srcAttr?[.modificationDate] as? Date
                let dstDate = dstAttr?[.modificationDate] as? Date
                needsCopy = (srcSize != dstSize) || (srcDate != nil && dstDate != nil && srcDate! > dstDate!)
            } else {
                needsCopy = true
            }
            if needsCopy {
                let tmpURL = dstURL.deletingLastPathComponent().appendingPathComponent(".tally-hook.tmp.\(UUID().uuidString)")
                if fm.fileExists(atPath: tmpURL.path) { try? fm.removeItem(at: tmpURL) }
                try fm.copyItem(at: srcURL, to: tmpURL)
                _ = Darwin.chmod(tmpURL.path, 0o755)
                if fm.fileExists(atPath: dstURL.path) {
                    _ = try fm.replaceItemAt(dstURL, withItemAt: tmpURL)
                } else {
                    try fm.moveItem(at: tmpURL, to: dstURL)
                }
            }
        } catch {
            DiagnosticLogger.app.warning("Failed to sync tally-hook binary: \(error.localizedDescription)")
        }
        syncedBinaryPath = dstURL.path
    }

    private func locateDebugSwiftPMBinary() -> URL? {
        #if DEBUG
        let repoBin = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".build/debug/tally-hook")
        return FileManager.default.isExecutableFile(atPath: repoBin.path) ? repoBin : nil
        #else
        return nil
        #endif
    }
}
