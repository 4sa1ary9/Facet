import Foundation

protocol LogEvent: Codable {
    associatedtype Kind: RawRepresentable where Kind.RawValue == String
    var type: Kind { get }
    var at: Date { get }
}

extension Workspace {
    static let logDirectory = ".facet/log"
    static let logDevice: String = {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "logDeviceID"), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: "logDeviceID")
        return id
    }()

    func appendLog(_ events: [any LogEvent]) throws {
        guard let at = events.first?.at else { return }
        let url = try file("\(Self.logDirectory)/\(localDay(at).prefix(7))/\(Self.logDevice).jsonl")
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
}

struct WorkspaceLog {
    enum Selection { case decisions, reading, today, study }
    private struct Header: Decodable { let type: String }

    private(set) var reviews = [ReviewEvent]()
    private(set) var reading = [PlannedReading]()
    private(set) var points = [PointEvent]()

    init(_ workspace: Workspace, for selection: Selection) throws {
        let directory = Workspace.logDirectory
        let log = try workspace.file(directory)
        let fm = FileManager.default
        guard fm.fileExists(atPath: log.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        for month in try fm.contentsOfDirectory(atPath: log.path).sorted() where month.wholeMatch(of: /\d{4}-\d{2}/) != nil {
            let folder = try workspace.file("\(directory)/\(month)")
            for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".jsonl") {
                let url = try workspace.file("\(directory)/\(month)/\(name)")
                try read(Data(contentsOf: url), for: selection, using: decoder)
            }
        }
        // 时间相同时稳定保留月份、设备文件名和行序。
        reviews.sort { $0.at < $1.at }
        reading.sort { $0.at < $1.at }
        points.sort { $0.at < $1.at }
    }

    private mutating func read(_ data: Data, for selection: Selection, using decoder: JSONDecoder) throws {
        for line in data.split(separator: 10) {
            let type = try decoder.decode(Header.self, from: line).type
            func collect<Event: LogEvent>(_ events: inout [Event]) throws {
                guard Event.Kind(rawValue: type) != nil else { return }
                events.append(try decoder.decode(Event.self, from: line))
            }
            switch selection {
            case .decisions: try collect(&reviews)
            case .reading: try collect(&reading)
            case .today:
                try collect(&reading)
                if type == PointEvent.Kind.today.rawValue { try collect(&points) }
            case .study:
                try collect(&reading)
                try collect(&points)
            }
        }
    }
}
