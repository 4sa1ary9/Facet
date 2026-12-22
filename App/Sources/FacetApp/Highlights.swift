import AppKit
import FacetCore
import struct FloCore.ChangeSet
import enum FloCore.RenderPlanner
import FloKit

extension WorkspaceDocument {
    func syncHighlights(_ study: Learning?, reloaded: Bool = false) {
        guard let path, pdf == nil else { return }
        let marks = study?.marks.filter { $0.value.path == path } ?? [:]
        var ranges = [UUID: NSRange]()
        for (id, mark) in marks {
            if !reloaded, highlights[id]?.anchor == mark.anchor {
                ranges[id] = highlightRanges[id]
            } else {
                ranges[id] = mark.anchor.locate(in: editor.text)
            }
        }
        highlights = marks
        if ranges != highlightRanges { highlightRanges = ranges }
        selection = editor.textView.selectedRange()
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
        if ranges != highlightRanges { highlightRanges = ranges }
    }

    func highlight(at span: NSRange) -> UUID? {
        highlightRanges.first { _, range in
            NSLocationInRange(span.location, range) && NSMaxRange(span) <= NSMaxRange(range)
        }?.key
    }

    func dismissHighlight() {
        highlightDelay?.cancel()
        highlightDelay = nil
        highlightButton = nil
    }

    func showHighlightButton() {
        dismissHighlight()
        guard mode != .source, !composing, !editor.editingTableCell else { return }
        let range = editor.textView.selectedRange()
        guard range.length > 0, editor.textView.selectedRanges.count == 1 else { return }
        highlightDelay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard let self, editor.textView.window?.isKeyWindow == true,
                  editor.textView.selectedRange() == range, !composing else { return }
            let view = editor.textView
            guard let rect = editor.segmentRects(range.location, NSMaxRange(range)).first(where: { $0.intersects(view.visibleRect) }) else { return }
            let r = view.convert(rect, to: editor.scrollView.contentView)
            let clip = editor.scrollView.contentView.bounds
            highlightButton = CGPoint(x: r.midX - clip.minX, y: r.minY - clip.minY - 21)
        }
    }

    // 使用阅读模式的局部渲染计划，让源码、实时和阅读选区得到相同的摘录。
    func captureHighlight(_ selection: NSRange, checkingFolds: Bool = true) throws -> Highlight.Anchor {
        let state = editor.state
        let doc = state.doc
        guard selection.length > 0, NSMaxRange(selection) <= doc.length else { throw FacetError("请选择要划线的文字。") }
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
        var replacements = [Int: (Int, String)]()
        for widget in plan.widgetsOverlapping(span.location, NSMaxRange(span))
            where widget.from < NSMaxRange(span) && widget.to > span.location {
            let text: String
            switch widget.kind {
            case .table, .image, .mermaid, .htmlBlock, .math(_, true), .wikiLink(_, true): throw unsupported
            case .math(_, false), .tab: text = doc.slice(widget.from, widget.to)
            case .wikiLink(let label, false), .emoji(let label), .dash(let label): text = label
            default: continue
            }
            span = NSUnionRange(span, NSRange(location: widget.from, length: widget.to - widget.from))
            replacements[widget.from] = (widget.to, text)
        }
        if checkingFolds && editor.folds.contains(where: { $0.from < NSMaxRange(span) && $0.to > span.location }) {
            throw unsupported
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
        let line = doc.lineAt(span.location).number - 1
        let headings = Markdown(editor.text, filename: file?.lastPathComponent ?? "").headings
        let heading = headings.last { $0.line <= line }?.path ?? []
        return try Highlight.Anchor(source: editor.text, range: span, text: String(decoding: units, as: UTF16.self), heading: heading)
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
        editor.onMouseSelection = { [weak tab] in tab?.showHighlightButton() }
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
        guard active === tab, isNote, let path, let studyModel, !tab.composing,
              !editor.editingTableCell, editor.textView.selectedRanges.count == 1 else { return }
        if let id = tab.highlight(at: range) {
            studyModel.changeHighlight(self, "移除划线") { try $0.removeHighlight(id) }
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
                try current.highlight(path, selection: expanded, ranges: tab.highlightRanges) { span in
                    try span == expanded ? anchor : tab.captureHighlight(span)
                }
            }
            // 收起选区露出底色，光标留在划线内，可用同一快捷键移除。
            if tab.highlight(at: expanded) != nil { editor.textView.setSelectedRange(NSRange(location: range.location, length: 0)) }
        } catch { message = error.localizedDescription }
    }

    func openHighlight(_ mark: Highlight) {
        guard let path = mark.path else { message = "文件未找到"; return }
        guard open(path, page: mark.page), mark.page == nil else { return }
        guard let span = active.highlightRanges[mark.id] else {
            message = "原文已改动，未找到这段划线"
            return
        }
        // 新打开的编辑器要等排版完成才能滚动到位。
        let tab = active
        DispatchQueue.main.async { [weak self] in
            if self?.active === tab { tab.editor.revealHighlight(span) }
        }
    }
}

extension TodayModel {
    func changeHighlight(_ browser: BrowserModel, _ name: String, _ change: (Learning) throws -> Void) {
        updateStudy(browser, name, change)
        browser.syncHighlights()
    }
}
