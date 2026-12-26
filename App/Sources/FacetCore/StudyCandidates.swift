import Foundation

package enum StudyArea: String, CaseIterable {
    case research = "课题"
    case personal = "个人积累"
}

package struct StudyTask: Identifiable, Sendable {
    package enum Stage: Sendable { case ongoing, review, fresh }

    package let path: String
    package var point: StudyPoint?
    package var article: PlannedReading?
    package var minutes: Int
    package let reason: String
    package var recommended = false
    package var suggestion: String? {
        article?.suggested == true ? article?.reason : point?.suggestion?.reason
    }
    package var unfinished: Bool {
        article?.action == .today || article?.action == .unread || point?.task?.type == .today
    }
    package var needsGrade: Bool { point?.due != nil }
    package var isLocalCandidate: Bool { suggestion == nil && article == nil && point?.task == nil }
    package var removable: Bool { article == nil && point?.task != nil && !needsGrade }
    var suggestedAt: Date? { article?.suggested == true ? article?.at : point?.suggestion?.at }
    private var rank: Int { article?.rank ?? point?.suggestion?.rank ?? .max }
    fileprivate static func priority(_ lhs: Self, _ rhs: Self) -> Bool {
        let a = lhs.suggestedAt, b = rhs.suggestedAt
        if a != b { return (a ?? .distantPast) > (b ?? .distantPast) }
        return lhs.rank < rhs.rank
    }
    package var id: String { point?.id ?? Self.readingID(path) }
    package static func readingID(_ path: String) -> String { "reading/" + path }

    package func matchesAssignment(_ other: StudyTask) -> Bool {
        id == other.id && path == other.path && article?.at == other.article?.at && point?.task?.at == other.point?.task?.at
    }

    package func stage(in plan: ReadingPlan) -> Stage {
        if needsGrade { return .review }
        if article != nil && plan.inProgress(path) { return .ongoing }
        return point?.block == nil && plan.hasRead(path) ? .review : .fresh
    }
}

extension StudyTask {
    package init(point: StudyPoint) {
        self.init(path: point.path, point: point, article: point.assignment, minutes: point.minutes,
                  reason: point.assignment?.reason ?? "")
    }
}

extension Learning {
    package func isReview(_ taskID: String) -> Bool {
        (today + candidates).first { $0.id == taskID }?.stage(in: plan) == .review
    }

    package var mainCandidates: [StudyTask] {
        let foldReviews = candidates.count(where: \.needsGrade) > 5
        let options = candidates.filter { $0.suggestion == nil }
        let suggestions = candidates.filter { $0.suggestion != nil }.sorted(by: StudyTask.priority)
        // 没完成的待办由用户选定，Agent 没选中、到期复习太多时也留在主列表，当天忽略的除外。
        return options.filter { item in
            if item.point?.ignored == true || item.article?.ignored(on: day) == true { return false }
            return item.unfinished || item.article?.action == .progress
                || (suggestions.isEmpty && item.recommended && !(foldReviews && item.needsGrade))
        } + suggestions
    }

    static let freshReason = "新知识"

    // 按最近实际学习的七天在库和主题之间轮换，空过的日子不改变顺序。
    var freshPoints: [StudyPoint] {
        let blocked = Set(plan.items.compactMap { plan.targets[$0.path] })
        let fresh = points.values.filter { $0.due == nil && !$0.ignored && ($0.block != nil || !blocked.contains($0.path)) }
        var groups = Dictionary(grouping: fresh.sorted { $0.id > $1.id }, by: \.topic)
        var counts = [String: Int]()
        var libraries = [String: Int]()
        for date in history.keys.sorted(by: >).prefix(7) {
            for id in history[date] ?? [] {
                if let point = points[id] {
                    counts[point.topic, default: 0] += 1
                    libraries[point.library, default: 0] += 1
                }
            }
        }
        let total = libraries.values.reduce(0, +)
        let heavy = Set(libraries.keys.filter { total >= 4 && libraries[$0, default: 0] * 2 > total })
        func rank(_ p: StudyPoint) -> (Int, Int, Int, String) {
            (heavy.contains(p.library) ? 1 : 0, libraries[p.library, default: 0], counts[p.topic, default: 0], p.id)
        }
        var result = [StudyPoint]()
        while let point = groups.values.compactMap(\.last).min(by: { rank($0) < rank($1) }) {
            groups[point.topic]?.removeLast()
            libraries[point.library, default: 0] += 1
            counts[point.topic, default: 0] += 1
            result.append(point)
        }
        return result
    }

    private struct StudyBudget {
        var remaining: Int
        var occupied: Set<String>
        let large: Set<String>
        var paper: String?

        mutating func reserve(_ item: StudyTask, in plan: ReadingPlan) -> String? {
            let path = item.path
            let isPaper = item.point?.block == nil && plan.isResearchPaper(path)
            if isPaper, let paper, paper != path { return ReadingPlan.paperLimit }
            if large.contains(path) && !occupied.contains(path) {
                guard occupied.count < 5 else { return "每天最多安排 5 份大文档。" }
                occupied.insert(path)
            }
            remaining -= item.minutes
            if isPaper { paper = path }
            return nil
        }
    }

    private var available: StudyBudget {
        StudyBudget(remaining: remainingMinutes, occupied: usedLarge, large: large, paper: plan.paper(on: day))
    }

    mutating func schedule(preview: Bool) {
        let pages = Dictionary(uniqueKeysWithValues: points.values.filter {
            $0.block == nil && ($0.due ?? day) <= day
        }.map { ($0.path, $0) })
        let articles = plan.due(on: day).compactMap { item in
            plan.targets[item.path].map { (item: item, path: $0) }
        }
        var reserved = Set<String>()
        var backlog = [(at: Date, item: StudyTask)]()
        var next = [StudyTask]()
        for (var item, path) in articles {
            let carried = item.action == .progress || (item.action == .today && item.day < day)
            let cost = (carried ? nil : item.minutes) ?? readingMinutes(path)
            let page = pages[path]
            if let task = page?.task, task.type == .today, localDay(task.at) == day { continue }
            if let page { reserved.insert(page.id) }
            if item.action == .today && item.day == day {
                item.minutes = cost
                if var point = page {
                    point.assignment = item
                    point.minutes = cost
                    selected.append(point)
                } else { reading.append(item) }
            } else {
                let reason = switch item.action {
                case _ where plan.inProgress(path): "继续读"
                case .today, .unread: "上次未完成"
                case .tomorrow: "推迟阅读"
                case .next: "下次读"
                case .revisit, .matched: "回访"
                default: "选文"
                }
                let candidate = StudyTask(path: path, point: page, article: item, minutes: cost, reason: reason)
                if item.action == .next && !candidate.needsGrade { next.append(candidate) }
                else { backlog.append((item.at, candidate)) }
            }
        }
        for var point in points.values where !reserved.contains(point.id) {
            guard let task = point.task ?? (point.due == nil ? point.suggestion : nil) else { continue }
            point.minutes = task.minutes ?? Self.defaultPointMinutes
            reserved.insert(point.id)
            if task.type == .today && localDay(task.at) == day {
                selected.append(point)
            } else {
                let reason = task.type == .today ? "上次未完成" : task.type == .backlog ? "手动选择" : Self.freshReason
                backlog.append((task.at, .init(path: point.path, point: point, minutes: point.minutes, reason: reason)))
            }
        }
        selected.sort { $0.id < $1.id }
        let paths = selected.map(\.path) + reading.compactMap { plan.targets[$0.path] }
        usedLarge.formUnion(large.intersection(paths))
        var capacity = available
        func reserve(_ item: StudyTask) -> Bool {
            item.minutes <= capacity.remaining && capacity.reserve(item, in: plan) == nil
        }

        let due = points.values.filter { !reserved.contains($0.id) && $0.isDue(on: day) }.sorted {
            ($0.forgot ? 0 : 1, $0.due!, $0.id) < ($1.forgot ? 0 : 1, $1.due!, $1.id)
        }
        var waiting = backlog.sorted { ($0.at, $0.item.id) < ($1.at, $1.item.id) }.map(\.item)
        waiting += due.map {
            .init(path: $0.path, point: $0, minutes: automaticMinutes(for: $0), reason: $0.forgot ? "上次忘记" : "复习")
        }
        if !preview { waiting.sort(by: StudyTask.priority) }
        let compressed = waiting.reduce(0) { $0 + $1.minutes } > capacity.remaining
        func priority(_ item: StudyTask) -> Int {
            if item.article != nil && plan.inProgress(item.path) { return 0 }
            if item.unfinished { return 1 }
            if compressed && item.needsGrade { return 2 }
            if item.point?.task != nil { return 3 }
            return 4
        }
        waiting.sort { priority($0) < priority($1) }
        // 预算只影响本地初选和自动安排的复习。
        var hasSuggestion = false
        for var item in waiting {
            if compressed && !plan.isResearchPaper(item.path) {
                if item.needsGrade { item.minutes = min(item.minutes, 2) }
                else if item.article != nil && item.point == nil { item.minutes = min(item.minutes, 5) }
            }
            let eligible = preview || item.suggestion != nil || !hasSuggestion || priority(item) <= 2
            item.recommended = eligible && item.point?.ignored != true &&
                item.article?.ignored(on: day) != true && reserve(item)
            if item.recommended && item.suggestion != nil { hasSuggestion = true }
            if !item.recommended { deferred += 1 }
            candidates.append(item)
        }
        // 先按短时复习留出名额，再按优先级恢复原估时，避免只超几分钟就压缩整批。
        if compressed {
            for i in waiting.indices where candidates[i].recommended && capacity.remaining > 0 {
                let extra = min(capacity.remaining, waiting[i].minutes - candidates[i].minutes)
                candidates[i].minutes += extra
                capacity.remaining -= extra
            }
        }

        func includeNext(for point: StudyPoint) {
            next.removeAll { item in
                guard item.path.hasPrefix(point.library + "/") else { return false }
                var candidate = item
                candidate.recommended = (preview || item.suggestion != nil) &&
                    item.article?.ignored(on: day) != true && reserve(item)
                candidates.append(candidate)
                return true
            }
        }
        for point in selected + waiting.compactMap(\.point) where !next.isEmpty { includeNext(for: point) }

        // 休息日不把同一批复习从「到期」推成积压，挤掉原来的新知识。
        let latest = history.keys.max() ?? day
        let overdue = due.filter { $0.due! < day && $0.due! <= latest }
        if preview && deferred == 0 && overdue.count < 5 {
            for point in freshPoints where !reserved.contains(point.id) {
                guard capacity.remaining >= 5 else { break }
                let item = StudyTask(path: point.path, point: point, minutes: min(budget, automaticMinutes(for: point)),
                                     reason: Self.freshReason, recommended: true)
                guard reserve(item) else { continue }
                candidates.append(item)
                if !next.isEmpty { includeNext(for: point) }
            }
        }

        candidates = candidates.filter(\.recommended) + candidates.filter { !$0.recommended }
    }

    package var recommendedReviews: [StudyTask] {
        candidates.filter { $0.recommended && $0.needsGrade }
    }

    package func generate(_ ids: Set<String>, at: Date = .now) throws {
        var chosen = candidates.filter { ids.contains($0.id) }
        guard day == localDay(at), !chosen.isEmpty, ids.count == chosen.count else {
            throw FacetError("候选已变化，请重新选择。")
        }
        for i in chosen.indices { chosen[i].minutes = manualMinutes(for: chosen[i]) }
        try schedule(chosen, at: at)
    }

    package func manualMinutes(for item: StudyTask) -> Int {
        if let article = item.article {
            if article.action != .progress && article.action != .today, let minutes = article.minutes { return minutes }
        } else if item.needsGrade || item.point?.block != nil { return Self.defaultPointMinutes }
        return estimatedMinutes(item.path)
    }

    package func addRecommendedReviews(at: Date = .now) throws {
        guard day == localDay(at), !recommendedReviews.isEmpty else { throw FacetError("复习安排已变化，请重新确认。") }
        try schedule(recommendedReviews, at: at)
    }

    package func addToToday(_ id: String, at: Date = .now) throws {
        if candidates.contains(where: { $0.id == id }) { return try generate([id], at: at) }
        guard day == localDay(at), let point = points[id], point.due == nil, point.task == nil,
              !plan.items.contains(where: { plan.targets[$0.path] == point.path && point.block == nil }) else {
            throw FacetError("该知识点已有安排，请在控制台查看。")
        }
        var item = StudyTask(path: point.path, point: point, minutes: point.minutes, reason: "手动选择")
        item.minutes = manualMinutes(for: item)
        try schedule([item], at: at)
    }

    package func limit(for chosen: [StudyTask]) -> String? {
        var capacity = available
        for item in chosen {
            if let message = capacity.reserve(item, in: plan) { return message }
        }
        return nil
    }

    @discardableResult
    package func changeReading(_ item: PlannedReading, to action: PlannedReading.Action,
                               minutes: Int? = nil, at: Date = .now) throws -> PlannedReading {
        guard day == localDay(at), minutes == nil || action == .progress else {
            throw FacetError("阅读安排已更新，请重新确认。")
        }
        var item = item
        var change = action
        switch action {
        case .today:
            guard let path = plan.targets[item.path], plan.valid(item.path) else { throw FacetError.denied }
            var task = StudyTask(path: path, article: item, minutes: 0, reason: item.reason)
            task.minutes = manualMinutes(for: task)
            if let message = limit(for: [task]) { throw FacetError(message) }
            item.minutes = task.minutes
        case .progress:
            guard reading.contains(where: { $0.path == item.path }) else {
                throw FacetError("只有独立阅读能记录进度。")
            }
            if minutes == 0 { change = .unread }
        case .unread:
            // 今日待办菜单可能跨日停留。候选区主动改期则可以处理昨天的任务。
            guard let current = today.first(where: { $0.article?.path == item.path }) else {
                throw FacetError("今日待办已变化，请刷新。")
            }
            if current.point != nil { change = .tomorrow }
        case .done, .matched: throw FacetError.denied
        case .add, .next, .tomorrow, .revisit, .similar, .dismiss: break
        }
        var plan = plan
        return try plan.change(item, to: change, at: at, minutes: minutes)
    }

    package func setMinutes(_ minutes: Int, for task: StudyTask, at: Date = .now) throws {
        guard day == localDay(at), (1...240).contains(minutes) else { throw FacetError("请重新确认日期和时长。") }
        if var current = today.first(where: { $0.matchesAssignment(task) }) {
            current.minutes = minutes
            try saveToday([current], at: at)
        } else if let item = task.article, plan.isResearchPaper(task.path),
                  candidates.contains(where: { $0.id == task.id && $0.article?.at == item.at }) {
            var plan = plan
            try plan.save([.init(at: at, path: item.path, day: day, reason: item.reason, action: .add,
                                 wish: item.wish, minutes: minutes, suggested: item.suggested,
                                 rank: item.rank, originalReason: item.originalReason)])
        } else {
            throw FacetError("学习安排已更新，请刷新后重试。")
        }
    }

    private func schedule(_ chosen: [StudyTask], at: Date) throws {
        if let message = limit(for: chosen) { throw FacetError(message) }
        try saveToday(chosen, at: at)
    }

    private func saveToday(_ chosen: [StudyTask], at: Date) throws {
        var articles = [PlannedReading]()
        var events = [PointEvent]()
        for item in chosen {
            if let article = item.article {
                articles.append(.init(at: at, path: article.path, day: day, reason: article.reason,
                                      action: .today, wish: article.wish, minutes: item.minutes))
            } else {
                events.append(.init(type: .today, at: at, id: item.id, minutes: item.minutes,
                                    reason: item.suggestion ?? item.point?.task?.reason ?? item.reason))
            }
        }
        var plan = plan
        try plan.save(articles, points: events)
    }

    package func ignore(_ id: String, at: Date = .now) throws {
        guard day == localDay(at), let item = candidates.first(where: { $0.id == id }) else {
            throw FacetError("候选已变化，请刷新后重试。")
        }
        if let article = item.article, article.suggested == true {
            var plan = plan
            try plan.ignore(article, at: at)
        } else if let point = item.point {
            try plan.appendLog([PointEvent(type: .ignore, at: at, id: point.id)])
        }
    }

    package func offerReading(_ path: String, next: Bool = false, at: Date = .now) throws {
        guard day == localDay(at), scheduledTask(for: path) == nil else {
            throw FacetError("今日待办已变化，请刷新。")
        }
        var plan = plan
        if next { try plan.readNext(path, at: at) }
        else { try plan.offer(path, at: at) }
    }

    package func returnToCandidates(_ task: StudyTask, at: Date = .now) throws {
        guard day == localDay(at), let current = today.first(where: { $0.matchesAssignment(task) }) else {
            throw FacetError("今日待办已变化，请刷新。")
        }
        if let item = current.article {
            try changeReading(item, to: .add, at: at)
        } else {
            try plan.appendLog([PointEvent(type: .backlog, at: at, id: current.id, minutes: current.minutes)])
        }
    }

    package func removeCandidate(_ id: String, at: Date = .now) throws {
        guard day == localDay(at), candidates.contains(where: { $0.id == id && $0.removable }) else {
            throw FacetError("候选已变化，请刷新后重试。")
        }
        try plan.appendLog([PointEvent(type: .remove, at: at, id: id)])
    }
}
