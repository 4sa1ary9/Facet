import Foundation
import Yams

func timestamp(_ date: Date) -> String {
    date.ISO8601Format(.init(timeZoneSeparator: .colon, timeZone: .current))
}

func instant(_ value: String) -> Date? {
    (try? Date(value, strategy: .iso8601)) ??
        (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
}

package func localDay(_ date: Date) -> String {
    String(timestamp(date).prefix(10))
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
    package let path: String
    package let body: String
    let source: String
    private let closing: String.Index
    private let fields: [String: String]

    init(path: String, source: String) throws {
        let newline = source.hasPrefix("---\r\n") ? "\r\n" : "\n"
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
    var delivery: Delivery? {
        guard self["processed_at"] == nil, let slot = self["slot"], let time = self["process_at"] else { return nil }
        return Delivery(path: path, slot: slot, processAt: time)
    }
    var link: String { "[[\((path as NSString).deletingPathExtension)]]" }

    func processed(result: String?, error: String?) throws -> String {
        let newline = source.hasPrefix("---\r\n") ? "\r\n" : "\n"
        let field = try result.map { "result: " + (try quoted($0)) } ?? "error: " + quoted(error!)
        let additions = "processed_at: " + timestamp(.now) + newline + field + newline
        return String(source[..<closing]) + additions + source[closing...]
    }
}

extension Workspace {
    // 即使末级文件尚不存在，也不能经父目录的符号链接写出工作区。
    package func file(_ path: String) throws -> URL {
        guard !path.hasPrefix("/"), !path.contains("\0") else { throw FacetError.denied }
        var url = root
        for part in path.split(separator: "/") {
            guard part != ".", part != ".." else { throw FacetError.denied }
            url.appendPathComponent(String(part))
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw FacetError.denied
            }
        }
        return url
    }

    func record(_ path: String) throws -> Record {
        guard records != nil, path.hasPrefix("records/"), path.lowercased().hasSuffix(".md") else { throw FacetError.denied }
        return try Record(path: path, source: String(contentsOf: file(path), encoding: .utf8))
    }

    func scan(hints: inout [String]) throws -> [Record] {
        guard let records else {
            if explicitLibraries { hints.append("未启用记录库，请在 .facet/workspace.json 的 libraries 中加入 records。") }
            return []
        }
        var failure: Error?
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: records.root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                failure = error
                return false
            }) else { throw FacetError("无法读取记录库，请检查 records 文件夹是否存在及访问权限。") }
        var items = [Record]()
        for case let url as URL in files where url.pathExtension.lowercased() == "md" {
            let path = "records/" + url.pathComponents.suffix(files.level).joined(separator: "/")
            do {
                let info = try url.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                let source = try String(contentsOf: url, encoding: .utf8)
                guard source.hasPrefix("---") else { continue }
                let item = try Record(path: path, source: source)
                if item["slot"] != nil, item["processed_at"] == nil, item.scheduled == nil {
                    hints.append("“\(item.title)”缺少有效的处理时间，请在 Clewline 中更改投递。")
                }
                items.append(item)
            } catch { hints.append("无法读取记录“\(path)”，请检查文件内容是否完整。") }
        }
        if let failure { throw failure }
        return items
    }
}
