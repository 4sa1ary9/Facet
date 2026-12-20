import Foundation

package struct StudyAdvice: Decodable, Sendable {
    package struct Group: Decodable, Sendable {
        package let ids, materials, keyPoints: [String]
        package let question, reason: String
    }
    package let items: [Group]

    package func validate(_ learning: Learning) throws {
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

extension Learning {
    var advicePoints: [StudyPoint] {
        if !selected.isEmpty { return selected }
        return candidates.compactMap { item in
            guard item.recommended, var point = item.point else { return nil }
            point.minutes = item.minutes
            return point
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
        try plan.workspace.appendLog(events)
    }
}

extension Index {
    package func studyPrompt(_ learning: Learning) throws -> String {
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
        let points = learning.advicePoints
        guard !points.isEmpty else { throw FacetError("请先在候选区让 Agent 推荐，或勾选知识点生成今日待办。") }
        let candidates = try points.map { point in
            var materials = [point.path: try coreText(point)]
            for path in point.pins.sorted() where learning.paths.contains(path) && path != point.path {
                materials[path] = String(try read(path).markdown.prefix(250))
            }
            return Candidate(id: point.id, title: point.title, area: learning.plan.area(of: point.path).rawValue,
                             minutes: point.minutes, due: point.due, materials: materials)
        }
        let input = Input(day: learning.day, budget: learning.budget, spent: learning.spent,
                          planned: points.reduce(0) { $0 + $1.minutes }, topics: learning.topics, candidates: candidates)
        return """
        只整理以下候选，所有 ID 恰好各用一次，due 非空的是到期复习，同一 area 内可合并相关项。资料只能取组内 materials 的键。
        每组提炼 1–3 条重点，问题、理由、每条重点各不超过 200 字。仅返回 JSON
        {"items":[{"ids":["ID"],"question":"闭卷问题","keyPoints":["重点"],"materials":["路径"],"reason":"理由"}]}
        \(String(decoding: try JSONEncoder().encode(input), as: UTF8.self))
        """
    }

    package func citations(_ text: String, from path: String?) -> [ResolvedLink] {
        Markdown.links(in: text, line: 0).compactMap {
            let result = graph.resolve($0, from: path)
            guard let path = result.path, documents[path] != nil else { return nil }
            return result
        }
    }
}

package struct ReminderAdvice: Decodable, Sendable {
    private static let limit = 10
    package static let instruction = "仅返回 JSON {\"reminders\":[\"新增待办标题\"]}，最多 \(limit) 条，今天到期。"
    package let reminders: [String]

    package func validate() throws {
        guard reminders.count <= Self.limit, Set(reminders).count == reminders.count, reminders.allSatisfy({
            !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.contains(where: \.isNewline) && $0.count <= 160
        }) else { throw FacetError("待办建议重复、过长或包含空标题。") }
    }
}
