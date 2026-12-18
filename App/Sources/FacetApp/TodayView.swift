import FacetCore
import SwiftUI

private struct Action {
    let title, symbol: String
    let perform: () -> Void
    init(_ title: String, _ symbol: String, _ perform: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.perform = perform
    }
}

private struct Row: Identifiable {
    let id, title, subtitle, symbol: String
    var busy = false
    var failed = false
    var actions: [Action]
}

struct TodayView: View {
    let model: TodayModel
    let browser: BrowserModel
    @State private var now = Date()
    private var themes = ThemeChoice()
    @State private var selection: String?
    @State private var decision: Record?
    @State private var choosingAgent = false
    @FocusState private var focused: Bool

    var body: some View {
        let sections = groups()
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { proxy in
                let wide = proxy.size.width >= 850
                HStack(alignment: .top, spacing: 0) {
                    List(selection: $selection) {
                        if model.busy || model.pending != nil || model.selectionMessage != nil || !model.conversation.isEmpty {
                            AgentResult(model: model, browser: browser, compact: true)
                                .padding(.vertical, 8).selectionDisabled()
                        }
                        ReadingSection(model: model, browser: browser, now: now)
                        if !wide { sidebar(sections) }
                    }
                    .padding(.horizontal, 12)
                    if wide {
                        Divider()
                        List(selection: $selection) { sidebar(sections) }
                            .padding(.horizontal, 6)
                            .frame(width: min(360, proxy.size.width * 0.34))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .listStyle(.inset)
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in now = .now }
        .contextMenu(forSelectionType: String.self) { ids in
            ForEach(row(ids, in: sections)?.actions ?? [], id: \.title) { action in
                Button(action.title, systemImage: action.symbol, action: action.perform)
            }
        } primaryAction: { ids in
            row(ids, in: sections)?.actions.first?.perform()
        }
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(keys: [.space, .return]) { _ in
            guard !(NSApp.keyWindow?.firstResponder is NSTextView), let selection, let action = row([selection], in: sections)?.actions.first else { return .ignored }
            action.perform()
            return .handled
        }
        .tint(themes.active.palette.accent)
        .frame(minWidth: 370, minHeight: 350)
        .toolbar {
            Button("处理投递", systemImage: "play", action: model.process)
                .labelStyle(.titleAndIcon).keyboardShortcut("r").disabled(model.busy)
        }
        .sheet(isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } })) {
            if let decision { DecisionView(record: decision, model: model) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(now, format: .dateTime.month().day().weekday(.wide))
                    .font(.title.bold()).environment(\.locale, Locale(identifier: "zh_CN"))
                if let study = model.learning {
                    let reviews = study.reviews.count
                    Text("待复习 \(reviews) · 继续读 \(study.reading.count) · 新知识 \(study.selected.count - reviews)")
                        .foregroundStyle(.secondary).font(.callout).monospacedDigit()
                }
            }
            Spacer(minLength: 0)
            Button {
                choosingAgent.toggle()
            } label: {
                Label(model.agentPreferences.agent?.name ?? "跟随预设", systemImage: "slider.horizontal.3")
            }
            .help("选择 Agent 与模型")
            .popover(isPresented: $choosingAgent) { AgentChoice(model: model, preset: model.preset).frame(width: 356).padding() }
            Menu("快速操作", systemImage: "sparkles") {
                ForEach(model.presets.filter { $0.quick && $0.output != .records }) { role in
                    Button(role.name, systemImage: role.icon) { model.send(role, browser: browser) }
                        .help(role.body)
                }
            }.fixedSize().disabled(model.busy)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 24).padding(.vertical, 14)
    }

    @ViewBuilder private func sidebar(_ sections: [(String, [Row])]) -> some View {
        Section {
            AgendaView(now: now).padding(.vertical, 10).selectionDisabled()
        }
        ForEach(sections, id: \.0) { title, items in
            Section(title) {
                ForEach(items) { row in
                    TodayRow(row: row, selected: selection == row.id)
                        .tag(row.id)
                        .selectionDisabled(row.actions.isEmpty)
                }
            }
        }
        let recent = browser.recent.compactMap { browser.notes[$0] }.prefix(5)
        if !recent.isEmpty {
            DisclosureGroup("最近打开") {
                ForEach(recent, id: \.path) { item in
                    Button { browser.resume(item.path) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text").font(.title3).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).fontWeight(.medium).lineLimit(1)
                                Text(item.path).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            if let line = browser.readingLines[item.path] {
                                Text("读到第 \(line + 1) 行").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(RecentButton()).help(item.path)
                }
            }
        }
    }

    private func row(_ ids: Set<String>, in sections: [(String, [Row])]) -> Row? {
        sections.lazy.flatMap(\.1).first { ids.contains($0.id) }
    }

    private func groups() -> [(String, [Row])] {
        let inbox = model.inbox
        func open(_ path: String) -> Action { Action(Copy.record, "doc") { model.open(path) } }
        func symbol(_ item: Record) -> String {
            switch item["type"] {
            case "decision": "checkmark.seal"
            case "idea": "lightbulb"
            case "summary": "text.alignleft"
            case "quote": "quote.bubble"
            case "link": "link"
            case "file": "doc"
            default: "note.text"
            }
        }
        let due = inbox.decisions.map { item in
            Row(id: "due/" + item.path, title: inbox.reviews[item.path]?.conclusion ?? item.title,
                subtitle: item["created"].map { Copy.created + " " + $0.prefix(10) } ?? "", symbol: symbol(item),
                actions: [Action(Copy.details, "info.circle") { decision = item }, open(item.path)])
        }
        let pending = inbox.pending.map { item in
            let slot = item["slot"] ?? ""
            let time = item.scheduled.map(relative) ?? ""
            return Row(id: item.path, title: item.title, subtitle: "\(model.names[slot] ?? Copy.slotName(slot)) · \(time)",
                       symbol: symbol(item), busy: model.active == item.path, actions: [open(item.path)])
        }
        let failed = inbox.failed.map { item in
            Row(id: item.path, title: item.title, subtitle: item["error"] ?? "", symbol: symbol(item),
                failed: true, actions: [open(item.path)])
        }
        let check = inbox.check.enumerated().map { index, item in
            return Row(id: "check/\(index)", title: item.path, subtitle: "\(Copy.generated)：\(item.result)（\(Copy.changed)）", symbol: "doc.badge.clock",
                       actions: [Action(Copy.output, "arrow.up.right.square") { model.openResult(item.result) }, open(item.path),
                                 Action(Copy.resolved, "checkmark.circle") { model.resolve(item.path, result: item.result) }])
        }
        let reading = inbox.reading.enumerated().map { index, item in
            Row(id: "read/\(index)", title: item.title, subtitle: item.url?.absoluteString ?? item.path,
                symbol: item.url == nil ? "note.text" : "link", actions: [
                    Action(Copy.open, "arrow.up.right.square") {
                        if let url = item.url { NSWorkspace.shared.open(url) } else { model.open(item.path) }
                    },
                    Action(Copy.done, "checkmark.circle") { model.finish(item) }
                ])
        }
        let hints = (inbox.hints + [model.message].compactMap { $0 }).enumerated().map { i, text in
            Row(id: "hint/\(i)", title: text, subtitle: "", symbol: "info.circle", actions: [])
        }
        return [(Copy.due, due), (Copy.pending, pending), (Copy.failed, failed), (Copy.check, check),
                (Copy.reading, reading), (Copy.hints, hints)].filter { !$0.1.isEmpty }
    }

    private func relative(_ date: Date) -> String {
        let calendar = Calendar.current
        if date < Date() {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            return formatter.localizedString(for: date, relativeTo: .now)
        }
        let time = String(date.ISO8601Format(.init(timeZone: .current)).dropFirst(11).prefix(5))
        if calendar.isDateInTomorrow(date) { return Copy.tomorrow + " " + time }
        if calendar.isDateInToday(date) {
            return (calendar.component(.hour, from: date) >= 18 ? Copy.tonight : Copy.today) + " " + time
        }
        return localDay(date) + " " + time
    }
}

private struct TodayRow: View {
    let row: Row
    let selected: Bool
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 10) {
            let icon = Image(systemName: row.symbol).frame(width: 22)
            if row.failed { icon.foregroundStyle(.orange) }
            else { icon.foregroundStyle(.tint) }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).lineLimit(1).help(row.title)
                if !row.subtitle.isEmpty {
                    Text(row.subtitle).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(row.failed ? 2 : 1).help(row.subtitle)
                }
                if row.failed { Text(Copy.retry).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.busy { ProgressView().controlSize(.small).accessibilityLabel(Copy.working) }
            actions.labelStyle(.iconOnly).buttonStyle(.borderless)
                .opacity(hovered || selected ? 1 : 0).allowsHitTesting(hovered || selected)
        }
        .padding(.vertical, 4)
        .onHover { hovered = $0 }
    }

    private var actions: some View {
        ForEach(row.actions, id: \.title) { action in
            Button(action.title, systemImage: action.symbol, action: action.perform).help(action.title)
        }
    }
}

private struct RecentButton: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(.tint.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .onHover { hovering = $0 }
    }
}
