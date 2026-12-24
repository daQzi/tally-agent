import DingPinCore
import Testing

@Suite("Pinyin & Hybrid Window Search")
struct PinyinSearchTests {
    @Test("Generates full pinyin and syllable initials via CFStringTransform")
    func pinyinTransformationForms() {
        let wx = PinyinSearch.pinyinForms(of: "微信")
        #expect(wx.full == "weixin")
        #expect(wx.initials == "wx")

        let fs = PinyinSearch.pinyinForms(of: "飞书")
        #expect(fs.full == "feishu")
        #expect(fs.initials == "fs")

        let mixed = PinyinSearch.pinyinForms(of: "微信WeChat")
        #expect(mixed.full == "weixinwechat")
        #expect(mixed.initials.hasPrefix("wx"))
    }

    @Test("Matches English, Chinese, full pinyin, initials, and multi-token mixed queries")
    func hybridSearchScoring() {
        let wechatScore = PinyinSearch.score(
            query: "wx",
            appName: "微信",
            windowTitle: "产品群",
            bundleID: "com.tencent.xinWeChat",
            alias: nil
        )
        #expect(wechatScore > 0)

        let fullPinyinScore = PinyinSearch.score(
            query: "weixin",
            appName: "微信",
            windowTitle: "产品群",
            bundleID: "com.tencent.xinWeChat",
            alias: nil
        )
        #expect(fullPinyinScore > 0)

        let mixedMultiToken = PinyinSearch.score(
            query: "fs 评审",
            appName: "飞书",
            windowTitle: "DingPin 架构评审会议",
            bundleID: "com.electron.lark",
            alias: nil
        )
        #expect(mixedMultiToken > 0)

        let englishToken = PinyinSearch.score(
            query: "ghostty",
            appName: "Ghostty",
            windowTitle: "claude --permission-mode plan",
            bundleID: "com.mitchellh.ghostty",
            alias: nil
        )
        #expect(englishToken > 0)
    }

    @Test("Prioritizes custom window aliases and rejects unmatched multi-token queries")
    func aliasPriorityAndNonMatch() {
        let withAlias = PinyinSearch.score(
            query: "agent1",
            appName: "iTerm2",
            windowTitle: "zsh",
            bundleID: "com.googlecode.iterm2",
            alias: "Agent1 Build"
        )
        let withoutAlias = PinyinSearch.score(
            query: "agent1",
            appName: "iTerm2",
            windowTitle: "agent1-zsh",
            bundleID: "com.googlecode.iterm2",
            alias: nil
        )
        #expect(withAlias > withoutAlias)

        let partialMiss = PinyinSearch.score(
            query: "fs 财报",
            appName: "飞书",
            windowTitle: "研发周会",
            bundleID: "com.electron.lark",
            alias: nil
        )
        #expect(partialMiss == 0)
    }
}
