import Foundation
import FSRS

struct PointEvent: LogEvent {
    enum Kind: String, Codable {
        case learn = "point.learn", review = "point.review", plan = "point.plan"
        case pin = "point.pin", unpin = "point.unpin", move = "point.move"
    }
    let type: Kind
    let at: Date
    var id: String
    var rating: Rating?
    var material: String?
    var minutes: Int?
    var redirects: [String: String]?
    var advice: StudyPoint.Advice?

    // 倒序合并后续移动，旧路径重新使用时，其新记录不受之前的移动影响。
    static func resolvingMoves(in log: [Self], through at: Date) -> [Self] {
        var events = log.filter { $0.at <= at }
        var redirects = [String: String]()
        for i in events.indices.reversed() {
            if events[i].type == .move, let moved = events[i].redirects {
                let targets = moved.mapValues { redirects[$0] ?? $0 }
                redirects.merge(targets) { _, earlier in earlier }
            } else if !redirects.isEmpty {
                if let id = redirects[events[i].id] { events[i].id = id }
                if let path = events[i].material, let new = redirects[path] { events[i].material = new }
            }
        }
        return events
    }
}

package struct StudyPoint: Identifiable, Sendable {
    package struct Advice: Codable, Sendable {
        package let question: String
        package let keyPoints: [String]
    }
    package var advice: Advice?
    package let id, title, path, topic: String
    package let line: Int?
    let block, back: String?
    package var due: String?
    package var forgot = false
    package var pins = Set<String>()
    package var minutes = 0
    package var assignment: PlannedReading?
    package var library: String { String(topic.prefix { $0 != "/" }) }
}

package struct Learning: Sendable {
    package let day: String
    package let budget: Int
    package private(set) var points = [String: StudyPoint]()
    package private(set) var history = [String: Set<String>]()
    package private(set) var topics = [String: Int]()
    package private(set) var selected = [StudyPoint]()
    package private(set) var reading = [PlannedReading]()
    package private(set) var deferred = 0
    package private(set) var spent = 0
    package private(set) var planned = 0
    private let workspace: Workspace
    package let plan: ReadingPlan
    package let paths: Set<String>

    package static let defaultMinutes = 45

    package init(_ index: Index, at: Date = .now, minutes: Int = defaultMinutes, matchNewNotes: Bool = false) throws {
        let log = try WorkspaceLog(index.workspace, for: .study)
        var plan = ReadingPlan(index, events: log.reading)
        if matchNewNotes { try plan.matchNewNotes(at: at) }
        day = localDay(at)
        budget = max(0, minutes)
        self.plan = plan
        workspace = index.workspace
        paths = Set(plan.targets.values)
        var large = Set<String>()
        for path in paths.sorted() {
            guard let doc = index.documents[path] else { continue }
            if doc.bytes >= 12_000 { large.insert(path) }
            let wiki = doc.library.layer("wiki") + "/"
            let parts = doc.relative.dropFirst(wiki.count).split(separator: "/")
            let topic = doc.library.id + (doc.relative.hasPrefix(wiki) && parts.count > 1 ? "/" + parts[0] : "")
            for card in doc.cards {
                let id = doc.cardID(card)
                guard points[id] == nil else { throw FacetError("知识点 ID 重复，请检查 \(id)。") }
                points[id] = StudyPoint(id: id, title: card.title, path: path, topic: topic,
                                        line: card.block?.line, block: card.block?.id, back: card.back)
            }
        }
        let used = restore(log.points, through: at)
        schedule(large: large, used: used)
    }

    private mutating func restore(_ log: [PointEvent], through at: Date) -> Set<String> {
        var used = Set<String>()
        var reviews = [String: [(Date, Rating)]]()
        var last = [String: Date]()
        var charged = [String: Int]()
        let since = localDay(Calendar.current.date(byAdding: .day, value: -6, to: at)!)
        for event in PointEvent.resolvingMoves(in: log, through: at) {
            let id = event.id
            let date = localDay(event.at)
            switch event.type {
            case .plan:
                if date == day { points[id]?.advice = event.advice }
            case .pin, .unpin:
                guard let material = event.material else { continue }
                if event.type == .pin { points[id]?.pins.insert(material) }
                else { points[id]?.pins.remove(material) }
            case .learn, .review:
                if history[date, default: []].insert(id).inserted {
                    if date >= since, let topic = points[id]?.topic { topics[topic, default: 0] += 1 }
                }
                if date == day, let cost = event.minutes, cost > charged[id, default: 0] {
                    spent += cost - charged[id, default: 0]
                    charged[id] = cost
                    if let point = points[id] { used.insert(point.path) }
                }
                if last[id] == nil || event.rating != nil { last[id] = event.at }
                if let rating = event.rating {
                    if let previous = reviews[id]?.last, localDay(previous.0) == date { reviews[id]?.removeLast() }
                    reviews[id, default: []].append((event.at, rating))
                }
            case .move: continue
            }
        }
        for (id, date) in last {
            let tomorrow = localDay(Calendar.current.date(byAdding: .day, value: 1, to: date)!)
            let ratings = reviews[id] ?? []
            points[id]?.due = max(tomorrow, replay(ratings).map { localDay($0.due) } ?? tomorrow)
            points[id]?.forgot = ratings.last?.1 == .again
        }
        for item in plan.completed where localDay(item.at) == day {
            if let path = plan.targets[item.path] { used.insert(path); spent += item.minutes ?? 0 }
        }
        return used
    }

    private mutating func schedule(large: Set<String>, used: Set<String>) {
        var usedLarge = used.intersection(large)
        func reserve(_ path: String, minutes: Int) -> Bool {
            guard spent + planned + minutes <= budget else { return false }
            if large.contains(path) {
                guard usedLarge.count < 5 || usedLarge.contains(path) else { return false }
                usedLarge.insert(path)
            }
            planned += minutes
            return true
        }
        func readingMinutes(_ path: String) -> Int { large.contains(path) ? 12 : 8 }

        let due = points.values.filter { $0.due.map { $0 <= day } ?? false }.sorted {
            ($0.forgot ? 0 : 1, $0.due!, $0.id) < ($1.forgot ? 0 : 1, $1.due!, $1.id)
        }
        let manual = plan.due(on: day).compactMap { item in
            plan.targets[item.path].map { (item: item, path: $0) }
        }
        let arranged = Set(manual.map(\.path))
        let readingCost = manual.reduce(0) { $0 + readingMinutes($1.path) }
        let standalone = due.filter { $0.block != nil || !arranged.contains($0.path) }
        let reviewMinutes = 5
        let compressed = spent + standalone.count * reviewMinutes + readingCost > budget
        let pages = Dictionary(uniqueKeysWithValues: points.values.filter {
            $0.block == nil && ($0.due ?? day) <= day
        }.map { ($0.path, $0) })
        for (var item, path) in manual {
            let cost = compressed ? 5 : readingMinutes(path)
            guard reserve(path, minutes: cost) else { deferred += 1; continue }
            item.minutes = cost
            if var point = pages[path] {
                point.assignment = item
                point.minutes = cost
                selected.append(point)
            } else { reading.append(item) }
        }
        for var point in standalone {
            point.minutes = compressed ? 2 : reviewMinutes
            guard reserve(point.path, minutes: point.minutes) else { deferred += 1; continue }
            selected.append(point)
        }
        guard deferred == 0, due.filter({ $0.due! < day }).count < 5 else { return }

        let reserved = Set(plan.items.compactMap { plan.targets[$0.path] })
        var libraries = [String: Int]()
        for (topic, count) in topics { libraries[String(topic.prefix { $0 != "/" }), default: 0] += count }
        let total = libraries.values.reduce(0, +)
        let heavy = Set(libraries.keys.filter { total >= 4 && libraries[$0, default: 0] * 2 > total })
        var counts = topics
        let fresh = points.values.filter { $0.due == nil && !reserved.contains($0.path) }
        var groups = Dictionary(grouping: fresh.sorted { $0.id > $1.id }, by: \.topic)
        let questionMinutes = 5
        while spent + planned + questionMinutes <= budget {
            func rank(_ p: StudyPoint) -> (Int, Int, Int, String) {
                (heavy.contains(p.library) ? 1 : 0, libraries[p.library, default: 0], counts[p.topic, default: 0], p.id)
            }
            guard var point = groups.values.compactMap(\.last).min(by: { rank($0) < rank($1) }) else { break }
            groups[point.topic]?.removeLast()
            point.minutes = min(budget, point.block != nil ? questionMinutes : readingMinutes(point.path))
            guard reserve(point.path, minutes: point.minutes) else { continue }
            libraries[point.library, default: 0] += 1
            counts[point.topic, default: 0] += 1
            selected.append(point)
        }
    }

    package func confirm(_ advice: StudyAdvice, at: Date = .now) throws {
        guard day == localDay(at) else { throw FacetError("日期已过，请重新规划。") }
        try advice.validate(self)
        let events: [PointEvent] = advice.items.flatMap { group in
            group.ids.map { id in
                PointEvent(type: .plan, at: at, id: id,
                           advice: .init(question: group.question, keyPoints: group.keyPoints))
            }
        }
        try workspace.appendLog(events)
    }

    package func pin(_ path: String, to id: String, enabled: Bool, at: Date = .now) throws {
        guard paths.contains(path), points[id] != nil else { throw FacetError.denied }
        try workspace.appendLog([PointEvent(type: enabled ? .pin : .unpin, at: at,
                                            id: id, material: path)])
    }

    package func learn(_ ids: Set<String>, at: Date = .now) throws {
        guard day == localDay(at), ids.allSatisfy({ points[$0] != nil }) else { throw FacetError.denied }
        let events = ids.subtracting(history[day] ?? []).sorted().map { id in
            let cost = selected.first { $0.id == id }?.minutes
            return PointEvent(type: .learn, at: at, id: id, minutes: cost ?? 5)
        }
        try workspace.appendLog(events)
    }

    package func rate(_ id: String, grade: Int, at: Date = .now) throws {
        guard day == localDay(at), let item = selected.first(where: { $0.id == id }), item.due != nil,
              let rating = Rating(rawValue: grade) else { throw FacetError.denied }
        let event = PointEvent(type: .review, at: at, id: id, rating: rating,
                               minutes: item.assignment == nil ? item.minutes : 0)
        if let assignment = item.assignment {
            var plan = plan
            try plan.change(assignment, to: .done, points: [event], at: at)
        } else { try workspace.appendLog([event]) }
    }
}

extension Index {
    package func coreText(_ point: StudyPoint) throws -> String {
        let doc = try document(point.path)
        let heading = point.back.flatMap { name in doc.note.headings.first { $0.path.last == name } }
        return String(try read(point.path, line: heading?.line, block: point.block).markdown.prefix(600))
    }
}
