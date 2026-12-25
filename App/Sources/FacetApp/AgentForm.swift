import FacetCore
import SwiftUI

extension AgentSelection {
    var summary: String {
        agent.name + " · " + (model.isEmpty ? (RecordAgent.local.contains(agent) ? "默认模型" : "未选择模型") : model)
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

struct AgentForm: View {
    let model: TodayModel
    let preset: AgentPreset?
    @Binding var preferences: AgentPreferences
    var settings = false
    fileprivate static let width = 260.0
    @Environment(\.openSettings) private var openSettings
    @State private var address: String?

    var body: some View {
        let choice = preferences.choice(preset)
        let agent = choice.agent
        let connection = model.connection(for: agent)
        let options = model.options(for: agent) ?? []
        let efforts = options.first { $0.id == choice.model }?.efforts ?? []
        let disabled = preferences.useAPI && connection.missingAPI != nil
        LabeledContent("调用方式") {
            OptionSegments("调用方式", selection: $preferences.useAPI, options: [(false, "本机 Agent"), (true, "API")])
                .frame(maxWidth: Self.width)
        }
        .task(id: agent) { await model.refreshModels(agent) }
        if preferences.useAPI {
            LabeledContent("服务商") {
                OptionPicker("服务商", selection: $preferences.provider, options: RecordAgent.api.map { ($0, $0.name) })
                    .frame(maxWidth: Self.width)
            }
            if settings {
                KeyField(model: model, connection: connection, address: $address).id(agent)
            }
        } else {
            LabeledContent("Agent") {
                OptionPicker("Agent", selection: $preferences.agent,
                             options: [(nil, "跟随预设")] + RecordAgent.local.map { ($0, $0.name) })
                    .frame(maxWidth: Self.width)
            }
        }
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
        if preferences.useAPI {
            HStack { status(connection, count: model.options(for: agent)?.count) }
                .interfaceFont(.callout).foregroundStyle(.secondary).lineLimit(1).frame(minHeight: 20)
        } else {
            if let message = model.catalogErrors[agent] {
                Text(message).interfaceFont(.callout).foregroundStyle(.secondary)
            }
            Text("模型选择对所有使用 \(agent.name) 的预设生效。默认模型沿用预设或 Agent 默认值。")
                .interfaceFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var settingsButton: some View {
        Button("打开设置…") {
            model.showAgentSettings = true
            openSettings()
        }.buttonStyle(.quiet)
    }

    @ViewBuilder private func status(_ connection: AgentSelection, count: Int?) -> some View {
        let agent = connection.agent
        if agent == .custom, let address {
            if AgentSelection.customURL(address) == nil {
                Text("请输入有效的 HTTPS 地址，本机可用 HTTP。")
            } else if !connection.key.isEmpty {
                Text("保存后将向新地址发送已保存的 API Key。")
            } else {
                Text("保存接口地址后自动读取模型。")
            }
        } else if settings, let message = model.keyError {
            Text(message)
        } else if connection.baseURL == nil {
            Text("填写兼容 OpenAI Responses 的接口地址。")
            if !settings { settingsButton }
        } else if connection.needsKey {
            Text("填写 API Key 后自动读取可用模型。")
            if !settings { settingsButton }
            else if let page = agent.keyPage { Link("获取 API Key", destination: page) }
        } else if let message = model.catalogErrors[agent] {
            Text(message).help(message)
            Button("重试") { Task { await model.refreshModels(agent, force: true) } }.buttonStyle(.quiet)
        } else if let count, model.catalogRequests[agent] == nil {
            Text("已连接，\(count) 个模型可用。")
        } else {
            Text("正在验证并读取模型…")
        }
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
