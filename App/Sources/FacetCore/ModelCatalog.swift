import Foundation

package struct ModelOption: Codable, Sendable, Identifiable {
    package let id, name: String
    package let efforts: [String]
}

package enum ModelCatalog {
    private typealias Object = [String: Any]
    private static let unavailable = FacetError("无法读取模型列表。")

    private static func directory() async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: URL(string: "https://models.dev/api.json")!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    package static func load(_ selection: AgentSelection) async throws -> [ModelOption] {
        let agent = selection.agent
        var output = Data()
        if RecordAgent.local.contains(agent) {
            guard let executable = agent.executable else { throw FacetError(AgentSelection(agent).missingLocal) }
            let command: AgentCommand
            switch agent {
            case .claude:
                command = AgentCommand(name: agent.name, arguments: [
                    "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--strict-mcp-config", "--settings", #"{"disableAllHooks":true}"#, "--no-session-persistence"
                ], request: #"{"type":"control_request","request_id":"1","request":{"subtype":"initialize"}}"# + "\n")
            case .codex: command = AgentCommand(name: agent.name, arguments: ["debug", "models"], request: "")
            default: command = AgentCommand(name: agent.name, arguments: ["models"], request: "")
            }
            try ProcessingRun().execute(command, executable: executable, in: .homeDirectory, timeout: 60) { output.append($0) }
            return try await parse(agent, output: output, directory: agent == .opencode ? directory() : Data())
        }

        let request = try selection.request(agent == .openrouter ? "models/user" : "models")
        async let metadata = directory()
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw unavailable }
        guard (200..<300).contains(http.statusCode) else {
            throw ProcessingRun.httpError(http.statusCode, data: data, selection: selection)
        }
        let catalog = agent == .custom ? (try? await metadata) ?? Data() : try await metadata
        return try parse(agent, output: data, directory: catalog)
    }

    static func parse(_ agent: RecordAgent, output: Data = Data(), directory: Data = Data()) throws -> [ModelOption] {
        let catalog = directory.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: directory) as? Object) ?? [:]
        var providers = [String: [String: Object]]()
        func models(_ provider: String) -> [String: Object] {
            if let cached = providers[provider] { return cached }
            let models = (catalog[provider] as? Object)?["models"] as? [String: Object] ?? [:]
            providers[provider] = models
            return models
        }
        func efforts(_ model: Object?) -> [String] {
            let options = model?["reasoning_options"] as? [Object]
            let values = options?.first { $0["type"] as? String == "effort" }?["values"] as? [Any]
            return values?.compactMap { $0 as? String } ?? []
        }
        var lines: [Substring] { String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) }
        let options: [ModelOption]
        switch agent {
        case .claude:
            var models = [Object]()
            for line in lines {
                guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
                      event["type"] as? String == "control_response",
                      let response = (event["response"] as? Object)?["response"] as? Object,
                      let list = response["models"] as? [Object] else { continue }
                models = list
                break
            }
            options = models.compactMap {
                guard let id = $0["value"] as? String else { return nil }
                return ModelOption(id: id == "default" ? "" : id, name: id == "default" ? "默认模型" : $0["displayName"] as? String ?? id,
                                   efforts: $0["supportedEffortLevels"] as? [String] ?? [])
            }
        case .codex:
            let body = try JSONSerialization.jsonObject(with: output) as? Object
            options = (body?["models"] as? [Object] ?? []).compactMap {
                guard $0["visibility"] as? String == "list", let id = $0["slug"] as? String else { return nil }
                let levels = $0["supported_reasoning_levels"] as? [Object] ?? []
                return ModelOption(id: id, name: $0["display_name"] as? String ?? id, efforts: levels.compactMap { $0["effort"] as? String })
            }
        case .agy:
            options = lines.compactMap {
                let parts = $0.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return ModelOption(id: String(parts[0]), name: String(parts[1]), efforts: [])
            }
        case .opencode:
            options = lines.compactMap {
                let parts = $0.split(separator: "/", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                let model = models(String(parts[0]))[String(parts[1])]
                return ModelOption(id: String($0), name: String(parts[1]), efforts: efforts(model))
            }
        default:
            guard let body = try? JSONSerialization.jsonObject(with: output) as? Object,
                  let data = body["data"] as? [Object] else { throw unavailable }
            let ids = data.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
            if agent == .custom {
                return ids.map { id in
                    let model = RecordAgent.api.lazy.filter { $0 != .custom }.compactMap { models($0.rawValue)[id] }.first
                    return ModelOption(id: id, name: model?["name"] as? String ?? id, efforts: efforts(model))
                }
            }
            let listed = Set(ids)
            let known = models(agent.rawValue)
            guard !known.isEmpty else { throw unavailable }
            return known.filter { id, model in
                let output = (model["modalities"] as? Object)?["output"] as? [String]
                return listed.contains(id) && model["tool_call"] as? Bool == true && model["status"] as? String != "deprecated" && output?.contains("text") == true
            }.sorted {
                let a = $0.value["release_date"] as? String ?? "", b = $1.value["release_date"] as? String ?? ""
                return a == b ? $0.key < $1.key : a > b
            }.map { id, model in
                ModelOption(id: id, name: model["name"] as? String ?? id, efforts: efforts(model))
            }
        }
        guard !options.isEmpty else { throw unavailable }
        return options
    }
}
