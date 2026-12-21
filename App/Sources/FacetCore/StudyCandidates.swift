import Foundation

package enum StudyArea: String, CaseIterable {
    case research = "课题"
    case personal = "个人积累"
}

package struct StudyCandidate: Identifiable, Sendable {
    package let path: String
    package var point: StudyPoint?
    package var article: PlannedReading?
    package var minutes: Int
    package let reason: String
    package var recommended = false
    package var suggestion: String? {
        article?.suggested == true ? article?.reason : point?.suggestion?.reason
    }
    private var rank: Int { article?.rank ?? point?.suggestion?.rank ?? .max }
    fileprivate static func priority(_ lhs: Self, _ rhs: Self) -> Bool {
        let a = lhs.article?.suggested == true ? lhs.article?.at : lhs.point?.suggestion?.at
        let b = rhs.article?.suggested == true ? rhs.article?.at : rhs.point?.suggestion?.at
        if a != b { return (a ?? .distantPast) > (b ?? .distantPast) }
        return lhs.rank < rhs.rank
    }
    package var id: String { point?.id ?? "reading/" + path }
}

extension Learning {
    // 时间预算可能只够一块。Agent 仍需看到另一块可以选的新知识。
    package static func recommendationPreview(_ index: Index, at: Date = .now, minutes: Int) throws -> Learning {
        var preview = try Learning(index, at: at, minutes: minutes)
        let plan = preview.plan
        let covered = Set(preview.candidates.map { plan.area(of: $0.path) })
        if covered.count < StudyArea.allCases.count {
            let pending = Set(plan.items.compactMap { plan.targets[$0.path] })
            let available = preview.points.values.filter {
                $0.due == nil && $0.task == nil && !$0.ignored && ($0.block != nil || !pending.contains($0.path)) && !covered.contains(plan.area(of: $0.path))
            }
            for area in StudyArea.allCases where !covered.contains(area) {
                let options = available.filter { plan.area(of: $0.path) == area }.sorted { $0.id < $1.id }
                for point in options.prefix(ReadingPlan.pickLimit) {
                    let cost = point.block == nil ? preview.readingMinutes(point.path) : 5
                    preview.candidates.append(.init(path: point.path, point: point, minutes: cost, reason: "新知识"))
                }
            }
        }
        return preview
    }

    func recommendationContext() throws -> String {
        struct Option: Encodable {
            let id, area, title, source: String
            let since: String?
            let minutes: Int
            let pins: [String]
        }
        let options = candidates.map { item in
            let point = item.point
            let date = item.article?.at ?? point?.task?.at
            return Option(id: item.id, area: plan.area(of: item.path).rawValue, title: point?.title ?? item.path,
                          source: item.reason, since: date.map(localDay) ?? point?.due,
                          minutes: item.minutes, pins: point?.pins.sorted() ?? [])
        }
        let recent = history.keys.sorted(by: >).prefix(7).map { date in
            date + " " + (history[date] ?? []).sorted().compactMap { points[$0]?.title }.joined(separator: "、")
        }
        return """
        最近七个实际学习日：\(recent)
        今天已安排的知识点：\(selected.map(\.title))。预算 \(budget) 分钟，已用 \(spent)，已安排 \(planned)。预算只作参考，不限制两块进入候选。
        待下次学同库时读：\(plan.items.filter { $0.action == .next }.map(\.path))
        本地初选（含到期复习、遗留与新知识，未覆盖的方向请自行查找）：\(String(decoding: try JSONEncoder().encode(options), as: UTF8.self))
        """
    }

    private func readingMinutes(_ path: String) -> Int { large.contains(path) ? 12 : 8 }

    private struct StudyBudget {
        var remaining: Int
        var occupied: Set<String>
        let large: Set<String>

        mutating func reserve(_ minutes: Int, for paths: [String]) -> String? {
            guard minutes <= remaining else { return "超出学习预算，今天还剩 \(max(0, remaining)) 分钟。" }
            let next = occupied.union(paths.filter(large.contains))
            guard next.count <= max(5, occupied.count) else { return "每天最多安排 5 份大文档。" }
            remaining -= minutes
            occupied = next
            return nil
        }
    }

    private var available: StudyBudget {
        StudyBudget(remaining: budget - spent - planned, occupied: usedLarge, large: large)
    }

    mutating func schedule(at: Date, preview: Bool) {
        let pages = Dictionary(uniqueKeysWithValues: points.values.filter {
            $0.block == nil && ($0.due ?? day) <= day
        }.map { ($0.path, $0) })
        let articles = plan.due(on: day).compactMap { item in
            plan.targets[item.path].map { (item: item, path: $0) }
        }
        var reserved = Set<String>()
        var backlog = [(at: Date, item: StudyCandidate)]()
        var next = [StudyCandidate]()
        for (var item, path) in articles {
            let cost = item.minutes ?? readingMinutes(path)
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
                case .today: "上次未读"
                case .next: "下次读"
                case .revisit, .matched: "回访"
                default: "选文"
                }
                let candidate = StudyCandidate(path: path, point: page, article: item, minutes: cost, reason: reason)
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
                let reason = task.type == .candidate ? "新知识" : "上次未完成"
                backlog.append((task.at, .init(path: point.path, point: point, minutes: point.minutes, reason: reason)))
            }
        }
        selected.sort { $0.id < $1.id }
        let paths = selected.map(\.path) + reading.compactMap { plan.targets[$0.path] }
        usedLarge.formUnion(large.intersection(paths))
        var capacity = available
        func reserve(_ path: String, _ minutes: Int) -> Bool {
            capacity.reserve(minutes, for: [path]) == nil
        }

        let due = points.values.filter { !reserved.contains($0.id) && ($0.due.map { $0 <= day } ?? false) }.sorted {
            ($0.forgot ? 0 : 1, $0.due!, $0.id) < ($1.forgot ? 0 : 1, $1.due!, $1.id)
        }
        var waiting = backlog.sorted { ($0.at, $0.item.id) < ($1.at, $1.item.id) }.map(\.item)
        waiting += due.map {
            .init(path: $0.path, point: $0, minutes: 5, reason: $0.forgot ? "上次忘记" : "复习")
        }
        if !preview { waiting.sort(by: StudyCandidate.priority) }
        // 优先给预算内的 Agent 建议标星，没有可用建议时标记本地候选。
        var hasSuggestion = false
        let compressed = waiting.reduce(0) { $0 + $1.minutes } > capacity.remaining
        for var item in waiting {
            if compressed { item.minutes = min(item.minutes, item.article == nil && item.point?.due != nil ? 2 : 5) }
            let eligible = preview || item.suggestion != nil || !hasSuggestion
            item.recommended = eligible && item.point?.ignored != true &&
                item.article?.ignored(on: day) != true && reserve(item.path, item.minutes)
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
                guard item.path.hasPrefix(point.library + "/") || point.pins.contains(where: { plan.canonical($0) == item.path }) else { return false }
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
            let blocked = Set(plan.items.compactMap { plan.targets[$0.path] })
            let fresh = points.values.filter { $0.due == nil && !$0.ignored && !reserved.contains($0.id) && ($0.block != nil || !blocked.contains($0.path)) }
            var groups = Dictionary(grouping: fresh.sorted { $0.id > $1.id }, by: \.topic)
            // 按最近实际学习的七天轮换，空过的日子不改变新知识的顺序。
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
            while capacity.remaining >= 5 {
                func rank(_ p: StudyPoint) -> (Int, Int, Int, String) {
                    (heavy.contains(p.library) ? 1 : 0, libraries[p.library, default: 0], counts[p.topic, default: 0], p.id)
                }
                guard let point = groups.values.compactMap(\.last).min(by: { rank($0) < rank($1) }) else { break }
                groups[point.topic]?.removeLast()
                let cost = min(budget, point.block != nil ? 5 : readingMinutes(point.path))
                guard reserve(point.path, cost) else { continue }
                libraries[point.library, default: 0] += 1
                counts[point.topic, default: 0] += 1
                candidates.append(.init(path: point.path, point: point, minutes: cost, reason: "新知识", recommended: true))
                if !next.isEmpty { includeNext(for: point) }
            }
        }

        let active = selected + candidates.compactMap(\.point)
        let pinned = Set(active.flatMap(\.pins).map(plan.canonical)).subtracting(active.map { plan.canonical($0.path) })
        if !pinned.isEmpty {
            let links = plan.targets.filter { pinned.contains($0.value) }.sorted { $0.key < $1.key }
            for (physical, path) in links where plan.latest[physical]?.excludesRecommendation(on: day) != true {
                let article = PlannedReading(at: at, path: physical, day: day, reason: "关联材料", action: .add)
                let cost = readingMinutes(path)
                candidates.append(.init(path: path, article: article, minutes: cost, reason: "关联材料",
                                        recommended: preview && reserve(path, cost)))
            }
        }
        candidates = candidates.filter(\.recommended) + candidates.filter { !$0.recommended }
    }

    package func generate(_ ids: Set<String>, at: Date = .now) throws {
        let chosen = candidates.filter { ids.contains($0.id) }
        guard day == localDay(at), !chosen.isEmpty, ids.count == chosen.count else {
            throw FacetError("候选已变化，请重新选择。")
        }
        try schedule(chosen, at: at)
    }

    package func addToToday(_ id: String, at: Date = .now) throws {
        if candidates.contains(where: { $0.id == id }) { return try generate([id], at: at) }
        guard day == localDay(at), let point = points[id], point.due == nil, point.task == nil,
              !plan.items.contains(where: { plan.targets[$0.path] == point.path && point.block == nil }) else {
            throw FacetError("该知识点已有安排，请在控制台查看。")
        }
        let cost = point.block == nil ? readingMinutes(point.path) : 5
        try schedule([.init(path: point.path, point: point, minutes: cost, reason: "手动选择")], at: at)
    }

    package func limit(for chosen: [StudyCandidate]) -> String? {
        var capacity = available
        return capacity.reserve(chosen.reduce(0) { $0 + $1.minutes }, for: chosen.map(\.path))
    }

    private func schedule(_ chosen: [StudyCandidate], at: Date) throws {
        if let message = limit(for: chosen) { throw FacetError(message) }
        var articles = [PlannedReading]()
        var events = [PointEvent]()
        for item in chosen {
            if let article = item.article {
                articles.append(.init(at: at, path: article.path, day: day, reason: article.reason,
                                      action: .today, wish: article.wish, minutes: item.minutes))
            } else {
                events.append(.init(type: .today, at: at, id: item.id, minutes: item.minutes))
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
            try plan.workspace.appendLog([PointEvent(type: .ignore, at: at, id: point.id)])
        }
    }

    package func returnToCandidates(_ id: String, at: Date = .now) throws {
        guard day == localDay(at), let point = selected.first(where: { $0.id == id && $0.assignment == nil }) else {
            throw FacetError("今日待办已变化，请刷新。")
        }
        try plan.workspace.appendLog([PointEvent(type: .backlog, at: at, id: point.id, minutes: point.minutes)])
    }
}
