import Foundation

package struct Review: Sendable {
    package var next: String?
    package var conclusion: String?
    package var reason: String?
    package var updated: String?
}

struct ReviewEvent: LogEvent {
    enum Kind: String, Codable { case review = "decision.review" }
    var type = Kind.review
    let at: Date
    let path: String
    let next, conclusion, reason: String?
}

extension Workspace {
    package func review(_ record: Record, conclusion: String? = nil, reason: String? = nil,
                        next: Date? = nil, at: Date = .now) throws {
        guard record["type"] == "decision", records != nil else { throw FacetError.denied }
        let event = ReviewEvent(at: at, path: record.path, next: next.map { localDay($0) }, conclusion: conclusion, reason: reason)
        try appendLog([event])
    }

    func reviews() throws -> [String: Review] {
        var states = [String: Review]()
        for event in try WorkspaceLog(self, for: .decisions).reviews {
            var state = states[event.path] ?? Review()
            state.next = event.next
            if let conclusion = event.conclusion {
                state.conclusion = conclusion
                state.reason = event.reason
                state.updated = timestamp(event.at)
            }
            states[event.path] = state
        }
        return states
    }
}

extension Record {
    func due(_ state: Review?, on day: String) -> Bool {
        guard self["type"] == "decision", let original = self["review_at"],
              original.prefix(10).wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil,
              String(original.prefix(10)) <= day else { return false }
        guard let state else { return true }
        return state.next.map { $0 <= day } ?? false
    }
}

public struct Decision: Encodable, Sendable {
    let path, title: String
    let conclusion, reason, options, created, reviewAt: String?
    let latestConclusion, latestReason, updatedAt: String?
}

extension Index {
    private var scopedRecords: Library? { libraries.first { $0.isRecords(in: workspace.root) } }
    public var canRecall: Bool { scopedRecords != nil }

    public func recall(_ query: String, limit: Int = QueryLimits.defaultLimit) throws -> [Decision] {
        guard let records = scopedRecords else { throw FacetError("当前范围未包含记录库（records），无法召回决策。") }
        let allowed = documents.values.filter {
            $0.library.id == records.id && $0.note.type == "decision" && !Record.isAttachment($0.relative)
        }
        let hits = try cache.ranked(query, limit: limit, allowed: allowed, mode: .decisions)
        let states = try workspace.reviews()
        return try hits.compactMap { hit in
            let doc = try document(hit.path)
            let record = try workspace.record(Workspace.recordsPrefix + doc.relative)
            guard record["type"] == "decision" else { return nil }
            let state = states[record.path]
            return Decision(path: hit.path, title: record.title, conclusion: record["conclusion"],
                            reason: record["reason"], options: record["options"], created: record["created"],
                            reviewAt: state == nil ? record["review_at"] : state?.next,
                            latestConclusion: state?.conclusion, latestReason: state?.reason, updatedAt: state?.updated)
        }
    }
}
