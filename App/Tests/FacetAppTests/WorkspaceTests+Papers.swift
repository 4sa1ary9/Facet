import AppKit
import FacetCore
import FloKit
import PDFKit
import Testing
@testable import FacetApp

extension WorkspaceTests {
    @Test(arguments: [false, true]) func pdfHighlightRangesAndText(nested: Bool) async throws {
        #expect(Highlight.pdfText("  A multi-\nline   example\n中文换\n行") == "A multiline example 中文换行")
        try fm.createDirectory(at: app.root.appendingPathComponent("cv/raw"), withIntermediateDirectories: true)
        let path = "cv/raw/原文.pdf"
        let target = nested ? "files/原文.pdf" : path
        if nested {
            let config = app.root.appendingPathComponent(".facet/workspace.json")
            try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"libraries":[{"path":"cv"},{"path":"cv/raw","id":"files"},{"path":"cv/notes/分割","id":"topics"}]}"#.utf8).write(to: config)
        }
        let file = app.root.appendingPathComponent(path)
        let folder = nested ? "cv/notes/分割/notes/" : "cv/notes/分割/"
        let papers = [folder + "甲/note.md", folder + "乙/note.md"]
        for paper in papers {
            let note = app.root.appendingPathComponent(paper)
            try fm.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# 论文\n![[@\(target)]]\n".utf8).write(to: note)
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
        let oldSource = "topics/notes/甲/note.md"
        if nested { app.defaults.set([target + "|" + oldSource: 2], forKey: "pdfPages:" + app.root.path) }
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let model = app.today()
        model.refreshStudy(browser)
        try #require(browser.open(target, paperSource: papers[0]))
        let tab = browser.active
        if nested { #expect(tab.page == 2) }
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
        #expect(mark.path == path)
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
        #expect(browser.readingTarget == papers[0])
        browser.close(tab)
        browser.openHighlight(mark)
        #expect(browser.readingTarget == papers[0] && browser.active.page == 2)
        #expect(browser.displays(target) && browser.active.path == path)
        if nested {
            let current = browser.active
            let closed = browser.closedTabs.popLast()
            var old = try #require(closed)
            old.paperPath = oldSource
            browser.closedTabs.append(old)
            browser.reopenTab()
            #expect(browser.active === current && browser.readingTarget == papers[0])
        }
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func overlappingLibrariesDoNotTurnOnePaperIntoSharedPDF() async throws {
        let config = app.root.appendingPathComponent(".facet/workspace.json")
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"libraries":[{"path":"cv"},{"path":"cv/notes/合集","id":"topics"}]}"#.utf8).write(to: config)
        let folder = "cv/notes/合集/notes/A/"
        let url = app.root.appendingPathComponent(folder)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("# 论文\n![[@topics/notes/A/paper.pdf]]".utf8).write(to: url.appendingPathComponent("note.md"))
        let pdf = PDFDocument()
        pdf.insert(PDFPage(), at: 0)
        try #require(pdf.write(to: url.appendingPathComponent("paper.pdf")))
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        #expect(browser.papers.map(\.path) == [folder + "note.md"])
        #expect(browser.papers.first?.pdfs.count == 1)
        try #require(browser.open("topics/notes/A/paper.pdf"))
        #expect(browser.readingTarget == folder + "note.md")
        #expect(browser.paperChoices(for: browser.active).count == 1)
    }

    @Test func paperPartsShareOneTabAndKeepSeparateDrafts() async throws {
        let folder = app.root.appendingPathComponent("cv/notes/QuickSSM")
        let note = folder.appendingPathComponent("note.md")
        let original = folder.appendingPathComponent("paper.md")
        let understanding = folder.appendingPathComponent("understanding.md")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# QuickSSM".utf8).write(to: note)
        app.defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = app.browser()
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
        let file = app.base.appendingPathComponent("附件.pdf")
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
        #expect(app.browser().positions.page(for: [imported], papers: nil) == 2)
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
        app.defaults.set(true, forKey: DefaultsKey.resumeOnLaunch)
        browser.stop()
        let restored = app.browser()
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
        let notes = app.root.appendingPathComponent("cv/notes/分割/示例")
        let raw = app.root.appendingPathComponent("sources/raw")
        try fm.createDirectory(at: notes, withIntermediateDirectories: true)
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
        app.defaults.set(false, forKey: DefaultsKey.autosave)
        let browser = app.browser()
        browser.refresh()
        while browser.refreshing { await Task.yield() }
        let paper = try #require(browser.papers.first)
        #expect(paper.category == "cv › 分割" && paper.pdfs == ["sources/raw/原文.pdf"])
        try #require(browser.open(paper.path))
        let today = app.today()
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
        let reopened = app.browser()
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

        let fresh = try #require(UserDefaults(suiteName: app.name + ".pdf"))
        defer { fresh.removePersistentDomain(forName: app.name + ".pdf") }
        func openStandalone() async throws -> BrowserModel {
            let result = app.browser(defaults: fresh)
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
