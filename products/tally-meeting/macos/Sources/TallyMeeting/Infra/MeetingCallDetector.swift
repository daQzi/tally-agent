import AppKit
import TallyMeetingCore
import TallySharedUI
import Foundation

public struct MeetingQuickStartBanner: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let isOngoing: Bool
    public let meetingItem: CalendarMeetingItem?

    public init(
        id: String,
        title: String,
        subtitle: String,
        isOngoing: Bool,
        meetingItem: CalendarMeetingItem?
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isOngoing = isOngoing
        self.meetingItem = meetingItem
    }
}

@Observable
@MainActor
public final class MeetingCallDetector {
    public var pendingMeetingSuggestion: MeetingQuickStartBanner?

    private weak var calendarService: CalendarMeetingService?
    @ObservationIgnored nonisolated(unsafe) private var activationObserver: NSObjectProtocol?
    private var dismissedSuggestionIDs: Set<String> = []
    private var isEnabled: Bool = true
    private var isCurrentlyListeningProvider: @MainActor () -> Bool = { false }
    private var preAlertMinutes: Int = 2

    private static let meetingBundleNames: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.tencent.meeting": "腾讯会议",
        "com.electron.lark": "飞书会议",
        "com.bytedance.lark": "飞书会议",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.tencent.WeWorkMac": "企业微信",
        "com.cisco.webexmeetingsapp": "Webex"
    ]

    public init() {}

    deinit {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
    }

    public func configure(
        enabled: Bool,
        preAlertMinutes: Int,
        calendarService: CalendarMeetingService,
        isListeningProvider: @escaping @MainActor () -> Bool
    ) {
        stop()
        guard enabled else { return }
        self.isEnabled = enabled
        self.preAlertMinutes = max(1, min(15, preAlertMinutes))
        self.calendarService = calendarService
        self.isCurrentlyListeningProvider = isListeningProvider
        calendarService.onMeetingsRefreshed = { [weak self] in self?.evaluateNow() }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.evaluateNow() }
        }
        evaluateNow()
    }

    public func stop() {
        isEnabled = false
        pendingMeetingSuggestion = nil
        calendarService?.onMeetingsRefreshed = nil
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    public func dismissCurrentSuggestion() {
        if let current = pendingMeetingSuggestion {
            dismissedSuggestionIDs.insert(current.id)
        }
        pendingMeetingSuggestion = nil
    }

    public func evaluateNow() {
        guard isEnabled, !isCurrentlyListeningProvider() else {
            pendingMeetingSuggestion = nil
            return
        }

        // 1. 优先匹配本地 Apple 日历正在进行中或即将开始（<= preAlertMinutes）的会议
        if let calMeeting = calendarService?.todayMeetings.first(where: {
            $0.isOngoing || ($0.minutesUntilStart >= 0 && $0.minutesUntilStart <= preAlertMinutes)
        }) {
            let sid = "cal:\(calMeeting.id)"
            if !dismissedSuggestionIDs.contains(sid) {
                let status = calMeeting.isOngoing
                    ? "正在进行 · \(calMeeting.timeRangeLabel)"
                    : "\(calMeeting.minutesUntilStart == 0 ? "即将开始" : "\(calMeeting.minutesUntilStart) 分钟后开始") · \(calMeeting.timeRangeLabel)"
                pendingMeetingSuggestion = MeetingQuickStartBanner(
                    id: sid,
                    title: calMeeting.title,
                    subtitle: status,
                    isOngoing: calMeeting.isOngoing,
                    meetingItem: calMeeting
                )
                return
            }
        }

        // 2. 其次检测本地视频会议软件是否进入前台
        if let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           let appLabel = Self.meetingBundleNames[frontBundle] {
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
            let sid = "app:\(frontBundle):\(pid)"
            if !dismissedSuggestionIDs.contains(sid) {
                pendingMeetingSuggestion = MeetingQuickStartBanner(
                    id: sid,
                    title: "\(appLabel) 进行中",
                    subtitle: "检测到本地会议窗口处于前台 · 一键开启双轨听会",
                    isOngoing: true,
                    meetingItem: nil
                )
                return
            }
        }

        pendingMeetingSuggestion = nil
    }
}
