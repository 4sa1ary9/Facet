import FacetFixtures
import Foundation
import enum FloCore.CellMarkdown
import class FloCore.EditorState
import struct FloCore.ParsedTable
import enum FloCore.RenderPlanner
import struct FloCore.TableGrid
import Testing
@testable import FacetCore

private let skeleton = "cv-crack/wiki/segmentation/骨架化.md"

@Suite(.serialized)
struct IndexTests {
    @Test func paperCreationRespectsLibraryBoundariesAndConcurrentEdits() throws {
        try withWorkspace { root, db in
            let index = try Index(workspace: root, databaseURL: db)
            let paper = try #require(index.papers.first { $0.path == "cv-crack/notes/thin/note.md" })
            let note = try index.fileURL(for: paper.path)
            let target = note.deletingLastPathComponent().appendingPathComponent("understanding.md")
            try Data("已有内容".utf8).write(to: target)
            #expect(throws: (any Error).self) {
                try index.workspace.createPaperFile(.understanding, for: paper, beside: note, data: Data())
            }
            #expect(try String(contentsOf: target, encoding: .utf8) == "已有内容")
            let config = root.appendingPathComponent("computer-vision/facet.yaml")
            try "facet: 1\nid: cv-crack\nlayers:\n  raw: {path: notes}\n".write(to: config, atomically: true, encoding: .utf8)
            #expect(throws: FacetError.self) {
                try Workspace(root).createPaperFile(.original, for: paper, beside: note, data: Data())
            }
            #expect(!FileManager.default.fileExists(atPath: note.deletingLastPathComponent().appendingPathComponent("paper.md").path))
        }
    }

    @Test func studyAreaTagAndColorComeFromTheManifest() throws {
        try withWorkspace { root, _ in
            func library(_ id: String) throws -> Library {
                try #require(Workspace(root).libraries.first { $0.id == id })
            }
            func declare(_ fields: String, in folder: String) throws {
                let file = root.appendingPathComponent(folder + "/facet.yaml")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(("facet: 1\n" + fields + "\n").utf8).write(to: file)
            }
            let research = try library("cv-crack")
            #expect(research.studyArea == .research && research.tag == "cv" && research.color == .purple)
            let plain = try library("llm")
            #expect(plain.studyArea == .personal && plain.tag == "llm" && plain.color == .gray)

            // 目录名不再决定归属、标签和颜色。
            try FileManager.default.removeItem(at: root.appendingPathComponent("computer-vision/facet.yaml"))
            let undeclared = try library("computer-vision")
            #expect(undeclared.studyArea == .personal && undeclared.tag == "computer-vision" && undeclared.color == .gray)

            try declare("color: blue", in: "llm")
            #expect(try library("llm").tag == "llm" && library("llm").color == .blue)
            try declare("study_area: research\ntag: 视觉\ncolor: teal", in: "computer-vision")
            #expect(try library("computer-vision").tag == "视觉" && library("computer-vision").color == .teal)
            try declare("id: Robotics\ntag:", in: "computer-vision")
            #expect(try library("Robotics").tag == "robotics")

            // career 的默认约定可以被声明覆盖。
            try declare("", in: "career")
            #expect(try library("career").tag == "career" && library("career").color == .orange)
            try declare("tag: 求职\ncolor: pink", in: "career")
            #expect(try library("career").tag == "求职" && library("career").color == .pink)

            for field in ["study_area: 课题", "tag: ' '", "color: yellow"] {
                try declare(field, in: "llm")
                #expect(throws: FacetError.self) { try Workspace(root) }
            }
        }
    }

    @Test func libraryRulesStayWithTheWorkspaceSnapshot() throws {
        try withWorkspace { root, db in
            let folder = root.appendingPathComponent("topics")
            let manifest = folder.appendingPathComponent("facet.yaml")
            let concept = "手册/工具.md"
            let paper = "资料/方向/论文/摘要.md"
            for path in [concept, paper] {
                let file = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("# 示例\n问题 ^q-1\n".utf8).write(to: file)
            }
            try Data("""
            facet: 1
            layers:
              wiki: {path: 手册}
              notes: {path: 资料, unit: '{slug}/摘要.md'}
            cards:
              - {from: wiki, back: 要点, block: '^q-*'}
            modes:
              knowledge: {include: ['资料/**']}
            """.utf8).write(to: manifest)
            var index = try Index(workspace: root, scope: "topics", databaseURL: db)
            #expect(try index.list(filter: "wiki").map(\.path) == ["topics/" + concept])
            #expect(try index.list(filter: "papers").map(\.path) == ["topics/" + paper])
            #expect(try index.list(mode: "knowledge", filter: "documents").map(\.path) == ["topics/" + paper])
            #expect(try index.list(filter: "cards").map(\.id) == ["topics:" + concept, "topics:" + concept + "#^q-1"])

            try Data("facet: 1\ncards: []\n".utf8).write(to: manifest)
            try index.refresh()
            #expect(try index.list(filter: "cards").count == 2)
            let reopened = try Index(workspace: root, scope: "topics", databaseURL: db, reusing: index)
            #expect(reopened.stats.updated == 0)
            #expect(try reopened.list(filter: "cards").isEmpty)
            #expect(try reopened.list(filter: "papers").isEmpty)
            #expect(try reopened.list(mode: "knowledge", filter: "documents").isEmpty)
        }
    }

    @Test func sidebarDestinations() throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let library = try #require(workspace.libraries.first { $0.id == "agent" })
            #expect(!library.allowsOrganizing(library.root, workspace: workspace.root))
            let folder = try workspace.createItem(in: library.root, name: "新目录", directory: true, library: library)
            #expect(library.allowsOrganizing(folder, workspace: workspace.root))
            #expect(try library.sidebarTree()[library.root.path]?.contains(folder) == true)
            let note = try workspace.createItem(in: folder, name: "新笔记", directory: false, library: library)
            #expect(note.lastPathComponent == "新笔记.md")
            #expect(try Data(contentsOf: note).isEmpty)
            let changed = Data("外部改动".utf8)
            try changed.write(to: note)
            #expect(throws: FacetError.self) { try workspace.trashNote(note, in: library, original: Data()) }
            #expect(throws: FacetError.self) { try workspace.duplicateNote(note, in: library, name: "副本", original: Data()) }
            #expect(try Data(contentsOf: note) == changed)
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("副本.md").path))
            for name in ["", ".facet", "../笔记", "raw", "索引.md"] {
                #expect(throws: FacetError.self) {
                    try library.sidebarDestination(in: library.root, name: name, directory: true, workspace: workspace.root)
                }
            }
            let link = folder.appendingPathComponent("跳转")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workspace.root)
            for parent in [workspace.root, link, library.root.appendingPathComponent("raw")] {
                #expect(throws: FacetError.self) {
                    try library.sidebarDestination(in: parent, name: "笔记", directory: false, workspace: workspace.root)
                }
            }
        }
    }

    @Test func sidebarDocuments() throws {
        try withWorkspace { root, _ in
            let library = try #require(Workspace(root).libraries.first { $0.id == "agent" })
            let folder = library.root.appendingPathComponent("资料")
            for path in ["raw/论文.PDF", "raw/论文.md", "raw/工程/figs/图.pdf", "raw/工程/main.tex",
                         "assets/notes/claude.md", "assets/notes/图.pdf", "图片/图.png", "README.md"] {
                let url = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
            }
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("链接.pdf"),
                withDestinationURL: folder.appendingPathComponent("raw/论文.PDF"))
            let tree = try library.sidebarTree()
            #expect(tree[folder.path]?.map(\.lastPathComponent) == ["assets", "raw", "README.md"])
            #expect(tree[folder.path + "/assets/notes"]?.map(\.lastPathComponent) == ["claude.md"])
            #expect(tree[folder.path + "/raw"]?.map(\.lastPathComponent) == ["论文.md", "论文.PDF"])
            let all = try library.sidebarTree(pdfs: .all)
            #expect(all[folder.path + "/assets/notes"]?.map(\.lastPathComponent).contains("图.pdf") == true)
            #expect(all[folder.path + "/raw/工程/figs"]?.map(\.lastPathComponent) == ["图.pdf"])
            let notes = try library.sidebarTree(pdfs: .none)
            #expect(notes[folder.path + "/raw"]?.map(\.lastPathComponent) == ["论文.md"])
            try FileManager.default.removeItem(at: folder.appendingPathComponent("raw/工程/main.tex"))
            let refreshed = try library.sidebarTree()
            #expect(refreshed[folder.path + "/raw/工程/figs"]?.map(\.lastPathComponent) == ["图.pdf"])
        }
    }

    @Test func markdownModes() {
        let state = EditorState("# 标题\n**重点** [[笔记]]\n\n| A | B |\n| --- | --- |\n| 1 | 2 |", selection: .cursor(0))
        let live = RenderPlanner.plan(state)
        let source = RenderPlanner.plan(state, mode: .source)
        let preview = RenderPlanner.plan(state, mode: .preview)
        #expect(live.style(at: 0).hidden == .margin(visible: true))
        #expect(source.style(at: 0).hidden == nil)
        #expect(source.widgets.isEmpty)
        #expect(preview.style(at: 0).hidden == .margin(visible: false))
        #expect(preview.widgets.count == 2)
        let inside = EditorState(doc: state.doc, selection: .cursor(14))
        #expect(RenderPlanner.plan(inside, mode: .preview).widgets.count == 2)
        #expect(RenderPlanner.plan(inside).widgets.count == 1)
    }

    @Test func bracketsWithoutDestinations() {
        let plain = "[文字] [文字][ref] [文字][] [见 "
        let source = plain + "https://x.com] [**粗体** $x$] [链接](url)"
        let plan = RenderPlanner.plan(EditorState(source), mode: .preview)
        for i in 0..<plain.utf16.count {
            let style = plan.style(at: i)
            #expect(style.hidden == nil && style.color == .text && !style.underline && !style.clickableLink)
        }
        #expect(plan.style(at: plain.utf16.count).clickableLink)
        #expect(plan.style(at: (source as NSString).range(of: "粗体").location).weight == 600)
        #expect(plan.style(at: (source as NSString).range(of: "链接").location).clickableLink)
        #expect(CellMarkdown.parse(source) == [
            .text(plain),
            .element(tag: .span, className: "cm-rendered-link", href: "https://x.com", wikiTarget: nil, children: [.text("https://x.com")]),
            .text("] ["), .element(tag: .strong, className: nil, href: nil, wikiTarget: nil, children: [.text("粗体")]),
            .text(" "), .math("x"), .text("] "),
            .element(tag: .span, className: "cm-rendered-link", href: "url", wikiTarget: nil, children: [.text("链接")])
        ])
    }

    @Test func editableFrontmatter() {
        let source = "---\ntitle: \"CAPE\"\ntags:\n  - 图像\nrelated: \"[[示例]]\"\n---\n\n```yaml\ntitle: example\n```"
        let state = EditorState(source, selection: .cursor(source.utf16.count))
        let plan = RenderPlanner.plan(state)
        #expect(plan.lines[0].kind == .frontmatter(first: true, last: false))
        #expect(plan.lines[5].kind == .frontmatter(first: false, last: true))
        #expect(plan.style(at: 0).hidden == .transparent)
        #expect(plan.style(at: state.doc.line(2).from).weight == 600)
        #expect(plan.lines[0].property == .header(tags: ["图像"]))
        #expect(plan.lines[1].property == .field(key: "title", kind: .text, editing: false))
        #expect(plan.lines[3].property == .item(tag: true, prefix: 4, editing: false))
        #expect(plan.style(at: state.doc.line(4).from + 2).hidden == .transparent)
        #expect(plan.widgets.count == 1)
        #expect(plan.lines[7].kind == .fencedCode(first: true, last: false))
        let end = state.doc.line(6).from
        let editing = RenderPlanner.plan(EditorState(doc: state.doc, selection: .cursor(end)))
        #expect(editing.style(at: end).hidden == nil)
        let value = (source as NSString).range(of: "CAPE")
        let selected = EditorState(doc: state.doc, selection: .single(value.location, NSMaxRange(value)))
        let active = RenderPlanner.plan(selected)
        #expect(active.lines[1].property == .field(key: "title", kind: .text, editing: true))
        #expect(plan.style(at: value.location - 1).hidden == .transparent)
        #expect(active.style(at: value.location - 1).hidden == nil)
        let changed = selected.update(selected.replaceSelection("新标题")).state
        #expect(changed.doc.string == source.replacingOccurrences(of: "CAPE", with: "新标题"))
    }

    @Test func propertyTypesAndNestedYAML() {
        let source = "---\ntags: [视觉, 分割]\n评分: 2\nread: true\nmeta:\n  title: 原样保留\n---\n正文"
        let plan = RenderPlanner.plan(EditorState(source, selection: .cursor(source.utf16.count)))
        #expect(plan.lines[0].property == .header(tags: ["视觉", "分割"]))
        #expect(plan.lines[2].property == .field(key: "评分", kind: .number, editing: false))
        #expect(plan.lines[3].property == .field(key: "read", kind: .checkbox, editing: false))
        #expect(plan.lines[5].property == nil)
    }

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
        let source = try String(contentsOf: Fixtures.root.appendingPathComponent("computer-vision/wiki/segmentation/骨架化.md"), encoding: .utf8)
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

    @Test func scopeUnionDoesNotEvictOtherCachedNotes() throws {
        try withWorkspace { root, db in
            let file = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #"{"scopes":{"partial":["cv-crack:main","cv-crack:segmentation"]}}"#
                .write(to: file, atomically: true, encoding: .utf8)
            let full = try Index(workspace: root, databaseURL: db)
            let hidden = "cv-crack/wiki/frequency/频域.md"
            #expect(try full.read(hidden).path == hidden)
            var partial = try Index(workspace: root, scope: "partial", databaseURL: db)
            #expect(try partial.read("notes/thin/note.md").path == "cv-crack/notes/thin/note.md")
            #expect(try partial.read(skeleton).path == skeleton)
            #expect(throws: FacetError.self) { try partial.read(hidden) }
            #expect(try partial.resolve("[[wiki/frequency/频域]]", from: skeleton).status == .outOfScope)
            #expect(throws: FacetError.self) { try partial.move([("computer-vision/wiki", "agent/资料")]) }
            try #"{"scopes":{"partial":["agent"]}}"#.write(to: file, atomically: true, encoding: .utf8)
            try partial.refresh()
            #expect(try partial.read(skeleton).path == skeleton)
            #expect(throws: FacetError.self) { try partial.read("agent/索引.md") }
            let reopened = try Index(workspace: root, scope: "partial", databaseURL: db, reusing: partial)
            #expect(try reopened.read("agent/索引.md").path == "agent/索引.md")
            #expect(throws: FacetError.self) { try reopened.read(skeleton) }
            let next = try Index(workspace: root, databaseURL: db, reusing: reopened)
            #expect(next.stats.updated == 0)
            #expect(try next.read(hidden).path == hidden)
        }
    }

    @Test func refreshRejectsRedirectedRoots() throws {
        try withWorkspace { root, database in
            let fm = FileManager.default
            var index = try Index(workspace: root, scope: "agent", databaseURL: database)
            let library = root.appendingPathComponent("agent")
            let saved = root.appendingPathComponent("saved")
            try fm.moveItem(at: library, to: saved)
            try fm.createSymbolicLink(at: library, withDestinationURL: root.appendingPathComponent("computer-vision"))
            #expect(throws: FacetError.self) { try index.refresh() }
            #expect(try index.search("细化").isEmpty)
            try fm.removeItem(at: library)
            try fm.moveItem(at: saved, to: library)
            try index.refresh()
            #expect(index.stats.updated == 0)
            #expect(try index.read("索引.md").path == "agent/索引.md")

            let other = root.deletingLastPathComponent().appendingPathComponent("renamed")
            try fm.moveItem(at: root, to: other)
            try fm.createSymbolicLink(at: root, withDestinationURL: other)
            #expect(throws: FacetError.self) { try index.refresh() }
            #expect(throws: FacetError.self) { try index.today() }
        }
    }

    @Test func guidesExcludeWholePageCardsButKeepQuestionBlocks() throws {
        try withWorkspace { root, db in
            let library = root.appendingPathComponent("llm")
            try Data("facet: 1\ncards:\n  - {from: wiki, back: 摘要, block: '^q-*'}\n".utf8)
                .write(to: library.appendingPathComponent("facet.yaml"))
            for path in ["说明/AGENTS.md", "说明/README.md", "普通/readme.md"] {
                let file = library.appendingPathComponent("wiki/" + path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("问题 ^q-test".utf8).write(to: file)
            }
            let index = try Index(workspace: root, scope: "llm", databaseURL: db)
            for name in ["AGENTS.md", "README.md"] {
                let guide = try #require(index.documents["llm/wiki/说明/" + name])
                #expect(!guide.isWiki && guide.cards.map(\.block?.id) == ["q-test"])
            }
            let note = try #require(index.documents["llm/wiki/普通/readme.md"])
            #expect(note.isWiki && note.cards.map(\.block?.id) == [nil, "q-test"])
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

    @Test func rebuiltIndexCannotReuseRowNumbersFromOldDatabase() throws {
        try withWorkspace { root, db in
            let fm = FileManager.default
            let library = root.appendingPathComponent("rebuild")
            try fm.createDirectory(at: library, withIntermediateDirectories: false)
            let note = library.appendingPathComponent("文档.md")
            let folder = db.deletingLastPathComponent().appendingPathComponent("cache")
            let file = folder.appendingPathComponent("index.sqlite")
            try "# 初稿\n旧版".write(to: note, atomically: true, encoding: .utf8)
            var original = try Index(workspace: root, scope: "rebuild", databaseURL: file)
            #expect(try original.outline("文档.md").headings.first?.path == ["初稿"])

            try fm.moveItem(at: folder, to: folder.deletingLastPathComponent().appendingPathComponent("retired"))
            try "# 终稿\n新版".write(to: note, atomically: true, encoding: .utf8)
            let rebuilt = try Index(workspace: root, scope: "rebuild", databaseURL: file)
            #expect(rebuilt.stats.updated == 1)
            let live = try #require(original.search("新版").first)
            #expect(live.title == "终稿")
            let reopened = try Index(workspace: root, scope: "rebuild", databaseURL: file, reusing: original)
            #expect(reopened.stats.updated == 0)
            #expect(try reopened.outline("文档.md").headings.first?.path == ["终稿"])
            try original.refresh()
            #expect(original.stats.updated == 0)
            #expect(try original.outline("文档.md").headings.first?.path == ["终稿"])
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
            #expect(try index.handwritten(on: "2026-12-16", local: true).count == 1)
            let full = try Index(workspace: root, databaseURL: db)
            let local = try full.handwritten(on: "2026-12-16", local: true)
            #expect(local.count == 5 && local.last?.text == "无目标")
            #expect(local.first?.target?.path == "cv-crack/wiki/segmentation/骨架化.md")
            #expect(try index.list(filter: "papers").isEmpty)
            #expect(try index.search("巡检").first?.library == "records")
        }
    }

    @Test func sharedRecordIndexKeepsRecallLocalToWorkspace() throws {
        try withWorkspace { root, db in
            let fm = FileManager.default
            let external = root.deletingLastPathComponent().appendingPathComponent("Archive")
            for workspace in [root, external] {
                try fm.createDirectory(at: workspace.appendingPathComponent(".facet"), withIntermediateDirectories: true)
            }
            try #"{"libraries":[{"path":"records","id":"journal"}]}"#
                .write(to: root.appendingPathComponent(".facet/workspace.json"), atomically: true, encoding: .utf8)
            try #"{"libraries":[{"path":"../Knowledge/records","id":"records"}]}"#
                .write(to: external.appendingPathComponent(".facet/workspace.json"), atomically: true, encoding: .utf8)

            let remote = try Index(workspace: external, scope: "records", databaseURL: db)
            let hit = try #require(remote.search("CodeMirror").first)
            #expect(hit.path.hasPrefix("records/"))
            #expect(!remote.canRecall)
            #expect(throws: FacetError.self) { try remote.recall("CodeMirror") }
            let file = try remote.fileURL(for: hit.path)
            #expect(!remote.libraries[0].allowsTextEditing(file, workspace: remote.workspace.root))

            let local = try Index(workspace: root, scope: "journal", databaseURL: db, reusing: remote)
            #expect(local.stats.updated == 0)
            #expect(local.canRecall)
            let decision = try #require(local.recall("CodeMirror").first)
            #expect(decision.path.hasPrefix("journal/"))
            #expect(try local.fileURL(for: decision.path) == file)
            #expect(local.libraries[0].allowsTextEditing(file, workspace: local.workspace.root))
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
            #expect(try index.fileURL(for: "cv-crack/notes/inside.png").path == diagram.path)
            #expect(throws: FacetError.self) { try index.fileURL(for: "cv/notes/diagram.png") }
            try FileManager.default.removeItem(at: diagram)
            #expect(throws: (any Error).self) { try index.fileURL(for: "cv-crack/notes/diagram.png") }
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

    @Test func failedRefreshKeepsPublishedIndex() throws {
        try withWorkspace { root, db in
            var index = try Index(workspace: root, databaseURL: db)
            let path = "agent/wiki/工具.md"
            let title = try #require(index.documents[path]?.note.title)
            let links = try index.links(path).outgoing.map(\.path)
            let target = try #require(links.first)
            let backlinks = try index.links(target).incoming.map(\.path)
            let count = index.stats.files
            try "# 改名\n中途出现的内容".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
            let records = root.appendingPathComponent("records")
            let other = root.appendingPathComponent("暂时移开")
            try FileManager.default.moveItem(at: records, to: other)
            #expect(throws: (any Error).self) { try index.refresh() }
            #expect(index.stats.files == count)
            #expect(index.documents[path]?.note.title == title)
            #expect(try index.links(path).outgoing.map(\.path) == links)
            #expect(try index.links(target).incoming.map(\.path) == backlinks)
            #expect(try index.search("中途出现的内容", path: path).isEmpty)
            try FileManager.default.moveItem(at: other, to: records)
            try index.refresh()
            #expect(index.documents[path]?.note.title == "改名")
            #expect(try index.links(path).outgoing.isEmpty)
            #expect(try !index.links(target).incoming.contains { $0.path == path })
            #expect(try index.search("中途出现的内容", path: path).first?.path == path)
        }
    }

    @Test func quickOpenRanksTitlesAliasesPathsAndFuzzyMatches() {
        func note(_ file: String, _ title: String, aliases: [String] = [], kind: LinkDestination.Kind = .wiki) -> LinkDestination {
            LinkDestination(kind: kind, library: "llm", relative: file + ".md", title: title, aliases: aliases)
        }
        let exact = note("wiki/机制", "注意力")
        let recent = note("wiki/新文", "注意力")
        let raw = note("raw/归档", "注意力", kind: .raw)
        let prefix = note("wiki/前缀", "注意力机制")
        let contains = note("wiki/包含", "多头注意力机制")
        let alias = note("wiki/别名", "Attention", aliases: ["模型", "注意力"])
        let path = note("wiki/注意力/示例", "Transformer")
        let fuzzy = note("wiki/模糊", "注重意志力")
        let input = [fuzzy, path, alias, contains, prefix, raw, exact, recent, note("wiki/其他", "无关")]
        let results = LinkDestination.quickOpen("注意力", in: input, recent: [alias.path, raw.path, recent.path]) {
            $0 == "注重意志力" ? 8000 : nil
        }
        #expect(results.map(\.item.path) == [recent, exact, raw, prefix, contains, alias, path, fuzzy].map(\.path))
        #expect(results.compactMap(\.alias) == ["注意力"])
        #expect(LinkDestination.quickOpen("attention", in: input, recent: [], fuzzy: { _ in nil }).first?.item.path == alias.path)
    }

    @Test func noteLookupAfterExternalIndexUpdate() throws {
        try withWorkspace { root, db in
            let file = root.appendingPathComponent("agent/LoRA.md")
            try "# LoRA".write(to: file, atomically: true, encoding: .utf8)
            let index = try Index(workspace: root, databaseURL: db)
            let note = try #require(index.destinations.first { $0.path == "agent/LoRA.md" })
            let raw = LinkDestination(kind: .raw, library: "sources", relative: "raw/lora.md", title: "面试题", aliases: [])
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
            let live = try #require(index.search("新标题", path: note.path).first)
            #expect(live.title == "新标题")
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
            let nested = try Library(id: "agent-wiki", root: file.deletingLastPathComponent())
            #expect([library, nested].document(at: file)?.path == "agent/wiki/工具.md")
            #expect([nested, library].document(at: file)?.path == "agent-wiki/工具.md")
            #expect([library, nested].library(for: "agent-wiki/工具.md")?.id == nested.id)
            #expect(workspace.libraries.library(for: "agent") == nil)
            #expect(library.documentPath(for: library.root) == nil)
            #expect(library.documentPath(for: workspace.root.appendingPathComponent("agent-old/工具.md")) == nil)
            #expect(library.allowsEditing(file, workspace: workspace.root))
            #expect(!library.allowsEditing(file, workspace: workspace.root.appendingPathComponent("elsewhere")))
            #expect(!library.allowsEditing(library.root.appendingPathComponent("raw/原文.md"), workspace: workspace.root))
            let records = try #require(workspace.records)
            #expect(!records.allowsEditing(records.root.appendingPathComponent("记录.md"), workspace: workspace.root))
        }
    }

    @Test func nestedLibrariesShareRawProtectionAndSearchPriority() throws {
        try withWorkspace { root, db in
            func write(_ path: String, _ text: String) throws {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(text.utf8).write(to: url)
            }
            try write(".facet/workspace.json", #"{"libraries":[{"path":"books"},{"path":"books/ai"}]}"#)
            try write("books/facet.yaml", "facet: 1\nlayers:\n  raw: {path: ai/archive}\n")
            try write("books/ai/facet.yaml", "facet: 1\nlayers:\n  raw: {path: sources/web}\n")
            let paths = ["raw/一.md", "sources/web/二.md", "archive/三.md"]
            for path in paths { try write("books/ai/" + path, "# 同题") }
            try write("books/笔记.md", "# 同题")
            let index = try Index(workspace: root, databaseURL: db)
            let workspace = index.workspace
            for path in paths {
                let file = try workspace.file("books/ai/" + path)
                for library in workspace.libraries {
                    #expect(!library.allowsEditing(file, workspace: workspace.root))
                    #expect(throws: FacetError.self) {
                        try workspace.saveNote(Data(), at: file, in: library, replacing: Data("# 同题".utf8))
                    }
                }
                #expect(throws: FacetError.self) {
                    try workspace.saveDraftCopy(Data(), to: file.deletingLastPathComponent().appendingPathComponent("新文.md"))
                }
                #expect(try String(contentsOf: file, encoding: .utf8) == "# 同题")
            }
            let recent = ["books/ai/sources/web/二.md", "ai/archive/三.md"]
            let matches = LinkDestination.quickOpen("同题", in: index.destinations, recent: recent) { _ in nil }
            #expect(matches.first?.item.path == "books/笔记.md")
            #expect(try Set(workspace.rawFiles().keys) == Set(paths.map { "books/ai/" + $0 }))

            try write("books/RAW/大小写.md", "# 同题")
            let updated = try Index(workspace: root, databaseURL: db, reusing: index)
            let raw = try #require(updated.destinations.first { $0.path == "books/RAW/大小写.md" })
            #expect(raw.kind == .raw)
            #expect(updated.documents[raw.path]?.isRaw == true)
        }
    }

    @Test func watchScopeTracksExternalLibrariesAndSkipsHiddenOutput() throws {
        try withWorkspace { root, _ in
            let workspace = try Workspace(root)
            let root = workspace.root
            let scope = Workspace.WatchScope(root: root, libraries: workspace.libraries)
            #expect(scope.paths == [root.path])
            #expect(scope.includes(root.path + "/agent/wiki/工具.md"))
            #expect(!scope.includes(root.path + "/agent/.git/config"))
            #expect(!scope.includes(root.path + "/.facet/log/events.jsonl"))
            #expect(scope.includesStudy(root.path + "/.facet/focus.json"))
            #expect(scope.includesStudy(root.path + "/.facet/tracks.json"))
            #expect(scope.includesStudy(root.path + "/.facet/log/2026-12"))
            #expect(scope.includesStudy(root.path + "/.facet/log/2026-12/a.jsonl"))
            #expect(scope.includesStudy(root.path + "/.facet/plans/2026-12-20.md"))
            #expect(!scope.includesStudy(root.path + "/.facet/plans/device/2026-12-20.md"))
            #expect(!scope.includesStudy(root.path + "/.facet/log/2026-12/.temp.jsonl"))
            #expect(!scope.includesStudy(root.path + "/.facet/logs/2026-12/a.jsonl"))
            #expect(!scope.includesStudy(root.path + "-old/.facet/tracks.json"))

            let file = root.appendingPathComponent(".facet/workspace.json")
            #expect(scope.includes(file.path))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let external = root.deletingLastPathComponent().appendingPathComponent(".local/books")
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            try #"{"libraries":[{"path":"agent"},{"path":"../.local/books"}]}"#.write(to: file, atomically: true, encoding: .utf8)
            let updated = try Workspace.WatchScope(root: root, libraries: Workspace(root).libraries)
            #expect(updated != scope)
            #expect(updated.paths == [root.path, external.path])
            #expect(!scope.includes(external.path + "/论文.md"))
            #expect(updated.includes(external.path + "/论文.md"))
            #expect(!updated.includes(external.path + "-old/论文.md"))
            #expect(!updated.includes(external.path + "/.obsidian/config.json"))
        }
    }

    @Test func savingRechecksTheLibraryAndOriginalBytes() throws {
        try withWorkspace { root, _ in
            let opened = try #require(Workspace(root).libraries.first { $0.id == "agent" })
            let file = opened.root.appendingPathComponent("wiki/工具.md")
            let original = try Data(contentsOf: file)
            let edited = Data("# 修改后\n".utf8)
            try Workspace(root).saveNote(edited, at: file, in: opened, replacing: original)
            #expect(try Data(contentsOf: file) == edited)
            // 另一个窗口先保存了相同的修改。
            try Workspace(root).saveNote(edited, at: file, in: opened, replacing: original)
            #expect(throws: FacetError.self) {
                try Workspace(root).saveNote(Data(), at: file, in: opened, replacing: original)
            }

            let manifest = opened.root.appendingPathComponent("facet.yaml")
            try "facet: 1\nlayers:\n  raw: {path: wiki}\n".write(to: manifest, atomically: true, encoding: .utf8)
            #expect(opened.allowsEditing(file, workspace: root))
            #expect(throws: FacetError.self) {
                try Workspace(root).saveNote(original, at: file, in: opened, replacing: edited)
            }
            try FileManager.default.removeItem(at: manifest)
            let config = root.appendingPathComponent(".facet/workspace.json")
            try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
            try #"{"libraries":[{"path":"llm"}]}"#.write(to: config, atomically: true, encoding: .utf8)
            #expect(throws: FacetError.self) {
                try Workspace(root).saveNote(original, at: file, in: opened, replacing: edited)
            }
            #expect(try Data(contentsOf: file) == edited)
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

extension IndexTests {
    @Test func complexPaperMarkupPreservesSource() throws {
        let table = #"""
        | 公式 | 引用 |
        | --- | --- |
        | $x_i^2 + \alpha$ | [[论文#结论\|出处]] |
        | `$x$` | ![[附件.pdf#page=2\|300]] |
        """#
        let source = "> [!info]\n> 内容\n\n> [!warning]- 注意\n> 证据\n\n" + table + "\n"
        let state = EditorState(source)
        let plan = RenderPlanner.plan(state, mode: .preview)
        #expect(plan.lines[0].calloutTitle && plan.lines[1].calloutEnd)
        #expect(plan.lines[3].callout == "warning" && plan.lines[4].calloutEnd)
        let parsed = try #require(ParsedTable.parse(table))
        #expect(CellMarkdown.parse(parsed.rows[0][0]) == [.math(#"x_i^2 + \alpha"#)])
        #expect(CellMarkdown.parse(parsed.rows[1][0]) == [
            .element(tag: .code, className: "cm-inline-code", href: nil, wikiTarget: nil, children: [.text("$x$")])
        ])
        #expect(CellMarkdown.parse(parsed.rows[1][1]) == [.image(target: "附件.pdf#page=2", wiki: true, width: 300, alt: "附件.pdf#page=2")])
        var grid = try #require(TableGrid(markdown: table))
        grid.setCell(1, 0, editable: "$y_i^2$")
        #expect(grid.markdown == table.replacing(#"$x_i^2 + \alpha$"#, with: "$y_i^2$"))
        #expect(state.doc.string == source)
    }
}
