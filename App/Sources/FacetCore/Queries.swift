import Foundation
import GRDB

public struct Hit: Encodable, Sendable {
    // CLI 和 MCP 的 line 始终是小节起始行，工作台优先跳到题目块。
    package func destinationLine(in index: Index) -> Int? {
        guard let block else { return line }
        return index.documents[path]?.note.blocks.first { $0.id == block }?.line ?? line
    }

    public let library: String
    public let path: String
    public let title: String
    public let heading: String
    public let line: Int?
    public let block: String?
    public let snippet: String
}

public struct Page: Encodable {
    public let path: String
    public let markdown: String
    public let nextOffset: Int?
}

public struct Outline: Encodable {
    let headings: [Heading]
    let blocks: [Block]
}

extension Index {
    func canonical(_ path: String) throws -> String {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { throw FacetError.denied }
        let clean = path.split(separator: "/").joined(separator: "/")
        if libraries.contains(where: { clean == $0.id || clean.hasPrefix($0.id + "/") }) { return clean }
        guard libraries.count == 1 else { throw FacetError.denied }
        return libraries[0].id + "/" + clean
    }

    func document(_ path: String) throws -> Document {
        guard let doc = documents[try canonical(path)],
              doc.url.resolvingSymlinksInPath().path == doc.url.path else { throw FacetError.denied }
        return doc
    }

    func filtered(library: String?, mode: String?, prefix: String? = nil) throws -> [Document] {
        if let library, !libraries.contains(where: { $0.id == library }) { throw FacetError.denied }
        let matches = documents.values.filter { doc in
            if let prefix, doc.path != prefix && !doc.path.hasPrefix(prefix + "/") { return false }
            if let library, doc.library.id != library { return false }
            if let mode { return doc.library.modes[mode]?.matches(doc.relative) == true }
            return true
        }
        if prefix != nil && matches.isEmpty { throw FacetError.denied }
        return matches
    }

    public func search(_ query: String, limit: Int = 10, library: String? = nil,
                       mode: String? = nil, path: String? = nil) throws -> [Hit] {
        let prefix = try path.map(canonical)
        let allowed = try filtered(library: library, mode: mode, prefix: prefix)
        let single = prefix != nil && prefix == allowed.first?.path
        return try ranked(query, limit: limit, allowed: allowed, mode: single ? .document : .search)
    }

    package func searchBody(_ query: String, limit: Int) throws -> [Hit] {
        try ranked(query, limit: limit, allowed: Array(documents.values), mode: .body)
    }

    enum Ranking { case search, document, body, decisions }

    func ranked(_ query: String, limit: Int, allowed: [Document], mode: Ranking) throws -> [Hit] {
        guard (1...100).contains(limit) else { throw FacetError("limit 必须介于 1 到 100 之间。") }
        let terms = Tokenizer().words(query)
        guard !terms.isEmpty else { throw FacetError("query 不能为空，请输入有效检索词。") }
        guard !allowed.isEmpty else { return [] }
        let quoted = terms.map { "\"\($0)\"" }
        let matches = mode == .document || terms.count == 1 ? [quoted.joined(separator: " OR ")]
            : [quoted.joined(separator: " AND "), quoted.joined(separator: " OR ")]
        var byRoot: [String: [String: Document]] = [:]
        for doc in allowed { byRoot[doc.library.root.path, default: [:]][doc.relative] = doc }

        return try database.read { db in
            var chosen: [(Document, Row)] = []
            var seen = Set<Int64>()
            var counts: [String: Int] = [:]
            for match in matches where chosen.count < limit {
                // 标题和别名被写入每个分块，工作台的全文结果必须能定位到正文。
                let expression = mode == .body ? "body : (\(match))" : match
                let exactFirst = mode == .body ? "instr(lower(c.body), lower(?)) > 0 DESC," : ""
                let arguments: StatementArguments = mode == .body ? [expression, query, query] : [expression, query]
                let rows = try Row.fetchCursor(db, sql: """
                    SELECT d.root, d.path, c.* FROM search JOIN chunk c ON c.id = search.rowid
                    JOIN document d ON d.id = c.document WHERE search MATCH ?
                    ORDER BY \(exactFirst) bm25(search, 3, 2, 1) * CASE
                        WHEN instr(c.heading, '关联索引') THEN 0.8
                        WHEN instr(lower(c.body), lower(?)) THEN 1.06
                        ELSE 1 END, c.id
                    """, arguments: arguments)
                var extra: [(Document, Row)] = []
                while let row = try rows.next() {
                    guard let doc = byRoot[row["root"] as String]?[row["path"] as String],
                          seen.insert(row["id"]).inserted else { continue }
                    if mode == .decisions && counts[doc.path] != nil { continue }
                    if mode == .document || counts[doc.path, default: 0] < 2 {
                        chosen.append((doc, row.copy()))
                        counts[doc.path, default: 0] += 1
                        if chosen.count == limit { break }
                    } else if extra.count < limit {
                        extra.append((doc, row.copy()))
                    }
                }
                chosen += extra.prefix(limit - chosen.count)
            }
            return chosen.map { doc, row in
                let body = (row["body"] as String).trimmingCharacters(in: .whitespacesAndNewlines)
                let at = body.range(of: query, options: .caseInsensitive)?.lowerBound
                    ?? terms.compactMap { body.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
                    ?? body.startIndex
                let start = body.index(at, offsetBy: mode == .body ? -22 : -64, limitedBy: body.startIndex) ?? body.startIndex
                return Hit(library: doc.library.id, path: doc.path, title: doc.note.title,
                           heading: row["heading"], line: row["line"], block: row["block"], snippet: String(body[start...].prefix(320)))
            }
        }
    }

    public func read(_ path: String, heading: String? = nil, line: Int? = nil,
                     block: String? = nil, offset: Int = 0) throws -> Page {
        let doc = try document(path)
        let source = try String(contentsOf: doc.url, encoding: .utf8)
        let text = heading == nil && line == nil && block == nil ? source
            : try Markdown(source, filename: doc.relative).section(heading: heading, line: line, block: block)
        guard offset >= 0, let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) else {
            throw FacetError("offset 超出内容总长度，请使用上次返回的 nextOffset。")
        }
        let page = text[start...].prefix(8000)
        return Page(path: doc.path, markdown: String(page), nextOffset: page.endIndex == text.endIndex ? nil : offset + page.count)
    }

    public func outline(_ path: String) throws -> Outline {
        let note = try document(path).note
        return Outline(headings: note.headings, blocks: note.blocks)
    }
}
