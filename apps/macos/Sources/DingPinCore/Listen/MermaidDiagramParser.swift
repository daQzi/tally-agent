import Foundation

public enum MermaidDiagramKind: Sendable, Equatable {
    case flowchartTopDown
    case flowchartLeftRight
    case sequenceDiagram
}

public enum MermaidNodeShape: Sendable, Equatable {
    case rectangle
    case rounded
    case diamond
    case circle
}

public struct MermaidNode: Sendable, Equatable, Identifiable {
    public let id: String
    public var label: String
    public var shape: MermaidNodeShape

    public init(id: String, label: String, shape: MermaidNodeShape = .rounded) {
        self.id = id
        self.label = label
        self.shape = shape
    }
}

public struct MermaidEdge: Sendable, Equatable, Identifiable {
    public let id: String
    public let fromID: String
    public let toID: String
    public let label: String
    public let isDashed: Bool

    public init(id: String, fromID: String, toID: String, label: String = "", isDashed: Bool = false) {
        self.id = id
        self.fromID = fromID
        self.toID = toID
        self.label = label
        self.isDashed = isDashed
    }
}

public struct ParsedMermaidDiagram: Sendable, Equatable {
    public let kind: MermaidDiagramKind
    public let nodes: [MermaidNode]
    public let edges: [MermaidEdge]

    public init(kind: MermaidDiagramKind, nodes: [MermaidNode], edges: [MermaidEdge]) {
        self.kind = kind
        self.nodes = nodes
        self.edges = edges
    }
}

/// 纯 Swift 离线 Mermaid 解析器：支持常见 flowchart (TD/TB/LR/RL) 与 sequenceDiagram，零 WebView/CDN 依赖
public enum MermaidDiagramParser {
    public static func parse(_ rawSource: String) -> ParsedMermaidDiagram? {
        let lines = rawSource
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                    && !line.hasPrefix("%%")
                    && !line.hasPrefix("style ")
                    && !line.hasPrefix("classDef ")
                    && !line.hasPrefix("class ")
                    && !line.hasPrefix("linkStyle ")
            }

        guard let header = lines.first?.lowercased() else { return nil }
        let body = Array(lines.dropFirst())

        if header.hasPrefix("sequencediagram") {
            return parseSequenceDiagram(lines: body)
        }
        if header.hasPrefix("flowchart") || header.hasPrefix("graph") {
            let isLR = header.contains(" lr") || header.contains(" rl")
            return parseFlowchart(lines: body, kind: isLR ? .flowchartLeftRight : .flowchartTopDown)
        }
        return nil
    }

    // MARK: - Flowchart

    private static func parseFlowchart(lines: [String], kind: MermaidDiagramKind) -> ParsedMermaidDiagram? {
        var orderedIDs: [String] = []
        var nodeMap: [String: MermaidNode] = [:]
        var edges: [MermaidEdge] = []

        func registerNode(_ parsed: MermaidNode) {
            if var existing = nodeMap[parsed.id] {
                if existing.label == existing.id && parsed.label != parsed.id {
                    existing.label = parsed.label
                }
                if existing.shape == .rectangle && parsed.shape != .rectangle {
                    existing.shape = parsed.shape
                }
                nodeMap[parsed.id] = existing
            } else {
                orderedIDs.append(parsed.id)
                nodeMap[parsed.id] = parsed
            }
        }

        for rawLine in lines {
            let lower = rawLine.lowercased()
            if lower.hasPrefix("subgraph") || lower == "end" || lower.hasPrefix("direction ") {
                continue
            }

            // 按分号拆分同行多语句
            let statements = rawLine.components(separatedBy: ";")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            for statement in statements {
                let segments = splitFlowchartChain(statement)
                if segments.count >= 2 {
                    for segIdx in 0..<(segments.count - 1) {
                        let lhs = parseNodeToken(segments[segIdx].nodeToken)
                        let rhs = parseNodeToken(segments[segIdx + 1].nodeToken)
                        registerNode(lhs)
                        registerNode(rhs)
                        let edge = MermaidEdge(
                            id: "e-\(edges.count)-\(lhs.id)-\(rhs.id)",
                            fromID: lhs.id,
                            toID: rhs.id,
                            label: segments[segIdx].outgoingLabel,
                            isDashed: segments[segIdx].outgoingDashed
                        )
                        edges.append(edge)
                    }
                } else {
                    let single = parseNodeToken(statement)
                    if !single.id.isEmpty && !single.id.contains(" ") {
                        registerNode(single)
                    }
                }
            }
        }

        let nodes = orderedIDs.compactMap { nodeMap[$0] }
        guard !edges.isEmpty || nodes.count >= 2 else { return nil }
        return ParsedMermaidDiagram(kind: kind, nodes: nodes, edges: edges)
    }

    private struct ChainStep {
        var nodeToken: String
        var outgoingLabel: String = ""
        var outgoingDashed: Bool = false
    }

    /// 扫描诸如 `A[网关] -->|JWT 校验| B{通过?} -. 异常 .-> C((告警))` 的链式语句
    private static func splitFlowchartChain(_ statement: String) -> [ChainStep] {
        // 匹配带标签或不带标签的主流 Mermaid 箭头语法
        let pattern = #"(\s*-\.\s*([^-\n]+?)\s*\.->\s*|\s*-\.->(?:\|([^|\n]+)\|)?\s*|\s*--+\s*([^\-\n|>]+?)\s*-->\s*|\s*-->+(?:\|([^|\n]+)\|)?\s*|\s*==>+(?:\|([^|\n]+)\|)?\s*|\s*---+\s*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return []
        }

        let ns = statement as NSString
        let matches = regex.matches(in: statement, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }

        var steps: [ChainStep] = []
        var cursor = 0

        for match in matches {
            let fullRange = match.range(at: 0)
            let nodeRange = NSRange(location: cursor, length: max(0, fullRange.location - cursor))
            let nodeToken = ns.substring(with: nodeRange).trimmingCharacters(in: .whitespacesAndNewlines)
            let arrowRaw = ns.substring(with: fullRange)

            var label = ""
            for group in 2..<match.numberOfRanges {
                let r = match.range(at: group)
                if r.location != NSNotFound && r.length > 0 {
                    label = ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
            let dashed = arrowRaw.contains("-.") || arrowRaw.contains(".-")
            steps.append(ChainStep(nodeToken: nodeToken, outgoingLabel: stripQuotes(label), outgoingDashed: dashed))
            cursor = fullRange.location + fullRange.length
        }

        let tail = ns.substring(from: cursor).trimmingCharacters(in: .whitespacesAndNewlines)
        steps.append(ChainStep(nodeToken: tail))
        return steps.filter { !$0.nodeToken.isEmpty }
    }

    private static func parseNodeToken(_ token: String) -> MermaidNode {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let shapes: [(open: String, close: String, shape: MermaidNodeShape)] = [
            ("((", "))", .circle),
            ("([", "])", .rounded),
            ("[", "]", .rectangle),
            ("(", ")", .rounded),
            ("{", "}", .diamond)
        ]

        for spec in shapes {
            if let openRange = trimmed.range(of: spec.open),
               trimmed.hasSuffix(spec.close),
               openRange.upperBound <= trimmed.index(trimmed.endIndex, offsetBy: -spec.close.count) {
                let id = String(trimmed[..<openRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let labelStart = openRange.upperBound
                let labelEnd = trimmed.index(trimmed.endIndex, offsetBy: -spec.close.count)
                let rawLabel = String(trimmed[labelStart..<labelEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanID = id.isEmpty ? rawLabel : id
                return MermaidNode(id: cleanID, label: stripQuotes(rawLabel), shape: spec.shape)
            }
        }
        return MermaidNode(id: trimmed, label: stripQuotes(trimmed), shape: .rounded)
    }

    // MARK: - Sequence Diagram

    private static func parseSequenceDiagram(lines: [String]) -> ParsedMermaidDiagram? {
        var orderedIDs: [String] = []
        var nodeMap: [String: MermaidNode] = [:]
        var edges: [MermaidEdge] = []

        func ensureParticipant(_ id: String, alias: String? = nil) {
            if let existing = nodeMap[id] {
                if let alias, !alias.isEmpty && existing.label == existing.id {
                    nodeMap[id] = MermaidNode(id: id, label: alias, shape: .rounded)
                }
            } else {
                orderedIDs.append(id)
                nodeMap[id] = MermaidNode(id: id, label: alias ?? id, shape: .rounded)
            }
        }

        let arrowPattern = #"^([^-\s]+)\s*(-->>|->>|-->|->)\s*([^:\s]+)\s*(?::\s*(.*))?$"#
        let arrowRegex = try? NSRegularExpression(pattern: arrowPattern, options: [])

        for line in lines {
            let lower = line.lowercased()
            if lower.hasPrefix("participant ") || lower.hasPrefix("actor ") {
                let rest = line.replacingOccurrences(of: "participant ", with: "", options: [.anchored, .caseInsensitive])
                    .replacingOccurrences(of: "actor ", with: "", options: [.anchored, .caseInsensitive])
                    .trimmingCharacters(in: .whitespaces)
                if let asRange = rest.range(of: " as ", options: .caseInsensitive) {
                    let id = String(rest[..<asRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let alias = stripQuotes(String(rest[asRange.upperBound...]).trimmingCharacters(in: .whitespaces))
                    ensureParticipant(id, alias: alias)
                } else if !rest.isEmpty {
                    ensureParticipant(rest)
                }
                continue
            }

            if lower.hasPrefix("note ") || lower.hasPrefix("alt ") || lower.hasPrefix("else ") || lower == "end" || lower.hasPrefix("loop ") || lower.hasPrefix("rect ") || lower == "autonumber" {
                continue
            }

            let ns = line as NSString
            if let arrowRegex,
               let match = arrowRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) {
                let from = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let op = ns.substring(with: match.range(at: 2))
                let to = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
                let labelRange = match.range(at: 4)
                let msg = labelRange.location != NSNotFound
                    ? stripQuotes(ns.substring(with: labelRange).trimmingCharacters(in: .whitespaces))
                    : ""
                ensureParticipant(from)
                ensureParticipant(to)
                edges.append(MermaidEdge(
                    id: "seq-\(edges.count)",
                    fromID: from,
                    toID: to,
                    label: msg,
                    isDashed: op.hasPrefix("--")
                ))
            }
        }

        let nodes = orderedIDs.compactMap { nodeMap[$0] }
        guard !edges.isEmpty || nodes.count >= 2 else { return nil }
        return ParsedMermaidDiagram(kind: .sequenceDiagram, nodes: nodes, edges: edges)
    }

    private static func stripQuotes(_ s: String) -> String {
        var trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")),
           trimmed.count >= 2 {
            trimmed.removeFirst()
            trimmed.removeLast()
        }
        return trimmed
    }
}
