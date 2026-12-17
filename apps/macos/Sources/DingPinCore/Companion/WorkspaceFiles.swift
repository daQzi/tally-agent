import Foundation

/// Model-visible paths start with the index of a user-selected file or directory.
public struct WorkspaceFiles: Sendable {
    public let roots: [URL]

    public init(_ urls: [URL]) { roots = urls.map { $0.standardizedFileURL.resolvingSymlinksInPath() } }

    public var tools: [MCPToolDefinition] {
        guard !roots.isEmpty else { return [] }
        let names = roots.enumerated().map { "\($0.offset): \($0.element.lastPathComponent)" }.joined(separator: ", ")
        return [
            MCPToolDefinition(serverName: "tally_local", toolName: "search", description: "搜索已选项目的文件名或文本，返回编号/路径、行号和原文。可用来源：\(names)", inputSchema: [
                "type": .string("object"), "properties": .object(["query": .object(["type": .string("string")])]),
                "required": .array([.string("query")])]),
            MCPToolDefinition(serverName: "tally_local", toolName: "read", description: "按搜索结果的编号/路径读取代码或文本；单个文件直接传编号。可用来源：\(names)", inputSchema: [
                "type": .string("object"), "properties": .object(["path": .object(["type": .string("string")]),
                    "line": .object(["type": .string("integer"), "minimum": .number(1)])]), "required": .array([.string("path")])])
        ]
    }

    private static let ignored: Set<String> = ["node_modules", "target", "dist", "build", "DerivedData", "vendor", "Pods"]
    private static let extensions: Set<String> = ["md", "txt", "swift", "java", "kt", "scala", "py", "rb", "rs", "go", "c", "h", "cpp", "cs", "ts", "tsx", "js", "jsx", "sql", "vue", "html", "css", "xml", "json", "yaml", "yml", "properties", "toml", "sh"]

    private func contents(_ url: URL) -> String? {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 1_048_576,
              Self.extensions.contains(url.pathExtension.lowercased()) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    public func lookup(_ tool: String, args: [String: JSONValue]) -> MCPToolCallResult {
        func result(_ text: String, failed: Bool = false) -> MCPToolCallResult {
            MCPToolCallResult(serverName: "tally_local", toolName: tool, contentText: String(text.prefix(6000)), isError: failed)
        }
        if tool == "read", case let .string(path) = args["path"] {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard let first = parts.first, let id = Int(first), roots.indices.contains(id),
                  parts.dropFirst().allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !Self.ignored.contains(String($0)) }) else {
                return result("路径无效", failed: true)
            }
            let root = roots[id]
            let file = parts.dropFirst().reduce(root) { $0.appendingPathComponent(String($1)) }.standardizedFileURL
            guard file.resolvingSymlinksInPath().path == file.path,
                  file.path == root.path || file.path.hasPrefix(root.path + "/"), let text = contents(file) else {
                return result("仅支持已选范围内 1 MB 以内的 UTF-8 文本", failed: true)
            }
            var start = 1
            if case let .number(n) = args["line"], (1...1_048_576).contains(n) { start = Int(n) }
            let lines = text.components(separatedBy: "\n").dropFirst(start-1).prefix(80)
            return result(path + "\n" + lines.enumerated().map { "\(start+$0.offset): \($0.element)" }.joined(separator: "\n"))
        }
        guard tool == "search", case let .string(query) = args["query"], !query.isEmpty else { return result("请提供搜索词", failed: true) }
        var hits: [String] = []
        var remaining = 3000
        for (i, root) in roots.enumerated() {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else { continue }
            let walk = isDirectory.boolValue ? FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) : nil
            var file = isDirectory.boolValue ? walk?.nextObject() as? URL : root
            while let url = file, remaining > 0, hits.count < 20, !Task.isCancelled {
                defer { file = walk?.nextObject() as? URL }
                remaining -= 1
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { continue }
                if url.hasDirectoryPath {
                    if Self.ignored.contains(url.lastPathComponent) { walk?.skipDescendants() }
                    continue
                }
                guard Self.extensions.contains(url.pathExtension.lowercased()), let text = contents(url) else { continue }
                let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
                guard canonical.path == root.path || canonical.path.hasPrefix(root.path + "/") else { continue }
                let path = String(i) + canonical.path.dropFirst(root.path.count)
                if url.lastPathComponent.localizedCaseInsensitiveContains(query) { hits.append("\(path) · \(url.lastPathComponent)") }
                if let line = text.components(separatedBy: "\n").enumerated().first(where: { $0.element.localizedCaseInsensitiveContains(query) }) {
                    hits.append("\(path):\(line.offset+1) \(line.element.prefix(240))")
                }
            }
        }
        return result((hits.isEmpty ? "未找到" : hits.joined(separator: "\n")) + (remaining <= 0 ? "\n已达搜索上限，请缩小目录。" : ""))
    }
}
