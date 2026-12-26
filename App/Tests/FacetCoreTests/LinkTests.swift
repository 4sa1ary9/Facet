import Foundation
import Testing
@testable import FacetCore

private let tool = "agent/wiki/工具.md"
private let model = "llm/wiki/模型 A.md"

struct LinkTests {
    @Test func recordLinksFollowVisibleLibraryOrder() throws {
        try withWorkspace { root, db in
            let config = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            let parent = #"{"path":"agent"}"#
            let child = #"{"path":"agent/wiki","id":"topics"}"#
            let source = "records/2026/12/入口.md"
            let link = "[[agent/wiki/工具#工具]]"
            let embed = "![[agent/wiki/图.png]]"
            try Data((link + "\n" + embed).utf8).write(to: root.appendingPathComponent(source))
            try Data().write(to: root.appendingPathComponent("agent/wiki/图.png"))
            try Data("facet: 1\nscopes:\n  markdown: {include: ['wiki/*.md']}\n".utf8)
                .write(to: root.appendingPathComponent("agent/facet.yaml"))

            func index(_ libraries: [String], scope: String? = nil) throws -> Index {
                try """
                {"libraries":[{"path":"records"},\(libraries.joined(separator: ","))],
                 "scopes":{"child":["records","topics"],"parent":["records","agent"],
                           "mixed":["records","agent:markdown","topics"]}}
                """.write(to: config, atomically: true, encoding: .utf8)
                return try Index(workspace: root, scope: scope, databaseURL: db)
            }
            let nested = "topics/工具.md"
            #expect(try index([parent, child]).resolve(link, from: source).path == tool)
            #expect(try index([child, parent]).resolve(link, from: source).path == nested)
            let scoped = try index([parent, child], scope: "child")
            #expect(try scoped.resolve(link, from: source).path == nested)
            #expect(try scoped.links(nested).incoming.contains { $0.path == source })
            #expect(try scoped.resolve("[[agent/索引]]", from: source).status == .outOfScope)
            #expect(try index([child, parent], scope: "parent").resolve(link, from: source).path == tool)
            #expect(try index([child, parent], scope: "records").resolve(link, from: source).status == .outOfScope)
            let mixed = try index([parent, child], scope: "mixed")
            #expect(try mixed.resolve(link, from: source).path == tool)
            #expect(try mixed.resolve(embed, from: source).path == "topics/图.png")
            #expect(try mixed.resolve("[[agent/wiki/缺页]]", from: source).status == .broken)
        }
    }

    @Test func recordsOnlyAllowResultLinkRewrites() throws {
        try withWorkspace { root, db in
            let path = "records/2026/12/入口.md"
            let file = root.appendingPathComponent(path)
            let link = "[[llm/wiki/模型 A]]"
            let moves = [(model, "agent/wiki/目标.md")]
            for text in [
                "---\ntitle: \"\(link)\"\nresult: \"\(link)\"\n---\n",
                "---\nresult: \"\(link)\"\n---\n正文 \(link)",
                "---\nmetadata:\n  result: \"\(link)\"\n---\n",
                "---\nresult: \"已处理\" # \(link)\n---\n"
            ] {
                try Data(text.utf8).write(to: file)
                let index = try Index(workspace: root, databaseURL: db)
                #expect(throws: FacetError.self) { try index.move(moves) }
                #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
                #expect(try Data(contentsOf: file) == Data(text.utf8))
                #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(model).path))
            }
            let text = "---\r\nresult: \"\(link)\"\r\n---\r\n记录正文 [[@cv-crack/wiki/segmentation/骨架化]]"
            try Data(text.utf8).write(to: file)
            let raw = root.appendingPathComponent("agent/raw/摘录.md")
            try FileManager.default.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
            let excerpt = "原始摘录\r\n[[@llm/wiki/模型 A#核心理解|来源]]\r\n"
            try Data(excerpt.utf8).write(to: raw)
            let valid = try Index(workspace: root, databaseURL: db)
            #expect(throws: FacetError.self) { try valid.move([(path, "llm/导出.md")]) }
            #expect(throws: FacetError.self) { try valid.move([(model, "records/导入.md")]) }
            #expect(try valid.move(moves).byLibrary["records"]?.rewrittenLinks == 1)
            let attachment = root.appendingPathComponent("records/2026/12/20261215-213000-bridge/原件.md")
            try FileManager.default.createDirectory(at: attachment.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: attachment)
            let index = try Index(workspace: root, databaseURL: db)
            #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
            #expect(try Data(contentsOf: attachment) == Data(text.utf8))
            #expect(try Data(contentsOf: file) == Data(text.utf8))
            #expect(try Data(contentsOf: raw) == Data(excerpt.utf8))
            try FileManager.default.removeItem(at: attachment)
            #expect(try valid.move(moves + [("computer-vision", "vision")], apply: true).applied)
            #expect(try Data(contentsOf: file) == Data(text.replacing(link, with: "[[agent/wiki/目标]]").utf8))
            #expect(try Data(contentsOf: raw) == Data(excerpt.replacing("@llm/wiki/模型 A", with: "wiki/目标").utf8))
        }
    }

    @Test func calloutExamplesStayLiteralOnMove() throws {
        try withWorkspace { root, db in
            let path = "agent/示例.md"
            let file = root.appendingPathComponent(path)
            let example = """
            > [!example] 双链示例
            > ```md
            > [[@llm/notes/资料]] ^q-ignore
            > ```
            >> ~~~
            >> [[@llm/notes/资料]]
            >> ~~~
            """
            let actual = "> 📝 [[@llm/notes/资料|阅读]]"
            let tail = "\n> ```\n> [[@llm/notes/资料]]\n"
            let text = example + "\n" + actual + tail + "[[@llm/notes/资料]]"
            try Data(text.utf8).write(to: file)
            let index = try Index(workspace: root, databaseURL: db)
            #expect(try index.links(path).outgoing.count == 2)
            #expect(index.documents[path]?.cards.isEmpty == true)
            #expect(!index.draftReferences(example, from: path, target: "llm/notes"))
            #expect(index.draftReferences(actual, from: path, target: "llm/notes"))
            let moves = [("llm/notes/资料.md", "llm/notes/新资料.md")]
            #expect(throws: FacetError.self) { try index.move(moves, apply: true, protecting: [path]) }
            #expect(throws: FacetError.self) { try index.move([("llm/notes", "llm/改名")], protecting: ["llm/notes/资料.md"]) }
            #expect(try index.move(moves, apply: true, protecting: [tool]).applied)
            let expected = example + "\n> 📝 [[@llm/notes/新资料|阅读]]" + tail + "[[@llm/notes/新资料]]"
            #expect(try Data(contentsOf: file) == Data(expected.utf8))
        }
    }

    @Test func copiedCardsHaveIndependentIDs() throws {
        try withWorkspace { root, db in
            let library = try #require(Workspace(root).libraries.first { $0.id == "llm" })
            let id = "id: example\r\n"
            let text = "---\r\n" + id + "source:\r\n  id: nested\r\n---\r\n正文\r\nid: example\r\n"
            let original = Data(text.utf8)
            let copy = try Markdown.copyData(original, in: library, relative: "wiki/副本.md")
            #expect(Markdown.hasStableID(original) && !Markdown.hasStableID(copy))
            #expect(copy == Data("---\r\nsource:\r\n  id: nested\r\n---\r\n正文\r\nid: example\r\n".utf8))
            #expect(try Markdown.copyData(original, in: library, relative: "notes/副本.md") == original)
            #expect(throws: FacetError.self) {
                try Markdown.copyData(Data("---\nid: |\n  a\n---\n正文".utf8), in: library, relative: "wiki/副本.md")
            }
            let primary = root.appendingPathComponent("llm/wiki/原件.md")
            let duplicate = root.appendingPathComponent("llm/wiki/副本.md")
            try original.write(to: primary)
            let workspace = try Workspace(root)
            let independent = try workspace.duplicateNote(primary, in: library, name: "独立学习", original: original)
            #expect(try Data(contentsOf: independent) == copy)
            _ = try workspace.saveDraftCopy(original, to: duplicate)
            #expect(try Data(contentsOf: duplicate) == original)
            let index = try Index(workspace: root, databaseURL: db)
            let moves = [("llm/wiki/副本.md", "agent/wiki/副本.md")]
            #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
            #expect(try Data(contentsOf: duplicate) == original)
            try copy.write(to: duplicate)
            #expect(try Index(workspace: root, databaseURL: db).move(moves, apply: true).applied)
            #expect(try Data(contentsOf: primary) == original)
        }
    }

    @Test func invalidLearningDestinationsStopBeforeMoving() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let library = try #require(index.libraries.first { $0.id == "llm" })
            for name in ["第#一篇", "别名|A", "[论文]"] {
                #expect(throws: FacetError.self) { try index.move([(model, "llm/wiki/\(name).md")]) }
                #expect(throws: FacetError.self) {
                    try library.sidebarDestination(in: library.root, name: name, directory: false, workspace: root)
                }
            }
            let log = try index.workspace.file(Workspace.logDirectory)
            try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("异常日志".utf8).write(to: log)
            let moves = [(model, "llm/wiki/改名.md")]
            #expect(throws: FacetError.self) { try index.move(moves) }
            #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(model).path))
            #expect(try Data(contentsOf: log) == Data("异常日志".utf8))
        }
    }
}

extension IndexTests {
    @Test func crossLibraryLinks() throws {
        try withWorkspace { root, db in
            for path in ["agent/专题/同名.md", "agent/其他/同名.md", "llm/wiki/结构 图.png"] {
                let file = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: file)
            }
            let index = try Index(workspace: root, databaseURL: db)
            let outgoing = try index.links(tool).outgoing
            #expect(outgoing.prefix(3).map(\.path) == [model, model, model])
            #expect(outgoing[1].anchor == "^test" && outgoing[1].embed)
            #expect(try index.links(model).incoming.count == 3)
            let references = try index.references(to: model)
            #expect(references.map(\.line) == [2, 7, 8])
            #expect(references.first?.context == nil && references.last?.context == "工具")
            let indexPage = try index.references(to: "agent/索引.md")
            #expect(indexPage.filter { $0.path == tool }.map(\.line) == [9, 10, 11])
            #expect(try index.references(to: tool).allSatisfy { $0.path != tool })
            #expect(try index.resolve("![[ @llm/wiki/结构 图.png|400]]", from: tool).relative == "wiki/结构 图.png")
            #expect(try index.resolve("[图](结构%20图.png)", from: model).path == "llm/wiki/结构 图.png")
            #expect(try index.resolve("[[@llm/wiki/索引]]", from: tool).status == .broken)
            #expect(try index.resolve("[[@llm/模型 A]]", from: tool).status == .broken)
            #expect(try index.resolve("[[../../agent/索引]]", from: tool).status == .broken)
            #expect(index.check().issues.filter { $0.path == tool }.map(\.status) ==
                [.ambiguous, .broken, .broken, .missingAnchor, .missingAnchor])
            let scoped = try Index(workspace: root, scope: "agent", databaseURL: db)
            #expect(try scoped.resolve("[[@llm/wiki/模型 A]]", from: tool).status == .outOfScope)
            #expect(try scoped.resolve("![[@llm/wiki/结构 图.png]]", from: tool).path == nil)
            #expect(try scoped.links(tool).outgoing.allSatisfy { $0.path.hasPrefix("agent/") })
            #expect(try scoped.links("agent/索引.md").incoming.allSatisfy { $0.path.hasPrefix("agent/") })
            #expect(throws: FacetError.self) { try scoped.read(model) }
        }
    }

    @Test func movingLinksAndRecords() throws {
        try withWorkspace { root, db in
            func read(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
            let result = "[[llm/wiki/模型 A#核心理解]]"
            let record = "records/entry.md"
            let state = ".facet/processing.json"
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".facet"), withIntermediateDirectories: true)
            try "---\nresult: \"\(result)\"\n---\n".write(to: root.appendingPathComponent(record), atomically: true, encoding: .utf8)
            let json = """
            [{ "delivery":{"path":"records/entry.md","processAt":"now","slot":"knowledge"}, "finished":true, "result": "\(result)" }]
            """
            try json.write(to: root.appendingPathComponent(state), atomically: true, encoding: .utf8)
            let original = try read(tool).replacing("\n", with: "\r\n")
            try original.write(to: root.appendingPathComponent(tool), atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, databaseURL: db)
            #expect(try index.resultPath(result) == model)
            let plan = [("llm/wiki", "agent/模型"), ("llm/notes", "agent/资料")]
            let preview = try index.move(plan)
            #expect(preview.total.movedFiles == 2 && preview.verifiedLinks > 0)
            #expect(try read(tool) == original)
            let applied = try index.move(plan, apply: true)
            #expect(applied.total.rewrittenLinks == preview.total.rewrittenLinks)
            let expected = original.replacing("@llm/wiki/模型 A", with: "模型/模型 A")
                .replacing("@llm/wiki/模型%20A.md", with: "%E6%A8%A1%E5%9E%8B/%E6%A8%A1%E5%9E%8B%20A.md")
            let actual = try read(tool)
            #expect(actual == expected)
            #expect(preview.total.rewrittenFiles == 4)
            #expect(preview.total.rewrittenLinks == 7)
            #expect(try read("agent/模型/模型 A.md").contains("[[资料/资料]] [[索引]]"))
            for path in [record, state] {
                #expect(try read(path).contains("[[agent/模型/模型 A#核心理解]]"))
            }
            #expect(try read(state) == json.replacing("llm/wiki/", with: "agent/模型/"))
            let next = try Index(workspace: root, databaseURL: db)
            _ = try next.move([("agent", "tools")], apply: true)
            #expect(try read(record).contains("[[tools/模型/模型 A#核心理解]]"))
            let renamed = try Index(workspace: root, databaseURL: db)
            _ = try renamed.move([("tools/模型/模型 A.md", "new/wiki/B.md")], apply: true)
            #expect(try read("tools/wiki/工具.md").contains("![[@new/wiki/B#^test\\|表格]]"))
            #expect(try read("new/wiki/B.md").contains("[[@tools/资料/资料]] [[@tools/索引]]"))
        }
    }

    @Test func moveUsesDiskSpellingForDestinationFolders() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let source = "llm/notes/资料.md"
            let fm = FileManager.default
            if fm.fileExists(atPath: root.appendingPathComponent("AGENT").path) {
                for target in ["AGENT/wiki/乙.md", "agent/WIKI/新建/乙.md"] {
                    #expect(throws: FacetError.self) { try index.move([(model, target)]) }
                }
                for (first, second) in [("agent/NEW.md", "agent/new.md"), ("agent/ARCHIVE.md", "agent/archive.md/乙.md")] {
                    #expect(throws: FacetError.self) { try index.move([(model, first), (source, second)]) }
                }
                for folder in ["New", "agent/New"] {
                    let moves = [(model, folder + "/甲.md"), (source, folder.lowercased() + "/乙.md")]
                    #expect(throws: FacetError.self) { try index.move(moves) }
                    #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
                    #expect(!fm.fileExists(atPath: root.appendingPathComponent(folder).path))
                }
            } else {
                _ = try index.move([(model, "agent/New/甲.md"), (source, "agent/new/甲.md")])
            }
            let moves = [(model, "agent/New/甲.md"), (source, "agent/New/乙.md")]
            #expect(try index.move(moves, apply: true).applied)
            let updated = try Index(workspace: root, databaseURL: db)
            #expect(try updated.links(tool).outgoing.contains { $0.path == "agent/New/甲.md" })
        }
    }

    @Test func moveRefusesShadowingAndUnsafePaths() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("agent/link"), withDestinationURL: root)
            for target in ["agent/wiki/索引页.md", "agent/索引.md", "agent/link/file.md", ".facet/file.md", "../outside.md"] {
                #expect(throws: FacetError.self) { try index.move([(model, target)], apply: true) }
                #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(model).path))
            }
        }
    }

    @Test func invalidProgressStopsTheEntireMoveBeforeWriting() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let progress = try index.workspace.file(".facet/processing.json")
            try FileManager.default.createDirectory(at: progress.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[{".utf8).write(to: progress)
            let source = try index.workspace.file(tool)
            let original = try Data(contentsOf: source)
            let plan = [("llm/wiki", "agent/模型"), ("llm/notes", "agent/资料")]
            #expect(throws: DecodingError.self) { try index.move(plan, apply: true) }
            #expect(try Data(contentsOf: source) == original)
            #expect(try Data(contentsOf: progress) == Data("[{".utf8))
            for (from, to) in plan {
                #expect(try FileManager.default.fileExists(atPath: index.workspace.file(from).path))
                #expect(try !FileManager.default.fileExists(atPath: index.workspace.file(to).path))
            }
        }
    }

    @Test func movingOnlyRewritesKnownProgressFields() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let file = try index.workspace.file(".facet/processing.json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            func json(_ folder: String) -> String {
                """
                [{"delivery": {"slot":"knowledge","processAt":"now","path":"\(folder)/wiki/模型 A.md"},
                  "extra":[{"path":"llm/wiki/模型 A.md", "result":"[[llm/wiki/模型 A]]", "value":"{\\"a\\":2}"}],
                  "finished":true, "result":"[[\(folder)/wiki/模型 A]]", "path":"llm/wiki/模型 A.md"}]
                """
            }
            try json("llm").write(to: file, atomically: true, encoding: .utf8)
            let applied = try index.move([("llm", "models")], apply: true)
            #expect(applied.byLibrary[".facet"]?.rewrittenLinks == 2)
            #expect(try Data(contentsOf: file) == Data(json("models").utf8))
        }
    }

    @Test func renamedLibraryKeepsItsCardRulesDuringProjection() throws {
        try withWorkspace { root, db in
            let library = root.appendingPathComponent("archive")
            try FileManager.default.createDirectory(at: library.appendingPathComponent("wiki"), withIntermediateDirectories: true)
            try Data("facet: 1\ncards: []\nmodes:\n  sources: {include: ['wiki/**']}\n".utf8)
                .write(to: library.appendingPathComponent("facet.yaml"))
            // 入库的原始文档允许相同的外部 ID，清单明确不从它们生成卡片。
            for name in ["甲", "乙"] {
                try Data("---\nid: duplicate\n---\n".utf8).write(to: library.appendingPathComponent("wiki/\(name).md"))
            }
            let index = try Index(workspace: root, databaseURL: db)
            #expect(try index.list(library: "archive", filter: "cards").isEmpty)
            let moves = [("archive", "sources")]
            let preview = try index.move(moves)
            let applied = try index.move(moves, apply: true)
            #expect(preview.total.movedFiles == applied.total.movedFiles)
            let renamed = try Index(workspace: root, scope: "sources:sources", databaseURL: db)
            #expect(try renamed.list(filter: "documents").count == 2)
            #expect(try renamed.list(filter: "cards").isEmpty)
        }
    }

    @Test func renameKeepsConfiguredScopesUsable() throws {
        try withWorkspace { root, db in
            let config = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            let settings = Data(#"{"scopes":{"work":["agent:knowledge","llm"],"offline":["missing"]}}"#.utf8)
            try settings.write(to: config)
            let index = try Index(workspace: root, databaseURL: db)
            #expect(try index.workspace.select("work").keys.sorted() == ["agent", "llm"])
            _ = try index.move([("artificial-intelligence", "ai")])
            for folder in ["agent", "llm"] {
                let move = [(folder, "renamed-" + folder)]
                #expect(throws: FacetError.self) { try index.move(move) }
                #expect(throws: FacetError.self) { try index.move(move, apply: true) }
            }
            #expect(try Data(contentsOf: config) == settings)
            #expect(try Index(workspace: root, scope: "work", databaseURL: db).libraries.count == 2)
        }
    }

    @Test func fixedLibraryIDDoesNotFreezeDirectoryRules() throws {
        try withWorkspace { root, db in
            let library = root.appendingPathComponent("career")
            let config = root.appendingPathComponent(".facet/workspace.json")
            for folder in [library, config.deletingLastPathComponent()] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try Data(#"{"scopes":{"work":["jobs"]}}"#.utf8).write(to: config)
            try Data("facet: 1\nid: jobs\n".utf8).write(to: library.appendingPathComponent("facet.yaml"))
            let question = Data("---\nid: bank\n---\n问题 ^q-one\n".utf8)
            let practice = library.appendingPathComponent("qbank-practice.md")
            try question.write(to: library.appendingPathComponent("qbank.md"))
            try question.write(to: practice)
            var index = try Index(workspace: root, databaseURL: db)
            #expect(try index.list(library: "jobs", filter: "cards").count == 1)
            #expect(throws: FacetError.self) { try index.move([("career", "archive")]) }
            #expect(throws: FacetError.self) { try index.move([("agent", "work")]) }

            try Data("甲 ^q-two\n乙 ^q-two\n".utf8).write(to: practice)
            try index.refresh()
            #expect(throws: FacetError.self) { try index.move([("career", "archive")]) }
            try Data("另一题 ^q-two\n".utf8).write(to: practice)
            try index.refresh()
            _ = try index.move([("career", "work")], apply: true)
            let renamed = try Index(workspace: root, scope: "work", databaseURL: db)
            #expect(try renamed.list(filter: "cards").compactMap(\.block).sorted() == ["q-one", "q-two"])
        }
    }

    @Test func careerAsLibrary() throws {
        try withWorkspace { root, db in
            let before = try Index(workspace: root, databaseURL: db)
            _ = try before.move([("artificial-intelligence/career", "career")], apply: true)
            let career = try Index(workspace: root, scope: "career:career", databaseURL: db)
            #expect(try career.list(filter: "cards").map(\.block) == ["p-speed", "q-cache", "q-prefill"])
            #expect(try career.list(mode: "knowledge", filter: "documents").map(\.path) == ["career/pbank.md", "career/qbank.md"])
            #expect(try career.resolve("[[pbank]]", from: "qbank.md").path == "career/pbank.md")
        }
    }

    @Test func movingAssetsAndLibraryID() throws {
        try withWorkspace { root, db in
            let file = root.appendingPathComponent("agent/索引.md")
            let asset = root.appendingPathComponent("agent/结构 图.png")
            try Data([1, 2]).write(to: asset)
            try """
            ![[结构 图.png|400]] ![图](结构%20图.png)
            [页内](#E001) <a id="E001"></a>
            题目 ^q-first ^q-second
            [[#^q-first]]
            """.write(to: file, atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, databaseURL: db)
            #expect(index.check().issues.allSatisfy { $0.path != "agent/索引.md" })
            _ = try index.move([("agent/结构 图.png", "computer-vision/raw/图.png")], apply: true)
            let updated = try Index(workspace: root, databaseURL: db)
            #expect(try updated.links("agent/索引.md").outgoing.prefix(2).map(\.path) ==
                ["cv-crack/raw/图.png", "cv-crack/raw/图.png"])
            #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("![[@cv-crack/raw/图.png|400]]"))
            _ = try updated.move([("computer-vision", "vision")], apply: true)
            let renamed = try Index(workspace: root, databaseURL: db)
            #expect(try renamed.resolve("[[@cv-crack/raw/图.png]]", from: tool).status == .ok)
            #expect(try renamed.resultPath("[[vision/wiki/segmentation/骨架化#示例]]") == "vision/wiki/segmentation/骨架化.md")
        }
    }

    @Test func navigationTargetsAndAnchorLines() throws {
        try withWorkspace { root, db in
            try Data().write(to: root.appendingPathComponent("llm/wiki/图.png"))
            let index = try Index(workspace: root, databaseURL: db)
            let items = index.destinations
            let note = try #require(items.first { $0.path == model })
            #expect(note.target(from: "llm") == "wiki/模型 A")
            #expect(note.target(from: "agent") == "@llm/wiki/模型 A")
            #expect(try index.resolve("[[\(note.target(from: "agent"))#核心理解]]", from: tool).line == 1)
            #expect(try index.resolve("[资料](@llm/wiki/模型%20A.md#^test)", from: tool).line == 2)
            #expect(items.first { $0.path == "agent/索引.md" }?.aliases == ["别名"])
            let image = try #require(items.first { $0.path == "llm/wiki/图.png" })
            #expect(image.target(from: "agent") == "@llm/wiki/图.png")
            #expect(try index.fileURL(for: image.path).lastPathComponent == "图.png")
            let scoped = try Index(workspace: root, scope: "agent", databaseURL: db)
            #expect(scoped.destinations.allSatisfy { $0.library == "agent" })
            #expect(throws: FacetError.self) { try scoped.fileURL(for: image.path) }
        }
    }
}

extension IndexTests {
    @Test func readOnlyReferencesStopMovesBeforeAnyWrite() throws {
        try withWorkspace { root, db in
            let external = root.deletingLastPathComponent().appendingPathComponent("Books")
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            let workspace = try Workspace(root)
            let config = try workspace.file(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"libraries":[{"path":"llm"},{"path":"agent"},{"path":"../Books"}]}"#.utf8).write(to: config)
            let source = external.appendingPathComponent("资料.md")
            let text = Data("[[@llm/wiki/模型 A]]".utf8)
            try text.write(to: source)
            let index = try Index(workspace: root, databaseURL: db)
            let moves = [("llm/wiki/模型 A.md", "agent/wiki/改名.md")]
            #expect(throws: FacetError.self) { try index.move(moves, apply: true) }
            #expect(try Data(contentsOf: source) == text)
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(moves[0].0).path))
            _ = try index.move([("llm/notes/资料.md", "llm/notes/改名.md")], apply: true)
            #expect(try Data(contentsOf: source) == text)
        }
    }
}
