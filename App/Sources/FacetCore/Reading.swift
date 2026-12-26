import Foundation

package struct ReadingItem: Sendable {
    package let line, title, path: String
    package let url: URL?
}

extension Workspace {
    func readingItems(records: [String: Record]) throws -> [ReadingItem] {
        let url = try file(Self.readingPath)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).compactMap { line in
            guard let match = line.prefixMatch(of: /- \[ \] \[\[([^\/]+\/[^\]#|]+)\]\]/),
                  match.1.hasPrefix(Self.recordsPrefix) else { return nil }
            let path = String(match.1) + (match.1.hasSuffix(".md") ? "" : ".md")
            let link = line.firstMatch(of: /https?:\/\/[^\s>]+/).flatMap { URL(string: String($0.0)) }
            return ReadingItem(line: String(line), title: records[path]?.title ?? path, path: path, url: link)
        }
    }

    func addReading(_ record: Record) throws -> String {
        let address = record["url"]?.split(whereSeparator: \.isNewline).first.map { " " + $0 } ?? ""
        try editReading(append: "- [ ] " + record.link + address)
        return Self.readingResult
    }

    package func finishReading(_ item: ReadingItem) throws {
        try editReading(check: item.line)
    }

    private func editReading(append: String? = nil, check: String? = nil) throws {
        let url = try file(Self.readingPath)
        let fd = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK, 0o600)
        guard fd >= 0 else { throw FacetError("无法读写稍后读清单，请检查 \(Self.readingPath) 的访问权限。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let data = try handle.readToEnd() ?? Data()
        if let append {
            let separator = data.isEmpty || data.last == 10 ? "" : "\n"
            try handle.write(contentsOf: Data((separator + append + "\n").utf8))
        } else if let check {
            guard let line = data.split(separator: 10).first(where: {
                String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) == check
            }) else { throw FacetError("稍后读清单已被修改，未找到该条目，请刷新后重试。") }
            try handle.seek(toOffset: UInt64(line.startIndex + 3))
            try handle.write(contentsOf: Data("x".utf8))
        }
    }
}
