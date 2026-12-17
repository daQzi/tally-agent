import Foundation

public struct AppClassification: Sendable, Equatable {
    public let profile: AppContextProfile
    public let terminalFlavor: TerminalFlavor?

    public init(profile: AppContextProfile, terminalFlavor: TerminalFlavor?) {
        self.profile = profile
        self.terminalFlavor = terminalFlavor
    }
}

/// Classifies a pinned app/window into a contextual interaction profile and provides tailored Quick Act buttons.
public enum AppContextClassifier {
    private static let terminalBundles: [String: TerminalFlavor] = [
        "com.googlecode.iterm2": .iterm2,
        "com.apple.terminal": .appleTerminal,
        "com.mitchellh.ghostty": .ghostty,
        "com.github.wez.wezterm": .wezterm,
        "dev.warp.warp-stable": .warp,
        "net.kovidgoyal.kitty": .kitty,
        "org.alacritty": .alacritty
    ]

    private static let ideBundles: Set<String> = [
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.apple.dt.xcode",
        "dev.zed.zed",
        "com.exafunction.windsurf",
        "com.trae.app",
        "com.google.antigravity"
    ]

    private static let chatBundles: Set<String> = [
        "com.tencent.weworkmac",
        "com.tencent.xinwechat",
        "com.bytedance.lark",
        "com.larksuite.lark",
        "com.electron.lark",
        "com.alibaba.dingtalkmac",
        "com.laiwang.dingtalk",
        "com.tinyspeck.slackmacgap",
        "com.hnc.discord",
        "ru.keepcoder.telegram",
        "com.tdesktop.telegram"
    ]

    private static let mediaBundles: Set<String> = [
        "com.colliderli.iina",
        "org.videolan.vlc",
        "com.apple.quicktimeplayerx",
        "com.firecore.infuse",
        "tv.plex.player",
        "com.spotify.client",
        "com.apple.music"
    ]

    private static let browserBundles: Set<String> = [
        "com.apple.safari",
        "com.google.chrome",
        "com.google.chrome.canary",
        "company.thebrowser.browser",
        "com.microsoft.edgemac",
        "com.brave.browser",
        "org.mozilla.firefox",
        "ai.perplexity.comet",
        "company.thebrowser.dia",
        "com.vivaldi.vivaldi"
    ]

    private static let mediaTitleHints: [String] = [
        "youtube", "bilibili", "coursera", "udemy", "vimeo", "netflix",
        "twitch", "panopto", "zoom recording", "网课", "播放"
    ]

    private static let chatTitleHints: [String] = [
        "企业微信", "wecom", "wechat", "微信", "飞书", "feishu", "lark", "钉钉", "dingtalk", "slack"
    ]

    public static func normalizedAppKey(for spec: PinSourceSpec) -> String {
        let bundle = spec.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !bundle.isEmpty {
            return bundle
        }
        return spec.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func resolve(
        spec: PinSourceSpec,
        perAppProfile: PerAppProfileConfig?
    ) -> AppClassification {
        let base = classify(bundleID: spec.bundleID, appName: spec.appName, windowTitle: spec.windowTitle)
        if let override = perAppProfile?.overrideProfile {
            return AppClassification(profile: override, terminalFlavor: base.terminalFlavor)
        }
        return base
    }

    public static func recommendedAIWatchPreset(for profile: AppContextProfile) -> AIVisionStrategyPreset {
        switch profile {
        case .terminal: return .agentSupervisor
        case .ide: return .buildMonitor
        case .chat: return .messageTriage
        case .browser, .media, .generic: return .custom
        }
    }

    public static func recommendedAIWatchPreset(
        bundleID: String,
        appName: String,
        windowTitle: String,
        profile: AppContextProfile? = nil
    ) -> AIVisionStrategyPreset {
        SceneSkillRegistry.route(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle,
            profile: profile
        ).watchPreset
    }

    public static func classify(
        bundleID: String,
        appName: String,
        windowTitle: String
    ) -> AppClassification {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if let flavor = terminalBundles[lowerBundle] {
            return AppClassification(profile: .terminal, terminalFlavor: flavor)
        }

        if chatBundles.contains(lowerBundle) {
            return AppClassification(profile: .chat, terminalFlavor: nil)
        }

        if ideBundles.contains(lowerBundle) || lowerBundle.hasPrefix("com.jetbrains.") {
            return AppClassification(profile: .ide, terminalFlavor: nil)
        }

        if mediaBundles.contains(lowerBundle) {
            return AppClassification(profile: .media, terminalFlavor: nil)
        }

        if browserBundles.contains(lowerBundle) {
            if mediaTitleHints.contains(where: { lowerTitle.contains($0) }) {
                return AppClassification(profile: .media, terminalFlavor: nil)
            }
            if chatTitleHints.contains(where: { lowerTitle.contains($0) }) {
                return AppClassification(profile: .chat, terminalFlavor: nil)
            }
            return AppClassification(profile: .browser, terminalFlavor: nil)
        }

        if lowerApp.contains("terminal") || lowerTitle.contains("tmux") || lowerTitle.contains("claude code") || lowerTitle.contains("codex") {
            return AppClassification(profile: .terminal, terminalFlavor: .other)
        }

        if chatTitleHints.contains(where: { lowerApp.contains($0) }) {
            return AppClassification(profile: .chat, terminalFlavor: nil)
        }

        if lowerApp.contains("cursor") || lowerApp.contains("xcode") || lowerApp.contains("visual studio code") || lowerApp.contains("antigravity") {
            return AppClassification(profile: .ide, terminalFlavor: nil)
        }

        return AppClassification(profile: .generic, terminalFlavor: nil)
    }

    public static func contextualButtons(
        for profile: AppContextProfile,
        customProfile: PerAppProfileConfig? = nil,
        scrollPassthroughEnabled: Bool = false
    ) -> [QuickActButtonSpec] {
        if let custom = customProfile, custom.useCustomButtons, !custom.customButtons.isEmpty {
            return custom.customButtons.map { $0.toQuickActButtonSpec() }
        }

        switch profile {
        case .terminal:
            return [
                QuickActButtonSpec(
                    id: "term.approve",
                    label: "允许 y",
                    symbol: "return",
                    command: .approveYes,
                    isProminent: true,
                    tooltip: "向后台终端发送 y 并回车放行",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "term.compose",
                    label: "快输",
                    symbol: "keyboard",
                    command: .openQuickInput,
                    tooltip: "唤出快捷输入框，自定义指令直发终端",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "term.dock",
                    label: "缩边",
                    symbol: "sidebar.right",
                    command: .dockToEdge,
                    tooltip: "将预览收起到屏幕边缘",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "term.zoom",
                    label: "大窗",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    command: .toggleWindowZoom,
                    tooltip: "将预览放大到 1.8 倍或还原",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "term.ctrlc",
                    label: "^C 中断",
                    symbol: "stop.circle",
                    command: .interruptCtrlC,
                    tooltip: "发送 Ctrl+C 中断当前终端任务",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "term.reject",
                    label: "拒绝 n",
                    symbol: "xmark",
                    command: .rejectNo,
                    tooltip: "向后台终端发送 n 并回车拒绝",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "term.ocr",
                    label: "框选文字",
                    symbol: "eyedropper",
                    command: .ocrEyedropper,
                    tooltip: "拖拽框选局部文字复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "term.locate",
                    label: "定位原窗",
                    symbol: "arrow.up.forward.app",
                    command: .locateSource,
                    tooltip: "立即置顶激活原终端窗口",
                    placement: .moreMenu
                )
            ]

        case .ide:
            return [
                QuickActButtonSpec(
                    id: "ide.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    isProminent: true,
                    tooltip: "唤出快捷输入框，直发 Agent 或输入框",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "ide.continue",
                    label: "继续",
                    symbol: "play.fill",
                    command: .axClickButton("Continue"),
                    tooltip: "后台静默点击 Continue / 继续按钮",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "ide.dock",
                    label: "缩边",
                    symbol: "sidebar.right",
                    command: .dockToEdge,
                    tooltip: "将预览收起到屏幕边缘",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "ide.zoom",
                    label: "大窗",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    command: .toggleWindowZoom,
                    tooltip: "将预览放大到 1.8 倍或还原",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "ide.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前编辑器/构建画面文字并复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "ide.eyedropper",
                    label: "框选文字",
                    symbol: "eyedropper",
                    command: .ocrEyedropper,
                    tooltip: "框选报错行或日志片段复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "ide.locate",
                    label: "定位原窗",
                    symbol: "arrow.up.forward.app",
                    command: .locateSource,
                    tooltip: "立即置顶激活原 IDE 窗口",
                    placement: .moreMenu
                )
            ]

        case .chat:
            return [
                QuickActButtonSpec(
                    id: "chat.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    isProminent: true,
                    tooltip: "唤出快捷回复输入框，静默直发对方窗口",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "chat.replyQuick",
                    label: "收到马上看",
                    symbol: "text.bubble.fill",
                    command: .sendText("收到，我马上处理", pressReturn: true),
                    tooltip: "一键发送常用回复：收到，我马上处理",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "chat.dock",
                    label: "缩边",
                    symbol: "sidebar.right",
                    command: .dockToEdge,
                    tooltip: "将预览收起到屏幕边缘",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "chat.zoom",
                    label: "大窗",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    command: .toggleWindowZoom,
                    tooltip: "将预览放大到 1.8 倍或还原",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "chat.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前聊天内容并复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "chat.eyedropper",
                    label: "框选文字",
                    symbol: "eyedropper",
                    command: .ocrEyedropper,
                    tooltip: "框选聊天记录某一段并复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "chat.locate",
                    label: "定位原窗",
                    symbol: "arrow.up.forward.app",
                    command: .locateSource,
                    tooltip: "立即跳转并置顶该聊天/审批窗口",
                    placement: .moreMenu
                )
            ]

        case .media:
            return [
                QuickActButtonSpec(
                    id: "media.play",
                    label: "播放/暂停",
                    symbol: "playpause.fill",
                    command: .mediaPlayPause,
                    isProminent: true,
                    tooltip: "切换后台视频或音乐播放/暂停",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "media.dock",
                    label: "缩边",
                    symbol: "sidebar.right",
                    command: .dockToEdge,
                    tooltip: "将预览收起到屏幕边缘",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "media.zoom",
                    label: "大窗",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    command: .toggleWindowZoom,
                    tooltip: "将预览放大到 1.8 倍或还原",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "media.rewind",
                    label: "后退 5s",
                    symbol: "gobackward.5",
                    command: .mediaRewind5s,
                    tooltip: "后台媒体后退 5 秒",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "media.mute",
                    label: "静音",
                    symbol: "speaker.slash",
                    command: .mediaMute,
                    tooltip: "切换后台媒体静音",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "media.locate",
                    label: "定位原窗",
                    symbol: "arrow.up.forward.app",
                    command: .locateSource,
                    tooltip: "立即置顶原播放窗口",
                    placement: .moreMenu
                )
            ]

        case .browser:
            return [
                QuickActButtonSpec(
                    id: "web.refresh",
                    label: "刷新",
                    symbol: "arrow.clockwise",
                    command: .browserRefresh,
                    tooltip: "后台无弹窗静默刷新当前网页",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "web.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    tooltip: "向网页输入框 / Web Agent 快捷发送文字",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "web.dock",
                    label: "缩边",
                    symbol: "sidebar.right",
                    command: .dockToEdge,
                    tooltip: "将预览收起到屏幕边缘",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "web.zoom",
                    label: "大窗",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    command: .toggleWindowZoom,
                    tooltip: "将预览放大到 1.8 倍或还原",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "web.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前网页文字并复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "web.eyedropper",
                    label: "框选文字",
                    symbol: "eyedropper",
                    command: .ocrEyedropper,
                    tooltip: "框选网页局部内容识别复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "web.locate",
                    label: "定位原窗",
                    symbol: "arrow.up.forward.app",
                    command: .locateSource,
                    tooltip: "立即跳转并置顶原浏览器窗口",
                    placement: .moreMenu
                )
            ]

        case .generic:
            return [
                QuickActButtonSpec(
                    id: "gen.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    tooltip: "唤出快捷输入框，自定义文字直发原窗口",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "gen.dock",
                    label: "缩边",
                    symbol: "sidebar.right",
                    command: .dockToEdge,
                    tooltip: "将预览收起到屏幕边缘",
                    placement: .bottomDock
                ),
                QuickActButtonSpec(
                    id: "gen.zoom",
                    label: "大窗",
                    symbol: "arrow.up.left.and.arrow.down.right",
                    command: .toggleWindowZoom,
                    tooltip: "将预览放大到 1.8 倍或还原",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "gen.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别画面全部文字并复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "gen.eyedropper",
                    label: "框选文字",
                    symbol: "eyedropper",
                    command: .ocrEyedropper,
                    tooltip: "拖拽框选区域识别文字并复制",
                    placement: .moreMenu
                ),
                QuickActButtonSpec(
                    id: "gen.locate",
                    label: "定位原窗",
                    symbol: "arrow.up.forward.app",
                    command: .locateSource,
                    tooltip: "跳转并置顶原应用窗口",
                    placement: .moreMenu
                )
            ]
        }
    }

    public static func starterCustomButtons(for profile: AppContextProfile) -> [AppCustomActionSpec] {
        switch profile {
        case .terminal:
            return [
                AppCustomActionSpec(label: "允许 y", kind: .approveYes, isProminent: true, placement: .bottomDock),
                AppCustomActionSpec(label: "快输", kind: .openQuickInput, placement: .bottomDock),
                AppCustomActionSpec(label: "重跑测试", kind: .sendText, payload: "swift test", pressReturn: true, placement: .bottomDock),
                AppCustomActionSpec(label: "AI 点确认", kind: .aiSilentAction, payload: "检查当前终端或授权弹窗并静默点击允许或继续", placement: .bottomDock),
                AppCustomActionSpec(label: "^C 中断", kind: .interruptCtrlC, placement: .bottomDock)
            ]
        case .chat:
            return [
                AppCustomActionSpec(label: "快输", kind: .openQuickInput, isProminent: true, placement: .bottomDock),
                AppCustomActionSpec(label: "收到马上看", kind: .sendText, payload: "收到，我马上处理", pressReturn: true, placement: .bottomDock),
                AppCustomActionSpec(label: "稍等我看下", kind: .sendText, payload: "收到，稍等我看一下", pressReturn: true, placement: .bottomDock),
                AppCustomActionSpec(label: "识别文字", kind: .ocrFullFrame, placement: .bottomDock)
            ]
        case .ide:
            return [
                AppCustomActionSpec(label: "快输", kind: .openQuickInput, isProminent: true, placement: .bottomDock),
                AppCustomActionSpec(label: "点 Continue", kind: .axClickButton, payload: "Continue", placement: .bottomDock),
                AppCustomActionSpec(label: "AI 静默继续", kind: .aiSilentAction, payload: "在后台找到 Continue、Allow 或 Run 按钮并静默点击", placement: .bottomDock),
                AppCustomActionSpec(label: "识别文字", kind: .ocrFullFrame, placement: .bottomDock)
            ]
        case .media:
            return [
                AppCustomActionSpec(label: "播放/暂停", kind: .mediaPlayPause, isProminent: true, placement: .bottomDock),
                AppCustomActionSpec(label: "识别文字", kind: .ocrFullFrame, placement: .bottomDock),
                AppCustomActionSpec(label: "定位原窗", kind: .locateSource, placement: .moreMenu)
            ]
        case .browser:
            return [
                AppCustomActionSpec(label: "静默刷新", kind: .browserRefresh, isProminent: true, placement: .bottomDock),
                AppCustomActionSpec(label: "快输", kind: .openQuickInput, placement: .bottomDock),
                AppCustomActionSpec(label: "AI 点确认", kind: .aiSilentAction, payload: "在网页后台找到确认、同意或继续按钮并静默点击", placement: .bottomDock),
                AppCustomActionSpec(label: "识别文字", kind: .ocrFullFrame, placement: .bottomDock)
            ]
        case .generic:
            return [
                AppCustomActionSpec(label: "快输", kind: .openQuickInput, isProminent: true, placement: .bottomDock),
                AppCustomActionSpec(label: "AI 点确认", kind: .aiSilentAction, payload: "帮我在后台识别可确认或继续的操作按钮并点击", placement: .bottomDock),
                AppCustomActionSpec(label: "识别文字", kind: .ocrFullFrame, placement: .bottomDock),
                AppCustomActionSpec(label: "框选文字", kind: .ocrEyedropper, placement: .bottomDock)
            ]
        }
    }

    /// Buttons rendered exclusively on the pin's Side-Docked Custom Action Rail (bottom dock stays fixed at 3 items).
    public static func sideRailButtons(
        for profile: AppContextProfile,
        customProfile: PerAppProfileConfig? = nil
    ) -> [QuickActButtonSpec] {
        if let custom = customProfile, custom.useCustomButtons, !custom.customButtons.isEmpty {
            let active = custom.customButtons
                .filter { $0.placement != .hidden }
                .map { $0.toQuickActButtonSpec() }
            let focused = active.filter {
                $0.placement != .moreMenu && $0.command != .dockToEdge && $0.command != .toggleWindowZoom
            }
            if !focused.isEmpty {
                return focused
            }
            let nonWindowChrome = active.filter { $0.command != .dockToEdge && $0.command != .toggleWindowZoom }
            return nonWindowChrome.isEmpty ? active : nonWindowChrome
        }

        switch profile {
        case .terminal:
            return [
                QuickActButtonSpec(
                    id: "rail.term.approve",
                    label: "允许 y",
                    symbol: "return",
                    command: .approveYes,
                    isProminent: true,
                    tooltip: "向后台终端发送 y 并回车放行"
                ),
                QuickActButtonSpec(
                    id: "rail.term.compose",
                    label: "快输指令",
                    symbol: "keyboard",
                    command: .openQuickInput,
                    tooltip: "唤出快捷输入框，自定义指令直发终端"
                ),
                QuickActButtonSpec(
                    id: "rail.term.ctrlc",
                    label: "^C 中断",
                    symbol: "stop.circle",
                    command: .interruptCtrlC,
                    tooltip: "向后台终端发送 Ctrl+C 中断任务"
                ),
                QuickActButtonSpec(
                    id: "rail.term.reject",
                    label: "拒绝 n",
                    symbol: "xmark",
                    command: .rejectNo,
                    tooltip: "向后台终端发送 n 并回车拒绝"
                ),
                QuickActButtonSpec(
                    id: "rail.term.ai",
                    label: "AI 点确认",
                    symbol: "wand.and.stars",
                    command: .aiSilentAction("检查当前终端或授权弹窗并静默点击允许或继续"),
                    tooltip: "让 AI 读取后台控件树并静默执行确认"
                )
            ]

        case .ide:
            return [
                QuickActButtonSpec(
                    id: "rail.ide.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    isProminent: true,
                    tooltip: "唤出快捷输入框，直发 Agent 或编辑器"
                ),
                QuickActButtonSpec(
                    id: "rail.ide.continue",
                    label: "点 Continue",
                    symbol: "play.fill",
                    command: .axClickButton("Continue"),
                    tooltip: "后台静默点击 Continue / 继续按钮"
                ),
                QuickActButtonSpec(
                    id: "rail.ide.ai",
                    label: "AI 静默继续",
                    symbol: "wand.and.stars",
                    command: .aiSilentAction("在后台找到 Continue、Allow 或 Run 按钮并静默点击"),
                    tooltip: "让 AI 分析 IDE 后台控件并静默点击继续/允许"
                ),
                QuickActButtonSpec(
                    id: "rail.ide.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前编辑器/报错画面文字并复制"
                )
            ]

        case .chat:
            return [
                QuickActButtonSpec(
                    id: "rail.chat.compose",
                    label: "快输回复",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    isProminent: true,
                    tooltip: "唤出快捷回复输入框，静默直发聊天窗口"
                ),
                QuickActButtonSpec(
                    id: "rail.chat.reply1",
                    label: "收到马上看",
                    symbol: "text.bubble.fill",
                    command: .sendText("收到，我马上处理", pressReturn: true),
                    tooltip: "一键后台发送：收到，我马上处理"
                ),
                QuickActButtonSpec(
                    id: "rail.chat.reply2",
                    label: "稍等我看下",
                    symbol: "bubble.left",
                    command: .sendText("收到，稍等我看一下", pressReturn: true),
                    tooltip: "一键后台发送：收到，稍等我看一下"
                ),
                QuickActButtonSpec(
                    id: "rail.chat.ocr",
                    label: "识别聊天",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前聊天内容并复制"
                )
            ]

        case .browser:
            return [
                QuickActButtonSpec(
                    id: "rail.web.refresh",
                    label: "静默刷新",
                    symbol: "arrow.clockwise",
                    command: .browserRefresh,
                    isProminent: true,
                    tooltip: "后台无弹窗静默刷新当前网页"
                ),
                QuickActButtonSpec(
                    id: "rail.web.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    tooltip: "向网页输入框 / Web Agent 快捷发送文字"
                ),
                QuickActButtonSpec(
                    id: "rail.web.ai",
                    label: "AI 点确认",
                    symbol: "wand.and.stars",
                    command: .aiSilentAction("在网页后台找到确认、同意或继续按钮并静默点击"),
                    tooltip: "让 AI 查找网页后台可点控件并静默执行"
                ),
                QuickActButtonSpec(
                    id: "rail.web.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前网页文字并复制"
                )
            ]

        case .media:
            return [
                QuickActButtonSpec(
                    id: "rail.media.play",
                    label: "播放/暂停",
                    symbol: "playpause.fill",
                    command: .mediaPlayPause,
                    isProminent: true,
                    tooltip: "切换后台视频或音乐播放/暂停"
                ),
                QuickActButtonSpec(
                    id: "rail.media.rewind",
                    label: "后退 5s",
                    symbol: "gobackward.5",
                    command: .mediaRewind5s,
                    tooltip: "后台媒体后退 5 秒"
                ),
                QuickActButtonSpec(
                    id: "rail.media.mute",
                    label: "静音",
                    symbol: "speaker.slash",
                    command: .mediaMute,
                    tooltip: "切换后台媒体静音"
                )
            ]

        case .generic:
            return [
                QuickActButtonSpec(
                    id: "rail.gen.compose",
                    label: "快输",
                    symbol: "paperplane.fill",
                    command: .openQuickInput,
                    isProminent: true,
                    tooltip: "唤出快捷输入框，自定义文字直发原窗口"
                ),
                QuickActButtonSpec(
                    id: "rail.gen.ai",
                    label: "AI 静默点",
                    symbol: "wand.and.stars",
                    command: .aiSilentAction("在后台识别并点击当前可确认或继续的按钮"),
                    tooltip: "让 AI 读取后台控件并静默操作"
                ),
                QuickActButtonSpec(
                    id: "rail.gen.ocr",
                    label: "识别文字",
                    symbol: "doc.text.viewfinder",
                    command: .ocrFullFrame,
                    tooltip: "识别当前画面全部文字并复制"
                ),
                QuickActButtonSpec(
                    id: "rail.gen.eyedropper",
                    label: "框选文字",
                    symbol: "eyedropper",
                    command: .ocrEyedropper,
                    tooltip: "拖拽框选区域识别文字并复制"
                )
            ]
        }
    }

    public static func partitionSlottedButtons(
        _ buttons: [QuickActButtonSpec],
        maxBottomMainActions: Int = 3
    ) -> SlottedButtonPartition {
        let topBar = buttons.filter { $0.placement == .topBar }
        let bottomTagged = buttons.filter { $0.placement == .bottomDock }
        let moreMenu = buttons.filter { $0.placement == .moreMenu }

        let limit = max(1, maxBottomMainActions)
        let dockBtn = bottomTagged.first { $0.command == .dockToEdge }
        var remainingCap = limit
        var bottomMain: [QuickActButtonSpec] = []
        var bottomOverflow: [QuickActButtonSpec] = []

        for spec in bottomTagged {
            if spec.command == .dockToEdge {
                continue
            }
            if remainingCap > 0 {
                bottomMain.append(spec)
                remainingCap -= 1
            } else {
                bottomOverflow.append(spec)
            }
        }
        if let dockBtn {
            bottomMain.append(dockBtn)
        }

        return SlottedButtonPartition(
            topBar: topBar,
            bottomMain: bottomMain,
            bottomOverflow: bottomOverflow,
            moreMenu: moreMenu
        )
    }

    public static func defaultQuickPhrases(
        for profile: AppContextProfile,
        customProfile: PerAppProfileConfig?
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendUnique(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            result.append(trimmed)
        }

        if let customProfile {
            for btn in customProfile.customButtons where btn.kind == .sendText {
                appendUnique(btn.payload)
            }
            for phrase in customProfile.quickPhrases {
                appendUnique(phrase)
            }
            for item in customProfile.recentComposeHistory {
                appendUnique(item)
            }
        }

        let starter: [String] = switch profile {
        case .terminal: ["继续执行", "y", "swift test", "只分析不要修改代码"]
        case .ide: ["继续", "修好编译错误并重跑测试", "解释一下这里的改动"]
        case .chat: ["收到，我马上处理", "稍等我看一下", "已处理完成，请验证"]
        case .browser: ["继续执行", "重新生成一版", "总结重点结论"]
        case .media, .generic: ["收到", "继续"]
        }
        for s in starter {
            appendUnique(s)
        }
        return Array(result.prefix(8))
    }

    public static func defaultAlertQuickActions(
        for profile: AppContextProfile,
        ruleKind: WatchRuleKind,
        customProfile: PerAppProfileConfig?
    ) -> [AIWatchSuggestedAction] {
        var actions: [AIWatchSuggestedAction] = []

        switch profile {
        case .terminal:
            switch ruleKind {
            case .awaitingConfirmation:
                actions.append(AIWatchSuggestedAction(label: "允许 y", kind: .sendText, payload: "y", pressReturn: true, style: .primary))
                actions.append(AIWatchSuggestedAction(label: "拒绝 n", kind: .sendText, payload: "n", pressReturn: true, style: .secondary))
                actions.append(AIWatchSuggestedAction(label: "^C 中断", kind: .interruptCtrlC, style: .destructive))
            case .errorAnomaly:
                actions.append(AIWatchSuggestedAction(label: "^C 中断", kind: .interruptCtrlC, style: .destructive))
                actions.append(AIWatchSuggestedAction(label: "让它继续修", kind: .sendText, payload: "请查看上方报错并修复", pressReturn: true, style: .primary))
            default:
                actions.append(AIWatchSuggestedAction(label: "继续下一步", kind: .sendText, payload: "继续", pressReturn: true, style: .primary))
            }

        case .ide:
            if ruleKind == .awaitingConfirmation {
                actions.append(AIWatchSuggestedAction(label: "后台点 Continue", kind: .axClickButton, payload: "Continue", style: .primary))
                actions.append(AIWatchSuggestedAction(label: "发送继续", kind: .sendText, payload: "继续", pressReturn: true, style: .secondary))
            } else {
                actions.append(AIWatchSuggestedAction(label: "让 Agent 继续", kind: .sendText, payload: "继续检查并完成下一步", pressReturn: true, style: .primary))
            }

        case .chat:
            if let customReply = customProfile?.customButtons.first(where: { $0.kind == .sendText && !$0.payload.isEmpty }) {
                actions.append(AIWatchSuggestedAction(
                    label: customReply.label.isEmpty ? "快捷回复" : customReply.label,
                    kind: .sendText,
                    payload: customReply.payload,
                    pressReturn: customReply.pressReturn,
                    style: .primary
                ))
            } else {
                actions.append(AIWatchSuggestedAction(label: "收到马上看", kind: .sendText, payload: "收到，我马上处理", pressReturn: true, style: .primary))
            }

        case .browser:
            actions.append(AIWatchSuggestedAction(label: "后台刷新页面", kind: .browserRefresh, style: .primary))
            if ruleKind == .awaitingConfirmation {
                actions.append(AIWatchSuggestedAction(label: "发送继续", kind: .sendText, payload: "继续", pressReturn: true, style: .secondary))
            }

        case .media, .generic:
            break
        }

        actions.append(AIWatchSuggestedAction(label: "定位原窗", kind: .locateSource, style: .secondary))
        return Array(actions.prefix(4))
    }
}

public struct SlottedButtonPartition: Sendable, Equatable {
    public let topBar: [QuickActButtonSpec]
    public let bottomMain: [QuickActButtonSpec]
    public let bottomOverflow: [QuickActButtonSpec]
    public let moreMenu: [QuickActButtonSpec]

    public init(
        topBar: [QuickActButtonSpec],
        bottomMain: [QuickActButtonSpec],
        bottomOverflow: [QuickActButtonSpec],
        moreMenu: [QuickActButtonSpec]
    ) {
        self.topBar = topBar
        self.bottomMain = bottomMain
        self.bottomOverflow = bottomOverflow
        self.moreMenu = moreMenu
    }
}
