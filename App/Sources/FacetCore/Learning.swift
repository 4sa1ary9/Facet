import Foundation

struct PointEvent: LogEvent {
    enum Kind: String, Codable {
        case learn = "point.learn", review = "point.review", plan = "point.plan"
        case today = "point.today", backlog = "point.backlog", remove = "point.remove"
        case candidate = "point.candidate", dismiss = "point.dismiss", ignore = "point.ignore"
        case pin = "point.pin", unpin = "point.unpin", move = "point.move"
        case relate = "point.relate", separate = "point.separate"
    }
    let type: Kind
    let at: Date
    var id: String
    var rating: Learning.Grade?
    var material: String?
    var minutes: Int?
    var actualMinutes: Int?
    var redirects, physical: [String: String]?
    var advice: StudyPoint.Advice?
    var reason: String?
    var rank: Int?
    var wish: String?
    var track: UUID?
    var topic: String?
}

package struct StudyPoint: Identifiable, Sendable {
    package struct Advice: Codable, Sendable {
        package let question: String
        package let keyPoints: [String]
    }
    var task: PointEvent?
    var suggestion: PointEvent?
    var ignored = false
    package var advice: Advice?
    package let id, title, path, topic: String
    let file: URL
    package let line: Int?
    package let block: String?
    let back: String?
    package var answerLine: Int?
    var questionLines: Range<Int>?
    package var knowledge = false
    package var career = false
    package var related = Set<String>()
    package var due: String?
    package func isDue(on day: String) -> Bool { due.map { $0 <= day } == true }
    package var intervalDays: Int?
    package enum Mastery { case new, learning, mastered }
    package var mastery: Mastery {
        guard due != nil else { return .new }
        return Learning.isMastered(intervalDays: intervalDays) ? .mastered : .learning
    }
    package var forgot = false
    package var pins = Set<String>()
    package var minutes = 0
    package var assignment: PlannedReading?
    package var library: String { String(topic.prefix { $0 != "/" }) }

    func matchesSource(_ other: StudyPoint?) -> Bool {
        id == other?.id && path == other?.path && file == other?.file && title == other?.title && back == other?.back
    }
}

package struct ReviewSourceError: LocalizedError {
    let cause: any Error
    package var errorDescription: String? { cause.localizedDescription }
}

package struct Learning: Sendable {
    let index: Index
    package let day: String
    let date: Date
    private var ratings = [String: [(Date, Grade)]]()
    package let budget: Int
    package let recommendedToday: Bool
    package let tracks: [Track]
    package var activeTracks: [Track] { tracks.filter { $0.ended == nil } }
    var trackOptions = [TrackOptions]()
    var trackKeys = [String: Track.Placement]()
    var placements = [String: Track.Placement]()
    var learned = [Track.Placement: [String: String]]()
    var recommendedTopics = Set<Track.Placement>()
    package let marks: [UUID: Highlight]
    let markHistory: [String: Int]
    package private(set) var points = [String: StudyPoint]()
    package private(set) var conflicts = [String: Set<String>]()
    package private(set) var history = [String: Set<String>]()
    package private(set) var readingHistory = [String: Set<String>]()
    package private(set) var topics = [String: Int]()
    var large = Set<String>()
    var usedLarge = Set<String>()
    private var estimates = [ReadingKind: Int]()
    private var recordedMinutes = [String: Int]()

    package func actualMinutes(on date: String, path: String) -> Int? {
        recordedMinutes[date + "/" + path]
    }
    package internal(set) var candidates = [StudyTask]()
    package internal(set) var selected = [StudyPoint]()
    package internal(set) var reading = [PlannedReading]()
    package var today: [StudyTask] {
        reading.compactMap { item in
            plan.targets[item.path].map { StudyTask(path: $0, article: item, minutes: item.minutes ?? 0, reason: item.reason) }
        } + selected.map(StudyTask.init(point:))
    }
    package internal(set) var relatedTasks = [String: [StudyLink]]()
    var linkChoices = [String: [StudyLink]]()
    package internal(set) var deferred = 0
    package private(set) var spent = 0
    package var planned: Int {
        selected.reduce(0) { $0 + $1.minutes } + reading.reduce(0) { $0 + ($1.minutes ?? 0) }
    }
    package var remainingMinutes: Int { max(0, budget - spent - planned) }
    package let plan: ReadingPlan
    package let paths: Set<String>

    package private(set) var careerNotes = [String]()

    package var reviews: [StudyPoint] { selected.filter { $0.due != nil } }
    package var fresh: [StudyPoint] { selected.filter { $0.due == nil } }
    var assignments: [PlannedReading] { reading + selected.compactMap(\.assignment) }
    package var later: [PlannedReading] {
        let scheduled = Set(assignments.map(\.path) + candidates.compactMap { $0.article?.path })
        return plan.items.filter { !scheduled.contains($0.path) }
    }

    package static let defaultMinutes = 45

    package init(_ index: Index, at: Date = .now, minutes: Int = defaultMinutes, preview: Bool = true) throws {
        self.index = index
        date = at
        tracks = try index.workspace.tracks()
        var log = try WorkspaceLog(index.workspace, for: .study, through: at, trackProgress: !tracks.isEmpty)
        log.hideEndedRecommendations(tracks)
        var plan = ReadingPlan(index, events: log.reading)
        plan.matchNewNotes(at: at)
        day = localDay(at)
        let start = Calendar.current.startOfDay(for: at)
        recommendedToday = log.points.contains { $0.at >= start && $0.type == .candidate }
            || log.reading.contains { $0.at >= start && $0.suggested == true }
        budget = max(0, minutes)
        self.plan = plan
        (marks, markHistory) = try Self.restoreMarks(log.marks, index: index)
        paths = Set(plan.targets.values)
        for path in paths.sorted() {
            guard let doc = index.documents[path] else { continue }
            if doc.bytes >= 12_000 { large.insert(path) }
            let wiki = doc.library.wikiPrefix
            let parts = doc.relative.dropFirst(wiki.count).split(separator: "/")
            let topic = doc.library.id + (doc.relative.hasPrefix(wiki) && parts.count > 1 ? "/" + parts[0] : "")
            let modes = doc.library.modes
            let career = modes["career"]?.matches(doc.relative) == true
            let knowledge = modes["knowledge"]?.matches(doc.relative) == true
            let cards = doc.cards
            if career && cards.isEmpty { careerNotes.append(path) }
            for card in cards {
                let id = doc.cardID(card)
                if let first = points.removeValue(forKey: id) {
                    conflicts[id] = [first.path, path]
                }
                if conflicts[id] != nil {
                    conflicts[id]?.insert(path)
                    continue
                }
                var point = StudyPoint(id: id, title: card.title, path: path, topic: topic, file: doc.url,
                    line: card.block?.line, block: card.block?.id, back: card.back, answerLine: card.answer?.line,
                    knowledge: knowledge, career: career)
                if let block = card.block {
                    point.questionLines = (card.answer?.line ?? block.line)..<(card.answer?.end ?? block.end)
                }
                if career, let block = card.block, let lines = point.questionLines {
                    // 相对链接只按题目所属库解析。别的库仍能用显式路径指向同一题块。
                    for edge in index.connections[path]?.outgoing ?? [] where lines.contains(edge.sourceLine) {
                        point.related.insert(plan.primaryPath(edge.path))
                    }
                    for alias in index.libraryPaths(for: path) {
                        for edge in index.connections[alias]?.incoming ?? []
                            where edge.anchor == "^" + block.id && plan.primaryPath(edge.path) == edge.path {
                            point.related.insert(edge.path)
                        }
                    }
                }
                points[id] = point
            }
        }
        restoreTracks(log.trackEvents)
        usedLarge = restore(log.points, through: at).intersection(large)
        schedule(preview: preview)
        if !preview { connectTasks(log.points) }
    }

    private mutating func restore(_ log: [PointEvent], through at: Date) -> Set<String> {
        var used = Set<String>()
        var samples = [String: (path: String, at: Date, minutes: Int)]()
        var last = [String: Date]()
        var charged = [String: Int]()
        let since = localDay(at, addingDays: -6)
        for event in log {
            let id = event.id
            let date = localDay(event.at)
            switch event.type {
            case .today, .backlog:
                points[id]?.task = event
                points[id]?.suggestion = nil
                points[id]?.ignored = false
            case .candidate:
                points[id]?.suggestion = event
            case .remove:
                // 往日没完成的待办也能移出，当天的待办只能先退回候选区。
                if let task = points[id]?.task, task.type == .backlog || localDay(task.at) < date { points[id]?.task = nil }
                points[id]?.suggestion = nil
            case .dismiss, .ignore:
                points[id]?.suggestion = nil
                let ignored = event.type == .ignore && date == day
                points[id]?.ignored = ignored
            case .plan:
                if date == day { points[id]?.advice = event.advice }
            case .pin, .unpin:
                guard let material = event.material.map(index.preferredPath) else { continue }
                if event.type == .pin { points[id]?.pins.insert(material) }
                else { points[id]?.pins.remove(material) }
            case .learn, .review:
                if history[date, default: []].insert(id).inserted {
                    if date >= since, let topic = points[id]?.topic { topics[topic, default: 0] += 1 }
                }
                if event.type == .learn, let actual = event.actualMinutes, let point = points[id], point.block == nil {
                    samples[date + "/" + point.path] = (point.path, event.at, actual)
                }
                if date == day, let cost = event.actualMinutes ?? event.minutes, cost > charged[id, default: 0] {
                    spent += cost - charged[id, default: 0]
                    charged[id] = cost
                    if let point = points[id] { used.insert(point.path) }
                }
                points[id]?.task = nil
                points[id]?.suggestion = nil
                last[id] = event.at
                if let rating = event.rating {
                    Self.recordGrade(rating, at: event.at, in: &ratings[id, default: []])
                }
            case .move, .relate, .separate: continue
            }
        }
        for (id, date) in last {
            let grades = ratings[id] ?? []
            let schedule = Self.schedule(after: date, grades: grades)
            points[id]?.due = schedule.due
            if !grades.isEmpty { points[id]?.intervalDays = schedule.days }
            points[id]?.forgot = grades.last?.1 == .again
        }
        for item in plan.readingSessions {
            let date = localDay(item.at)
            let path = plan.targets[item.path]
            let page = path.flatMap { target in
                history[date]?.first { points[$0]?.block == nil && points[$0]?.path == target }
            }
            if page == nil { readingHistory[date, default: []].insert(item.path) }
            if item.action == .done, let actual = item.actualMinutes, let path {
                samples[date + "/" + path] = (path, item.at, actual)
            }
            // 两台设备分别记录整页阅读与复习时，只计较高的一次用时。
            let cost = item.actualMinutes ?? item.minutes
            if date == day, let path, item.direct != true || cost != nil {
                used.insert(path)
                spent += max(0, (cost ?? 0) - (page.flatMap { charged[$0] } ?? 0))
            }
        }
        // 只用读完时亲自填写的样本，避免把计划时间反复当成实际速度。
        recordedMinutes = samples.mapValues(\.minutes)
        let groups = Dictionary(grouping: samples.values) { readingKind($0.path) }
        for (kind, values) in groups {
            let recent = values.sorted { ($0.at, $0.path) > ($1.at, $1.path) }.prefix(7).map(\.minutes).sorted()
            estimates[kind] = (recent[(recent.count - 1) / 2] + recent[recent.count / 2] + 1) / 2
        }
        return used
    }

    private enum ReadingKind: Int { case article = 8, longArticle = 12, paper = 25 }

    private func readingKind(_ path: String) -> ReadingKind {
        if plan.isResearchPaper(path) { return .paper }
        return large.contains(path) ? .longArticle : .article
    }

    func estimatedMinutes(_ path: String) -> Int {
        let kind = readingKind(path)
        return estimates[kind] ?? kind.rawValue
    }

    func readingMinutes(_ path: String) -> Int {
        let kind = readingKind(path)
        if let estimate = estimates[kind] { return min(estimate, max(5, budget)) }
        return kind == .paper ? min(kind.rawValue, max(5, budget)) : kind.rawValue
    }

    static let defaultPointMinutes = 5

    func automaticMinutes(for point: StudyPoint) -> Int {
        point.block == nil && point.due == nil ? readingMinutes(point.path) : Self.defaultPointMinutes
    }

    package func containsReview(_ point: StudyPoint) -> Bool {
        reviews.contains {
            $0.matchesSource(point) && $0.due == point.due &&
                StudyTask(point: $0).matchesAssignment(StudyTask(point: point))
        }
    }

    package func nextReview(_ id: String, grade: Grade, at: Date) -> (due: String, days: Int) {
        Self.nextReview(ratings[id] ?? [], grade: grade, at: at)
    }

    func rate(_ id: String, grade: Grade, at: Date = .now) throws {
        guard day == localDay(at), let item = selected.first(where: { $0.id == id }), item.due != nil
        else { throw FacetError.denied }
        try index.checkReviewSource(item)
        let event = PointEvent(type: .review, at: at, id: id, rating: grade,
                               minutes: item.assignment == nil ? item.minutes : 0)
        try record([event], finishing: item.assignment, at: at)
    }

    func record(_ events: [PointEvent], finishing item: PlannedReading?, at: Date, actualMinutes: Int? = nil) throws {
        if let item {
            var plan = plan
            try plan.change(item, to: .done, points: events, at: at, minutes: actualMinutes)
        } else {
            try plan.appendLog(events)
        }
    }
}

extension Index {
    // 读取工作区失败时保留复习队列。只有当前题目失效时才跳过。
    package func checkReviewSource(_ point: StudyPoint) throws {
        let current = try Workspace(workspace.root)
        do { try checkStudyFile(point.path, points: [point], in: current) }
        catch { throw ReviewSourceError(cause: error) }
    }

    // 文件监听可能尚未更新索引。一次确认多题时，清单和每份原文只读一次。
    func checkStudySources(_ points: [StudyPoint], material: String?) throws {
        var files = Dictionary(grouping: points, by: \.path)
        if let material, files[material] == nil { files[material] = [] }
        guard !files.isEmpty else { return }
        let current = try Workspace(workspace.root)
        for (path, selected) in files {
            try checkStudyFile(path, points: selected, in: current)
        }
    }

    private func checkStudyFile(_ path: String, points: [StudyPoint], in current: Workspace) throws {
        let doc = try document(path)
        guard let library = current.library(matching: doc.library),
              current.libraries.document(at: doc.url)?.path == workspace.libraries.document(at: doc.url)?.path else {
            throw FacetError("知识库已变化，请刷新后重新选择。")
        }
        guard !points.isEmpty else { return }
        // 规则变化也可能让同库的其他笔记产生同 ID 卡片，需由新快照重新判定冲突。
        guard library.wikiPrefix == doc.library.wikiPrefix, library.cardRules == doc.library.cardRules else {
            throw FacetError("卡片规则已变化，请刷新后重新选择。")
        }
        let source = try String(contentsOf: doc.url, encoding: .utf8)
        let note = Markdown(source, filename: doc.url.deletingPathExtension().lastPathComponent).note
        let cards = Dictionary(grouping: note.cards(in: library, relative: doc.relative)) { doc.cardID($0) }
        for point in points {
            guard point.file == doc.url, note.id == doc.note.id, let matches = cards[point.id], matches.count == 1,
                  let card = matches.first, card.title == point.title, card.back == point.back else {
                throw FacetError("知识点已变化，请重新选择。")
            }
        }
    }

    package func excerpt(_ task: StudyTask, readingLine: Int?) throws -> (path: String, line: Int?, text: String, truncated: Bool) {
        let summaries = ["TL;DR", "摘要", "核心理解", "概述", "Abstract"]
        let source: (path: String, line: Int?, text: String)
        if let point = task.point {
            source = try excerpt(point, limit: nil)
        } else {
            let note = try document(task.path).note
            let section = readingLine.flatMap { note.heading(at: $0) } ?? note.headings.first {
                summaries.contains($0.path.last ?? "")
            }
            source = (task.path, section?.line, try read(task.path, line: section?.line).markdown)
        }
        let lines = Markdown.lines(in: source.text)
        var body = lines.dropFirst(Markdown.frontmatter(in: lines)?.bodyStart ?? 0).drop(while: \.isEmpty)
        if let heading = body.first?.wholeMatch(of: /(#{1,6})\s+(.+?)\s*/),
           heading.1.count == 1 || summaries.contains(String(heading.2)) {
            body = body.dropFirst()
        }
        let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (source.path, source.line, String(text.prefix(600)), !text.dropFirst(600).isEmpty)
    }

    package func coreText(_ point: StudyPoint) throws -> String {
        try excerpt(point, followAnswer: false).text
    }

    package func excerpt(_ point: StudyPoint, followAnswer: Bool = true, limit: Int? = 600) throws -> (path: String, line: Int?, text: String) {
        let doc = try document(point.path)
        if followAnswer, let id = point.block, id.hasPrefix("q-"), let block = doc.note.blocks.first(where: { $0.id == id }) {
            for link in doc.note.links where (block.line..<block.end).contains(link.line) {
                let target = graph.resolve(link, from: point.path)
                guard target.status == .ok, let path = target.path, let line = target.line,
                      let note = documents[path]?.note else { continue }
                let anchor = target.anchor?.hasPrefix("^") == true ? target.anchor : nil
                guard anchor != nil || note.headings.contains(where: { $0.line == line }) else { continue }
                let page = try read(path, line: anchor == nil ? line : nil, block: anchor)
                return (path, line, String(page.markdown.prefix(limit ?? .max)))
            }
        }
        let heading = point.back.flatMap { name in doc.note.headings.first { $0.path.last == name } }
        let text = try read(point.path, line: heading?.line, block: point.block).markdown
        return (point.path, point.answerLine ?? heading?.line ?? point.line, String(text.prefix(limit ?? .max)))
    }
}
