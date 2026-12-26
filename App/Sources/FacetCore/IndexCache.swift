import Foundation
private import GRDB
private import NaturalLanguage

struct Document: Sendable {
    fileprivate let rowID: Int64
    let bytes: Int
    let library: Library
    let relative: String
    let note: Note
    var path: String { library.id + "/" + relative }
    var url: URL { library.root.appendingPathComponent(relative) }
}

private struct Tokenizer {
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

struct IndexCache: Sendable {
    static let defaultURL = URL.applicationSupportDirectory.appendingPathComponent("Facet/index.sqlite")
    let url: URL
    private let database: DatabasePool
    private let fileID: (dev_t, ino_t)

    // 同一路径重建 SQLite 后，行号会从头分配，旧连接也仍可能指向已移走的文件。
    func canReuse(at file: URL) -> Bool {
        var info = stat()
        return file.path == url.path && stat(file.path, &info) == 0 && fileID == (info.st_dev, info.st_ino)
    }

    init(_ file: URL) throws {
        url = file
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var config = Configuration()
        config.busyMode = .timeout(30)
        database = try DatabasePool(path: file.path, configuration: config)
        var info = stat()
        guard stat(file.path, &info) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: file.path])
        }
        fileID = (info.st_dev, info.st_ino)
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
            if try Int.fetchOne(db, sql: "PRAGMA user_version") != 3 {
                // 旧索引会把引用块里的围栏代码记成链接和卡片。
                try db.execute(sql: "DELETE FROM document; PRAGMA user_version = 3")
            }
            if try !db.columns(in: "chunk").contains(where: { $0.name == "line" }) {
                // 旧分块没有小节位置，也未索引决策字段，按文件重建。
                try db.execute(sql: "ALTER TABLE chunk ADD COLUMN line INTEGER; DELETE FROM document")
            }
        }
    }

    func scan(_ selection: [(Library, Rule)], previous: [String: Document]) throws
        -> (documents: [String: Document], assets: [String: String], stats: IndexStats) {
        var assets = [String: String]()
        var docs = [String: Document]()
        var stats = IndexStats()
        try database.write { db in
            let tokenizer = Tokenizer()
            let insert = try db.makeStatement(sql: "INSERT INTO chunk(document,heading,line,block,body) VALUES (?,?,?,?,?)")
            let index = try db.makeStatement(sql: "INSERT INTO search(rowid,title,section,body) VALUES (?,?,?,?)")

            func store(_ url: URL, in library: Library, path relative: String, date: Double, size: Int) throws -> (Int64, Note) {
                let filename = url.deletingPathExtension().lastPathComponent
                // 同一物理库在不同工作区共享索引，字段解析不依赖库 ID 或召回权限。
                let markdown = Markdown(try String(contentsOf: url, encoding: .utf8), filename: filename,
                                        record: library.root.lastPathComponent == Workspace.recordsDirectory)
                let note = markdown.note
                try db.execute(sql: """
                    INSERT OR REPLACE INTO document(root,path,modified,size,metadata) VALUES (?,?,?,?,?)
                    """, arguments: [library.root.path, relative, date, size, try JSONEncoder().encode(note)])
                let rowID = db.lastInsertedRowID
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
                return (rowID, note)
            }

            for (library, rule) in selection {
                let root = library.root.path
                var existing = [String: Row]()
                for row in try Row.fetchAll(db, sql: "SELECT * FROM document WHERE root=?", arguments: [root]) {
                    existing[row["path"]] = row
                }
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
                try library.root.forEachDescendant(keys: keys) { url, relative in
                    if url.pathExtension.lowercased() != "md" {
                        if let target = try library.asset(url, relative: relative, rule: rule) {
                            assets[library.id + "/" + relative] = library.id + "/" + target
                        }
                        return
                    }
                    let info = try url.resourceValues(forKeys: keys)
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          let date = info.contentModificationDate?.timeIntervalSince1970, let size = info.fileSize else { return }
                    let old = existing.removeValue(forKey: relative)
                    guard rule.matches(relative) else { return }
                    let note: Note
                    let rowID: Int64
                    if let old, old["modified"] as Double == date, old["size"] as Int == size {
                        rowID = old["id"]
                        // 其他客户端也能更新索引，INSERT OR REPLACE 会分配新行号。
                        if let cached = previous[library.id + "/" + relative], cached.rowID == rowID,
                           cached.library.root == library.root {
                            note = cached.note
                        } else {
                            note = try JSONDecoder().decode(Note.self, from: old["metadata"] as Data)
                        }
                    } else {
                        (rowID, note) = try store(url, in: library, path: relative, date: date, size: size)
                        stats.updated += 1
                    }
                    let doc = Document(rowID: rowID, bytes: size, library: library, relative: relative, note: note)
                    docs[doc.path] = doc
                }
                for row in existing.values {
                    try db.execute(sql: "DELETE FROM document WHERE id=?", arguments: [row["id"] as Int64])
                    stats.removed += 1
                }
            }
        }
        stats.files = docs.count
        return (docs, assets, stats)
    }

    enum Ranking { case search, document, body, decisions }

    func ranked(_ query: String, limit: Int, allowed: [Document], mode: Ranking) throws -> [Hit] {
        let range = QueryLimits.range
        guard range.contains(limit) else { throw FacetError("limit 必须介于 \(range.lowerBound) 到 \(range.upperBound) 之间。") }
        let terms = Tokenizer().words(query)
        guard !terms.isEmpty else { throw FacetError("query 不能为空，请输入有效检索词。") }
        guard !allowed.isEmpty else { return [] }
        let quoted = terms.map { "\"\($0)\"" }
        let matches = mode == .document || terms.count == 1 ? [quoted.joined(separator: " OR ")]
            : [quoted.joined(separator: " AND "), quoted.joined(separator: " OR ")]
        var byRoot: [String: [String: Document]] = [:]
        for doc in allowed { byRoot[doc.library.root.path, default: [:]][doc.relative] = doc }

        return try database.read { db in
            var chosen: [(Document, Row)] = []
            var seen = Set<Int64>()
            var counts: [String: Int] = [:]
            for match in matches where chosen.count < limit {
                // 标题和别名被写入每个分块，工作台的全文结果必须能定位到正文。
                let expression = mode == .body ? "body : (\(match))" : match
                let exactFirst = mode == .body ? "instr(lower(c.body), lower(?)) > 0 DESC," : ""
                let arguments: StatementArguments = mode == .body ? [expression, query, query] : [expression, query]
                let rows = try Row.fetchCursor(db, sql: """
                    SELECT d.root, d.path, c.* FROM search JOIN chunk c ON c.id = search.rowid
                    JOIN document d ON d.id = c.document WHERE search MATCH ?
                    ORDER BY \(exactFirst) bm25(search, 3, 2, 1) * CASE
                        WHEN instr(c.heading, '关联索引') THEN 0.8
                        WHEN instr(lower(c.body), lower(?)) THEN 1.06
                        ELSE 1 END, c.id
                    """, arguments: arguments)
                var extra: [(Document, Row)] = []
                while let row = try rows.next() {
                    guard let doc = byRoot[row["root"] as String]?[row["path"] as String],
                          seen.insert(row["id"]).inserted else { continue }
                    if mode == .decisions && counts[doc.path] != nil { continue }
                    if mode == .document || counts[doc.path, default: 0] < 2 {
                        chosen.append((doc, row.copy()))
                        counts[doc.path, default: 0] += 1
                        if chosen.count == limit { break }
                    } else if extra.count < limit {
                        extra.append((doc, row.copy()))
                    }
                }
                chosen += extra.prefix(limit - chosen.count)
            }
            // 连接池可能在重建后才打开读连接。文件或文档被替换时，在同一事务内重读标题。
            let sameFile = canReuse(at: url)
            var updatedTitles = [Int64: String]()
            return try chosen.map { doc, row in
                let id: Int64 = row["document"]
                if !sameFile || id != doc.rowID, updatedTitles[id] == nil {
                    guard let data = try Data.fetchOne(db, sql: "SELECT metadata FROM document WHERE id=?", arguments: [id]) else {
                        throw FacetError("无法读取检索结果的文档信息，请刷新索引。")
                    }
                    updatedTitles[id] = try JSONDecoder().decode(Note.self, from: data).title
                }
                let body = (row["body"] as String).trimmingCharacters(in: .whitespacesAndNewlines)
                let at = body.range(of: query, options: .caseInsensitive)?.lowerBound
                    ?? terms.compactMap { body.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
                    ?? body.startIndex
                let start = body.index(at, offsetBy: mode == .body ? -22 : -64, limitedBy: body.startIndex) ?? body.startIndex
                return Hit(library: doc.library.id, path: doc.path, title: updatedTitles[id] ?? doc.note.title,
                           heading: row["heading"], line: row["line"], block: row["block"], snippet: String(body[start...].prefix(320)))
            }
        }
    }
}

private extension Library {
    func asset(_ url: URL, relative: String, rule: Rule) throws -> String? {
        guard rule.matches(relative) else { return nil }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isSymbolicLink == true else { return info.isRegularFile == true ? relative : nil }
        let asset = url.resolvingSymlinksInPath()
        guard let path = asset.path(relativeTo: root), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }),
              asset.pathExtension.lowercased() != "md", rule.matches(path),
              (try? asset.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return path
    }
}
