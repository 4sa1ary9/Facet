import Foundation

extension FacetError {
    static let processingBusy = FacetError("其他任务正在更新处理进度，请稍后重试。")
}

enum DeliveryOutcome {
    case processed(String)
    case failed(String)
}

struct ProgressEntry: Codable {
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

package enum ProcessingRequest: Sendable {
    case due, later, retry(String), organize(ReadingItem)
}

package struct Inbox: Sendable {
    package fileprivate(set) var pending = [Record]()
    package fileprivate(set) var dueLater = false
    package fileprivate(set) var dueAgent = false
    package fileprivate(set) var recentResults = [String]()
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

    init(_ workspace: Workspace) throws {
        records = try workspace.scan(hints: &hints)
        pending = records.compactMap { record in
            guard let key = record.delivery, let date = record.scheduled else { return nil }
            return (record, key, date)
        }.sorted { ($0.scheduled, $0.delivery.path) < ($1.scheduled, $1.delivery.path) }
        let unknown = Set(pending.map(\.delivery.slot).filter { workspace.method($0) == nil })
        for slot in unknown.sorted() {
            hints.append("队列“\(slot)”未配置处理方式，请在 \(Workspace.configPath) 的 slots 中添加映射。")
        }
    }
}

extension Workspace {
    // 使用目录锁。processing.json 会被原子替换，不能锁它自己的文件描述符。
    func processingLock() throws -> FileHandle? {
        let url = try file(Self.metadataDirectory)
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw FacetError("无法获取处理锁，请检查 \(Self.metadataDirectory) 文件夹的读写权限。") }
        let lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return nil }
            throw FacetError("无法锁定处理队列，请检查 \(Self.metadataDirectory) 文件夹权限后重试。")
        }
        return lock
    }

    package func method(_ slot: String) -> DeliveryMethod? { DeliveryMethod(rawValue: slots[slot] ?? slot) }

    fileprivate func entries() throws -> [ProgressEntry] {
        let url = try file(Self.processingPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ProgressEntry].self, from: Data(contentsOf: url))
    }

    fileprivate func save(_ entries: [ProgressEntry]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        try encoder.encode(entries).write(to: file(Self.processingPath), options: .atomic)
    }

    package func inbox(selection: AgentSelection) throws -> Inbox {
        try inbox(selection: selection, executable: selection.agent.executable)
    }

    func inbox(selection: AgentSelection, executable: @autoclosure () -> URL?) throws -> Inbox {
        let queue = try DeliveryQueue(self)
        var inbox = Inbox()
        inbox.hints = queue.hints
        guard records != nil else { return inbox }
        let items = queue.records
        inbox.pending = queue.pending.map(\.record)
        let now = Date()
        for (_, key, date) in queue.pending where date <= now {
            switch method(key.slot) {
            case .later: inbox.dueLater = true
            case .knowledge, .memory: inbox.dueAgent = true
            case nil: break
            }
        }
        let progress = try entries()
        if inbox.dueAgent, let missing = selection.missing(executable: executable()) {
            inbox.hints.append(missing)
            inbox.dueAgent = queue.pending.contains { _, key, date in
                date <= now && progress.contains { $0.delivery == key }
            }
        }
        inbox.failed = items.filter(\.failed).sorted { $0.path > $1.path }
        let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: now)!
        inbox.recentResults = items.compactMap { item -> (Date, String)? in
            guard let result = item["result"], !result.hasPrefix("[[\(Self.metadataDirectory)/"),
                  let date = item["processed_at"].flatMap(instant), (cutoff...now).contains(date) else { return nil }
            return (date, result)
        }.sorted { $0.0 > $1.0 }.map(\.1)
        let decisions = items.filter { $0["type"] == "decision" }
        if !decisions.isEmpty {
            inbox.reviews = try reviews()
            let day = localDay(now)
            inbox.decisions = decisions.filter { $0.due(inbox.reviews[$0.path], on: day) }.sorted { $0.path < $1.path }
        }
        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0) })
        for entry in progress where !entry.finished {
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

extension ProcessingRun {
    package func process(_ workspace: Workspace, selection: AgentSelection, executable: URL? = nil, list: Bool = false,
                         request: ProcessingRequest = .due, started: (String) -> Void = { _ in },
                         report: (ProcessingResult) throws -> Void) throws -> [String] {
        guard workspace.records != nil else {
            if case .organize = request { return ["未找到原记录，请检查记录库是否已启用或记录是否已删除。"] }
            return try DeliveryQueue(workspace).hints
        }
        var lock: FileHandle?
        if !list {
            try FileManager.default.createDirectory(at: workspace.file(Workspace.metadataDirectory), withIntermediateDirectories: true)
            lock = try workspace.processingLock()
            guard lock != nil else { return ["已有其他任务正在处理记录，已跳过本轮。"] }
        }
        defer { try? lock?.close() }
        lazy var tool = (executable ?? selection.agent.executable).flatMap {
            FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil
        }
        lazy var missing = selection.missing(executable: tool)
        var entries = try workspace.entries()
        var hints = [String]()
        let deliveries: [Delivery]
        guard !cancelled else { return [] }
        switch request {
        case .due, .later:
            let queue = try DeliveryQueue(workspace)
            hints = queue.hints
            deliveries = queue.pending.compactMap { _, key, date in
                if case .later = request, workspace.method(key.slot) != .later { return nil }
                return list || date <= .now ? key : nil
            }
        case .retry(let path):
            let record = try workspace.record(path)
            guard !list, record.failed, let slot = record["slot"] else { return ["记录已不在处理失败状态，请刷新后查看。"] }
            guard let method = workspace.method(slot) else { return ["队列“\(slot)”未配置处理方式。"] }
            if method != .later, let missing { return [missing] }
            let (key, text) = try record.pending()
            // 先清旧进度。此处中断仍是原失败记录，恢复待处理后也不会重放旧错误。
            entries.removeAll { $0.delivery == key }
            try workspace.save(entries)
            try workspace.replace(record, with: text)
            deliveries = [key]
        case .organize(let item):
            let record: Record
            do { record = try workspace.record(item.path) }
            catch CocoaError.fileReadNoSuchFile { return ["原记录已删除，无法整理为笔记。"] }
            guard !list, record["processed_at"] != nil, record["result"] == Workspace.readingResult else {
                return ["原记录的投递已变更，请刷新后查看。"]
            }
            let knowledge = DeliveryMethod.knowledge.rawValue
            let slot = workspace.slots.filter { $0.value == knowledge }.keys.min() ?? knowledge
            guard workspace.method(slot) == .knowledge else { return ["请在 workspace.json 中配置融入知识库的队列。"] }
            if let missing { return [missing] }
            let (key, text) = try record.pending(knowledgeSlot: slot)
            try workspace.replace(record, with: text)
            try workspace.finishReading(item)
            deliveries = [key]
        }
        for key in deliveries {
            guard !cancelled else { break }
            let path = key.path
            let pending = ProcessingResult(path: path, status: .pending, slot: key.slot, processAt: key.processAt)
            if list { try report(pending); continue }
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
                if method != .later, let missing {
                    if !hints.contains(missing) { hints.append(missing) }
                    continue
                }
                started(path)
                index = entries.count
                entries.append(ProgressEntry(delivery: key))
                try workspace.save(entries)
                do {
                    outcome = .processed(try produce(method, record, workspace, selection, method == .later ? nil : tool))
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
                guard current.delivery == key else {
                    throw FacetError(entry.result == nil ? "记录“\(path)”的投递已变更，未回写旧错误。"
                                     : "记录“\(path)”的投递已变更，已保留生成的文件，请前往“需要核对”查看。")
                }
                try workspace.replace(current, with: current.processed(outcome))
            } catch {
                try report(.init(path: path, status: .check, result: entry.result,
                                 error: (error as? FacetError)?.errorDescription ?? "无法将处理结果回写到记录“\(path)”，请检查文件权限。下次处理同一投递时将自动补写。"))
                continue
            }
            entries[index].finished = true
            try workspace.save(entries)
            try report(.init(path: path, status: entry.result == nil ? .failed : .processed,
                             result: entry.result, error: entry.error))
        }
        return hints
    }
}
