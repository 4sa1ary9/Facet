import Foundation

protocol LogEvent: Codable {
    associatedtype Kind: RawRepresentable where Kind.RawValue == String
    var type: Kind { get }
    var at: Date { get }
}

private struct UndoEvent: LogEvent {
    enum Kind: String, Codable { case undo = "log.undo" }
    var type = Kind.undo
    let at: Date
    // 与原事件用同一编码写入，解码后可精确比较，不受毫秒换算误差影响。
    let target: Date
}

extension Workspace {
    package func undoStudy(_ target: Date, at: Date = .now) throws {
        guard at > target else { throw FacetError("撤销时间必须晚于学习操作。") }
        try appendLog([UndoEvent(at: at, target: target)])
    }

    static let logDevice: String = {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "logDeviceID"), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "logDeviceID")
        return id
    }()

    static func logMonth(_ date: Date) -> String {
        "\(logDirectory)/\(localDay(date).prefix(7))"
    }

    func logFile(at date: Date) throws -> URL {
        try file("\(Self.logMonth(date))/\(Self.logDevice).jsonl")
    }

    func appendLog(_ events: [any LogEvent]) throws {
        guard let at = events.first?.at else { return }
        let url = try logFile(at: at)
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
        guard fd >= 0 else { throw FacetError("无法保存学习日志，请检查 \(Self.logDirectory) 文件夹的写入权限。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }
}

struct WorkspaceLog {
    static func isMonth(_ name: String) -> Bool { name.wholeMatch(of: /\d{4}-\d{2}/) != nil }
    static func isDeviceFile(_ name: String) -> Bool { !name.hasPrefix(".") && name.hasSuffix(".jsonl") }

    enum Selection { case decisions, reading, today, study }
    private struct Header: Decodable { let type: String }
    private enum Change {
        case reading(PlannedReading)
        case point(PointEvent)
        case mark(HighlightEvent)
    }
    private typealias Entry = (at: Date, order: Int, device: String, change: Change)

    private(set) var reviews = [ReviewEvent]()
    private(set) var reading = [PlannedReading]()
    private(set) var marks = [HighlightEvent]()
    private(set) var points = [PointEvent]()
    // 保留知识点与阅读之间的原始行序。新推荐可以清除旧归属。
    struct TrackEvent {
        let point: Bool
        let key: String
        let completed: Bool
        let placement: Track.Placement?
    }
    private(set) var trackEvents = [TrackEvent]()
    private(set) var tasks = [String: Bool]()

    init(_ workspace: Workspace, for selection: Selection, through date: Date = .distantFuture, trackProgress: Bool = false) throws {
        let directory = Workspace.logDirectory
        let log = try workspace.file(directory)
        let fm = FileManager.default
        guard fm.fileExists(atPath: log.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var entries = [Entry]()
        var progress = [(order: Int, device: String, data: Data)]()
        var undos = [String: [Date: Date]]()
        let start = selection == .today ? Calendar.current.startOfDay(for: date) : .distantPast

        func read(_ data: Data, device: String) throws {
            for line in data.split(separator: 10) {
                let type = try decoder.decode(Header.self, from: line).type
                let order = entries.count + progress.count
                if selection == .decisions {
                    if ReviewEvent.Kind(rawValue: type) != nil {
                        let review = try decoder.decode(ReviewEvent.self, from: line)
                        if review.at <= date { reviews.append(review) }
                    }
                } else if type == UndoEvent.Kind.undo.rawValue {
                    let undo = try decoder.decode(UndoEvent.self, from: line)
                    if undo.at <= date {
                        let previous = undos[device]?[undo.target] ?? .distantPast
                        undos[device, default: [:]][undo.target] = max(previous, undo.at)
                    }
                } else if PlannedReading.Kind(rawValue: type) != nil {
                    let item = try decoder.decode(PlannedReading.self, from: line)
                    entries.append((item.at, order, device, .reading(item)))
                } else if selection == .study, HighlightEvent.Kind(rawValue: type) != nil {
                    let event = try decoder.decode(HighlightEvent.self, from: line)
                    entries.append((event.at, order, device, .mark(event)))
                } else if let kind = PointEvent.Kind(rawValue: type) {
                    switch (selection, kind) {
                    case (.study, _), (_, .move), (.today, .today): break
                    case (.today, .backlog), (.today, .learn), (.today, .review):
                        // 仅当今天有知识点待办时，才需要解码这些进度记录。
                        progress.append((order, device, line))
                        continue
                    default: continue
                    }
                    let event = try decoder.decode(PointEvent.self, from: line)
                    if selection == .today && kind == .today {
                        guard (start...date).contains(event.at) else { continue }
                    }
                    entries.append((event.at, order, device, .point(event)))
                }
            }
        }
        for month in try fm.contentsOfDirectory(atPath: log.path).sorted() where Self.isMonth(month) {
            let folder = try workspace.file("\(directory)/\(month)")
            for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() where Self.isDeviceFile(name) {
                let url = try workspace.file("\(directory)/\(month)/\(name)")
                try read(Data(contentsOf: url), device: name)
            }
        }
        if selection == .decisions {
            reviews.sort { $0.at < $1.at }
            return
        }
        func undone(_ at: Date, on device: String) -> Bool {
            guard let undo = undos[device]?[at] else { return false }
            return at < undo
        }
        entries.removeAll { entry in
            if case .point(let event) = entry.change, event.type == .move { return false }
            return undone(entry.at, on: entry.device)
        }
        let hasTasks = selection == .today && entries.contains {
            if case .point(let event) = $0.change { return event.type == .today }
            return false
        }
        if hasTasks {
            for (order, device, line) in progress {
                let event = try decoder.decode(PointEvent.self, from: line)
                if !undone(event.at, on: device) { entries.append((event.at, order, device, .point(event))) }
            }
        }
        // 同一毫秒内按月份、设备文件名和行序重放，移动只影响它之前的记录。
        entries.sort { ($0.at, $0.order) < ($1.at, $1.order) }
        resolve(entries, through: date, trackProgress: trackProgress)
        if hasTasks { collectTasks(since: start) }
    }

    private mutating func resolve(_ entries: [Entry], through date: Date, trackProgress: Bool) {
        var redirects = [String: String]()
        var physical = [String: String]()
        func merge(_ moved: [String: String]?, into paths: inout [String: String]) {
            guard let moved else { return }
            let targets = moved.mapValues { paths[$0] ?? $0 }
            paths.merge(targets) { _, earlier in earlier }
        }
        for entry in entries.reversed() where entry.at <= date {
            switch entry.change {
            case .mark(var event):
                if let path = event.path { event.path = physical[path] ?? path }
                if let paper = event.paper { event.paper = physical[paper] ?? paper }
                marks.append(event)
            case .reading(var item):
                if let path = physical[item.path] { item.path = path }
                item.siblings = item.siblings?.map { physical[$0] ?? $0 }
                reading.append(item)
                if trackProgress, item.suggested == true || item.action == .done {
                    trackEvents.append(.init(point: false, key: item.path, completed: item.action == .done,
                                             placement: item.track.map { .init(track: $0, topic: item.topic) }))
                }
            case .point(let event) where event.type == .move:
                merge(event.redirects, into: &redirects)
                merge(event.physical, into: &physical)
            case .point(var event):
                if let id = redirects[event.id] { event.id = id }
                if let path = event.material, let new = redirects[path] { event.material = new }
                points.append(event)
                if trackProgress, event.type == .candidate || event.type == .learn || event.type == .review {
                    trackEvents.append(.init(point: true, key: event.id, completed: event.type != .candidate,
                                             placement: event.track.map { .init(track: $0, topic: event.topic) }))
                }
            }
        }
        trackEvents.reverse()
        marks.reverse()
        reading.reverse()
        points.reverse()

        // 新学只记第一次，重读不能抵消后续复习。先确定移动后的知识点身份。
        var learned = Set<String>()
        points.removeAll { event in
            switch event.type {
            case .learn: return !learned.insert(event.id).inserted
            case .review:
                learned.insert(event.id)
                return false
            default: return false
            }
        }
    }

    // 只隐藏自动候选。保留 trackEvents 中的归属，已经确认的待办和历史进度仍能归组。
    mutating func hideEndedRecommendations(_ tracks: [Track]) {
        let ended = Set(tracks.filter { $0.ended != nil }.map(\.id))
        guard !ended.isEmpty else { return }
        points.removeAll { $0.type == .candidate && $0.track.map(ended.contains) == true }
        reading.removeAll { $0.suggested == true && $0.automatic == true && $0.track.map(ended.contains) == true }
    }

    private mutating func collectTasks(since start: Date) {
        for event in points where event.at >= start {
            switch event.type {
            case .today: tasks[event.id] = false
            case .backlog: tasks[event.id] = nil
            case .learn, .review:
                if tasks[event.id] != nil { tasks[event.id] = true }
            default: break
            }
        }
    }
}
