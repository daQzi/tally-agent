import Foundation

/// Tier 3 Safety Guard intercepting destructive shell/SQL/Git commands before background delivery
/// or before clicking `[Approve y]` when visible OCR text contains high-risk operations.
public enum CommandSafetyGuard {
    private static let compiledRules: [(name: String, regex: NSRegularExpression)] = {
        let raw: [(String, String)] = [
            ("rm -rf / recursive force delete", #"\brm\s+(?:-[a-zA-Z]*[rR][a-zA-Z]*f|-[a-zA-Z]*f[a-zA-Z]*[rR]|--recursive\s+--force|--force\s+--recursive)"#),
            ("sudo rm", #"\bsudo\s+rm\b"#),
            ("DROP TABLE / DATABASE", #"\bdrop\s+(?:table|database|schema)\b"#),
            ("TRUNCATE TABLE", #"\btruncate\s+table\b"#),
            ("DELETE FROM", #"\bdelete\s+from\b"#),
            ("git reset --hard", #"\bgit\s+reset\s+--hard\b"#),
            ("git push --force", #"\bgit\s+push\b[^\n]*(?:--force\b|\s-f(?:\s|$))"#),
            ("git clean -fd", #"\bgit\s+clean\s+-[a-zA-Z]*f"#),
            ("chmod -R 777", #"\bchmod\s+-R\s+777\b"#),
            ("mkfs / dd / raw disk write", #"(?:\bmkfs(?:\.[a-z0-9]+)?\b|\bdd\s+if=|>\s*/dev/)"#),
            ("shutdown / reboot / kill -9 -1", #"(?:\b(?:shutdown|reboot|halt)\b|\bkill\s+-9\s+-1\b)"#)
        ]
        return raw.compactMap { name, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            return (name, regex)
        }
    }()

    public static func evaluate(command: QuickActCommand, visibleOCRContext: String) -> SafetyCheckResult {
        switch command {
        case .rejectNo, .interruptCtrlC, .axClickButton, .openQuickInput, .dockToEdge,
             .toggleWindowZoom, .aiDiagnose, .openReplay, .mediaPlayPause,
             .mediaRewind5s, .mediaMute, .mediaSpeedUp, .browserRefresh,
             .toggleScrollPassthrough, .ocrFullFrame, .ocrEyedropper,
             .locateSource, .pullToCurrentSpace:
            return .safe

        case .aiSilentAction(let goal):
            var hits = matchRules(in: goal)
            let highRiskUIKeywords = [
                "删除", "清空", "格式化", "卸载", "付款", "支付", "转账", "确认付款",
                "delete all", "erase", "format disk", "confirm payment", "purchase", "wire transfer"
            ]
            let lowerGoal = goal.lowercased()
            for keyword in highRiskUIKeywords where lowerGoal.contains(keyword) {
                hits.append("UI 高危动作(\(keyword))")
            }
            let uniqueHits = Array(Set(hits)).sorted()
            guard !uniqueHits.isEmpty else { return .safe }
            return SafetyCheckResult(
                level: .highRisk,
                matchedRules: uniqueHits,
                reasonSummary: "AI 静默指令包含敏感/高危意图：\(uniqueHits.joined(separator: ", "))"
            )

        case .approveYes:
            let hits = matchRules(in: visibleOCRContext)
            guard !hits.isEmpty else { return .safe }
            return SafetyCheckResult(
                level: .highRisk,
                matchedRules: hits,
                reasonSummary: "当前可见画面包含高危操作：\(hits.joined(separator: ", "))"
            )

        case .sendText(let text, _):
            var hits = matchRules(in: text)
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["y", "yes", "approve", "ok", "continue"].contains(normalized) {
                hits.append(contentsOf: matchRules(in: visibleOCRContext))
            }
            let uniqueHits = Array(Set(hits)).sorted()
            guard !uniqueHits.isEmpty else { return .safe }
            return SafetyCheckResult(
                level: .highRisk,
                matchedRules: uniqueHits,
                reasonSummary: "已拦截高危指令：\(uniqueHits.joined(separator: ", "))"
            )
        }
    }

    public static func matchRules(in text: String) -> [String] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return compiledRules.compactMap { rule in
            rule.regex.firstMatch(in: text, options: [], range: range) != nil ? rule.name : nil
        }
    }
}
