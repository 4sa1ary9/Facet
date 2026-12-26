import Foundation

struct HighlightEvent: LogEvent {
    enum Kind: String, Codable {
        case add = "mark.add", edit = "mark.edit", remove = "mark.remove", review = "mark.review"
    }
    let type: Kind
    let at: Date
    let id: UUID
    var path, paper: String?
    var page, offset: Int?
    var quote, text, prefix, suffix: String?
    var heading: [String]?
    var tag: String?
    var paused: Bool?
    var rating: Learning.Grade?
    var style: Highlight.Style?
    var color: Highlight.Color?
}

package struct Highlight: Identifiable, Sendable {
    package enum Style: String, Codable, Sendable {
        case highlight, underline

        package init(from decoder: Decoder) throws {
            self = (try? Self(rawValue: decoder.singleValueContainer().decode(String.self))) ?? .highlight
        }
    }

    package enum Color: String, Codable, Sendable, CaseIterable {
        case yellow, green, blue, pink, purple

        package init(from decoder: Decoder) throws {
            self = (try? Self(rawValue: decoder.singleValueContainer().decode(String.self))) ?? .yellow
        }
    }

    package struct Anchor: Equatable, Sendable {
        package static let contextLength = 120
        package var offset: Int
        package var quote, text, prefix, suffix: String
        package var heading: [String]

        package init(source: String, range: NSRange, text: String, heading: [String]) throws {
            guard let span = Range(range, in: source), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw FacetError("请选择要划线的文字。") }
            guard text.count <= 2000 else { throw FacetError("划线最多 2,000 字，请缩小选区。") }
            offset = range.location
            quote = String(source[span])
            self.text = text
            prefix = String(source[..<span.lowerBound].suffix(Self.contextLength))
            suffix = String(source[span.upperBound...].prefix(Self.contextLength))
            self.heading = heading
        }

        init(_ event: HighlightEvent) throws {
            guard let offset = event.offset, let quote = event.quote, !quote.isEmpty,
                  let prefix = event.prefix, let suffix = event.suffix else { throw FacetError("划线定位信息不完整。") }
            self.offset = offset
            self.quote = quote
            text = event.text ?? quote
            self.prefix = prefix
            self.suffix = suffix
            heading = event.heading ?? []
        }

        // 编辑器与日志使用 LF 和 UTF-16，原位置也可能已经被另一段相同文字占用。
        package func locate(in source: String, pdf: Bool = false) -> NSRange? {
            let body = !pdf && source.utf8.contains(13)
                ? source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : source
            let length = quote.utf16.count
            guard offset >= 0, length > 0, length <= body.utf16.count else { return nil }
            let saved = NSRange(location: offset, length: length)
            if offset <= body.utf16.count - length, let span = Range(saved, in: body),
               body[span].utf16.elementsEqual(quote.utf16),
               body[..<span.lowerBound].hasSuffix(prefix), body[span.upperBound...].hasPrefix(suffix) {
                return saved
            }
            let raw = body as NSString
            var best: NSRange?
            var score = -1
            var start = 0
            while start <= raw.length - length {
                let hit = raw.range(of: quote, options: .literal, range: NSRange(location: start, length: raw.length - start))
                guard hit.location != NSNotFound else { break }
                start = hit.location + 1
                guard let span = Range(hit, in: body) else { continue }
                let before = zip(prefix.reversed(), body[..<span.lowerBound].reversed()).prefix(while: ==).count
                let after = zip(suffix, body[span.upperBound...]).prefix(while: ==).count
                let value = before + after
                if value > score { best = hit; score = value }
                else if value == score { best = nil }
            }
            return best
        }

        func change(_ id: UUID, from old: Anchor?, at: Date) -> HighlightEvent {
            var event = HighlightEvent(type: old == nil ? .add : .edit, at: at, id: id)
            if offset != old?.offset { event.offset = offset }
            if quote != old?.quote { event.quote = quote }
            // quote 更新时省略 text 表示两者相同。
            if quote != text && (event.quote != nil || text != old?.text) { event.text = text }
            if prefix != old?.prefix { event.prefix = prefix }
            if suffix != old?.suffix { event.suffix = suffix }
            if heading != old?.heading { event.heading = heading }
            return event
        }
    }

    package let id: UUID
    package let created: Date
    package let file: String
    package let path: String?
    package let page: Int?
    package let paper: String?
    package var anchor: Anchor
    package var style: Style = .highlight
    package var color: Color = .yellow
    package var tag: String?
    package var paused = false
    package var due = ""
    package func isDue(on day: String) -> Bool { !paused && due <= day }
    package var intervalDays: Int?
    var ratings = [(Date, Learning.Grade)]()
}

extension Learning {
    static func restoreMarks(_ events: [HighlightEvent], index: Index) throws -> ([UUID: Highlight], [String: Int]) {
        guard !events.isEmpty else { return ([:], [:]) }
        let full = try index.rules == index.workspace.select(nil)
        var result = [UUID: Highlight]()
        var history = [String: Int]()
        for event in events {
            let id = event.id
            switch event.type {
            case .add:
                guard let file = event.path else { throw FacetError("划线缺少来源路径。") }
                let path = index.graph.sourcePaths(for: file).first
                guard full || path != nil else { continue }
                result[id] = try Highlight(id: id, created: event.at, file: file, path: path,
                                           page: event.page, paper: event.paper, anchor: .init(event),
                                           style: event.style ?? .highlight, color: event.color ?? .yellow)
            case .edit:
                guard var mark = result[id] else { continue }
                if let offset = event.offset { mark.anchor.offset = offset }
                if let quote = event.quote, !quote.isEmpty { mark.anchor.quote = quote; mark.anchor.text = quote }
                if let text = event.text { mark.anchor.text = text }
                if let prefix = event.prefix { mark.anchor.prefix = prefix }
                if let suffix = event.suffix { mark.anchor.suffix = suffix }
                if let heading = event.heading { mark.anchor.heading = heading }
                if let style = event.style { mark.style = style }
                if let color = event.color { mark.color = color }
                if let paused = event.paused { mark.paused = paused }
                if let tag = event.tag { mark.tag = tag.isEmpty ? nil : tag }
                result[id] = mark
            case .remove: result[id] = nil
            case .review:
                guard let rating = event.rating else { throw FacetError("划线缺少复习评分。") }
                guard var mark = result[id] else { continue }
                let count = mark.ratings.count
                recordGrade(rating, at: event.at, in: &mark.ratings)
                if mark.ratings.count > count { history[localDay(event.at), default: 0] += 1 }
                result[id] = mark
            }
        }
        for (id, mark) in result {
            let schedule = schedule(after: mark.ratings.last?.0 ?? mark.created, grades: mark.ratings)
            result[id]?.due = schedule.due
            if !mark.ratings.isEmpty { result[id]?.intervalDays = schedule.days }
        }
        return (result, history)
    }

    package func highlights(for path: String) -> [UUID: Highlight] {
        guard index.documents[path] != nil || index.graph.assets[path] != nil else { return [:] }
        let file = index.graph.physical(index.graph.assets[path] ?? path)
        return marks.filter { $0.value.path != nil && $0.value.file == file }
    }

    package func highlight(_ path: String, page: Int? = nil, paper: String? = nil,
                           selection: NSRange, ranges: [UUID: NSRange],
                           style: Highlight.Style = .highlight, color: Highlight.Color = .yellow, at: Date = .now,
                           capture: (NSRange) throws -> Highlight.Anchor) throws {
        let file: String
        if let page {
            guard page > 0, path.lowercased().hasSuffix(".pdf"), let target = index.graph.assets[path] else { throw FacetError.denied }
            _ = try index.fileURL(for: target)
            file = index.graph.physical(target)
        } else {
            file = index.graph.physical(try index.document(path).path)
        }
        var range = selection
        var overlapping = [Highlight]()
        for (id, span) in ranges where NSIntersectionRange(selection, span).length > 0 {
            guard let mark = marks[id], mark.file == file else { throw FacetError("划线已变化，请重新选择。") }
            guard mark.page == page else { continue }
            range = NSUnionRange(range, span)
            overlapping.append(mark)
        }
        let anchor = try capture(range)
        overlapping.sort { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
        var change = anchor.change(overlapping.first?.id ?? UUID(), from: overlapping.first?.anchor, at: at)
        if overlapping.isEmpty {
            if style != .highlight { change.style = style }
            if color != .yellow { change.color = color }
            change.path = file
            change.page = page
            change.paper = paper.flatMap { plan.files[$0] }
        }
        let removed = overlapping.dropFirst().map { HighlightEvent(type: .remove, at: at, id: $0.id) }
        try plan.appendLog([change] + removed)
    }

    package func updateHighlights(_ changes: [(Highlight, Highlight.Anchor)], at: Date = .now) throws {
        let events = try changes.map { old, anchor in
            guard marks[old.id]?.anchor == old.anchor, marks[old.id]?.file == old.file else {
                throw FacetError("划线已变化，未更新原文。")
            }
            return anchor.change(old.id, from: old.anchor, at: at)
        }
        try plan.appendLog(events)
    }

    package func editHighlight(_ id: UUID, tag: String? = nil, paused: Bool? = nil,
                               style: Highlight.Style? = nil, color: Highlight.Color? = nil, at: Date = .now) throws {
        guard marks[id] != nil else { throw FacetError("划线已移除。") }
        try plan.appendLog([HighlightEvent(type: .edit, at: at, id: id, tag: tag, paused: paused, style: style, color: color)])
    }

    package func removeHighlight(_ id: UUID, at: Date = .now) throws {
        guard marks[id] != nil else { throw FacetError("划线已移除。") }
        try plan.appendLog([HighlightEvent(type: .remove, at: at, id: id)])
    }

    package func highlightGroup(_ mark: Highlight) -> String {
        if let paper = mark.paper, let path = plan.targets[paper] { return path }
        return mark.path.map(plan.canonical) ?? mark.file
    }

    package var remainingHighlights: Int { max(0, 10 - (markHistory[day] ?? 0)) }

    package var dailyHighlightCount: Int {
        marks.values.lazy.filter { $0.isDue(on: day) }.prefix(remainingHighlights).count
    }

    // 侧栏传入的筛选结果可包含未到期划线，也不受今日名额限制。
    package func highlightQueue(_ selection: [Highlight]? = nil) -> [Highlight] {
        let limit = selection?.count ?? remainingHighlights
        guard limit > 0 else { return [] }
        let items = selection?.filter { !$0.paused } ?? marks.values.filter { $0.isDue(on: day) }
        let ordered = items.sorted {
            ($0.due, $0.created, $0.id.uuidString) < ($1.due, $1.created, $1.id.uuidString)
        }
        var pending = ordered[...]
        var result = [Highlight]()
        var last: String?
        while !pending.isEmpty && result.count < limit {
            guard let i = pending.firstIndex(where: { highlightGroup($0) != last }) else {
                result += pending.prefix(limit - result.count)
                break
            }
            let mark = pending.remove(at: i)
            last = highlightGroup(mark)
            result.append(mark)
        }
        return result
    }

    package func containsReview(_ mark: Highlight) -> Bool {
        guard let current = marks[mark.id], !current.paused else { return false }
        return current.anchor == mark.anchor && current.ratings.last?.0 == mark.ratings.last?.0
    }

    package func nextReview(_ mark: Highlight, grade: Grade, at: Date) -> (due: String, days: Int) {
        Self.nextReview(mark.ratings, grade: grade, at: at)
    }

    package func rate(_ mark: Highlight, grade: Grade, at: Date = .now) throws {
        guard day == localDay(at), containsReview(mark) else { throw FacetError("划线已变化。") }
        try plan.appendLog([HighlightEvent(type: .review, at: at, id: mark.id, rating: grade)])
    }
}
