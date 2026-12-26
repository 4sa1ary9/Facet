import AppKit
import FacetCore
import FloKit
import Testing
@testable import FacetApp

@MainActor
struct WorkspaceTests {
    let fm = FileManager.default
    let app: AppTestWorkspace

    init() throws { app = try AppTestWorkspace() }

    @Test(.timeLimit(.minutes(1))) func watchesNewExternalLibrary() async throws {
        let external = app.base.appendingPathComponent("Books")
        try fm.createDirectory(at: app.root.appendingPathComponent(".facet"), withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        let workspace = try Workspace(app.root)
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
        let config = app.root.appendingPathComponent(".facet/workspace.json")
        try Data(#"{"libraries":[{"path":"../Books"}]}"#.utf8).write(to: config)
        let configuration = await changes.next()
        #expect(configuration == true)

        try watcher.watch(Workspace(app.root).libraries)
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
        try Data("[]".utf8).write(to: app.root.appendingPathComponent(".facet/focus.json"))
        #expect(await study.next() == true)
    }

    @Test func restoreTabOrderAndSplitAcrossMissingFiles() async throws {
        let wiki = app.root.appendingPathComponent("a/wiki")
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        let files = ["甲", "乙", "丙", "丁"].map { wiki.appendingPathComponent($0 + ".md") }
        for file in files { try Data("标题\n正文".utf8).write(to: file) }
        func browser() -> BrowserModel {
            app.browser()
        }
        app.defaults.set(true, forKey: DefaultsKey.resumeOnLaunch)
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
        app.defaults.set(false, forKey: DefaultsKey.resumeOnLaunch)
        let disabled = browser()
        disabled.refresh()
        while disabled.refreshing { await Task.yield() }
        #expect(disabled.file == nil && disabled.tabs.count == 1)
    }

    @Test func reopenClosedTabsReadsDiskAndKeepsLastTenPositions() throws {
        let wiki = app.root.appendingPathComponent("a/wiki")
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        let browser = app.browser()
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
        #expect(app.browser().closedTabs.isEmpty)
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
        let wiki = app.root.appendingPathComponent("a/wiki", isDirectory: true)
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        let first = wiki.appendingPathComponent("甲.md")
        let second = wiki.appendingPathComponent("乙.md")
        let original = "---\nid: fixed\n---\n" + String(repeating: "用于定位的正文\n", count: 100)
        try Data(original.utf8).write(to: first)
        try Data("乙".utf8).write(to: second)
        let browser = app.browser()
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
        let today = app.today()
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
        let folder = app.root.appendingPathComponent("cv/notes/论文")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("note.md")
        let original = folder.appendingPathComponent("paper.md")
        try Data("# 论文".utf8).write(to: note)
        try Data("原文".utf8).write(to: original)
        let browser = app.browser()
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

    @Test func reloadChecksLineEndingsBeforeAllowingEdits() async throws {
        let note = app.root.appendingPathComponent("a/wiki/换行.md")
        try fm.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mixed = Data("标题\r\n第一行\n第二行".utf8)
        try mixed.write(to: note)
        let browser = app.browser()
        browser.openNote(note)
        let document = browser.active
        #expect(!document.editable && !document.editor.textView.isEditable)
        browser.autosaveAll()
        #expect(try Data(contentsOf: note) == mixed)

        let crlf = "标题\r\n第一行\r\n第二行"
        try Data(crlf.utf8).write(to: note, options: .atomic)
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        try #require(browser.active === document && document.editable && document.editor.textView.isEditable)
        browser.autosave = false
        document.editor.textView.insertText("新", replacementRange: NSRange(location: 0, length: 0))
        browser.autosaveAll()
        #expect(try Data(contentsOf: note) == Data(crlf.utf8))
        browser.autosave = true
        browser.autosaveAll()
        #expect(try Data(contentsOf: note) == Data(("新" + crlf).utf8))
        #expect(!document.modified)
    }

    @Test func autosaveStopsOnConflictAndRespectsManualMode() throws {
        let file = app.root.appendingPathComponent("a/wiki/冲突.md")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("原文".utf8).write(to: file)
        let browser = app.browser()
        browser.openNote(file)
        let tab = browser.active
        let start = NSRange(location: 0, length: 0)
        tab.editor.textView.insertText("手动", replacementRange: start)
        browser.autosave = false
        browser.showDashboard(browser.library)
        browser.autosaveAll()
        #expect(tab.modified && !app.defaults.bool(forKey: DefaultsKey.autosave))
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
        let wiki = app.root.appendingPathComponent("a/wiki", isDirectory: true)
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        let files = ["甲", "乙", "丙", "丁"].map { wiki.appendingPathComponent($0 + ".md") }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        try Data("标题\n题块 ^q".utf8).write(to: files[1])
        let browser = app.browser()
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
        let raw = app.root.appendingPathComponent("a/raw")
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
        let wiki = app.root.appendingPathComponent("a/wiki", isDirectory: true)
        let other = app.root.appendingPathComponent("b/wiki", isDirectory: true)
        try fm.createDirectory(at: wiki, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let first = wiki.appendingPathComponent("原始.md")
        let second = other.appendingPathComponent("对照.md")
        try Data("# 原始\n".utf8).write(to: first)
        try Data("[[@a/wiki/原始|别名]]".utf8).write(to: second)
        let browser = app.browser()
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

    @Test(arguments: [false, true]) func externalRenameKeepsNestedReadingPositions(viaChild: Bool) async throws {
        try app.copyFixturesWithNestedWiki()
        let original = "agent/wiki/工具.md", renamed = "agent/wiki/新名.md"
        let old = "topics/工具.md", new = "topics/新名.md", pdf = "agent/raw/原文.pdf|"
        try Data(String(repeating: "定位正文\n", count: 90).utf8).write(to: app.root.appendingPathComponent(original))
        app.defaults.set([old], forKey: "recent:" + app.root.path)
        app.defaults.set([old: 2], forKey: "reading:" + app.root.path)
        app.defaults.set([old: 60], forKey: "readingPercent:" + app.root.path)
        app.defaults.set([pdf + old: 3], forKey: "pdfPages:" + app.root.path)
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        try #require(browser.open(viaChild ? old : original))
        try fm.moveItem(at: app.root.appendingPathComponent(original), to: app.root.appendingPathComponent(renamed))
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(browser.path == (viaChild ? new : renamed))
        let restored = app.browser()
        restored.refresh()
        while restored.refreshing { await Task.yield() }
        #expect(restored.recent.contains(new) && !restored.recent.contains(old))
        #expect(restored.readingPosition(renamed) == "已读 60%")
        #expect(restored.readingLine(new) == 2 && restored.readingLine(old) == nil)
        #expect(app.defaults.dictionary(forKey: "pdfPages:" + app.root.path) as? [String: Int] == [pdf + new: 3])
        browser.editor.scrollView.frame = CGRect(x: 0, y: 0, width: 540, height: 300)
        browser.editor.layoutColumn()
        browser.editor.revealLine(42)
        let line = browser.editor.readingLine
        try #require(line > 2)
        browser.stop()
        #expect(app.browser().readingLine(viaChild ? new : renamed) == line)
    }

    @Test func movingOutOfNestedLibraryPreservesPreferredPositions() async throws {
        try app.copyFixturesWithNestedWiki()
        let original = "agent/wiki/工具.md", alias = "topics/工具.md", new = "agent/工具.md", pdf = "agent/raw/原文.pdf|"
        app.defaults.set([alias, original], forKey: "recent:" + app.root.path)
        app.defaults.set([original: 2, alias: 4], forKey: "reading:" + app.root.path)
        app.defaults.set([original: 50], forKey: "readingPercent:" + app.root.path)
        app.defaults.set([pdf + original: 2, pdf + alias: 1], forKey: "pdfPages:" + app.root.path)
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        try #require(browser.open(alias))
        #expect(browser.readingPosition(original) == "第 5 行")
        try fm.moveItem(at: app.root.appendingPathComponent(original), to: app.root.appendingPathComponent(new))
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let restored = app.browser()
        #expect(restored.recent == [new])
        #expect(restored.readingPosition(new) == "第 5 行")
        #expect(app.defaults.dictionary(forKey: "pdfPages:" + app.root.path) as? [String: Int] == [pdf + new: 2])
    }

    @Test func readingProgressPreservesLegacyLinesAndRefreshesHeadings() async throws {
        let file = app.root.appendingPathComponent("a/wiki/正文.md")
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let header = "---\ntitle: " + String(repeating: "长标题", count: 25) + "\n---\n"
        try Data((header + "  \n" + String(repeating: "字 ", count: 49)).utf8).write(to: file)
        let old = "a/wiki/旧文.md"
        app.defaults.set([old], forKey: "recent:" + app.root.path)
        app.defaults.set([old: 41], forKey: "reading:" + app.root.path)
        app.defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = app.browser()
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
        let restored = app.browser()
        #expect(app.defaults.dictionary(forKey: "reading:" + app.root.path) as? [String: Int] == [old: 41, path: line])
        #expect(restored.readingLine(old) == 41 && restored.readingLine(path) == line)
        #expect(restored.readingPosition(path) == "已读 \(Int((fraction * 100).rounded()))%")
        editor.textView.insertText("# 新标题\n", replacementRange: NSRange(location: 0, length: 0))
        #expect(await browser.outline(in: tab, headingsOnly: true).first?.path == ["新标题"])
    }
}
