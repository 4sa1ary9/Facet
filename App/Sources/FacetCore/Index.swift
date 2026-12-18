import Foundation
import GRDB
import NaturalLanguage

struct Document: Sendable {
    let rowID: Int64
    let bytes: Int
    let library: Library
    let relative: String
    let note: Note
    var path: String { library.id + "/" + relative }
    var url: URL { library.root.appendingPathComponent(relative) }
}

public struct IndexStats: Encodable, Sendable {
    var files = 0
    var updated = 0
    var removed = 0
}

struct Tokenizer {
    private let tokenizer = NLTokenizer(unit: .word)
    private static let runs = try! NSRegularExpression(pattern: #"(\p{Han}+)|[[\p{L}\p{N}]&&[^\p{Han}]]+"#)

    init() {
        tokenizer.setLanguage(.simplifiedChinese)
    }

    func words(_ text: String) -> [String] {
        // 中英混排时 NLTokenizer 会漏掉括号或日期前的中文词，按文字类型分段。
        var result: [String] = []
        let source = text as NSString
        for match in Self.runs.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let run = source.substring(with: match.range)
            if match.range(at: 1).location == NSNotFound {
                result.append(run)
            } else {
                tokenizer.string = run
                tokenizer.enumerateTokens(in: run.startIndex..<run.endIndex) { range, _ in
                    result.append(String(run[range]))
                    return true
                }
            }
        }
        return result
    }
}

public struct Index: Sendable {
    let database: DatabasePool
    private(set) var documents: [String: Document] = [:]
    package let libraries: [Library]
    let rules: [String: [Rule]]
    let workspace: Workspace
    var graph = LinkGraph()
    var connections = [String: Connections]()
    var diagnostics = LinkCheck()
    var planDirectory: URL { workspace.planDirectory }
    public private(set) var stats = IndexStats()

    public init(workspace url: URL, scope: String? = nil, databaseURL: URL? = nil) throws {
        try self.init(workspace: url, scope: scope, databaseURL: databaseURL, reusing: nil)
    }

    package init(workspace url: URL, scope: String? = nil, databaseURL: URL? = nil, reusing previous: Index?) throws {
        let workspace = try Workspace(url)
        let rules = try workspace.select(scope)
        self.rules = rules
        libraries = workspace.libraries.filter { rules[$0.id] != nil }
        self.workspace = workspace
        let file = databaseURL ?? URL.applicationSupportDirectory.appendingPathComponent("Facet/index.sqlite")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.busyMode = .timeout(30)
        database = try DatabasePool(path: file.path, configuration: config)
        try database.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS document (
                  id INTEGER PRIMARY KEY AUTOINCREMENT, root TEXT NOT NULL, path TEXT NOT NULL,
                  modified REAL NOT NULL, size INTEGER NOT NULL, metadata BLOB NOT NULL, UNIQUE(root,path)
                );
                CREATE TABLE IF NOT EXISTS chunk (
                  id INTEGER PRIMARY KEY, document INTEGER NOT NULL REFERENCES document(id) ON DELETE CASCADE,
                  heading TEXT NOT NULL, line INTEGER, block TEXT, body TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS by_document ON chunk(document);
                CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(title, section, body, tokenize='unicode61');
                CREATE TRIGGER IF NOT EXISTS remove_chunk AFTER DELETE ON chunk BEGIN
                  DELETE FROM search WHERE rowid = old.id;
                END;
                """)
            if try Int.fetchOne(db, sql: "PRAGMA user_version") != 2 {
                // 旧版链接没有原文位置，且缺少 frontmatter 与 Markdown 链接。
                try db.execute(sql: "DELETE FROM document; PRAGMA user_version = 2")
            }
            if try !db.columns(in: "chunk").contains(where: { $0.name == "line" }) {
                // 旧分块没有小节位置，也未索引决策字段，按文件重建。
                try db.execute(sql: "ALTER TABLE chunk ADD COLUMN line INTEGER; DELETE FROM document")
            }
        }
        if let previous, previous.database.path == file.path {
            documents = previous.documents
        }
        try refresh()
    }

    public mutating func refresh() throws {
        var assets = [String: String]()
        var docs = [String: Document]()
        var stats = IndexStats()
        try database.write { db in
            let tokenizer = Tokenizer()
            let insert = try db.makeStatement(sql: "INSERT INTO chunk(document,heading,line,block,body) VALUES (?,?,?,?,?)")
            let index = try db.makeStatement(sql: "INSERT INTO search(rowid,title,section,body) VALUES (?,?,?,?)")
            for library in libraries {
                let root = library.root.path
                var existing = [String: Row]()
                for row in try Row.fetchAll(db, sql: "SELECT * FROM document WHERE root=?", arguments: [root]) {
                    existing[row["path"]] = row
                }
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
                var failure: Error?
                guard let files = FileManager.default.enumerator(at: library.root, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                        failure = error
                        return false
                    }) else { throw FacetError("无法读取库“\(library.id)”的目录，请检查文件夹是否存在及访问权限。") }
                for case let url as URL in files {
                    let relative = url.pathComponents.suffix(files.level).joined(separator: "/")
                    if url.pathExtension.lowercased() != "md" {
                        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                        guard info.isRegularFile == true || info.isSymbolicLink == true,
                              rules[library.id]!.contains(where: { $0.matches(relative) }) else { continue }
                        var actual = relative
                        if info.isSymbolicLink == true {
                            let asset = url.resolvingSymlinksInPath()
                            guard asset.path.hasPrefix(root + "/"),
                                  (try? asset.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                                  asset.pathExtension.lowercased() != "md" else { continue }
                            actual = String(asset.path.dropFirst(root.count + 1))
                            guard !actual.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                                  rules[library.id]!.contains(where: { $0.matches(actual) }) else { continue }
                        }
                        assets[library.id + "/" + relative] = library.id + "/" + actual
                        continue
                    }
                    let info = try url.resourceValues(forKeys: keys)
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          let date = info.contentModificationDate?.timeIntervalSince1970, let size = info.fileSize else { continue }
                    let old = existing.removeValue(forKey: relative)
                    guard rules[library.id]!.contains(where: { $0.matches(relative) }) else { continue }
                    let note: Note
                    let rowID: Int64
                    if let old, old["modified"] as Double == date, old["size"] as Int == size {
                        rowID = old["id"]
                        // 其他客户端也能更新索引，INSERT OR REPLACE 会分配新行号。
                        if let cached = documents[library.id + "/" + relative], cached.rowID == rowID,
                           cached.library.root == library.root {
                            note = cached.note
                        } else {
                            note = try JSONDecoder().decode(Note.self, from: old["metadata"] as Data)
                        }
                    } else {
                        let filename = url.deletingPathExtension().lastPathComponent
                        let markdown = Markdown(try String(contentsOf: url, encoding: .utf8), filename: filename,
                                                record: library.root.lastPathComponent == "records")
                        note = markdown.note
                        try db.execute(sql: """
                            INSERT OR REPLACE INTO document(root,path,modified,size,metadata) VALUES (?,?,?,?,?)
                            """, arguments: [root, relative, date, size, try JSONEncoder().encode(note)])
                        rowID = db.lastInsertedRowID
                        let title = ([note.title, filename] + note.aliases).flatMap(tokenizer.words).joined(separator: " ")
                        try autoreleasepool {
                            try markdown.chunks { section, block, body in
                                let path = section?.path ?? []
                                let heading = path.joined(separator: " › ")
                                try insert.execute(arguments: [rowID, heading, section?.line, block, body])
                                try index.execute(arguments: [db.lastInsertedRowID, title,
                                    path.flatMap(tokenizer.words).joined(separator: " "), tokenizer.words(body).joined(separator: " ")])
                            }
                        }
                        stats.updated += 1
                    }
                    let doc = Document(rowID: rowID, bytes: size, library: library, relative: relative, note: note)
                    docs[doc.path] = doc
                }
                if let failure { throw failure }
                for row in existing.values {
                    try db.execute(sql: "DELETE FROM document WHERE id=?", arguments: [row["id"] as Int64])
                    stats.removed += 1
                }
            }
        }
        stats.files = docs.count
        self.stats = stats
        documents = docs
        graph.rules = rules
        graph.notes = docs.mapValues(\.note)
        graph.assets = assets
        for library in workspace.libraries {
            graph.folders[library.id] = library.root.path.hasPrefix(workspace.root.path + "/")
                ? String(library.root.path.dropFirst(workspace.root.path.count + 1)) : library.root.path
        }
        rebuildLinks()
    }
}
