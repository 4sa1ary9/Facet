import AppKit
import FacetCore
import Testing
@testable import FacetApp
@testable import FloKit

extension WorkspaceTests {
    @Test func composingInTableDoesNotCommitOnSaveMoveOrModeChange() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let folder = app.root.appendingPathComponent("books/wiki", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("表格.md")
        let source = "|标题|数量|\n|---|---|\n|旧|1|\n\n表格下方"
        try Data(source.utf8).write(to: note)
        let linked = folder.appendingPathComponent("乙.md")
        let other = folder.appendingPathComponent("丙.md")
        try Data("乙".utf8).write(to: linked)
        try Data("丙".utf8).write(to: other)
        let browser = app.browser()
        browser.openNote(note)
        let document = browser.active
        let editor = document.editor
        window.contentView = editor.scrollView
        editor.layoutColumn()
        editor.ensureFullLayout()
        let overlay = try #require(editor.tableOverlay)
        overlay.pendingEdit = (0, 1, 0)
        overlay.sync()
        let field = try #require(window.firstResponder as? CellEditor)
        field.setMarkedText("旧 ", selectedRange: NSRange(location: 2, length: 0),
                            replacementRange: NSRange(location: 0, length: 1))
        #expect(editor.draftText == source)
        // 单元格开头的波浪线位于表格行内，不会开启代码围栏。
        let draft = "~~~ [[乙]]"
        field.insertText(draft, replacementRange: field.markedRange())
        field.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(document.composing)
        try #require(field.string == draft + "pin")
        browser.save()
        #expect(document.composing && editor.text == source)
        #expect(throws: FacetError.self) { try browser.relocate(note, into: folder, name: "改名") }
        while browser.refreshing { await Task.yield() }
        #expect(throws: FacetError.self) { try browser.relocate(linked, into: folder, name: "新乙") }
        while browser.refreshing { await Task.yield() }
        try browser.relocate(other, into: folder, name: "新丙")
        while browser.refreshing { await Task.yield() }
        #expect(fm.fileExists(atPath: linked.path) && fm.fileExists(atPath: folder.appendingPathComponent("新丙.md").path))
        browser.activate(document)
        #expect(document.composing && window.firstResponder === field)
        let size = browser.reading.size
        browser.resizeText(by: 1)
        #expect(browser.reading.size == size)
        browser.chooseMode(.source)
        #expect(document.mode == .live && app.defaults.string(forKey: DefaultsKey.noteMode) == nil)
        #expect(try String(contentsOf: note, encoding: .utf8) == source)
        try #require(field.hasMarkedText() && window.firstResponder === field)
        field.insertText("拼", replacementRange: field.markedRange())
        browser.save()
        let saved = try String(contentsOf: note, encoding: .utf8)
        #expect(saved.contains(draft + "拼") && !saved.contains("pin") && !document.modified)
    }

    @Test func tableSelectionCopiesRenderedText() throws {
        let editor = WorkspaceDocument().editor
        let source = "| 甲 | 乙 |\n| --- | --- |\n| `code` $x$ | ![示意图](missing.png) |\n| **重点** | [资料](url) |"
        let table = try #require(editor.applier.tables.layout(source: source, theme: editor.theme, available: 500,
                                                             images: editor.applier.images))
        #expect(table.text(in: .init((2, 1, 1), (1, 0, 2))) == "code $x$\t示意图\n重点\t资料")
        #expect(table.text(in: .init((1, 0, 4), (1, 0, 2))) == "od")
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
    private func inkReader(of view: NSView, force1x: Bool = false) throws -> (CGRect) -> (CGFloat, CGFloat)? {
        let bitmap: NSBitmapImageRep
        if force1x {
            // 在 Retina 屏幕上也按每点一个像素检查，超宽公式缩小后可能丢失笔画。
            bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(view.bounds.width)),
                pixelsHigh: Int(ceil(view.bounds.height)), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = view.bounds.size
        } else {
            bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        }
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

    @Test(.serialized, arguments: [false, true]) func displayMathFollowsTheColumn(force1x: Bool) async throws {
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
                    let ink = try inkReader(of: view, force1x: force1x)
                    let origin = view.textContainerOrigin
                    let right = origin.x + (view.textContainer?.size.width ?? 0)
                    let left = view.bounds.width - right  // 正文列在视图里居中
                    let label = "\(size) · \(document.mode) · \(width)"
                    let bounds = try starts.map { start in
                        let location = try #require(content.location(content.documentRange.location, offsetBy: start))
                        let fragment = try #require(layout.textLayoutFragment(for: location))
                        return try #require(ink(fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)), "\(label) · \(start)")
                    }
                    let edge = CGFloat(size) / 4
                    #expect(abs(bounds[0].0 + bounds[0].1 - left - right) < edge, "没有居中：\(label)")
                    halves.insert(Int((view.bounds.midX - bounds[1].0).rounded()))
                    #expect(abs(bounds[1].1 - right) < edge, "编号没有靠右：\(label)")
                    #expect(abs(bounds[2].0 - left) < edge && abs(bounds[2].1 - right) < edge,
                            "超宽公式没有铺满正文列：\(label) · \(bounds[2]) · \(left)...\(right)")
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
        app.defaults.set(true, forKey: "songti")
        var style = ReadingStyle.saved(from: app.defaults)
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
        ReadingStyle().save(to: app.defaults)
        #expect(ReadingStyle.saved(from: app.defaults) == ReadingStyle())
    }

    @Test func finderImageKeepsItsFormatAndOneWorkingLink() async throws {
        let folder = app.root.appendingPathComponent("books/wiki")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let note = folder.appendingPathComponent("笔记.md")
        let source = app.base.appendingPathComponent("图[二]%%\n示例.gif")
        let bytes = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw=="))
        try bytes.write(to: source)
        try Data().write(to: note)
        let browser = app.browser()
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
        let folder = app.root.appendingPathComponent("books/wiki")
        let outside = app.base.appendingPathComponent("outside")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let note = folder.appendingPathComponent("笔记.md")
        let attachments = folder.appendingPathComponent("attachments")
        try Data().write(to: note)
        let browser = app.browser()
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

        try Data("facet: 1\nid: renamed\n".utf8).write(to: app.root.appendingPathComponent("books/facet.yaml"))
        browser.editor.features.paste(image)
        #expect(try fm.contentsOfDirectory(atPath: attachments.path) == names)
        #expect(browser.editor.text == inserted)
    }

    @Test func editorPreferencesRespectOpenDocumentsAndEmptyNotes() throws {
        let folder = app.root.appendingPathComponent("books/wiki", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = folder.appendingPathComponent("资料.md")
        let blank = folder.appendingPathComponent("新笔记.md")
        try Data("# 资料".utf8).write(to: note)
        try Data().write(to: blank)
        app.defaults.set("preview", forKey: DefaultsKey.noteMode)
        let browser = app.browser()
        browser.openNote(note)
        #expect(!browser.editor.textView.isEditable && browser.editable)
        #expect(browser.newNoteFolder?.path == folder.path)
        browser.newNotesAtRoot = true
        #expect(browser.newNoteFolder?.path == folder.deletingLastPathComponent().path)
        browser.openNote(blank)
        #expect(browser.editor.textView.isEditable)
        app.defaults.set("source", forKey: DefaultsKey.noteMode)
        browser.openNote(note)
        #expect(!browser.editor.textView.isEditable)
        let reopened = app.browser()
        reopened.openNote(note)
        #expect(reopened.editor.textView.isEditable && reopened.active.mode == .source)
        // 在文档中选过的模式成为之后打开的默认模式，已打开的文档不变。
        let first = reopened.active
        reopened.openNote(blank)
        reopened.chooseMode(.preview)
        #expect(first.mode == .source && app.defaults.string(forKey: DefaultsKey.noteMode) == "preview")
        let next = app.browser()
        next.openNote(note)
        #expect(next.active.mode == .preview)
        #expect(reopened.newNotesAtRoot)
    }
}
