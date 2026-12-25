import FacetCore
import SwiftUI

extension AgentSelection {
    var summary: String {
        agent.name + " · " + (model.isEmpty ? (RecordAgent.api.contains(agent) ? "未选择模型" : "默认模型") : model)
    }
}

struct AgentForm: View {
    let model: TodayModel
    let preset: AgentPreset?
    @Binding var preferences: AgentPreferences
    var settings = false
    fileprivate static let width = 260.0
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let choice = preferences.choice(preset)
        let agent = choice.agent
        let options = model.options(for: agent)
        let selected = options.first { $0.id == choice.model }
        let efforts = selected?.efforts ?? []
        LabeledContent("调用方式") {
            Picker("调用方式", selection: $preferences.useAPI) {
                Text("本机 Agent").tag(false)
                Text("API").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: Self.width)
        }
        .task(id: agent) { await model.refreshModels(agent) }
        if preferences.useAPI {
            LabeledContent("服务商") {
                Picker("服务商", selection: $preferences.provider) {
                    ForEach(RecordAgent.api, id: \.self) { Text($0.name).tag($0) }
                }.labelsHidden().frame(maxWidth: Self.width)
            }
            if settings {
                KeyField(model: model, provider: agent, saved: !choice.key.isEmpty).id(agent)
            } else if choice.key.isEmpty {
                HStack {
                    Text("尚未填写 \(agent.name) 的 API Key。").foregroundStyle(.secondary)
                    Button("打开设置…") {
                        model.showAgentSettings = true
                        openSettings()
                    }.buttonStyle(.link)
                }.interfaceFont(.callout)
            }
        } else {
            LabeledContent("Agent") {
                Picker("Agent", selection: $preferences.agent) {
                    Text("跟随预设").tag(RecordAgent?.none)
                    ForEach(RecordAgent.local, id: \.self) { Text($0.name).tag(Optional($0)) }
                }.labelsHidden().frame(maxWidth: Self.width)
            }
        }
        LabeledContent("模型") {
            let saved = preferences.models[agent.rawValue] ?? ""
            let title = saved.isEmpty ? (preferences.useAPI ? "选择模型" : "默认模型") : selected?.name ?? saved
            Menu {
                if !preferences.useAPI {
                    modelButton("默认模型", id: "", current: saved, options: options)
                }
                if !saved.isEmpty && selected == nil {
                    modelButton(saved, id: saved, current: saved, options: options)
                }
                ForEach(options.filter { !$0.id.isEmpty && !$0.id.contains("/") }) { item in
                    modelButton(item.name, id: item.id, current: saved, options: options)
                }
                let groups = Dictionary(grouping: options.filter { $0.id.contains("/") }) { String($0.id.prefix { $0 != "/" }) }
                ForEach(groups.keys.sorted(), id: \.self) { group in
                    Menu(group) {
                        ForEach(groups[group] ?? []) { item in
                            modelButton(item.name, id: item.id, current: saved, options: options)
                        }
                    }
                }
            } label: {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: Self.width).help(choice.summary)
            .disabled(preferences.useAPI && options.isEmpty && saved.isEmpty)
        }
        LabeledContent("思考强度") {
            Picker("思考强度", selection: Binding(
                get: { choice.effort },
                set: { preferences.efforts[agent.rawValue] = $0.isEmpty ? nil : $0 }
            )) {
                Text("默认").tag("")
                if !choice.effort.isEmpty && !efforts.contains(choice.effort) {
                    Text(choice.effort.capitalized).tag(choice.effort)
                }
                ForEach(efforts, id: \.self) { Text($0.capitalized).tag($0) }
            }.labelsHidden().frame(maxWidth: Self.width).disabled(efforts.isEmpty && choice.effort.isEmpty)
        }
        if let message = model.catalogErrors[agent] {
            Text(message).interfaceFont(.callout).foregroundStyle(.secondary)
        }
        if !preferences.useAPI {
            Text("模型选择对所有使用 \(agent.name) 的预设生效。默认模型沿用预设或 Agent 默认值。")
                .interfaceFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modelButton(_ name: String, id: String, current: String, options: [ModelOption]) -> some View {
        Button {
            preferences.selectModel(id, preset: preset, options: options)
        } label: {
            if current == id { Label(name, systemImage: "checkmark") }
            else { Text(verbatim: name) }
        }
    }
}

private struct KeyField: View {
    let model: TodayModel
    let provider: RecordAgent
    let saved: Bool
    @State private var input = ""

    var body: some View {
        LabeledContent("API Key") {
            HStack {
                SecureField(saved ? "已保存，可输入新 Key" : "粘贴 API Key", text: $input)
                    .textFieldStyle(.roundedBorder).onSubmit(save)
                if !input.isEmpty {
                    Button("保存", action: save)
                } else if saved {
                    Button("移除") { model.saveKey("", for: provider) }
                }
            }.frame(maxWidth: AgentForm.width)
        }
        if let message = model.keyError { Text(message).foregroundStyle(.secondary) }
    }

    private func save() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        model.saveKey(input, for: provider)
        if model.keyError == nil { input = "" }
    }
}
