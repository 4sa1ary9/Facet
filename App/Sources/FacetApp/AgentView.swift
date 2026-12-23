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
            let changes = AgentPreferences(agent: draft.agent, models: draft.models.mapValues {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            })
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
                if changes.choice(preset) != model.agentPreferences.choice(preset) {
                    if model.hasChatProposal {
                        Text("应用后将开始新对话，并清除本次对话中未确认的建议。").foregroundStyle(.secondary)
                    } else if model.pending != nil || model.quickReply != nil {
                        Text("应用后将开始新对话，保留控制台的快速操作结果。").foregroundStyle(.secondary)
                    } else if model.session != nil || !model.conversation.isEmpty {
                        Text("应用后将开始新对话。").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("恢复默认模型") { draft.models[backend.rawValue] = nil }
                        .disabled(draft.models[backend.rawValue, default: ""].isEmpty)
                    Spacer()
                    Button("取消") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("应用") {
                        model.agentPreferences = changes
                        editing = false
                    }.keyboardShortcut(.defaultAction)
                        .disabled(model.busy || changes == model.agentPreferences)
                }
            }.labeledContentStyle(PreferenceRow()).frame(width: 320).padding(16)
        }
    }
}

struct AgentResult: View {
    let model: TodayModel
    let browser: BrowserModel
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact, let turn = model.conversation.last {
                DisclosureGroup { reply(turn) } label: { Text("最近回复 · " + turn.prompt).lineLimit(1) }
                    .id(turn.id)
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(model.conversation) { turn in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(turn.prompt).foregroundStyle(.secondary).textSelection(.enabled)
                            reply(turn)
                        }
                    }
                }
            }
            if let turn = model.quickReply {
                HStack {
                    Text("快速操作 · " + turn.prompt).fontWeight(.medium)
                    Spacer()
                    Button("关闭快速回复", systemImage: "xmark") { model.quickReply = nil }
                        .labelStyle(.iconOnly).buttonStyle(.plain).help("关闭快速回复")
                }
                reply(turn)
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

            if let run = model.run, !compact || !model.recommending {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("处理中")
                    Text(run.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    Button("停止") { run.cancel() }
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
                case .reminders(let reminders):
                    Text("提醒事项候选 · \(reminders.day) 到期 · 生成后写入默认列表").bold()
                    ForEach(reminders.titles, id: \.self) { title in
                        Toggle(title, isOn: Binding(get: { !reminders.skipped.contains(title) }, set: { enabled in
                            if enabled { reminders.skipped.remove(title) } else { reminders.skipped.insert(title) }
                        }))
                    }
                }
                HStack {
                    switch pending {
                    case .reminders(let reminders):
                        let count = reminders.chosen.count
                        Button("生成今日提醒事项（\(count)）") {
                            model.confirmPending(browser: browser)
                        }.disabled(count == 0).buttonStyle(.borderedProminent)
                    case .study:
                        Button("采用自测题和重点") { model.confirmPending(browser: browser) }.buttonStyle(.borderedProminent)
                    }
                    Button("放弃") { model.discardProposal() }
                }.disabled(model.busy)
            }
        }.buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reply(_ turn: Turn) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            StudyPreview(text: turn.reply, path: turn.origin, browser: browser)
                .id(turn.id).fixedSize(horizontal: false, vertical: true)
            Button("复制", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(turn.reply, forType: .string)
            }.help("复制 Markdown 原文")
            ForEach(Array(turn.links.enumerated()), id: \.offset) { _, link in
                if let path = link.path {
                    Button(path, systemImage: "doc.text") { browser.open(path, line: link.line) }
                }
            }
        }
    }
}

struct AgentSidebar: View {
    @Bindable var model: TodayModel
    let browser: BrowserModel
    @State private var include = false
    @State private var selection = NSRange()
    @State private var wholeNote = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Menu {
                    ForEach(model.presets, id: \.id) { role in
                        Button(role.name, systemImage: role.id == model.presetID ? "checkmark" : role.icon) {
                            model.selectPreset(role.id)
                        }
                    }
                    Divider()
                    Button("重新加载预设") { model.loadPresets() }
                } label: {
                    Label(model.preset?.name ?? "选择预设", systemImage: model.preset?.icon ?? "bubble.left")
                        .labelStyle(.titleAndIcon).lineLimit(1).fontWeight(.medium)
                }.menuStyle(.borderlessButton).disabled(model.busy).help("切换 Agent 预设")
                Spacer(minLength: 0)
                AgentChoice(model: model, preset: model.preset)
                if model.preset?.output == .text, model.session == nil, let previous = model.lastSession {
                    Button("续接上次", systemImage: "clock.arrow.circlepath") {
                        model.newChat(resuming: previous)
                    }.disabled(model.busy).help("续接上次对话")
                }
                Button("新对话", systemImage: "square.and.pencil") { model.newChat() }
                    .disabled(model.busy).help("新对话")
            }
            .buttonStyle(.borderless).labelStyle(.iconOnly).padding(.horizontal, 14).workspaceHeader()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let role = model.preset {
                            if role.output == .text, model.conversation.isEmpty, model.quickReply == nil, !model.busy {
                                examples
                            }
                            DisclosureGroup("预设说明") {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(role.body)
                                    Text("范围  " + role.scope)
                                    if !role.skills.isEmpty { Text("技能  " + role.skills.joined(separator: "、")) }
                                    Text("工具  " + role.tools.joined(separator: "、"))
                                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                            }.interfaceFont(.callout).foregroundStyle(.secondary)
                        }
                        AgentResult(model: model, browser: browser)
                        Color.clear.frame(height: 1).id("end")
                    }.padding(16)
                }
                .onChange(of: model.conversation.count, initial: true) {
                    if !model.conversation.isEmpty { reader.scrollTo("end") }
                }
            }
            if let role = model.preset {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if role.output == .text, browser.isNote, let path = browser.path {
                        Toggle(wholeNote || selection.length == 0 ? "附上当前笔记 · " + browser.title : "附上选区", isOn: $include)
                            .lineLimit(1).truncationMode(.middle).help(path)
                    }
                    HStack(alignment: .bottom) {
                        if role.output == .records {
                            if let run = model.deliveryRun {
                                ProgressView().controlSize(.small)
                                Text(run.startedAt, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                                Button("停止", action: model.stopProcessing)
                            } else {
                                Text(model.deliveryHints.joined(separator: "\n")).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Spacer()
                        } else {
                            AgentComposer(text: $model.draft, browser: browser) { send(role) }
                        }
                        let disabled = switch role.output {
                        case .records: model.deliveryRun != nil
                        case .track: model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        default: model.busy
                        }
                        Button(role.output == .text ? "发送" : role.name) { send(role) }
                        .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                        .disabled(disabled).help("执行当前操作 (⌘↩)")
                    }
                }.padding(14)
            }
        }
        .onChange(of: model.presetID) { include = false; wholeNote = false }
        .onChange(of: include) { if !include { wholeNote = false } }
        .onChange(of: browser.active.id, initial: true) {
            include = false
            wholeNote = false
            selection = browser.editor.textView.selectedRange()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification, object: browser.editor.textView)) { _ in
            let range = browser.editor.textView.selectedRange()
            if range != selection && !wholeNote { include = false }
            selection = range
        }
    }

    private var examples: some View {
        let questions = browser.isNote
            ? ["用三句话概括这篇笔记", "这篇笔记有哪些关键假设？", "根据这篇笔记出三道自测题"]
            : ["最近有哪些笔记值得回顾？", "帮我梳理最近一周的学习主题", "找出知识库中讨论同一问题的不同观点"]
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(questions, id: \.self) { question in
                Button(question) {
                    model.draft = question
                    wholeNote = browser.isNote
                    include = wholeNote
                    browser.composerSelection = NSRange(location: question.utf16.count, length: 0)
                    DispatchQueue.main.async { browser.focusComposer() }
                }
                .buttonStyle(.borderless).multilineTextAlignment(.leading)
            }
        }
    }

    private func send(_ role: AgentPreset) {
        guard role.output == .records || role.output == .track || !model.busy, browser.composer?.hasMarkedText() != true else { return }
        var context = ""
        if include && role.output == .text, browser.isNote, let path = browser.path {
            let view = browser.editor.textView
            let range = view.selectedRange()
            guard wholeNote || range == selection else {
                include = false
                model.selectionMessage = "选区已变化，请重新选择要附上的内容。"
                return
            }
            let text = wholeNote || range.length == 0 ? view.string : (view.string as NSString).substring(with: range)
            context = "\n资料 [[@\(path)]]\n" + text
        }
        model.send(role, browser: browser, input: .draft(context: context))
        include = false
        wholeNote = false
    }
}
