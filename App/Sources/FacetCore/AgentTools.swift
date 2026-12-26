import Foundation

struct AgentTools {
    let workspace: Workspace
    let invocation: AgentPreset.Invocation
    let run: ProcessingRun

    private enum TextParameter: String {
        case filePath = "file_path", oldString = "old_string", newString = "new_string"
        case pattern, path, glob, content, url
    }

    private enum LineParameter: String { case offset, limit }

    func definitions(for agent: RecordAgent) -> [[String: Any]] {
        func function(_ name: String, _ description: String, _ required: [TextParameter],
                      optional: [TextParameter] = [], lines: [LineParameter] = []) -> [String: Any] {
            var properties = [String: [String: String]]()
            for key in required + optional { properties[key.rawValue] = ["type": "string"] }
            for key in lines { properties[key.rawValue] = ["type": "integer"] }
            let parameters: [String: Any] = ["type": "object", "properties": properties, "required": required.map(\.rawValue)]
            return ["type": "function", "name": name, "description": description, "parameters": parameters, "strict": false]
        }
        return invocation.tools.compactMap { tool in
            let name = tool.rawValue
            switch tool {
            case .read: return function(name, "读取文本文件，offset 为起始行号（从 1 开始），limit 为行数。", [.filePath], lines: [.offset, .limit])
            case .glob: return function(name, "按通配符查找文件，** 匹配多级目录。", [.pattern], optional: [.path])
            case .grep: return function(name, "用正则表达式逐行检索文本，可用 glob 筛选文件。", [.pattern], optional: [.path, .glob])
            case .edit: return function(name, "替换 Markdown 文件中唯一匹配的文本。", [.filePath, .oldString, .newString])
            case .write: return function(name, "写入 Markdown 文件，raw 资料只可新建。", [.filePath, .content])
            case .webFetch: return function(name, "用 defuddle 抓取网页并返回 Markdown。", [.url])
            case .webSearch:
                // shortcut: DeepSeek 仅 v4-pro 支持此搜索，待专用搜索可与函数工具共用时再适配。
                return ["type": agent == .openrouter ? "openrouter:web_search" : "web_search"]
            case .skill: return nil
            }
        }
    }

    func execute(_ name: String, _ args: [String: Any]) throws -> String {
        try run.checkCancellation()
        guard let tool = AgentPreset.Tool(rawValue: name), invocation.tools.contains(tool) else { throw FacetError.denied }
        func string(_ key: TextParameter, default fallback: String? = nil) throws -> String {
            guard let raw = args[key.rawValue], !(raw is NSNull) else {
                if let fallback { return fallback }
                throw FacetError("缺少参数 \(key.rawValue)。")
            }
            guard let value = raw as? String else { throw FacetError("参数 \(key.rawValue) 必须是字符串。") }
            return value
        }
        func line(_ key: LineParameter, default fallback: Int) throws -> Int {
            guard let raw = args[key.rawValue], !(raw is NSNull) else { return fallback }
            // JSONSerialization 会把 true 桥接成整数 1。
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = raw as? Int else { throw FacetError("参数 \(key.rawValue) 必须是整数。") }
            return max(1, value)
        }
        switch tool {
        case .read:
            return try read(string(.filePath), offset: line(.offset, default: 1), limit: line(.limit, default: 2000))
        case .glob, .grep:
            let pattern = try string(.pattern)
            let regex = tool == .grep ? try NSRegularExpression(pattern: pattern) : nil
            let glob = regex == nil ? pattern : try string(.glob, default: "**")
            return try search(path: string(.path, default: "."), glob: glob, regex: regex)
        case .edit, .write:
            guard invocation.writable, invocation.output == .records else { throw FacetError.denied }
            let path = try string(.filePath)
            let file = try writableFile(path)
            let data: Data
            if tool == .edit {
                guard !file.createOnly else { throw FacetError.denied }
                let old = try string(.oldString)
                let source = try String(contentsOf: file.url, encoding: .utf8)
                guard !old.isEmpty, let range = source.range(of: old, options: .literal),
                      range == source.range(of: old, options: [.literal, .backwards])
                else { throw FacetError("old_string 必须恰好出现一次。") }
                data = try Data(source.replacingCharacters(in: range, with: string(.newString)).utf8)
            } else {
                data = try Data(string(.content).utf8)
                try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try run.checkCancellation()
            try data.write(to: file.url, options: file.createOnly ? .withoutOverwriting : .atomic)
            return "已写入 \(path)"
        case .webFetch:
            let address = try string(.url)
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
                  let host = url.host, !host.isEmpty else { throw FacetError("仅支持 HTTP 或 HTTPS 网址。") }
            guard let executable = RecordAgent.executable(named: "defuddle") else { throw FacetError("未安装 defuddle。") }
            let command = AgentCommand(name: "defuddle", arguments: ["parse", address, "--md"], request: "")
            var data = Data()
            try run.execute(command, executable: executable, in: workspace.root, timeout: 60) { data.append($0) }
            let text = String(decoding: data, as: UTF8.self)
            return text.count > 100_000 ? text.prefix(100_000) + "\n网页过长，已截断。" : text
        case .skill, .webSearch: throw FacetError.denied
        }
    }

    private func read(_ path: String, offset: Int, limit: Int) throws -> String {
        let file = try readable(path, skills: true)
        guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw FacetError.denied }
        let lines = try Markdown.lines(in: String(contentsOf: file, encoding: .utf8))
        var result = ""
        var next = offset, remaining = 40_000
        for line in lines.dropFirst(offset - 1).prefix(limit) {
            let length = line.count
            if length > remaining {
                if next == offset {
                    result = String(line.prefix(remaining)) + "\n本行过长，已截断。"
                    next += 1
                }
                break
            }
            if next > offset { result += "\n" }
            result += line
            remaining -= length + 1
            next += 1
        }
        // 最后一个换行符会留下空分段，单独续读它得不到内容。
        let lastLine = lines.count - (lines.last == "" ? 1 : 0)
        if next <= lastLine { result += "\n用 offset=\(next) 续读。" }
        return result
    }

    private func readable(_ path: String, skills: Bool = false) throws -> URL {
        guard !path.contains("\0"), !path.split(separator: "/").contains("..") else { throw FacetError.denied }
        if path == "." || path.isEmpty { return workspace.root }
        if path.hasPrefix("/") || path.hasPrefix("~/") {
            let url = URL(expandingTildeIn: path)
            if skills, [".agents", ".claude"].contains(where: { url.path.hasPrefix(NSHomeDirectory() + "/" + $0 + "/skills/") }) {
                return url
            }
            for root in [workspace.root] + workspace.libraries.map(\.root) {
                if url.path == root.path { return try root.checkedFile("") }
                if let relative = url.path(relativeTo: root) { return try root.checkedFile(relative) }
            }
            throw FacetError.denied
        }
        let relative = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        let local = try workspace.file(relative)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        for library in workspace.libraries {
            if relative == library.id { return try library.root.checkedFile("") }
            if library.contains(relative), let file = library.fileURL(for: relative).path(relativeTo: library.root) {
                return try library.root.checkedFile(file)
            }
        }
        return local
    }

    private func writableFile(_ path: String) throws -> (url: URL, createOnly: Bool) {
        let relative = path.hasPrefix("/") ? URL(fileURLWithPath: path).path(relativeTo: workspace.root) : path
        guard let relative, !path.contains("\0"), !path.split(separator: "/").contains(".."),
              !relative.lowercased().split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == Workspace.recordsDirectory })
        else { throw FacetError.denied }
        let url = try workspace.file(relative)
        guard url.pathExtension.lowercased() == "md", !["agents.md", "claude.md"].contains(url.lastPathComponent.lowercased()),
              url.matchesResolvedPath else { throw FacetError.denied }
        let libraries = workspace.writableLibraries.map(\.library).filter { url.path(relativeTo: $0.root) != nil }
        if libraries.contains(where: { $0.protectsRawFile(url) }) {
            return (url, url.lastPathComponent != "README.md")
        }
        guard libraries.contains(where: { $0.allowsEditing(url, workspace: workspace.root) }) else { throw FacetError.denied }
        return (url, false)
    }

    private func search(path: String, glob: String, regex: NSRegularExpression?) throws -> String {
        let root = try readable(path)
        let rule = Rule(include: [regex != nil && !glob.contains("/") ? "**/" + glob : glob])
        var results = [String]()
        enum Stop: Error { case full }
        let limit = 200
        func append(_ match: String) throws {
            guard results.count < limit else { throw Stop.full }
            results.append(match)
        }
        func visit(_ url: URL, _ relative: String) throws {
            try run.checkCancellation()
            guard rule.matches(relative) else { return }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { return }
            let file = url == root ? root : try root.checkedFile(relative)
            let label = file.path(relativeTo: workspace.root) ?? file.path
            if let regex {
                guard let text = try? String(contentsOf: file, encoding: .utf8), !text.contains("\0") else { return }
                for (i, line) in Markdown.lines(in: text).enumerated() {
                    guard regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil else { continue }
                    try append(String("\(label):\(i + 1):\(line.prefix(300))".prefix(300)))
                }
            } else {
                try append(label)
            }
        }
        do {
            if try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try root.forEachDescendant(keys: [.isRegularFileKey], visit)
            } else {
                try visit(root, root.lastPathComponent)
            }
        } catch Stop.full { results.append("仅显示前 \(limit) 条，请缩小范围。") }
        return results.isEmpty ? "没有匹配结果。" : results.joined(separator: "\n")
    }
}
