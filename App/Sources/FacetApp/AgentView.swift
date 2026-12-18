import FacetCore
import SwiftUI

struct Turn: Identifiable {
    let id = UUID()
    let prompt, reply: String
    let links: [ResolvedLink]
}

enum Proposal {
    case reading([ReadingPlan.Pick], String, String?)
    case study(StudyAdvice, String)
    case reminders([String], String)
}

extension TodayModel {
    var preset: AgentPreset? { presets.first { $0.id == presetID } }
    var recordsPreset: AgentPreset? { presets.first { $0.output == .records } }

    func loadPresets() {
        guard !busy else { return }
        do {
            let previous = preset
            let records = recordsPreset
            presets = try Workspace(root).presets()
            if preset == nil { presetID = "ask" }
            if previous != preset { newChat() }
            if let records, records.agent != recordsPreset?.agent { refresh() }
        } catch { selectionMessage = error.localizedDescription }
    }

    func choice(_ preset: AgentPreset?) -> (RecordAgent, String) {
        let backend = agent ?? preset?.agent ?? .claude
        let model = models[backend.rawValue] ?? ""
        return (backend, model.isEmpty && backend == preset?.agent ? preset?.model ?? "" : model)
    }

    private var sessionKey: String {
        let (backend, model) = choice(preset)
        return "lastSession:\(root.path):\(presetID):\(backend.rawValue):\(model)"
    }

    var lastSession: String? { UserDefaults.standard.string(forKey: sessionKey) }

    func newChat() {
        session = nil
        conversation.removeAll()
        pending = nil
        selectionMessage = nil
    }

    func send(_ role: AgentPreset, browser: BrowserModel, instruction: String = "", context: String = "", next: Bool = false) {
        guard !busy else { return }
        if preset != role { newChat(); presetID = role.id }
        pending = nil
        if role.output == .records { process(); return }
        if role.output == .study || role.output == .picks { refreshStudy(browser) }
        let index = browser.index
        let learning = self.learning
        if (role.output == .study || role.output == .picks) && learning == nil {
            selectionMessage = selectionMessage ?? "正在准备索引，请稍后重试。"
            return
        }
        let (agent, model) = choice(role)
        let current = ProcessingRun()
        let date = next ? localDay(Calendar.current.date(byAdding: .day, value: 1, to: .now)!) : localDay(.now)
        let input = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = (input.isEmpty ? role.name : input) + context
        let origin = browser.path
        let recent = browser.recent
        let key = sessionKey
        let previous = role.output == .text ? session : nil
        run = current
        selectionMessage = "\(agent.name) · \(role.name)…"
        Task {
            defer { run = nil }
            do {
                if role.output == .picks, let plan = learning?.plan {
                    let wish = input.isEmpty ? nil : input
                    let valid = try await Task.detached(priority: .userInitiated) {
                        let picks = try plan.suggest(using: current, agent: agent, recent: recent, wish: wish, day: date, model: model, preset: role)
                        return plan.validPicks(picks, day: date)
                    }.value
                    guard !current.cancelled else { throw CancellationError() }
                    guard !valid.isEmpty else { throw FacetError("没有符合要求的新文档。") }
                    pending = .reading(valid, date, wish)
                    selectionMessage = "建议安排在 \(date)"
                    return
                }
                var prompt = request
                if role.output == .reminders {
                    prompt += "\n" + (try await agendaContext())
                    prompt += "\n仅返回 JSON {\"reminders\":[\"新增待办标题\"]}，最多十条，今天到期。"
                }
                let response = try await Task.detached(priority: .userInitiated) { [prompt, root] in
                    var prompt = prompt
                    if role.output == .study, let learning, let index { prompt += "\n" + (try index.studyPrompt(learning)) }
                    return try current.ask(agent, workspace: root, preset: role, prompt: prompt, model: model, session: previous)
                }.value
                guard !current.cancelled else { throw CancellationError() }
                selectionMessage = nil
                switch role.output {
                case .study:
                    let advice = try response.decode(StudyAdvice.self)
                    guard let learning else { throw FacetError("学习计划不可用。") }
                    try advice.validate(learning)
                    pending = .study(advice, date)
                case .reminders:
                    let tasks = try response.decode(ReminderAdvice.self)
                    try tasks.validate()
                    if tasks.reminders.isEmpty { selectionMessage = "没有建议新增的待办。" }
                    else { pending = .reminders(tasks.reminders, date) }
                case .text:
                    session = response.session
                    UserDefaults.standard.set(session, forKey: key)
                    if session == nil { selectionMessage = "没有收到会话 ID，下次将新开会话。" }
                    conversation.append(Turn(prompt: request, reply: response.text, links: index?.citations(response.text, from: origin) ?? []))
                case .picks, .records: break
                }
            } catch {
                selectionMessage = current.cancelled ? "已取消调用。" : error.localizedDescription
            }
        }
    }

    func confirm(_ proposal: Proposal, browser: BrowserModel) {
        do {
            switch proposal {
            case let .reading(picks, date, wish):
                refreshStudy(browser)
                guard var plan else { return }
                guard date >= localDay(.now) else { throw FacetError("日期已过，请重新选文。") }
                selectionMessage = try plan.add(picks, day: date, wish: wish).message
                self.wish = ""
            case let .study(advice, day):
                guard day == localDay(.now) else { throw FacetError("日期已过，请重新规划。") }
                refreshStudy(browser)
                guard let learning else { return }
                try learning.confirm(advice)
                selectionMessage = "已将自测题和重点加入今日学习。"
            case let .reminders(titles, day):
                guard day == localDay(.now) else { throw FacetError("日期已过，请重新规划。") }
                try addReminders(titles)
                selectionMessage = "已添加 \(titles.count) 条提醒事项。"
            }
            pending = nil
            refreshStudy(browser)
        } catch { selectionMessage = error.localizedDescription }
    }
}

struct AgentChoice: View {
    @Bindable var model: TodayModel
    let preset: AgentPreset?

    var body: some View {
        let (backend, name) = model.choice(preset)
        HStack {
            Picker("Agent", selection: $model.agent) {
                Text("跟随预设").tag(RecordAgent?.none)
                ForEach(RecordAgent.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }.labelsHidden().frame(width: 132)
            TextField(name.isEmpty ? "\(backend.name) 默认模型" : name,
                      text: Binding(get: { model.models[backend.rawValue] ?? "" },
                                    set: { model.models[backend.rawValue] = $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
                .textFieldStyle(.roundedBorder).frame(minWidth: 115, maxWidth: 220)
                .help("输入本机 CLI 模型 ID，留空使用预设或 CLI 默认模型")
        }
        .disabled(model.busy)
        .onChange(of: model.agent) { model.newChat(); model.refresh() }
        .onChange(of: model.models) { model.newChat() }
    }
}

struct AgentResult: View {
    let model: TodayModel
    let browser: BrowserModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.conversation.suffix(compact ? 1 : model.conversation.count)) { turn in
                Text(turn.prompt).foregroundStyle(.secondary).lineLimit(compact ? 2 : nil)
                Text(turn.reply).textSelection(.enabled)
                ForEach(Array(turn.links.enumerated()), id: \.offset) { _, link in
                    if let path = link.path {
                        Button(path, systemImage: "doc.text") { browser.open(path, line: link.line) }
                    }
                }
            }
            if let message = model.selectionMessage { Text(message).textSelection(.enabled).foregroundStyle(.secondary) }
            if let run = model.run {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.active ?? "处理中")
                    Button("取消") { run.cancel() }
                }
            }
            if let pending = model.pending {
                switch pending {
                case let .reading(picks, _, _):
                    ForEach(picks, id: \.path) { pick in
                        if let path = pick.path, let target = model.plan?.targets[path] {
                            Button(path) { browser.resume(target) }
                            Text(pick.reason ?? "").foregroundStyle(.secondary)
                        }
                    }
                case let .study(advice, _):
                    ForEach(advice.items, id: \.ids) { group in
                        Text(group.ids.compactMap { model.learning?.points[$0]?.title }.joined(separator: "、")).bold()
                        Text(group.question)
                        Text(group.reason).foregroundStyle(.secondary)
                        DisclosureGroup("查看重点与材料") {
                            Text(group.keyPoints.joined(separator: "\n"))
                            ForEach(group.materials, id: \.self) { path in Button(path) { browser.resume(path) } }
                        }
                    }
                case let .reminders(titles, day):
                    Text("将写入默认提醒事项列表 · \(day)").bold()
                    ForEach(titles, id: \.self) { Text("• " + $0) }
                }
                HStack {
                    Button("确认采用") { model.confirm(pending, browser: browser) }.buttonStyle(.borderedProminent)
                    Button("放弃") { model.pending = nil; model.selectionMessage = nil }
                }.disabled(model.busy)
            }
        }.buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AgentPage: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    @State private var include = false
    @State private var selection = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                AgentChoice(model: model, preset: model.preset)
                Spacer()
                if model.preset?.output == .text, model.session == nil, let previous = model.lastSession {
                    Button("续接上次") {
                        model.session = previous
                        model.selectionMessage = "下一条消息将续接上次会话。"
                    }.disabled(model.busy)
                }
                Button("新对话") { model.newChat() }.disabled(model.busy)
            }
            if let role = model.preset {
                Label(role.name, systemImage: role.icon).font(.headline)
                Text(role.body).foregroundStyle(.secondary).lineLimit(3).help(role.body)
                Text(([role.scope] + role.skills + role.tools).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        AgentResult(model: model, browser: browser)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .onChange(of: model.conversation.count) { reader.scrollTo("end") }
                }
                if role.output == .text, let path = browser.path {
                    Toggle(selection.isEmpty ? "附上当前笔记 · \(path)" : "附上选区 · \(selection.count) 字", isOn: $include)
                        .lineLimit(1)
                }
                HStack(alignment: .bottom) {
                    if role.output != .records {
                        TextField("输入指令…", text: $model.draft, axis: .vertical)
                            .lineLimit(1...6).textFieldStyle(.roundedBorder)
                    }
                    Button(role.output == .text ? "发送" : role.name) {
                        var context = ""
                        if include && role.output == .text, let path = browser.path {
                            context = "\n资料 [[@\(path)]]\n" + (selection.isEmpty ? browser.editor.textView.string : selection)
                        }
                        model.send(role, browser: browser, instruction: model.draft, context: context)
                        model.draft = ""
                    }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                }.disabled(model.busy)
            } else {
                Text(model.selectionMessage ?? "请加载预设。").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
        .onAppear {
            let view = browser.editor.textView
            let range = view.selectedRange()
            if range.length > 0 { selection = (view.string as NSString).substring(with: range) }
        }
    }
}
