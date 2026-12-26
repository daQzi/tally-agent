import AppKit
import ApplicationServices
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

    @ObservationIgnored private var unpinnedWindowTargets: [UUID: (pid: Int32, ancestorPIDs: [Int32], windowID: UInt32?, cwd: String, projectName: String, agent: AgentKind, sessionID: String, envContext: [String: String]?)] = [:]
    @ObservationIgnored private var recentHookByPin: [UUID: Date] = [:]
    @ObservationIgnored private var lastHookActivityByPin: [UUID: Date] = [:]
    @ObservationIgnored private var lastHookActivityByAgent: [AgentKind: Date] = [:]
    @ObservationIgnored private var lastUnpinnedCooldown: [String: Date] = [:]
    @ObservationIgnored private var staleSweepTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceActivationObserver: NSObjectProtocol?
    @ObservationIgnored private var focusDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var focusPollTask: Task<Void, Never>?

    var codexStatus = ""
    private var checkingCodex = false
    var onSessionsChanged: (@MainActor () -> Void)?

    func start() {
        server.start { [weak self] payload in
            Task { @MainActor [weak self] in
                self?.handleRawPayload(payload)
            }
        }
        startFocusMonitoring()
        staleSweepTask?.cancel()
        staleSweepTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                self.reconcileStaleWorkingSessions()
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

    @discardableResult
    func reconcileStaleWorkingSessions(
        now: Date = Date(),
        timeoutSeconds: TimeInterval = 180,
        notify: Bool = true
    ) -> Bool {
        let result = AgentSessionSnapshot.markStaleWorkingSessions(
            sessions,
            now: now,
            timeoutSeconds: timeoutSeconds
        )
        guard result.changed else { return false }
        sessions = result.updated
        if notify {
            onSessionsChanged?()
            host?.refreshSpatialHUDs()
        }
        return true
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
            let events = AgentHookInstaller.expectedEventNames(for: .codex)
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
        stopFocusMonitoring()
        staleSweepTask?.cancel()
        staleSweepTask = nil
        server.stop()
    }

    private func startFocusMonitoring() {
        stopFocusMonitoring()
        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleFocusedWindowAutoDismiss()
            }
        }
        // Lightweight periodic check while unread alerts exist so switching tabs/windows inside
        // the already-frontmost IDE or terminal also auto-clears matching session alerts.
        focusPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled, let self else { break }
                guard !self.unpinnedAlerts.isEmpty else { continue }
                self.reconcileFocusedWindowAutoDismiss()
            }
        }
    }

    private func stopFocusMonitoring() {
        if let obs = workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceActivationObserver = nil
        }
        focusDebounceTask?.cancel()
        focusDebounceTask = nil
        focusPollTask?.cancel()
        focusPollTask = nil
    }

    private func scheduleFocusedWindowAutoDismiss() {
        focusDebounceTask?.cancel()
        guard !unpinnedAlerts.isEmpty else { return }
        focusDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled, let self else { return }
            self.reconcileFocusedWindowAutoDismiss()
        }
    }

    func reconcileFocusedWindowAutoDismiss() {
        guard let host,
              host.persisted.autoDismissAlertsOnFocus,
              !unpinnedAlerts.isEmpty,
              !host.isHostScreenLocked,
              let frontApp = NSWorkspace.shared.frontmostApplication else { return }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = frontApp.processIdentifier
        guard frontPID > 0, frontPID != ownPID else { return }

        let frontBundleID = frontApp.bundleIdentifier ?? ""
        let frontAppName = frontApp.localizedName ?? ""

        var focusedWindowID: UInt32?
        var focusedWindowTitle: String?
        var frontAppWindowCount = 1
        if AXIsProcessTrusted() {
            focusedWindowID = AXWindowLookup.focusedWindowID(pid: frontPID)
            let axWindows = AXWindowLookup.allWindows(pid: frontPID)
            frontAppWindowCount = max(1, axWindows.count)
            if let focusedWindowID,
               let axWin = axWindows.first(where: { AXWindowLookup.windowID(of: $0) == focusedWindowID }) {
                focusedWindowTitle = AXWindowLookup.title(of: axWin)
            } else if let firstWin = axWindows.first {
                focusedWindowTitle = AXWindowLookup.title(of: firstWin)
            }
        }

        let unreadCountForFrontPID = unpinnedAlerts.reduce(into: 0) { count, alert in
            let meta = unpinnedWindowTargets[alert.id]
            let pid = meta?.pid ?? alert.matchedPID
            let ancestors = meta?.ancestorPIDs ?? []
            if pid == frontPID || ancestors.contains(frontPID) {
                count += 1
            }
        }

        var matchedAlertIDs = Set<UUID>()
        var matchedSessionIDs = Set<String>()

        for alert in unpinnedAlerts {
            let meta = unpinnedWindowTargets[alert.id]
            let alertAgent = meta?.agent ?? AgentKind.fromCLIIdentifier(alert.source)
            let alertPID = meta?.pid ?? alert.matchedPID
            let alertAncestors = meta?.ancestorPIDs ?? []
            let alertWindowID = meta?.windowID ?? alert.matchedWindowID
            let alertProject = meta?.projectName ?? alert.projectName ?? ""
            let alertCwd = meta?.cwd ?? alert.cwd ?? ""
            let alertSessionID = meta?.sessionID ?? alert.sessionID

            if AgentFocusMatcher.matchesFocusedWindow(
                frontPID: frontPID,
                frontBundleID: frontBundleID,
                frontAppName: frontAppName,
                focusedWindowID: focusedWindowID,
                focusedWindowTitle: focusedWindowTitle,
                frontAppWindowCount: frontAppWindowCount,
                alertAgent: alertAgent,
                alertPID: alertPID,
                alertAncestorPIDs: alertAncestors,
                alertWindowID: alertWindowID,
                alertProjectName: alertProject,
                alertCwd: alertCwd,
                unreadCountForSamePID: unreadCountForFrontPID
            ) {
                matchedAlertIDs.insert(alert.id)
                if let alertSessionID, !alertSessionID.isEmpty {
                    matchedSessionIDs.insert(alertSessionID)
                }
            }
        }

        guard !matchedAlertIDs.isEmpty else { return }
        markUnpinnedAlertsRead(matchedAlertIDs)
        for sid in matchedSessionIDs {
            clearPendingPhaseForSession(sid)
        }
        if !matchedSessionIDs.isEmpty {
            onSessionsChanged?()
            host.companionController?.pushAgentHooksFeed()
        }
    }

    private func clearPendingPhaseForSession(_ sessionID: String) {
        guard var session = sessions[sessionID],
              session.phase == .needsAttention || session.phase == .failed else { return }
        session.phase = .completed
        sessions[sessionID] = session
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

        if let kind = AgentKind.installableCases.first(where: { isLikelyAgentContainer(bundleID: bundleID, appName: appName, agent: $0) }),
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
        let sessionID = meta?.sessionID ?? event.sessionID
        var idsToClear: Set<UUID> = [event.id]
        if let sessionID, !sessionID.isEmpty {
            for alert in unpinnedAlerts where alert.sessionID == sessionID {
                idsToClear.insert(alert.id)
            }
        }
        markUnpinnedAlertsRead(idsToClear)
        if let sessionID, !sessionID.isEmpty {
            clearPendingPhaseForSession(sessionID)
            onSessionsChanged?()
            host?.companionController?.pushAgentHooksFeed()
        }
        if let meta {
            activateAgentWindow(
                agent: meta.agent,
                projectName: meta.projectName,
                cwd: meta.cwd,
                matchedPID: meta.pid > 0 ? meta.pid : nil,
                ancestorPIDs: meta.ancestorPIDs,
                matchedWindowID: meta.windowID,
                envContext: meta.envContext
            )
            return
        }
        if let sessionID, let session = sessions[sessionID] {
            activateSessionWindow(session)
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

    func markSessionHandled(_ sessionID: String) {
        let matchingIDs = Set(unpinnedAlerts.filter { alert in
            if let sid = alert.sessionID, !sid.isEmpty {
                return sid == sessionID
            }
            if let session = sessions[sessionID] {
                return alert.source == session.agent.displayName
            }
            return false
        }.map(\.id))
        markUnpinnedAlertsRead(matchingIDs)
        clearPendingPhaseForSession(sessionID)
        onSessionsChanged?()
        host?.companionController?.pushAgentHooksFeed()
    }

    func markAllAlertsRead() {
        let allIDs = Set(unpinnedAlerts.map(\.id))
        markUnpinnedAlertsRead(allIDs)
        for (sid, session) in sessions where session.phase == .needsAttention || session.phase == .failed {
            var copy = session
            copy.phase = .completed
            sessions[sid] = copy
        }
        onSessionsChanged?()
        host?.companionController?.pushAgentHooksFeed()
    }

    func dismissSession(_ sessionID: String) {
        let trimmed = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        clearAlertsForSession(trimmed)
        sessions.removeValue(forKey: trimmed)
        lastUnpinnedCooldown = lastUnpinnedCooldown.filter { !$0.key.contains(trimmed) }
        host?.refreshSpatialHUDs()
        onSessionsChanged?()
        host?.companionController?.pushAgentHooksFeed()
    }

    func clearSessions(keepWorking: Bool = false) {
        if keepWorking {
            let removedIDs = Set(sessions.filter { $0.value.phase != .working }.map(\.key))
            for sid in removedIDs {
                clearAlertsForSession(sid)
                sessions.removeValue(forKey: sid)
                lastUnpinnedCooldown = lastUnpinnedCooldown.filter { !$0.key.contains(sid) }
            }
        } else {
            let allIDs = Set(unpinnedAlerts.map(\.id))
            markUnpinnedAlertsRead(allIDs)
            sessions.removeAll()
            lastUnpinnedCooldown.removeAll()
        }
        host?.refreshSpatialHUDs()
        onSessionsChanged?()
        host?.companionController?.pushAgentHooksFeed()
    }

    private func clearAlertsForSession(_ sessionID: String) {
        let matchingIDs = Set(unpinnedAlerts.filter { $0.sessionID == sessionID }.map(\.id))
        if !matchingIDs.isEmpty {
            markUnpinnedAlertsRead(matchingIDs)
        }
    }

    func handleRawPayload(_ raw: AgentHookRawPayload) {
        guard let host, host.persisted.agentHookConfig.enabled else { return }
        guard let event = AgentHookNormalizer.normalize(
            raw,
            existingSessionTitle: { [weak self] sid in self?.sessions[sid]?.sessionTitle }
        ) else { return }

        let cfg = host.persisted.agentHookConfig
        guard !cfg.disabledAgents.contains(where: { $0.lowercased() == event.agent.rawValue }) else { return }
        let isMuted = cfg.mutedDirectories.contains { dir in
            let clean = dir.trimmingCharacters(in: .whitespacesAndNewlines)
            return !clean.isEmpty && (event.cwd == clean || event.cwd.hasPrefix(clean + "/"))
        }

        let now = Date()
        lastHookActivityByAgent[event.agent] = now

        let resolvedAncestors = expandedAncestorChain(from: event.ancestorPIDs + (event.pid > 0 ? [event.pid] : []))
        let previousSession = sessions[event.sessionID]
        let runningApps = collectRunningAppCandidates()
        let resolvedGUIPID = AgentWindowTargetResolver.resolveGUIProcessID(
            candidatePIDs: resolvedAncestors,
            runningApps: runningApps
        ) ?? previousSession?.matchedPID
        let resolvedBundleID = runningApps.first(where: { $0.pid == resolvedGUIPID })?.bundleID
            ?? previousSession?.matchedBundleID
        let resolvedEnvContext = event.envContext ?? previousSession?.envContext

        // Snapshot exact window ID on active events so multi-window IDEs / terminals stay pinned to this session.
        var resolvedWindowID = previousSession?.matchedWindowID
        if let frontApp = NSWorkspace.shared.frontmostApplication, AXIsProcessTrusted() {
            let frontPID = frontApp.processIdentifier
            let frontMatches = (resolvedGUIPID == frontPID)
                || resolvedAncestors.contains(frontPID)
                || AgentWindowTargetResolver.isDirectAgentApp(
                    bundleID: frontApp.bundleIdentifier ?? "",
                    appName: frontApp.localizedName ?? "",
                    agent: event.agent
                )
            if frontMatches, let focusedWID = AXWindowLookup.focusedWindowID(pid: frontPID), focusedWID != 0 {
                resolvedWindowID = focusedWID
            }
        }
        if resolvedWindowID == nil {
            let liveWindows = collectLiveWindowCandidates(runningApps: runningApps)
            resolvedWindowID = AgentWindowTargetResolver.resolveTarget(
                agent: event.agent,
                projectName: event.projectName,
                cwd: event.cwd,
                matchedPID: resolvedGUIPID,
                ancestorPIDs: resolvedAncestors,
                matchedWindowID: nil,
                runningApps: runningApps,
                windows: liveWindows
            )?.windowID
        }

        let resolvedSessionTitle = event.sessionTitle.isEmpty
            ? (previousSession?.sessionTitle ?? "")
            : event.sessionTitle
        let resolvedMarkdownBody = event.markdownBody.isEmpty && event.phase != .working
            ? (previousSession?.markdownBody ?? "")
            : event.markdownBody

        sessions[event.sessionID] = AgentSessionSnapshot(
            id: event.sessionID,
            agent: event.agent,
            sessionID: event.sessionID,
            cwd: event.cwd,
            projectName: event.projectName,
            sessionTitle: resolvedSessionTitle,
            phase: event.phase,
            headline: event.headline,
            detail: event.detail,
            markdownBody: resolvedMarkdownBody,
            matchedPinID: nil,
            matchedWindowID: resolvedWindowID,
            matchedPID: resolvedGUIPID,
            matchedBundleID: resolvedBundleID,
            ancestorPIDs: resolvedAncestors.isEmpty ? (previousSession?.ancestorPIDs ?? []) : resolvedAncestors,
            envContext: resolvedEnvContext,
            updatedAt: now,
            lastAlertAt: event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) ? now : previousSession?.lastAlertAt
        )

        // When the session resumes working (user submitted prompt / approved tool), auto-clear its old alerts!
        if event.phase == .working {
            clearAlertsForSession(event.sessionID)
        }

        _ = reconcileStaleWorkingSessions(now: now, notify: false)
        pruneOldSessions()
        onSessionsChanged?()
        host.companionController?.pushAgentHooksFeed()

        // Strict global mute / pause kill-switch: always update internal session state, never notify or push.
        guard !host.isAlertsMutedEffective, !isMuted else { return }

        guard event.phase.shouldNotify(notifyOnCompletion: cfg.notifyOnCompletion) else {
            return
        }

        dispatchUnpinnedAlert(
            event,
            resolvedGUIPID: resolvedGUIPID,
            resolvedAncestors: resolvedAncestors,
            resolvedWindowID: resolvedWindowID,
            resolvedEnvContext: resolvedEnvContext,
            host: host
        )
    }

    /// Receives a voice-to-draft or quick-chip reply from the paired mobile client,
    /// activates the corresponding coding agent window/session, waits for activation settlement,
    /// injects text via clipboard save/restore barrier + optional Return, and returns honest ACK status.
    func receiveMobileVoiceDraftReplyDetailed(_ reply: AgentVoiceReplyPayload) async -> (ok: Bool, reason: String) {
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return (false, "empty_text") }
        guard AXIsProcessTrusted() else { return (false, "accessibility_denied") }

        let target = sessions[reply.sessionID]
            ?? sessions.values.sorted(by: { $0.updatedAt > $1.updatedAt }).first(where: {
                reply.agent.isEmpty || $0.agent.rawValue.caseInsensitiveCompare(reply.agent) == .orderedSame
            })
        guard let target else { return (false, "session_not_found") }

        activateSessionWindow(target)

        // Wait up to 500ms for the target app/window to become frontmost before pasting.
        let targetPIDs = Set(([target.matchedPID].compactMap { $0 } + target.ancestorPIDs).filter { $0 > 0 })
        let matchedBundle = target.matchedBundleID ?? ""
        var resolvedFrontApp: NSRunningApplication?
        let deadline = Date().addingTimeInterval(0.50)
        while Date() < deadline {
            if let front = NSWorkspace.shared.frontmostApplication {
                let frontPID = front.processIdentifier
                let frontBundle = front.bundleIdentifier ?? ""
                let pidOk = targetPIDs.contains(frontPID)
                    || (!matchedBundle.isEmpty && frontBundle.caseInsensitiveCompare(matchedBundle) == .orderedSame)
                    || AgentWindowTargetResolver.isDirectAgentApp(
                        bundleID: frontBundle,
                        appName: front.localizedName ?? "",
                        agent: target.agent
                    )
                if pidOk {
                    resolvedFrontApp = front
                    if let expectedWID = target.matchedWindowID, expectedWID != 0 {
                        if AXWindowLookup.focusedWindowID(pid: frontPID) == expectedWID { break }
                    } else {
                        break
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(25))
        }

        // Fallback: if activation didn't bring the direct app forward (e.g. Electron app on another
        // Space or stale window ID after restart), explicitly activate by bundle ID / agent match.
        if resolvedFrontApp == nil {
            let fallbackApp = NSWorkspace.shared.runningApplications.first { app in
                guard !app.isTerminated, app.activationPolicy == .regular else { return false }
                let bid = app.bundleIdentifier ?? ""
                if !matchedBundle.isEmpty, bid.caseInsensitiveCompare(matchedBundle) == .orderedSame {
                    return true
                }
                return AgentWindowTargetResolver.isDirectAgentApp(
                    bundleID: bid,
                    appName: app.localizedName ?? "",
                    agent: target.agent
                )
            }
            if let fallbackApp {
                _ = fallbackApp.activate(options: NSApplication.ActivationOptions.activateAllWindows)
                let fbDeadline = Date().addingTimeInterval(0.35)
                while Date() < fbDeadline {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == fallbackApp.processIdentifier {
                        resolvedFrontApp = fallbackApp
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                if resolvedFrontApp == nil {
                    resolvedFrontApp = fallbackApp
                }
            }
        }
        try? await Task.sleep(for: .milliseconds(60))

        // Electron / Chromium desktop apps (DeepSeek Harness, Antigravity, Cursor, Codex, etc.)
        // may activate with focus on the message list or sidebar; focus the bottom chat composer
        // via Accessibility before pasting so Cmd+V + Return never lands in thin air.
        if let frontApp = resolvedFrontApp ?? NSWorkspace.shared.frontmostApplication {
            let didFocusComposer = Self.focusComposerInputIfNeeded(
                pid: frontApp.processIdentifier,
                bundleID: frontApp.bundleIdentifier ?? "",
                preferredWindowID: target.matchedWindowID
            )
            if didFocusComposer {
                try? await Task.sleep(for: .milliseconds(90))
            }
        }

        let pb = NSPasteboard.general
        let savedString = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)
        let injectedChangeCount = pb.changeCount
        try? await Task.sleep(for: .milliseconds(35))

        let src = CGEventSource(stateID: .hidSystemState)
        if let vDown = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true),
           let vUp = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false) {
            vDown.flags = .maskCommand
            vUp.flags = .maskCommand
            vDown.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(18))
            vUp.post(tap: .cghidEventTap)
        }
        if reply.submit {
            // Give Electron / React controlled composers time to absorb pasted text before Return.
            try? await Task.sleep(for: .milliseconds(160))
            if let rDown = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: true),
               let rUp = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: false) {
                rDown.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(18))
                rUp.post(tap: .cghidEventTap)
            }
        }

        // Restore previous user clipboard after paste settles if nothing else modified it.
        if let savedString {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(550))
                if pb.changeCount == injectedChangeCount {
                    pb.clearContents()
                    pb.setString(savedString, forType: .string)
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
            sessionTitle: target.sessionTitle,
            phase: .working,
            headline: "已收到手机指令 · 正在执行",
            detail: "来自手机草稿：\(String(text.prefix(160)))",
            markdownBody: "",
            matchedPinID: target.matchedPinID,
            matchedWindowID: target.matchedWindowID,
            matchedPID: target.matchedPID,
            matchedBundleID: target.matchedBundleID,
            ancestorPIDs: target.ancestorPIDs,
            envContext: target.envContext,
            updatedAt: now,
            lastAlertAt: target.lastAlertAt
        )
        clearAlertsForSession(target.sessionID)
        onSessionsChanged?()
        return (true, "ok")
    }

    @discardableResult
    func receiveMobileVoiceDraftReply(_ reply: AgentVoiceReplyPayload) -> Bool {
        Task { @MainActor [weak self] in
            _ = await self?.receiveMobileVoiceDraftReplyDetailed(reply)
        }
        return true
    }

    func activateSessionWindow(_ session: AgentSessionSnapshot) {
        activateAgentWindow(
            agent: session.agent,
            projectName: session.projectName,
            cwd: session.cwd,
            matchedPID: session.matchedPID,
            ancestorPIDs: session.ancestorPIDs,
            matchedWindowID: session.matchedWindowID,
            envContext: session.envContext
        )
    }

    private func focusTerminalSessionIfAvailable(envContext: [String: String]?) {
        guard let ctx = envContext, !ctx.isEmpty else { return }

        // 1. tmux exact window + pane focus
        if let tmuxPane = ctx["TMUX_PANE"], !tmuxPane.isEmpty {
            let socketPath = ctx["TMUX"]?.split(separator: ",").first.map(String.init)
            Task.detached(priority: .userInitiated) {
                let candidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
                guard let tmuxBin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
                var baseArgs: [String] = []
                if let socketPath, !socketPath.isEmpty {
                    baseArgs += ["-S", socketPath]
                }
                Self.runQuickCLI(tmuxBin, args: baseArgs + ["select-window", "-t", tmuxPane])
                Self.runQuickCLI(tmuxBin, args: baseArgs + ["select-pane", "-t", tmuxPane])
            }
        }

        // 2. WezTerm exact pane focus
        if let paneID = ctx["WEZTERM_PANE"], !paneID.isEmpty {
            Task.detached(priority: .userInitiated) {
                let candidates = [
                    "/opt/homebrew/bin/wezterm",
                    "/usr/local/bin/wezterm",
                    "/Applications/WezTerm.app/Contents/MacOS/wezterm",
                ]
                guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
                Self.runQuickCLI(bin, args: ["cli", "activate-pane", "--pane-id", paneID])
            }
            return
        }

        // 3. Kitty exact window focus
        if let kittyWin = ctx["KITTY_WINDOW_ID"], !kittyWin.isEmpty {
            let listenOn = ctx["KITTY_LISTEN_ON"]
            Task.detached(priority: .userInitiated) {
                let candidates = [
                    "/opt/homebrew/bin/kitty",
                    "/usr/local/bin/kitty",
                    "/Applications/kitty.app/Contents/MacOS/kitty",
                ]
                guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
                var args = ["@", "focus-window", "--match", "id:\(kittyWin)"]
                if let listenOn, !listenOn.isEmpty {
                    args = ["@", "--to", listenOn, "focus-window", "--match", "id:\(kittyWin)"]
                }
                Self.runQuickCLI(bin, args: args)
            }
            return
        }

        // 4. iTerm2 exact session/tab focus (best-effort; silently ignored if Automation denied)
        if let itermSession = ctx["ITERM_SESSION_ID"], !itermSession.isEmpty {
            let cleanID = itermSession.split(separator: ":").last.map(String.init) ?? itermSession
            let escaped = cleanID.replacingOccurrences(of: "\"", with: "")
            Task.detached(priority: .userInitiated) {
                let script = """
                tell application "iTerm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if (unique ID of s) contains "\(escaped)" then
                                    select t
                                    select s
                                    return
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                """
                Self.runQuickCLI("/usr/bin/osascript", args: ["-e", script])
            }
            return
        }

        // 5. Apple Terminal.app exact TTY tab focus (best-effort)
        if ctx["TERM_PROGRAM"] == "Apple_Terminal", let tty = ctx["TTY"], !tty.isEmpty {
            let escaped = tty.replacingOccurrences(of: "\"", with: "")
            Task.detached(priority: .userInitiated) {
                let script = """
                tell application "Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if (tty of t) is "\(escaped)" then
                                set selected of t to true
                                set index of w to 1
                                return
                            end if
                        end repeat
                    end repeat
                end tell
                """
                Self.runQuickCLI("/usr/bin/osascript", args: ["-e", script])
            }
        }
    }

    /// Ensures Electron / Chromium / IDE desktop apps (such as DeepSeek Harness, Antigravity,
    /// Cursor, Codex, Claude Desktop) have keyboard focus inside their chat composer input before
    /// posting Cmd+V + Return. Native terminal emulators are skipped since the whole terminal accepts paste.
    private static func focusComposerInputIfNeeded(
        pid: pid_t,
        bundleID: String,
        preferredWindowID: UInt32?
    ) -> Bool {
        guard pid > 0, AXIsProcessTrusted() else { return false }
        let lowerBundle = bundleID.lowercased()
        let terminalHints = [
            "apple.terminal", "iterm", "ghostty", "wezterm", "alacritty",
            "kitty", "warp", "tabby", "hyper", "rio", "cmux"
        ]
        if terminalHints.contains(where: { lowerBundle.contains($0) }) {
            return false
        }

        let appAX = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appAX, 0.10)
        // Wake Chromium / Electron Accessibility trees when dormant.
        _ = AXUIElementSetAttributeValue(appAX, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appAX, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

        func axString(_ el: AXUIElement, _ attr: CFString) -> String? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success else { return nil }
            return ref as? String
        }

        func axBool(_ el: AXUIElement, _ attr: CFString) -> Bool? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success, let num = ref as? NSNumber else {
                return nil
            }
            return num.boolValue
        }

        func isEditableTextElement(_ el: AXUIElement) -> (editable: Bool, isTextArea: Bool) {
            let role = axString(el, kAXRoleAttribute as CFString) ?? ""
            guard role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox" else {
                return (false, false)
            }
            if axBool(el, kAXEnabledAttribute as CFString) == false {
                return (false, false)
            }
            var settable = DarwinBoolean(false)
            let canSetValue = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
            // Some Chromium contenteditable AXTextAreas report non-settable AXValue even though they accept typing/paste.
            let isEditable = canSetValue || role == "AXTextArea"
            return (isEditable, role == "AXTextArea")
        }

        // 1. If the app already has keyboard focus inside an editable composer, keep it undisturbed.
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appAX, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            var cursor: AXUIElement? = (focusedRef as! AXUIElement)
            for _ in 0..<3 {
                guard let el = cursor else { break }
                if isEditableTextElement(el).editable {
                    return false
                }
                var parentRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentRef) == .success,
                      let parentRef, CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                    break
                }
                cursor = (parentRef as! AXUIElement)
            }
        }

        // 2. Otherwise locate the bottom-most visible editable composer in the target window.
        let targetWin: AXUIElement? = {
            if let wid = preferredWindowID, wid != 0,
               let matched = AXWindowLookup.allWindows(pid: pid).first(where: { AXWindowLookup.windowID(of: $0) == wid }) {
                return matched
            }
            var focusedWinRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appAX, kAXFocusedWindowAttribute as CFString, &focusedWinRef) == .success,
               let focusedWinRef, CFGetTypeID(focusedWinRef) == AXUIElementGetTypeID() {
                return (focusedWinRef as! AXUIElement)
            }
            return AXWindowLookup.allWindows(pid: pid).first
        }()
        guard let targetWin, let winFrame = AXWindowLookup.frame(of: targetWin),
              winFrame.width >= 200, winFrame.height >= 160 else {
            return false
        }

        struct Candidate {
            let element: AXUIElement
            let frame: CGRect
            let score: Double
        }

        var best: Candidate?
        var queue: [AXUIElement] = [targetWin]
        var idx = 0
        let maxNodes = 420
        let deadline = CFAbsoluteTimeGetCurrent() + 0.16

        while idx < queue.count && idx < maxNodes && CFAbsoluteTimeGetCurrent() < deadline {
            let node = queue[idx]
            idx += 1

            let check = isEditableTextElement(node)
            if check.editable, let frame = AXWindowLookup.frame(of: node),
               frame.width >= 120, frame.height >= 20,
               frame.width <= winFrame.width * 0.98,
               frame.height <= winFrame.height * 0.65,
               winFrame.insetBy(dx: -8, dy: -8).contains(CGPoint(x: frame.midX, y: frame.midY)) {
                let relY = Double((frame.midY - winFrame.minY) / max(1, winFrame.height))
                let relW = Double(frame.width / max(1, winFrame.width))
                // Chat composers live in the lower half of the window and are wide AXTextAreas;
                // top search bars (relY < 0.22) are strongly penalized.
                var score = relY * 120.0 + relW * 55.0
                if check.isTextArea { score += 60.0 }
                if relY < 0.22 { score -= 90.0 }
                if best == nil || score > best!.score {
                    best = Candidate(element: node, frame: frame, score: score)
                }
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children where queue.count < maxNodes {
                    queue.append(child)
                }
            }
        }

        guard let chosen = best else { return false }
        _ = AXUIElementSetAttributeValue(chosen.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)

        // Click the composer center while preserving the user's desktop cursor location so
        // Chromium / React controlled inputs reliably activate their caret before Cmd+V.
        let clickPoint = CGPoint(x: chosen.frame.midX, y: chosen.frame.midY)
        let savedCursor = CGEvent(source: nil)?.location
        if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: clickPoint, mouseButton: .left),
           let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: clickPoint, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
            usleep(16_000)
            up.post(tap: .cghidEventTap)
        }
        if let savedCursor {
            usleep(12_000)
            CGWarpMouseCursorPosition(savedCursor)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        DiagnosticLogger.app.info("Focused composer via AX for bundle=\(bundleID) score=\(Int(chosen.score))")
        return true
    }

    nonisolated private static func runQuickCLI(_ path: String, args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let deadline = Date().addingTimeInterval(0.6)
            while p.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if p.isRunning { p.terminate() }
        } catch {}
    }

    private func activateAgentWindow(
        agent: AgentKind,
        projectName: String,
        cwd: String,
        matchedPID: Int32?,
        ancestorPIDs: [Int32],
        matchedWindowID: UInt32?,
        envContext: [String: String]? = nil
    ) {
        focusTerminalSessionIfAvailable(envContext: envContext)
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

    private func dispatchUnpinnedAlert(
        _ event: AgentHookEvent,
        resolvedGUIPID: Int32?,
        resolvedAncestors: [Int32],
        resolvedWindowID: UInt32?,
        resolvedEnvContext: [String: String]?,
        host: AppState
    ) {
        let dedupKey = "\(event.sessionID):\(event.phase.rawValue)"
        if let prev = lastUnpinnedCooldown[dedupKey], Date().timeIntervalSince(prev) < 30 {
            return
        }
        lastUnpinnedCooldown[dedupKey] = Date()
        lastUnpinnedCooldown = lastUnpinnedCooldown.filter { Date().timeIntervalSince($0.value) < 90 }

        let targetPIDs = ([resolvedGUIPID].compactMap { $0 } + [event.pid] + resolvedAncestors).filter { $0 > 0 }
        let routing = host.presenceRoutingDecision(
            forPIDs: targetPIDs,
            windowID: resolvedWindowID,
            allowRemote: host.companionController?.allowControl ?? false
        )

        guard routing != .silent else {
            return
        }

        let severity: WatchAlertSeverity = switch event.phase {
        case .failed: .warning
        case .needsAttention: .warning
        case .completed: .success
        case .working, .idle: .info
        }

        let guiPID = resolvedGUIPID ?? event.ancestorPIDs.first ?? event.pid
        let obs = ObservationEvent(
            source: event.agent.displayName,
            text: event.summaryText,
            at: Date(),
            pinID: nil,
            sessionID: event.sessionID,
            matchedPID: guiPID > 0 ? guiPID : nil,
            matchedWindowID: resolvedWindowID,
            projectName: event.projectName,
            cwd: event.cwd,
            handled: routing.updateCapsuleAndDock ? false : true,
            title: event.displayTitle,
            markdown: event.markdownText,
            severity: severity.rawValue
        )

        if routing.updateCapsuleAndDock {
            // Replace any prior alert for the same session so alerts never pile up for one conversation.
            let staleIDs = Set(unpinnedAlerts.filter { $0.sessionID == event.sessionID }.map(\.id))
            if !staleIDs.isEmpty {
                unpinnedAlerts.removeAll { staleIDs.contains($0.id) }
                for id in staleIDs { unpinnedWindowTargets.removeValue(forKey: id) }
                MacSystemNotificationNotifier.shared.dismissBotAlerts(staleIDs)
            }
            unpinnedAlerts.insert(obs, at: 0)
            if unpinnedAlerts.count > 24 {
                let overflow = unpinnedAlerts.dropFirst(24)
                for old in overflow { unpinnedWindowTargets.removeValue(forKey: old.id) }
                unpinnedAlerts = Array(unpinnedAlerts.prefix(24))
            }
            unpinnedWindowTargets[obs.id] = (
                pid: guiPID,
                ancestorPIDs: resolvedAncestors,
                windowID: resolvedWindowID,
                cwd: event.cwd,
                projectName: event.projectName,
                agent: event.agent,
                sessionID: event.sessionID,
                envContext: resolvedEnvContext
            )
        }

        let richPinTitle = (!event.projectName.isEmpty && event.projectName != event.agent.displayName)
            ? "\(event.agent.displayName) · \(event.projectName)"
            : event.agent.displayName
        let alert = WatchAlertEvent(
            id: obs.id,
            pinID: UUID(),
            pinTitle: richPinTitle,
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
                headline: hide ? "有新的 Agent 提醒" : event.headline,
                body: hide ? "点击返回原窗口" : (event.detail.isEmpty ? event.headline : event.detail),
                severity: severity,
                runID: nil,
                eventID: obs.id
            )
        }

        if routing.dispatchExternalWebhook && host.persisted.agentHookConfig.botExternalPushEnabled {
            host.dispatchExternalPush(alert: alert, pinID: nil)
        }

        // Respect the user's manual capsule hide / wake preference; system notifications and menu bar badge still surface alerts.
        if routing.updateCapsuleAndDock {
            host.ensureCapsuleVisibleForAlert()
            host.refreshSpatialHUDs()
        }
        host.companionController?.pushAgentHooksFeed()
        let tsMs = Int64(obs.at.timeIntervalSince1970 * 1000)
        let mobileForegroundConnected = (host.companionController?.isClientConnected ?? false)
            && !(host.companionController?.isMobileClientBackgrounded ?? false)
        if mobileForegroundConnected {
            host.companionController?.notifyMobileAgentAlert(
                agentName: event.agent.displayName,
                projectName: event.projectName,
                headline: event.headline,
                body: event.markdownText,
                timestampMs: UInt64(max(0, tsMs))
            )
        }
        // Forward a compact offline inbox alert to Tally Cloud whenever no mobile peer is
        // actively connected in the foreground (avoids wasting quota/storage while foreground
        // P2P is active, and closes the half-connected background freeze gap).
        if !mobileForegroundConnected,
           host.cloudAccount.isFeatureEnabled,
           host.cloudAccount.isAuthenticated {
            let hide = host.persisted.watchNotificationHideDetails
            let phaseKey: String = {
                switch event.phase {
                case .failed: return "failed"
                case .needsAttention: return "needs_attention"
                default: return "completed"
                }
            }()
            let cloudTitle = hide ? "有新的 Agent 提醒" : event.headline
            let cloudBody = hide ? "打开 Tally Agent 查看并接管会话" : (event.detail.isEmpty ? event.markdownText : event.detail)
            let hostDisplayName = Host.current().localizedName ?? "Mac"
            Task { @MainActor [weak host] in
                await host?.cloudAccount.submitOfflineInboxAlert(
                    eventRef: obs.id.uuidString,
                    sessionID: event.sessionID,
                    hostName: hostDisplayName,
                    agentName: event.agent.displayName,
                    projectName: event.projectName,
                    phase: phaseKey,
                    title: cloudTitle,
                    body: cloudBody,
                    occurredAtMs: tsMs
                )
            }
        }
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
