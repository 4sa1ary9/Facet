@testable import FacetCore
import Foundation
import Testing
@testable import FacetApp

@MainActor
struct AgentPreferencesTests {
    @Test func keysPreferencesAndSession() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(name)
        let root = folder.appendingPathComponent("Knowledge")
        let keys = folder.appendingPathComponent("Facet/api-keys.json")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: folder)
        }
        defaults.set("codex", forKey: "agent")
        defaults.set(["codex": "local"], forKey: "agentModels")
        let model = TodayModel(root: root, defaults: defaults, keysURL: keys)
        model.loadPresets()
        #expect(model.agentPreferences.choice(model.preset).model == "local")
        model.agentPreferences.useAPI = true
        model.agentPreferences.provider = .deepseek
        model.agentPreferences.models["deepseek"] = "api-model"
        model.newChat(resuming: "same")
        model.agentPreferences.efforts["deepseek"] = "high"
        for key in ["first-test-key", "second-test-key"] {
            model.saveKey(key, for: .deepseek)
            let attributes = try fm.attributesOfItem(atPath: keys.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(model.agentPreferences.choice(model.preset).key == key)
            #expect(!String(describing: defaults.persistentDomain(forName: name)).contains(key))
        }
        #expect(model.session == "same")
        let reopened = TodayModel(root: root, defaults: defaults, keysURL: keys)
        let choice = reopened.agentPreferences.choice(model.preset)
        #expect(choice.agent == .deepseek && choice.model == "api-model")
        #expect(choice.key == "second-test-key" && choice.effort == "high")
        model.agentPreferences.selectModel("other", preset: model.preset, options: [])
        #expect(model.session == nil)
        #expect(model.agentPreferences.choice(model.preset).effort.isEmpty)
        model.saveKey("", for: .deepseek)
        #expect(model.agentPreferences.choice(model.preset).key.isEmpty)
        model.agentPreferences.useAPI = false
        #expect(model.agentPreferences.choice(model.preset).agent == .codex)
    }

    @Test func sourceKeepsOneSelection() {
        var preferences = AgentPreferences(agent: .codex)
        #expect(preferences.source == .codex)
        preferences.source = .deepseek
        #expect(preferences.useAPI && preferences.source == .deepseek && preferences.choice(nil).agent == .deepseek)
        preferences.source = .opencode
        #expect(!preferences.useAPI && preferences.choice(nil).agent == .opencode)
        preferences.source = nil
        #expect(preferences.source == nil && preferences.choice(nil).agent == .claude)
    }

    @Test func newEndpointAndLateCatalog() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let model = TodayModel(root: folder, defaults: defaults, keysURL: folder.appendingPathComponent("keys.json"))
        model.agentPreferences.useAPI = true
        model.agentPreferences.provider = .custom
        model.agentPreferences.apiBaseURL = "http://localhost:8000/v1"
        model.saveKey("old-fixture", for: .custom)
        await model.refreshModels(.custom) { old in
            #expect(old.key == "old-fixture")
            await model.saveKey("new-fixture", for: .custom)
            await model.refreshModels(.custom) { new in
                #expect(new.key == "new-fixture")
                return [ModelOption(id: "new", name: "New", efforts: [])]
            }
            return [ModelOption(id: "old", name: "Old", efforts: [])]
        }
        #expect(model.options(for: .custom)?.map(\.id) == ["new"])
        model.newChat(resuming: "saved")
        model.agentPreferences.apiBaseURL = "http://localhost:9000/v1"
        #expect(model.session == nil && model.options(for: .custom) == nil)
        #expect(defaults.string(forKey: "apiBaseURL") == "http://localhost:9000/v1")
    }
}
