import Foundation

extension URL {
    package static let facetSupportDirectory = URL.applicationSupportDirectory.appendingPathComponent("Facet", isDirectory: true)

    package init(expandingTildeIn path: String) {
        self.init(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    // 比较既有路径的磁盘拼写。创建新文件时仍需 checkedFile 逐级检查。
    package var matchesResolvedPath: Bool { resolvingSymlinksInPath().path == path }

    // 索引中的 URL 可能缓存了删除或替换之前的资源属性。
    var isReadableRegularFile: Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && FileManager.default.isReadableFile(atPath: path)
    }

    package func path(relativeTo directory: URL) -> String? {
        let prefix = directory.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    func forEachDescendant(keys: Set<URLResourceKey>,
                           options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants],
                           _ visit: (URL, String) throws -> Void) throws {
        guard matchesResolvedPath else { throw FacetError.denied }
        var failure: Error?
        guard let files = FileManager.default.enumerator(at: self, includingPropertiesForKeys: Array(keys),
            options: options, errorHandler: { _, error in
                failure = error
                return false
            }) else { throw FacetError("无法读取目录“\(lastPathComponent)”，请检查文件夹是否存在及访问权限。") }
        for case let url as URL in files {
            // 枚举器可能展开 /tmp 等别名，用层级还原相对路径。
            try visit(url, url.pathComponents.suffix(files.level).joined(separator: "/"))
        }
        if let failure { throw failure }
    }

    // 末级尚不存在时 resolvingSymlinksInPath 可能原样返回，必须逐级检查。
    func checkedFile(_ path: String) throws -> URL {
        guard !path.hasPrefix("/"), !path.contains("\0"),
              matchesResolvedPath else { throw FacetError.denied }
        var url = self
        for part in path.split(separator: "/") {
            guard part != ".", part != ".." else { throw FacetError.denied }
            url.appendPathComponent(String(part))
            var info = stat()
            if lstat(url.path, &info) == 0 {
                guard info.st_mode & S_IFMT != S_IFLNK else { throw FacetError.denied }
            } else if errno != ENOENT { throw FacetError.denied }
        }
        return url
    }
}

extension Array where Element == Library {
    package func library(for path: String) -> Library? { first { $0.contains(path) } }

    package func document(at file: URL) -> (library: Library, path: String)? {
        for library in self {
            if let path = library.documentPath(for: file) { return (library, path) }
        }
        return nil
    }
}

extension Library {
    package func documentPath(for file: URL) -> String? {
        file.path(relativeTo: root).map { id + "/" + $0 }
    }

    package func contains(_ path: String) -> Bool { path.hasPrefix(id + "/") }

    package func fileURL(for path: String) -> URL {
        root.appendingPathComponent(String(path.dropFirst(id.count + 1)))
    }

    func protectsRawFile(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return protectedRawPaths.contains { path.hasPrefix($0 + "/") }
    }

    package func writableFolder(in workspace: URL) -> String? {
        guard let folder = root.path(relativeTo: workspace),
              !folder.lowercased().split(separator: "/").contains(where: {
                  $0.hasPrefix(".") || $0 == "raw" || $0 == Workspace.recordsDirectory
              }) else { return nil }
        return folder
    }

    func isRecords(in workspace: URL) -> Bool {
        root.path == workspace.appendingPathComponent(Workspace.recordsDirectory).path
    }

    package func allowsTextEditing(_ url: URL, workspace: URL) -> Bool {
        if allowsEditing(url, workspace: workspace) { return true }
        guard isRecords(in: workspace),
              let path = url.path(relativeTo: root),
              path.wholeMatch(of: #/[0-9]{4}/[0-9]{2}/[^/.][^/]*\.[mM][dD]/#) != nil,
              (try? root.checkedFile(path))?.path == url.path else { return false }
        return url.matchesResolvedPath
    }

    package func allowsEditing(_ url: URL, workspace: URL) -> Bool {
        guard let folder = writableFolder(in: workspace), let relative = url.path(relativeTo: root),
              (try? workspace.checkedFile(folder + "/" + relative))?.path == url.path,
              url.matchesResolvedPath else { return false }
        return !protectsRawFile(url)
    }
}

extension Workspace {
    package struct WatchScope: Equatable, Sendable {
        package let paths: [String]
        private let roots: Set<String>
        private let workspace: Set<String>

        package init(root: URL, libraries: [Library]) {
            // Foundation 可能使用 /var，而 FSEvents 返回 /private/var。删除事件到达时文件已不存在。
            func names(_ url: URL) -> Set<String> {
                var paths = Set([url.path])
                if let actual = try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath { paths.insert(actual) }
                return paths
            }
            let external = libraries.map(\.root).filter { $0.path != root.path && !$0.path.hasPrefix(root.path + "/") }
            paths = [root.path] + external.map(\.path).sorted()
            workspace = names(root)
            roots = workspace.union(external.flatMap(names))
        }

        package func includes(_ path: String) -> Bool {
            if workspace.contains(where: { path == $0 + "/" + Workspace.configPath }) { return true }
            // 显式接入的外部库可能位于隐藏父目录，只检查各个库根以内的路径。
            return roots.contains { root in
                path == root || (path.hasPrefix(root + "/") && !path.dropFirst(root.count).contains("/."))
            }
        }

        package func includesRecords(_ path: String) -> Bool {
            workspace.contains {
                let records = $0 + "/" + Workspace.recordsDirectory
                return path == records || path.hasPrefix(records + "/")
            }
        }

        package func includesStudy(_ path: String) -> Bool {
            workspace.contains { root in
                guard path.hasPrefix(root + "/") else { return false }
                let item = path.dropFirst(root.count + 1)
                if item == Workspace.focusPath || item == Workspace.tracksPath { return true }
                if item == Workspace.logDirectory || item == Workspace.plansDirectory { return true }
                if item.hasPrefix(Workspace.logDirectory + "/") {
                    let tail = item.dropFirst(Workspace.logDirectory.count + 1)
                    let parts = tail.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
                    guard let month = parts.first, WorkspaceLog.isMonth(String(month)) else { return false }
                    return parts.count == 1 || (parts.count == 2 && WorkspaceLog.isDeviceFile(String(parts[1])))
                }
                return item.hasPrefix(Workspace.plansDirectory + "/") && item.dropFirst(Workspace.plansDirectory.count + 1)
                    .wholeMatch(of: #/\d{4}-\d{2}-\d{2}\.md/#) != nil
            }
        }
    }

    package func file(_ path: String) throws -> URL {
        try root.checkedFile(path)
    }

    func library(matching opened: Library) -> Library? {
        libraries.first { $0.root == opened.root && $0.id == opened.id }
    }

    func writableNote(_ url: URL, in opened: Library, original: Data? = nil) throws -> Library {
        guard let library = library(matching: opened), url.pathExtension.lowercased() == "md",
              library.allowsEditing(url, workspace: root),
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw FacetError("原笔记已移动或不允许此操作。")
        }
        if let original, try Data(contentsOf: url) != original {
            throw FacetError("笔记已在磁盘更改，请先刷新。")
        }
        return library
    }

    package func saveNote(_ data: Data, at url: URL, in opened: Library, replacing original: Data) throws {
        guard let library = library(matching: opened),
              url.pathExtension.lowercased() == "md", library.allowsTextEditing(url, workspace: root) else {
            throw FacetError("路径或编辑权限已变化，未覆盖原文件。请另存副本。")
        }
        let current = try Data(contentsOf: url)
        if current == data { return }
        guard current == original else {
            throw FacetError("文件已在磁盘更改，未覆盖原文件。请另存副本。")
        }
        if library.root == records?.root {
            guard let disk = String(data: current, encoding: .utf8), let draft = String(data: data, encoding: .utf8),
                  let header = try? Record(path: url.path, source: disk).header,
                  header == (try? Record(path: url.path, source: draft).header) else {
                throw RecordHeaderError()
            }
        }
        try data.write(to: url, options: .atomic)
    }

    package func saveDraftCopy(_ data: Data, to target: URL) throws -> Library {
        guard target.pathExtension.lowercased() == "md",
              let library = libraries.first(where: { $0.allowsEditing(target, workspace: root) }),
              let relative = target.path(relativeTo: root), Self.isLinkable(relative) else {
            throw FacetError("请选择可写知识库中的新 Markdown 文件，名称不能包含 #、|、[ 或 ]。")
        }
        try data.write(to: target, options: .withoutOverwriting)
        return library
    }

    package func savePastedImage(_ data: Data, fileExtension ext: String, beside note: URL, in opened: Library) throws -> String {
        let library = try writableNote(note, in: opened)
        guard ext.wholeMatch(of: #/[A-Za-z0-9]+/#) != nil else { throw FacetError("图片扩展名无效。") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = UUID().uuidString.lowercased().prefix(4)
        let relative = "attachments/\(formatter.string(from: Date()))-\(suffix).\(ext)"
        let target = note.deletingLastPathComponent().appendingPathComponent(relative)
        guard library.allowsEditing(target, workspace: root) else {
            throw FacetError("附件目录只读或路径无效。")
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .withoutOverwriting)
        return relative
    }

    package func createPaperFile(_ part: Paper.Part, for paper: Paper, beside note: URL, data: Data) throws -> URL {
        guard paper.paths(for: part).isEmpty, let library = libraries.library(for: paper.path),
              library.documentPath(for: note) == paper.path, library.allowsEditing(note, workspace: root),
              try note.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw FacetError("论文已变化或目录只读，请刷新后重试。")
        }
        let name: String
        switch part {
        case .note: throw FacetError.denied
        case .original: name = "paper.md"
        case .understanding: name = "understanding.md"
        case .pdf: name = "paper.pdf"
        }
        let target = note.deletingLastPathComponent().appendingPathComponent(name)
        guard library.allowsEditing(target, workspace: root),
              let relative = target.path(relativeTo: root), Workspace.isLinkable(relative) else { throw FacetError.denied }
        try data.write(to: target, options: .withoutOverwriting)
        return target
    }

    var writableLibraries: [(library: Library, folder: String)] {
        libraries.compactMap { library in
            library.writableFolder(in: root).map { (library, $0) }
        }
    }

    static func isLinkable(_ path: String) -> Bool {
        !path.contains(where: { "#|[]".contains($0) || $0.isNewline })
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0.hasPrefix(".") })
    }

    func knowledgeLink(for path: String) throws -> String {
        let url = try file(path)
        guard Self.isLinkable(path), url.pathExtension.lowercased() == "md",
              !path.lowercased().split(separator: "/").contains(where: { $0 == "raw" || $0 == Workspace.recordsDirectory }),
              libraries.contains(where: { $0.allowsEditing(url, workspace: root) }),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw FacetError("未找到生成的笔记，或保存位置不在允许写入的知识库内，请检查后重新投递。") }
        return "[[\((path as NSString).deletingPathExtension)]]"
    }

    struct RawFile: Equatable {
        let bytes: Int
        let modified: Date
    }

    func rawFiles() throws -> [String: RawFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var files = [String: RawFile]()
        for (library, folder) in writableLibraries {
            for raw in library.declaredRawDirectories {
                guard let layer = raw.path(relativeTo: library.root) else { throw FacetError.denied }
                let path = folder + "/" + layer
                let directory = try file(path)
                guard FileManager.default.fileExists(atPath: directory.path) else { continue }
                try directory.forEachDescendant(keys: keys, options: .skipsHiddenFiles) { url, relative in
                    guard url.lastPathComponent != "README.md" else { return }
                    let info = try url.resourceValues(forKeys: keys)
                    guard info.isRegularFile == true else { return }
                    guard let size = info.fileSize, let date = info.contentModificationDate else {
                        throw FacetError("无法检查原始资料 \(url.lastPathComponent)。")
                    }
                    files[path + "/" + relative] = RawFile(bytes: size, modified: date)
                }
            }
        }
        return files
    }
}

extension Workspace {
    package func focus() throws -> Set<String> {
        let url = try file(Self.focusPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: url))
    }

    package func saveFocus(_ items: Set<String>) throws {
        let url = try file(Self.focusPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(items.sorted()).write(to: url, options: .atomic)
    }
}
