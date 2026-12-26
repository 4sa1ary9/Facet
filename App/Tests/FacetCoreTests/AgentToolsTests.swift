import Foundation
import Testing
@testable import FacetCore

struct AgentToolsTests {
    @Test func apiFunctionsFollowTheSameInvocationAsLocalCommands() throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let source = try #require(AgentPreset.defaults["ask"])
            let role = try AgentPreset(id: "ask", source: source.replacing("[Read, Glob, Grep]",
                with: "[Read, Write, Bash, WebSearch, WebFetch, Unknown]"))
            let query = try AgentPreset.Invocation(role)
            let tools = AgentTools(workspace: workspace, invocation: query, run: ProcessingRun())
            let functions = tools.definitions(for: .openai)
            #expect(functions.count == 1 && functions.first?["type"] as? String == "function")
            #expect(functions.first?["name"] as? String == "Read")
            for name in ["Unknown", "Bash", "Skill", "Write", "WebFetch", "WebSearch"] {
                do {
                    _ = try tools.execute(name, [:])
                    Issue.record("执行了未授权工具 \(name)")
                } catch let error as FacetError {
                    #expect(error.errorDescription == FacetError.denied.errorDescription)
                }
            }
            #expect(throws: FacetError.self) { try AgentPreset.Invocation(role, delivery: .knowledge) }
            let records = try #require(AgentPreset.defaults["records"])
            let delivery = try AgentPreset(id: "records", source: records.replacing(
                "[Read, Glob, Grep, Edit, Write, WebFetch, WebSearch, defuddle]", with: "[Read, Unknown]"))
            let knowledge = try AgentPreset.Invocation(delivery, delivery: .knowledge)
            #expect(knowledge.instructions.contains("工具：Read、Edit、Write、WebFetch、WebSearch、defuddle。"))
            #expect(!knowledge.instructions.contains("Unknown"))
            let track = try AgentPreset.Invocation(workspace.preset("track"))
            let research = AgentTools(workspace: workspace, invocation: track, run: ProcessingRun())
            let definitions = research.definitions(for: .openai)
            #expect(definitions.compactMap { $0["name"] as? String } == ["Read", "Glob", "Grep", "WebFetch"])
            #expect(definitions.contains { $0["type"] as? String == "web_search" })
            #expect(throws: FacetError.self) { try research.execute("WebSearch", [:]) }
        }
    }

    @Test func writingAndRawBoundaries() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let role = try ws.preset("records")
            let tools = try AgentTools(workspace: ws, invocation: .init(role, delivery: .knowledge), run: ProcessingRun())
            let readOnly = try AgentTools(workspace: ws, invocation: .init(role, delivery: .memory), run: ProcessingRun())
            let search = tools.definitions(for: .openrouter).last
            #expect(search?["type"] as? String == "openrouter:web_search")
            #expect(tools.definitions(for: .deepseek).last?["type"] as? String == "web_search")
            #expect(readOnly.definitions(for: .openai).count == 3)
            let raw = "llm/raw/source/file.md"
            let index = "llm/raw/source/README.md"
            let note = "llm/wiki/new.md"
            func write(_ path: String, _ text: String = "样本") throws {
                _ = try tools.execute("Write", ["file_path": path, "content": text])
            }
            func edit(_ path: String) throws {
                _ = try tools.execute("Edit", ["file_path": path, "old_string": "样本", "new_string": "已更新"])
            }
            #expect(throws: FacetError.self) { try readOnly.execute("Write", ["file_path": raw, "content": "禁止"]) }
            try write(raw)
            #expect(throws: (any Error).self) { try write(raw, "覆盖") }
            #expect(throws: (any Error).self) { try edit(raw) }
            #expect(try tools.execute("Read", ["file_path": raw]) == "样本")
            try write(index)
            try edit(index)
            #expect(try tools.execute("Read", ["file_path": index]) == "已更新")
            try write(note, "样本样本")
            #expect(throws: FacetError.self) { try edit(note) }
            try write(note)
            try edit(note)
            let fm = FileManager.default
            let link = try ws.file("llm/raw/link")
            try fm.createSymbolicLink(at: link, withDestinationURL: root.deletingLastPathComponent())
            try fm.createSymbolicLink(at: ws.file("llm/wiki/link.md"), withDestinationURL: ws.file(raw))
            for path in ["records/new.md", ".facet/new.md", "llm/.facet/new.md", "llm/AGENTS.md",
                         "llm/claude.MD", "llm/file.txt", "../escape.md", "llm/../escape.md", "llm/raw/link/new/a.md",
                         "llm/wiki/link.md", root.deletingLastPathComponent().appendingPathComponent("outside.md").path] {
                #expect(throws: FacetError.self) { try write(path) }
            }
            #expect(throws: FacetError.self) { try tools.execute("Read", ["file_path": "llm/wiki/link.md"]) }
            #expect(throws: FacetError.self) { try tools.execute("Read", ["file_path": "~/.agents/skills/../outside"]) }
            #expect(throws: FacetError.self) { try tools.execute("WebFetch", ["url": "file:///etc/hosts"]) }
        }
    }

    @Test func queryArgumentsPreserveTheRequestedScopeAndPage() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let tools = try AgentTools(workspace: ws, invocation: .init(ws.preset("ask")), run: ProcessingRun())
            let path = "llm/wiki/模型 A.md"
            for tool in ["Glob", "Grep"] {
                #expect(throws: FacetError.self) { try tools.execute(tool, ["path": ["llm"], "pattern": "模型"]) }
            }
            #expect(throws: FacetError.self) { try tools.execute("Grep", ["glob": ["*.md"], "pattern": "模型"]) }
            for value in ["true", #""3""#, "1.5"] {
                let data = Data(#"{"file_path":"\#(path)","limit":\#(value)}"#.utf8)
                let args = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                #expect(throws: FacetError.self) { try tools.execute("Read", args) }
            }
            let data = Data(#"{"file_path":"\#(path)","offset":null,"limit":1}"#.utf8)
            let args = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(try tools.execute("Read", args).contains("offset=2"))
        }
    }

    @Test func truncationOnlyOffersExistingResultsAndLines() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let tools = try AgentTools(workspace: ws, invocation: .init(ws.preset("ask")), run: ProcessingRun())
            let path = "llm/wiki/模型 A.md"
            let params = ["path": path, "pattern": "内容"]
            let page = String(repeating: "内容\n", count: 200)
            let file = root.appendingPathComponent(path)
            try Data(page.utf8).write(to: file)
            let full = try tools.execute("Grep", params)
            #expect(full.split(separator: "\n").count == 200)
            try Data((page + "更多内容").utf8).write(to: file)
            #expect(try tools.execute("Grep", params) == full + "\n仅显示前 200 条，请缩小范围。")

            let longLine = String(repeating: "字", count: 40_001)
            for ending in ["", "\n"] {
                try Data((longLine + ending).utf8).write(to: file)
                let last = try tools.execute("Read", ["file_path": path])
                #expect(last.hasSuffix("本行过长，已截断。"))
            }
            try Data((longLine + "\n下文").utf8).write(to: file)
            #expect(try tools.execute("Read", ["file_path": path]).hasSuffix("用 offset=2 续读。"))
            #expect(try tools.execute("Read", ["file_path": path, "offset": 2]) == "下文")
        }
    }

    @Test func externalLibraryAndSearch() throws {
        try withWorkspace { root, _ in
            let fm = FileManager.default
            let external = root.deletingLastPathComponent().appendingPathComponent("outside")
            try fm.createDirectory(at: external, withIntermediateDirectories: true)
            try fm.createDirectory(at: root.appendingPathComponent(".facet"), withIntermediateDirectories: true)
            let config = #"{"libraries":[{"path":"../outside","id":"extra"}]}"#
            try Data(config.utf8).write(to: root.appendingPathComponent(Workspace.configPath))
            let file = external.appendingPathComponent("article.md")
            try Data("第一行\n第二行\n第三行".utf8).write(to: file)
            let ws = try Workspace(root)
            let tools = try AgentTools(workspace: ws, invocation: .init(ws.preset("ask")), run: ProcessingRun())
            let text = try tools.execute("Read", ["file_path": "extra/article.md", "offset": 2, "limit": 1])
            #expect(text.hasPrefix("第二行") && text.contains("offset=3"))
            #expect(try tools.execute("Read", ["file_path": file.path]).contains("第一行"))
            let found = try tools.execute("Grep", ["path": "extra", "pattern": "^第二", "glob": "*.md"])
            #expect(found.hasSuffix("article.md:2:第二行"))
            try Data([255, 254]).write(to: file)
            #expect(throws: (any Error).self) { try tools.execute("Read", ["file_path": file.path]) }
            #expect(try tools.execute("Grep", ["path": "extra", "pattern": "."]) == "没有匹配结果。")
        }
    }
}
