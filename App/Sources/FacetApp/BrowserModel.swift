import CoreServices
import FacetCore
import FloKit
import SwiftUI

@Observable @MainActor
final class BrowserModel {
    private(set) var libraries: [FacetCore.Library] = []
    private(set) var library: FacetCore.Library?
    private(set) var file: URL?
    private(set) var editable = false
    private var documentModified = false
    private var cellModified = false
    var modified: Bool { documentModified || cellModified }
    private(set) var refreshing = false
    private(set) var revision = 0
    private(set) var destinations = [LinkDestination]()
    private(set) var backlinks = [FacetCore.Index.Reference]()
    @ObservationIgnored private var outlineTask: Task<[Heading], Never>?

    func outline() async -> [Heading] {
        guard let path else { return [] }
        if let outlineTask { return await outlineTask.value }
        // 使用编辑器中的正文，包含尚未保存的标题。筛选和再次打开大纲共用同一次解析。
        let task = Task.detached(priority: .userInitiated) { [text = editor.text] in
            Markdown(text, filename: path).navigation
        }
        outlineTask = task
        return await task.value
    }
    var message: String?
    private let root: URL
    private var original = Data()
    @ObservationIgnored private var savedUnits = [UInt16]()
    private(set) var recent = [String]()
    private(set) var readingLines = [String: Int]()
    var expanded = Set<String>()
    private var recentKey: String { "recent:" + root.path }
    private var readingKey: String { "reading:" + root.path }
    var reading = ReadingStyle.saved() {
        didSet { if reading != oldValue { reading.save() } }
    }

    func resizeText(by step: Int) {
        guard !editor.textView.hasMarkedText() else { return }
        let sizes = ReadingStyle.sizes
        reading.size = step == 0 ? ReadingStyle().size : min(sizes.upperBound, max(sizes.lowerBound, reading.size + step))
    }

    func rememberReadingLine() {
        guard let path, recent.contains(path), !modified else { return }
        let line = editor.readingLine
        readingLines[path] = line > 0 ? line : nil
        UserDefaults.standard.set(readingLines, forKey: readingKey)
    }

    func resume(_ path: String) {
        guard open(path), let line = readingLines[path] else { return }
        // 首次从首页打开时，等窗口结束布局再定位，避免初始滚动覆盖阅读位置。
        DispatchQueue.main.async {
            guard self.path == path else { return }
            self.editor.revealLine(line)
        }
    }
    private(set) var notes = [String: LinkDestination]()
    var agentPage = false
    var picker: PickerMode?
    @ObservationIgnored var lastSearch: (term: String, path: String, line: Int?)?
    var title: String {
        guard let path else { return "Facet" }
        return notes[path]?.title ?? file?.deletingPathExtension().lastPathComponent ?? "Facet"
    }

    func present(_ mode: PickerMode) {
        if picker == mode { picker = nil; return }
        editor.features.closeFind()
        editor.textView.window?.makeFirstResponder(nil)
        picker = mode
    }

    func find() {
        picker = nil
        editor.features.openFind()
    }

    @ObservationIgnored private(set) var index: FacetCore.Index?
    @ObservationIgnored private var stream: FSEventStreamRef?
    private var refreshAgain = false
    private var reloadImages = false

    struct Visit {
        let path: String
        let anchor: (offset: Int, dy: CGFloat)?
        let caret: Int
        let propertiesFolded: Bool
    }
    private var back = [Visit]()
    private var forward = [Visit]()
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    var path: String? {
        guard let library, let file else { return nil }
        return library.id + "/" + file.path.dropFirst(library.root.path.count + 1)
    }
    private var visit: Visit? {
        guard let path else { return nil }
        return Visit(path: path, anchor: editor.scrollAnchor(),
                     caret: editor.textView.selectedRange().location, propertiesFolded: editor.propertiesFolded)
    }

    @ObservationIgnored lazy var editor: EditorController = {
        let editor = EditorController(theme: EditorTheme(baseSize: CGFloat(reading.size), fontFamilies: [], foreground: .labelColor,
            headingColor: .labelColor, subheadingColor: .labelColor, background: .textBackgroundColor))
        editor.topInset = 20
        editor.textView.checksSpelling = false
        editor.textView.isEditable = false
        editor.onDocChanged = { [weak self] state in
            guard let self, self.editable else { return }
            self.outlineTask = nil
            let changed = state.doc.units != self.savedUnits
            if self.documentModified != changed { self.documentModified = changed }
        }
        editor.onTableCellModified = { [weak self] changed in self?.cellModified = changed }
        editor.onLinkClick = { [weak self] click in self?.follow(click) }
        editor.resolveImage = { [weak self] click in
            guard let self, let index, let path,
                  let target = try? index.resolve(click.markup, from: path).path else { return nil }
            return try? index.fileURL(for: target)
        }
        editor.features.wikiCompletions = { [weak self] query, limit in
            self?.completions(query, limit: limit) ?? []
        }
        return editor
    }()

    init(root: URL) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
        do {
            libraries = try Workspace(root).libraries
            recent = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
            readingLines = UserDefaults.standard.dictionary(forKey: readingKey) as? [String: Int] ?? [:]
            library = libraries.first { recent.first?.hasPrefix($0.id + "/") == true } ?? libraries.first
        } catch { message = error.localizedDescription }
    }

    func start() {
        guard stream == nil else { return }
        refresh()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let paths = [root.path] + libraries.map(\.root.path).filter { !$0.hasPrefix(root.path + "/") }
        let options = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let watcher = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let browser = Unmanaged<BrowserModel>.fromOpaque(info).takeUnretainedValue()
            let files = unsafeBitCast(paths, to: NSArray.self) as! [String]
            var changed = false
            var attachments = false
            for i in 0..<count {
                let path = files[i]
                if flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                    changed = true
                    attachments = true
                    break
                }
                if path.contains("/.") && !path.hasSuffix("/.facet/workspace.json") { continue }
                changed = true
                if !path.lowercased().hasSuffix(".md") { attachments = true }
            }
            if changed { MainActor.assumeIsolated { browser.refresh(images: attachments) } }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, options) else {
            message = "无法监听工作区，请手动刷新。"
            return
        }
        stream = watcher
        FSEventStreamSetDispatchQueue(watcher, .main)
        if !FSEventStreamStart(watcher) {
            stop()
            message = "无法监听工作区，请手动刷新。"
        }
    }

    func stop() {
        rememberReadingLine()
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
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
                let (updated, items, catalog) = try await Task.detached(priority: .utility) { [root, index] in
                    let updated = try FacetCore.Index(workspace: root, reusing: index)
                    let items = updated.destinations
                    let catalog = Dictionary(uniqueKeysWithValues: items.filter(\.isNote).map { ($0.path, $0) })
                    return (updated, items, catalog)
                }.value
                let firstLoad = index == nil
                index = updated
                destinations = items
                libraries = updated.libraries
                revision += 1
                notes = catalog
                let available = catalog.keys
                recent.removeAll { !available.contains($0) }
                back.removeAll { !available.contains($0.path) }
                forward.removeAll { !available.contains($0.path) }
                let current = libraries.first { $0.root.path == library?.root.path }
                if let file {
                    let editing = editor.textView.hasMarkedText() || editor.editingTableCell
                    guard let current, file.resolvingSymlinksInPath().path == file.path,
                          FileManager.default.fileExists(atPath: file.path) else {
                        if modified || editing {
                            backlinks = []
                            message = "原文件已移动或删除，已保留编辑内容。"
                            return
                        }
                        clear(current ?? libraries.first)
                        message = "原文件已移动或删除。"
                        return
                    }
                    library = current
                    let data = try Data(contentsOf: file)
                    if data != original {
                        if modified || editing {
                            message = "磁盘文件已更改，已保留编辑内容。请先复制修改。"
                        } else {
                            try load(data, url: file, library: current, restoring: visit)
                        }
                    } else if needsImages && !editing {
                        editor.reloadImages()
                    }
                    if !canEdit(file) {
                        editable = false
                        editor.textView.isEditable = false
                    }
                    updateBacklinks()
                } else {
                    library = current ?? libraries.first
                    if firstLoad, picker == nil, UserDefaults.standard.bool(forKey: DefaultsKey.resumeOnLaunch),
                       let last = recent.first, last.hasPrefix((library?.id ?? "") + "/") {
                        resume(last)
                    }
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func updateBacklinks() {
        backlinks = []
        guard let index, let path else { return }
        do {
            backlinks = try index.references(to: path)
        } catch { message = error.localizedDescription }
    }

    private func follow(_ click: EditorController.LinkClick) {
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
                if open(target, line: link.line), link.status == .missingAnchor {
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
        agentPage = false
        guard canLeave() else { return }
        rememberReadingLine()
        if let visit { back.append(visit) }
        forward.removeAll()
        clear(library)
    }

    private func clear(_ library: FacetCore.Library?) {
        picker = nil
        self.library = library
        file = nil
        editable = false
        editor.textView.isEditable = false
        editor.features.closeFind()
        outlineTask = nil
        editor.load("")
        savedUnits = []
        original = Data()
        backlinks = []
    }

    func openNote(_ url: URL) {
        picker = nil
        guard let destination = libraries.first(where: { url.path.hasPrefix($0.root.path + "/") }),
              url.resolvingSymlinksInPath().path == url.path else { message = Copy.openFailed; return }
        do { _ = try show(url, in: destination, line: nil, restoring: nil) }
        catch { message = error.localizedDescription }
    }

    func openFile(_ url: URL?) {
        // 冷启动的全文索引可能还没完成，目录树里的笔记可以直接打开。
        guard let url, let library, url != file,
              url.path.hasPrefix(library.root.path + "/"), url.resolvingSymlinksInPath().path == url.path else { return }
        if url.pathExtension.lowercased() == "pdf" {
            editor.previewPDF(url)
            return
        }
        guard url.pathExtension.lowercased() == "md" else { return }
        do { _ = try show(url, in: library, line: nil, restoring: nil) }
        catch { message = error.localizedDescription }
    }

    @discardableResult
    func open(_ target: String, line: Int? = nil, restoring position: Visit? = nil) -> Bool {
        do {
            if target == path, let file, let library {
                return try show(file, in: library, line: line, restoring: position)
            }
            guard let index else { message = "正在准备索引，请稍后再试。"; return false }
            let url = try index.fileURL(for: target)
            guard url.pathExtension.lowercased() == "md" else {
                if !NSWorkspace.shared.open(url) { message = "无法打开附件。" }
                return false
            }
            guard let destination = libraries.first(where: { target.hasPrefix($0.id + "/") }) else { return false }
            return try show(url, in: destination, line: line, restoring: position)
        } catch { message = error.localizedDescription; return false }
    }

    private func show(_ url: URL, in destination: FacetCore.Library, line: Int?, restoring position: Visit?) throws -> Bool {
        agentPage = false
        let previous = visit
        if url != file {
            let data = try Data(contentsOf: url)
            guard try load(data, url: url, library: destination, restoring: position) else { return false }
            updateBacklinks()
        } else if let position {
            restore(position)
        } else if line == nil { return true }
        if position == nil {
            if let previous { back.append(previous) }
            forward.removeAll()
        }
        if let line { editor.revealLine(line) }
        message = nil
        return true
    }

    func navigate(backwards: Bool) {
        guard let target = backwards ? back.last : forward.last else { return }
        picker = nil
        let previous = visit
        guard open(target.path, restoring: target) else { return }
        if backwards {
            back.removeLast()
            if let previous { forward.append(previous) }
        } else {
            forward.removeLast()
            if let previous { back.append(previous) }
        }
    }

    private func restore(_ position: Visit) {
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

    @discardableResult
    private func load(_ data: Data, url: URL, library: FacetCore.Library, restoring position: Visit?) throws -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { throw FacetError("无法按 UTF-8 读取笔记。") }
        guard canLeave() else { return false }
        if file != url { rememberReadingLine() }
        self.library = library
        file = url
        var folder = url.deletingLastPathComponent()
        while folder.path.hasPrefix(library.root.path + "/") {
            expanded.insert(folder.path)
            folder.deleteLastPathComponent()
        }
        editor.workspaceRoot = library.root.path
        editor.features.closeFind()
        outlineTask = nil
        let folded = position?.propertiesFolded ?? !UserDefaults.standard.bool(forKey: DefaultsKey.expandProperties)
        editor.load(text, documentPath: url.path, foldProperties: folded)
        original = data
        savedUnits = editor.state.doc.units
        documentModified = false
        // FloKit 会归一化换行，只允许原文可逐字节往返的文件进入编辑。
        editable = canEdit(url) && data.elementsEqual(editor.text.utf8)
        editor.textView.isEditable = editable
        if let position { restore(position) }
        else { editor.scrollView.contentView.scroll(to: .zero) }
        if let path, recent.first != path {
            recent.removeAll { $0 == path }
            recent.insert(path, at: 0)
            recent = Array(recent.prefix(12))
            readingLines = readingLines.filter { recent.contains($0.key) }
            UserDefaults.standard.set(recent, forKey: recentKey)
        }
        return true
    }

    private func canEdit(_ url: URL) -> Bool {
        library?.allowsEditing(url, workspace: root) == true
    }

    func save() {
        editor.commitTableCell()
        guard let file, editable, modified else { return }
        do {
            guard canEdit(file), try Data(contentsOf: file) == original else {
                throw FacetError("文件或路径已更改，未覆盖原文件。请先复制编辑内容。")
            }
            let data = Data(editor.text.utf8)
            try data.write(to: file, options: .atomic)
            original = data
            savedUnits = editor.state.doc.units
            documentModified = false
            editor.refreshViewport()
        } catch { message = error.localizedDescription }
    }

    func canLeave() -> Bool {
        editor.commitTableCell()
        guard modified else { return true }
        let alert = NSAlert()
        alert.messageText = "要保存对“\(title)”的修改吗？"
        alert.addButton(withTitle: Copy.save)
        alert.addButton(withTitle: Copy.cancel).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "放弃修改").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: save()
        case .alertThirdButtonReturn: documentModified = false
        default: return false
        }
        return !modified
    }

    func openInObsidian() {
        guard let file, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian") else {
            message = "找不到 Obsidian。"
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { Task { @MainActor in self.message = error.localizedDescription } }
        }
    }
}

private extension EditorController.LinkClick {
    var markup: String {
        switch self {
        case .wiki(let text): "[[\(text)]]"
        case .href(let href): "[](<\(href)>)"
        }
    }
}
