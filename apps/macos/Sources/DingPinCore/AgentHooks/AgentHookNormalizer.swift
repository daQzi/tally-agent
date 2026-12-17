import Foundation

/// Normalizes provider-specific JSON hook payloads from Orca-aligned agents into unified AgentHookEvents.
public enum AgentHookNormalizer {
    private static let secretPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\b(sk-[A-Za-z0-9_\-]{12,}|ghp_[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9\-]{10,})"#),
        try! NSRegularExpression(pattern: #"(?i)\b(Bearer\s+)[A-Za-z0-9._\-]{12,}"#),
        try! NSRegularExpression(pattern: #"(?i)\b(password|passwd|api_key|apikey|token|secret)\s*([:=])\s*\S+"#)
    ]

    public static func normalize(_ raw: AgentHookRawPayload) -> AgentHookEvent? {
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

        let cwd = firstNonEmpty(
            raw.cwd ?? "",
            stringField(json, keys: ["cwd", "workspace_root", "workspace", "project_dir", "workingDirectory"]),
            nestedString(json, path: ["session", "cwd"]),
            nestedString(json, path: ["properties", "cwd"]),
            firstStringElement(json, key: "workspacePaths")
        )
        let projectName = resolveProjectName(cwd: cwd, title: raw.title, fallbackApp: agent.displayName)

        let sessionID = firstNonEmpty(
            stringField(json, keys: ["session_id", "sessionId", "conversation_id", "conversationId", "thread_id", "threadId"]),
            nestedString(json, path: ["properties", "sessionID"]),
            "\(agent.rawValue):\(raw.pid):\(cwd.isEmpty ? projectName : cwd)"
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

        let rawMessage = firstNonEmpty(
            raw.message ?? "",
            stringField(json, keys: [
                "message",
                "last_assistant_message",
                "last-assistant-message",
                "prompt_response",
                "reason",
                "error",
                "summary",
                "question",
                "lastUserInput"
            ]),
            nestedString(json, path: ["tool_input", "question"]),
            nestedString(json, path: ["toolInput", "question"]),
            nestedString(json, path: ["preToolUse", "parameters", "question"]),
            nestedString(json, path: ["parameters", "question"]),
            nestedString(json, path: ["properties", "error"]),
            nestedString(json, path: ["properties", "message"])
        )

        let rawTitle = firstNonEmpty(
            raw.title ?? "",
            stringField(json, keys: ["title", "tool_name", "toolName"]),
            nestedString(json, path: ["preToolUse", "toolName"]),
            nestedString(json, path: ["toolCall", "name"])
        )

        let headline = buildHeadline(
            agent: agent,
            phase: phase,
            projectName: projectName,
            rawTitle: rawTitle,
            command: command,
            rawEvent: lowerEvent
        )
        var detail = stripMarkdownForPreview(rawMessage, maxLength: 240)
        if detail.isEmpty, let command, !command.isEmpty {
            detail = "命令：\(command)"
        }
        var markdownBody = sanitizeMarkdown(rawMessage, maxLength: 3200)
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
            headline: headline,
            detail: detail,
            markdownBody: markdownBody,
            command: command?.isEmpty == true ? nil : command,
            pid: raw.pid,
            ancestorPIDs: raw.ancestorPIDs,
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

    private static func buildHeadline(
        agent: AgentKind,
        phase: AgentHookPhase,
        projectName: String,
        rawTitle: String,
        command: String?,
        rawEvent: String
    ) -> String {
        let prefix = projectName.isEmpty ? agent.displayName : projectName
        let candidate: String
        switch phase {
        case .needsAttention:
            if let command, !command.isEmpty {
                candidate = "\(prefix) 等待确认：\(command)"
            } else if rawTitle.lowercased() == "ask_question" || rawTitle.lowercased() == "request_user_input" {
                candidate = "\(prefix) 等待你回答问题"
            } else if !rawTitle.isEmpty {
                candidate = "\(prefix) \(rawTitle)"
            } else {
                candidate = "\(prefix) 正在等待你确认"
            }
        case .completed:
            candidate = rawTitle.isEmpty ? "\(prefix) 已完成本轮任务" : "\(prefix) · \(rawTitle)"
        case .failed:
            if !rawTitle.isEmpty {
                candidate = "\(prefix) · \(rawTitle)"
            } else if rawEvent.contains("interrupt") {
                candidate = "\(prefix) 任务已中断"
            } else {
                candidate = "\(prefix) 执行出错"
            }
        case .working:
            if !rawTitle.isEmpty {
                candidate = "\(prefix) · \(rawTitle)"
            } else {
                candidate = "\(prefix) 正在执行中"
            }
        case .idle:
            candidate = "\(prefix) 当前空闲"
        }
        return sanitize(candidate, maxLength: 80) ?? prefix
    }

    private static func resolveProjectName(cwd: String, title: String?, fallbackApp: String) -> String {
        if !cwd.isEmpty {
            let name = URL(fileURLWithPath: cwd).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != "/" {
                return String(name.prefix(40))
            }
        }
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(40))
            }
        }
        return fallbackApp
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

    public static func sanitizeMarkdown(_ input: String, maxLength: Int = 3200) -> String {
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
