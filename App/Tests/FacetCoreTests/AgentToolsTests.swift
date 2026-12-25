import Foundation
import Testing
@testable import FacetCore

struct AgentToolsTests {
    @Test func writingAndRawBoundaries() throws {
        try withWorkspace { root, _ in
            let ws = try Workspace(root)
            let role = try ws.preset("records")
            let tools = AgentTools(workspace: ws, preset: role, writable: true, run: ProcessingRun())
            let readOnly = AgentTools(workspace: ws, preset: role, writable: false, run: ProcessingRun())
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
            let tools = AgentTools(workspace: ws, preset: try ws.preset("ask"), writable: false, run: ProcessingRun())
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
