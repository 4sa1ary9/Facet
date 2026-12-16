import Foundation

public struct Entry: Encodable {
    let library: String
    let path: String?
    let title: String
    var type: String?
    var id: String?
    var block: String?
    var back: String?
}

extension Document {
    var cards: [Entry] {
        let rules = library.manifest.cards
        if rules == nil && ["career/qbank-practice.md", "career/pbank-practice.md"].contains(relative) { return [] }
        let key = library.id + ":" + (note.id ?? relative)
        var result: [Entry] = []
        let applicable = rules?.filter { rule in
            let from = library.layer(rule.from)
            return relative == from || relative.hasPrefix(from + "/")
        }
        let back = rules == nil && library.isWiki(relative)
            ? "核心理解" : applicable?.compactMap(\.back).first
        if let back, !["AGENTS.md", "README.md"].contains(url.lastPathComponent) {
            result.append(Entry(library: library.id, path: path, title: note.title, id: key, back: back))
        }
        let patterns = applicable?.compactMap(\.block) ?? ["^q-*", "^p-*"]
        for block in note.blocks where patterns.contains(where: { fnmatch($0, "^" + block.id, 0) == 0 }) {
            result.append(Entry(library: library.id, path: path, title: block.question,
                                id: key + "#^" + block.id, block: block.id))
        }
        return result
    }
}

public struct Connections: Encodable {
    struct Edge: Encodable {
        let path: String
        let anchor: String?
        let embed: Bool
    }
    var outgoing: [Edge] = []
    var incoming: [Edge] = []
}

public struct Plan: Encodable {
    struct Item: Encodable {
        let done: Bool
        let text: String
    }
    let date: String
    var items: [Item] = []
}

extension Index {
    public func list(library: String? = nil, mode: String? = nil, filter: String = "libraries") throws -> [Entry] {
        let docs = try filtered(library: library, mode: mode).sorted { $0.path < $1.path }
        if filter == "libraries" {
            return libraries.filter { lib in
                (library == nil || lib.id == library) && (mode == nil || docs.contains { $0.library.id == lib.id })
            }.map { Entry(library: $0.id, path: nil, title: $0.manifest.description ?? $0.id) }
        }
        if filter == "cards" { return docs.flatMap(\.cards) }
        guard ["papers", "wiki", "documents"].contains(filter) else {
            throw FacetError("filter 可选 libraries、papers、cards、wiki、documents")
        }
        return docs.compactMap { doc in
            if filter == "papers" && !doc.library.isPaper(doc.relative) { return nil }
            if filter == "wiki" && !doc.library.isWiki(doc.relative) { return nil }
            return Entry(library: doc.library.id, path: doc.path, title: doc.note.title, type: doc.note.type)
        }
    }

    public func links(_ path: String) throws -> Connections {
        let current = try document(path)
        var names: [String: Set<String>] = [:]
        for doc in documents.values {
            for name in [doc.url.deletingPathExtension().lastPathComponent, doc.note.title] + doc.note.aliases {
                names[doc.library.id + "/" + name, default: []].insert(doc.path)
            }
        }
        func resolve(_ target: String, from doc: Document) -> String? {
            if target.isEmpty { return doc.path }
            let name = target.hasSuffix(".md") ? String(target.dropLast(3)) : target
            let local = doc.library.id + "/" + name
            let folder = (doc.path as NSString).deletingLastPathComponent
            let sibling = String(("/" + folder + "/" + name + ".md" as NSString).standardizingPath.dropFirst())
            for candidate in [local + ".md", sibling, name + ".md"] where documents[candidate] != nil {
                return candidate
            }
            if let paths = names[local], paths.count == 1 { return paths.first }
            if doc.path == current.path, !(target as NSString).pathExtension.isEmpty,
               !target.hasPrefix("/"), !target.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
               rules[doc.library.id]?.contains(where: { $0.matches(target) }) == true {
                let asset = doc.library.root.appendingPathComponent(target)
                if asset.resolvingSymlinksInPath().path == asset.path,
                   FileManager.default.fileExists(atPath: asset.path) { return doc.library.id + "/" + target }
            }
            return nil
        }
        var result = Connections()
        for doc in documents.values {
            for link in doc.note.links {
                guard let other = resolve(link.target, from: doc) else { continue }
                if doc.path == current.path {
                    result.outgoing.append(.init(path: other, anchor: link.anchor, embed: link.embed))
                }
                if other == current.path {
                    result.incoming.append(.init(path: doc.path, anchor: link.anchor, embed: link.embed))
                }
            }
        }
        result.incoming.sort { $0.path < $1.path }
        return result
    }

    public func today(at date: Date = Date()) throws -> Plan {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        var result = Plan(date: formatter.string(from: date))
        let file = planDirectory.appendingPathComponent(result.date + ".md")
        guard FileManager.default.fileExists(atPath: file.path) else { return result }
        guard file.resolvingSymlinksInPath().path == file.path else { throw FacetError.denied }
        for line in try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines) {
            guard let task = line.firstMatch(of: /^\s*[-*] \[([ xX])\] (.+)$/) else { continue }
            let text = String(task.2)
            let links = Markdown.links(in: text, line: 0)
            guard !links.isEmpty, links.allSatisfy({ link in
                let path = link.target.hasSuffix(".md") ? link.target : link.target + ".md"
                return documents[path] != nil
            }) else { continue }
            result.items.append(.init(done: task.1 != " ", text: text))
        }
        return result
    }
}
