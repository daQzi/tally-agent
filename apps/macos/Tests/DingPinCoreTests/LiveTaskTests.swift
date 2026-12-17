import DingPinCore
import Foundation
import Testing

@Suite("Live workspace")
struct LiveTaskTests {
    @Test func fileLookupIsScopedAndFresh() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("src")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = folder.appendingPathComponent("Order.java")
        let other = root.appendingPathComponent("other.java")
        try "first\nsubmitOrder".write(to: file, atomically: true, encoding: .utf8)
        try "outside".write(to: other, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("alias.java"), withDestinationURL: other)
        let files = WorkspaceFiles([folder])
        let result = files.lookup("search", args: ["query": .string("submitOrder")]).contentText
        #expect(result.contains("0/Order.java:2"))
        try "first\nupdated".write(to: file, atomically: true, encoding: .utf8)
        #expect(files.lookup("read", args: ["path": .string("0/Order.java"), "line": .number(2)]).contentText.contains("2: updated"))
        for path in ["0/../other.java", "0/alias.java", "1/Order.java"] {
            #expect(files.lookup("read", args: ["path": .string(path)]).isError)
        }
        #expect(!files.lookup("search", args: ["query": .string("outside")]).contentText.contains("outside"))
    }

    @Test func scopeBeforeRanking() throws {
        let store = try LocalKnowledgeFTSStore(inMemory: true)
        for i in 0...8 {
            _ = try store.upsertKnowledgeSource(id: String(i), title: "订单", kind: "text", filePath: "", rawText: "重复提交 requestId \(i)")
        }
        #expect(try store.searchKnowledge(query: "重复提交", limit: 1, sourceIDs: ["8"]).first?.sourceId == "8")
        #expect(try store.searchKnowledge(query: "requestId", sourceIDs: []).isEmpty)
    }

    @Test func onlyRemoteQuestionsOrNames() {
        var entry = TranscriptEntry(elapsedSeconds: 2, speaker: .window, text: "小陈，你们怎么处理重复订单？", isFinal: true)
        #expect(ReplyTrigger.question.matches(entry, name: ""))
        #expect(ReplyTrigger.name.matches(entry, name: "小陈"))
        #expect(!ReplyTrigger.name.matches(entry, name: ""))
        entry.isFinal = false
        #expect(!ReplyTrigger.question.matches(entry, name: ""))
        #expect(!ReplyTrigger.question.matches(TranscriptEntry(elapsedSeconds: 1, speaker: .mic, text: "我来吗？", isFinal: true), name: ""))
    }

    @Test func keywordMustDisappearBeforeNextAlert() {
        var engine = WatchRuleEngine()
        var cfg = WatchRuleConfig(keyword: "FAILED")
        cfg.enableLocalDefaults()
        #expect(!cfg.aiVision.isEnabled)
        let id = UUID()
        let samples = ["FAILED", "FAILED", "", "done", "FAILED", "ok", "ok", "FAILED"]
        let fired = samples.enumerated().compactMap { i, text in
            engine.evaluateL2(ocrText: text, redRatio: 0, pinID: id, pinTitle: "Task", timestamp: Date(timeIntervalSince1970: Double(i * 50)), config: cfg).alerts.isEmpty ? nil : i
        }
        #expect(fired == [0, 7])
    }
}
