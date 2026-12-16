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
    let lines: [String]
    let note: Note
    let bodyStart: Int

    init(_ source: String, filename: String) {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        self.lines = lines
        var metadata: [String: Any] = [:]
        var start = 0
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---"),
           let fields = try? Yams.load(yaml: lines[1..<end].joined(separator: "\n")) as? [String: Any] {
            metadata = fields
            start = end + 1
        }
        bodyStart = start
        var headings = [Heading]()
        var stack = [Int]()
        var links = [Link]()
        var blocks = [Block]()
        var fence: String?
        var paragraph = start
        for i in start..<lines.count {
            let text = lines[i].trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if text.hasPrefix(marker), text.dropFirst(marker.count).allSatisfy({ $0 == marker.first }) {
                    fence = nil
                    paragraph = i + 1
                }
                continue
            }
            if text.hasPrefix("~~~") || text.hasPrefix("```") {
                fence = String(text.prefix { $0 == text.first })
                continue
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

    func section(heading: String?, block: String?) throws -> String {
        if heading != nil && block != nil { throw FacetError("heading 和 block 只能选一个") }
        if let heading {
            guard let h = note.headings.first(where: { $0.path.last == heading || $0.path.joined(separator: " › ") == heading }) else {
                throw FacetError("找不到标题")
            }
            return lines[h.line..<h.end].joined(separator: "\n")
        }
        if let block {
            let id = block.hasPrefix("^") ? String(block.dropFirst()) : block
            guard let b = note.blocks.first(where: { $0.id == id }) else { throw FacetError("找不到块") }
            return lines[b.line..<b.end].joined(separator: "\n")
        }
        return lines.joined(separator: "\n")
    }

    func chunks(_ emit: ([String], String?, String) throws -> Void) rethrows {
        var headings = note.headings[...]
        var blocks = note.blocks[...]
        var path = [String]()
        var first = bodyStart
        var block: Block?
        var bytes = 0
        var emitted = false
        for i in bodyStart..<lines.count {
            let heading = headings.first?.line == i
            let anchor = blocks.first?.line == i
            let endBlock = block?.end == i
            if heading || anchor || endBlock || bytes >= 1200 || (bytes >= 450 && lines[i].isEmpty) {
                if bytes > 0 {
                    try emit(path, block?.id, lines[first..<i].joined(separator: "\n"))
                    emitted = true
                }
                first = i
                bytes = 0
                if heading { path = headings.removeFirst().path; block = nil }
                if endBlock { block = nil }
                if anchor { block = blocks.removeFirst() }
            }
            if !heading && lines[i] != "---" { bytes += lines[i].utf8.count }
        }
        if bytes > 0 || !emitted {
            try emit(path, block?.id, lines[first...].joined(separator: "\n"))
        }
    }
}
