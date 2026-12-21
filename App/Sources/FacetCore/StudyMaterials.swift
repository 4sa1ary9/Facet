import Foundation

package struct MaterialRequest: Identifiable, Sendable {
    package let id: String
    package let finish: Bool
    package let initial: Set<String>
    let assignment: PlannedReading?
}

extension Learning {
    package func material(_ path: String, in index: Index, finish: Bool, pointID: String? = nil) throws -> MaterialRequest {
        guard paths.contains(path) else { throw FacetError("请先打开已索引的工作区笔记。") }
        let initial: Set<String>
        if finish, let pointID {
            guard points[pointID]?.path == path else { throw FacetError("知识点已变更，请重新选择。") }
            initial = [pointID]
        } else {
            let linked = finish ? Set(try index.links(path).outgoing.map(\.path)) : []
            initial = Set(points.values.filter { point in
                point.pins.contains(path) || (finish && point.line == nil && (point.path == path || linked.contains(point.path)))
            }.map(\.id))
        }
        let block = pointID.flatMap { points[$0]?.block }
        let item = block == nil ? assignments.first { plan.targets[$0.path] == path } : nil
        return MaterialRequest(id: path, finish: finish, initial: initial, assignment: item)
    }

    package func confirm(_ request: MaterialRequest, chosen: Set<String>, at: Date = .now) throws {
        guard paths.contains(request.id) else { throw FacetError.denied }
        if request.finish {
            try learn(chosen, finishing: request.assignment, at: at)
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

    func learn(_ ids: Set<String>, finishing item: PlannedReading? = nil, at: Date = .now) throws {
        guard day == localDay(at) else { throw FacetError("日期已过，请重新规划。") }
        guard ids.allSatisfy({ points[$0] != nil }) else { throw FacetError("知识点已变更，请重新选择。") }
        let events = ids.subtracting(history[day] ?? []).sorted().map { id in
            let cost = selected.first { $0.id == id }?.minutes ?? 5
            return PointEvent(type: .learn, at: at, id: id, minutes: item == nil ? cost : 0)
        }
        try record(events, finishing: item, at: at)
    }
}
