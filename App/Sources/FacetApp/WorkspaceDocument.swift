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
    @ObservationIgnored var outlineTask: Task<[Heading], Never>?
    let editor = EditorController(theme: EditorTheme(baseSize: 16, fontFamilies: [], foreground: .labelColor,
        headingColor: .labelColor, subheadingColor: .labelColor, background: .textBackgroundColor))

    func setMode(_ value: RenderPlanner.Mode) {
        guard mode != value, !editor.textView.hasMarkedText() else { return }
        editor.features.closeFind()
        editor.setMode(value)
        mode = value
        editor.textView.isEditable = editable && mode != .preview
    }
}
