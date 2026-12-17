import Foundation

/// A focus lives in one window for one run. Ambiguous questions never change it.
public struct WorkspaceIntent: Equatable, Sendable {
    public var question: String
    public var focus: String?
    public var undo = false
    public var pause: Bool?

    public static func summarizeOnCompletion(_ focus: String) -> Bool {
        ["完成后总结", "完成时总结", "完成后给我小结", "完成后帮我总结", "执行完总结", "跑完后总结"].contains(where: focus.contains)
    }

    public static func summarizeAtEnd(_ focus: String) -> Bool {
        summarizeOnCompletion(focus) || ["结束再告诉我", "结束后总结", "结束时总结", "结束后给我小结"].contains(where: focus.contains)
    }

    public static func quiet(_ focus: String) -> Bool {
        if ["别弹窗", "仅记录", "只记录", "不要通知", "不用提醒"].contains(where: focus.contains) { return true }
        return summarizeAtEnd(focus) && !["提醒", "通知", "叫我"].contains(where: focus.contains)
    }

    /// Only finalized observations from this run, never previous chat turns or a new capture.
    public static func endRecord(since start: Date, observations: [(Date, String)]) -> String {
        var lines: [String] = []
        var remaining = 8000
        for (time, text) in observations.filter({ $0.0 >= start }).sorted(by: { $0.0 > $1.0 }) {
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let line = time.formatted(date: .omitted, time: .standard) + " " + String(body.prefix(600))
            guard line.count <= remaining else { break }
            lines.append(line)
            remaining -= line.count + 1
        }
        return lines.reversed().joined(separator: "\n")
    }

    public static func writingInstruction(_ text: String) -> String? {
        if ["/拟回复", "拟回复", "帮我回复", "帮我回一下", "帮我拟回复", "帮我拟个回复", "帮我写回复"].contains(where: text.hasPrefix) {
            return "只生成可复制的回复草稿，不发送、不操作。根据最近的提醒、原话和画面给出简短自然的回复，不替用户承诺未确认的事情。"
        }
        if ["/生成小结", "生成小结", "总结", "帮我总结"].contains(where: text.hasPrefix) {
            return "仅生成小结。说明记录实际覆盖的时间和来源，列出结论、待办、负责人、期限和待确认项。原话与画面冲突时并列标明，不猜测。"
        }
        return nil
    }

    /// Explicit actions from the focus bar must work even while Agent or local OCR is selected.
    public static func isFocusControl(_ text: String) -> Bool {
        ["撤销关注修改", "取消关注", "暂停关注", "恢复关注"].contains(text) ||
            text.hasPrefix("关注：") || text.hasPrefix("关注:")
    }

    public init(_ text: String, current: String, explicit: Bool = false, questionOnly: Bool = false) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        question = input
        guard !questionOnly, !input.hasPrefix("/"), Self.writingInstruction(input) == nil else { return }
        if input == "暂停关注" || input == "恢复关注" {
            pause = input == "暂停关注"
            question = ""
            return
        }
        if ["取消关注", "清除关注", "不用提醒", "恢复自动", "停止提醒"].contains(input) {
            focus = ""
            question = ""
            return
        }
        if input == "撤销关注修改" {
            undo = true
            question = ""
            return
        }
        let clauses = input.components(separatedBy: CharacterSet(charactersIn: "，,；;？?\n"))
        let markers = ["仅记录", "只记录", "结束后总结", "后面只报", "只在", "只要", "只提醒", "只关注", "只留意", "持续关注", "持续记录", "关注一下", "帮我盯", "盯住", "帮我留意", "留意", "以后", "改成", "关注：", "关注:", "之后", "接下来", "每隔", "别弹窗", "结束再告诉我"]
        let triggers = ["提醒我", "叫我", "通知我", "就通知", "就提醒", "再告诉我", "也提醒", "时告诉我", "才告诉我"]
        let isQuestion = input.hasSuffix("？") || input.hasSuffix("?") || input.hasSuffix("吗")
        guard explicit || input.hasPrefix("关注：") || input.hasPrefix("关注:") ||
            (!isQuestion && (Self.summarizeAtEnd(input) || triggers.contains(where: input.contains) || clauses.contains { clause in markers.contains(where: clause.hasPrefix) }))
        else { return }
        let mixed = !explicit && !input.hasPrefix("关注") && clauses.count > 1 && ["先告诉我", "现在", "目前", "刚才", "怎么", "什么", "哪", "吗"].contains(where: clauses[0].contains)
        question = mixed ? clauses[0] : ""
        var next = mixed ? clauses.dropFirst().joined(separator: "，") : input
        for prefix in ["改成", "关注：", "关注:"] where next.hasPrefix(prefix) { next.removeFirst(prefix.count) }
        next = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty && (next.hasPrefix("还有") || next.contains("也提醒") || next.hasPrefix("另外")) {
            next = current + "；" + next
        }
        if !next.isEmpty { focus = String(next.prefix(1000)) }
    }
}
