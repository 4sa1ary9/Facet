import Foundation

package struct StudyExcerpt: Hashable, Sendable {
    package let path: String
    package let line: Int?
    package let text: String
    package let truncated: Bool

    fileprivate static let summaries = ["TL;DR", "摘要", "核心理解", "概述", "Abstract"]

    fileprivate init(path: String, line: Int?, text: String, preview: Bool) {
        self.path = path
        self.line = line
        var text = text
        if preview {
            let lines = Markdown.lines(in: text)
            var body = lines.dropFirst(Markdown.frontmatter(in: lines)?.bodyStart ?? 0).drop(while: \.isEmpty)
            if let heading = body.first?.wholeMatch(of: /(#{1,6})\s+(.+?)\s*/),
               heading.1.count == 1 || Self.summaries.contains(String(heading.2)) {
                body = body.dropFirst()
            }
            text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let prefix = text.prefix(600)
        self.text = String(prefix)
        truncated = prefix.endIndex != text.endIndex
    }
}

// 行号、标题和题块始终取自这一次读到的正文。
private struct StudyFile {
    let source: String
    let markdown: Markdown
    var note: Note { markdown.note }

    init(_ doc: Document) throws {
        source = try String(contentsOf: doc.url, encoding: .utf8)
        markdown = Markdown(source, filename: doc.url.deletingPathExtension().lastPathComponent)
    }

    func excerpt(_ path: String, line: Int?, block: String? = nil, preview: Bool) throws -> StudyExcerpt {
        let body = line == nil && block == nil ? source
            : try markdown.section(heading: nil, line: block == nil ? line : nil, block: block)
        return StudyExcerpt(path: path, line: line, text: String(body.prefix(QueryLimits.pageSize)), preview: preview)
    }

    func localAnswer(_ point: StudyPoint, preview: Bool) throws -> StudyExcerpt {
        if let id = point.block, let block = note.blocks.first(where: { $0.id == id }) {
            let answer = note.answerHeading(for: block)
            return try excerpt(point.path, line: answer?.line ?? block.line, block: id, preview: preview)
        }
        let heading = point.back.flatMap { name in note.headings.first { $0.path.last == name } }
        return try excerpt(point.path, line: heading?.line, block: point.block, preview: preview)
    }
}

// 生命周期限于一次揭晓、确认或出题。不同库路径指向同一份文件时只读一次。
struct StudySources {
    private let index: Index
    private let current: Workspace
    private var files = [URL: StudyFile]()

    init(_ index: Index) throws {
        self.index = index
        current = try Workspace(index.workspace.root)
    }

    fileprivate func document(_ path: String) throws -> (doc: Document, library: Library) {
        let doc = try index.document(path)
        guard let library = current.library(matching: doc.library),
              current.libraries.document(at: doc.url)?.path == index.workspace.libraries.document(at: doc.url)?.path else {
            throw FacetError("知识库已变化，请刷新后重新选择。")
        }
        return (doc, library)
    }

    private mutating func read(_ doc: Document) throws -> StudyFile {
        if let file = files[doc.url] { return file }
        let file = try StudyFile(doc)
        files[doc.url] = file
        return file
    }

    private mutating func checkedFile(_ path: String, points: [StudyPoint]) throws -> StudyFile {
        let (doc, library) = try document(path)
        // 规则变化也可能让同库的其他笔记产生同 ID 卡片，需由新快照重新判定冲突。
        guard library.wikiPrefix == doc.library.wikiPrefix, library.cardRules == doc.library.cardRules else {
            throw FacetError("卡片规则已变化，请刷新后重新选择。")
        }
        let file = try read(doc)
        let cards = Dictionary(grouping: file.note.cards(in: library, relative: doc.relative)) { doc.cardID($0) }
        for point in points {
            guard point.file == doc.url, file.note.id == doc.note.id, let matches = cards[point.id], matches.count == 1,
                  let card = matches.first, card.title == point.title, card.back == point.back else {
                throw FacetError("知识点已变化，请重新选择。")
            }
        }
        return file
    }

    mutating func check(_ points: [StudyPoint], materials: [String]) throws {
        let groups = Dictionary(grouping: points, by: \.path)
        for material in materials where groups[material] == nil { _ = try document(material) }
        for (path, selected) in groups { _ = try checkedFile(path, points: selected) }
    }

    // 出题只取原题和显式固定的资料，不自动附带题目链接的答案。
    mutating func materials(for point: StudyPoint, visible: Set<String>) throws -> [String: String] {
        let file = try checkedFile(point.path, points: [point])
        var materials = [point.path: try file.localAnswer(point, preview: false).text]
        for path in point.pins.sorted() where visible.contains(path) && path != point.path {
            let doc = try document(path).doc
            materials[path] = String(try read(doc).source.prefix(250))
        }
        return materials
    }

    // 清单读取失败时保留复习队列，题目或答案来源失效才跳过。
    mutating func checkReview(_ point: StudyPoint) throws {
        do { _ = try checkedFile(point.path, points: [point]) }
        catch { throw ReviewSourceError(cause: error) }
    }

    fileprivate mutating func answer(_ point: StudyPoint, preview: Bool) throws -> StudyExcerpt {
        do {
            let file = try checkedFile(point.path, points: [point])
            if let id = point.block, id.hasPrefix("q-"), let block = file.note.blocks.first(where: { $0.id == id }) {
                for link in file.note.links where (block.line..<block.end).contains(link.line) {
                    guard let anchor = link.anchor, !anchor.isEmpty,
                          let path = index.graph.resolve(link, from: point.path).path, index.documents[path] != nil else { continue }
                    let doc = try document(path).doc
                    let target: StudyFile
                    do { target = try read(doc) }
                    catch CocoaError.fileReadNoSuchFile { continue }
                    guard let line = target.note.line(for: link) else { continue }
                    return try target.excerpt(path, line: line, block: anchor.hasPrefix("^") ? anchor : nil, preview: preview)
                }
            }
            return try file.localAnswer(point, preview: preview)
        } catch { throw ReviewSourceError(cause: error) }
    }
}

extension Learning {
    func checkedPoints(_ ids: Set<String>, displayed: [String: StudyPoint], materials: [String]) throws -> [StudyPoint] {
        let selected = try ids.sorted().map { id in
            guard let point = points[id], point.matchesSource(displayed[id]) else {
                throw FacetError("知识点已变化，请重新选择。")
            }
            return point
        }
        if !selected.isEmpty || !materials.isEmpty {
            var sources = try StudySources(index)
            try sources.check(selected, materials: materials)
        }
        return selected
    }
}

extension Index {
    package func excerpt(_ task: StudyTask, readingLine: Int?) throws -> StudyExcerpt {
        if let point = task.point { return try excerpt(point, preview: true) }
        let doc = try StudySources(self).document(task.path).doc
        guard task.article?.path == graph.physical(doc.path) else {
            throw FacetError("阅读资料已变化，请刷新后重新选择。")
        }
        let file = try StudyFile(doc)
        let section = readingLine.flatMap { file.note.heading(at: $0) } ?? file.note.headings.first {
            StudyExcerpt.summaries.contains($0.path.last ?? "")
        }
        return try file.excerpt(task.path, line: section?.line, preview: true)
    }

    func excerpt(_ point: StudyPoint, preview: Bool = false) throws -> StudyExcerpt {
        var sources = try StudySources(self)
        return try sources.answer(point, preview: preview)
    }
}
