import Foundation

package struct MoveReport: Encodable {
    struct Counts: Encodable {
        var movedFiles = 0
        var rewrittenFiles = 0
        var rewrittenLinks = 0
    }
    var applied = false
    let existing: LinkCheck
    var total = Counts()
    var byLibrary = [String: Counts]()
    var verifiedLinks = 0

    mutating func count(_ id: String, moved: Int = 0, edits: Int = 0) {
        var counts = byLibrary[id, default: Counts()]
        counts.movedFiles += moved
        total.movedFiles += moved
        if edits > 0 {
            counts.rewrittenFiles += 1
            counts.rewrittenLinks += edits
            total.rewrittenLinks += edits
            total.rewrittenFiles += 1
        }
        byLibrary[id] = counts
    }
}

extension Index {
    package func draftReferences(_ text: String, from path: String, target: String) -> Bool {
        Markdown(text, filename: path).note.links.contains { link in
            guard let file = graph.resolve(link, from: path).path else { return false }
            return file == target || file.hasPrefix(target + "/")
        }
    }

    package func move(_ moves: [(String, String)], apply: Bool = false, protecting: Set<String> = []) throws -> MoveReport {
        var lock: FileHandle?
        if apply, FileManager.default.fileExists(atPath: try workspace.file(Workspace.metadataDirectory).path) {
            lock = try workspace.processingLock()
            guard lock != nil else { throw FacetError.processingBusy }
        }
        defer { try? lock?.close() }
        var plan = try MovePlan(index: self, moves: moves, protecting: protecting)
        if apply { try plan.apply() }
        return plan.report
    }
}

private struct MovePlan {
    private let index: Index
    private let moves: [(String, String)]
    private var destinations = [String: Library]()
    private var redirects = [String: String]()
    private var physical = [String: String]()
    private var writes = [String: (original: Data, edited: Data)]()
    private var focus: (before: Set<String>, after: Set<String>)?
    private var logDate: Date?
    private(set) var report: MoveReport

    init(index: Index, moves: [(String, String)], protecting: Set<String>) throws {
        guard !moves.isEmpty, index.rules == (try index.workspace.select(nil)) else {
            throw FacetError("移动需要非空计划和完整工作区。")
        }
        self.index = index
        self.moves = moves
        report = MoveReport(existing: index.check())
        try validate()
        try projectLearning()
        let after = try rewriteNotes()
        try verify(after)
        try rewriteProgress(after)
        if let dirty = protecting.first(where: { file in
            writes[file] != nil || moves.contains { contains($0.0, file) || contains($0.1, file) }
        }) {
            throw FacetError("请先保存“\(dirty)”的修改，再移动或更新链接。")
        }
        try checkMetadata()
    }

    private func contains(_ parent: String, _ path: String) -> Bool {
        path == parent || path.hasPrefix(parent + "/")
    }

    private func validatePath(_ path: String) throws -> URL {
        guard !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
            $0.isEmpty || $0.hasPrefix(".")
        }) else { throw FacetError("移动路径无效或涉及隐藏目录：\(path)") }
        let url = try index.workspace.file(path)
        // 在不区分大小写的卷上，计划路径也必须和索引中的拼写一致。
        if FileManager.default.fileExists(atPath: url.path), !url.matchesResolvedPath {
            throw FacetError("请核对路径的大小写：\(path)")
        }
        return url
    }

    private mutating func validate() throws {
        let workspace = index.workspace
        let fm = FileManager.default
        for library in index.libraries {
            let folder = index.graph.folders[library.id]!
            guard folder.hasPrefix("/") || !folder.contains("/") else { throw FacetError("移动仅支持工作区内的一级目录库。") }
            destinations[folder] = library
        }
        var endpoints = [String]()
        var newPaths = [String: String]()
        for (src, dst) in moves {
            let from = try validatePath(src), to = try validatePath(dst)
            guard Workspace.isLinkable(dst) else { throw FacetError("目标路径不能包含 #、|、[、] 或换行：\(dst)") }
            guard !contains(Workspace.recordsDirectory, src.lowercased()), !contains(Workspace.recordsDirectory, dst.lowercased()) else {
                throw FacetError("记录库由 Clewline 管理，无法移动：\(src) → \(dst)")
            }
            for path in [src, dst] {
                guard !endpoints.contains(where: { contains($0, path) || contains(path, $0) }) else {
                    throw FacetError("移动路径重叠：\(path)")
                }
                endpoints.append(path)
            }
            guard fm.fileExists(atPath: from.path),
                  !fm.fileExists(atPath: to.path) else { throw FacetError("源不存在或目标已存在：\(src) → \(dst)") }
            var dir: ObjCBool = false
            var parent = to.deletingLastPathComponent()
            var missing = [to.path]
            while !fm.fileExists(atPath: parent.path, isDirectory: &dir) {
                missing.append(parent.path)
                parent.deleteLastPathComponent()
            }
            guard dir.boolValue else { throw FacetError("目标的上级不是目录：\(parent.path)") }
            guard parent.matchesResolvedPath else { throw FacetError("请核对目标目录的大小写：\(dst)") }
            // 已存在的路径按磁盘拼写比较。只折叠目标卷上尚未创建的部分。
            let volume = try parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            if volume.volumeSupportsCaseSensitiveNames != true {
                for path in missing {
                    let key = parent.path + path.dropFirst(parent.path.count).lowercased()
                    if let first = newPaths.updateValue(path, forKey: key), first != path {
                        throw FacetError("计划中的目标路径大小写不一致：\(first) 与 \(path)")
                    }
                }
            }
            guard fm.isDeletableFile(atPath: from.path), fm.isWritableFile(atPath: parent.path) else {
                throw FacetError("没有移动权限：\(src) → \(dst)")
            }
            let folder = String(src.split(separator: "/")[0])
            let dest = String(dst.split(separator: "/")[0])
            guard let library = destinations[folder], !dest.contains(":") else { throw FacetError("无效的库：\(src) → \(dst)") }
            let directory = try from.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            guard directory || (dst.contains("/") && (from.pathExtension.lowercased() == "md") == (to.pathExtension.lowercased() == "md")) else {
                throw FacetError("文件必须留在库内，且不能改变 Markdown 类型。")
            }
            if !src.contains("/") {
                guard !workspace.explicitLibraries, !dst.contains("/") else { throw FacetError("整库改名需要自动发现库和新的一级目录。") }
                destinations.removeValue(forKey: src)
                destinations[dest] = try library.renamed(to: to)
            } else if destinations[dest] == nil {
                guard !workspace.explicitLibraries else { throw FacetError("目标库未列入 workspace.json。") }
                destinations[dest] = try Library(root: workspace.root.appendingPathComponent(dest, isDirectory: true))
            }
            guard src.lowercased() != folder.lowercased() + "/" + Library.manifestName,
                  dst.lowercased() != dest.lowercased() + "/" + Library.manifestName,
                  src == folder || dst != dest || !fm.fileExists(atPath: from.appendingPathComponent(Library.manifestName).path) else {
                throw FacetError("不能单独移动库清单或改变库 ID 配置。")
            }
            report.count(library.id, moved: directory ? try fileCount(in: from) : 1)
        }
        var seen = Set<String>()
        for library in destinations.values where !seen.insert(library.id).inserted {
            throw FacetError("移动后库 ID 重复：\(library.id)")
        }
        try workspace.validateScopeNames(against: seen)
        let removed = Set(index.libraries.map(\.id)).subtracting(seen)
        guard !removed.isEmpty else { return }
        for scope in workspace.scopes.keys.sorted() {
            // 移动不能破坏可用范围。原本不可用的范围不影响无关的改名。
            guard let rules = try? workspace.select(scope), let id = removed.intersection(rules.keys).min() else { continue }
            throw FacetError("工作区范围“\(scope)”依赖库“\(id)”。请先在 facet.yaml 中固定库 ID 或调整 workspace.json 的范围。")
        }
    }

    private func fileCount(in directory: URL) throws -> Int {
        var count = 0
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        try directory.forEachDescendant(keys: keys, options: []) { file, _ in
            let info = try file.resourceValues(forKeys: keys)
            guard info.isSymbolicLink != true, file.lastPathComponent.lowercased() != Workspace.metadataDirectory else {
                throw FacetError("不能移动符号链接或 \(Workspace.metadataDirectory)：\(file.path)")
            }
            if info.isRegularFile == true { count += 1 }
        }
        return count
    }

    private func moved(_ file: String) -> String {
        guard let (src, dst) = moves.first(where: { contains($0.0, file) }) else { return file }
        return dst + file.dropFirst(src.count)
    }

    private func destination(of file: String) -> (library: Library, relative: String, path: String) {
        let pieces = file.split(separator: "/", maxSplits: 1)
        let library = destinations[String(pieces[0])]!
        let relative = String(pieces[1])
        return (library, relative, library.id + "/" + relative)
    }

    private func project(_ key: String) -> String {
        let source = index.graph.physical(key)
        let file = moved(source)
        return source == file ? key : destination(of: file).path
    }

    private mutating func projectLearning() throws {
        var original = [String: String]()
        var owners = [String: String]()
        for (key, doc) in index.documents {
            let source = index.graph.physical(key)
            let file = moved(source)
            let target = source == file ? nil : destination(of: file)
            let new = target?.path ?? key
            var projected = Set<String>()
            if let target {
                physical[source] = file
                redirects[key] = new
                // 整库改名可能保留库 ID 却改变题库规则，先检查目标文件自身的卡片。
                for card in doc.note.cards(in: target.library, relative: target.relative) {
                    let id = doc.cardID(card, at: new)
                    guard projected.insert(id).inserted else {
                        throw FacetError("移动后知识点 ID 重复：\(id)（\(new)）。")
                    }
                }
            }
            // 即使目标规则不再生成原卡片，也要为它的历史保留 ID。
            for card in doc.cards {
                let id = doc.cardID(card)
                if let other = original.updateValue(key, forKey: id), target != nil || redirects[other] != nil {
                    throw FacetError("知识点 ID 已重复，无法判断历史归属：\(id)（\(other)、\(key)）。")
                }
                let next = new == key ? id : doc.cardID(card, at: new)
                if new != key { redirects[id] = next }
                projected.insert(next)
            }
            for id in projected {
                if let other = owners.updateValue(key, forKey: id), target != nil || redirects[other] != nil {
                    throw FacetError("移动会合并不同知识点的记录：\(id)（\(other)、\(key)）。")
                }
            }
        }
    }

    private mutating func rewriteNotes() throws -> LinkGraph {
        let graph = index.graph
        let folders = destinations.map { ($1.id, $0) }
        var assets = [String: String]()
        for (key, actual) in graph.assets {
            if key != actual && project(actual) != actual { throw FacetError("移动目标涉及符号链接：\(key)") }
            if key == actual && key.lowercased().hasSuffix(".pdf") {
                let source = graph.physical(key)
                let target = moved(source)
                if source != target { physical[source] = target }
            }
            assets[project(key)] = project(actual)
        }
        var notes = [String: Note]()
        for (key, doc) in index.documents {
            let new = project(key)
            if (key as NSString).lastPathComponent != (new as NSString).lastPathComponent {
                let name = ((new as NSString).lastPathComponent as NSString).deletingPathExtension
                notes[new] = Markdown(try String(contentsOf: doc.url, encoding: .utf8), filename: name).note
            } else {
                notes[new] = doc.note
            }
        }
        let rules = Dictionary(uniqueKeysWithValues: destinations.values.map { ($0.id, Rule.all) })
        let projected = LinkGraph(folders: folders, rules: rules, notes: notes, assets: assets)

        for (key, doc) in index.documents {
            let new = project(key)
            let record = graph.physical(key).lowercased().hasPrefix(Workspace.recordsPrefix)
            let changes = doc.note.links.compactMap { link -> (Link, String)? in
                guard let old = graph.resolve(link, from: key).path, !link.target.isEmpty else { return nil }
                let target = project(old)
                guard old != target || key != new || graph.physical(old) != projected.physical(target) else { return nil }
                // 带稳定库 ID 的记录链接在目录改名后仍可能有效，不触碰原文。
                if record, projected.resolve(link, from: new).path == target { return nil }
                let parts = target.split(separator: "/", maxSplits: 1)
                let same = new.hasPrefix(parts[0] + "/")
                if same && !record && projected.uniqueName(link.target, for: target) { return nil }
                let path = record ? projected.physical(target) : same ? String(parts[1]) : "@" + target
                return link.replacementPath(path).map { (link, $0) }
            }
            guard !changes.isEmpty else { continue }
            guard !graph.physical(key).hasPrefix("/") else { throw FacetError("只读来源包含需要更新的链接：\(key)") }
            let file = try index.workspace.file(graph.physical(key))
            let original = try String(contentsOf: file, encoding: .utf8)
            let edited = try doc.rewriting(changes, in: original)
            if record {
                let result = Record.isAttachment(doc.relative) ? nil : Markdown.resultLink(in: original)
                let protected = changes.compactMap { link, _ in
                    link.line == result?.line && link.target == result?.target ? nil : String(link.line + 1)
                }
                guard protected.isEmpty else {
                    throw FacetError("记录原文只读，移动会影响 \(key) 第 \(protected.joined(separator: "、")) 行的链接。")
                }
                guard changes.count == 1, Markdown.resultLink(in: edited)?.target == changes[0].1 else {
                    throw FacetError("无法单独更新记录的 result 链接：\(key)")
                }
            }
            try checkReplacement(file)
            let name = ((new as NSString).lastPathComponent as NSString).deletingPathExtension
            notes[new] = Markdown(edited, filename: name).note
            writes[projected.physical(new)] = (Data(original.utf8), Data(edited.utf8))
            report.count(doc.library.id, edits: changes.count)
        }

        // 改写也可能改变标题或别名。重新建表并逐条验证，包括未改写的入链。
        return LinkGraph(folders: folders, rules: rules, notes: notes, assets: assets)
    }

    private mutating func verify(_ after: LinkGraph) throws {
        for (key, doc) in index.documents {
            let new = project(key)
            let links = after.notes[new]!.links
            guard links.count == doc.note.links.count else { throw FacetError("自检失败，链接数量改变：\(key)") }
            for (before, rewritten) in zip(doc.note.links, links) {
                let edge = index.graph.resolve(before, from: key)
                guard let old = edge.path else { continue }
                let found = after.resolve(rewritten, from: new)
                guard found.path == project(old), edge.status != .ok || found.status == .ok,
                      before.anchor == rewritten.anchor, before.alias == rewritten.alias, before.embed == rewritten.embed else {
                    throw FacetError("自检失败：\(key) 第 \(before.line + 1) 行，\(before.target) 应指向 \(project(old))，实际为 \(found.path ?? found.status.rawValue)。")
                }
                report.verifiedLinks += 1
            }
        }
    }

    private mutating func rewriteProgress(_ after: LinkGraph) throws {
        let graph = index.graph
        let progress = Workspace.processingPath
        let url = try index.workspace.file(progress)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let data = try Data(contentsOf: url)
        _ = try JSONDecoder().decode([ProgressEntry].self, from: data)
        let json = String(decoding: data, as: UTF8.self)
        let edited = NSMutableString(string: json)
        var edits = 0
        for (field, token) in try ProgressEntry.moveFields(in: json).reversed() {
            let text = try JSONDecoder().decode(String.self, from: Data(token.utf8))
            let updated: String
            if field == "path" {
                updated = moved(text)
            } else {
                guard let link = Markdown.links(in: text, line: 0).first,
                      let old = graph.recordTarget(link) else { continue }
                let target = project(old)
                let path = after.physical(target)
                if path == graph.physical(old) { continue }
                guard let value = link.replacementPath(path) else { continue }
                updated = (text as NSString).replacingCharacters(in: link.range, with: value)
                guard let parsed = Markdown.links(in: updated, line: 0).first, after.recordTarget(parsed) == target else {
                    throw FacetError("自检失败：\(progress) 中的 \(text)")
                }
            }
            guard updated != text else { continue }
            edited.replaceCharacters(in: NSRange(token.startIndex..<token.endIndex, in: json), with: try quoted(updated))
            edits += 1
        }
        if edits > 0 {
            try checkReplacement(url)
            writes[progress] = (data, Data((edited as String).utf8))
            report.count(Workspace.metadataDirectory, edits: edits)
        }
    }

    private func checkReplacement(_ url: URL) throws {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: url.path), fm.isWritableFile(atPath: url.deletingLastPathComponent().path) else {
            throw FacetError("无法更新只读文件：\(url.path)")
        }
    }

    private mutating func checkMetadata() throws {
        guard !redirects.isEmpty || !physical.isEmpty else { return }
        let workspace = index.workspace
        let fm = FileManager.default
        let before = try workspace.focus()
        let after = Set(before.map { redirects[$0] ?? $0 })
        if before != after {
            try checkReplacement(workspace.file(Workspace.focusPath))
            focus = (before, after)
        }
        let log = try workspace.file(Workspace.logDirectory)
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: log.path, isDirectory: &directory) else { return }
        guard directory.boolValue else { throw FacetError("学习日志路径不是目录：\(log.path)") }
        let date = Date()
        let month = try workspace.file(Workspace.logMonth(date))
        let folder = fm.fileExists(atPath: month.path, isDirectory: &directory) ? month : log
        guard folder == log || directory.boolValue, fm.isWritableFile(atPath: folder.path) else {
            throw FacetError("学习日志目录不可写：\(folder.path)")
        }
        logDate = date
    }

    mutating func apply() throws {
        let workspace = index.workspace
        let fm = FileManager.default
        // 只在实际执行时申请本机日志 ID，预演不写偏好。
        if let logDate {
            let file = try workspace.logFile(at: logDate)
            if fm.fileExists(atPath: file.path) {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                      fm.isWritableFile(atPath: file.path) else { throw FacetError("学习日志不可写：\(file.path)") }
            }
        }
        let edits = writes.sorted { $0.key < $1.key }
        var completed = 0
        do {
            for (src, dst) in moves {
                let to = try workspace.file(dst)
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: workspace.file(src), to: to)
                completed += 1
            }
            for (path, data) in edits {
                let file = try workspace.file(path)
                guard try Data(contentsOf: file) == data.original else {
                    throw FacetError("移动期间文件已更改，未覆盖：\(path)")
                }
                try data.edited.write(to: file, options: .atomic)
                completed += 1
            }
            if let logDate {
                try workspace.appendLog([PointEvent(type: .move, at: logDate, id: "", redirects: redirects, physical: physical)])
                completed += 1
            }
            if let focus {
                guard try workspace.focus() == focus.before else { throw FacetError("移动期间专注区已更改，未覆盖。") }
                try workspace.saveFocus(focus.after)
            }
            report.applied = true
        } catch {
            guard completed > 0 else { throw error }
            var steps = moves.map { "\($0.0) → \($0.1)" } + edits.map { "改写 \($0.key)" }
            if logDate != nil { steps.append("追加学习日志") }
            if focus != nil { steps.append("更新专注区") }
            let done = steps.prefix(completed).joined(separator: "、")
            let pending = steps.dropFirst(completed).joined(separator: "、")
            throw FacetError("移动部分完成。已完成：\(done)。失败或待处理：\(pending)。\(error.localizedDescription)")
        }
    }
}

private extension ProgressEntry {
    // JSONDecoder 已校验结构。只定位需要替换的原文区间，避免重编码改动未知字段和排版。
    static func moveFields(in json: String) throws -> [(String, Substring)] {
        let token = /(?:("(?:[^"\\]|\\.)*")\s*:\s*)?("(?:[^"\\]|\\.)*"|[{}\[\]])/
        var parents = [String?]()
        var fields = [(String, Substring)]()
        let decoder = JSONDecoder()
        for match in json.matches(of: token.matchingSemantics(.unicodeScalar)) {
            let key = try match.1.map { try decoder.decode(String.self, from: Data($0.utf8)) }
            switch match.2 {
            case "{", "[": parents.append(key)
            case "}", "]": parents.removeLast()
            default:
                // 最外两层是数组和其中的条目，都没有字段名。
                if let key, (key == "result" && parents == [nil, nil]) ||
                    (key == "path" && parents == [nil, nil, "delivery"]) {
                    fields.append((key, match.2))
                }
            }
        }
        return fields
    }
}

private extension Link {
    func replacementPath(_ path: String) -> String? {
        var value = path
        if value.lowercased().hasSuffix(".md") && !target.lowercased().hasSuffix(".md") { value.removeLast(3) }
        if value == target { return nil }
        if markdown {
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()%"))
            return value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }
        return value
    }
}

private extension Document {
    func rewriting(_ changes: [(Link, String)], in original: String) throws -> String {
        guard Markdown(original, filename: url.lastPathComponent).note.links == note.links else {
            throw FacetError("预演期间链接已变更，请重新执行：\(path)")
        }
        let edited = NSMutableString(string: original)
        var starts = [0]
        for (i, unit) in original.utf16.enumerated() where unit == 10 { starts.append(i + 1) }
        for (link, value) in changes.reversed() {
            var range = link.range
            range.location += starts[link.line]
            edited.replaceCharacters(in: range, with: value)
        }
        return edited as String
    }
}
