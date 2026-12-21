import Foundation

public struct IndexStats: Encodable, Sendable {
    var files = 0
    var updated = 0
    var removed = 0
}

public struct Index: Sendable {
    package let workspace: Workspace
    let rules: [String: Rule]
    let cache: IndexCache
    let documents: [String: Document]
    let graph: LinkGraph
    let connections: [String: Connections]
    let diagnostics: LinkCheck
    package let libraries: [Library]
    public let stats: IndexStats

    public init(workspace url: URL, scope: String? = nil, databaseURL: URL? = nil) throws {
        try self.init(workspace: url, scope: scope, databaseURL: databaseURL, reusing: nil)
    }

    package init(workspace url: URL, scope: String? = nil, databaseURL: URL? = nil, reusing previous: Index?) throws {
        let workspace = try Workspace(url)
        let rules = try workspace.select(scope)
        let cache = try IndexCache(databaseURL)
        let prior = previous.flatMap { $0.cache.path == cache.path ? $0.documents : nil }
        try self.init(workspace: workspace, rules: rules, cache: cache, previous: prior ?? [:])
    }

    private init(workspace: Workspace, rules: [String: Rule], cache: IndexCache, previous: [String: Document]) throws {
        self.workspace = workspace
        self.rules = rules
        self.cache = cache
        let selection = workspace.libraries.compactMap { library in rules[library.id].map { (library, $0) } }
        libraries = selection.map(\.0)
        let scan = try cache.scan(selection, previous: previous)
        documents = scan.documents
        stats = scan.stats
        let folders = Dictionary(uniqueKeysWithValues: workspace.libraries.map {
            ($0.id, $0.root.path(relativeTo: workspace.root) ?? $0.root.path)
        })
        graph = LinkGraph(folders: folders, rules: rules, notes: documents.mapValues(\.note), assets: scan.assets)
        (connections, diagnostics) = graph.analyze()
    }

    public mutating func refresh() throws {
        // MCP 刷新磁盘内容，但服务启动时选定的库和范围必须保持不变。
        self = try Index(workspace: workspace, rules: rules, cache: cache, previous: documents)
    }
}
