import Foundation

public enum LinkStatus: String, Encodable, Sendable {
    case ok, broken, ambiguous, missingAnchor, outOfScope
}

public struct ResolvedLink: Encodable, Sendable {
    public let path: String?
    public let anchor: String?
    public let embed: Bool
    public let status: LinkStatus
    public let line: Int?
    fileprivate var hasMatch: Bool { path != nil || status == .ambiguous }
    public var library: String? { path.map { String($0.prefix { $0 != "/" }) } }
    public var relative: String? { path.map { String($0.drop { $0 != "/" }.dropFirst()) } }
}

public struct LinkCheck: Encodable, Sendable {
    public struct Issue: Encodable, Sendable {
        public let path: String
        public let line: Int
        public let target: String
        public let anchor: String?
        public let status: LinkStatus
    }
    public private(set) var issues = [Issue]()
    public private(set) var total = 0
    public private(set) var broken = 0
    public private(set) var ambiguous = 0
    public private(set) var missingAnchor = 0

    mutating func add(_ link: Link, from path: String, status: LinkStatus) {
        switch status {
        case .broken: broken += 1
        case .ambiguous: ambiguous += 1
        case .missingAnchor: missingAnchor += 1
        default: return
        }
        total += 1
        issues.append(Issue(path: path, line: link.line, target: link.target, anchor: link.anchor, status: status))
    }
}

// 路径以库 ID 开头。预演时用移动后的路径和笔记构造同一张表，不访问尚不存在的文件。
extension Note {
    func line(for link: Link) -> Int? {
        guard let anchor = link.anchor, !anchor.isEmpty else { return nil }
        if anchor.hasPrefix("^") {
            return blocks.first { $0.id == anchor.dropFirst() }?.line
        }
        let name = anchor.lowercased()
        return headings.first {
            let title = $0.path.last!.lowercased()
            if title == name { return true }
            return link.markdown && title.filter { $0.isLetter || $0.isNumber || " -_".contains($0) }
                .replacing(" ", with: "-") == name
        }?.line
    }
}

struct LinkGraph: Sendable {
    let folders: [String: String]
    private let orderedFolders: [(String, String)]
    private let rules: [String: Rule]
    let notes: [String: Note]
    let assets: [String: String]
    private var paths = [String: Set<String>]()
    private var names = [String: Set<String>]()

    init(folders: [(String, String)], rules: [String: Rule], notes: [String: Note], assets: [String: String]) {
        self.folders = Dictionary(uniqueKeysWithValues: folders)
        orderedFolders = folders
        self.rules = rules
        self.notes = notes
        self.assets = assets
        for (key, target) in assets {
            paths[key.lowercased(), default: []].insert(target)
            let parts = key.split(separator: "/")
            names[(parts[0] + "/" + parts.last!).lowercased(), default: []].insert(target)
        }
        for (key, note) in notes {
            paths[key.lowercased(), default: []].insert(key)
            let prefix = String(key.prefix { $0 != "/" }) + "/"
            let filename = (key as NSString).lastPathComponent
            for name in [filename, String(filename.dropLast(3)), note.title] + note.aliases {
                names[(prefix + name).lowercased(), default: []].insert(key)
            }
        }
    }

    func analyze() -> ([String: Connections], LinkCheck) {
        var connections = [String: Connections]()
        var diagnostics = LinkCheck()
        for (path, note) in notes.sorted(by: { $0.key < $1.key }) {
            for link in note.links {
                let edge = resolve(link, from: path)
                diagnostics.add(link, from: path, status: edge.status)
                guard let other = edge.path else { continue }
                connections[path, default: Connections()].outgoing.append(.init(path: other, anchor: edge.anchor, embed: edge.embed, sourceLine: link.line))
                connections[other, default: Connections()].incoming.append(.init(path: path, anchor: edge.anchor, embed: edge.embed, sourceLine: link.line))
            }
        }
        return (connections, diagnostics)
    }

    func uniqueName(_ name: String, for path: String) -> Bool {
        guard !name.contains("/") else { return false }
        let id = path.prefix { $0 != "/" }
        return names[(id + "/" + name).lowercased()] == [path]
    }

    func resolve(_ link: Link, from source: String?) -> ResolvedLink {
        func result(_ status: LinkStatus, _ path: String? = nil, line: Int? = nil) -> ResolvedLink {
            ResolvedLink(path: path, anchor: link.anchor, embed: link.embed, status: status, line: line)
        }
        func found(_ path: String) -> ResolvedLink {
            guard let anchor = link.anchor, !anchor.isEmpty, let note = notes[path] else { return result(.ok, path) }
            let line = note.line(for: link)
            if line == nil && !anchor.hasPrefix("^") && note.anchors.contains(anchor) { return result(.ok, path) }
            return result(line == nil ? .missingAnchor : .ok, path, line: line)
        }
        func unique(_ matches: Set<String>) -> ResolvedLink {
            matches.count == 1 ? found(matches.first!) : result(.ambiguous)
        }
        let target = link.target
        if target.isEmpty, let source { return found(source) }
        guard !target.hasPrefix("/"), !target.contains("\0") else { return result(.broken) }
        let origin = source?.split(separator: "/").map(String.init) ?? []
        let parts = target.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        func lookup(_ id: String, _ components: [String], base: [String] = []) -> ResolvedLink {
            guard folders[id] != nil else { return result(.broken) }
            guard let allowed = rules[id] else { return result(.outOfScope) }
            var stack = base
            for part in components {
                if part == "." { continue }
                if part == ".." {
                    guard !stack.isEmpty else { return result(.broken) }
                    stack.removeLast()
                } else {
                    guard !part.isEmpty, !part.hasPrefix(".") else { return result(.broken) }
                    stack.append(part)
                }
            }
            guard !stack.isEmpty else { return result(.broken) }
            let relative = stack.joined(separator: "/")
            let key = id + "/" + relative
            let candidates = relative.lowercased().hasSuffix(".md") ? [key] : [key, key + ".md"]
            for candidate in candidates {
                if notes[candidate] != nil { return found(candidate) }
                if let asset = assets[candidate] { return found(asset) }
                if let hits = paths[candidate.lowercased()] { return unique(hits) }
            }
            if !allowed.matches(relative) && !allowed.matches(relative + ".md") {
                return result(.outOfScope)
            }
            return result(.broken)
        }
        if target.hasPrefix("@") {
            return lookup(String(parts[0].dropFirst()), Array(parts.dropFirst()))
        }
        guard let id = origin.first else { return lookup(parts[0], Array(parts.dropFirst())) }
        if folders[id] == Workspace.recordsDirectory {
            // 记录用真实路径。父子库可能同时覆盖该文件，按工作区顺序取范围内的第一个。
            var failure: LinkStatus?
            for (library, folder) in orderedFolders where target.hasPrefix(folder + "/") {
                let edge = lookup(library, Array(parts.dropFirst(folder.split(separator: "/").count)))
                if edge.hasMatch { return edge }
                if failure == nil || edge.status == .broken { failure = edge.status }
            }
            if let failure { return result(failure) }
        }
        let relative = target.hasPrefix("./") || target.hasPrefix("../")
        if relative || link.markdown {
            let nearby = lookup(id, parts, base: Array(origin.dropFirst().dropLast()))
            if relative || nearby.status != .broken { return nearby }
        }
        let local = lookup(id, parts)
        if local.hasMatch { return local }
        if !link.markdown, origin.count > 2 {
            let nearby = lookup(id, parts, base: Array(origin.dropFirst().dropLast()))
            if nearby.hasMatch { return nearby }
        }
        if parts.count == 1, let hits = names[(id + "/" + target).lowercased()] { return unique(hits) }
        // 兼容旧笔记中带库 ID 的完整路径。同库路径优先。
        if local.status == .broken, parts.count > 1, folders[parts[0]] != nil {
            return lookup(parts[0], Array(parts.dropFirst()))
        }
        return local
    }
}

extension Index {
    public func resolve(_ markup: String, from path: String) throws -> ResolvedLink {
        let links = Markdown.links(in: markup, line: 0)
        guard links.count == 1 else { throw FacetError("请传入一条本地链接。") }
        return graph.resolve(links[0], from: try document(path).path)
    }

    public func check() -> LinkCheck { diagnostics }

    package func citations(_ text: String, from path: String?) -> [ResolvedLink] {
        Markdown.links(in: text, line: 0).compactMap {
            let result = graph.resolve($0, from: path)
            guard let path = result.path, documents[path] != nil else { return nil }
            return result
        }
    }

    package struct Reference: Sendable {
        package let path: String
        package let line: Int
        package let context: String?
    }

    package func references(to path: String) throws -> [Reference] {
        var seen = [String: Set<Int>]()
        return try links(path).incoming.compactMap { edge in
            guard edge.path != path, let note = documents[edge.path]?.note else { return nil }
            let line = edge.sourceLine
            let question = note.blocks.first { $0.line <= line && line < $0.end && $0.id.hasPrefix("q-") }
            let heading = note.heading(at: line)
            let project = note.heading(at: line, level: 3)
            let projectQuestion = project.flatMap { section in
                note.blocks.contains { $0.id.hasPrefix("p-") && (section.line..<section.end).contains($0.line) } ? section : nil
            }
            let start = question?.line ?? projectQuestion?.line ?? line
            guard seen[edge.path, default: []].insert(start).inserted else { return nil }
            return Reference(path: edge.path, line: start, context: question?.question ?? (projectQuestion ?? heading)?.path.last)
        }
    }
}

extension LinkGraph {
    func physical(_ path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 1)
        return folders[String(parts[0])]! + "/" + parts[1]
    }

    // 父库可能跳过隐藏目录或包内容，已有文件只认实际索引的来源。
    func sourcePaths(for file: String, includingMissing: Bool = false) -> [String] {
        orderedFolders.compactMap { id, folder in
            guard file.hasPrefix(folder + "/") else { return nil }
            let path = id + file.dropFirst(folder.count)
            if notes[path] != nil || (assets[path] == path && path.lowercased().hasSuffix(".pdf")) { return path }
            guard includingMissing, rules[id]?.matches(String(file.dropFirst(folder.count + 1))) == true else { return nil }
            return path
        }
    }

    func recordTarget(_ link: Link) -> String? {
        guard let records = folders.first(where: { $0.value == Workspace.recordsDirectory }) else { return nil }
        guard !link.target.isEmpty else { return nil }
        return resolve(link, from: records.key).path
    }
}

extension Index {
    package func libraryPaths(for path: String) -> [String] {
        guard libraries.count > 1, let slash = path.firstIndex(of: "/"),
              let folder = graph.folders[String(path[..<slash])] else { return [path] }
        // 已删除的资料仍需配对旧日志中的固定和解除事件。
        let missing = documents[path] == nil && graph.assets[path] == nil
        let paths = graph.sourcePaths(for: folder + path[slash...], includingMissing: missing)
        return paths.contains(path) ? paths : [path]
    }

    func preferredPath(_ key: String) -> String { libraryPaths(for: key).first ?? key }

    package func recentNotes(in inbox: Inbox) -> [String] {
        var seen = Set<String>()
        return inbox.recentResults.compactMap { result in
            guard let link = Markdown.links(in: result, line: 0).first,
                  let path = graph.recordTarget(link), let doc = documents[path],
                  doc.library.writableFolder(in: workspace.root) != nil, seen.insert(path).inserted else { return nil }
            return path
        }
    }

    package func resultPath(_ result: String) throws -> String {
        guard let link = Markdown.links(in: result, line: 0).first else { throw FacetError.denied }
        if link.target == Workspace.readingTarget || link.target.hasPrefix(Workspace.memoryDirectory + "/") {
            return link.target + ".md"
        }
        guard let path = graph.recordTarget(link) else { throw FacetError.denied }
        return graph.physical(path)
    }
}

package struct LinkDestination: Sendable {
    package enum Kind: Sendable { case raw, wiki, paper, note, attachment }
    package let kind: Kind
    package let library: String
    package let relative: String
    package let title: String
    package let aliases: [String]
    package var path: String { library + "/" + relative }
    package var isNote: Bool { kind != .attachment }

    package static func quickOpen(_ query: String, in items: [Self], recent: [String],
                                  fuzzy: (String) -> Int?) -> [(item: Self, alias: String?)] {
        typealias Rank = (tier: Int, raw: Int, recent: Int, score: Int)
        var results = [(item: Self, alias: String?, rank: Rank)]()
        for item in items where item.isNote {
            let path = item.path
            var alias: String?
            var score = 0
            let tier: Int
            if item.title.caseInsensitiveCompare(query) == .orderedSame { tier = 0 }
            else if item.title.range(of: query, options: [.anchored, .caseInsensitive]) != nil { tier = 1 }
            else if item.title.localizedCaseInsensitiveContains(query) { tier = 2 }
            else if let hit = item.aliases.first(where: { $0.localizedCaseInsensitiveContains(query) }) {
                alias = hit
                tier = 3
            } else if path.localizedCaseInsensitiveContains(query) { tier = 4 }
            else {
                let labels = [item.title, item.relative] + item.aliases
                let matches = labels.enumerated().compactMap { index, label in
                    fuzzy(label).map { (index, $0) }
                }
                guard let best = matches.max(by: { $0.1 < $1.1 }) else { continue }
                tier = 5
                score = best.1
                if best.0 >= 2 { alias = labels[best.0] }
            }
            let raw = item.kind == .raw ? 1 : 0
            let rank = (tier, raw, recent.firstIndex(of: path) ?? .max, -score)
            results.append((item, alias, rank))
        }
        return results.sorted { $0.rank < $1.rank }.map { ($0.item, $0.alias) }
    }

    package func matchScore(_ query: String, fuzzy: (String) -> Int?) -> Int? {
        let name = (relative as NSString).lastPathComponent
        let stem = isNote ? String(name.dropLast(3)) : name
        func exact(_ value: String) -> Bool { value.caseInsensitiveCompare(query) == .orderedSame }
        if query.contains("/") {
            let full = path
            if exact(full) || (isNote && exact(String(full.dropLast(3)))) { return 1300 }
            if full.localizedCaseInsensitiveContains(query) { return 900 }
        }
        if exact(title) { return 1200 }
        if exact(stem) { return 1100 }
        if aliases.contains(where: exact) { return 1000 }
        let labels = [title, stem, relative] + aliases
        return labels.compactMap(fuzzy).max()
    }

    package func target(from source: String) -> String {
        let name = isNote ? String(relative.dropLast(3)) : relative
        return source == library ? name : "@\(library)/\(name)"
    }
}

extension Index {
    package var destinations: [LinkDestination] {
        var items = documents.values.map { doc in
            let kind: LinkDestination.Kind
            if doc.isRaw { kind = .raw }
            else if doc.isWiki { kind = .wiki }
            else if doc.library.isPaper(doc.relative) { kind = .paper }
            else { kind = .note }
            return LinkDestination(kind: kind, library: doc.library.id, relative: doc.relative,
                                   title: doc.note.title, aliases: doc.note.aliases)
        }
        for (key, path) in graph.assets where key == path {
            let parts = path.split(separator: "/", maxSplits: 1)
            items.append(LinkDestination(kind: .attachment, library: String(parts[0]), relative: String(parts[1]),
                                         title: (path as NSString).lastPathComponent, aliases: []))
        }
        return items.sorted { $0.path < $1.path }
    }

    package func fileURL(for path: String) throws -> URL {
        if let target = graph.assets[path], let library = libraries.library(for: target) {
            let url = library.fileURL(for: target)
            guard url.matchesResolvedPath,
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw FacetError.denied }
            return url
        }
        return try document(path).url
    }
}
