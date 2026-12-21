import FacetCore
import SwiftUI

struct AgentChoice: View {
    let model: TodayModel
    let preset: AgentPreset?
    @State private var editing = false
    @State private var draft = AgentPreferences()

    var body: some View {
        let (current, name) = model.agentPreferences.choice(preset)
        Button {
            draft = model.agentPreferences
            editing = true
        } label: {
            Label(model.agentPreferences.agent?.name ?? "跟随预设", systemImage: "slider.horizontal.3")
        }
        .disabled(model.busy)
        .help("选择 Agent 与模型 · " + current.name + (name.isEmpty ? " 默认模型" : " · " + name))
        .popover(isPresented: $editing) {
            let (backend, presetModel) = AgentPreferences(agent: draft.agent).choice(preset)
            VStack(alignment: .leading, spacing: 12) {
                Text("Agent 与模型").interfaceFont(.headline)
                LabeledContent("Agent") {
                    Picker("Agent", selection: $draft.agent) {
                        Text("跟随预设").tag(RecordAgent?.none)
                        ForEach(RecordAgent.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                    }.labelsHidden()
                }
                LabeledContent("模型 ID") {
                    TextField(presetModel.isEmpty ? "默认模型" : presetModel, text: Binding(
                        get: { draft.models[backend.rawValue] ?? "" },
                        set: { draft.models[backend.rawValue] = $0.isEmpty ? nil : $0 }
                    )).textFieldStyle(.roundedBorder)
                }
                Text("模型 ID 对所有使用 \(backend.name) 的预设生效。留空使用预设或 CLI 默认值。")
                    .interfaceFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.session != nil || !model.conversation.isEmpty || model.pending != nil {
                    Text("更改配置将开始新对话，并清除待确认的建议。").foregroundStyle(.secondary)
                }
                HStack {
                    Button("恢复默认模型") { draft.models[backend.rawValue] = nil }
                        .disabled(draft.models[backend.rawValue, default: ""].isEmpty)
                    Spacer()
                    Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("应用") {
                        draft.models = draft.models.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        model.agentPreferences = draft
                        editing = false
                    }.keyboardShortcut(.defaultAction)
                        .disabled(model.busy || draft == model.agentPreferences)
                }
            }.labeledContentStyle(PreferenceRow()).frame(width: 320).padding(16)
        }
    }
}

struct AgentResult: View {
    @State private var skipped = Set<String>()
    let model: TodayModel
    let browser: BrowserModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact, let turn = model.conversation.last {
                DisclosureGroup { reply(turn) } label: { Text("最近回复 · " + turn.prompt).lineLimit(1) }
                    .id(turn.id)
            } else {
                ForEach(model.conversation) { turn in
                    Text(turn.prompt).foregroundStyle(.secondary).textSelection(.enabled)
                    reply(turn)
                }
            }
            if let message = model.selectionMessage {
                HStack(alignment: .top) {
                    Text(message).textSelection(.enabled).foregroundStyle(.secondary)
                    if !model.busy && model.pending == nil {
                        Spacer()
                        Button("关闭提示", systemImage: "xmark") { model.selectionMessage = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain).help("关闭提示")
                    }
                }
            }

            if let run = model.run {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(model.active ?? "处理中")
                    Button("取消") { run.cancel() }
                }
            }
            if !compact, model.preset?.output == .picks, let notice = model.candidateNotice {
                Text(notice).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let pending = model.pending {
                switch pending {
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
                    case .study:
                        Button("采用自测题和重点") { model.confirm(pending, browser: browser) }.buttonStyle(.borderedProminent)
                    }
                    Button("放弃") { model.discardProposal() }
                }.disabled(model.busy)
            }
        }.buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reply(_ turn: Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(turn.reply).textSelection(.enabled)
            ForEach(Array(turn.links.enumerated()), id: \.offset) { _, link in
                if let path = link.path {
                    Button(path, systemImage: "doc.text") { browser.open(path, line: link.line) }
                }
            }
        }
    }
}

struct AgentPage: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    @State private var include = false
    @State private var selection = ""
    @FocusState private var composing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let role = model.preset {
                    Label(role.name, systemImage: role.icon).interfaceFont(.title2).bold().lineLimit(1).help(role.name)
                }
                Spacer()
                AgentChoice(model: model, preset: model.preset)
                if model.preset?.output == .text, model.session == nil, let previous = model.lastSession {
                    Button("续接上次") { model.newChat(resuming: previous) }.disabled(model.busy)
                }
                Button("新对话") { model.newChat() }.disabled(model.busy)
            }
            if let role = model.preset {
                Text(role.body).foregroundStyle(.secondary).lineLimit(3).help(role.body)
                DisclosureGroup("范围、技能与工具") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("范围  " + role.scope)
                        if !role.skills.isEmpty { Text("技能  " + role.skills.joined(separator: "、")) }
                        Text("工具  " + role.tools.joined(separator: "、"))
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.interfaceFont(.callout).foregroundStyle(.secondary)
                Divider()
                ScrollViewReader { reader in
                    ScrollView {
                        AgentResult(model: model, browser: browser)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .onChange(of: model.conversation.count) { reader.scrollTo("end") }
                }
                if role.output == .text, browser.isNote, let path = browser.path {
                    Toggle(selection.isEmpty ? "附上当前笔记 · \(path)" : "附上选区 · \(selection.count) 字", isOn: $include)
                        .lineLimit(1)
                }
                HStack(alignment: .bottom) {
                    if role.output != .records {
                        TextField("输入指令，⌘↩ 发送", text: $model.draft, axis: .vertical)
                            .lineLimit(1...6).textFieldStyle(.roundedBorder)
                            .focused($composing)
                            .onAppear { composing = true }
                            .onChange(of: browser.picker) { if browser.picker == nil { composing = true } }
                    }
                    Button(role.output == .text ? "发送" : role.name) {
                        var context = ""
                        if include && role.output == .text, browser.isNote, let path = browser.path {
                            context = "\n资料 [[@\(path)]]\n" + (selection.isEmpty ? browser.editor.textView.string : selection)
                        }
                        model.send(role, browser: browser, instruction: model.draft, context: context)
                        model.draft = ""
                    }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).help("执行当前操作 (⌘↩)")
                }.disabled(model.busy)
            } else {
                Text(model.selectionMessage ?? "请加载预设。").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 25).padding(.vertical, 16)
        .onAppear {
            let view = browser.editor.textView
            let range = view.selectedRange()
            if range.length > 0 { selection = (view.string as NSString).substring(with: range) }
        }
    }
}
