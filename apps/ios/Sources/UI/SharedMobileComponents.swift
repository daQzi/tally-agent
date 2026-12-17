import SwiftUI
import UIKit

public struct Base64ThumbnailView: View {
    public let base64: String?
    public let fallbackText: String
    public var contentMode: ContentMode = .fill

    public init(base64: String?, fallbackText: String = "", contentMode: ContentMode = .fill) {
        self.base64 = base64
        self.fallbackText = fallbackText
        self.contentMode = contentMode
    }

    public var body: some View {
        if let image = Self.decodeImage(base64) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: contentMode)
        } else if !fallbackText.isEmpty {
            Text(fallbackText)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.62))
        }
    }

    public static func decodeImage(_ raw: String?) -> UIImage? {
        guard let raw, !raw.isEmpty else { return nil }
        let cleaned: String
        if let comma = raw.firstIndex(of: ","), raw[..<comma].contains("base64") {
            cleaned = String(raw[raw.index(after: comma)...])
        } else {
            cleaned = raw
        }
        guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else {
            return nil
        }
        return UIImage(data: data)
    }
}

public struct Base64AppIconBadge: View {
    public let base64: String?
    public let fallbackName: String
    public var size: CGFloat = 32
    public let palette: DingPinMobilePalette

    public init(base64: String?, fallbackName: String, size: CGFloat = 32, palette: DingPinMobilePalette) {
        self.base64 = base64
        self.fallbackName = fallbackName
        self.size = size
        self.palette = palette
    }

    public var body: some View {
        if let img = Base64ThumbnailView.decodeImage(base64) {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(palette.azureSoft)
                .overlay(
                    Text(String(fallbackName.prefix(1)).uppercased())
                        .font(.system(size: size * 0.44, weight: .bold))
                        .foregroundStyle(palette.azure)
                )
                .frame(width: size, height: size)
        }
    }
}

/// Unified 5-language + Follow-System selector reusable across Pairing & Home settings sheets.
public struct LanguagePickerSection: View {
    public let palette: DingPinMobilePalette
    private let l10n = L10nStore.shared

    public init(palette: DingPinMobilePalette) {
        self.palette = palette
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.t("lang.title"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.ink)
            Text(l10n.t("lang.subtitle"))
                .font(.caption)
                .foregroundStyle(palette.muted)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                ForEach(AppLanguage.allCases) { lang in
                    let selected = l10n.language == lang
                    Button {
                        l10n.setLanguage(lang)
                    } label: {
                        Text(lang.fixedDisplayName)
                            .font(.caption.weight(selected ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(selected ? palette.ctaInk : palette.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(selected ? palette.ctaStart : palette.recessed)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(selected ? palette.ctaStart : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

public struct AppearancePickerSection: View {
    public let selected: AppAppearanceMode
    public let palette: DingPinMobilePalette
    public var onSelect: (AppAppearanceMode) -> Void
    private let l10n = L10nStore.shared

    public init(
        selected: AppAppearanceMode,
        palette: DingPinMobilePalette,
        onSelect: @escaping (AppAppearanceMode) -> Void
    ) {
        self.selected = selected
        self.palette = palette
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(l10n.t("theme.title"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.ink)
            Text(l10n.t("theme.subtitle"))
                .font(.caption)
                .foregroundStyle(palette.muted)

            HStack(spacing: 8) {
                ForEach(AppAppearanceMode.allCases) { mode in
                    let isSel = mode == selected
                    Button {
                        onSelect(mode)
                    } label: {
                        Text(l10n.t(mode.labelKey))
                            .font(.caption.weight(isSel ? .bold : .medium))
                            .foregroundStyle(isSel ? palette.ctaInk : palette.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSel ? palette.ctaStart : palette.recessed)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isSel ? palette.ctaStart : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

public struct UpdateCheckSection: View {
    public let channel: UpdateChannel
    public let state: MobileUpdateCheckState
    public let palette: DingPinMobilePalette
    public let onSelectChannel: (UpdateChannel) -> Void
    public let onCheck: () -> Void
    public let onVersionTap: () -> Void

    @Environment(\.openURL) private var openURL
    private let l10n = L10nStore.shared

    public init(
        channel: UpdateChannel,
        state: MobileUpdateCheckState,
        palette: DingPinMobilePalette,
        onSelectChannel: @escaping (UpdateChannel) -> Void,
        onCheck: @escaping () -> Void,
        onVersionTap: @escaping () -> Void = {}
    ) {
        self.channel = channel
        self.state = state
        self.palette = palette
        self.onSelectChannel = onSelectChannel
        self.onCheck = onCheck
        self.onVersionTap = onVersionTap
    }

    public var body: some View {
        let isChecking: Bool = {
            if case .checking = state { return true }
            return false
        }()

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(l10n.t("update.section_title"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Button(action: onVersionTap) {
                    Text(l10n.f("update.current_version", AppUpdateService.currentVersion))
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .truncationMode(.tail)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                ForEach(UpdateChannel.allCases, id: \.self) { candidate in
                    let isSel = (candidate == channel)
                    let labelKey = (candidate == .beta) ? "update.channel_beta" : "update.channel_stable"
                    Button {
                        if !isChecking {
                            onSelectChannel(candidate)
                        }
                    } label: {
                        Text(l10n.t(labelKey))
                            .font(.caption.weight(isSel ? .bold : .medium))
                            .foregroundStyle(isSel ? palette.ctaInk : palette.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSel ? palette.ctaStart : palette.recessed)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isSel ? palette.ctaStart : palette.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                Button(action: onCheck) {
                    HStack(spacing: 6) {
                        if isChecking {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(l10n.t(isChecking ? "update.checking" : "update.check_button"))
                            .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isChecking)

                if case .available(let release) = state,
                   let targetURL = URL(string: release.downloadURL) {
                    Button {
                        openURL(targetURL)
                    } label: {
                        Text(l10n.t("update.now"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.azure)
                }
            }

            switch state {
            case .idle, .checking:
                EmptyView()
            case .upToDate(let current):
                Text(l10n.f("update.up_to_date", current))
                    .font(.caption)
                    .foregroundStyle(palette.emerald)
            case .available(let release):
                Text(l10n.f("update.available", "v\(release.version)"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.azure)
            case .failed(let error):
                Text(l10n.t(error))
                    .font(.caption)
                    .foregroundStyle(palette.vermilion)
            }

            Button {
                openURL(AppUpdateService.releasesPageURL)
            } label: {
                Text(l10n.t("update.open_releases"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.azure)
            }
            .buttonStyle(.plain)
        }
    }
}

// MarkdownPlainText moved to Core/DingPinLinkModels.swift so non-UI replay tests also share it.

enum MobileMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case codeBlock(language: String, code: String)
    case table(headers: [String], rows: [[String]])
    case quote(text: String)
    case bullet(text: String)
    case numbered(index: String, text: String)
    case divider
    case paragraph(text: String)
}

struct MobileMarkdownView: View {
    let markdown: String
    let palette: DingPinMobilePalette
    var collapsible: Bool = false
    var collapsedBlockLimit: Int = 5
    var onCopyCode: ((String) -> Void)? = nil

    @State private var expanded = false

    private var allBlocks: [MobileMarkdownBlock] {
        Self.parseBlocks(markdown)
    }

    private var needsCollapse: Bool {
        collapsible && (allBlocks.count > collapsedBlockLimit || markdown.count > 420)
    }

    private var visibleBlocks: [MobileMarkdownBlock] {
        guard needsCollapse, !expanded else { return allBlocks }
        let sliced = Array(allBlocks.prefix(collapsedBlockLimit))
        if sliced.count == 1 {
            return sliced.map { block in
                switch block {
                case let .paragraph(text) where text.count > 360:
                    return .paragraph(text: String(text.prefix(360)) + "…")
                case let .codeBlock(lang, code):
                    let lines = code.components(separatedBy: "\n")
                    if lines.count > 8 {
                        return .codeBlock(language: lang, code: lines.prefix(8).joined(separator: "\n") + "\n…")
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
                    HStack(spacing: 4) {
                        Text(expanded ? "收起" : "展开全文")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.azure)
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func renderBlock(_ block: MobileMarkdownBlock) -> some View {
        switch block {
        case let .heading(level, text):
            inlineText(text)
                .font(.system(size: level == 1 ? 17 : level == 2 ? 16 : 15, weight: .bold))
                .foregroundStyle(palette.ink)
                .padding(.top, level <= 2 ? 3 : 1)

        case let .codeBlock(language, code):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(language.isEmpty ? "code" : language)
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(palette.muted)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = code
                        onCopyCode?(code)
                    } label: {
                        Label("复制", systemImage: "doc.on.doc")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.border.opacity(0.45))

                ScrollView(.horizontal, showsIndicators: true) {
                    Text(verbatim: code)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(palette.ink)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(palette.recessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.8)
            )

        case let .table(headers, rows):
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    if !headers.isEmpty {
                        HStack(spacing: 0) {
                            ForEach(Array(headers.enumerated()), id: \.offset) { col, cell in
                                inlineText(cell)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .frame(minWidth: 70, alignment: .leading)
                                    .overlay(alignment: .trailing) {
                                        if col < headers.count - 1 {
                                            Rectangle().fill(palette.border).frame(width: 0.6)
                                        }
                                    }
                            }
                        }
                        .background(palette.recessed)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        Rectangle().fill(palette.border).frame(height: 0.6)
                        HStack(spacing: 0) {
                            ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                                inlineText(cell)
                                    .font(.caption)
                                    .foregroundStyle(palette.ink)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .frame(minWidth: 70, alignment: .leading)
                                    .overlay(alignment: .trailing) {
                                        if col < row.count - 1 {
                                            Rectangle().fill(palette.border).frame(width: 0.6)
                                        }
                                    }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 0.8)
                )
            }

        case let .quote(text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.azure.opacity(0.8))
                    .frame(width: 2.5)
                inlineText(text)
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
                    .lineSpacing(3)
            }

        case let .bullet(text):
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.body.weight(.bold))
                    .foregroundStyle(palette.muted)
                inlineText(text)
                    .font(.body)
                    .foregroundStyle(palette.ink)
                    .lineSpacing(3.5)
            }

        case let .numbered(index, text):
            HStack(alignment: .top, spacing: 6) {
                Text(index + ".")
                    .font(.subheadline.monospaced().weight(.semibold))
                    .foregroundStyle(palette.muted)
                inlineText(text)
                    .font(.body)
                    .foregroundStyle(palette.ink)
                    .lineSpacing(3.5)
            }

        case .divider:
            Rectangle().fill(palette.border).frame(height: 0.7).padding(.vertical, 2)

        case let .paragraph(text):
            inlineText(text)
                .font(.body)
                .foregroundStyle(palette.ink)
                .lineSpacing(4)
                .lineLimit(needsCollapse && !expanded && visibleBlocks.count == 1 ? 6 : nil)
        }
    }

    private func inlineText(_ source: String) -> Text {
        if let attr = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attr)
        }
        return Text(source)
    }

    private static func parseBlocks(_ markdown: String) -> [MobileMarkdownBlock] {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var result: [MobileMarkdownBlock] = []
        var i = 0
        var para: [String] = []

        func flush() {
            guard !para.isEmpty else { return }
            result.append(.paragraph(text: para.joined(separator: "\n")))
            para.removeAll(keepingCapacity: true)
        }

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flush()
                i += 1
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                result.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }
            if i + 1 < lines.count, trimmed.contains("|"), isTableDivider(lines[i + 1]) {
                flush()
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrim.isEmpty || !rowTrim.contains("|") || rowTrim.hasPrefix("```") { break }
                    var cells = splitTableRow(rowTrim)
                    while cells.count < headers.count { cells.append("") }
                    if cells.count > headers.count && !headers.isEmpty { cells = Array(cells.prefix(headers.count)) }
                    rows.append(cells)
                    i += 1
                }
                result.append(.table(headers: headers, rows: rows))
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flush()
                result.append(.divider)
                i += 1
                continue
            }
            if let (lvl, text) = parseHeading(trimmed) {
                flush()
                result.append(.heading(level: lvl, text: text))
                i += 1
                continue
            }
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flush()
                var quotes: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    if qt.hasPrefix("> ") { quotes.append(String(qt.dropFirst(2))); i += 1 }
                    else if qt == ">" { i += 1 }
                    else { break }
                }
                result.append(.quote(text: quotes.joined(separator: "\n")))
                continue
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flush()
                result.append(.bullet(text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }
            if let (num, rest) = parseNumbered(trimmed) {
                flush()
                result.append(.numbered(index: num, text: rest))
                i += 1
                continue
            }
            para.append(trimmed)
            i += 1
        }
        flush()
        return result
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var lvl = 0
        for ch in line {
            if ch == "#" { lvl += 1 } else { break }
        }
        guard (1...4).contains(lvl), line.count > lvl else { return nil }
        let idx = line.index(line.startIndex, offsetBy: lvl)
        guard line[idx] == " " else { return nil }
        let rest = String(line[line.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : (lvl, rest)
    }

    private static func parseNumbered(_ line: String) -> (String, String)? {
        guard let dot = line.range(of: ". "), dot.lowerBound > line.startIndex else { return nil }
        let pfx = String(line[..<dot.lowerBound])
        guard pfx.count <= 3, pfx.allSatisfy(\.isNumber) else { return nil }
        let rest = String(line[dot.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : (pfx, rest)
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        guard trimmed.unicodeScalars.allSatisfy(CharacterSet(charactersIn: "|-: \t").contains) else { return false }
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
