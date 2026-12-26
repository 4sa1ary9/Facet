import FacetCore
import Foundation

struct AgentPreferences: Equatable {
    var agent: RecordAgent?
    var models = [String: String]()
    var useAPI = false
    var provider: RecordAgent = .openai
    var efforts = [String: String]()

    // 界面只选一个来源，nil 表示跟随预设。
    var source: RecordAgent? {
        get { useAPI ? provider : agent }
        set {
            if let newValue, !newValue.isLocal {
                provider = newValue
                useAPI = true
            } else {
                agent = newValue
                useAPI = false
            }
        }
    }

    func backend(_ preset: AgentPreset?) -> RecordAgent {
        source ?? preset?.agent ?? .claude
    }

    func model(_ preset: AgentPreset?) -> String {
        let agent = backend(preset)
        if let model = models[agent.rawValue], !model.isEmpty { return model }
        return agent == preset?.agent ? preset?.model ?? "" : ""
    }

    mutating func selectModel(_ id: String, preset: AgentPreset?, options: [ModelOption]) {
        let key = backend(preset).rawValue
        models[key] = id.isEmpty ? nil : id
        let selected = model(preset)
        if options.first(where: { $0.id == selected })?.efforts.contains(efforts[key] ?? "") != true {
            efforts[key] = nil
        }
    }
}

extension AgentSelection {
    func changesInbox(from previous: Self) -> Bool {
        agent != previous.agent || key != previous.key || baseURL != previous.baseURL || model.isEmpty != previous.model.isEmpty
    }

    func changesChat(from previous: Self) -> Bool {
        agent != previous.agent || model != previous.model || baseURL != previous.baseURL
    }
}

// 草稿只有来源和模型。连接信息只能通过成功写入的配置变更。
struct AgentConfiguration {
    private let defaults: UserDefaults
    private let keysURL: URL?
    private var keys = [String: String]()
    private(set) var keyError: String?
    private(set) var apiBaseURL: String {
        didSet { defaults.set(apiBaseURL, forKey: "apiBaseURL") }
    }
    var preferences: AgentPreferences {
        didSet {
            guard preferences != oldValue else { return }
            defaults.set(preferences.agent?.rawValue, forKey: "agent")
            defaults.set(preferences.models, forKey: "agentModels")
            defaults.set(preferences.useAPI, forKey: "useAPI")
            defaults.set(preferences.provider.rawValue, forKey: "apiProvider")
            defaults.set(preferences.efforts, forKey: "agentEfforts")
        }
    }

    init(defaults: UserDefaults, keysURL: URL) {
        self.defaults = defaults
        apiBaseURL = defaults.string(forKey: "apiBaseURL") ?? ""
        let agent = defaults.string(forKey: "agent").flatMap(RecordAgent.init)
        let provider = defaults.string(forKey: "apiProvider").flatMap(RecordAgent.init)
        preferences = AgentPreferences(
            agent: agent.flatMap { $0.isLocal ? $0 : nil },
            models: defaults.dictionary(forKey: "agentModels") as? [String: String] ?? [:],
            useAPI: defaults.bool(forKey: "useAPI"),
            provider: provider.flatMap { !$0.isLocal ? $0 : nil } ?? .openai,
            efforts: defaults.dictionary(forKey: "agentEfforts") as? [String: String] ?? [:])
        do {
            if FileManager.default.fileExists(atPath: keysURL.path) {
                keys = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: keysURL))
            }
            self.keysURL = keysURL
        } catch {
            // 读取失败时不能用空字典覆盖其他服务商的 Key。
            self.keysURL = nil
            keyError = "无法读取 API Key，请检查文件和访问权限：" + (keysURL.path as NSString).abbreviatingWithTildeInPath
        }
    }

    func connection(for agent: RecordAgent, model: String = "", effort: String = "") -> AgentSelection {
        AgentSelection(agent, model: model, effort: effort, key: keys[agent.rawValue] ?? "", baseURL: apiBaseURL)
    }

    func choice(_ preset: AgentPreset?, using draft: AgentPreferences? = nil) -> AgentSelection {
        let selection = draft ?? preferences
        let agent = selection.backend(preset)
        return connection(for: agent, model: selection.model(preset), effort: selection.efforts[agent.rawValue] ?? "")
    }

    // 草稿打开期间，设置可能已移除这个来源。
    func canApply(_ draft: AgentPreferences) -> Bool {
        !draft.useAPI || connection(for: draft.provider).missingAPI == nil
    }

    mutating func apply(_ draft: AgentPreferences) {
        guard canApply(draft) else { return }
        preferences = draft
    }

    @discardableResult
    mutating func saveAPI(_ connection: AgentSelection) -> Bool {
        guard connection.missingAPI == nil, let url = connection.baseURL else { return false }
        let key = connection.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connection.agent == .custom || !key.isEmpty else { return false }
        guard writeKey(key.isEmpty ? nil : key, for: connection.agent) else { return false }
        if connection.agent == .custom { apiBaseURL = url.absoluteString }
        return true
    }

    mutating func removeAPI(_ agent: RecordAgent) {
        guard !agent.isLocal, writeKey(nil, for: agent) else { return }
        if agent == .custom { apiBaseURL = "" }
        if preferences.source == agent { preferences.source = nil }
    }

    private mutating func writeKey(_ key: String?, for agent: RecordAgent) -> Bool {
        guard let keysURL else { return false }
        var changes = keys
        changes[agent.rawValue] = key
        let fm = FileManager.default
        let folder = keysURL.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(UUID().uuidString)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            defer { try? fm.removeItem(at: temp) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: JSONEncoder().encode(changes))
            try file.close()
            guard rename(temp.path, keysURL.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            keys = changes
            keyError = nil
            return true
        } catch {
            keyError = "无法保存 API 配置，请检查文件和访问权限。"
            return false
        }
    }
}
