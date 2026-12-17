import Foundation
import Testing
@testable import DingPinCore

@Suite("实时辅助")
struct BotCueTests {
    @Test func latestUtteranceExcludesSelfAndScreenEvidence() {
        var file = BotArtifact(title: "面试", app: "会议")
        file.events = [ObservationEvent(source: "麦克风", text: "我的回答"),
                       ObservationEvent(source: "会议声音", text: "屏幕文本", pinID: UUID()),
                       ObservationEvent(source: "会议声音", text: "画面", image: "frame.jpg")]
        #expect(file.latestCueSpeech == nil)
        let question = ObservationEvent(source: "会议声音", text: "支付超时后呢？")
        file.events += [ObservationEvent(source: "会议声音", text: "问题一"), question,
                        ObservationEvent(source: "助手建议", text: "先查单"),
                        ObservationEvent(source: "麦克风", text: "我们会查单"),
                        ObservationEvent(source: "会议声音", text: "  \n")]
        #expect(file.latestCueSpeech?.id == question.id)
    }

    @Test func shortCueOmitsLongExplanation() {
        let cue = BotCueContent("  先确认订单状态。\n\n查单 · 回调 · 对账 · 附录\n详细补充。")
        #expect(cue.lead == "先确认订单状态。")
        #expect(cue.points == ["查单", "回调", "对账"])
        #expect(BotCueContent("要点\n- 查单\n• 回调\n* 对账").points == cue.points)
        #expect(BotCueContent("单行回复").points.isEmpty)
    }
}
