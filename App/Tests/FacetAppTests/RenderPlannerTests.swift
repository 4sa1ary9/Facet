import FloCore
import Foundation
import Testing

@Suite(.serialized)
struct RenderPlannerTests {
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
