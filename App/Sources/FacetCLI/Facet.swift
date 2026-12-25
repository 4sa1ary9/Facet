import ArgumentParser
import Foundation
import FacetCore

@main
struct Facet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "facet", abstract: "按范围索引与检索本机 Markdown 知识库，并处理记录库中的到期投递。",
        subcommands: [BuildIndex.self, Search.self, Read.self, Outline.self, Links.self, Check.self, Move.self, List.self, Today.self, Recall.self, ProcessRecords.self, MCPCommand.self]
    )
}

struct WorkspaceOption: ParsableArguments {
    @Option(help: "工作区根目录") var workspace = Workspace.defaultPath
    var url: URL { URL(expandingTildeIn: workspace) }
}

struct Location: ParsableArguments {
    @OptionGroup var root: WorkspaceOption
    @Option(help: "自定义 SQLite 索引文件路径（默认位于 Application Support）") var database: String?

    func open(scope: String? = nil) throws -> Index {
        try Index(workspace: root.url, scope: scope, databaseURL: database.map(URL.init(expandingTildeIn:)))
    }
}

func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

struct BuildIndex: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "index", abstract: "扫描工作区并增量更新全文索引。")
    @OptionGroup var location: Location
    func run() throws { print(try json(location.open().stats)) }
}

struct Source: ParsableArguments {
    @OptionGroup var location: Location
    @Option(help: "限定库 ID、库 ID:模式、库 ID:专题，或 workspace.json 中的命名范围") var scope: String?
    func open() throws -> Index { try location.open(scope: scope) }
}

struct Filter: ParsableArguments {
    @Option(help: "仅限指定库 ID") var library: String?
    @Option(help: "仅限指定模式（knowledge、paper、career 或 facet.yaml 自定义模式）") var mode: String?
}

struct Search: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "全文检索并返回匹配片段。")
    @OptionGroup var source: Source
    @OptionGroup var filter: Filter
    @Argument(help: "中英文检索关键词") var query: String
    @Option(help: "返回条数上限（\(QueryLimits.range.lowerBound)–\(QueryLimits.range.upperBound)）") var limit = QueryLimits.defaultLimit
    @Option(help: "仅在指定目录或文档内检索") var path: String?
    func run() throws {
        print(try json(source.open().search(query, limit: limit, library: filter.library, mode: filter.mode, path: path)))
    }
}

struct Read: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "读取整篇文档、指定章节或块（每页最多 \(QueryLimits.pageSize) 字符）。")
    @OptionGroup var source: Source
    @Argument(help: "文档路径（库ID/相对路径.md）") var path: String
    @Option(help: "章节标题或完整路径（一级 › 二级 或 一级 > 二级），与 --block 互斥") var heading: String?
    @Option(help: "小节起始行（从 0 开始），同名时用 search 或 outline 返回的 line") var line: Int?
    @Option(help: "块 ID，可省略 ^，与 --heading、--line 互斥") var block: String?
    @Option(help: "分页起始字符偏移，传上次返回的 nextOffset") var offset = 0
    func run() throws { print(try json(source.open().read(path, heading: heading, line: line, block: block, offset: offset))) }
}

struct Outline: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "列出标题层级和块 ID。")
    @OptionGroup var source: Source
    @Argument(help: "文档路径（库ID/相对路径.md）") var path: String
    func run() throws { print(try json(source.open().outline(path))) }
}

struct Links: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "列出范围内出链和反链。")
    @OptionGroup var source: Source
    @Argument(help: "文档路径（库ID/相对路径.md）") var path: String
    func run() throws { print(try json(source.open().links(path))) }
}

struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "检查断链、歧义和缺失的标题或块。")
    @OptionGroup var source: Source
    func run() throws { print(try json(source.open().check())) }
}

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "列出库、文档、论文、概念页或卡片。")
    @OptionGroup var source: Source
    @OptionGroup var selection: Filter
    @Option(help: "过滤类别可选 \(Index.filterNames.joined(separator: "、"))") var filter = Index.defaultFilter
    func run() throws {
        print(try json(source.open().list(library: selection.library, mode: selection.mode, filter: filter)))
    }
}

struct Today: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "读取当前范围内的今日学习计划与完成状态。")
    @OptionGroup var source: Source
    func run() throws { print(try json(source.open().today())) }
}

struct Recall: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "在当前范围的决策记录中全文检索，返回决定、理由、备选方案与最新复查结果。")
    @OptionGroup var source: Source
    @Argument(help: "中英文检索关键词（匹配决定、理由、备选方案与正文）") var query: String
    @Option(help: "返回决策条数上限（\(QueryLimits.range.lowerBound)–\(QueryLimits.range.upperBound)）") var limit = QueryLimits.defaultLimit
    func run() throws { print(try json(source.open().recall(query, limit: limit))) }
}

struct ProcessRecords: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "process", abstract: "按计划时间逐条处理记录库中的到期投递。")
    @OptionGroup var root: WorkspaceOption
    private static let agents = RecordAgent.local.map(\.rawValue).joined(separator: "、")
    @Option(help: "本机 Agent（\(ProcessRecords.agents)）") var agent = RecordAgent.claude.rawValue
    @Option(help: "模型 ID，留空使用 CLI 默认值") var model = ""
    @Flag(help: "仅列出待处理记录（含未到期），不实际执行") var list = false

    func run() throws {
        guard let agent = RecordAgent(rawValue: agent), RecordAgent.local.contains(agent) else {
            throw ValidationError("无效的 --agent 值“\(self.agent)”，仅支持 \(Self.agents)。")
        }
        let run = ProcessingRun()
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { run.cancel() }
            source.resume()
            return source
        }
        defer { signals.forEach { $0.cancel() } }
        let hints = try run.process(Workspace(root.url), selection: .init(agent, model: model), list: list) { result in
            try FileHandle.standardOutput.write(contentsOf: Data((try json(result) + "\n").utf8))
        }
        for hint in hints { try FileHandle.standardError.write(contentsOf: Data((hint + "\n").utf8)) }
    }
}

struct Move: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "mv", abstract: "预演移动和链接改写，指定 --apply 才执行。")
    @OptionGroup var location: Location
    @Argument(help: "工作区相对路径：源 目标") var paths: [String] = []
    @Option(help: "每行一对以制表符分隔的源和目标路径") var plan: String?
    @Flag(help: "自检通过后执行移动和改写") var apply = false

    func run() throws {
        let moves: [(String, String)]
        if let plan, paths.isEmpty {
            let text = try String(contentsOf: URL(expandingTildeIn: plan), encoding: .utf8)
            moves = try text.split(whereSeparator: \.isNewline).map { row in
                let fields = row.components(separatedBy: "\t")
                guard fields.count == 2 else { throw ValidationError("需要以制表符分隔源和目标：\(row)") }
                return (fields[0], fields[1])
            }
        } else if plan == nil, paths.count == 2 {
            moves = [(paths[0], paths[1])]
        } else {
            throw ValidationError("请指定源和目标，或单独使用 --plan 文件。")
        }
        print(try json(location.open().move(moves, apply: apply)))
    }
}
