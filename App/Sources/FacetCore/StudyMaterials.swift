import Foundation

package struct MaterialRequest: Identifiable, Sendable {
    package let id: String
    let file: String
    package let finish: Bool
    package let canRecordTime: Bool
    let initial: Set<String>
    let suggested: Set<String>
    let separate: Set<String>
    package let pointID: String?
    let day: String
    let target: String
    let task: StudyTask?
    package let preselected: Set<String>
    // 保持用户看到的题目不变。确认时按所选 ID 对照最新索引和磁盘。
    fileprivate let points: [String: StudyPoint]

    package func choices(matching search: String, chosen: Set<String>) -> [StudyPoint] {
        points.values.filter { point in
            if finish && (point.due != nil || separate.contains(point.id)) { return false }
            if !finish && point.path == id && point.block == nil && !initial.contains(point.id) { return false }
            if search.isEmpty { return suggested.contains(point.id) || chosen.contains(point.id) }
            return (point.title + point.path).localizedCaseInsensitiveContains(search)
        }.sorted { (initial.contains($0.id) ? 0 : 1, $0.id) < (initial.contains($1.id) ? 0 : 1, $1.id) }
    }
}

extension Learning {
    package enum DocumentStatus: Equatable {
        case unplanned, assigned(pointID: String?), review(String), read, completed
    }

    // 切换本页任务后，菜单中仍可选回从另一文件进入的原题。
    package func scheduledTasks(for path: String, taskID: String? = nil) -> [StudyTask] {
        let source = plan.primaryPath(path)
        let target = plan.canonical(path)
        return today.filter { task in
            task.id == taskID || task.path == (task.point?.block == nil ? target : source)
        }
    }

    package func scheduledTask(for path: String, selectedID: String? = nil, taskID: String? = nil, line: Int? = nil) -> StudyTask? {
        let tasks = scheduledTasks(for: path, taskID: taskID)
        if let selectedID, let task = tasks.first(where: { $0.id == selectedID }) { return task }
        if let taskID, let task = tasks.first(where: { $0.id == taskID }) { return task }
        if let line, let task = tasks.first(where: { $0.point?.questionLines?.contains(line) == true }) { return task }
        return tasks.first
    }

    // 整篇确认只关联整页任务，不能误用阅读位置匹配到的题目。
    private func assignment(for path: String, pointID: String? = nil) -> StudyTask? {
        if let pointID { return selected.first { $0.id == pointID }.map(StudyTask.init(point:)) }
        let target = plan.canonical(path)
        return today.first { $0.point?.block == nil && $0.path == target }
    }

    package func documentStatus(_ path: String) -> DocumentStatus? {
        let target = plan.canonical(path)
        guard let file = plan.files[target] else { return nil }
        // 同页的题块各自完成，不能用整篇读完代替。
        if let task = assignment(for: target) {
            return task.needsGrade ? .review(task.id) : .assigned(pointID: task.point?.id)
        }
        if history[day]?.contains(where: { points[$0]?.block == nil && points[$0]?.path == target }) == true {
            return .completed
        }
        if let session = plan.session(on: day, file: file), session.action == .done {
            return session.confirmed ? .completed : .read
        }
        return .unplanned
    }

    package func complete(_ task: StudyTask, grade: Grade? = nil, at: Date = .now) throws {
        if let grade {
            guard let point = task.point, containsReview(point) else { throw FacetError("复习任务已变化。") }
            try rate(point.id, grade: grade, at: at)
        } else {
            guard let latest = today.first(where: { $0.matchesAssignment(task) }),
                  latest.point?.matchesSource(task.point) ?? (task.point == nil), !latest.needsGrade else {
                throw FacetError("待办已变化，请重新确认。")
            }
            let request = try material(latest.path, finish: true, pointID: latest.point?.id)
            try confirm(request, chosen: request.preselected, at: at)
        }
    }

    package func finishDocument(_ path: String, status: DocumentStatus, grade: Grade? = nil, at: Date = .now) throws {
        guard day == localDay(at), documentStatus(path) == status else { throw FacetError("学习安排已更新，请重新确认。") }
        switch status {
        case .review(let id):
            guard let grade else { throw FacetError("请先为本次复习评分。") }
            try rate(id, grade: grade, at: at)
        case .assigned(let pointID):
            let request = try material(plan.canonical(path), finish: true, pointID: pointID)
            try confirm(request, chosen: pointID.map { [$0] } ?? [], at: at)
        case .unplanned:
            var sources = try StudySources(index)
            try sources.check([], material: plan.canonical(path))
            var plan = plan
            try plan.finish(path, at: at, points: [])
        case .completed, .read: break
        }
    }

    package func nextDocument(after path: String) -> StudyLink? {
        let target = plan.canonical(path)
        let tasks = today.filter { $0.point?.block == nil && plan.canonical($0.path) != target }
        for stage in [StudyTask.Stage.fresh, .review, .ongoing] {
            if let next = tasks.first(where: { $0.stage(in: plan) == stage }) {
                return link(next.path, point: next.point, status: "今日待办")
            }
        }
        guard documentStatus(target) == .read else { return nil }
        let folder = (target as NSString).deletingLastPathComponent + "/"
        let sibling = paths.lazy.filter {
            $0.hasPrefix(folder) && !$0.dropFirst(folder.count).contains("/") && plan.canonical($0) == $0
                && $0.localizedStandardCompare(target) == .orderedDescending && documentStatus($0) == .unplanned
        }.min { $0.localizedStandardCompare($1) == .orderedAscending }
        return sibling.map { link($0, status: "同目录") }
    }

    private func independentTasks(_ target: String, pointID: String?) -> Set<String> {
        Set(selected.filter {
            $0.due == nil && $0.id != pointID && ($0.path != target || $0.block != nil)
        }.map(\.id))
    }

    private func canRecordTime(_ target: String, pointID: String?) -> Bool {
        guard let file = plan.files[target], pointID.flatMap({ points[$0]?.block }) == nil else { return false }
        return plan.session(on: day, file: file)?.action != .done && actualMinutes(on: day, path: target) == nil
    }

    package func material(_ path: String, finish: Bool, pointID: String? = nil) throws -> MaterialRequest {
        let path = plan.primaryPath(path)
        guard let file = plan.files[path] else { throw FacetError("请先打开已索引的工作区笔记。") }
        let target = plan.canonical(path)
        let task = finish ? assignment(for: target, pointID: pointID) : nil
        if let task, task.article != nil, task.needsGrade {
            throw FacetError("这篇阅读已和复习合并。请点右下角的完成按钮并自评，评分会同时记录读完。")
        }
        let initial: Set<String>
        if finish, let pointID {
            guard points[pointID]?.path == path else { throw FacetError("知识点已变更，请重新选择。") }
            initial = [pointID]
        } else {
            let linked = finish ? Set(try index.links(path).outgoing.map { plan.primaryPath($0.path) }) : []
            initial = Set(points.values.filter { point in
                if !finish { return point.pins.contains(path) }
                guard point.due == nil else { return false }
                return point.pins.contains(path) || (point.line == nil && (point.path == target || linked.contains(point.path)))
            }.map(\.id))
        }
        // 整篇阅读只默认勾选当前概念页。题块即使引用了本页，也必须单独选择。
        let preselected = finish && pointID == nil
            ? initial.filter { points[$0]?.path == target && points[$0]?.block == nil }
            : initial
        var suggested = finish ? initial : initial.union(directLinks(link(target)).compactMap(\.pointID))
        if finish {
            suggested.formUnion(points.values.lazy.filter {
                $0.due == nil && ($0.path == target || $0.pins.contains(path))
            }.map(\.id))
        }
        return MaterialRequest(id: path, file: file, finish: finish, canRecordTime: finish && canRecordTime(target, pointID: pointID),
                               initial: initial, suggested: suggested,
                               separate: finish ? independentTasks(target, pointID: pointID) : [], pointID: pointID,
                               day: day, target: target, task: task, preselected: preselected, points: points)
    }

    package func confirm(_ request: MaterialRequest, chosen: Set<String>, actualMinutes: Int? = nil, at: Date = .now) throws {
        // 资料已删除时仍可解除旧关联，不能新增关联或确认读完。
        if request.finish || !chosen.isSubset(of: request.initial) {
            guard plan.targets[request.file] == request.id, plan.valid(request.file) else {
                throw FacetError("资料已移动或删除，请重新选择。")
            }
        }
        if let actualMinutes {
            guard request.finish && canRecordTime(request.target, pointID: request.pointID) else {
                throw FacetError("当前条目无法再记录用时，请刷新后重试。")
            }
            guard ReadingPlan.reportedMinutes.contains(actualMinutes) else {
                throw FacetError("本次用时请填 1–\(ReadingPlan.reportedMinutes.upperBound) 的整数分钟，或留空。")
            }
        }
        if request.finish {
            let current = assignment(for: request.target, pointID: request.pointID)
            // 未安排的题块可以在确认期间加入待办。已撤回或重新安排的任务需要重新确认。
            let unchanged: Bool
            if let previous = request.task { unchanged = current?.matchesAssignment(previous) == true }
            else { unchanged = current?.article == nil }
            guard request.day == day, plan.canonical(request.id) == request.target, unchanged else {
                throw FacetError("日期或阅读安排已更新，请重新确认。")
            }
            if let id = request.pointID, !chosen.contains(id) || points[id]?.path != request.id || points[id]?.due != nil {
                throw FacetError("请勾选当前未学的知识点，或取消并重新选择。")
            }
            guard chosen.isDisjoint(with: independentTasks(request.target, pointID: request.pointID)) else {
                throw FacetError("其他待办请在各自的任务中确认完成。")
            }
            try learn(chosen, request: request, actualMinutes: actualMinutes, at: at)
        } else {
            try updatePins(request.id, from: request.initial, to: chosen, displayed: request.points, at: at)
        }
    }

    package func unpin(_ path: String, from point: StudyPoint, at: Date = .now) throws {
        try updatePins(path, from: [point.id], to: [], displayed: [point.id: point], at: at)
    }

    private func updatePins(_ path: String, from initial: Set<String>, to chosen: Set<String>,
                            displayed: [String: StudyPoint], at: Date) throws {
        let changed = try checkedPoints(chosen.symmetricDifference(initial), displayed: displayed,
                                        material: chosen.isSubset(of: initial) ? nil : path)
        guard changed.allSatisfy({ $0.pins.contains(path) == initial.contains($0.id) }) else {
            throw FacetError("参考资料关联已变化，请重新选择。")
        }
        let events = changed.map { point in
            PointEvent(type: chosen.contains(point.id) ? .pin : .unpin, at: at, id: point.id, material: path)
        }
        try plan.appendLog(events)
    }

    private func checkedPoints(_ ids: Set<String>, displayed: [String: StudyPoint], material: String?) throws -> [StudyPoint] {
        let selected = try ids.sorted().map { id in
            guard let point = points[id], point.matchesSource(displayed[id]) else {
                throw FacetError("知识点已变化，请重新选择。")
            }
            return point
        }
        if !selected.isEmpty || material != nil {
            var sources = try StudySources(index)
            try sources.check(selected, material: material)
        }
        return selected
    }

    func learn(_ ids: Set<String>, request: MaterialRequest? = nil, actualMinutes: Int? = nil, at: Date = .now) throws {
        guard day == localDay(at) else { throw FacetError("日期已过，请重新规划。") }
        let selectedPoints = try checkedPoints(ids, displayed: request?.points ?? points, material: request?.id)
        let fresh = selectedPoints.filter { $0.due == nil }
        let item = request?.task?.article
        let events = fresh.map { point in
            let id = point.id
            let cost = selected.first { $0.id == id }?.minutes ?? Self.defaultPointMinutes
            // 一次确认只记一份用时，顺带勾选的知识点不重复扣时。
            return PointEvent(type: .learn, at: at, id: id, minutes: item == nil && actualMinutes == nil ? cost : 0,
                              actualMinutes: item == nil && id == request?.pointID ? actualMinutes : nil)
        }
        if let request, request.pointID == nil, item == nil {
            var plan = plan
            try plan.finish(request.target, at: at, points: events, actualMinutes: actualMinutes)
        } else {
            try record(events, finishing: item, at: at, actualMinutes: actualMinutes)
        }
    }
}
