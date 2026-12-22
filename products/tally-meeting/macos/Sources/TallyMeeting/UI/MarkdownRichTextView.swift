import AppKit
import SwiftUI
import TallyMeetingCore
import TallySharedUI

enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case codeBlock(language: String, code: String)
    case table(headers: [String], rows: [[String]])
    case quote(text: String)
    case bullet(text: String)
    case numbered(index: String, text: String)
    case divider
    case paragraph(text: String)
}

struct MarkdownRichTextView: View {
    let markdown: String
    var ivoryInk: Color? = nil
    var fontSize: CGFloat? = nil
    var collapsible: Bool = false
    var collapsedBlockLimit: Int = 6

    @State private var expanded = false

    private var readingDesign: Font.Design { ivoryInk == nil ? .default : .rounded }
    private var bodySize: CGFloat {
        if let fontSize { return fontSize }
        return ivoryInk == nil ? 12.5 : 13.5
    }
    private var primaryInk: Color { ivoryInk ?? .white.opacity(0.95) }
    private var headerInk: Color { ivoryInk ?? .white }

    private var parsedBlocks: [MarkdownBlock] {
        Self.parseBlocks(markdown)
    }

    private var needsCollapse: Bool {
        collapsible && (parsedBlocks.count > collapsedBlockLimit || markdown.count > 480)
    }

    private var visibleBlocks: [MarkdownBlock] {
        guard needsCollapse, !expanded else { return parsedBlocks }
        let sliced = Array(parsedBlocks.prefix(collapsedBlockLimit))
        if sliced.count == 1 {
            return sliced.map { block in
                switch block {
                case let .paragraph(text) where text.count > 420:
                    return .paragraph(text: String(text.prefix(420)) + "…")
                case let .codeBlock(lang, code):
                    let lines = code.components(separatedBy: "\n")
                    if lines.count > 10 {
                        return .codeBlock(language: lang, code: lines.prefix(10).joined(separator: "\n") + "\n…")
                    }
                    return block
                default:
                    return block
                }
            }
        }
        return sliced
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(visibleBlocks.enumerated()), id: \.offset) { _, block in
                renderBlock(block)
            }
            if needsCollapse {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                } label: {
                    Label(
                        expanded ? "收起" : "展开全文",
                        systemImage: expanded ? "chevron.up" : "chevron.down"
                    )
                    .font(.system(size: max(11, bodySize - 1.5), weight: .medium))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func renderBlock(_ block: MarkdownBlock) -> some View {
        switch block {
        case let .heading(level, text):
            let size = switch level {
            case 1: bodySize + 2.5
            case 2: bodySize + 1.5
            default: bodySize + 0.5
            }
            inlineMarkdownText(text)
                .font(.system(size: size, weight: .bold, design: readingDesign))
                .foregroundStyle(headerInk)
                .padding(.top, level <= 2 ? 4 : 2)

        case let .codeBlock(language, code):
            MarkdownCodeBlockView(language: language, code: code, bodySize: bodySize)

        case let .table(headers, rows):
            MarkdownTableBlockView(
                headers: headers,
                rows: rows,
                bodySize: bodySize,
                readingDesign: readingDesign,
                ink: primaryInk,
                inlineText: inlineMarkdownText
            )

        case let .quote(text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(ThemeManager.shared.palette.accentMid.opacity(0.88))
                    .frame(width: 2.5)
                inlineMarkdownText(text)
                    .font(.system(size: bodySize, design: readingDesign))
                    .foregroundStyle(ivoryInk?.opacity(0.82) ?? .white.opacity(0.84))
                    .lineSpacing(3)
            }
            .padding(.vertical, 2)

        case let .bullet(text):
            HStack(alignment: .top, spacing: 7) {
                Text("•")
                    .font(.system(size: bodySize, weight: .bold, design: readingDesign))
                    .foregroundStyle(ivoryInk ?? ThemeManager.shared.palette.darkSurfaceHighlight)
                inlineMarkdownText(text)
                    .font(.system(size: bodySize, design: readingDesign))
                    .foregroundStyle(primaryInk)
                    .lineSpacing(3)
            }

        case let .numbered(index, text):
            HStack(alignment: .top, spacing: 6) {
                Text(index + ".")
                    .font(.system(size: bodySize, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ivoryInk?.opacity(0.72) ?? ThemeManager.shared.palette.darkSurfaceHighlight)
                inlineMarkdownText(text)
                    .font(.system(size: bodySize, design: readingDesign))
                    .foregroundStyle(primaryInk)
                    .lineSpacing(3)
            }

        case .divider:
            Divider().opacity(0.5).padding(.vertical, 2)

        case let .paragraph(text):
            inlineMarkdownText(text)
                .font(.system(size: bodySize, design: readingDesign))
                .foregroundStyle(primaryInk)
                .lineSpacing(3.5)
        }
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }

    static func parseBlocks(_ markdown: String) -> [MarkdownBlock] {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var result: [MarkdownBlock] = []
        var i = 0
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            result.append(.paragraph(text: paragraphBuffer.joined(separator: "\n")))
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                flushParagraph()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    let innerTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if innerTrimmed.hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                result.append(.codeBlock(language: language, code: codeLines.joined(separator: "\n")))
                continue
            }

            if i + 1 < lines.count,
               trimmed.contains("|"),
               isTableDividerRow(lines[i + 1]) {
                flushParagraph()
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowTrimmed = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") || rowTrimmed.hasPrefix("```") {
                        break
                    }
                    var cells = splitTableRow(rowTrimmed)
                    while cells.count < headers.count { cells.append("") }
                    if cells.count > headers.count && !headers.isEmpty {
                        cells = Array(cells.prefix(headers.count))
                    }
                    rows.append(cells)
                    i += 1
                }
                result.append(.table(headers: headers, rows: rows))
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                result.append(.divider)
                i += 1
                continue
            }

            if let (level, headingText) = parseHeading(trimmed) {
                flushParagraph()
                result.append(.heading(level: level, text: headingText))
                i += 1
                continue
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let qTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if qTrim.hasPrefix("> ") {
                        quoteLines.append(String(qTrim.dropFirst(2)))
                        i += 1
                    } else if qTrim == ">" {
                        i += 1
                    } else {
                        break
                    }
                }
                result.append(.quote(text: quoteLines.joined(separator: "\n")))
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                result.append(.bullet(text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            if let (num, rest) = parseNumberedItem(trimmed) {
                flushParagraph()
                result.append(.numbered(index: num, text: rest))
                i += 1
                continue
            }

            paragraphBuffer.append(trimmed)
            i += 1
        }

        flushParagraph()
        return result
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 }
            else { break }
        }
        guard (1...4).contains(level), line.count > level else { return nil }
        let idx = line.index(line.startIndex, offsetBy: level)
        guard line[idx] == " " else { return nil }
        let content = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        return content.isEmpty ? nil : (level, content)
    }

    private static func parseNumberedItem(_ line: String) -> (String, String)? {
        guard let dotRange = line.range(of: ". "),
              dotRange.lowerBound > line.startIndex else { return nil }
        let prefix = String(line[..<dotRange.lowerBound])
        guard prefix.count <= 3, prefix.allSatisfy(\.isNumber) else { return nil }
        let rest = String(line[dotRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : (prefix, rest)
    }

    private static func isTableDividerRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: \t")
        guard trimmed.unicodeScalars.allSatisfy(allowed.contains) else { return false }
        let cells = splitTableRow(trimmed)
        return !cells.isEmpty && cells.allSatisfy { cell in
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return core.count >= 2 && core.allSatisfy { $0 == "-" }
        }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

private struct MarkdownCodeBlockView: View {
    let language: String
    let code: String
    let bodySize: CGFloat

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: max(10, bodySize - 2.5), weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        copied = false
                    }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: max(10, bodySize - 2.5), weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.primary.opacity(0.04))

            Divider().opacity(0.35)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(verbatim: code)
                    .font(.system(size: max(11.5, bodySize - 0.5), design: .monospaced))
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.22), lineWidth: 0.75)
        }
    }
}

private struct MarkdownTableBlockView: View {
    let headers: [String]
    let rows: [[String]]
    let bodySize: CGFloat
    let readingDesign: Font.Design
    let ink: Color
    let inlineText: (String) -> Text

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !headers.isEmpty {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { col, cell in
                            inlineText(cell)
                                .font(.system(size: max(11.5, bodySize - 0.5), weight: .semibold, design: readingDesign))
                                .foregroundStyle(ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .frame(minWidth: 72, alignment: .leading)
                                .overlay(alignment: .trailing) {
                                    if col < headers.count - 1 {
                                        Rectangle().fill(.secondary.opacity(0.18)).frame(width: 0.6)
                                    }
                                }
                        }
                    }
                    .background(.primary.opacity(0.06))
                }

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    Divider().opacity(0.35)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            inlineText(cell)
                                .font(.system(size: max(11.5, bodySize - 0.5), design: readingDesign))
                                .foregroundStyle(ink)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(minWidth: 72, alignment: .leading)
                                .overlay(alignment: .trailing) {
                                    if col < row.count - 1 {
                                        Rectangle().fill(.secondary.opacity(0.15)).frame(width: 0.6)
                                    }
                                }
                        }
                    }
                    .background(rowIdx % 2 == 1 ? Color.primary.opacity(0.02) : Color.clear)
                }
            }
            .background(.primary.opacity(0.02))
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.24), lineWidth: 0.75)
            }
        }
    }
}
