import EventKit
import FacetCore
import SwiftUI

struct WorkspacePreferences: View {
    let browser: BrowserModel

    var body: some View {
        SettingsGroup("工作区") {
            FileLocation(label: "工作区目录", url: browser.root)
            let config = browser.root.appendingPathComponent(Workspace.configPath)
            if FileManager.default.fileExists(atPath: config.path) {
                FileLocation(label: "工作区清单", url: config)
            } else {
                Text("未设置 workspace.json，自动发现工作区内的一级目录。").interfaceFont(.callout).foregroundStyle(.secondary)
            }
        }
        SettingsGroup("索引") {
            LabeledContent("\(browser.notes.count) 篇笔记 · \(browser.papers.count) 篇论文") {
                Button(browser.refreshing ? "正在刷新…" : "刷新工作区") { browser.refresh() }
                    .disabled(browser.refreshing)
            }
            if let check = browser.index?.check() {
                Text("\(check.total) 条链接 · \(check.broken) 条断链 · \(check.ambiguous) 条歧义 · \(check.missingAnchor) 个缺失锚点")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            }
            if let message = browser.message { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
        }
    }
}

struct LibrarySettings: View {
    let browser: BrowserModel

    var body: some View {
        SettingsGroup("已加载的知识库（\(browser.libraries.count)）") {
            ForEach(browser.libraries, id: \.id) { library in
                HStack {
                    FileLocation(label: library.id, url: library.root)
                    let yaml = library.root.appendingPathComponent(Library.manifestName)
                    if FileManager.default.fileExists(atPath: yaml.path) {
                        Button("查看配置") { NSWorkspace.shared.activateFileViewerSelecting([yaml]) }.help(yaml.path)
                    }
                }
            }
        }
    }
}

struct StudySettings: View {
    let browser: BrowserModel
    let model: TodayModel
    private var preferences = StudyPreferences()

    var body: some View {
        SettingsGroup("时间与记录") {
            HStack {
                Text("时间预算")
                Spacer()
                StudyBudget(model: model).fixedSize()
            }
            Text("控制台和 Agent 选文共用这个预算。调整预算会重新计算剩余时间，保留已安排的任务。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
            LabeledContent("学习记录") {
                OptionPicker("学习记录", selection: preferences.$historyDays, options: [(StudyPreferences.allDays, "全部")] + [7, 14, 30].map { ($0, "最近 \($0) 个学习日") })
                    .frame(width: 170)
            }
            Button("恢复默认设置") {
                model.minutes = Learning.defaultMinutes
                preferences.historyDays = StudyPreferences.allDays
            }
            .disabled(model.minutes == Learning.defaultMinutes && preferences.historyDays == StudyPreferences.allDays)
        }
        SettingsGroup("推荐范围") {
            ForEach(StudyArea.allCases, id: \.self) { area in
                let ids = browser.libraries.filter { $0.studyArea == area && $0.writableFolder(in: browser.root) != nil }.map(\.id)
                LabeledContent(area.rawValue) {
                    Text(ids.isEmpty ? "未指定" : ids.joined(separator: "、")).multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Text("按各库 facet.yaml 的 study_area 分组。可以在「笔记与知识库 → 知识库目录」中定位配置文件。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        }
    }
}

struct AgentSettings: View {
    @Bindable var model: TodayModel
    @State private var adding: RecordAgent?

    var body: some View {
        SettingsGroup("使用") {
            AgentForm(model: model, preset: model.preset, preferences: $model.agents.preferences)
        }.disabled(model.busy)
        SettingsGroup("本机 Agent") {
            ForEach(RecordAgent.local, id: \.self) { agent in
                LabeledContent(agent.name) {
                    Text(model.catalogs.installed.map { $0.contains(agent) ? "已安装" : "未找到" } ?? "正在查找…").foregroundStyle(.secondary)
                }
            }
            Text("登录和额度由各自的命令行工具管理。").interfaceFont(.callout).foregroundStyle(.secondary)
        }
        SettingsGroup("API") {
            let remaining = RecordAgent.api.filter { !model.connected($0) }
            let visible = RecordAgent.api.filter { !remaining.contains($0) || adding == $0 }
            if let error = model.agents.keyError { Text(error).foregroundStyle(.red) }
            ForEach(visible, id: \.self) { agent in
                ProviderAccess(model: model, agent: agent, adding: $adding)
            }
            if !remaining.isEmpty {
                HStack {
                    if visible.isEmpty { Text("尚未添加 API。").foregroundStyle(.secondary) }
                    Spacer()
                    Menu("添加 API") {
                        ForEach(remaining, id: \.self) { agent in
                            Button(agent.name) { adding = agent }
                        }
                    }.fixedSize().disabled(adding != nil)
                }
            }
        }.disabled(model.busy)
    }
}

struct PresetSettings: View {
    let model: TodayModel
    @State private var reloadMessage: String?

    var body: some View {
        let folder = model.root.appendingPathComponent(Workspace.presetDirectory)
        SettingsGroup(nil) {
            HStack {
                FileLocation(label: "预设目录", url: folder)
                Button("重新加载") { reloadMessage = model.loadPresets() ?? "已重新加载预设。" }.disabled(model.busy)
            }
            if let reloadMessage { Text(reloadMessage).interfaceFont(.callout).textSelection(.enabled) }
            ForEach(model.presets) { preset in
                let choice = model.agents.choice(preset)
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(preset.output == .records ? "可按投递规则写入" : "只读")
                        Text("范围　" + preset.scope)
                        Text("预设工具　" + preset.tools.joined(separator: "、"))
                        Text(preset.body).textSelection(.enabled)
                        FileLocation(label: "预设文件", url: folder.appendingPathComponent(preset.id + ".md"))
                    }.interfaceFont(.callout).foregroundStyle(.secondary).padding(.top, 6)
                } label: {
                    HStack {
                        Label(preset.name, systemImage: preset.icon)
                        Spacer()
                        Text(choice.summary)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct DeliverySettings: View {
    let browser: BrowserModel
    let model: TodayModel
    @AppStorage(DefaultsKey.automatic) private var automatic = false

    var body: some View {
        SettingsGroup("Clewline") {
            Toggle(Copy.automatic, isOn: $automatic).onChange(of: automatic) { model.tick() }
            Text(Copy.automaticNote).interfaceFont(.callout).foregroundStyle(.secondary)
            let choice = model.agents.choice(model.recordsPreset)
            LabeledContent("处理投递") { Text(choice.summary) }
            HStack {
                Text("待处理 \(model.inbox.pending.count) · 处理失败 \(model.inbox.failed.count) · 需要核对 \(model.inbox.check.count)")
                Spacer()
                Button("刷新状态") { model.refresh() }
            }
            if let message = model.message { Text(message).textSelection(.enabled) }
        }
        SettingsGroup("队列与处理方式") {
            let workspace = browser.index?.workspace
            let keys = Set(model.names.keys).union((workspace?.slots ?? [:]).keys)
            ForEach(keys.isEmpty ? DeliveryMethod.allCases.map(\.rawValue) : keys.sorted(), id: \.self) { id in
                let method = if let workspace { workspace.method(id) } else { DeliveryMethod(rawValue: id) }
                LabeledContent(model.names[id] ?? id) {
                    Text(method.map(Copy.slotName) ?? "未映射").foregroundStyle(.secondary)
                }
            }
            Text("自定义队列在工作区清单的 slots 中配置。未映射的投递会保留在待处理列表。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        }
    }
}

struct PermissionSettings: View {
    @State private var eventAccess = EKEventStore.authorizationStatus(for: .event)
    @State private var reminderAccess = EKEventStore.authorizationStatus(for: .reminder)

    var body: some View {
        SettingsGroup("日历与提醒事项") {
            permission("日历", eventAccess, pane: "Calendars")
            permission("提醒事项", reminderAccess, pane: "Reminders")
            Text("首次授权请在控制台点按「允许访问」。在「通用 → 启动与控制台」中可以隐藏日程和提醒事项。")
                .interfaceFont(.callout).foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            eventAccess = EKEventStore.authorizationStatus(for: .event)
            reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
        }
    }

    private func permission(_ name: String, _ status: EKAuthorizationStatus, pane: String) -> some View {
        LabeledContent(name) {
            Text(status == .fullAccess ? "已授权" : status == .notDetermined ? "未请求" : "无完整访问权限")
                .foregroundStyle(.secondary)
            Link("系统设置…", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
        }
    }
}

struct MCPSettings: View {
    let browser: BrowserModel
    @State private var scope = ""

    var body: some View {
        SettingsGroup("只读 MCP 服务") {
            let scopes = browser.libraries.map(\.id) + (browser.index?.workspace.scopes.keys.sorted() ?? [])
            if !scopes.isEmpty {
                let selected = scopes.contains(scope) ? scope : ""
                LabeledContent("检索范围") {
                    OptionPicker("检索范围", selection: Binding(get: { selected }, set: { scope = $0 }),
                                 options: [("", "全部知识库")] + scopes.map { ($0, $0) })
                        .frame(width: 210)
                }
                let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/facet")
                if FileManager.default.isExecutableFile(atPath: helper.path) {
                    let args = ["mcp", "--workspace", browser.root.path] + (selected.isEmpty ? ["--all"] : ["--scope", selected])
                    let config = ["command": helper.path, "args": args] as [String: Any]
                    if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]),
                       let json = String(data: data, encoding: .utf8) {
                        Text(verbatim: json).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Button("复制服务配置") { NSPasteboard.general.copyText(json) }
                    }
                } else { Text("打包后的 Facet.app 中包含命令行工具。") }
                Text("全部知识库包括工作区接入的外部只读资料。切换范围只更新上方配置示例。")
                    .interfaceFont(.callout).foregroundStyle(.secondary)
            } else { Text("加载知识库后可以选择检索范围。") }
        }
    }
}
