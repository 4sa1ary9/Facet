import FacetCore
import SwiftUI

extension AgentSelection {
    var summary: String {
        agent.name + " · " + (model.isEmpty ? (agent.isLocal ? "默认模型" : "未选择模型") : model)
    }
}

private extension RecordAgent {
    var keyPage: URL? {
        switch self {
        case .openai: URL(string: "https://platform.openai.com/api-keys")
        case .deepseek: URL(string: "https://platform.deepseek.com/api_keys")
        case .alibabaCN: URL(string: "https://bailian.console.aliyun.com")
        case .openrouter: URL(string: "https://openrouter.ai/keys")
        default: nil
        }
    }
}

// 只在已接入的来源中选择，接入在设置里管理。
struct AgentForm: View {
    let model: TodayModel
    let preset: AgentPreset?
    @Binding var preferences: AgentPreferences
    private static let width = 260.0

    var body: some View {
        let choice = model.agents.choice(preset, using: preferences)
        let agent = choice.agent
        let options = model.catalogs[agent].options ?? []
        let efforts = options.first { $0.id == choice.model }?.efforts ?? []
        let disabled = !model.connected(agent)
        let local = RecordAgent.local.filter(model.connected)
        let api = RecordAgent.api.filter(model.connected)
        let title = preferences.source?.name ?? "跟随预设"
        LabeledContent("来源") {
            Menu {
                source(nil)
                if !local.isEmpty {
                    Section("本机 Agent") { ForEach(local, id: \.self) { source($0) } }
                }
                if !api.isEmpty {
                    Section("API") { ForEach(api, id: \.self) { source($0) } }
                }
            } label: {
                Text(verbatim: title)
            }
            .optionMenu().accessibilityLabel("来源").accessibilityValue(title).frame(maxWidth: Self.width)
        }
        .task { await model.catalogs.findAgents() }
        .task(id: agent) { await model.refreshModels(agent) }
        LabeledContent("模型") {
            modelPicker(choice, options: options).frame(maxWidth: Self.width).disabled(disabled)
        }
        LabeledContent("思考强度") {
            let saved = choice.effort.isEmpty || efforts.contains(choice.effort) ? [] : [choice.effort]
            OptionPicker("思考强度", selection: Binding(
                get: { choice.effort },
                set: { preferences.efforts[agent.rawValue] = $0.isEmpty ? nil : $0 }
            ), options: [("", "默认")] + (saved + efforts).map { ($0, $0.capitalized) })
            .frame(maxWidth: Self.width).disabled(disabled || (efforts.isEmpty && choice.effort.isEmpty))
        }
        Text(note(agent)).interfaceFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func source(_ agent: RecordAgent?) -> some View {
        Toggle(agent?.name ?? "跟随预设", isOn: Binding(
            get: { preferences.source == agent }, set: { _ in preferences.source = agent }
        )).toggleStyle(.automatic)
    }

    private func note(_ agent: RecordAgent) -> String {
        if !model.connected(agent) {
            if preferences.useAPI { return "\(agent.name) 尚未添加，请切换来源或在设置中添加。" }
            return model.catalogs.installed == nil ? "正在查找本机 Agent…" : "未找到 \(agent.name)。"
        }
        if let message = model.catalogs[agent].error { return message }
        if model.catalogs[agent].options == nil { return "正在读取模型…" }
        return preferences.useAPI ? "所有预设都使用 \(agent.name)。"
            : "模型选择对所有使用 \(agent.name) 的预设生效。默认模型沿用预设或 Agent 默认值。"
    }

    private func modelPicker(_ choice: AgentSelection, options: [ModelOption]) -> some View {
        let saved = preferences.models[choice.agent.rawValue] ?? ""
        let titles = Dictionary(options.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let extra = !saved.isEmpty && titles[saved] == nil ? [saved] : []
        let names = (preferences.useAPI ? [] : [""]) + extra + options.map(\.id).filter { !$0.isEmpty }
        let title = { (id: String) in
            id.isEmpty ? (preferences.useAPI ? "选择模型" : "默认模型") : titles[id] ?? id
        }
        return SearchPicker(label: "模型", kind: "模型", names: names, title: title, current: saved,
                            allowInput: preferences.useAPI, width: 390, choose: { id in
            preferences.selectModel(id, preset: preset, options: options)
        }) { id in
            Text(verbatim: title(id)).lineLimit(1).truncationMode(.middle)
            if !id.isEmpty && title(id) != id {
                Text(verbatim: id).interfaceFont(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }.help(choice.summary)
    }
}

struct ProviderAccess: View {
    let model: TodayModel
    let agent: RecordAgent
    @Binding var adding: RecordAgent?
    @State private var expanded: Bool
    @State private var key: String
    @State private var address: String
    @State private var revealed = false
    @State private var copied = false
    @State private var confirmingRemoval = false

    init(model: TodayModel, agent: RecordAgent, adding: Binding<RecordAgent?>) {
        self.model = model
        self.agent = agent
        _adding = adding
        _expanded = State(initialValue: adding.wrappedValue == agent)
        _key = State(initialValue: model.agents.connection(for: agent).key)
        _address = State(initialValue: model.agents.apiBaseURL)
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let saved = model.agents.connection(for: agent)
        let added = saved.missingAPI == nil
        let changed = key != saved.key || (agent == .custom && address != model.agents.apiBaseURL)
        let draft = AgentSelection(agent, key: trimmedKey, baseURL: address)
        let canSave = draft.missingAPI == nil && (draft.key != saved.key || draft.baseURL != saved.baseURL)
        let error = model.catalogs[agent].error
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                if agent == .custom {
                    LabeledContent("接口地址") {
                        TextField("接口地址", text: $address, prompt: Text(verbatim: "https://example.com/v1").foregroundStyle(.secondary))
                            .inputField().frame(maxWidth: 360)
                    }
                }
                LabeledContent("API Key") { keyField.frame(maxWidth: 360) }
                HStack {
                    if added {
                        Button("移除", role: .destructive) { confirmingRemoval = true }
                    } else if let page = agent.keyPage {
                        Link("获取 API Key", destination: page)
                    }
                    if agent == .custom && !address.isEmpty {
                        if draft.baseURL == nil {
                            Text("请输入 HTTPS 地址，本机可用 HTTP。").interfaceFont(.callout).foregroundStyle(.red)
                        } else if draft.baseURL != saved.baseURL && !saved.key.isEmpty && draft.key == saved.key {
                            Text("保存后将向新地址发送原 Key。").interfaceFont(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if error != nil {
                        Button("重试") { Task { await model.refreshModels(agent, force: true) } }
                    }
                    if !added || changed {
                        Button("取消") {
                            if !added { adding = nil }
                            key = saved.key
                            address = model.agents.apiBaseURL
                            revealed = false
                        }
                    }
                    Button("保存") { save(draft) }.disabled(!canSave)
                }
            }
            .onSubmit { if canSave { save(draft) } }
            .padding(.top, 10).padding(.leading, 11)
        } label: {
            HStack {
                Text(agent.name)
                Spacer()
                Group {
                    if !added || changed {
                        Text("未保存")
                    } else if let error {
                        Text(error).foregroundStyle(.red).help(error)
                    } else if !model.catalogs[agent].loading, let options = model.catalogs[agent].options {
                        Text("已接入 · \(options.count) 个模型")
                    } else {
                        Text("正在验证…")
                    }
                }.foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .task { if added { await model.refreshModels(agent) } }
        .onChange(of: expanded) { if !expanded { revealed = false } }
        .alert("移除 \(agent.name)？", isPresented: $confirmingRemoval) {
            Button("移除", role: .destructive) { model.agents.removeAPI(agent) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(agent == .custom ? "将删除已保存的 API Key 和接口地址。" : "将删除已保存的 API Key。")
        }
    }

    private func save(_ draft: AgentSelection) {
        guard model.agents.saveAPI(draft) else { return }
        if adding == agent { adding = nil }
        key = draft.key
        address = model.agents.apiBaseURL
        revealed = false
        Task { await model.refreshModels(agent, force: true) }
    }

    private var keyField: some View {
        let prompt = Text(agent == .custom ? "可选" : "粘贴 API Key").foregroundStyle(.secondary)
        let toggle = revealed ? "隐藏 API Key" : "显示 API Key"
        return Group {
            if revealed {
                TextField("API Key", text: $key, prompt: prompt)
            } else {
                SecureField("API Key", text: $key, prompt: prompt)
            }
        }
        .autocorrectionDisabled().lineLimit(1)
        .padding(.trailing, 52).inputField()
        .overlay(alignment: .trailing) {
            if !trimmedKey.isEmpty {
                HStack(spacing: 10) {
                    Button(toggle, systemImage: revealed ? "eye.slash" : "eye") { revealed.toggle() }
                        .help(toggle).accessibilityLabel(toggle)
                    Button("复制 API Key", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.copyText(trimmedKey)
                        copied = true
                    }
                    .help("复制 API Key").accessibilityLabel("复制 API Key")
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1))
                        copied = false
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.quiet).padding(.trailing, 10)
            }
        }
    }
}
