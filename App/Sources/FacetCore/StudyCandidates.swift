import Foundation

package struct StudyCandidate: Identifiable, Sendable {
    package let path: String
    package var point: StudyPoint?
    package var article: PlannedReading?
    package var minutes: Int
    package let reason: String
    package var recommended = false
    package var id: String { point?.id ?? "reading/" + path }
}

extension Learning {
    private func readingMinutes(_ path: String) -> Int { large.contains(path) ? 12 : 8 }

    mutating func schedule(at: Date) {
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
            guard let task = point.task else { continue }
            point.minutes = task.minutes ?? 5
            reserved.insert(point.id)
            if task.type == .today && localDay(task.at) == day {
                selected.append(point)
            } else {
                backlog.append((task.at, .init(path: point.path, point: point, minutes: point.minutes, reason: "上次未完成")))
            }
        }
        selected.sort { $0.id < $1.id }
        let paths = selected.map(\.path) + reading.compactMap { plan.targets[$0.path] }
        usedLarge.formUnion(large.intersection(paths))
        var occupied = usedLarge
        var remaining = budget - spent - planned
        func reserve(_ path: String, _ minutes: Int) -> Bool {
            guard minutes <= remaining else { return false }
            if large.contains(path) {
                guard occupied.count < 5 || occupied.contains(path) else { return false }
                occupied.insert(path)
            }
            remaining -= minutes
            return true
        }

        let due = points.values.filter { !reserved.contains($0.id) && ($0.due.map { $0 <= day } ?? false) }.sorted {
            ($0.forgot ? 0 : 1, $0.due!, $0.id) < ($1.forgot ? 0 : 1, $1.due!, $1.id)
        }
        var waiting = backlog.sorted { ($0.at, $0.item.id) < ($1.at, $1.item.id) }.map(\.item)
        waiting += due.map {
            .init(path: $0.path, point: $0, minutes: 5, reason: $0.forgot ? "上次忘记" : "复习")
        }
        let compressed = waiting.reduce(0) { $0 + $1.minutes } > remaining
        for var item in waiting {
            if compressed { item.minutes = min(item.minutes, item.article == nil && item.point?.due != nil ? 2 : 5) }
            item.recommended = reserve(item.path, item.minutes)
            if !item.recommended { deferred += 1 }
            candidates.append(item)
        }

        func includeNext(for point: StudyPoint) {
            next.removeAll { item in
                guard item.path.hasPrefix(point.library + "/") || point.pins.contains(item.path) else { return false }
                var candidate = item
                candidate.recommended = reserve(item.path, item.minutes)
                candidates.append(candidate)
                return true
            }
        }
        for point in selected + waiting.compactMap(\.point) where !next.isEmpty { includeNext(for: point) }

        // 休息日不把同一批复习从「到期」推成积压，挤掉原来的新知识。
        let latest = history.keys.max() ?? day
        let overdue = due.filter { $0.due! < day && $0.due! <= latest }
        if deferred == 0 && overdue.count < 5 {
            let blocked = Set(plan.items.compactMap { plan.targets[$0.path] })
            let fresh = points.values.filter { $0.due == nil && !reserved.contains($0.id) && !blocked.contains($0.path) }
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
            while remaining >= 5 {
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
        let pinned = Set(active.flatMap(\.pins)).subtracting(active.map(\.path))
        if !pinned.isEmpty {
            let links = plan.targets.filter { pinned.contains($0.value) }.sorted { $0.key < $1.key }
            for (physical, path) in links where plan.latest[physical]?.excludesRecommendation(on: day) != true {
                let article = PlannedReading(at: at, path: physical, day: day, reason: "关联材料", action: .add)
                let cost = readingMinutes(path)
                candidates.append(.init(path: path, article: article, minutes: cost, reason: "关联材料",
                                        recommended: reserve(path, cost)))
            }
        }
        candidates = candidates.filter(\.recommended) + candidates.filter { !$0.recommended }
    }

    package func generate(_ ids: Set<String>, at: Date = .now) throws {
        let chosen = candidates.filter { ids.contains($0.id) }
        guard day == localDay(at), !chosen.isEmpty, ids.count == chosen.count else {
            throw FacetError("候选已变化，请重新选择。")
        }
        guard spent + planned + chosen.reduce(0, { $0 + $1.minutes }) <= budget else {
            throw FacetError("超出学习预算，请减少勾选或调高分钟数。")
        }
        guard usedLarge.union(large.intersection(chosen.map(\.path))).count <= max(5, usedLarge.count) else {
            throw FacetError("每天最多安排 5 份大文档。")
        }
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

    package func returnToCandidates(_ point: StudyPoint, at: Date = .now) throws {
        guard day == localDay(at), selected.contains(where: { $0.id == point.id && $0.assignment == nil }) else {
            throw FacetError("今日待办已变化，请刷新。")
        }
        try plan.workspace.appendLog([PointEvent(type: .backlog, at: at, id: point.id, minutes: point.minutes)])
    }
}
