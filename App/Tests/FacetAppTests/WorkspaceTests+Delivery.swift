import AppKit
import FacetCore
import FacetFixtures
import FloKit
import Testing
@testable import FacetApp

extension WorkspaceTests {
    @Test func clewlineLinks() async throws {
        try fm.createDirectory(at: app.root.appendingPathComponent("cv"), withIntermediateDirectories: true)
        let note = app.root.appendingPathComponent("cv/中文 笔记.md")
        try Data("正文".utf8).write(to: note)
        let model = app.today()
        let deliveries = model.deliveries
        let browser = app.browser()
        var shown = 0
        deliveries.openNote = browser.openNote
        var notices = [String]()
        deliveries.notify = { notices.append($0) }
        func send(_ link: String) throws -> Bool {
            deliveries.handleLink(try #require(URL(string: link))) { shown += 1 }
        }

        #expect(try send("facet://open?path=cv%2F%E4%B8%AD%E6%96%87%20%E7%AC%94%E8%AE%B0.md"))
        #expect(browser.index == nil && browser.file == note && shown == 1)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(browser.index != nil && browser.file == note)
        for link in ["facet://open?path=cv%2F%2E%2E%2Fother.md", "facet://open?path=%2Ftmp%2Fnote.md",
                     "facet://unknown", "facet://open?path=a.md&path=b.md", "facet://process?now=1",
                     "facet://open?path=a.md#fragment", "facet://open", "facet://process/other"] {
            #expect(try !send(link))
        }
        #expect(!model.busy)
        #expect(try send("facet://process"))
        let run = try #require(deliveries.run)
        #expect(try send("facet://process"))
        #expect(deliveries.run === run && !model.busy && browser.file == note && shown == 1)
        while deliveries.run != nil || deliveries.refreshing { await Task.yield() }
        #expect(notices == ["没有到期投递。"] && deliveries.hints.isEmpty && model.selectionMessage == nil)
    }

    @Test func repairedDeliveryPresetRefreshesInbox() async throws {
        try fm.createDirectory(at: app.root, withIntermediateDirectories: false)
        _ = try Workspace(app.root).presets()
        let file = app.root.appendingPathComponent(".facet/presets/records.md")
        let preset = try String(contentsOf: file, encoding: .utf8)
        try Data("损坏的预设".utf8).write(to: file)
        let model = app.today()
        #expect(model.loadPresets() != nil)
        #expect(model.recordsPreset == nil)
        try Data(preset.replacing("agent: claude", with: "agent: codex").utf8).write(to: file)
        #expect(model.loadPresets() == nil)
        #expect(model.recordsPreset?.agent == .codex && model.deliveries.refreshing)
        while model.deliveries.refreshing { await Task.yield() }
    }

    @Test(.timeLimit(.minutes(1))) func independentDeliveriesAndTimer() async throws {
        let records = app.root.appendingPathComponent("records/2026/12")
        try fm.createDirectory(at: records, withIntermediateDirectories: true)
        let model = app.today()
        let deliveries = model.deliveries
        let browser = app.browser()
        model.loadPresets()
        try Data(#"{"slots":{"book":"later","later":"memory"}}"#.utf8).write(to: app.root.appendingPathComponent(".facet/workspace.json"))
        func write(_ slot: String) throws {
            try Data("---\nslot: \(slot)\nprocess_at: 2001-01-01T08:00:00Z\n---\n记录".utf8)
                .write(to: records.appendingPathComponent(slot + ".md"))
        }
        try write("book")
        try write("later")
        func waitForInbox() async {
            while deliveries.refreshing || deliveries.run != nil || model.busy { await Task.yield() }
        }
        // 刷新尚未返回时停止处理，已经排队的定时检查也不能重新启动投递。
        deliveries.tick()
        deliveries.tick()
        deliveries.stop()
        await waitForInbox()
        #expect(deliveries.inbox.reading.isEmpty && deliveries.inbox.pending.count == 2)
        deliveries.tick()
        await waitForInbox()
        #expect(deliveries.inbox.reading.count == 1 && deliveries.inbox.pending.map { $0["slot"] } == ["later"])
        deliveries.tick()
        await waitForInbox()
        #expect(deliveries.hints.isEmpty && deliveries.inbox.pending.count == 1)
        let ask = try #require(model.preset)
        let url = try #require(URL(string: "facet://process"))
        deliveries.process(.later, executable: Fixtures.agent)
        model.send(ask, browser: browser, input: .draft(context: "测试对话"), executable: Fixtures.agent)
        let chat = try #require(model.run)
        #expect(deliveries.handleLink(url) {})
        deliveries.stop()
        #expect(!chat.cancelled && deliveries.run?.cancelled == true)
        await waitForInbox()
        #expect(model.conversation.count == 1 && deliveries.inbox.pending.count == 1)
        #expect(deliveries.hints.first?.contains("已停止") == true)
        model.send(ask, browser: browser, input: .draft(context: "测试对话"), executable: Fixtures.agent)
        deliveries.process(.later, executable: Fixtures.agent)
        let delivery = try #require(deliveries.run)
        model.run?.cancel()
        #expect(!delivery.cancelled)
        for _ in 0..<3 { #expect(deliveries.handleLink(url) {}) }
        await waitForInbox()
        #expect(deliveries.inbox.pending.isEmpty && deliveries.inbox.failed.isEmpty)
        #expect(deliveries.hints.isEmpty)
    }

    @Test func recordBodyAndRetrySave() async throws {
        let path = "records/2026/12/20261201-090000-test.md"
        let file = app.root.appendingPathComponent(path)
        let attachment = file.deletingPathExtension().appendingPathComponent("附件.md")
        try fm.createDirectory(at: attachment.deletingLastPathComponent(), withIntermediateDirectories: true)
        let header = "---\r\ntitle: é\r\nslot: later\r\nprocess_at: 2001-01-01T08:00:00Z\r\nprocessed_at: 2001-01-01T09:00:00Z\r\nerror: 失败\r\n---\r\n"
        let original = Data((header + "正文").utf8)
        try original.write(to: file)
        try original.write(to: attachment)
        let browser = app.browser()
        let model = app.today()
        browser.autosave = false
        browser.openNote(attachment)
        #expect(!browser.editable)
        browser.openNote(file)
        #expect(browser.editable)
        let tab = browser.active
        tab.setMode(.source)
        tab.editor.features.paste(PastePayload(image: (Data([1]), .png, "图片")))
        #expect(!tab.modified && !fm.fileExists(atPath: file.deletingLastPathComponent().appendingPathComponent("attachments").path))
        let view = tab.editor.textView
        view.insertText("补充", replacementRange: NSRange(location: tab.editor.state.doc.length, length: 0))
        browser.save()
        #expect(try Data(contentsOf: file) == Data((header + "正文补充").utf8))
        let range = (view.string as NSString).range(of: "é")
        view.insertText("e\u{301}", replacementRange: range)
        model.deliveries.process(.retry(path), browser: browser)
        #expect(model.deliveries.run == nil && tab.modified && !tab.conflict)
        #expect(browser.message == "记录的属性由 Clewline 和 Facet 维护，只能修改正文。")
        #expect(try Data(contentsOf: file) == Data((header + "正文补充").utf8))
        view.insertText("é", replacementRange: NSRange(location: range.location, length: 2))
        view.insertText("改字", replacementRange: NSRange(location: tab.editor.state.doc.length, length: 0))
        model.deliveries.process(.retry(path), browser: browser)
        while model.deliveries.run != nil || model.deliveries.refreshing { await Task.yield() }
        #expect(!tab.modified && model.deliveries.inbox.reading.count == 1)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.hasSuffix("---\r\n正文补充改字") && !saved.contains("error:"))
    }

    @Test func slotNamesAreOptionalAndDoNotHideQueueErrors() throws {
        let url = app.slots
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var hints = ["已有投递提示"]
        #expect(Deliveries.slotNames(from: url, hints: &hints).isEmpty)
        #expect(hints == ["已有投递提示"])
        let slot = #"{"id":"bookmarks","name":"书签","defaultTime":"tonight"}"#
        try Data("[\(slot)]".utf8).write(to: url)
        #expect(Deliveries.slotNames(from: url, hints: &hints) == ["bookmarks": "书签"])
        #expect(hints == ["已有投递提示"])
        for invalid in ["[", "[]", "[\(slot),\(slot)]", #"[{"id":"later","name":""}]"#] {
            try Data(invalid.utf8).write(to: url)
            var messages = hints
            #expect(Deliveries.slotNames(from: url, hints: &messages).isEmpty)
            #expect(messages.count == 2 && messages.first == hints.first && messages.last?.contains("slots.json") == true)
        }
    }
}
