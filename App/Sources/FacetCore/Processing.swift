import Foundation

extension FacetError {
    static let processingBusy = FacetError("其他任务正在更新处理进度，请稍后重试。")
}

enum DeliveryOutcome {
    case processed(String)
    case failed(String)
}

struct ProgressEntry: Codable {
    static let path = ".facet/processing.json"
    let delivery: Delivery
    let result, error: String?
    var finished = false

    init(delivery: Delivery, outcome: DeliveryOutcome? = nil) {
        self.delivery = delivery
        switch outcome {
        case .processed(let link): (result, error) = (link, nil)
        case .failed(let message): (result, error) = (nil, message)
        case nil: (result, error) = (nil, nil)
        }
    }

    var recovered: DeliveryOutcome {
        if let result { return .processed(result) }
        return .failed(error ?? "上次处理意外中断，可能已有部分生成内容，请核对后再重新投递。")
    }
}

package struct ProcessingResult: Encodable, Sendable {
    package enum Status: String, Encodable, Sendable { case pending, processed, failed, check }
    package let path: String
    package let status: Status
    var slot, processAt: String?
    package private(set) var result, error: String?
}

package struct Inbox: Sendable {
    package var pending = [Record]()
    package fileprivate(set) var failed = [Record]()
    package fileprivate(set) var decisions = [Record]()
    package fileprivate(set) var reviews = [String: Review]()
    package fileprivate(set) var reading = [ReadingItem]()
    package fileprivate(set) var check = [(path: String, result: String)]()
    package var hints = [String]()
    package init() {}
}

private struct DeliveryQueue {
    let records: [Record]
    let pending: [(record: Record, delivery: Delivery, scheduled: Date)]
    var hints = [String]()

    init(_ workspace: Workspace, agent: RecordAgent, executable: URL?) throws {
        records = try workspace.scan(hints: &hints)
        pending = records.compactMap { record in
            guard let key = record.delivery, let date = record.scheduled else { return nil }
            return (record, key, date)
        }.sorted { ($0.scheduled, $0.delivery.path) < ($1.scheduled, $1.delivery.path) }
        let unknown = Set(pending.map(\.delivery.slot).filter { workspace.method($0) == nil })
        for slot in unknown.sorted() {
            hints.append("队列“\(slot)”未配置处理方式，请在 .facet/workspace.json 的 slots 中添加映射。")
        }
        if executable == nil, !pending.isEmpty { hints.append(agent.missing) }
    }
}

extension Workspace {
    // 使用目录锁。processing.json 会被原子替换，不能锁它自己的文件描述符。
    func processingLock() throws -> FileHandle? {
        let url = try file(".facet")
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw FacetError("无法获取处理锁，请检查 .facet 文件夹的读写权限。") }
        let lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return nil }
            throw FacetError("无法锁定处理队列，请检查 .facet 文件夹权限后重试。")
        }
        return lock
    }

    fileprivate func method(_ slot: String) -> DeliveryMethod? { DeliveryMethod(rawValue: slots[slot] ?? slot) }

    fileprivate func entries() throws -> [ProgressEntry] {
        let url = try file(ProgressEntry.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ProgressEntry].self, from: Data(contentsOf: url))
    }

    fileprivate func save(_ entries: [ProgressEntry]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        try encoder.encode(entries).write(to: file(ProgressEntry.path), options: .atomic)
    }

    package func inbox(agent: RecordAgent) throws -> Inbox {
        try inbox(agent: agent, executable: agent.executable)
    }

    func inbox(agent: RecordAgent, executable: URL?) throws -> Inbox {
        let queue = try DeliveryQueue(self, agent: agent, executable: executable)
        var inbox = Inbox()
        inbox.hints = queue.hints
        guard records != nil else { return inbox }
        let items = queue.records
        inbox.pending = queue.pending.map(\.record)
        inbox.failed = items.filter { $0["processed_at"] != nil && $0["error"] != nil }.sorted { $0.path > $1.path }
        inbox.reviews = try reviews()
        let day = localDay(.now)
        inbox.decisions = items.filter { $0.due(inbox.reviews[$0.path], on: day) }.sorted { $0.path < $1.path }
        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0) })
        for entry in try entries() where !entry.finished {
            let record = byPath[entry.delivery.path]
            if let result = entry.result, record?.delivery != entry.delivery,
               record?["result"] != result || record?["process_at"] != entry.delivery.processAt || record?["slot"] != entry.delivery.slot {
                inbox.check.append((entry.delivery.path, result))
            }
        }
        inbox.reading = try readingItems(records: byPath)
        return inbox
    }

    package func resolve(_ path: String, result: String) throws {
        guard let lock = try processingLock() else { throw FacetError.processingBusy }
        defer { try? lock.close() }
        var all = try entries()
        for i in all.indices where all[i].delivery.path == path && all[i].result == result { all[i].finished = true }
        try save(all)
    }
}

extension RecordAgent {
    var missing: String { "未找到 \(name)，已跳过本轮处理。请检查是否已安装，或在设置中切换其他 Agent。" }
}

extension ProcessingRun {
    package func process(_ workspace: Workspace, agent: RecordAgent, model: String = "", executable: URL? = nil, list: Bool = false,
                         started: (String) -> Void = { _ in }, report: (ProcessingResult) throws -> Void) throws -> [String] {
        let executable = (executable ?? agent.executable).flatMap {
            FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil
        }
        var lock: FileHandle?
        if workspace.records != nil, !list, executable != nil {
            try FileManager.default.createDirectory(at: workspace.file(".facet"), withIntermediateDirectories: true)
            lock = try workspace.processingLock()
            guard lock != nil else { return ["已有其他任务正在处理记录，已跳过本轮。"] }
        }
        defer { try? lock?.close() }
        let queue = try DeliveryQueue(workspace, agent: agent, executable: executable)
        guard workspace.records != nil else { return queue.hints }
        var entries = try workspace.entries()
        for (_, key, scheduled) in queue.pending {
            guard !cancelled else { break }
            let path = key.path
            let pending = ProcessingResult(path: path, status: .pending, slot: key.slot, processAt: key.processAt)
            guard !list, let executable, scheduled <= Date() else {
                if list { try report(pending) }
                continue
            }
            let record: Record
            do { record = try workspace.record(path) }
            catch {
                try report(.init(path: path, status: .check, error: "无法读取记录“\(path)”，可能已被移动或修改，请检查原文件。"))
                continue
            }
            guard record.delivery == key else { continue }
            let index: Int
            let outcome: DeliveryOutcome
            if let old = entries.firstIndex(where: { $0.delivery == key }) {
                started(path)
                index = old
                outcome = entries[old].recovered
            } else {
                guard let method = workspace.method(key.slot) else { try report(pending); continue }
                started(path)
                index = entries.count
                entries.append(ProgressEntry(delivery: key))
                try workspace.save(entries)
                do {
                    outcome = .processed(try produce(method, record, workspace, agent, model, executable))
                } catch is CancellationError { break }
                catch {
                    outcome = .failed((error as? FacetError)?.errorDescription ?? "读写文件失败，请检查相关文件权限后重新投递。")
                }
            }
            let entry = ProgressEntry(delivery: key, outcome: outcome)
            entries[index] = entry
            try workspace.save(entries)
            do {
                let current = try workspace.record(path)
                guard current.delivery == key else { throw FacetError("记录“\(path)”的投递已变更，已保留生成的文件，请前往“需要核对”查看。") }
                let text = try current.processed(outcome)
                try text.write(to: workspace.file(path), atomically: true, encoding: .utf8)
            } catch {
                try report(.init(path: path, status: .check, result: entry.result,
                                 error: (error as? FacetError)?.errorDescription ?? "无法将处理结果回写到记录“\(path)”，请检查文件权限并前往“需要核对”查看已生成的文件。"))
                continue
            }
            entries[index].finished = true
            try workspace.save(entries)
            try report(.init(path: path, status: entry.result == nil ? .failed : .processed,
                             result: entry.result, error: entry.error))
        }
        return queue.hints
    }
}
