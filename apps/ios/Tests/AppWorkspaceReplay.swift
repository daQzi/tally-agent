import Foundation

@main
enum AppWorkspaceReplay {
    static func main() throws {
        let fingerprint = String(repeating: "ab", count: 32)
        let scan = DingPinPairUri.parse("tally://connect?id=mac1&fp=\(fingerprint)&lan=172.20.0.24&port=39500")!
        precondition(scan.canReconnectFromScanner(savedID: "mac1", trustedFingerprint: fingerprint.uppercased()))
        precondition(!scan.canReconnectFromScanner(savedID: "another", trustedFingerprint: fingerprint))
        precondition(!scan.canReconnectFromScanner(savedID: "mac1", trustedFingerprint: String(repeating: "cd", count: 32)))
        precondition(!scan.canReconnectFromScanner(savedID: nil, trustedFingerprint: nil))

        let feedback = #"{"snapped":false,"controlLabel":"","controlRole":"AXTextArea","normX":0.55,"normY":0.9,"imeFocused":true,"timestampMs":25}"#
        let legacyTap = try JSONDecoder().decode(DingPinTouchFeedback.self, from: Data(feedback.utf8))
        precondition(legacyTap.applies(to: 3) && !legacyTap.applies(to: 0))
        let scoped = feedback.replacingOccurrences(of: "{", with: #"{"windowId":3,"#)
        let tap = try JSONDecoder().decode(DingPinTouchFeedback.self, from: Data(scoped.utf8))
        precondition(tap.applies(to: 3) && !tap.applies(to: 4))

        var adapt = DingPinAdaptState.empty
        adapt.bundleId = "com.tencent.WeWorkMac"
        adapt.splitPaneRatio = 0.34
        adapt.recommendedSplitFocus = "right_chat"
        let main = WindowTopologyItem(window_id: 5, width: 1470, height: 862, bundle_id: "com.tencent.weworkmac")
        let panes = ChatPanes(window: main, adapt: adapt)!
        precondition(abs(panes.ratio * 1470 - 310) < 1)
        precondition(panes.isConversationRow(x: 0.15, y: 0.4))
        precondition(!panes.isConversationRow(x: 0.15, y: 0.04)) // search
        precondition(!panes.isConversationRow(x: 0.02, y: 0.4)) // icon rail
        precondition(!panes.isConversationRow(x: 0.6, y: 0.8))
        let preview = WindowTopologyItem(window_id: 6, parent_window_id: 5, kind: 1, width: 1100, height: 800,
                                         bundle_id: adapt.bundleId)
        precondition(ChatPanes(window: preview, adapt: adapt) == nil)
        adapt.bundleId = "com.example.browser"
        precondition(ChatPanes(window: main, adapt: adapt) == nil)
        let browser = WindowTopologyItem(window_id: 7, width: 1100, height: 800, bundle_id: adapt.bundleId)
        precondition(ChatPanes(window: browser, adapt: adapt) == nil)

        let list = """
        [
          {"bundle_id":"com.test.Work","name":"Work","pid":1,"window_count":1,"windows":[
            {"window_id":3,"title":"A","is_minimized":true,"is_fullscreen":false,"location_hint":"minimized"}]},
          {"bundle_id":"com.test.work","name":"Work","pid":2,"window_count":2,"windows":[
            {"window_id":4,"title":"B","is_minimized":false,"is_fullscreen":false,"location_hint":""},
            {"window_id":5,"title":"C","is_minimized":false,"is_fullscreen":false,"location_hint":""}]},
          {"bundle_id":"com.tencent.xinWeChat.WeChatHelper","name":"微信","pid":4,"window_count":0},
          {"bundle_id":"com.other.Work","name":"Work","pid":3,"window_count":0}
        ]
        """
        let apps = RemoteAppSummary.grouped(try JSONDecoder().decode([RemoteAppSummary].self, from: Data(list.utf8)))
        precondition(apps.count == 2 && apps[0].window_count == 3)
        precondition(apps[0].windows?.compactMap(\.ownerPID) == [1, 2, 2])
        precondition(apps[0].preferredWindow(last: 5, pinned: [3]) == 5)
        precondition(apps[0].preferredWindow(last: 9, pinned: [3]) == 3)
        precondition(apps[0].preferredWindow(last: 9, pinned: []) == 4)
        precondition(apps[1].preferredWindow(last: 5, pinned: [3]) == 0)

        let chat = StudioTarget(bundle: "com.test.Work", name: "Work", window: 4, pid: 2)
        precondition(chat.resolve(apps) == apps[0])
        precondition(StudioTarget(bundle: "com.test.work", name: "Work", window: 5).key == chat.key)
        precondition(StudioTarget(bundle: "com.other.Work", name: "Work", window: 4).resolve(apps) == nil)
        precondition(StudioTarget(bundle: chat.bundle, name: chat.name, window: 4, pid: 1).resolve(apps) == nil)
        precondition(StudioTarget(bundle: chat.bundle, name: chat.name, window: 99).resolve(apps) == nil)
        precondition(!StudioTarget(bundle: chat.bundle, name: chat.name, window: DingPinLinkConstants.fullDesktopWindowID).valid)
        precondition(StudioMessage("只在任务完成时提醒我").watch && StudioMessage("关注：构建失败").keyword == "构建失败")
        precondition(!StudioMessage("能提醒我吗？").watch && !StudioMessage("不要提醒我").watch)
        let requested = RemoteWindowTarget(bundleID: apps[0].bundle_id, windowID: 4)
        let visible = WindowTopologyItem(window_id: 3, bundle_id: "com.test.Work")
        let dialog = WindowTopologyItem(window_id: 4, parent_window_id: 3, kind: 2, bundle_id: "com.test.Work")
        let unrelated = WindowTopologyItem(window_id: 4, bundle_id: "com.other.Work")
        let target = WindowTopologyItem(window_id: 4, bundle_id: "com.test.work")
        // Delayed lists, dialogs and reused window numbers must never steal input from B.
        precondition(requested.find(in: [visible, dialog, unrelated], apps: apps) == nil)
        precondition(requested.find(in: [visible, target], apps: apps) == target)
        let legacy = RemoteWindowTarget(bundleID: apps[0].bundle_id, windowID: 0)
        precondition(legacy.find(in: [WindowTopologyItem(window_id: 9), WindowTopologyItem(window_id: 5)], apps: apps)?.id == 5)
        let image = AppWindowPreview(requestId: "current", bundleId: "com.test.Work", imageBase64: "AA==", windowId: 4, pid: 2)
        precondition(image.matches(request: "current", app: apps[0]))
        precondition(!image.matches(request: "expired", app: apps[0]))
        precondition(!image.matches(request: "current", app: apps[1]))
        precondition(!AppWindowPreview(requestId: "current", bundleId: image.bundleId, imageBase64: "AA==", windowId: 4, pid: 1)
            .matches(request: "current", app: apps[0]))
        print("iOS: multi-process app, target selection and legacy fallback passed")
    }
}
