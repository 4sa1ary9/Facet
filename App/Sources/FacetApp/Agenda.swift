import EventKit
import FacetCore
import Foundation

enum AgendaRange: String {
    case today, tomorrow, threeDays, week

    struct Day<Item>: Identifiable {
        // nil 表示逾期。
        let date: Date?
        let items: [Item]
        var id: Date { date ?? .distantPast }
    }

    var title: String {
        switch self {
        case .today: "今天"
        case .tomorrow: "明天"
        case .threeDays: "三天"
        case .week: "一周"
        }
    }

    var period: String { grouped ? title + "内" : title }
    var grouped: Bool { span.count > 1 }

    private var span: Range<Int> {
        switch self {
        case .today: 0..<1
        case .tomorrow: 1..<2
        case .threeDays: 0..<3
        case .week: 0..<7
        }
    }

    // 从当天起连续七天，各范围从中截取。
    static func days(from date: Date) -> [DateInterval] {
        let calendar = Calendar.current
        return (0..<7).map { calendar.dateInterval(of: .day, for: calendar.date(byAdding: .day, value: $0, to: date)!)! }
    }

    // 逾期项跟今天一起显示，不混进明天。
    func group(_ reminders: [Agenda.Reminder], in days: [DateInterval]) -> [Day<Agenda.Reminder>] {
        let overdue = span.contains(0) ? reminders.filter { $0.due < days[0].start } : []
        return ([Day(date: nil, items: overdue)] + days[span].map { day in
            Day(date: day.start, items: reminders.filter { $0.due >= day.start && $0.due < day.end })
        }).filter { !$0.items.isEmpty }
    }

    // 跨天的日程在覆盖到的每一天都列出。
    func group(_ events: [Agenda.Event], in days: [DateInterval]) -> [Day<Agenda.Event>] {
        days[span].map { day in
            Day(date: day.start, items: events.filter { $0.start < day.end && ($0.end > day.start || $0.start == day.start) })
        }.filter { !$0.items.isEmpty }
    }
}

@MainActor
final class Agenda {
    struct Reminder: Identifiable, Sendable {
        let id, title: String
        let due: Date
        let timed: Bool
    }

    struct Event: Identifiable {
        let id, title: String
        let start, end: Date
        let allDay: Bool
        var color: CGColor?

        func time(on day: Date) -> String {
            let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
            func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
            if allDay || (start <= day && end >= next) { return "全天" }
            if start < day { return "至 " + clock(end) }
            if end > next { return clock(start) + " 起" }
            return start == end ? clock(start) : clock(start) + "–" + clock(end)
        }
    }

    private let store: EKEventStore
    let days: [DateInterval]
    let eventAccess = EKEventStore.authorizationStatus(for: .event)
    let reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
    let events: [Event]

    init(store: EKEventStore, at date: Date) {
        self.store = store
        days = AgendaRange.days(from: date)
        events = eventAccess == .fullAccess ? store.events(matching:
            store.predicateForEvents(withStart: days[0].start, end: days[6].end, calendars: nil))
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .map {
                // 重复日程的每一次共用标识符，加上开始时间区分。
                Event(id: "\($0.calendarItemIdentifier)/\($0.startDate.timeIntervalSince1970)", title: $0.title ?? "无标题",
                      start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, color: $0.calendar?.cgColor)
            } : []
    }

    func fetchReminders(_ receive: @escaping @MainActor (Result<[Reminder], FacetError>) -> Void) -> Any {
        let end = days[6].end
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        // EventKit 在后台队列回调。不标 @Sendable 会继承 MainActor，读到提醒时触发隔离检查而崩溃。
        return store.fetchReminders(matching: predicate) { @Sendable results in
            let items = results?.compactMap { item -> Reminder? in
                guard let components = item.dueDateComponents, let due = Calendar.current.date(from: components),
                      due < end, !item.isCompleted else { return nil }
                return Reminder(id: item.calendarItemIdentifier, title: item.title ?? "无标题",
                                due: due, timed: components.hour != nil)
            }.sorted { $0.due < $1.due }
            Task { @MainActor in
                if let items { receive(.success(items)) }
                else { receive(.failure(FacetError("无法读取提醒事项。"))) }
            }
        }
    }
}
