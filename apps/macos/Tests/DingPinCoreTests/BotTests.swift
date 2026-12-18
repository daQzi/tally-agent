import Testing
import Foundation
import CoreText
import CoreVideo
import CoreGraphics
import ImageIO
@testable import DingPinCore

@Suite("Assistant contracts")
struct BotTests {
    @Test func visionReaderFailureRetriesWithoutExposingAnUncheckedFrame() throws {
        let failure = NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
        var attempts: [Bool] = []
        let text = try BotFrame.recognize { compatibility in
            attempts.append(compatibility)
            guard compatibility else { throw failure }
            return "Tests passed"
        }
        #expect(text == "Tests passed" && attempts == [false, true])
        #expect(throws: BotFrame.RecognitionUnavailable.self) {
            try BotFrame.recognize { _ in throw failure }
        }
        #expect(throws: CancellationError.self) {
            try BotFrame.recognize { _ in throw CancellationError() }
        }
    }

    @Test func mobilePresetsAreWindowScopedAndLocal() throws {
        let fallback = try #require(BotProfile.phoneQuickStart(bundle: "app.flclash", name: "FlClash"))
        #expect(fallback.ready && fallback.local && fallback.share && fallback.apps == ["app.flclash"])
        #expect(fallback.screen && !fallback.audio && !fallback.mic && !fallback.pictures && fallback.documents.isEmpty)
        var engine = BotSignals()
        #expect(engine.check(profile: fallback, rows: [], text: "已连接 01:01").isEmpty)
        #expect(engine.check(profile: fallback, rows: [], text: "已连接 01:02").isEmpty)
        #expect(engine.check(profile: fallback, rows: [], text: "连接失败 01:03").count == 1)
        #expect(engine.check(profile: fallback, rows: [], text: "连接失败 01:04").isEmpty)
        #expect(BotProfile.phoneQuickStart(bundle: "com.openai.codex", name: "Codex")?.templateID == "coding")
        #expect(BotProfile.phoneQuickStart(bundle: "com.tencent.xinWeChat", name: "微信")?.templateID == "messages")
        #expect(BotProfile.phoneQuickStart(bundle: "zoom.us", name: "Zoom")?.audio == false)
        let custom = try #require(BotProfile.phoneQuickStart(bundle: "com.google.Chrome", name: "Chrome", keyword: "售罄，已结束"))
        #expect(custom.keywords == ["售罄", "已结束"])
        #expect(BotProfile.phoneQuickStart(bundle: "app", name: "app", keyword: ",,") == nil)
    }

    @Test func protectedCodingFramesDoNotForwardSensitiveLines() throws {
        let coding = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "coding" }))
        let text = "git checkout main\n测试登录流程\nBuild failed · 私人内容"
        let rows = [BotSignals.Row("修复登录", unread: true), BotSignals.Row("文档", unread: true)]
        let frame = BotFrame(text: text, rows: rows, jpeg: Data([1]), grid: [], signature: 1)
        #expect(BotFrame.exposure(text: text, profile: coding) == .signalsOnly)
        let safe = frame.localSignals(for: coding)
        #expect(safe.text == "Build failed")
        #expect(safe.rows.map(\.title) == ["文档"])
        #expect(BotFrame.exposure(text: String(repeating: "正文", count: 200) + "验证码", profile: coding) == .hidden)
        #expect(BotFrame.exposure(text: "Enter your password", profile: coding) == .hidden)
        #expect(BotFrame.exposure(text: "Tests passed", profile: coding) == .normal)
        var signals = BotSignals()
        _ = signals.check(profile: coding, rows: [.init("文档", unread: false)], text: "")
        let events = signals.check(profile: coding, rows: safe.rows, text: safe.text)
        #expect(events.contains("会话有新动态 · 文档"))
        #expect(events.contains("Build failed"))
        #expect(!events.joined().contains("私人内容"))
    }
    @Test func mentionsTakePriorityWithoutConsumingMessagesOrAddresses() throws {
        let profiles = BotTemplate.catalog.map(BotProfile.init)
        let meeting = try #require(BotMention("@会议纪要 请记下今天的决定")?.resolve(profiles))
        #expect(meeting.profile.templateID == "meeting")
        #expect(meeting.text == "请记下今天的决定")
        let coding = try #require(BotMention("帮我关注 ＠codex：失败才提醒")?.resolve(profiles))
        #expect(coding.profile.templateID == "coding" && coding.text == "帮我关注 失败才提醒")
        var custom = meeting.profile; custom.name = "项目 A 会议"; custom.model = "local"
        #expect(BotMention("@项目 A 会议")?.resolve([custom]+profiles)?.profile == custom)
        #expect(BotMention("有人 @我 提醒我")?.resolve(profiles) == nil)
        #expect(BotMention("user@codex") == nil)
        #expect(BotMention("@CodexCloud")?.resolve(profiles) == nil)
    }
    @Test func templates() throws {
        let items = BotTemplate.catalog
        #expect(Set(items.map(\.id)).count == 18)
        for item in items {
            let profile = BotProfile(item)
            #expect(!profile.share && !profile.mic && profile.apps.isEmpty)
            #expect(try JSONDecoder().decode(BotProfile.self, from: JSONEncoder().encode(profile)) == profile)
        }
    }
    @Test func quickScenesAndProtectedStatusLines() throws {
        let examples = [("com.tencent.xinWeChat", "微信", "messages"), ("com.openai.codex", "Codex", "coding"),
                        ("com.tencent.wemeet", "腾讯会议", "meeting"), ("com.apple.Safari", "Safari", "page"),
                        ("com.colliderli.iina", "IINA", "course")]
        for (bundle, name, scene) in examples {
            let choices = BotTemplate.scenes(bundle: bundle, name: name)
            #expect(choices.first == scene)
            #expect(Set(choices).isSubset(of: Set(BotTemplate.catalog.map(\.id))))
        }
        let coding = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "coding" }))
        let frame = BotFrame(text: "git checkout main\n刚刚用最新的包发现关注 执行失败了如图五\n测试通过了吗？\n执行失败：私有文件", rows: [], jpeg: nil, grid: [], signature: 1)
        #expect(frame.localSignals(for: coding).text == "执行失败")
        #expect(!BotFocus("只等确认").allows("任务完成"))
        #expect(BotFocus("只等确认").allows("Approval required"))
    }
    @Test func sharedBotReplays() throws {
        struct Sample: Decodable {
            let template, keyword, focus: String
            let frames, alerts: [String]
        }
        let url = URL(fileURLWithPath: #filePath + "/../../../../../shared/bots/replays.json").standardizedFileURL
        for sample in try JSONDecoder().decode([Sample].self, from: Data(contentsOf: url)) {
            var p = BotProfile(try #require(BotTemplate.catalog.first { $0.id == sample.template }))
            p.keyword = sample.keyword
            var signals = BotSignals()
            let focus = BotFocus(sample.focus)
            let observed = sample.frames.flatMap { signals.check(profile: p, rows: [], text: $0) }.filter(focus.allows)
            #expect(observed == sample.alerts)
        }
    }
    @Test func rowsAndScrolling() throws {
        let p = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "coding" }))
        var engine = BotSignals()
        func changes(_ rows: [BotSignals.Row]) -> [String] { engine.check(profile: p, rows: rows, text: "") }
        #expect(changes([.init("A", unread: true), .init("B", unread: false)]).isEmpty)
        #expect(changes([.init("C", unread: true), .init("B", unread: true)] ) == ["会话有新动态 · B"])
        #expect(changes([.init("B", unread: true), .init("C", unread: true)]).isEmpty)
        #expect(changes([.init("D", unread: false), .init("D", unread: true)]).isEmpty)
        #expect(changes([.init("D", unread: true)]).isEmpty)
    }
    @Test func thresholdAndRecovery() throws {
        var p = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "metric" }))
        p.threshold = "5"; p.keyword = "错误率"
        var engine = BotSignals()
        for (reading, expected) in [("5",0),("5.1",1),("7",0),("--",0),("3",1)] {
            #expect(engine.check(profile: p, rows: [], text: "订单 1234\n错误率 \(reading)%").count == expected)
        }
    }
    @Test func explicitFocusOnlyNarrowsNotifications() {
        let focus = BotFocus("只在构建失败时提醒")
        #expect(focus.allows("BUILD FAILED"))
        #expect(!focus.allows("BUILD SUCCEEDED"))
        #expect(!focus.allows("会话有新动态 · 修复构建失败"))
        #expect(BotFocus("只关注审批或失败").allows("需要你确认"))
        #expect(BotFocus("只看会话").allows("会话有新动态 · 示例"))
    }
    @Test func localMessagesAreScopedToOneWindow() throws {
        var p = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "messages" }))
        p.keyword = "小陈"
        var a = BotSignals(), b = BotSignals()
        let existing = "小陈，辛苦了", next = "小陈，麻烦处理退款"
        #expect(a.check(profile: p, rows: [], text: existing).isEmpty)
        #expect(b.check(profile: p, rows: [], text: next).isEmpty)
        #expect(a.check(profile: p, rows: [], text: existing + "\n" + next) == [next])
        #expect(a.check(profile: p, rows: [], text: next + "\n" + existing).isEmpty)
    }
    @Test func localCodingAlertsDoNotBecomeNotes() throws {
        var file = BotArtifact(title: "AI 编程监督员", app: "Codex")
        let coding = try #require(BotProfile.phoneQuickStart(bundle: "com.openai.codex", name: "Codex"))
        file.recipe = coding
        let alert = ObservationEvent(source: "构建任务", text: "执行失败", pinID: UUID(), handled: true)
        file.events = [alert]
        let restored = try JSONDecoder().decode(BotArtifact.self, from: JSONEncoder().encode(file))
        #expect(restored.noteSection == nil)
        #expect(restored.exportTitle == "导出记录")
        #expect(restored.events.first?.text == "执行失败")
        #expect(restored.markdown.contains("窗口提醒：「执行失败」"))
        var current = alert
        current.isWindowText = true
        #expect(current.displayText == "窗口文字：「执行失败」")
        current.isWindowText = false
        #expect(current.displayText == "执行失败")
        _ = file.clearViewed([alert.id])
        #expect(file.noteSection == nil)
        file.events.append(ObservationEvent(source: "构建任务", text: "截图", image: "shot.jpg"))
        #expect(file.noteSection == .frames)
        file.notes = "测试情况 [#1]"
        #expect(file.noteSection == .notes)
        #expect(file.noteSource(file.notes)?.id == alert.id)
        file.notes = ""
        file.events = []
        file.recipe = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "meeting" }))
        #expect(file.noteSection == .notes)
        file.recipe = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "interview" }))
        #expect(file.noteSection == .review)
    }

    @Test func protectedLabelsDoNotRepeatTheSameCodingAlert() throws {
        let coding = try #require(BotProfile.phoneQuickStart(bundle: "com.openai.codex", name: "Codex"))
        var signals = BotSignals()
        let full = "执行失败：编译返回 1"
        #expect(signals.check(profile: coding, rows: [], text: full).isEmpty)
        #expect(signals.check(profile: coding, rows: [], text: "执行失败", signalsOnly: true).isEmpty)
        #expect(signals.check(profile: coding, rows: [], text: "执行失败\n需要确认", signalsOnly: true) == ["需要确认"])
        #expect(signals.check(profile: coding, rows: [], text: full).isEmpty)
        let next = "执行失败：另一个构建返回 2"
        #expect(signals.check(profile: coding, rows: [], text: next) == [next])
    }

    @Test func portableNotesPreserveTimeAndLocalImages() throws {
        var file = BotArtifact(title: "会议纪要", app: "会议")
        file.events = [ObservationEvent(source: "演示", text: "截图", image: "slide.jpg", at: Date(timeIntervalSince1970: 10)),
                       ObservationEvent(source: "声音", text: "先看预算", at: Date(timeIntervalSince1970: 5))]
        let decoded = try JSONDecoder().decode(BotArtifact.self, from: JSONEncoder().encode(file))
        #expect(decoded.noteSource("待办：核对预算 [#2]")?.text == "先看预算")
        #expect(decoded.noteSource("没有这个来源 [#3]") == nil)
        #expect(decoded.noteSource("没有这个来源 [#0]") == nil)
        let markdown = decoded.markdown
        let speech = try #require(markdown.range(of: "先看预算"))
        let image = try #require(markdown.range(of: "![关键画面](slide.jpg)"))
        #expect(speech.lowerBound < image.lowerBound)
    }
    @Test func visitingOneWindowKeepsOtherAndIncomingAlerts() throws {
        let a = UUID(), b = UUID()
        var file = BotArtifact(title: "并行会话", app: "Codex")
        let first = ObservationEvent(source: "A", text: "需要确认", pinID: a, handled: false)
        let other = ObservationEvent(source: "B", text: "构建失败", pinID: b, handled: false)
        file.events = [first, other]
        let receipt = try #require(file.alertForVisit(pin: a))
        #expect(file.alertForVisit(pin: b, event: receipt.id) == nil)
        let incoming = ObservationEvent(source: "A", text: "另一个会话有新动态", pinID: a, handled: false)
        file.events.append(incoming)
        #expect(file.alertForVisit(pin: a, event: receipt.id)?.id == first.id)
        file.handle(receipt.id, done: true)
        #expect(file.alertForVisit(pin: a, event: receipt.id) == nil)
        #expect(file.alertForVisit(pin: a)?.id == incoming.id)
        #expect(file.pending.map(\.id) == [other.id, incoming.id])
    }
    @Test func batchReadLeavesNewRemindersAndEvidenceAlone() {
        var file = BotArtifact(title: "页面变化助手", app: "Chrome")
        let old = ObservationEvent(source: "商品", text: "有货", handled: false)
        let evidence = ObservationEvent(source: "商品", text: "截图")
        let incoming = ObservationEvent(source: "预约", text: "可预约", handled: false)
        file.events = [old, evidence, incoming]
        let changed = file.markViewed([old.id, evidence.id, UUID()])
        #expect(changed == [old.id])
        #expect(file.events[1].handled == nil)
        #expect(file.pending.map(\.id) == [incoming.id])
        #expect(file.clearViewed([old.id, evidence.id, incoming.id]) == [old.id])
        #expect(file.pending.map(\.id) == [incoming.id])
        #expect(file.events.allSatisfy { $0.handled != true })
        #expect(file.noteSource("原始证据 [#1]")?.id == old.id)
        #expect(file.noteSource("新提醒 [#3]")?.id == incoming.id)
    }
    @Test func pendingIsDurableAndScoped() throws {
        let a = UUID(), b = UUID(), now = Date()
        var file = BotArtifact(title: "两个窗口", app: "Codex")
        let text = ObservationEvent(source: "A", text: "需要确认", at: now, pinID: a, handled: false)
        let other = ObservationEvent(source: "B", text: "失败", image: "b.jpg", at: now, pinID: b, handled: false)
        let older = ObservationEvent(source: "A", text: "过早", image: "old.jpg", at: now.addingTimeInterval(-45), pinID: a)
        file.events = [older, text, other]
        #expect(file.nearbyFrame(for: text) == nil)
        let ignored = file.handle(older.id, done: true)
        let handled = file.handle(text.id, done: true)
        let repeated = file.handle(text.id, done: true)
        #expect(!ignored && handled && !repeated)
        var restored = try JSONDecoder().decode(BotArtifact.self, from: JSONEncoder().encode(file))
        #expect(restored.pending.map(\.id) == [other.id])
        let undone = restored.handle(text.id, done: false)
        #expect(undone)
        #expect(restored.pending.count == 2)
    }
    @Test func customBotDoesNotCarryAuthorization() throws {
        var p = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "region" }))
        p.keyword = "催一下，今天能好"; p.share = true; p.apps = ["app"]; p.documents = ["notes"]; p.mic = true
        let copy = p.reusableCopy
        #expect(copy.id != p.id && !copy.share && !copy.mic && copy.apps.isEmpty && copy.documents.isEmpty)
        var signals = BotSignals()
        #expect(signals.check(profile: copy, rows: [], text: "催一下").isEmpty)
        #expect(signals.check(profile: copy, rows: [], text: "催一下\n今天能好吗") == ["今天能好吗"])
        #expect(signals.check(profile: copy, rows: [], text: "今天能好吗").isEmpty)
        #expect(!BotFocus("只提醒失败或确认").allows("会话有新动态 · 测试失败"))
    }
    @Test func smallBlueDot() throws {
        var frame: CVPixelBuffer?
        CVPixelBufferCreate(nil, 2920, 1746, kCVPixelFormatType_32BGRA, nil, &frame)
        let buffer = try #require(frame)
        CVPixelBufferLockBaseAddress(buffer, [])
        let raw = try #require(CVPixelBufferGetBaseAddress(buffer))
        let context = try #require(CGContext(data: raw, width: 2920, height: 1746, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0,y: 0,width: 2920,height: 1746))
        context.setFillColor(red: 0.2,green: 0.6,blue: 1,alpha: 1); context.fillEllipse(in: CGRect(x: 689,y: 494,width: 16,height: 16))
        if let path = ProcessInfo.processInfo.environment["TALLY_SAMPLE"], let data = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,nil), let image = CGImageSourceCreateImageAtIndex(data,0,nil) { context.draw(image, in: .init(x: 0,y: 0,width: 2920,height: 1746)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let probe = try #require(BotFrameProbe(buffer, area: CGRect(x: 0,y: 0,width: 1,height: 1), list: true))
        #expect(probe.dots.contains { abs($0.x - 697) < 3 && abs($0.y - 1244) < 3 })
        if ProcessInfo.processInfo.environment["TALLY_SAMPLE"] != nil {
            let profile = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "coding" }))
            let actual = try #require(try BotFrame.read(buffer, profile: profile, previous: nil))
            let titles = actual.rows.filter(\.unread).map(\.title)
            #expect(titles.count == 1)
            #expect(titles.first?.contains("one-api / 审查 file-prep-service") == true)
        }
    }

    @Test func persistentChannelsReuseAcrossRestartsWhileEpisodicSessionsAlwaysFork() throws {
        // 1. Group 0/1 templates are persistent; Group 2 templates are episodic.
        for template in BotTemplate.catalog {
            #expect(template.isPersistent == (template.group != 2))
        }

        let codingTemplate = try #require(BotTemplate.catalog.first { $0.id == "coding" })
        let meetingTemplate = try #require(BotTemplate.catalog.first { $0.id == "meeting" })
        var codingRecipe = BotProfile(codingTemplate)
        codingRecipe.apps = ["com.openai.codex"]

        var artifact = BotArtifact(title: codingTemplate.name, app: "Codex", bundleID: "com.openai.codex")
        artifact.recipe = codingRecipe
        artifact.focus = ""

        #expect(artifact.isPersistent)
        #expect(!artifact.isExplicitlyArchived)
        #expect(artifact.canReuseForWatch(
            bundleID: "com.openai.codex",
            appName: "Codex",
            templateID: "coding",
            focus: codingTemplate.purpose,
            project: "",
            templatePurpose: codingTemplate.purpose
        ))
        // Custom focus or project isolates a new session
        #expect(!artifact.canReuseForWatch(
            bundleID: "com.openai.codex",
            appName: "Codex",
            templateID: "coding",
            focus: "只看测试失败",
            project: "",
            templatePurpose: codingTemplate.purpose
        ))
        #expect(!artifact.canReuseForWatch(
            bundleID: "com.openai.codex",
            appName: "Codex",
            templateID: "coding",
            focus: "",
            project: "one-api",
            templatePurpose: codingTemplate.purpose
        ))

        // Matching custom focus + matching project DOES reuse
        artifact.focus = "只看测试失败"
        artifact.project = "one-api"
        #expect(artifact.canReuseForWatch(
            bundleID: "com.openai.codex",
            appName: "Codex",
            templateID: "coding",
            focus: "  只看测试失败  ",
            project: "one-api",
            templatePurpose: codingTemplate.purpose
        ))

        // Explicit archive stops reuse
        artifact.archived = true
        #expect(artifact.isExplicitlyArchived)
        #expect(!artifact.canReuseForWatch(
            bundleID: "com.openai.codex",
            appName: "Codex",
            templateID: "coding",
            focus: "只看测试失败",
            project: "one-api",
            templatePurpose: codingTemplate.purpose
        ))

        // Legacy artifact without bundleID falls back to app name
        var legacyArtifact = BotArtifact(title: codingTemplate.name, app: "Codex")
        legacyArtifact.recipe = codingRecipe.reusableCopy
        #expect(legacyArtifact.effectiveBundleID == nil)
        #expect(legacyArtifact.canReuseForWatch(
            bundleID: "com.openai.codex",
            appName: "Codex",
            templateID: "coding",
            focus: "",
            project: "",
            templatePurpose: codingTemplate.purpose
        ))

        // Episodic template never reuses
        var meetingArtifact = BotArtifact(title: meetingTemplate.name, app: "Zoom", bundleID: "us.zoom.xos")
        meetingArtifact.recipe = BotProfile(meetingTemplate)
        #expect(!meetingArtifact.isPersistent)
        #expect(!meetingArtifact.canReuseForWatch(
            bundleID: "us.zoom.xos",
            appName: "Zoom",
            templateID: "meeting",
            focus: "",
            project: "",
            templatePurpose: meetingTemplate.purpose
        ))
    }

    @Test func persistentHistoryTrimKeepsUnreadAlertsAndGroupingTracksExchanges() throws {
        let codingTemplate = try #require(BotTemplate.catalog.first { $0.id == "coding" })
        var file = BotArtifact(title: codingTemplate.name, app: "Codex", bundleID: "com.openai.codex")
        file.recipe = BotProfile(codingTemplate)

        let unreadOld = ObservationEvent(source: "Codex", text: "unread-1", handled: false)
        let read1 = ObservationEvent(source: "Codex", text: "read-1", handled: true)
        let read2 = ObservationEvent(source: "Codex", text: "read-2", handled: true)
        let read3 = ObservationEvent(source: "Codex", text: "read-3", handled: true)
        let unreadNew = ObservationEvent(source: "Codex", text: "unread-2", handled: false)
        file.events = [unreadOld, read1, read2, read3, unreadNew]

        file.trimPersistentHistoryIfNeeded(limit: 3)
        #expect(file.events.count == 3)
        #expect(file.events.map(\.text) == ["unread-1", "read-3", "unread-2"])

        // Artifacts with notes do not drop events
        file.notes = "# Notes"
        file.events.append(ObservationEvent(source: "Codex", text: "read-4", handled: true))
        file.trimPersistentHistoryIfNeeded(limit: 2)
        #expect(file.events.count == 4)

        // Exchange timestamp advances latestActivity(for:)
        let later = Date().addingTimeInterval(3600)
        file.exchanges.append(BotExchange(question: "如何修复？", response: "重新运行", model: "codex", at: later))
        #expect(BotConversationGrouping.latestActivity(for: file) == later)
    }

    private func makeWhiteBGRAPixelBuffer(width: Int = 1280, height: Int = 720, draw: (CGContext) -> Void) throws -> CVPixelBuffer {
        var frame: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &frame)
        let buffer = try #require(frame)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let raw = try #require(CVPixelBufferGetBaseAddress(buffer))
        let ctx = try #require(CGContext(
            data: raw,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(ctx)
        return buffer
    }

    private func drawBlackText(_ text: String, in ctx: CGContext, at origin: CGPoint, fontSize: CGFloat = 32) {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attributed)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = origin
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    @Test func frameProbeClassifyChangeDistinguishesJitterFromMeaningfulEdits() throws {
        let fullArea = CGRect(x: 0, y: 0, width: 1, height: 1)
        let buf0 = try makeWhiteBGRAPixelBuffer { _ in }
        let probe0 = try #require(BotFrameProbe(buf0, area: fullArea, list: true))

        #expect(BotFrameProbe.classifyChange(
            previousSignature: probe0.signature,
            previousGrid: probe0.grid,
            previousDots: probe0.dots,
            current: probe0,
            strictPixelGate: false
        ) == .unchanged)

        // Single tiny cursor blink hitting dense stride (x=90, y=70) without moving blue dots
        let buf1 = try makeWhiteBGRAPixelBuffer { ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 88, y: 720 - 78, width: 8, height: 8))
        }
        let probe1 = try #require(BotFrameProbe(buf1, area: fullArea, list: true))
        #expect(probe1.signature != probe0.signature)
        #expect(BotFrameProbe.classifyChange(
            previousSignature: probe0.signature,
            previousGrid: probe0.grid,
            previousDots: probe0.dots,
            current: probe1,
            strictPixelGate: false
        ) == .minorJitter)
        #expect(BotFrameProbe.classifyChange(
            previousSignature: probe0.signature,
            previousGrid: probe0.grid,
            previousDots: probe0.dots,
            current: probe1,
            strictPixelGate: true
        ) == .meaningfulChange)

        // Larger text/block change -> meaningfulChange
        let buf2 = try makeWhiteBGRAPixelBuffer { ctx in
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 120, y: 200, width: 280, height: 90))
        }
        let probe2 = try #require(BotFrameProbe(buf2, area: fullArea, list: true))
        #expect(BotFrameProbe.classifyChange(
            previousSignature: probe0.signature,
            previousGrid: probe0.grid,
            previousDots: probe0.dots,
            current: probe2,
            strictPixelGate: false
        ) == .meaningfulChange)

        // New sidebar blue dot -> meaningfulChange even if grid change is small
        let buf3 = try makeWhiteBGRAPixelBuffer { ctx in
            ctx.setFillColor(red: 0.2, green: 0.6, blue: 1, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: 200, y: 300, width: 12, height: 12))
        }
        let probe3 = try #require(BotFrameProbe(buf3, area: fullArea, list: true))
        #expect(!probe3.dots.isEmpty)
        #expect(BotFrameProbe.classifyChange(
            previousSignature: probe0.signature,
            previousGrid: probe0.grid,
            previousDots: probe0.dots,
            current: probe3,
            strictPixelGate: false
        ) == .meaningfulChange)
    }

    @Test func botFrameReadZeroCopyCVPixelBufferAndJitterSkip() throws {
        let buildTemplate = try #require(BotTemplate.catalog.first { $0.id == "build" })
        let buildProfile = BotProfile(buildTemplate)

        let buf0 = try makeWhiteBGRAPixelBuffer { ctx in
            drawBlackText("Tests passed", in: ctx, at: CGPoint(x: 160, y: 420))
        }
        let first = try #require(try BotFrame.read(buf0, profile: buildProfile, previous: nil))
        #expect(first.text.contains("Tests passed"))
        #expect(!first.grid.isEmpty)
        #expect(first.signature != 0)

        // Same text + tiny cursor toggle at (x=90, y=70)
        let buf1 = try makeWhiteBGRAPixelBuffer { ctx in
            drawBlackText("Tests passed", in: ctx, at: CGPoint(x: 160, y: 420))
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 88, y: 720 - 78, width: 8, height: 8))
        }
        let skipped = try BotFrame.read(
            buf1,
            profile: buildProfile,
            previous: first.signature,
            manual: false,
            previousGrid: first.grid,
            previousDots: first.dots,
            allowMinorJitterSkip: true
        )
        #expect(skipped == nil)

        let forcedSafety = try #require(try BotFrame.read(
            buf1,
            profile: buildProfile,
            previous: first.signature,
            manual: false,
            previousGrid: first.grid,
            previousDots: first.dots,
            allowMinorJitterSkip: false
        ))
        #expect(forcedSafety.text.contains("Tests passed"))

        // Real text update bypasses jitter skip immediately
        let buf2 = try makeWhiteBGRAPixelBuffer { ctx in
            drawBlackText("Build failed", in: ctx, at: CGPoint(x: 160, y: 420))
        }
        let second = try #require(try BotFrame.read(
            buf2,
            profile: buildProfile,
            previous: forcedSafety.signature,
            manual: false,
            previousGrid: forcedSafety.grid,
            previousDots: forcedSafety.dots,
            allowMinorJitterSkip: true
        ))
        #expect(second.text.contains("Build failed"))
    }

    @Test func botPollCadenceResolvesHookFrontmostAndBackoff() throws {
        let codingTemplate = try #require(BotTemplate.catalog.first { $0.id == "coding" })
        let coding = BotProfile(codingTemplate)

        let activeHook = BotPollCadence.resolve(
            profile: coding,
            hookCoverage: .activeRecently,
            isFrontmostApp: false,
            consecutiveSameTextCount: 0
        )
        #expect(activeHook.minOCRInterval == 12.0)
        #expect(activeHook.pollSleepMilliseconds == 3000)

        let installedHook = BotPollCadence.resolve(
            profile: coding,
            hookCoverage: .installedUnverified,
            isFrontmostApp: true,
            consecutiveSameTextCount: 0
        )
        #expect(installedHook.minOCRInterval == 6.0)
        #expect(installedHook.pollSleepMilliseconds == 2000)

        // Custom keywords, pictures, AI mode, or cropped area disable hook throttling
        var withKeyword = coding; withKeyword.keyword = "ERROR"
        #expect(BotPollCadence.resolve(profile: withKeyword, hookCoverage: .activeRecently, isFrontmostApp: false, consecutiveSameTextCount: 0).minOCRInterval == 2.0)

        var withPictures = coding; withPictures.pictures = true
        #expect(BotPollCadence.resolve(profile: withPictures, hookCoverage: .activeRecently, isFrontmostApp: false, consecutiveSameTextCount: 0).minOCRInterval == 2.0)

        let notesTemplate = try #require(BotTemplate.catalog.first { $0.id == "bugs" })
        #expect(BotPollCadence.resolve(profile: BotProfile(notesTemplate), hookCoverage: .activeRecently, isFrontmostApp: false, consecutiveSameTextCount: 0).minOCRInterval == 2.5)

        var withAI = coding; withAI.mode = "adaptive"
        #expect(BotPollCadence.resolve(profile: withAI, hookCoverage: .activeRecently, isFrontmostApp: false, consecutiveSameTextCount: 0).minOCRInterval == 2.0)

        var cropped = coding; cropped.area = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        #expect(BotPollCadence.resolve(profile: cropped, hookCoverage: .activeRecently, isFrontmostApp: false, consecutiveSameTextCount: 0).minOCRInterval == 2.0)

        // Frontmost local window slows baseline polling
        let front = BotPollCadence.resolve(profile: coding, hookCoverage: .none, isFrontmostApp: true, consecutiveSameTextCount: 0)
        #expect(front.minOCRInterval == 3.5)
        #expect(front.pollSleepMilliseconds == 1500)

        // Consecutive identical OCR results back off exponentially and cap at 8.0s
        let back1 = BotPollCadence.resolve(profile: coding, hookCoverage: .none, isFrontmostApp: false, consecutiveSameTextCount: 1)
        let back5 = BotPollCadence.resolve(profile: coding, hookCoverage: .none, isFrontmostApp: false, consecutiveSameTextCount: 5)
        #expect(back1.minOCRInterval == 3.0)
        #expect(back5.minOCRInterval == 8.0)
    }

    @Test func audioNotesBotsDegradeSoftPrivacyAndSkipTopChrome() throws {
        let courseTemplate = try #require(BotTemplate.catalog.first { $0.id == "course" })
        let course = BotProfile(courseTemplate)
        #expect(course.audio && course.screen)

        // Soft keywords degrade to .signalsOnly instead of .hidden so audio capture stays alive
        #expect(BotFrame.exposure(text: "点击登录开始使用\ngit checkout main", profile: course) == .signalsOnly)
        // Hard credential prompts still hide
        #expect(BotFrame.exposure(text: "请输入密码：••••••", profile: course) == .hidden)
        #expect(BotFrame.exposure(text: "一次性验证码 123456", profile: course) == .hidden)

        // Short word-boundary tokens avoid false positives like hotspot / powerbank
        #expect(!SensitivePrivacyGuard.containsSensitiveText("mobile hotspot"))
        #expect(!SensitivePrivacyGuard.containsSensitiveText("usb powerbank 20000mah"))
        #expect(SensitivePrivacyGuard.containsSensitiveText("enter otp code"))
        #expect(SensitivePrivacyGuard.containsSensitiveText("enable 2fa"))
        #expect(SensitivePrivacyGuard.containsSensitiveText("open bank app"))
        #expect(SensitivePrivacyGuard.containsSensitiveText("登录账号"))
        #expect(SensitivePrivacyGuard.containsSensitiveText("输入密码"))

        // skipTopChromeFraction drops top browser tab/nav bar text while keeping video body text
        let buf = try makeWhiteBGRAPixelBuffer { ctx in
            drawBlackText("CHROME_TAB_BAR", in: ctx, at: CGPoint(x: 140, y: 655))
            drawBlackText("VIDEO_BODY_CONTENT", in: ctx, at: CGPoint(x: 140, y: 320))
        }
        let frame = try #require(try BotFrame.read(buf, profile: course, previous: nil, skipTopChromeFraction: 0.2))
        #expect(!frame.text.contains("CHROME_TAB_BAR"))
        #expect(frame.text.contains("VIDEO_BODY_CONTENT"))

        // noteCitations extracts unique valid [#n] references in first-appearance order
        var artifact = BotArtifact(title: "课程学习助手", app: "Google Chrome")
        artifact.events = [
            ObservationEvent(source: "声音", text: "第一段"),
            ObservationEvent(source: "画面", text: "第二段"),
            ObservationEvent(source: "声音", text: "第三段"),
        ]
        artifact.notes = "要点A [#3]\n要点B [#1]\n重复 [#3] 与越界 [#0] [#99]"
        let citations = artifact.noteCitations()
        #expect(citations.map(\.number) == [3, 1])
        #expect(citations.map(\.event.text) == ["第三段", "第一段"])
    }
}
