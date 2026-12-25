import EventKit
import FacetCore
import Foundation

@MainActor
final class Agenda {
    struct Reminder: Identifiable, Sendable {
        let id, title: String
        let due: Date
        let timed: Bool
    }

    private let store: EKEventStore
    private let day: DateInterval
    let eventAccess = EKEventStore.authorizationStatus(for: .event)
    let reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
    let events: [EKEvent]

    init(store: EKEventStore = EKEventStore(), at date: Date = .now) {
        self.store = store
        let day = Calendar.current.dateInterval(of: .day, for: date)!
        self.day = day
        events = eventAccess == .fullAccess ? store.events(matching:
            store.predicateForEvents(withStart: day.start, end: day.end, calendars: nil))
            .filter { $0.status != .canceled && $0.startDate < day.end && $0.endDate > day.start }
            .sorted { $0.startDate < $1.startDate } : []
    }

    @discardableResult
    func fetchReminders(_ receive: @escaping @MainActor (Result<[Reminder], FacetError>) -> Void) -> Any {
        let end = day.end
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

    func context() async throws -> String {
        guard reminderAccess == .fullAccess else { throw FacetError("请先在控制台允许访问提醒事项。") }
        let reminders: [Reminder] = try await withCheckedThrowingContinuation { continuation in
            fetchReminders { continuation.resume(with: $0) }
        }
        var context = "日期 \(localDay(day.start))。"
        if eventAccess == .fullAccess {
            context += "日程 " + events.map {
                ($0.isAllDay ? "全天" : $0.startDate.formatted(date: .omitted, time: .shortened) + "–" + $0.endDate.formatted(date: .omitted, time: .shortened)) + " " + ($0.title ?? "")
            }.joined(separator: "\n")
        } else { context += "未授权日历。" }
        let titles = reminders.map { $0.due.formatted() + " " + $0.title }
        return context + "\n今日及逾期待办\n" + titles.joined(separator: "\n")
    }

    static func addReminders(_ titles: [String]) throws {
        let store = EKEventStore()
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess,
              let calendar = store.defaultCalendarForNewReminders() else { throw FacetError("无法访问默认提醒事项列表。") }
        let due = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        for title in titles {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = calendar
            reminder.title = title
            reminder.dueDateComponents = due
            try store.save(reminder, commit: false)
        }
        try store.commit()
    }
}
