import Foundation

/// Extracted conversation topic and latest assistant reply from a local agent JSONL transcript.
public struct AgentTranscriptExtract: Sendable, Equatable {
    public let firstUserPrompt: String?
    public let latestUserPrompt: String?
    public let latestAssistantReply: String?

    public init(
        firstUserPrompt: String? = nil,
        latestUserPrompt: String? = nil,
        latestAssistantReply: String? = nil
    ) {
        self.firstUserPrompt = firstUserPrompt
        self.latestUserPrompt = latestUserPrompt
        self.latestAssistantReply = latestAssistantReply
    }

    public static let empty = AgentTranscriptExtract()
}

/// Bounded, read-only reader for local coding-agent JSONL transcripts (Antigravity, Claude Code, Codex, etc.).
public enum AgentTranscriptReader {
    private static let headReadLimit: Int = 65_536
    private static let tailReadLimit: UInt64 = 524_288

    private static let userRequestRegex = try! NSRegularExpression(
        pattern: #"<USER_REQUEST>\s*([\s\S]*?)\s*</USER_REQUEST>"#,
        options: [.caseInsensitive]
    )
    private static let additionalMetadataRegex = try! NSRegularExpression(
        pattern: #"<ADDITIONAL_METADATA>[\s\S]*?</ADDITIONAL_METADATA>"#,
        options: [.caseInsensitive]
    )
    private static let userSettingsChangeRegex = try! NSRegularExpression(
        pattern: #"<USER_SETTINGS_CHANGE>[\s\S]*?</USER_SETTINGS_CHANGE>"#,
        options: [.caseInsensitive]
    )

    public static func extract(
        from transcriptPath: String,
        agent: AgentKind,
        includeLatestReply: Bool,
        allowedRoot: URL? = FileManager.default.homeDirectoryForCurrentUser
    ) -> AgentTranscriptExtract {
        let trimmed = transcriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let resolvedURL = resolveSafeJSONLURL(path: trimmed, allowedRoot: allowedRoot) else {
            return .empty
        }

        let targetURL = preferredTranscriptURL(for: resolvedURL, allowedRoot: allowedRoot)
        guard let handle = try? FileHandle(forReadingFrom: targetURL) else {
            return .empty
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize > 0 else { return .empty }

        let firstUserPrompt = readFirstUserPrompt(handle: handle, fileSize: fileSize, agent: agent)
        guard includeLatestReply else {
            return AgentTranscriptExtract(firstUserPrompt: firstUserPrompt)
        }

        let tail = readTailTurn(handle: handle, fileSize: fileSize, agent: agent)
        return AgentTranscriptExtract(
            firstUserPrompt: firstUserPrompt ?? tail.latestUserPrompt,
            latestUserPrompt: tail.latestUserPrompt,
            latestAssistantReply: tail.latestAssistantReply
        )
    }

    private static func resolveSafeJSONLURL(path: String, allowedRoot: URL?) -> URL? {
        guard path.lowercased().hasSuffix(".jsonl") else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL
        guard url.pathExtension.lowercased() == "jsonl" else { return nil }

        if let allowedRoot {
            let root = allowedRoot.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard url.path.hasPrefix(prefix) else { return nil }
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }
        return url
    }

    private static func preferredTranscriptURL(for url: URL, allowedRoot: URL?) -> URL {
        guard url.lastPathComponent.lowercased() == "transcript.jsonl" else {
            return url
        }
        let siblingPath = url.deletingLastPathComponent()
            .appendingPathComponent("transcript_full.jsonl")
            .path
        return resolveSafeJSONLURL(path: siblingPath, allowedRoot: allowedRoot) ?? url
    }

    private static func readFirstUserPrompt(
        handle: FileHandle,
        fileSize: UInt64,
        agent: AgentKind
    ) -> String? {
        guard (try? handle.seek(toOffset: 0)) != nil else { return nil }
        let data = (try? handle.read(upToCount: headReadLimit)) ?? Data()
        guard !data.isEmpty else { return nil }

        var lines = data.split(separator: 0x0a, omittingEmptySubsequences: true)
        if fileSize > UInt64(headReadLimit), !lines.isEmpty, data.last != 0x0a {
            lines.removeLast()
        }

        for slice in lines {
            guard let obj = decodeJSONLine(Data(slice)),
                  let prompt = extractUserPrompt(from: obj, agent: agent),
                  !prompt.isEmpty else {
                continue
            }
            return prompt
        }
        return nil
    }

    private static func readTailTurn(
        handle: FileHandle,
        fileSize: UInt64,
        agent: AgentKind
    ) -> (latestUserPrompt: String?, latestAssistantReply: String?) {
        let startOffset = fileSize > tailReadLimit ? fileSize - tailReadLimit : 0
        guard (try? handle.seek(toOffset: startOffset)) != nil else { return (nil, nil) }
        let data = (try? handle.read(upToCount: Int(tailReadLimit))) ?? Data()
        guard !data.isEmpty else { return (nil, nil) }

        var lines = data.split(separator: 0x0a, omittingEmptySubsequences: true)
        if startOffset > 0, !lines.isEmpty, data.first != 0x0a {
            lines.removeFirst()
        }

        var latestUserPrompt: String?
        var latestAssistantReply: String?
        var sawUserInput = false

        for slice in lines.reversed() {
            guard let obj = decodeJSONLine(Data(slice)) else { continue }
            if let userPrompt = extractUserPrompt(from: obj, agent: agent) {
                sawUserInput = true
                if latestUserPrompt == nil, !userPrompt.isEmpty {
                    latestUserPrompt = userPrompt
                }
                break
            }
            if !sawUserInput, latestAssistantReply == nil,
               let reply = extractAssistantReply(from: obj, agent: agent),
               !reply.isEmpty {
                latestAssistantReply = reply
            }
        }
        return (latestUserPrompt, latestAssistantReply)
    }

    private static func decodeJSONLine(_ data: Data) -> [String: Any]? {
        guard !data.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func extractUserPrompt(from obj: [String: Any], agent: AgentKind) -> String? {
        let type = (obj["type"] as? String ?? "").uppercased()
        if agent == .antigravity || type == "USER_INPUT" {
            guard type == "USER_INPUT" else { return nil }
            let raw = extractContentText(from: obj["content"])
            return cleanAntigravityUserRequest(raw)
        }

        let lowerType = (obj["type"] as? String ?? "").lowercased()
        let role = (obj["role"] as? String ?? "").lowercased()
        let messageDict = obj["message"] as? [String: Any]
        let messageRole = (messageDict?["role"] as? String ?? "").lowercased()
        guard lowerType == "user" || role == "user" || messageRole == "user" else {
            return nil
        }

        let contentObj = messageDict?["content"] ?? obj["content"] ?? obj["text"]
        let raw = extractContentText(from: contentObj)
        let cleaned = cleanAntigravityUserRequest(raw)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func extractAssistantReply(from obj: [String: Any], agent: AgentKind) -> String? {
        let type = (obj["type"] as? String ?? "").uppercased()
        if agent == .antigravity || type == "PLANNER_RESPONSE" {
            guard type == "PLANNER_RESPONSE" else { return nil }
            let raw = extractContentText(from: obj["content"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? nil : raw
        }

        let lowerType = (obj["type"] as? String ?? "").lowercased()
        let role = (obj["role"] as? String ?? "").lowercased()
        let messageDict = obj["message"] as? [String: Any]
        let messageRole = (messageDict?["role"] as? String ?? "").lowercased()
        guard lowerType == "assistant" || role == "assistant" || messageRole == "assistant" else {
            return nil
        }

        let contentObj = messageDict?["content"] ?? obj["content"] ?? obj["text"]
        let raw = extractContentText(from: contentObj)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private static func extractContentText(from value: Any?) -> String {
        if let str = value as? String {
            return str
        }
        if let blocks = value as? [[String: Any]] {
            var parts: [String] = []
            for block in blocks {
                let blockType = (block["type"] as? String ?? "").lowercased()
                if blockType.isEmpty || blockType == "text" || blockType == "output_text" || blockType == "input_text" {
                    if let text = block["text"] as? String {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { parts.append(trimmed) }
                    }
                }
            }
            return parts.joined(separator: "\n")
        }
        return ""
    }

    private static func cleanAntigravityUserRequest(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let ns = trimmed as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if let match = userRequestRegex.firstMatch(in: trimmed, options: [], range: fullRange),
           match.numberOfRanges > 1 {
            let captured = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !captured.isEmpty {
                return captured
            }
        }

        var cleaned = additionalMetadataRegex.stringByReplacingMatches(
            in: trimmed,
            options: [],
            range: NSRange(location: 0, length: (trimmed as NSString).length),
            withTemplate: ""
        )
        cleaned = userSettingsChangeRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(location: 0, length: (cleaned as NSString).length),
            withTemplate: ""
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
