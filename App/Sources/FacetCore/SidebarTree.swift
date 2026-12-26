import Foundation

package enum SidebarPDF: String, Sendable {
    case documents, all, none
}

extension Workspace {
    package func createItem(in folder: URL, name: String, directory: Bool, library opened: Library) throws -> URL {
        guard let library = library(matching: opened) else { throw FacetError("知识库已变化，请刷新后重试。") }
        let target = try library.sidebarDestination(in: folder, name: name, directory: directory, workspace: root)
        if directory {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } else {
            try Data().write(to: target, options: .withoutOverwriting)
        }
        return target
    }

    package func duplicateNote(_ note: URL, in opened: Library, name: String, original: Data?) throws -> URL {
        let library = try writableNote(note, in: opened, original: original)
        let target = try library.sidebarDestination(in: note.deletingLastPathComponent(), name: name,
                                                    directory: false, workspace: root)
        guard let relative = target.path(relativeTo: library.root) else { throw FacetError.denied }
        let data = try original ?? Data(contentsOf: note)
        let copy = try Markdown.copyData(data, in: library, relative: relative)
        try copy.write(to: target, options: .withoutOverwriting)
        return target
    }

    package func trashNote(_ note: URL, in opened: Library, original: Data?) throws {
        _ = try writableNote(note, in: opened, original: original)
        try FileManager.default.trashItem(at: note, resultingItemURL: nil)
    }
}

extension Library {
    package func allowsCreatingNote(in folder: URL, workspace: URL) -> Bool {
        allowsEditing(folder.appendingPathComponent("笔记.md"), workspace: workspace)
    }

    package func allowsOrganizing(_ url: URL, workspace: URL) -> Bool {
        if url.hasDirectoryPath {
            return allowsCreatingNote(in: url, workspace: workspace)
                && !rawDirectories.contains { $0.path.lowercased().hasPrefix(url.path.lowercased() + "/") }
        }
        return url.pathExtension.lowercased() == "md" && allowsEditing(url, workspace: workspace)
    }

    package func sidebarDestination(in folder: URL, name: String, directory: Bool, workspace: URL) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              !name.contains(where: \.isNewline), folder.standardizedFileURL.path == folder.path,
              folder.matchesResolvedPath else { throw FacetError("名称或路径无效。") }
        let filename = directory || name.lowercased().hasSuffix(".md") ? name : name + ".md"
        let target = folder.appendingPathComponent(filename, isDirectory: directory)
        guard directory ? allowsCreatingNote(in: target, workspace: workspace) : allowsEditing(target, workspace: workspace),
              let relative = target.path(relativeTo: workspace) else { throw FacetError("目标目录只读或超出当前知识库。") }
        guard Workspace.isLinkable(relative) else { throw FacetError("目标路径不能包含隐藏目录或 #、|、[、]。") }
        guard !FileManager.default.fileExists(atPath: target.path) else { throw FacetError("已存在同名文件或文件夹。") }
        return target
    }

    // 冷启动不依赖索引。先收集 TeX 工程目录，避免枚举顺序影响同目录及下级的 PDF。
    package func sidebarTree(pdfs: SidebarPDF = .documents) throws -> [String: [URL]] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]
        var tex = Set<String>()
        var candidates = [URL]()
        var emptyFolders = Set<URL>()
        try root.forEachDescendant(keys: keys) { file, relative in
            try Task.checkCancellation()
            let info = try file.resourceValues(forKeys: keys)
            let url = root.appendingPathComponent(relative, isDirectory: info.isDirectory == true)
            emptyFolders.remove(url.deletingLastPathComponent())
            guard info.isSymbolicLink != true else { return }
            if info.isDirectory == true {
                if info.isPackage != true { emptyFolders.insert(url) }
                return
            }
            let ext = file.pathExtension.lowercased()
            guard ext == "md" || (ext == "pdf" && pdfs != .none) || (ext == "tex" && pdfs == .documents) else { return }
            guard info.isRegularFile == true else { return }
            if pdfs == .documents, ext == "pdf", relative.split(separator: "/").dropLast().contains(where: { $0.lowercased() == "assets" }) { return }
            if ext == "tex" { tex.insert(url.deletingLastPathComponent().path) }
            else { candidates.append(url) }
        }

        var tree = [String: [URL]]()
        for file in candidates + emptyFolders {
            if !file.hasDirectoryPath, pdfs == .documents, file.pathExtension.lowercased() == "pdf" {
                var parent = file.deletingLastPathComponent()
                while parent.path != root.path && !tex.contains(parent.path) {
                    parent.deleteLastPathComponent()
                }
                if parent.path != root.path { continue }
            }
            var url = file
            while url.path != root.path {
                let parent = url.deletingLastPathComponent()
                let known = tree[parent.path] != nil
                tree[parent.path, default: []].append(url)
                if known { break }
                url = parent
            }
        }
        return tree.mapValues { entries in
            entries.sorted {
                if $0.hasDirectoryPath != $1.hasDirectoryPath { return $0.hasDirectoryPath }
                return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
        }
    }
}
