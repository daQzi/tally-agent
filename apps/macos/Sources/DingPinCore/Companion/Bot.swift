import Foundation

public struct BotTemplate: Codable, Identifiable, Sendable {
    public let id, name, symbol, mode, apps, purpose, output: String
    public let group: Int
    public let screen, audio: Bool
    public let terms: [String]
    public let capabilities: [String]?
    public var compatible: Bool {
        let known: Set<String> = ["sessionRows", "newText", "threshold", "regionChange", "stalled", "spokenName", "notes"]
        return (capabilities ?? []).allSatisfy(known.contains)
    }
    public var isPersistent: Bool { group != 2 }
    public func supports(_ feature: String) -> Bool { capabilities?.contains(feature) == true }

    public static let catalog: [BotTemplate] = {
        let source = URL(fileURLWithPath: #filePath + "/../../../../../../shared/bots/templates.json").standardizedFileURL
        let file = Bundle.main.url(forResource: "bot-templates", withExtension: "json") ?? source
        guard let data = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return list
    }()

    /// Ranked workflows for an actual application. A proposed workflow grants no access.
    public static func scenes(bundle: String, name: String) -> [String] {
        let app = (bundle + " " + name).lowercased()
        func matches(_ words: [String]) -> Bool { words.contains(where: app.contains) }
        if isBrowser(bundle: bundle, name: name) { return ["page", "course", "meeting", "region"] }
        if matches(["wework", "wechat", "weixin", "dingtalk", "lark", "feishu", "slack", "微信", "飞书", "钉钉"]) { return ["messages", "customer", "bugs", "approval", "meeting"] }
        if matches(["meeting", "wemeet", "zoom", "teams", "会议", "facetime", "webex"]) { return ["meeting", "review", "interview", "name"] }
        if matches(["codex", "cursor", "claude", "chatgpt", "workbuddy", "deepseek", "dsh", "windsurf", "trae", "vscode", "antigravity", "openai.chat", "com.openai.codex"]) { return ["coding", "build", "region"] }
        if matches(["terminal", "iterm", "warp", "ghostty", "终端"]) { return ["build", "coding", "render"] }
        if matches(["bilibili", "哔哩哔哩", "vlc", "iina", "quicktime", "视频", "youku", "iqiyi", "播放器"]) { return ["course", "tutorial", "recap"] }
        return []
    }
    public static func isBrowser(bundle: String, name: String) -> Bool {
        let app = (bundle + " " + name).lowercased()
        return ["safari", "chrome", "chromium", "firefox", "opera", "browser", "msedge", "brave", "vivaldi", "浏览器", "thebrowser", "microsoft.edgemac"].contains(where: app.contains)
    }
    public static func recommend(_ prompt: String) -> String {
        for (id, words) in [("interview",["面试"]), ("course",["课程","网课"]), ("tutorial",["教程","操作手册"]), ("review",["评审"]), ("name",["点名","叫我名字"]), ("meeting",["会议","纪要","开会","zoom"]), ("bugs",["bug","缺陷"]), ("approval",["审批","工单"]), ("customer",["客户","投诉"]), ("messages",["消息","@我","微信","钉钉"]), ("render",["下载","渲染","导出"]), ("data",["导入","数据处理"]), ("metric",["超过","阈值","低于"]), ("build",["构建","打包","jenkins"]), ("recap",["复盘","日报"]), ("page",["预约","库存"]), ("coding",["codex","cursor","编程","会话"]) ] {
            if words.contains(where: prompt.localizedCaseInsensitiveContains) { return id }
        }
        return scenes(bundle: "", name: prompt).first ?? "region"
    }
}

public struct BotProfile: Codable, Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var defaultFocus: String?
    public var templateID, name, purpose, mode: String
    public var model = "", keyword = "", threshold = ""
    public var apps: Set<String> = [], skills: Set<String> = [], documents: Set<String> = []
    public var screen, audio, pictures: Bool
    public var share = false, notify = true, mic = false, below = false
    public var area = CGRect(x: 0, y: 0, width: 1, height: 1)
    public var template: BotTemplate? { BotTemplate.catalog.first { $0.id == templateID } }
    public var isPersistent: Bool { template?.isPersistent ?? (mode != "realtime") }
    public var local: Bool { mode == "local" }
    public var needsNotes: Bool { pictures || supports("notes") }
    public func supports(_ feature: String) -> Bool { template?.supports(feature) == true }
    public var keywords: [String] {
        keyword.components(separatedBy: CharacterSet(charactersIn: "，,\n")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    public var reusableCopy: Self {
        var copy = self
        copy.id = UUID(); copy.apps = []; copy.share = false; copy.mic = false
        copy.skills = []; copy.documents = []; copy.area = CGRect(x: 0, y: 0, width: 1, height: 1)
        return copy
    }
    public var ready: Bool {
        guard let template, template.compatible, screen || audio, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if template.supports("threshold") { return screen && Double(threshold)?.isFinite == true }
        if template.supports("spokenName") { return audio && !keywords.isEmpty }
        return true
    }
    /// A phone can request a fresh screen-only task, never a saved private recipe.
    public static func phoneQuickStart(bundle: String, name: String, keyword: String = "") -> Self? {
        let scenes = BotTemplate.scenes(bundle: bundle, name: name)
        let preset = scenes.first.flatMap { ["coding", "messages", "build", "page"].contains($0) ? $0 : nil }
        let terms = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundle.isEmpty, terms.count <= 180,
              let template = BotTemplate.catalog.first(where: { $0.id == (terms.isEmpty ? preset ?? "page" : "page") }),
              template.mode == "local", template.screen, !template.audio else { return nil }
        var profile = Self(template)
        profile.apps = [bundle]; profile.share = true; profile.pictures = false
        if preset == nil || !terms.isEmpty {
            profile.name = "关键词提醒"
            profile.keyword = terms.isEmpty ? "连接失败,已断开,异常,错误,超时,Failed,Disconnected,Error" : terms
            guard !profile.keywords.isEmpty else { return nil }
        }
        return profile.ready ? profile : nil
    }

    public var phoneSummary: String {
        let terms = keywords.isEmpty ? template?.terms ?? [] : keywords
        return name + " · " + terms.prefix(4).joined(separator: "、") + (terms.count > 4 ? "…" : "")
    }

    public init(_ template: BotTemplate) {
        templateID = template.id; name = template.name; purpose = template.purpose; mode = template.mode
        screen = template.screen; audio = template.audio; pictures = template.group == 2 && template.screen
    }
}

public struct ObservationEvent: Codable, Sendable, Identifiable {
    public let id: UUID, at: Date, source: String, text: String, image: String?
    public var pinID: UUID?
    public var isWindowText: Bool?
    public var title: String?
    public var markdown: String?
    public var severity: String?
    // nil = evidence only, false = pending, true = viewed or archived (not task completion).
    public var handled: Bool?
    public var isPending: Bool { handled == false }
    public init(
        id: UUID = UUID(),
        source: String,
        text: String,
        image: String? = nil,
        at: Date = Date(),
        pinID: UUID? = nil,
        handled: Bool? = nil,
        isWindowText: Bool? = nil,
        title: String? = nil,
        markdown: String? = nil,
        severity: String? = nil
    ) {
        self.pinID = pinID; self.handled = handled; self.isWindowText = isWindowText
        self.title = title; self.markdown = markdown; self.severity = severity
        self.id = id; self.source = source; self.text = text; self.image = image; self.at = at
    }
    // Keep rule input separate from the way a window status is presented.
    private static let codingTerms = Set(BotTemplate.catalog.first { $0.id == "coding" }?.terms ?? [])
    public var displayText: String {
        guard pinID != nil, image == nil else { return text }
        if isWindowText == true { return "窗口文字：「\(text)」" }
        // Older records have no provenance. Quote bare status labels without
        // asserting whether they came from OCR or a model response.
        if isWindowText == nil && Self.codingTerms.contains(text) { return "窗口提醒：「\(text)」" }
        return text
    }
    public var bodyMarkdown: String {
        if let markdown {
            let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return displayText
    }
    public var previewText: String {
        AgentHookNormalizer.stripMarkdownForPreview(displayText, maxLength: 220)
    }
    public var line: String { "\(at.formatted(date: .omitted, time: .standard)) · \(source)　\(previewText)" }
}

public struct BotArtifact: Codable, Sendable, Identifiable {
    public let id: UUID, title: String, app: String, started: Date
    public var bundleID: String? = nil
    public var archived: Bool? = nil
    public var events: [ObservationEvent] = []
    public var notes = ""
    public var recipe: BotProfile?
    public var focus: String?
    public var project: String?
    public var exchanges: [BotExchange] = []
    public var hasContent: Bool { !events.isEmpty || !exchanges.isEmpty || !notes.isEmpty }
    public var isConversation: Bool { recipe == nil && app == "Tally" }
    public var isPersistent: Bool { !isConversation && (recipe?.isPersistent ?? false) }
    public var isExplicitlyArchived: Bool { archived == true }
    public var effectiveBundleID: String? {
        if let bundleID {
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let appBundle = recipe?.apps.first {
            let trimmed = appBundle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
    public static func normalizedFocus(_ raw: String?, templatePurpose: String) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let purposeTrimmed = templatePurpose.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == purposeTrimmed { return "" }
        return trimmed
    }
    public func canReuseForWatch(
        bundleID: String,
        appName: String,
        templateID: String,
        focus: String,
        project: String,
        templatePurpose: String
    ) -> Bool {
        guard isPersistent, !isExplicitlyArchived, let recipe, recipe.templateID == templateID else {
            return false
        }
        if let existingBundle = effectiveBundleID {
            guard existingBundle.caseInsensitiveCompare(bundleID) == .orderedSame else { return false }
        } else {
            let existingApp = app.trimmingCharacters(in: .whitespacesAndNewlines)
            let incomingApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            let canonicalCodex = bundleID.lowercased() == "com.openai.codex" ? "Codex" : incomingApp
            guard !existingApp.isEmpty,
                  existingApp.caseInsensitiveCompare(incomingApp) == .orderedSame
                  || existingApp.caseInsensitiveCompare(canonicalCodex) == .orderedSame else { return false }
        }
        let existingProject = (self.project ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let incomingProject = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard existingProject == incomingProject else { return false }
        return Self.normalizedFocus(self.focus, templatePurpose: templatePurpose)
            == Self.normalizedFocus(focus, templatePurpose: templatePurpose)
    }
    public mutating func trimPersistentHistoryIfNeeded(limit: Int = 300) {
        guard isPersistent, !hasNotes, events.count > limit else { return }
        var overflow = events.count - limit
        var kept: [ObservationEvent] = []
        kept.reserveCapacity(limit)
        for event in events {
            if overflow > 0 && !event.isPending {
                overflow -= 1
                continue
            }
            kept.append(event)
        }
        events = kept
    }
    public enum NoteSection: String, Sendable {
        case notes = "笔记", frames = "关键画面", review = "面试复盘"
    }
    public var hasNotes: Bool { !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var noteSection: NoteSection? {
        if recipe?.mode == "realtime" { return .review }
        if hasNotes { return .notes }
        if let recipe, !recipe.local && recipe.needsNotes { return .notes }
        if recipe?.pictures == true || events.contains(where: { $0.image != nil }) { return .frames }
        return nil
    }
    public var exportTitle: String {
        if hasNotes { return "导出笔记" }
        return isConversation ? "导出对话" : "导出记录"
    }
    public var conversationTitle: String {
        if let focus, !focus.isEmpty { return String(focus.prefix(48)) }
        return isConversation ? title : app + " · " + title
    }
    private static let citationRegex = try! NSRegularExpression(pattern: #"\[#(\d+)\]"#)

    // Event indexes are stable within this append-only timeline, even when speech arrives late.
    public func noteSource(_ line: String) -> ObservationEvent? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard text.hasSuffix("]"), let start = text.range(of: "[#", options: .backwards),
              let number = Int(text[start.upperBound...].dropLast()), number > 0, number <= events.count else { return nil }
        return events[number - 1]
    }
    public func noteCitations() -> [(number: Int, event: ObservationEvent)] {
        guard !notes.isEmpty, !events.isEmpty else { return [] }
        let ns = notes as NSString
        let range = NSRange(location: 0, length: ns.length)
        var seen = Set<Int>()
        var result: [(number: Int, event: ObservationEvent)] = []
        for match in Self.citationRegex.matches(in: notes, options: [], range: range) where match.numberOfRanges > 1 {
            let numStr = ns.substring(with: match.range(at: 1))
            if let num = Int(numStr), num >= 1, num <= events.count, seen.insert(num).inserted {
                result.append((number: num, event: events[num - 1]))
            }
        }
        return result
    }
    public var pending: [ObservationEvent] { events.filter(\.isPending) }
    /// Bind before activating the window. A stale explicit ID must never consume a different alert.
    public func alertForVisit(pin: UUID, event: UUID? = nil) -> ObservationEvent? {
        events.last { $0.isPending && $0.pinID == pin && (event == nil || $0.id == event) }
    }
    @discardableResult public mutating func handle(_ id: UUID, done: Bool) -> Bool {
        guard let index = events.firstIndex(where: { $0.id == id }), events[index].handled == !done else { return false }
        events[index].handled = done
        return true
    }
    /// Limit batch reads to the reminders visible when the user clicked.
    public mutating func markViewed(_ ids: Set<UUID>) -> Set<UUID> {
        var changed = Set<UUID>()
        for index in events.indices where events[index].isPending && ids.contains(events[index].id) {
            events[index].handled = true
            changed.insert(events[index].id)
        }
        return changed
    }
    /// Clearing the inbox must not renumber the timeline or break [#n] note links.
    public mutating func clearViewed(_ ids: Set<UUID>) -> Set<UUID> {
        var changed = Set<UUID>()
        for index in events.indices where events[index].handled == true && ids.contains(events[index].id) {
            events[index].handled = nil
            changed.insert(events[index].id)
        }
        return changed
    }
    public func nearbyFrame(for event: ObservationEvent) -> ObservationEvent? {
        if event.image != nil { return event }
        let frames = events.filter { frame in
            frame.image != nil && (event.pinID == nil || frame.pinID == event.pinID) && abs(frame.at.timeIntervalSince(event.at)) <= 15
        }
        guard Set(frames.map(\.pinID)).count <= 1 else { return nil }
        return frames.min { abs($0.at.timeIntervalSince(event.at)) < abs($1.at.timeIntervalSince(event.at)) }
    }
    public init(title: String, app: String, bundleID: String? = nil) {
        id = UUID(); self.title = title; self.app = app; self.bundleID = bundleID; started = Date()
    }
    public var markdown: String {
        let rows = events.enumerated().sorted { $0.element.at < $1.element.at }.map { index, event in
            let line = event.line.replacingOccurrences(of: "\n", with: "\n> ").replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "<", with: "&lt;")
            return "> [#\(index + 1)] " + line + (event.image.map { "\n\n![关键画面](\($0))" } ?? "")
        }
        let chat = exchanges.map { "问：" + $0.question + "\n\n" + $0.response }.joined(separator: "\n\n")
        return "# \(title)\n\n\(app) · \(started.formatted())\n\n\(notes)\n\n\(chat)\n\n## 时间线\n\n" + rows.joined(separator: "\n\n")
    }
}

/// Narrow a template only for explicit restrictions. A blue dot never proves completion.
public enum BotFocus: Sendable {
    case normal, failures, confirmation, completed, any([BotFocus])

    public init(_ text: String) {
        guard ["只", "仅", "only"].contains(where: text.localizedCaseInsensitiveContains) else { self = .normal; return }
        let matches = [Self.failures, .confirmation, .completed].filter { $0.allows(text) }
        self = matches.isEmpty ? .normal : matches.count == 1 ? matches[0] : .any(matches)
    }

    public func allows(_ line: String) -> Bool {
        let words: [String]
        if case .normal = self { return true }
        if line.hasPrefix("会话有新动态 · ") { return false }
        switch self {
        case .normal: return true
        case .any(let items): return items.contains { $0.allows(line) }
        case .failures: words = ["失败", "错误", "报错", "异常", "fail", "error", "fatal"]
        case .confirmation: words = ["确认", "审批", "授权", "approve", "approval", "allow once", "allow always", "[y/n]"]
        case .completed: words = ["完成", "成功", "通过", "passed", "succeed", "success", "100%", "complete", "finished", "ready for review"]
        }
        return words.contains(where: line.localizedCaseInsensitiveContains)
    }
}

/// Transition state is scoped to one window. Never key a conversation by its position.
public struct BotSignals: Sendable {
    public struct Row: Sendable {
        public let title: String, unread: Bool
        public init(_ title: String, unread: Bool) { self.title = title; self.unread = unread }
    }
    private static let leadingSymbolChars = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "✓✔✗✘❌✅⚠️•*●▶▸→▪▫"))
    private static let structuredPrefixRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"^\d{1,2}:\d{2}(?::\d{2})?\s+"#),
        try! NSRegularExpression(pattern: #"^\[[^\]\n]{1,24}\]\s*"#),
        try! NSRegularExpression(pattern: #"^(?:status|state|result|状态|结果)\s*[:：]\s*"#, options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"^\d+\s+(?=(?:tests?\s+(?:passed|failed)))"#, options: .caseInsensitive)
    ]

    // A discussion of a failure is not itself a failure. Check the intact line
    // (stripping only structured log/status prefixes) before reducing a protected sample.
    static func status(in line: String, terms: [String]) -> String? {
        var label = line.trimmingCharacters(in: leadingSymbolChars)
        for _ in 0..<3 {
            let before = label
            for regex in structuredPrefixRegexes {
                let ns = label as NSString
                let match = regex.firstMatch(in: label, options: [], range: NSRange(location: 0, length: ns.length))
                if let match, match.range.location == 0 {
                    label = ns.substring(from: match.range.upperBound).trimmingCharacters(in: leadingSymbolChars)
                }
            }
            if label == before { break }
        }
        return terms.first { term in
            guard let match = label.range(of: term, options: [.anchored, .caseInsensitive]) else { return false }
            let tail = label[match.upperBound...].trimmingCharacters(in: .whitespaces)
            return tail.isEmpty || term.hasSuffix(":") || ["。", ".", "!", "！"].contains(tail) ||
                ["·", "：", ":", "(", "（", "—", "- "].contains(where: tail.hasPrefix)
        }
    }
    // Match the condition, not its whole OCR line. A changing counter beside
    // an already visible status must not create a new event every second.
    private mutating func checkPage(profile: BotProfile, text: String) -> [String] {
        let lines = text.components(separatedBy: .newlines)
        let custom = profile.keywords
        let terms = custom.isEmpty ? profile.template?.terms ?? [] : custom
        let hits = Set(terms.filter { term in
            lines.contains { line in
                guard let match = line.range(of: term, options: [.caseInsensitive, .widthInsensitive]) else { return false }
                if !custom.isEmpty && profile.template?.terms.contains(term) != true { return true }
                let before = line[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
                let after = line[match.upperBound...].trimmingCharacters(in: .whitespaces)
                return !["不", "没", "未", "无", "非", "尚未", "取消", "等待"].contains(where: before.hasSuffix) &&
                    !["提醒", "通知", "吗", "？", "?", "后通知", "时提醒", "倒计时"].contains(where: after.hasPrefix)
            }
        })
        let added = hits.subtracting(lastHits)
        if recent.count == 8 { recent.removeFirst() }
        recent.append(hits)
        lastHits = Set(recent.joined())
        guard !first, !added.isEmpty else { return [] }
        return [added.sorted().joined(separator: "、")]
    }
    private var lastRows: [String: Bool] = [:]
    private var lastHits: Set<String> = []
    private var recent: [Set<String>] = []
    private var previousSignalsOnly = false
    private var exceeded = false, first = true
    public init() {}
    private static let timeTokenRegex = try! NSRegularExpression(pattern: #"\b\d{1,2}:\d{2}(?::\d{2})?\b"#)

    public mutating func check(profile: BotProfile, rows: [Row], text: String, signalsOnly: Bool = false, intentKeywords: [String] = []) -> [String] {
        var found: [String] = []
        if profile.supports("sessionRows") {
            var next: [String: Bool] = [:]
            for (title, matches) in Dictionary(grouping: rows, by: \.title) where matches.count == 1 && !title.isEmpty {
                next[title] = matches[0].unread
                if matches[0].unread && lastRows[title] == false { found.append("会话有新动态 · " + title) }
            }
            lastRows = next
        }
        if profile.templateID == "page" && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        defer { first = false }
        if profile.templateID == "page" { return checkPage(profile: profile, text: text) }
        if profile.supports("threshold"), let limit = Double(profile.threshold) {
            let matchingLines = text.components(separatedBy: .newlines).filter { profile.keyword.isEmpty || $0.localizedCaseInsensitiveContains(profile.keyword) }
            let cleanedText = matchingLines.map { line in
                let ns = line as NSString
                return Self.timeTokenRegex.stringByReplacingMatches(in: line, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: " ")
            }.joined(separator: "\n")
            var numbers = NumericExtractor.extractNumbers(from: cleanedText)
            if numbers.count != 1 && !profile.keyword.isEmpty && matchingLines.count == 1 {
                if let range = matchingLines[0].range(of: profile.keyword, options: .caseInsensitive) {
                    let afterKeyword = String(matchingLines[0][range.upperBound...])
                    let nsAfter = afterKeyword as NSString
                    let cleanedAfter = Self.timeTokenRegex.stringByReplacingMatches(in: afterKeyword, options: [], range: NSRange(location: 0, length: nsAfter.length), withTemplate: " ")
                    let afterNums = NumericExtractor.extractNumbers(from: cleanedAfter)
                    if let firstAfter = afterNums.first {
                        numbers = [firstAfter]
                    }
                }
            }
            guard numbers.count == 1, let value = numbers.first else { return [] }
            let outside = profile.below ? value < limit : value > limit
            if outside != exceeded { found.append("\(outside ? "指标越界" : "指标恢复") · \(value)") }
            exceeded = outside
        } else if profile.supports("regionChange") && profile.keywords.isEmpty && intentKeywords.isEmpty {
            if !first { found.append("关注区域出现变化") }
        } else {
            let effectiveKeywords = profile.keywords.isEmpty ? intentKeywords : profile.keywords
            let terms = profile.templateID == "messages" ? (profile.template?.terms ?? []) + effectiveKeywords
                : effectiveKeywords.isEmpty ? profile.template?.terms ?? [] : effectiveKeywords
            let statusOnly = profile.supports("sessionRows") && effectiveKeywords.isEmpty
            let hits = Set(text.components(separatedBy: .newlines).filter { line in
                return statusOnly ? Self.status(in: line, terms: terms) != nil : terms.contains(where: line.localizedCaseInsensitiveContains)
            }.map { String($0.prefix(140)) })
            let newText = profile.supports("newText") || !effectiveKeywords.isEmpty
            if !first || !newText {
                var added = hits.subtracting(lastHits)
                // A protected frame keeps only the status label. Compare labels across
                // that boundary, but still report distinct errors in ordinary frames.
                if statusOnly && signalsOnly != previousSignalsOnly && !added.isEmpty {
                    let prior = Set(lastHits.compactMap { Self.status(in: $0, terms: terms) })
                    added = added.filter { line in
                        guard let term = Self.status(in: line, terms: terms) else { return true }
                        return !prior.contains(term)
                    }
                }
                found += added.sorted().prefix(3)
            }
            previousSignalsOnly = signalsOnly
            if newText {
                if recent.count == (statusOnly ? 2 : 8) { recent.removeFirst() }
                recent.append(hits)
                lastHits = Set(recent.joined())
            } else { lastHits = hits }
        }
        return found
    }
}
