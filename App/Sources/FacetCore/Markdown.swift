import Foundation
import Yams

struct Heading: Codable, Sendable {
    let level: Int
    let path: [String]
    let line: Int
    var end: Int
}

struct Block: Codable, Sendable {
    let id: String
    let line: Int
    let end: Int
    let question: String
}

struct Link: Codable, Sendable {
    let target: String
    let anchor: String?
    let alias: String?
    let embed: Bool
    let line: Int
}

struct Note: Codable, Sendable {
    let title: String
    let aliases: [String]
    let id: String?
    let type: String?
    let headings: [Heading]
    let blocks: [Block]
    let links: [Link]
}

struct Markdown {
    private let original: [String]
    private let lines: [String]
    private let fields: String
    let note: Note
    let bodyStart: Int

    init(_ source: String, filename: String, record: Bool = false) {
        var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        original = lines
        var metadata: [String: Any] = [:]
        var start = 0
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            metadata = (try? Yams.load(yaml: lines[1..<end].joined(separator: "\n")) as? [String: Any]) ?? [:]
            start = end + 1
        }
        fields = record ? ["title", "conclusion", "reason", "options", "source", "url"].compactMap { key in
            if let values = metadata[key] as? [String] { return values.joined(separator: " ") }
            return metadata[key] as? String
        }.joined(separator: "\n") : ""
        bodyStart = start
        var headings = [Heading]()
        var stack = [Int]()
        var links = [Link]()
        var blocks = [Block]()
        var fence: String?
        var inComment = false
        var paragraph = start
        for i in start..<lines.count {
            var text = lines[i].trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if text.hasPrefix(marker), text.dropFirst(marker.count).allSatisfy({ $0 == marker.first }) {
                    fence = nil
                    paragraph = i + 1
                }
                continue
            }
            if !inComment && (text.hasPrefix("~~~") || text.hasPrefix("```")) {
                fence = String(text.prefix { $0 == text.first })
                continue
            }
            if inComment || text.contains("%%") {
                let line = lines[i]
                var visible = ""
                var cursor = line.startIndex
                for token in line.matches(of: /(`+).*?\1|%%/) {
                    if token.0 != "%%" { continue }
                    if !inComment {
                        visible += line[cursor..<token.range.lowerBound]
                        if !visible.isEmpty { visible += " " }
                    }
                    inComment.toggle()
                    cursor = token.range.upperBound
                }
                if !inComment { visible += line[cursor...] }
                lines[i] = visible
                text = visible.trimmingCharacters(in: .whitespaces)
            }
            if text.isEmpty || text == "---" { paragraph = i + 1; continue }
            let visible = text.contains("`") ? text.replacing(/(`+).*?\1/, with: "") : text
            if text.first == "#", let h = text.firstMatch(of: /^(#{1,6})\s+(.+?)\s*$/) {
                let level = h.1.count
                while let index = stack.last, headings[index].level >= level {
                    headings[index].end = i
                    stack.removeLast()
                }
                let path = (stack.last.map { headings[$0].path } ?? []) + [String(h.2)]
                stack.append(headings.count)
                headings.append(Heading(level: level, path: path, line: i, end: lines.count))
                paragraph = i + 1
            }
            if visible.contains("[[") {
                links += Self.links(in: visible, line: i)
            }
            if visible.contains("^"), let m = visible.firstMatch(of: /(?:^|\s)\^([A-Za-z0-9-]+)$/) {
                let id = String(m.1)
                var first = min(i, paragraph)
                var end = i + 1
                var question = String(text.dropLast(id.count + 1)).trimmingCharacters(in: .whitespaces)
                if id.hasPrefix("p-"), let index = stack.last, headings[index].level >= 3 {
                    question = headings[index].path.last ?? question
                    first = i
                } else if question.isEmpty {
                    while first > start && lines[first-1].trimmingCharacters(in: .whitespaces).isEmpty { first -= 1 }
                    while first > start && !lines[first-1].isEmpty && !lines[first-1].hasPrefix("#") { first -= 1 }
                    question = lines[first]
                } else if id.hasPrefix("q-") || text.firstMatch(of: /^([-*+]|\d+\.)\s/) != nil {
                    first = i
                    while end < lines.count, lines[end].first?.isWhitespace == true { end += 1 }
                    question = question.replacing(/^\d+\.\s+/, with: "")
                }
                blocks.append(Block(id: id, line: first, end: end, question: question))
                paragraph = i + 1
            }
        }
        self.lines = lines
        let aliases = metadata["aliases"] ?? metadata["alias"]
        note = Note(
            title: metadata["title"] as? String ?? headings.first(where: { $0.level == 1 })?.path.last ?? filename,
            aliases: aliases as? [String] ?? (aliases as? String).map { [$0] } ?? [],
            id: metadata["id"] as? String, type: metadata["type"] as? String,
            headings: headings, blocks: blocks, links: links
        )
    }

    static func links(in text: String, line: Int) -> [Link] {
        text.matches(of: /(!?)\[\[([^\]\n]+)\]\]/).compactMap { match in
            if text[..<match.range.lowerBound].last == "\\" { return nil }
            let parts = match.2.replacing("\\|", with: "|").split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let target = parts[0].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            return Link(target: target[0].trimmingCharacters(in: .whitespaces),
                        anchor: target.count > 1 ? String(target[1]) : nil,
                        alias: parts.count > 1 ? String(parts[1]) : nil, embed: !match.1.isEmpty, line: line)
        }
    }

    func section(heading: String?, line: Int? = nil, block: String?) throws -> String {
        if heading != nil || line != nil {
            guard block == nil else { throw FacetError("heading、line 不能与 block 同时指定。") }
            guard let h = note.headings.first(where: { h in
                if let line, h.line != line { return false }
                guard let heading else { return true }
                return h.path.last == heading || h.path.joined(separator: " › ") == heading
                    || h.path.joined(separator: " > ") == heading
            }) else {
                if let heading, line == nil {
                    throw FacetError("文档中找不到标题“\(heading)”，请先调用 outline 查看准确标题路径。")
                }
                throw FacetError("指定行未匹配到小节，请调用 outline 核对起始行 line 和标题。")
            }
            return original[h.line..<h.end].joined(separator: "\n")
        }
        if let block {
            let id = block.hasPrefix("^") ? String(block.dropFirst()) : block
            guard let b = note.blocks.first(where: { $0.id == id }) else {
                throw FacetError("文档中找不到块“\(block)”，请先调用 outline 查看可用块 ID。")
            }
            return original[b.line..<b.end].joined(separator: "\n")
        }
        return original.joined(separator: "\n")
    }

    func chunks(_ emit: (Heading?, String?, String) throws -> Void) rethrows {
        if !fields.isEmpty { try emit(nil, nil, fields) }
        var headings = note.headings[...]
        var blocks = note.blocks[...]
        var section: Heading?
        var first = bodyStart
        var block: Block?
        var bytes = 0
        var emitted = !fields.isEmpty
        for i in bodyStart..<lines.count {
            let heading = headings.first?.line == i
            let anchor = blocks.first?.line == i
            let endBlock = block?.end == i
            if heading || anchor || endBlock || bytes >= 1200 || (bytes >= 450 && lines[i].isEmpty) {
                if bytes > 0 {
                    try emit(section, block?.id, lines[first..<i].joined(separator: "\n"))
                    emitted = true
                }
                first = i
                bytes = 0
                if heading { section = headings.removeFirst(); block = nil }
                if endBlock { block = nil }
                if anchor { block = blocks.removeFirst() }
            }
            if !heading && lines[i] != "---" { bytes += lines[i].utf8.count }
        }
        if bytes > 0 || !emitted {
            try emit(section, block?.id, lines[first...].joined(separator: "\n"))
        }
    }
}
