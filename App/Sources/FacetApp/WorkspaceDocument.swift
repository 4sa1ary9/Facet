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
    @ObservationIgnored weak var pdfView: ReadingPDFView?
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
        editor.reloadImages()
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

    var path: String? { file.flatMap { library?.documentPath(for: $0) } }
    private(set) var editable = false
    private(set) var mode = RenderPlanner.Mode.live
    private var roundTrips = false
    private var usesCRLF = false
    private var documentModified = false
    private var cellModified = false
    var conflict = false
    var modified: Bool { documentModified || cellModified }
    var composing: Bool { editor.textView.hasMarkedText() || editor.composingInCell }
    var hasPendingInput: Bool { editor.textView.hasMarkedText() || editor.editingTableCell }
    @ObservationIgnored private(set) var original = Data()
    @ObservationIgnored private var savedUnits = [UInt16]()
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored var onAutosave: ((WorkspaceDocument) -> Void)? {
        didSet { scheduleAutosave() }
    }

    init() {
        editor.features.onFindVisibilityChanged = { [weak self] in self?.findOpen = $0 }
        editor.onDocChanged = { [weak self] state in
            // 外部移动使文件变为只读后，表格或输入法仍可能提交最后一次编辑。
            guard let self, editable || conflict else { return }
            invalidateOutline()
            documentModified = state.doc.units != savedUnits
            scheduleAutosave()
        }
        editor.onTableCellModified = { [weak self] changed in
            guard let self else { return }
            cellModified = changed
            scheduleAutosave()
        }
    }

    func commitInput() -> Bool {
        guard !composing else { return false }
        editor.commitTableCell()
        return true
    }

    func updateEditingPermission(in workspace: URL) {
        if let file, let library {
            editable = roundTrips && library.allowsTextEditing(file, workspace: workspace)
        } else { editable = false }
        if !editable && (modified || hasPendingInput) { conflict = true }
        applyEditability()
    }

    private func applyEditability() {
        let enabled = editable && mode != .preview
        if editor.textView.isEditable != enabled { editor.textView.isEditable = enabled }
    }

    func loadText(_ data: Data, foldProperties: Bool, in workspace: URL) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw FacetError("无法按 UTF-8 读取笔记。") }
        editor.features.closeFind()
        invalidateOutline()
        usesCRLF = text.contains("\r\n")
        editor.load(usesCRLF ? text.replacingOccurrences(of: "\r\n", with: "\n") : text, foldProperties: foldProperties)
        acceptSavedText(data)
        dismissHighlight()
        // FloKit 会归一化换行，只允许原文可逐字节往返的文件进入编辑。
        roundTrips = data == encodedText
        updateEditingPermission(in: workspace)
    }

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

    func saveChanges(in workspace: URL) throws -> Bool {
        guard let file, let library, editable, modified else { return false }
        autosaveTask?.cancel()
        do {
            let data = encodedText
            // 文件事件可能还没送达，保存时按磁盘上的最新清单核对权限。
            try Workspace(workspace).saveNote(data, at: file, in: library, replacing: original)
            trackFile()
            acceptSavedText(data)
            return true
        } catch {
            // 误改记录属性不是磁盘冲突，改回后应继续自动保存。
            conflict = !(error is RecordHeaderError)
            throw error
        }
    }

    private var needsAutosave: Bool { editable && documentModified && !cellModified && !conflict }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        guard onAutosave != nil, needsAutosave else { return }
        // 从编辑时刻计时，主线程排队不应再延长两秒。
        let delay = Duration.seconds(2)
        let deadline = ContinuousClock.now + delay
        autosaveTask = Task { [weak self] in
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                // 输入法取消组字时不一定再发正文变更通知。
                while self?.composing == true { try await Task.sleep(for: delay) }
            } catch { return }
            if !Task.isCancelled { self?.autosaveIfNeeded() }
        }
    }

    func autosaveIfNeeded() {
        if needsAutosave && !hasPendingInput { onAutosave?(self) }
    }

    @ObservationIgnored var outlineTask: Task<(navigation: [Heading], headings: [Heading]), Never>?
    var textRevision = 0
    var highlightJump: UUID?
    var highlights = [UUID: Highlight]()
    var highlightRanges = [UUID: NSRange]()
    var selection = NSRange()
    var highlightButton: HighlightPlacement?
    @ObservationIgnored var highlightDelay: Task<Void, Never>?
    let highlightControl = WorkspaceAnchor()
    var completionPanel: TaskCompletion.Panel?
    let completionControl = WorkspaceAnchor()
    var resumedReading = false
    var taskID: String? { didSet { selectedTaskID = nil; completionPanel = nil } }
    var selectedTaskID: String?
    var readingLine = 0
    var findOpen = false
    var missingPart: Paper.Part?

    func scheduledTask(for path: String, in study: Learning) -> StudyTask? {
        study.scheduledTask(for: path, selectedID: selectedTaskID, taskID: taskID, line: readingLine)
    }

    private func invalidateOutline() {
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
        guard mode != value, !composing else { return }
        dismissHighlight()
        editor.features.closeFind()
        editor.setMode(value)
        mode = value
        applyEditability()
    }
}
