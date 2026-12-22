import Foundation
import Yams

package struct Heading: Codable, Sendable {
    package let level: Int
    package let path: [String]
    package let line: Int
    var end: Int
}

struct Block: Codable, Sendable {
    let id: String
    let line: Int
    let end: Int
    let question: String
}

struct Link: Codable, Sendable, Equatable {
    let target: String
    let anchor: String?
    let alias: String?
    let markdown: Bool
    let range: NSRange // 原行内目标的 UTF-16 区间，不含锚点和别名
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
    let anchors: Set<String>

    func heading(at line: Int, level: Int? = nil) -> Heading? {
        headings.last { (level == nil || $0.level == level) && ($0.line..<$0.end).contains(line) }
    }
}

package struct Markdown {
    private let original: [String]
    private let lines: [String]
    private let fields: String
    let note: Note
    package let bodyStart: Int
    package var headings: [Heading] { note.headings }
    // 面试题用块 ID 标记，项目题已有三级标题，无需重复列出。
    package var navigation: [Heading] {
        var rows = note.headings
        if bodyStart > 0 { rows.insert(Heading(level: 1, path: ["笔记属性"], line: 0, end: bodyStart), at: 0) }
        for block in note.blocks where block.id.hasPrefix("q-") && !block.question.isEmpty {
            let parent = note.heading(at: block.line)
            rows.append(Heading(level: (parent?.level ?? 0) + 1, path: (parent?.path ?? []) + [block.question],
                                line: block.line, end: block.end))
        }
        return rows.sorted { $0.line < $1.line }
    }

    static func lines(in source: String) -> [String] {
        source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    static func frontmatter(in lines: [String]) -> (yaml: String, bodyStart: Int)? {
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
        return (lines[1..<end].joined(separator: "\n"), end + 1)
    }

    private static func header(_ source: String) throws -> Node.Mapping? {
        guard let header = frontmatter(in: lines(in: source)) else { return nil }
        return try Yams.compose(yaml: header.yaml)?.mapping
    }

    // 只认 Clewline 头部中独占一行的产出链接。正文和 YAML 注释中的同名文本不属于处理字段。
    static func resultLink(in source: String) -> Link? {
        guard let item = try? header(source)?.first(where: { $0.key.string == "result" }), item.key.mark?.column == 1,
              let line = item.key.mark?.line, item.value.mark?.line == line, let value = item.value.string,
              value.hasPrefix("[["), value.hasSuffix("]]") else { return nil }
        let links = links(in: value, line: line)
        return links.count == 1 ? links[0] : nil
    }

    package static func hasStableID(_ data: Data) -> Bool {
        let fields = try? header(String(decoding: data, as: UTF8.self))
        return fields?["id"]?.any is String
    }

    package static func copyData(_ data: Data, in library: Library, relative: String) throws -> Data {
        let text = String(decoding: data, as: UTF8.self)
        let note = Markdown(text, filename: relative).note
        guard note.id != nil, !note.cards(in: library, relative: relative).isEmpty else { return data }
        let failure = FacetError("无法单独移除副本的 id，请先将它整理为单行属性。")
        // YAML 行号从 1 开始，恰好对应包含首行 --- 的原文下标。只移除该行，保留换行和其余原文。
        let lines = data.split(separator: 10, omittingEmptySubsequences: false)
        guard var fields = try header(text), let item = fields.first(where: { $0.key.string == "id" }),
              item.key.mark?.column == 1, let line = item.key.mark?.line, let scalar = item.value.scalar,
              scalar.mark?.line == line, scalar.style != .literal, scalar.style != .folded,
              lines.indices.contains(line + 1) else { throw failure }
        var copy = data
        copy.removeSubrange(lines[line].startIndex..<lines[line + 1].startIndex)
        fields["id"] = nil
        guard fields["id"] == nil, try (header(String(decoding: copy, as: UTF8.self)) ?? [:]) == fields else { throw failure }
        return copy
    }

    package init(_ source: String, filename: String, record: Bool = false) {
        var lines = Self.lines(in: source)
        original = lines
        let header = Self.frontmatter(in: lines)
        let start = header?.bodyStart ?? 0
        let metadata = header.flatMap { try? Yams.load(yaml: $0.yaml) as? [String: Any] } ?? [:]
        fields = record ? ["title", "conclusion", "reason", "options", "source", "url"].compactMap { key in
            if let values = metadata[key] as? [String] { return values.joined(separator: " ") }
            return metadata[key] as? String
        }.joined(separator: "\n") : ""
        bodyStart = start
        var headings = [Heading]()
        var stack = [Int]()
        var links = (0..<start).flatMap { Self.links(in: lines[$0], line: $0) }
        var anchors = Set<String>()
        var blocks = [Block]()
        var fence: (marker: Substring, depth: Int)?
        var inComment = false
        var paragraph = start
        for i in start..<lines.count {
            var text = lines[i].trimmingCharacters(in: .whitespaces)
            // 围栏只在相同的引用层次内闭合。退出 callout 时，未闭合的围栏也随之结束。
            var content = text[...]
            var depth = 0
            while content.first == ">" {
                depth += 1
                content = content.dropFirst().trimmingPrefix(while: \.isWhitespace)
            }
            if let active = fence {
                if depth >= active.depth {
                    if depth == active.depth, content.hasPrefix(active.marker),
                       content.allSatisfy({ $0 == active.marker.first }) { fence = nil }
                    paragraph = i + 1
                    continue
                }
                fence = nil
            }
            if !inComment && (content.hasPrefix("~~~") || content.hasPrefix("```")) {
                fence = (content.prefix { $0 == content.first }, depth)
                continue
            }
            var linkLine = lines[i]
            if inComment || text.contains("%%") {
                let line = lines[i]
                var visible = ""
                let masked = NSMutableString(string: line)
                var cursor = line.startIndex
                for token in line.matches(of: /(`+).*?\1|%%/) {
                    if token.0 != "%%" { continue }
                    if !inComment {
                        visible += line[cursor..<token.range.lowerBound]
                        if !visible.isEmpty { visible += " " }
                    }
                    if inComment {
                        let range = NSRange(cursor..<token.range.upperBound, in: line)
                        masked.replaceCharacters(in: range, with: String(repeating: " ", count: range.length))
                    }
                    inComment.toggle()
                    cursor = inComment ? token.range.lowerBound : token.range.upperBound
                }
                if !inComment { visible += line[cursor...] }
                linkLine = inComment ? masked.substring(to: cursor.utf16Offset(in: line)) : masked as String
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
            links += Self.links(in: linkLine, line: i)
            if visible.contains("<a ") {
                for tag in visible.matches(of: /<a\s+(?:id|name)=["']([^"']+)["']/) {
                    anchors.insert(String(tag.1))
                }
            }
            if visible.contains("^"), let m = visible.firstMatch(of: /(?:^|\s)(\^[A-Za-z0-9-]+(?:\s+\^[A-Za-z0-9-]+)*)$/) {
                let ids = m.1.split(whereSeparator: \.isWhitespace).map { String($0.dropFirst()) }
                let id = ids.last!
                var first = min(i, paragraph)
                var end = i + 1
                var question = String(text.dropLast(m.1.count)).trimmingCharacters(in: .whitespaces)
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
                for blockID in ids {
                    blocks.append(Block(id: blockID, line: first, end: end, question: question))
                }
                paragraph = i + 1
            }
        }
        self.lines = lines
        let aliases = metadata["aliases"] ?? metadata["alias"]
        note = Note(
            title: metadata["title"] as? String ?? headings.first(where: { $0.level == 1 })?.path.last ?? filename,
            aliases: aliases as? [String] ?? (aliases as? String).map { [$0] } ?? [],
            id: metadata["id"] as? String, type: metadata["type"] as? String,
            headings: headings, blocks: blocks, links: links, anchors: anchors
        )
    }

    private static let linkPattern = try! NSRegularExpression(pattern:
        #"(`+).*?\1|(?<!\\)(!?)\[\[([^\]\n]+)\]\]|(?<!\\)(!?)\[[^\]\n]*\]\(\s*(?:<([^>\n]+)>|((?:[^()\s]|\([^()\n]*\))+))(?:\s+["'][^\n]*?["'])?\s*\)"#)

    static func links(in text: String, line: Int) -> [Link] {
        guard text.contains("[") else { return [] }
        let source = text as NSString
        return linkPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            guard match.range(at: 1).location == NSNotFound else { return nil }
            let markdown = match.range(at: 3).location == NSNotFound
            let range = match.range(at: markdown ? (match.range(at: 5).location == NSNotFound ? 6 : 5) : 3)
            let raw = source.substring(with: range)
            if markdown && (raw.hasPrefix("//") || raw.firstMatch(of: /^[a-zA-Z][a-zA-Z0-9+.\-]*:/) != nil) { return nil }
            let parts = markdown ? [raw[...]] : raw.replacing("\\|", with: "|").split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let path = parts[0].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let value = path[0].trimmingCharacters(in: .whitespaces)
            let offset = path[0].prefix(while: \.isWhitespace).utf16.count
            func decode(_ s: String) -> String { markdown ? s.removingPercentEncoding ?? s : s }
            return Link(target: decode(value), anchor: path.count > 1 ? decode(String(path[1])) : nil,
                        alias: parts.count > 1 ? String(parts[1]) : nil, markdown: markdown,
                        range: NSRange(location: range.location + offset, length: value.utf16.count),
                        embed: match.range(at: markdown ? 4 : 2).length > 0, line: line)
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
                while blocks.first?.line == i { block = blocks.removeFirst() }
            }
            if !heading && lines[i] != "---" { bytes += lines[i].utf8.count }
        }
        if bytes > 0 || !emitted {
            try emit(section, block?.id, lines[first...].joined(separator: "\n"))
        }
    }
}
