import Foundation

public enum QueryLimits {
    public static let defaultLimit = 10
    package static let range = 1...100
    package static let pageSize = 8_000
}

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

    public func search(_ query: String, limit: Int = QueryLimits.defaultLimit, library: String? = nil,
                       mode: String? = nil, path: String? = nil) throws -> [Hit] {
        let prefix = try path.map(canonical)
        let allowed = try filtered(library: library, mode: mode, prefix: prefix)
        let single = prefix != nil && prefix == allowed.first?.path
        return try cache.ranked(query, limit: limit, allowed: allowed, mode: single ? .document : .search)
    }

    package func searchBody(_ query: String, limit: Int) throws -> [Hit] {
        try cache.ranked(query, limit: limit, allowed: Array(documents.values), mode: .body)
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
        let page = text[start...].prefix(QueryLimits.pageSize)
        return Page(path: doc.path, markdown: String(page), nextOffset: page.endIndex == text.endIndex ? nil : offset + page.count)
    }

    public func outline(_ path: String) throws -> Outline {
        let note = try document(path).note
        return Outline(headings: note.headings, blocks: note.blocks)
    }
}
