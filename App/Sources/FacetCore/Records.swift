import Foundation
import Yams

func timestamp(_ date: Date) -> String {
    date.ISO8601Format(.init(timeZoneSeparator: .colon, timeZone: .current))
}

func instant(_ value: String) -> Date? {
    (try? Date(value, strategy: .iso8601)) ??
        (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
}

package func localDay(_ date: Date, addingDays days: Int = 0) -> String {
    let target = days == 0 ? date : Calendar.current.date(byAdding: .day, value: days, to: date)!
    return String(timestamp(target).prefix(10))
}

func quoted(_ value: String) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

struct Delivery: Codable, Hashable {
    let path, slot, processAt: String
}

package struct Record: Sendable {
    // Clewline 删除记录后仍保留同名附件目录，不能依赖主文件是否存在。
    static func isAttachment(_ relative: String) -> Bool {
        relative.prefixMatch(of: #/[0-9]{4}/[0-9]{2}/[0-9]{8}-[0-9]{6}-[^/]+//#) != nil
    }

    package let path: String
    package let body: String
    let source: String
    private let closing: String.Index
    private let newline: String
    private let fields: [String: String]

    init(path: String, source: String) throws {
        newline = source.hasPrefix("---\r\n") ? "\r\n" : "\n"
        let marker = newline + "---"
        guard source.hasPrefix("---" + newline),
              let end = source.range(of: marker + newline) ?? source.range(of: marker, options: [.anchored, .backwards]),
              let header = try Yams.compose(yaml: String(source[..<end.lowerBound].dropFirst(3)))?.mapping
        else { throw FacetError("记录缺少完整的头部属性。") }
        self.path = path
        self.source = source
        closing = source.index(after: end.lowerBound)
        body = String(source[end.upperBound...])
        var values = [String: String]()
        for (key, node) in header {
            if let name = key.string, let value = node.string ?? node.sequence?.compactMap(\.string).joined(separator: "、"),
               !value.isEmpty, node.tag != Tag(.null) {
                values[name] = value
            }
        }
        fields = values
    }

    package subscript(key: String) -> String? { fields[key] }
    package var title: String {
        self["conclusion"] ?? self["title"] ?? body.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingPrefix(/[#>\-*\s]+/) }.first { !$0.isEmpty }.map { String($0.prefix(120)) }
            ?? (path as NSString).lastPathComponent
    }
    package var scheduled: Date? { self["process_at"].flatMap(instant) }
    var failed: Bool { self["processed_at"] != nil && self["error"] != nil }

    var header: Data { Data(source.utf8.dropLast(body.utf8.count)) }

    // 只替换协议中的单行字段，保留注释、决策属性、换行和正文。
    func pending(knowledgeSlot: String? = nil) throws -> (Delivery, String) {
        let remove = knowledgeSlot == nil ? ["processed_at", "error"] : ["slot", "process_at", "processed_at", "result"]
        var text = source[..<closing].split(separator: Character(newline), omittingEmptySubsequences: false)
            .filter { line in !remove.contains { line.hasPrefix($0 + ":") } }
            .joined(separator: newline)
        if let knowledgeSlot {
            text += "slot: " + (try quoted(knowledgeSlot)) + newline + "process_at: " + timestamp(.now) + newline
        }
        let updated = try Record(path: path, source: text + source[closing...])
        guard let key = updated.delivery, updated.scheduled != nil, updated["error"] == nil, updated["result"] == nil
        else { throw FacetError("记录的投递属性无效，请核对原记录。") }
        return (key, updated.source)
    }

    var delivery: Delivery? {
        guard self["processed_at"] == nil, let slot = self["slot"], let time = self["process_at"] else { return nil }
        return Delivery(path: path, slot: slot, processAt: time)
    }
    var link: String { "[[\((path as NSString).deletingPathExtension)]]" }

    func processed(_ outcome: DeliveryOutcome) throws -> String {
        let field: String
        switch outcome {
        case .processed(let link): field = "result: " + (try quoted(link))
        case .failed(let message): field = "error: " + (try quoted(message))
        }
        let additions = "processed_at: " + timestamp(.now) + newline + field + newline
        return String(source[..<closing]) + additions + source[closing...]
    }
}

extension Workspace {
    func record(_ path: String) throws -> Record {
        guard records != nil, path.hasPrefix(Self.recordsPrefix), path.lowercased().hasSuffix(".md"),
              !Record.isAttachment(String(path.dropFirst(Self.recordsPrefix.count))) else { throw FacetError.denied }
        return try Record(path: path, source: String(contentsOf: file(path), encoding: .utf8))
    }

    func replace(_ record: Record, with text: String) throws {
        let url = try file(record.path)
        guard try Data(contentsOf: url).elementsEqual(record.source.utf8) else {
            throw FacetError("原记录已更改，未覆盖文件，请刷新后重试。")
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func scan(hints: inout [String]) throws -> [Record] {
        guard let records else {
            if explicitLibraries { hints.append("未启用记录库，请在 \(Workspace.configPath) 的 libraries 中加入 \(Self.recordsDirectory)。") }
            return []
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var items = [Record]()
        try records.root.forEachDescendant(keys: keys) { url, relative in
            guard url.pathExtension.lowercased() == "md", !Record.isAttachment(relative) else { return }
            let path = Self.recordsPrefix + relative
            do {
                let info = try url.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink != true else { return }
                let source = try String(contentsOf: url, encoding: .utf8)
                guard source.hasPrefix("---") else { return }
                let item = try Record(path: path, source: source)
                if item["slot"] != nil, item["processed_at"] == nil, item.scheduled == nil {
                    hints.append("“\(item.title)”缺少有效的处理时间，请在 Clewline 中更改投递。")
                }
                items.append(item)
            } catch { hints.append("无法读取记录“\(path)”，请检查文件内容是否完整。") }
        }
        return items
    }
}
