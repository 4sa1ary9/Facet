import Foundation

package struct StudyAdvice: Decodable, Sendable {
    package struct Group: Decodable, Sendable {
        package let ids, materials, keyPoints: [String]
        package let question, reason: String
    }
    package let items: [Group]

    func validate(_ learning: Learning) throws {
        let ids = items.flatMap(\.ids)
        let expected = Set(learning.advicePoints.map(\.id))
        guard !ids.isEmpty, ids.count == expected.count, Set(ids) == expected else {
            throw FacetError("学习建议遗漏、重复或增加了知识点，请重新规划。")
        }
        for item in items {
            let allowed = Set(item.ids.compactMap { learning.points[$0] }.flatMap { [$0.path] + $0.pins })
            guard !item.ids.isEmpty, (1...3).contains(item.keyPoints.count),
                  (item.keyPoints + [item.question, item.reason]).allSatisfy({
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 200
                  }), Set(item.materials).count == item.materials.count,
                  item.materials.allSatisfy({ allowed.contains($0) && learning.paths.contains($0) })
            else { throw FacetError("学习建议的重点、问题或资料路径不符合要求。") }
        }
    }
}

// 只保留出题时的题目和回包引用的资料。等待确认期间索引可以刷新。
package struct StudyProposal: Sendable {
    package let advice: StudyAdvice
    package let points: [String: StudyPoint]
    fileprivate let materialFiles: [String: URL]
    fileprivate let day: String

    fileprivate func checkFile(_ path: String, in index: Index) throws {
        guard let file = materialFiles[path], index.documents[path]?.url == file, file.isReadableRegularFile else {
            throw FacetError("资料已移动或删除，请重新规划。")
        }
    }

    package func checkMaterial(_ path: String, in index: Index) throws {
        try checkFile(path, in: index)
        var sources = try StudySources(index)
        try sources.check([], materials: [path])
    }
}

extension Learning {
    var advicePoints: [StudyPoint] {
        if !selected.isEmpty { return selected }
        return candidates.compactMap { item in
            guard item.recommended, var point = item.point else { return nil }
            point.minutes = item.minutes
            return point
        }
    }

    package func proposal(_ advice: StudyAdvice) throws -> StudyProposal {
        try advice.validate(self)
        var proposed = [String: StudyPoint]()
        var files = [String: URL]()
        for item in advice.items {
            for id in item.ids { proposed[id] = points[id] }
            for path in item.materials { files[path] = index.documents[path]?.url }
        }
        return StudyProposal(advice: advice, points: proposed, materialFiles: files, day: day)
    }

    package func confirm(_ proposal: StudyProposal, at: Date = .now) throws {
        guard proposal.day == day, day == localDay(at) else { throw FacetError("日期已过，请重新规划。") }
        let advice = proposal.advice
        try advice.validate(self)
        let materials = Array(proposal.materialFiles.keys)
        for path in materials { try proposal.checkFile(path, in: index) }
        _ = try checkedPoints(Set(proposal.points.keys), displayed: proposal.points, materials: materials)
        let events: [PointEvent] = advice.items.flatMap { group in
            group.ids.map { id in
                PointEvent(type: .plan, at: at, id: id,
                           advice: .init(question: group.question, keyPoints: group.keyPoints))
            }
        }
        try plan.appendLog(events)
    }

    package func studyPrompt() throws -> String {
        struct Candidate: Encodable {
            let id, title, area: String
            let minutes: Int
            let due: String?
            let materials: [String: String]
        }
        struct Input: Encodable {
            let day: String
            let budget, spent, planned: Int
            let topics: [String: Int]
            let candidates: [Candidate]
        }
        let points = advicePoints
        guard !points.isEmpty else { throw FacetError("暂无可出题的知识点。请先从笔记或候选区添加知识点。") }
        var sources = try StudySources(index)
        let candidates = try points.map { point in
            let materials = try sources.materials(for: point, visible: paths)
            return Candidate(id: point.id, title: point.title, area: plan.area(of: point.path).rawValue,
                             minutes: point.minutes, due: point.due, materials: materials)
        }
        let input = Input(day: day, budget: budget, spent: spent,
                          planned: points.reduce(0) { $0 + $1.minutes }, topics: topics, candidates: candidates)
        return """
        只整理以下候选，所有 ID 恰好各用一次，due 非空的是到期复习，同一 area 内可合并相关项。资料只能取组内 materials 的键。
        每组提炼 1–3 条重点，问题、理由、每条重点各不超过 200 字。仅返回 JSON
        {"items":[{"ids":["ID"],"question":"闭卷问题","keyPoints":["重点"],"materials":["路径"],"reason":"理由"}]}
        \(String(decoding: try JSONEncoder().encode(input), as: UTF8.self))
        """
    }
}
