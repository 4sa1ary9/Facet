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
    private(set) var modified = false
    private(set) var refreshing = false
    private(set) var revision = 0
    private(set) var destinations = [LinkDestination]()
    private(set) var backlinks = [LinkDestination]()
    var message: String?
    private let root: URL
    private var original = Data()
    @ObservationIgnored private var index: FacetCore.Index?
    @ObservationIgnored private var stream: FSEventStreamRef?
    private var refreshAgain = false

    private struct Visit {
        let path: String
        let y: CGFloat
    }
    private var back = [Visit]()
    private var forward = [Visit]()
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }
    private var path: String? {
        guard let library, let file else { return nil }
        return library.id + "/" + file.path.dropFirst(library.root.path.count + 1)
    }
    private var visit: Visit? { path.map { Visit(path: $0, y: editor.scrollView.contentView.bounds.minY) } }

    @ObservationIgnored lazy var editor: EditorController = {
        let editor = EditorController(theme: EditorTheme(baseSize: 16, fontFamilies: [], foreground: .labelColor,
            headingColor: .labelColor, subheadingColor: .labelColor, background: .textBackgroundColor))
        editor.topInset = 24
        editor.textView.isEditable = false
        editor.onDocChanged = { [weak self] _ in
            guard let self, self.editable else { return }
            self.modified = !self.original.elementsEqual(self.editor.text.utf8)
        }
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
            library = libraries.first
        } catch { message = error.localizedDescription }
    }

    func start() {
        guard stream == nil else { return }
        refresh()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let paths = [root.path] + libraries.map(\.root.path).filter { !$0.hasPrefix(root.path + "/") }
        guard let watcher = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            let browser = Unmanaged<BrowserModel>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { browser.refresh() }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6, 0) else {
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
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    func refresh() {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        Task {
            defer {
                refreshing = false
                if refreshAgain { refreshAgain = false; refresh() }
            }
            do {
                // 重新发现一级目录，整库移动和清单变化也能生效。
                let (updated, items) = try await Task.detached(priority: .utility) { [root] in
                    let updated = try FacetCore.Index(workspace: root)
                    return (updated, updated.destinations)
                }.value
                index = updated
                destinations = items
                libraries = updated.libraries
                revision += 1
                let available = Set(items.lazy.filter(\.isNote).map(\.path))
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
                            try load(data, url: file, library: current, y: editor.scrollView.contentView.bounds.minY)
                        }
                    } else if !editing {
                        editor.reloadImages()
                    }
                    updateBacklinks()
                } else {
                    library = current ?? libraries.first
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func updateBacklinks() {
        backlinks = []
        guard let index, let path else { return }
        do {
            let sources = Set(try index.links(path).incoming.map(\.path)).subtracting([path])
            backlinks = destinations.filter { sources.contains($0.path) }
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
        guard library.id != self.library?.id, canLeave() else { return }
        if let visit { back.append(visit) }
        forward.removeAll()
        clear(library)
    }

    private func clear(_ library: FacetCore.Library?) {
        self.library = library
        file = nil
        editable = false
        editor.textView.isEditable = false
        editor.load("")
        original = Data()
        backlinks = []
    }

    func openFile(_ url: URL?) {
        // 冷启动的全文索引可能还没完成，目录树里的笔记可以直接打开。
        guard let url, let library, url != file, url.pathExtension.lowercased() == "md",
              url.path.hasPrefix(library.root.path + "/"), url.resolvingSymlinksInPath().path == url.path else { return }
        do { _ = try show(url, in: library, line: nil, restoring: nil) }
        catch { message = error.localizedDescription }
    }

    @discardableResult
    func open(_ target: String, line: Int? = nil, restoring y: CGFloat? = nil) -> Bool {
        guard let index else { message = "正在准备索引，请稍后再试。"; return false }
        do {
            let url = try index.fileURL(for: target)
            guard url.pathExtension.lowercased() == "md" else {
                if !NSWorkspace.shared.open(url) { message = "无法打开附件。" }
                return false
            }
            guard let destination = libraries.first(where: { target.hasPrefix($0.id + "/") }) else { return false }
            return try show(url, in: destination, line: line, restoring: y)
        } catch { message = error.localizedDescription; return false }
    }

    private func show(_ url: URL, in destination: FacetCore.Library, line: Int?, restoring y: CGFloat?) throws -> Bool {
        let previous = visit
        if url != file {
            let data = try Data(contentsOf: url)
            guard try load(data, url: url, library: destination, y: y ?? 0) else { return false }
            updateBacklinks()
        } else if let y {
            scroll(to: y)
        } else if line == nil { return true }
        if y == nil {
            if let previous { back.append(previous) }
            forward.removeAll()
        }
        if let line { editor.revealLine(line) }
        message = nil
        return true
    }

    func navigate(backwards: Bool) {
        guard let target = backwards ? back.last : forward.last else { return }
        let previous = visit
        guard open(target.path, restoring: target.y) else { return }
        if backwards {
            back.removeLast()
            if let previous { forward.append(previous) }
        } else {
            forward.removeLast()
            if let previous { back.append(previous) }
        }
    }

    private func scroll(to y: CGFloat) {
        let scroll = editor.scrollView
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(y, max(0, editor.textView.frame.height - scroll.contentSize.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    @discardableResult
    private func load(_ data: Data, url: URL, library: FacetCore.Library, y: CGFloat) throws -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { throw FacetError("无法按 UTF-8 读取笔记。") }
        guard canLeave() else { return false }
        self.library = library
        file = url
        editor.workspaceRoot = library.root.path
        editor.load(text, documentPath: url.path)
        original = data
        modified = false
        // FloKit 会归一化换行，只允许原文可逐字节往返的文件进入编辑。
        editable = canEdit(url) && data.elementsEqual(editor.text.utf8)
        editor.textView.isEditable = editable
        scroll(to: y)
        return true
    }

    /// 记录库归 Clewline 写，raw/ 是证据层，二者只读；目录树已跳过符号链接。
    private func canEdit(_ url: URL) -> Bool {
        guard let library, url.resolvingSymlinksInPath().path == url.path, library.root.path != root.appendingPathComponent("records").path else { return false }
        return url.pathComponents.dropFirst(library.root.pathComponents.count).first?.lowercased() != "raw"
    }

    func save() {
        guard let file, editable, modified else { return }
        do {
            guard canEdit(file), try Data(contentsOf: file) == original else {
                throw FacetError("文件或路径已更改，未覆盖原文件。请先复制编辑内容。")
            }
            let data = Data(editor.text.utf8)
            try data.write(to: file, options: .atomic)
            original = data
            modified = false
        } catch { message = error.localizedDescription }
    }

    func canLeave() -> Bool {
        if editor.editingTableCell { editor.textView.window?.makeFirstResponder(editor.textView) }
        guard modified else { return true }
        let alert = NSAlert()
        alert.messageText = "要保存对当前笔记的修改吗？"
        alert.addButton(withTitle: Copy.save)
        alert.addButton(withTitle: Copy.cancel)
        alert.addButton(withTitle: "放弃修改")
        switch alert.runModal() {
        case .alertFirstButtonReturn: save()
        case .alertThirdButtonReturn: modified = false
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
