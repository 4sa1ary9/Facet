import Foundation

package struct Review: Sendable {
    package var next: String?
    package var conclusion: String?
    package var reason: String?
    package var updated: String?
}

private struct Kind: Decodable { let type: String }

private struct ReviewEvent: Codable {
    let type: String
    let at: Date
    let path: String
    let next, conclusion, reason: String?
}

extension Workspace {
    package func review(_ record: Record, conclusion: String? = nil, reason: String? = nil,
                        next: Date? = nil, at: Date = .now) throws {
        guard record["type"] == "decision", records != nil else { throw FacetError.denied }
        let event = ReviewEvent(type: "decision.review", at: at, path: record.path,
                                next: next.map(localDay), conclusion: conclusion, reason: reason)
        try appendLog([event], at: at)
    }

    private static let deviceID: String = {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "logDeviceID"), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "logDeviceID")
        return id
    }()

    var logDevice: String { Self.deviceID }

    func appendLog(_ events: [any Encodable], at: Date) throws {
        let device = logDevice
        let url = try file(".facet/log/\(localDay(at).prefix(7))/\(device).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        var data = Data()
        for event in events {
            data.append(try encoder.encode(event))
            data.append(10)
        }
        let fd = open(url.path, O_APPEND | O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw FacetError("无法保存学习日志，请检查 .facet/log 文件夹的写入权限。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    func logEvents<Event: Decodable>(_ type: String) throws -> [Event] {
        let log = try file(".facet/log")
        let fm = FileManager.default
        guard fm.fileExists(atPath: log.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var events = [Event]()

        for month in try fm.contentsOfDirectory(atPath: log.path).sorted() where month.wholeMatch(of: /\d{4}-\d{2}/) != nil {
            let folder = try file(".facet/log/" + month)
            for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".jsonl") {
                let url = try file(".facet/log/\(month)/\(name)")
                for line in try Data(contentsOf: url).split(separator: 10) {
                    let kind = try decoder.decode(Kind.self, from: line).type
                    if kind == type || (type.hasSuffix(".") && kind.hasPrefix(type)) {
                        events.append(try decoder.decode(Event.self, from: line))
                    }
                }
            }
        }
        return events
    }

    func reviews() throws -> [String: Review] {
        let events: [ReviewEvent] = try logEvents("decision.review")
        var states = [String: Review]()
        for event in events.sorted(by: { $0.at < $1.at }) {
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
    public var canRecall: Bool {
        guard let records = workspace.records else { return false }
        return rules[records.id] != nil
    }

    public func recall(_ query: String, limit: Int = 10) throws -> [Decision] {
        guard canRecall, let records = workspace.records else { throw FacetError("当前范围未包含记录库（records），无法召回决策。") }
        let allowed = documents.values.filter { $0.library.id == records.id && $0.note.type == "decision" }
        let hits = try ranked(query, limit: limit, allowed: allowed, single: false, unique: true)
        let states = try workspace.reviews()
        return try hits.compactMap { hit in
            let doc = try document(hit.path)
            let record = try workspace.record("records/" + doc.relative)
            guard record["type"] == "decision" else { return nil }
            let state = states[record.path]
            return Decision(path: hit.path, title: record.title, conclusion: record["conclusion"],
                            reason: record["reason"], options: record["options"], created: record["created"],
                            reviewAt: state == nil ? record["review_at"] : state?.next,
                            latestConclusion: state?.conclusion, latestReason: state?.reason, updatedAt: state?.updated)
        }
    }
}
