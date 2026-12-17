import DingPinCore
import Foundation
import Testing

@Suite("Workspace conversation")
struct WorkspaceIntentTests {
    @Test func questionDoesNotChangeFocus() {
        for input in ["周三还是周五？", "能提醒我吗？", "改成周五了吗？", "之后还要继续吗", "/会议纪要 之后提醒我", "帮我看看日期"] {
            let intent = WorkspaceIntent(input, current: "只提醒点名")
            #expect(intent.focus == nil)
            #expect(intent.question == input)
        }
    }

    @Test func reviseAndClear() {
        let first = WorkspaceIntent("只在交付日期变化时提醒我", current: "")
        #expect(first.question.isEmpty)
        let next = WorkspaceIntent("还有，叫到我也提醒", current: first.focus ?? "")
        #expect(next.focus == "只在交付日期变化时提醒我；还有，叫到我也提醒")
        #expect(WorkspaceIntent("改成只提醒点名", current: next.focus ?? "").focus == "只提醒点名")
        #expect(WorkspaceIntent("取消关注", current: "只提醒点名").focus == "")
        #expect(WorkspaceIntent("撤销关注修改", current: "").undo)
    }

    @Test(arguments: ["只关注交互变更", "盯住这次构建", "帮我留意交付时间", "只在有人 @我 时提醒"])
    func quietMonitoring(_ input: String) {
        let intent = WorkspaceIntent(input, current: "")
        #expect(intent.focus == input)
        #expect(intent.question.isEmpty)
    }

    @Test func mixedInput() {
        let intent = WorkspaceIntent("现在到哪了，之后只在出错时叫我", current: "")
        #expect(intent.question == "现在到哪了")
        #expect(intent.focus == "之后只在出错时叫我")
    }

    @Test func draftAndSummaryAreNotRules() {
        for text in ["/拟回复 之后提醒我", "帮我回复：改成周三", "总结刚才十分钟，之后怎么处理？"] {
            let intent = WorkspaceIntent(text, current: "测试失败时叫我")
            #expect(intent.question == text)
            #expect(intent.focus == nil)
            #expect(WorkspaceIntent.writingInstruction(text) != nil)
        }
        let mixed = WorkspaceIntent("先告诉我进度，后面只报失败", current: "")
        #expect(mixed.question == "先告诉我进度")
        #expect(mixed.focus == "后面只报失败")
        #expect(WorkspaceIntent("暂停关注", current: "失败时叫我").pause == true)
        #expect(WorkspaceIntent("恢复关注", current: "失败时叫我").pause == false)
        #expect(WorkspaceIntent.quiet("仅记录会议决定"))
    }

    @Test func endSummaryUsesOnlyThisRun() {
        let start = Date()
        let record = WorkspaceIntent.endRecord(since: start, observations: [
            (start.addingTimeInterval(2), "原话：周五"), (start.addingTimeInterval(-1), "上次会议"),
            (start, "画面：周三"), (start.addingTimeInterval(1), " ")
        ])
        #expect(record.split(separator: "\n").count == 2)
        #expect(record.split(separator: "\n").first?.hasSuffix("画面：周三") == true)
        #expect(record.hasSuffix("原话：周五"))
        #expect(WorkspaceIntent.endRecord(since: start, observations: [(start.addingTimeInterval(-1), "旧记录")]).isEmpty)
        let focus = WorkspaceIntent("先只记录，结束后总结", current: "").focus ?? ""
        #expect(WorkspaceIntent.summarizeAtEnd(focus) && WorkspaceIntent.quiet(focus))
        #expect(!WorkspaceIntent.summarizeAtEnd("仅记录"))
        #expect(WorkspaceIntent.writingInstruction("帮我回顾一下进度") == nil)
    }

    @Test func completionDoesNotSilenceConfirmation() {
        let input = "有需要确认的操作就通知我，执行完成后总结一下改了什么"
        let intent = WorkspaceIntent(input, current: "")
        #expect(intent.question.isEmpty && intent.focus == input)
        #expect(WorkspaceIntent.summarizeOnCompletion(input))
        #expect(!WorkspaceIntent.quiet(input))
        #expect(WorkspaceIntent.quiet("只记录，完成后总结"))
        #expect(!WorkspaceIntent.summarizeOnCompletion("结束后总结"))
        #expect(WorkspaceIntent("完成后总结可以吗？", current: "").focus == nil)
        #expect(WorkspaceIntent(input, current: "", questionOnly: true).focus == nil)
    }

    @Test func partialSuccessOrPendingInputIsNotCompletion() {
        func completed(_ json: String) -> Bool? {
            AIVisionAnalysisParser.parse(rawResponse: json, defaultHeadline: "当前状态")?.taskCompleted
        }
        #expect(completed(#"{"severity":"success","headline":"第一步通过"}"#) == false)
        #expect(completed(#"{"taskCompleted":true,"needsQuickInput":true}"#) == false)
        #expect(completed(#"{"taskCompleted":true,"severity":"critical"}"#) == false)
        #expect(completed(#"{"taskCompleted":true,"severity":"success"}"#) == true)
    }

    @Test func namedSkillOverridesApp() {
        let skill = AgentSceneSkillPromptBuilder.resolveActiveSkill(userText: "/会议纪要", selectedSkillID: "auto",
            listenModeID: nil, bundleID: "com.apple.Terminal", appName: "Terminal", catalog: SkillCatalogLoader.builtInSkills)
        #expect(skill?.id == "meeting-notes")
        let tasks = AgentSceneSkillPromptBuilder.resolveActiveSkill(userText: "/提取待办", selectedSkillID: "auto",
            listenModeID: "interview", bundleID: "com.feishu", appName: "Feishu", catalog: SkillCatalogLoader.builtInSkills)
        #expect(tasks?.id == "meeting-notes")
    }
}
