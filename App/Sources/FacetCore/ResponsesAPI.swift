import Foundation

private typealias Item = [String: Any]
private let incomplete = FacetError("没有返回完整答复。")

extension AgentSelection {
    func request(_ path: String) throws -> URLRequest {
        if let missingAPI { throw FacetError(missingAPI) }
        guard let baseURL else { throw FacetError.denied }
        var request = URLRequest(url: baseURL.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }
}

extension ProcessingRun {
    func responses(_ selection: AgentSelection, workspace: Workspace, invocation: AgentPreset.Invocation,
                   prompt: String, session: String?) throws -> AgentResponse {
        let tools = AgentTools(workspace: workspace, invocation: invocation, run: self)
        let id = session ?? UUID().uuidString
        let file = sessionsDirectory.appendingPathComponent(id + ".json")
        var definitions = tools.definitions(for: selection.agent)
        var functions = definitions.compactMap { $0["name"] as? String }
        var sessionBody: Item
        var input: [Item]
        let instructions: String
        if invocation.output == .text, session != nil {
            guard UUID(uuidString: id) != nil, FileManager.default.fileExists(atPath: file.path) else {
                throw FacetError("上次会话已过期，请新建对话。")
            }
            guard var saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Item,
                  let original = saved["tools"] as? [Item],
                  let originalInstructions = saved["instructions"] as? String,
                  let history = saved.removeValue(forKey: "input") as? [Item], saved["model"] as? String == selection.model
            else { throw FacetError("无法读取上次会话，请新建对话。") }
            // 续接只开放原会话与当前预设都允许的函数，不覆盖会话最初的授权。
            definitions = original.filter { item in
                guard let name = item["name"] as? String, item["type"] as? String == "function" else { return false }
                return functions.contains(name)
            }
            functions = definitions.compactMap { $0["name"] as? String }
            instructions = original.count == definitions.count ? originalInstructions
                : originalInstructions + "\n本轮可用工具以此为准：\(functions.isEmpty ? "无" : functions.joined(separator: "、"))。"
            sessionBody = saved
            input = history
        } else {
            instructions = invocation.instructions
            sessionBody = ["model": selection.model, "instructions": instructions,
                           "tools": definitions, "store": false, "stream": true]
            input = []
        }
        sessionBody["reasoning"] = selection.effort.isEmpty ? nil : ["effort": selection.effort]
        var body = sessionBody
        body["tools"] = definitions
        body["instructions"] = instructions
        input.append(["role": "user", "content": prompt])
        var request = try selection.request("responses")
        request.timeoutInterval = Double(Self.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for _ in 0..<50 {
            try checkCancellation()
            body["input"] = input
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let data: Data, status: Int
            do { (data, status) = try send(request) }
            catch URLError.notConnectedToInternet { throw FacetError("网络已断开，请检查网络连接。") }
            catch URLError.timedOut { throw Self.timeoutError(selection.agent.name) }
            catch is URLError { throw FacetError("无法连接到 \(selection.agent.name)，请检查网络。") }
            guard (200..<300).contains(status) else {
                throw Self.httpError(status, data: data, selection: selection)
            }
            let items = try Self.outputItems(data, key: selection.key)
            input += items
            try checkCancellation()
            let calls = items.filter { $0["type"] as? String == "function_call" }
            if calls.isEmpty {
                let message = items.last { $0["type"] as? String == "message" }
                let content = message?["content"] as? [Item] ?? []
                let text = content.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw incomplete }
                if invocation.output == .text {
                    sessionBody["input"] = input
                    try saveSession(sessionBody, to: file)
                }
                return AgentResponse(text: text, session: invocation.output == .text ? id : nil)
            }
            for call in calls {
                try checkCancellation()
                guard let callID = call["call_id"] as? String, let name = call["name"] as? String,
                      let arguments = call["arguments"] as? String else { throw incomplete }
                let output: String
                do {
                    guard functions.contains(name) else { throw FacetError.denied }
                    guard let args = try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? Item
                    else { throw FacetError("工具参数无效。") }
                    output = try tools.execute(name, args)
                } catch is CancellationError { throw CancellationError() }
                catch { output = "错误：" + error.localizedDescription }
                input.append(["type": "function_call_output", "call_id": callID, "output": output])
            }
        }
        throw FacetError("已达到 50 轮调用上限，处理已停止。")
    }

    static func httpError(_ status: Int, data: Data, selection: AgentSelection) -> FacetError {
        switch status {
        case 401, 403: return FacetError("API Key 无效或无权限。")
        case 404 where selection.agent == .custom: return FacetError("接口不可用，请检查接口地址是否包含 /v1。")
        case 404: return FacetError("模型不存在或地址不可用。")
        case 429: return FacetError("请求频率或额度受限。")
        default:
            let body = try? JSONSerialization.jsonObject(with: data) as? Item
            return serviceError("API 请求失败（\(status)）", (body?["error"] as? Item)?["message"], key: selection.key)
        }
    }

    private static func serviceError(_ title: String, _ message: Any?, key: String) -> FacetError {
        let detail = (message as? String ?? "").replacingOccurrences(of: key, with: "***").prefix(200)
        return FacetError(title + (detail.isEmpty ? "。" : "：" + detail))
    }

    private static func outputItems(_ data: Data, key: String) throws -> [Item] {
        var items = [Item]()
        var completed = false
        let stream = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        for block in stream.components(separatedBy: "\n\n") {
            let payload = block.split(separator: "\n").filter { $0.hasPrefix("data:") }
                .map { $0.dropFirst(5) }.joined(separator: "\n").trimmingCharacters(in: .whitespaces)
            if payload.isEmpty || payload == "[DONE]" { continue }
            guard let event = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? Item else { throw incomplete }
            let response = event["response"] as? Item
            let status = response?["status"] as? String
            switch event["type"] as? String {
            case "response.output_item.done":
                guard let item = event["item"] as? Item else { throw incomplete }
                items.append(item)
            case "response.completed", "response.done":
                guard status == "completed" else { fallthrough }
                completed = true
            case "response.incomplete", "response.failed", "error":
                let error = (response?["error"] ?? event["error"]) as? Item
                let reason = (response?["incomplete_details"] as? Item)?["reason"]
                throw serviceError("没有返回完整答复", error?["message"] ?? event["message"] ?? reason, key: key)
            default: break
            }
        }
        guard completed else { throw incomplete }
        return items
    }

    private func saveSession(_ body: Item, to file: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: body).write(to: file, options: .atomic)
        let cutoff = Date.now.addingTimeInterval(-30 * 86400)
        let files = try? fm.contentsOfDirectory(at: sessionsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])
        for url in files ?? [] where url.pathExtension == "json" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
            if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
