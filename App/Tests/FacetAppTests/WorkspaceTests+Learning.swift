import AppKit
import FacetCore
import FloKit
import Testing
@testable import FacetApp

extension WorkspaceTests {
    @Test func highlightReviewUsesLoggedContextAndRestoresPauseAndScore() async throws {
        try fm.createDirectory(at: app.root.appendingPathComponent("cv/wiki"), withIntermediateDirectories: true)
        let path = "cv/wiki/笔记.md"
        let file = app.root.appendingPathComponent(path)
        let source = "| 甲 | 乙 |\n**重点** [论文](url) $x+y$\n答案\n[[目标|别名]] 的内容\n```swift\nlet value = 0"
        try Data(source.utf8).write(to: file)
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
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
        func write(_ path: String, _ text: String) throws {
            let file = app.root.appendingPathComponent(path)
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
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let study = try Learning(#require(browser.index))
        let tags = try ids.map { StudyTag(try #require(study.marks[$0]), browser: browser) }
        #expect(tags.map(\.name) == ["cv", "cv", "cv", "llm", "algorithm"])
        #expect(tags.map(\.color) == [.purple, .purple, .purple, .blue, .secondary])
        #expect(browser.highlightTags(study) == ["algorithm", "cv", "llm"])
    }

    @Test func reboundLibraryKeepsTheDraftSeparateFromTheNewStudyFile() async throws {
        let config = app.root.appendingPathComponent(".facet/workspace.json")
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        for folder in ["A", "B"] {
            let wiki = app.root.appendingPathComponent(folder + "/wiki")
            try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
            try Data("# 同名\n\(folder)".utf8).write(to: wiki.appendingPathComponent("同名.md"))
            try Data("# 另一篇".utf8).write(to: wiki.appendingPathComponent("另一篇.md"))
        }
        func bind(_ folder: String) throws {
            try Data(#"{"libraries":[{"path":"\#(folder)","id":"topics"}]}"#.utf8).write(to: config)
        }
        try bind("A")
        app.defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let path = "topics/wiki/同名.md"
        try #require(browser.open(path))
        let draft = browser.active
        draft.editor.textView.insertText("草稿", replacementRange: NSRange(location: 0, length: 0))
        try bind("B")
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(draft.conflict && draft.modified && browser.readingTarget == nil)
        #expect(!browser.displays(path, in: draft))
        browser.resume(path)
        #expect(browser.active !== draft && browser.editor.text.hasSuffix("B"))
        #expect(browser.readingTarget == path && draft.editor.text.hasPrefix("草稿"))
        let model = app.today()
        model.refreshStudy(browser)
        let range = (browser.editor.text as NSString).range(of: "同名")
        browser.editor.textView.setSelectedRange(range)
        browser.toggleHighlight(browser.active, range: range)
        #expect(browser.active.highlights.count == 1 && draft.highlights.isEmpty)
        let other = "topics/wiki/另一篇.md"
        try #require(browser.open(other))
        browser.activate(draft)
        #expect(browser.path == nil && browser.recent.first == other)
        browser.resume(path)
        browser.saveTabs()
        app.defaults.set(true, forKey: DefaultsKey.resumeOnLaunch)
        let restored = app.browser()
        restored.refresh()
        while restored.refreshing { await Task.yield() }
        #expect(restored.tabs.count == 3 && restored.path == path && restored.editor.text.hasSuffix("B"))
    }

    @Test func nestedLibraryTabKeepsHighlightsAndTasks() async throws {
        try app.copyFixturesWithNestedWiki()
        let original = "agent/wiki/工具.md", alias = "topics/工具.md"
        try Data("# 工具\n\n资料原文\n".utf8).write(to: app.root.appendingPathComponent(original))
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
        model.refreshStudy(browser)
        let id = "agent:wiki/工具.md"
        try #require(browser.open(alias))
        let tab = browser.active
        let range = (tab.editor.text as NSString).range(of: "资料")
        tab.editor.textView.setSelectedRange(range)
        browser.toggleHighlight(tab, range: range)
        let mark = try #require(model.learning?.marks.values.first)
        #expect(mark.path == original && tab.highlightRanges[mark.id] != nil)
        browser.openHighlight(mark)
        #expect(browser.active === tab && tab.highlightJump == mark.id)
        try model.updateStudy(browser.index) { try $0.addToToday(id) }
        browser.resume(original, taskID: id)
        #expect(browser.active === tab && tab.path == alias && tab.taskID == id)
        let study = try #require(model.learning)
        #expect(study.scheduledTask(for: alias)?.id == id)
        #expect(try study.material(alias, finish: true).id == original)
        browser.close(tab)
        browser.positions.remember(alias, aliases: browser.paths(for: alias), line: 2, progress: 0.6)
        for n in 1...11 { browser.positions.record("agent/wiki/记录\(n).md", aliases: browser.paths(for:)) }
        #expect(browser.recent.last == alias && browser.recent.count == 12)
        #expect(browser.readingPosition(original) == "已读 60%")
        browser.resume(original, taskID: id)
        #expect(browser.active.taskID == id && browser.readingPosition(original) == "已读 60%")
        #expect(app.browser().readingLine(alias) == 2)
        for n in 12...23 { browser.positions.record("agent/wiki/记录\(n).md", aliases: browser.paths(for:)) }
        #expect(app.browser().readingPosition(alias) == nil)
    }

    @Test func highlightsExpandInlineSyntaxAndFollowSavedEdits() async throws {
        try fm.createDirectory(at: app.root.appendingPathComponent("cv/wiki"), withIntermediateDirectories: true)
        let path = "cv/wiki/笔记.md"
        let file = app.root.appendingPathComponent(path)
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
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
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

    @Test func focusedReviewKeepsItsQueueAndRestoresRevealedScoreOnUndo() async throws {
        try fm.createDirectory(at: app.root.appendingPathComponent("a/wiki"), withIntermediateDirectories: true)
        let paths = ["a/wiki/甲.md", "a/wiki/乙.md", "a/wiki/丙.md", "a/wiki/丁.md"]
        for path in paths {
            try Data("# \(path)\n\n答案".utf8).write(to: app.root.appendingPathComponent(path))
        }
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let index = try #require(browser.index)
        let model = app.today()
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
        let manifest = app.root.appendingPathComponent("a/facet.yaml")
        try Data("facet: 2\n".utf8).write(to: manifest)
        model.revealReview(browser)
        #expect(model.review?.current?.id == last.id && model.review?.answer == nil)
        #expect(browser.message?.contains("版本不受支持") == true)
        try fm.removeItem(at: manifest)
        model.revealReview(browser)
        try Data("facet: 2\n".utf8).write(to: manifest)
        model.gradeReview(.good, browser: browser)
        #expect(model.review?.current?.id == last.id && model.review?.answer != nil)
        #expect(model.review?.scores.isEmpty == true)
        try fm.removeItem(at: manifest)
        model.gradeReview(.good, browser: browser)
        #expect(model.review?.current == nil && model.review?.scores.count == 1)
        try press("z", flags: [.command, .option])
        #expect(model.review?.current?.id == last.id && model.review?.answer != nil)
        try fm.removeItem(at: app.root.appendingPathComponent(last.path))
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
        try fm.createDirectory(at: app.root.appendingPathComponent("a/wiki"), withIntermediateDirectories: true)
        let learned = "a/wiki/学过.md", fresh = "a/wiki/没学过.md"
        for path in [learned, fresh] {
            try Data(("# 标题\n" + String(repeating: "正文\n", count: 90)).utf8).write(to: app.root.appendingPathComponent(path))
        }
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let index = try #require(browser.index)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: .now))!
        try Learning(index, at: yesterday).addToToday("a:wiki/学过.md", at: yesterday)
        try Learning(index, at: yesterday).finishDocument(learned, status: .assigned(pointID: "a:wiki/学过.md"), at: yesterday)
        let model = app.today()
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
        try fm.createDirectory(at: app.root.appendingPathComponent("a/wiki"), withIntermediateDirectories: true)
        try Data("# 甲".utf8).write(to: app.root.appendingPathComponent("a/wiki/甲.md"))
        try Data("# 乙\n\n还有一道题 ^q-test".utf8).write(to: app.root.appendingPathComponent("a/wiki/乙.md"))
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
        let path = "a/wiki/甲.md"
        try model.updateStudy(browser.index) { try $0.offerReading(path) }
        try model.updateStudy(browser.index) { try $0.generate(["a:wiki/甲.md"]) }
        let task = try #require(model.learning?.today.first)
        let folder = app.root.appendingPathComponent(".facet/log/" + localDay(.now).prefix(7))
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
        let path = "llm/notes/阅读.md"
        let article = app.root.appendingPathComponent(path)
        try fm.createDirectory(at: article.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("# 阅读".utf8).write(to: article)
        let index = try FacetCore.Index(workspace: app.root, databaseURL: app.database)
        let model = app.today()
        #expect(throws: FacetError.self) {
            try model.updateStudy(nil) { _ in Issue.record("索引未就绪时不应写入") }
        }
        try model.updateStudy(index) { try $0.offerReading(path, next: true) }
        let item = try #require(model.plan?.items.first)
        let broken = app.root.appendingPathComponent(".facet/log/2026-01/broken.jsonl")
        try fm.createDirectory(at: broken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"type":"reading.plan"}"#.utf8).write(to: broken)
        #expect(throws: DecodingError.self) {
            try model.updateStudy(index) { _ in Issue.record("不能用上次缓存的计划写入") }
        }
        try fm.removeItem(at: broken)
        try Data().write(to: app.root.appendingPathComponent(".facet/plans"))
        #expect(throws: FacetError.self) {
            try model.updateStudy(index, name: "加入今日待办") { study in
                try study.changeReading(item, to: .today)
            }
        }
        #expect(model.learning?.reading.map(\.path) == [path])
        #expect(try ReadingPlan(index).items.map(\.action) == [.today])
        #expect(model.lastStudy?.name == "加入今日待办")
        let plans = app.root.appendingPathComponent(".facet/plans")
        try fm.removeItem(at: plans)
        try fm.createDirectory(at: plans, withIntermediateDirectories: true)
        let day = localDay(.now)
        let handwritten = plans.appendingPathComponent(day + ".md")
        try Data("手写计划".utf8).write(to: handwritten)
        let browser = app.browser()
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
        #expect(app.today().lastStudy == nil)
    }
}
