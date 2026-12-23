import AppKit
import Testing
@testable import FloKit

@MainActor
struct FoldingTests {
    @Test func foldingKeepsHeadingInViewport() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let editor = EditorController()
        window.contentView = editor.scrollView
        let view = editor.textView
        let layout = try #require(view.textLayoutManager)
        let content = try #require(layout.textContentManager)
        let body = String(repeating: "正文有 **重点** 和一些足以在窄列里换行的说明文字，用于模拟长笔记中的段落。每节都有多段这样的文字，滚动时需要保持同一行在视口中的位置。\n\n", count: 12)
        let text = (1...80).map { "## 小节 \($0)\n" + body }.joined()
        let line = 25 * 48 + 1
        let clip = editor.scrollView.contentView

        for live in [true, false] {
            editor.setMode(live ? .live : .preview)
            view.isEditable = live
            editor.load(text)
            let section = try #require(editor.foldSections[line])
            let offset = editor.state.doc.line(line).from
            let location = try #require(content.location(content.documentRange.location, offsetBy: offset))
            view.setSelectedRange(NSRange(location: section.to - 5, length: 0))
            editor.ensureFullLayout()
            let heading = try #require(editor.lineBlockRect(offset))

            for all in [false, true] {
                clip.scroll(to: NSPoint(x: 0, y: heading.minY + (all ? 3 : -120)))
                editor.refreshViewport()
                let dy = heading.minY - clip.bounds.minY

                func checkViewport() throws {
                    // 查询时不触发排版，以免测试自己填上了空白。
                    let fragment = try #require(layout.textLayoutFragment(for: location))
                    #expect(fragment.state == .layoutAvailable)
                    let viewport = try #require(layout.textViewportLayoutController.viewportRange)
                    #expect(viewport.contains(location))
                    let rect = fragment.layoutFragmentFrame.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
                    #expect(view.visibleRect.intersects(rect))
                    #expect(abs(rect.minY - clip.bounds.minY - dy) <= 0.5)
                }

                try checkViewport()
                for collapsing in [true, false] {
                    if all {
                        try #require(collapsing ? editor.collapseAllHeadings() : editor.expandAllHeadings())
                    } else if live {
                        try #require(editor.handleKey(collapsing ? "Mod-Alt-[" : "Mod-Alt-]"))
                    } else {
                        try #require(editor.toggleFold(line: line))
                    }
                    #expect(editor.folds.contains(section) == collapsing)
                    if collapsing { #expect(view.selectedRange().location == section.to) }
                    try checkViewport()
                    await withCheckedContinuation { continuation in
                        DispatchQueue.main.async { continuation.resume() }
                    }
                    try checkViewport()
                    let height = view.frame.height
                    layout.ensureLayout(for: layout.documentRange)
                    let actual = try #require(view.contentHeight()) + view.bottomPadding
                    #expect(abs(height - actual) <= 0.5)
                    try checkViewport()
                }
            }
        }
    }
}
