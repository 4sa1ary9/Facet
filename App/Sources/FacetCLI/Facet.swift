import ArgumentParser
import Foundation
import FacetCore

@main
struct Facet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "facet", abstract: "按范围检索本机 Markdown 知识库。",
        subcommands: [BuildIndex.self, Search.self, Read.self, Outline.self, Links.self, List.self, Today.self, MCPCommand.self]
    )
}

struct Location: ParsableArguments {
    @Option(help: "工作区目录") var workspace = "~/Documents/Vault"
    @Option(help: "索引数据库位置") var database: String?

    func open(scope: String? = nil) throws -> Index {
        func url(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return try Index(workspace: url(workspace), scope: scope, databaseURL: database.map(url))
    }
}

func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

struct BuildIndex: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "index", abstract: "增量更新索引。")
    @OptionGroup var location: Location
    func run() throws { print(try json(location.open().stats)) }
}

struct Source: ParsableArguments {
    @OptionGroup var location: Location
    @Option(help: "库 ID、库 ID:模式、库 ID:专题或工作区范围") var scope: String?
    func open() throws -> Index { try location.open(scope: scope) }
}

struct Filter: ParsableArguments {
    @Option(help: "库 ID") var library: String?
    @Option(help: "knowledge、paper、career 或清单模式") var mode: String?
}

struct Search: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "全文检索并返回原文片段。")
    @OptionGroup var source: Source
    @OptionGroup var filter: Filter
    @Argument var query: String
    @Option var limit = 10
    @Option(help: "限定目录或文件") var path: String?
    func run() throws {
        print(try json(source.open().search(query, limit: limit, library: filter.library, mode: filter.mode, path: path)))
    }
}

struct Read: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "分页读取文档、章节或块。")
    @OptionGroup var source: Source
    @Argument var path: String
    @Option var heading: String?
    @Option var block: String?
    @Option var offset = 0
    func run() throws { print(try json(source.open().read(path, heading: heading, block: block, offset: offset))) }
}

struct Outline: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "列出标题层级和块 ID。")
    @OptionGroup var source: Source
    @Argument var path: String
    func run() throws { print(try json(source.open().outline(path))) }
}

struct Links: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "列出范围内出链和反链。")
    @OptionGroup var source: Source
    @Argument var path: String
    func run() throws { print(try json(source.open().links(path))) }
}

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "列出库、文档、论文、概念页或卡片。")
    @OptionGroup var source: Source
    @OptionGroup var selection: Filter
    @Option(help: "libraries、documents、papers、wiki、cards") var filter = "libraries"
    func run() throws {
        print(try json(source.open().list(library: selection.library, mode: selection.mode, filter: filter)))
    }
}

struct Today: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "读取范围内今天的计划和勾选状态。")
    @OptionGroup var source: Source
    func run() throws { print(try json(source.open().today())) }
}
