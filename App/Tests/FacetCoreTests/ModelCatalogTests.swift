import Foundation
import Testing
@testable import FacetCore

struct ModelCatalogTests {
    @Test func parseLists() throws {
        let control = #"""
        {"type":"system"}
        {"type":"control_response","response":{"response":{"models":[{"value":"default","displayName":"Auto","supportedEffortLevels":["low","high"]},{"value":"opus","displayName":"Opus"}]}}}
        """#
        let claude = try ModelCatalog.parse(.claude, output: Data(control.utf8))
        #expect(claude.map(\.id) == ["", "opus"])
        #expect(claude.first?.name == "默认模型" && claude.first?.efforts == ["low", "high"])
        #expect(claude.last?.efforts == [])
        let models = #"{"models":[{"visibility":"list","slug":"gpt","display_name":"GPT","supported_reasoning_levels":[{"effort":"medium"}]},{"visibility":"hide","slug":"hidden"}]}"#
        let codex = try ModelCatalog.parse(.codex, output: Data(models.utf8))
        #expect(codex.map(\.id) == ["gpt"] && codex.first?.efforts == ["medium"])
        let agy = try ModelCatalog.parse(.agy, output: Data("Models\npro-high\tPro High\n".utf8))
        #expect(agy.map(\.id) == ["pro-high"] && agy.first?.name == "Pro High" && agy.first?.efforts == [])
        let directory = Data(#"""
        {"openrouter":{"models":{
          "a/old":{"name":"Old","release_date":"2025-01-01","tool_call":true,"modalities":{"output":["text"]}},
          "b/new":{"name":"New","release_date":"2026-01-01","tool_call":true,"modalities":{"output":["image","text"]},
            "reasoning_options":[{"type":"budget","values":[1]},{"type":"effort","values":[null,"high"]}]},
          "not-listed":{"tool_call":true,"modalities":{"output":["text"]}},
          "gone":{"tool_call":true,"status":"deprecated","modalities":{"output":["text"]}},
          "plain":{"tool_call":false,"modalities":{"output":["text"]}},
          "image":{"tool_call":true,"modalities":{"output":["image"]}}
        }}}
        """#.utf8)
        let listed = Data(#"{"data":[{"id":"a/old"},{"id":"unknown"},{"id":"b/new"},{"id":"gone"},{"id":"plain"},{"id":"image"}]}"#.utf8)
        let api = try ModelCatalog.parse(.openrouter, output: listed, directory: directory)
        #expect(api.map(\.id) == ["b/new", "a/old"] && api.first?.efforts == ["high"])
        let custom = try ModelCatalog.parse(.custom, output: listed, directory: directory)
        #expect(custom.map(\.id) == ["a/old", "unknown", "b/new", "gone", "plain", "image"])
        #expect(custom[1].name == "unknown" && custom[1].efforts.isEmpty)
        #expect(custom[2].name == "New" && custom[2].efforts == ["high"])
        #expect(try ModelCatalog.parse(.custom, output: listed).map(\.name) == custom.map(\.id))
        let cli = try ModelCatalog.parse(.opencode, output: Data("openrouter/b/new\nlocal/custom\n".utf8), directory: directory)
        #expect(cli.map(\.id) == ["openrouter/b/new", "local/custom"])
        #expect(cli.first?.efforts == ["high"] && cli.last?.efforts == [])
    }

    @Test func customAddress() throws {
        for host in ["localhost", "127.0.0.1", "[::1]", "server.local"] {
            let url = "http://\(host):8080/v1"
            #expect(AgentSelection.customURL("  " + url + "///\n")?.absoluteString == url)
        }
        #expect(AgentSelection.customURL("https://example.com/v1/")?.absoluteString == "https://example.com/v1")
        for input in ["", "example.com", "https:///v1", "http://example.com", "http://localhost.example.com",
                      "http://127.0.0.2", "ftp://localhost", "https://user:password@example.com/v1"] {
            #expect(AgentSelection.customURL(input) == nil)
        }
        let custom = AgentSelection(.custom, model: "test", baseURL: "http://localhost:8080")
        #expect(custom.missing(executable: nil) == nil)
        #expect(try custom.request("responses").value(forHTTPHeaderField: "Authorization") == nil)
        #expect(throws: FacetError.self) { try AgentSelection(.openai).request("models") }
    }

    @Test func effortAndLocalPresets() throws {
        let source = try #require(AgentPreset.defaults["ask"])
        let role = try AgentPreset(id: "ask", source: source)
        for provider in RecordAgent.api {
            #expect(throws: FacetError.self) {
                try AgentPreset(id: "ask", source: source.replacing("agent: claude", with: "agent: " + provider.rawValue))
            }
        }
        func args(_ agent: RecordAgent) throws -> [String] {
            try agent.command(preset: role, prompt: "", model: "p/model", effort: "high", session: "id", delivery: nil).arguments
        }
        #expect(try args(.claude).joined(separator: " ").contains("--effort high"))
        #expect(try args(.codex).joined(separator: " ").contains(#"-c model_reasoning_effort="high" --model p/model resume id"#))
        #expect(try args(.opencode).suffix(2) == ["--model", "p/model#high"])
        #expect(try !args(.agy).joined(separator: " ").contains("high"))
    }
}
