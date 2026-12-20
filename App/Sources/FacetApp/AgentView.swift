import FacetCore
import SwiftUI

struct AgentChoice: View {
    @Bindable var model: TodayModel
    let preset: AgentPreset?

    var body: some View {
        let (backend, name) = model.agentPreferences.choice(preset)
        HStack {
            Picker("Agent", selection: $model.agentPreferences.agent) {
                Text("跟随预设").tag(RecordAgent?.none)
                ForEach(RecordAgent.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }.labelsHidden().frame(width: 132)
            TextField(name.isEmpty ? "\(backend.name) 默认模型" : name,
                      text: Binding(get: { model.agentPreferences.models[backend.rawValue] ?? "" },
                                    set: { model.agentPreferences.models[backend.rawValue] = $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
                .textFieldStyle(.roundedBorder).frame(minWidth: 115, maxWidth: 220)
                .help("输入本机 CLI 模型 ID，留空使用预设或 CLI 默认模型")
        }
        .disabled(model.busy)
    }
}

struct AgentResult: View {
    @State private var skipped = Set<String>()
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
                    ForEach(StudyArea.allCases, id: \.self) { area in
                        let group = picks.filter { $0.area == area }
                        if !group.isEmpty {
                            Text(area.rawValue).bold()
                            ForEach(group) { pick in
                                if let target = model.plan?.targets[pick.path] {
                                    let point = model.learning?.points[pick.id]
                                    Button(point?.title ?? browser.notes[target]?.title ?? pick.path) {
                                        browser.open(target, line: point?.line)
                                    }
                                    Text(pick.reason).foregroundStyle(.secondary)
                                }
                            }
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
                    Text("提醒事项候选 · \(day) 到期 · 生成后写入默认列表").bold()
                    ForEach(titles, id: \.self) { title in
                        Toggle(title, isOn: Binding(get: { !skipped.contains(title) }, set: { enabled in
                            if enabled { skipped.remove(title) } else { skipped.insert(title) }
                        }))
                    }.onAppear { skipped.removeAll() }
                }
                HStack {
                    switch pending {
                    case let .reminders(titles, day):
                        let chosen = titles.filter { !skipped.contains($0) }
                        Button("生成今日提醒事项（\(chosen.count)）") {
                            model.confirm(.reminders(chosen, day), browser: browser)
                        }.disabled(chosen.isEmpty).buttonStyle(.borderedProminent)
                    case .reading:
                        Button("加入候选区") { model.confirm(pending, browser: browser) }.buttonStyle(.borderedProminent)
                    case .study:
                        Button("采用自测题和重点") { model.confirm(pending, browser: browser) }.buttonStyle(.borderedProminent)
                    }
                    Button("放弃") { model.discardProposal() }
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
                    Button("续接上次") { model.newChat(resuming: previous) }.disabled(model.busy)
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
