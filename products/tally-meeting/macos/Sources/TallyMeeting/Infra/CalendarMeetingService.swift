@preconcurrency import EventKit
import TallyMeetingCore
import TallySharedUI
import Foundation

public struct CalendarSourceSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let colorHex: String

    public init(id: String, title: String, colorHex: String) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
    }
}

public struct CalendarMeetingItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let calendarTitle: String
    public let attendees: [String]
    public let notes: String
    public let location: String
    public let isOngoing: Bool
    public let minutesUntilStart: Int

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        calendarTitle: String,
        attendees: [String],
        notes: String,
        location: String,
        isOngoing: Bool,
        minutesUntilStart: Int
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.calendarTitle = calendarTitle
        self.attendees = attendees
        self.notes = notes
        self.location = location
        self.isOngoing = isOngoing
        self.minutesUntilStart = minutesUntilStart
    }

    public var timeRangeLabel: String {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return "\(df.string(from: startDate)) - \(df.string(from: endDate))"
    }
}

@Observable
@MainActor
public final class CalendarMeetingService {
    public private(set) var availableCalendars: [CalendarSourceSummary] = []
    public private(set) var todayMeetings: [CalendarMeetingItem] = []
    public private(set) var upcomingOrOngoingMeeting: CalendarMeetingItem?
    public private(set) var isAuthorized: Bool = false

    private var store = EKEventStore()
    @ObservationIgnored nonisolated(unsafe) private var storeChangedObserver: Any?
    @ObservationIgnored nonisolated(unsafe) private var refreshTimer: Timer?
    @ObservationIgnored var onMeetingsRefreshed: (@MainActor () -> Void)?
    private var isEnabled = false
    private var selectedCalendarIDs: Set<String> = []
    private var preAlertMinutes: Int = 2

    public init() {}

    deinit {
        if let observer = storeChangedObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        refreshTimer?.invalidate()
    }

    public func configure(
        enabled: Bool,
        selectedCalendarIdentifiers: [String],
        preAlertMinutes: Int
    ) {
        self.isEnabled = enabled
        self.selectedCalendarIDs = Set(selectedCalendarIdentifiers)
        self.preAlertMinutes = max(1, min(15, preAlertMinutes))
        syncMonitoring()
        refresh()
    }

    public func stop() {
        isEnabled = false
        syncMonitoring()
    }

    public func refresh() {
        defer { onMeetingsRefreshed?() }
        let wasAuthorized = isAuthorized
        let granted = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        isAuthorized = granted
        guard granted else {
            availableCalendars = []
            todayMeetings = []
            upcomingOrOngoingMeeting = nil
            return
        }

        if !wasAuthorized {
            store = EKEventStore()
            if isEnabled {
                if let observer = storeChangedObserver {
                    NotificationCenter.default.removeObserver(observer)
                    storeChangedObserver = nil
                }
                syncMonitoring()
            }
        }

        let calendars = store.calendars(for: .event)
        availableCalendars = calendars.map { cal in
            CalendarSourceSummary(
                id: cal.calendarIdentifier,
                title: cal.title,
                colorHex: Self.hexString(from: cal.cgColor)
            )
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        guard isEnabled else {
            todayMeetings = []
            upcomingOrOngoingMeeting = nil
            return
        }

        let targetCalendars: [EKCalendar]
        if selectedCalendarIDs.isEmpty {
            targetCalendars = calendars
        } else {
            let filtered = calendars.filter { selectedCalendarIDs.contains($0.calendarIdentifier) }
            targetCalendars = filtered.isEmpty ? calendars : filtered
        }

        guard !targetCalendars.isEmpty else {
            todayMeetings = []
            upcomingOrOngoingMeeting = nil
            return
        }

        let now = Date()
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: now)
        guard let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay) else { return }

        let predicate = store.predicateForEvents(
            withStart: startOfDay,
            end: endOfDay,
            calendars: targetCalendars
        )
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && $0.endDate > now.addingTimeInterval(-300) }
            .sorted { $0.startDate < $1.startDate }

        let mapped = events.map { ev in
            let ongoing = ev.startDate <= now && ev.endDate > now
            let mins = Int(ceil(ev.startDate.timeIntervalSince(now) / 60.0))
            let attendeeNames = (ev.attendees ?? []).compactMap { participant -> String? in
                let name = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return name.isEmpty ? nil : name
            }
            return CalendarMeetingItem(
                id: ev.eventIdentifier ?? "\(ev.title ?? "meeting")-\(ev.startDate.timeIntervalSince1970)",
                title: (ev.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? ev.title! : "未命名日程",
                startDate: ev.startDate,
                endDate: ev.endDate,
                calendarTitle: ev.calendar?.title ?? "",
                attendees: attendeeNames,
                notes: (ev.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                location: (ev.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                isOngoing: ongoing,
                minutesUntilStart: mins
            )
        }
        todayMeetings = mapped
        upcomingOrOngoingMeeting = mapped.first(where: { $0.isOngoing || ($0.minutesUntilStart >= -2 && $0.minutesUntilStart <= preAlertMinutes) })
            ?? mapped.first
    }

    public func buildPreBriefMarkdown(for meeting: CalendarMeetingItem) -> String {
        var lines: [String] = [
            "会议主题：\(meeting.title)",
            "日程时间：\(meeting.timeRangeLabel)（日历：\(meeting.calendarTitle)）"
        ]
        if !meeting.location.isEmpty {
            lines.append("地点/链接：\(meeting.location)")
        }
        if !meeting.attendees.isEmpty {
            lines.append("参会人（\(meeting.attendees.count)）：\(meeting.attendees.prefix(12).joined(separator: "、"))")
        }
        if !meeting.notes.isEmpty {
            lines.append("日程议程与备注：\n\(String(meeting.notes.prefix(1800)))")
        }
        return lines.joined(separator: "\n")
    }

    private func syncMonitoring() {
        guard isEnabled else {
            if let observer = storeChangedObserver {
                NotificationCenter.default.removeObserver(observer)
                storeChangedObserver = nil
            }
            refreshTimer?.invalidate()
            refreshTimer = nil
            return
        }

        if storeChangedObserver == nil {
            storeChangedObserver = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged,
                object: store,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }

        if refreshTimer == nil {
            let timer = Timer(timeInterval: 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            refreshTimer = timer
        }
    }

    private static func hexString(from cgColor: CGColor?) -> String {
        guard let comps = cgColor?.components, comps.count >= 3 else {
            return "#0A84FF"
        }
        let r = Int((comps[0] * 255).rounded())
        let g = Int((comps[1] * 255).rounded())
        let b = Int((comps[2] * 255).rounded())
        return String(format: "#%02X%02X%02X", min(255, max(0, r)), min(255, max(0, g)), min(255, max(0, b)))
    }
}
