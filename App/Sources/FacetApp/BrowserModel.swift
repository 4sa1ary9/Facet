import FacetCore
import FloKit
import PDFKit
import enum FloCore.WikiLinks
import enum FloCore.RenderPlanner
import SwiftUI

// 标签只负责展示哪份文档。每份文档各自保留编辑器、草稿和阅读位置。
@Observable @MainActor
final class WorkspaceTab: Identifiable {
    let id = UUID()
    fileprivate(set) var current: WorkspaceDocument
    fileprivate(set) var documents: [WorkspaceDocument]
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
    fileprivate(set) var paperPath: String?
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
        original = data
        savedUnits = editor.state.doc.units
        documentModified = false
        conflict = false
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

@Observable @MainActor
final class BrowserModel {
    private(set) var libraries: [FacetCore.Library] = []
    private(set) var tabs: [WorkspaceTab]
    private(set) var activeTab: WorkspaceTab
    private var companionTab: WorkspaceTab?
    private var documents: [WorkspaceDocument] { tabs.flatMap(\.documents) }
    var active: WorkspaceDocument { activeTab.current }
    var companion: WorkspaceDocument? { companionTab?.current }
    private(set) var activeOnRight = false
    var left: WorkspaceDocument { activeOnRight ? companion ?? active : active }
    var right: WorkspaceDocument? { activeOnRight ? active : companion }
    var library: FacetCore.Library? { active.library }
    var file: URL? { active.file }
    var path: String? { active.path }
    var isNote: Bool { file != nil && active.pdf == nil }
    var editable: Bool { active.editable }
    var modified: Bool { active.modified }
    var editor: EditorController { active.editor }
    private(set) var refreshing = false
    private(set) var revision = 0
    private(set) var studyRevision = 0
    private(set) var papers = [Paper]()
    private(set) var destinations = [LinkDestination]()
    private(set) var backlinks = [FacetCore.Index.Reference]()

    func outline() async -> [Heading] {
        guard let path else { return [] }
        if let outlineTask = active.outlineTask { return await outlineTask.value }
        // 使用编辑器中的正文，包含尚未保存的标题。筛选和再次打开大纲共用同一次解析。
        let task = Task.detached(priority: .userInitiated) { [text = editor.text] in
            Markdown(text, filename: path).navigation
        }
        active.outlineTask = task
        return await task.value
    }
    var message: String?
    let root: URL
    private let databaseURL: URL?
    private let defaults: UserDefaults
    private(set) var recent = [String]()
    private(set) var readingLines = [String: Int]()
    private var pdfPages = [String: Int]()
    var expanded = Set<String>()
    private var recentKey: String { "recent:" + root.path }
    private var readingKey: String { "reading:" + root.path }
    private var pdfKey: String { "pdfPages:" + root.path }
    var reading: ReadingStyle {
        didSet { if reading != oldValue { reading.save(to: defaults) } }
    }

    func resizeText(by step: Int) {
        guard !editor.textView.hasMarkedText() else { return }
        let sizes = ReadingStyle.sizes
        reading.size = step == 0 ? ReadingStyle().size : min(sizes.upperBound, max(sizes.lowerBound, reading.size + step))
    }

    func rememberReadingLine() {
        for tab in documents where tab !== active && tab.file != nil { rememberReadingLine(tab) }
        rememberReadingLine(active)
    }

    private func rememberReadingLine(_ tab: WorkspaceDocument) {
        guard let path = tab.path else { return }
        if tab.pdf != nil {
            pdfPages[path] = tab.page > 1 ? tab.page : nil
            if let paper = tab.paperPath {
                pdfPages[path + "|" + paper] = tab.page
            }
            defaults.set(pdfPages, forKey: pdfKey)
            return
        }
        guard recent.contains(path), !tab.modified else { return }
        let line = tab.editor.readingLine
        readingLines[path] = line > 0 ? line : nil
        defaults.set(readingLines, forKey: readingKey)
    }

    func resume(_ path: String, line: Int? = nil) {
        if let line {
            open(path, line: line)
            return
        }
        if let tab = documents.first(where: { $0.path == path && $0.pdf == nil }) {
            showDocument(tab)
            return
        }
        guard open(path), let line = readingLines[path] else { return }
        // 首次从首页打开时，等窗口结束布局再定位，避免初始滚动覆盖阅读位置。
        DispatchQueue.main.async { [active] in
            guard self.active === active else { return }
            active.editor.revealLine(line)
        }
    }
    private(set) var notes = [String: LinkDestination]()
    var newNotesAtRoot: Bool {
        didSet { defaults.set(newNotesAtRoot, forKey: DefaultsKey.newNotesAtRoot) }
    }
    enum Panel { case agent, dashboard }
    var rightPanel: Panel?
    var windowWidth: CGFloat = 0
    var sidebarVisible: Bool {
        didSet { defaults.set(sidebarVisible, forKey: DefaultsKey.sidebarVisible) }
    }
    var section = StudySection.files
    var focusOnly = false
    private(set) var favorites = Set<String>()

    func toggleFavorite(_ id: String) {
        do {
            let workspace = try Workspace(root)
            let updated = try workspace.focus().symmetricDifference([id])
            try workspace.saveFocus(updated)
            favorites = updated
        } catch { message = error.localizedDescription }
    }
    private(set) var picker: PickerMode?
    @ObservationIgnored var composerSelection: NSRange?
    @ObservationIgnored var lastSearch: (term: String, path: String, line: Int?)?
    func title(of tab: WorkspaceDocument) -> String {
        guard let path = tab.path else { return "控制台" }
        if let paper = paper(for: tab) { return paper.title }
        // 新建的文件要等索引更新后才会出现在论文目录中。
        if refreshing, let source = tab.paperPath, let paper = papers.first(where: { $0.path == source }) { return paper.title }
        if tab.pdf != nil { return tab.file?.lastPathComponent ?? path }
        return notes[path]?.title ?? tab.file?.deletingPathExtension().lastPathComponent ?? path
    }
    var title: String { title(of: active) }

    func paper(for tab: WorkspaceDocument) -> Paper? {
        guard let path = tab.path else { return nil }
        if tab.pdf == nil { return papers.first { $0.contains(path) } }
        let matches = papers.filter { $0.pdfs.contains(path) }
        if matches.count == 1 { return matches.first }
        return matches.first { $0.path == tab.paperPath }
    }

    func paperChoices(for document: WorkspaceDocument) -> [Paper] {
        guard let path = document.path, let tab = tabs.first(where: { $0.current === document }),
              tab.documents.count == 1 else { return [] }
        return papers.filter { $0.pdfs.contains(path) }
    }

    func associate(_ document: WorkspaceDocument, with paper: Paper) {
        guard let path = document.path, let pdf = document.pdf,
              paperChoices(for: document).contains(where: { $0.path == paper.path }) else { return }
        focus(document)
        guard document.paperPath != paper.path else { return }
        if let existing = documents.first(where: { $0.path == path && $0.paperPath == paper.path }) {
            activate(existing)
            return
        }
        rememberReadingLine(document)
        let page = pdfPages[path + "|" + paper.path] ?? (document.paperPath == nil ? document.page : 1)
        document.paperPath = paper.path
        document.page = min(max(1, page), pdf.pageCount)
    }

    func readingTarget(for tab: WorkspaceDocument) -> String? {
        tab.pdf == nil ? tab.path : paper(for: tab)?.path
    }

    var readingTarget: String? { readingTarget(for: active) }

    func present(_ mode: PickerMode) {
        if picker == mode { dismissPicker(cancelled: true); return }
        if picker == nil, rightPanel == .agent {
            composerSelection = (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange()
        }
        editor.features.closeFind()
        editor.textView.window?.makeFirstResponder(nil)
        picker = mode
    }

    // 只有取消搜索才恢复原输入。查找、打开结果和导航都有自己的焦点目标。
    func dismissPicker(cancelled: Bool = false) {
        if !cancelled { composerSelection = nil }
        picker = nil
    }

    func find() {
        dismissPicker()
        editor.features.openFind()
    }

    @ObservationIgnored private(set) var index: FacetCore.Index?
    @ObservationIgnored private var watcher: WorkspaceWatcher?
    private var refreshAgain = false
    private var reloadImages = false

    struct Visit {
        var path: String
        var paperPath: String?
        let anchor: (offset: Int, dy: CGFloat)?
        let page: Int?
        let caret: Int
        let propertiesFolded: Bool
    }
    private struct History {
        var back = [Visit]()
        var forward = [Visit]()

        mutating func prune(_ available: Set<String>) {
            back.removeAll { !available.contains($0.path) }
            forward.removeAll { !available.contains($0.path) }
        }

        mutating func rename(_ updated: (String) -> String) {
            for i in back.indices {
                back[i].path = updated(back[i].path)
                back[i].paperPath = back[i].paperPath.map(updated)
            }
            for i in forward.indices {
                forward[i].path = updated(forward[i].path)
                forward[i].paperPath = forward[i].paperPath.map(updated)
            }
        }
    }
    private var history = History()
    private var otherHistory = History()
    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
    private func visit(_ tab: WorkspaceDocument) -> Visit? {
        guard let path = tab.path else { return nil }
        let editor = tab.editor
        return Visit(path: path, paperPath: tab.paperPath, anchor: editor.scrollAnchor(), page: tab.pdf == nil ? nil : tab.page,
                     caret: editor.textView.selectedRange().location, propertiesFolded: editor.propertiesFolded)
    }

    private func configure(_ tab: WorkspaceDocument) {
        let editor = tab.editor
        editor.topInset = 20
        editor.textView.checksSpelling = false
        editor.textView.isEditable = false
        editor.onDocChanged = { [weak tab] state in
            // 外部移动使文件变为只读后，表格或输入法仍可能提交最后一次编辑。
            guard let tab, tab.editable || tab.conflict else { return }
            tab.outlineTask = nil
            tab.documentModified = state.doc.units != tab.savedUnits
        }
        editor.onTableCellModified = { [weak tab] changed in tab?.cellModified = changed }
        editor.onLinkClick = { [weak self, weak tab] click in
            guard let self, let tab else { return }
            self.focus(tab)
            self.follow(click, from: tab.path)
        }
        editor.resolveImage = { [weak self, weak tab] click in
            guard let self, let index, let path = tab?.path,
                  let target = try? index.resolve(click.markup, from: path).path else { return nil }
            return try? index.fileURL(for: target)
        }
        editor.openImageFile = { [weak self, weak tab] url in
            guard let self, let tab else { return }
            self.focus(tab)
            self.openAttachment(url)
        }
        editor.features.wikiCompletions = { [weak self] query, limit in
            guard let self, self.defaults.object(forKey: DefaultsKey.wikiSuggestions) as? Bool != false else { return [] }
            return self.completions(query, limit: limit)
        }
    }

    init(root: URL, databaseURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.databaseURL = databaseURL
        self.defaults = defaults
        reading = .saved(from: defaults)
        newNotesAtRoot = defaults.bool(forKey: DefaultsKey.newNotesAtRoot)
        sidebarVisible = defaults.object(forKey: DefaultsKey.sidebarVisible) as? Bool ?? true
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        let home = WorkspaceDocument()
        let first = WorkspaceTab(home)
        activeTab = first
        tabs = [first]
        configure(home)
        do {
            libraries = try Workspace(root).libraries
            recent = defaults.stringArray(forKey: recentKey) ?? []
            readingLines = defaults.dictionary(forKey: readingKey) as? [String: Int] ?? [:]
            pdfPages = defaults.dictionary(forKey: pdfKey) as? [String: Int] ?? [:]
            home.library = libraries.first { recent.first?.hasPrefix($0.id + "/") == true } ?? libraries.first
        } catch { message = error.localizedDescription }
    }

    func start() {
        guard watcher == nil else { return }
        watcher = WorkspaceWatcher(root: root, studyChanged: { [weak self] in
            self?.refreshStudyFiles()
        }) { [weak self] images in self?.refresh(images: images) }
        updateWatcher()
        refresh()
    }

    private func updateWatcher() {
        do { try watcher?.watch(libraries) }
        catch { message = error.localizedDescription }
    }

    func refreshStudyFiles() {
        guard let index else { return }
        do { favorites = try index.workspace.focus() }
        catch { message = error.localizedDescription }
        studyRevision += 1
    }

    func stop() {
        rememberReadingLine()
        watcher = nil
    }

    func refresh(images: Bool = true) {
        reloadImages = reloadImages || images
        if refreshing { refreshAgain = true; return }
        let needsImages = reloadImages || index == nil
        reloadImages = false
        refreshing = true
        Task {
            defer {
                refreshing = false
                if refreshAgain { refreshAgain = false; refresh(images: false) }
            }
            do {
                // 重新发现一级目录，整库移动和清单变化也能生效。
                let (updated, items, catalog, papers) = try await Task.detached(priority: .utility) { [root, databaseURL, index] in
                    let updated = try FacetCore.Index(workspace: root, databaseURL: databaseURL, reusing: index)
                    let items = updated.destinations
                    let catalog = Dictionary(uniqueKeysWithValues: items.filter(\.isNote).map { ($0.path, $0) })
                    return (updated, items, catalog, updated.papers)
                }.value
                let firstLoad = index == nil
                index = updated
                destinations = items
                self.papers = papers
                libraries = updated.libraries
                updateWatcher()
                revision += 1
                notes = catalog
                refreshStudyFiles()
                let available = Set(items.map(\.path))
                for tab in documents {
                    do { try refresh(tab, images: needsImages) }
                    catch { message = error.localizedDescription }
                }
                if !refreshAgain { separateMovedDocuments() }
                recent.removeAll { catalog[$0] == nil }
                history.prune(available)
                otherHistory.prune(available)
                updateBacklinks()
                if firstLoad, file == nil, picker == nil, defaults.bool(forKey: DefaultsKey.resumeOnLaunch),
                   let last = recent.first, last.hasPrefix((library?.id ?? "") + "/") {
                    resume(last)
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func refresh(_ tab: WorkspaceDocument, images: Bool) throws {
        if let file = tab.file, !FileManager.default.fileExists(atPath: file.path) || !file.matchesResolvedPath {
            followExternalMove(tab)
        }
        let current = libraries.first { $0.root.path == tab.library?.root.path }
        guard let file = tab.file else { tab.library = current ?? libraries.first; return }
        let editor = tab.editor
        let editing = editor.textView.hasMarkedText() || editor.editingTableCell
        guard let current, file.matchesResolvedPath,
              FileManager.default.fileExists(atPath: file.path) else {
            if tab.modified || editing {
                tab.conflict = true
                message = "“\(title(of: tab))”已移动或删除，已保留编辑内容。"
            } else {
                removeDocument(tab)
                message = "原文件已移动或删除。"
            }
            return
        }
        tab.library = current
        if tab.pdf != nil {
            if images { try tab.loadPDF(file) }
            tab.trackFile()
            return
        }
        let data = try Data(contentsOf: file)
        if data != tab.original {
            if !editing, tab.modified, data == tab.encodedText {
                // 另一编辑器已写入同一份内容，保留本窗口的撤销栈与选区。
                tab.acceptSavedText(data)
            } else if tab.modified || editing {
                tab.conflict = true
                message = "“\(title(of: tab))”已在磁盘更改，已保留编辑内容，可另存副本。"
            } else {
                try load(data, into: tab, restoring: visit(tab))
            }
        } else {
            tab.conflict = false
            if images && !editing { editor.reloadImages() }
        }
        tab.editable = current.allowsEditing(file, workspace: root) && tab.roundTrips
        if !tab.editable && (tab.modified || editing) { tab.conflict = true }
        editor.textView.isEditable = tab.editable && tab.mode != .preview
        if !tab.conflict { tab.trackFile() }
    }

    // 只跟随系统仍能定位到、且在新索引范围内的同一文件。外部改名不写入学习日志。
    private func followExternalMove(_ tab: WorkspaceDocument) {
        guard let old = tab.path, let reference = tab.reference,
              let resolved = CFURLCreateFilePathURL(nil, reference, nil) else { return }
        // 统一文件引用和工作区路径的磁盘拼写，包括 /private/var 与 /var。
        let file = (resolved.takeRetainedValue() as URL).standardizedFileURL.resolvingSymlinksInPath()
        guard file.pathExtension.lowercased() == tab.file?.pathExtension.lowercased(),
              !documents.contains(where: { $0 !== tab && $0.file == file }),
              let library = libraries.first(where: { file.path.hasPrefix($0.root.path + "/") }) else { return }
        let new = library.id + "/" + file.path.dropFirst(library.root.path.count + 1)
        guard let indexed = try? index?.fileURL(for: new), indexed.path == file.path else { return }
        tab.relocate(to: indexed, in: library)
        renamePaths(from: old, to: new)
    }

    private func updateBacklinks() {
        backlinks = []
        guard isNote, let index, let path else { return }
        do {
            backlinks = try index.references(to: path)
        } catch { message = error.localizedDescription }
    }

    func follow(_ click: EditorController.LinkClick, from path: String?) {
        if case let .href(href) = click, let url = URL(string: href), let scheme = url.scheme {
            guard ["http", "https", "mailto"].contains(scheme.lowercased()), NSWorkspace.shared.open(url)
            else { message = "无法打开此外部链接。"; return }
            return
        }
        guard let index, let path else { message = "正在准备链接索引。"; return }
        do {
            let link = try index.resolve(click.markup, from: path)
            switch link.status {
            case .broken: message = "找不到链接目标。"
            case .ambiguous: message = "有多个同名目标，请指定库内路径。"
            case .outOfScope: message = "链接目标超出当前范围。"
            case .ok, .missingAnchor:
                guard let target = link.path else { return }
                if open(target, line: link.line, page: link.anchor.flatMap { WikiLinks.pdfPage(in: "#" + $0) }), link.status == .missingAnchor {
                    message = "已打开笔记，未找到指定标题或块。"
                }
            }
        } catch { message = error.localizedDescription }
    }

    func select(_ library: FacetCore.Library) {
        guard library.id != self.library?.id else { return }
        showDashboard(library)
    }

    func showDashboard(_ library: FacetCore.Library?) {
        // 首个标签固定为控制台，不参与文档的关闭和重排。
        let home = tabs[0].current
        home.library = library
        activate(home)
    }

    func focus(_ tab: WorkspaceDocument) {
        guard let next = companionTab, tab === next.current else { return }
        dismissPicker()
        editor.commitTableCell()
        if let window = editor.scrollView.window, let responder = window.firstResponder as? NSView,
           responder.isDescendant(of: editor.scrollView) { window.makeFirstResponder(nil) }
        companionTab = activeTab
        activeTab = next
        swap(&history, &otherHistory)
        activeOnRight.toggle()
        if isNote, let path { recordRecent(path) }
        updateBacklinks()
    }

    // 从分屏控制台打开文档时始终使用另一栏，包括已经打开的标签。
    private func showDocument(_ tab: WorkspaceDocument, restoring: Bool = false) {
        if !restoring, file == nil, tab !== companion, let companion { focus(companion) }
        activate(tab, history: !restoring)
    }

    func activate(_ tab: WorkspaceDocument, history: Bool = true) {
        dismissPicker()
        guard tab !== active, let owner = tabs.first(where: { $0.contains(tab) }) else { return }
        editor.commitTableCell()
        rememberReadingLine(active)
        if owner === companionTab { focus(owner.current) }
        if tab !== active {
            if history {
                if let previous = visit(active) { self.history.back.append(previous) }
                self.history.forward.removeAll()
            }
            activeTab = owner
            owner.current = tab
            updateBacklinks()
        }
        if isNote, let path { recordRecent(path) }
    }

    func split(_ tab: WorkspaceDocument, onRight: Bool, beside other: WorkspaceDocument? = nil) {
        let partner: WorkspaceDocument?
        if tab === active { partner = companion ?? tabs.last(where: { $0.current !== tab })?.current }
        else if tab === companion { partner = active }
        else { partner = other ?? (onRight ? left : right ?? active) }
        guard let partner else { return }
        if tab !== active && tab !== companion && partner === active {
            // 分栏保留原侧历史，仅新开的另一侧从当前位置开始导航。
            if let companion { focus(companion) }
            else { otherHistory = history; history = History() }
        }
        activate(tab)
        companionTab = tabs.first { $0.current === partner }
        activeOnRight = onRight
    }

    func move(_ tab: WorkspaceTab, to destination: WorkspaceTab) {
        guard let start = tabs.firstIndex(where: { $0 === tab }),
              let end = tabs.firstIndex(where: { $0 === destination }), start != end, start > 0, end > 0 else { return }
        tabs.remove(at: start)
        tabs.insert(tab, at: end)
    }

    func unsplit() {
        companion?.editor.commitTableCell()
        if let companion { rememberReadingLine(companion) }
        companionTab = nil
        otherHistory = History()
        activeOnRight = false
    }

    func close(_ tab: WorkspaceDocument) {
        guard let i = tabs.firstIndex(where: { $0.current === tab }), i > 0 else { return }
        let group = tabs[i]
        guard group.documents.allSatisfy({ canLeave($0) }) else { return }
        group.documents.forEach { rememberReadingLine($0) }
        if tab === companion { unsplit() }
        if tab === active {
            if let companion { focus(companion); unsplit() }
            else { activate(tabs[i - 1].current, history: false) }
        }
        tabs.removeAll { $0 === group }
    }

    private func removeDocument(_ document: WorkspaceDocument) {
        guard let owner = tabs.first(where: { $0.contains(document) }) else { return }
        guard let other = owner.documents.first(where: { $0 !== document }) else { close(document); return }
        owner.documents.removeAll { $0 === document }
        if owner.current === document { owner.current = other }
    }

    // 改名、另存或删除论文后，原来的草稿仍要能从标签栏打开。
    private func separateMovedDocuments() {
        for tab in tabs where tab.documents.count > 1 {
            let paper = paper(for: tab.current)
            for document in tab.documents where document !== tab.current {
                if let path = document.path, paper?.contains(path) == true { continue }
                tab.documents.removeAll { $0 === document }
                tabs.append(WorkspaceTab(document))
            }
        }
    }

    func openNote(_ url: URL) {
        dismissPicker()
        guard let destination = libraries.first(where: { url.path.hasPrefix($0.root.path + "/") }),
              url.matchesResolvedPath else { message = Copy.openFailed; return }
        do { _ = try show(url, in: destination, line: nil, restoring: nil) }
        catch { message = error.localizedDescription }
    }

    func canCreatePart(of paper: Paper) -> Bool {
        guard let note = try? index?.fileURL(for: paper.path),
              let library = libraries.first(where: { paper.path.hasPrefix($0.id + "/") }) else { return false }
        return library.allowsEditing(note, workspace: root)
    }

    func selectPart(_ path: String, in tab: WorkspaceTab) {
        guard let paper = paper(for: tab.current), paper.contains(path) else { return }
        activate(tab.current)
        if let current = tab.documents.first(where: { $0.path == path }) {
            activate(current)
            return
        }
        // 分屏已打开目标时就地交换两份文档，避免切到另一栏或复制编辑器。
        if let document = documents.first(where: { $0.path == path && self.paper(for: $0)?.path == paper.path }),
           let other = tabs.first(where: { $0 !== tab && $0.contains(document) }) {
            other.documents.removeAll { $0 === document }
            if other.current === document {
                document.editor.commitTableCell()
                tab.documents.removeAll { $0 === tab.current }
                other.documents.append(tab.current)
                other.current = tab.current
            }
            tab.documents.append(document)
            activate(document)
        } else { open(path) }
    }

    func createPart(_ part: Paper.Part, in tab: WorkspaceTab, importing pdf: URL? = nil) throws {
        guard let paper = paper(for: tab.current), let note = try index?.fileURL(for: paper.path),
              let library = libraries.first(where: { paper.path.hasPrefix($0.id + "/") }) else {
            throw FacetError("论文目录已变化，请刷新后重试。")
        }
        var data = Data()
        if part == .pdf {
            guard let pdf else { return }
            data = try Data(contentsOf: pdf, options: .mappedIfSafe)
            guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
                throw FacetError("请选择可以打开且未加密的 PDF。")
            }
        }
        let url = try Workspace(root).createPaperFile(part, for: paper, beside: note, data: data)
        refresh()
        _ = try show(url, in: library, line: nil, restoring: nil, createdIn: tab)
        if part != .pdf {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.file == url else { return }
                self.editor.textView.window?.makeFirstResponder(self.editor.textView)
            }
        }
    }

    func openBeside(_ target: String) {
        open(target, beside: true)
    }

    func openBeside(_ url: URL) {
        openFile(url, beside: true)
    }

    func openFile(_ url: URL?, beside: Bool = false) {
        // 冷启动的全文索引可能还没完成，目录树里的笔记可以直接打开。
        guard let url, let library,
              url.path.hasPrefix(library.root.path + "/"), url.matchesResolvedPath else { return }
        guard ["md", "pdf"].contains(url.pathExtension.lowercased()) else { return }
        do { _ = try show(url, in: library, line: nil, restoring: nil, beside: beside) }
        catch { message = error.localizedDescription }
    }

    func openAttachment(_ url: URL) {
        guard url.pathExtension.lowercased() == "pdf" else {
            if !NSWorkspace.shared.open(url) { message = "无法打开附件。" }
            return
        }
        guard let library = libraries.first(where: { url.path.hasPrefix($0.root.path + "/") }) else { return }
        let path = library.id + "/" + url.path.dropFirst(library.root.path.count + 1)
        open(path, page: WikiLinks.pdfPage(in: url.absoluteString))
    }

    @discardableResult
    func open(_ target: String, line: Int? = nil, page: Int? = nil, restoring position: Visit? = nil, beside: Bool = false) -> Bool {
        do {
            if target == path, let file, let library {
                return try show(file, in: library, line: line, page: page, restoring: position, beside: beside)
            }
            guard let index else { message = "正在准备索引，请稍后再试。"; return false }
            let url = try index.fileURL(for: target)
            guard ["md", "pdf"].contains(url.pathExtension.lowercased()) else {
                if !NSWorkspace.shared.open(url) { message = "无法打开附件。" }
                return false
            }
            guard let destination = libraries.first(where: { target.hasPrefix($0.id + "/") }) else { return false }
            return try show(url, in: destination, line: line, page: page, restoring: position, beside: beside)
        } catch { message = error.localizedDescription; return false }
    }

    private func show(_ url: URL, in destination: FacetCore.Library, line: Int?, page: Int? = nil,
                      restoring position: Visit?, beside: Bool = false, createdIn paperTab: WorkspaceTab? = nil) throws -> Bool {
        let target = destination.id + "/" + url.path.dropFirst(destination.root.path.count + 1)
        let isPDF = url.pathExtension.lowercased() == "pdf"
        let sharedPDF = isPDF && papers.lazy.filter { $0.pdfs.contains(target) }.prefix(2).count > 1
        let sourcePath: String?
        if let paperTab { sourcePath = paper(for: paperTab.current)?.path }
        else if let position { sourcePath = position.paperPath }
        else if isPDF, let source = paper(for: active), source.pdfs.contains(target) { sourcePath = source.path }
        else { sourcePath = nil }
        let tab: WorkspaceDocument
        if let existing = documents.first(where: {
            guard $0.file == url else { return false }
            // 共用 PDF 的论文各自保留来源和当前页。
            if isPDF, let sourcePath { return paper(for: $0)?.path == sourcePath }
            // 从目录直接打开共用 PDF 时不能继承任意一篇论文的「完成」操作。
            return !sharedPDF || $0.paperPath == nil
        }) {
            tab = existing
            if beside, let owner = tabs.first(where: { $0.contains(tab) }), owner.current !== tab {
                owner.documents.removeAll { $0 === tab }
                tabs.append(WorkspaceTab(tab))
            }
        } else {
            tab = WorkspaceDocument()
            tab.relocate(to: url, in: destination)
            configure(tab)
            tab.paperPath = sourcePath
            if isPDF {
                if let sourcePath, sharedPDF {
                    tab.page = max(1, pdfPages[target + "|" + sourcePath] ?? 1)
                } else {
                    tab.page = max(1, pdfPages[target] ?? 1)
                }
                try tab.loadPDF(url)
            }
            else {
                let data = try Data(contentsOf: url)
                if !data.isEmpty {
                    switch defaults.string(forKey: DefaultsKey.noteMode) {
                    case "source": tab.setMode(.source)
                    case "preview": tab.setMode(.preview)
                    default: break
                    }
                }
                try load(data, into: tab, restoring: nil)
            }
            if !beside, let owner = paperTab ?? paperTabForDocument(tab) {
                owner.documents.append(tab)
            } else {
                tabs.append(WorkspaceTab(tab))
            }
        }
        if tab === active, line != nil || page != nil, position == nil, let previous = visit(active) {
            history.back.append(previous)
            history.forward.removeAll()
        }
        if isPDF, let sourcePath { tab.paperPath = sourcePath }
        if beside {
            split(tab, onRight: true, beside: active)
        } else {
            showDocument(tab, restoring: position != nil)
        }
        message = nil
        if let pdf = tab.pdf {
            if let number = page ?? position?.page {
                guard number > 0, number <= pdf.pageCount else {
                    message = "页码超出范围，PDF 共 \(pdf.pageCount) 页。"
                    return true
                }
                tab.page = number
            }
        } else {
            if let position { restore(position, in: tab) }
            if let line { editor.revealLine(line) }
        }
        return true
    }

    private func paperTabForDocument(_ document: WorkspaceDocument) -> WorkspaceTab? {
        guard let paper = paper(for: document) else { return nil }
        if self.paper(for: active)?.path == paper.path { return activeTab }
        return tabs.first { self.paper(for: $0.current)?.path == paper.path }
    }

    func navigate(backwards: Bool) {
        guard let target = backwards ? history.back.popLast() : history.forward.popLast() else { return }
        dismissPicker()
        let previous = visit(active)
        guard open(target.path, restoring: target) else {
            if backwards { history.back.append(target) } else { history.forward.append(target) }
            return
        }
        guard let previous else { return }
        if backwards { history.forward.append(previous) } else { history.back.append(previous) }
    }

    private func restore(_ position: Visit, in tab: WorkspaceDocument) {
        let editor = tab.editor
        if position.propertiesFolded != editor.propertiesFolded, editor.state.doc.line(1).text == "---" {
            editor.toggleFold(line: 1)
        }
        if position.caret <= editor.state.doc.length {
            editor.textView.setSelectedRange(NSRange(location: position.caret, length: 0))
        }
        if let anchor = position.anchor, anchor.offset <= editor.state.doc.length {
            editor.restoreScrollAnchor(anchor)
        } else { editor.scrollView.contentView.scroll(to: .zero) }
    }

    private func load(_ data: Data, into tab: WorkspaceDocument, restoring position: Visit?) throws {
        guard let url = tab.file, let library = tab.library,
              let text = String(data: data, encoding: .utf8) else { throw FacetError("无法按 UTF-8 读取笔记。") }
        let editor = tab.editor
        var folder = url.deletingLastPathComponent()
        while folder.path.hasPrefix(library.root.path + "/") {
            expanded.insert(folder.path)
            folder.deleteLastPathComponent()
        }
        editor.workspaceRoot = library.root.path
        editor.features.closeFind()
        tab.outlineTask = nil
        let folded = tab.mode != .source && (position?.propertiesFolded ?? !defaults.bool(forKey: DefaultsKey.expandProperties))
        tab.usesCRLF = text.contains("\r\n")
        let normalized = tab.usesCRLF ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        editor.load(normalized, documentPath: url.path, foldProperties: folded)
        tab.acceptSavedText(data)
        // FloKit 会归一化换行，只允许原文可逐字节往返的文件进入编辑。
        tab.roundTrips = data == tab.encodedText
        tab.editable = library.allowsEditing(url, workspace: root) && tab.roundTrips
        editor.textView.isEditable = tab.editable && tab.mode != .preview
        if let position { restore(position, in: tab) }
        else { editor.scrollView.contentView.scroll(to: .zero) }
    }

    private func recordRecent(_ path: String) {
        if recent.first != path {
            recent.removeAll { $0 == path }
            recent.insert(path, at: 0)
            recent = Array(recent.prefix(12))
            readingLines = readingLines.filter { recent.contains($0.key) }
            defaults.set(recent, forKey: recentKey)
        }
    }

    func save() { save(active) }

    private func save(_ tab: WorkspaceDocument) {
        let editor = tab.editor
        editor.commitTableCell()
        guard let file = tab.file, let library = tab.library, tab.editable, tab.modified else { return }
        guard !editor.textView.hasMarkedText() else { message = "请先完成输入再保存。"; return }
        do {
            let data = tab.encodedText
            // 文件事件可能还没送达，保存时按磁盘上的最新清单核对权限。
            try Workspace(root).saveNote(data, at: file, in: library, replacing: tab.original)
            tab.trackFile()
            tab.acceptSavedText(data)
            editor.refreshViewport()
        } catch {
            tab.conflict = true
            message = error.localizedDescription
        }
    }

    func saveCopy(_ tab: WorkspaceDocument) {
        guard let url = tab.file else { return }
        let panel = NSSavePanel()
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + " 副本.md"
        panel.message = Markdown.hasStableID(tab.encodedText)
            ? "草稿将原样保留。若与已有卡片的 id 重复，请在另存后修改副本的 id。"
            : "将编辑内容另存为知识库中的新笔记。"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do { try saveCopy(tab, to: target) }
        catch { message = error.localizedDescription }
    }

    func saveCopy(_ tab: WorkspaceDocument, to target: URL) throws {
        tab.editor.commitTableCell()
        guard !tab.editor.textView.hasMarkedText() else { throw FacetError("请先完成输入再另存。") }
        let workspace = try Workspace(root)
        guard target.pathExtension.lowercased() == "md",
              let library = workspace.libraries.first(where: { $0.allowsEditing(target, workspace: root) }),
              Workspace.isLinkable(String(target.path.dropFirst(root.path.count + 1))) else {
            throw FacetError("请选择可写知识库中的新 Markdown 文件，名称不能包含 #、|、[ 或 ]。")
        }
        let data = tab.encodedText
        try data.write(to: target, options: .withoutOverwriting)
        tab.relocate(to: target, in: library)
        try load(data, into: tab, restoring: visit(tab))
        if let path = tab.path { recordRecent(path) }
        message = Markdown.hasStableID(data) ? "已原样保存草稿。若有重复的知识点 id，请修改副本的 id 以恢复学习。" : nil
        refresh()
    }

    func canLeave() -> Bool {
        documents.allSatisfy { canLeave($0) }
    }

    private func canLeave(_ tab: WorkspaceDocument) -> Bool {
        tab.editor.commitTableCell()
        guard !tab.editor.textView.hasMarkedText() else { message = "请先完成输入再关闭。"; return false }
        guard tab.modified else { return true }
        let alert = NSAlert()
        alert.messageText = "要保存对“\(title(of: tab))”的修改吗？"
        if paper(for: tab) != nil { alert.informativeText = tab.path ?? "" }
        alert.addButton(withTitle: tab.conflict ? "另存副本…" : Copy.save)
        alert.addButton(withTitle: Copy.cancel).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "放弃修改").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: tab.conflict ? saveCopy(tab) : save(tab)
        case .alertThirdButtonReturn: return true
        default: return false
        }
        return !tab.modified
    }

    func openInObsidian(_ file: URL) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian") else {
            message = "找不到 Obsidian。"
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { Task { @MainActor in self.message = error.localizedDescription } }
        }
    }
}

extension EditorController.LinkClick {
    var markup: String {
        switch self {
        case .wiki(let text): "[[\(text)]]"
        case .href(let href): "[](<\(href)>)"
        }
    }
}

extension BrowserModel {
    enum FileAction: String {
        case note = "新建笔记", folder = "新建文件夹", rename = "重命名", move = "移动", duplicate = "创建副本", trash = "移到废纸篓"
    }

    var newNoteFolder: URL? {
        guard let library else { return nil }
        let folder = newNotesAtRoot ? library.root : file?.deletingLastPathComponent() ?? library.root
        return library.allowsEditing(folder.appendingPathComponent("笔记.md"), workspace: root) ? folder : nil
    }

    func newNote() {
        if let folder = newNoteFolder, let library { manage(.note, folder, in: library) }
    }

    func manage(_ action: FileAction, _ url: URL, in library: FacetCore.Library) {
        let creating = action == .note || action == .folder
        let alert = NSAlert()
        alert.messageText = creating ? action.rawValue : "对“\(url.lastPathComponent)”执行\(action.rawValue)？"
        if creating { alert.informativeText = "保存到 " + url.path }
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        let warning = "将同步更新工作区链接和学习记录。移出卡片目录的内容会退出复习。"
        var folder = creating ? url : url.deletingLastPathComponent()
        if action == .move {
            let panel = NSOpenPanel()
            panel.directoryURL = library.root
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = false
            panel.message = "选择工作区中可写的目标文件夹。" + warning
            panel.prompt = action.rawValue
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            folder = destination
        } else {
            if action == .rename { alert.informativeText = warning }
            if action == .duplicate { alert.informativeText = "卡片副本会去掉原有的 id，以便单独记录学习进度。" }
            if action == .trash { alert.informativeText = "指向原路径的链接不会自动更新。" }
            let confirm = alert.addButton(withTitle: action.rawValue)
            alert.addButton(withTitle: Copy.cancel).keyEquivalent = "\u{1b}"
            if action == .trash { confirm.hasDestructiveAction = true }
            else {
                input.placeholderString = action == .folder || url.hasDirectoryPath && !creating ? "文件夹名称" : "笔记名称"
                if !creating {
                    input.stringValue = url.hasDirectoryPath ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent + (action == .duplicate ? " 副本" : "")
                }
                alert.accessoryView = input
                alert.window.initialFirstResponder = input
            }
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            if action == .rename || action == .move {
                try relocate(url, into: folder, name: action == .move ? url.lastPathComponent : input.stringValue)
                return
            }
            guard let library = try Workspace(root).libraries.first(where: { $0.root == library.root && $0.id == library.id }) else {
                throw FacetError("知识库已变化，请刷新后重试。")
            }
            let manager = FileManager.default
            let tab = documents.first { $0.file == url }
            if !creating {
                guard library.allowsEditing(url, workspace: root), url.pathExtension.lowercased() == "md",
                      try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw FacetError("原笔记已移动或只读。")
                }
                if let tab {
                    tab.editor.commitTableCell()
                    guard !tab.modified, !tab.editor.textView.hasMarkedText(), try Data(contentsOf: url) == tab.original else {
                        throw FacetError("笔记有未保存的修改或已在磁盘更改，请先保存或刷新。")
                    }
                }
            }
            if action == .trash {
                try manager.trashItem(at: url, resultingItemURL: nil)
                if let tab { removeDocument(tab) }
            } else {
                let target = try library.sidebarDestination(in: folder,
                    name: input.stringValue,
                    directory: action == .folder, workspace: root)
                switch action {
                case .folder: try manager.createDirectory(at: target, withIntermediateDirectories: false)
                case .note: try Data().write(to: target, options: .withoutOverwriting)
                case .duplicate:
                    let relative = String(target.path.dropFirst(library.root.path.count + 1))
                    let data = try Markdown.copyData(Data(contentsOf: url), in: library, relative: relative)
                    try data.write(to: target, options: .withoutOverwriting)
                case .rename, .move, .trash: break
                }
                expanded.insert(folder.path)
                if action != .folder { openNote(target) }
            }
            refresh()
        } catch { message = error.localizedDescription }
    }
}

extension BrowserModel {
    func relocate(_ url: URL, into folder: URL, name: String) throws {
        guard !refreshing else { throw FacetError("索引正在刷新，请稍后再移动。") }
        let current = try FacetCore.Index(workspace: root, databaseURL: databaseURL, reusing: index)
        guard let source = current.libraries.first(where: { $0.allowsOrganizing(url, workspace: root) }),
              let destination = current.libraries.first(where: { folder.path == $0.root.path || folder.path.hasPrefix($0.root.path + "/") }),
              try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == url.hasDirectoryPath else {
            throw FacetError("请在工作区的可写知识库之间移动。")
        }
        let target = try destination.sidebarDestination(in: folder, name: name, directory: url.hasDirectoryPath, workspace: root)
        func relative(_ file: URL, to base: URL) -> String { String(file.path.dropFirst(base.path.count + 1)) }
        let old = source.id + "/" + relative(url, to: source.root)
        let new = destination.id + "/" + relative(target, to: destination.root)
        var drafts = Set<String>()
        for tab in documents {
            guard let file = tab.file, let path = tab.path, file.path.hasPrefix(root.path + "/") else { continue }
            tab.editor.commitTableCell()
            guard tab.modified || tab.editor.textView.hasMarkedText() else { continue }
            if current.draftReferences(tab.editor.text, from: path, target: old) {
                throw FacetError("“\(title(of: tab))”的草稿引用了要移动的内容，请先保存。")
            }
            drafts.insert(relative(file, to: root))
        }
        defer { refresh() }
        _ = try current.move([(relative(url, to: root), relative(target, to: root))], apply: true, protecting: drafts)
        for tab in documents {
            guard let file = tab.file, file.path == url.path || file.path.hasPrefix(url.path + "/") else { continue }
            let next = file.path == url.path ? target : target.appendingPathComponent(relative(file, to: url))
            tab.relocate(to: next, in: destination)
        }
        renamePaths(from: old, to: new)
        expanded.insert(folder.path)
        if url.hasDirectoryPath {
            expanded = Set(expanded.map { path in
                path == url.path || path.hasPrefix(url.path + "/") ? target.path + path.dropFirst(url.path.count) : path
            })
            expanded.insert(target.path)
        }
        else { openNote(target) }
    }

    private func renamePaths(from old: String, to new: String) {
        func updated(_ path: String) -> String {
            path == old || path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
        }
        for tab in documents { tab.paperPath = tab.paperPath.map(updated) }
        history.rename(updated)
        otherHistory.rename(updated)
        var seen = Set<String>()
        recent = recent.map(updated).filter { seen.insert($0).inserted }
        func relocatePositions(_ positions: inout [String: Int]) {
            for (path, position) in positions {
                let next = path.components(separatedBy: "|").map(updated).joined(separator: "|")
                guard next != path else { continue }
                positions[path] = nil
                positions[next] = position
            }
        }
        relocatePositions(&readingLines)
        relocatePositions(&pdfPages)
        defaults.set(recent, forKey: recentKey)
        defaults.set(readingLines, forKey: readingKey)
        defaults.set(pdfPages, forKey: pdfKey)
    }
}
