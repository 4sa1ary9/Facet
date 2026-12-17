import Foundation
import enum FloCore.CellMarkdown
import struct FloCore.ParsedTable
import struct FloCore.TableGrid
import Testing
@testable import FacetCore

private let fixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")
private let skeleton = "cv-crack/wiki/segmentation/骨架化.md"

func withWorkspace(_ body: (URL, URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.copyItem(at: fixtures, to: dir)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir, dir.appendingPathComponent("index.sqlite"))
}

@Suite(.serialized)
struct IndexTests {
    @Test func tableImageEmbeds() throws {
        let source = #"""
        | 原图 | 跨库 | 语法 |
        | --- | --- | --- |
        | ![[assets/a.png]] | ![[@agent/b.png\|600]] | `![[c.png\|64]]` |
        """#
        let table = try #require(ParsedTable.parse(source))
        let cells = try #require(table.rows.first).map(CellMarkdown.parse)
        #expect(cells == [
            [.image(target: "assets/a.png", wiki: true, width: nil, alt: "a.png")],
            [.image(target: "@agent/b.png", wiki: true, width: 600, alt: "b.png")],
            [.element(tag: .code, className: "cm-inline-code", href: nil, wikiTarget: nil, children: [.text(#"![[c.png\|64]]"#)])]
        ])
        #expect(CellMarkdown.parse("前 ![图](a.png) 后") == [
            .text("前 "), .image(target: "a.png", wiki: false, width: nil, alt: "图"), .text(" 后")
        ])
        var grid = try #require(TableGrid(markdown: source))
        grid.setCell(1, 1, editable: "![[@agent/b.png|64]]")
        #expect(grid.markdown == source.replacingOccurrences(of: "600", with: "64"))
    }

    @Test func obsidianSyntax() throws {
        let source = try String(contentsOf: fixtures.appendingPathComponent("computer-vision/wiki/segmentation/骨架化.md"), encoding: .utf8)
        let page = Markdown(source, filename: "sample")
        #expect(page.note.title == "骨架化")
        #expect(page.note.aliases == ["细化", "Skeletonization", "拓扑保持 (Topology)"])
        #expect(page.note.headings.count == 4)
        #expect(page.note.headings[2].path == ["骨架化", "核心理解", "示例"])
        #expect(page.note.blocks.map(\.id) == ["center"])
        #expect(page.note.links.map(\.target) == ["notes/thin/note", "频域", "assets/结构.png", "raw/paper.pdf"])
        #expect(page.note.links.first?.alias == "细裂缝")
        #expect(page.note.links.last?.anchor == "page=3")
        #expect(page.note.links.filter(\.embed).count == 2)
        let section = try page.section(heading: "核心理解", block: nil)
        #expect(section.contains("> [!info]") && section.contains("### 示例") && !section.contains("关联索引"))
        #expect(try page.section(heading: nil, block: "^center").hasPrefix("> [!info]"))
    }

    @Test func scopesAndLinks() throws {
        try withWorkspace { root, db in
            let raw = root.appendingPathComponent("computer-vision/raw")
            try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
            try Data().write(to: raw.appendingPathComponent("paper.pdf"))
            let all = try Index(workspace: root, databaseURL: db)
            #expect(try all.links(skeleton).incoming.count == 3)
            let pdf = try #require(all.links(skeleton).outgoing.first { $0.path == "cv-crack/raw/paper.pdf" })
            #expect(pdf.embed && pdf.anchor == "page=3")
            let cv = try Index(workspace: root, scope: "cv-crack:segmentation", databaseURL: db)
            #expect(try cv.search("裂缝分割").map(\.library).allSatisfy { $0 == "cv-crack" })
            #expect(try cv.search("细化").first?.path == skeleton)
            #expect(try cv.search("保持").first?.path == skeleton)
            #expect(try cv.searchBody("细化", limit: 10).isEmpty)
            #expect(try cv.searchBody("裂缝分割", limit: 10).first?.snippet.contains("裂缝分割") == true)
            #expect(try cv.search("高频纹理").isEmpty)
            #expect(try cv.list(filter: "papers").map(\.path) == ["cv-crack/notes/thin/note.md"])
            #expect(try cv.list(filter: "cards").first?.id == "cv-crack:skeleton")
            #expect(try cv.links(skeleton).outgoing.map(\.path) == ["cv-crack/notes/thin/note.md"])
            #expect(try cv.links(skeleton).incoming.first?.anchor == "^center")
            #expect(try cv.links(skeleton).incoming.count == 1)
            for bad in ["../artificial-intelligence/wiki/注意力.md", "/etc/hosts", "wiki/segmentation/../frequency/频域.md",
                        "cv-crack/wiki/frequency/频域.md", "artificial-intelligence/wiki/注意力.md"] {
                #expect(throws: FacetError.self) { try cv.read(bad) }
                #expect(throws: FacetError.self) { try cv.search("裂缝", path: bad) }
            }
            #expect(throws: FacetError.self) { try cv.search("裂缝", library: "records") }
            #expect(throws: FacetError.self) { try Index(workspace: root, scope: "cv-crack:missing", databaseURL: db) }
            let file = root.appendingPathComponent("computer-vision/wiki/segmentation/骨架化.md")
            try FileManager.default.removeItem(at: file)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: root.appendingPathComponent("artificial-intelligence/wiki/注意力.md"))
            #expect(throws: FacetError.self) { try cv.read(skeleton) }
            let refreshed = try Index(workspace: root, scope: "cv-crack", databaseURL: db)
            #expect(try refreshed.search("注意力").isEmpty)
            #expect(try refreshed.search("细化").isEmpty)
        }
    }

    @Test func questionBanks() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, scope: "artificial-intelligence:career", databaseURL: db)
            let cards = try index.list(filter: "cards")
            try #require(cards.map(\.block) == ["p-speed", "q-cache", "q-prefill"])
            #expect(cards[0].title == "如何优化速度？")
            let answer = try #require(cards[0].answer)
            #expect(try index.read("career/pbank.md", block: "p-speed").markdown == "**答**：缓存。 ^p-speed")
            #expect(try index.read("career/pbank.md", line: answer.line).markdown.contains("**背景**"))
            #expect(cards[1].title == "如何减少推理开销？")
            let text = try index.read("career/qbank.md", block: "q-cache").markdown
            #expect(text.contains("[[注意力#核心理解") && !text.contains("预填充"))
            let hit = try #require(index.search("推理开销").first)
            #expect(hit.block == "q-cache")
            #expect(hit.line == 1 && hit.destinationLine(in: index) == 2)
            #expect(try index.links("career/qbank.md").outgoing.first?.anchor == "^p-speed")
            let source = try index.read("career/qbank.md").markdown
            let outline = Markdown(source, filename: "qbank").navigation
            #expect(outline.map(\.line) == [0, 1, 2, 8])
            #expect(outline[2].path == ["题库", "大模型", "如何减少推理开销？"])
            let reference = try #require(index.references(to: "career/pbank.md").first)
            #expect(reference.line == 2 && reference.context == "如何减少推理开销？")
        }
    }

    @Test func projectReferenceOpensQuestion() throws {
        try withWorkspace { root, db in
            let file = root.appendingPathComponent("artificial-intelligence/career/pbank.md")
            let source = try String(contentsOf: file, encoding: .utf8)
            try (source + "\n**知识点**：[[qbank]]\n").write(to: file, atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, scope: "artificial-intelligence:career", databaseURL: db)
            let ref = try #require(index.references(to: "career/qbank.md").first)
            #expect(ref.context == "如何优化速度？" && ref.line == 2)
        }
    }

    @Test func incrementalRecordsAndPagination() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, scope: "records", databaseURL: db)
            let hit = try #require(index.search("桥梁巡检").first)
            #expect(hit.title == "桥梁巡检")
            #expect(try index.list(filter: "documents").first?.type == "idea")
            #expect(try Index(workspace: root, scope: "records", databaseURL: db).stats.updated == 0)
            let file = root.appendingPathComponent(hit.path)
            try (String(repeating: "文", count: 8000) + "隧道巡查").write(to: file, atomically: true, encoding: .utf8)
            let changed = try Index(workspace: root, scope: "records", databaseURL: db)
            #expect(changed.stats.updated == 1)
            #expect(try changed.search("桥梁").isEmpty)
            #expect(try index.search("隧道巡查").first?.path == hit.path)
            let offset = try #require(changed.read(hit.path).nextOffset)
            #expect(try changed.read(hit.path, offset: offset).markdown == "隧道巡查")
            try FileManager.default.removeItem(at: file)
            let removed = try Index(workspace: root, scope: "records", databaseURL: db)
            #expect(removed.stats.removed == 1)
            #expect(try removed.search("隧道").isEmpty)
        }
    }

    @Test func combinedScopeAndToday() throws {
        try withWorkspace { root, db in
            let plans = root.appendingPathComponent(".facet/plans")
            try FileManager.default.createDirectory(at: plans, withIntermediateDirectories: true)
            try """
            {"libraries":[{"path":"computer-vision"},{"path":"records"}],"scopes":{"focus":["cv-crack:vision","records"]}}
            """.write(to: root.appendingPathComponent(".facet/workspace.json"), atomically: true, encoding: .utf8)
            try """
            - [x] [[cv-crack/wiki/segmentation/骨架化#示例]]
              - 对应面试题：[[cv-crack/wiki/frequency/频域]]
              - 读完要能回答：如何细化？
            - [ ] [[cv-crack/wiki/segmentation/骨架化]]
              - [[cv-crack/notes/thin/note]] 子行越界
            - [ ] [[cv-crack/notes/thin/note]] 不可见
            - [ ] [[cv-crack/wiki/frequency/频域]] [[artificial-intelligence/wiki/注意力]]
            - [ ] 无目标
            """.write(to: plans.appendingPathComponent("2026-12-16.md"), atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, scope: "focus", databaseURL: db)
            let day = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 16)))
            #expect(try index.today(at: day).items.map(\.done) == [true])
            #expect(try index.today(at: day).items.first?.notes == [
                "  - 对应面试题：[[cv-crack/wiki/frequency/频域]]", "  - 读完要能回答：如何细化？"
            ])
            #expect(try index.list(filter: "papers").isEmpty)
            #expect(try index.search("巡检").first?.library == "records")
        }
    }

    @Test func recordFieldsAndRefresh() throws {
        try withWorkspace { root, db in
            var index = try Index(workspace: root, scope: "records", databaseURL: db)
            for keyword in ["编辑器", "采用", "原生双链", "CodeMirror", "SafariReader", "editorchoice"] {
                let hit = try #require(index.search(keyword).first)
                #expect(hit.title == "编辑器选型")
                #expect(hit.snippet.contains(keyword))
            }
            let file = root.appendingPathComponent("records/new.md")
            try "# 新建\n增量索引".write(to: file, atomically: true, encoding: .utf8)
            try index.refresh()
            #expect(try index.outline("new.md").headings.first?.path == ["新建"])
            try FileManager.default.removeItem(at: file)
            try index.refresh()
            #expect(throws: FacetError.self) { try index.outline("new.md") }
        }
    }

    @Test func repeatedSectionsAndComments() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, scope: "artificial-intelligence", databaseURL: db)
            let path = "wiki/Video.md"
            let hit = try #require(index.search("YouTube").first)
            #expect(hit.line == 12)
            for heading in ["示例 › Python", "示例 > Python"] {
                #expect(try index.read(path, heading: heading, line: hit.line).markdown.contains("YouTube"))
                #expect(try index.read(path, heading: heading).markdown.contains("%% [[注意力]]"))
            }
            #expect(throws: FacetError.self) { try index.read(path, line: 13) }
            #expect(try index.search("InvalidYaml HiddenHeading HiddenText SecretText").isEmpty)
            #expect(try index.outline(path).blocks.isEmpty)
            #expect(try index.links(path).outgoing.map(\.path) == [
                "artificial-intelligence/career/qbank.md", "artificial-intelligence/wiki/Video.md"
            ])
        }
    }

    @Test func relativeAssetsAndRecursiveScope() throws {
        try withWorkspace { root, db in
            let cv = root.appendingPathComponent("computer-vision")
            let notes = cv.appendingPathComponent("notes")
            let file = notes.appendingPathComponent("thin/note.md")
            try """
            ![[../diagram.png]]
            ![[../inside.png]]
            ![[../../wiki/private.png]]
            ![[../../../outside.png]]
            ![[../escape.png]]
            """.write(to: file, atomically: true, encoding: .utf8)
            let outside = root.appendingPathComponent("outside.png")
            let diagram = notes.appendingPathComponent("diagram.png")
            for asset in [outside, diagram, cv.appendingPathComponent("wiki/private.png")] {
                try Data().write(to: asset)
            }
            try FileManager.default.createSymbolicLink(at: notes.appendingPathComponent("escape.png"), withDestinationURL: outside)
            try FileManager.default.createSymbolicLink(at: notes.appendingPathComponent("inside.png"), withDestinationURL: diagram)
            let index = try Index(workspace: root, scope: "cv-crack:paper", databaseURL: db)
            #expect(try index.links("notes/thin/note.md").outgoing.map(\.path) == [
                "cv-crack/notes/diagram.png", "cv-crack/notes/diagram.png"
            ])
            #expect(throws: FacetError.self) { try index.links("notes/thin/../thin/note.md") }
            try FileManager.default.createDirectory(at: notes.appendingPathComponent("deep/sub"), withIntermediateDirectories: true)
            for name in ["note.md", "deep/sub/note.md", "deep/sub/other.md"] {
                try Data().write(to: notes.appendingPathComponent(name))
            }
            let scoped = try Index(workspace: root, scope: "cv-crack:main", databaseURL: db)
            #expect(try scoped.list(filter: "documents").map(\.path) == [
                "cv-crack/notes/deep/sub/note.md", "cv-crack/notes/note.md", "cv-crack/notes/thin/note.md"
            ])
        }
    }

    @Test func noteLookupAfterExternalIndexUpdate() throws {
        try withWorkspace { root, db in
            let file = root.appendingPathComponent("agent/LoRA.md")
            try "# LoRA".write(to: file, atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, databaseURL: db)
            let note = try #require(index.destinations.first { $0.path == "agent/LoRA.md" })
            let raw = LinkDestination(library: "sources", relative: "raw/lora.md", title: "面试题", aliases: [])
            let exact = try #require(note.matchScore("lora") { _ in nil })
            let filename = try #require(raw.matchScore("lora") { _ in nil })
            #expect(exact > filename)
            let full = try #require(note.matchScore("agent/LoRA.md") { _ in nil })
            #expect(note.matchScore("AGENT/lora") { _ in nil } == full)
            #expect(note.matchScore("career/lora") { _ in nil } == nil)
            let partial = try #require(raw.matchScore("sources/raw/lor") { _ in nil })
            #expect(full > partial)
            try "# 新标题\n[[索引]]".write(to: file, atomically: true, encoding: .utf8)
            _ = try Index(workspace: root, databaseURL: db)
            let updated = try Index(workspace: root, databaseURL: db, reusing: index)
            #expect(updated.stats.updated == 0)
            #expect(updated.documents[note.path]?.note.title == "新标题")
            #expect(try updated.links(note.path).outgoing.first?.path == "agent/索引.md")
        }
    }

    @Test func editingBoundaries() throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let library = try #require(workspace.libraries.first { $0.id == "agent" })
            let file = library.root.appendingPathComponent("wiki/工具.md")
            #expect(library.allowsEditing(file, workspace: workspace.root))
            #expect(!library.allowsEditing(file, workspace: workspace.root.appendingPathComponent("elsewhere")))
            #expect(!library.allowsEditing(library.root.appendingPathComponent("raw/原文.md"), workspace: workspace.root))
            let records = try #require(workspace.records)
            #expect(!records.allowsEditing(records.root.appendingPathComponent("记录.md"), workspace: workspace.root))
        }
    }

    @Test func searchRankingAndDiversity() throws {
        try withWorkspace { root, db in
            let other = root.appendingPathComponent("artificial-intelligence/wiki/other.md")
            try ("video" + String(repeating: " example", count: 80)).write(to: other, atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, scope: "artificial-intelligence", databaseURL: db)
            let results = try index.search("video YouTube")
            #expect(results.count == 4)
            #expect(results.first?.line == 12)
            #expect(Set(results.prefix(3).map(\.path)).count == 2)
            #expect(try index.search("video", path: "wiki/Video.md").count == 3)
        }
    }
}
