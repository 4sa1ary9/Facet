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
    package var removable: Bool { article == nil && point?.task != nil && point?.due == nil }
    fileprivate var suggestedAt: Date? { article?.suggested == true ? article?.at : point?.suggestion?.at }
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
        if point?.due != nil { return .review }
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
        let foldReviews = candidates.count(where: { $0.point?.due != nil }) > 5
        let options = candidates.filter { $0.suggestion == nil && (!foldReviews || $0.point?.due == nil) }
        let suggestions = candidates.filter { $0.suggestion != nil }.sorted(by: StudyTask.priority)
        // 没完成的待办由用户选定，Agent 没选中也留在主列表，当天忽略的除外。
        return options.filter { item in
            if item.point?.ignored == true || item.article?.ignored(on: day) == true { return false }
            return item.unfinished || item.article?.action == .progress || (suggestions.isEmpty && item.recommended)
        } + suggestions
    }

    // 遗留条目可能占满预算。两块都要给出可选的新知识，Agent 才能决定延续还是换新。
    // `ids` 是 Agent 已选的条目，等待期间学习记录变化也不能让它们失效。
    package static func recommendationPreview(_ index: Index, at: Date = .now, minutes: Int,
                                              including ids: Set<String> = [], searchTracks: Bool = true) throws -> Learning {
        var preview = try Learning(index, at: at, minutes: minutes)
        let plan = preview.plan
        let listed = Set(preview.candidates.map(\.id))
        let fresh = preview.freshPoints.filter { $0.suggestion == nil && $0.task == nil && !listed.contains($0.id) }
        for area in StudyArea.allCases {
            let options = fresh.filter { plan.area(of: $0.path) == area }
            let count = preview.candidates.count { $0.reason == Self.freshReason && $0.suggestion == nil && plan.area(of: $0.path) == area }
            let shown = Set(options.prefix(max(0, ReadingPlan.pickLimit - count)).map(\.id)).union(ids)
            for point in options where shown.contains(point.id) {
                let cost = point.block == nil ? preview.readingMinutes(point.path) : 5
                preview.candidates.append(.init(path: point.path, point: point, minutes: cost, reason: Self.freshReason))
            }
        }
        if searchTracks { try preview.includeTracks() }
        return preview
    }

    private static let freshReason = "新知识"

    // 按最近实际学习的七天在库和主题之间轮换，空过的日子不改变顺序。
    private var freshPoints: [StudyPoint] {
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

    func recommendationContext(articles: [String], for date: String) throws -> String {
        struct Link: Encodable {
            let id, path: String?
            let title: String
        }
        struct Option: Encodable {
            let id, path: String?
            let area, title, source: String
            let since: String?
            let minutes: Int
            let pins: [String]
            let linked: [Link]
        }
        func links(_ source: StudyLink) -> [Link] {
            guard date == day else { return [] }
            return suggestedLinks(source).map { item in
                let file = item.id == plan.files[item.task.path]
                return Link(id: file ? nil : item.id, path: file ? item.id : nil, title: item.task.title)
            }
        }
        var options = (date == day ? candidates : []).map { item in
            let point = item.point
            let task = link(item.path, point: point)
            var source = [item.reason]
            var since = item.article?.day ?? point?.task.map { localDay($0.at) } ?? point?.due
            if item.unfinished || item.article?.action == .progress {
                let reason = item.article?.originalReason ?? item.article?.reason ?? point?.task?.reason ?? ""
                source = ["已加入待办但未完成，计划日 \(since ?? "")，原理由：\(reason)"]
            }
            if let reason = item.suggestion, let at = item.suggestedAt {
                let date = localDay(at)
                if !item.unfinished { since = date }
                source.append("已推荐但未读，推荐日 \(date)，原理由：\(reason)")
            }
            if item.article != nil, plan.inProgress(item.path) {
                source.append(plan.lastSession(item.path).map { "上次读了 \($0) 分钟" } ?? "已读一部分")
            }
            return Option(id: item.id, path: nil, area: plan.area(of: item.path).rawValue, title: task.title,
                          source: source.joined(separator: "；"), since: since,
                          minutes: item.minutes, pins: point?.pins.sorted() ?? [], linked: links(task))
        }
        for file in articles {
            guard let path = plan.targets[file] else { continue }
            let task = link(path)
            options.append(Option(id: nil, path: file, area: plan.area(of: path).rawValue, title: task.title,
                                  source: plan.isResearchPaper(path) ? "课题论文" : "文章", since: nil,
                                  minutes: readingMinutes(path), pins: [], linked: links(task)))
        }
        let assigned = (date == day ? assignedTasks : []).map {
            Option(id: $0.id, path: nil, area: plan.area(of: $0.path).rawValue, title: $0.title,
                   source: "已在待办，只能补充关联项", since: nil, minutes: 0, pins: [], linked: links($0))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let recent = history.keys.sorted(by: >).prefix(7).map { date in
            date + " " + (history[date] ?? []).sorted().compactMap { points[$0]?.title }.joined(separator: "、")
        }
        return """
        最近七个实际学习日：\(recent)
        \(date) 的预算 \(budget) 分钟，已用 \(date == day ? spent : 0)，已安排 \(date == day ? planned : 0)。已占用的课题论文名额：\(plan.paper(on: date) ?? "无")。
        已在待办：\(String(decoding: try encoder.encode(assigned), as: UTF8.self))
        待下次学同库时读：\(plan.items.filter { $0.action == .next }.map(\.path))
        本地初选（含到期复习、遗留、新知识与补充文章）：\(String(decoding: try encoder.encode(options), as: UTF8.self))
        """
    }

    private struct StudyBudget {
        let allowance: Int
        var reserved = 0
        var remaining: Int { allowance - reserved }
        var occupied: Set<String>
        let large: Set<String>
        var paper: String?

        mutating func reserve(_ minutes: Int, for path: String, paper isPaper: Bool) -> String? {
            if isPaper, let paper, paper != path { return ReadingPlan.paperLimit }
            if large.contains(path) && !occupied.contains(path) {
                guard occupied.count < 5 else { return "每天最多安排 5 份大文档。" }
                occupied.insert(path)
            }
            reserved += minutes
            if isPaper { paper = path }
            return nil
        }
    }

    private var available: StudyBudget {
        StudyBudget(allowance: remainingMinutes, occupied: usedLarge, large: large, paper: plan.paper(on: day))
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
                if item.action == .next && page?.due == nil { next.append(candidate) }
                else { backlog.append((item.at, candidate)) }
            }
        }
        for var point in points.values where !reserved.contains(point.id) {
            guard let task = point.task ?? (point.due == nil ? point.suggestion : nil) else { continue }
            point.minutes = task.minutes ?? 5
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
        func reserve(_ path: String, _ minutes: Int, block: Bool = false) -> Bool {
            minutes <= capacity.remaining && capacity.reserve(minutes, for: path, paper: !block && plan.isResearchPaper(path)) == nil
        }

        let due = points.values.filter { !reserved.contains($0.id) && ($0.due.map { $0 <= day } ?? false) }.sorted {
            ($0.forgot ? 0 : 1, $0.due!, $0.id) < ($1.forgot ? 0 : 1, $1.due!, $1.id)
        }
        var waiting = backlog.sorted { ($0.at, $0.item.id) < ($1.at, $1.item.id) }.map(\.item)
        waiting += due.map {
            .init(path: $0.path, point: $0, minutes: 5, reason: $0.forgot ? "上次忘记" : "复习")
        }
        if !preview { waiting.sort(by: StudyTask.priority) }
        let compressed = waiting.reduce(0) { $0 + $1.minutes } > capacity.remaining
        func priority(_ item: StudyTask) -> Int {
            if item.article != nil && plan.inProgress(item.path) { return 0 }
            if item.unfinished { return 1 }
            if compressed && item.point?.due != nil { return 2 }
            if item.point?.task != nil { return 3 }
            return 4
        }
        waiting.sort { priority($0) < priority($1) }
        // 预算只影响本地初选和自动安排的复习。
        var hasSuggestion = false
        for var item in waiting {
            if compressed && !plan.isResearchPaper(item.path) {
                if item.point?.due != nil { item.minutes = min(item.minutes, 2) }
                else if item.article != nil && item.point == nil { item.minutes = min(item.minutes, 5) }
            }
            let eligible = preview || item.suggestion != nil || !hasSuggestion || priority(item) <= 2
            item.recommended = eligible && item.point?.ignored != true &&
                item.article?.ignored(on: day) != true && reserve(item.path, item.minutes, block: item.point?.block != nil)
            if item.recommended && item.suggestion != nil { hasSuggestion = true }
            if !item.recommended { deferred += 1 }
            candidates.append(item)
        }
        // 先按短时复习留出名额，再按优先级恢复原估时，避免只超几分钟就压缩整批。
        if compressed {
            for i in waiting.indices where candidates[i].recommended && capacity.remaining > 0 {
                let extra = min(capacity.remaining, waiting[i].minutes - candidates[i].minutes)
                candidates[i].minutes += extra
                capacity.reserved += extra
            }
        }

        func includeNext(for point: StudyPoint) {
            next.removeAll { item in
                guard item.path.hasPrefix(point.library + "/") else { return false }
                var candidate = item
                candidate.recommended = (preview || item.suggestion != nil) &&
                    item.article?.ignored(on: day) != true && reserve(item.path, item.minutes)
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
                let cost = min(budget, point.block != nil ? 5 : readingMinutes(point.path))
                guard reserve(point.path, cost, block: point.block != nil) else { continue }
                candidates.append(.init(path: point.path, point: point, minutes: cost, reason: Self.freshReason, recommended: true))
                if !next.isEmpty { includeNext(for: point) }
            }
        }

        candidates = candidates.filter(\.recommended) + candidates.filter { !$0.recommended }
    }

    package var recommendedReviews: [StudyTask] {
        candidates.filter { $0.recommended && $0.point?.due != nil }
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
            return estimatedMinutes(item.path)
        }
        if item.point?.due != nil || item.point?.block != nil { return 5 }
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
        let cost = point.block == nil ? estimatedMinutes(point.path) : 5
        try schedule([.init(path: point.path, point: point, minutes: cost, reason: "手动选择")], at: at)
    }

    package func limit(for chosen: [StudyTask]) -> String? {
        var capacity = available
        for item in chosen {
            let paper = item.point?.block == nil && plan.isResearchPaper(item.path)
            if let message = capacity.reserve(item.minutes, for: item.path, paper: paper) { return message }
        }
        return nil
    }

    package func saveProgress(_ item: PlannedReading, minutes: Int, at: Date = .now) throws {
        guard day == localDay(at), item.day == day, item.action == .today,
              reading.contains(where: { $0.path == item.path }), (0...1440).contains(minutes) else {
            throw FacetError("阅读安排已更新，请重新确认。")
        }
        var plan = plan
        try plan.change(item, to: minutes == 0 ? .unread : .progress, points: [], at: at, minutes: minutes)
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
            var plan = plan
            try plan.change(item, to: .add, at: at)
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
