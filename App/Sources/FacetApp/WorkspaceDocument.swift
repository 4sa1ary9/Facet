import FacetCore
import FloKit
import PDFKit
import enum FloCore.RenderPlanner
import SwiftUI

// 标签只负责展示哪份文档。每份文档各自保留编辑器、草稿和阅读位置。
@Observable @MainActor
final class WorkspaceTab: Identifiable {
    let id = UUID()
    var current: WorkspaceDocument
    var documents: [WorkspaceDocument]
    var modified: Bool { documents.contains(where: \.modified) }

    init(_ document: WorkspaceDocument) {
        current = document
        documents = [document]
    }

    func contains(_ document: WorkspaceDocument) -> Bool {
        documents.contains { $0 === document }
    }
}

@Observable @MainActor
final class WorkspaceDocument: Identifiable {
    let id = UUID()
    var library: FacetCore.Library?
    var file: URL?
    @ObservationIgnored var reference: CFURL?
    var pdf: PDFDocument?
    @ObservationIgnored weak var pdfView: PDFView?
    var pdfSearch: PDFSearch?
    var pdfSelection: PDFSelection?
    var pdfCaret: UUID?
    var paperPath: String?
    var page = 1
    @ObservationIgnored var pdfModified: Date?

    func trackFile() {
        reference = file.flatMap { CFURLCreateFileReferenceURL(nil, $0 as CFURL, nil)?.takeRetainedValue() }
    }

    func relocate(to url: URL, in destination: FacetCore.Library) {
        library = destination
        file = url
        editor.workspaceRoot = destination.root.path
        editor.documentPath = url.path
        trackFile()
    }

    func loadPDF(_ url: URL) throws {
        let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if pdf != nil, let modified, pdfModified == modified { return }
        guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else {
            throw FacetError("无法读取 PDF，请检查文件或用默认应用打开。")
        }
        pdfSearch = nil
        pdfSelection = nil
        pdfCaret = nil
        highlightJump = nil
        highlights = [:]
        highlightRanges = [:]
        pdfModified = modified
        page = min(page, document.pageCount)
        pdf = document
    }
    var path: String? {
        guard let library, let file else { return nil }
        return library.id + "/" + file.path.dropFirst(library.root.path.count + 1)
    }
    var editable = false
    var roundTrips = false
    var usesCRLF = false

    var encodedText: Data {
        let text = usesCRLF ? editor.text.replacingOccurrences(of: "\n", with: "\r\n") : editor.text
        return Data(text.utf8)
    }

    func acceptSavedText(_ data: Data) {
        autosaveTask?.cancel()
        original = data
        savedUnits = editor.state.doc.units
        documentModified = false
        conflict = false
    }

    @ObservationIgnored var autosaveTask: Task<Void, Never>?
    var composing: Bool {
        editor.textView.hasMarkedText() || (editor.editingTableCell &&
            (editor.textView.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true)
    }

    var documentModified = false
    var cellModified = false
    var conflict = false
    var modified: Bool { documentModified || cellModified }
    var mode = RenderPlanner.Mode.live
    @ObservationIgnored var original = Data()
    @ObservationIgnored var savedUnits = [UInt16]()
    @ObservationIgnored var outlineTask: Task<(navigation: [Heading], headings: [Heading]), Never>?
    var textRevision = 0
    var highlightJump: UUID?
    @ObservationIgnored var highlights = [UUID: Highlight]()
    var highlightRanges = [UUID: NSRange]() {
        didSet {
            guard pdf == nil else { return }
            var characters = IndexSet()
            for range in highlightRanges.values { characters.insert(integersIn: range.location..<NSMaxRange(range)) }
            editor.highlightedCharacters = characters
        }
    }
    var selection = NSRange()
    var highlightButton: CGPoint?
    @ObservationIgnored var highlightDelay: Task<Void, Never>?
    let highlightControl = WorkspaceAnchor()
    var resumedReading = false
    var taskID: String? { didSet { selectedTaskID = nil } }
    var selectedTaskID: String?
    var readingLine = 0
    var findOpen = false
    var missingPart: Paper.Part?

    func scheduledTask(for path: String, in study: Learning) -> StudyTask? {
        // 切换本页任务后，菜单中仍可选回从另一文件进入的原题。
        if let selectedTaskID, let selected = study.scheduledTasks(for: path, taskID: taskID).first(where: { $0.id == selectedTaskID }) {
            return selected
        }
        return study.scheduledTask(for: path, taskID: taskID, line: readingLine)
    }

    func invalidateOutline() {
        outlineTask = nil
        textRevision += 1
    }

    var readingProgress: CGFloat? {
        let clip = editor.scrollView.contentView.bounds
        // FloKit 在文末另留 40% 窗高的滚动空间。
        guard clip.height > 0, let height = editor.textView.contentHeight(), height > clip.height else { return nil }
        return min(1, max(0, clip.minY / (height - clip.height)))
    }

    var hasReadingContent: Bool {
        // 文末操作依赖实时正文，FloKit 的文档本身不参与 SwiftUI 观察。
        _ = textRevision
        let doc = editor.state.doc
        var start = 1
        if doc.lines > 1, doc.line(1).text == "---",
           let end = (2...doc.lines).first(where: { doc.line($0).text == "---" }) {
            start = end + 1
        }
        var count = 0
        for line in start..<(doc.lines + 1) {
            for character in doc.line(line).text where !character.isWhitespace {
                count += 1
                if count == 50 { return true }
            }
        }
        return false
    }
    let editor = EditorController(theme: EditorTheme(baseSize: 16, fontFamilies: [], foreground: .labelColor,
        headingColor: .labelColor, subheadingColor: .labelColor, background: .textBackgroundColor))

    func setMode(_ value: RenderPlanner.Mode) {
        guard mode != value, !editor.textView.hasMarkedText() else { return }
        dismissHighlight()
        editor.features.closeFind()
        editor.setMode(value)
        mode = value
        editor.textView.isEditable = editable && mode != .preview
    }
}
