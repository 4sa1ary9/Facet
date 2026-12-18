import FacetCore
import SwiftUI

struct ReadingSection: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    let now: Date
    private var day: String { localDay(now) }
    private var wish: String { model.wish.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let due = model.plan?.due(on: day) ?? []
        let today = due.filter { $0.day == day }
        let overdue = due.filter { $0.day < day }
        let next = localDay(Calendar.current.date(byAdding: .day, value: 1, to: now)!)
        let tomorrow = model.plan?.items.filter { $0.day == next } ?? []
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("今日阅读 · \(today.count)", systemImage: "book").font(.headline)
                    Spacer()
                    if let run = model.selectionRun {
                        ProgressView().controlSize(.small)
                        Button("取消选文") { run.cancel() }
                    } else {
                        Button("AI 挑选 3–5 篇", systemImage: "sparkles") { select(nil) }
                            .disabled(model.plan == nil).help("手动调用一次所选 Agent，保留已有安排")
                    }
                }
                HStack {
                    TextField("阅读愿望，比如复习 RAG 的分块策略", text: $model.wish)
                        .textFieldStyle(.roundedBorder).onSubmit { if !wish.isEmpty { select(wish) } }
                    Picker("安排到", selection: $model.tomorrow) {
                        Text("今天").tag(false)
                        Text("明天").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 102)
                    Button("找文档") { select(wish) }.disabled(wish.isEmpty)
                }.disabled(model.selectionRun != nil || model.plan == nil)
                if let message = model.selectionMessage {
                    Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                } else if today.isEmpty {
                    Text("今天还没有安排阅读。点击选文才会调用 AI。").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless).padding(.vertical, 8).selectionDisabled()
            rows(today)
        }
        .onChange(of: browser.revision, initial: true) { refresh() }
        .onChange(of: now) { refresh() }
        if !overdue.isEmpty {
            Section("此前未读完 · \(overdue.count)") { rows(overdue) }
        }
        if !tomorrow.isEmpty {
            DisclosureGroup("明天阅读 · \(tomorrow.count)") { rows(tomorrow) }
        }
    }

    private func rows(_ items: [PlannedReading]) -> some View {
        ForEach(items, id: \.path) { item in
            let target = model.plan?.targets[item.path]
            HStack(spacing: 12) {
                Button("已完成", systemImage: "circle") { change(item, .done) }
                    .labelStyle(.iconOnly).font(.title3).help("已完成")
                VStack(alignment: .leading, spacing: 3) {
                    Text(target.flatMap { browser.notes[$0]?.title } ?? item.path)
                        .fontWeight(.medium).lineLimit(1).help(item.path)
                    Text((item.day < day ? item.day + " · " : "") + item.reason)
                        .foregroundStyle(.secondary).font(.callout).lineLimit(2).help(item.reason)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if item.day != day {
                    Button("移到今天") { change(item, .today) }
                } else if let target {
                    Button("继续读") { browser.resume(target) }
                } else { Text("文件已移走").foregroundStyle(.secondary) }
                Menu("阅读安排", systemImage: "ellipsis.circle") {
                    if let target { Button("继续读") { browser.resume(target) } }
                    Button("已完成") { change(item, .done) }
                    if item.day <= day { Button("移到明天") { change(item, .tomorrow) } }
                    Menu("有价值，以后再读") {
                        Button("随机 3–7 天后") { change(item, .revisit) }
                        Button("同目录有新笔记时") { change(item, .similar) }.disabled(target == nil)
                    }
                    Divider()
                    Button("不读了") { change(item, .dismiss) }
                }.labelStyle(.iconOnly).menuIndicator(.hidden).help("阅读安排")
            }.padding(.vertical, 5).buttonStyle(.borderless).selectionDisabled()
        }
    }

    private func refresh() {
        guard let index = browser.index else { return }
        do {
            var plan = try ReadingPlan(index)
            try plan.matchNewNotes()
            model.plan = plan
        } catch { model.selectionMessage = error.localizedDescription }
    }

    private func change(_ item: PlannedReading, _ action: PlannedReading.Action) {
        guard let index = browser.index else { return }
        do {
            var plan = try ReadingPlan(index)
            try plan.change(item, to: action)
            model.plan = plan
            if action == .revisit, let next = plan.items.first(where: { $0.path == item.path }) {
                model.selectionMessage = "已安排在 \(next.day) 回访。"
            } else if action == .similar {
                model.selectionMessage = "同目录出现新笔记时，将一起列入今日阅读。"
            } else { model.selectionMessage = nil }
        } catch { refresh(); model.selectionMessage = error.localizedDescription }
    }

    private func select(_ wish: String?) {
        guard model.selectionRun == nil, let plan = model.plan else { return }
        let target = wish != nil && model.tomorrow ? Calendar.current.date(byAdding: .day, value: 1, to: .now)! : .now
        let date = localDay(target)
        let run = ProcessingRun()
        let agent = model.agent
        model.selectionRun = run
        model.selectionMessage = "\(agent.name) 正在为 \(date) 选文…"
        Task {
            defer { model.selectionRun = nil }
            do {
                let picks = try await Task.detached(priority: .userInitiated) { [recent = browser.recent] in
                    try plan.suggest(using: run, agent: agent, recent: recent, wish: wish, day: date)
                }.value
                guard !run.cancelled, let index = browser.index else { throw CancellationError() }
                var updated = try ReadingPlan(index)
                let result = try updated.add(picks, day: date, wish: wish)
                model.selectionMessage = result.message
                model.plan = updated
                if wish != nil && result.count > 0 { model.wish = "" }
            } catch {
                refresh()
                model.selectionMessage = run.cancelled ? "已取消选文。" : "选文失败：\(error.localizedDescription)"
            }
        }
    }
}
