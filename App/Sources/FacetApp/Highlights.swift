import AppKit
import FacetCore
import struct FloCore.ChangeSet
import class FloCore.EditorState
import struct FloCore.RenderPlan
import enum FloCore.RenderPlanner
import FloKit

extension Highlight.Color {
    var name: String {
        switch self {
        case .yellow: "黄色"
        case .green: "绿色"
        case .blue: "蓝色"
        case .pink: "粉色"
        case .purple: "紫色"
        }
    }

    func ink(dark: Bool, line: Bool) -> NSColor {
        let hex = switch self {
        case .yellow: dark ? "#D9B566" : "#E0A82E"
        case .green: dark ? "#93C47D" : "#6BAA55"
        case .blue: dark ? "#7FB0E0" : "#4A90D9"
        case .pink: dark ? "#E0919B" : "#D9667A"
        case .purple: dark ? "#B79AE0" : "#8E6CC9"
        }
        return NSColor(hex: hex).withAlphaComponent(line ? (dark ? 0.75 : 0.85) : (dark ? 0.15 : 0.20))
    }
}

struct HighlightPlacement {
    let id: UUID?
    let line: CGRect

    func frame(in size: CGSize) -> CGRect {
        let width: CGFloat = id == nil ? 88 : 304
        let x = max(6, min(size.width - width - 6, line.midX - width / 2))
        let y = line.minY >= 44 ? line.minY - 41 : line.maxY + 5
        return CGRect(x: x, y: y, width: width, height: 36)
    }
}

extension WorkspaceDocument {
    func syncHighlights(_ study: Learning?, reloaded: Bool = false) {
        guard let path else { return }
        let marks = study?.marks.filter { $0.value.path == path } ?? [:]
        var ranges = [UUID: NSRange]()
        for (id, mark) in marks {
            if !reloaded, highlights[id]?.anchor == mark.anchor {
                ranges[id] = highlightRanges[id]
            } else if let pdf {
                ranges[id] = mark.pdfRange(in: pdf)
            } else {
                ranges[id] = mark.anchor.locate(in: editor.text)
            }
        }
        highlights = marks
        if ranges != highlightRanges { highlightRanges = ranges }
        if let id = highlightButton?.id, ranges[id] == nil { dismissHighlight() }
        guard pdf == nil else {
            if let pdfCaret, ranges[pdfCaret] == nil { self.pdfCaret = nil }
            return
        }
        refreshTextHighlights()
        selection = editor.textView.selectedRange()
    }

    private func refreshTextHighlights() {
        var drawings = [UUID: TextHighlight]()
        for (id, range) in highlightRanges {
            guard let mark = highlights[id] else { continue }
            let line = mark.style == .underline
            drawings[id] = TextHighlight(range: range, underline: line, light: mark.color.ink(dark: false, line: line),
                                          dark: mark.color.ink(dark: true, line: line))
        }
        editor.textHighlights = drawings
    }

    func mapHighlights(_ changes: [ChangeSet]) {
        dismissHighlight()
        selection = editor.textView.selectedRange()
        guard !highlights.isEmpty else { return }
        var ranges = highlightRanges
        for change in changes where !change.isEmpty {
            for (id, span) in ranges {
                let start = change.mapPos(span.location, assoc: 1)
                let end = change.mapPos(NSMaxRange(span), assoc: -1)
                ranges[id] = start < end ? NSRange(location: start, length: end - start) : nil
            }
        }
        // 整段删除后仍保留摘录。撤销删除、剪切后粘贴时可以重新命中。
        if ranges.count < highlights.count {
            var inserted = 0
            for change in changes {
                change.iterChangedRanges { _, _, from, to in inserted = max(inserted, to - from) }
            }
            for (id, mark) in highlights where ranges[id] == nil {
                if highlightRanges[id] != nil || inserted >= mark.anchor.quote.utf16.count {
                    ranges[id] = mark.anchor.locate(in: editor.text)
                }
            }
        }
        if ranges != highlightRanges {
            highlightRanges = ranges
            refreshTextHighlights()
        }
    }

    func revealHighlight(_ id: UUID) {
        if pdf != nil { revealPDFHighlight(id) }
        else if let span = highlightRanges[id] { editor.revealHighlight(span) }
    }

    func highlight(at span: NSRange, page: Int? = nil) -> UUID? {
        highlightRanges.first { id, range in
            highlights[id]?.page == page && NSLocationInRange(span.location, range) && NSMaxRange(span) <= NSMaxRange(range)
        }?.key
    }

    func dismissHighlight() {
        highlightDelay?.cancel()
        highlightDelay = nil
        highlightButton = nil
    }

    // PDFKit 拖选时可能在内部处理 mouseUp，等松手再计时。
    static func waitAfterMouseUp(_ delay: Duration) async throws {
        while NSEvent.pressedMouseButtons & 1 != 0 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: delay)
    }

    func showHighlight(_ id: UUID, line: CGRect, rightClick: Bool) {
        dismissHighlight()
        guard pdf != nil || (mode != .source && !composing && !editor.editingTableCell) else { return }
        let placement = HighlightPlacement(id: id, line: line)
        if rightClick {
            highlightButton = placement
            return
        }
        highlightDelay = Task { [weak self] in
            // 不等满系统双击间隔，更慢的第二击由 PaneFocus 收起操作条。
            do { try await Self.waitAfterMouseUp(.milliseconds(220)) } catch { return }
            guard let self, highlightRanges[id] != nil, pdfSelection == nil,
                  (pdfView ?? editor.textView).window?.isKeyWindow == true else { return }
            if pdf != nil { pdfCaret = id }
            highlightButton = placement
        }
    }

    fileprivate func paneRect(_ rect: NSRect) -> CGRect {
        let clip = editor.scrollView.contentView
        return editor.textView.convert(rect, to: clip).offsetBy(dx: -clip.bounds.minX, dy: -clip.bounds.minY)
    }

    func showHighlightButton(multipleClick: Bool = false) {
        dismissHighlight()
        guard mode != .source, !composing, !editor.editingTableCell else { return }
        let range = editor.textView.selectedRange()
        guard range.length > 0, editor.textView.selectedRanges.count == 1 else { return }
        let id = highlight(at: range)
        guard !multipleClick || id == nil else { return }
        highlightDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, editor.textView.window?.isKeyWindow == true,
                  editor.textView.selectedRange() == range, !composing else { return }
            let view = editor.textView
            guard let rect = editor.segmentRects(range.location, NSMaxRange(range)).first(where: { $0.intersects(view.visibleRect) }) else { return }
            highlightButton = HighlightPlacement(id: id, line: paneRect(rect))
        }
    }

    // 使用阅读模式的局部渲染计划，让源码、实时和阅读选区得到相同的摘录。
    func captureHighlight(_ selection: NSRange, checkingFolds: Bool = true) throws -> Highlight.Anchor {
        let state = editor.state
        let doc = state.doc
        guard NSMaxRange(selection) <= doc.length, let selection = (editor.text as NSString).highlightSpan(selection) else {
            throw FacetError("请选择要划线的文字。")
        }
        let unsupported = FacetError("暂不支持在表格、图片和独立公式中划线")
        var span = selection
        var region = selection
        var blocked = false
        state.tree.iterate(from: span.location, to: NSMaxRange(span), enter: { node, depth in
            guard NSIntersectionRange(node.range, selection).length > 0 else { return false }
            if depth == 1 { region = NSUnionRange(region, node.range) }
            switch node.name {
            case "Table", "HTMLBlock", "HTMLTag", "Image": blocked = true
            case "Math", "Link", "Autolink":
                span = NSUnionRange(span, node.range)
            case "URL" where node.parent?.name != "Image": span = NSUnionRange(span, node.range)
            default: break
            }
            return !blocked
        })
        guard !blocked else { throw unsupported }
        let start = doc.lineAt(region.location).from
        let end = min(doc.length, doc.lineAt(NSMaxRange(region)).to + 1)
        let plan = RenderPlanner.plan(state, from: start, to: end, mode: .preview)
        guard let text = state.highlightText(&span, plan: plan) else { throw unsupported }
        if checkingFolds && editor.folds.contains(where: { $0.from < NSMaxRange(span) && $0.to > span.location }) {
            throw unsupported
        }
        let line = doc.lineAt(span.location).number - 1
        let headings = Markdown(editor.text, filename: file?.lastPathComponent ?? "").headings
        let heading = headings.last { $0.line <= line }?.path ?? []
        return try Highlight.Anchor(source: editor.text, range: span, text: text, heading: heading)
    }
}

extension NSString {
    // 拖选常带上段落间的换行，或停在英文单词中间。去掉首尾空白，补全单词。
    func highlightSpan(_ range: NSRange) -> NSRange? {
        let visible = CharacterSet.whitespacesAndNewlines.inverted
        let first = rangeOfCharacter(from: visible, range: range)
        guard first.location != NSNotFound else { return nil }
        let span = NSUnionRange(first, rangeOfCharacter(from: visible, options: .backwards, range: range))
        func joined(_ i: Int) -> Bool {
            i > 0 && i < length && [i - 1, i].allSatisfy { character(at: $0) < 128 && isalnum(Int32(character(at: $0))) != 0 }
        }
        var start = span.location
        var end = NSMaxRange(span)
        while joined(start) { start -= 1 }
        while joined(end) { end += 1 }
        return NSRange(location: start, length: end - start)
    }
}

private extension EditorState {
    func highlightText(_ span: inout NSRange, plan: RenderPlan, context: Bool = false) -> String? {
        var replacements = [Int: (Int, String)]()
        for widget in plan.widgetsOverlapping(span.location, NSMaxRange(span))
            where widget.from < NSMaxRange(span) && widget.to > span.location {
            let text: String
            switch widget.kind {
            case .table, .image, .mermaid, .htmlBlock, .math(_, true), .wikiLink(_, true):
                guard context else { return nil }
                text = "…"
            case .bullet where context: text = "• "
            case .math(_, false), .tab: text = doc.slice(widget.from, widget.to)
            case .wikiLink(let label, false), .emoji(let label), .dash(let label): text = label
            default: continue
            }
            span = NSUnionRange(span, NSRange(location: widget.from, length: widget.to - widget.from))
            replacements[widget.from] = (widget.to, text)
        }
        var units = [UInt16]()
        var pos = span.location
        while pos < NSMaxRange(span) {
            if let (end, text) = replacements[pos] {
                units.append(contentsOf: text.utf16)
                pos = end
            } else {
                if plan.style(at: pos).hidden == nil { units.append(doc.units[pos]) }
                pos += 1
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

extension BrowserModel {
    func configureHighlights(_ tab: WorkspaceDocument) {
        let editor = tab.editor
        editor.onTextChanges = { [weak tab] changes in tab?.mapHighlights(changes) }
        editor.onSelectionChanged = { [weak tab] state in
            tab?.dismissHighlight()
            let range = state.selection.main
            tab?.selection = NSRange(location: range.from, length: range.to - range.from)
        }
        editor.onMouseSelection = { [weak tab] in tab?.showHighlightButton(multipleClick: $0) }
        editor.onHighlightClick = { [weak tab] id, rect, rightClick in
            guard let tab else { return }
            tab.showHighlight(id, line: tab.paneRect(rect), rightClick: rightClick)
        }
        editor.readingMenu = { [weak self, weak tab] range, link, point in
            guard let self, let tab else { return NSMenu() }
            let view = tab.editor.textView
            let text = (view.string as NSString).substring(with: range)
            let menu = readingMenu(tab, text: text, range: range, point: point)
            if let link {
                menu.addItem(ClosureItem("打开链接") { tab.editor.onLinkClick?(link) })
                menu.addItem(ClosureItem("复制链接") {
                    switch link {
                    case .href(let url): NSPasteboard.general.copyText(url)
                    case .wiki(let target): NSPasteboard.general.copyText("[[" + target + "]]")
                    }
                })
                menu.addItem(.separator())
            }
            menu.addItem(ClosureItem("全选") { view.selectAll(nil) })
            return menu
        }
        editor.highlightAction = { [weak self, weak tab] range in
            guard let tab, range.location != NSNotFound else { return nil }
            let remove = tab.highlight(at: range) != nil
            guard remove || range.length > 0 else { return nil }
            return (remove ? "移除划线" : "划线", { [weak self, weak tab] in
                guard let self, let tab else { return }
                focus(tab)
                toggleHighlight(tab, range: range)
            })
        }
    }

    func readingMenu(_ tab: WorkspaceDocument, text: String, range: NSRange = NSRange(), point: NSPoint? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.allowsContextMenuPlugIns = false
        guard !text.isEmpty else { return menu }
        let term = text.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        let title = String(term.prefix(18)) + (term.count > 18 ? "…" : "")
        let existing = tab.selectedHighlight != nil
        let source = tab.pdf == nil && tab.mode == .source
        menu.addItem(ClosureItem(source && existing ? "移除划线" : "划线") { [weak self] in
            if !existing || source { self?.toggleHighlight(tab, range: range) }
            else if tab.pdf != nil { tab.showPDFHighlightButton() }
            else { tab.showHighlightButton() }
        })
        menu.addItem(ClosureItem("复制") {
            if let view = tab.pdfView { view.copy(nil) } else { tab.editor.textView.copy(nil) }
        })
        if !term.isEmpty {
            if let point {
                menu.addItem(ClosureItem("查询“\(title)”") {
                    tab.editor.textView.showDefinition(for: NSAttributedString(string: term), at: point)
                })
            }
            menu.addItem(ClosureItem("全文搜索“\(title)”") { [weak self] in
                self?.lastSearch = (term, tab.path ?? "", nil)
                self?.present(.fullText)
            })
        }
        if point != nil { menu.addItem(.separator()) }
        return menu
    }

    var highlightStyle: Highlight.Style {
        defaults.string(forKey: DefaultsKey.highlightStyle).flatMap(Highlight.Style.init(rawValue:)) ?? .highlight
    }

    var highlightColor: Highlight.Color {
        defaults.string(forKey: DefaultsKey.highlightColor).flatMap(Highlight.Color.init(rawValue:)) ?? .yellow
    }

    func formatHighlight(_ mark: Highlight, style: Highlight.Style? = nil, color: Highlight.Color? = nil) {
        guard let studyModel else { return }
        do {
            if (style ?? mark.style) != mark.style || (color ?? mark.color) != mark.color {
                try studyModel.updateStudy(index) { try $0.editHighlight(mark.id, style: style, color: color) }
                syncHighlights()
                if let error = studyModel.studyError { message = error }
            }
            if let style { defaults.set(style.rawValue, forKey: DefaultsKey.highlightStyle) }
            if let color { defaults.set(color.rawValue, forKey: DefaultsKey.highlightColor) }
        } catch { message = error.localizedDescription }
    }

    func syncHighlights() {
        for tab in documents { tab.syncHighlights(studyModel?.learning) }
    }

    func saveHighlights(_ tab: WorkspaceDocument) {
        guard !tab.highlights.isEmpty, let studyModel else { return }
        var edits = [(Highlight, Highlight.Anchor)]()
        var failure: Error?
        for (id, range) in tab.highlightRanges {
            guard let mark = tab.highlights[id],
                  tab.editor.state.doc.slice(range.location, NSMaxRange(range)) != mark.anchor.quote else { continue }
            do { edits.append((mark, try tab.captureHighlight(range, checkingFolds: false))) }
            catch { failure = error }
        }
        do {
            if !edits.isEmpty {
                try studyModel.updateStudy(index) { try $0.updateHighlights(edits) }
                syncHighlights()
            }
        } catch { failure = error }
        if let failure {
            tab.syncHighlights(studyModel.learning, reloaded: true)
            message = "笔记已保存，部分划线未能更新。\(failure.localizedDescription)"
        }
    }

    func toggleHighlight(_ tab: WorkspaceDocument, range: NSRange) {
        tab.dismissHighlight()
        if tab.pdf != nil { togglePDFHighlight(tab); return }
        guard active === tab, isNote, let path, let studyModel, !tab.composing,
              !editor.editingTableCell, editor.textView.selectedRanges.count == 1 else { return }
        if let id = tab.highlight(at: range) {
            studyModel.removeHighlight(id, browser: self)
            return
        }
        guard range.length > 0, range == editor.textView.selectedRange() else { return }
        if tab.modified { save() }
        guard !tab.modified, !tab.conflict else { return }
        do {
            let anchor = try tab.captureHighlight(range)
            let expanded = NSRange(location: anchor.offset, length: anchor.quote.utf16.count)
            studyModel.changeHighlight(self, "创建划线") { current in
                tab.syncHighlights(current)
                try current.highlight(path, selection: expanded, ranges: tab.highlightRanges,
                                      style: highlightStyle, color: highlightColor) { span in
                    try span == expanded ? anchor : tab.captureHighlight(span)
                }
            }
            // 收起选区露出底色，光标留在划线内，可用同一快捷键移除。
            if tab.highlight(at: expanded) != nil { editor.textView.setSelectedRange(NSRange(location: max(range.location, anchor.offset), length: 0)) }
        } catch { message = error.localizedDescription }
    }

    func openHighlight(_ mark: Highlight) {
        guard let path = mark.path else { message = "文件未找到"; return }
        let source = mark.paper.flatMap { studyModel?.learning?.plan.targets[$0] }
        guard open(path, page: mark.page, paperSource: source) else { return }
        // 新打开的文档要等视图排版完成才能滚动到位，由窗格出现后执行。
        if active.highlightRanges[mark.id] != nil { active.highlightJump = mark.id }
        else { message = "原文已改动，未找到这段划线" }
    }
}

extension TodayModel {
    func removeHighlight(_ id: UUID, browser: BrowserModel) {
        changeHighlight(browser, "移除划线") { try $0.removeHighlight(id) }
    }

    func changeHighlight(_ browser: BrowserModel, _ name: String, _ change: (Learning) throws -> Void) {
        browser.active.dismissHighlight()
        updateStudy(browser, name, change)
        browser.syncHighlights()
    }
}

extension Highlight {
    var currentOrOriginalPath: String { path ?? file }
    var locationText: String { page.map { "PDF · 第 \($0) 页" } ?? anchor.heading.last ?? "正文" }

    func context(before: Bool) -> String {
        let raw = before ? anchor.prefix : anchor.suffix
        let cut = before ? anchor.offset > raw.utf16.count : raw.count == Anchor.contextLength
        if page != nil {
            let text = Self.pdfText(raw)
            guard cut, !text.isEmpty else { return text }
            let whole = Self.wholeSentences(text, before: before, ends: /[。！？]|[.!?]\s/)
            return before ? "…" + whole : whole + "…"
        }
        // 从靠近摘录的一端读到表格、围栏或属性边界，避免把截断的块当成正文。
        let lines = raw.components(separatedBy: "\n")
        var kept = [String]()
        var stopped = false
        for line in before ? Array(lines.reversed()) : lines {
            let row = line.trimmingCharacters(in: .whitespaces)
            if row.hasPrefix("```") || row.hasPrefix("~~~") || row.hasPrefix("$$") || row == "---" ||
                row.hasPrefix("|") || row.hasSuffix("|") || row.contains(" | ") {
                stopped = true
                break
            }
            kept.append(line)
        }
        if before { kept.reverse() }
        var source = kept.joined(separator: "\n")
        if cut && !stopped {
            source = Self.wholeSentences(source, before: before, ends: /[\n。！？]/)
            // 只剩半句时，截断点可能落在链接目标或行内公式中。
            if before {
                source = source.replacing(/^[^\[\n]*\]\](?!\])|^[^\[\n]*\]\([^\n)]*\)/, with: "")
            } else {
                source = source.replacing(/\[\[?[^\]\n]*(?:\]\([^\)\n]*)?$/, with: "")
            }
            if !source.count(where: { $0 == "$" }).isMultiple(of: 2) {
                if before, let end = source.firstIndex(of: "$") { source.removeSubrange(...end) }
                if !before, let start = source.lastIndex(of: "$") { source.removeSubrange(start...) }
            }
        }
        let state = EditorState(source)
        var span = NSRange(location: 0, length: state.doc.length)
        let plan = RenderPlanner.plan(state, mode: .preview)
        // 摘录可能从加粗、代码或列表标记之后切开，留下不成对的标记。
        let text = (state.highlightText(&span, plan: plan, context: true) ?? "")
            .replacingOccurrences(of: "`|\\*\\*(?!\\w)|(?<!\\w)\\*\\*|•\\s*$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cut || stopped, !text.isEmpty else { return text }
        return before ? "…" + text : text + "…"
    }

    // 摘录与前后文之间原来的间隔。前后文已去掉列表、标题和强调标记，间隔也按去掉后的位置算。
    func gap(before: Bool) -> String {
        let raw = before ? anchor.prefix.replacing(/[*_`\[]+$/, with: "").replacing(/(?:[-*+>]|#{1,6})[ \t]+$/, with: "")
            : anchor.suffix.replacing(/^[*_`\]]+/, with: "")
        let space = before ? String(raw.reversed().prefix(while: \.isWhitespace)) : String(raw.prefix(while: \.isWhitespace))
        let lines = space.count { $0 == "\n" }
        if page == nil && lines > 0 { return String(repeating: "\n", count: min(2, lines)) }
        return space.isEmpty ? "" : " "
    }

    // 去掉被字数截断的半句，整段只有半句时保留。
    private static func wholeSentences(_ text: String, before: Bool, ends: Regex<Substring>) -> String {
        let ends = text.ranges(of: ends)
        guard let end = before ? ends.first : ends.last else { return text }
        let rest = before ? text[end.upperBound...] : text[..<end.upperBound]
        return rest.contains(where: \.isLetter) ? String(rest) : text
    }
}
