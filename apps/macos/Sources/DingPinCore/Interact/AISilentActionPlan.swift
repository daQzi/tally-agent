import Foundation

/// Compact accessibility element representation for AI silent computer-use planning.
public struct AXCompactNode: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let role: String
    public let title: String
    public let valueExcerpt: String
    public let actions: [String]
    public let isEditable: Bool
    public let isEnabled: Bool

    public init(
        index: Int,
        role: String,
        title: String,
        valueExcerpt: String = "",
        actions: [String] = [],
        isEditable: Bool = false,
        isEnabled: Bool = true
    ) {
        self.index = index
        self.role = role
        self.title = title
        self.valueExcerpt = valueExcerpt
        self.actions = actions
        self.isEditable = isEditable
        self.isEnabled = isEnabled
    }

    public func renderLine() -> String {
        let displayRole = role.replacingOccurrences(of: "AX", with: "")
        var parts: [String] = ["[\(index)] \(displayRole)"]
        if !title.isEmpty {
            parts.append("\"\(title)\"")
        }
        if !valueExcerpt.isEmpty {
            parts.append("val=\"\(valueExcerpt)\"")
        }
        if isEditable {
            parts.append("editable")
        } else if !actions.isEmpty {
            parts.append("actions=[\(actions.joined(separator: ","))]")
        }
        if !isEnabled {
            parts.append("disabled")
        }
        return parts.joined(separator: " ")
    }
}

public enum AISilentStepAction: Sendable, Equatable {
    case click(index: Int)
    case setText(index: Int, text: String, submit: Bool)
    case browserRefresh
    case sendTextToWindow(text: String, pressReturn: Bool)
    case done(summary: String)
}

public struct AISilentActionPlan: Sendable, Equatable {
    public let reasoning: String
    public let steps: [AISilentStepAction]
    public let summary: String

    public init(reasoning: String = "", steps: [AISilentStepAction], summary: String) {
        self.reasoning = reasoning
        self.steps = steps
        self.summary = summary
    }
}

/// Parses structured AI silent computer-use JSON responses and provides deterministic
/// local fallback plans when offline or without an external AI provider key.
public enum AISilentActionPlanParser {
    private struct RawPlan: Decodable {
        struct RawStep: Decodable {
            let action: String
            let index: Int?
            let text: String?
            let submit: Bool?
            let summary: String?
        }

        let reasoning: String?
        let summary: String?
        let steps: [RawStep]?
    }

    public static func parse(rawResponse: String) -> AISilentActionPlan? {
        let stripped = stripMarkdownCodeFences(rawResponse)
        guard let jsonString = extractFirstJSONObject(from: stripped),
              let data = jsonString.data(using: .utf8),
              let raw = try? JSONDecoder().decode(RawPlan.self, from: data)
        else {
            return nil
        }

        var mapped: [AISilentStepAction] = []
        for rawStep in (raw.steps ?? []).prefix(3) {
            let act = rawStep.action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch act {
            case "click", "axclick", "press":
                if let idx = rawStep.index, idx > 0 {
                    mapped.append(.click(index: idx))
                }
            case "settext", "type", "input":
                if let idx = rawStep.index, idx > 0, let text = rawStep.text, !text.isEmpty {
                    mapped.append(.setText(index: idx, text: text, submit: rawStep.submit ?? true))
                } else if let text = rawStep.text, !text.isEmpty {
                    mapped.append(.sendTextToWindow(text: text, pressReturn: rawStep.submit ?? true))
                }
            case "browserrefresh", "refresh", "reload":
                mapped.append(.browserRefresh)
            case "sendtext", "send":
                if let text = rawStep.text, !text.isEmpty {
                    mapped.append(.sendTextToWindow(text: text, pressReturn: rawStep.submit ?? true))
                }
            case "done":
                let note = (rawStep.summary ?? rawStep.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                mapped.append(.done(summary: note.isEmpty ? (raw.summary ?? "已完成") : note))
            default:
                break
            }
        }

        guard !mapped.isEmpty else { return nil }
        let summary = (raw.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return AISilentActionPlan(
            reasoning: raw.reasoning ?? "",
            steps: mapped,
            summary: summary.isEmpty ? "AI 后台静默操作已完成" : summary
        )
    }

    /// Deterministic offline planner matching common browser refresh, confirmation buttons, and quick text injection.
    public static func localHeuristicPlan(goal: String, nodes: [AXCompactNode]) -> AISilentActionPlan? {
        let trimmedGoal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerGoal = trimmedGoal.lowercased()
        guard !lowerGoal.isEmpty else { return nil }

        if lowerGoal.contains("刷新") || lowerGoal.contains("reload") || lowerGoal.contains("refresh") {
            return AISilentActionPlan(
                reasoning: "离线本地匹配到网页刷新意图",
                steps: [.browserRefresh],
                summary: "后台刷新当前页面"
            )
        }

        // Check explicit quoted or colon-delimited text entry goals (e.g. 回复：收到 / 输入 "swift test")
        if let extractedText = extractTextPayloadForInputGoal(goal: trimmedGoal, lowerGoal: lowerGoal) {
            if let editable = nodes.first(where: { $0.isEditable && $0.isEnabled }) {
                return AISilentActionPlan(
                    reasoning: "离线本地匹配到向输入框 [#\(editable.index)] 写入并提交",
                    steps: [.setText(index: editable.index, text: extractedText, submit: true)],
                    summary: "后台输入「\(extractedText)」并提交"
                )
            }
            return AISilentActionPlan(
                reasoning: "未定位到直接可写 AX 框，改为窗口直发",
                steps: [.sendTextToWindow(text: extractedText, pressReturn: true)],
                summary: "向窗口发送「\(extractedText)」"
            )
        }

        let semanticGroups: [[String]] = [
            ["continue", "继续", "resume"],
            ["allow", "允许", "grant", "authorize"],
            ["approve", "同意", "accept", "放行"],
            ["confirm", "确认", "确定", "ok"],
            ["run", "运行", "execute"],
            ["retry", "重试", "again"],
            ["submit", "发送", "send"]
        ]
        var desiredTokens: [String] = []
        for group in semanticGroups where group.contains(where: { lowerGoal.contains($0) }) {
            desiredTokens.append(contentsOf: group)
        }
        if desiredTokens.isEmpty {
            desiredTokens = semanticGroups.flatMap { $0 }
        }

        let clickableNodes = nodes.filter { $0.isEnabled && $0.actions.contains("AXPress") && !$0.isEditable }
        for token in desiredTokens {
            if let exact = clickableNodes.first(where: { $0.title.lowercased() == token }) {
                return AISilentActionPlan(
                    reasoning: "离线匹配控件 [#\(exact.index)] \(exact.title)",
                    steps: [.click(index: exact.index)],
                    summary: "已静默点击「\(exact.title)」"
                )
            }
        }
        for token in desiredTokens {
            if let partial = clickableNodes.first(where: { $0.title.lowercased().contains(token) }) {
                return AISilentActionPlan(
                    reasoning: "离线模糊匹配控件 [#\(partial.index)] \(partial.title)",
                    steps: [.click(index: partial.index)],
                    summary: "已静默点击「\(partial.title)」"
                )
            }
        }

        return nil
    }

    private static func extractTextPayloadForInputGoal(goal: String, lowerGoal: String) -> String? {
        let triggers = ["输入", "回复", "发送", "type ", "reply ", "send "]
        guard triggers.contains(where: { lowerGoal.contains($0) }) else { return nil }

        for (open, close) in [("「", "」"), ("\"", "\""), ("'", "'")] {
            if let r1 = goal.range(of: open),
               let r2 = goal.range(of: close, range: r1.upperBound..<goal.endIndex) {
                let candidate = String(goal[r1.upperBound..<r2.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
        }
        for sep in ["：", ":"] {
            if let r = goal.range(of: sep) {
                let candidate = String(goal[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty { return candidate }
            }
        }
        return nil
    }

    private static func stripMarkdownCodeFences(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            let lines = text.components(separatedBy: .newlines)
            let filtered = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            text = filtered.joined(separator: "\n")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractFirstJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false

        for idx in text.indices[start..<text.endIndex] {
            let ch = text[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inString {
                escaped = true
                continue
            }
            if ch == "\"" {
                inString.toggle()
                continue
            }
            if !inString {
                if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
        }
        return nil
    }
}
