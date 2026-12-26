import SwiftUI

struct AgendaView: View {
    let now: Date
    @AppStorage(DefaultsKey.reminderRange) private var reminderRange = AgendaRange.today
    @AppStorage(DefaultsKey.eventRange) private var eventRange = AgendaRange.today
    @State private var agenda = Agenda()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let week = agenda.week {
                let permissions = week.permissions
                if !permissions.reminders.granted && !permissions.calendar.granted {
                    DisclosureGroup("连接提醒事项与日历") {
                        access(permissions.reminders)
                        access(permissions.calendar)
                    }.dashboardCard()
                } else {
                    Group {
                        if permissions.reminders.granted { tasks(week) }
                        else { access(permissions.reminders) }
                    }.dashboardCard()
                    Group {
                        if permissions.calendar.granted { schedule(week) }
                        else { access(permissions.calendar) }
                    }.dashboardCard()
                }
            }
            if let error = agenda.error {
                Button(error + "  ·  重试") { agenda.refresh(at: now, retry: true) }.buttonStyle(.quiet).dashboardCard()
            }
        }
        .onChange(of: now, initial: true) { agenda.refresh(at: now) }
        .onReceive(agenda.changes) { _ in agenda.refresh(at: now) }
        .onDisappear(perform: agenda.cancel)
    }

    private func tasks(_ week: Agenda.Week) -> some View {
        let days = week.days
        return section(week.permissions.reminders, "提醒的时间范围", $reminderRange, [.today, .tomorrow, .week],
                       agenda.reminders.map { reminderRange.group($0, in: days) }) { item, _ in
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Button { agenda.finish(item, at: now) } label: { Image(systemName: "circle").interfaceFont(.title3) }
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

    private func schedule(_ week: Agenda.Week) -> some View {
        section(week.permissions.calendar, "日程的时间范围", $eventRange, [.today, .threeDays, .week],
                eventRange.group(week.events, in: week.days)) { event, day in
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
        _ type: AgendaPermissions.Access, _ label: String, _ range: Binding<AgendaRange>, _ options: [AgendaRange],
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
                Text(days == nil ? (agenda.error == nil ? "正在读取…" : "无法读取") : range.wrappedValue.period + "没有" + name(type)).foregroundStyle(.secondary)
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

    private func name(_ type: AgendaPermissions.Access) -> String { type.isCalendar ? "日程" : type.name }

    private func title(_ type: AgendaPermissions.Access) -> some View {
        Label(name(type), systemImage: type.isCalendar ? "calendar" : "checklist").interfaceFont(.headline).lineLimit(1)
    }

    private func access(_ type: AgendaPermissions.Access) -> some View {
        HStack {
            title(type)
            Spacer()
            if type.canRequest {
                Button("允许访问") {
                    Task { await agenda.requestAccess(type) }
                }.pointerStyle(.link).accessibilityLabel("允许访问" + type.name)
            } else { Text("未授权").foregroundStyle(.secondary) }
            Link(destination: type.settingsURL) {
                Image(systemName: "gearshape")
            }.pointerStyle(.link).accessibilityLabel("系统设置 · " + type.name).help("在系统设置中管理" + type.name + "权限")
        }
        .buttonStyle(.quiet)
        .help(type.isCalendar ? "允许访问日历后显示近期日程" : "允许访问提醒事项后可查看并完成到期的待办")
    }
}
