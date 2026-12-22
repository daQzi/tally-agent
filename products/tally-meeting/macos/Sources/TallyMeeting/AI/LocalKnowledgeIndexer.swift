import TallyMeetingCore
import TallySharedUI
import Foundation
import PDFKit

public enum KnowledgeImportError: Error, LocalizedError, Sendable {
    case unreadableFile(String)
    case emptyContent(String)

    public var errorDescription: String? {
        switch self {
        case let .unreadableFile(name):
            return "无法读取文件「\(name)」，请确认文件编码或权限。"
        case let .emptyContent(name):
            return "文件「\(name)」未提取到可用文本内容（若为扫描版 PDF 需先做 OCR）。"
        }
    }
}

/// 将本地 Markdown / 文本 / 代码 / PDF 文件或粘贴片段导入到 SQLite FTS5 知识库
public enum LocalKnowledgeIndexer {
    public static func importFile(at url: URL, into store: LocalKnowledgeFTSStore) throws -> KnowledgeSourceRecord {
        let ext = url.pathExtension.lowercased()
        let rawText: String
        let kind: String

        if ext == "pdf" {
            kind = "pdf"
            guard let pdf = PDFDocument(url: url) else {
                throw KnowledgeImportError.unreadableFile(url.lastPathComponent)
            }
            var pages: [String] = []
            for idx in 0..<pdf.pageCount {
                if let pageText = pdf.page(at: idx)?.string,
                   !pageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pages.append("## 第 \(idx + 1) 页\n\(pageText)")
                }
            }
            rawText = pages.joined(separator: "\n\n")
        } else {
            kind = ext.isEmpty ? "text" : ext
            let data = try Data(contentsOf: url)
            if let utf8 = String(data: data, encoding: .utf8) {
                rawText = utf8
            } else if let utf16 = String(data: data, encoding: .utf16) {
                rawText = utf16
            } else {
                throw KnowledgeImportError.unreadableFile(url.lastPathComponent)
            }
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw KnowledgeImportError.emptyContent(url.lastPathComponent)
        }

        let title = url.deletingPathExtension().lastPathComponent
        return try store.upsertKnowledgeSource(
            title: title.isEmpty ? url.lastPathComponent : title,
            kind: kind,
            filePath: url.path,
            rawText: trimmed
        )
    }

    public static func importPastedNote(title: String, content: String, into store: LocalKnowledgeFTSStore) throws -> KnowledgeSourceRecord {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanContent.isEmpty else {
            throw KnowledgeImportError.emptyContent(cleanTitle.isEmpty ? "粘贴笔记" : cleanTitle)
        }
        return try store.upsertKnowledgeSource(
            title: cleanTitle.isEmpty ? "随手备忘" : cleanTitle,
            kind: "note",
            filePath: "inline-note",
            rawText: cleanContent
        )
    }
}
