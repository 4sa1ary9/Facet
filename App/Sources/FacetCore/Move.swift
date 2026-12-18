import Foundation

package struct MoveReport: Encodable {
    struct Counts: Encodable {
        var movedFiles = 0
        var rewrittenFiles = 0
        var rewrittenLinks = 0
    }
    let applied: Bool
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
        guard !moves.isEmpty, rules == (try workspace.select(nil)) else {
            throw FacetError("移动需要非空计划和完整工作区。")
        }
        let fm = FileManager.default
        var report = MoveReport(applied: apply, existing: check())
        var after = LinkGraph()
        var ids = [String: String]()
        for library in libraries {
            let folder = graph.folders[library.id]!
            guard !folder.contains("/") else { throw FacetError("移动仅支持工作区内的一级目录库。") }
            ids[folder] = library.id
        }

        func contains(_ parent: String, _ path: String) -> Bool {
            path == parent || path.hasPrefix(parent + "/")
        }
        func validate(_ path: String) throws -> URL {
            guard !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                $0.isEmpty || $0.hasPrefix(".")
            }) else { throw FacetError("移动路径无效或涉及隐藏目录：\(path)") }
            let url = try workspace.file(path)
            // 在不区分大小写的卷上，计划路径也必须和索引中的拼写一致。
            if fm.fileExists(atPath: url.path), url.resolvingSymlinksInPath().path != url.path {
                throw FacetError("请核对路径的大小写：\(path)")
            }
            return url
        }
        var endpoints = [String]()
        for (src, dst) in moves {
            let from = try validate(src), to = try validate(dst)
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
            guard let id = ids[folder], libraries.contains(where: { $0.id == id }),
                  !dest.contains(":"), !workspace.scopes.keys.contains(dest) else { throw FacetError("无效的库：\(src) → \(dst)") }
            let directory = try from.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            guard directory || (dst.contains("/") && (from.pathExtension.lowercased() == "md") == (to.pathExtension.lowercased() == "md")) else {
                throw FacetError("文件必须留在库内，且不能改变 Markdown 类型。")
            }
            if !src.contains("/") {
                guard !workspace.explicitLibraries, !dst.contains("/") else { throw FacetError("整库改名需要自动发现库和新的一级目录。") }
                ids.removeValue(forKey: src)
                ids[dest] = libraries.first { $0.id == id }?.manifest.id ?? dest
            } else if ids[dest] == nil {
                guard !workspace.explicitLibraries else { throw FacetError("目标库未列入 workspace.json。") }
                ids[dest] = dest
            }
            guard src.lowercased() != folder.lowercased() + "/facet.yaml", dst.lowercased() != dest.lowercased() + "/facet.yaml",
                  src == folder || dst != dest || !fm.fileExists(atPath: from.appendingPathComponent("facet.yaml").path) else {
                throw FacetError("不能单独移动库清单或改变库 ID 配置。")
            }
            var count = 1
            if directory {
                count = 0
                var failure: Error?
                let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
                guard let files = fm.enumerator(at: from, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                    failure = error
                    return false
                }) else { throw FacetError("无法枚举 \(src)") }
                for case let file as URL in files {
                    let info = try file.resourceValues(forKeys: keys)
                    guard info.isSymbolicLink != true, file.lastPathComponent.lowercased() != ".facet" else {
                        throw FacetError("不能移动符号链接或 .facet：\(file.path)")
                    }
                    if info.isRegularFile == true { count += 1 }
                }
                if let failure { throw failure }
            }
            report.count(id, moved: count)
        }
        for (folder, id) in ids {
            guard after.folders[id] == nil else { throw FacetError("移动后库 ID 重复：\(id)") }
            after.folders[id] = folder
            after.rules[id] = [Rule(include: ["**"])]
        }
        func moved(_ file: String) -> String {
            guard let (src, dst) = moves.first(where: { contains($0.0, file) }) else { return file }
            return dst + file.dropFirst(src.count)
        }
        func project(_ key: String) -> String {
            let file = moved(graph.physical(key))
            let pieces = file.split(separator: "/", maxSplits: 1)
            return ids[String(pieces[0])]! + "/" + pieces[1]
        }
        for (key, actual) in graph.assets {
            if key != actual && project(actual) != actual { throw FacetError("移动目标涉及符号链接：\(key)") }
            after.assets[project(key)] = project(actual)
        }
        for (key, doc) in documents {
            let new = project(key)
            if (key as NSString).lastPathComponent != (new as NSString).lastPathComponent {
                let name = ((new as NSString).lastPathComponent as NSString).deletingPathExtension
                after.notes[new] = Markdown(try String(contentsOf: doc.url, encoding: .utf8), filename: name).note
            } else {
                after.notes[new] = doc.note
            }
        }
        after.build()

        var writes = [String: Data]()
        for (key, doc) in documents {
            let new = project(key)
            var changes = [(Link, String)]()
            for link in doc.note.links {
                guard let old = graph.resolve(link, from: key).path else { continue }
                let target = project(old)
                guard old != target || key != new || graph.physical(old) != after.physical(target) else { continue }
                if link.target.isEmpty { continue }
                let parts = target.split(separator: "/", maxSplits: 1)
                let same = new.hasPrefix(parts[0] + "/")
                let record = after.physical(new).hasPrefix("records/")
                if same && !record && after.uniqueName(link.target, for: target) { continue }
                var value = record ? after.physical(target) : same ? String(parts[1]) : "@" + target
                if value.lowercased().hasSuffix(".md") && !link.target.lowercased().hasSuffix(".md") { value.removeLast(3) }
                if value == link.target { continue }
                if link.markdown {
                    value = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "()%")))!
                }
                changes.append((link, value))
            }
            guard !changes.isEmpty else { continue }
            let file = try workspace.file(graph.physical(key))
            let original = try String(contentsOf: file, encoding: .utf8)
            guard Markdown(original, filename: file.lastPathComponent).note.links == doc.note.links else {
                throw FacetError("预演期间链接已变更，请重新执行：\(key)")
            }
            let edited = NSMutableString(string: original)
            var starts = [0]
            for (i, unit) in original.utf16.enumerated() where unit == 10 { starts.append(i + 1) }
            for (link, value) in changes.reversed() {
                var range = link.range
                range.location += starts[link.line]
                edited.replaceCharacters(in: range, with: value)
            }
            let name = ((new as NSString).lastPathComponent as NSString).deletingPathExtension
            after.notes[new] = Markdown(edited as String, filename: name).note
            writes[after.physical(new)] = Data((edited as String).utf8)
            report.count(doc.library.id, edits: changes.count)
        }

        // 改写也可能改变标题或别名。重新建表并逐条验证，包括未改写的入链。
        after.build()
        for (key, doc) in documents {
            let new = project(key)
            let links = after.notes[new]!.links
            guard links.count == doc.note.links.count else { throw FacetError("自检失败，链接数量改变：\(key)") }
            for (before, rewritten) in zip(doc.note.links, links) {
                let edge = graph.resolve(before, from: key)
                guard let old = edge.path else { continue }
                let found = after.resolve(rewritten, from: new)
                guard found.path == project(old), edge.status != .ok || found.status == .ok,
                      before.anchor == rewritten.anchor, before.alias == rewritten.alias, before.embed == rewritten.embed else {
                    throw FacetError("自检失败：\(key) 第 \(before.line + 1) 行，\(before.target) 应指向 \(project(old))，实际为 \(found.path ?? found.status.rawValue)。")
                }
                report.verifiedLinks += 1
            }
        }

        let progress = ".facet/processing.json"
        let url = try workspace.file(progress)
        if fm.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            _ = try JSONDecoder().decode([ProgressEntry].self, from: data)
            let json = String(decoding: data, as: UTF8.self)
            let edited = NSMutableString(string: json)
            var edits = 0
            // 仅替换路径和结果字符串，保留未知字段、空白和字段顺序。
            for field in json.matches(of: /"(path|result)"\s*:\s*("(?:[^"\\]|\\.)*")/).reversed() {
                let text = try JSONDecoder().decode(String.self, from: Data(field.2.utf8))
                let updated: String
                if field.1 == "path" {
                    updated = moved(text)
                } else {
                    guard let link = Markdown.links(in: text, line: 0).first,
                          let old = graph.recordTarget(link) else { continue }
                    let target = project(old)
                    var value = after.physical(target)
                    if value == graph.physical(old) { continue }
                    if value.lowercased().hasSuffix(".md") && !link.target.lowercased().hasSuffix(".md") { value.removeLast(3) }
                    updated = (text as NSString).replacingCharacters(in: link.range, with: value)
                    guard let parsed = Markdown.links(in: updated, line: 0).first, after.recordTarget(parsed) == target else {
                        throw FacetError("自检失败：\(progress) 中的 \(text)")
                    }
                }
                guard updated != text else { continue }
                edited.replaceCharacters(in: NSRange(field.2.startIndex..<field.2.endIndex, in: json), with: try quoted(updated))
                edits += 1
            }
            if edits > 0 {
                writes[progress] = Data((edited as String).utf8)
                report.count(".facet", edits: edits)
            }
        }

        if apply {
            var redirects = [String: String]()
            if fm.fileExists(atPath: try workspace.file(".facet/log").path) {
                for (key, doc) in documents {
                    let new = project(key)
                    guard key != new else { continue }
                    redirects[key] = new
                    let parts = new.split(separator: "/", maxSplits: 1)
                    let base = String(parts[0]) + ":" + (doc.note.id ?? String(parts[1]))
                    for card in doc.cards {
                        guard let id = card.id else { continue }
                        redirects[id] = base + (card.block.map { "#^" + $0 } ?? "")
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
                let now = Date()
                try workspace.appendLog([PointEvent(type: "point.move", at: now, id: "", redirects: redirects)], at: now)
            }
        }
        return report
    }
}
