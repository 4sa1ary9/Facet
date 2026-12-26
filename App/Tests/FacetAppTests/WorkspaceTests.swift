import AppKit
import PDFKit
import FacetCore
import Foundation
import Testing
@testable import FacetApp
@testable import FloKit

@MainActor
struct WorkspaceTests {
    @Test func clewlineLinks() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        try fm.createDirectory(at: root.appendingPathComponent("cv"), withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let note = root.appendingPathComponent("cv/中文 笔记.md")
        try Data("正文".utf8).write(to: note)
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"), slotsURL: base.appendingPathComponent("slots.json"))
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        var shown = 0
        model.openNote = browser.openNote
        var notices = [String]()
        model.notify = { notices.append($0) }
        func send(_ link: String) throws -> Bool {
            model.handleLink(try #require(URL(string: link))) { shown += 1 }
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
        let run = try #require(model.deliveryRun)
        #expect(try send("facet://process"))
        #expect(model.deliveryRun === run && !model.busy && browser.file == note && shown == 1)
        while model.deliveryRun != nil || model.refreshing { await Task.yield() }
        #expect(notices == ["没有到期投递。"] && model.deliveryHints.isEmpty && model.selectionMessage == nil)
    }

    @Test(.timeLimit(.minutes(1))) func independentDeliveriesAndTimer() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let records = root.appendingPathComponent("records/2026/12")
        try fm.createDirectory(at: records, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"), slotsURL: base.appendingPathComponent("slots.json"))
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        model.loadPresets()
        let fake = root.appendingPathComponent("fake-agent")
        let script = #"""
        #!/bin/sh
        cat >/dev/null
        echo '{"type":"result","result":"{\"title\":\"记忆\",\"body\":\"内容\"}"}'
        """#
        try Data(script.utf8).write(to: fake)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try Data(#"{"slots":{"book":"later","later":"memory"}}"#.utf8).write(to: root.appendingPathComponent(".facet/workspace.json"))
        func write(_ slot: String) throws {
            try Data("---\nslot: \(slot)\nprocess_at: 2001-01-01T08:00:00Z\n---\n记录".utf8)
                .write(to: records.appendingPathComponent(slot + ".md"))
        }
        try write("book")
        try write("later")
        func waitForInbox() async {
            while model.refreshing || model.deliveryRun != nil || model.busy { await Task.yield() }
        }
        model.tick()
        await waitForInbox()
        #expect(model.inbox.reading.count == 1 && model.inbox.pending.map { $0["slot"] } == ["later"])
        model.tick()
        await waitForInbox()
        #expect(model.deliveryHints.isEmpty && model.inbox.pending.count == 1)
        let ask = try #require(model.preset)
        let url = try #require(URL(string: "facet://process"))
        model.process(.later, executable: fake)
        model.send(ask, browser: browser, input: .draft(context: ""), executable: fake)
        let chat = try #require(model.run)
        #expect(model.handleLink(url) {})
        model.stopProcessing()
        #expect(!chat.cancelled && model.deliveryRun?.cancelled == true)
        await waitForInbox()
        #expect(model.conversation.count == 1 && model.inbox.pending.count == 1)
        #expect(model.deliveryHints.first?.contains("已停止") == true)
        model.send(ask, browser: browser, input: .draft(context: ""), executable: fake)
        model.process(.later, executable: fake)
        let delivery = try #require(model.deliveryRun)
        model.run?.cancel()
        #expect(!delivery.cancelled)
        for _ in 0..<3 { #expect(model.handleLink(url) {}) }
        await waitForInbox()
        #expect(model.inbox.pending.isEmpty && model.inbox.failed.isEmpty)
        #expect(model.deliveryHints.isEmpty)
    }

    @Test func recordBodyAndRetrySave() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let path = "records/2026/12/20261201-090000-test.md"
        let file = root.appendingPathComponent(path)
        let attachment = file.deletingPathExtension().appendingPathComponent("附件.md")
        try fm.createDirectory(at: attachment.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let header = "---\r\ntitle: é\r\nslot: later\r\nprocess_at: 2001-01-01T08:00:00Z\r\nprocessed_at: 2001-01-01T09:00:00Z\r\nerror: 失败\r\n---\r\n"
        let original = Data((header + "正文").utf8)
        try original.write(to: file)
        try original.write(to: attachment)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"), slotsURL: base.appendingPathComponent("slots.json"))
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
        model.process(.retry(path), browser: browser)
        #expect(model.deliveryRun == nil && tab.modified && !tab.conflict)
        #expect(browser.message == "记录的属性由 Clewline 和 Facet 维护，只能修改正文。")
        #expect(try Data(contentsOf: file) == Data((header + "正文补充").utf8))
        view.insertText("é", replacementRange: NSRange(location: range.location, length: 2))
        view.insertText("改字", replacementRange: NSRange(location: tab.editor.state.doc.length, length: 0))
        model.process(.retry(path), browser: browser)
        while model.deliveryRun != nil || model.refreshing { await Task.yield() }
        #expect(!tab.modified && model.inbox.reading.count == 1)
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.hasSuffix("---\r\n正文补充改字") && !saved.contains("error:"))
    }

    @Test func tableSelectionCopiesRenderedText() throws {
        let editor = WorkspaceDocument().editor
        let source = "| 甲 | 乙 |\n| --- | --- |\n| `code` $x$ | ![示意图](missing.png) |\n| **重点** | [资料](url) |"
        let table = try #require(editor.applier.tables.layout(source: source, theme: editor.theme, available: 500,
                                                             images: editor.applier.images))
        #expect(table.text(in: .init((2, 1, 1), (1, 0, 2))) == "code $x$\t示意图\n重点\t资料")
        #expect(table.text(in: .init((1, 0, 4), (1, 0, 2))) == "od")
    }

    @Test func highlightReviewUsesLoggedContextAndRestoresPauseAndScore() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: root.appendingPathComponent("cv/wiki"), withIntermediateDirectories: true)
        let path = "cv/wiki/笔记.md"
        let file = root.appendingPathComponent(path)
        let source = "| 甲 | 乙 |\n**重点** [论文](url) $x+y$\n答案\n[[目标|别名]] 的内容\n```swift\nlet value = 0"
        try Data(source.utf8).write(to: file)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        let study = try Learning(#require(browser.index))
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: Date.now))
        try study.highlight(path, selection: (source as NSString).range(of: "答案"), ranges: [:], at: yesterday) {
            try Highlight.Anchor(source: source, range: $0, text: "答案", heading: [])
        }
        for text in ["甲", "乙", "重点", "论文", "x+y", "目标", "别名", "内容", "value"] {
            try study.highlight(path, selection: (source as NSString).range(of: text), ranges: [:]) {
                try Highlight.Anchor(source: source, range: $0, text: text, heading: [])
            }
        }
        try fm.removeItem(at: file)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.refreshStudy(browser)
        #expect(model.canStartReview)
        model.startReview(browser)
        let mark = try #require(model.review?.mark)
        #expect(mark.path == nil && mark.context(before: true) == "…重点 论文 $x+y$")
        #expect(mark.context(before: false) == "别名 的内容…")
        let long = String(repeating: "前", count: 120) + "。整句**「甲」**：**重点**后半。\n- 列表\n" + String(repeating: "后", count: 120)
        var clipped = mark
        clipped.anchor = try .init(source: long, range: (long as NSString).range(of: "重点"), text: "重点", heading: [])
        #expect(clipped.context(before: true) == "…整句「甲」：")
        #expect(clipped.context(before: false) == "后半。\n• 列表…")
        #expect(clipped.gap(before: true).isEmpty && clipped.gap(before: false).isEmpty)
        clipped.anchor = try .init(source: long, range: (long as NSString).range(of: "列表"), text: "列表", heading: [])
        #expect(clipped.context(before: true) == "…整句「甲」：重点后半。")
        #expect(clipped.gap(before: true) == "\n" && clipped.gap(before: false) == "\n")
        model.reviewHighlight(nil, browser: browser)
        #expect(model.review?.mark == nil && model.learning?.marks[mark.id]?.paused == true)
        model.undoStudy(browser)
        #expect(model.review?.mark?.id == mark.id && model.review?.position == 0)
        model.gradeReview(.good, browser: browser)
        #expect(model.review?.scores.count == 1 && model.learning?.completed(on: localDay(.now)) == [.highlights(1)])
        model.undoStudy(browser)
        #expect(model.review?.mark?.id == mark.id && model.review?.scores.isEmpty == true)

        // 会话外评分同时用完今日名额并使当前划线失效，名额用完优先。
        let current = try #require(model.learning)
        for item in current.marks.values { try current.rate(item, grade: .good) }
        browser.message = nil
        model.refreshStudy(browser)
        #expect(model.learning?.remainingHighlights == 0)
        #expect(model.review?.position == 1 && model.review?.mark == nil && browser.message == nil)
    }

    @Test func loggedHighlightTagsMatchLibrariesDeclaringThem() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        func write(_ path: String, _ text: String) throws {
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        try write("computer-vision/facet.yaml", "facet: 1\nid: cv-crack\nstudy_area: research\ntag: cv\n")
        try write("computer-vision/wiki/笔记.md", "正文")
        try write("llm/facet.yaml", "facet: 1\ncolor: blue\n")
        try write("llm/wiki/笔记.md", "正文")
        // 依次为库的默认标签、原文件已删除、改过的旧标签，以及没有库声明的旧标签。
        let marks = [("computer-vision/wiki/笔记.md", nil), ("computer-vision/wiki/已删除.md", nil),
                     ("llm/wiki/笔记.md", "cv"), ("computer-vision/wiki/笔记.md", "llm"), ("llm/wiki/笔记.md", "algorithm")]
        let ids = marks.map { _ in UUID() }
        var log = ""
        for (id, mark) in zip(ids, marks) {
            log += #"{"type":"mark.add","at":1797900000000,"id":"\#(id)","path":"\#(mark.0)","offset":0,"quote":"正文","prefix":"","suffix":""}"# + "\n"
            if let tag = mark.1 { log += #"{"type":"mark.edit","at":1797900001000,"id":"\#(id)","tag":"\#(tag)"}"# + "\n" }
        }
        try write(".facet/log/2026-12/旧设备.jsonl", log)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let study = try Learning(#require(browser.index))
        let tags = try ids.map { StudyTag(try #require(study.marks[$0]), browser: browser) }
        #expect(tags.map(\.name) == ["cv", "cv", "cv", "llm", "algorithm"])
        #expect(tags.map(\.color) == [.purple, .purple, .purple, .blue, .secondary])
        #expect(browser.highlightTags(study) == ["algorithm", "cv", "llm"])
    }

    @Test func pdfHighlightRangesAndText() async throws {
        #expect(Highlight.pdfText("  A multi-\nline   example\n中文换\n行") == "A multiline example 中文换行")
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: root.appendingPathComponent("cv/raw"), withIntermediateDirectories: true)
        let path = "cv/raw/原文.pdf"
        let file = root.appendingPathComponent(path)
        let papers = ["cv/notes/分割/甲/note.md", "cv/notes/分割/乙/note.md"]
        for paper in papers {
            let note = root.appendingPathComponent(paper)
            try fm.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# 论文\n![[@cv/raw/原文.pdf]]\n".utf8).write(to: note)
        }
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try #require(CGContext(file as CFURL, mediaBox: &bounds, nil))
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("First sentence. Second sentence." as NSString).draw(at: CGPoint(x: 20, y: 350),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        let data = try Data(contentsOf: file)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.refreshStudy(browser)
        try #require(browser.open(path, paperSource: papers[0]))
        let tab = browser.active
        let pdf = try #require(tab.pdf)
        let page = try #require(pdf.page(at: 1))
        let text = try #require(page.string)
        let range = (text as NSString).range(of: "sentence", options: .backwards)
        let selection = try #require(page.selection(for: range))
        #expect((text as NSString).highlightSpan(NSRange(location: range.location - 3, length: 6)) == (text as NSString).range(of: "Second sentence"))
        let first = try #require(pdf.page(at: 0)?.selection(for: range))
        let both = PDFSelection(document: pdf)
        both.add(first)
        both.add(selection)
        #expect(throws: FacetError.self) { try both.highlightRange(in: pdf) }
        tab.pdfSelection = selection
        browser.togglePDFHighlight(tab)
        let mark = try #require(model.learning?.marks.values.first)
        #expect(mark.page == 2 && mark.anchor.offset == range.location && mark.anchor.quote == "sentence")
        #expect(mark.paper == papers[0])
        #expect(mark.pdfRange(in: pdf) == range && tab.selectedHighlight == mark.id)
        tab.pdfSelection = first
        browser.togglePDFHighlight(tab)
        #expect(model.learning?.marks.count == 2)
        let view = ReadingPDFView()
        view.document = pdf
        view.currentSelection = first
        view.show(pdf, highlightsFrom: tab)
        #expect(view.highlightedSelections?.count == 2 && view.currentSelection?.string == first.string)
        let notice = browser.notice?.id
        browser.formatHighlight(mark, color: .green)
        view.show(pdf, highlightsFrom: tab)
        let recolored = try #require(view.highlightedSelections?.first { $0.pages.first === page })
        #expect(recolored.color == Highlight.Color.green.ink(dark: false, line: false))
        #expect(browser.notice?.id == notice && browser.highlightColor == .green)
        browser.formatHighlight(mark, style: .underline)
        view.show(pdf, highlightsFrom: tab)
        #expect(view.highlightedSelections?.count == 1 && view.currentSelection?.string == first.string)
        #expect(view.underlines[page]?.first?.color == Highlight.Color.green.ink(dark: false, line: true))
        // PDFKit 在后台线程分块绘制页面，覆盖的绘制方法不能限定在主线程。
        let rendered = await withCheckedContinuation { continuation in
            let finish: @convention(block) @Sendable (Bool) -> Void = { continuation.resume(returning: $0) }
            view.performSelector(inBackground: #selector(ReadingPDFView.drawTestTile(_:)), with: finish)
        }
        #expect(rendered)
        let other = try #require(model.learning?.marks.values.first { $0.page == 1 })
        browser.formatHighlight(other, style: .underline)
        view.show(pdf, highlightsFrom: tab)
        #expect(view.underlines.count == 2 && view.highlightedSelections?.isEmpty == true)
        model.undoStudy(browser)
        #expect(tab.highlightRanges == [mark.id: range])
        view.show(pdf, highlightsFrom: tab)
        #expect(view.underlines.count == 1 && view.underlines[page]?.first?.id == mark.id)
        try #require(browser.open(path, paperSource: papers[1]))
        #expect(browser.active !== tab && browser.active.highlightRanges[mark.id] == range)
        browser.openHighlight(mark)
        #expect(browser.active === tab && tab.page == 2 && tab.highlightJump == mark.id)
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func highlightsExpandInlineSyntaxAndFollowSavedEdits() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: root.appendingPathComponent("cv/wiki"), withIntermediateDirectories: true)
        let path = "cv/wiki/笔记.md"
        let file = root.appendingPathComponent(path)
        let source = """
        # 标题

        公式 $x+y$ 与 [论文](paper.md) 和 [[目标|别名]]。

        $$x=y$$

        | 甲 | 乙 |
        | --- | --- |
        | 一 | 二 |

        ```mermaid
        graph TD
        A --> B
        ```

        ![图片](image.png)
        """
        try Data(source.utf8).write(to: file)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.refreshStudy(browser)
        try #require(browser.open(path))
        let tab = browser.active
        let view = tab.editor.textView
        func range(_ word: String) -> NSRange { (tab.editor.text as NSString).range(of: word) }
        for mode in [tab.mode, .source, .preview] {
            tab.setMode(mode)
            #expect(try tab.captureHighlight(range("x+")).quote == "$x+y$")
            #expect(try tab.captureHighlight(range("论")).quote == "[论文](paper.md)")
            #expect(try tab.captureHighlight(range("别")).text == "别名")
            #expect(try tab.captureHighlight(range("\n\n公式 ")).quote == "公式")
            #expect(try tab.captureHighlight(range("[论文](pa")).quote == "[论文](paper.md)")
            #expect(throws: FacetError.self) { try tab.captureHighlight(range("x=y")) }
            #expect(throws: FacetError.self) { try tab.captureHighlight(range("甲")) }
            #expect(throws: FacetError.self) { try tab.captureHighlight(range("graph TD")) }
            #expect(throws: FacetError.self) { try tab.captureHighlight(range("图片")) }
        }
        let selected = range("公式 $x+y$ 与 [论文](paper.md)")
        view.setSelectedRange(selected)
        browser.toggleHighlight(tab, range: selected)
        let mark = try #require(model.learning?.marks.values.first)
        #expect(mark.anchor.text == "公式 $x+y$ 与 论文")
        #expect(mark.anchor.heading == ["标题"])
        #expect(try String(contentsOf: file, encoding: .utf8) == source)
        let action = model.lastStudy?.at
        let notice = browser.notice?.id
        let original = try #require(tab.editor.textHighlights[mark.id])
        browser.formatHighlight(mark, color: .purple)
        let updated = try #require(tab.editor.textHighlights[mark.id])
        #expect(original.range == updated.range && original.light != updated.light && original.dark != updated.dark)
        #expect(updated.dark == Highlight.Color.purple.ink(dark: true, line: false))
        browser.formatHighlight(mark, style: .underline)
        #expect(tab.editor.textHighlights[mark.id]?.underline == true)
        #expect(browser.notice?.id == notice && browser.highlightStyle == .underline)
        tab.setMode(.live)
        view.insertText("🟢", replacementRange: NSRange(location: selected.location, length: 0))
        #expect(tab.highlightRanges[mark.id]?.location == selected.location + 2)
        // 打字时 AppKit 会把改动范围报到段尾。
        let storage = try #require(view.textStorage), caret = selected.location + 3
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: caret, length: 0), with: "新")
        let end = NSMaxRange((storage.string as NSString).lineRange(for: NSRange(location: caret, length: 0)))
        storage.edited(.editedAttributes, range: NSRange(location: caret, length: end - caret), changeInLength: 0)
        storage.endEditing()
        view.didChangeText()
        browser.save()
        #expect(model.learning?.marks[mark.id]?.anchor.quote == "公新式 $x+y$ 与 [论文](paper.md)")
        #expect(model.lastStudy?.at == action)
        let restored = try Learning(#require(browser.index))
        #expect(restored.marks[mark.id]?.anchor.text == "公新式 $x+y$ 与 论文")
        let edited = try #require(tab.highlightRanges[mark.id])
        view.insertText("", replacementRange: edited)
        #expect(tab.highlightRanges[mark.id] == nil)
        _ = tab.editor.handleKey("Mod-z")
        #expect(tab.highlightRanges[mark.id] == edited)
        model.undoStudy(browser)
        #expect(tab.highlightRanges.isEmpty && model.learning?.marks.isEmpty == true)
    }

    @Test func quotedTextAlignsWithWrappedLines() throws {
        let document = WorkspaceDocument()
        let text = "> 正文\n\n> > 嵌套\n\n> - 列表\n> - [ ] 任务\n\n> 1. 编号\n\n> ```\n> 代码\n> ```\n\n> [!note] 标题\n> 内容"
        document.editor.load(text)
        let storage = try #require(document.editor.textView.textStorage)
        let source = text as NSString
        for mode in [document.mode, .preview] {
            document.setMode(mode)
            for word in ["正文", "嵌套", "列表", "任务", "编号", "代码", "标题", "内容"] {
                let index = source.range(of: word).location
                let start = source.lineRange(for: NSRange(location: index, length: 0)).location
                let style = try #require(storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
                let prefix = NSMutableAttributedString(attributedString: storage.attributedSubstring(
                    from: NSRange(location: start, length: index - start)))
                prefix.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: prefix.length))
                #expect(style.firstLineHeadIndent >= 0)
                #expect(abs(style.firstLineHeadIndent + prefix.size().width - style.headIndent) < 0.1, "\(mode) · \(word)")
            }
        }
        #expect(document.editor.text == text)
    }

    /// 把视图画成位图，返回查询某一行实际画出的左右边界的函数。
    private func inkReader(of view: NSView) throws -> (CGRect) -> (CGFloat, CGFloat)? {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let pixels = try #require(bitmap.bitmapData)
        let alpha = bitmap.bitmapFormat.contains(.alphaFirst) ? 0 : 3
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        return { rect in
            let rows = Int(rect.minY * scale)..<min(bitmap.pixelsHigh, Int(rect.maxY * scale))
            func drawn(_ x: Int) -> Bool { rows.contains { pixels[$0 * bitmap.bytesPerRow + x * 4 + alpha] > 80 } }
            let columns = 0..<bitmap.pixelsWide
            guard let first = columns.first(where: drawn), let last = columns.last(where: drawn) else { return nil }
            return (CGFloat(first) / scale, CGFloat(last) / scale)
        }
    }

    @Test func inlineMathWrapsWholeInsideTheColumn() async throws {
        let document = WorkspaceDocument()
        let editor = document.editor
        let view = editor.textView
        let sum = (1...40).map { "x_{\($0)}" }.joined(separator: "+")
        let formulas = [#"$T \in \{1, 2, 5, 10\}$"#, "$O(T)$", "$\\underbrace{\(sum)}$"]
        let text = "- Hinton 的语音实验取较低的权重，在 \(formulas[0]) 中实测最好，误差降到约 \(formulas[1])，沿用的是同一思路。\n\n> 前文 \(formulas[2]) 后文"
        let ranges = formulas.map { (text as NSString).range(of: $0) }
        editor.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        editor.load(text)
        let storage = try #require(view.textStorage)
        let layout = try #require(view.textLayoutManager)
        let content = try #require(layout.textContentManager)
        var wrapped = Set<Int>()
        for size in [16, 21] {
            var style = ReadingStyle()
            style.size = size
            style.apply(to: editor, theme: .oneLight)
            func rendered() -> Bool { ranges.allSatisfy { storage.attribute(.kern, at: $0.location, effectiveRange: nil) != nil } }
            for _ in 0..<200 where !rendered() { try await Task.sleep(for: .milliseconds(50)) }
            try #require(rendered())
            for live in [true, false] {
                document.setMode(live ? .live : .preview)
                for width in [444.0, 492, 564, 756, 900] {
                    try await Task.sleep(for: .milliseconds(10))  // 其他测试也在主线程上计时，不能一直占着。
                    editor.scrollView.frame.size.width = width
                    editor.layoutColumn()
                    editor.ensureFullLayout()
                    let ink = try inkReader(of: view)
                    let origin = view.textContainerOrigin
                    let right = origin.x + (view.textContainer?.size.width ?? 0)
                    layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
                        let start = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
                        let quoted = start > 0
                        for (index, line) in fragment.textLineFragments.enumerated() {
                            let range = NSRange(location: start + line.characterRange.location, length: line.characterRange.length)
                            let label = "\(size) · \(document.mode) · \(width) · \(index)"
                            for (n, formula) in ranges.enumerated() {
                                let shared = NSIntersectionRange(formula, range).length
                                #expect(shared == 0 || shared == formula.length, "公式被拆开：\(label)")
                                if index > 0, formula.location == range.location { wrapped.insert(n) }
                            }
                            let box = line.typographicBounds.offsetBy(dx: fragment.layoutFragmentFrame.minX + origin.x,
                                                                     dy: fragment.layoutFragmentFrame.minY + origin.y)
                            guard let (left, end) = ink(box) else { continue }
                            #expect(end <= right, "超出正文列：\(label)")
                            if ranges[2].location == range.location { #expect(right - end < CGFloat(size) * 2, "超宽公式没画全：\(label)") }
                            if index > 0, !quoted { #expect(abs(left - box.minX) < CGFloat(size) / 2, "缩进不对：\(label)") }
                        }
                        return true
                    }
                }
            }
        }
        #expect(wrapped == [0, 1, 2])

        // 光标进入公式时显示源码，离开后恢复，文本和选区不变。
        document.setMode(.live)
        let caret = NSRange(location: ranges[0].location + 3, length: 4)
        view.setSelectedRange(caret)
        #expect(view.selectedRange() == caret)
        #expect(storage.attribute(.kern, at: ranges[0].location, effectiveRange: nil) == nil)
        view.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(storage.attribute(.kern, at: ranges[0].location, effectiveRange: nil) != nil)
        #expect(editor.text == text)
    }

    @Test func displayMathFollowsTheColumn() async throws {
        let document = WorkspaceDocument()
        let editor = document.editor
        let view = editor.textView
        let sum = (1...40).map { "x_{\($0)}" }.joined(separator: "+")
        let formulas = ["$$a+b$$", #"$$E=mc^2 \tag{7}$$"#, "$$\n\(sum) \\tag{12}\n$$", "$$\(sum)=y$$"]
        let text = "正文\n\n" + formulas[0] + "\n\n" + formulas[1] + "\n\n" + formulas[2] + "\n\n> " + formulas[3] + "\n\n正文"
        let starts = formulas.map { (text as NSString).range(of: $0).location }
        editor.scrollView.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        editor.load(text)
        let storage = try #require(view.textStorage)
        let layout = try #require(view.textLayoutManager)
        let content = try #require(layout.textContentManager)
        for size in [16, 21] {
            var style = ReadingStyle()
            style.size = size
            style.width = 860
            style.apply(to: editor, theme: .oneLight)
            func rendered() -> Bool { starts.allSatisfy { storage.attribute(NSAttributedString.Key("flo.widget"), at: $0, effectiveRange: nil) != nil } }
            for _ in 0..<200 where !rendered() { try await Task.sleep(for: .milliseconds(50)) }
            try #require(rendered())
            for live in [true, false] {
                document.setMode(live ? .live : .preview)
                var halves = Set<Int>()
                for width in [444.0, 564, 756, 1000] {
                    try await Task.sleep(for: .milliseconds(10))
                    editor.scrollView.frame.size.width = width
                    editor.layoutColumn()
                    editor.ensureFullLayout()
                    let ink = try inkReader(of: view)
                    let origin = view.textContainerOrigin
                    let right = origin.x + (view.textContainer?.size.width ?? 0)
                    let left = view.bounds.width - right  // 正文列在视图里居中
                    let bounds = try starts.map { start in
                        let location = try #require(content.location(content.documentRange.location, offsetBy: start))
                        let fragment = try #require(layout.textLayoutFragment(for: location))
                        return try #require(ink(fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)))
                    }
                    let label = "\(size) · \(document.mode) · \(width)"
                    let edge = CGFloat(size) / 4
                    #expect(abs(bounds[0].0 + bounds[0].1 - left - right) < edge, "没有居中：\(label)")
                    halves.insert(Int((view.bounds.midX - bounds[1].0).rounded()))
                    #expect(abs(bounds[1].1 - right) < edge, "编号没有靠右：\(label)")
                    #expect(abs(bounds[2].0 - left) < edge && abs(bounds[2].1 - right) < edge, "超宽公式没有铺满正文列：\(label)")
                    #expect(abs(bounds[3].1 - right) < edge, "引用里的公式没有收在正文列内：\(label)")
                }
                #expect(halves.max()! - halves.min()! <= 1, "带编号的公式没有居中：\(size) · \(document.mode)")
            }
        }
        #expect(editor.text == text)
    }

    @Test func codeFencesShowOnlyTheLanguage() throws {
        let editor = WorkspaceDocument().editor
        let text = "正文\n\n``` python title=\"a.py\"\nx = 1\n```\n\n```\ny = 2\n```\n\n```sql\nselect 1"
        editor.load(text)
        let storage = try #require(editor.textView.textStorage)
        func visible(line: Int) -> String {
            let line = editor.state.doc.line(line)
            return (line.from..<line.to).filter {
                (storage.attribute(.font, at: $0, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 > 0.5
            }.map { (text as NSString).substring(with: NSRange(location: $0, length: 1)) }.joined()
        }
        func height(line: Int) -> CGFloat {
            let style = storage.attribute(.paragraphStyle, at: editor.state.doc.line(line).from, effectiveRange: nil)
            return (style as? NSParagraphStyle)?.maximumLineHeight ?? 0
        }
        for live in [true, false] {
            editor.setMode(live ? .live : .preview)
            #expect(visible(line: 3) == "python" && height(line: 3) == height(line: 4))
            for line in [5, 7, 9] { #expect(visible(line: line).isEmpty && height(line: line) == 8) }
            // 没写完的代码块，末行仍是代码。
            #expect(visible(line: 11) == "sql" && height(line: 12) == height(line: 4))
        }
        // 编辑代码块时显示完整标记。
        editor.setMode(.live)
        editor.textView.setSelectedRange(NSRange(location: editor.state.doc.line(8).from, length: 0))
        #expect(visible(line: 7) == "```" && visible(line: 9) == "```" && height(line: 9) == height(line: 8))
        #expect(visible(line: 3) == "python")
        editor.setMode(.source)
        #expect(visible(line: 5) == "```" && editor.text == text)
    }

    @Test func switchingFontsRestylesMarkdownWithoutEditingIt() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "songti")
        var style = ReadingStyle.saved(from: defaults)
        #expect(style.family == "Songti SC")

        let editor = WorkspaceDocument().editor
        let text = "Body\n\n`code`\n\n```\nblock\n```"
        editor.load(text)
        let storage = try #require(editor.textView.textStorage)
        func family(_ word: String) -> String? {
            let index = (text as NSString).range(of: word).location
            return (storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.familyName
        }
        style.family = "Georgia"
        style.codeFamily = "Menlo"
        style.apply(to: editor, theme: .oneLight)
        #expect(family("Body") == "Georgia")
        #expect(family("code") == "Menlo")
        #expect(family("block") == "Menlo")
        style.codeFamily = "Monaco"
        style.apply(to: editor, theme: .oneLight)
        #expect(family("code") == "Monaco")
        #expect(family("Body") == "Georgia")
        #expect(editor.text == text)
        ReadingStyle().save(to: defaults)
        #expect(ReadingStyle.saved(from: defaults) == ReadingStyle())
    }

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
        let scope = Workspace.WatchScope(root: workspace.root, libraries: workspace.libraries)
        #expect(scope.includesRecords(workspace.root.path + "/records/2026/12/记录.md"))
        #expect(!scope.includesRecords(workspace.root.path + "/records-old/记录.md"))
        let events = AsyncStream<Bool>.makeStream()
        let studyEvents = AsyncStream<Bool>.makeStream()
        let watcher = WorkspaceWatcher(root: workspace.root, studyChanged: {
            studyEvents.continuation.yield(true)
        }) { events.continuation.yield($0) }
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
        var study = studyEvents.stream.makeAsyncIterator()
        try Data("[]".utf8).write(to: root.appendingPathComponent(".facet/focus.json"))
        #expect(await study.next() == true)
    }

    @Test func focusedReviewKeepsItsQueueAndRestoresRevealedScoreOnUndo() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: root.appendingPathComponent("a/wiki"), withIntermediateDirectories: true)
        let paths = ["a/wiki/甲.md", "a/wiki/乙.md", "a/wiki/丙.md", "a/wiki/丁.md"]
        for path in paths {
            try Data("# \(path)\n\n答案".utf8).write(to: root.appendingPathComponent(path))
        }
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let index = try #require(browser.index)
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        func press(_ key: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: code))
            #expect(model.handleReviewKey(event, flags: flags, browser: browser))
        }
        model.refreshStudy(browser)
        #expect(!model.canStartReview)
        // 取整秒。带小数的时间经 JSON 往返后可能略晚于原值，同一时刻重放会漏掉刚写入的事件。
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: .now))!
        for path in paths {
            let id = "a:" + path.dropFirst(2)
            try Learning(index, at: yesterday).addToToday(id, at: yesterday)
            try Learning(index, at: yesterday).finishDocument(path, status: .assigned(pointID: id), at: yesterday)
        }
        try Learning(index, preview: false).ignore("a:wiki/丁.md")
        model.refreshStudy(browser)
        #expect(model.canStartReview && model.learning?.reviews.isEmpty == true)
        #expect(model.learning?.candidates.count == 4)
        browser.open(paths[0])
        model.startReview(browser)
        #expect(browser.file == nil && model.review?.queue.count == 3)
        #expect(model.learning?.candidates.map(\.id) == ["a:wiki/丁.md"])
        try press("z", flags: .command)
        #expect(model.review == nil && model.learning?.reviews.isEmpty == true)
        model.startReview(browser)
        let first = try #require(model.review?.current)
        let added = try #require(model.lastStudy?.at)
        try press("3")
        #expect(model.lastStudy?.at == added && model.review?.position == 0)
        try press(" ", code: 49)
        try press(" ", code: 49)
        #expect(model.lastStudy?.at == added)
        #expect(model.review?.answer?.text == "答案")
        try press("o")
        #expect(browser.path == first.path)
        browser.selectTab(number: 1)
        #expect(browser.file == nil && model.review?.answer?.text == "答案")
        try press("1")
        #expect(model.review?.scores.first?.grade == .again && model.review?.answer == nil)
        #expect(model.learning?.reviews.count == 2 && model.review?.queue.count == 3)
        let undo = try #require(browser.notice?.action)
        undo.perform()
        #expect(model.review?.current?.id == first.id && model.review?.answer != nil)
        #expect(model.review?.scores.isEmpty == true && model.learning?.reviews.count == 3)
        try press("4")
        try press("", code: 53)
        #expect(model.review == nil)
        model.startReview(browser)
        #expect(model.review?.queue.count == 2 && model.review?.addedAt == nil)
        #expect(model.learning?.completed(on: localDay(.now)) == [.point(first.id)])
        let second = try #require(model.review?.current)
        model.revealReview(browser)
        try model.learning?.returnToCandidates(StudyTask(point: second))
        model.gradeReview(.hard, browser: browser)
        #expect(model.review?.position == 1 && model.review?.answer == nil)
        #expect(model.review?.scores.isEmpty == true && browser.message?.contains("跳过") == true)
        let last = try #require(model.review?.current)
        model.revealReview(browser)
        model.gradeReview(.good, browser: browser)
        #expect(model.review?.current == nil && model.review?.scores.count == 1)
        try press("z", flags: [.command, .option])
        #expect(model.review?.current?.id == last.id && model.review?.answer != nil)
        try fm.removeItem(at: root.appendingPathComponent(last.path))
        model.gradeReview(.easy, browser: browser)
        #expect(model.review?.current == nil && model.review?.scores.isEmpty == true)
        #expect(model.learning?.completed(on: localDay(.now)) == [.point(first.id)])
        #expect(model.canContinueReview)
        try press("\r", code: 36)
        #expect(model.review?.queue.map(\.id) == [second.id])
        model.checkReview(browser, now: .now + 86400)
        #expect(model.review == nil && browser.message?.contains("日期已更新") == true)
        #expect([0, 1, 4, 30, 62].map(ReviewSessionView.interval) == ["明天", "明天", "4 天", "1 个月", "2 个月"])
    }

    @Test func reviewStartsAtTheTopWhileReadingResumes() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: root.appendingPathComponent("a/wiki"), withIntermediateDirectories: true)
        let learned = "a/wiki/学过.md", fresh = "a/wiki/没学过.md"
        for path in [learned, fresh] {
            try Data(("# 标题\n" + String(repeating: "正文\n", count: 90)).utf8).write(to: root.appendingPathComponent(path))
        }
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let index = try #require(browser.index)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: .now))!
        try Learning(index, at: yesterday).addToToday("a:wiki/学过.md", at: yesterday)
        try Learning(index, at: yesterday).finishDocument(learned, status: .assigned(pointID: "a:wiki/学过.md"), at: yesterday)
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.refreshStudy(browser)
        for (path, returns) in [(learned, true), (fresh, false)] {
            let id = "a:" + path.dropFirst(2)
            #expect(model.learning?.isReview(id) == returns)
            browser.resume(path, taskID: id)
            let tab = browser.active
            tab.editor.scrollView.frame = CGRect(x: 0, y: 0, width: 540, height: 300)
            tab.editor.layoutColumn()
            tab.editor.revealLine(42)
            let line = tab.editor.readingLine
            #expect(line > 0)
            browser.showDashboard(browser.library)
            browser.resume(path, taskID: id)
            #expect(browser.active === tab && tab.editor.readingLine == (returns ? 0 : line))
            // 直接指定位置时，不提示已恢复上次阅读位置。
            tab.resumedReading = true
            browser.resume(path, line: 20, taskID: id)
            #expect(tab.editor.readingLine > 0 && !tab.resumedReading)
        }
    }

    @Test func circleCompletionOnlyRecordsTheCurrentPageOrQuestion() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: root.appendingPathComponent("a/wiki"), withIntermediateDirectories: true)
        try Data("# 甲".utf8).write(to: root.appendingPathComponent("a/wiki/甲.md"))
        try Data("# 乙\n\n还有一道题 ^q-test".utf8).write(to: root.appendingPathComponent("a/wiki/乙.md"))
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        let path = "a/wiki/甲.md"
        try model.updateStudy(browser.index) { try $0.offerReading(path) }
        try model.updateStudy(browser.index) { try $0.generate(["a:wiki/甲.md"]) }
        let task = try #require(model.learning?.today.first)
        let folder = root.appendingPathComponent(".facet/log/" + localDay(.now).prefix(7))
        let file = try #require(fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        func events() throws -> [NSDictionary] {
            try Data(contentsOf: file).split(separator: 10).map { line in
                var fields = try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
                fields["at"] = nil
                return fields as NSDictionary
            }
        }
        let before = try events().count
        model.complete(task, browser: browser)
        let direct = try Array(events().dropFirst(before))
        #expect(model.materials == nil && direct.count == 2)
        #expect(model.learning?.completed(on: localDay(.now)) == [.point(task.id)])
        model.undoStudy(browser)
        #expect(model.learning?.today.map(\.id) == [task.id])
        let offset = try events().count
        model.presentMaterial(path, browser: browser, finish: true, pointID: task.id)
        let request = try #require(model.materials)
        try model.updateStudy(browser.index) { try $0.confirm(request, chosen: request.preselected) }
        #expect(try Array(events().dropFirst(offset)) == direct)
        model.materials = nil
        try model.updateStudy(browser.index) { try $0.addToToday("a:wiki/乙.md") }
        let other = try #require(model.learning?.today.first)
        let saved = try events()
        model.complete(other, browser: browser)
        #expect(model.materials == nil && model.learning?.today.isEmpty == true)
        #expect(try events().count == saved.count + 1)
        #expect(try events().last?["id"] as? String == other.id)
        let question = other.id + "#^q-test"
        try model.updateStudy(browser.index) { try $0.addToToday(question) }
        let item = try #require(model.learning?.today.first)
        browser.resume(path, taskID: question)
        #expect(browser.active.taskID == question)
        browser.toggleSplit()
        model.complete(item, browser: browser, fromDocument: true)
        #expect(browser.file == nil && browser.companion?.path == path)
        #expect(model.materials == nil && model.learning?.today.isEmpty == true)
        #expect(try events().last?["id"] as? String == question)
        let undo = try #require(browser.notice?.action)
        undo.perform()
        #expect(model.learning?.today.map(\.id) == [question])
        browser.focus(try #require(browser.companion))
        model.complete(other, browser: browser, fromDocument: true)
        #expect(browser.path == path && browser.message?.contains("待办已变化") == true)
    }

    @Test func studyWritesRequireFreshStateAndReflectSavedEventsAfterSnapshotFailure() async throws {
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
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        #expect(throws: FacetError.self) {
            try model.updateStudy(nil) { _ in Issue.record("索引未就绪时不应写入") }
        }
        try model.updateStudy(index) { try $0.offerReading(path, next: true) }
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
            try model.updateStudy(index, name: "加入今日待办") { study in
                try study.changeReading(item, to: .today)
            }
        }
        #expect(model.learning?.reading.map(\.path) == [path])
        #expect(try ReadingPlan(index).items.map(\.action) == [.today])
        #expect(model.lastStudy?.name == "加入今日待办")
        let plans = root.appendingPathComponent(".facet/plans")
        try fm.removeItem(at: plans)
        try fm.createDirectory(at: plans, withIntermediateDirectories: true)
        let day = localDay(.now)
        let handwritten = plans.appendingPathComponent(day + ".md")
        try Data("手写计划".utf8).write(to: handwritten)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.undoStudy(browser)
        #expect(model.lastStudy == nil)
        #expect(try ReadingPlan(index).items.map(\.action) == [.next])
        let files = try fm.contentsOfDirectory(at: plans, includingPropertiesForKeys: nil)
        let snapshot = try #require(files.first { $0.pathExtension != "md" }).appendingPathComponent(day + ".md")
        #expect(try !String(contentsOf: snapshot, encoding: .utf8).contains(path))

        model.change(item, to: .today, browser: browser)
        #expect(try String(contentsOf: snapshot, encoding: .utf8).contains("- [ ] [[\(path)]]"))
        model.updateStudy(browser, "完成阅读") { try $0.finishDocument(path, status: .assigned(pointID: nil)) }
        #expect(try String(contentsOf: snapshot, encoding: .utf8).contains("- [x] [[\(path)]]"))
        let undo = try #require(browser.notice?.action)
        #expect(undo.title == "撤销")
        model.updateStudy(browser, "重复完成") { try $0.finishDocument(path, status: .assigned(pointID: nil)) }
        #expect(browser.notice?.action == nil && browser.message?.contains("请重新确认") == true)
        browser.message = nil
        model.refreshStudy(browser)
        #expect(model.lastStudy?.name == "完成阅读")
        undo.perform()
        #expect(model.lastStudy == nil && model.learning?.reading.map(\.path) == [path])
        #expect(try String(contentsOf: snapshot, encoding: .utf8).contains("- [ ] [[\(path)]]"))
        #expect(try String(contentsOf: handwritten, encoding: .utf8) == "手写计划")
        #expect(try ReadingPlan(index).items.map(\.action) == [.today])
        #expect(TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json")).lastStudy == nil)
    }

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
        let fm = FileManager.default
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = fm.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("FacetCoreTests/Fixtures")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtures, to: root)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.loadPresets()
        model.agents.preferences = AgentPreferences(agent: .claude)
        model.draft = "检查回复排版"
        model.send(try #require(model.preset), browser: browser, input: .draft(context: ""),
                   executable: root.appendingPathComponent("fake-agent"))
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
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: base)
        }
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("FacetCoreTests/Fixtures")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtures, to: root)
        let fake = root.appendingPathComponent("fake-agent")
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.loadPresets()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.refreshStudy(browser)
        let workspace = try Workspace(root)
        let fm = FileManager.default
        let hold = root.appendingPathComponent("hold-research")
        try Data().write(to: hold)
        model.selectPreset("track")
        model.draft = "学习模型"
        let role = try #require(model.preset)
        model.send(role, browser: browser, input: .draft(context: ""), executable: fake)
        let id = try #require(try workspace.tracks().first?.id)
        #expect(model.draft.isEmpty && !model.busy)
        while model.research != nil && !fm.fileExists(atPath: root.appendingPathComponent("research-input").path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.research?.id == id)
        #expect(model.editTrack(id, title: "自己的名称", goal: "新的目标", browser: browser))
        #expect(model.createTrack("另一个目标", browser: browser, executable: fake))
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

        defaults.set(false, forKey: DefaultsKey.dailyRecommendation)
        let gate = root.appendingPathComponent("hold-selection")
        try Data().write(to: gate)
        model.recommendIfNeeded(browser, executable: fake)
        #expect(model.recommending && !model.recommendAfterResearch)
        while model.busy && !fm.fileExists(atPath: root.appendingPathComponent("selection-input").path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.busy)
        model.endTrack(id, browser: browser)
        try fm.removeItem(at: gate)
        while model.busy { await Task.yield() }
        #expect(model.learning?.candidates.isEmpty == true && model.learning?.recommendedToday == false)
        model.recommendIfNeeded(browser, executable: fake)
        #expect(!model.busy)
        model.restoreTrack(id, browser: browser)
        #expect(model.editTrack(id, title: "保留", goal: "无效回复", browser: browser))
        model.startResearch(id, browser: browser, executable: fake)
        while model.research != nil || !model.researchQueue.isEmpty { await Task.yield() }
        #expect(model.researchErrors[id] != nil && !model.recommendAfterResearch)
        #expect(try workspace.tracks().first?.topics.first?.title == "推理")
        #expect(model.createTrack("无效回复", browser: browser, executable: fake))
        while model.research != nil || !model.researchQueue.isEmpty { await Task.yield() }
        let failed = try #require(try workspace.tracks().last)
        #expect(failed.goal == "无效回复" && failed.researched == nil && model.researchErrors[failed.id] != nil)
        #expect(!model.recommendAfterResearch)
    }

    @Test func independentActionsDoNotConsumeChatOrPendingSelection() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let root = base.appendingPathComponent("Knowledge")
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: base)
        }
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("FacetCoreTests/Fixtures")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixtures, to: root)
        let fake = root.appendingPathComponent("fake-agent")
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.loadPresets()
        let file = root.appendingPathComponent(".facet/presets/find.md")
        let preset = try String(contentsOf: file, encoding: .utf8).replacing("找文档", with: "测试对话")
            .replacing("quick: false", with: "quick: true")
        try preset.write(to: file, atomically: true, encoding: .utf8)
        model.loadPresets()
        let ask = try #require(model.preset)
        let reading = try #require(model.presets.first { $0.output == .picks })
        model.draft = "测试对话"
        model.send(ask, browser: browser, input: .draft(context: ""), executable: fake)
        model.draft = "下一条"
        while model.busy { await Task.yield() }
        #expect(model.conversation.count == 1 && model.session == "fixture")
        model.send(reading, browser: browser, input: .topic("专题", tomorrow: false), executable: fake)
        while model.busy { await Task.yield() }
        #expect(model.candidateNotice?.contains("索引") == true)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        model.refreshStudy(browser)
        defaults.set(false, forKey: DefaultsKey.dailyRecommendation)
        model.recommendIfNeeded(browser, executable: fake)
        #expect(!model.busy)
        defaults.removeObject(forKey: DefaultsKey.dailyRecommendation)
        model.recommendIfNeeded(browser, executable: fake)
        #expect(model.recommending)
        model.run?.cancel()
        while model.busy { await Task.yield() }
        #expect(model.candidateNotice?.contains("取消") == true)
        let reopened = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        reopened.loadPresets()
        reopened.refreshStudy(browser)
        reopened.recommendIfNeeded(browser, executable: fake)
        #expect(!reopened.busy)
        model.send(reading, browser: browser, input: .topic("模型", tomorrow: false), executable: fake)
        while model.busy { await Task.yield() }
        #expect(model.candidateNotice == "已跳过 1 项重复、无效或超量的推荐。")
        #expect(model.learning?.recommendedToday == true)
        #expect(model.learning?.candidates.contains { $0.path == "llm/wiki/模型 A.md" } == true)
        let shortcut = try #require(model.presets.first { $0.quick && $0.output == .text })
        model.send(shortcut, browser: browser, executable: fake)
        while model.busy { await Task.yield() }
        #expect(model.quickReply?.prompt == shortcut.name)
        let calls = try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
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
        model.send(study, browser: browser, executable: fake)
        while model.busy { await Task.yield() }
        #expect(model.quickReply == nil && !model.hasChatProposal)
        model.send(shortcut, browser: browser, executable: fake)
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
        model.send(study, browser: browser, input: .draft(context: ""), executable: fake)
        while model.busy { await Task.yield() }
        #expect(model.hasChatProposal)
        model.newChat()
        #expect(model.pending == nil)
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
        let model = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        model.loadPresets()
        let file = root.appendingPathComponent(".facet/presets/ask.md")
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
        let reopened = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        #expect(reopened.agents.choice(model.preset).model == "custom")

        var draft = model.agents.preferences
        draft.agent = .codex
        #expect(model.agents.choice(model.preset, using: draft).model == "other")
        draft.models["codex"] = nil
        #expect(model.agents.choice(model.preset, using: draft).model.isEmpty)
        #expect(model.agents.choice(model.preset).model == "custom")
    }
}

extension WorkspaceTests {
    @Test func finderImageKeepsItsFormatAndOneWorkingLink() async throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let folder = root.appendingPathComponent("books/wiki")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let pasteboard = NSPasteboard.withUniqueName()
        defer {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let note = folder.appendingPathComponent("笔记.md")
        let source = base.appendingPathComponent("图[二]%%\n示例.gif")
        let bytes = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="))
        try bytes.write(to: source)
        try Data().write(to: note)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.openNote(note)
        #expect(pasteboard.writeObjects([source as NSURL]))
        browser.editor.features.paste(pasteboard, plain: false)
        browser.save()
        let attachments = folder.appendingPathComponent("attachments")
        let filename = try #require(fm.contentsOfDirectory(atPath: attachments.path).first)
        let target = attachments.appendingPathComponent(filename)
        #expect(target.pathExtension == "gif")
        #expect(try Data(contentsOf: target) == bytes)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let index = try #require(browser.index)
        let links = try index.links("books/wiki/笔记.md").outgoing
        #expect(links.count == 1 && links.first?.embed == true)
        #expect(links.first?.path == "books/wiki/attachments/" + target.lastPathComponent)
        let images = browser.editor.applier.images
        let link = EditorController.LinkClick.href("attachments/" + filename)
        #expect(images.resolve(link)?.url == target)
        #expect(images.resolve(.wiki(filename))?.url == target)

        browser.active.setMode(.source)
        let replacement = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        try #require(replacement.representation(using: .gif, properties: [:])).write(to: target)
        browser.editor.reloadImages()
        browser.active.setMode(.preview)
        #expect(images.resolve(link)?.pixelSize == CGSize(width: 3, height: 2))
    }

    @Test func imagePasteChecksTheCurrentWorkspaceBeforeInserting() throws {
        let fm = FileManager.default
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let folder = root.appendingPathComponent("books/wiki")
        let outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let note = folder.appendingPathComponent("笔记.md")
        let attachments = folder.appendingPathComponent("attachments")
        try Data().write(to: note)
        let browser = BrowserModel(root: root, defaults: defaults)
        browser.autosave = false
        browser.openNote(note)
        browser.active.setMode(.source)
        let bytes = Data([1, 2, 3])
        let image = PastePayload(image: (bytes, .jpeg, "截图"))
        try fm.createSymbolicLink(at: attachments, withDestinationURL: outside)
        browser.editor.features.paste(image)
        #expect(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(browser.editor.text.isEmpty && browser.message != nil)
        try fm.removeItem(at: attachments)

        browser.editor.features.paste(image)
        let names = try fm.contentsOfDirectory(atPath: attachments.path)
        let file = try #require(names.first)
        #expect(names.count == 1 && file.wholeMatch(of: #/\d{8}-\d{6}-[a-f0-9]{4}\.jpg/#) != nil)
        #expect(try Data(contentsOf: attachments.appendingPathComponent(file)) == bytes)
        let inserted = "![截图](attachments/\(file))\n"
        #expect(browser.editor.text == inserted && browser.active.modified)

        try Data("facet: 1\nid: renamed\n".utf8).write(to: root.appendingPathComponent("books/facet.yaml"))
        browser.editor.features.paste(image)
        #expect(try fm.contentsOfDirectory(atPath: attachments.path) == names)
        #expect(browser.editor.text == inserted)
    }

    @Test func editorPreferencesRespectOpenDocumentsAndEmptyNotes() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("books/wiki", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let note = folder.appendingPathComponent("资料.md")
        let blank = folder.appendingPathComponent("新笔记.md")
        try Data("# 资料".utf8).write(to: note)
        try Data().write(to: blank)
        defaults.set("preview", forKey: DefaultsKey.noteMode)
        let browser = BrowserModel(root: root, defaults: defaults)
        browser.openNote(note)
        #expect(!browser.editor.textView.isEditable && browser.editable)
        #expect(browser.newNoteFolder?.path == folder.path)
        browser.newNotesAtRoot = true
        #expect(browser.newNoteFolder?.path == folder.deletingLastPathComponent().path)
        browser.openNote(blank)
        #expect(browser.editor.textView.isEditable)
        defaults.set("source", forKey: DefaultsKey.noteMode)
        browser.openNote(note)
        #expect(!browser.editor.textView.isEditable)
        let reopened = BrowserModel(root: root, defaults: defaults)
        reopened.openNote(note)
        #expect(reopened.editor.textView.isEditable && reopened.active.mode == .source)
        // 在文档中选过的模式成为之后打开的默认模式，已打开的文档不变。
        let first = reopened.active
        reopened.openNote(blank)
        reopened.chooseMode(.preview)
        #expect(first.mode == .source && defaults.string(forKey: DefaultsKey.noteMode) == "preview")
        let next = BrowserModel(root: root, defaults: defaults)
        next.openNote(note)
        #expect(next.active.mode == .preview)
        #expect(reopened.newNotesAtRoot)
    }

    @Test func restoreTabOrderAndSplitAcrossMissingFiles() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let wiki = root.appendingPathComponent("a/wiki")
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let files = ["甲", "乙", "丙", "丁"].map { wiki.appendingPathComponent($0 + ".md") }
        for file in files { try Data("标题\n正文".utf8).write(to: file) }
        func browser() -> BrowserModel {
            BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        }
        defaults.set(true, forKey: DefaultsKey.resumeOnLaunch)
        let first = browser()
        first.refresh()
        while first.refreshing { await Task.yield() }
        for file in files { first.openNote(file) }
        first.move(first.activeTab, to: first.tabs[2])
        first.selectTab(number: 9)
        first.toggleSplit()
        #expect(first.left.file == files[1] && first.right?.file == files[2] && first.activeOnRight)
        first.stop()
        browser().stop()
        try fm.removeItem(at: files[0])
        let second = browser()
        second.refresh()
        while second.refreshing { await Task.yield() }
        #expect(second.tabs.map { $0.current.file } == [nil, files[3], files[1], files[2]])
        #expect(second.left.file == files[1] && second.right?.file == files[2] && second.activeOnRight)
        #expect(second.file == files[2] && !second.canGoBack)
        second.cycleTab(backwards: false)
        #expect(second.file == nil && second.left.file == files[1])
        second.cycleTab(backwards: true)
        second.focus(second.left)
        second.stop()
        try fm.removeItem(at: files[2])
        let third = browser()
        third.refresh()
        while third.refreshing { await Task.yield() }
        #expect(third.file == files[1] && third.companion == nil && !third.activeOnRight)
        third.selectTab(number: 1)
        third.stop()
        let dashboard = browser()
        dashboard.refresh()
        while dashboard.refreshing { await Task.yield() }
        #expect(dashboard.file == nil && dashboard.tabs.count == 3)
        defaults.set(false, forKey: DefaultsKey.resumeOnLaunch)
        let disabled = browser()
        disabled.refresh()
        while disabled.refreshing { await Task.yield() }
        #expect(disabled.file == nil && disabled.tabs.count == 1)
    }

    @Test func reopenClosedTabsReadsDiskAndKeepsLastTenPositions() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let wiki = root.appendingPathComponent("a/wiki")
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: root)
        }
        let browser = BrowserModel(root: root, defaults: defaults)
        let files = (0...10).map { wiki.appendingPathComponent("\($0).md") }
        for file in files {
            try Data("首行\n正文".utf8).write(to: file)
            browser.openNote(file)
            browser.editor.revealLine(1)
            browser.close(browser.active)
        }
        try fm.removeItem(at: files[9])
        try Data("首行\n新内容".utf8).write(to: files[10])
        browser.reopenTab()
        #expect(browser.editor.text == "首行\n新内容")
        #expect(browser.editor.textView.selectedRange().location == 3)
        for i in (1...8).reversed() {
            browser.reopenTab()
            #expect(browser.file == files[i])
        }
        #expect(browser.closedTabs.isEmpty && browser.tabs.count == 10)
        #expect(BrowserModel(root: root, defaults: defaults).closedTabs.isEmpty)
        // 关闭后停在右侧相邻标签，不退回控制台。
        browser.selectTab(number: 2)
        browser.closeCurrent()
        #expect(browser.file == files[8])
        browser.reopenTab()

        let frame = CGRect(x: 0, y: 0, width: 540, height: 300)
        try Data(String(repeating: "一段用于定位的正文\n", count: 90).utf8).write(to: files[0])
        browser.openNote(files[0])
        browser.editor.scrollView.frame = frame
        browser.editor.layoutColumn()
        browser.editor.revealLine(42)
        let line = browser.editor.readingLine
        try #require(line > 0)
        browser.closeCurrent()
        browser.reopenTab()
        browser.editor.scrollView.frame = frame
        browser.editor.layoutColumn()
        #expect(browser.editor.readingLine == line)
    }

    @Test func autosaveWaitsForCompositionAndPreservesEditorStateAfterIndexing() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let wiki = root.appendingPathComponent("a/wiki", isDirectory: true)
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let first = wiki.appendingPathComponent("甲.md")
        let second = wiki.appendingPathComponent("乙.md")
        let original = "---\nid: fixed\n---\n" + String(repeating: "用于定位的正文\n", count: 100)
        try Data(original.utf8).write(to: first)
        try Data("乙".utf8).write(to: second)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        #expect(browser.autosave)
        browser.openNote(first)
        let left = browser.active
        browser.openNote(second)
        let right = browser.active
        browser.split(left, onRight: false)
        let editor = left.editor
        editor.scrollView.frame = CGRect(x: 0, y: 0, width: 540, height: 300)
        editor.layoutColumn()
        editor.revealLine(42)
        let text = editor.textView
        text.insertText("修改", replacementRange: text.selectedRange())
        let saved = left.encodedText
        let input = right.editor.textView
        input.insertText("草稿", replacementRange: NSRange(location: 0, length: 0))
        input.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(input.hasMarkedText())
        editor.features.openFind()
        #expect(left.findOpen && !right.findOpen)
        let selection = text.selectedRange()
        let scroll = editor.scrollView.contentView.bounds.origin
        #expect(try String(contentsOf: first, encoding: .utf8) == original)
        try await Task.sleep(for: .milliseconds(2250))
        // 并行的其他测试会占用主线程，自动保存可能晚零点几秒。
        for _ in 0..<100 where left.modified { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!left.modified && right.modified)
        #expect(try Data(contentsOf: first) == saved)
        #expect(try String(contentsOf: second, encoding: .utf8) == "乙")
        browser.autosaveAll()
        #expect(try String(contentsOf: second, encoding: .utf8) == "乙")
        input.insertText("拼", replacementRange: input.markedRange())
        try #require(!input.hasMarkedText())
        #expect(right.editor.text == "草稿拼乙")
        browser.autosaveAll()
        #expect(try Data(contentsOf: second) == right.encodedText)
        browser.refresh(images: false)
        while browser.refreshing { await Task.yield() }
        let today = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        today.refreshStudy(browser)
        #expect(today.learning?.points["a:fixed"]?.path == "a/wiki/甲.md")
        #expect(today.learning?.conflicts.isEmpty == true && today.studyError == nil)
        #expect(browser.message == nil && editor.features.isFindOpen)
        #expect(text.selectedRange() == selection && editor.scrollView.contentView.bounds.origin == scroll)
        editor.features.closeFind()
        #expect(!left.findOpen)
        #expect(editor.handleKey("Mod-z"))
        #expect(editor.text == original)
        browser.activate(right)
        #expect(try String(contentsOf: first, encoding: .utf8) == original)
        input.insertText("关闭", replacementRange: NSRange(location: 0, length: 0))
        let final = right.encodedText
        browser.close(right)
        #expect(try Data(contentsOf: second) == final)
        #expect(!browser.hasDrafts && browser.active === left)
    }

    @Test func autosaveDebouncesPaperFilesIndependently() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let folder = root.appendingPathComponent("cv/notes/论文")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let note = folder.appendingPathComponent("note.md")
        let original = folder.appendingPathComponent("paper.md")
        try Data("# 论文".utf8).write(to: note)
        try Data("原文".utf8).write(to: original)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let paper = try #require(browser.papers.first)
        try #require(browser.open(paper.path))
        let left = browser.active
        let start = NSRange(location: 0, length: 0)
        left.editor.textView.insertText("一", replacementRange: start)
        let tab = browser.activeTab
        browser.selectPart(try #require(paper.original), in: tab)
        try #require(browser.activeTab === tab && tab.documents.count == 2)
        #expect(try String(contentsOf: note, encoding: .utf8) == "一# 论文")
        let right = browser.active
        left.editor.textView.insertText("二", replacementRange: start)
        right.editor.textView.insertText("修改", replacementRange: start)
        try await Task.sleep(for: .milliseconds(1200))
        right.editor.textView.insertText("继续", replacementRange: start)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(!left.modified && right.modified)
        #expect(try String(contentsOf: note, encoding: .utf8) == "二一# 论文")
        #expect(try String(contentsOf: original, encoding: .utf8) == "原文")
        right.editor.onTableCellModified?(true)
        browser.autosaveAll()
        #expect(try String(contentsOf: original, encoding: .utf8) == "原文")
        right.editor.onTableCellModified?(false)
        #expect(browser.canLeave())
        #expect(try String(contentsOf: original, encoding: .utf8) == "继续修改原文")
    }

    @Test func autosaveStopsOnConflictAndRespectsManualMode() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let file = root.appendingPathComponent("a/wiki/冲突.md")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try Data("原文".utf8).write(to: file)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.openNote(file)
        let tab = browser.active
        let start = NSRange(location: 0, length: 0)
        tab.editor.textView.insertText("手动", replacementRange: start)
        browser.autosave = false
        browser.showDashboard(browser.library)
        browser.autosaveAll()
        #expect(tab.modified && !defaults.bool(forKey: DefaultsKey.autosave))
        #expect(try String(contentsOf: file, encoding: .utf8) == "原文")
        browser.activate(tab)
        browser.save()
        #expect(try String(contentsOf: file, encoding: .utf8) == "手动原文")
        browser.autosave = true
        tab.editor.textView.insertText("草稿", replacementRange: start)
        try Data("外部修改".utf8).write(to: file, options: .atomic)
        browser.autosaveAll()
        #expect(tab.modified && tab.conflict && browser.message?.contains("另存副本") == true)
        tab.editor.textView.insertText("继续", replacementRange: start)
        browser.message = nil
        browser.autosaveAll()
        #expect(browser.message == nil && tab.editor.text == "继续草稿手动原文")
        #expect(try String(contentsOf: file, encoding: .utf8) == "外部修改")
    }

    @Test func independentPanesAndDraftReferences() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let wiki = root.appendingPathComponent("a/wiki", isDirectory: true)
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let files = ["甲", "乙", "丙", "丁"].map { wiki.appendingPathComponent($0 + ".md") }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        try Data("标题\n题块 ^q".utf8).write(to: files[1])
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        browser.openNote(files[0])
        let home = try #require(browser.tabs.first)
        browser.close(home.current)
        browser.move(browser.activeTab, to: home)
        #expect(browser.tabs.count == 2 && browser.tabs.first === home && home.current.file == nil)
        browser.openBeside(files[1])
        let left = browser.left
        #expect(browser.canGoBack)
        browser.openNote(files[2])
        let right = browser.active
        browser.focus(left)
        browser.openNote(files[3])
        browser.focus(right)

        // 取消搜索可以续写草稿，但文内查找和历史导航都要接管输入。
        let selection = NSRange(location: 4, length: 2)
        browser.present(.notes)
        browser.composerSelection = selection
        browser.dismissPicker(cancelled: true)
        #expect(browser.composerSelection == selection)
        browser.present(.notes)
        browser.composerSelection = selection
        browser.find()
        #expect(browser.picker == nil && browser.composerSelection == nil && browser.editor.features.isFindOpen)
        browser.present(.notes)
        browser.composerSelection = selection
        browser.navigate(backwards: true)
        #expect(browser.picker == nil && browser.composerSelection == nil)
        #expect(browser.left.file == files[3] && browser.right?.file == files[1])
        browser.focus(browser.left)
        browser.navigate(backwards: true)
        #expect(browser.left === left && browser.right?.file == files[1])
        browser.focus(try #require(browser.right))
        browser.navigate(backwards: false)
        #expect(browser.left === left && browser.right === right)

        browser.focus(left)
        browser.showDashboard(browser.library)
        browser.resume("a/wiki/乙.md")
        #expect(browser.left === home.current && browser.right?.file == files[1])
        browser.resume("a/wiki/乙.md", line: 1)
        #expect(browser.editor.textView.selectedRange().location == 3)
        browser.resume("a/wiki/乙.md")
        #expect(browser.editor.textView.selectedRange().location == 3)
        browser.activate(right)
        browser.activate(home.current)
        browser.activate(left)
        #expect(browser.left === left && browser.right === right)

        browser.autosave = false
        left.editor.textView.insertText("---\nid: fixed\n---\n[[丁]]", replacementRange: NSRange(location: 0, length: 0))
        let draft = left.encodedText
        #expect(throws: FacetError.self) { try browser.relocate(files[3], into: wiki, name: "改名") }
        try browser.relocate(files[2], into: wiki, name: "新丙")
        while browser.refreshing { await Task.yield() }
        #expect(left.modified && left.encodedText == draft)
        let renamed = wiki.appendingPathComponent("再次改名.md")
        try fm.moveItem(at: #require(right.file), to: renamed)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(right.file == renamed)
        #expect(browser.right === right)
        #expect(browser.recent.contains("a/wiki/再次改名.md"))
        let raw = root.appendingPathComponent("a/raw")
        try fm.createDirectory(at: raw, withIntermediateDirectories: true)
        let moved = raw.appendingPathComponent("原文.md")
        try fm.moveItem(at: files[0], to: moved)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(left.file == moved)
        #expect(!left.editable)
        try #require(left.conflict && left.encodedText == draft)
        browser.focus(left)
        browser.save()
        #expect(try Data(contentsOf: moved) == Data("甲.md".utf8))
        #expect(throws: FacetError.self) { try browser.saveCopy(left, to: wiki.appendingPathComponent("副#本.md")) }
        let target = wiki.appendingPathComponent("副本.md")
        try browser.saveCopy(left, to: target)
        while browser.refreshing { await Task.yield() }
        #expect(try Data(contentsOf: target) == draft)
        #expect(browser.message?.contains("id") == true)
        #expect(try Data(contentsOf: moved) == Data("甲.md".utf8))
    }

    @Test func splitMoveAndSaveConflict() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let wiki = root.appendingPathComponent("a/wiki", isDirectory: true)
        let other = root.appendingPathComponent("b/wiki", isDirectory: true)
        try FileManager.default.createDirectory(at: wiki, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: base)
        }
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let first = wiki.appendingPathComponent("原始.md")
        let second = other.appendingPathComponent("对照.md")
        try Data("# 原始\n".utf8).write(to: first)
        try Data("[[@a/wiki/原始|别名]]".utf8).write(to: second)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.openNote(second)
        let left = browser.active
        browser.openNote(first)
        let right = browser.active
        browser.split(left, onRight: false)
        #expect(browser.right === right && browser.left === left)
        browser.windowWidth = 1050
        browser.rightPanel = .agent
        #expect(!browser.showsSidebar && browser.sidebarVisible)
        browser.windowWidth = 1400
        #expect(browser.showsSidebar && browser.rightPanel == .agent)
        browser.windowWidth = 1050
        browser.showsSidebar = true
        #expect(browser.showsSidebar && browser.rightPanel == nil)
        try browser.relocate(first, into: other, name: "新名")
        while browser.refreshing { await Task.yield() }
        #expect(browser.left === left && browser.right === right)
        #expect(right.path == "b/wiki/新名.md")
        #expect(left.editor.text == "[[wiki/新名|别名]]")
        #expect(browser.recent.contains("b/wiki/新名.md"))
        browser.activate(left)
        left.editor.textView.insertText("草稿", replacementRange: NSRange(location: 0, length: 0))
        try #require(left.modified)
        let draft = left.editor.text
        #expect(throws: FacetError.self) { try browser.relocate(second, into: wiki, name: "移动") }
        try Data("磁盘内容".utf8).write(to: second)
        try Data("外部更新".utf8).write(to: #require(right.file))
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(right.editor.text == "外部更新")
        #expect(left.conflict && left.editor.text == draft)
        browser.save()
        #expect(try String(contentsOf: second, encoding: .utf8) == "磁盘内容")
        let copy = other.appendingPathComponent("草稿.md")
        try browser.saveCopy(left, to: copy)
        while browser.refreshing { await Task.yield() }
        #expect(try String(contentsOf: copy, encoding: .utf8) == draft)
        #expect(!left.modified && !left.conflict)
        left.editor.textView.insertText("同步", replacementRange: NSRange(location: 0, length: 0))
        try #require(left.modified)
        try left.encodedText.write(to: copy, options: .atomic)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(!left.modified && !left.conflict && left.editor.text.hasPrefix("同步"))
        browser.close(left)
        #expect(browser.active === right && browser.companion == nil)
    }
}

extension WorkspaceTests {
    @Test func readingProgressPreservesLegacyLinesAndRefreshesHeadings() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let file = root.appendingPathComponent("a/wiki/正文.md")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        let header = "---\ntitle: " + String(repeating: "长标题", count: 25) + "\n---\n"
        try Data((header + "  \n" + String(repeating: "字 ", count: 49)).utf8).write(to: file)
        let old = "a/wiki/旧文.md"
        defaults.set([old], forKey: "recent:" + root.path)
        defaults.set([old: 41], forKey: "reading:" + root.path)
        defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = BrowserModel(root: root, defaults: defaults)
        #expect(browser.readingPosition(old) == "第 42 行")
        browser.openNote(file)
        let tab = browser.active
        let editor = tab.editor
        editor.scrollView.frame = CGRect(x: 0, y: 0, width: 540, height: 300)
        editor.layoutColumn()
        #expect(!tab.hasReadingContent && tab.readingProgress == nil)
        editor.textView.insertText("字", replacementRange: NSRange(location: editor.state.doc.length, length: 0))
        #expect(tab.hasReadingContent)
        let source = header + "# 一级\n## 二级\n### 三级\n题目 ^q-test\n" + String(repeating: "定位正文\n", count: 90)
        try browser.load(Data(source.utf8), into: tab, restoring: nil)
        #expect(await browser.outline(in: tab, headingsOnly: true).map(\.level) == [1, 2, 3])
        #expect(await browser.outline().count == 5)
        editor.layoutColumn()
        editor.revealLine(42)
        let path = try #require(tab.path)
        let line = editor.readingLine
        let fraction = try #require(tab.readingProgress)
        #expect(line > 0 && fraction > 0.1 && fraction < 1)
        browser.rememberReadingLine()
        let restored = BrowserModel(root: root, defaults: defaults)
        #expect(restored.readingLines == [old: 41, path: line])
        #expect(restored.readingPosition(path) == "已读 \(Int((fraction * 100).rounded()))%")
        editor.textView.insertText("# 新标题\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(await browser.outline(in: tab, headingsOnly: true).first?.path == ["新标题"])
    }

    @Test func paperPartsShareOneTabAndKeepSeparateDrafts() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let folder = root.appendingPathComponent("cv/notes/QuickSSM")
        let note = folder.appendingPathComponent("note.md")
        let original = folder.appendingPathComponent("paper.md")
        let understanding = folder.appendingPathComponent("understanding.md")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try Data("# QuickSSM".utf8).write(to: note)
        defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let paper = try #require(browser.papers.first)
        try #require(browser.open(paper.path))
        let tab = browser.activeTab
        let draft = browser.active
        draft.editor.textView.insertText("草稿", replacementRange: NSRange(location: 0, length: 0))
        browser.previewMissingPart(.original, in: tab)
        #expect(browser.activeTab === tab && draft.missingPart == .original && !browser.isNote)
        #expect(!fm.fileExists(atPath: original.path) && tab.documents.count == 1 && draft.modified)
        browser.selectPart(paper.path, in: tab)
        #expect(draft.missingPart == nil && browser.isNote)
        browser.previewMissingPart(.original, in: tab)
        try browser.createPart(.original, in: tab)
        while browser.refreshing { await Task.yield() }
        #expect(browser.activeTab === tab && browser.file == original && browser.title == paper.title)
        #expect(tab.modified && !browser.modified && browser.editor.text.isEmpty)
        browser.editor.textView.insertText("原文", replacementRange: NSRange(location: 0, length: 0))
        browser.save()
        #expect(try String(contentsOf: original, encoding: .utf8) == "原文")
        #expect(try String(contentsOf: note, encoding: .utf8) == "# QuickSSM")
        browser.previewMissingPart(.understanding, in: tab)
        #expect(browser.active.missingPart == .understanding && !fm.fileExists(atPath: understanding.path))
        try browser.createPart(.understanding, in: tab)
        while browser.refreshing { await Task.yield() }
        #expect(browser.activeTab === tab && browser.file == understanding && browser.title == paper.title)
        #expect(throws: FacetError.self) { try browser.createPart(.original, in: tab) }
        #expect(try String(contentsOf: original, encoding: .utf8) == "原文")
        #expect(throws: FacetError.self) { try browser.createPart(.pdf, in: tab, importing: note) }
        #expect(!fm.fileExists(atPath: folder.appendingPathComponent("paper.pdf").path))
        let file = base.appendingPathComponent("附件.pdf")
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        pdf.insert(PDFPage(), at: 1)
        try #require(pdf.write(to: file))
        try browser.createPart(.pdf, in: tab, importing: file)
        while browser.refreshing { await Task.yield() }
        #expect(browser.activeTab === tab && browser.title == paper.title && browser.tabs.count == 2)
        #expect(browser.active.pdf?.pageCount == 2 && browser.readingTarget == paper.path)
        #expect(try Data(contentsOf: file) == Data(contentsOf: folder.appendingPathComponent("paper.pdf")))
        browser.active.page = 2
        browser.find()
        #expect(browser.active.pdfSearch != nil && !browser.editor.features.isFindOpen)
        browser.rememberReadingLine()
        let imported = try #require(browser.path)
        #expect(BrowserModel(root: root, defaults: defaults).pdfPages[imported] == 2)
        browser.navigate(backwards: true)
        #expect(browser.file == understanding && browser.activeTab === tab)
        browser.navigate(backwards: false)
        #expect(browser.active.page == 2 && browser.activeTab === tab)
        browser.open(paper.path)
        #expect(browser.active === draft && browser.editor.text == "草稿# QuickSSM")
        browser.save()
        let originalPath = try #require(browser.papers.first?.original)
        browser.openBeside(originalPath)
        #expect(browser.tabs.count == 3 && browser.left === draft && browser.right?.file == original)
        let comparison = browser.activeTab
        browser.selectPart(originalPath, in: tab)
        #expect(browser.activeTab === tab && browser.left.file == original && browser.right === draft)
        browser.selectPart(paper.path, in: tab)
        #expect(browser.left === draft && browser.right?.file == original)
        browser.activate(comparison.current)
        browser.close(browser.active)
        #expect(browser.activeTab === tab && browser.tabs.count == 2)

        let pdfPath = try #require(browser.papers.first?.pdfs.first)
        browser.openBeside(pdfPath)
        browser.active.page = 2
        browser.closeCurrent()
        browser.reopenTab()
        #expect(browser.tabs.count == 3 && browser.path == pdfPath && browser.active.page == 2)
        browser.toggleSplit()
        defaults.set(true, forKey: DefaultsKey.resumeOnLaunch)
        browser.stop()
        let restored = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        restored.refresh()
        while restored.refreshing { await Task.yield() }
        #expect(restored.tabs.count == 3 && restored.left.path == paper.path && restored.right?.path == pdfPath)
        #expect(restored.active.page == 2 && restored.readingTarget == paper.path)
        browser.closeCurrent()

        let renamed = folder.appendingPathComponent("单独保留.md")
        try fm.moveItem(at: understanding, to: renamed)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(browser.activeTab === tab && browser.tabs.contains { $0.current.file == renamed })
    }

    @Test func paperNavigationPreservesPageAndDraft() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
        let root = base.appendingPathComponent("Knowledge")
        let notes = root.appendingPathComponent("cv/notes/分割/示例")
        let raw = root.appendingPathComponent("sources/raw")
        let fm = FileManager.default
        try fm.createDirectory(at: notes, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? fm.removeItem(at: base)
        }
        try fm.createDirectory(at: raw, withIntermediateDirectories: true)
        let pdf = PDFDocument()
        for i in 0..<3 {
            let page = PDFPage()
            page.setBounds(CGRect(x: 0, y: 0, width: 200 + 20 * i, height: 300), for: .mediaBox)
            pdf.insert(page, at: i)
        }
        let attachment = raw.appendingPathComponent("原文.pdf")
        try #require(pdf.write(to: attachment))
        let source = "# 论文\n![[@sources/raw/原文.pdf#page=3|300]]\n"
        let text = Data(source.utf8)
        try text.write(to: notes.appendingPathComponent("note.md"))
        try Data("原文".utf8).write(to: notes.appendingPathComponent("paper.md"))
        let understanding = notes.appendingPathComponent("understanding.md")
        try Data("我的理解".utf8).write(to: understanding)
        defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let paper = try #require(browser.papers.first)
        #expect(paper.category == "cv › 分割" && paper.pdfs == ["sources/raw/原文.pdf"])
        try #require(browser.open(paper.path))
        let today = TodayModel(root: root, defaults: defaults, keysURL: root.appendingPathComponent("unused-keys.json"))
        today.offerReading(paper.path, browser: browser)
        let candidate = try #require(today.learning?.candidates.first { $0.path == paper.path })
        #expect(candidate.article != nil && today.learning?.reading.isEmpty == true)
        let note = browser.active
        let paperTab = browser.activeTab
        note.editor.textView.insertText("草稿", replacementRange: NSRange(location: 0, length: 0))
        browser.follow(.wiki("@sources/raw/原文.pdf#page=3"), from: paper.path)
        let pdfTab = browser.active
        #expect(pdfTab.pdf?.pageCount == 3 && pdfTab.page == 3)
        browser.openBeside(try #require(paper.understanding))
        #expect(browser.left === pdfTab && browser.right?.editor.text == "我的理解")
        browser.open(try #require(paper.original))
        #expect(browser.editor.text == "原文")
        browser.navigate(backwards: true)
        browser.navigate(backwards: true)
        #expect(browser.active === pdfTab && browser.active.page == 3)
        browser.open(paper.path)
        #expect(browser.active === note && browser.modified && browser.editor.text == "草稿" + source)
        #expect(try Data(contentsOf: notes.appendingPathComponent("note.md")) == text)
        browser.save()
        #expect(try String(contentsOf: notes.appendingPathComponent("note.md"), encoding: .utf8) == "草稿" + source)
        #expect(try String(contentsOf: notes.appendingPathComponent("paper.md"), encoding: .utf8) == "原文")
        let windows = "# 我的理解\r\n\r\n> [!tip] 学习\r\n"
        try Data(windows.utf8).write(to: understanding)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        browser.open(try #require(paper.understanding))
        try #require(browser.editable)
        browser.editor.textView.insertText("补充", replacementRange: NSRange(location: 0, length: 0))
        browser.save()
        #expect(try Data(contentsOf: understanding) == Data(("补充" + windows).utf8))
        let sibling = notes.deletingLastPathComponent().appendingPathComponent("另一篇")
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        try text.write(to: sibling.appendingPathComponent("note.md"))
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let other = try #require(browser.papers.first { $0.path != paper.path })
        let pdfPath = try #require(pdfTab.path)
        browser.open(other.path)
        let otherTab = browser.activeTab
        browser.open(pdfPath)
        #expect(browser.readingTarget == other.path && browser.activeTab === otherTab)
        #expect(browser.active.page == 1)
        browser.active.page = 1
        browser.open(paper.path)
        browser.open(pdfPath)
        #expect(browser.readingTarget == paper.path && browser.activeTab === paperTab)
        #expect(browser.active.page == 3 && otherTab.current.page == 1)
        browser.showDashboard(browser.library)
        browser.open(pdfPath)
        #expect(browser.readingTarget == nil && browser.active !== pdfTab && browser.active !== otherTab.current)
        let standalone = browser.active
        let count = browser.tabs.count
        browser.associate(standalone, with: paper)
        #expect(browser.active === pdfTab && browser.tabs.count == count && standalone.paperPath == nil)
        browser.close(standalone)
        pdfTab.page = 2
        browser.close(pdfTab)
        let reopened = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: defaults)
        reopened.refresh()
        while reopened.refreshing { await Task.yield() }
        try #require(reopened.open(pdfPath))
        #expect(reopened.active.page == 2 && reopened.readingTarget == nil)
        reopened.open(other.path)
        let reopenedPaper = reopened.activeTab
        reopened.open(pdfPath)
        #expect(reopened.active.page == 1 && reopened.readingTarget == other.path)
        reopened.open(pdfPath, page: 1)
        #expect(reopened.active.page == 1 && reopened.readingTarget == other.path && reopened.activeTab === reopenedPaper)
        reopened.open(paper.path)
        reopened.open(pdfPath)
        #expect(reopened.active.page == 2 && reopened.readingTarget == paper.path)

        let fresh = try #require(UserDefaults(suiteName: name + ".pdf"))
        defer { fresh.removePersistentDomain(forName: name + ".pdf") }
        func openStandalone() async throws -> BrowserModel {
            let result = BrowserModel(root: root, databaseURL: base.appendingPathComponent("index.sqlite"), defaults: fresh)
            result.refresh()
            while result.refreshing { await Task.yield() }
            try #require(result.open(pdfPath))
            return result
        }
        let direct = try await openStandalone()
        let document = direct.active
        document.page = 3
        direct.associate(document, with: paper)
        #expect(direct.readingTarget == paper.path && document.page == 3)
        direct.associate(document, with: other)
        #expect(direct.readingTarget == other.path && document.page == 1)
        document.page = 2
        direct.associate(document, with: paper)
        #expect(document.page == 3)
        direct.close(document)
        let again = try await openStandalone()
        again.associate(again.active, with: other)
        #expect(again.active.page == 2 && again.readingTarget == other.path)
        again.associate(again.active, with: paper)
        #expect(again.active.page == 3 && again.readingTarget == paper.path)
    }
}

private extension ReadingPDFView {
    @objc nonisolated func drawTestTile(_ finish: @escaping @Sendable (Bool) -> Void) {
        guard let page = underlines.keys.first,
              let bitmap = CGContext(data: nil, width: 300, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return finish(false) }
        draw(page, to: bitmap)
        finish(!Thread.isMainThread)
    }
}
