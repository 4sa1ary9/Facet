import Foundation

public struct Entry: Encodable {
    public let library: String
    let path: String?
    public let title: String
    var type: String?
    var id: String?
    var block: String?
    var back: String?
    var answer: Heading?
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
            let answer = block.id.hasPrefix("p-") ? note.headings.last {
                $0.level == 3 && $0.line <= block.line && block.line < $0.end
            } : nil
            result.append(Entry(library: library.id, path: path, title: answer?.path.last ?? block.question,
                                id: key + "#^" + block.id, block: block.id, answer: answer))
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
        let notes: [String]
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
            }.map { Entry(library: $0.id, path: nil, title: $0.manifest.description ?? "Markdown 知识库") }
        }
        if filter == "cards" { return docs.flatMap(\.cards) }
        guard ["papers", "wiki", "documents"].contains(filter) else {
            throw FacetError("无效的 filter，请使用 libraries、documents、papers、wiki 或 cards。")
        }
        return docs.compactMap { doc in
            if filter == "papers" && !doc.library.isPaper(doc.relative) { return nil }
            if filter == "wiki" && !doc.library.isWiki(doc.relative) { return nil }
            return Entry(library: doc.library.id, path: doc.path, title: doc.note.title, type: doc.note.type)
        }
    }

    private var foldedPaths: [String: [String]] {
        Dictionary(grouping: documents.keys, by: { $0.lowercased() })
    }

    public func links(_ path: String) throws -> Connections {
        let current = try document(path)
        let paths = foldedPaths
        var names: [String: Set<String>] = [:]
        for doc in documents.values {
            for name in [doc.url.deletingPathExtension().lastPathComponent, doc.note.title] + doc.note.aliases {
                names[(doc.library.id + "/" + name).lowercased(), default: []].insert(doc.path)
            }
        }
        func resolve(_ target: String, from doc: Document) -> String? {
            if target.isEmpty { return doc.path }
            guard !target.hasPrefix("/"), !target.contains("\0") else { return nil }
            let library = doc.library
            let name = target.lowercased().hasSuffix(".md") ? String(target.dropLast(3)) : target
            let local = library.id + "/" + name
            let relative = target.hasPrefix("../") || target.hasPrefix("./")
            let folder = (doc.path as NSString).deletingLastPathComponent
            let sibling = ("/" + folder + "/" + name + ".md" as NSString).standardizingPath
            let nearby = String(sibling.dropFirst())
            let candidates = relative ? [nearby] : [local + ".md", nearby, name + ".md"]
            for candidate in candidates {
                if candidate == nearby && !candidate.hasPrefix(library.id + "/") { continue }
                if documents[candidate] != nil { return candidate }
                if let matches = paths[candidate.lowercased()], matches.count == 1 { return matches.first }
            }
            if !relative, let matches = names[local.lowercased()], matches.count == 1 { return matches.first }
            guard doc.path == current.path, !(target as NSString).pathExtension.isEmpty,
                  !target.lowercased().hasSuffix(".md") else { return nil }
            let base = relative ? doc.url.deletingLastPathComponent() : library.root
            let asset = base.appendingPathComponent(target).resolvingSymlinksInPath().standardizedFileURL
            let root = library.root.path + "/"
            guard asset.path.hasPrefix(root) else { return nil }
            let file = String(asset.path.dropFirst(root.count))
            guard !file.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  rules[library.id]?.contains(where: { $0.matches(file) }) == true,
                  (try? asset.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
            return library.id + "/" + file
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
        let lines = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        let paths = foldedPaths
        var i = 0
        while i < lines.count {
            let line = lines[i]
            i += 1
            guard let task = line.firstMatch(of: /^(\s*)[-*] \[([ xX])\] (.+)$/) else { continue }
            let text = String(task.3)
            var notes: [String] = []
            while i < lines.count {
                let child = lines[i]
                if !child.trimmingCharacters(in: .whitespaces).isEmpty {
                    guard child.prefix(while: \.isWhitespace).count > task.1.count else { break }
                    notes.append(child)
                }
                i += 1
            }
            let links = Markdown.links(in: ([text] + notes).joined(separator: "\n"), line: 0)
            guard !links.isEmpty, links.allSatisfy({ link in
                let path = link.target.lowercased().hasSuffix(".md") ? link.target : link.target + ".md"
                return documents[path] != nil || paths[path.lowercased()]?.count == 1
            }) else { continue }
            result.items.append(.init(done: task.2 != " ", text: text, notes: notes))
        }
        return result
    }
}
