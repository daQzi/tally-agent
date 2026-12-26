import Foundation

/// Normalizes provider-specific JSON hook payloads from Orca-aligned agents into unified AgentHookEvents.
public enum AgentHookNormalizer {
    private static let secretPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\b(sk-[A-Za-z0-9_\-]{12,}|ghp_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,})"#),
        try! NSRegularExpression(pattern: #"(?i)\b(Bearer\s+)[A-Za-z0-9._\-]{12,}"#),
        try! NSRegularExpression(pattern: #"(?i)\b(password|passwd|api_key|apikey|token|secret)\s*([:=])\s*\S+"#)
    ]

    public static func normalize(
        _ raw: AgentHookRawPayload,
        existingSessionTitle: ((String) -> String?)? = nil,
        transcriptAllowedRoot: URL? = FileManager.default.homeDirectoryForCurrentUser
    ) -> AgentHookEvent? {
        let agent = AgentKind.fromCLIIdentifier(raw.agent)
        let json = parseJSON(raw.rawJSON)

        let rawEvent = firstNonEmpty(
            raw.event,
            stringField(json, keys: ["hook_event_name", "hookEventName", "event", "type"]),
            raw.phase ?? ""
        )
        let lowerEvent = rawEvent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Guard recursive Stop hook loops across Claude-style hook agents.
        if [.claudeCode, .workBuddy, .deepSeekHarness, .qwenCode, .iFlow, .augment].contains(agent),
           lowerEvent == "stop",
           boolField(json, keys: ["stop_hook_active", "stopHookActive"]) == true {
            return nil
        }

        let explicitPhase = parseExplicitPhase(raw.phase)
        let phase = explicitPhase ?? inferPhase(agent: agent, event: lowerEvent, json: json)

        let jsonCwd = firstNonEmpty(
            stringField(json, keys: ["cwd", "workspace_root", "workspace", "project_dir", "workingDirectory"]),
            nestedString(json, path: ["session", "cwd"]),
            nestedString(json, path: ["properties", "cwd"]),
            firstStringElement(json, key: "workspacePaths")
        )
        let fallbackRawCwd = (raw.cwd ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cwd: String
        if !jsonCwd.isEmpty {
            cwd = jsonCwd
        } else if !fallbackRawCwd.isEmpty && !isHookConfigDirectory(fallbackRawCwd) {
            cwd = fallbackRawCwd
        } else {
            cwd = ""
        }

        let toolName = firstNonEmpty(
            nestedString(json, path: ["toolCall", "name"]),
            nestedString(json, path: ["preToolUse", "toolName"]),
            stringField(json, keys: ["tool_name", "toolName"])
        )
        let rawTitle = firstNonEmpty(
            raw.title ?? "",
            stringField(json, keys: ["title", "tool_name", "toolName"]),
            nestedString(json, path: ["preToolUse", "toolName"]),
            nestedString(json, path: ["toolCall", "name"])
        )
        let projectName = resolveProjectName(cwd: cwd, title: raw.title, toolName: toolName)

        let sessionID = firstNonEmpty(
            stringField(json, keys: ["session_id", "sessionId", "conversation_id", "conversationId", "thread_id", "threadId"]),
            nestedString(json, path: ["properties", "sessionID"]),
            "\(agent.rawValue):\(raw.pid):\(cwd.isEmpty ? (projectName.isEmpty ? agent.displayName : projectName) : cwd)"
        )

        let command = sanitize(firstNonEmpty(
            nestedString(json, path: ["tool_input", "command"]),
            nestedString(json, path: ["toolInput", "command"]),
            nestedString(json, path: ["preToolUse", "parameters", "command"]),
            nestedString(json, path: ["parameters", "command"]),
            nestedString(json, path: ["toolCall", "args", "CommandLine"]),
            nestedString(json, path: ["toolCall", "args", "command"]),
            nestedString(json, path: ["properties", "command"]),
            stringField(json, keys: ["command"])
        ), maxLength: 140)

        let explicitAssistantMessage = firstNonEmpty(
            raw.message ?? "",
            stringField(json, keys: ["last_assistant_message", "last-assistant-message", "prompt_response"])
        )
        let transcriptPath = stringField(json, keys: ["transcriptPath", "transcript_path"])
        let shouldReadReply = (phase == .completed || phase == .failed || phase == .needsAttention) && explicitAssistantMessage.isEmpty
        let transcript = transcriptPath.isEmpty
            ? AgentTranscriptExtract.empty
            : AgentTranscriptReader.extract(
                from: transcriptPath,
                agent: agent,
                includeLatestReply: shouldReadReply,
                allowedRoot: transcriptAllowedRoot
            )

        let sessionTitle = resolveSessionTitle(
            explicit: stringField(json, keys: [
                "conversation_title", "conversationTitle",
                "session_title", "sessionTitle",
                "thread_title", "threadTitle"
            ]),
            transcriptFirstPrompt: transcript.firstUserPrompt,
            existingTitle: existingSessionTitle?(sessionID),
            fallbackUserInput: stringField(json, keys: ["lastUserInput", "prompt", "user_prompt", "userPrompt"])
        )

        let explicitReply = firstNonEmpty(
            explicitAssistantMessage,
            transcript.latestAssistantReply ?? ""
        )
        let explicitNotice = firstNonEmpty(
            stringField(json, keys: ["message", "reason", "error", "summary", "question"]),
            nestedString(json, path: ["tool_input", "question"]),
            nestedString(json, path: ["toolInput", "question"]),
            nestedString(json, path: ["preToolUse", "parameters", "question"]),
            nestedString(json, path: ["parameters", "question"]),
            nestedString(json, path: ["properties", "error"]),
            nestedString(json, path: ["properties", "message"])
        )
        let userInput = firstNonEmpty(
            stringField(json, keys: ["lastUserInput", "prompt", "user_prompt", "userPrompt"]),
            transcript.latestUserPrompt ?? ""
        )

        let rawMessage: String
        switch phase {
        case .completed:
            rawMessage = firstNonEmpty(explicitReply, explicitNotice, userInput)
        case .failed:
            rawMessage = firstNonEmpty(
                stringField(json, keys: ["error", "reason"]),
                nestedString(json, path: ["properties", "error"]),
                explicitReply,
                explicitNotice,
                userInput
            )
        case .needsAttention:
            rawMessage = firstNonEmpty(explicitNotice, explicitReply, userInput)
        case .working, .idle:
            rawMessage = firstNonEmpty(explicitNotice, userInput, explicitReply)
        }

        let headline = buildHeadline(
            agent: agent,
            phase: phase,
            sessionTitle: sessionTitle,
            projectName: projectName,
            rawTitle: rawTitle,
            toolName: toolName,
            command: command,
            rawEvent: lowerEvent
        )
        var detail = stripMarkdownForPreview(rawMessage, maxLength: 260)
        if detail.isEmpty, let command, !command.isEmpty {
            detail = "命令：\(command)"
        }
        var markdownBody = sanitizeMarkdown(rawMessage, maxLength: 12_000)
        if markdownBody.isEmpty, let command, !command.isEmpty {
            markdownBody = "```sh\n\(command)\n```"
        }

        return AgentHookEvent(
            agent: agent,
            phase: phase,
            rawEvent: rawEvent.isEmpty ? phase.rawValue : rawEvent,
            sessionID: sessionID,
            cwd: cwd,
            projectName: projectName,
            sessionTitle: sessionTitle,
            headline: headline,
            detail: detail,
            markdownBody: markdownBody,
            command: command?.isEmpty == true ? nil : command,
            pid: raw.pid,
            ancestorPIDs: raw.ancestorPIDs,
            envContext: raw.envContext,
            timestampMs: raw.timestampMs
        )
    }

    private static func inferPhase(agent: AgentKind, event: String, json: [String: Any]?) -> AgentHookPhase {
        let notifType = stringField(json, keys: ["notification_type", "notificationType"]).lowercased()

        switch event {
        case "permissionrequest", "permission_request", "permission.asked", "permission.ask",
             "permission_prompt", "toolpermission", "awaiting_confirmation", "needs_attention",
             "question.asked", "question_asked", "input_required", "elicitation":
            return .needsAttention

        case "pretooluse", "pre_tool_use":
            let toolName = firstNonEmpty(
                nestedString(json, path: ["toolCall", "name"]),
                nestedString(json, path: ["preToolUse", "toolName"]),
                stringField(json, keys: ["tool_name", "toolName"])
            ).lowercased()
            if toolName == "ask_question" || toolName == "request_user_input" || toolName == "askuserquestion" || toolName == "ask_followup_question" {
                return .needsAttention
            }
            return .working

        case "notification":
            if notifType == "auth_success" {
                return .idle
            }
            if notifType.contains("error") || notifType.contains("fail") {
                return .failed
            }
            return .needsAttention

        case "stop":
            if agent == .antigravity {
                let termReason = stringField(json, keys: ["terminationReason", "termination_reason"]).uppercased()
                let err = stringField(json, keys: ["error"])
                if termReason == "USER_CANCELED" {
                    return .idle
                }
                if !err.isEmpty || termReason == "ERROR" || termReason == "MAX_INVOCATIONS" ||
                    termReason == "MAX_FORCED_INVOCATIONS" || termReason == "MAX_TOKEN_BUDGET_EXCEEDED" ||
                    termReason == "TERMINAL_CUSTOM_HOOK" {
                    return .failed
                }
            }
            return .completed

        case "agent-turn-complete", "afteragent", "after_agent",
             "session.idle", "sessionend", "session_end", "agentstop", "post_response",
             "taskcomplete", "task_complete", "completed":
            return .completed

        case "session.error", "error", "failed", "failure",
             "stopfailure", "stop_failure", "interrupt", "interrupted",
             "erroroccurred", "error_occurred", "aborted":
            return .failed

        case "session.status":
            let statusType = nestedString(json, path: ["properties", "status", "type"]).lowercased()
            let directStatus = stringField(json, keys: ["status"]).lowercased()
            let combined = statusType.isEmpty ? directStatus : statusType
            if combined == "idle" { return .completed }
            if combined == "error" || combined == "failed" { return .failed }
            return .working

        case "beforeshellexecution", "beforemcpexecution", "before_mcp_execution",
             "beforetool", "beforeagent",
             "preinvocation", "pre_invocation", "postinvocation", "post_invocation", "agentspawn", "agent_spawn",
             "userpromptsubmit", "userpromptsubmitted", "user_prompt_submitted",
             "sessionstart", "session_start", "posttooluse", "post_tool_use",
             "subagentstart", "subagent_start", "subagentstop", "subagent_stop",
             "taskstart", "task_start", "taskresume", "task_resume",
             "before_submit_prompt", "pre_prompt", "pre_run_command", "working":
            return .working

        case "taskcancel", "task_cancel", "idle":
            return .idle

        default:
            if event.contains("permission") || event.contains("approval") || event.contains("confirm") {
                return .needsAttention
            }
            if event.contains("error") || event.contains("fail") {
                return .failed
            }
            if event.contains("stop") || event.contains("complete") || event.contains("idle") || event.contains("after") {
                return .completed
            }
            return .working
        }
    }

    private static func parseExplicitPhase(_ raw: String?) -> AgentHookPhase? {
        guard let raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return nil }
        switch clean {
        case "working", "running", "busy": return .working
        case "needs_attention", "needsattention", "waiting", "approval", "confirm", "permission":
            return .needsAttention
        case "completed", "complete", "done", "finished", "stop": return .completed
        case "failed", "fail", "error": return .failed
        case "idle": return .idle
        default: return nil
        }
    }

    private static let hookConfigDirSuffixes: [String] = [
        "/.gemini/config",
        "/.claude",
        "/.codex",
        "/.workbuddy",
        "/.dsh",
        "/.cursor",
        "/documents/cline/hooks",
        "/.config/opencode/plugins",
        "/.config/opencode",
        "/.copilot/hooks",
        "/.copilot",
        "/.kimi-code",
        "/.qoder",
        "/.qwen",
        "/.iflow",
        "/.augment",
        "/.codeium/windsurf",
        "/.trae",
        "/.factory",
        "/.kiro/hooks",
        "/.kiro"
    ]

    public static func isHookConfigDirectory(_ path: String) -> Bool {
        var normalized = path
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .lowercased()
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty else { return false }
        return hookConfigDirSuffixes.contains { normalized.hasSuffix($0) }
    }

    private static func isKnownToolName(_ value: String) -> Bool {
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }
        if lower.hasPrefix("browser_") || lower.hasPrefix("mcp_") { return true }
        let known: Set<String> = [
            "run_command", "bash", "shell", "execute_command", "terminal",
            "edit_file", "write_file", "replace_file_content", "multi_replace_file_content",
            "write_to_file", "edit", "write", "multiedit",
            "read_file", "view_file", "grep_search", "find_by_name", "search_web",
            "read", "grep", "glob", "ls", "list_dir",
            "ask_question", "request_user_input", "askuserquestion", "ask_followup_question",
            "invoke_subagent", "send_message", "manage_task", "update_focus", "update_steps"
        ]
        return known.contains(lower)
    }

    private static func humanizedToolAction(toolName: String, command: String?, phase: AgentHookPhase) -> String? {
        let lower = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        if lower == "ask_question" || lower == "request_user_input" || lower == "askuserquestion" || lower == "ask_followup_question" {
            return "等待你回答问题"
        }
        if lower == "run_command" || lower == "bash" || lower == "shell" || lower == "execute_command" {
            if let command, !command.isEmpty {
                return phase == .needsAttention ? "等待确认：\(command)" : "正在执行命令：\(command)"
            }
            return phase == .needsAttention ? "等待确认终端命令" : "正在执行终端命令"
        }
        if lower == "edit_file" || lower == "write_file" || lower == "replace_file_content" ||
            lower == "multi_replace_file_content" || lower == "write_to_file" || lower == "edit" || lower == "write" {
            return "正在修改代码"
        }
        if lower == "read_file" || lower == "view_file" || lower == "grep_search" ||
            lower == "find_by_name" || lower == "search_web" || lower == "read" || lower == "grep" || lower == "glob" {
            return "正在查阅代码与资料"
        }
        if lower == "invoke_subagent" {
            return "正在调度子任务"
        }
        if lower.hasPrefix("browser_") {
            return "正在操作浏览器"
        }
        return nil
    }

    private static func buildHeadline(
        agent: AgentKind,
        phase: AgentHookPhase,
        sessionTitle: String,
        projectName: String,
        rawTitle: String,
        toolName: String,
        command: String?,
        rawEvent: String
    ) -> String {
        let subject = String(firstNonEmpty(sessionTitle, projectName, agent.displayName).prefix(36))
        let nonToolTitle = (!rawTitle.isEmpty && !isKnownToolName(rawTitle) && rawTitle.caseInsensitiveCompare(toolName) != .orderedSame)
            ? rawTitle
            : ""
        let candidate: String
        switch phase {
        case .needsAttention:
            if let command, !command.isEmpty {
                candidate = "\(subject) · 等待确认：\(command)"
            } else if let action = humanizedToolAction(toolName: toolName, command: command, phase: phase),
                      toolName.lowercased().contains("question") || toolName.lowercased().contains("input") {
                candidate = "\(subject) · \(action)"
            } else if !nonToolTitle.isEmpty {
                candidate = "\(subject) · \(nonToolTitle)"
            } else {
                candidate = "\(subject) · 等待你确认"
            }
        case .completed:
            candidate = !nonToolTitle.isEmpty ? "\(subject) · \(nonToolTitle)" : "\(subject) · 已完成回复"
        case .failed:
            if rawEvent.contains("interrupt") {
                candidate = "\(subject) · 任务已中断"
            } else if !nonToolTitle.isEmpty {
                candidate = "\(subject) · \(nonToolTitle)"
            } else {
                candidate = "\(subject) · 执行出错"
            }
        case .working:
            if let action = humanizedToolAction(toolName: toolName, command: command, phase: phase) {
                candidate = "\(subject) · \(action)"
            } else if !nonToolTitle.isEmpty {
                candidate = "\(subject) · \(nonToolTitle)"
            } else {
                candidate = "\(subject) · 正在思考与执行"
            }
        case .idle:
            candidate = "\(subject) · 当前空闲"
        }
        return sanitize(candidate, maxLength: 96) ?? subject
    }

    private static func resolveProjectName(cwd: String, title: String?, toolName: String) -> String {
        if !cwd.isEmpty {
            let name = URL(fileURLWithPath: cwd).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != "/" {
                return String(name.prefix(40))
            }
        }
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !isKnownToolName(trimmed),
               trimmed.caseInsensitiveCompare(toolName) != .orderedSame {
                return String(trimmed.prefix(40))
            }
        }
        return ""
    }

    private static func resolveSessionTitle(
        explicit: String,
        transcriptFirstPrompt: String?,
        existingTitle: String?,
        fallbackUserInput: String
    ) -> String {
        let candidate = firstNonEmpty(
            explicit,
            transcriptFirstPrompt ?? "",
            existingTitle ?? "",
            fallbackUserInput
        )
        guard !candidate.isEmpty else { return "" }
        var plain = stripMarkdownForPreview(candidate, maxLength: 120)
        // Drop leading slash command prefix only when followed by descriptive text (e.g. "/plan 修复登录").
        if plain.hasPrefix("/"), let spaceIdx = plain.firstIndex(of: " ") {
            let rest = String(plain[plain.index(after: spaceIdx)...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                plain = rest
            }
        }
        return sanitize(plain, maxLength: 36) ?? ""
    }

    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#)
    private static let fencedCodeMarkerRegex = try! NSRegularExpression(pattern: #"```[A-Za-z0-9_+-]*"#)
    private static let tableDividerRegex = try! NSRegularExpression(pattern: #"^\s*\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?\s*$"#)
    private static let headingPrefixRegex = try! NSRegularExpression(pattern: #"^\s{0,3}#{1,6}\s+"#)
    private static let quotePrefixRegex = try! NSRegularExpression(pattern: #"^\s{0,3}>\s*"#)

    public static func stripMarkdownForPreview(_ input: String, maxLength: Int = 240) -> String {
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(16)
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let fullRange = NSRange(location: 0, length: (trimmed as NSString).length)
            if tableDividerRegex.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
                continue
            }
            var line = trimmed
            line = headingPrefixRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
            line = quotePrefixRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
            line = fencedCodeMarkerRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: " ")
            line = markdownLinkRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "$1")
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "~~", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "|", with: " ")
            let item = line.trimmingCharacters(in: .whitespaces)
            if !item.isEmpty { cleanedLines.append(item) }
        }
        let joined = cleanedLines.joined(separator: " ")
        return sanitize(joined, maxLength: maxLength) ?? ""
    }

    /// Formats Markdown into readable multiline plain text for system notifications and plain-text webhooks.
    public static func formatMarkdownForNotification(_ input: String, maxLength: Int = 2400) -> String {
        let normalized = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(24)
        var lastWasBlank = true
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !lastWasBlank {
                    cleanedLines.append("")
                    lastWasBlank = true
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                continue
            }
            let fullRange = NSRange(location: 0, length: (trimmed as NSString).length)
            if tableDividerRegex.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
                continue
            }
            var line = trimmed
            line = headingPrefixRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
            line = quotePrefixRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "")
            line = markdownLinkRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length), withTemplate: "$1")
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "~~", with: "")
                .replacingOccurrences(of: "`", with: "")
            if line.hasPrefix("|") || line.hasSuffix("|") {
                line = line.replacingOccurrences(of: "|", with: " ")
                    .replacingOccurrences(of: #"\s{2,}"#, with: "  ", options: .regularExpression)
            }
            let item = line.trimmingCharacters(in: .whitespaces)
            if !item.isEmpty {
                cleanedLines.append(item)
                lastWasBlank = false
            }
        }
        while cleanedLines.last?.isEmpty == true {
            cleanedLines.removeLast()
        }
        var current = redactSecrets(cleanedLines.joined(separator: "\n"))
        if current.count > maxLength {
            var cutoff = current.index(current.startIndex, offsetBy: maxLength)
            if let lastNL = current[..<cutoff].lastIndex(of: "\n"),
               current.distance(from: lastNL, to: cutoff) < 160 {
                cutoff = lastNL
            }
            current = String(current[..<cutoff]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return current
    }

    public static func sanitizeMarkdown(_ input: String, maxLength: Int = 12_000) -> String {
        let trimmed = input
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let collapsedNewlines = trimmed.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        var current = redactSecrets(collapsedNewlines)
        if current.count > maxLength {
            var cutoff = current.index(current.startIndex, offsetBy: maxLength)
            if let lastNL = current[..<cutoff].lastIndex(of: "\n"),
               current.distance(from: lastNL, to: cutoff) < 180 {
                cutoff = lastNL
            }
            current = String(current[..<cutoff]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        let fenceCount = current
            .components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .count
        if fenceCount % 2 == 1 {
            current += "\n```"
        }
        return current
    }

    private static func redactSecrets(_ input: String) -> String {
        var current = input
        for (idx, regex) in secretPatterns.enumerated() {
            let range = NSRange(location: 0, length: (current as NSString).length)
            let template: String
            switch idx {
            case 0: template = "[REDACTED]"
            case 1: template = "$1[REDACTED]"
            default: template = "$1$2[REDACTED]"
            }
            current = regex.stringByReplacingMatches(in: current, options: [], range: range, withTemplate: template)
        }
        return current
    }

    private static func sanitize(_ input: String, maxLength: Int) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let singleLine = trimmed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let redacted = redactSecrets(singleLine)
        return String(redacted.prefix(maxLength))
    }

    private static func parseJSON(_ raw: String?) -> [String: Any]? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func firstNonEmpty(_ values: String...) -> String {
        for val in values {
            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }

    private static func stringField(_ json: [String: Any]?, keys: [String]) -> String {
        guard let json else { return "" }
        for key in keys {
            if let value = json[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    private static func boolField(_ json: [String: Any]?, keys: [String]) -> Bool? {
        guard let json else { return nil }
        for key in keys {
            if let value = json[key] as? Bool { return value }
        }
        return nil
    }

    private static func nestedString(_ json: [String: Any]?, path: [String]) -> String {
        var cursor: Any? = json
        for key in path {
            guard let dict = cursor as? [String: Any] else { return "" }
            cursor = dict[key]
        }
        return (cursor as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func firstStringElement(_ json: [String: Any]?, key: String) -> String {
        guard let arr = json?[key] as? [Any],
              let first = arr.first as? String else { return "" }
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
