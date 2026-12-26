import Foundation
import os

package struct PlannedReading: LogEvent, Sendable, Identifiable {
    package enum Action: String, Codable, Sendable {
        case add, today, tomorrow, unread, progress, done, dismiss, revisit, similar, matched, next
    }

    enum Kind: String, Codable { case plan = "reading.plan" }
    var type = Kind.plan
    var at: Date
    package internal(set) var path: String
    package var id: String { path }
    package var day: String
    package var reason: String
    package var action: Action
    var siblings: [String]?
    var wish: String?
    package var minutes: Int?
    package var actualMinutes: Int?
    package var suggested: Bool?
    var rank: Int?
    package var automatic: Bool?
    var originalReason: String?
    var direct: Bool?
    package var track: UUID?
    package var topic: String?

    var confirmed: Bool { action == .today || (action == .done && direct != true) }
    package var pending: Bool { action != .done && action != .dismiss && action != .similar }

    var isUserPlanned: Bool { pending && automatic != true }

    func excludesRecommendation(on day: String) -> Bool {
        pending || action == .similar || (localDay(at) == day && automatic != true)
    }

    func ignored(on day: String) -> Bool { suggested == false && localDay(at) == day }

    // 自动添加的文章可直接撤下。手选、未读、回访和旧日志只撤下推荐理由。
    func removingSuggestion(at: Date, ignored: Bool) -> Self {
        if automatic == true {
            return .init(at: at, path: path, day: day, reason: reason, action: .dismiss,
                         suggested: ignored ? false : nil, automatic: !ignored)
        }
        return .init(at: at, path: path, day: day, reason: originalReason ?? reason,
                     action: action, siblings: siblings, wish: wish, minutes: minutes, suggested: ignored ? false : nil)
    }
}

package struct ReadingPlan: Sendable {
    static let reportedMinutes = 1...1440
    static let paperLimit = "每天只安排一篇课题论文。其他论文会留在候选区。"

    // 一次学习操作会复制计划。各副本共享写入结果，快照失败时仍可撤销已追加的日志。
    private let write = OSAllocatedUnfairLock<(at: Date, days: Set<String>)?>(initialState: nil)
    package var lastWrite: (at: Date, days: Set<String>)? { write.withLock { $0 } }

    func appendLog(_ events: [any LogEvent], days: Set<String> = []) throws {
        guard let at = events.first?.at else { return }
        try workspace.appendLog(events)
        write.withLock { $0 = (at, days) }
    }

    private let workspace: Workspace
    // 日志和 Agent 用磁盘路径，编辑器用库 ID。两者未必相同。
    package let targets: [String: String]
    let files: [String: String]
    private let researchIDs: Set<String>
    private var companions = [String: String]()
    private(set) var papers = Set<String>()
    private var sessions = [String: PlannedReading]()
    var completed: [PlannedReading] { sessions.values.filter { $0.action == .done } }
    var readingSessions: Dictionary<String, PlannedReading>.Values { sessions.values }
    private var started = [String: PlannedReading]()
    private var paperDays = [String: String]()
    private var matches = [PlannedReading]()
    private(set) var latest: [String: PlannedReading] = [:]

    package init(_ index: Index) throws {
        var log = try WorkspaceLog(index.workspace, for: .reading)
        try log.hideEndedRecommendations(index.workspace.tracks())
        self.init(index, events: log.reading)
    }

    init(_ index: Index, events: [PlannedReading]) {
        workspace = index.workspace
        researchIDs = Set(index.libraries.filter { $0.studyArea == .research }.map(\.id))
        var paths = [String: String](), files = [String: String]()
        for doc in index.documents.values {
            let path = index.graph.physical(doc.path)
            guard Workspace.isLinkable(path), !path.hasPrefix(Workspace.recordsPrefix), !doc.isGuide else { continue }
            files[doc.path] = path
            paths[path] = paths[path] == nil ? doc.path : index.graph.sourcePaths(for: path).first
        }
        targets = paths
        self.files = files
        for (paper, original, understanding) in index.paperNotes {
            guard let file = files[paper.path], paths[file] == paper.path else { continue }
            if paper.library.studyArea == .research { papers.insert(file) }
            for path in [original, understanding].compactMap({ $0 }) where files[path] != nil && primaryPath(path) == path {
                companions[path] = paper.path
            }
        }
        for var event in events {
            event.path = canonicalFile(event.path)
            event.siblings = event.siblings?.map(canonicalFile)
            apply(event)
        }
    }

    // 不同库 ID 可以指向同一文件。先取文件的学习路径，论文附页仍可独立作参考资料。
    func primaryPath(_ path: String) -> String { files[path].flatMap { targets[$0] } ?? path }

    package func canonical(_ path: String) -> String {
        let path = primaryPath(path)
        return companions[path] ?? path
    }

    func sources(of path: String) -> [String] {
        [path] + companions.compactMap { $0.value == path ? $0.key : nil }.sorted()
    }

    package func isResearchPaper(_ path: String) -> Bool {
        files[canonical(path)].map(papers.contains) == true
    }

    func paper(on day: String) -> String? { paperDays[day].flatMap { targets[$0] } }

    package func lastSession(_ path: String) -> Int? {
        files[canonical(path)].flatMap { started[$0]?.minutes }
    }

    package func inProgress(_ path: String) -> Bool {
        files[canonical(path)].flatMap { started[$0] } != nil
    }

    func hasRead(_ path: String) -> Bool {
        let file = files[canonical(path)]
        return sessions.values.contains { $0.action == .done && $0.path == file }
    }

    package func session(on date: String, file: String) -> PlannedReading? {
        sessions[date + "/" + file]
    }

    package func progress(on date: String, file: String) -> Int? {
        let session = session(on: date, file: file)
        return session?.action == .progress ? session?.minutes : nil
    }

    func canonicalFile(_ path: String) -> String {
        guard let target = targets[path], let note = companions[target] else { return path }
        return files[note] ?? path
    }

    private mutating func apply(_ entry: PlannedReading) {
        var event = entry
        let date = localDay(event.at)
        // 推荐和撤换只更新续读理由，不在推荐日重记一次阅读。
        let progress = event.action == .progress && event.suggested != true && latest[event.path]?.suggested != true
        let recorded = event.action == .done || progress
        if recorded {
            let key = date + "/" + event.path
            // 同日跨设备只记一次。读完优先于部分阅读，保留已记入的时间。
            if let old = sessions[key] {
                if old.action == .done && (event.action == .progress || (old.confirmed && !event.confirmed)) { return }
                if (old.minutes ?? 0) > (event.minutes ?? 0) { event.minutes = old.minutes }
                if event.actualMinutes == nil { event.actualMinutes = old.actualMinutes }
            }
            sessions[key] = event
            if event.action == .progress { started[event.path] = event }
        }
        if event.action == .done || event.action == .dismiss { started[event.path] = nil }
        if papers.contains(event.path) {
            if let old = latest[event.path], old.action == .today, paperDays[old.day] == event.path,
               sessions[old.day + "/" + event.path] == nil { paperDays[old.day] = nil }
            // 旧计划或离线合并可能一天有多篇。实际阅读优先，其余保留为可选条目。
            if recorded {
                if let other = paperDays[date], other != event.path, latest[other]?.day == date,
                   latest[other]?.action == .today {
                    latest[other]?.action = .add
                    latest[other]?.minutes = nil
                }
                paperDays[date] = event.path
            } else if event.action == .today {
                if let other = paperDays[event.day], other != event.path {
                    event.action = .add
                    event.minutes = nil
                } else {
                    paperDays[event.day] = event.path
                }
            }
        }
        if event.action == .done, let next = latest[event.path],
           (next.pending && next.day > date && next.action != .progress && next.action != .unread) || next.action == .similar {
            return
        }
        latest[event.path] = event
    }

    package func area(of path: String) -> StudyArea {
        researchIDs.contains(String(path.prefix { $0 != "/" })) ? .research : .personal
    }

    package var items: [PlannedReading] {
        latest.values.filter(\.pending).sorted { ($0.day, $0.at, $0.path) < ($1.day, $1.at, $1.path) }
    }

    package func due(on day: String) -> [PlannedReading] { items.filter { $0.day <= day } }

    private func siblings(of path: String) -> [String] {
        let folder = (path as NSString).deletingLastPathComponent
        return targets.keys.filter {
            $0 != path && canonicalFile($0) == $0 && ($0 as NSString).deletingLastPathComponent == folder
        }.sorted()
    }

    func valid(_ path: String) -> Bool {
        guard targets[path] != nil, let url = try? workspace.file(path),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    private func file(for path: String) throws -> String {
        guard let file = files[canonical(path)], valid(file) else {
            throw FacetError("请先打开已索引的工作区笔记。")
        }
        return file
    }

    mutating func finish(_ path: String, at: Date, points: [PointEvent], actualMinutes: Int? = nil) throws {
        let physical = try file(for: path)
        let day = localDay(at)
        if sessions[day + "/" + physical]?.action == .done {
            try appendLog(points)
            return
        }
        try save([.init(at: at, path: physical, day: day, reason: "直接读完", action: .done,
                        actualMinutes: actualMinutes, direct: true)], points: points)
    }

    mutating func offer(_ path: String, at: Date = .now) throws {
        let physical = try file(for: path)
        let day = localDay(at)
        guard latest[physical]?.excludesRecommendation(on: day) != true else {
            throw FacetError("已安排或今天已处理，未重复添加。")
        }
        try save([PlannedReading(at: at, path: physical, day: day, reason: "手动选读", action: .add)])
    }

    mutating func readNext(_ path: String, at: Date = .now) throws {
        let physical = try file(for: path)
        let day = localDay(at, addingDays: 1)
        try save([PlannedReading(at: at, path: physical, day: day, reason: "下次学习时再读", action: .next)])
    }

    mutating func ignore(_ item: PlannedReading, at: Date = .now) throws {
        guard let current = latest[item.path], current.at == item.at, current.suggested == true, current.pending else {
            throw FacetError("推荐已更新，请刷新后重试。")
        }
        try save([current.removingSuggestion(at: at, ignored: true)])
    }

    @discardableResult
    mutating func change(_ item: PlannedReading, to action: PlannedReading.Action, points: [PointEvent] = [], at: Date,
                         minutes: Int? = nil) throws -> PlannedReading {
        guard let current = latest[item.path], current.action == item.action, current.day == item.day,
              current.at == item.at || item.action == .matched, item.pending else {
            throw FacetError("阅读计划已更新，请刷新后重试。")
        }
        var event = PlannedReading(at: at, path: item.path, day: item.day,
                                   reason: item.reason, action: action, wish: item.wish)
        switch action {
        case .today:
            event.day = localDay(at)
            event.minutes = item.minutes
        case .add: event.day = localDay(at)
        case .progress, .unread:
            guard item.action == .today, item.day == localDay(at) else {
                throw FacetError("阅读安排已变化，请刷新后记录进度。")
            }
            event.day = localDay(at, addingDays: 1)
            if action == .progress, let minutes {
                guard Self.reportedMinutes.contains(minutes) else { throw FacetError("请填写实际阅读分钟数。") }
                event.minutes = minutes
            }
        case .next, .tomorrow: event.day = localDay(at, addingDays: 1)
        case .revisit:
            event.day = localDay(at, addingDays: Int.random(in: 3...7))
            event.reason = "有价值，再读一次"
        case .similar: event.siblings = siblings(of: item.path)
        case .done:
            event.minutes = item.minutes
            event.actualMinutes = minutes
        case .dismiss: break
        case .matched: throw FacetError.denied
        }
        try save([event], points: points)
        return event
    }

    mutating func matchNewNotes(at: Date) {
        var changes = [PlannedReading]()
        let day = localDay(at)
        for old in latest.values.filter({ $0.action == .similar }).sorted(by: { $0.path < $1.path }) where valid(old.path) {
            let known = Set(old.siblings ?? [])
            guard let new = siblings(of: old.path).first(where: { !known.contains($0) && valid($0)
                && (latest[$0] == nil || (latest[$0]?.pending == true && latest[$0]?.day == day)) }) else { continue }
            changes.append(PlannedReading(at: at, path: old.path, day: day,
                reason: "同目录新增了 \((new as NSString).lastPathComponent)，一起回顾", action: .matched, siblings: [new]))
            if latest[new] == nil && !changes.contains(where: { $0.path == new }) {
                changes.append(PlannedReading(at: at, path: new, day: day,
                    reason: "与收藏的 \((old.path as NSString).lastPathComponent) 在同一目录", action: .matched, siblings: [old.path]))
            }
        }
        matches.append(contentsOf: changes)
        for item in changes { latest[item.path] = item }
    }

    mutating func save(_ events: [PlannedReading], points: [PointEvent] = []) throws {
        var booked = paperDays
        for event in events where event.action == .today && papers.contains(event.path) {
            if let paper = booked[event.day], paper != event.path { throw FacetError(Self.paperLimit) }
            booked[event.day] = event.path
        }
        // 配对是只读预览。用户处理其中一篇时，另一篇仍保留在候选区。
        let paths = Set(events.map(\.path))
        var paired = matches.filter { !paths.contains($0.path) && !paths.isDisjoint(with: $0.siblings ?? []) }
        // 配对沿用预览的内容，时间与实际处理动作一致，才能一起撤销。
        if let at = events.first?.at {
            for i in paired.indices { paired[i].at = at }
        }
        var days = Set<String>()
        for event in events {
            let old = latest[event.path]
            if old?.action == .today && event.action == .today && old?.day == event.day { continue }
            if let old, old.action == .today { days.insert(old.day) }
            if event.confirmed { days.insert(event.day) }
        }
        try appendLog(((paired + events) as [any LogEvent]) + points, days: days)
        matches.removeAll { paths.contains($0.path) || !paths.isDisjoint(with: $0.siblings ?? []) }
        for event in events { apply(event) }
        try writeSnapshots(days)
    }

    // 日志合并后生成本机快照，不改其他设备或用户手写的清单。
    package func writeSnapshots(_ days: Set<String>) throws {
        do {
            for day in days { try writeSnapshot(day) }
        } catch {
            throw FacetError("学习日志已保存，阅读清单未能更新。\(error.localizedDescription)")
        }
    }

    func entries(on day: String) -> [PlannedReading] {
        var result = latest.filter { $0.value.day == day && $0.value.action == .today }
        for event in completed where event.confirmed && event.day == day {
            result[event.path] = event
        }
        return result.values.sorted { $0.path < $1.path }
    }

    private func writeSnapshot(_ day: String) throws {
        guard day.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { throw FacetError.denied }
        let url = try workspace.file("\(Workspace.plansDirectory)/\(Workspace.logDevice)/\(day).md")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = "# \(day) 阅读计划\n\n"
        for item in entries(on: day) {
            text += "- [\(item.pending ? " " : "x")] [[\(item.path)]]　\(item.reason)\n"
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
