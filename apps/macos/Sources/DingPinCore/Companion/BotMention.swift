import Foundation

/// Keep names separate from message text. In particular, don't treat email addresses
/// or a request to watch for “@我” as a Bot invocation.
public struct BotMention {
    private static let aliases = ["coding": ["Codex", "编程进度", "编程监督员"], "interview": ["面试"], "meeting": ["开会"]]
    public let prefix: String
    public let query: String

    public init?(_ text: String) {
        guard let at = text.lastIndex(where: { $0 == "@" || $0 == "＠" }),
              at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }
        prefix = String(text[..<at])
        query = String(text[text.index(after: at)...])
    }
    private func names(_ profile: BotProfile) -> [String] {
        var values = [profile.name]
        if profile.name == profile.template?.name {
            if profile.name.hasSuffix("助手") { values.append(String(profile.name.dropLast(2))) }
            values.append(contentsOf: Self.aliases[profile.templateID] ?? [])
        }
        return values.filter { !$0.isEmpty }
    }
    public func matches(_ profile: BotProfile) -> Bool {
        query.isEmpty || names(profile).contains { $0.localizedCaseInsensitiveContains(query) }
    }
    public func resolve(_ profiles: [BotProfile]) -> (profile: BotProfile, text: String)? {
        var best: (profile: BotProfile, length: Int)?
        for profile in profiles {
            for name in names(profile) where query.lowercased().hasPrefix(name.lowercased()) {
                let rest = query.dropFirst(name.count)
                guard rest.isEmpty || rest.first?.isWhitespace == true || rest.first.map({ "，,:：".contains($0) }) == true else { continue }
                if name.count > (best?.length ?? 0) { best = (profile, name.count) }
            }
        }
        guard let best else { return nil }
        let rest = query.dropFirst(best.length).drop { $0.isWhitespace || "，,:：".contains($0) }
        return (best.profile, (prefix + rest).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
