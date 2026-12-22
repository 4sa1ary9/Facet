import AppKit
import FacetCore
import PDFKit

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

    func renamePaths(from old: String, to new: String) {
        func updated(_ path: String) -> String {
            path == old || path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
        }
        for tab in documents { tab.paperPath = tab.paperPath.map(updated) }
        history.rename(updated)
        otherHistory.rename(updated)
        for i in closedTabs.indices { closedTabs[i].rename(updated) }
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
        relocatePositions(&readingPercentages)
        defaults.set(readingPercentages, forKey: percentageKey)
        relocatePositions(&pdfPages)
        defaults.set(recent, forKey: recentKey)
        defaults.set(readingLines, forKey: readingKey)
        defaults.set(pdfPages, forKey: pdfKey)
    }

    func canCreatePart(of paper: Paper) -> Bool {
        guard let note = try? index?.fileURL(for: paper.path),
              let library = libraries.first(where: { paper.path.hasPrefix($0.id + "/") }) else { return false }
        return library.allowsEditing(note, workspace: root) && FileManager.default.isWritableFile(atPath: note.deletingLastPathComponent().path)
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
        tab.current.missingPart = nil
        refresh()
        _ = try show(url, in: library, line: nil, restoring: nil, createdIn: tab)
        if part != .pdf {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.file == url else { return }
                self.editor.textView.window?.makeFirstResponder(self.editor.textView)
            }
        }
    }

    // 只跟随系统仍能定位到、且在新索引范围内的同一文件。外部改名不写入学习日志。
    func followExternalMove(_ tab: WorkspaceDocument) {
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
}
