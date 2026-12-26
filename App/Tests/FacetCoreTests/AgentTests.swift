import Foundation
import Testing
@testable import FacetCore

@Suite(.serialized)
struct AgentTests {
    @Test(arguments: RecordAgent.local)
    func conversation(agent: RecordAgent) throws {
        try withWorkspace { root, db in
            let workspace = try Workspace(root)
            let preset = try workspace.preset("ask")
            let fake = try workspace.file("fake-agent")
            let run = ProcessingRun()
            let first = try run.ask(.init(agent, model: "test"), workspace: root, preset: preset, prompt: "测试对话", executable: fake)
            #expect(first.session == "fixture")
            #expect(first.text == "请看[[@llm/wiki/模型 A]]")
            let index = try Index(workspace: root, databaseURL: db)
            #expect(index.citations(first.text, from: nil).first?.path == "llm/wiki/模型 A.md")
            let next = try run.ask(.init(agent), workspace: root, preset: preset, prompt: "测试对话\n\"续接\"", session: first.session, executable: fake)
            #expect(next.session == first.session)
            #expect(next.text == first.text)
            let args = try String(contentsOf: workspace.file("calls"), encoding: .utf8)
            let flag: [RecordAgent: String] = [.claude: "--resume", .agy: "--conversation", .opencode: "--session", .codex: "resume"]
            #expect(args.contains(flag[agent]! + " fixture"))
            #expect(args.contains("--model test"))
            #expect(!args.contains("skip-permissions"))
            let calls = args.split(separator: "\n")
            #expect(calls.count == 2)
            switch agent {
            case .claude:
                #expect(calls.allSatisfy { $0.contains(#"--settings {"disableAllHooks":true}"#) })
            case .codex:
                #expect(calls.allSatisfy { $0.hasPrefix("--disable hooks exec --json ") })
                #expect(calls.last?.hasSuffix(" resume fixture -") == true)
            case .opencode:
                let config = try String(contentsOf: workspace.file("opencode-config"), encoding: .utf8)
                #expect(config == (ProcessInfo.processInfo.environment["OPENCODE_CONFIG_CONTENT"] ?? #"{"plugins":["-vibe-island"]}"#))
            case .agy:
                #expect(args.contains("--input-format stream-json --output-format stream-json --sandbox --mode plan"))
                let data = try Data(contentsOf: workspace.file("agy-input"))
                let event = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                #expect(event?["event"] as? String == "user")
                let message = event?["message"] as? [String: String]
                #expect(message?["content"] == preset.guidance(writable: false) + "\n\n任务\n测试对话\n\"续接\"")
                #expect(throws: FacetError.self) {
                    try run.ask(.init(agent), workspace: root, preset: preset, prompt: "测试对话失败", executable: fake)
                }
            default: Issue.record("应为本机 Agent")
            }
        }
    }

    @Test func editablePresets() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let roles = try ws.presets()
            #expect(roles.filter(\.quick).count == 3)
            let retired = try ws.file(".facet/presets/todo.md")
            try "---\nname: 规划待办\noutput: reminders\n---\n".write(to: retired, atomically: true, encoding: .utf8)
            #expect(try ws.presets().count == roles.count && !FileManager.default.fileExists(atPath: retired.path))
            let url = try ws.file(".facet/presets/ask.md")
            let text = try String(contentsOf: url, encoding: .utf8).replacing("agent: claude", with: "agent: agy")
            try text.write(to: url, atomically: true, encoding: .utf8)
            #expect(try ws.presets().first { $0.id == "ask" }?.agent == .agy)
            let crlf = (text + "\n---\n补充要求").replacing("\n", with: "\r\n")
            let preset = try AgentPreset(id: "ask", source: crlf)
            #expect(preset.agent == .agy && preset.body.hasSuffix("\n---\n补充要求"))
            let note = Markdown(crlf, filename: "ask")
            #expect(crlf.components(separatedBy: "\r\n").dropFirst(note.bodyStart).joined(separator: "\n") == preset.body)
            #expect(note.navigation.first?.path == ["笔记属性"])
            #expect(throws: FacetError.self) { try AgentPreset(id: "ask", source: text.replacing("permission: read", with: "permission: write")) }
            #expect(throws: FacetError.self) { try AgentPreset(id: "broken", source: "---\n---\n") }
        }
    }

    @Test func retiringTodoPreservesUserPresetsAndExamples() throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let count = try workspace.presets().count
            let file = try workspace.file(".facet/presets/todo.md")
            let custom = try #require(AgentPreset.defaults["ask"]) + "\n示例\n---\noutput: reminders\n---\n"
            try Data(custom.utf8).write(to: file)
            #expect(try workspace.presets().contains { $0.id == "todo" && $0.output == .text })
            #expect(try Data(contentsOf: file) == Data(custom.utf8))

            let old = "---\r\nname: 规划待办\r\noutput: 'reminders'\r\n---\r\n自定义指令"
            try Data(old.utf8).write(to: file)
            let renamed = try workspace.file(".facet/presets/我的日程.md")
            let copy = custom.replacing("output: text", with: "output: reminders")
            try Data(copy.utf8).write(to: renamed)
            #expect(try workspace.presets().count == count)
            #expect(try Data(contentsOf: file) == Data(old.utf8))
            #expect(try Data(contentsOf: renamed) == Data(copy.utf8))
            try Data("无效预设\noutput: reminders\n".utf8).write(to: file)
            #expect(throws: FacetError.self) { try workspace.presets() }
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test(arguments: RecordAgent.local)
    func permissionsFollowTheDelivery(agent: RecordAgent) throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let records = try workspace.preset("records")
            let source = try #require(AgentPreset.defaults["ask"])
            let query = try AgentPreset(id: "ask", source: source.replacing("[Read, Glob, Grep]", with: "[Read, Write, Bash]"))
            func arguments(_ preset: AgentPreset, delivery: DeliveryMethod?) throws -> [String] {
                try agent.command(preset: preset, prompt: "任务", model: "", session: nil, delivery: delivery).arguments
            }
            let reading = try arguments(query, delivery: nil)
            let memory = try arguments(records, delivery: .memory)
            let knowledge = try arguments(records, delivery: .knowledge)
            #expect(throws: FacetError.self) { try arguments(query, delivery: .knowledge) }
            #expect(throws: FacetError.self) { try arguments(records, delivery: .later) }
            for args in [reading, memory] {
                switch agent {
                case .claude:
                    let i = try #require(args.firstIndex(of: "--allowedTools"))
                    #expect(args[i + 1] == (args == reading ? "Read,Skill" : "Read,Glob,Grep,Skill"))
                case .codex:
                    #expect(args.contains("read-only") && args.contains("sandbox_workspace_write.network_access=false"))
                    #expect(args.contains(#"web_search="disabled""#))
                case .agy, .opencode: #expect(args.contains("plan"))
                default: Issue.record("应为本机 Agent")
                }
            }
            switch agent {
            case .claude:
                let i = try #require(knowledge.firstIndex(of: "--allowedTools"))
                let allowed = Set(knowledge[i + 1].split(separator: ","))
                #expect(allowed == ["Read", "Glob", "Grep", "Skill", "Edit", "Write", "WebFetch", "WebSearch", "Bash(defuddle:*)"])
            case .codex: #expect(knowledge.contains("workspace-write") && knowledge.contains("sandbox_workspace_write.network_access=true"))
            case .agy: #expect(knowledge.contains("accept-edits"))
            case .opencode: #expect(knowledge.contains("build"))
            default: Issue.record("应为本机 Agent")
            }
            #expect(throws: FacetError.self) {
                try ProcessingRun().ask(.init(agent), workspace: root, preset: records, prompt: "禁止直接调用", executable: workspace.file("fake-agent"))
            }
        }
    }

    @Test func cancelDuringOutputAndRefuseReentry() throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let fake = try workspace.file("fake-agent")
            let command = try RecordAgent.claude.command(preset: workspace.preset("ask"), prompt: "测试对话",
                                                        model: "", session: nil, delivery: nil)
            let run = ProcessingRun()
            var received = false
            func reenter() {
                #expect(throws: FacetError.self) { try run.execute(command, executable: fake, in: root) { _ in } }
            }
            #expect(throws: CancellationError.self) {
                try run.execute(command, executable: fake, in: root) { _ in
                    guard !received else { return }
                    received = true
                    reenter()
                    run.cancel()
                }
            }
            #expect(received && run.cancelled)
            let calls = try String(contentsOf: workspace.file("calls"), encoding: .utf8)
            #expect(calls.split(separator: "\n").count == 1)
        }
    }
}
