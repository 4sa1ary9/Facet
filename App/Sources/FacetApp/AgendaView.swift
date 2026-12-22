import FacetCore
import EventKit
import SwiftUI

struct AgendaView: View {
    let now: Date
    @State private var store = EKEventStore()
    @State private var agenda: Agenda?
    @State private var reminders = [Agenda.Reminder]()
    @State private var error: String?
    @State private var request: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let agenda {
                if agenda.reminderAccess != .fullAccess && agenda.eventAccess != .fullAccess {
                    DisclosureGroup("连接提醒事项与日历") {
                        access(.reminder, agenda.reminderAccess)
                        access(.event, agenda.eventAccess)
                    }
                } else {
                    if agenda.reminderAccess == .fullAccess { tasks }
                    else { access(.reminder, agenda.reminderAccess) }
                    Divider()
                    if agenda.eventAccess == .fullAccess { schedule(agenda.events) }
                    else { access(.event, agenda.eventAccess) }
                }
            }
            if let error {
                Button(error + "  ·  重试") { self.error = nil; refresh() }.buttonStyle(.borderless)
            }
        }
        .onChange(of: now, initial: true) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged, object: store)) { _ in refresh() }
        .onDisappear(perform: cancelRequest)
    }

    private var tasks: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("提醒事项", systemImage: "checklist").interfaceFont(.headline)
            if reminders.isEmpty {
                Text(request == nil ? "没有到期的待办" : "正在读取…").foregroundStyle(.secondary)
            } else {
                ForEach(reminders) { item in
                    HStack {
                        Button { finish(item) } label: {
                            Image(systemName: "circle").interfaceFont(.title3)
                        }.buttonStyle(.borderless).pointerStyle(.link).accessibilityLabel("完成" + item.title)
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
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func schedule(_ events: [EKEvent]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("日程", systemImage: "calendar").interfaceFont(.headline)
            if events.isEmpty { Text("今天没有日程").foregroundStyle(.secondary) }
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
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func access(_ type: EKEntityType, _ status: EKAuthorizationStatus) -> some View {
        let name = type == .event ? "日历" : "提醒事项"
        return HStack {
            Label(type == .event ? "日程" : "提醒事项", systemImage: type == .event ? "calendar" : "checklist")
                .interfaceFont(.headline)
            Spacer()
            if status == .notDetermined || status == .writeOnly {
                Button("允许访问") {
                    Task {
                        do {
                            if type == .event { _ = try await store.requestFullAccessToEvents() }
                            else { _ = try await store.requestFullAccessToReminders() }
                        } catch { self.error = error.localizedDescription }
                        refresh()
                    }
                }.pointerStyle(.link).accessibilityLabel("允许访问" + name)
            } else { Text("未授权").foregroundStyle(.secondary) }
            let pane = type == .event ? "Calendars" : "Reminders"
            Link(destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!) {
                Image(systemName: "gearshape")
            }.pointerStyle(.link).accessibilityLabel("系统设置 · " + name).help("在系统设置中管理" + name + "权限")
        }
        .buttonStyle(.borderless)
        .help(type == .event ? "允许访问日历后显示今天的安排" : "允许访问提醒事项后可查看并完成到期的待办")
    }

    private func cancelRequest() {
        if let request { store.cancelFetchRequest(request) }
        request = nil
    }

    private func refresh() {
        cancelRequest()
        let current = Agenda(store: store, at: now)
        agenda = current
        guard current.reminderAccess == .fullAccess else { reminders = []; return }
        request = current.fetchReminders { result in
            // EventKit 的回调可能在取消前已经进入主队列。
            guard agenda === current, request != nil else { return }
            request = nil
            do { reminders = try result.get() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func finish(_ item: Agenda.Reminder) {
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
