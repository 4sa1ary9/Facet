import FacetCore
import Foundation
import Testing
@testable import FacetApp

@MainActor
struct WorkspaceTests {
    @Test func effectiveModelOwnsTheConversation() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let model = TodayModel(root: root, defaults: defaults)
        model.loadPresets()
        let file = root.appendingPathComponent(".facet/presets/ask.md")
        let role = try String(contentsOf: file, encoding: .utf8).replacing("model: \"\"", with: "model: preset-model")
        try role.write(to: file, atomically: true, encoding: .utf8)
        model.loadPresets()
        #expect(model.agentPreferences.choice(model.preset).model == "preset-model")
        model.newChat(resuming: "session")
        model.agentPreferences.models["codex"] = "other"
        model.agentPreferences.models["claude"] = "preset-model"
        #expect(model.session == "session")
        model.agentPreferences.models["claude"] = "custom"
        #expect(model.session == nil)
        let reopened = TodayModel(root: root, defaults: defaults)
        #expect(reopened.agentPreferences.choice(model.preset).model == "custom")

        var draft = model.agentPreferences
        draft.agent = .codex
        #expect(draft.choice(model.preset).model == "other")
        draft.models["codex"] = nil
        #expect(draft.choice(model.preset).model.isEmpty)
        #expect(model.agentPreferences.choice(model.preset).model == "custom")
    }
}
