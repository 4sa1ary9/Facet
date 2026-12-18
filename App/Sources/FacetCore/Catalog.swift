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
    var isGuide: Bool { ["AGENTS.md", "README.md"].contains(url.lastPathComponent) }
    var isWiki: Bool { relative.hasPrefix(library.layer("wiki") + "/") && !isGuide }

    struct Card {
        let title: String
        var block: Block?
        var back: String?
        var answer: Heading?
    }

    func cardID(_ card: Card, at destination: String? = nil) -> String {
        let parts = (destination ?? path).split(separator: "/", maxSplits: 1)
        let key = String(parts[0]) + ":" + (note.id ?? String(parts[1]))
        return key + (card.block.map { "#^" + $0.id } ?? "")
    }

    var cards: [Card] {
        let rules = library.manifest.cards
        if rules == nil && [library.careerPrefix + "qbank-practice.md", library.careerPrefix + "pbank-practice.md"].contains(relative) { return [] }
        var result: [Card] = []
        let applicable = rules?.filter { rule in
            let from = library.layer(rule.from)
            return relative == from || relative.hasPrefix(from + "/")
        }
        let back = rules == nil && isWiki ? "核心理解" : applicable?.compactMap(\.back).first
        if let back, !isGuide {
            result.append(Card(title: note.title, back: back))
        }
        let patterns = applicable?.compactMap(\.block) ?? ["^q-*", "^p-*"]
        for block in note.blocks where patterns.contains(where: { fnmatch($0, "^" + block.id, 0) == 0 }) {
            let answer = block.id.hasPrefix("p-") ? note.heading(at: block.line, level: 3) : nil
            result.append(Card(title: answer?.path.last ?? block.question, block: block, answer: answer))
        }
        return result
    }
}

public struct Connections: Encodable, Sendable {
    public struct Edge: Encodable, Sendable {
        public let path: String
        public let anchor: String?
        public let embed: Bool
        // 仅供工作台定位，保持 CLI 和 MCP 的 links 输出不变。
        let sourceLine: Int
        enum CodingKeys: CodingKey { case path, anchor, embed }
    }
    public internal(set) var outgoing: [Edge] = []
    public internal(set) var incoming: [Edge] = []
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
    private enum ListFilter: String, CaseIterable { case libraries, documents, papers, wiki, cards }
    public static let defaultFilter = ListFilter.libraries.rawValue
    package static let filterNames = ListFilter.allCases.map(\.rawValue)

    public func list(library: String? = nil, mode: String? = nil, filter: String = defaultFilter) throws -> [Entry] {
        let docs = try filtered(library: library, mode: mode).sorted { $0.path < $1.path }
        guard let kind = ListFilter(rawValue: filter) else {
            throw FacetError("无效的 filter，请使用 \(Self.filterNames.joined(separator: "、"))。")
        }
        switch kind {
        case .libraries:
            return libraries.filter { lib in
                (library == nil || lib.id == library) && (mode == nil || docs.contains { $0.library.id == lib.id })
            }.map { Entry(library: $0.id, path: nil, title: $0.manifest.description ?? "Markdown 知识库") }
        case .cards:
            return docs.flatMap { doc in
                doc.cards.map { card in
                    Entry(library: doc.library.id, path: doc.path, title: card.title, id: doc.cardID(card),
                          block: card.block?.id, back: card.back, answer: card.answer)
                }
            }
        case .documents, .papers, .wiki:
            return docs.compactMap { doc in
                if kind == .papers && !doc.library.isPaper(doc.relative) { return nil }
                if kind == .wiki && !doc.isWiki { return nil }
                return Entry(library: doc.library.id, path: doc.path, title: doc.note.title, type: doc.note.type)
            }
        }
    }

    public func links(_ path: String) throws -> Connections {
        connections[try document(path).path] ?? Connections()
    }

    public func today(at date: Date = Date()) throws -> Plan {
        var result = Plan(date: localDay(date))
        // 只用本次索引范围内的文档构造链接，不向受限调用方返回愿望或跨库推荐理由。
        let reading = try ReadingPlan(self)
        for item in reading.latest.values.sorted(by: { $0.path < $1.path }) where item.day == result.date {
            guard item.pending || item.action == .done, let path = reading.targets[item.path] else { continue }
            result.items.append(.init(done: item.action == .done, text: "[[\(path)]]", notes: []))
        }
        let file = try workspace.file(".facet/plans/" + result.date + ".md")
        guard FileManager.default.fileExists(atPath: file.path) else { return result }
        let lines = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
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
            guard links.contains(where: { !$0.markdown }), links.allSatisfy({
                graph.resolve($0, from: nil).path != nil
            }) else { continue }
            result.items.append(.init(done: task.2 != " ", text: text, notes: notes))
        }
        return result
    }
}
