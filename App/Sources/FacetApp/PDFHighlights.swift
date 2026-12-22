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

    func drawPDFHighlights(in view: PDFView) {
        guard let pdf else { return }
        var pages = [Int: IndexSet]()
        for (id, span) in highlightRanges {
            guard let page = highlights[id]?.page else { continue }
            pages[page, default: IndexSet()].insert(integersIn: span.location..<NSMaxRange(span))
        }
        // PDF 页面在深色模式下仍是白底。
        let color = NSColor.highlight(dark: false)
        var selections = [PDFSelection]()
        for (number, ranges) in pages {
            guard let page = pdf.page(at: number - 1) else { continue }
            for range in ranges.rangeView {
                guard let selection = page.selection(for: NSRange(range)) else { continue }
                selection.color = color
                selections.append(selection)
            }
        }
        // 查找使用 currentSelection，保留它的选中状态和导航位置。
        view.highlightedSelections = selections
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
            let top = view.isFlipped ? rect.minY : view.bounds.maxY - rect.maxY
            highlightButton = CGPoint(x: rect.midX, y: top - 21)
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
                                      selection: span, ranges: tab.highlightRanges) { range in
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

    // PDFKit 将鼠标事件交给内部文档视图。沿用它的原生菜单和复制操作。
    func pdfMouseDown(_ event: NSEvent, tab: WorkspaceDocument) -> Bool {
        guard let view = tab.pdfView, !tab.highlightControl.contains(event) else { return false }
        let point = view.convert(event.locationInWindow, from: nil)
        guard view.bounds.contains(point), let content = view.window?.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)), hit.isDescendant(of: view) else { return false }
        tab.pdfCaret = nil
        guard event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return false }
        if tab.pdfSelection == nil, let page = view.page(for: point, nearest: false), let pdf = tab.pdf {
            let offset = page.characterIndex(at: view.convert(point, to: page))
            if offset >= 0, offset != NSNotFound {
                tab.pdfCaret = tab.highlight(at: NSRange(location: offset, length: 0), page: pdf.index(for: page) + 1)
            }
        }
        guard tab.pdfSelection != nil || tab.pdfCaret != nil else { return false }
        let menu = (hit.menu(for: event) ?? view.menu(for: event))?.copy() as? NSMenu ?? NSMenu()
        let item = PDFHighlightItem(title: tab.selectedHighlight == nil ? "划线" : "移除划线",
                                    action: #selector(PDFHighlightItem.performAction), keyEquivalent: "")
        item.target = item
        item.browser = self
        item.tab = tab
        if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
        menu.insertItem(item, at: 0)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        return true
    }
}

private final class PDFHighlightItem: NSMenuItem {
    weak var browser: BrowserModel?
    weak var tab: WorkspaceDocument?
    @MainActor @objc func performAction() {
        if let tab { browser?.togglePDFHighlight(tab) }
    }
}
