import FacetCore
import SwiftUI

private struct Action {
    let title, symbol: String
    let disabled: Bool
    let perform: () -> Void
    init(_ title: String, _ symbol: String, disabled: Bool = false, _ perform: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.disabled = disabled
        self.perform = perform
    }
}

private struct Row: Identifiable {
    let id, title, subtitle, symbol: String
    var busy = false
    var failed = false
    var actions: [Action]
}

struct StudyPreferences: DynamicProperty {
    static let allDays = 0
    @AppStorage(DefaultsKey.dailyRecommendation) var dailyRecommendation = TodayModel.defaultDailyRecommendation
    @AppStorage("showAgenda") var showAgenda = true
    @AppStorage("recentCount") var recentCount = 5
    @AppStorage("historyDays") var historyDays = allDays
}

struct TodayView: View {
    let model: TodayModel
    let browser: BrowserModel
    var showingAgent = false
    var sidePanel = false
    @State private var recentExpanded = true
    @State private var now = Date()
    private var preferences = StudyPreferences()
    private var themes = ThemeChoice()
    @FocusState private var selection: String?
    @State private var decision: Record?

    private var recommendationID: String? {
        guard NSApp.isActive, !browser.refreshing, !model.busy, model.readingPreset != nil,
              let day = model.learning?.day else { return nil }
        if model.recommendAfterResearch { return "research-" + day }
        return preferences.dailyRecommendation ? day : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if !sidePanel, let session = model.review {
                ReviewSessionView(session: session, model: model, browser: browser)
            } else {
                header.workspaceHeader()
                dashboard
                    // 应用在后台时不调用，避免夜里跨天后自行运行。
                    .task(id: recommendationID) {
                        guard recommendationID != nil else { return }
                        model.recommendIfNeeded(browser)
                    }
            }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in now = .now }
        .tint(.ink)
        .background(themes.active.isDark ? themes.active.palette.background : Color.clear)
        .frame(minWidth: 370, minHeight: 350)
        .sheet(isPresented: Binding(get: { decision != nil }, set: { if !$0 { decision = nil } })) {
            if let decision { DecisionView(record: decision, model: model) }
        }
    }

    private var dashboard: some View {
        let sections = groups()
        return GeometryReader { proxy in
            let showSidebar = preferences.showAgenda || !sections.urgent.isEmpty || !sections.other.isEmpty || (preferences.recentCount > 0 && !browser.recent.isEmpty)
            let width = proxy.size.width
            let wide = !sidePanel && browser.companion == nil && width >= 850 && showSidebar
            // 主栏在正中，侧栏占右侧余下的位置。窗口较窄时并排，优先保证主栏宽度。
            let centered = wide && width >= 1160
            let secondary = centered ? min(400, max(280, (width - 860) / 2)) : wide ? min(400, width * 0.35) : 0
            let primary = min(860, width - secondary * (centered ? 2 : 1))
            let main = VStack(alignment: .leading, spacing: 14) {
                if !wide { cards(sections.urgent) }
                if !showingAgent && ((model.busy && !model.recommending) || model.pending != nil || model.selectionMessage != nil || model.quickReply != nil || !model.conversation.isEmpty) {
                    AgentResult(model: model, browser: browser, compact: true).dashboardCard()
                }
                if browser.refreshing && browser.revision == 0 {
                    ProgressView("正在索引工作区…")
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    ReadingSection(model: model, browser: browser, now: now, compact: sidePanel || primary - (wide ? 24 : 32) < 520)
                }
                if !wide { sidebar(sections.other) }
            }
            Group {
                if centered {
                    // 滚动条贴窗口右缘，两侧空白处也能滚动主栏。
                    ScrollView {
                        main.padding(16).frame(width: primary)
                            .padding(.leading, (width - primary) / 2).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .overlay(alignment: .topLeading) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) { cards(sections.urgent); sidebar(sections.other) }.padding(.vertical, 16)
                        }
                        // 右缘已有主栏的滚动条。系统设为始终显示滚动条时，再出现一条会挤窄卡片。
                        .scrollIndicators(.never)
                        .frame(width: secondary - 16).padding(.leading, (width + primary) / 2)
                    }
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView { main.padding(16).padding(.trailing, wide ? -8 : 0) }.frame(width: primary)
                        if wide {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 14) { cards(sections.urgent); sidebar(sections.other) }
                                    .padding(16).padding(.leading, -8)
                            }.frame(width: secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.primary.opacity(0.035))
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(now, format: .dateTime.month().day()).interfaceFont(.title2).fontWeight(.semibold)
                Text(now, format: .dateTime.weekday(.wide)).foregroundStyle(.secondary)
            }
            .environment(\.locale, Locale(identifier: "zh_CN"))
            if browser.refreshing && browser.revision > 0 {
                ProgressView().controlSize(.small).help("正在更新索引…")
            }
            Spacer(minLength: 0)
            AgentChoice(model: model, preset: model.preset)
                .labelStyle(.iconOnly).accessibilityLabel("Agent 与模型")
                .pointerStyle(model.busy ? .default : .link)
            Menu("快速操作") {
                // 投递有单独的入口，主线要先填目标，都不能在这里直接运行。
                ForEach(model.presets.filter { $0.quick && $0.output != .records && $0.output != .track }) { role in
                    Button(role.name, systemImage: role.icon) { model.send(role, browser: browser) }
                        .help(role.body)
                }
            }.menuStyle(.borderlessButton).fixedSize().disabled(model.busy)
                .pointerStyle(model.busy ? .default : .link)
        }
        .buttonStyle(.quiet)
        .padding(.horizontal, 18)
    }

    private typealias Card = (title: String, items: [Row], run: ProcessingRun?)

    private func cards(_ sections: [Card]) -> some View {
        ForEach(sections, id: \.title) { title, items, run in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).interfaceFont(.headline)
                    if let run {
                        Spacer()
                        Text(Copy.working).foregroundStyle(.secondary)
                        Text(run.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                        Button("停止", action: model.stopProcessing).buttonStyle(.quiet)
                    }
                }
                ForEach(items) { row in
                    TodayRow(row: row)
                        .contentShape(Rectangle())
                        .background(.tint.opacity(selection == row.id ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
                        .onTapGesture(count: 2) { row.actions.first?.perform() }
                        .onTapGesture { selection = row.id }
                        .focusable(!row.actions.isEmpty)
                        .focused($selection, equals: row.id)
                        .onKeyPress(keys: [.space, .return]) { _ in
                            guard let action = row.actions.first else { return .ignored }
                            action.perform()
                            return .handled
                        }
                        .contextMenu {
                            ForEach(row.actions, id: \.title) { action in
                                Button(action.title, systemImage: action.symbol, action: action.perform).disabled(action.disabled)
                            }
                        }
                }
            }.dashboardCard()
        }
    }

    @ViewBuilder private func sidebar(_ sections: [Card]) -> some View {
        if preferences.showAgenda { AgendaView(now: now) }
        cards(sections)
        let recent = browser.recent.compactMap { browser.notes[$0] }.prefix(max(0, preferences.recentCount))
        if !recent.isEmpty {
            DisclosureGroup("最近打开", isExpanded: $recentExpanded) {
                ForEach(recent, id: \.path) { item in
                    Button { browser.resume(item.path) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text").interfaceFont(.title3).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).fontWeight(.medium).lineLimit(1)
                                Text(item.path).interfaceFont(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            if let position = browser.readingPosition(item.path) {
                                Text(position).interfaceFont(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(RecentButton()).pointerStyle(.link).help(item.path)
                }
            }.dashboardCard()
        }
    }

    private func groups() -> (urgent: [Card], other: [Card]) {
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
            let time = model.active == item.path ? Copy.working : item.scheduled.map(relative) ?? ""
            let name = model.names[slot] ?? DeliveryMethod(rawValue: slot).map(Copy.slotName) ?? slot
            return Row(id: item.path, title: item.title, subtitle: "\(name) · \(time)",
                       symbol: symbol(item), busy: model.active == item.path, actions: [open(item.path)])
        }
        let failed = inbox.failed.map { item in
            Row(id: item.path, title: item.title, subtitle: item["error"] ?? "", symbol: symbol(item), failed: true, actions: [
                open(item.path),
                Action("重新处理", "arrow.clockwise", disabled: model.deliveryRun != nil) {
                    model.process(.retry(item.path), browser: browser)
                },
            ])
        }
        let check = inbox.check.enumerated().map { index, item in
            return Row(id: "check/\(index)", title: item.path, subtitle: "\(Copy.generated)：\(item.result)（\(Copy.changed)）", symbol: "doc.badge.clock",
                       actions: [Action(Copy.output, "arrow.up.right.square") { model.openResult(item.result, browser: browser) }, open(item.path),
                                 Action(Copy.resolved, "checkmark.circle") { model.resolve(item.path, result: item.result) }])
        }
        let recent = (browser.index?.recentNotes(in: inbox) ?? []).compactMap { path -> Row? in
            guard let note = browser.notes[path] else { return nil }
            var actions = [Action("打开笔记", "doc") { browser.resume(path) }]
            if let learning = model.learning, learning.activeTask(for: path) == nil {
                actions.append(Action("加入阅读候选", "book") { model.offerReading(path, browser: browser) })
            }
            return Row(id: "recent/" + path, title: note.title, subtitle: path, symbol: "doc.text", actions: actions)
        }
        let reading = inbox.reading.enumerated().map { index, item in
            Row(id: "read/\(index)", title: item.title, subtitle: item.url?.absoluteString ?? item.path,
                symbol: item.url == nil ? "note.text" : "link", actions: [
                    Action(item.url == nil ? Copy.record : "打开链接", "arrow.up.right.square") {
                        if let url = item.url { NSWorkspace.shared.open(url) } else { model.open(item.path) }
                    },
                    Action("整理为笔记", "square.and.pencil", disabled: model.deliveryRun != nil) {
                        model.process(.organize(item), browser: browser)
                    },
                    Action(Copy.done, "checkmark.circle") { model.finish(item) },
                ])
        }
        let notices = model.deliveryHints.filter { !inbox.hints.contains($0) } + [model.message].compactMap { $0 }
        let hints = (inbox.hints + notices).enumerated().map { i, text in
            Row(id: "hint/\(i)", title: text, subtitle: "", symbol: "info.circle",
                actions: i < inbox.hints.count ? [] : [Action("关闭提示", "xmark", model.clearHints)])
        }
        let urgent: [Card] = [(Copy.due, due, nil), (Copy.failed, failed, nil), (Copy.check, check, nil)]
        let other: [Card] = [(Copy.pending, pending, model.deliveryRun), (Copy.integrated, recent, nil),
                             (Copy.reading, reading, nil), (Copy.hints, hints, nil)]
        func visible(_ card: Card) -> Bool { !card.items.isEmpty || card.run != nil }
        return (urgent.filter(visible), other.filter(visible))
    }

    private func relative(_ date: Date) -> String {
        let calendar = Calendar.current
        if date <= .now { return "已到期" }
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

    var body: some View {
        HStack(spacing: 10) {
            let icon = Image(systemName: row.symbol).frame(width: 22)
            if row.failed { icon.foregroundStyle(.orange) }
            else { icon.foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).lineLimit(1).help(row.title)
                if !row.subtitle.isEmpty {
                    Text(row.subtitle).interfaceFont(.callout).foregroundStyle(.secondary)
                        .lineLimit(row.failed ? 2 : 1).help(row.subtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.busy { ProgressView().controlSize(.small).accessibilityLabel(Copy.working) }
            ForEach(row.actions, id: \.title) { action in
                Button(action.title, systemImage: action.symbol, action: action.perform)
                    .disabled(action.disabled).pointerStyle(action.disabled ? .default : .link).help(action.title)
            }.labelStyle(.iconOnly).buttonStyle(.quiet)
        }
        .padding(.vertical, 4)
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

extension View {
    func dashboardCard() -> some View {
        modifier(DashboardCard())
    }
}

private struct DashboardCard: ViewModifier {
    private var themes = ThemeChoice()

    func body(content: Content) -> some View {
        let theme = themes.active
        let fill = theme.isDark ? theme.palette.background.mix(with: .white, by: 0.08) : Color(nsColor: .controlBackgroundColor)
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(fill, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.09), lineWidth: 1) }
    }
}
