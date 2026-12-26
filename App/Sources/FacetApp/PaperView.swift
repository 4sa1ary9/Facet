import FacetCore
import PDFKit
import SwiftUI

struct PaperSwitcher: View {
    let paper: Paper
    let tab: WorkspaceTab
    let model: BrowserModel
    let dismiss: () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            options.fixedSize(horizontal: false, vertical: true)
            ScrollView { options }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.separator.opacity(0.6)) }
        .shadow(color: .black.opacity(0.13), radius: 9, y: 4)
    }

    private var options: some View {
        let writable = model.canCreatePart(of: paper)
        return VStack(spacing: 2) {
            ForEach(Paper.Part.allCases, id: \.self) { part in
                let files = paper.paths(for: part)
                if files.isEmpty {
                    PaperOption(part: part, name: part.rawValue, selected: tab.current.missingPart == part, missing: true, writable: writable) {
                        dismiss()
                        if part == .pdf { importPDF() }
                        else { model.previewMissingPart(part, in: tab) }
                    }
                } else {
                    ForEach(files, id: \.self) { path in
                        let name = files.count > 1 ? "PDF · " + (path as NSString).lastPathComponent : part.rawValue
                        PaperOption(part: part, name: name, selected: tab.current.missingPart == nil && model.displays(path, in: tab.current)) {
                            dismiss()
                            model.selectPart(path, in: tab)
                        }
                    }
                }
            }
        }
    }

    private func importPDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.message = "选择一份 PDF，复制到论文目录并命名为 paper.pdf。"
        panel.prompt = "导入"
        guard panel.runModal() == .OK, let pdf = panel.url else { return }
        do { try model.createPart(.pdf, in: tab, importing: pdf) }
        catch { model.message = error.localizedDescription }
    }
}

struct MissingPaperPart: View {
    let part: Paper.Part
    let paper: Paper
    let tab: WorkspaceTab
    let model: BrowserModel

    var body: some View {
        ContentUnavailableView {
            Label("暂无" + part.rawValue, systemImage: part == .original ? "text.document" : "lightbulb")
        } description: {
            Text(paper.title)
        } actions: {
            if model.canCreatePart(of: paper) {
                Button("新建" + part.rawValue) {
                    do { try model.createPart(part, in: tab) }
                    catch { model.message = error.localizedDescription }
                }
            } else {
                Text("论文目录只读，无法新建文件。").foregroundStyle(.secondary)
            }
        }
    }
}

private struct PaperOption: View {
    let part: Paper.Part
    let name: String
    let selected: Bool
    var missing = false
    var writable = true
    let action: () -> Void
    @State private var hovering = false

    private var symbol: String {
        switch part {
        case .note: "doc.text"
        case .original: "text.document"
        case .understanding: "lightbulb"
        case .pdf: "doc.richtext"
        }
    }

    var body: some View {
        let hint = part != .pdf ? "暂无" + part.rawValue : writable ? "导入 PDF" : "目录只读"
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 16)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                } else if missing {
                    if hovering { Text(hint).interfaceFont(.callout) }
                    else if writable && part == .pdf { Image(systemName: "plus").interfaceFont(.caption) }
                }
            }
            .foregroundStyle(missing ? .secondary : .primary)
            .padding(.horizontal, 9).frame(height: 29)
            .background(.tint.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 6))
            .background(.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!writable && part == .pdf)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(missing ? hint : "")
        .onHover { hovering = $0 }
        .pointerStyle(writable || part != .pdf ? .link : .default)
    }
}

struct PaperComparison: View {
    let paper: Paper
    let tab: WorkspaceDocument
    let model: BrowserModel

    var body: some View {
        Menu("分屏对照", systemImage: "rectangle.split.2x1") {
            ForEach(Paper.Part.allCases, id: \.self) { part in
                ForEach(paper.paths(for: part).filter { !model.displays($0, in: tab) }, id: \.self) { target in
                    Button(part == .pdf ? (target as NSString).lastPathComponent : part.rawValue) {
                        model.focus(tab)
                        model.openBeside(target)
                    }
                }
            }
        }
        .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("在右侧分屏对照")
        .buttonStyle(.quiet).controlSize(.small)
    }
}

final class ReadingPDFView: PDFView {
    private struct Mark: Equatable {
        let page: Int
        let range: NSRange
        let style: Highlight.Style
        let color: Highlight.Color
    }

    private var marks = [UUID: Mark]()
    typealias Underlines = [PDFPage: [(id: UUID, rect: CGRect, color: NSColor)]]
    // PDFKit 在后台线程分块绘制页面，绘制和主线程共用这份数据，所以加锁。
    private let lock = NSLock()
    nonisolated(unsafe) private var lines = Underlines()
    nonisolated var underlines: Underlines { lock.withLock { lines } }
    var multipleClick = false

    func show(_ pdf: PDFDocument, highlightsFrom tab: WorkspaceDocument) {
        let replaced = document !== pdf
        if replaced { document = pdf }
        var drawings = [UUID: Mark]()
        for (id, range) in tab.highlightRanges {
            guard let mark = tab.highlights[id], let page = mark.page else { continue }
            drawings[id] = .init(page: page, range: range, style: mark.style, color: mark.color)
        }
        guard replaced || drawings != marks else { return }
        marks = drawings
        var next = Underlines()
        var selections = [PDFSelection]()
        for (id, mark) in drawings {
            guard let page = pdf.page(at: mark.page - 1), let selection = page.selection(for: mark.range) else { continue }
            // PDF 页面在深色模式下仍是白底。
            let color = mark.color.ink(dark: false, line: mark.style == .underline)
            if mark.style == .underline {
                for line in selection.selectionsByLine() {
                    next[page, default: []].append((id, line.bounds(for: page), color))
                }
            } else {
                selection.color = color
                selections.append(selection)
            }
        }
        // 后台绘制只能看到完整的一批下划线。
        lock.withLock { lines = next }
        // 查找使用 currentSelection，保留它的选中状态和导航位置。
        highlightedSelections = selections
        // annotationsChanged(on:) 不会重绘没有注释的页面。
        needsDisplay = true
    }

    nonisolated override func draw(_ page: PDFPage, to context: CGContext) {
        // 父类实现可在后台线程调用，只是 SDK 随 NSView 标成了主线程。
        nonisolated(unsafe) let page = page, context = context
        let draw: @MainActor () -> Void = { super.draw(page, to: context) }
        withoutActuallyEscaping(draw) { unsafeBitCast($0, to: (() -> Void).self)() }
        guard let lines = underlines[page] else { return }
        context.saveGState()
        page.transform(context, for: .cropBox)
        for (_, rect, color) in lines {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: rect.minX, y: rect.minY - 1, width: rect.width, height: 1))
        }
        context.restoreGState()
    }

    func paneRect(_ rect: CGRect) -> CGRect {
        let top = isFlipped ? rect.minY - bounds.minY : bounds.maxY - rect.maxY
        return CGRect(x: rect.minX - bounds.minX, y: top, width: rect.width, height: rect.height)
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) {
        if area.isSubset(of: [.pageArea, .textArea]) {
            NSCursor.arrow.set()
        } else {
            super.setCursorFor(area)
        }
    }
}

struct PaperPDF: NSViewRepresentable {
    let document: PDFDocument
    let tab: WorkspaceDocument

    func makeNSView(context: Context) -> ReadingPDFView {
        let view = ReadingPDFView()
        tab.pdfView = view
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed),
                                                name: .PDFViewPageChanged, object: view)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.selected),
                                                name: .PDFViewSelectionChanged, object: view)
        return view
    }

    func updateNSView(_ view: ReadingPDFView, context: Context) {
        let page = tab.page
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        view.show(document, highlightsFrom: tab)
        guard let target = document.page(at: page - 1), view.currentPage !== target else { return }
        view.go(to: target)
    }

    func makeCoordinator() -> Coordinator { Coordinator(tab) }

    static func dismantleNSView(_ view: ReadingPDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        if coordinator.tab.pdfView === view {
            coordinator.tab.pdfSelection = nil
            coordinator.tab.pdfView = nil
        }
    }

    @MainActor final class Coordinator: NSObject {
        let tab: WorkspaceDocument
        var updating = false
        init(_ tab: WorkspaceDocument) { self.tab = tab }

        @objc func selected(_ event: Notification) {
            guard !updating, let view = event.object as? PDFView, view === tab.pdfView else { return }
            // 单击也会收到空选区，可能晚于操作条出现，不能让它收起操作条。点别处由 PaneFocus 收起。
            guard let selection = view.currentSelection, selection.string?.isEmpty == false else {
                tab.pdfSelection = nil
                return
            }
            tab.pdfSelection = selection
            tab.pdfCaret = nil
            tab.dismissHighlight()
            if let type = NSApp.currentEvent?.type, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(type),
               tab.pdfView?.multipleClick != true || tab.selectedHighlight == nil {
                tab.showPDFHighlightButton()
            }
        }

        @objc func changed(_ event: Notification) {
            guard !updating, let view = event.object as? PDFView, let page = view.currentPage,
                  let document = view.document, document === tab.pdf else { return }
            let index = document.index(for: page)
            if index < document.pageCount { tab.page = index + 1 }
        }
    }
}

struct PDFPageControl: View {
    let tab: WorkspaceDocument
    let count: Int
    @State private var input = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 4) {
            TextField("页码", text: $input)
                .multilineTextAlignment(.trailing).inputField().frame(width: 56)
                .accessibilityLabel("页码").focused($editing)
                .onSubmit {
                    if let page = Int(input), (1...count).contains(page) { tab.page = page }
                    else { NSSound.beep() }
                    editing = false
                }
                .onChange(of: editing) { if !editing { input = String(tab.page) } }
                .onChange(of: tab.page, initial: true) { input = String(tab.page) }
            Text("/ \(count)").monospacedDigit()
            HStack(spacing: 8) {
                turn("上一页", "chevron.up", by: -1)
                turn("下一页", "chevron.down", by: 1)
            }
        }.fixedSize().controlSize(.small)
    }

    private func turn(_ title: String, _ symbol: String, by step: Int) -> some View {
        Button { tab.page += step } label: {
            Image(systemName: symbol).frame(width: 16, height: 16)
        }
        .buttonStyle(.quiet).buttonRepeatBehavior(.enabled)
        .disabled(!(1...count).contains(tab.page + step)).help(title).accessibilityLabel(title)
    }
}

@MainActor @Observable
final class PDFSearch {
    var focusID = 0
    var query = ""
    var searching = false
    var matches = [PDFSelection]()
    var selected = 0

    func move(backwards: Bool, in view: PDFView?) {
        guard !matches.isEmpty else { return }
        selected = (selected + (backwards ? -1 : 1) + matches.count) % matches.count
        highlight(in: view)
    }

    func highlight(in view: PDFView?) {
        view?.currentSelection = matches[selected]
        view?.scrollSelectionToVisible(nil)
    }
}

struct PDFFindBar: View {
    @Bindable var search: PDFSearch
    let tab: WorkspaceDocument
    let document: PDFDocument
    @FocusState private var focused: Bool
    @State private var pending = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("在 PDF 中查找", text: $search.query).textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { search.move(backwards: false, in: tab.pdfView) }
                .onExitCommand { tab.pdfSearch = nil }
            if pending || search.searching { ProgressView().controlSize(.small) }
            if !search.matches.isEmpty {
                Text("\(search.selected + 1) / \(search.matches.count)").monospacedDigit()
            } else if !pending && !search.searching && !search.query.isEmpty { Text("未找到结果").foregroundStyle(.secondary) }
            Button("上一个", systemImage: "chevron.up") { search.move(backwards: true, in: tab.pdfView) }
                .disabled(search.matches.isEmpty)
            Button("下一个", systemImage: "chevron.down") { search.move(backwards: false, in: tab.pdfView) }
                .disabled(search.matches.isEmpty)
            Button("关闭查找", systemImage: "xmark") { tab.pdfSearch = nil }
        }
        .buttonStyle(.quiet).labelStyle(.iconOnly)
        .padding(.horizontal, 14).frame(maxWidth: 560, minHeight: 50)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        // 等输入框加入窗口再聚焦，否则焦点会落到侧栏的搜索框。
        .task(id: search.focusID) { focused = true }
        .task(id: search.query) {
            reset()
            guard !search.query.isEmpty else { return }
            pending = true
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            pending = false
            search.searching = true
            document.beginFindString(search.query, withOptions: .caseInsensitive)
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFDocumentDidFindMatch, object: document)
            .receive(on: RunLoop.main)) { event in
            guard search.searching, let match = event.userInfo?[PDFDocumentFoundSelectionKey] as? PDFSelection else { return }
            search.matches.append(match)
            if search.matches.count == 1 { search.highlight(in: tab.pdfView) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .PDFDocumentDidEndFind, object: document)
            .receive(on: RunLoop.main)) { _ in
            if !document.isFinding { search.searching = false }
        }
        .onDisappear {
            reset()
            if tab.pdfSearch === search { tab.pdfSearch = nil }
        }
    }

    private func reset() {
        pending = false
        search.searching = false
        if document.isFinding { document.cancelFindString() }
        tab.pdfView?.currentSelection = nil
        search.matches.removeAll()
        search.selected = 0
    }
}
