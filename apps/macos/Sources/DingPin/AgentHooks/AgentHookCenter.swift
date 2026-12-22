import AppKit
import CryptoKit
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

    @ObservationIgnored private var unpinnedWindowTargets: [UUID: (pid: Int32, ancestorPIDs: [Int32], windowID: UInt32?, cwd: String, projectName: String, agent: AgentKind)] = [:]
    @ObservationIgnored private var recentHookByPin: [UUID: Date] = [:]
    @ObservationIgnored private var lastHookActivityByPin: [UUID: Date] = [:]
    @ObservationIgnored private var lastHookActivityByAgent: [AgentKind: Date] = [:]
    @ObservationIgnored private var lastUnpinnedCooldown: [String: Date] = [:]

    var codexStatus = ""
    private var checkingCodex = false
    var onSessionsChanged: (@MainActor () -> Void)?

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

    /// Re-checks installed coding tools (e.g. after login or app foreground) and auto-enables newly installed agents.
    func rescanIfNeeded() {
        guard host?.persisted.agentHookConfig.enabled == true,
              host?.persisted.agentHookConfig.autoInstallDetectedAgents == true else {
            refreshStatuses()
            return
        }
        autoInstallDetectedAgents()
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
            Self.runNativeCodexInventory(confirmed: confirmed)
        }.value
    }

    nonisolated private static func runNativeCodexInventory(confirmed: String?) -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates: [String] = ["/Applications", "\(home)/Applications"].flatMap { root in
            ["ChatGPT", "Codex"].flatMap { app in
                [
                    "\(root)/\(app).app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                    "\(root)/\(app).app/Contents/Resources/codex",
                ]
            }
        } + [
            "\(home)/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "\(home)/.npm-global/bin/codex",
        ]
        guard let executable = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            return "manual"
        }
        let configDir = "\(home)/.codex"
        if let envHome = ProcessInfo.processInfo.environment["CODEX_HOME"], !envHome.isEmpty,
           URL(fileURLWithPath: envHome).standardizedFileURL.path != URL(fileURLWithPath: configDir).standardizedFileURL.path {
            return "manual"
        }
        let hooksFile = "\(configDir)/hooks.json"
        let binary = "\(home)/Library/Application Support/Tally/bin/tally-hook"
        guard let originalURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("tally-hook"),
              let hookAttrs = try? fm.attributesOfItem(atPath: hooksFile),
              (hookAttrs[.type] as? FileAttributeType) == .typeRegular,
              let binAttrs = try? fm.attributesOfItem(atPath: binary),
              (binAttrs[.type] as? FileAttributeType) == .typeRegular,
              let origData = try? Data(contentsOf: originalURL),
              let binData = try? Data(contentsOf: URL(fileURLWithPath: binary)),
              origData == binData
        else { return "manual" }
        if binary.rangeOfCharacter(from: CharacterSet(charactersIn: "\"`$%\r\n")) != nil {
            return "manual"
        }

        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = URL(fileURLWithPath: home)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "manual" }

        let killTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        killTimer.schedule(deadline: .now() + .seconds(8))
        killTimer.setEventHandler {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        killTimer.resume()
        defer {
            killTimer.cancel()
            try? stdinPipe.fileHandleForWriting.close()
            if process.isRunning {
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(1)) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }

        var readBuffer = Data()
        let reader = stdoutPipe.fileHandleForReading
        let writer = stdinPipe.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)

        func readLine() -> String? {
            while true {
                if let nl = readBuffer.firstIndex(of: 0x0a) {
                    let slice = readBuffer.subdata(in: readBuffer.startIndex..<nl)
                    readBuffer.removeSubrange(readBuffer.startIndex...nl)
                    return String(data: slice, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                }
                let chunk = reader.availableData
                if chunk.isEmpty {
                    guard !readBuffer.isEmpty else { return nil }
                    let tail = String(data: readBuffer, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    readBuffer.removeAll()
                    return tail
                }
                readBuffer.append(chunk)
            }
        }

        var nextID = 0
        func rpc(_ method: String, params: [String: Any]) -> [String: Any]? {
            nextID += 1
            let reqID = nextID
            let payload: [String: Any] = ["method": method, "params": params, "id": reqID]
            guard var data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
            data.append(0x0a)
            do { try writer.write(contentsOf: data) } catch { return nil }
            while let line = readLine() {
                guard let lineData = line.data(using: .utf8),
                      let msg = (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any]
                else { continue }
                guard (msg["id"] as? Int) == reqID else { continue }
                if msg["error"] != nil { return nil }
                return msg["result"] as? [String: Any]
            }
            return nil
        }

        func reviewInventory() -> (status: String, updates: [String: [String: String]]?) {
            guard let result = rpc("hooks/list", params: ["cwds": [home]]),
                  let dataArr = result["data"] as? [[String: Any]],
                  let entry = dataArr.first else {
                return ("manual", nil)
            }
            let errors = entry["errors"] as? [Any] ?? []
            let warnings = entry["warnings"] as? [Any] ?? []
            guard errors.isEmpty, warnings.isEmpty,
                  let hooks = entry["hooks"] as? [[String: Any]] else {
                return ("manual", nil)
            }
            let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "Stop", "Interrupt"]
            var pendingPairs: [[Any]] = []
            var updates: [String: [String: String]] = [:]
            for name in events {
                let lowerEvent = name.prefix(1).lowercased() + name.dropFirst()
                let expectedCmd = "\"\(binary)\" --agent codex --event \(name)"
                let matches = hooks.filter { h in
                    (h["source"] as? String) == "user"
                        && (h["sourcePath"] as? String) == hooksFile
                        && (h["handlerType"] as? String) == "command"
                        && (h["eventName"] as? String) == lowerEvent
                        && (h["command"] as? String) == expectedCmd
                }
                guard matches.count == 1, let h = matches.first else { return ("manual", nil) }
                if (h["enabled"] as? Bool) != true { return ("disabled", nil) }
                let trust = h["trustStatus"] as? String ?? ""
                if trust == "trusted" { continue }
                let isManaged = (h["isManaged"] as? Bool) ?? false
                let isAsync = (h["async"] as? Bool) ?? false
                let hasMatcher = !(h["matcher"] as? String ?? "").isEmpty
                let hasPlugin = !(h["pluginId"] as? String ?? "").isEmpty
                let hasEnv = !(h["environmentId"] as? String ?? "").isEmpty
                guard trust == "untrusted", !isManaged, !isAsync, !hasMatcher, !hasPlugin, !hasEnv,
                      let key = h["key"] as? String, !key.isEmpty,
                      let curHash = h["currentHash"] as? String, !curHash.isEmpty else {
                    return ("manual", nil)
                }
                pendingPairs.append([key, ["trusted_hash": curHash]])
                updates[key] = ["trusted_hash": curHash]
            }
            if pendingPairs.isEmpty { return ("trusted", nil) }
            guard let jsonBytes = try? JSONSerialization.data(withJSONObject: pendingPairs) else {
                return ("manual", nil)
            }
            let digest = SHA256.hash(data: jsonBytes).map { String(format: "%02x", $0) }.joined()
            return ("review:\(digest)", updates)
        }

        guard rpc(
            "initialize",
            params: [
                "clientInfo": ["name": "tally", "version": "1"],
                "capabilities": ["experimentalApi": true],
            ]
        ) != nil else { return "manual" }
        try? writer.write(contentsOf: Data("{\"method\":\"initialized\"}\n".utf8))

        let current = reviewInventory()
        guard let confirmed, let updates = current.updates, confirmed == current.status else {
            return current.status
        }
        guard rpc(
            "config/batchWrite",
            params: [
                "edits": [[
                    "keyPath": "hooks.state",
                    "value": updates,
                    "mergeStrategy": "upsert",
                ]],
                "reloadUserConfig": true,
            ]
        ) != nil else { return "manual" }
        return reviewInventory().status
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
        if let meta {
            activateAgentWindow(
                agent: meta.agent,
                projectName: meta.projectName,
                cwd: meta.cwd,
                matchedPID: meta.pid > 0 ? meta.pid : nil,
                ancestorPIDs: meta.ancestorPIDs,
                matchedWindowID: meta.windowID
            )
            return
        }
        if let fallbackSession = sessions.values
            .sorted(by: { $0.updatedAt > $1.updatedAt })
            .first(where: { $0.agent.displayName == event.source }) {
            activateSessionWindow(fallbackSession)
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

        let resolvedAncestors = expandedAncestorChain(from: event.ancestorPIDs + (event.pid > 0 ? [event.pid] : []))
        let previousSession = sessions[event.sessionID]
        let resolvedGUIPID = primaryMatch?.pin.controller.currentTargetPID()
            ?? resolveLiveGUIPID(from: resolvedAncestors)
            ?? previousSession?.matchedPID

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
            matchedWindowID: primaryMatch?.pin.record.source.windowID ?? previousSession?.matchedWindowID,
            matchedPID: resolvedGUIPID,
            ancestorPIDs: resolvedAncestors.isEmpty ? (previousSession?.ancestorPIDs ?? []) : resolvedAncestors,
            updatedAt: now,
            lastAlertAt: event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) ? now : previousSession?.lastAlertAt
        )
        pruneOldSessions()
        onSessionsChanged?()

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

        // In Tally's dual-line Agent Companion model, all detected coding agent sessions are first-class
        // and notify directly without requiring a pinned watch window.
        guard event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) else {
            return
        }

        dispatchUnpinnedAlert(event, host: host)
    }

    /// Receives a Sharkode-style voice-to-draft or quick-chip reply from the paired mobile client,
    /// activates the corresponding coding agent window, and injects the text via pasteboard + optional Return.
    @discardableResult
    func receiveMobileVoiceDraftReply(_ reply: AgentVoiceReplyPayload) -> Bool {
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let target = sessions[reply.sessionID]
            ?? sessions.values.sorted(by: { $0.updatedAt > $1.updatedAt }).first(where: {
                reply.agent.isEmpty || $0.agent.rawValue.caseInsensitiveCompare(reply.agent) == .orderedSame
            })
        guard let target else { return false }

        activateSessionWindow(target)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)

        if AXIsProcessTrusted() {
            let src = CGEventSource(stateID: .hidSystemState)
            // Cmd+V
            if let vDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),
               let vUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) {
                vDown.flags = .maskCommand
                vUp.flags = .maskCommand
                vDown.post(tap: .cghidEventTap)
                vUp.post(tap: .cghidEventTap)
            }
            if reply.submit {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if let rDown = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: true),
                       let rUp = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: false) {
                        rDown.post(tap: .cghidEventTap)
                        rUp.post(tap: .cghidEventTap)
                    }
                }
            }
        }

        let now = Date()
        sessions[target.sessionID] = AgentSessionSnapshot(
            id: target.sessionID,
            agent: target.agent,
            sessionID: target.sessionID,
            cwd: target.cwd,
            projectName: target.projectName,
            phase: .working,
            headline: "已收到手机指令 · 正在执行",
            detail: "来自手机草稿：\(String(text.prefix(160)))",
            matchedPinID: target.matchedPinID,
            matchedWindowID: target.matchedWindowID,
            matchedPID: target.matchedPID,
            ancestorPIDs: target.ancestorPIDs,
            updatedAt: now,
            lastAlertAt: target.lastAlertAt
        )
        unpinnedAlerts.removeAll { $0.source == target.agent.displayName }
        onSessionsChanged?()
        return true
    }

    func activateSessionWindow(_ session: AgentSessionSnapshot) {
        activateAgentWindow(
            agent: session.agent,
            projectName: session.projectName,
            cwd: session.cwd,
            matchedPID: session.matchedPID,
            ancestorPIDs: session.ancestorPIDs,
            matchedWindowID: session.matchedWindowID
        )
    }

    private func activateAgentWindow(
        agent: AgentKind,
        projectName: String,
        cwd: String,
        matchedPID: Int32?,
        ancestorPIDs: [Int32],
        matchedWindowID: UInt32?
    ) {
        let runningApps = collectRunningAppCandidates()
        let liveWindows = collectLiveWindowCandidates(runningApps: runningApps)
        let expandedAncestors = expandedAncestorChain(
            from: ([matchedPID].compactMap { $0 } + ancestorPIDs).filter { $0 > 0 }
        )
        let titleHint = projectName.isEmpty
            ? (cwd.isEmpty ? nil : URL(fileURLWithPath: cwd).lastPathComponent)
            : projectName

        if let resolved = AgentWindowTargetResolver.resolveTarget(
            agent: agent,
            projectName: projectName,
            cwd: cwd,
            matchedPID: matchedPID,
            ancestorPIDs: expandedAncestors,
            matchedWindowID: matchedWindowID,
            runningApps: runningApps,
            windows: liveWindows
        ) {
            if WindowDiscovery.activateSourceWindow(
                pid: resolved.pid,
                windowID: resolved.windowID,
                preferredTitle: titleHint
            ) {
                return
            }
        }

        // Async ScreenCaptureKit fallback when CGWindowList/AX could not see titles or windows on another Space.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snap = try? await WindowDiscovery.fetchSelectableTargets()
            let scWindows = (snap?.windows ?? []).map {
                AgentWindowTargetResolver.WindowCandidate(
                    pid: $0.processID,
                    windowID: $0.windowID,
                    title: $0.title,
                    bundleID: $0.bundleID,
                    appName: $0.appName
                )
            }
            let currentApps = self.collectRunningAppCandidates()
            if let resolved = AgentWindowTargetResolver.resolveTarget(
                agent: agent,
                projectName: projectName,
                cwd: cwd,
                matchedPID: matchedPID,
                ancestorPIDs: expandedAncestors,
                matchedWindowID: matchedWindowID,
                runningApps: currentApps,
                windows: scWindows
            ) {
                let frame = snap?.windows.first(where: { $0.windowID == resolved.windowID })?.frame
                _ = WindowDiscovery.activateSourceWindow(
                    pid: resolved.pid,
                    windowID: resolved.windowID,
                    frame: frame,
                    preferredTitle: titleHint
                )
            }
        }
    }

    private func collectRunningAppCandidates() -> [AgentWindowTargetResolver.RunningAppCandidate] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid > 0, pid != ownPID, !app.isTerminated else { return nil }
            return AgentWindowTargetResolver.RunningAppCandidate(
                pid: pid,
                bundleID: app.bundleIdentifier ?? "",
                appName: app.localizedName ?? "",
                isRegularApp: app.activationPolicy == .regular
            )
        }
    }

    private func collectLiveWindowCandidates(
        runningApps: [AgentWindowTargetResolver.RunningAppCandidate]
    ) -> [AgentWindowTargetResolver.WindowCandidate] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let appsByPID = Dictionary(uniqueKeysWithValues: runningApps.map { ($0.pid, $0) })
        var results: [AgentWindowTargetResolver.WindowCandidate] = []
        var seenWindowIDs = Set<UInt32>()

        // 1. AX windows across relevant running GUI apps (preserves real titles even without Screen Recording).
        if AXIsProcessTrusted() {
            for app in runningApps where app.isRegularApp {
                for axWin in AXWindowLookup.allWindows(pid: app.pid) {
                    guard let wid = AXWindowLookup.windowID(of: axWin), wid != 0 else { continue }
                    guard seenWindowIDs.insert(wid).inserted else { continue }
                    let title = (AXWindowLookup.title(of: axWin) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    results.append(AgentWindowTargetResolver.WindowCandidate(
                        pid: app.pid,
                        windowID: wid,
                        title: title,
                        bundleID: app.bundleID,
                        appName: app.appName
                    ))
                }
            }
        }

        // 2. CGWindowList (.optionAll) catches windows across Spaces / non-AX apps.
        if let rawList = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in rawList {
                guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      pid > 0, pid != ownPID else { continue }
                let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
                guard layer == 0 else { continue }
                guard let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      wid != 0 else { continue }
                if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let rect = CGRect(dictionaryRepresentation: boundsDict),
                   (rect.width < 120 || rect.height < 80) {
                    continue
                }
                let cgTitle = (info[kCGWindowName as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if seenWindowIDs.contains(wid) {
                    if !cgTitle.isEmpty,
                       let idx = results.firstIndex(where: { $0.windowID == wid && $0.title.isEmpty }) {
                        let prev = results[idx]
                        results[idx] = AgentWindowTargetResolver.WindowCandidate(
                            pid: prev.pid,
                            windowID: prev.windowID,
                            title: cgTitle,
                            bundleID: prev.bundleID,
                            appName: prev.appName
                        )
                    }
                    continue
                }
                seenWindowIDs.insert(wid)
                let app = appsByPID[pid]
                results.append(AgentWindowTargetResolver.WindowCandidate(
                    pid: pid,
                    windowID: wid,
                    title: cgTitle,
                    bundleID: app?.bundleID ?? "",
                    appName: app?.appName ?? (info[kCGWindowOwnerName as String] as? String ?? "")
                ))
            }
        }
        return results
    }

    private func resolveLiveGUIPID(from candidatePIDs: [Int32]) -> Int32? {
        let runningApps = collectRunningAppCandidates()
        return AgentWindowTargetResolver.resolveGUIProcessID(
            candidatePIDs: candidatePIDs,
            runningApps: runningApps
        )
    }

    /// Walks up `kp_eproc.e_ppid` from every still-alive PID in `seedPIDs` so we never stop at a helper/shell.
    private func expandedAncestorChain(from seedPIDs: [Int32], limit: Int = 20) -> [Int32] {
        var result: [Int32] = []
        var seen = Set<Int32>()
        for seed in seedPIDs where seed > 1 {
            var current = seed
            while current > 1, result.count < limit, seen.insert(current).inserted {
                result.append(current)
                var info = kinfo_proc()
                var size = MemoryLayout<kinfo_proc>.stride
                var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
                guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
                      size == MemoryLayout<kinfo_proc>.stride else {
                    break
                }
                let next = info.kp_eproc.e_ppid
                if next <= 1 || next == current { break }
                current = next
            }
        }
        return result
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
            let expanded = expandedAncestorChain(from: event.ancestorPIDs + (event.pid > 0 ? [event.pid] : []))
            let guiPID = resolveLiveGUIPID(from: expanded) ?? event.ancestorPIDs.first ?? event.pid
            unpinnedWindowTargets[obs.id] = (
                pid: guiPID,
                ancestorPIDs: expanded,
                windowID: nil,
                cwd: event.cwd,
                projectName: event.projectName,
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

        // Always wake the unified desktop capsule so agent hook alerts never disappear silently.
        host.ensureCapsuleVisibleForAlert()
        host.refreshSpatialHUDs()
        host.companionController?.pushAgentHooksFeed()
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
        AgentWindowTargetResolver.isDirectAgentApp(bundleID: bundleID, appName: appName, agent: agent)
    }

    private func isLikelyAgentContainer(bundleID: String, appName: String, agent: AgentKind) -> Bool {
        AgentWindowTargetResolver.isLikelyAgentContainer(bundleID: bundleID, appName: appName, agent: agent)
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
