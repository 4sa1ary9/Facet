import AppKit
import FacetCore
import FacetFixtures
import Testing
@testable import FacetApp

extension WorkspaceTests {
    @Test func agentComposerLeavesMarkedReturnToInputMethod() throws {
        let field = AgentComposer.Input(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
        var sends = 0
        field.send = { sends += 1 }
        func key(_ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        }
        field.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(field.hasMarkedText())
        #expect(try !field.handleReturn(key()))
        #expect(sends == 0)
        field.unmarkText()
        field.keyDown(with: try key(.shift))
        #expect(field.string == "ni\n" && sends == 0)
        field.keyDown(with: try key())
        field.keyDown(with: try key(.command))
        #expect(sends == 2 && field.string == "ni\n")
    }

    @Test func agentReplyPreservesMarkdownAndWorkspaceLinks() async throws {
        try app.copyFixtures()
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
        model.loadPresets()
        model.agents.preferences = AgentPreferences(agent: .claude)
        model.draft = "检查回复排版"
        model.send(try #require(model.preset), browser: browser, input: .draft(context: ""),
                   executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        let reply = try #require(model.conversation.last)
        #expect(reply.origin == nil && reply.links.first?.path == "llm/wiki/模型 A.md")
        #expect(reply.reply.contains("# 摘要\n\n- 第一项") && reply.reply.contains("~~~swift\nlet x = 1"))
        let body = String(repeating: reply.reply + "\n\n", count: 6)
        let preview = StudyPreview(text: body, path: reply.origin, browser: browser)
        let editor = preview.makeCoordinator()
        let host = StudyPreview.PreviewHost(frame: CGRect(x: 0, y: 0, width: 340, height: 80))
        host.editor = editor
        host.addSubview(editor.scrollView)
        host.layout()
        #expect(editor.text == body && !editor.scrollView.hasVerticalScroller)
        #expect(host.intrinsicContentSize.height > 360)
        editor.onLinkClick?(.wiki("@llm/wiki/模型 A"))
        #expect(browser.path == "llm/wiki/模型 A.md")
    }

    @Test(.timeLimit(.minutes(1))) func trackResearchAndRecommendation() async throws {
        try app.copyFixtures()
        let browser = app.browser()
        let model = app.today()
        model.loadPresets()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.refreshStudy(browser)
        let workspace = try Workspace(app.root)
        let hold = app.root.appendingPathComponent("hold-research")
        try Data().write(to: hold)
        model.selectPreset("track")
        model.draft = "学习模型"
        let role = try #require(model.preset)
        model.send(role, browser: browser, input: .draft(context: ""), executable: Fixtures.agent)
        let id = try #require(try workspace.tracks().first?.id)
        #expect(model.draft.isEmpty && !model.busy)
        while model.research != nil && !fm.fileExists(atPath: app.root.appendingPathComponent("research-input").path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.research?.id == id)
        #expect(model.editTrack(id, title: "自己的名称", goal: "新的目标", browser: browser))
        #expect(model.createTrack("另一个目标", browser: browser, executable: Fixtures.agent))
        let queued = try #require(model.researchQueue.first?.id)
        model.stopResearch(queued)
        try fm.removeItem(at: hold)
        while model.research != nil || !model.researchQueue.isEmpty { await Task.yield() }
        let tracks = try workspace.tracks()
        let result = try #require(tracks.first)
        #expect(result.title == "自己的名称" && result.goal == "新的目标" && result.topics.first?.title == "推理")
        #expect(tracks.last?.researched == nil && model.recommendAfterResearch)
        model.removeTopic("推理", from: id, browser: browser)
        #expect(try workspace.tracks().first?.topics.isEmpty == true)
        browser.notice?.action?.perform()
        #expect(try workspace.tracks().first?.topics.first?.title == "推理")

        app.defaults.set(false, forKey: DefaultsKey.dailyRecommendation)
        let gate = app.root.appendingPathComponent("hold-selection")
        try Data().write(to: gate)
        #expect(model.recommendationTrigger(browser, daily: false)?.afterResearch == true)
        model.recommendIfNeeded(browser, executable: Fixtures.agent)
        #expect(model.recommending && !model.recommendAfterResearch)
        #expect(model.recommendationTrigger(browser, daily: true) == nil)
        while model.busy && !fm.fileExists(atPath: app.root.appendingPathComponent("selection-input").path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.busy)
        model.endTrack(id, browser: browser)
        try fm.removeItem(at: gate)
        while model.busy { await Task.yield() }
        #expect(model.learning?.candidates.isEmpty == true && model.learning?.recommendedToday == false)
        model.recommendIfNeeded(browser, executable: Fixtures.agent)
        #expect(!model.busy)
        model.restoreTrack(id, browser: browser)
        #expect(model.editTrack(id, title: "保留", goal: "无效回复", browser: browser))
        model.startResearch(id, browser: browser, executable: Fixtures.agent)
        while model.research != nil || !model.researchQueue.isEmpty { await Task.yield() }
        #expect(model.researchErrors[id] != nil && !model.recommendAfterResearch)
        #expect(try workspace.tracks().first?.topics.first?.title == "推理")
        #expect(model.createTrack("无效回复", browser: browser, executable: Fixtures.agent))
        while model.research != nil || !model.researchQueue.isEmpty { await Task.yield() }
        let failed = try #require(try workspace.tracks().last)
        #expect(failed.goal == "无效回复" && failed.researched == nil && model.researchErrors[failed.id] != nil)
        #expect(!model.recommendAfterResearch)
    }

    @Test func independentActionsDoNotConsumeChatOrPendingSelection() async throws {
        try app.copyFixtures()
        let browser = app.browser()
        let model = app.today()
        model.loadPresets()
        let file = app.root.appendingPathComponent(".facet/presets/find.md")
        let preset = try String(contentsOf: file, encoding: .utf8).replacing("找文档", with: "测试对话")
            .replacing("quick: false", with: "quick: true")
        try preset.write(to: file, atomically: true, encoding: .utf8)
        model.loadPresets()
        let ask = try #require(model.preset)
        let reading = try #require(model.presets.first { $0.output == .picks })
        model.draft = "测试对话"
        model.send(ask, browser: browser, input: .draft(context: ""), executable: Fixtures.agent)
        model.draft = "下一条"
        while model.busy { await Task.yield() }
        #expect(model.conversation.count == 1 && model.session == "fixture")
        model.send(reading, browser: browser, input: .topic("专题", tomorrow: false), executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        #expect(model.candidateNotice?.contains("索引") == true)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.refreshStudy(browser)
        app.defaults.set(false, forKey: DefaultsKey.dailyRecommendation)
        #expect(model.recommendationTrigger(browser, daily: false) == nil)
        model.recommendIfNeeded(browser, executable: Fixtures.agent)
        #expect(!model.busy)
        app.defaults.removeObject(forKey: DefaultsKey.dailyRecommendation)
        #expect(model.recommendationTrigger(browser, daily: true)?.day == model.learning?.day)
        model.recommendIfNeeded(browser, executable: Fixtures.agent)
        #expect(model.recommending)
        let firstRun = try #require(model.run)
        model.recommendIfNeeded(browser, executable: Fixtures.agent)
        #expect(model.run === firstRun)
        model.run?.cancel()
        while model.busy { await Task.yield() }
        #expect(!model.recommending)
        #expect(model.candidateNotice?.contains("取消") == true)
        let reopened = app.today()
        reopened.loadPresets()
        reopened.refreshStudy(browser)
        #expect(reopened.recommendationTrigger(browser, daily: true) == nil)
        reopened.recommendIfNeeded(browser, executable: Fixtures.agent)
        #expect(!reopened.busy)
        model.send(reading, browser: browser, input: .topic("模型", tomorrow: false), executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        #expect(model.candidateNotice == "已跳过 1 项重复、无效或超量的推荐。")
        #expect(model.learning?.recommendedToday == true)
        #expect(model.learning?.candidates.contains { $0.path == "llm/wiki/模型 A.md" } == true)
        let shortcut = try #require(model.presets.first { $0.quick && $0.output == .text })
        model.send(shortcut, browser: browser, executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        #expect(model.quickReply?.prompt == shortcut.name)
        let calls = try String(contentsOf: app.root.appendingPathComponent("calls"), encoding: .utf8)
        #expect(!calls.contains("--resume"))
        #expect(model.preset == ask && model.session == "fixture" && model.conversation.count == 1)
        #expect(model.draft == "下一条")
        model.selectPreset(reading.id)
        #expect(model.session == nil && model.conversation.isEmpty)
        #expect(model.quickReply?.prompt == shortcut.name)
        model.newChat(resuming: "test")
        #expect(model.quickReply?.prompt == shortcut.name)

        let study = try #require(model.presets.first { $0.output == .study })
        try model.updateStudy(browser.index) { try $0.addToToday("llm:wiki/模型 A.md") }
        model.send(study, browser: browser, executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        #expect(model.quickReply == nil && !model.hasChatProposal)
        model.send(shortcut, browser: browser, executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        #expect(model.pending?.advice.items.map(\.question) == ["问题"])
        model.newChat()
        model.selectPreset(ask.id)
        model.newChat(resuming: "fixture")
        model.agents.preferences.models["claude"] = "another"
        #expect(model.session == nil && model.conversation.isEmpty)
        #expect(model.pending?.advice.items.map(\.question) == ["问题"])
        model.discardProposal()
        #expect(model.pending == nil)

        model.selectPreset(study.id)
        model.send(study, browser: browser, input: .draft(context: ""), executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        #expect(model.hasChatProposal)
        model.newChat()
        #expect(model.pending == nil)
    }

    @Test(arguments: [false, true]) func pendingAdviceStaysWithItsOriginalQuestion(reindex: Bool) async throws {
        try app.copyFixtures()
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
        model.loadPresets()
        let study = try #require(model.presets.first { $0.output == .study })
        let id = "llm:wiki/模型 A.md"
        try model.updateStudy(browser.index) { try $0.addToToday(id) }
        model.send(study, browser: browser, executable: Fixtures.agent)
        while model.busy { await Task.yield() }
        try #require(model.pending?.advice.items.first?.ids == [id])
        let title = try #require(model.learning?.points[id]?.title)
        let file = app.root.appendingPathComponent("llm/wiki/模型 A.md")
        let original = try Data(contentsOf: file)
        try Data("---\ntitle: 另一道题\n---\n# 另一道题\n## 核心理解\n已替换\n".utf8).write(to: file)
        if reindex {
            browser.refresh()
            while browser.refreshing { await Task.yield() }
            model.refreshStudy(browser)
            try #require(model.learning?.points[id]?.title == "另一道题")
        }
        #expect(model.pending?.points[id]?.title == title)
        model.confirmPending(browser: browser)
        #expect(model.pending != nil && model.selectionMessage != nil)
        #expect(model.learning?.points[id]?.advice == nil)
        try original.write(to: file)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.confirmPending(browser: browser)
        #expect(model.pending == nil && model.learning?.points[id]?.advice?.question == "问题")
    }

    @Test func effectiveModelOwnsTheConversation() throws {
        try fm.createDirectory(at: app.root, withIntermediateDirectories: true)
        let model = app.today()
        model.loadPresets()
        let file = app.root.appendingPathComponent(".facet/presets/ask.md")
        let role = try String(contentsOf: file, encoding: .utf8).replacing("model: \"\"", with: "model: preset-model")
        try role.write(to: file, atomically: true, encoding: .utf8)
        model.loadPresets()
        #expect(model.agents.choice(model.preset).model == "preset-model")
        model.newChat(resuming: "session")
        model.agents.preferences.models["codex"] = "other"
        model.agents.preferences.models["claude"] = "preset-model"
        #expect(model.session == "session")
        model.agents.preferences.models["claude"] = "custom"
        #expect(model.session == nil)
        let reopened = app.today()
        #expect(reopened.agents.choice(model.preset).model == "custom")

        var draft = model.agents.preferences
        draft.agent = .codex
        #expect(model.agents.choice(model.preset, using: draft).model == "other")
        draft.models["codex"] = nil
        #expect(model.agents.choice(model.preset, using: draft).model.isEmpty)
        #expect(model.agents.choice(model.preset).model == "custom")
    }
}
