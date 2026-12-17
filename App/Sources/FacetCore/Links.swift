import Foundation

public enum LinkStatus: String, Encodable, Sendable {
    case ok, broken, ambiguous, missingAnchor, outOfScope
}

public struct ResolvedLink: Encodable, Sendable {
    public let path: String?
    public let anchor: String?
    public let embed: Bool
    public let status: LinkStatus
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
struct LinkGraph: Sendable {
    var folders = [String: String]()
    var rules = [String: [Rule]]()
    var notes = [String: Note]()
    var assets = [String: String]()
    private var paths = [String: Set<String>]()
    private var names = [String: Set<String>]()

    mutating func build() {
        paths.removeAll()
        names.removeAll()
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

    func uniqueName(_ name: String, for path: String) -> Bool {
        guard !name.contains("/") else { return false }
        let id = path.prefix { $0 != "/" }
        return names[(id + "/" + name).lowercased()] == [path]
    }

    func resolve(_ link: Link, from source: String?) -> ResolvedLink {
        func result(_ status: LinkStatus, _ path: String? = nil) -> ResolvedLink {
            ResolvedLink(path: path, anchor: link.anchor, embed: link.embed, status: status)
        }
        func found(_ path: String) -> ResolvedLink {
            if let anchor = link.anchor, !anchor.isEmpty, let note = notes[path] {
                let valid = anchor.hasPrefix("^") ? note.blocks.contains { $0.id == anchor.dropFirst() }
                    : note.anchors.contains(anchor) || note.headings.contains {
                        let title = $0.path.last!.lowercased()
                        if title == anchor.lowercased() { return true }
                        return link.markdown && title.filter { $0.isLetter || $0.isNumber || " -_".contains($0) }
                            .replacing(" ", with: "-") == anchor.lowercased()
                    }
                if !valid { return result(.missingAnchor, path) }
            }
            return result(.ok, path)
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
            if !allowed.contains(where: { $0.matches(relative) || $0.matches(relative + ".md") }) {
                return result(.outOfScope)
            }
            return result(.broken)
        }
        if target.hasPrefix("@") {
            return lookup(String(parts[0].dropFirst()), Array(parts.dropFirst()))
        }
        guard let id = origin.first else { return lookup(parts[0], Array(parts.dropFirst())) }
        if folders[id] == "records", let library = folders.first(where: { target.hasPrefix($0.value + "/") }) {
            return lookup(library.key, Array(parts.dropFirst(library.value.split(separator: "/").count)))
        }
        let relative = target.hasPrefix("./") || target.hasPrefix("../")
        if relative || link.markdown {
            let nearby = lookup(id, parts, base: Array(origin.dropFirst().dropLast()))
            if relative || nearby.status != .broken { return nearby }
        }
        let local = lookup(id, parts)
        if local.path != nil || local.status == .ambiguous { return local }
        if !link.markdown, origin.count > 2 {
            let nearby = lookup(id, parts, base: Array(origin.dropFirst().dropLast()))
            if nearby.path != nil || nearby.status == .ambiguous { return nearby }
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

    mutating func rebuildLinks() {
        graph.build()
        connections.removeAll()
        diagnostics = LinkCheck()
        for path in documents.keys.sorted() {
            for link in documents[path]!.note.links {
                let edge = graph.resolve(link, from: path)
                diagnostics.add(link, from: path, status: edge.status)
                guard let other = edge.path else { continue }
                connections[path, default: Connections()].outgoing.append(.init(path: other, anchor: edge.anchor, embed: edge.embed))
                connections[other, default: Connections()].incoming.append(.init(path: path, anchor: edge.anchor, embed: edge.embed))
            }
        }
    }
}

extension LinkGraph {
    func physical(_ path: String) -> String {
        let parts = path.split(separator: "/", maxSplits: 1)
        return folders[String(parts[0])]! + "/" + parts[1]
    }

    func recordTarget(_ link: Link) -> String? {
        guard let records = folders.first(where: { $0.value == "records" }) else { return nil }
        guard !link.target.isEmpty else { return nil }
        return resolve(link, from: records.key).path
    }
}

extension Index {
    package func resultPath(_ result: String) throws -> String {
        guard let link = Markdown.links(in: result, line: 0).first else { throw FacetError.denied }
        if link.target == ".facet/reading" || link.target.hasPrefix(".facet/memory/") {
            return link.target + ".md"
        }
        guard let path = graph.recordTarget(link) else { throw FacetError.denied }
        return graph.physical(path)
    }
}
