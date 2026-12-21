import Foundation

package struct StudyLink: Identifiable, Sendable {
    package let path, title: String
    package let pointID: String?
    package let status: String?
    // 整页在阅读和知识点之间切换时保持同一身份，题块各自独立。
    let key: String
    package var id: String { pointID ?? StudyCandidate.readingID(path) }
}

extension Learning {
    package func link(_ path: String, point: StudyPoint? = nil, status: String? = nil) -> StudyLink {
        let doc = index.documents[path]
        var title = point?.title ?? doc?.note.title ?? path
        if point == nil, let doc, doc.library.isPaper(doc.relative) {
            title = Paper.abbreviation(title, aliases: doc.note.aliases)
        }
        return StudyLink(path: path, title: title, pointID: point?.id, status: status,
                         key: point.flatMap { $0.block == nil ? nil : $0.id } ?? path)
    }

    var assignedTasks: [StudyLink] {
        selected.map { link($0.path, point: $0, status: "今日待办") }
            + reading.compactMap { plan.targets[$0.path].map { link($0, status: "今日待办") } }
    }

    private var activeTasks: [StudyLink] {
        assignedTasks + candidates.map { link($0.path, point: $0.point, status: "已在候选区") }
    }

    package func activeTask(for path: String) -> StudyLink? {
        activeTasks.first { $0.key == plan.canonical(path) }
    }

    private func pastOrDeferredTask(_ key: String) -> StudyLink? {
        if let file = plan.files[key], let entry = plan.latest[file] {
            if entry.action == .done { return link(key, status: "已读完") }
            if entry.pending { return link(key, status: "后续阅读") }
        }
        var point = points[key]
        if let doc = index.documents[key], let page = doc.cards.first(where: { $0.block == nil }) {
            point = points[doc.cardID(page)]
        }
        guard let point, point.due != nil else { return nil }
        return link(point.path, point: point, status: "已学过")
    }

    // 只检查来源本身及同一论文的附页。题库只取当前题块里的链接。
    func directLinks(_ source: StudyLink) -> [StudyLink] {
        let point = source.pointID.flatMap { points[$0] }
        let paths = point?.block == nil ? plan.sources(of: source.path) : [source.path]
        var seen = Set([source.key])
        var result = [StudyLink]()
        for path in paths {
            guard let doc = index.documents[path] else { continue }
            var lines: Range<Int>?
            if let block = point?.block {
                guard let card = doc.cards.first(where: { $0.block?.id == block }), let b = card.block else { continue }
                lines = (card.answer?.line ?? b.line)..<(card.answer?.end ?? b.end)
            }
            for edge in doc.note.links where lines?.contains(edge.line) != false {
                let resolved = index.graph.resolve(edge, from: path)
                guard resolved.status == .ok, let dest = resolved.path, let target = index.documents[dest] else { continue }
                let cards = target.cards
                let block = cards.first { card in card.block.map { "^" + $0.id == resolved.anchor } == true }
                let item: StudyLink
                if let card = block ?? cards.first(where: { $0.block == nil }) {
                    guard let other = points[target.cardID(card)] else { continue }
                    item = link(dest, point: other)
                } else {
                    let canonical = plan.canonical(dest)
                    guard cards.isEmpty, plan.files[canonical] != nil, canonical != plan.canonical(path),
                          let note = index.documents[canonical], note.library.isPaper(note.relative) else { continue }
                    item = link(canonical)
                }
                if seen.insert(item.key).inserted { result.append(item) }
            }
        }
        return result
    }

    // 两端都入选也不代表要一起读。仅重放已确认的配对，双链只用于给出选择。
    mutating func connectTasks(_ log: [PointEvent]) {
        let tasks = activeTasks
        let active = Dictionary(tasks.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for event in log where event.type == .relate || event.type == .separate {
            guard let key = event.material else { continue }
            for (from, to) in [(event.id, key), (key, event.id)] {
                guard let source = active[from], let target = active[to] ?? pastOrDeferredTask(to) else { continue }
                relatedTasks[source.id]?.removeAll { $0.id == target.id }
                if event.type == .relate { relatedTasks[source.id, default: []].append(target) }
            }
        }
        for source in tasks {
            let peers = Set((relatedTasks[source.id] ?? []).map(\.key))
            linkChoices[source.id] = directLinks(source).compactMap { task in
                guard !peers.contains(task.key) else { return nil }
                return active[task.key] ?? (canOffer(task) ? task : nil)
            }
        }
    }

    func suggestedLinks(_ source: StudyLink) -> [(id: String, task: StudyLink)] {
        let available = directLinks(source).compactMap { task -> (String, StudyLink)? in
            if candidates.contains(where: { $0.id == task.id }) { return (task.id, task) }
            guard canOffer(task), let id = task.pointID ?? plan.files[task.path] else { return nil }
            return (id, task)
        }
        return Array(available.prefix(12))
    }

    private func canOffer(_ item: StudyLink) -> Bool {
        guard let file = plan.files[item.path] else { return false }
        if let id = item.pointID {
            guard let point = points[id], !point.ignored, point.task == nil, point.suggestion == nil,
                  point.due == nil else { return false }
            if point.block != nil { return true }
        }
        return plan.latest[file]?.excludesRecommendation(on: day) != true
    }

    package func choices(for id: String) -> [StudyLink] { linkChoices[id] ?? [] }

    package func separate(_ peer: StudyLink, from source: StudyLink, at: Date = .now) throws {
        guard relatedTasks[source.id]?.contains(where: { $0.id == peer.id }) == true else {
            throw FacetError("关联内容已变化，请重新选择。")
        }
        try plan.workspace.appendLog([PointEvent(type: .separate, at: at, id: peer.key, material: source.key)])
    }

    package func offerRelated(_ ids: Set<String>, to source: String, at: Date = .now) throws {
        let chosen = choices(for: source).filter { ids.contains($0.id) }
        guard day == localDay(at), !chosen.isEmpty, chosen.count == ids.count,
              let task = activeTasks.first(where: { $0.id == source }) else {
            throw FacetError("关联内容已变化，请重新选择。")
        }
        var articles = [PlannedReading]()
        var events = [PointEvent]()
        for item in chosen {
            events.append(.init(type: .relate, at: at, id: item.key, material: task.key))
            if item.status != nil { continue }
            if let point = item.pointID.flatMap({ points[$0] }) {
                let minutes = point.block == nil ? readingMinutes(item.path) : 5
                events.append(.init(type: .backlog, at: at, id: point.id, minutes: minutes))
            } else if let file = plan.files[item.path] {
                articles.append(.init(at: at, path: file, day: day, reason: "手动选读", action: .add))
            }
        }
        var plan = plan
        try plan.save(articles, points: events)
    }
}
