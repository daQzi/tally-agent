import Foundation

public enum LiveTaskKind: String, CaseIterable, Codable, Sendable {
    case transcript = "仅转写", meeting = "会议纪要", interview = "面试辅助", course = "课程笔记", program = "节目回顾"

    public var modeID: String {
        switch self {
        case .interview: return "interview"
        case .course: return "study"
        case .program: return "program"
        default: return "meeting"
        }
    }

    public var instruction: String {
        switch self {
        case .meeting: return "分为决定、行动项（负责人和日期）、待确认。提问、建议不等于答应；没听到答复不要推断。"
        case .interview: return "依次记录对方的问题和实际答复、待补充要点，不要把建议当作我的经历。"
        case .course: return "按章节记录时间、知识点、老师的例子和复习题。"
        case .program: return "按时间记录刚发生的情节、人物关系和未解线索，不剧透后续。"
        case .transcript: return "仅转写"
        }
    }
}

public enum ReplyTrigger: String, CaseIterable, Codable, Sendable {
    case manual = "手动接话", name = "点名时接话", question = "提问时接话"

    public func matches(_ entry: TranscriptEntry, name: String) -> Bool {
        guard entry.isFinal, entry.speaker == .window else { return false }
        switch self {
        case .manual: return false
        case .name:
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return !key.isEmpty && entry.text.localizedCaseInsensitiveContains(key)
        case .question: return AutoAnswerGate.looksLikeQuestionOrRequest(entry.text)
        }
    }
}

public struct LiveTaskOptions: Codable, Equatable, Sendable {
    public var kind: LiveTaskKind = .transcript
    public var trigger: ReplyTrigger = .manual
    public var name = ""
    public var endOnly = false
    public var sources: Set<String> = []
    public var tools: Set<String> = []
    public var paths: [URL] = []
    public var skillID = "auto"

    public init() {}

    public static func isScreenQuestion(_ text: String) -> Bool {
        ["屏幕", "画面", "盯屏", "窗口", "读屏", "截图", "关键词", "屏上"].contains(where: text.contains)
    }

    public mutating func select(_ kind: LiveTaskKind) {
        self.kind = kind
        trigger = kind == .interview ? .question : .manual
        endOnly = kind == .program
    }
}

extension MCPToolDefinition {
    /// 只向实时任务提供已知的查询操作；未知插件不自动获得写操作权限。
    public var isWorkspaceLookup: Bool {
        if let readOnlyHint { return readOnlyHint }
        let normalized = toolName.lowercased().replacingOccurrences(of: ".", with: "_")
        return ["search", "search_messages", "search_emails", "search_mail", "gmail_search_messages",
                "search_gmail_messages", "list_messages", "get_message", "read_email", "get_email",
                "search_documents", "search_docs", "search_code", "docx_builtin_search", "docx_builtin_searchdocs",
                "docx_v1_document_rawcontent", "wiki_v1_node_search", "im_v1_message_list", "im_v1_message_get",
                "docs_search", "im_search_message", "docx_builtin_searchdocument"].contains(normalized)
    }
}
