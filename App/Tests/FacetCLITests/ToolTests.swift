import ArgumentParser
import Foundation
import MCP
import Testing
@testable import FacetCLI

struct ToolTests {
    @Test func allLibrariesIncludeExternalNotes() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = temp.appendingPathComponent("workspace")
        defer { try? fm.removeItem(at: temp) }
        for folder in ["workspace/.facet", "workspace/notes", "external", "external/records"] {
            try fm.createDirectory(at: temp.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data(#"{"libraries":[{"path":"notes"},{"path":"../external"},{"path":"../external/records"}]}"#.utf8)
            .write(to: root.appendingPathComponent(".facet/workspace.json"))
        try Data("外部资料".utf8).write(to: temp.appendingPathComponent("external/资料.md"))
        let first = String(repeating: "甲", count: 7_999) + "👨‍👩‍👧‍👦"
        let last = "e\u{301}末尾"
        try Data((first + last).utf8).write(to: temp.appendingPathComponent("external/长文.md"))
        let args = ["--all", "--workspace", root.path, "--database", temp.appendingPathComponent("index.sqlite").path]
        let server = try await MCPCommand.parse(args).makeServer()
        let transport = InMemoryTransport.makePair()
        try await server.start(transport: transport.server)
        let client = Client(name: "FacetCLITests", version: "1.0")
        _ = try await client.connect(transport: transport.client)
        let reply = try await client.callTool(name: "read", arguments: ["path": "external/资料.md"])
        #expect(!reply.isError && reply.content.first?.textValue?.contains("外部资料") == true)
        let tools = try await client.listTools().tools
        #expect(!tools.contains { $0.name == "recall" })
        func page(_ offset: Value) async throws -> [String: Value] {
            let result = try await client.callTool(name: "read", arguments: ["path": "external/长文.md", "offset": offset])
            let text = try #require(result.content.first?.textValue)
            return try JSONDecoder().decode([String: Value].self, from: Data(text.utf8))
        }
        let start = try await page(0)
        #expect(start["markdown"] == .string(first))
        let offset = try #require(start["nextOffset"])
        #expect(offset == 8_000)
        let end = try await page(offset)
        #expect(end["markdown"] == .string(last))
        #expect(end["nextOffset"] == nil)
        await client.disconnect()
        await server.stop()
    }

    @Test(arguments: ["cv-crack:segmentation", "records"])
    func scopedTools(scope: String) async throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("FacetCoreTests/Fixtures")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let options = ["--workspace", fixtures.path, "--database", temp.appendingPathComponent("index.sqlite").path]
        #expect(throws: (any Error).self) { try MCPCommand.parse(options) }
        let args = options + ["--scope", scope]
        #expect(throws: (any Error).self) { try MCPCommand.parse(args + ["--all"]) }
        #expect(throws: (any Error).self) { try MCPCommand.parse(options + ["--scope", ""]) }
        #expect(try Search.parse(args + ["词"]).limit == 10)
        #expect(try Recall.parse(args + ["词"]).limit == 10)
        #expect(try List.parse(args).filter == "libraries")
        let server = try await MCPCommand.parse(args).makeServer()
        let transport = InMemoryTransport.makePair()
        try await server.start(transport: transport.server)
        let client = Client(name: "FacetCLITests", version: "1.0")
        _ = try await client.connect(transport: transport.client)

        let tools = try await client.listTools().tools
        let base: Set<String> = ["search", "read", "outline", "links", "list", "today"]
        let path = scope == "records" ? "2026/12/20261216-090000-editor.md" : "wiki/segmentation/骨架化.md"
        #expect(Set(tools.map(\.name)) == (scope == "records" ? base.union(["recall"]) : base))
        for tool in tools {
            let schema = try #require(tool.inputSchema.objectValue)
            #expect(schema["additionalProperties"] == false)
            let fields = try #require(schema["properties"]?.objectValue)
            #expect(fields["scope"] == nil)
            var arguments: [String: Value] = ["scope": "agent"]
            if schema["required"] == ["path"] { arguments["path"] = .string(path) }
            if schema["required"] == ["query"] { arguments["query"] = "编辑器" }
            let override = try await client.callTool(name: tool.name, arguments: arguments)
            #expect(override.isError)
            if ["read", "outline", "links"].contains(tool.name) {
                #expect(schema["required"] == ["path"])
                let missing = try await client.callTool(name: tool.name, arguments: [:])
                #expect(missing.isError)
            }
            if tool.name == "search" || tool.name == "recall" {
                #expect(schema["required"] == ["query"])
                let missing = try await client.callTool(name: tool.name, arguments: [:])
                #expect(missing.isError)
                let limit = try #require(fields["limit"]?.objectValue)
                #expect(limit["minimum"] == 1)
                #expect(limit["maximum"] == 100)
                #expect(limit["default"] == 10)
                for value: Value in [0, 101, 1.5, "1", false] {
                    let invalid = try await client.callTool(name: tool.name, arguments: ["query": "工具", "limit": value])
                    #expect(invalid.isError)
                }
            } else if tool.name == "list" {
                #expect(fields["filter"]?.objectValue?["default"] == "libraries")
                #expect(fields["filter"]?.objectValue?["enum"] == ["libraries", "documents", "papers", "wiki", "cards"])
            }
        }
        let denied = try await client.callTool(name: "read", arguments: ["path": "agent/索引.md"])
        #expect(denied.isError)
        for invalid: [String: Value] in [
            ["query": 7], ["query": "   "],
            ["query": "工具", "library": "agent"], ["query": "工具", "scope": "agent"], ["query": "工具", "block": "a"],
        ] {
            let response = try await client.callTool(name: "search", arguments: invalid)
            #expect(response.isError)
        }
        let query = scope == "records" ? "编辑器" : "细化"
        let name = scope == "records" ? "recall" : "search"
        let result = try await client.callTool(name: name, arguments: ["query": .string(query), "limit": 1])
        #expect(!result.isError)
        let text = try #require(result.content.first?.textValue)
        let rows = try JSONDecoder().decode([[String: Value]].self, from: Data(text.utf8))
        #expect(rows.count == 1)
        if scope == "records" {
            #expect(rows.first?["conclusion"] == "采用 FloKit")
            let cli = try Recall.parse(args + [query, "--limit", "1"])
            #expect(try json(cli.source.open().recall(cli.query, limit: cli.limit)) == text)
        } else {
            #expect(rows.first?["path"] == "cv-crack/wiki/segmentation/骨架化.md")
            #expect(rows.first?["block"] == "center")
            let cli = try Search.parse(args + [query, "--limit", "1"])
            let index = try cli.source.open()
            #expect(try json(index.search(cli.query, limit: cli.limit)) == text)
            for invalid: [String: Value] in [
                ["offset": -1], ["offset": 99_999], ["line": -1], ["line": 8, "block": "center"],
                ["heading": "核心理解", "block": "center"], ["heading": "骨架化", "line": 8],
                ["path": "/tmp/笔记.md"], ["path": "../agent/索引.md"], ["path": "wiki/frequency/频域.md"],
            ] {
                let arguments = ["path": Value.string(path)].merging(invalid) { _, new in new }
                let rejected = try await client.callTool(name: "read", arguments: arguments)
                #expect(rejected.isError)
            }
            let cases: [(String, [String: Value], String)] = [
                ("list", [:], try json(index.list())),
                ("list", ["filter": "cards"], try json(index.list(filter: "cards"))),
                ("read", ["path": .string(path), "block": "center"], try json(index.read(path, block: "center"))),
                ("read", ["path": .string(path), "heading": "核心理解", "line": 8],
                 try json(index.read(path, heading: "核心理解", line: 8))),
                ("links", ["path": .string(path)], try json(index.links(path))),
                ("outline", ["path": .string(path)], try json(index.outline(path))),
                ("today", [:], try json(index.today())),
            ]
            for (tool, parameters, expected) in cases {
                let reply = try await client.callTool(name: tool, arguments: parameters)
                #expect(!reply.isError)
                #expect(reply.content.compactMap(\.textValue) == [expected])
            }
        }
        await client.disconnect()
        await server.stop()
    }
}
