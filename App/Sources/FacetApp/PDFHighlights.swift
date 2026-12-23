import FacetCore
import FloKit
import PDFKit

extension Highlight {
    static func pdfText(_ source: String) -> String {
        source.replacing(/([A-Za-z])[-‐]\h*\R\h*(?=[A-Za-z])/) { String($0.1) }
            .replacing(/(\p{Han})\h*\R\h*(?=\p{Han})/) { String($0.1) }
            .replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    }

    func pdfRange(in document: PDFDocument) -> NSRange? {
        guard let page, page > 0, page <= document.pageCount,
              let text = document.page(at: page - 1)?.string else { return nil }
        return anchor.locate(in: text, pdf: true)
    }
}

extension PDFSelection {
    func highlightRange(in document: PDFDocument) throws -> (page: Int, range: NSRange) {
        guard pages.count == 1, let page = pages.first else { throw FacetError("暂不支持跨页划线") }
        guard page.document === document, numberOfTextRanges(on: page) == 1 else {
            throw FacetError("请选择同一页内的连续文字。")
        }
        let span = range(at: 0, on: page)
        guard span.location != NSNotFound, span.length > 0 else { throw FacetError("请选择要划线的文字。") }
        return (document.index(for: page) + 1, span)
    }
}

extension WorkspaceDocument {
    var selectedHighlight: UUID? {
        guard let pdf else { return highlight(at: selection) }
        guard let pdfSelection else { return pdfCaret }
        guard let span = try? pdfSelection.highlightRange(in: pdf) else { return nil }
        return highlight(at: span.range, page: span.page)
    }

    func drawPDFHighlights(in view: ReadingPDFView, replaced: Bool = false) {
        guard let pdf else { return }
        var drawings = [UUID: ReadingPDFView.Mark]()
        for (id, range) in highlightRanges {
            guard let mark = highlights[id], let page = mark.page else { continue }
            drawings[id] = .init(page: page, range: range, style: mark.style, color: mark.color)
        }
        guard replaced || drawings != view.marks else { return }
        view.marks = drawings
        view.underlines.removeAll()
        var selections = [PDFSelection]()
        for (id, mark) in drawings {
            guard let page = pdf.page(at: mark.page - 1), let selection = page.selection(for: mark.range) else { continue }
            // PDF 页面在深色模式下仍是白底。
            let color = mark.color.ink(dark: false, line: mark.style == .underline)
            if mark.style == .underline {
                for line in selection.selectionsByLine() {
                    view.underlines[page, default: []].append((id, line.bounds(for: page), color))
                }
            } else {
                selection.color = color
                selections.append(selection)
            }
        }
        // 查找使用 currentSelection，保留它的选中状态和导航位置。
        view.highlightedSelections = selections
        // annotationsChanged(on:) 不会重绘没有注释的页面。
        view.needsDisplay = true
    }

    func showPDFHighlightButton() {
        dismissHighlight()
        guard let view = pdfView, let selection = view.currentSelection, let page = selection.pages.first else { return }
        highlightDelay = Task { [weak self, weak view] in
            do {
                // PDFKit 拖选时可能在内部处理 mouseUp。
                while NSEvent.pressedMouseButtons & 1 != 0 { try await Task.sleep(for: .milliseconds(20)) }
                try await Task.sleep(for: .milliseconds(120))
            } catch { return }
            guard let self, let view, view.window?.isKeyWindow == true, view.currentSelection === selection else { return }
            // 点按表格单元格等也会产生选区，但没有可定位的文字。
            guard let bounds = selection.selectionsByLine().map({ $0.bounds(for: page) }).first(where: { !$0.isEmpty }) else { return }
            let rect = view.convert(bounds, from: page)
            guard rect.intersects(view.bounds) else { return }
            highlightButton = HighlightPlacement(id: selectedHighlight, line: view.paneRect(rect))
        }
    }

    func revealPDFHighlight(_ id: UUID) {
        guard let view = pdfView, let number = highlights[id]?.page, let page = pdf?.page(at: number - 1),
              let range = highlightRanges[id], let selection = page.selection(for: range) else { return }
        view.layoutDocumentView()
        view.clearSelection()
        pdfCaret = id
        let first = selection.selectionsByLine().first ?? selection
        let rect = first.bounds(for: page)
        if !view.bounds.contains(view.convert(rect, from: page)), view.scaleFactor > 0 {
            let y = rect.maxY + view.bounds.height / (3 * view.scaleFactor)
            view.go(to: PDFDestination(page: page, at: CGPoint(x: page.bounds(for: view.displayBox).minX, y: y)))
        }
    }
}

extension BrowserModel {
    func togglePDFHighlight(_ tab: WorkspaceDocument) {
        guard active === tab, let pdf = tab.pdf, let path, let studyModel else { return }
        if let id = tab.selectedHighlight {
            studyModel.changeHighlight(self, "移除划线") { try $0.removeHighlight(id) }
            return
        }
        guard let selection = tab.pdfSelection else { return }
        do {
            let (number, selected) = try selection.highlightRange(in: pdf)
            guard let source = pdf.page(at: number - 1)?.string, let span = (source as NSString).highlightSpan(selected) else {
                throw FacetError("请选择要划线的文字。")
            }
            studyModel.changeHighlight(self, "创建划线") { current in
                tab.syncHighlights(current)
                try current.highlight(path, page: number, paper: paper(for: tab)?.path,
                                      selection: span, ranges: tab.highlightRanges,
                                      style: highlightStyle, color: highlightColor) { range in
                    guard let indices = Range(range, in: source) else { throw FacetError("请选择要划线的文字。") }
                    return try Highlight.Anchor(source: source, range: range, text: Highlight.pdfText(String(source[indices])), heading: [])
                }
            }
            if let id = tab.highlight(at: span, page: number) {
                tab.pdfView?.clearSelection()
                tab.pdfSelection = nil
                tab.pdfCaret = id
            }
        } catch { message = error.localizedDescription }
    }

    // PDFKit 的内部文档视图接收鼠标事件，保留原生选区、链接和翻页操作。
    func pdfMouseDown(_ event: NSEvent, tab: WorkspaceDocument) -> Bool {
        guard let view = tab.pdfView, !tab.highlightControl.contains(event) else { return false }
        let point = view.convert(event.locationInWindow, from: nil)
        guard view.bounds.contains(point), let content = view.window?.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)), hit.isDescendant(of: view) else { return false }
        tab.pdfCaret = nil
        let right = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
        view.multipleClick = !right && event.clickCount > 1
        if right, let text = tab.pdfSelection?.string, !text.isEmpty {
            let menu = readingMenu(tab, text: text)
            NSMenu.popUpContextMenu(menu, with: event, for: view)
            return true
        }
        guard !view.multipleClick, !event.modifierFlags.contains(.shift),
              !view.areaOfInterest(for: point).contains(.linkArea),
              let page = view.page(for: point, nearest: false), let pdf = tab.pdf else { return false }
        let location = view.convert(point, to: page)
        let id: UUID
        let rect: CGRect
        if let line = view.underlines[page]?.first(where: { $0.rect.insetBy(dx: 0, dy: -1).contains(location) }) {
            id = line.id
            rect = view.convert(line.rect, from: page)
        } else {
            let offset = page.characterIndex(at: location)
            guard offset >= 0, offset < page.numberOfCharacters, page.characterBounds(at: offset).contains(location),
                  let mark = tab.highlight(at: NSRange(location: offset, length: 0), page: pdf.index(for: page) + 1) else { return false }
            id = mark
            rect = view.convert(page.characterBounds(at: offset), from: page)
        }
        let line = CGRect(x: point.x, y: rect.minY, width: 0, height: rect.height)
        if right { tab.pdfCaret = id }
        tab.showHighlight(id, line: view.paneRect(line), rightClick: right)
        return right
    }
}
