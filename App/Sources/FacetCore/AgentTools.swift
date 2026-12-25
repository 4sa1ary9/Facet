import Foundation

struct AgentTools {
    let workspace: Workspace
    let preset: AgentPreset
    let writable: Bool
    let run: ProcessingRun

    func definitions(for agent: RecordAgent) -> [[String: Any]] {
        func function(_ name: String, _ description: String, _ required: [String], _ optional: [String] = []) -> [String: Any] {
            var properties = [String: [String: String]]()
            for key in required + optional {
                properties[key] = ["type": ["offset", "limit"].contains(key) ? "integer" : "string"]
            }
            let parameters: [String: Any] = ["type": "object", "properties": properties, "required": required]
            return ["type": "function", "name": name, "description": description, "parameters": parameters, "strict": false]
        }
        return preset.allowedTools(writable: writable).compactMap { name in
            switch name {
            case "Read": return function(name, "读取文本文件，offset 为起始行号（从 1 开始），limit 为行数。", ["file_path"], ["offset", "limit"])
            case "Glob": return function(name, "按通配符查找文件，** 匹配多级目录。", ["pattern"], ["path"])
            case "Grep": return function(name, "用正则表达式逐行检索文本，可用 glob 筛选文件。", ["pattern"], ["path", "glob"])
            case "Edit": return function(name, "替换 Markdown 文件中唯一匹配的文本。", ["file_path", "old_string", "new_string"])
            case "Write": return function(name, "写入 Markdown 文件，raw 资料只可新建。", ["file_path", "content"])
            case "WebFetch": return function(name, "用 defuddle 抓取网页并返回 Markdown。", ["url"])
            case "WebSearch":
                // shortcut: DeepSeek 仅 v4-pro 支持此搜索，待专用搜索可与函数工具共用时再适配。
                return ["type": agent == .openrouter ? "openrouter:web_search" : "web_search"]
            default: return nil
            }
        }
    }

    func execute(_ name: String, _ args: [String: Any]) throws -> String {
        try run.checkCancellation()
        guard preset.allowedTools(writable: writable).contains(name) else { throw FacetError.denied }
        func string(_ key: String) throws -> String {
            guard let value = args[key] as? String else { throw FacetError("缺少参数 \(key)。") }
            return value
        }
        switch name {
        case "Read":
            let file = try readable(string("file_path"), skills: true)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw FacetError.denied }
            let lines = try Markdown.lines(in: String(contentsOf: file, encoding: .utf8))
            let offset = max(1, args["offset"] as? Int ?? 1)
            let limit = max(1, args["limit"] as? Int ?? 2000)
            var result = ""
            var next = offset, remaining = 40_000
            for line in lines.dropFirst(offset - 1).prefix(limit) {
                let length = line.count
                if length > remaining {
                    if next == offset { return String(line.prefix(remaining)) + "\n本行过长，已截断。用 offset=\(next + 1) 续读。" }
                    break
                }
                if next > offset { result += "\n" }
                result += line
                remaining -= length + 1
                next += 1
            }
            if next <= lines.count { result += "\n用 offset=\(next) 续读。" }
            return result
        case "Glob", "Grep":
            let pattern = try string("pattern")
            let regex = name == "Grep" ? try NSRegularExpression(pattern: pattern) : nil
            let glob = regex == nil ? pattern : args["glob"] as? String ?? "**"
            return try search(path: args["path"] as? String ?? ".", glob: glob, regex: regex)
        case "Edit", "Write":
            guard writable, preset.output == .records else { throw FacetError.denied }
            let path = try string("file_path")
            let file = try writableFile(path)
            let data: Data
            if name == "Edit" {
                guard !file.createOnly else { throw FacetError.denied }
                let old = try string("old_string")
                let source = try String(contentsOf: file.url, encoding: .utf8)
                guard !old.isEmpty, let range = source.range(of: old, options: .literal),
                      range == source.range(of: old, options: [.literal, .backwards])
                else { throw FacetError("old_string 必须恰好出现一次。") }
                data = try Data(source.replacingCharacters(in: range, with: string("new_string")).utf8)
            } else {
                data = try Data(string("content").utf8)
                try FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try run.checkCancellation()
            try data.write(to: file.url, options: file.createOnly ? .withoutOverwriting : .atomic)
            return "已写入 \(path)"
        case "WebFetch":
            let address = try string("url")
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
                  let host = url.host, !host.isEmpty else { throw FacetError("仅支持 HTTP 或 HTTPS 网址。") }
            guard let executable = RecordAgent.executable(named: "defuddle") else { throw FacetError("未安装 defuddle。") }
            let command = AgentCommand(name: "defuddle", arguments: ["parse", address, "--md"], request: "")
            var data = Data()
            try run.execute(command, executable: executable, in: workspace.root, timeout: 60) { data.append($0) }
            let text = String(decoding: data, as: UTF8.self)
            return text.count > 100_000 ? text.prefix(100_000) + "\n网页过长，已截断。" : text
        default: throw FacetError.denied
        }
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
              !relative.lowercased().split(separator: "/").contains(where: { $0.hasPrefix(".") || $0 == "records" })
        else { throw FacetError.denied }
        let url = try workspace.file(relative)
        guard url.pathExtension.lowercased() == "md", !["agents.md", "claude.md"].contains(url.lastPathComponent.lowercased()),
              url.matchesResolvedPath else { throw FacetError.denied }
        let libraries = workspace.writableLibraries.map(\.library).filter { url.path(relativeTo: $0.root) != nil }
        if libraries.contains(where: { library in
            library.rawDirectories.contains { url.path.lowercased().hasPrefix($0.path.lowercased() + "/") }
        }) {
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
                    results.append(String("\(label):\(i + 1):\(line.prefix(300))".prefix(300)))
                    if results.count == 200 { throw Stop.full }
                }
            } else {
                results.append(label)
                if results.count == 200 { throw Stop.full }
            }
        }
        do {
            if try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try root.forEachDescendant(keys: [.isRegularFileKey], visit)
            } else {
                try visit(root, root.lastPathComponent)
            }
        } catch Stop.full { results.append("仅显示前 200 条，请缩小范围。") }
        return results.isEmpty ? "没有匹配结果。" : results.joined(separator: "\n")
    }
}
