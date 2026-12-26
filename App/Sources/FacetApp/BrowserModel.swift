import FacetCore
import FloKit
import enum FloCore.WikiLinks
import SwiftUI

@Observable @MainActor
final class BrowserModel {
    private(set) var libraries: [FacetCore.Library] = []
    var tabs: [WorkspaceTab]
    var activeTab: WorkspaceTab
    var companionTab: WorkspaceTab?
    var activeOnRight = false
    var library: FacetCore.Library? { active.library }
    var file: URL? { active.file }
    var path: String? { active.path }
    var isPDF: Bool { active.pdf != nil && active.missingPart == nil }
    var isNote: Bool { file != nil && active.pdf == nil && active.missingPart == nil }
    var editable: Bool { active.editable && active.missingPart == nil }
    var modified: Bool { active.modified }
    var editor: EditorController { active.editor }
    private(set) var refreshing = false
    private(set) var revision = 0
    private(set) var studyRevision = 0
    @ObservationIgnored weak var studyModel: TodayModel?
    private(set) var papers = [Paper]()
    private(set) var papersByPath = [String: Paper]()
    private(set) var destinations = [LinkDestination]()
    private(set) var backlinks = [FacetCore.Index.Reference]()

    func outline(in document: WorkspaceDocument? = nil, headingsOnly: Bool = false) async -> [Heading] {
        let tab = document ?? active
        guard let path = tab.path else { return [] }
        if tab.outlineTask == nil {
            tab.outlineTask = Task.detached(priority: .userInitiated) { [text = tab.editor.text] in
                let markdown = Markdown(text, filename: path)
                return (markdown.navigation, markdown.headings)
            }
        }
        guard let outline = await tab.outlineTask?.value else { return [] }
        return headingsOnly ? outline.headings : outline.navigation
    }

    struct Notice: Identifiable {
        let id = UUID()
        let text: String
        var action: (title: String, perform: () -> Void)?
    }
    var notice: Notice?
    var message: String? {
        get { notice?.text }
        set { notice = newValue.map { Notice(text: $0) } }
    }
    let root: URL
    let databaseURL: URL?
    let defaults: UserDefaults
    var recent = [String]()
    var readingPercentages = [String: Int]()
    var readingLines = [String: Int]()
    var pdfPages = [String: Int]()
    var expanded = Set<String>()
    var recentKey: String { "recent:" + root.path }
    var percentageKey: String { "readingPercent:" + root.path }
    func readingPosition(_ path: String) -> String? {
        if let percent = readingPercentages[path] { return "已读 \(percent)%" }
        return readingLines[path].map { "第 \($0 + 1) 行" }
    }

    var readingKey: String { "reading:" + root.path }
    var pdfKey: String { "pdfPages:" + root.path }
    var reading: ReadingStyle {
        didSet { if reading != oldValue { reading.save(to: defaults) } }
    }

    func resizeText(by step: Int) {
        if isPDF, let view = active.pdfView {
            if step == 0 { view.autoScales = true }
            else {
                view.autoScales = false
                if step > 0 { view.zoomIn(nil) } else { view.zoomOut(nil) }
            }
            return
        }
        guard !isPDF, !editor.textView.hasMarkedText() else { return }
        let sizes = ReadingStyle.sizes
        reading.size = step == 0 ? ReadingStyle().size : min(sizes.upperBound, max(sizes.lowerBound, reading.size + step))
    }

    private(set) var notes = [String: LinkDestination]()
    var autosave: Bool {
        didSet {
            defaults.set(autosave, forKey: DefaultsKey.autosave)
            for tab in documents { scheduleSave(tab) }
        }
    }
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
    @ObservationIgnored weak var composer: NSTextView?
    @ObservationIgnored var composerSelection: NSRange?

    func focusComposer() {
        guard picker == nil, rightPanel == .agent, let composer, let window = composer.window,
              !composer.hasMarkedText() else { return }
        window.makeFirstResponder(composer)
        if let range = composerSelection, NSMaxRange(range) <= composer.string.utf16.count {
            composer.setSelectedRange(range)
            composer.scrollRangeToVisible(range)
        }
        composerSelection = nil
    }

    @ObservationIgnored var lastSearch: (term: String, path: String, line: Int?)?
    func present(_ mode: PickerMode) {
        if picker == mode { dismissPicker(cancelled: true); return }
        if picker == nil {
            if rightPanel == .agent {
                composerSelection = NSApp?.keyWindow?.firstResponder === composer ? composer?.selectedRange() : nil
            }
            active.pdfSearch = nil
            editor.features.closeFind()
            editor.textView.window?.makeFirstResponder(nil)
        }
        picker = mode
    }

    // 只有取消搜索才恢复原输入。查找、打开结果和导航都有自己的焦点目标。
    func dismissPicker(cancelled: Bool = false) {
        if !cancelled { composerSelection = nil }
        picker = nil
    }

    func find() {
        dismissPicker()
        if isPDF {
            if let search = active.pdfSearch { search.focusID += 1 }
            else { active.pdfSearch = PDFSearch() }
        } else if isNote { editor.features.openFind() }
    }

    func findNext(backwards: Bool = false) {
        if isPDF, let search = active.pdfSearch {
            search.move(backwards: backwards, in: active.pdfView)
        } else if isNote, editor.features.isFindOpen {
            if backwards { editor.features.findPrevious() }
            else { editor.features.findNext() }
        } else { find() }
    }

    @ObservationIgnored private(set) var index: FacetCore.Index?
    @ObservationIgnored private var watcher: WorkspaceWatcher?
    private var refreshAgain = false
    private var reloadImages = false

    var history = History()
    var otherHistory = History()
    var closedTabs = [Visit]()

    func configure(_ tab: WorkspaceDocument) {
        let editor = tab.editor
        editor.topInset = 20
        editor.textView.checksSpelling = false
        editor.textView.isEditable = false
        configureHighlights(tab)
        editor.features.onFindVisibilityChanged = { [weak tab] in tab?.findOpen = $0 }
        editor.onDocChanged = { [weak self, weak tab] state in
            // 外部移动使文件变为只读后，表格或输入法仍可能提交最后一次编辑。
            guard let tab, tab.editable || tab.conflict else { return }
            tab.invalidateOutline()
            tab.documentModified = state.doc.units != tab.savedUnits
            self?.scheduleSave(tab)
        }
        editor.onTableCellModified = { [weak self, weak tab] changed in
            guard let tab else { return }
            tab.cellModified = changed
            self?.scheduleSave(tab)
        }
        editor.onLinkClick = { [weak self, weak tab] click in
            guard let self, let tab else { return }
            self.focus(tab)
            self.follow(click, from: tab.path)
        }
        editor.resolveImage = { [weak self, weak tab] in self?.resolveImage($0, from: tab?.path) }
        editor.savePastedImage = { [weak self, weak tab] data, format in
            guard let self, let tab, tab.editor.textView.isEditable, let file = tab.file, let library = tab.library else { return nil }
            do { return try Workspace(self.root).savePastedImage(data, format: format, beside: file, in: library) }
            catch { self.message = error.localizedDescription; return nil }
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
        autosave = defaults.object(forKey: DefaultsKey.autosave) as? Bool ?? true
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
            readingPercentages = defaults.dictionary(forKey: percentageKey) as? [String: Int] ?? [:]
            readingLines = defaults.dictionary(forKey: readingKey) as? [String: Int] ?? [:]
            pdfPages = defaults.dictionary(forKey: pdfKey) as? [String: Int] ?? [:]
            home.library = recent.first.flatMap(libraries.library(for:)) ?? libraries.first
        } catch { message = error.localizedDescription }
    }

    func start(recordsChanged: @escaping () -> Void) {
        guard watcher == nil else { return }
        watcher = WorkspaceWatcher(root: root, recordsChanged: recordsChanged, studyChanged: { [weak self] in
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
        saveTabs()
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
                papersByPath = Dictionary(uniqueKeysWithValues: papers.map { ($0.path, $0) })
                libraries = updated.libraries
                updateWatcher()
                revision += 1
                notes = catalog
                refreshStudyFiles()
                let available = Set(items.map(\.path))
                for tab in documents {
                    if let part = tab.missingPart, paper(for: tab)?.paths(for: part).isEmpty != true { tab.missingPart = nil }
                    do { try refresh(tab, images: needsImages) }
                    catch { message = error.localizedDescription }
                }
                if !refreshAgain { separateMovedDocuments() }
                recent.removeAll { catalog[$0] == nil }
                history.prune(available)
                otherHistory.prune(available)
                if firstLoad && defaults.bool(forKey: DefaultsKey.resumeOnLaunch) { try restoreTabs() }
                updateBacklinks()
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
                saveHighlights(tab)
            } else if tab.modified || editing {
                tab.conflict = true
                message = "“\(title(of: tab))”已在磁盘更改，已保留编辑内容，可另存副本。"
            } else {
                try load(data, into: tab, restoring: visit(tab))
            }
        } else {
            if !tab.modified { tab.conflict = false }
            if images && !editing { editor.reloadImages() }
        }
        tab.updateEditingPermission(in: root)
        if !tab.editable && (tab.modified || editing) { tab.conflict = true }
        tab.applyEditability()
        if !tab.conflict { tab.trackFile() }
    }


    func updateBacklinks() {
        backlinks = []
        guard isNote, let index, let path else { return }
        do {
            backlinks = try index.references(to: path)
        } catch { message = error.localizedDescription }
    }

    func resolveImage(_ click: EditorController.LinkClick, from path: String?) -> URL? {
        guard let path, let index, let target = try? index.resolve(click.markup, from: path).path else { return nil }
        return try? index.fileURL(for: target)
    }

    func follow(_ click: EditorController.LinkClick, from path: String?) {
        if case let .href(href) = click, let url = URL(string: href), let scheme = url.scheme {
            guard ["http", "https", "mailto"].contains(scheme.lowercased()), NSWorkspace.shared.open(url)
            else { message = "无法打开此外部链接。"; return }
            return
        }
        guard let index else { message = "正在准备链接索引。"; return }
        do {
            let link: ResolvedLink
            if let path { link = try index.resolve(click.markup, from: path) }
            else if let target = index.citations(click.markup, from: nil).first { link = target }
            else { throw FacetError("找不到链接目标。") }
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


    func load(_ data: Data, into tab: WorkspaceDocument, restoring position: Visit?) throws {
        guard let url = tab.file, let library = tab.library,
              let text = String(data: data, encoding: .utf8) else { throw FacetError("无法按 UTF-8 读取笔记。") }
        let editor = tab.editor
        var folder = url.deletingLastPathComponent()
        while folder.path(relativeTo: library.root) != nil {
            expanded.insert(folder.path)
            folder.deleteLastPathComponent()
        }
        editor.workspaceRoot = library.root.path
        editor.features.closeFind()
        tab.invalidateOutline()
        let folded = tab.mode != .source && (position?.propertiesFolded ?? !defaults.bool(forKey: DefaultsKey.expandProperties))
        tab.usesCRLF = text.contains("\r\n")
        let normalized = tab.usesCRLF ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        editor.load(normalized, documentPath: url.path, foldProperties: folded)
        tab.acceptSavedText(data)
        tab.dismissHighlight()
        tab.syncHighlights(studyModel?.learning, reloaded: true)
        // FloKit 会归一化换行，只允许原文可逐字节往返的文件进入编辑。
        tab.roundTrips = data == tab.encodedText
        tab.updateEditingPermission(in: root)
        tab.applyEditability()
        if let position { restore(position, in: tab) }
        else { editor.scrollView.contentView.scroll(to: .zero) }
        tab.selection = editor.textView.selectedRange()
    }


    private func scheduleSave(_ tab: WorkspaceDocument) {
        tab.autosaveTask?.cancel()
        guard autosave, tab.editable, tab.documentModified, !tab.cellModified, !tab.conflict else { return }
        tab.autosaveTask = Task { [weak self, weak tab] in
            // 输入法取消组字时不一定再发正文变更通知。
            repeat {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            } while tab?.composing == true && !Task.isCancelled
            guard !Task.isCancelled, let tab else { return }
            self?.autosaveIfNeeded(tab)
        }
    }

    func autosaveAll() {
        for tab in documents { autosaveIfNeeded(tab) }
    }

    func autosaveIfNeeded(_ tab: WorkspaceDocument) {
        guard autosave, tab.documentModified, !tab.conflict, !tab.editor.textView.hasMarkedText(),
              !tab.editor.editingTableCell, !tab.cellModified else { return }
        save(tab, automatic: true)
    }

    func save() { save(active) }

    func saveRecord(_ path: String) -> Bool {
        let file = root.appendingPathComponent(path)
        for tab in documents where tab.file?.path == file.path && (tab.modified || tab.composing || tab.editor.editingTableCell) {
            save(tab)
            if tab.modified || tab.composing { return false }
        }
        return true
    }

    private func save(_ tab: WorkspaceDocument, automatic: Bool = false) {
        let editor = tab.editor
        if !automatic {
            guard !tab.composing else { message = "请先完成输入再保存。"; return }
            editor.commitTableCell()
        }
        guard let file = tab.file, let library = tab.library, tab.editable, tab.modified else { return }
        tab.autosaveTask?.cancel()
        do {
            let data = tab.encodedText
            // 文件事件可能还没送达，保存时按磁盘上的最新清单核对权限。
            try Workspace(root).saveNote(data, at: file, in: library, replacing: tab.original)
            tab.trackFile()
            tab.acceptSavedText(data)
            saveHighlights(tab)
            if !automatic { editor.refreshViewport() }
        } catch {
            // 误改记录属性不是磁盘冲突，改回后应继续自动保存。
            tab.conflict = !(error is RecordHeaderError)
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
        guard !tab.composing else { throw FacetError("请先完成输入再另存。") }
        tab.editor.commitTableCell()
        let workspace = try Workspace(root)
        guard target.pathExtension.lowercased() == "md",
              let library = workspace.libraries.first(where: { $0.allowsEditing(target, workspace: root) }),
              let relative = target.path(relativeTo: root), Workspace.isLinkable(relative) else {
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

    func closeWindow(_ window: NSWindow) {
        if autosave {
            guard canLeave() else { return }
            // 主窗口关闭后进程还在。用户明确放弃的冲突草稿不能在重开后继续保存。
            for tab in documents where tab.modified {
                do { try load(tab.original, into: tab, restoring: visit(tab)) }
                catch { message = error.localizedDescription; return }
            }
        } else if hasDrafts {
            message = "请先保存或关闭有修改的标签页。"
            return
        }
        window.close()
    }

    func canLeave() -> Bool {
        documents.allSatisfy { canLeave($0) }
    }

    func canLeave(_ tab: WorkspaceDocument) -> Bool {
        guard !tab.composing else { message = "请先完成输入再关闭。"; return false }
        tab.editor.commitTableCell()
        autosaveIfNeeded(tab)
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
