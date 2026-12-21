import Foundation

package struct MaterialRequest: Identifiable, Sendable {
    package let id: String
    package let finish: Bool
    package let canRecordTime: Bool
    package let initial: Set<String>
    package let suggested: Set<String>
    package let separate: Set<String>
    package let pointID: String?
    let day: String
    let target: String
    let assignment: PlannedReading?
}

extension Learning {
    private func independentTasks(_ target: String, pointID: String?) -> Set<String> {
        Set(selected.filter {
            $0.due == nil && $0.id != pointID && ($0.path != target || $0.block != nil)
        }.map(\.id))
    }

    private func assignment(for target: String, pointID: String?) -> PlannedReading? {
        if let pointID, points[pointID]?.block != nil { return nil }
        return assignments.first { plan.targets[$0.path] == target }
    }

    private func canRecordTime(_ target: String, pointID: String?) -> Bool {
        guard let file = plan.files[target], pointID.flatMap({ points[$0]?.block }) == nil else { return false }
        return plan.session(on: day, file: file)?.action != .done && actualMinutes(on: day, path: target) == nil
    }

    package func material(_ path: String, in index: Index, finish: Bool, pointID: String? = nil) throws -> MaterialRequest {
        guard paths.contains(path) else { throw FacetError("请先打开已索引的工作区笔记。") }
        let target = plan.canonical(path)
        let item = assignment(for: target, pointID: pointID)
        if finish, item != nil, reviews.contains(where: { $0.assignment?.path == item?.path }) {
            throw FacetError("这篇阅读已和复习合并。请在今日待办中点箭头展开学习重点并自评，评分会同时记录读完。")
        }
        let initial: Set<String>
        if finish, let pointID {
            guard points[pointID]?.path == path else { throw FacetError("知识点已变更，请重新选择。") }
            initial = [pointID]
        } else {
            let linked = finish ? Set(try index.links(path).outgoing.map(\.path)) : []
            initial = Set(points.values.filter { point in
                if !finish { return point.pins.contains(path) }
                guard point.due == nil else { return false }
                return point.pins.contains(path) || (point.line == nil && (point.path == target || linked.contains(point.path)))
            }.map(\.id))
        }
        let suggested = finish ? initial : initial.union(directLinks(link(target)).compactMap(\.pointID))
        return MaterialRequest(id: path, finish: finish, canRecordTime: finish && canRecordTime(target, pointID: pointID),
                               initial: initial, suggested: suggested,
                               separate: finish ? independentTasks(target, pointID: pointID) : [], pointID: pointID,
                               day: day, target: target, assignment: item)
    }

    package func confirm(_ request: MaterialRequest, chosen: Set<String>, actualMinutes: Int? = nil, at: Date = .now) throws {
        guard paths.contains(request.id) else { throw FacetError.denied }
        if let actualMinutes {
            guard request.finish && canRecordTime(request.target, pointID: request.pointID) else {
                throw FacetError("当前条目无法再记录用时，请刷新后重试。")
            }
            guard (1...1440).contains(actualMinutes) else { throw FacetError("本次用时请填 1–1440 的整数分钟，或留空。") }
        }
        if request.finish {
            let current = assignment(for: request.target, pointID: request.pointID)
            guard request.day == day, plan.canonical(request.id) == request.target,
                  current?.at == request.assignment?.at else {
                throw FacetError("日期或阅读安排已更新，请重新确认。")
            }
            if let id = request.pointID, !chosen.contains(id) || points[id]?.due != nil {
                throw FacetError("请勾选当前未学的知识点，或取消并重新选择。")
            }
            guard chosen.isDisjoint(with: independentTasks(request.target, pointID: request.pointID)) else {
                throw FacetError("其他待办请在各自的任务中确认完成。")
            }
            try learn(chosen, request: request, actualMinutes: actualMinutes, at: at)
        } else {
            try updatePins(request.id, from: request.initial, to: chosen, at: at)
        }
    }

    package func updatePins(_ path: String, from initial: Set<String>, to chosen: Set<String>, at: Date = .now) throws {
        let changed = chosen.symmetricDifference(initial)
        guard paths.contains(path), changed.allSatisfy({ points[$0] != nil }) else { throw FacetError.denied }
        let events = changed.sorted().map { id in
            PointEvent(type: chosen.contains(id) ? .pin : .unpin, at: at, id: id, material: path)
        }
        try plan.workspace.appendLog(events)
    }

    func learn(_ ids: Set<String>, request: MaterialRequest? = nil, actualMinutes: Int? = nil, at: Date = .now) throws {
        guard day == localDay(at) else { throw FacetError("日期已过，请重新规划。") }
        guard ids.allSatisfy({ points[$0] != nil }) else { throw FacetError("知识点已变更，请重新选择。") }
        let item = request?.assignment
        let events = ids.filter { points[$0]?.due == nil }.sorted().map { id in
            let cost = selected.first { $0.id == id }?.minutes ?? 5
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
