import AppKit
import FacetCore
import enum FloCore.RenderPlanner
import enum FloCore.WikiLinks

extension BrowserModel {
    var documents: [WorkspaceDocument] { tabs.flatMap(\.documents) }
    var active: WorkspaceDocument { activeTab.current }
    var companion: WorkspaceDocument? { companionTab?.current }
    var left: WorkspaceDocument { activeOnRight ? companion ?? active : active }
    var right: WorkspaceDocument? { activeOnRight ? active : companion }
    var hasDrafts: Bool { tabs.contains(where: \.modified) }

    static let positionSeparator = "|"

    private func paths(for path: String) -> [String] {
        index?.libraryPaths(for: path) ?? [path]
    }

    private func readingPath(_ path: String) -> String {
        let saved = paths(for: path).filter { readingLines[$0] != nil || readingPercentages[$0] != nil }
        return recent.first(where: saved.contains) ?? saved.first ?? path
    }

    func readingLine(_ path: String) -> Int? { readingLines[readingPath(path)] }

    func readingPosition(_ path: String) -> String? {
        let key = readingPath(path)
        if let percent = readingPercentages[key] { return "已读 \(percent)%" }
        return readingLines[key].map { "第 \($0 + 1) 行" }
    }

    private func pdfPageKeys(_ path: String, paper: String?) -> [String] {
        let files = paths(for: path)
        guard let paper else { return files }
        let sources = paths(for: paper)
        return files.flatMap { file in sources.map { file + Self.positionSeparator + $0 } }
    }

    private func pdfPage(_ path: String, paper: String?) -> Int? {
        pdfPageKeys(path, paper: paper).lazy.compactMap { self.pdfPages[$0] }.first
    }

    func paperNotePath(_ path: String) -> String {
        paths(for: path).first { papersByPath[$0] != nil } ?? path
    }

    private func papers(containing path: String) -> [Paper] {
        let keys = paths(for: path)
        return papers.filter { paper in keys.contains(where: paper.contains) }
    }

    private func isSharedPDF(_ path: String) -> Bool {
        papers(containing: path).count > 1
    }

    func rememberReadingLine() {
        for tab in documents where tab !== active && tab.file != nil { rememberReadingLine(tab) }
        rememberReadingLine(active)
    }

    private func rememberReadingLine(_ tab: WorkspaceDocument) {
        guard let path = currentPath(of: tab) else { return }
        if tab.pdf != nil {
            func savePage(_ page: Int?, paper: String?) {
                let keys = pdfPageKeys(path, paper: paper)
                for key in keys.dropFirst() { pdfPages[key] = nil }
                if let key = keys.first { pdfPages[key] = page }
            }
            savePage(tab.page > 1 ? tab.page : nil, paper: nil)
            if let paper = tab.paperPath { savePage(tab.page, paper: paper) }
            defaults.set(pdfPages, forKey: pdfKey)
            return
        }
        guard recent.contains(path), !tab.modified, tab.editor.scrollView.contentSize.height > 0 else { return }
        let line = tab.editor.readingLine
        for key in paths(for: path) where key != path {
            readingLines[key] = nil
            readingPercentages[key] = nil
        }
        readingLines[path] = line > 0 ? line : nil
        readingPercentages[path] = line > 0 ? tab.readingProgress.map { Int(($0 * 100).rounded()) } : nil
        defaults.set(readingLines, forKey: readingKey)
        defaults.set(readingPercentages, forKey: percentageKey)
    }

    func displays(_ path: String, in document: WorkspaceDocument? = nil) -> Bool {
        guard let file = (document ?? active).file else { return false }
        return libraries.library(for: path)?.documentPath(for: file) == path
    }

    // 改绑库 ID 后仍要保留原草稿。其旧路径可能已指向新库的另一份文件。
    func currentPath(of tab: WorkspaceDocument) -> String? {
        guard let path = tab.path, displays(path, in: tab) else { return nil }
        return path
    }

    func resume(_ path: String, line: Int? = nil, taskID: String? = nil) {
        defer { if displays(path) { active.taskID = taskID } }
        if let line {
            open(path, line: line)
            return
        }
        // 整篇复习从头看起，不回到上次读到的位置。题目自带行号。
        if let taskID, studyModel?.learning?.isReview(taskID) == true {
            guard open(path) else { return }
            active.editor.scrollView.contentView.scroll(to: .zero)
            active.resumedReading = false
            return
        }
        if let tab = documents.first(where: { $0.pdf == nil && displays(path, in: $0) }) {
            if tab !== active { tab.resumedReading = true }
            showDocument(tab)
            return
        }
        guard open(path), let line = readingLine(path) else { return }
        // 首次从首页打开时，等窗口结束布局再定位，避免初始滚动覆盖阅读位置。
        DispatchQueue.main.async { [active] in
            guard self.active === active else { return }
            active.editor.revealLine(line)
            active.resumedReading = true
        }
    }

    func chooseMode(_ mode: RenderPlanner.Mode) {
        active.setMode(mode)
        // 输入法未上屏时不会切换，此时不改默认模式。
        if active.mode == mode { defaults.set(mode.rawValue, forKey: DefaultsKey.noteMode) }
    }

    func documentTitle(_ path: String) -> String? {
        papersByPath[path]?.title ?? notes[path]?.title
    }

    func title(of tab: WorkspaceDocument) -> String {
        guard let path = currentPath(of: tab) else { return tab.file?.lastPathComponent ?? "控制台" }
        if let paper = paper(for: tab) { return paper.title }
        // 新建的文件要等索引更新后才会出现在论文目录中。
        if refreshing, let source = tab.paperPath, let paper = papersByPath[source] { return paper.title }
        if tab.pdf != nil { return tab.file?.lastPathComponent ?? path }
        return documentTitle(path) ?? tab.file?.deletingPathExtension().lastPathComponent ?? path
    }
    var title: String { title(of: active) }

    func paper(for tab: WorkspaceDocument) -> Paper? {
        guard let path = currentPath(of: tab) else { return nil }
        let matches = papers(containing: path)
        if tab.pdf == nil || matches.count == 1 { return matches.first }
        return matches.first { $0.path == tab.paperPath }
    }

    func paperChoices(for document: WorkspaceDocument) -> [Paper] {
        guard document.pdf != nil, let path = currentPath(of: document), let tab = tabs.first(where: { $0.current === document }),
              tab.documents.count == 1 else { return [] }
        return papers(containing: path)
    }

    func associate(_ document: WorkspaceDocument, with paper: Paper) {
        guard let path = document.path, let pdf = document.pdf,
              paperChoices(for: document).contains(where: { $0.path == paper.path }) else { return }
        focus(document)
        guard document.paperPath != paper.path else { return }
        if let existing = documents.first(where: { displays(path, in: $0) && $0.paperPath == paper.path }) {
            activate(existing)
            return
        }
        rememberReadingLine(document)
        let page = pdfPage(path, paper: paper.path) ?? (document.paperPath == nil ? document.page : 1)
        document.paperPath = paper.path
        document.page = min(max(1, page), pdf.pageCount)
    }

    func readingTarget(for tab: WorkspaceDocument) -> String? {
        guard tab.missingPart == nil else { return nil }
        return tab.pdf == nil ? currentPath(of: tab) : paper(for: tab)?.path
    }

    var readingTarget: String? { readingTarget(for: active) }

    struct Visit: Codable {
        var path: String
        var paperPath: String?
        let offset: Int?
        let dy: CGFloat
        let page: Int?
        let caret: Int
        let propertiesFolded: Bool

        mutating func rename(_ updated: (String) -> String) {
            path = updated(path)
            paperPath = paperPath.map(updated)
        }
    }
    struct History {
        var back = [Visit]()
        var forward = [Visit]()

        mutating func prune(_ available: Set<String>) {
            back.removeAll { !available.contains($0.path) }
            forward.removeAll { !available.contains($0.path) }
        }

        mutating func rename(_ updated: (String) -> String) {
            for i in back.indices { back[i].rename(updated) }
            for i in forward.indices { forward[i].rename(updated) }
        }
    }

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
    func visit(_ tab: WorkspaceDocument) -> Visit? {
        guard let path = currentPath(of: tab) else { return nil }
        let editor = tab.editor
        let anchor = editor.scrollAnchor()
        return Visit(path: path, paperPath: tab.paperPath, offset: anchor?.offset, dy: anchor?.dy ?? 0, page: tab.pdf == nil ? nil : tab.page,
                     caret: editor.textView.selectedRange().location, propertiesFolded: editor.propertiesFolded)
    }

    private struct TabSession: Codable {
        let documents: [Visit]
        let active: Int
        let companion: Int?
        let activeOnRight: Bool
    }

    private var tabsKey: String { "tabs:" + root.path }

    func saveTabs() {
        // 索引完成前只有初始控制台，此时退出不能覆盖上次会话。
        guard index != nil else { return }
        // 已脱离工作区的草稿不参与恢复，活动标签和分屏下标也按实际保存的顺序计算。
        let entries = tabs.dropFirst().compactMap { tab in visit(tab.current).map { (tab, $0) } }
        let saved = [tabs[0]] + entries.map(\.0)
        let other = saved.firstIndex { $0 === companionTab }
        let active = saved.firstIndex { $0 === activeTab } ?? other ?? 0
        let session = TabSession(documents: entries.map(\.1), active: active, companion: other, activeOnRight: activeOnRight)
        do { defaults.set(try PropertyListEncoder().encode(session), forKey: tabsKey) }
        catch { message = "无法保存标签页。\(error.localizedDescription)" }
    }

    func restoreTabs() throws {
        guard let data = defaults.data(forKey: tabsKey) else {
            if file == nil, picker == nil, let last = recent.first, library?.contains(last) == true {
                resume(last)
            }
            return
        }
        let session = try PropertyListDecoder().decode(TabSession.self, from: data)
        let restoreSelection = tabs.count == 1 && picker == nil
        // 以原下标匹配分屏，跳过失效路径时不让后续标签顶替它。
        var restored = [0: tabs[0]]
        for (i, position) in session.documents.enumerated() {
            let source = position.paperPath.map(paperNotePath)
            guard let url = try? index?.fileURL(for: position.path),
                  let library = libraries.library(for: position.path),
                  ["md", "pdf"].contains(url.pathExtension.lowercased()),
                  matchingDocument(url, source: source) == nil else { continue }
            do {
                let tab = WorkspaceTab(try loadDocument(url, in: library, source: source, restoring: position))
                tab.current.resumedReading = position.offset != nil
                tabs.append(tab)
                restored[i + 1] = tab
            } catch { message = error.localizedDescription }
        }
        guard restoreSelection else { return }
        let other = session.companion.flatMap { restored[$0] }
        activeTab = restored[session.active] ?? other ?? tabs[0]
        if let other, other !== activeTab {
            companionTab = other
            activeOnRight = session.activeOnRight
        }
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

    var composingText: Bool {
        (NSApp?.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func closeCurrent() {
        guard !composingText else { return }
        if file != nil { close(active) }
        else if let window = NSApp.keyWindow { closeWindow(window) }
    }

    func selectTab(number: Int) {
        let index = number == 9 ? tabs.count - 1 : number - 1
        guard !composingText, tabs.indices.contains(index), number != 9 || tabs.count > 1 else { return }
        if index == 0 { showDashboard(library) }
        else { activate(tabs[index].current) }
    }

    func cycleTab(backwards: Bool) {
        guard !composingText, tabs.count > 1, let i = tabs.firstIndex(where: { $0 === activeTab }) else { return }
        let next = (i + (backwards ? tabs.count - 1 : 1)) % tabs.count
        activate(tabs[next].current)
    }

    func toggleSplit() {
        guard !composingText else { return }
        dismissPicker()
        if companion != nil { unsplit() }
        else { split(active, onRight: file != nil) }
    }

    private func finishEditing(_ tab: WorkspaceDocument) {
        guard tab.commitInput() else { return }
        tab.autosaveIfNeeded()
    }

    func focus(_ tab: WorkspaceDocument) {
        guard let next = companionTab, tab === next.current else { return }
        dismissPicker()
        finishEditing(active)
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
        tab.missingPart = nil
        if !restoring, file == nil, tab !== companion, let companion { focus(companion) }
        activate(tab, history: !restoring)
    }

    func activate(_ tab: WorkspaceDocument, history: Bool = true) {
        dismissPicker()
        guard tab !== active, let owner = tabs.first(where: { $0.contains(tab) }) else { return }
        if owner === companionTab {
            let previous = active
            focus(owner.current)
            rememberReadingLine(previous)
        }
        if tab !== active {
            finishEditing(active)
            rememberReadingLine(active)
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
        if let companion {
            finishEditing(companion)
            rememberReadingLine(companion)
        }
        companionTab = nil
        otherHistory = History()
        activeOnRight = false
    }

    func close(_ tab: WorkspaceDocument, remember: Bool = true) {
        guard let i = tabs.firstIndex(where: { $0.current === tab }), i > 0 else { return }
        let group = tabs[i]
        guard group.documents.allSatisfy({ canLeave($0) }) else { return }
        if remember, let position = visit(tab) {
            closedTabs.append(position)
            if closedTabs.count > 10 { closedTabs.removeFirst() }
        }
        for document in group.documents {
            document.onAutosave = nil
            rememberReadingLine(document)
        }
        if tab === companion { unsplit() }
        if tab === active {
            if let companion { focus(companion); unsplit() }
            else { activate(tabs[i + 1 < tabs.count ? i + 1 : i - 1].current, history: false) }
        }
        tabs.removeAll { $0 === group }
    }

    func reopenTab() {
        guard !composingText else { return }
        while let position = closedTabs.popLast() {
            guard let library = libraries.library(for: position.path) else { continue }
            let url = library.fileURL(for: position.path)
            guard url.matchesResolvedPath, FileManager.default.fileExists(atPath: url.path) else { continue }
            let source = position.paperPath.map(paperNotePath)
            if let existing = matchingDocument(url, source: source) {
                activate(existing)
                return
            }
            do {
                let document = try loadDocument(url, in: library, source: source, restoring: position)
                document.resumedReading = position.offset != nil
                tabs.append(WorkspaceTab(document))
                activate(document)
            } catch { message = error.localizedDescription }
            return
        }
    }

    func removeDocument(_ document: WorkspaceDocument) {
        guard let owner = tabs.first(where: { $0.contains(document) }) else { return }
        guard let other = owner.documents.first(where: { $0 !== document }) else { close(document, remember: false); return }
        document.onAutosave = nil
        owner.documents.removeAll { $0 === document }
        if owner.current === document { owner.current = other }
    }

    // 改名、另存或删除论文后，原来的草稿仍要能从标签栏打开。
    func separateMovedDocuments() {
        for tab in tabs where tab.documents.count > 1 {
            let paper = paper(for: tab.current)
            for document in tab.documents where document !== tab.current {
                if let paper, self.paper(for: document)?.path == paper.path { continue }
                tab.documents.removeAll { $0 === document }
                tabs.append(WorkspaceTab(document))
            }
        }
    }

    func openNote(_ url: URL) {
        dismissPicker()
        guard let destination = libraries.document(at: url)?.library,
              url.matchesResolvedPath else { message = Copy.openFailed; return }
        do { _ = try show(url, in: destination, line: nil, restoring: nil) }
        catch { message = error.localizedDescription }
    }

    func previewMissingPart(_ part: Paper.Part, in tab: WorkspaceTab) {
        guard !tab.current.composing, part == .original || part == .understanding, let paper = paper(for: tab.current),
              paper.paths(for: part).isEmpty else { return }
        activate(tab.current)
        finishEditing(tab.current)
        tab.current.pdfSearch = nil
        tab.current.editor.features.closeFind()
        tab.current.missingPart = part
    }

    func selectPart(_ path: String, in tab: WorkspaceTab) {
        guard let paper = paper(for: tab.current), paper.contains(path) else { return }
        tab.current.missingPart = nil
        activate(tab.current)
        if let current = tab.documents.first(where: { displays(path, in: $0) }) {
            activate(current)
            return
        }
        // 分屏已打开目标时就地交换两份文档，避免切到另一栏或复制编辑器。
        if let document = documents.first(where: { displays(path, in: $0) && self.paper(for: $0)?.path == paper.path }),
           let other = tabs.first(where: { $0 !== tab && $0.contains(document) }) {
            other.documents.removeAll { $0 === document }
            if other.current === document {
                finishEditing(document)
                tab.documents.removeAll { $0 === tab.current }
                other.documents.append(tab.current)
                other.current = tab.current
            }
            tab.documents.append(document)
            activate(document)
        } else { open(path) }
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
              library.documentPath(for: url) != nil, url.matchesResolvedPath else { return }
        guard ["md", "pdf"].contains(url.pathExtension.lowercased()) else { return }
        do { _ = try show(url, in: library, line: nil, restoring: nil, beside: beside) }
        catch { message = error.localizedDescription }
    }

    func openWithDefaultApp(_ url: URL) {
        if !NSWorkspace.shared.open(url) { message = "无法打开附件。" }
    }

    func openAttachment(_ url: URL) {
        guard url.pathExtension.lowercased() == "pdf" else { return openWithDefaultApp(url) }
        guard let path = libraries.document(at: url)?.path else { return }
        open(path, page: WikiLinks.pdfPage(in: url.absoluteString))
    }

    @discardableResult
    func open(_ target: String, line: Int? = nil, page: Int? = nil, restoring position: Visit? = nil, beside: Bool = false,
              paperSource: String? = nil) -> Bool {
        do {
            if target == path, let file, let library {
                return try show(file, in: library, line: line, page: page, restoring: position, beside: beside, paperSource: paperSource)
            }
            guard let index else { message = "正在准备索引，请稍后再试。"; return false }
            let url = try index.fileURL(for: target)
            guard ["md", "pdf"].contains(url.pathExtension.lowercased()) else {
                openWithDefaultApp(url)
                return false
            }
            guard let destination = libraries.library(for: target) else { return false }
            return try show(url, in: destination, line: line, page: page, restoring: position, beside: beside, paperSource: paperSource)
        } catch { message = error.localizedDescription; return false }
    }

    private func matchingDocument(_ url: URL, source sourcePath: String?) -> WorkspaceDocument? {
        documents.first {
            guard $0.file == url else { return false }
            guard $0.pdf != nil else { return true }
            // 共用 PDF 的各论文和独立打开的 PDF 应分别记页。
            guard let path = $0.path else { return false }
            return $0.paperPath == sourcePath || !isSharedPDF(path)
        }
    }

    private func loadDocument(_ url: URL, in destination: FacetCore.Library, source sourcePath: String?,
                              restoring position: Visit? = nil) throws -> WorkspaceDocument {
        let tab = WorkspaceDocument()
        tab.relocate(to: url, in: destination)
        configure(tab)
        tab.paperPath = sourcePath
        if url.pathExtension.lowercased() == "pdf", let target = tab.path {
            let paper = isSharedPDF(target) ? sourcePath : nil
            tab.page = max(1, position?.page ?? pdfPage(target, paper: paper) ?? 1)
            try tab.loadPDF(url)
            tab.syncHighlights(studyModel?.learning)
        } else {
            let data = try Data(contentsOf: url)
            if !data.isEmpty, let mode = defaults.string(forKey: DefaultsKey.noteMode).flatMap(RenderPlanner.Mode.init) {
                tab.setMode(mode)
            }
            try load(data, into: tab, restoring: position)
        }
        return tab
    }

    func show(_ url: URL, in destination: FacetCore.Library, line: Int?, page: Int? = nil,
              restoring position: Visit?, beside: Bool = false, createdIn paperTab: WorkspaceTab? = nil,
              paperSource: String? = nil) throws -> Bool {
        guard let target = destination.documentPath(for: url) else { return false }
        let isPDF = url.pathExtension.lowercased() == "pdf"
        let sourcePath: String?
        if let paperTab { sourcePath = paper(for: paperTab.current)?.path }
        else if isPDF, let source = paperSource.map(paperNotePath),
                papers(containing: target).contains(where: { $0.path == source }) { sourcePath = source }
        else if let position { sourcePath = position.paperPath.map(paperNotePath) }
        else if isPDF, let source = paper(for: active), paths(for: target).contains(where: source.contains) { sourcePath = source.path }
        else { sourcePath = nil }
        let tab: WorkspaceDocument
        if let existing = matchingDocument(url, source: sourcePath) {
            tab = existing
            if beside, let owner = tabs.first(where: { $0.contains(tab) }), owner.current !== tab {
                owner.documents.removeAll { $0 === tab }
                tabs.append(WorkspaceTab(tab))
            }
        } else {
            tab = try loadDocument(url, in: destination, source: sourcePath)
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
        tab.missingPart = nil
        if position == nil { tab.taskID = nil }
        if isPDF, let sourcePath { tab.paperPath = sourcePath }
        if notice?.action == nil { message = nil }
        if beside {
            split(tab, onRight: true, beside: active)
        } else {
            showDocument(tab, restoring: position != nil)
        }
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
            if let line {
                tab.editor.revealLine(line)
                tab.resumedReading = false
            }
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

    func restore(_ position: Visit, in tab: WorkspaceDocument) {
        let editor = tab.editor
        if position.propertiesFolded != editor.propertiesFolded, editor.state.doc.line(1).text == "---" {
            editor.toggleFold(line: 1)
        }
        if (0...editor.state.doc.length).contains(position.caret) {
            editor.textView.setSelectedRange(NSRange(location: position.caret, length: 0))
        }
        if let offset = position.offset, (0...editor.state.doc.length).contains(offset) {
            editor.restoreScrollAnchor((offset, position.dy))
        } else { editor.scrollView.contentView.scroll(to: .zero) }
    }

    func recordRecent(_ path: String) {
        if recent.first != path {
            recent.removeAll { $0 == path }
            recent.insert(path, at: 0)
            recent = Array(recent.prefix(12))
            let retained = Set(recent.flatMap(paths(for:)))
            readingPercentages = readingPercentages.filter { retained.contains($0.key) }
            readingLines = readingLines.filter { retained.contains($0.key) }
            defaults.set(recent, forKey: recentKey)
        }
    }
}
