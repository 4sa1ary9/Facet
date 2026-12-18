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
    package func move(_ moves: [(String, String)], apply: Bool = false) throws -> MoveReport {
        var lock: FileHandle?
        if apply, FileManager.default.fileExists(atPath: try workspace.file(".facet").path) {
            lock = try workspace.processingLock()
            guard lock != nil else { throw FacetError.processingBusy }
        }
        defer { try? lock?.close() }
        var plan = try MovePlan(index: self, moves: moves)
        if apply { try plan.apply() }
        return plan.report
    }
}

private struct MovePlan {
    private let index: Index
    private let moves: [(String, String)]
    private var ids = [String: String]()
    private var writes = [String: Data]()
    private(set) var report: MoveReport

    init(index: Index, moves: [(String, String)]) throws {
        guard !moves.isEmpty, index.rules == (try index.workspace.select(nil)) else {
            throw FacetError("移动需要非空计划和完整工作区。")
        }
        self.index = index
        self.moves = moves
        report = MoveReport(existing: index.check())
        try validate()
        let after = try rewriteNotes()
        try verify(after)
        try rewriteProgress(after)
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
        if FileManager.default.fileExists(atPath: url.path), url.resolvingSymlinksInPath().path != url.path {
            throw FacetError("请核对路径的大小写：\(path)")
        }
        return url
    }

    private mutating func validate() throws {
        let workspace = index.workspace
        let fm = FileManager.default
        for library in index.libraries {
            let folder = index.graph.folders[library.id]!
            guard !folder.contains("/") else { throw FacetError("移动仅支持工作区内的一级目录库。") }
            ids[folder] = library.id
        }
        var endpoints = [String]()
        for (src, dst) in moves {
            let from = try validatePath(src), to = try validatePath(dst)
            for path in [src.lowercased(), dst.lowercased()] {
                guard !endpoints.contains(where: { contains($0, path) || contains(path, $0) }) else {
                    throw FacetError("移动路径重叠：\(path)")
                }
                endpoints.append(path)
            }
            guard fm.fileExists(atPath: from.path),
                  !fm.fileExists(atPath: to.path) else { throw FacetError("源不存在或目标已存在：\(src) → \(dst)") }
            var dir: ObjCBool = false
            var parent = to.deletingLastPathComponent()
            while !fm.fileExists(atPath: parent.path, isDirectory: &dir) { parent.deleteLastPathComponent() }
            guard dir.boolValue else { throw FacetError("目标的上级不是目录：\(parent.path)") }
            let folder = String(src.split(separator: "/")[0])
            let dest = String(dst.split(separator: "/")[0])
            guard let id = ids[folder], let library = index.libraries.first(where: { $0.id == id }),
                  !dest.contains(":"), !workspace.scopes.keys.contains(dest) else { throw FacetError("无效的库：\(src) → \(dst)") }
            let directory = try from.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            guard directory || (dst.contains("/") && (from.pathExtension.lowercased() == "md") == (to.pathExtension.lowercased() == "md")) else {
                throw FacetError("文件必须留在库内，且不能改变 Markdown 类型。")
            }
            if !src.contains("/") {
                guard !workspace.explicitLibraries, !dst.contains("/") else { throw FacetError("整库改名需要自动发现库和新的一级目录。") }
                ids.removeValue(forKey: src)
                ids[dest] = library.manifest.id ?? dest
            } else if ids[dest] == nil {
                guard !workspace.explicitLibraries else { throw FacetError("目标库未列入 workspace.json。") }
                ids[dest] = dest
            }
            guard src.lowercased() != folder.lowercased() + "/facet.yaml", dst.lowercased() != dest.lowercased() + "/facet.yaml",
                  src == folder || dst != dest || !fm.fileExists(atPath: from.appendingPathComponent("facet.yaml").path) else {
                throw FacetError("不能单独移动库清单或改变库 ID 配置。")
            }
            report.count(id, moved: directory ? try fileCount(in: from) : 1)
        }
        var seen = Set<String>()
        for id in ids.values where !seen.insert(id).inserted {
            throw FacetError("移动后库 ID 重复：\(id)")
        }
    }

    private func fileCount(in directory: URL) throws -> Int {
        var count = 0
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        try directory.forEachDescendant(keys: keys, options: []) { file, _ in
            let info = try file.resourceValues(forKeys: keys)
            guard info.isSymbolicLink != true, file.lastPathComponent.lowercased() != ".facet" else {
                throw FacetError("不能移动符号链接或 .facet：\(file.path)")
            }
            if info.isRegularFile == true { count += 1 }
        }
        return count
    }

    private func moved(_ file: String) -> String {
        guard let (src, dst) = moves.first(where: { contains($0.0, file) }) else { return file }
        return dst + file.dropFirst(src.count)
    }

    private func project(_ key: String) -> String {
        let file = moved(index.graph.physical(key))
        let pieces = file.split(separator: "/", maxSplits: 1)
        return ids[String(pieces[0])]! + "/" + pieces[1]
    }

    private mutating func rewriteNotes() throws -> LinkGraph {
        let graph = index.graph
        let folders = Dictionary(uniqueKeysWithValues: ids.map { ($1, $0) })
        var assets = [String: String]()
        for (key, actual) in graph.assets {
            if key != actual && project(actual) != actual { throw FacetError("移动目标涉及符号链接：\(key)") }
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
        let rules = folders.mapValues { _ in Rule.all }
        let projected = LinkGraph(folders: folders, rules: rules, notes: notes, assets: assets)

        for (key, doc) in index.documents {
            let new = project(key)
            let record = projected.physical(new).hasPrefix("records/")
            let changes = doc.note.links.compactMap { link -> (Link, String)? in
                guard let old = graph.resolve(link, from: key).path, !link.target.isEmpty else { return nil }
                let target = project(old)
                guard old != target || key != new || graph.physical(old) != projected.physical(target) else { return nil }
                let parts = target.split(separator: "/", maxSplits: 1)
                let same = new.hasPrefix(parts[0] + "/")
                if same && !record && projected.uniqueName(link.target, for: target) { return nil }
                let path = record ? projected.physical(target) : same ? String(parts[1]) : "@" + target
                return link.replacementPath(path).map { (link, $0) }
            }
            guard !changes.isEmpty else { continue }
            let file = try index.workspace.file(graph.physical(key))
            let edited = try doc.rewriting(changes, in: file)
            let name = ((new as NSString).lastPathComponent as NSString).deletingPathExtension
            notes[new] = Markdown(edited, filename: name).note
            writes[projected.physical(new)] = Data(edited.utf8)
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
        let progress = ProgressEntry.path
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
            writes[progress] = Data((edited as String).utf8)
            report.count(".facet", edits: edits)
        }
    }

    mutating func apply() throws {
        let workspace = index.workspace
        let fm = FileManager.default
        var redirects = [String: String]()
        if fm.fileExists(atPath: try workspace.file(Workspace.logDirectory).path) {
            for (key, doc) in index.documents {
                let new = project(key)
                guard key != new else { continue }
                redirects[key] = new
                for card in doc.cards {
                    redirects[doc.cardID(card)] = doc.cardID(card, at: new)
                }
            }
        }
        for (src, dst) in moves {
            let to = try workspace.file(dst)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: workspace.file(src), to: to)
        }
        for (path, data) in writes {
            try data.write(to: workspace.file(path), options: .atomic)
        }
        if !redirects.isEmpty {
            try workspace.appendLog([PointEvent(type: .move, at: .now, id: "", redirects: redirects)])
        }
        report.applied = true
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
    func rewriting(_ changes: [(Link, String)], in file: URL) throws -> String {
        let original = try String(contentsOf: file, encoding: .utf8)
        guard Markdown(original, filename: file.lastPathComponent).note.links == note.links else {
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
