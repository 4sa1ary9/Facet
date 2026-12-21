import FacetCore
import Foundation
import Testing
@testable import FacetApp

@MainActor
struct WorkspaceTests {
    @Test func slotNamesAreOptionalAndDoNotHideQueueErrors() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var hints = ["已有投递提示"]
        #expect(TodayModel.slotNames(from: url, hints: &hints).isEmpty)
        #expect(hints == ["已有投递提示"])
        let slot = #"{"id":"bookmarks","name":"书签","defaultTime":"tonight"}"#
        try Data("[\(slot)]".utf8).write(to: url)
        #expect(TodayModel.slotNames(from: url, hints: &hints) == ["bookmarks": "书签"])
        #expect(hints == ["已有投递提示"])
        for invalid in ["[", "[]", "[\(slot),\(slot)]", #"[{"id":"later","name":""}]"#] {
            try Data(invalid.utf8).write(to: url)
            var messages = hints
            #expect(TodayModel.slotNames(from: url, hints: &messages).isEmpty)
            #expect(messages.count == 2 && messages.first == hints.first && messages.last?.contains("slots.json") == true)
        }
    }

    @Test(.timeLimit(.minutes(1))) func watchesNewExternalLibrary() async throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("Knowledge")
        let external = parent.appendingPathComponent("Books")
        try fm.createDirectory(at: root.appendingPathComponent(".facet"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: parent) }
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        let workspace = try Workspace(root)
        let events = AsyncStream<Bool>.makeStream()
        let watcher = WorkspaceWatcher(root: workspace.root) { events.continuation.yield($0) }
        defer { withExtendedLifetime(watcher) {} }
        try watcher.watch(workspace.libraries)
        var changes = events.stream.makeAsyncIterator()
        let config = root.appendingPathComponent(".facet/workspace.json")
        try Data(#"{"libraries":[{"path":"../Books"}]}"#.utf8).write(to: config)
        let configuration = await changes.next()
        #expect(configuration == true)

        try watcher.watch(Workspace(root).libraries)
        let file = external.appendingPathComponent("笔记.md")
        try Data("正文".utf8).write(to: file)
        let note = await changes.next()
        #expect(note == false)
        try Data("附件".utf8).write(to: external.appendingPathComponent("说明.txt"))
        let attachment = await changes.next()
        #expect(attachment == true)
        try fm.removeItem(at: file)
        let removed = await changes.next()
        #expect(removed == false)
    }

    @Test func studyWritesRequireFreshStateAndReflectSavedEventsAfterSnapshotFailure() throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let path = "llm/notes/阅读.md"
        let article = root.appendingPathComponent(path)
        try fm.createDirectory(at: article.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# 阅读".utf8).write(to: article)
        let index = try FacetCore.Index(workspace: root, databaseURL: base.appendingPathComponent("index.sqlite"))
        let model = TodayModel(root: root, defaults: defaults)
        #expect(throws: FacetError.self) {
            try model.updateStudy(nil) { _ in Issue.record("索引未就绪时不应写入") }
        }
        try model.updateStudy(index) { study in
            var plan = study.plan
            try plan.readNext(path)
        }
        let item = try #require(model.plan?.items.first)
        let broken = root.appendingPathComponent(".facet/log/2026-01/broken.jsonl")
        try fm.createDirectory(at: broken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"type":"reading.plan"}"#.utf8).write(to: broken)
        #expect(throws: DecodingError.self) {
            try model.updateStudy(index) { _ in Issue.record("不能用上次缓存的计划写入") }
        }
        try fm.removeItem(at: broken)
        try Data().write(to: root.appendingPathComponent(".facet/plans"))
        #expect(throws: FacetError.self) {
            try model.updateStudy(index) { study in
                var plan = study.plan
                try plan.change(item, to: .today)
            }
        }
        #expect(model.learning?.reading.map(\.path) == [path])
        #expect(try ReadingPlan(index).items.map(\.action) == [.today])
    }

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
