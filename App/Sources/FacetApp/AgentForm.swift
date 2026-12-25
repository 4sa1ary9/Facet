import FacetCore
import SwiftUI

extension AgentSelection {
    var summary: String {
        agent.name + " · " + (model.isEmpty ? (RecordAgent.local.contains(agent) ? "默认模型" : "未选择模型") : model)
    }
}

extension RecordAgent {
    var title: String { Self.api.contains(self) ? name + " API" : name }

    fileprivate var keyPage: URL? {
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
    fileprivate static let width = 260.0

    var body: some View {
        let choice = preferences.choice(preset)
        let agent = choice.agent
        let options = model.options(for: agent) ?? []
        let efforts = options.first { $0.id == choice.model }?.efforts ?? []
        let disabled = preferences.useAPI && !model.connected(agent)
        let sources = RecordAgent.allCases.filter { $0 == preferences.source || model.connected($0) }
        LabeledContent("来源") {
            OptionPicker("来源", selection: $preferences.source, options: [(nil, "跟随预设")] + sources.map { ($0, $0.title) })
                .frame(maxWidth: Self.width)
        }
        .task { await model.findAgents() }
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

    private func note(_ agent: RecordAgent) -> String {
        if !model.connected(agent) { return "\(agent.title) 尚未接入。" }
        if let message = model.catalogErrors[agent] { return message }
        if model.options(for: agent) == nil { return "正在读取模型…" }
        return preferences.useAPI ? "所有预设都使用 \(agent.title)。"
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
    @State private var address: String?

    var body: some View {
        let connection = model.connection(for: agent)
        let message = model.catalogErrors[agent]
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                KeyField(model: model, connection: connection, address: $address)
                HStack {
                    if let hint = hint(connection) { Text(hint) }
                    if connection.needsKey, let page = agent.keyPage { Link("获取 API Key", destination: page) }
                    if message != nil {
                        Button("重试") { Task { await model.refreshModels(agent, force: true) } }.buttonStyle(.quiet)
                    }
                }.interfaceFont(.callout).foregroundStyle(.secondary)
            }.padding(.top, 10).padding(.leading, 11)
        } label: {
            HStack {
                Text(agent.name)
                Spacer()
                Text(status(connection)).foregroundStyle(.secondary).lineLimit(1).help(message ?? "")
            }
        }
        .task { await model.refreshModels(agent) }
    }

    private func status(_ connection: AgentSelection) -> String {
        if connection.missingAPI != nil { return "未接入" }
        if let message = model.catalogErrors[agent] { return message }
        if model.catalogRequests[agent] == nil, let count = model.options(for: agent)?.count { return "已接入 · \(count) 个模型" }
        return "正在验证…"
    }

    private func hint(_ connection: AgentSelection) -> String? {
        if let address {
            if AgentSelection.customURL(address) == nil { return "请输入有效的 HTTPS 地址，本机可用 HTTP。" }
            return connection.key.isEmpty ? "保存接口地址后自动读取模型。" : "保存后将向新地址发送已保存的 API Key。"
        }
        if let message = model.keyError { return message }
        if connection.baseURL == nil { return "填写兼容 OpenAI Responses 的接口地址。" }
        return connection.needsKey ? "填写 API Key 后自动读取可用模型。" : nil
    }
}

private struct KeyField: View {
    let model: TodayModel
    let connection: AgentSelection
    @Binding var address: String?
    @State private var input = ""

    var body: some View {
        let saved = !connection.key.isEmpty
        if connection.agent == .custom {
            let value = model.agentPreferences.apiBaseURL
            field("接口地址", changed: address != nil, save: saveAddress) {
                TextField("接口地址", text: Binding(get: { address ?? value }, set: { address = $0 == value ? nil : $0 }),
                          prompt: Text("https://example.com/v1").foregroundStyle(.secondary))
            }
        }
        field("API Key", changed: !input.isEmpty, removable: saved, save: saveKey) {
            let hint = saved ? "已保存，可输入新 Key" : connection.agent == .custom ? "可选" : "粘贴 API Key"
            SecureField("API Key", text: $input, prompt: Text(hint).foregroundStyle(.secondary))
                .disabled(connection.agent == .custom && address != nil)
        }
    }

    private func field(_ title: String, changed: Bool, removable: Bool = false,
                       save: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        LabeledContent(title) {
            HStack {
                content().inputField().onSubmit(save)
                if changed {
                    Button("保存", action: save)
                } else if removable {
                    Button("移除") { updateKey("") }
                }
            }.frame(maxWidth: AgentForm.width)
        }
    }

    private func saveAddress() {
        guard let address, let url = AgentSelection.customURL(address) else { return }
        model.agentPreferences.apiBaseURL = url.absoluteString
        self.address = nil
        Task { await model.refreshModels(.custom, force: true) }
    }

    private func saveKey() {
        guard connection.agent != .custom || address == nil,
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        updateKey(input)
    }

    private func updateKey(_ key: String) {
        model.saveKey(key, for: connection.agent)
        if model.keyError == nil {
            input = ""
            Task { await model.refreshModels(connection.agent, force: true) }
        }
    }
}
