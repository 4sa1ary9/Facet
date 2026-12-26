import Foundation

package enum RecordAgent: String, CaseIterable, Codable, Sendable {
    case claude, codex, agy, opencode
    case openai, deepseek, alibabaCN = "alibaba-cn", openrouter, custom

    package var isLocal: Bool {
        switch self {
        case .claude, .codex, .agy, .opencode: true
        case .openai, .deepseek, .alibabaCN, .openrouter, .custom: false
        }
    }

    package static let local = allCases.filter(\.isLocal)
    package static let api = allCases.filter { !$0.isLocal }

    var baseURL: URL? {
        switch self {
        case .openai: URL(string: "https://api.openai.com/v1")
        case .deepseek: URL(string: "https://api.deepseek.com")
        case .alibabaCN: URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1")
        case .openrouter: URL(string: "https://openrouter.ai/api/v1")
        default: nil
        }
    }

    package var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .agy: "Antigravity"
        case .opencode: "OpenCode"
        case .openai: "OpenAI"
        case .deepseek: "DeepSeek"
        case .alibabaCN: "阿里云百炼"
        case .openrouter: "OpenRouter"
        case .custom: "自定义 API"
        }
    }

    package var executable: URL? { isLocal ? Self.executable(named: rawValue) : nil }

    static func executable(named name: String) -> URL? {
        let env = ProcessInfo.processInfo.environment
        let paths = (env["PATH"] ?? "") + ":" + NSHomeDirectory() + "/.local/bin:/opt/homebrew/bin"
        for directory in paths.split(separator: ":") where directory.hasPrefix("/") {
            let path = directory + "/" + name
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        // 从访达启动时没有用户的 shell PATH。
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", #"command -v -- "$1""#, "facet", name]
        let output = Pipe()
        shell.standardOutput = output
        shell.standardError = FileHandle.nullDevice
        guard (try? shell.run()) != nil else { return nil }
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        shell.waitUntilExit()
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    func command(preset: AgentPreset, prompt: String, model: String, effort: String = "", session: String?, delivery: DeliveryMethod?) throws -> AgentCommand {
        let writable = try preset.writable(for: delivery)
        let system = preset.guidance(writable: writable)
        let content = self == .agy || self == .opencode ? system + "\n\n任务\n" + prompt : prompt
        let request = self == .agy
            ? #"{"event":"user","message":{"content":\#(try quoted(content))}}"# + "\n" : content
        var args = [String]()
        var environment = [String: String]()
        let variant = self == .opencode && !effort.isEmpty ? model + "#" + effort : model
        let selection = model.isEmpty ? [] : ["--model", variant]
        switch self {
        case .claude:
            // Skill 只加载 ~/.claude/skills 的说明，没有写入工具时也是只读的，预设里的技能才能用上。
            let allowed = preset.allowedTools(writable: writable)
            args = ["-p"] + AgentCommand.claudeStreamOptions + [
                    "--permission-mode", "dontAsk", "--append-system-prompt", system,
                    "--tools", (allowed + (writable ? ["Bash"] : [])).joined(separator: ","),
                    "--allowedTools", (allowed + (writable ? ["Bash(defuddle:*)"] : [])).joined(separator: ",")]
            if !effort.isEmpty { args += ["--effort", effort] }
            if let session { args += ["--resume", session] }
        case .codex:
            args = ["--disable", "hooks", "exec", "--json", "--skip-git-repo-check", "--sandbox", writable ? "workspace-write" : "read-only",
                    "-c", "approval_policy=\"never\"", "-c", writable || preset.webTools.contains("WebSearch") ? "web_search=\"live\"" : "web_search=\"disabled\"",
                    "-c", "sandbox_workspace_write.network_access=\(writable)", "-c", "developer_instructions=" + (try quoted(system))]
            if !effort.isEmpty { args += ["-c", "model_reasoning_effort=" + (try quoted(effort))] }
            args += selection
            if let session { args += ["resume", session] }
            return AgentCommand(name: name, arguments: args + ["-"], request: request)
        case .agy:
            args = ["--input-format", "stream-json", "--output-format", "stream-json",
                    "--sandbox", "--mode", writable ? "accept-edits" : "plan"]
            if let session { args += ["--conversation", session] }
        case .opencode:
            environment["OPENCODE_CONFIG_CONTENT"] = #"{"plugins":["-vibe-island"]}"#
            args = ["run", "--standalone", "--format", "json", "--agent", writable ? "build" : "plan"]
            if let session { args += ["--session", session] }
        default: throw FacetError.denied
        }
        return AgentCommand(name: name, arguments: args + selection, request: request, environment: environment)
    }
}

struct AgentCommand: Sendable {
    static let claudeStreamOptions = ["--output-format", "stream-json", "--verbose", "--strict-mcp-config",
                                      "--settings", #"{"disableAllHooks":true}"#]

    let name: String
    let arguments: [String]
    let request: String
    let environment: [String: String]

    init(name: String, arguments: [String], request: String, environment: [String: String] = [:]) {
        self.name = name
        self.arguments = arguments
        self.request = request
        self.environment = environment
    }
}

package struct AgentResponse: Sendable {
    package let text: String
    package let session: String?

    package func decode<T: Decodable>(_ type: T.Type) throws -> T {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let result = try? JSONDecoder().decode(T.self, from: Data(text[start...end].utf8))
        else { throw FacetError("Agent 返回的 JSON 格式无效，请核对结果。") }
        return result
    }
}

private struct FinalReply {
    var text: String?
    var final = false
    var session: String?
    var step = ""

    mutating func consume(_ line: Data, agent: RecordAgent) throws {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = event[agent == .agy ? "event" : "type"] as? String else { return }
        if type == "error" || event["is_error"] as? Bool == true {
            throw FacetError("\(agent.name) 调用失败，请检查模型、额度和登录状态。")
        }
        switch agent {
        case .agy:
            if type == "init" { session = event["conversation_id"] as? String }
            guard type == "result" else { return }
            guard let result = event["result"] as? [String: Any], result["status"] as? String == "SUCCESS",
                  result["finished_reason"] == nil else { throw FacetError("Antigravity 未能完成处理。") }
            session = result["conversation_id"] as? String ?? session
            text = result["response"] as? String
        case .claude:
            session = event["conversation_id"] as? String ?? event["session_id"] as? String ?? session
            if type == "result" { text = event["result"] as? String ?? event["response"] as? String }
        case .opencode:
            session = event["sessionID"] as? String ?? session
            let part = event["part"] as? [String: Any]
            if type == "step_start" { step = ""; text = nil }
            if type == "text", let value = part?["text"] as? String { step += value }
            if type == "step_finish", part?["reason"] as? String == "stop" { text = step }
        case .codex:
            if type == "thread.started" { session = event["thread_id"] as? String }
            if type == "turn.failed" { throw FacetError("Codex 未能完成处理，请检查登录状态、额度或网络后重试。") }
            guard type == "item.completed", let item = event["item"] as? [String: Any],
                  item["type"] as? String == "agent_message" else { return }
            let phase = item["phase"] as? String
            if phase == "final_answer" || (phase == nil && !final) {
                final = phase == "final_answer"
                text = item["text"] as? String
            }
        default: throw FacetError.denied
        }
    }
}

package struct AgentSelection: Sendable {
    package let agent: RecordAgent
    package let model, effort, key: String
    package let baseURL: URL?

    package static func customURL(_ input: String) -> URL? {
        var address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        guard let parts = URLComponents(string: address, encodingInvalidCharacters: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) || host.hasSuffix(".local")
        guard parts.scheme?.lowercased() == "https" || (local && parts.scheme?.lowercased() == "http") else { return nil }
        return parts.url
    }

    package init(_ agent: RecordAgent, model: String = "", effort: String = "", key: String = "", baseURL: String = "") {
        self.agent = agent
        self.model = model
        self.effort = effort
        self.key = key
        self.baseURL = agent == .custom ? Self.customURL(baseURL) : agent.baseURL
    }

    package var missingAPI: String? {
        if !agent.isLocal, agent != .custom, key.isEmpty { return "请在「设置 › Agent 与模型」填写 \(agent.name) 的 API Key。" }
        if baseURL == nil { return "请在「设置 › Agent 与模型」填写有效的接口地址。" }
        return nil
    }

    var missingLocal: String { "未找到 \(agent.name)。请检查是否已安装，或在设置中切换其他 Agent。" }

    func missing(executable: URL?) -> String? {
        if agent.isLocal {
            return executable == nil ? missingLocal : nil
        }
        if let missingAPI { return missingAPI }
        if model.isEmpty { return "请在「设置 › Agent 与模型」为 \(agent.name) 选择模型。" }
        return nil
    }
}

extension ProcessingRun {
    package func ask(_ selection: AgentSelection, workspace: URL, preset: AgentPreset, prompt: String,
                     session: String? = nil, executable: URL? = nil) throws -> AgentResponse {
        try invoke(selection, workspace: workspace, preset: preset, prompt: prompt,
                   session: session, executable: executable, delivery: nil)
    }

    func invoke(_ selection: AgentSelection, workspace: URL, preset: AgentPreset, prompt: String,
                session: String? = nil, executable: URL?, delivery: DeliveryMethod?) throws -> AgentResponse {
        let agent = selection.agent
        try beginInvocation(agent.name)
        defer { endInvocation() }
        if !agent.isLocal {
            let writable = try preset.writable(for: delivery)
            if let missing = selection.missing(executable: nil) { throw FacetError(missing) }
            return try responses(selection, workspace: Workspace(workspace), preset: preset,
                                 prompt: prompt, writable: writable, session: session)
        }
        let command = try agent.command(preset: preset, prompt: prompt, model: selection.model, effort: selection.effort,
                                        session: session, delivery: delivery)
        guard let tool = executable ?? agent.executable else { throw FacetError(selection.missingLocal) }
        var reply = FinalReply()
        try execute(command, executable: tool, in: workspace) { try reply.consume($0, agent: agent) }
        guard let text = reply.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FacetError("\(agent.name) 没有返回完整答复。")
        }
        return AgentResponse(text: text, session: reply.session ?? session)
    }
}
