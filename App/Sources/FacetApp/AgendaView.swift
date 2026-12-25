import FacetCore
import EventKit
import SwiftUI

struct AgendaView: View {
    let now: Date
    @AppStorage(DefaultsKey.reminderRange) private var reminderRange = AgendaRange.today
    @AppStorage(DefaultsKey.eventRange) private var eventRange = AgendaRange.today
    @State private var store = EKEventStore()
    @State private var agenda: Agenda?
    @State private var reminders: [Agenda.Reminder]?
    @State private var error: String?
    @State private var request: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let agenda {
                if agenda.reminderAccess != .fullAccess && agenda.eventAccess != .fullAccess {
                    DisclosureGroup("连接提醒事项与日历") {
                        access(.reminder, agenda.reminderAccess)
                        access(.event, agenda.eventAccess)
                    }.dashboardCard()
                } else {
                    Group {
                        if agenda.reminderAccess == .fullAccess { tasks(agenda.days) }
                        else { access(.reminder, agenda.reminderAccess) }
                    }.dashboardCard()
                    Group {
                        if agenda.eventAccess == .fullAccess { schedule(agenda) }
                        else { access(.event, agenda.eventAccess) }
                    }.dashboardCard()
                }
            }
            if let error {
                Button(error + "  ·  重试") { self.error = nil; refresh() }.buttonStyle(.quiet).dashboardCard()
            }
        }
        .onChange(of: now, initial: true) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged, object: store)) { _ in refresh() }
        .onDisappear(perform: cancelRequest)
    }

    private func tasks(_ days: [DateInterval]) -> some View {
        section(.reminder, "提醒的时间范围", $reminderRange, [.today, .tomorrow, .week],
                reminders.map { reminderRange.group($0, in: days) }) { item, _ in
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Button { finish(item) } label: { Image(systemName: "circle").interfaceFont(.title3) }
                    .buttonStyle(.quiet).pointerStyle(.link).help("标为完成").accessibilityLabel("完成" + item.title)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(2).help(item.title)
                    Group {
                        if item.due < days[0].start {
                            // 分天显示时左侧已标明逾期。
                            Text(item.due.formatted(.dateTime.month().day()) + (reminderRange.grouped ? "" : " · 逾期")).foregroundStyle(.orange)
                        } else if item.timed {
                            Text(item.due.formatted(date: .omitted, time: .shortened)).foregroundStyle(item.due < now ? Color.orange : .secondary)
                        }
                    }.interfaceFont(.callout).monospacedDigit()
                }
            }
        }
    }

    private func schedule(_ agenda: Agenda) -> some View {
        section(.event, "日程的时间范围", $eventRange, [.today, .threeDays, .week],
                eventRange.group(agenda.events, in: agenda.days)) { event, day in
            let color = event.color.map { Color(cgColor: $0) } ?? .accent
            HStack(spacing: 9) {
                Capsule().fill(color).frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(event.title).fontWeight(.medium).lineLimit(2).help(event.title)
                    Text(event.time(on: day ?? event.start)).interfaceFont(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(7).frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .opacity(event.end <= now ? 0.6 : 1)
            .accessibilityElement(children: .combine)
        }
    }

    // days 为 nil 表示仍在读取。
    private func section<Item: Identifiable>(
        _ type: EKEntityType, _ label: String, _ range: Binding<AgendaRange>, _ options: [AgendaRange],
        _ days: [AgendaRange.Day<Item>]?, @ViewBuilder row: @escaping (Item, Date?) -> some View
    ) -> some View {
        let segments = OptionSegments(label, selection: range, options: options.map { ($0, $0.title) }).fixedSize().controlSize(.small)
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { title(type); Spacer(minLength: 0); segments }
                VStack(alignment: .leading, spacing: 8) { title(type); segments }
            }
            if let days, !days.isEmpty {
                ForEach(days) { day in
                    let rows = VStack(alignment: .leading, spacing: 8) { ForEach(day.items) { row($0, day.date) } }
                    if range.wrappedValue.grouped {
                        HStack(alignment: .top, spacing: 12) { dayLabel(day.date); rows }
                    } else { rows }
                }
            } else {
                Text(days == nil ? (error == nil ? "正在读取…" : "无法读取") : range.wrappedValue.period + "没有" + name(type)).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dayLabel(_ date: Date?) -> some View {
        VStack(spacing: 1) {
            if let date {
                let today = Calendar.current.isDate(date, inSameDayAs: now)
                Text(date, format: .dateTime.weekday(.abbreviated)).interfaceFont(.caption)
                    .foregroundStyle(today ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary))
                Text(verbatim: "\(Calendar.current.component(.day, from: date))").interfaceFont(.title3).fontWeight(.semibold)
                    .foregroundStyle(today ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary)).monospacedDigit()
            } else {
                Text("逾期").interfaceFont(.caption).foregroundStyle(.orange)
            }
        }
        .frame(width: 30)
        .environment(\.locale, Locale(identifier: "zh_CN"))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func name(_ type: EKEntityType) -> String { type == .event ? "日程" : "提醒事项" }

    private func title(_ type: EKEntityType) -> some View {
        Label(name(type), systemImage: type == .event ? "calendar" : "checklist").interfaceFont(.headline).lineLimit(1)
    }

    private func access(_ type: EKEntityType, _ status: EKAuthorizationStatus) -> some View {
        let name = type == .event ? "日历" : "提醒事项"
        return HStack {
            title(type)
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
        .buttonStyle(.quiet)
        .help(type == .event ? "允许访问日历后显示近期日程" : "允许访问提醒事项后可查看并完成到期的待办")
    }

    private func cancelRequest() {
        if let request { store.cancelFetchRequest(request) }
        request = nil
    }

    private func refresh() {
        cancelRequest()
        let current = Agenda(store: store, at: now)
        agenda = current
        guard current.reminderAccess == .fullAccess else { reminders = nil; return }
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
