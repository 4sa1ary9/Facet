import FacetCore
import EventKit
import SwiftUI

struct AgendaView: View {
    let now: Date
    @State private var store = EKEventStore()
    @State private var events = [EKEvent]()
    @State private var reminders = [Reminder]()
    @State private var eventAccess = EKEventStore.authorizationStatus(for: .event)
    @State private var reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
    @State private var error: String?
    @State private var request: Any?

    private struct Reminder: Identifiable {
        let id, title: String
        let due: Date
        let timed: Bool
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) { tasks.frame(minWidth: 310); schedule.frame(minWidth: 260) }
            VStack(spacing: 12) { tasks; schedule }
        }
        .onChange(of: now, initial: true) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged, object: store)) { _ in refresh() }
        .onDisappear { if let request { store.cancelFetchRequest(request) } }
        if let error {
            Button(error + "  ·  重试") { self.error = nil; refresh() }.buttonStyle(.borderless)
        }
    }

    private var tasks: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label(reminderAccess == .fullAccess ? "今日待办 · \(reminders.count)" : "今日待办", systemImage: "checklist").font(.headline)
                if reminderAccess != .fullAccess { access(.reminder, reminderAccess) }
                else if reminders.isEmpty {
                    Text(request == nil ? "没有到期的待办" : "正在读取…").foregroundStyle(.secondary)
                } else {
                    ForEach(reminders) { item in
                        HStack {
                            Button { finish(item) } label: {
                                Image(systemName: "circle").font(.title3)
                            }.buttonStyle(.borderless).accessibilityLabel("完成" + item.title)
                            Text(item.title).lineLimit(2).help(item.title)
                            Spacer()
                            if item.due < Calendar.current.startOfDay(for: now) {
                                Text(item.due, format: .dateTime.month().day()).foregroundStyle(.orange)
                                Text("逾期").foregroundStyle(.orange)
                            } else if item.timed {
                                Text(item.due, style: .time).foregroundStyle(item.due < now ? Color.orange : .secondary)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
    }

    private var schedule: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Label("今日日程", systemImage: "calendar").font(.headline)
                if eventAccess != .fullAccess { access(.event, eventAccess) }
                else if events.isEmpty { Text("今天没有日程").foregroundStyle(.secondary) }
                else {
                    ForEach(events, id: \.self) { event in
                        HStack {
                            if event.isAllDay { Text("全天") }
                            else {
                                Text(event.startDate, style: .time)
                                Text("–")
                                Text(event.endDate, style: .time)
                            }
                            Text(event.title ?? "无标题").lineLimit(2)
                        }
                        .foregroundStyle(event.endDate <= now ? Color.secondary : .primary)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
    }

    private func access(_ type: EKEntityType, _ status: EKAuthorizationStatus) -> some View {
        let name = type == .event ? "日历" : "提醒事项"
        return VStack(alignment: .leading, spacing: 8) {
            Text(status == .denied || status == .restricted ? "无法访问\(name)，请在系统设置的“隐私与安全性”中检查权限。" :
                    type == .event ? "允许访问日历后显示今天的安排。" : "允许访问提醒事项后可查看并完成到期的待办。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if status == .notDetermined || status == .writeOnly {
                    Button("允许访问" + name) {
                        Task {
                            do {
                                if type == .event { _ = try await store.requestFullAccessToEvents() }
                                else { _ = try await store.requestFullAccessToReminders() }
                            } catch { self.error = error.localizedDescription }
                            refresh()
                        }
                    }
                }
                let pane = type == .event ? "Calendars" : "Reminders"
                Link("系统设置", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
            }.buttonStyle(.borderless)
        }
    }

    private func refresh() {
        eventAccess = EKEventStore.authorizationStatus(for: .event)
        reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
        let day = Calendar.current.dateInterval(of: .day, for: now)!
        events = eventAccess == .fullAccess ? store.events(matching:
            store.predicateForEvents(withStart: day.start, end: day.end, calendars: nil))
            .filter { $0.status != .canceled && $0.startDate < day.end && $0.endDate > day.start }
            .sorted { $0.startDate < $1.startDate } : []
        if let request { store.cancelFetchRequest(request) }
        guard reminderAccess == .fullAccess else { reminders = []; request = nil; return }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: day.end, calendars: nil)
        request = store.fetchReminders(matching: predicate) { results in
            let items = results?.compactMap { item -> Reminder? in
                guard let components = item.dueDateComponents, let due = Calendar.current.date(from: components),
                      due < day.end, !item.isCompleted else { return nil }
                return Reminder(id: item.calendarItemIdentifier, title: item.title ?? "无标题",
                                due: due, timed: components.hour != nil)
            }.sorted { $0.due < $1.due }
            Task { @MainActor in
                request = nil
                if let items { reminders = items }
                else { error = "无法读取提醒事项。" }
            }
        }
    }

    private func finish(_ item: Reminder) {
        guard let reminder = store.calendarItem(withIdentifier: item.id) as? EKReminder,
              !reminder.isCompleted else { refresh(); return }
        reminder.isCompleted = true
        do {
            try store.save(reminder, commit: true)
            error = nil
            refresh()
        } catch {
            reminder.isCompleted = false
            self.error = error.localizedDescription
        }
    }
}

extension TodayModel {
    func agendaContext() async throws -> String {
        let store = EKEventStore()
        let day = Calendar.current.dateInterval(of: .day, for: Date())!
        var context = "日期 \(localDay(day.start))。"
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            let events = store.events(matching: store.predicateForEvents(withStart: day.start, end: day.end, calendars: nil))
            context += "日程 " + events.filter { $0.status != .canceled }.map {
                ($0.isAllDay ? "全天" : $0.startDate.formatted(date: .omitted, time: .shortened) + "–" + $0.endDate.formatted(date: .omitted, time: .shortened)) + " " + ($0.title ?? "")
            }.joined(separator: "\n")
        } else { context += "未授权日历。" }
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            throw FacetError("请先在控制台允许访问提醒事项。")
        }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: day.end, calendars: nil)
        let titles: [String] = try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                guard let items else { continuation.resume(throwing: FacetError("无法读取提醒事项。")); return }
                continuation.resume(returning: items.map { ($0.dueDateComponents?.date?.formatted() ?? "") + " " + ($0.title ?? "") })
            }
        }
        return context + "\n今日及逾期待办\n" + titles.joined(separator: "\n")
    }

    func addReminders(_ titles: [String]) throws {
        let store = EKEventStore()
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess,
              let calendar = store.defaultCalendarForNewReminders() else { throw FacetError("无法访问默认提醒事项列表。") }
        for title in titles {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = calendar
            reminder.title = title
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: .now)
            try store.save(reminder, commit: false)
        }
        try store.commit()
    }
}
