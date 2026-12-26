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
    static func isGuide(_ name: String) -> Bool { name == "AGENTS.md" || name == "README.md" }
    var isGuide: Bool { Self.isGuide(url.lastPathComponent) }
    var isRaw: Bool { library.protectsRawFile(url) }
    var isWiki: Bool { relative.hasPrefix(library.wikiPrefix) && !isGuide }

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

    var cards: [Card] { note.cards(in: library, relative: relative) }
}

extension Note {
    func answerHeading(for block: Block) -> Heading? {
        block.id.hasPrefix("p-") ? heading(at: block.line, level: 3) : nil
    }

    func cards(in library: Library, relative: String) -> [Document.Card] {
        let isWiki = relative.hasPrefix(library.wikiPrefix)
        let rules = library.cardRules
        if rules == nil && [library.careerPrefix + "qbank-practice.md", library.careerPrefix + "pbank-practice.md"].contains(relative) { return [] }
        var result: [Document.Card] = []
        let applicable = rules?.filter { rule in
            relative == rule.from || relative.hasPrefix(rule.from + "/")
        }
        let back = rules == nil && isWiki ? "核心理解" : applicable?.compactMap(\.back).first
        if let back, !Document.isGuide((relative as NSString).lastPathComponent) {
            result.append(.init(title: title, back: back))
        }
        let patterns = applicable?.compactMap(\.block) ?? ["^q-*", "^p-*"]
        for block in blocks where patterns.contains(where: { fnmatch($0, "^" + block.id, 0) == 0 }) {
            let answer = answerHeading(for: block)
            result.append(.init(title: answer?.path.last ?? block.question, block: block, answer: answer))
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
    package struct Item: Encodable, Sendable {
        package let done: Bool
        package let text: String
        package let notes: [String]
        package var target: ResolvedLink?
        enum CodingKeys: CodingKey { case done, text, notes }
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
            }.map { Entry(library: $0.id, path: nil, title: $0.description ?? "Markdown 知识库") }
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
        let log = try WorkspaceLog(workspace, for: .today, through: date)
        let reading = ReadingPlan(self, events: log.reading)
        var readingRows = [String: Int]()
        for item in reading.entries(on: result.date) {
            guard let path = reading.targets[item.path] else { continue }
            let text = "[[\(path)]]"
            readingRows[text] = result.items.count
            result.items.append(.init(done: item.action == .done, text: text, notes: []))
        }
        let tasks = log.tasks
        if !tasks.isEmpty {
            var links = [String: [String]]()
            for path in reading.targets.values {
                guard let doc = documents[path] else { continue }
                for card in doc.cards {
                    let id = doc.cardID(card)
                    guard tasks[id] != nil else { continue }
                    let anchor = card.block.map { "#^" + $0.id } ?? ""
                    links[id, default: []].append("[[\(path)\(anchor)]]")
                }
            }
            // 重复 ID 暂停展示。整页阅读和复习均已完成时才勾选同一行。
            for (id, done) in tasks.sorted(by: { $0.key < $1.key }) {
                guard let targets = links[id], targets.count == 1 else { continue }
                let text = targets[0]
                if let row = readingRows[text] {
                    result.items[row] = .init(done: done && result.items[row].done, text: text, notes: [])
                } else {
                    result.items.append(.init(done: done, text: text, notes: []))
                }
            }
        }
        result.items += try handwritten(on: result.date)
        return result
    }

    package func handwritten(on day: String, local: Bool = false) throws -> [Plan.Item] {
        let all = local ? rules == (try workspace.select(nil)) : false
        guard day.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { throw FacetError.denied }
        var result = [Plan.Item]()
        let file = try workspace.file("\(Workspace.plansDirectory)/\(day).md")
        guard FileManager.default.fileExists(atPath: file.path) else { return result }
        let lines = try Markdown.lines(in: String(contentsOf: file, encoding: .utf8))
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
            let targets = links.map { graph.resolve($0, from: nil) }
            guard all || (links.contains(where: { !$0.markdown }) && targets.allSatisfy { $0.path != nil }) else { continue }
            result.append(.init(done: task.2 != " ", text: text, notes: notes, target: targets.first { $0.path != nil }))
        }
        return result
    }
}

package struct Paper: Sendable {
    package let path, title, shortTitle, category: String
    package let original, understanding: String?
    package let pdfs: [String]

    package enum Part: String, CaseIterable, Sendable {
        case note = "笔记", original = "原文", understanding = "个人理解", pdf = "PDF"
    }

    package func paths(for part: Part) -> [String] {
        switch part {
        case .note: [path]
        case .original: original.map { [$0] } ?? []
        case .understanding: understanding.map { [$0] } ?? []
        case .pdf: pdfs
        }
    }

    // 只用原题和别名中已有的简称，链接始终保留完整目标。
    static func abbreviation(_ title: String, aliases: [String]) -> String {
        if let prefix = title.firstMatch(of: /^([A-Za-z][A-Za-z0-9.+_-]{1,23})\s*[:：]/) {
            return String(prefix.1)
        }
        for match in title.matches(of: /[(（]([A-Za-z][A-Za-z0-9.+_-]{1,23})[)）]/) {
            if match.1.filter(\.isUppercase).count >= 2 { return String(match.1) }
        }
        if title.count > 30, let name = aliases.first(where: { !$0.isEmpty && $0.count <= 22 }) { return name }
        return title
    }

    package func contains(_ target: String) -> Bool {
        target == path || target == original || target == understanding || pdfs.contains(target)
    }
}

extension Index {
    // 阅读计划只需要论文的笔记归属，附件留给工作台枚举。
    var paperNotes: [(doc: Document, original: String?, understanding: String?)] {
        let matches = documents.filter { _, doc in
            doc.library.isPaper(doc.relative) && doc.library.modes["paper"]?.matches(doc.relative) == true
        }
        let notes = matches.values.filter { doc in
            libraryPaths(for: doc.path).first(where: { matches[$0] != nil }) == doc.path
        }
        let groups = Dictionary(grouping: notes) { ($0.path as NSString).deletingLastPathComponent }
        return groups.flatMap { folder, docs in
            func companion(_ name: String) -> String? {
                let path = folder + "/" + name + ".md"
                guard docs.count == 1, docs.first?.path != path else { return nil }
                return documents[path]?.path
            }
            return docs.map { ($0, companion("paper"), companion("understanding")) }
        }
    }

    package var papers: [Paper] {
        let local = Dictionary(grouping: graph.assets.keys.filter { $0.lowercased().hasSuffix(".pdf") && graph.assets[$0] == $0 },
                               by: { ($0 as NSString).deletingLastPathComponent })
        return paperNotes.map { doc, original, understanding in
            let folders = doc.relative.dropFirst(doc.library.notesPrefix.count).split(separator: "/").dropLast()
            let category = ([doc.library.id] + folders.dropLast().map(String.init)).joined(separator: " › ")
            let folder = (doc.path as NSString).deletingLastPathComponent
            var pdfs = Set((local[folder] ?? []).map(preferredPath))
            for path in [doc.path, original, understanding].compactMap({ $0 }) {
                for edge in connections[path]?.outgoing ?? [] where edge.path.lowercased().hasSuffix(".pdf") {
                    pdfs.insert(preferredPath(edge.path))
                }
            }
            let title = doc.note.title == "note" ? String(folders.last ?? "note") : doc.note.title
            let short = Paper.abbreviation(title, aliases: doc.note.aliases)
            return Paper(path: doc.path, title: title, shortTitle: short, category: category, original: original,
                         understanding: understanding, pdfs: pdfs.sorted())
        }.sorted { $0.path < $1.path }
    }
}
