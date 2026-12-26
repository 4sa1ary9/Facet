import Foundation
import os
import Testing
@testable import FacetCore

private typealias Object = [String: Any]

private final class MockResponses: URLProtocol, @unchecked Sendable {
    struct State {
        var replies: [(Int, String)]
        var bodies = [Data]()
        var cancel: ProcessingRun?
    }
    static let state = OSAllocatedUnfairLock(initialState: State(replies: []))

    override class func canInit(with request: URLRequest) -> Bool {
        let host = request.url?.host
        return host == "models.dev" || host == "fixture.test" || RecordAgent.api.contains { $0.baseURL?.host == host }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let auth = request.value(forHTTPHeaderField: "Authorization")
        if request.url?.host == "models.dev" {
            #expect(auth == nil)
            respond(200, #"{"openrouter":{"models":{"test/model":{"name":"Test","tool_call":true,"modalities":{"output":["text"]}}}}}"#)
            return
        }
        if request.httpMethod == "GET" {
            if request.url?.host == "fixture.test" {
                #expect(request.url?.path == "/v1/models" && auth == nil)
            } else {
                #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/models/user")
                #expect(auth == "Bearer fixture-key")
            }
        } else {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = stream.read(&bytes, maxLength: bytes.count)
                if n <= 0 { break }
                body.append(contentsOf: bytes.prefix(n))
            }
        }
        let (reply, run) = Self.state.withLock { [body] in
            $0.bodies.append(body)
            return ($0.replies.isEmpty ? nil : $0.replies.removeFirst(), $0.cancel)
        }
        if let run { run.cancel(); return }
        guard let (status, data) = reply else {
            Issue.record("收到多余请求")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        respond(status, data)
    }

    private func respond(_ status: Int, _ data: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct ResponsesTests {
    private let choice = AgentSelection(.openrouter, model: "test/model", effort: "high", key: "fixture-key")
    private let message = #"{"type":"message","content":[{"type":"output_text","text":"完成"}]}"#

    private func stream(_ items: [String], end: String = "response.completed") -> String {
        var events = items.map { #"{"type":"response.output_item.done","item":\#($0)}"# }
        if !end.isEmpty { events.append(#"{"type":"\#(end)","response":{"status":"completed"}}"#) }
        return events.map { "data: " + $0 + "\r\n\r\n" }.joined()
    }

    private func mock(_ replies: [(Int, String)], _ test: (Workspace, ProcessingRun) throws -> Void) throws {
        MockResponses.state.withLock { $0 = .init(replies: replies) }
        try #require(URLProtocol.registerClass(MockResponses.self))
        defer {
            URLProtocol.unregisterClass(MockResponses.self)
            MockResponses.state.withLock { $0 = .init(replies: []) }
        }
        try withWorkspace { root, db in
            let run = ProcessingRun(sessionsDirectory: db.deletingLastPathComponent().appendingPathComponent("sessions"))
            try test(Workspace(root), run)
        }
    }

    private func bodies() throws -> [Object] {
        try MockResponses.state.withLock { $0.bodies }.map { data in
            try #require(JSONSerialization.jsonObject(with: data) as? Object)
        }
    }

    @Test func availableModels() async throws {
        let data = #"{"data":[{"id":"test/model"},{"id":"private"}]}"#
        MockResponses.state.withLock { $0 = .init(replies: [(200, data), (401, "{}"), (200, data), (404, "{}")]) }
        try #require(URLProtocol.registerClass(MockResponses.self))
        defer { URLProtocol.unregisterClass(MockResponses.self) }
        let models = try await ModelCatalog.load(choice)
        #expect(models.map(\.name) == ["Test"])
        do {
            _ = try await ModelCatalog.load(choice)
            Issue.record("应拒绝无效 Key")
        } catch { #expect(error.localizedDescription == "API Key 无效或无权限。") }
        let custom = AgentSelection(.custom, baseURL: "https://fixture.test/v1")
        let all = try await ModelCatalog.load(custom)
        #expect(all.map(\.name) == ["Test", "private"])
        do {
            _ = try await ModelCatalog.load(custom)
            Issue.record("应提示检查接口地址")
        } catch { #expect(error.localizedDescription.contains("/v1")) }
    }

    @Test func toolRoundsAndSession() throws {
        let reasoning = #"{"type":"reasoning","id":"r1","encrypted_content":"bytes","summary":[],"extra":{"signature":"signed"}}"#
        let read = #"{"type":"function_call","call_id":"c1","name":"Read","arguments":"{\"file_path\":\"llm/wiki/模型 A.md\"}"}"#
        let glob = #"{"type":"function_call","call_id":"c2","name":"Glob","arguments":"{\"pattern\":\"llm/**/*.md\"}"}"#
        let denied = #"{"type":"function_call","call_id":"c3","name":"Write","arguments":"{\"file_path\":\"llm/x.md\",\"content\":\"禁止\"}"}"#
        let final = stream([message], end: "response.done")
        try mock([(200, stream([reasoning, read, glob])), (200, stream([denied])), (200, final), (200, final)]) { ws, run in
            let preset = try ws.preset("ask")
            let answer = try run.ask(choice, workspace: ws.root, preset: preset, prompt: "查询")
            #expect(answer.text == "完成")
            let id = try #require(answer.session)
            let file = run.sessionsDirectory.appendingPathComponent(id + ".json")
            #expect(try !String(contentsOf: file, encoding: .utf8).contains(choice.key))
            let expired = run.sessionsDirectory.appendingPathComponent(UUID().uuidString + ".json")
            try Data().write(to: expired)
            try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: expired.path)
            let next = try run.ask(.init(.openrouter, model: choice.model, key: choice.key), workspace: ws.root,
                                   preset: ws.preset("find"), prompt: "继续", session: id)
            #expect(next.session == id)
            #expect(!FileManager.default.fileExists(atPath: expired.path))
            let requests = try bodies()
            try #require(requests.count == 4)
            #expect(Set(requests[0].keys) == ["model", "input", "instructions", "tools", "store", "stream", "reasoning"])
            #expect(requests[0]["store"] as? Bool == false && requests[0]["stream"] as? Bool == true)
            #expect(requests[0]["reasoning"] as? [String: String] == ["effort": "high"])
            let tools = try #require(requests[0]["tools"] as? [Object])
            #expect(tools.compactMap { $0["name"] as? String } == ["Read", "Glob", "Grep"])
            #expect(tools.allSatisfy { $0["strict"] as? Bool == false })
            let readParameters = try #require(tools.first?["parameters"] as? Object)
            #expect(readParameters["required"] as? [String] == ["file_path"])
            let fields = try #require(readParameters["properties"] as? [String: [String: String]])
            #expect(fields == ["file_path": ["type": "string"], "offset": ["type": "integer"], "limit": ["type": "integer"]])
            let second = try #require(requests[1]["input"] as? [Object])
            try #require(second.count == 6)
            let original = try JSONSerialization.jsonObject(with: Data(reasoning.utf8)) as? NSDictionary
            #expect(second[1] as NSDictionary == original)
            #expect(second.compactMap { $0["call_id"] as? String } == ["c1", "c2", "c1", "c2"])
            #expect(second[4]["type"] as? String == "function_call_output")
            #expect((second[5]["output"] as? String)?.contains("llm/wiki/模型 A.md") == true)
            let third = try #require(requests[2]["input"] as? [Object])
            #expect((third.last?["output"] as? String)?.contains("错误") == true)
            #expect(!FileManager.default.fileExists(atPath: try ws.file("llm/x.md").path))
            let fourth = try #require(requests[3]["input"] as? [Object])
            #expect(Array(fourth.dropLast(2)) as NSArray == third as NSArray)
            #expect(fourth.suffix(2).first?["type"] as? String == "message")
            #expect(fourth.last?["content"] as? String == "继续")
            #expect(requests[3]["reasoning"] == nil)
            #expect(try requests[3]["instructions"] as? String == AgentPreset.Invocation(preset).instructions)
            #expect(requests[3]["tools"] as? NSArray == tools as NSArray)
            try FileManager.default.removeItem(at: file)
            #expect(throws: FacetError.self) { try run.ask(choice, workspace: ws.root, preset: preset, prompt: "继续", session: id) }
        }
    }

    @Test func resumedToolsRequireBothOriginalAndCurrentPermission() throws {
        let glob = #"{"type":"function_call","call_id":"c1","name":"Glob","arguments":"{\"pattern\":\"llm/**/*.md\"}"}"#
        let grep = #"{"type":"function_call","call_id":"c2","name":"Grep","arguments":"{\"pattern\":\"模型\"}"}"#
        let final = stream([message])
        try mock([(200, final), (200, stream([glob, grep])), (200, final), (200, final)]) { ws, run in
            let source = try #require(AgentPreset.defaults["ask"])
            func ask(_ tools: String, session: String? = nil) throws -> AgentResponse {
                let role = try AgentPreset(id: "ask", source: source.replacing("[Read, Glob, Grep]", with: tools))
                return try run.ask(choice, workspace: ws.root, preset: role, prompt: "查询", session: session)
            }
            let id = try #require(ask("[Read, Glob]").session)
            _ = try ask("[Read, Grep]", session: id)
            _ = try ask("[Read, Glob, Grep]", session: id)
            let requests = try bodies()
            try #require(requests.count == 4)
            let active = try #require(requests[1]["tools"] as? [Object])
            #expect(active.count == 1 && active.first?["type"] as? String == "function")
            #expect(active.first?["name"] as? String == "Read")
            #expect((requests[1]["instructions"] as? String)?.hasSuffix("本轮可用工具以此为准：Read。") == true)
            let input = try #require(requests[2]["input"] as? [Object])
            let results = input.compactMap { $0["output"] as? String }
            #expect(results == Array(repeating: "错误：" + FacetError.denied.localizedDescription, count: 2))
            #expect(requests[3]["tools"] as? NSArray == requests[0]["tools"] as? NSArray)
            #expect(requests[3]["instructions"] as? String == requests[0]["instructions"] as? String)
        }
    }

    @Test func errorsAndCancellation() throws {
        let failure = #"{"error":{"message":"fixture-key 无效"}}"#
        try mock([(401, failure), (400, failure), (200, stream([message], end: "")),
                  (200, #"data: {"type":"response.failed","response":{"status":"failed","error":{"message":"fixture-key 限流"}}}"# + "\n\n"),
                  (200, stream([message]).replacing("status\":\"completed", with: "status\":\"incomplete"))]) { ws, run in
            let role = try ws.preset("ask")
            func ask() throws -> AgentResponse { try run.ask(choice, workspace: ws.root, preset: role, prompt: "测试") }
            for expected in ["API Key 无效", "400", "没有返回完整答复", "限流", "没有返回完整答复"] {
                do { _ = try ask(); Issue.record("应拒绝失败或不完整的回复") }
                catch {
                    #expect(error.localizedDescription.contains(expected))
                    #expect(!error.localizedDescription.contains(choice.key))
                }
            }
            MockResponses.state.withLock { $0.cancel = run }
            #expect(throws: CancellationError.self) { try ask() }
            #expect(try bodies().count == 6)
        }
    }

    @Test func knowledgeDeliveryDoesNotSaveSession() throws {
        let write = #"{"type":"function_call","call_id":"note","name":"Write","arguments":"{\"file_path\":\"llm/wiki/new.md\",\"content\":\"投递正文\"}"}"#
        let reply = #"{"type":"message","content":[{"type":"output_text","text":"{\"path\":\"llm/wiki/new.md\"}"}]}"#
        try mock([(200, stream([write])), (200, stream([reply]))]) { ws, run in
            var results = [ProcessingResult]()
            let hints = try run.process(ws, selection: choice) { results.append($0) }
            #expect(hints.isEmpty)
            #expect(results.first?.result == "[[llm/wiki/new]]")
            #expect(try String(contentsOf: ws.file("llm/wiki/new.md"), encoding: .utf8) == "投递正文")
            #expect(!FileManager.default.fileExists(atPath: run.sessionsDirectory.path))
            let requests = try bodies()
            let tools = try #require(requests.first?["tools"] as? [Object])
            #expect(tools.contains { $0["name"] as? String == "Write" })
            #expect(tools.contains { $0["type"] as? String == "openrouter:web_search" })
        }
    }

    @Test func roundLimit() throws {
        let call = #"{"type":"function_call","call_id":"more","name":"Read","arguments":"{}"}"#
        try mock(Array(repeating: (200, stream([call])), count: 50)) { ws, run in
            do {
                _ = try run.ask(choice, workspace: ws.root, preset: ws.preset("ask"), prompt: "测试上限")
                Issue.record("应达到轮数上限")
            } catch let error as FacetError {
                #expect(error.localizedDescription.contains("50 轮"))
            }
            #expect(try bodies().count == 50)
        }
    }

    @Test func missingKeyPreservesDelivery() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let selection = AgentSelection(.openai, model: "test")
            let before = try ws.inbox(selection: selection)
            #expect(!before.dueAgent && !before.pending.isEmpty)
            let hints = try ProcessingRun().process(ws, selection: selection) { _ in Issue.record("不应开始投递") }
            #expect(hints.contains { $0.contains("API Key") })
            #expect(try ws.inbox(selection: selection).pending.map(\.path) == before.pending.map(\.path))
        }
    }
}
