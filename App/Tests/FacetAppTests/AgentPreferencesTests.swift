@testable import FacetCore
import Foundation
import Testing
@testable import FacetApp

@MainActor
struct AgentPreferencesTests {
    private let fm = FileManager.default
    private let app: AppTestWorkspace

    init() throws { app = try AppTestWorkspace() }

    @Test func keysPreferencesAndSession() throws {
        try fm.createDirectory(at: app.root, withIntermediateDirectories: true)
        app.defaults.set("codex", forKey: "agent")
        app.defaults.set(["codex": "local"], forKey: "agentModels")
        let model = app.today()
        model.loadPresets()
        #expect(model.agents.choice(model.preset).model == "local")
        model.agents.preferences.useAPI = true
        model.agents.preferences.provider = .deepseek
        model.agents.preferences.models["deepseek"] = "api-model"
        model.newChat(resuming: "same")
        model.agents.preferences.efforts["deepseek"] = "high"
        for key in ["first-test-key", "second-test-key"] {
            model.agents.saveAPI(.init(.deepseek, key: key))
            let attributes = try fm.attributesOfItem(atPath: app.keys.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(model.agents.choice(model.preset).key == key)
            #expect(!String(describing: app.defaults.persistentDomain(forName: app.name)).contains(key))
        }
        #expect(model.session == "same")
        let reopened = app.today()
        let choice = reopened.agents.choice(model.preset)
        #expect(choice.agent == .deepseek && choice.model == "api-model")
        #expect(choice.key == "second-test-key" && choice.effort == "high")
        model.agents.preferences.selectModel("other", preset: model.preset, options: [])
        #expect(model.session == nil)
        #expect(model.agents.choice(model.preset).effort.isEmpty)
        model.agents.preferences.useAPI = false
        #expect(model.agents.choice(model.preset).agent == .codex)
        model.agents.preferences.source = .deepseek
        model.agents.removeAPI(.deepseek)
        #expect(model.agents.choice(model.preset).key.isEmpty)
        #expect(model.agents.connection(for: .deepseek).key.isEmpty)
    }

    @Test func addAndRemoveAPIs() throws {
        let model = app.today()
        func stored() throws -> [String: String] {
            try JSONDecoder().decode([String: String].self, from: Data(contentsOf: app.keys))
        }

        model.agents.saveAPI(.init(.openai, key: "first"))
        model.agents.saveAPI(.init(.deepseek, key: "second"))
        model.agents.preferences.source = .openai
        let address = "http://localhost:8000/v1"
        model.agents.saveAPI(.init(.custom, key: " third ", baseURL: address + "/"))
        #expect(model.connected(.custom))
        #expect(app.defaults.string(forKey: "apiBaseURL") == address)
        #expect(try stored()["custom"] == "third")
        #expect(model.agents.preferences.source == .openai)

        model.agents.removeAPI(.custom)
        #expect(!model.connected(.custom) && model.agents.connection(for: .custom).key.isEmpty)
        #expect(model.agents.apiBaseURL.isEmpty && app.defaults.string(forKey: "apiBaseURL") == "")
        #expect(try stored() == ["openai": "first", "deepseek": "second"])
        #expect(model.agents.preferences.source == .openai)

        let draft = model.agents.preferences
        model.agents.removeAPI(.openai)
        #expect(model.agents.preferences.source == nil && !model.agents.preferences.useAPI)
        #expect(!model.agents.canApply(draft))
        model.agents.apply(draft)
        #expect(model.agents.preferences.source == nil && model.agents.connection(for: .openai).key.isEmpty)
        #expect(try stored() == ["deepseek": "second"])
        #expect(model.agents.connection(for: .deepseek).key == "second")
        model.agents.saveAPI(.init(.custom, baseURL: address))
        #expect(model.connected(.custom) && model.agents.connection(for: .custom).key.isEmpty)
    }

    @Test func failedKeyAccessDoesNotReplaceOtherProviders() throws {
        let model = app.today()
        let saved = model.agents.saveAPI(.init(.openai, key: "first"))
        try #require(saved)
        model.agents.preferences.source = .openai
        try fm.removeItem(at: app.keys)
        try fm.createDirectory(at: app.keys, withIntermediateDirectories: false)
        model.agents.removeAPI(.openai)
        #expect(model.agents.keyError != nil && model.agents.preferences.source == .openai)
        #expect(model.agents.connection(for: .openai).key == "first")
        try fm.removeItem(at: app.keys)
        let invalid = Data(#"{"openai":"unreadable""#.utf8)
        try invalid.write(to: app.keys)
        let reopened = app.today()
        #expect(reopened.agents.keyError != nil)
        let overwritten = reopened.agents.saveAPI(.init(.deepseek, key: "other"))
        #expect(!overwritten)
        #expect(try Data(contentsOf: app.keys) == invalid)
    }

    @Test func sourceKeepsOneSelection() {
        var preferences = AgentPreferences(agent: .codex)
        #expect(preferences.source == .codex)
        preferences.source = .deepseek
        #expect(preferences.useAPI && preferences.source == .deepseek && preferences.backend(nil) == .deepseek)
        preferences.source = .opencode
        #expect(!preferences.useAPI && preferences.backend(nil) == .opencode)
        preferences.source = nil
        #expect(preferences.source == nil && preferences.backend(nil) == .claude)
    }

    @Test func keyChangeExpiresAnUnopenedCatalogAndOfflineKeepsLastSuccess() async throws {
        let first = app.today()
        first.agents.saveAPI(.init(.openai, key: "first"))
        await first.refreshModels(.openai) { _ in [.init(id: "one", name: "One", efforts: [])] }
        let editor = app.today()
        editor.agents.saveAPI(.init(.openai, key: "second"))
        let next = app.today()
        await next.refreshModels(.openai) { selection in
            #expect(selection.key == "second")
            throw URLError(.notConnectedToInternet)
        }
        #expect(next.catalogs[.openai].error != nil)
        #expect(next.catalogs[.openai].options?.map(\.id) == ["one"])
        await next.refreshModels(.openai) { _ in [.init(id: "two", name: "Two", efforts: [])] }
        #expect(next.catalogs[.openai].error == nil)
        #expect(next.catalogs[.openai].options?.map(\.id) == ["two"])
        await next.refreshModels(.openai) { _ in Issue.record("同一小时重复加载"); return [] }
        await next.refreshModels(.openai, force: true) { _ in throw FacetError("认证失败") }
        #expect(next.catalogs[.openai].options == nil && next.catalogs[.openai].error == "认证失败")
        #expect(app.defaults.data(forKey: "availableModels.openai") == nil)
    }

    @Test func newEndpointAndLateCatalog() async throws {
        let model = app.today()
        model.agents.preferences.useAPI = true
        model.agents.preferences.provider = .custom
        let address = "http://localhost:8000/v1"
        model.agents.saveAPI(.init(.custom, key: "old-fixture", baseURL: address))
        await model.refreshModels(.custom) { old in
            #expect(old.key == "old-fixture")
            let saved = await MainActor.run { model.agents.saveAPI(.init(.custom, key: "new-fixture", baseURL: address)) }
            try #require(saved)
            await model.refreshModels(.custom) { new in
                #expect(new.key == "new-fixture")
                return [ModelOption(id: "new", name: "New", efforts: [])]
            }
            return [ModelOption(id: "old", name: "Old", efforts: [])]
        }
        #expect(model.catalogs[.custom].options?.map(\.id) == ["new"])
        model.agents.saveAPI(.init(.custom, baseURL: address))
        await model.refreshModels(.custom) { selection in
            #expect(selection.key.isEmpty)
            throw URLError(.notConnectedToInternet)
        }
        #expect(model.catalogs[.custom].options?.map(\.id) == ["new"])
        model.newChat(resuming: "saved")
        model.agents.saveAPI(.init(.custom, key: "new-fixture", baseURL: "http://localhost:9000/v1"))
        #expect(model.session == nil && model.catalogs[.custom].options == nil)
        #expect(app.defaults.string(forKey: "apiBaseURL") == "http://localhost:9000/v1")
        await model.refreshModels(.custom) { _ in
            await MainActor.run { model.agents.removeAPI(.custom) }
            return [.init(id: "late", name: "Late", efforts: [])]
        }
        await model.refreshModels(.custom) { _ in Issue.record("移除后的来源不能重新发起请求"); return [] }
        #expect(model.catalogs[.custom].options == nil && !model.catalogs[.custom].loading)
        #expect(app.defaults.data(forKey: "availableModels.custom") == nil)
    }
}
